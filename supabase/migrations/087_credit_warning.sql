-- ============================================================
-- Migration 087: over the credit limit = a warning and a record, no longer a block (client's decision of 28-12-2026)
--
-- 1. A sale over the customer's limit is posted. credit_excess keeps who posted it, when, and by how much it went over.
--    A correction of the invoice records it afresh (or removes the record when it fits now); a cancelled invoice drops out of the reports.
-- 2. "Cash only" customers (parties.credit_cash_only) stay blocked until an admin approves the invoice, as in 078; such a sale is recorded too.
-- 3. rpt_credit_excess(as_of): who is over the limit at the end of a day, by how much and since when.
--    rpt_credit_excess_sales(from, to): the invoices that went over.
-- ============================================================

CREATE TABLE IF NOT EXISTS public.credit_excess (
  invoice_id       uuid PRIMARY KEY REFERENCES public.sales_invoices(id) ON DELETE CASCADE,
  tenant_id        uuid NOT NULL REFERENCES public.tenants(id),
  organisation_id  uuid NOT NULL REFERENCES public.organisations(id),
  party_id         uuid NOT NULL REFERENCES public.parties(id),
  credit_limit     numeric(15,2) NOT NULL,       -- as it was when the invoice was posted
  cash_only        boolean NOT NULL DEFAULT false,
  dues_before      numeric(18,2) NOT NULL,
  dues_after       numeric(18,2) NOT NULL,
  extra_credit     numeric(18,2) NOT NULL,       -- the part of this invoice that is beyond the limit
  posted_by        uuid REFERENCES auth.users(id),
  posted_by_name   text,
  posted_at        timestamptz NOT NULL DEFAULT now(),
  approval_reason  text,                         -- cash-only customers, and approvals given before this migration
  approved_by_name text
);
CREATE INDEX IF NOT EXISTS idx_credit_excess_party ON public.credit_excess (tenant_id, organisation_id, party_id);
ALTER TABLE public.credit_excess ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.credit_excess FROM anon, authenticated;
GRANT SELECT ON public.credit_excess TO authenticated;            -- only require_credit_limit writes it
DROP POLICY IF EXISTS ce_tenant_read ON public.credit_excess;
CREATE POLICY ce_tenant_read ON public.credit_excess FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id());

-- sales an admin approved over the limit so far
INSERT INTO credit_excess (invoice_id, tenant_id, organisation_id, party_id, credit_limit, cash_only, dues_before, dues_after, extra_credit,
                           posted_by, posted_by_name, posted_at, approval_reason, approved_by_name)
SELECT s.id, a.tenant_id, a.organisation_id, a.party_id, a.credit_limit, a.credit_limit = 0, a.approved_dues - s.net_receivable, a.approved_dues,
       LEAST(s.net_receivable, a.approved_dues - a.credit_limit), s.posted_by, (SELECT full_name FROM user_profiles WHERE id = s.posted_by),
       COALESCE(s.posted_at, a.approved_at), a.reason, (SELECT full_name FROM user_profiles WHERE id = a.approved_by)
  FROM credit_approvals a JOIN sales_invoices s ON s.id = a.invoice_id AND s.customer_id = a.party_id
 WHERE s.status::text = 'POSTED' AND a.approved_dues > a.credit_limit
ON CONFLICT (invoice_id) DO NOTHING;

-- ─── 1. the check at posting ──────────────────────────────────
CREATE OR REPLACE FUNCTION public.require_credit_limit(p_invoice_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv sales_invoices%ROWTYPE;
  c   record;
  a   credit_approvals%ROWTYPE;
  v_after numeric;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RETURN; END IF;
  DELETE FROM credit_excess WHERE invoice_id = inv.id;              -- a corrected invoice is judged afresh
  IF inv.sale_type::text = 'CASH' THEN RETURN; END IF;
  IF inv.customer_id IS NULL THEN
    RAISE EXCEPTION 'A sale on credit needs a customer from the party list; use sale type CASH for a walk-in customer';
  END IF;
  -- two invoices of one party posted at the same moment must both see the other
  PERFORM pg_advisory_xact_lock(hashtextextended('credit:' || inv.customer_id::text, 0));
  SELECT * INTO c FROM public.rpt_credit_positions(inv.customer_id);
  IF NOT FOUND OR c.available IS NULL THEN RETURN; END IF;
  v_after := c.used + inv.net_receivable;
  IF v_after <= c.credit_limit THEN RETURN; END IF;
  IF c.cash_only THEN
    SELECT * INTO a FROM credit_approvals x WHERE x.invoice_id = inv.id AND x.party_id = inv.customer_id AND v_after <= x.approved_dues;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Credit limit: % is a cash-only customer and would owe Rs % with this invoice%. A Super Admin or Branch Admin can approve it.',
        c.party_name, to_char(v_after, 'FM999999999990.00'),
        CASE WHEN c.uncleared > 0 THEN '; Rs ' || to_char(c.uncleared, 'FM999999999990.00') || ' of it is in cheques not cleared' ELSE '' END;
    END IF;
  END IF;
  INSERT INTO credit_excess (invoice_id, tenant_id, organisation_id, party_id, credit_limit, cash_only, dues_before, dues_after, extra_credit,
                             posted_by, posted_by_name, approval_reason, approved_by_name)
  VALUES (inv.id, inv.tenant_id, inv.organisation_id, inv.customer_id, c.credit_limit, c.cash_only, c.used, v_after, LEAST(inv.net_receivable, v_after - c.credit_limit),
          auth.uid(), (SELECT full_name FROM user_profiles WHERE id = auth.uid()), a.reason, (SELECT full_name FROM user_profiles WHERE id = a.approved_by));
END $$;
REVOKE ALL ON FUNCTION public.require_credit_limit(uuid) FROM PUBLIC, anon, authenticated;

/** Changes one line of an existing function; stops the migration when that line is not there exactly once. */
CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

-- approvals and the waiting list are for cash-only customers now
SELECT _patch_function('approve_credit_override(uuid,text)', $a$RAISE EXCEPTION 'This invoice is within the credit limit; no approval is needed';
  END IF;$a$, $n$RAISE EXCEPTION 'This invoice is within the credit limit; no approval is needed';
  END IF;
  IF NOT c.cash_only THEN RAISE EXCEPTION 'A sale over the credit limit is only warned about; no approval is needed'; END IF;$n$);
SELECT _patch_function('rpt_credit_holds()', $a$AND c.used + s.net_receivable > c.credit_limit$a$, $n$AND c.cash_only AND c.used + s.net_receivable > c.credit_limit$n$);
-- the system writes these rows; the posting of the invoice is the entry in the audit log
SELECT _patch_function('attach_audit_log()', $a$'document_series', 'invoice_series',$a$, $n$'document_series', 'invoice_series', 'credit_excess',$n$);
DROP FUNCTION public._patch_function(regprocedure, text, text);
DROP TRIGGER IF EXISTS zz_audit ON public.credit_excess;

-- ─── 2. extra credit in use, per customer ─────────────────────
/** Customers over their limit at the end of p_as_of (null = with everything booked). Dues as in rpt_credit_positions: the debtors balance plus
    cheques not cleared at that time. The limit is today's: over_since = the first day of the present stretch over it. */
CREATE OR REPLACE FUNCTION public.rpt_credit_excess(p_as_of date DEFAULT NULL)
RETURNS TABLE (party_id uuid, party_name text, phone text, credit_limit numeric, cash_only boolean, used numeric, over_by numeric,
               over_since date, days_over integer, sales_over integer, sales_extra numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH org AS (SELECT ur.organisation_id AS id FROM user_roles ur
                WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1),
  par AS (SELECT p.id, COALESCE(p.display_name, p.name) AS nm, p.phone, CASE WHEN p.credit_cash_only THEN 0 ELSE p.credit_limit END AS lim, p.credit_cash_only AS cash
            FROM parties p WHERE p.tenant_id = public.get_tenant_id() AND (p.credit_cash_only OR p.credit_limit > 0)),
  ev AS (SELECT l.party_id AS pid, v.voucher_date AS d, l.debit_amount - l.credit_amount AS amt
           FROM journal_voucher_lines l
           JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status::text = 'POSTED' AND v.organisation_id = (SELECT id FROM org)
           JOIN chart_of_accounts a ON a.id = l.account_id AND (a.control_type::text = 'DEBTOR' OR a.account_code = '1010')
          WHERE l.party_id IN (SELECT id FROM par)
         UNION ALL
         SELECT c.party_id, x.d, x.amt FROM cheque_diary c
          CROSS JOIN LATERAL (VALUES (c.received_date, c.amount),
                                     (CASE WHEN c.status NOT IN ('RECEIVED', 'DEPOSITED') THEN COALESCE(c.cleared_date, c.closed_date, c.received_date) END, -c.amount)) x(d, amt)
          WHERE c.organisation_id = (SELECT id FROM org) AND x.d IS NOT NULL AND c.party_id IN (SELECT id FROM par)),
  day AS (SELECT e.pid, e.d, SUM(SUM(e.amt)) OVER (PARTITION BY e.pid ORDER BY e.d) AS bal
            FROM ev e WHERE p_as_of IS NULL OR e.d <= p_as_of GROUP BY e.pid, e.d),
  st AS (SELECT y.pid, (array_agg(y.bal ORDER BY y.d DESC))[1] AS bal, MAX(y.d) FILTER (WHERE y.bal <= p.lim) AS last_ok
           FROM day y JOIN par p ON p.id = y.pid GROUP BY y.pid),
  ov AS (SELECT p.*, s.bal, (SELECT MIN(y.d) FROM day y WHERE y.pid = p.id AND (s.last_ok IS NULL OR y.d > s.last_ok)) AS since
           FROM st s JOIN par p ON p.id = s.pid WHERE s.bal > p.lim)
  SELECT o.id, o.nm, o.phone, o.lim, o.cash, o.bal, o.bal - o.lim, o.since, GREATEST(0, COALESCE(p_as_of, public.ist_today()) - o.since), COALESCE(x.n, 0)::int, COALESCE(x.amt, 0)
    FROM ov o
    LEFT JOIN LATERAL (SELECT count(*) AS n, SUM(e.extra_credit) AS amt FROM credit_excess e JOIN sales_invoices s ON s.id = e.invoice_id AND s.status::text = 'POSTED'
                        WHERE e.party_id = o.id AND e.organisation_id = (SELECT id FROM org) AND s.invoice_date >= o.since AND (p_as_of IS NULL OR s.invoice_date <= p_as_of)) x ON true
$$;

/** The posted invoices of a period that went over the limit. */
CREATE OR REPLACE FUNCTION public.rpt_credit_excess_sales(p_from date, p_to date)
RETURNS TABLE (invoice_id uuid, invoice_number text, invoice_date date, amount numeric, party_id uuid, party_name text, credit_limit numeric, cash_only boolean,
               dues_before numeric, dues_after numeric, extra_credit numeric, posted_by_name text, posted_at timestamptz, approval_reason text, approved_by_name text)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT s.id, s.invoice_number::text, s.invoice_date, s.net_receivable, p.id, COALESCE(p.display_name, p.name), e.credit_limit, e.cash_only,
         e.dues_before, e.dues_after, e.extra_credit, e.posted_by_name, e.posted_at, e.approval_reason, e.approved_by_name
    FROM credit_excess e JOIN sales_invoices s ON s.id = e.invoice_id JOIN parties p ON p.id = e.party_id
   WHERE e.tenant_id = public.get_tenant_id()
     AND e.organisation_id = (SELECT ur.organisation_id FROM user_roles ur
                               WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1)
     AND s.status::text = 'POSTED' AND s.invoice_date BETWEEN p_from AND p_to
$$;
REVOKE ALL ON FUNCTION public.rpt_credit_excess(date), public.rpt_credit_excess_sales(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_credit_excess(date), public.rpt_credit_excess_sales(date, date) TO authenticated;

SELECT attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
SELECT count(*) AS sales_over_the_limit_so_far FROM credit_excess;
