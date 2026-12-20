-- ============================================================
-- Phase B (migration 059): statutory fertilizer ledger, physical counts, iFMS stock statement import,
-- four-way reconciliation and the exception register. Run like the other e2e tests (run_db_tests.sh).
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-00000000a901'''
\set U  '''00000000-0000-0000-0000-00000000a902'''
\set O  '''00000000-0000-0000-0000-00000000a903'''
\set UV '''00000000-0000-0000-0000-00000000a904'''
\set T2 '''00000000-0000-0000-0000-00000000a911'''
\set U2 '''00000000-0000-0000-0000-00000000a912'''
\set WH '''00000000-0000-0000-0000-00000000a9c1'''
\set CF '''00000000-0000-0000-0000-00000000a9c2'''
\set UREA '''00000000-0000-0000-0000-00000000a9d1'''
\set SEED '''00000000-0000-0000-0000-00000000a9d2'''
\set SUP '''00000000-0000-0000-0000-00000000a9e1'''
\set WS  '''00000000-0000-0000-0000-00000000a9e2'''
\set RT  '''00000000-0000-0000-0000-00000000a9e3'''

CREATE OR REPLACE FUNCTION public.t_eq(label text, got numeric, want numeric) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got;
END $$;
CREATE OR REPLACE FUNCTION public.t_fails(label text, stmt text, expect text) RETURNS void
LANGUAGE plpgsql AS $$ BEGIN
  BEGIN
    EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: expected an error containing "%", but it succeeded', label, expect;
END $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text) TO authenticated;

-- ── setup (as superuser) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'agri-1', 'Agri One'), (:T2, 'agri-2', 'Agri Two');
SELECT onboard_tenant(:T, 'Agri One');
SELECT onboard_tenant(:T2, 'Agri Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@agri.test'), (:UV, 'v@agri.test'), (:U2, 'b@agri.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Agri Admin'), (:UV, :T, 'Agri Viewer'), (:U2, :T2, 'Other Admin');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Agri Traders');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';

INSERT INTO locations(id, tenant_id, organisation_id, name, location_type, code) VALUES
  (:WH, :T, :O, 'Main Godown', 'OWN', 'WH1'),
  (:CF, :T, :O, 'C&F Depot',   'CF_DEPOT', 'CF1');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required,
                     pack_size, pack_uom, manufacturer, fms_product_code, fertilizer_ext) VALUES
  (:UREA, :T, :O, 'Urea 50kg', 'FERTILIZER', '3102', 'BAG', 5, true, 50, 'KG', 'IFFCO', 'U01',
   '{"fertilizer_grade":"46-0-0","is_subsidised":true}'),
  (:SEED, :T, :O, 'Paddy seed', 'SEED', '1006', 'KG', 0, true, NULL, NULL, NULL, NULL, NULL);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, fert_authorization, fms_dealer_id) VALUES
  (:SUP, :T, :O, 'Company Ltd', 'SUPPLIER', NULL, NULL),
  (:WS,  :T, :O, 'Big Dealer', 'CUSTOMER', 'WHOLESALER', 'D-777'),
  (:RT,  :T, :O, 'Village Shop', 'CUSTOMER', 'RETAILER', NULL);
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, entity_type, entity_id, verification_status, status) VALUES
  (:T, :O, 'AG-W-1', 'FERTILIZER_WHOLESALE', CURRENT_DATE - 30, CURRENT_DATE + 365, 'PARTY', :WS, 'VERIFIED', 'ACTIVE'),
  (:T, :O, 'AG-R-1', 'FERTILIZER_RETAIL',    CURRENT_DATE - 30, CURRENT_DATE + 365, 'PARTY', :RT, 'VERIFIED', 'ACTIVE');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),
 ('2001','Creditors','LIABILITY'),('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('3020','Other Income','INCOME'),
 ('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),('4050','Transit Loss','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── movements: 100 bags into the godown, 40 into the C&F depot, 20 kg seed ──
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status) VALUES
  ('00000000-0000-0000-0000-00000000a9f1', :T, :O, 'PI-AG-1', CURRENT_DATE, :SUP, :WH, 1000, 1000, 25, 25, 1050, 'DRAFT'),
  ('00000000-0000-0000-0000-00000000a9f2', :T, :O, 'PI-AG-2', CURRENT_DATE, :SUP, :CF,  400,  400, 10, 10,  420, 'DRAFT'),
  ('00000000-0000-0000-0000-00000000a9f3', :T, :O, 'PI-AG-3', CURRENT_DATE, :SUP, :WH,  200,  200,  0,  0,  200, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number) VALUES
  ('00000000-0000-0000-0000-00000000a9f1', :T, 1, :UREA, '3102', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'U-1'),
  ('00000000-0000-0000-0000-00000000a9f2', :T, 1, :UREA, '3102',  40, 'BAG', 10,  400, 5, 10, 10,  420, 'U-2'),
  ('00000000-0000-0000-0000-00000000a9f3', :T, 1, :SEED, '1006',  20, 'KG',  10,  200, 0,  0,  0,  200, 'S-1');
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000a9f1');
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000a9f2');
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000a9f3');

-- 30 bags to the wholesaler, 20 to the retailer, 5 returned by the retailer, 2 written off as damaged
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status) VALUES
  ('00000000-0000-0000-0000-00000000aa01', :T, :O, 'SI-AG-1', CURRENT_DATE, 'CREDIT', :WS, :WH, 450, 450, 11.25, 11.25, 472.5, 'DRAFT'),
  ('00000000-0000-0000-0000-00000000aa02', :T, :O, 'SI-AG-2', CURRENT_DATE, 'CREDIT', :RT, :WH, 300, 300, 7.5, 7.5, 315, 'DRAFT');
INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total) VALUES
  ('00000000-0000-0000-0000-00000000aa11', '00000000-0000-0000-0000-00000000aa01', :T, 1, :UREA, '3102',
   (SELECT id FROM batch_register WHERE batch_number = 'U-1'), 30, 'BAG', 15, 450, 5, 11.25, 11.25, 472.5),
  ('00000000-0000-0000-0000-00000000aa12', '00000000-0000-0000-0000-00000000aa02', :T, 1, :UREA, '3102',
   (SELECT id FROM batch_register WHERE batch_number = 'U-1'), 20, 'BAG', 15, 300, 5, 7.5, 7.5, 315);
SELECT post_sales_invoice('00000000-0000-0000-0000-00000000aa01');
SELECT post_sales_invoice('00000000-0000-0000-0000-00000000aa02');

-- returns go through an approved return request (migration 061)
DO $$
DECLARE rq uuid;
BEGIN
  rq := (create_return_request('00000000-0000-0000-0000-00000000aa02',
          '{"reason_code":"DAMAGED","reason_detail":"Retailer returned bags before resale","party_letter_ref":"LTR-AG-1","goods_delivered":true}',
          '[{"original_line_id":"00000000-0000-0000-0000-00000000aa12","requested_qty":5}]')).id;
  PERFORM verify_return_compliance(rq, true, null, 'NOT_APPLICABLE');
  PERFORM verify_return_custody(rq, 'RETURNED_PHYSICALLY', '00000000-0000-0000-0000-00000000a9c1',
          (SELECT jsonb_agg(jsonb_build_object('line_id', id, 'verified_qty', requested_qty)) FROM sales_return_request_lines WHERE request_id = rq));
  PERFORM approve_return_request(rq, 'Branch Manager', 'Bags inspected at the warehouse');
END $$;
INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id,
   goods_returned, return_to_location, taxable_amount, cgst_amount, sgst_amount, total_amount, status, return_request_id)
VALUES ('00000000-0000-0000-0000-00000000aa21', :T, :O, 'CN-AG-1', CURRENT_DATE, 'RETURN_OF_GOODS', '00000000-0000-0000-0000-00000000aa02', :RT,
   true, :WH, 75, 1.88, 1.87, 78.75, 'DRAFT', (SELECT id FROM sales_return_requests WHERE party_letter_ref = 'LTR-AG-1'));
INSERT INTO credit_note_lines(credit_note_id, tenant_id, original_line_id, product_id, hsn_code, batch_id, return_qty, unit_of_measure,
   unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES ('00000000-0000-0000-0000-00000000aa21', :T, '00000000-0000-0000-0000-00000000aa12', :UREA, '3102',
   (SELECT id FROM batch_register WHERE batch_number = 'U-1'), 5, 'BAG', 15, 75, 5, 1.88, 1.87, 78.75);
SELECT post_credit_note('00000000-0000-0000-0000-00000000aa21');

SELECT post_stock_adjustment(:O, NULL, CURRENT_DATE, :UREA, (SELECT id FROM batch_register WHERE batch_number = 'U-1'), :WH,
                             'DAMAGE', -2, 'Torn bags');

-- ── 1. statutory ledger ──
SELECT t_eq('ledger: fertilizer only by default', (SELECT count(DISTINCT product_id) FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 1);
SELECT t_eq('ledger: all categories on request', (SELECT count(DISTINCT product_id) FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE, true)), 2);
SELECT t_eq('ledger: receipt at own godown',  (SELECT SUM(receipt_own)    FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 100);
SELECT t_eq('ledger: receipt at C&F depot',   (SELECT SUM(receipt_cf)     FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 40);
SELECT t_eq('ledger: sale to wholesale dealer',(SELECT SUM(sale_wholesale) FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 30);
SELECT t_eq('ledger: sale to retailer',       (SELECT SUM(sale_retail)    FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 20);
SELECT t_eq('ledger: sales return',           (SELECT SUM(sales_return)   FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 5);
SELECT t_eq('ledger: damaged',                (SELECT SUM(damaged)        FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 2);
SELECT t_eq('ledger: closing book stock',     (SELECT SUM(closing)        FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 93);
SELECT t_eq('ledger: tomorrow opens with today''s closing', (SELECT SUM(opening) FROM rpt_fert_ledger(CURRENT_DATE + 1, CURRENT_DATE + 1)), 93);
SELECT t_eq('ledger: and has no movements', (SELECT SUM(receipt_own + receipt_cf + sale_wholesale + sale_retail + damaged)
   FROM rpt_fert_ledger(CURRENT_DATE + 1, CURRENT_DATE + 1)), 0);
SELECT t_eq('ledger: every row balances', (SELECT count(*) FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)
   WHERE closing <> opening + receipt_own + receipt_cf + opening_entry + transfer_in + sales_return + excess + other_in
                    - sale_wholesale - sale_retail - sale_farmer - sale_other - purchase_return - transfer_out
                    - damaged - expired - shortage - other_out), 0);
SELECT t_eq('ledger: grade and subsidised flag carried', (SELECT count(*) FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)
   WHERE grade = '46-0-0' AND is_subsidised AND manufacturer = 'IFFCO'), 2);

-- ── 2. physical count ──
SELECT t_fails('a count that differs needs a remark',
  $$SELECT record_physical_count('00000000-0000-0000-0000-00000000a9c1', '00000000-0000-0000-0000-00000000a9d1', NULL, CURRENT_DATE, 50, NULL)$$, 'give a remark');
SELECT t_fails('no counts in the future',
  $$SELECT record_physical_count('00000000-0000-0000-0000-00000000a9c1', '00000000-0000-0000-0000-00000000a9d1', NULL, CURRENT_DATE + 1, 53, NULL)$$, 'future');
SELECT record_physical_count(:WH, :UREA, NULL, CURRENT_DATE, 50, '3 bags short, found torn');
SELECT t_eq('count snapshots the book quantity', (SELECT book_qty FROM agri_physical_counts), 53);
SELECT t_eq('count variance', (SELECT variance_qty FROM agri_physical_counts), -3);
SELECT t_fails('users cannot write counts directly',
  $$INSERT INTO agri_physical_counts(tenant_id, organisation_id, location_id, product_id, count_date, counted_qty, book_qty)
    VALUES ('00000000-0000-0000-0000-00000000a901','00000000-0000-0000-0000-00000000a903','00000000-0000-0000-0000-00000000a9c1',
            '00000000-0000-0000-0000-00000000a9d1', CURRENT_DATE, 1, 1)$$, 'permission denied');

-- ── 3. iFMS stock statement, in tonnes: 7 MT received = 140 bags, 2.5 MT sold = 50 bags, 4.5 MT closing = 90 bags ──
SELECT t_fails('statement needs a dealer ID',
  $$SELECT import_ifms_stock('00000000-0000-0000-0000-00000000a903', 'x.csv', ' ', CURRENT_DATE, CURRENT_DATE, 'MT', '[{"product_code":"U01","closing":1}]')$$, 'dealer ID');
SELECT import_ifms_stock(:O, 'ifms.csv', 'DLR-1', CURRENT_DATE, CURRENT_DATE, 'MT',
  '[{"product_code":"u01","opening":0,"receipts":7,"sales":2.5,"closing":4.5},
    {"product_code":"ZZZ","closing":1},
    {"product_code":"U01","warehouse":"NOPE","closing":1},
    {"product_code":"U01","closing":9}]');
SELECT t_eq('statement lines', (SELECT total_lines FROM ifms_stock_statements), 4);
SELECT t_eq('statement mapped lines', (SELECT mapped_lines FROM ifms_stock_statements), 1);
SELECT t_eq('MT converted to bags (receipts)', (SELECT receipt_qty FROM ifms_stock_lines WHERE line_no = 1), 140);
SELECT t_eq('MT converted to bags (closing)', (SELECT closing_qty FROM ifms_stock_lines WHERE line_no = 1), 90);
SELECT t_eq('unknown product code flagged', (SELECT count(*) FROM ifms_stock_lines WHERE map_status = 'PRODUCT_NOT_MAPPED'), 1);
SELECT t_eq('unknown warehouse flagged',    (SELECT count(*) FROM ifms_stock_lines WHERE map_status = 'WAREHOUSE_NOT_MAPPED'), 1);
SELECT t_eq('repeated product flagged',     (SELECT count(*) FROM ifms_stock_lines WHERE map_status = 'DUPLICATE_IN_FILE'), 1);

-- ── 4. viewer may look but not act ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('viewer cannot run a reconciliation',
  $$SELECT run_agri_reconciliation('00000000-0000-0000-0000-00000000a903', CURRENT_DATE, CURRENT_DATE)$$, 'permission');
SELECT t_fails('viewer cannot import an iFMS statement',
  $$SELECT import_ifms_stock('00000000-0000-0000-0000-00000000a903', 'x.csv', 'D', CURRENT_DATE, CURRENT_DATE, 'ERP', '[{"product_code":"U01","closing":1}]')$$, 'permission');
SELECT t_fails('viewer cannot record a count',
  $$SELECT record_physical_count('00000000-0000-0000-0000-00000000a9c1', '00000000-0000-0000-0000-00000000a9d1', NULL, CURRENT_DATE, 53, NULL)$$, 'permission');
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── 5. reconciliation ──
SELECT t_fails('period cannot end in the future',
  $$SELECT run_agri_reconciliation('00000000-0000-0000-0000-00000000a903', CURRENT_DATE, CURRENT_DATE + 1)$$, 'future');
SELECT run_agri_reconciliation(:O, CURRENT_DATE, CURRENT_DATE);
SELECT t_eq('run picked the statement for the period', (SELECT (ifms_statement_id IS NOT NULL)::int FROM agri_recon_runs), 1);
SELECT t_eq('one fertilizer product reconciled', (SELECT products_checked FROM agri_recon_runs), 1);
SELECT t_eq('ERP closing', (SELECT erp_closing FROM agri_recon_lines), 93);
SELECT t_eq('ERP receipts', (SELECT erp_receipts FROM agri_recon_lines), 140);
SELECT t_eq('ERP net sales', (SELECT erp_sales FROM agri_recon_lines), 45);
SELECT t_eq('ERP losses', (SELECT erp_losses FROM agri_recon_lines), 2);
SELECT t_eq('stock value at cost', (SELECT stock_value FROM agri_recon_lines), 930);
SELECT t_eq('GST purchase quantity', (SELECT gst_purchase_qty FROM agri_recon_lines), 140);
SELECT t_eq('GST sales quantity (net of the credit note)', (SELECT gst_sales_qty FROM agri_recon_lines), 45);
SELECT t_eq('physical quantity', (SELECT physical_qty FROM agri_recon_lines), 50);
SELECT t_eq('book quantity where counted', (SELECT physical_book_qty FROM agri_recon_lines), 53);
SELECT t_eq('iFMS closing', (SELECT ifms_closing FROM agri_recon_lines), 90);

SELECT t_eq('exception: physical vs book',  (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'PHYSICAL_VS_BOOK' AND difference = -3), 1);
SELECT t_eq('exception: closing vs iFMS',   (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'CLOSING_MISMATCH' AND difference = -3), 1);
SELECT t_eq('exception: iFMS sale not in ERP', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'IFMS_SALE_MISSING_IN_ERP' AND difference = 5), 1);
SELECT t_eq('exception: GST vs iFMS quantity', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'GST_VS_IFMS_QTY'), 1);
SELECT t_eq('exception: unmapped product line', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'PRODUCT_NOT_MAPPED'), 1);
SELECT t_eq('exception: unmapped warehouse line', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'WAREHOUSE_NOT_MAPPED'), 1);
SELECT t_eq('exception: retailer without iFMS ID', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'PARTY_IFMS_ID_MISSING' AND reference = 'SI-AG-2'), 1);
SELECT t_eq('no exception: receipts agree with iFMS', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type LIKE '%RECEIPT_MISSING%'), 0);
SELECT t_eq('no exception: opening agrees', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'OPENING_MISMATCH'), 0);
SELECT t_eq('no exception: GST sales agree with stock', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'GST_SALES_VS_ERP_SALES'), 0);
SELECT t_eq('no exception: GST purchases agree with receipts', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'GST_PURCHASE_VS_ERP_RECEIPT'), 0);
SELECT t_eq('no exception: books agree with stock value', (SELECT count(*) FROM agri_recon_exceptions WHERE exception_type = 'INVENTORY_VALUE_MISMATCH'), 0);
SELECT t_eq('no exception: no subsidised sales, so no PoS file needed', (SELECT count(*) FROM agri_recon_exceptions WHERE source = 'POS'), 0);
SELECT t_eq('GL stock equals sub-ledger', (SELECT (gl_stock_value = subledger_stock_value)::int FROM agri_recon_runs), 1);
SELECT t_eq('line exception count', (SELECT exception_count FROM agri_recon_lines), (SELECT count(*) FROM agri_recon_exceptions WHERE product_id = '00000000-0000-0000-0000-00000000a9d1'));
SELECT t_eq('run exception total', (SELECT exceptions FROM agri_recon_runs), (SELECT count(*) FROM agri_recon_exceptions));

-- reconciling never touches stock
SELECT t_eq('stock untouched by the reconciliation', (SELECT SUM(closing) FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 93);

-- a run with no statement for its period says so
SELECT run_agri_reconciliation(:O, CURRENT_DATE - 1, CURRENT_DATE);
SELECT t_eq('missing iFMS statement is an exception', (SELECT count(*) FROM agri_recon_exceptions x JOIN agri_recon_runs r ON r.id = x.run_id
   WHERE r.period_from = CURRENT_DATE - 1 AND x.exception_type = 'IFMS_STATEMENT_MISSING'), 1);

-- ── 6. resolving exceptions ──
SELECT t_fails('resolution needs a real note',
  $$SELECT resolve_agri_exception((SELECT id FROM agri_recon_exceptions WHERE exception_type = 'PHYSICAL_VS_BOOK' LIMIT 1), 'RESOLVED', 'ok')$$, '10 characters');
SELECT resolve_agri_exception((SELECT id FROM agri_recon_exceptions WHERE exception_type = 'PHYSICAL_VS_BOOK' LIMIT 1), 'RESOLVED',
                              'Damage adjustment for 3 bags posted');
SELECT t_eq('exception resolved', (SELECT count(*) FROM agri_recon_exceptions WHERE status = 'RESOLVED' AND resolved_by IS NOT NULL), 1);
SELECT t_fails('cannot resolve twice',
  $$SELECT resolve_agri_exception((SELECT id FROM agri_recon_exceptions WHERE status = 'RESOLVED' LIMIT 1), 'ACCEPTED', 'second attempt here')$$, 'already');
SELECT t_fails('users cannot edit the register directly',
  $$UPDATE agri_recon_exceptions SET status = 'ACCEPTED'$$, 'permission denied');

-- ── 7. other company sees nothing and can change nothing ──
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_eq('other tenant sees no runs', (SELECT count(*) FROM agri_recon_runs), 0);
SELECT t_eq('other tenant sees no statements', (SELECT count(*) FROM ifms_stock_statements), 0);
SELECT t_eq('other tenant ledger is empty', (SELECT count(*) FROM rpt_fert_ledger(CURRENT_DATE, CURRENT_DATE)), 0);
SELECT t_fails('other tenant cannot resolve our exception',
  $$SELECT resolve_agri_exception((SELECT '00000000-0000-0000-0000-000000000000'::uuid), 'ACCEPTED', 'not mine to resolve')$$, 'not found');
SELECT t_fails('other tenant cannot reconcile our organisation',
  $$SELECT run_agri_reconciliation('00000000-0000-0000-0000-00000000a903', CURRENT_DATE, CURRENT_DATE)$$, 'Organisation not found');

RESET ROLE;
\echo E2E PASSED
