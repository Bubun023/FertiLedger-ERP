-- ============================================================
-- Migration 068: GST integrity
-- Found by the full-cycle GST test (supabase/tests/e2e_gst.sql):
--   1. Credit notes were in no GST report: GSTR-1 CDNR was an empty stub and GSTR-3B output tax ignored them.
--   2. Farmer sales booked output GST in the ledger (2010/2011) but were in no GST report.
--   3. A supplier's GST credit note on a scheme claim reverses ITC in the ledger (4040-4042) but GSTR-3B
--      still showed the full ITC.
--   4. B2CL used the old Rs 2.5 lakh limit and trusted the stored invoice_type. Since 1 Aug 2024 the limit
--      is Rs 1 lakh (invoice value, interstate, unregistered buyer); the section is now worked out from facts.
--   5. No HSN summary (GSTR-1 Table 12) existed.
--   6. GSTR-3B net payable compared each tax head with its own credit only and dropped unused credit.
--      It now follows the statutory set-off order (IGST credit first: IGST, then CGST/SGST; CGST credit:
--      CGST then IGST; SGST credit: SGST then IGST; CGST and SGST never pay each other) and carries unused
--      credit forward to the next month.
-- All views keep their old columns (the app reads them) and add doc_type and a few more.
-- ============================================================

DROP VIEW IF EXISTS vw_gstr3b_summary;
DROP VIEW IF EXISTS vw_gst_sales_register;
DROP VIEW IF EXISTS vw_gst_purchase_register;

-- ------------------------------------------------------------
-- A. Sales register: invoices + credit notes (negative) + farmer sales (and their cancellations)
-- ------------------------------------------------------------
CREATE VIEW vw_gst_sales_register WITH (security_invoker = true) AS
-- tax invoices
SELECT
  si.id,
  si.organisation_id,
  si.invoice_number,
  si.invoice_date,
  to_char(si.invoice_date, 'MMYYYY')      AS return_period,
  si.invoice_type::text                   AS invoice_type,
  si.sale_type::text                      AS sale_type,
  si.status::text                         AS status,
  COALESCE(p.name, si.customer_name)      AS customer_name,
  NULLIF(btrim(si.customer_gstin), '')    AS customer_gstin,
  si.customer_state_code                  AS buyer_state_code,
  si.place_of_supply,
  COALESCE(si.is_interstate, false)       AS is_interstate,
  COALESCE(si.is_reverse_charge, false)   AS is_reverse_charge,
  COALESCE(si.taxable_amount, 0)          AS taxable_amount,
  COALESCE(si.cgst_amount, 0)             AS cgst_amount,
  COALESCE(si.sgst_amount, 0)             AS sgst_amount,
  COALESCE(si.igst_amount, 0)             AS igst_amount,
  COALESCE(si.cess_amount, 0)             AS cess_amount,
  COALESCE(si.cgst_amount, 0) + COALESCE(si.sgst_amount, 0) + COALESCE(si.igst_amount, 0) + COALESCE(si.cess_amount, 0)
                                          AS total_gst_amount,
  COALESCE(si.net_receivable, 0)          AS net_receivable,
  si.irn,
  NULL::text                              AS irn_status,
  si.eway_bill_number                     AS eway_bill_no,
  CASE
    WHEN si.invoice_type::text = 'EXPORT' OR COALESCE(si.is_export, false) THEN 'EXP'
    WHEN si.invoice_type::text = 'SEZ'                                    THEN 'SEZ'
    WHEN COALESCE(si.is_reverse_charge, false)                            THEN 'B2B_RCM'
    WHEN NULLIF(btrim(si.customer_gstin), '') IS NOT NULL                 THEN 'B2B'
    WHEN COALESCE(si.is_interstate, false) AND COALESCE(si.net_receivable, 0) > 100000 THEN 'B2CL'
    ELSE 'B2CS'
  END                                     AS gstr1_section,
  si.created_at,
  si.posted_at,
  'INVOICE'::text                         AS doc_type,
  NULL::text                              AS original_invoice_number,
  NULL::date                              AS original_invoice_date
FROM sales_invoices si
LEFT JOIN parties p ON p.id = si.customer_id
WHERE si.status = 'POSTED'

UNION ALL
-- credit notes: negative, in the month of the credit note
SELECT
  cn.id,
  cn.organisation_id,
  cn.credit_note_number,
  cn.credit_note_date,
  to_char(cn.credit_note_date, 'MMYYYY'),
  'CREDIT_NOTE',
  oi.sale_type::text,
  cn.status::text,
  COALESCE(p.name, cn.customer_name, oi.customer_name),
  COALESCE(NULLIF(btrim(cn.customer_gstin), ''), NULLIF(btrim(oi.customer_gstin), '')),
  oi.customer_state_code,
  oi.place_of_supply,
  COALESCE(oi.is_interstate, false) OR COALESCE(cn.igst_amount, 0) <> 0,
  COALESCE(oi.is_reverse_charge, false),
  -COALESCE(cn.taxable_amount, 0),
  -COALESCE(cn.cgst_amount, 0),
  -COALESCE(cn.sgst_amount, 0),
  -COALESCE(cn.igst_amount, 0),
  0::numeric,
  -(COALESCE(cn.cgst_amount, 0) + COALESCE(cn.sgst_amount, 0) + COALESCE(cn.igst_amount, 0)),
  -COALESCE(cn.total_amount, 0),
  NULL::text,
  NULL::text,
  NULL::text,
  CASE
    WHEN COALESCE(NULLIF(btrim(cn.customer_gstin), ''), NULLIF(btrim(oi.customer_gstin), '')) IS NOT NULL THEN 'CDNR'
    WHEN oi.invoice_type::text IN ('EXPORT', 'SEZ') OR COALESCE(oi.is_export, false)
      OR (COALESCE(oi.is_interstate, false) AND COALESCE(oi.net_receivable, 0) > 100000)        THEN 'CDNUR'
    ELSE 'B2CS'   -- a credit note on a small B2C sale is netted into B2CS
  END,
  cn.created_at,
  cn.posted_at,
  'CREDIT_NOTE',
  oi.invoice_number,
  oi.invoice_date
FROM credit_notes cn
LEFT JOIN sales_invoices oi ON oi.id = cn.original_invoice_id
LEFT JOIN parties p ON p.id = cn.customer_id
WHERE cn.status = 'POSTED'

UNION ALL
-- farmer sales: GST on the price the farmer pays (after the government subsidy), split as posting splits it
SELECT
  fs.id,
  fs.organisation_id,
  fs.sale_number,
  fs.sale_date,
  to_char(fs.sale_date, 'MMYYYY'),
  'FARMER_SALE',
  'CASH',
  fs.status::text,
  fs.farmer_name,
  NULL::text,
  NULL::text,
  NULL::text,
  false,
  false,
  COALESCE(fs.farmer_payable_amount, 0),
  round(COALESCE(fs.gst_amount, 0) / 2, 2),
  COALESCE(fs.gst_amount, 0) - round(COALESCE(fs.gst_amount, 0) / 2, 2),
  0::numeric,
  0::numeric,
  COALESCE(fs.gst_amount, 0),
  COALESCE(fs.net_amount, 0),
  NULL::text,
  NULL::text,
  NULL::text,
  'B2CS',
  fs.created_at,
  fs.posted_at,
  'FARMER_SALE',
  NULL::text,
  NULL::date
FROM farmer_sales fs
WHERE fs.journal_voucher_id IS NOT NULL

UNION ALL
-- a cancelled farmer sale is reversed in the month its reversal journal is dated
SELECT
  fs.id,
  fs.organisation_id,
  fs.sale_number,
  rj.voucher_date,
  to_char(rj.voucher_date, 'MMYYYY'),
  'FARMER_SALE_CANCEL',
  'CASH',
  fs.status::text,
  fs.farmer_name,
  NULL::text,
  NULL::text,
  NULL::text,
  false,
  false,
  -COALESCE(fs.farmer_payable_amount, 0),
  -round(COALESCE(fs.gst_amount, 0) / 2, 2),
  -(COALESCE(fs.gst_amount, 0) - round(COALESCE(fs.gst_amount, 0) / 2, 2)),
  0::numeric,
  0::numeric,
  -COALESCE(fs.gst_amount, 0),
  -COALESCE(fs.net_amount, 0),
  NULL::text,
  NULL::text,
  NULL::text,
  'B2CS',
  fs.created_at,
  fs.cancelled_at,
  'FARMER_SALE_CANCEL',
  fs.sale_number,
  fs.sale_date
FROM farmer_sales fs
JOIN journal_vouchers rj ON rj.id = fs.reversal_journal_id
WHERE fs.journal_voucher_id IS NOT NULL;

GRANT SELECT ON vw_gst_sales_register TO authenticated;

-- ------------------------------------------------------------
-- B. Purchase register: purchase invoices + supplier GST credit notes on scheme claims (ITC reversal)
-- ------------------------------------------------------------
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

-- ------------------------------------------------------------
-- C. HSN summary (GSTR-1 Table 12), split B2B / B2C
-- ------------------------------------------------------------
CREATE OR REPLACE VIEW vw_gst_hsn_summary WITH (security_invoker = true) AS
WITH lines AS (
  SELECT si.organisation_id, to_char(si.invoice_date, 'MMYYYY') AS return_period,
         CASE WHEN NULLIF(btrim(si.customer_gstin), '') IS NOT NULL THEN 'B2B' ELSE 'B2C' END AS supply_type,
         COALESCE(NULLIF(btrim(l.hsn_code), ''), pr.hsn_code, '') AS hsn_code,
         COALESCE(pr.name, l.description) AS description,
         COALESCE(l.unit_of_measure, pr.unit_of_measure) AS uqc,
         COALESCE(l.gst_rate, 0) AS gst_rate,
         COALESCE(l.qty, 0) AS qty,
         COALESCE(l.taxable_amount, 0) AS taxable_amount,
         COALESCE(l.cgst_amount, 0) AS cgst_amount, COALESCE(l.sgst_amount, 0) AS sgst_amount,
         COALESCE(l.igst_amount, 0) AS igst_amount, COALESCE(l.cess_amount, 0) AS cess_amount
    FROM sales_invoice_lines l
    JOIN sales_invoices si ON si.id = l.invoice_id AND si.status = 'POSTED'
    LEFT JOIN products pr ON pr.id = l.product_id
  UNION ALL
  SELECT cn.organisation_id, to_char(cn.credit_note_date, 'MMYYYY'),
         CASE WHEN COALESCE(NULLIF(btrim(cn.customer_gstin), ''), NULLIF(btrim(oi.customer_gstin), '')) IS NOT NULL
              THEN 'B2B' ELSE 'B2C' END,
         COALESCE(NULLIF(btrim(l.hsn_code), ''), pr.hsn_code, ''),
         pr.name,
         COALESCE(l.unit_of_measure, pr.unit_of_measure),
         COALESCE(l.gst_rate, 0),
         CASE WHEN COALESCE(cn.goods_returned, false) THEN -COALESCE(l.return_qty, 0) ELSE 0 END,
         -COALESCE(l.taxable_amount, 0),
         -COALESCE(l.cgst_amount, 0), -COALESCE(l.sgst_amount, 0), -COALESCE(l.igst_amount, 0), 0
    FROM credit_note_lines l
    JOIN credit_notes cn ON cn.id = l.credit_note_id AND cn.status = 'POSTED'
    LEFT JOIN sales_invoices oi ON oi.id = cn.original_invoice_id
    LEFT JOIN products pr ON pr.id = l.product_id
  UNION ALL
  SELECT r.organisation_id, r.return_period, 'B2C',
         COALESCE(NULLIF(btrim(fs.hsn_code), ''), pr.hsn_code, ''),
         pr.name,
         COALESCE(fs.unit_of_measure, pr.unit_of_measure),
         COALESCE(fs.gst_rate, 0),
         CASE WHEN r.doc_type = 'FARMER_SALE' THEN 1 ELSE -1 END * COALESCE(fs.qty_sold, 0),
         r.taxable_amount, r.cgst_amount, r.sgst_amount, 0, 0
    FROM vw_gst_sales_register r
    JOIN farmer_sales fs ON fs.id = r.id
    LEFT JOIN products pr ON pr.id = fs.product_id
   WHERE r.doc_type IN ('FARMER_SALE', 'FARMER_SALE_CANCEL')
)
SELECT organisation_id, return_period, supply_type, hsn_code,
       MIN(description) AS description, uqc, gst_rate,
       SUM(qty) AS qty,
       SUM(taxable_amount) AS taxable_amount,
       SUM(cgst_amount) AS cgst_amount, SUM(sgst_amount) AS sgst_amount,
       SUM(igst_amount) AS igst_amount, SUM(cess_amount) AS cess_amount,
       SUM(taxable_amount + cgst_amount + sgst_amount + igst_amount + cess_amount) AS total_value
  FROM lines
 GROUP BY organisation_id, return_period, supply_type, hsn_code, uqc, gst_rate;

GRANT SELECT ON vw_gst_hsn_summary TO authenticated;

-- ------------------------------------------------------------
-- D. Statutory set-off of one month's liability with the credit available
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.gst_setoff(
  o_igst numeric, o_cgst numeric, o_sgst numeric,
  c_igst numeric, c_cgst numeric, c_sgst numeric,
  OUT cash_igst numeric, OUT cash_cgst numeric, OUT cash_sgst numeric,
  OUT left_igst numeric, OUT left_cgst numeric, OUT left_sgst numeric)
LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE u numeric;
BEGIN
  cash_igst := GREATEST(COALESCE(o_igst, 0), 0);
  cash_cgst := GREATEST(COALESCE(o_cgst, 0), 0);
  cash_sgst := GREATEST(COALESCE(o_sgst, 0), 0);
  left_igst := COALESCE(c_igst, 0);
  left_cgst := COALESCE(c_cgst, 0);
  left_sgst := COALESCE(c_sgst, 0);
  -- a head whose credit went negative (reversals > credit) adds to that head's liability
  IF left_igst < 0 THEN cash_igst := cash_igst - left_igst; left_igst := 0; END IF;
  IF left_cgst < 0 THEN cash_cgst := cash_cgst - left_cgst; left_cgst := 0; END IF;
  IF left_sgst < 0 THEN cash_sgst := cash_sgst - left_sgst; left_sgst := 0; END IF;

  -- IGST credit: IGST, then CGST, then SGST (must be used up before CGST/SGST credit)
  u := LEAST(left_igst, cash_igst); left_igst := left_igst - u; cash_igst := cash_igst - u;
  u := LEAST(left_igst, cash_cgst); left_igst := left_igst - u; cash_cgst := cash_cgst - u;
  u := LEAST(left_igst, cash_sgst); left_igst := left_igst - u; cash_sgst := cash_sgst - u;
  -- CGST credit: CGST, then IGST
  u := LEAST(left_cgst, cash_cgst); left_cgst := left_cgst - u; cash_cgst := cash_cgst - u;
  u := LEAST(left_cgst, cash_igst); left_cgst := left_cgst - u; cash_igst := cash_igst - u;
  -- SGST credit: SGST, then IGST
  u := LEAST(left_sgst, cash_sgst); left_sgst := left_sgst - u; cash_sgst := cash_sgst - u;
  u := LEAST(left_sgst, cash_igst); left_sgst := left_sgst - u; cash_igst := cash_igst - u;
END $$;
GRANT EXECUTE ON FUNCTION public.gst_setoff(numeric,numeric,numeric,numeric,numeric,numeric) TO authenticated;

-- ------------------------------------------------------------
-- E. GSTR-3B summary with set-off and credit carried forward month to month
-- ------------------------------------------------------------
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
  organisation_id,
  return_period,
  taxable_sales,
  cgst                AS cgst_on_sales,
  sgst                AS sgst_on_sales,
  igst                AS igst_on_sales,
  cess                AS cess_on_sales,
  export_value,
  rcm_inward_taxable,
  rcm_tax_payable,
  itc_igst,
  itc_cgst,
  itc_sgst,
  itc_cess,
  total_itc,
  cash_cgst           AS net_cgst_payable,
  cash_sgst           AS net_sgst_payable,
  cash_igst           AS net_igst_payable,
  nil_exempt_value,
  rev_igst            AS itc_reversed_igst,
  rev_cgst            AS itc_reversed_cgst,
  rev_sgst            AS itc_reversed_sgst,
  cf_in_igst          AS itc_brought_forward_igst,
  cf_in_cgst          AS itc_brought_forward_cgst,
  cf_in_sgst          AS itc_brought_forward_sgst,
  left_igst           AS itc_carried_forward_igst,
  left_cgst           AS itc_carried_forward_cgst,
  left_sgst           AS itc_carried_forward_sgst
FROM chain;

GRANT SELECT ON vw_gstr3b_summary TO authenticated;
