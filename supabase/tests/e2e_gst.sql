-- ============================================================
-- GST end to end: one month of trade, then the GST reports must agree with the books and with each other.
--   purchases (intrastate CGST/SGST, interstate IGST), a B2B sale, a large interstate B2C sale (> Rs 1 lakh = B2CL),
--   a small local B2C sale, a price-adjustment credit note, a subsidised farmer sale, a farmer sale posted and
--   cancelled, and a supplier's GST credit note on a scheme claim (ITC reversal).
-- Checks: GSTR-3B output tax and ITC = movement on the GST ledger accounts (2010-2012 / 4040-4042);
--   GSTR-1 sections (B2B / B2CL / B2CS / CDNR); HSN summary totals = register totals;
--   net payable uses the statutory set-off order (IGST credit first, CGST/SGST credit may pay IGST).
-- UUID prefix be.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-0000000be0a1'''
\set U   '''00000000-0000-0000-0000-0000000be0a2'''
\set O   '''00000000-0000-0000-0000-0000000be0a3'''
\set L   '''00000000-0000-0000-0000-0000000be0c1'''
\set P1  '''00000000-0000-0000-0000-0000000be0d1'''
\set P2  '''00000000-0000-0000-0000-0000000be0d2'''
\set S1  '''00000000-0000-0000-0000-0000000be0e1'''
\set S2  '''00000000-0000-0000-0000-0000000be0e2'''
\set CB2B '''00000000-0000-0000-0000-0000000be0e3'''
\set CBR  '''00000000-0000-0000-0000-0000000be0e4'''
\set CLOC '''00000000-0000-0000-0000-0000000be0e5'''
\set F   '''00000000-0000-0000-0000-0000000be0f1'''

CREATE OR REPLACE FUNCTION public.t_eq(label text, got numeric, want numeric) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got;
END $$;
CREATE OR REPLACE FUNCTION public.t_txt(label text, got text, want text) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got;
END $$;
-- credit-minus-debit movement on an account this month (liability / output tax view)
CREATE OR REPLACE FUNCTION public.t_cr(code text) RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.credit_amount - l.debit_amount), 0)
    FROM journal_voucher_lines l
    JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
    JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id()
     AND to_char(v.voucher_date, 'MMYYYY') = to_char(CURRENT_DATE, 'MMYYYY')
$$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_cr(text) TO authenticated;

-- ── setup (superuser) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'e2e-gst', 'E2E GST');
SELECT onboard_tenant(:T, 'E2E GST');
INSERT INTO auth.users(id, email) VALUES (:U, 'gst@e2e.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'GST Admin');
INSERT INTO organisations(id, tenant_id, legal_name, gstin) VALUES (:O, :T, 'E2E GST Agro', '19AAACE1234F1Z5');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'GST Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P1, :T, :O, 'DAP 50kg', 'FERTILIZER', '3105', 'BAG', 5, true),
         (:P2, :T, :O, 'Paddy seed 10kg', 'SEED', '1006', 'BAG', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, gstin, fert_authorization) VALUES
  (:S1,   :T, :O, 'Local Fert Co',     'SUPPLIER', '19AAACL1111A1Z1', NULL),
  (:S2,   :T, :O, 'Punjab Seeds Ltd',  'SUPPLIER', '03AAACP2222B1Z2', NULL),
  (:CB2B, :T, :O, 'Registered Retail', 'CUSTOMER', '19AAACR3333C1Z3', 'RETAILER'),
  (:CBR,  :T, :O, 'Bihar Buyer',       'CUSTOMER', NULL, NULL),
  (:CLOC, :T, :O, 'Local Walk-in',     'CUSTOMER', NULL, NULL);
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                     entity_type, entity_id, party_id, verification_status, status)
  VALUES (:T, :O, 'GST-LIC', 'FERTILIZER_RETAIL', CURRENT_DATE - 365, CURRENT_DATE + 365, 'PARTY', :CB2B, :CB2B, 'VERIFIED', 'ACTIVE');
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name) VALUES (:F, :T, :O, 'Shyam', 'Das');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('1040','Subsidy Receivable','ASSET',NULL),('1045','Scheme Receivable','ASSET',NULL),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),
 ('2012','IGST Payable','LIABILITY','TAX'),('2100','Capital','EQUITY',NULL),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),
 ('3020','Other Income','INCOME',NULL),('3025','Scheme Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),
 ('4040','ITC CGST','ASSET','TAX'),('4041','ITC SGST','ASSET','TAX'),('4042','ITC IGST','ASSET','TAX')) v(c,n,t,ctl);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── purchases ──
-- PI-0 two months ago, nothing sold then: its credit (CGST 10 + SGST 10) is carried forward into this month
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, supplier_gstin,
   received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES ('00000000-0000-0000-0000-0000000be1a0', :T, :O, 'PI-GST-0', 'LF/100', (CURRENT_DATE - interval '2 months')::date, :S1, '19AAACL1111A1Z1', :L,
   400, 400, 10, 10, 420, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-0000000be1a0', :T, 1, :P2, '1006', 40, 'BAG', 10, 400, 5, 10, 10, 420, 'GST-SEED-0');
SELECT post_purchase_invoice('00000000-0000-0000-0000-0000000be1a0');
-- PI-1 intrastate: 200 x 10 = 2000, CGST 50 + SGST 50
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, supplier_gstin,
   received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES ('00000000-0000-0000-0000-0000000be1a1', :T, :O, 'PI-GST-1', 'LF/101', CURRENT_DATE, :S1, '19AAACL1111A1Z1', :L, 2000, 2000, 50, 50, 2100, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-0000000be1a1', :T, 1, :P1, '3105', 200, 'BAG', 10, 2000, 5, 50, 50, 2100, 'GST-DAP-1');
SELECT post_purchase_invoice('00000000-0000-0000-0000-0000000be1a1');
-- PI-2 interstate: 200 x 10 = 2000, IGST 100
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, supplier_gstin,
   received_at_location, gross_amount, taxable_amount, igst_amount, net_payable, is_interstate, status)
VALUES ('00000000-0000-0000-0000-0000000be1a2', :T, :O, 'PI-GST-2', 'PS/202', CURRENT_DATE, :S2, '03AAACP2222B1Z2', :L, 2000, 2000, 100, 2100, true, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, igst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-0000000be1a2', :T, 1, :P2, '1006', 200, 'BAG', 10, 2000, 5, 100, 2100, 'GST-SEED-1');
SELECT post_purchase_invoice('00000000-0000-0000-0000-0000000be1a2');

-- ── sales ──
-- SI-1 B2B intrastate: 40 x 15 = 600, 15 + 15
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, invoice_type, customer_id, customer_gstin,
   customer_state_code, place_of_supply, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES ('00000000-0000-0000-0000-0000000be2a1', :T, :O, 'SI-GST-1', CURRENT_DATE, 'CREDIT', 'B2B', :CB2B, '19AAACR3333C1Z3', '19', '19', :L,
   600, 600, 15, 15, 630, 'DRAFT');
INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000be3a1', '00000000-0000-0000-0000-0000000be2a1', :T, 1, :P1, '3105',
   (SELECT id FROM batch_register WHERE batch_number = 'GST-DAP-1' AND tenant_id = :T), 40, 'BAG', 15, 600, 5, 15, 15, 630);
SELECT post_sales_invoice('00000000-0000-0000-0000-0000000be2a1');
-- SI-2 interstate to an unregistered buyer, value 1,05,000 (> 1 lakh => B2CL); stored type is the old default
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, invoice_type, customer_id,
   customer_state_code, place_of_supply, is_interstate, from_location, gross_amount, taxable_amount, igst_amount, net_receivable, status)
VALUES ('00000000-0000-0000-0000-0000000be2a2', :T, :O, 'SI-GST-2', CURRENT_DATE, 'CREDIT', 'B2C_SMALL', :CBR, '10', '10', true, :L,
   100000, 100000, 5000, 105000, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, igst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000be2a2', :T, 1, :P2, '1006',
   (SELECT id FROM batch_register WHERE batch_number = 'GST-SEED-1' AND tenant_id = :T), 100, 'BAG', 1000, 100000, 5, 5000, 105000);
SELECT post_sales_invoice('00000000-0000-0000-0000-0000000be2a2');
-- SI-3 small local B2C: 10 x 20 = 200, 5 + 5
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, invoice_type, customer_id,
   customer_state_code, place_of_supply, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES ('00000000-0000-0000-0000-0000000be2a3', :T, :O, 'SI-GST-3', CURRENT_DATE, 'CASH', 'B2C_SMALL', :CLOC, '19', '19', :L,
   200, 200, 5, 5, 210, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000be2a3', :T, 1, :P2, '1006',
   (SELECT id FROM batch_register WHERE batch_number = 'GST-SEED-1' AND tenant_id = :T), 10, 'BAG', 20, 200, 5, 5, 5, 210);
SELECT post_sales_invoice('00000000-0000-0000-0000-0000000be2a3');

-- ── credit note on SI-1: price adjustment 100 + 2.5 + 2.5 (no goods back) ──
INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id,
   goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES ('00000000-0000-0000-0000-0000000be4a1', :T, :O, 'CN-GST-1', CURRENT_DATE, 'PRICE_ADJUSTMENT', '00000000-0000-0000-0000-0000000be2a1', :CB2B,
   false, 100, 2.5, 2.5, 105, 'DRAFT');
INSERT INTO credit_note_lines(credit_note_id, tenant_id, original_line_id, product_id, hsn_code, batch_id, return_qty, unit_of_measure,
   unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-0000000be4a1', :T, '00000000-0000-0000-0000-0000000be3a1', :P1, '3105',
   (SELECT id FROM batch_register WHERE batch_number = 'GST-DAP-1' AND tenant_id = :T), 1, 'BAG', 100, 100, 5, 2.5, 2.5, 105);
SELECT post_credit_note('00000000-0000-0000-0000-0000000be4a1');

-- ── farmer sales ──
-- FS-1 subsidised: 20 x 15 = 300 gross, subsidy 5/bag = 100, farmer pays 200 + GST 10
INSERT INTO farmer_sales(id, tenant_id, organisation_id, sale_number, sale_date, farmer_id, farmer_name, sale_at_location,
   product_id, hsn_code, batch_id, batch_number, qty_sold, unit_of_measure, selling_price_per_unit, subsidy_per_unit,
   gross_amount, total_subsidy_amount, farmer_payable_amount, gst_rate, gst_amount, net_amount, cash_received, credit_amount,
   subsidy_type, fms_dealer_id, fms_product_code, pos_transaction_id, status)
VALUES ('00000000-0000-0000-0000-0000000be5a1', :T, :O, 'FS-GST-1', CURRENT_DATE, :F, 'Shyam Das', :L, :P1, '3105',
   (SELECT id FROM batch_register WHERE batch_number = 'GST-DAP-1' AND tenant_id = :T), 'GST-DAP-1', 20, 'BAG', 15, 5,
   300, 100, 200, 5, 10, 210, 210, 0, 'NEEM_COATED_UREA', 'DLR-1', 'DAP50', 'POS-GST-1', 'POS_RECORDED');
SELECT post_farmer_sale('00000000-0000-0000-0000-0000000be5a1');
-- FS-2 unsubsidised, posted then cancelled the same month: nets to nothing
INSERT INTO farmer_sales(id, tenant_id, organisation_id, sale_number, sale_date, farmer_id, farmer_name, sale_at_location,
   product_id, hsn_code, batch_id, qty_sold, unit_of_measure, selling_price_per_unit, subsidy_per_unit,
   gross_amount, total_subsidy_amount, farmer_payable_amount, gst_rate, gst_amount, net_amount, cash_received, credit_amount,
   subsidy_type, status)
VALUES ('00000000-0000-0000-0000-0000000be5a2', :T, :O, 'FS-GST-2', CURRENT_DATE, :F, 'Shyam Das', :L, :P1, '3105',
   (SELECT id FROM batch_register WHERE batch_number = 'GST-DAP-1' AND tenant_id = :T), 2, 'BAG', 15, 0,
   30, 0, 30, 5, 1.5, 31.5, 31.5, 0, 'NONE', 'POS_PENDING');
SELECT post_farmer_sale('00000000-0000-0000-0000-0000000be5a2');
SELECT cancel_farmer_sale('00000000-0000-0000-0000-0000000be5a2', 'Entered against the wrong farmer');

-- ── supplier GST credit note on a scheme claim: value 100, CGST 2.5 + SGST 2.5 reverses ITC ──
SELECT id AS sch FROM save_company_scheme(NULL, :S1, 'GST-REB', 'Rebate Rs 1/bag', 'REBATE', 'PER_UNIT', 1, 0,
  CURRENT_DATE - 30, CURRENT_DATE + 30, CURRENT_DATE + 60, NULL, ARRAY[:P1::uuid]) \gset
SELECT id AS cl FROM create_scheme_claim(:'sch', CURRENT_DATE - 30, CURRENT_DATE, CURRENT_DATE) \gset
SELECT submit_scheme_claim(:'cl', 'GST/REB/1');
SELECT accept_scheme_claim(:'cl', 100, CURRENT_DATE, 'GST/ACC/1');
SELECT record_scheme_settlement(:'cl', 'GST_CREDIT_NOTE', CURRENT_DATE, 100, 2.5, 2.5, 0, 'LF-CN-9');

SELECT to_char(CURRENT_DATE, 'MMYYYY') AS per \gset

-- ── GSTR-3B = books ──
SELECT t_eq('3B output CGST = CGST payable ledger', (SELECT cgst_on_sales FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), t_cr('2010'));
SELECT t_eq('3B output CGST (15 + 5 + 5 farmer - 2.5 credit note)', (SELECT cgst_on_sales FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 22.5);
SELECT t_eq('3B output SGST = SGST payable ledger', (SELECT sgst_on_sales FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), t_cr('2011'));
SELECT t_eq('3B output IGST = IGST payable ledger', (SELECT igst_on_sales FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), t_cr('2012'));
SELECT t_eq('3B taxable outward (600 + 100000 + 200 + farmer 200 - 100)', (SELECT taxable_sales FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 100900);
SELECT t_eq('3B ITC CGST = input CGST ledger', (SELECT itc_cgst FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), -t_cr('4040'));
SELECT t_eq('3B ITC CGST (50 - 2.5 supplier credit note)', (SELECT itc_cgst FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 47.5);
SELECT t_eq('3B ITC IGST = input IGST ledger', (SELECT itc_igst FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), -t_cr('4042'));

-- ── set-off: brought forward CGST 10 / SGST 10 from PI-0 (two months back, the month between has no row);
--    IGST credit 100 -> IGST; CGST 57.5 / SGST 57.5 pay CGST 22.5 / SGST 22.5, the 35 + 35 left pay IGST ──
SELECT t_eq('credit carried out of the PI-0 month', (SELECT itc_carried_forward_cgst FROM vw_gstr3b_summary WHERE organisation_id = :O
   AND return_period = to_char(CURRENT_DATE - interval '2 months', 'MMYYYY')), 10);
SELECT t_eq('credit brought forward into this month', (SELECT itc_brought_forward_sgst FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 10);
SELECT t_eq('ITC reversal shown', (SELECT itc_reversed_cgst FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 2.5);
SELECT t_eq('net IGST payable in cash', (SELECT net_igst_payable FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 4830);
SELECT t_eq('net CGST payable in cash', (SELECT net_cgst_payable FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 0);
SELECT t_eq('net SGST payable in cash', (SELECT net_sgst_payable FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 0);

SELECT t_eq('nothing carried forward when all credit is used', (SELECT itc_carried_forward_cgst + itc_carried_forward_sgst + itc_carried_forward_igst
   FROM vw_gstr3b_summary WHERE organisation_id = :O AND return_period = :'per'), 0);
-- set-off rules on their own: CGST credit never pays SGST; IGST credit is used before CGST credit; reversals beyond credit are payable
SELECT t_eq('CGST credit cannot pay SGST', (SELECT cash_sgst FROM gst_setoff(0, 0, 40, 0, 100, 0)), 40);
SELECT t_eq('unused CGST credit is left over', (SELECT left_cgst FROM gst_setoff(0, 0, 40, 0, 100, 0)), 100);
SELECT t_eq('IGST credit pays CGST before CGST credit does', (SELECT left_cgst FROM gst_setoff(0, 30, 0, 50, 30, 0)), 30);
SELECT t_eq('negative credit becomes payable', (SELECT cash_cgst FROM gst_setoff(0, 0, 0, 0, -7, 0)), 7);

-- ── GSTR-1 sections ──
SELECT t_txt('registered buyer => B2B', (SELECT gstr1_section FROM vw_gst_sales_register WHERE invoice_number = 'SI-GST-1'), 'B2B');
SELECT t_txt('interstate unregistered > 1 lakh => B2CL', (SELECT gstr1_section FROM vw_gst_sales_register WHERE invoice_number = 'SI-GST-2'), 'B2CL');
SELECT t_txt('local unregistered => B2CS', (SELECT gstr1_section FROM vw_gst_sales_register WHERE invoice_number = 'SI-GST-3'), 'B2CS');
SELECT t_txt('credit note to a registered buyer => CDNR', (SELECT gstr1_section FROM vw_gst_sales_register WHERE invoice_number = 'CN-GST-1'), 'CDNR');
SELECT t_eq('credit note reduces tax', (SELECT cgst_amount FROM vw_gst_sales_register WHERE invoice_number = 'CN-GST-1'), -2.5);
SELECT t_txt('farmer sale => B2CS', (SELECT gstr1_section FROM vw_gst_sales_register WHERE invoice_number = 'FS-GST-1'), 'B2CS');
SELECT t_eq('farmer sale taxable value excludes the government subsidy', (SELECT taxable_amount FROM vw_gst_sales_register WHERE invoice_number = 'FS-GST-1'), 200);
SELECT t_eq('cancelled farmer sale nets to zero', (SELECT COALESCE(SUM(cgst_amount), 0) FROM vw_gst_sales_register WHERE invoice_number = 'FS-GST-2'), 0);

-- ── HSN summary = register ──
SELECT t_eq('HSN taxable total = register taxable total',
  (SELECT SUM(taxable_amount) FROM vw_gst_hsn_summary WHERE organisation_id = :O AND return_period = :'per'),
  (SELECT SUM(taxable_amount) FROM vw_gst_sales_register WHERE organisation_id = :O AND return_period = :'per'));
SELECT t_eq('HSN tax total = register tax total',
  (SELECT SUM(cgst_amount + sgst_amount + igst_amount) FROM vw_gst_hsn_summary WHERE organisation_id = :O AND return_period = :'per'),
  (SELECT SUM(cgst_amount + sgst_amount + igst_amount) FROM vw_gst_sales_register WHERE organisation_id = :O AND return_period = :'per'));
SELECT t_eq('HSN 3105 taxable (600 + farmer 200 - credit note 100)',
  (SELECT SUM(taxable_amount) FROM vw_gst_hsn_summary WHERE organisation_id = :O AND return_period = :'per' AND hsn_code = '3105'), 700);
SELECT t_eq('HSN 3105 quantity (40 sold + 20 farmer; price-only credit note moves no goods)',
  (SELECT SUM(qty) FROM vw_gst_hsn_summary WHERE organisation_id = :O AND return_period = :'per' AND hsn_code = '3105'), 60);

-- ── purchase register shows the ITC reversal ──
SELECT t_eq('purchase register ITC CGST = 50 - 2.5',
  (SELECT SUM(itc_cgst) FROM vw_gst_purchase_register WHERE organisation_id = :O AND return_period = :'per'), 47.5);

-- ── the line-wise sales export (075) adds up to the register: invoices, credit notes, farmer sales, cancellations ──
SELECT t_eq('sales export taxable = register',
  (SELECT SUM(taxable) FROM rpt_sales_export('2000-01-01', '2100-01-01')), (SELECT SUM(taxable_amount) FROM vw_gst_sales_register WHERE organisation_id = :O));
SELECT t_eq('sales export tax = register',
  (SELECT SUM(cgst + sgst + igst + cess) FROM rpt_sales_export('2000-01-01', '2100-01-01')), (SELECT SUM(total_gst_amount) FROM vw_gst_sales_register WHERE organisation_id = :O));
SELECT t_eq('sales export document totals = register',
  (SELECT SUM(doc_total) FROM rpt_sales_export('2000-01-01', '2100-01-01')), (SELECT SUM(net_receivable) FROM vw_gst_sales_register WHERE organisation_id = :O));

RESET ROLE;
DROP FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_cr(text);
\echo E2E GST PASSED
