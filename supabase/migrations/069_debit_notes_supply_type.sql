-- ============================================================
-- Migration 069: Purchase returns / debit notes, and the interstate check on sales invoices
--
-- 1. Purchase returns (debit notes to the supplier). The purchase_returns tables (022) existed with no way to
--    post them. Now:
--      * users create DRAFT returns only (and may cancel a draft); post_purchase_return() is the only way to POST.
--      * a return is always against one POSTED purchase invoice of the same supplier, line by line.
--      * goods_returned = true : stock leaves the chosen location (same batch the invoice brought in, stock checked),
--                                movement RETURN_TO_SUPPLIER, valued at the batch's landing cost.
--        goods_returned = false: value-only debit note (rate difference, short supply billed, quality rebate):
--                                no stock movement; the value reduces cost of goods sold.
--      * journal (voucher type DEBIT_NOTE, reference PURCHASE_RETURN):
--          DR 2001 Creditors (party = supplier)   total (or taxable only under reverse charge)
--          CR 4040/4041/4042 ITC                   GST reversed
--          CR 1020 Stock at batch cost (goods)  |  CR COGS by product category (value only)
--          difference between debit-note value and batch cost -> 3020 (as purchase posting does)
--          reverse charge: DR 2010/2011/2012 (the RCM liability on that value falls away)
--      * caps: returned qty per invoice line <= received + free qty; total of all debit notes <= invoice value.
--      * the purchase invoice's outstanding is reduced by the debit note (never below zero).
--      * financial period lock applies (return_date).
--    The GST purchase register shows posted debit notes as negative ITC (doc_type DEBIT_NOTE), so GSTR-3B
--    ITC keeps equalling the ITC ledger accounts. The Day Book labels them DEBIT_NOTE.
--
-- 2. Supply type on sales invoices. is_interstate was a free tick. post_sales_invoice now refuses an invoice
--    whose GST heads contradict the tick (IGST on an intrastate invoice, CGST/SGST on an interstate one) or
--    whose tick contradicts the states: place of supply (explicit, else the buyer's GSTIN state, else the
--    buyer's state code) vs the company's state (organisations.state_code, else its GSTIN). When either
--    state is unknown only the head check applies.
-- ============================================================

-- ─── 1a. Columns ──────────────────────────────────────────────
ALTER TABLE purchase_returns
  ADD COLUMN IF NOT EXISTS goods_returned      boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS supplier_gstin      text,
  ADD COLUMN IF NOT EXISTS narration           text,
  ADD COLUMN IF NOT EXISTS journal_voucher_id  uuid REFERENCES journal_vouchers(id),
  ADD COLUMN IF NOT EXISTS posted_by           uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS updated_by          uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS cancelled_at        timestamptz;

ALTER TABLE purchase_return_lines
  ADD COLUMN IF NOT EXISTS hsn_code              text,
  ADD COLUMN IF NOT EXISTS cgst_amount           numeric(15,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS sgst_amount           numeric(15,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS igst_amount           numeric(15,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS landing_cost_per_unit numeric(15,4);

DO $$ BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pr_status_check') THEN
    ALTER TABLE purchase_returns ADD CONSTRAINT pr_status_check CHECK (status IN ('DRAFT', 'POSTED', 'CANCELLED'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'pr_type_check') THEN
    ALTER TABLE purchase_returns ADD CONSTRAINT pr_type_check
      CHECK (return_type IN ('QUALITY', 'EXCESS', 'WRONG_GOODS', 'DAMAGED', 'EXPIRED', 'RATE_DIFFERENCE', 'OTHER'));
  END IF;
END $$;

CREATE INDEX IF NOT EXISTS idx_prl_invoice_line ON purchase_return_lines(invoice_line_id);

-- ─── 1b. Users write drafts only ──────────────────────────────
DROP POLICY IF EXISTS pr_tenant_insert  ON purchase_returns;
DROP POLICY IF EXISTS pr_draft_update   ON purchase_returns;
DROP POLICY IF EXISTS prl_tenant_insert ON purchase_return_lines;
CREATE POLICY pr_tenant_insert ON purchase_returns FOR INSERT
  WITH CHECK (tenant_id = public.get_tenant_id() AND status = 'DRAFT');
CREATE POLICY pr_draft_update ON purchase_returns FOR UPDATE
  USING (tenant_id = public.get_tenant_id() AND status = 'DRAFT')
  WITH CHECK (tenant_id = public.get_tenant_id() AND status IN ('DRAFT', 'CANCELLED'));
CREATE POLICY prl_tenant_insert ON purchase_return_lines FOR INSERT
  WITH CHECK (tenant_id = public.get_tenant_id()
              AND EXISTS (SELECT 1 FROM purchase_returns h WHERE h.id = return_id AND h.status = 'DRAFT'));
-- users never set the posting columns
REVOKE UPDATE ON purchase_returns FROM authenticated;
GRANT UPDATE (return_date, debit_note_number, return_from_location, return_reason, return_type, goods_returned,
              narration, status, cancelled_at, updated_at, updated_by) ON purchase_returns TO authenticated;
REVOKE UPDATE ON purchase_return_lines FROM authenticated;

DROP TRIGGER IF EXISTS enforce_period_lock ON purchase_returns;
CREATE TRIGGER enforce_period_lock BEFORE INSERT OR UPDATE ON purchase_returns
  FOR EACH ROW EXECUTE FUNCTION public.trg_enforce_period_lock('return_date');

-- ─── 1c. Posting ──────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.post_purchase_return(p_return_id uuid)
RETURNS purchase_returns
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public AS $$
DECLARE
  v_tenant  uuid := public.get_tenant_id();
  pr        purchase_returns%ROWTYPE;
  inv       purchase_invoices%ROWTYPE;
  l         record;
  v_have    numeric;
  v_prior   numeric;
  v_max     numeric;
  v_chk     numeric(18,2);
  v_cgst    numeric(18,2);
  v_sgst    numeric(18,2);
  v_igst    numeric(18,2);
  v_gst     numeric(18,2);
  v_cost    numeric(18,2) := 0;
  v_sup     numeric(18,2);
  v_apply   numeric(18,2);
  v_diff    numeric(18,2);
  v_lines   jsonb := '[]'::jsonb;
  v_jv      uuid;
BEGIN
  PERFORM public.require_permission('purchases', 'post');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;

  SELECT * INTO pr FROM purchase_returns WHERE id = p_return_id AND tenant_id = v_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Debit note not found'; END IF;
  IF pr.status <> 'DRAFT' THEN RAISE EXCEPTION 'Only DRAFT debit notes can be posted (status: %)', pr.status; END IF;

  SELECT * INTO inv FROM purchase_invoices WHERE id = pr.original_invoice_id AND tenant_id = v_tenant FOR UPDATE;
  IF NOT FOUND OR inv.status <> 'POSTED' THEN RAISE EXCEPTION 'The purchase invoice must be POSTED'; END IF;
  IF inv.supplier_id <> pr.supplier_id THEN RAISE EXCEPTION 'The debit note supplier differs from the invoice supplier'; END IF;
  IF pr.return_date < inv.invoice_date THEN RAISE EXCEPTION 'A debit note cannot be dated before its invoice (%)', inv.invoice_date; END IF;
  IF NOT EXISTS (SELECT 1 FROM purchase_return_lines WHERE return_id = p_return_id) THEN
    RAISE EXCEPTION 'Debit note has no lines';
  END IF;
  IF btrim(COALESCE(pr.return_reason, '')) = '' THEN RAISE EXCEPTION 'A reason is required'; END IF;

  -- every line belongs to the invoice and to its product
  IF EXISTS (SELECT 1 FROM purchase_return_lines rl
               LEFT JOIN purchase_invoice_lines il ON il.id = rl.invoice_line_id AND il.invoice_id = inv.id
              WHERE rl.return_id = p_return_id AND (il.id IS NULL OR il.product_id <> rl.product_id)) THEN
    RAISE EXCEPTION 'Every debit note line must be a line of purchase invoice %', inv.invoice_number;
  END IF;

  -- header = lines, heads consistent with the invoice
  SELECT round(SUM(taxable_amount), 2), round(SUM(cgst_amount), 2), round(SUM(sgst_amount), 2), round(SUM(igst_amount), 2)
    INTO v_chk, v_cgst, v_sgst, v_igst FROM purchase_return_lines WHERE return_id = p_return_id;
  IF abs(v_chk - pr.taxable_amount) > 0.01 OR abs(v_cgst - pr.cgst_amount) > 0.01
     OR abs(v_sgst - pr.sgst_amount) > 0.01 OR abs(v_igst - pr.igst_amount) > 0.01 THEN
    RAISE EXCEPTION 'Debit note totals do not match its lines';
  END IF;
  v_gst := pr.cgst_amount + pr.sgst_amount + pr.igst_amount;
  IF abs(pr.total_amount - (pr.taxable_amount + v_gst)) > 0.01 THEN
    RAISE EXCEPTION 'Debit note total % is not taxable % + GST %', pr.total_amount, pr.taxable_amount, v_gst;
  END IF;
  IF pr.total_amount <= 0 THEN RAISE EXCEPTION 'Debit note value must be more than zero'; END IF;
  IF COALESCE(inv.is_interstate, false) AND (pr.cgst_amount <> 0 OR pr.sgst_amount <> 0) THEN
    RAISE EXCEPTION 'The invoice is interstate: the debit note can only carry IGST';
  END IF;
  IF NOT COALESCE(inv.is_interstate, false) AND pr.igst_amount <> 0 THEN
    RAISE EXCEPTION 'The invoice is intrastate: the debit note can only carry CGST + SGST';
  END IF;

  -- value cap over all debit notes of the invoice
  SELECT COALESCE(SUM(total_amount), 0) INTO v_prior FROM purchase_returns
   WHERE original_invoice_id = inv.id AND status = 'POSTED' AND tenant_id = v_tenant;
  IF v_prior + pr.total_amount > inv.net_payable + 0.01 THEN
    RAISE EXCEPTION 'Debit notes (% already + % this) would exceed the invoice value %', v_prior, pr.total_amount, inv.net_payable;
  END IF;

  IF pr.goods_returned THEN
    IF pr.return_from_location IS NULL THEN RAISE EXCEPTION 'Choose the location the goods go back from'; END IF;
    IF NOT EXISTS (SELECT 1 FROM locations WHERE id = pr.return_from_location AND tenant_id = v_tenant
                    AND organisation_id = pr.organisation_id) THEN
      RAISE EXCEPTION 'Return location not found';
    END IF;

    -- the batch is the one the invoice line brought in
    UPDATE purchase_return_lines rl SET batch_id = il.batch_id
      FROM purchase_invoice_lines il
     WHERE rl.return_id = p_return_id AND il.id = rl.invoice_line_id AND rl.batch_id IS NULL;
    IF EXISTS (SELECT 1 FROM purchase_return_lines rl JOIN purchase_invoice_lines il ON il.id = rl.invoice_line_id
                WHERE rl.return_id = p_return_id AND rl.batch_id IS DISTINCT FROM il.batch_id) THEN
      RAISE EXCEPTION 'Goods go back from the batch the invoice brought in';
    END IF;

    FOR l IN
      SELECT rl.invoice_line_id, rl.product_id, rl.batch_id, p.name AS product_name,
             SUM(rl.return_qty) AS qty,
             MAX(il.received_qty + COALESCE(il.free_qty, 0)) AS bought
        FROM purchase_return_lines rl
        JOIN purchase_invoice_lines il ON il.id = rl.invoice_line_id
        JOIN products p ON p.id = rl.product_id
       WHERE rl.return_id = p_return_id
       GROUP BY rl.invoice_line_id, rl.product_id, rl.batch_id, p.name
       ORDER BY rl.product_id
    LOOP
      PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || v_tenant::text || ':' || l.product_id::text, 0));
      SELECT COALESCE(SUM(x.return_qty), 0) INTO v_max
        FROM purchase_return_lines x JOIN purchase_returns h ON h.id = x.return_id
       WHERE x.invoice_line_id = l.invoice_line_id AND h.status = 'POSTED' AND h.goods_returned AND h.tenant_id = v_tenant;
      IF v_max + l.qty > l.bought THEN
        RAISE EXCEPTION 'Returning % of "%" but only % were bought on the invoice and % already returned',
          trim_scale(l.qty), l.product_name, trim_scale(l.bought), trim_scale(v_max);
      END IF;
      SELECT COALESCE(SUM(balance_qty), 0) INTO v_have FROM stock_balance
       WHERE tenant_id = v_tenant AND organisation_id = pr.organisation_id
         AND product_id = l.product_id AND location_id = pr.return_from_location
         AND batch_id IS NOT DISTINCT FROM l.batch_id;
      IF v_have < l.qty THEN
        RAISE EXCEPTION 'Insufficient stock of "%" to return: need %, available % at that location', l.product_name, trim_scale(l.qty), trim_scale(v_have);
      END IF;
    END LOOP;

    UPDATE purchase_return_lines rl
       SET landing_cost_per_unit = COALESCE(b.landing_cost_per_unit, b.purchase_rate, il.landing_cost_per_unit, il.unit_price, 0)
      FROM purchase_invoice_lines il
      LEFT JOIN batch_register b ON b.id = il.batch_id
     WHERE rl.return_id = p_return_id AND il.id = rl.invoice_line_id;

    INSERT INTO stock_ledger (
      tenant_id, organisation_id, branch_id, movement_type, movement_date, product_id, batch_id,
      from_location_id, party_id, qty, unit_of_measure, rate_per_unit, gst_rate, gst_amount,
      source_document_type, source_document_id, source_document_no, narration, created_by)
    SELECT v_tenant, pr.organisation_id, pr.branch_id, 'RETURN_TO_SUPPLIER', pr.return_date, rl.product_id, rl.batch_id,
           pr.return_from_location, pr.supplier_id, rl.return_qty, rl.unit_of_measure, rl.landing_cost_per_unit, rl.gst_rate,
           rl.cgst_amount + rl.sgst_amount + rl.igst_amount,
           'PURCHASE_RETURN', p_return_id, pr.return_number, 'Purchase return - ' || pr.return_number, auth.uid()
      FROM purchase_return_lines rl WHERE rl.return_id = p_return_id;

    SELECT COALESCE(SUM(round(return_qty * landing_cost_per_unit, 2)), 0) INTO v_cost
      FROM purchase_return_lines WHERE return_id = p_return_id;
    v_lines := v_lines || jsonb_build_object('code', '1020', 'credit', v_cost);
    v_diff := pr.taxable_amount - v_cost;
    IF v_diff > 0 THEN v_lines := v_lines || jsonb_build_object('code', '3020', 'credit', v_diff);
    ELSIF v_diff < 0 THEN v_lines := v_lines || jsonb_build_object('code', '3020', 'debit', -v_diff);
    END IF;
  ELSE
    -- value only: the purchase cost of those goods comes down
    FOR l IN
      SELECT (SELECT cogs_code FROM _category_accounts(p.category)) AS code, SUM(rl.taxable_amount) AS amt
        FROM purchase_return_lines rl JOIN products p ON p.id = rl.product_id
       WHERE rl.return_id = p_return_id GROUP BY 1
    LOOP
      v_lines := v_lines || jsonb_build_object('code', l.code, 'credit', l.amt);
    END LOOP;
  END IF;

  v_sup := CASE WHEN COALESCE(inv.is_reverse_charge, false) THEN pr.taxable_amount ELSE pr.total_amount END;
  v_lines := v_lines
    || jsonb_build_object('code', '2001', 'debit', v_sup, 'party', pr.supplier_id)
    || jsonb_build_object('code', '4040', 'credit', pr.cgst_amount)
    || jsonb_build_object('code', '4041', 'credit', pr.sgst_amount)
    || jsonb_build_object('code', '4042', 'credit', pr.igst_amount);
  IF COALESCE(inv.is_reverse_charge, false) THEN
    v_lines := v_lines
      || jsonb_build_object('code', '2010', 'debit', pr.cgst_amount)
      || jsonb_build_object('code', '2011', 'debit', pr.sgst_amount)
      || jsonb_build_object('code', '2012', 'debit', pr.igst_amount);
  END IF;

  v_jv := public._create_posted_jv(v_tenant, pr.organisation_id, pr.branch_id, pr.return_date,
            'DEBIT_NOTE', 'PURCHASE_RETURN', p_return_id, 'Debit note ' || pr.return_number || ' on ' || inv.invoice_number, v_lines);

  v_apply := LEAST(v_sup, GREATEST(inv.outstanding_amount, 0));
  IF v_apply > 0 THEN
    UPDATE purchase_invoices SET amount_paid = amount_paid + v_apply WHERE id = inv.id;
  END IF;

  UPDATE purchase_returns SET status = 'POSTED', posted_at = now(), posted_by = auth.uid(), updated_by = auth.uid(),
         journal_voucher_id = v_jv, supplier_gstin = COALESCE(supplier_gstin, inv.supplier_gstin)
   WHERE id = p_return_id RETURNING * INTO pr;
  RETURN pr;
END $$;

REVOKE ALL ON FUNCTION public.post_purchase_return(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.post_purchase_return(uuid) TO authenticated;

-- Returnable lines of a posted purchase invoice (for the debit-note form)
CREATE OR REPLACE VIEW vw_purchase_returnable_lines WITH (security_invoker = true) AS
SELECT il.id AS invoice_line_id, il.invoice_id, pi.organisation_id, pi.invoice_number, pi.received_at_location,
       il.line_no, il.product_id, p.name AS product_name, COALESCE(il.hsn_code, p.hsn_code) AS hsn_code,
       il.unit_of_measure, il.unit_price, il.gst_rate, il.batch_id, b.batch_number,
       il.received_qty + COALESCE(il.free_qty, 0) AS bought_qty,
       COALESCE((SELECT SUM(x.return_qty) FROM purchase_return_lines x JOIN purchase_returns h ON h.id = x.return_id
                  WHERE x.invoice_line_id = il.id AND h.status = 'POSTED' AND h.goods_returned), 0) AS returned_qty,
       COALESCE((SELECT SUM(x.taxable_amount) FROM purchase_return_lines x JOIN purchase_returns h ON h.id = x.return_id
                  WHERE x.invoice_line_id = il.id AND h.status = 'POSTED'), 0) AS debited_value,
       il.taxable_amount
  FROM purchase_invoice_lines il
  JOIN purchase_invoices pi ON pi.id = il.invoice_id AND pi.status = 'POSTED'
  JOIN products p ON p.id = il.product_id
  LEFT JOIN batch_register b ON b.id = il.batch_id;
GRANT SELECT ON vw_purchase_returnable_lines TO authenticated;

-- ─── 1d. GST purchase register + GSTR-3B (same as 068, plus debit notes) ──
DROP VIEW IF EXISTS vw_gstr3b_summary;
DROP VIEW IF EXISTS vw_gst_purchase_register;

CREATE VIEW vw_gst_purchase_register WITH (security_invoker = true) AS
SELECT
  pi.id,
  pi.organisation_id,
  pi.invoice_number,
  pi.invoice_date,
  to_char(pi.invoice_date, 'MMYYYY')  AS return_period,
  CASE WHEN pi.is_import THEN 'IMPORT' WHEN pi.is_reverse_charge THEN 'RCM' ELSE 'REGULAR' END AS invoice_type,
  pi.supplier_invoice_no,
  pi.status::text                     AS status,
  p.name                              AS supplier_name,
  pi.supplier_gstin,
  pi.place_of_supply,
  COALESCE(pi.is_interstate, false)   AS is_interstate,
  COALESCE(pi.is_reverse_charge, false) AS is_reverse_charge,
  COALESCE(pi.taxable_amount, 0)      AS taxable_amount,
  COALESCE(pi.cgst_amount, 0)         AS cgst_amount,
  COALESCE(pi.sgst_amount, 0)         AS sgst_amount,
  COALESCE(pi.igst_amount, 0)         AS igst_amount,
  COALESCE(pi.cess_amount, 0)         AS cess_amount,
  COALESCE(pi.cgst_amount, 0) + COALESCE(pi.sgst_amount, 0) + COALESCE(pi.igst_amount, 0) + COALESCE(pi.cess_amount, 0)
                                      AS total_gst_amount,
  COALESCE(pi.net_payable, 0)         AS total_payable,
  COALESCE(pi.cgst_amount, 0)         AS itc_cgst,
  COALESCE(pi.sgst_amount, 0)         AS itc_sgst,
  COALESCE(pi.igst_amount, 0)         AS itc_igst,
  COALESCE(pi.cess_amount, 0)         AS itc_cess,
  COALESCE(pi.cgst_amount, 0) + COALESCE(pi.sgst_amount, 0) + COALESCE(pi.igst_amount, 0) + COALESCE(pi.cess_amount, 0)
                                      AS total_itc_claimed,
  NULL::text                          AS itc_reversal_reason,
  pi.created_at,
  pi.posted_at,
  'PURCHASE_INVOICE'::text            AS doc_type
FROM purchase_invoices pi
LEFT JOIN parties p ON p.id = pi.supplier_id
WHERE pi.status = 'POSTED'

UNION ALL
-- our debit notes to suppliers (purchase returns / value debit notes): ITC reversed in the month of the note
SELECT
  r.id,
  r.organisation_id,
  r.return_number,
  r.return_date,
  to_char(r.return_date, 'MMYYYY'),
  CASE WHEN pi.is_import THEN 'IMPORT' WHEN pi.is_reverse_charge THEN 'RCM' ELSE 'REGULAR' END,
  pi.supplier_invoice_no,
  r.status,
  p.name,
  COALESCE(r.supplier_gstin, pi.supplier_gstin),
  pi.place_of_supply,
  COALESCE(pi.is_interstate, false),
  COALESCE(pi.is_reverse_charge, false),
  -r.taxable_amount,
  -r.cgst_amount,
  -r.sgst_amount,
  -r.igst_amount,
  0::numeric,
  -(r.cgst_amount + r.sgst_amount + r.igst_amount),
  -r.total_amount,
  -r.cgst_amount,
  -r.sgst_amount,
  -r.igst_amount,
  0::numeric,
  -(r.cgst_amount + r.sgst_amount + r.igst_amount),
  'Debit note on purchase invoice ' || pi.invoice_number || COALESCE(' (supplier ' || pi.supplier_invoice_no || ')', ''),
  r.created_at,
  r.posted_at,
  'DEBIT_NOTE'
FROM purchase_returns r
JOIN purchase_invoices pi ON pi.id = r.original_invoice_id
LEFT JOIN parties p ON p.id = r.supplier_id
WHERE r.status = 'POSTED'

UNION ALL
SELECT
  ss.id,
  ss.organisation_id,
  ss.document_ref,
  ss.settlement_date,
  to_char(ss.settlement_date, 'MMYYYY'),
  'SUPPLIER_CREDIT_NOTE',
  ss.document_ref,
  'POSTED',
  p.name,
  p.gstin,
  NULL::text,
  COALESCE(ss.igst_amount, 0) <> 0,
  false,
  -COALESCE(ss.amount, 0),
  -COALESCE(ss.cgst_amount, 0),
  -COALESCE(ss.sgst_amount, 0),
  -COALESCE(ss.igst_amount, 0),
  0::numeric,
  -(COALESCE(ss.cgst_amount, 0) + COALESCE(ss.sgst_amount, 0) + COALESCE(ss.igst_amount, 0)),
  -(COALESCE(ss.amount, 0) + COALESCE(ss.cgst_amount, 0) + COALESCE(ss.sgst_amount, 0) + COALESCE(ss.igst_amount, 0)),
  -COALESCE(ss.cgst_amount, 0),
  -COALESCE(ss.sgst_amount, 0),
  -COALESCE(ss.igst_amount, 0),
  0::numeric,
  -(COALESCE(ss.cgst_amount, 0) + COALESCE(ss.sgst_amount, 0) + COALESCE(ss.igst_amount, 0)),
  'Supplier GST credit note on scheme claim ' || sc.claim_no,
  ss.created_at,
  ss.created_at,
  'SUPPLIER_CREDIT_NOTE'
FROM scheme_settlements ss
JOIN scheme_claims sc ON sc.id = ss.claim_id
LEFT JOIN parties p ON p.id = sc.supplier_id
WHERE ss.mode = 'GST_CREDIT_NOTE' AND ss.journal_voucher_id IS NOT NULL;

GRANT SELECT ON vw_gst_purchase_register TO authenticated;

CREATE VIEW vw_gstr3b_summary WITH (security_invoker = true) AS
WITH RECURSIVE sales AS (
  SELECT organisation_id, return_period,
         SUM(CASE WHEN gstr1_section NOT IN ('EXP', 'SEZ', 'B2B_RCM') AND total_gst_amount <> 0 THEN taxable_amount ELSE 0 END) AS taxable_sales,
         SUM(cgst_amount) AS cgst, SUM(sgst_amount) AS sgst, SUM(igst_amount) AS igst, SUM(cess_amount) AS cess,
         SUM(CASE WHEN gstr1_section IN ('EXP', 'SEZ') THEN net_receivable ELSE 0 END) AS export_value,
         SUM(CASE WHEN gstr1_section NOT IN ('EXP', 'SEZ', 'B2B_RCM') AND total_gst_amount = 0 THEN taxable_amount ELSE 0 END) AS nil_exempt_value,
         SUM(CASE WHEN gstr1_section = 'B2B_RCM' THEN taxable_amount ELSE 0 END) AS rcm_outward_taxable
    FROM vw_gst_sales_register
   GROUP BY organisation_id, return_period
), purchases AS (
  SELECT organisation_id, return_period,
         SUM(total_itc_claimed) AS total_itc,
         SUM(itc_cgst) AS itc_cgst, SUM(itc_sgst) AS itc_sgst, SUM(itc_igst) AS itc_igst, SUM(itc_cess) AS itc_cess,
         SUM(CASE WHEN total_itc_claimed < 0 THEN -itc_cgst ELSE 0 END) AS rev_cgst,
         SUM(CASE WHEN total_itc_claimed < 0 THEN -itc_sgst ELSE 0 END) AS rev_sgst,
         SUM(CASE WHEN total_itc_claimed < 0 THEN -itc_igst ELSE 0 END) AS rev_igst,
         SUM(CASE WHEN is_reverse_charge THEN taxable_amount ELSE 0 END) AS rcm_inward_taxable,
         SUM(CASE WHEN is_reverse_charge THEN total_gst_amount ELSE 0 END) AS rcm_tax_payable
    FROM vw_gst_purchase_register
   GROUP BY organisation_id, return_period
), months AS (
  SELECT COALESCE(s.organisation_id, p.organisation_id) AS organisation_id,
         COALESCE(s.return_period, p.return_period)     AS return_period,
         COALESCE(s.taxable_sales, 0) AS taxable_sales,
         COALESCE(s.cgst, 0) AS cgst, COALESCE(s.sgst, 0) AS sgst, COALESCE(s.igst, 0) AS igst, COALESCE(s.cess, 0) AS cess,
         COALESCE(s.export_value, 0) AS export_value, COALESCE(s.nil_exempt_value, 0) AS nil_exempt_value,
         COALESCE(p.rcm_inward_taxable, 0) AS rcm_inward_taxable, COALESCE(p.rcm_tax_payable, 0) AS rcm_tax_payable,
         COALESCE(p.itc_igst, 0) AS itc_igst, COALESCE(p.itc_cgst, 0) AS itc_cgst, COALESCE(p.itc_sgst, 0) AS itc_sgst,
         COALESCE(p.itc_cess, 0) AS itc_cess, COALESCE(p.total_itc, 0) AS total_itc,
         COALESCE(p.rev_igst, 0) AS rev_igst, COALESCE(p.rev_cgst, 0) AS rev_cgst, COALESCE(p.rev_sgst, 0) AS rev_sgst,
         row_number() OVER (PARTITION BY COALESCE(s.organisation_id, p.organisation_id)
                            ORDER BY to_date(COALESCE(s.return_period, p.return_period), 'MMYYYY')) AS seq
    FROM sales s
    FULL OUTER JOIN purchases p ON p.organisation_id = s.organisation_id AND p.return_period = s.return_period
), chain AS (
  SELECT m.*, 0::numeric AS cf_in_igst, 0::numeric AS cf_in_cgst, 0::numeric AS cf_in_sgst,
         x.cash_igst, x.cash_cgst, x.cash_sgst, x.left_igst, x.left_cgst, x.left_sgst
    FROM months m
    CROSS JOIN LATERAL public.gst_setoff(m.igst, m.cgst, m.sgst, m.itc_igst, m.itc_cgst, m.itc_sgst) x
   WHERE m.seq = 1
  UNION ALL
  SELECT m.*, c.left_igst, c.left_cgst, c.left_sgst,
         x.cash_igst, x.cash_cgst, x.cash_sgst, x.left_igst, x.left_cgst, x.left_sgst
    FROM chain c
    JOIN months m ON m.organisation_id = c.organisation_id AND m.seq = c.seq + 1
    CROSS JOIN LATERAL public.gst_setoff(m.igst, m.cgst, m.sgst,
                                         c.left_igst + m.itc_igst, c.left_cgst + m.itc_cgst, c.left_sgst + m.itc_sgst) x
)
SELECT
  organisation_id, return_period, taxable_sales,
  cgst AS cgst_on_sales, sgst AS sgst_on_sales, igst AS igst_on_sales, cess AS cess_on_sales,
  export_value, rcm_inward_taxable, rcm_tax_payable,
  itc_igst, itc_cgst, itc_sgst, itc_cess, total_itc,
  cash_cgst AS net_cgst_payable, cash_sgst AS net_sgst_payable, cash_igst AS net_igst_payable,
  nil_exempt_value,
  rev_igst AS itc_reversed_igst, rev_cgst AS itc_reversed_cgst, rev_sgst AS itc_reversed_sgst,
  cf_in_igst AS itc_brought_forward_igst, cf_in_cgst AS itc_brought_forward_cgst, cf_in_sgst AS itc_brought_forward_sgst,
  left_igst AS itc_carried_forward_igst, left_cgst AS itc_carried_forward_cgst, left_sgst AS itc_carried_forward_sgst
FROM chain;

GRANT SELECT ON vw_gstr3b_summary TO authenticated;

-- ─── 1e. Day Book: label debit notes ──────────────────────────
DROP VIEW IF EXISTS vw_day_book;
CREATE VIEW vw_day_book WITH (security_invoker = true) AS
SELECT
  jv.tenant_id, jv.organisation_id,
  jv.voucher_date AS txn_date,
  COALESCE(si.invoice_number, pi.invoice_number, pr.receipt_no, cn.credit_note_number, dn.return_number, jv.voucher_no) AS ref_no,
  CASE
    WHEN jv.reference_type = 'SALES_INVOICE'    THEN 'SALE_INVOICE'
    WHEN jv.reference_type = 'PURCHASE_INVOICE' THEN 'PURCHASE_INVOICE'
    WHEN jv.reference_type = 'PAYMENT_RECEIPT'  THEN CASE WHEN pr.receipt_type::text = 'PAYMENT' THEN 'PAYMENT' ELSE 'RECEIPT' END
    WHEN jv.reference_type = 'CREDIT_NOTE'      THEN 'CREDIT_NOTE'
    WHEN jv.reference_type = 'PURCHASE_RETURN'  THEN 'DEBIT_NOTE'
    WHEN jv.reference_type IN ('FARMER_SALE')   THEN 'FARMER_SALE'
    WHEN jv.reference_type IS NULL              THEN 'JOURNAL'
    ELSE 'SYSTEM'
  END AS doc_type,
  concat_ws(' - ',
    NULLIF(btrim(COALESCE(jv.narration, '')), ''),
    COALESCE(ps.name, pp.name, pr_p.name, pc.name, pd.name),
    CASE WHEN jv.voucher_no IS DISTINCT FROM COALESCE(si.invoice_number, pi.invoice_number, pr.receipt_no, cn.credit_note_number, dn.return_number, jv.voucher_no)
         THEN 'voucher ' || jv.voucher_no END
  ) AS description,
  jv.total_debit  AS debit_amount,
  jv.total_credit AS credit_amount,
  jv.voucher_no,
  jv.voucher_type::text AS voucher_type,
  jv.reference_type,
  jv.id AS voucher_id
FROM journal_vouchers jv
LEFT JOIN sales_invoices    si ON jv.reference_type = 'SALES_INVOICE'    AND si.id = jv.reference_id
LEFT JOIN parties           ps ON ps.id = si.customer_id
LEFT JOIN purchase_invoices pi ON jv.reference_type = 'PURCHASE_INVOICE' AND pi.id = jv.reference_id
LEFT JOIN parties           pp ON pp.id = pi.supplier_id
LEFT JOIN payment_receipts  pr ON jv.reference_type = 'PAYMENT_RECEIPT'  AND pr.id = jv.reference_id
LEFT JOIN parties         pr_p ON pr_p.id = pr.party_id
LEFT JOIN credit_notes      cn ON jv.reference_type = 'CREDIT_NOTE'      AND cn.id = jv.reference_id
LEFT JOIN parties           pc ON pc.id = cn.customer_id
LEFT JOIN purchase_returns  dn ON jv.reference_type = 'PURCHASE_RETURN'  AND dn.id = jv.reference_id
LEFT JOIN parties           pd ON pd.id = dn.supplier_id
WHERE jv.status = 'POSTED';
GRANT SELECT ON vw_day_book TO authenticated;

-- ─── 2. Supply type on sales invoices ─────────────────────────
CREATE OR REPLACE FUNCTION public.company_state_code(p_org uuid)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(NULLIF(btrim(o.state_code), ''),
                  CASE WHEN o.gstin ~ '^[0-9]{2}' THEN left(o.gstin, 2) END,
                  NULLIF(btrim(o.default_place_of_supply), ''))
    FROM organisations o WHERE o.id = p_org AND o.tenant_id = public.get_tenant_id()
$$;
GRANT EXECUTE ON FUNCTION public.company_state_code(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.require_supply_type(p_invoice_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv    sales_invoices%ROWTYPE;
  v_pos  text;
  v_home text;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RETURN; END IF;   -- post_sales_invoice reports it

  IF inv.invoice_type::text IN ('EXPORT', 'SEZ') OR COALESCE(inv.is_export, false) THEN
    IF COALESCE(inv.cgst_amount, 0) <> 0 OR COALESCE(inv.sgst_amount, 0) <> 0 THEN
      RAISE EXCEPTION 'Exports and SEZ supplies carry IGST only, not CGST/SGST';
    END IF;
    RETURN;
  END IF;

  IF COALESCE(inv.is_interstate, false) AND (COALESCE(inv.cgst_amount, 0) <> 0 OR COALESCE(inv.sgst_amount, 0) <> 0) THEN
    RAISE EXCEPTION 'Invoice % is marked interstate but carries CGST/SGST; an interstate sale carries IGST only', inv.invoice_number;
  END IF;
  IF NOT COALESCE(inv.is_interstate, false) AND COALESCE(inv.igst_amount, 0) <> 0 THEN
    RAISE EXCEPTION 'Invoice % is marked intrastate but carries IGST; an intrastate sale carries CGST + SGST', inv.invoice_number;
  END IF;

  v_pos := COALESCE(NULLIF(btrim(inv.place_of_supply), ''),
                    CASE WHEN inv.customer_gstin ~ '^[0-9]{2}[A-Z0-9]{13}$' THEN left(inv.customer_gstin, 2) END,
                    NULLIF(btrim(inv.customer_state_code), ''));
  v_home := public.company_state_code(inv.organisation_id);
  IF v_pos IS NOT NULL AND v_home IS NOT NULL AND (v_pos <> v_home) <> COALESCE(inv.is_interstate, false) THEN
    RAISE EXCEPTION 'Invoice %: place of supply is state % and the company is in state %, so this is an % sale, but it is marked %. Correct the Interstate tick (the GST split changes) and save the invoice again.',
      inv.invoice_number, v_pos, v_home,
      CASE WHEN v_pos <> v_home THEN 'interstate (IGST)' ELSE 'intrastate (CGST + SGST)' END,
      CASE WHEN inv.is_interstate THEN 'interstate' ELSE 'intrastate' END;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.require_supply_type(uuid) FROM PUBLIC, anon, authenticated;

DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);
  IF def LIKE '%require_supply_type%' THEN RETURN; END IF;
  IF def ~ 'PERFORM public\.require_reinvoice_rules\(p_invoice_id\);' THEN
    newdef := regexp_replace(def, '(PERFORM public\.require_reinvoice_rules\(p_invoice_id\);)(\r?\n)',
                             '\1\2  PERFORM public.require_supply_type(p_invoice_id);\2');
  ELSE
    newdef := regexp_replace(def, '(\r?\n)BEGIN(\r?\n)', '\1BEGIN\2  PERFORM public.require_supply_type(p_invoice_id);\2');
  END IF;
  IF newdef NOT LIKE '%require_supply_type%' THEN RAISE EXCEPTION 'Could not place the supply-type check in post_sales_invoice'; END IF;
  EXECUTE newdef;
END $$;

-- ─── 3. Reverse charge: the supplier is owed the value only ──
-- Found by e2e_debit_notes: post_purchase_invoice credited the supplier net_payable - GST under reverse charge,
-- but net_payable (from the form) included the GST, so the invoice showed the GST as still owed to the supplier
-- (outstanding > supplier ledger) and a payment could be made for it. Now net_payable excludes GST under RCM
-- (form + this check), the supplier is credited net_payable, and posted RCM invoices are corrected.
DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.post_purchase_invoice(uuid)'::regprocedure);
  IF def LIKE '%RCM_NET_EXCLUDES_GST%' THEN RETURN; END IF;
  newdef := replace(def,
    'v_cred := CASE WHEN v_inv.is_reverse_charge THEN v_inv.net_payable - v_gsttot ELSE v_inv.net_payable END;',
    '-- RCM_NET_EXCLUDES_GST: under reverse charge net_payable is what the supplier is owed (no GST on it)
  IF v_inv.is_reverse_charge AND v_gsttot > 0
     AND abs(v_inv.net_payable - (v_inv.taxable_amount + v_inv.other_charges + COALESCE(v_inv.round_off, 0) + v_gsttot)) <= 0.01 THEN
    RAISE EXCEPTION ''Reverse charge: the supplier''''s bill carries no GST, so net payable must exclude the GST of %. Save the invoice again.'', v_gsttot;
  END IF;
  v_cred := v_inv.net_payable;');
  IF newdef = def THEN RAISE EXCEPTION 'Could not patch the reverse-charge rule in post_purchase_invoice'; END IF;
  EXECUTE newdef;
END $$;

UPDATE purchase_invoices
   SET net_payable = net_payable - (cgst_amount + sgst_amount + igst_amount)
 WHERE status = 'POSTED' AND is_reverse_charge
   AND (cgst_amount + sgst_amount + igst_amount) > 0
   AND abs(net_payable - (taxable_amount + other_charges + COALESCE(round_off, 0) + cgst_amount + sgst_amount + igst_amount)) <= 0.01;
