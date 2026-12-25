-- ============================================================
-- Migration 078: credit limit, checked when a sales invoice is posted
--
-- 1. parties.credit_limit (existing column): 0 = no limit set, not checked. New parties.credit_cash_only: no credit at all
--    (the party can still buy on account against money it has paid in advance).
-- 2. What a party owes for this check = its balance on the debtors accounts (opening balance included, advances deducted)
--    + its cheques the bank has not cleared yet (migration 077) + the invoice being posted.
-- 3. Over the limit: posting is refused until a SUPER_ADMIN / BRANCH_ADMIN approves that invoice with a written reason.
--    The approval covers the amount owed at that moment: if the dues or the invoice grow, it must be approved again.
--    CASH sales are not checked. A sale on credit must name a party of the master.
-- 4. rpt_credit_holds (drafts waiting for approval), rpt_credit_positions (every customer), morning checklist line.
-- ============================================================

ALTER TABLE public.parties ADD COLUMN IF NOT EXISTS credit_cash_only boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS public.credit_approvals (
  invoice_id      uuid PRIMARY KEY REFERENCES public.sales_invoices(id) ON DELETE CASCADE,
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id),
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  party_id        uuid NOT NULL REFERENCES public.parties(id),
  credit_limit    numeric(15,2) NOT NULL,
  approved_dues   numeric(18,2) NOT NULL,       -- what the party may owe with this invoice included
  reason          text NOT NULL,
  approved_by     uuid REFERENCES auth.users(id),
  approved_at     timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.credit_approvals ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.credit_approvals FROM anon, authenticated;
GRANT SELECT ON public.credit_approvals TO authenticated;         -- only approve_credit_override writes it
DROP POLICY IF EXISTS ca_tenant_read ON public.credit_approvals;
CREATE POLICY ca_tenant_read ON public.credit_approvals FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id());

-- ─── 1. where every customer stands ───────────────────────────
-- status: NO_LIMIT / WITHIN / NEAR (80% used) / OVER
CREATE OR REPLACE FUNCTION public.rpt_credit_positions(p_party uuid DEFAULT NULL)
RETURNS TABLE (party_id uuid, party_name text, phone text, credit_limit numeric, cash_only boolean, credit_days integer,
               balance numeric, uncleared numeric, used numeric, available numeric, overdue numeric, oldest_due date, status text)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH org AS (SELECT ur.organisation_id AS id FROM user_roles ur
                WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1),
  bal AS (SELECT l.party_id AS pid, SUM(l.debit_amount - l.credit_amount) AS amt
            FROM journal_voucher_lines l
            JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status::text = 'POSTED' AND v.organisation_id = (SELECT id FROM org)
            JOIN chart_of_accounts a ON a.id = l.account_id AND (a.control_type::text = 'DEBTOR' OR a.account_code = '1010')
           WHERE l.party_id IS NOT NULL AND (p_party IS NULL OR l.party_id = p_party) GROUP BY 1),
  chq AS (SELECT c.party_id AS pid, SUM(c.amount) AS amt FROM cheque_diary c
           WHERE c.organisation_id = (SELECT id FROM org) AND c.status IN ('RECEIVED', 'DEPOSITED') AND (p_party IS NULL OR c.party_id = p_party) GROUP BY 1),
  due AS (SELECT s.customer_id AS pid, SUM(s.outstanding_amount) AS amt, MIN(d.due) AS oldest
            FROM sales_invoices s JOIN parties p ON p.id = s.customer_id
           CROSS JOIN LATERAL (SELECT COALESCE(s.due_date, s.invoice_date + p.credit_days::int) AS due) d
           WHERE s.organisation_id = (SELECT id FROM org) AND s.status::text = 'POSTED' AND s.sale_type::text <> 'CASH'
             AND s.outstanding_amount > 0 AND d.due < public.ist_today() AND (p_party IS NULL OR s.customer_id = p_party) GROUP BY 1),
  pos AS (SELECT p.id, COALESCE(p.display_name, p.name) AS nm, p.phone, p.credit_limit AS lim, p.credit_cash_only AS cash, p.credit_days::int AS cd,
                 COALESCE(b.amt, 0) AS balance, COALESCE(c.amt, 0) AS uncleared, COALESCE(d.amt, 0) AS overdue, d.oldest,
                 p.is_customer OR p.party_type::text IN ('CUSTOMER', 'BOTH') AS cust, p.is_active AS act
            FROM parties p LEFT JOIN bal b ON b.pid = p.id LEFT JOIN chq c ON c.pid = p.id LEFT JOIN due d ON d.pid = p.id
           WHERE p.tenant_id = public.get_tenant_id() AND (p_party IS NULL OR p.id = p_party))
  SELECT x.id, x.nm, x.phone, CASE WHEN x.cash THEN 0 ELSE x.lim END, x.cash, x.cd, x.balance, x.uncleared, x.balance + x.uncleared,
         CASE WHEN x.cash THEN -(x.balance + x.uncleared) WHEN x.lim > 0 THEN x.lim - (x.balance + x.uncleared) END,
         x.overdue, x.oldest,
         CASE WHEN x.cash THEN CASE WHEN x.balance + x.uncleared > 0 THEN 'OVER' ELSE 'WITHIN' END
              WHEN x.lim <= 0 THEN 'NO_LIMIT' WHEN x.balance + x.uncleared > x.lim THEN 'OVER'
              WHEN x.balance + x.uncleared >= 0.8 * x.lim THEN 'NEAR' ELSE 'WITHIN' END
    FROM pos x
   WHERE p_party IS NOT NULL OR (x.cust AND x.act) OR x.balance + x.uncleared <> 0
$$;

-- ─── 2. the check ─────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.require_credit_limit(p_invoice_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv sales_invoices%ROWTYPE;
  c   record;
  v_after numeric;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = public.get_tenant_id();
  IF NOT FOUND OR inv.sale_type::text = 'CASH' THEN RETURN; END IF;
  IF inv.customer_id IS NULL THEN
    RAISE EXCEPTION 'A sale on credit needs a customer from the party list; use sale type CASH for a walk-in customer';
  END IF;
  -- two invoices of one party posted at the same moment must not both use the same free limit
  PERFORM pg_advisory_xact_lock(hashtextextended('credit:' || inv.customer_id::text, 0));
  SELECT * INTO c FROM public.rpt_credit_positions(inv.customer_id);
  IF NOT FOUND OR c.available IS NULL THEN RETURN; END IF;
  v_after := c.used + inv.net_receivable;
  IF v_after <= c.credit_limit THEN RETURN; END IF;
  IF EXISTS (SELECT 1 FROM credit_approvals a WHERE a.invoice_id = inv.id AND a.party_id = inv.customer_id AND v_after <= a.approved_dues) THEN RETURN; END IF;
  RAISE EXCEPTION 'Credit limit: % would owe Rs % with this invoice, against % (Rs % over)%. A Super Admin or Branch Admin can approve it.',
    c.party_name, to_char(v_after, 'FM999999999990.00'),
    CASE WHEN c.cash_only THEN 'cash-only terms' ELSE 'a limit of Rs ' || to_char(c.credit_limit, 'FM999999999990.00') END,
    to_char(v_after - c.credit_limit, 'FM999999999990.00'),
    CASE WHEN c.uncleared > 0 THEN '; Rs ' || to_char(c.uncleared, 'FM999999999990.00') || ' of it is in cheques not cleared' ELSE '' END;
END $$;
REVOKE ALL ON FUNCTION public.require_credit_limit(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.approve_credit_override(p_invoice_id uuid, p_reason text)
RETURNS credit_approvals LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv sales_invoices%ROWTYPE;
  c   record;
  a   credit_approvals%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve a sale over the credit limit';
  END IF;
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status::text <> 'DRAFT' THEN RAISE EXCEPTION 'Only a draft invoice can be approved'; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give a written reason of at least 10 characters'; END IF;
  SELECT * INTO c FROM public.rpt_credit_positions(inv.customer_id);
  IF inv.customer_id IS NULL OR inv.sale_type::text = 'CASH' OR c.available IS NULL OR c.used + inv.net_receivable <= c.credit_limit THEN
    RAISE EXCEPTION 'This invoice is within the credit limit; no approval is needed';
  END IF;
  INSERT INTO credit_approvals (invoice_id, tenant_id, organisation_id, party_id, credit_limit, approved_dues, reason, approved_by)
  VALUES (inv.id, inv.tenant_id, inv.organisation_id, inv.customer_id, c.credit_limit, c.used + inv.net_receivable, btrim(p_reason), auth.uid())
  ON CONFLICT (invoice_id) DO UPDATE SET party_id = EXCLUDED.party_id, credit_limit = EXCLUDED.credit_limit, approved_dues = EXCLUDED.approved_dues,
    reason = EXCLUDED.reason, approved_by = EXCLUDED.approved_by, approved_at = now()
  RETURNING * INTO a;
  RETURN a;
END $$;

-- ─── 3. drafts that cannot be posted yet ──────────────────────
CREATE OR REPLACE FUNCTION public.rpt_credit_holds()
RETURNS TABLE (invoice_id uuid, invoice_number text, invoice_date date, amount numeric, party_id uuid, party_name text, credit_limit numeric,
               cash_only boolean, used numeric, uncleared numeric, overdue numeric, oldest_due date, dues_after numeric, over_by numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH pos AS MATERIALIZED (SELECT * FROM public.rpt_credit_positions() WHERE available IS NOT NULL)
  SELECT s.id, s.invoice_number::text, s.invoice_date, s.net_receivable, c.party_id, c.party_name, c.credit_limit, c.cash_only, c.used, c.uncleared,
         c.overdue, c.oldest_due, c.used + s.net_receivable, c.used + s.net_receivable - c.credit_limit
    FROM sales_invoices s JOIN pos c ON c.party_id = s.customer_id
   WHERE s.tenant_id = public.get_tenant_id()
     AND s.organisation_id = (SELECT ur.organisation_id FROM user_roles ur
                               WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1)
     AND s.status::text = 'DRAFT' AND s.is_active AND s.sale_type::text <> 'CASH'
     AND c.used + s.net_receivable > c.credit_limit
     AND NOT EXISTS (SELECT 1 FROM credit_approvals a WHERE a.invoice_id = s.id AND a.party_id = s.customer_id AND c.used + s.net_receivable <= a.approved_dues)
$$;

REVOKE ALL ON FUNCTION public.rpt_credit_positions(uuid), public.rpt_credit_holds(), public.approve_credit_override(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_credit_positions(uuid), public.rpt_credit_holds(), public.approve_credit_override(uuid, text) TO authenticated;

-- ─── 4. into the posting function and the morning checklist ───
DO $$
DECLARE
  v_def text := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);
  v_at  text := 'PERFORM public.require_supply_type(p_invoice_id);';
BEGIN
  IF position('require_credit_limit' IN v_def) > 0 THEN RETURN; END IF;
  IF position(v_at IN v_def) = 0 THEN RAISE EXCEPTION '078: post_sales_invoice has changed; apply migration 069 first'; END IF;
  EXECUTE replace(v_def, v_at, v_at || E'\n  PERFORM public.require_credit_limit(p_invoice_id);');
END $$;

DO $$
DECLARE
  v_def text := pg_get_functiondef('public.rpt_daily_checklist()'::regprocedure);
  v_at  text := 'UNION ALL SELECT ''BANK_UNMATCHED''';
BEGIN
  IF position('CREDIT_HOLDS' IN v_def) > 0 THEN RETURN; END IF;
  IF position('CHEQUES_TO_DEPOSIT' IN v_def) = 0 OR position(v_at IN v_def) = 0 THEN RAISE EXCEPTION '078: apply migration 077 first'; END IF;
  EXECUTE replace(v_def, v_at, 'UNION ALL SELECT ''CREDIT_HOLDS'', count(*), min(invoice_date) FROM public.rpt_credit_holds()' || E'\n  ' || v_at);
END $$;

SELECT attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
