-- ============================================================
-- Migration 088: goods sent out on a handwritten challan, invoiced afterwards
--
-- 1. sale_challans: the paper challan (its number and book), party, goods, quantity. Posting it takes the goods out of stock on the
--    delivery date. Their cost waits in the new account 1025 Goods Delivered - Not Invoiced (DR 1025 / CR 1020); no sale and no GST yet.
-- 2. An invoice line can point to a challan line (sales_invoice_lines.challan_line_id). Posting that invoice books the sale, GST and
--    dues as usual but moves no stock: the cost goes from 1025 to cost of goods sold. One invoice may bill several challans and a
--    challan may be billed in parts. Goods that come back unsold are recorded with return_challan_goods.
-- 3. Nothing drops out of the list: a posted challan stays pending until quantity = invoiced + returned. vw_sale_challans shows its
--    age and whether it is past the days the company allows (setting challan_invoice_days); rpt_challan_book_gaps shows numbers
--    of a paper book that were never entered.
-- 4. The checks of a sale are made when the goods leave: licence, party approval, batch, stock, stock kept for orders, cash-only
--    customers. Fertilizer for farmers is refused (Farmer Sales / PoS).
-- 5. Edit / cancel / delete by the user's rights, as for the other entries (084-086).
--
-- Invariants (e2e_challans.sql): GL 1025 = cost of the units still pending; GL 1020 = stock on hand + in transit.
-- ============================================================

-- ─── 1. Account 1025 ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._ensure_challan_account(p_tenant uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  INSERT INTO chart_of_accounts (tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, opening_balance, opening_balance_type, is_system)
  SELECT d.tenant_id, d.organisation_id, '1025', 'Goods Delivered - Not Invoiced', 'ASSET'::account_type_enum, 'Current Assets', false, 0, 'DR'::account_balance_type, true
    FROM chart_of_accounts d WHERE d.tenant_id = p_tenant AND d.account_code = '1010'
     AND NOT EXISTS (SELECT 1 FROM chart_of_accounts x WHERE x.tenant_id = d.tenant_id AND x.account_code = '1025')
   LIMIT 1 $$;
SELECT _ensure_challan_account(id) FROM tenants;

-- ─── 2. Tables (written only by the functions below) ──────────
CREATE TABLE IF NOT EXISTS public.sale_challans (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id   uuid NOT NULL REFERENCES public.organisations(id),
  branch_id         uuid REFERENCES public.branches(id),
  challan_no        text NOT NULL,                       -- the system's number, SCH/26-27/00001
  book_no           text,                                -- the paper book, if the books are numbered
  manual_no         text NOT NULL,                       -- the handwritten / printed number on the paper
  fy                text NOT NULL,
  challan_date      date NOT NULL,                       -- the day the goods left
  party_id          uuid NOT NULL REFERENCES public.parties(id),
  from_location     uuid NOT NULL REFERENCES public.locations(id),
  so_id             uuid REFERENCES public.sales_orders(id),
  delivery_address  text,
  vehicle_number    text,
  driver_name       text,
  eway_bill_number  text,
  received_by       text,
  narration         text,
  status            text NOT NULL DEFAULT 'DRAFT' CHECK (status IN ('DRAFT', 'POSTED', 'CANCELLED')),
  journal_voucher_id uuid REFERENCES public.journal_vouchers(id),
  posted_at         timestamptz,
  posted_by         uuid REFERENCES auth.users(id),
  -- an admin's approval of a sale that is on hold or blocked; it counts for this party and these goods only (approval_key)
  approval_level    text CHECK (approval_level IN ('HOLD', 'BLOCK')),
  approval_reason   text,
  approval_ref      text,
  approval_key      text,
  approved_by       uuid REFERENCES auth.users(id),
  approved_at       timestamptz,
  cancelled_at      timestamptz,
  cancelled_by      uuid REFERENCES auth.users(id),
  cancelled_by_name text,
  cancel_reason     text,
  corrected_at      timestamptz,
  created_at        timestamptz NOT NULL DEFAULT now(),
  created_by        uuid REFERENCES auth.users(id),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  updated_by        uuid REFERENCES auth.users(id),
  UNIQUE (tenant_id, organisation_id, challan_no)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_sale_challan_paper ON public.sale_challans (organisation_id, fy, COALESCE(book_no, ''), manual_no) WHERE status <> 'CANCELLED';
CREATE INDEX IF NOT EXISTS idx_sale_challans_party ON public.sale_challans (tenant_id, organisation_id, party_id);
CREATE INDEX IF NOT EXISTS idx_sale_challans_date  ON public.sale_challans (organisation_id, challan_date);

CREATE TABLE IF NOT EXISTS public.sale_challan_lines (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  challan_id      uuid NOT NULL REFERENCES public.sale_challans(id) ON DELETE CASCADE,
  line_no         integer NOT NULL,
  so_line_id      uuid REFERENCES public.sales_order_lines(id),
  product_id      uuid NOT NULL REFERENCES public.products(id),
  batch_id        uuid REFERENCES public.batch_register(id),
  qty             numeric(15,3) NOT NULL CHECK (qty > 0),
  unit_of_measure text NOT NULL,
  unit_rate       numeric(15,4) NOT NULL DEFAULT 0 CHECK (unit_rate >= 0),     -- agreed rate before GST; 0 = settled on the invoice
  remarks         text,
  unit_cost       numeric(15,4) NOT NULL DEFAULT 0,
  cost_value      numeric(18,2) NOT NULL DEFAULT 0,      -- what posting put into 1025
  UNIQUE (challan_id, line_no)
);
CREATE INDEX IF NOT EXISTS idx_sale_challan_lines_so ON public.sale_challan_lines (so_line_id) WHERE so_line_id IS NOT NULL;

ALTER TABLE public.sales_invoice_lines ADD COLUMN IF NOT EXISTS challan_line_id uuid REFERENCES public.sale_challan_lines(id);
CREATE INDEX IF NOT EXISTS idx_sil_challan_line ON public.sales_invoice_lines (challan_line_id) WHERE challan_line_id IS NOT NULL;

-- what POSTED invoices took from a challan line
CREATE TABLE IF NOT EXISTS public.sale_challan_billing (
  invoice_line_id uuid PRIMARY KEY REFERENCES public.sales_invoice_lines(id) ON DELETE CASCADE,
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  invoice_id      uuid NOT NULL REFERENCES public.sales_invoices(id) ON DELETE CASCADE,
  challan_line_id uuid NOT NULL REFERENCES public.sale_challan_lines(id),
  qty             numeric(15,3) NOT NULL,
  value           numeric(18,2) NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_scb_line ON public.sale_challan_billing (challan_line_id);
CREATE INDEX IF NOT EXISTS idx_scb_invoice ON public.sale_challan_billing (invoice_id);

CREATE TABLE IF NOT EXISTS public.sale_challan_returns (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  challan_id      uuid NOT NULL REFERENCES public.sale_challans(id) ON DELETE CASCADE,
  challan_line_id uuid NOT NULL REFERENCES public.sale_challan_lines(id),
  return_date     date NOT NULL,
  location_id     uuid NOT NULL REFERENCES public.locations(id),
  qty             numeric(15,3) NOT NULL CHECK (qty > 0),
  value           numeric(18,2) NOT NULL,
  reason          text NOT NULL,
  journal_voucher_id uuid REFERENCES public.journal_vouchers(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  created_by      uuid REFERENCES auth.users(id),
  cancelled_at    timestamptz,
  cancelled_by    uuid REFERENCES auth.users(id),
  cancel_reason   text
);
CREATE INDEX IF NOT EXISTS idx_scr_line ON public.sale_challan_returns (challan_line_id);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['sale_challans', 'sale_challan_lines', 'sale_challan_billing', 'sale_challan_returns'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS sc_tenant_read ON public.%I', t);
    EXECUTE format('CREATE POLICY sc_tenant_read ON public.%I FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id())', t);
  END LOOP;
END $$;

-- ─── 3. Triggers ──────────────────────────────────────────────
/** Tidies the paper number, sets the financial year, and refuses a paper challan entered twice. */
CREATE OR REPLACE FUNCTION public.trg_sale_challan_paper() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v text;
BEGIN
  NEW.manual_no := upper(btrim(COALESCE(NEW.manual_no, '')));
  NEW.book_no   := NULLIF(upper(btrim(COALESCE(NEW.book_no, ''))), '');
  IF NEW.manual_no = '' THEN RAISE EXCEPTION 'Enter the number written on the paper challan'; END IF;
  NEW.vehicle_number := NULLIF(upper(regexp_replace(COALESCE(NEW.vehicle_number, ''), '[\s\-]', '', 'g')), '');
  NEW.fy := fy_label(NEW.challan_date);
  IF TG_OP = 'UPDATE' THEN
    IF NEW.fy <> OLD.fy THEN RAISE EXCEPTION '% belongs to financial year %: its date must stay in that year. Cancel it and make a new one.', OLD.challan_no, OLD.fy; END IF;
    NEW.updated_at := now();
  END IF;
  IF NEW.status <> 'CANCELLED' THEN
    SELECT challan_no INTO v FROM sale_challans WHERE organisation_id = NEW.organisation_id AND fy = NEW.fy AND COALESCE(book_no, '') = COALESCE(NEW.book_no, '')
       AND manual_no = NEW.manual_no AND status <> 'CANCELLED' AND id <> NEW.id LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'Paper challan % is already entered as %', NEW.manual_no || COALESCE(' of book ' || NEW.book_no, ''), v; END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_sale_challan_paper ON sale_challans;
CREATE TRIGGER b_sale_challan_paper BEFORE INSERT OR UPDATE ON sale_challans FOR EACH ROW EXECUTE FUNCTION public.trg_sale_challan_paper();
DROP TRIGGER IF EXISTS d_party_approval ON sale_challans;
CREATE TRIGGER d_party_approval BEFORE UPDATE OF status ON sale_challans FOR EACH ROW EXECUTE FUNCTION public.trg_require_party_approval('POSTED', 'party_id');
DROP TRIGGER IF EXISTS enforce_period_lock ON sale_challans;
CREATE TRIGGER enforce_period_lock BEFORE INSERT OR UPDATE ON sale_challans FOR EACH ROW EXECUTE FUNCTION public.trg_enforce_period_lock('challan_date');

-- ─── 4. What is still pending ─────────────────────────────────
CREATE OR REPLACE VIEW public.vw_sale_challan_lines WITH (security_invoker = true) AS
SELECT l.id, l.tenant_id, c.organisation_id, l.challan_id, l.line_no, l.so_line_id, l.product_id, p.name AS product_name, p.category::text AS category, l.batch_id, b.batch_number, b.expiry_date,
       l.qty, l.unit_of_measure, l.unit_rate, l.remarks, l.cost_value,
       COALESCE(i.qty, 0) AS billed_qty, COALESCE(r.qty, 0) AS returned_qty,
       CASE WHEN c.status = 'POSTED' THEN l.qty - COALESCE(i.qty, 0) - COALESCE(r.qty, 0) ELSE 0 END AS pending_qty,
       CASE WHEN c.status = 'POSTED' THEN l.cost_value - COALESCE(i.value, 0) - COALESCE(r.value, 0) ELSE 0 END AS pending_cost,
       -- roughly what the invoice will come to, GST included: at the agreed rate, else the product's selling price
       round(CASE WHEN c.status = 'POSTED' THEN l.qty - COALESCE(i.qty, 0) - COALESCE(r.qty, 0) ELSE 0 END
             * COALESCE(NULLIF(l.unit_rate, 0), p.selling_price, 0) * (1 + COALESCE(p.gst_rate, 0) / 100), 2) AS pending_value,
       i.invoices
  FROM sale_challan_lines l
  JOIN sale_challans c ON c.id = l.challan_id
  JOIN products p ON p.id = l.product_id
  LEFT JOIN batch_register b ON b.id = l.batch_id
  LEFT JOIN LATERAL (SELECT SUM(x.qty) AS qty, SUM(x.value) AS value, string_agg(DISTINCT s.invoice_number, ', ') AS invoices
                       FROM sale_challan_billing x JOIN sales_invoices s ON s.id = x.invoice_id WHERE x.challan_line_id = l.id) i ON true
  LEFT JOIN LATERAL (SELECT SUM(x.qty) AS qty, SUM(x.value) AS value FROM sale_challan_returns x WHERE x.challan_line_id = l.id AND x.cancelled_at IS NULL) r ON true;
GRANT SELECT ON public.vw_sale_challan_lines TO authenticated;

/** Days the company allows between delivery and invoice (organisation_settings). Only a reminder: nothing is blocked by it. */
CREATE OR REPLACE FUNCTION public.challan_invoice_days(p_org uuid) RETURNS integer LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT COALESCE((SELECT setting_value::int FROM organisation_settings WHERE organisation_id = p_org AND setting_key = 'challan_invoice_days' AND setting_value ~ '^\d{1,3}$'), 3) $$;

CREATE OR REPLACE VIEW public.vw_sale_challans WITH (security_invoker = true) AS
SELECT c.id, c.tenant_id, c.organisation_id, c.challan_no, c.book_no, c.manual_no, c.challan_date, c.party_id, COALESCE(p.display_name, p.name) AS party_name, p.phone AS party_phone,
       c.from_location, lo.name AS location_name, c.so_id, o.order_number, c.vehicle_number, c.received_by, c.narration, c.status,
       c.approval_level, c.approval_reason, c.cancelled_at, c.cancelled_by_name, c.cancel_reason, c.corrected_at, c.created_at,
       q.qty, q.billed_qty, q.returned_qty, q.pending_qty, q.pending_cost, q.pending_value, q.has_fertilizer,
       (SELECT string_agg(DISTINCT s.invoice_number, ', ') FROM sale_challan_billing x JOIN sale_challan_lines l ON l.id = x.challan_line_id JOIN sales_invoices s ON s.id = x.invoice_id WHERE l.challan_id = c.id) AS invoices,
       CASE WHEN c.status <> 'POSTED' THEN c.status WHEN q.pending_qty > 0 AND q.billed_qty = 0 THEN 'PENDING' WHEN q.pending_qty > 0 THEN 'PART_INVOICED'
            WHEN q.billed_qty = 0 THEN 'RETURNED' ELSE 'INVOICED' END AS state,
       CASE WHEN q.pending_qty > 0 THEN public.ist_today() - c.challan_date END AS age_days,
       COALESCE(q.pending_qty > 0 AND public.ist_today() - c.challan_date > public.challan_invoice_days(c.organisation_id), false) AS overdue,
       COALESCE(q.pending_qty > 0 AND date_trunc('month', c.challan_date) < date_trunc('month', public.ist_today()), false) AS earlier_month
  FROM sale_challans c
  JOIN parties p ON p.id = c.party_id
  JOIN locations lo ON lo.id = c.from_location
  LEFT JOIN sales_orders o ON o.id = c.so_id
  LEFT JOIN LATERAL (SELECT SUM(l.qty) AS qty, SUM(l.billed_qty) AS billed_qty, SUM(l.returned_qty) AS returned_qty, SUM(l.pending_qty) AS pending_qty,
                            SUM(l.pending_cost) AS pending_cost, SUM(l.pending_value) AS pending_value, bool_or(l.category = 'FERTILIZER') AS has_fertilizer
                       FROM vw_sale_challan_lines l WHERE l.challan_id = c.id) q ON true;
GRANT SELECT ON public.vw_sale_challans TO authenticated;

/** Numbers of a paper book that were never entered: between the first and the last number of each book in a financial year. */
CREATE OR REPLACE FUNCTION public.rpt_challan_book_gaps()
RETURNS TABLE (fy text, book_no text, missing_from bigint, missing_to bigint, missing bigint, after_date date)
LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT x.fy, x.book_no, x.n + 1, x.nx - 1, x.nx - x.n - 1, x.d FROM (
    SELECT c.fy, c.book_no, c.n, c.d, lead(c.n) OVER (PARTITION BY c.fy, c.book_no ORDER BY c.n) AS nx FROM (
      SELECT s.fy, s.book_no, s.manual_no::bigint AS n, max(s.challan_date) AS d FROM sale_challans s
       WHERE s.tenant_id = public.get_tenant_id() AND s.manual_no ~ '^\d{1,9}$'
         AND s.organisation_id = (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1) GROUP BY 1, 2, 3) c) x
   WHERE x.nx > x.n + 1 ORDER BY x.fy DESC, x.book_no NULLS FIRST, x.n $$;

CREATE OR REPLACE FUNCTION public.set_challan_invoice_days(p_days integer) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN RAISE EXCEPTION 'Only a Super Admin or Branch Admin can change this'; END IF;
  IF p_days IS NULL OR p_days < 0 OR p_days > 180 THEN RAISE EXCEPTION 'Give a number of days from 0 to 180'; END IF;
  INSERT INTO organisation_settings (tenant_id, organisation_id, setting_key, setting_value, updated_by)
  VALUES (get_tenant_id(), _my_org(), 'challan_invoice_days', p_days::text, auth.uid())
  ON CONFLICT (organisation_id, setting_key) DO UPDATE SET setting_value = EXCLUDED.setting_value, updated_by = auth.uid();
END $$;

-- ─── 5. Posting ───────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._sale_challan_key(p_id uuid) RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT md5(c.party_id::text || (SELECT string_agg(x.product_id::text || ':' || x.q::text, ',' ORDER BY x.product_id)
                                    FROM (SELECT product_id, SUM(qty) AS q FROM sale_challan_lines WHERE challan_id = p_id GROUP BY 1) x))
    FROM sale_challans c WHERE c.id = p_id $$;

/** Why these goods may not leave without an admin: HOLD, or BLOCK (needs a written approval as well). No row = nothing in the way. */
CREATE OR REPLACE FUNCTION public._sale_challan_issue(p_id uuid) RETURNS TABLE (level text, reason text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE c sale_challans%ROWTYPE; r record; k record; v_new numeric; v_open numeric; v_lvl text; v_why text;
BEGIN
  SELECT * INTO c FROM sale_challans WHERE id = p_id;
  FOR r IN SELECT e.verdict, e.reason FROM (SELECT DISTINCT product_id FROM sale_challan_lines WHERE challan_id = p_id) l
             CROSS JOIN LATERAL public.sale_eligibility(c.party_id, l.product_id, c.challan_date) e WHERE e.verdict <> 'ALLOW' ORDER BY e.verdict LOOP
    v_lvl := COALESCE(v_lvl, r.verdict); v_why := COALESCE(v_why, r.reason);          -- BLOCK sorts first
  END LOOP;
  IF v_lvl IS NULL THEN
    SELECT * INTO k FROM public.rpt_credit_positions(c.party_id);
    IF FOUND AND k.cash_only THEN
      SELECT COALESCE(SUM(l.qty * COALESCE(NULLIF(l.unit_rate, 0), p.selling_price, 0) * (1 + COALESCE(p.gst_rate, 0) / 100)), 0) INTO v_new
        FROM sale_challan_lines l JOIN products p ON p.id = l.product_id WHERE l.challan_id = p_id;
      SELECT COALESCE(SUM(l.pending_value), 0) INTO v_open FROM vw_sale_challan_lines l JOIN sale_challans x ON x.id = l.challan_id
       WHERE x.party_id = c.party_id AND x.organisation_id = c.organisation_id AND x.status = 'POSTED' AND x.id <> p_id;
      IF k.used + v_open + v_new > 0 THEN
        v_lvl := 'HOLD'; v_why := format('%s is a cash-only customer and these goods are not paid for (about Rs %s would be due)', k.party_name, to_char(k.used + v_open + v_new, 'FM999999999990.00'));
      END IF;
    END IF;
  END IF;
  IF v_lvl IS NOT NULL THEN RETURN QUERY SELECT v_lvl, v_why; END IF;
END $$;

/** The order these goods were for: the same bookkeeping as an invoice on it. p_sign 1 = delivered, -1 = taken back. */
CREATE OR REPLACE FUNCTION public._sale_challan_order(p_id uuid, p_sign integer) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_so uuid; r record;
BEGIN
  SELECT so_id INTO v_so FROM sale_challans WHERE id = p_id;
  IF v_so IS NULL THEN RETURN; END IF;
  PERFORM set_config('fl.so_internal', 'on', true);
  FOR r IN SELECT so_line_id, SUM(qty) * p_sign AS q FROM sale_challan_lines WHERE challan_id = p_id AND so_line_id IS NOT NULL GROUP BY 1 LOOP
    UPDATE sales_order_lines SET invoiced_qty = GREATEST(0, invoiced_qty + r.q),
           reserved_qty = CASE WHEN r.q > 0 THEN GREATEST(0, LEAST(reserved_qty - r.q, ordered_qty - invoiced_qty - r.q - cancelled_qty)) ELSE reserved_qty END
     WHERE id = r.so_line_id;
  END LOOP;
  UPDATE sales_orders s SET updated_at = now(), status = CASE
           WHEN NOT EXISTS (SELECT 1 FROM sales_order_lines l WHERE l.so_id = s.id AND l.invoiced_qty > 0) THEN 'CONFIRMED'
           WHEN NOT EXISTS (SELECT 1 FROM sales_order_lines l WHERE l.so_id = s.id AND NOT l.is_closed AND l.pending_qty > 0) THEN 'FULLY_INVOICED'
           ELSE 'PARTIALLY_INVOICED' END::sales_order_status
   WHERE s.id = v_so AND s.status::text NOT IN ('CANCELLED', 'CLOSED');
  PERFORM set_config('fl.so_internal', 'off', true);
END $$;

/** p_corrected: posted again after a correction. An admin's approval then stays, if it is an admin who corrects (the reason is in the audit log). */
CREATE OR REPLACE FUNCTION public._post_sale_challan(p_id uuid, p_corrected boolean DEFAULT false) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  c sale_challans%ROWTYPE; lo locations%ROWTYPE; so sales_orders%ROWTYPE; b batch_register%ROWTYPE; r record; i record;
  v_have numeric; v_before jsonb := '{}'; v_cost numeric; v_jv uuid;
BEGIN
  IF NOT (has_permission('sales', 'post') OR has_permission('inventory', 'post')) THEN
    RAISE EXCEPTION 'You do not have permission to send goods out on a challan' USING ERRCODE = '42501'; END IF;
  SELECT * INTO c FROM sale_challans WHERE id = p_id AND tenant_id = get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Challan not found'; END IF;
  IF c.status <> 'DRAFT' THEN RAISE EXCEPTION 'Challan % is already %', c.challan_no, lower(c.status); END IF;
  IF c.challan_date > ist_today() THEN RAISE EXCEPTION 'The delivery date cannot be in the future'; END IF;
  IF NOT EXISTS (SELECT 1 FROM sale_challan_lines WHERE challan_id = p_id) THEN RAISE EXCEPTION 'Add at least one item'; END IF;

  SELECT * INTO lo FROM locations WHERE id = c.from_location AND tenant_id = c.tenant_id AND organisation_id = c.organisation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF lo.location_type::text IN ('DAMAGED', 'EXPIRED', 'QUARANTINE', 'IN_TRANSIT') THEN RAISE EXCEPTION 'Goods at "%" cannot be sold (%)', lo.name, lo.location_type; END IF;
  IF is_cf_location_type(lo.location_type::text, lo.ownership::text) THEN
    RAISE EXCEPTION 'Goods at the C&F depot "%" need the company''s delivery order: use a direct dispatch invoice or a transfer', lo.name; END IF;
  IF NOT EXISTS (SELECT 1 FROM parties WHERE id = c.party_id AND tenant_id = c.tenant_id AND is_active) THEN RAISE EXCEPTION 'Party not found or archived'; END IF;
  IF EXISTS (SELECT 1 FROM sale_challan_lines l LEFT JOIN products p ON p.id = l.product_id AND p.tenant_id = c.tenant_id AND p.organisation_id = c.organisation_id
              WHERE l.challan_id = p_id AND p.id IS NULL) THEN RAISE EXCEPTION 'An item refers to an unknown product'; END IF;
  -- subsidised fertilizer reaches a farmer through the PoS machine, at the time of the sale
  IF EXISTS (SELECT 1 FROM parties WHERE id = c.party_id AND fert_authorization = 'FARMER')
     AND EXISTS (SELECT 1 FROM sale_challan_lines l JOIN products p ON p.id = l.product_id WHERE l.challan_id = p_id AND p.category::text = 'FERTILIZER') THEN
    RAISE EXCEPTION 'Fertilizer is not delivered to a farmer on a challan: record it in Farmer Sales with the PoS transaction'; END IF;

  -- the order
  IF c.so_id IS NOT NULL THEN
    SELECT * INTO so FROM sales_orders WHERE id = c.so_id AND tenant_id = c.tenant_id AND organisation_id = c.organisation_id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Sales order not found'; END IF;
    IF so.status::text NOT IN ('CONFIRMED', 'PARTIALLY_INVOICED') THEN RAISE EXCEPTION 'Sales order % is %: nothing can be delivered on it', so.order_number, lower(replace(so.status::text, '_', ' ')); END IF;
    IF so.customer_id IS DISTINCT FROM c.party_id THEN RAISE EXCEPTION 'Sales order % is for another customer', so.order_number; END IF;
  END IF;
  FOR r IN SELECT min(l.line_no) AS line_no, SUM(l.qty) AS qty, bool_and(l.product_id = o.product_id) AS same, bool_and(o.so_id IS NOT DISTINCT FROM c.so_id) AS mine, bool_or(o.is_closed) AS closed, min(o.pending_qty) AS pending
             FROM sale_challan_lines l JOIN sales_order_lines o ON o.id = l.so_line_id WHERE l.challan_id = p_id GROUP BY l.so_line_id LOOP
    IF NOT r.mine THEN RAISE EXCEPTION 'Item % belongs to another sales order', r.line_no; END IF;
    IF NOT r.same THEN RAISE EXCEPTION 'Item % is a different product from its order line', r.line_no; END IF;
    IF r.closed OR r.qty > r.pending THEN RAISE EXCEPTION 'Item %: % is more than the % still pending on the order', r.line_no, trim_scale(r.qty), trim_scale(CASE WHEN r.closed THEN 0 ELSE r.pending END); END IF;
  END LOOP;

  -- batches and stock, one product after the other so that two users cannot send out the same goods
  FOR r IN SELECT l.product_id, l.batch_id, SUM(l.qty) AS need, p.batch_required, p.name FROM sale_challan_lines l JOIN products p ON p.id = l.product_id
            WHERE l.challan_id = p_id GROUP BY 1, 2, 4, 5 ORDER BY 1, 2 LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || c.tenant_id::text || ':' || r.product_id::text, 0));
    v_before := v_before || jsonb_build_object(r.product_id::text, _so_reserved(c.organisation_id, r.product_id, c.from_location, NULL));
    IF r.batch_id IS NULL THEN
      IF r.batch_required THEN RAISE EXCEPTION 'Choose the batch of "%"', r.name; END IF;
    ELSE
      SELECT * INTO b FROM batch_register WHERE id = r.batch_id AND tenant_id = c.tenant_id AND product_id = r.product_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'Batch not found for "%"', r.name; END IF;
      IF b.status IN ('QUARANTINE', 'EXPIRED', 'RECALLED') THEN RAISE EXCEPTION 'Batch % of "%" is % and cannot be sold', b.batch_number, r.name, lower(b.status::text); END IF;
      IF b.expiry_date < c.challan_date THEN RAISE EXCEPTION 'Batch % of "%" expired on %', b.batch_number, r.name, to_char(b.expiry_date, 'DD-MM-YYYY'); END IF;
    END IF;
    SELECT COALESCE(SUM(balance_qty), 0) INTO v_have FROM stock_balance WHERE tenant_id = c.tenant_id AND organisation_id = c.organisation_id
       AND product_id = r.product_id AND location_id = c.from_location AND batch_id IS NOT DISTINCT FROM r.batch_id;
    IF r.batch_id IS NULL AND v_have < r.need AND EXISTS (SELECT 1 FROM stock_balance WHERE tenant_id = c.tenant_id AND product_id = r.product_id AND location_id = c.from_location AND balance_qty > 0 AND batch_id IS NOT NULL) THEN
      RAISE EXCEPTION 'Choose the batch of "%"', r.name; END IF;
    IF v_have < r.need THEN RAISE EXCEPTION 'Not enough stock of "%" at %: % needed, % there', r.name, lo.name, trim_scale(r.need), trim_scale(v_have); END IF;
  END LOOP;

  -- licence, cash-only customer
  SELECT * INTO i FROM _sale_challan_issue(p_id);
  IF FOUND AND NOT COALESCE((c.approval_key = _sale_challan_key(p_id) OR (p_corrected AND has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']))) AND (i.level = 'HOLD' OR c.approval_level = 'BLOCK'), false) THEN
    IF p_corrected THEN RAISE EXCEPTION 'The corrected goods may not be delivered: %. Only a Super Admin or Branch Admin can make this correction on an approved challan.', i.reason; END IF;
    RAISE EXCEPTION '%: %. Save it as a draft; a Super Admin or Branch Admin can approve it%.', CASE i.level WHEN 'BLOCK' THEN 'Challan blocked' ELSE 'Challan on hold' END, i.reason,
      CASE i.level WHEN 'BLOCK' THEN ' with the reference of a written approval' ELSE '' END;
  END IF;

  UPDATE sale_challan_lines l SET unit_cost = x.cost, cost_value = round(l.qty * x.cost, 2)
    FROM (SELECT y.id, round(COALESCE(q.landing_cost_per_unit, q.purchase_rate, p.purchase_price, 0), 4) AS cost FROM sale_challan_lines y
            JOIN products p ON p.id = y.product_id LEFT JOIN batch_register q ON q.id = y.batch_id WHERE y.challan_id = p_id) x WHERE x.id = l.id;
  INSERT INTO stock_ledger (tenant_id, organisation_id, branch_id, movement_type, movement_date, product_id, batch_id, from_location_id, party_id, qty, unit_of_measure, rate_per_unit,
                            source_document_type, source_document_id, source_document_no, narration, created_by)
  SELECT c.tenant_id, c.organisation_id, c.branch_id, 'SALE', c.challan_date, l.product_id, l.batch_id, c.from_location, c.party_id, l.qty, l.unit_of_measure, l.unit_rate,
         'SALE_CHALLAN', p_id, c.challan_no, 'Delivered on challan ' || c.manual_no, auth.uid() FROM sale_challan_lines l WHERE l.challan_id = p_id ORDER BY l.line_no;
  SELECT SUM(cost_value) INTO v_cost FROM sale_challan_lines WHERE challan_id = p_id;
  IF v_cost > 0 THEN
    PERFORM _ensure_challan_account(c.tenant_id);
    v_jv := _create_posted_jv(c.tenant_id, c.organisation_id, c.branch_id, c.challan_date, 'JOURNAL', 'SALE_CHALLAN', p_id, 'Goods delivered on challan ' || c.manual_no || ' (' || c.challan_no || ')',
              jsonb_build_array(jsonb_build_object('code', '1025', 'debit', v_cost), jsonb_build_object('code', '1020', 'credit', v_cost)));
  END IF;
  UPDATE sale_challans SET status = 'POSTED', posted_at = now(), posted_by = auth.uid(), journal_voucher_id = v_jv WHERE id = p_id;

  PERFORM _sale_challan_order(p_id, 1);
  FOR r IN SELECT product_id, SUM(qty) AS q FROM sale_challan_lines WHERE challan_id = p_id GROUP BY 1 LOOP
    PERFORM _check_reservation_after_sale(c.organisation_id, r.product_id, c.from_location, r.q, (v_before->>r.product_id::text)::numeric);
  END LOOP;
END $$;

/** Takes a posted challan out of stock and accounts again (its voucher is cancelled by _entry_reverse). */
CREATE OR REPLACE FUNCTION public._sale_challan_reverse(p_id uuid, p_cancel boolean) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM _recount_batches(_drop_movements(p_id, 'SALE_CHALLAN'));
  PERFORM _sale_challan_order(p_id, -1);
  UPDATE sale_challan_lines SET cost_value = 0, unit_cost = 0 WHERE challan_id = p_id;
  UPDATE sale_challans SET status = CASE WHEN p_cancel THEN 'CANCELLED' ELSE 'DRAFT' END, journal_voucher_id = NULL WHERE id = p_id;
  RETURN '{"freed":0}';
END $$;

/** Saves a new challan; p_post = take the goods out of stock at once. All or nothing. Corrections go through amend_entry. */
CREATE OR REPLACE FUNCTION public.save_sale_challan(p_header jsonb, p_lines jsonb, p_post boolean DEFAULT false) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_tenant uuid := get_tenant_id(); v_org uuid := _my_org(); h sale_challans%ROWTYPE; v_id uuid := gen_random_uuid(); v_no text; v_date date;
BEGIN
  IF v_tenant IS NULL OR v_org IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT (has_permission('sales', 'create') OR has_permission('inventory', 'create')) THEN RAISE EXCEPTION 'You do not have permission to enter challans' USING ERRCODE = '42501'; END IF;
  h := jsonb_populate_record(NULL::sale_challans, p_header);
  v_date := h.challan_date;
  IF v_date IS NULL THEN RAISE EXCEPTION 'Enter the delivery date'; END IF;
  IF v_date > ist_today() THEN RAISE EXCEPTION 'The delivery date cannot be in the future'; END IF;
  IF NOT EXISTS (SELECT 1 FROM parties WHERE id = h.party_id AND tenant_id = v_tenant) THEN RAISE EXCEPTION 'Choose the party'; END IF;
  IF NOT EXISTS (SELECT 1 FROM locations WHERE id = h.from_location AND tenant_id = v_tenant AND organisation_id = v_org) THEN RAISE EXCEPTION 'Choose the location the goods left from'; END IF;
  IF h.so_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM sales_orders WHERE id = h.so_id AND tenant_id = v_tenant AND organisation_id = v_org) THEN RAISE EXCEPTION 'Sales order not found'; END IF;
  IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'Add at least one item'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_populate_recordset(NULL::sale_challan_lines, p_lines) l LEFT JOIN products p ON p.id = l.product_id AND p.tenant_id = v_tenant AND p.organisation_id = v_org WHERE p.id IS NULL) THEN
    RAISE EXCEPTION 'Choose the product of every item'; END IF;

  v_no := _next_doc_number(v_tenant, v_org, 'SCH', v_date, 'sale_challans', 'challan_no', 'challan_date', 'SCH');
  INSERT INTO sale_challans (id, tenant_id, organisation_id, branch_id, challan_no, book_no, manual_no, fy, challan_date, party_id, from_location, so_id, delivery_address, vehicle_number,
                             driver_name, eway_bill_number, received_by, narration, created_by)
  VALUES (v_id, v_tenant, v_org, (SELECT branch_id FROM user_roles WHERE user_id = auth.uid() AND organisation_id = v_org ORDER BY created_at LIMIT 1), v_no, h.book_no, h.manual_no, '', v_date,
          h.party_id, h.from_location, h.so_id, NULLIF(btrim(h.delivery_address), ''), h.vehicle_number, NULLIF(btrim(h.driver_name), ''), NULLIF(btrim(h.eway_bill_number), ''),
          NULLIF(btrim(h.received_by), ''), NULLIF(btrim(h.narration), ''), auth.uid());
  INSERT INTO sale_challan_lines (tenant_id, challan_id, line_no, so_line_id, product_id, batch_id, qty, unit_of_measure, unit_rate, remarks)
  SELECT v_tenant, v_id, x.n, l.so_line_id, l.product_id, l.batch_id, l.qty, COALESCE(NULLIF(btrim(l.unit_of_measure), ''), p.unit_of_measure), COALESCE(l.unit_rate, 0), NULLIF(btrim(l.remarks), '')
    FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(v, n) CROSS JOIN LATERAL jsonb_populate_record(NULL::sale_challan_lines, x.v) l JOIN products p ON p.id = l.product_id;
  IF p_post THEN PERFORM _post_sale_challan(v_id); END IF;
  RETURN jsonb_build_object('id', v_id, 'number', v_no);
END $$;

CREATE OR REPLACE FUNCTION public.post_sale_challan(p_id uuid) RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM _post_sale_challan(p_id);
  RETURN (SELECT challan_no FROM sale_challans WHERE id = p_id);
END $$;

/** An admin lets goods go that are on hold or blocked. It counts for this party, these goods and these quantities. */
CREATE OR REPLACE FUNCTION public.approve_sale_challan(p_id uuid, p_reason text, p_ref text DEFAULT NULL) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c sale_challans%ROWTYPE; i record;
BEGIN
  IF NOT has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve this' USING ERRCODE = '42501'; END IF;
  SELECT * INTO c FROM sale_challans WHERE id = p_id AND tenant_id = get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Challan not found'; END IF;
  IF c.status <> 'DRAFT' THEN RAISE EXCEPTION 'Challan % is already %', c.challan_no, lower(c.status); END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Write the reason in at least 10 characters'; END IF;
  SELECT * INTO i FROM _sale_challan_issue(p_id);
  IF NOT FOUND THEN RAISE EXCEPTION 'Challan % needs no approval', c.challan_no; END IF;
  IF i.level = 'BLOCK' AND length(btrim(COALESCE(p_ref, ''))) < 3 THEN RAISE EXCEPTION 'A blocked sale needs the reference of the written approval'; END IF;
  UPDATE sale_challans SET approval_level = i.level, approval_reason = btrim(p_reason), approval_ref = NULLIF(btrim(p_ref), ''), approval_key = _sale_challan_key(p_id),
         approved_by = auth.uid(), approved_at = now() WHERE id = p_id;
END $$;

-- ─── 6. Goods that come back before they are invoiced ─────────
CREATE OR REPLACE FUNCTION public._challan_share(p_line uuid, p_qty numeric) RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  -- the last units take whatever cost is left, so that 1025 ends at exactly nothing
  SELECT CASE WHEN v.pending_qty = p_qty THEN v.pending_cost ELSE LEAST(v.pending_cost, round(p_qty * l.unit_cost, 2)) END
    FROM vw_sale_challan_lines v JOIN sale_challan_lines l ON l.id = v.id WHERE v.id = p_line $$;

CREATE OR REPLACE FUNCTION public.return_challan_goods(p_challan uuid, p_date date, p_location uuid, p_reason text, p_lines jsonb) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c sale_challans%ROWTYPE; lo locations%ROWTYPE; l sale_challan_lines%ROWTYPE; r record; v_pend numeric; v_val numeric; v_id uuid; v_jv uuid; n integer := 0;
BEGIN
  IF NOT (has_permission('sales', 'post') OR has_permission('inventory', 'post')) THEN RAISE EXCEPTION 'You do not have permission to take goods back into stock' USING ERRCODE = '42501'; END IF;
  SELECT * INTO c FROM sale_challans WHERE id = p_challan AND tenant_id = get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Challan not found'; END IF;
  IF c.status <> 'POSTED' THEN RAISE EXCEPTION 'Challan % is %', c.challan_no, lower(c.status); END IF;
  IF p_date IS NULL OR p_date < c.challan_date OR p_date > ist_today() THEN RAISE EXCEPTION 'The return date must be between the delivery (%) and today', to_char(c.challan_date, 'DD-MM-YYYY'); END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Write why the goods came back (at least 5 letters)'; END IF;
  SELECT * INTO lo FROM locations WHERE id = p_location AND tenant_id = c.tenant_id AND organisation_id = c.organisation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose where the goods were put'; END IF;
  IF lo.location_type::text = 'IN_TRANSIT' OR is_cf_location_type(lo.location_type::text, lo.ownership::text) THEN RAISE EXCEPTION 'Goods cannot come back to "%"', lo.name; END IF;
  FOR r IN SELECT _audit_uuid(e->>'line_id') AS id, SUM((e->>'qty')::numeric) AS qty FROM jsonb_array_elements(COALESCE(p_lines, '[]')) e WHERE COALESCE((e->>'qty')::numeric, 0) <> 0 GROUP BY 1 LOOP
    SELECT * INTO l FROM sale_challan_lines WHERE id = r.id AND challan_id = p_challan FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'An item does not belong to this challan'; END IF;
    SELECT pending_qty INTO v_pend FROM vw_sale_challan_lines WHERE id = l.id;
    IF r.qty < 0 OR r.qty > v_pend THEN RAISE EXCEPTION 'Item %: % cannot come back, only % is neither invoiced nor returned. For invoiced goods use Sales Returns.', l.line_no, trim_scale(r.qty), trim_scale(v_pend); END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || c.tenant_id::text || ':' || l.product_id::text, 0));
    v_val := _challan_share(l.id, r.qty); v_id := gen_random_uuid(); v_jv := NULL;
    INSERT INTO stock_ledger (tenant_id, organisation_id, branch_id, movement_type, movement_date, product_id, batch_id, to_location_id, party_id, qty, unit_of_measure, rate_per_unit,
                              source_document_type, source_document_id, source_document_no, narration, created_by)
    VALUES (c.tenant_id, c.organisation_id, c.branch_id, 'RETURN_FROM_SALE', p_date, l.product_id, l.batch_id, p_location, c.party_id, r.qty, l.unit_of_measure, l.unit_cost,
            'SALE_CHALLAN_RETURN', v_id, c.challan_no, 'Came back from challan ' || c.manual_no || ': ' || btrim(p_reason), auth.uid());
    IF v_val > 0 THEN
      v_jv := _create_posted_jv(c.tenant_id, c.organisation_id, c.branch_id, p_date, 'JOURNAL', 'SALE_CHALLAN_RETURN', v_id, 'Goods back from challan ' || c.manual_no || ' (' || c.challan_no || ')',
                jsonb_build_array(jsonb_build_object('code', '1020', 'debit', v_val), jsonb_build_object('code', '1025', 'credit', v_val)));
    END IF;
    INSERT INTO sale_challan_returns (id, tenant_id, organisation_id, challan_id, challan_line_id, return_date, location_id, qty, value, reason, journal_voucher_id, created_by)
    VALUES (v_id, c.tenant_id, c.organisation_id, p_challan, l.id, p_date, p_location, r.qty, v_val, btrim(p_reason), v_jv, auth.uid());
    n := n + 1;
  END LOOP;
  IF n = 0 THEN RAISE EXCEPTION 'Enter the quantity that came back'; END IF;
  RETURN n;
END $$;

/** A return entered by mistake: the goods are with the customer again. */
CREATE OR REPLACE FUNCTION public.cancel_challan_return(p_id uuid, p_reason text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r sale_challan_returns%ROWTYPE; v_no text;
BEGIN
  PERFORM require_entry_right('sale_challans', 'cancel');
  SELECT * INTO r FROM sale_challan_returns WHERE id = p_id AND tenant_id = get_tenant_id() FOR UPDATE;
  IF NOT FOUND OR r.cancelled_at IS NOT NULL THEN RAISE EXCEPTION 'Return not found or already cancelled'; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Write the reason for cancelling (at least 5 letters)'; END IF;
  SELECT challan_no INTO v_no FROM sale_challans WHERE id = r.challan_id FOR UPDATE;
  PERFORM assert_period_not_locked(r.tenant_id, r.organisation_id, r.return_date);
  IF r.journal_voucher_id IS NOT NULL THEN PERFORM _cancel_voucher(r.journal_voucher_id, 'Return on ' || v_no || ' cancelled: ' || btrim(p_reason)); END IF;
  PERFORM _recount_batches(_drop_movements(p_id, 'SALE_CHALLAN_RETURN'));
  PERFORM _check_loose_stock(ARRAY(SELECT product_id FROM sale_challan_lines WHERE id = r.challan_line_id));
  UPDATE sale_challan_returns SET cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = btrim(p_reason) WHERE id = p_id;
END $$;

-- ─── 7. The invoice for delivered goods ───────────────────────
CREATE OR REPLACE FUNCTION public.require_challan_lines(p_invoice_id uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE inv sales_invoices%ROWTYPE; r record; v_pend numeric;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = get_tenant_id();
  IF NOT FOUND OR NOT EXISTS (SELECT 1 FROM sales_invoice_lines WHERE invoice_id = p_invoice_id AND challan_line_id IS NOT NULL) THEN RETURN; END IF;
  IF inv.is_counter_memo THEN RAISE EXCEPTION 'A counter memo cannot bill goods delivered on a challan: make a tax invoice'; END IF;
  IF inv.reinvoice_of_request_id IS NOT NULL THEN RAISE EXCEPTION 'A fresh invoice for returned goods cannot bill a challan as well'; END IF;
  -- the challans are locked first: nobody bills, returns or cancels them meanwhile
  PERFORM 1 FROM sale_challans WHERE id IN (SELECT c.challan_id FROM sales_invoice_lines l JOIN sale_challan_lines c ON c.id = l.challan_line_id WHERE l.invoice_id = p_invoice_id) ORDER BY id FOR UPDATE;
  FOR r IN SELECT l.line_no, l.product_id, l.batch_id, COALESCE(l.location_id, inv.from_location) AS loc, l.so_line_id, l.unit_of_measure AS uom, x.product_id AS c_product, x.batch_id AS c_batch, x.unit_of_measure AS c_uom,
                  c.challan_no, c.manual_no, c.status, c.party_id, c.challan_date, c.from_location, c.organisation_id AS org
             FROM sales_invoice_lines l JOIN sale_challan_lines x ON x.id = l.challan_line_id JOIN sale_challans c ON c.id = x.challan_id WHERE l.invoice_id = p_invoice_id LOOP
    IF r.org <> inv.organisation_id THEN RAISE EXCEPTION 'Line %: challan not found', r.line_no; END IF;
    IF r.status <> 'POSTED' THEN RAISE EXCEPTION 'Line %: challan % is %', r.line_no, r.challan_no, lower(r.status); END IF;
    IF r.party_id IS DISTINCT FROM inv.customer_id THEN RAISE EXCEPTION 'Line %: challan % was delivered to another party', r.line_no, r.challan_no; END IF;
    IF r.challan_date > inv.invoice_date THEN RAISE EXCEPTION 'Line %: challan % is dated %, after the invoice', r.line_no, r.challan_no, to_char(r.challan_date, 'DD-MM-YYYY'); END IF;
    IF r.product_id <> r.c_product OR r.batch_id IS DISTINCT FROM r.c_batch OR r.uom <> r.c_uom THEN RAISE EXCEPTION 'Line %: product, batch and unit must be those delivered on challan %', r.line_no, r.challan_no; END IF;
    IF r.loc <> r.from_location THEN RAISE EXCEPTION 'Line %: the goods of challan % left from another location', r.line_no, r.challan_no; END IF;
    IF r.so_line_id IS NOT NULL THEN RAISE EXCEPTION 'Line %: the order was already updated by challan %, so the line is not linked to it again', r.line_no, r.challan_no; END IF;
  END LOOP;
  FOR r IN SELECT l.challan_line_id AS id, min(l.line_no) AS line_no, SUM(l.qty + COALESCE(l.free_qty, 0)) AS qty FROM sales_invoice_lines l WHERE l.invoice_id = p_invoice_id AND l.challan_line_id IS NOT NULL GROUP BY 1 LOOP
    SELECT pending_qty INTO v_pend FROM vw_sale_challan_lines WHERE id = r.id;
    IF r.qty > v_pend THEN RAISE EXCEPTION 'Line %: % is more than the % of the challan still to be invoiced', r.line_no, trim_scale(r.qty), trim_scale(v_pend); END IF;
  END LOOP;
END $$;

/** Marks the challan lines as billed; returns the voucher lines cost of goods sold / 1025. */
CREATE OR REPLACE FUNCTION public._bill_challan_lines(p_invoice_id uuid) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r record; v numeric; v_out jsonb := '[]';
BEGIN
  FOR r IN SELECT l.id, l.tenant_id, l.challan_line_id, l.qty + COALESCE(l.free_qty, 0) AS q, (SELECT cogs_code FROM _category_accounts(p.category)) AS code
             FROM sales_invoice_lines l JOIN products p ON p.id = l.product_id WHERE l.invoice_id = p_invoice_id AND l.challan_line_id IS NOT NULL ORDER BY l.line_no LOOP
    v := _challan_share(r.challan_line_id, r.q);
    INSERT INTO sale_challan_billing (invoice_line_id, tenant_id, invoice_id, challan_line_id, qty, value) VALUES (r.id, r.tenant_id, p_invoice_id, r.challan_line_id, r.q, v);
    v_out := v_out || jsonb_build_object('code', r.code, 'debit', v) || jsonb_build_object('code', '1025', 'credit', v);
  END LOOP;
  RETURN v_out;
END $$;

/** Changes one line of an existing function; stops the migration when that line is not there exactly once. */
CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

-- goods that left on a challan: no stock check, no second movement, cost out of 1025 instead of 1020
SELECT _patch_function('post_sales_invoice(uuid)', a, n) FROM (VALUES
  ($a$PERFORM public.require_sales_doc_rules(p_invoice_id);$a$, $n$PERFORM public.require_sales_doc_rules(p_invoice_id); PERFORM public.require_challan_lines(p_invoice_id);$n$),
  ($a$GROUP BY l.product_id, l.batch_id, COALESCE(l.location_id, v_inv.from_location), p.batch_required, p.name$a$,
   $n$AND l.challan_line_id IS NULL GROUP BY l.product_id, l.batch_id, COALESCE(l.location_id, v_inv.from_location), p.batch_required, p.name$n$),
  ($a$FROM sales_invoice_lines l WHERE l.invoice_id = p_invoice_id ORDER BY l.line_no;$a$, $n$FROM sales_invoice_lines l WHERE l.invoice_id = p_invoice_id AND l.challan_line_id IS NULL ORDER BY l.line_no;$n$),
  ($a$SUM((l.qty + COALESCE(l.free_qty,0)) *$a$, $n$SUM((CASE WHEN l.challan_line_id IS NULL THEN l.qty + COALESCE(l.free_qty,0) ELSE 0 END) *$n$),
  ($a$v_jv := public._create_posted_jv(v_tenant, v_inv.organisation_id, v_inv.branch_id, v_inv.invoice_date,$a$,
   $n$v_lines := v_lines || public._bill_challan_lines(p_invoice_id);      -- goods delivered earlier on a challan (088)
  v_jv := public._create_posted_jv(v_tenant, v_inv.organisation_id, v_inv.branch_id, v_inv.invoice_date,$n$)) v(a, n);
-- the licence was checked on the day the goods were delivered
SELECT _patch_function('require_sale_eligibility(uuid)', $a$FROM sales_invoice_lines WHERE invoice_id = p_invoice_id LOOP$a$, $n$FROM sales_invoice_lines WHERE invoice_id = p_invoice_id AND challan_line_id IS NULL LOOP$n$);
SELECT _patch_function('trg_si_after_post()', $a$FROM sales_invoice_lines l WHERE l.invoice_id = NEW.id GROUP BY 1, 2 LOOP$a$, $n$FROM sales_invoice_lines l WHERE l.invoice_id = NEW.id AND l.challan_line_id IS NULL GROUP BY 1, 2 LOOP$n$);
SELECT _patch_function('run_agri_reconciliation(uuid,date,date,uuid,uuid)', $a$' but GST sales registers show ' || l.gst_sales_qty$a$,
                       $n$' but GST sales registers show ' || l.gst_sales_qty || ' (goods on a challan awaiting their invoice show up here)'$n$);

-- ─── 8. Edit / cancel / delete by rights ──────────────────────
SELECT _patch_function('_entry_types()', $a$'delivery_challans','gate_passes'$a$, $n$'sale_challans','delivery_challans','gate_passes'$n$);
SELECT _patch_function('_entry_cfg(text)', a, n) FROM (VALUES
  ($a$"l":["so_line_id","location_id",$a$, $n$"l":["so_line_id","challan_line_id","location_id",$n$),
  ($a$WHEN 'delivery_challans' THEN$a$, $n$WHEN 'sale_challans' THEN '{"num":"challan_no","date":"challan_date","lines":"sale_challan_lines","fk":"challan_id","edit":true,"name":"Challan",
      "h":["challan_date","book_no","manual_no","party_id","from_location","so_id","delivery_address","vehicle_number","driver_name","eway_bill_number","received_by","narration"],
      "light":["book_no","manual_no","delivery_address","vehicle_number","driver_name","eway_bill_number","received_by","narration"],
      "l":["so_line_id","product_id","batch_id","qty","unit_of_measure","unit_rate","remarks"]}'::jsonb
    WHEN 'delivery_challans' THEN$n$)) v(a, n);
SELECT _patch_function('_entry_reverse(text,uuid,boolean,text)', a, n) FROM (VALUES
  ($a$IF p_type = 'sales_invoices' THEN$a$, $n$IF p_type = 'sale_challans' THEN RETURN _sale_challan_reverse(p_id, p_cancel); END IF;
  IF p_type = 'sales_invoices' THEN$n$),
  ($a$v_batches := _drop_movements(p_id, 'SALES_INVOICE');$a$, $n$DELETE FROM sale_challan_billing WHERE invoice_id = p_id;      -- the goods wait for an invoice again
    v_batches := _drop_movements(p_id, 'SALES_INVOICE');$n$)) v(a, n);
SELECT _patch_function('amend_entry(text,uuid,jsonb,jsonb,text,timestamptz,text)', a, n) FROM (VALUES
  ($a$ELSIF p_type IN ('sales_invoices', 'purchase_invoices',$a$, $n$ELSIF p_type IN ('sale_challans', 'sales_invoices', 'purchase_invoices',$n$),
  ($a$ELSIF p_type = 'journal_vouchers' THEN$a$, $n$ELSIF p_type = 'sale_challans' THEN
      PERFORM _post_sale_challan(p_id, true);

    ELSIF p_type = 'journal_vouchers' THEN$n$)) v(a, n);
SELECT _patch_function('cancel_entry(text,uuid,text)', $a$AND p_type IN ('sales_invoices', 'purchase_invoices',$a$, $n$AND p_type IN ('sale_challans', 'sales_invoices', 'purchase_invoices',$n$);
SELECT _patch_function('_entry_blocker(text,uuid)', a, n) FROM (VALUES
  ($a$ELSIF p_type = 'purchase_invoices' THEN$a$, $n$ELSIF p_type = 'sale_challans' THEN
    SELECT s.invoice_number INTO v FROM sales_invoice_lines l JOIN sale_challan_lines x ON x.id = l.challan_line_id JOIN sales_invoices s ON s.id = l.invoice_id
     WHERE x.challan_id = p_id AND s.status::text <> 'CANCELLED' ORDER BY s.status::text DESC LIMIT 1;
    IF FOUND THEN RETURN format('invoice %s is made on it: cancel or delete that first', v); END IF;
    IF EXISTS (SELECT 1 FROM sale_challan_returns WHERE challan_id = p_id AND cancelled_at IS NULL) THEN RETURN 'goods of it already came back: cancel that return first'; END IF;
  ELSIF p_type = 'purchase_invoices' THEN$n$),
  ($a$IF EXISTS (SELECT 1 FROM sales_order_lines WHERE so_id = p_id AND (invoiced_qty > 0$a$,
   $n$SELECT c.challan_no INTO v FROM sale_challans c WHERE c.so_id = p_id AND c.status <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('goods of it were delivered on challan %s: cancel that first, or close the order', v); END IF;
    IF EXISTS (SELECT 1 FROM sales_order_lines WHERE so_id = p_id AND (invoiced_qty > 0$n$)) v(a, n);

-- ─── 9. Audit log, checklist ──────────────────────────────────
SELECT _patch_function('_audit_label(text,jsonb,boolean,integer)', $a$WHEN 'stock_transfers'    THEN j->>'transfer_no'$a$,
  $n$WHEN 'sale_challans'      THEN concat_ws(' / paper no. ', j->>'challan_no', concat_ws('-', j->>'book_no', j->>'manual_no'))
    WHEN 'stock_transfers'    THEN j->>'transfer_no'$n$);
SELECT _patch_function('_audit_parent(text)', $a$WHEN 'stock_transfer_items'       THEN$a$, $n$WHEN 'sale_challan_lines'         THEN ARRAY['sale_challans', 'challan_id']
    WHEN 'sale_challan_returns'       THEN ARRAY['sale_challans', 'challan_id']
    WHEN 'stock_transfer_items'       THEN$n$);
SELECT _patch_function('_audit_derived(text)', $a$'qty_before', 'voided_at'$a$, $n$'approval_key', 'fy', 'unit_cost', 'cost_value', 'qty_before', 'voided_at'$n$);
SELECT _patch_function('attach_audit_log()', $a$'credit_excess', 'stock_ledger'$a$, $n$'credit_excess', 'sale_challan_billing', 'stock_ledger'$n$);
SELECT _patch_function('rpt_daily_checklist()', $a$  UNION ALL SELECT 'CREDIT_HOLDS',$a$, $n$  UNION ALL SELECT 'CHALLANS_TO_INVOICE', count(*), min(challan_date) FROM vw_sale_challans
             WHERE organisation_id = (SELECT id FROM org) AND status = 'POSTED' AND pending_qty > 0
  UNION ALL SELECT 'DRAFT_CHALLANS', count(*), min(challan_date) FROM sale_challans
             WHERE organisation_id = (SELECT id FROM org) AND status = 'DRAFT'
  UNION ALL SELECT 'CREDIT_HOLDS',$n$);
DROP FUNCTION public._patch_function(regprocedure, text, text);

DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['_ensure_challan_account(uuid)', '_sale_challan_key(uuid)', '_sale_challan_issue(uuid)', '_sale_challan_order(uuid,integer)', '_post_sale_challan(uuid,boolean)', '_sale_challan_reverse(uuid,boolean)',
                           '_challan_share(uuid,numeric)', '_bill_challan_lines(uuid)', 'require_challan_lines(uuid)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon, authenticated';
  END LOOP;
  FOREACH f IN ARRAY ARRAY['save_sale_challan(jsonb,jsonb,boolean)', 'post_sale_challan(uuid)', 'approve_sale_challan(uuid,text,text)', 'return_challan_goods(uuid,date,uuid,text,jsonb)', 'cancel_challan_return(uuid,text)',
                           'set_challan_invoice_days(integer)', 'rpt_challan_book_gaps()', 'challan_invoice_days(uuid)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || f || ' TO authenticated';
  END LOOP;
END $$;

SELECT attach_readonly_guard();
SELECT attach_audit_log() AS tables_recorded;
NOTIFY pgrst, 'reload schema';
