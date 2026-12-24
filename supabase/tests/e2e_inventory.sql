-- ============================================================
-- Inventory full cycle: stock goes through EVERY movement path, then every stock report must agree.
--   Paths: opening stock, purchase (GRN), memo receipt + memo settled against the invoice (part already sold),
--   tax-invoice sale, goods-return credit note (approved request), debit note (goods back to supplier),
--   transfer with damage + shortage, transfer to a C&F depot + direct dispatch sale from it, stock adjustment
--   down / up, stock journal (product swap), farmer sale, farmer sale cancelled, batch hold / release,
--   and a transfer left in transit.
--   Invariants: batch current_qty = ledger balance; vw_batch_register / vw_stock_summary / get_stock_balance /
--   vw_stock_ledger running balance / rpt_stock_valuation / rpt_stock_ageing / rpt_fert_ledger / vw_cf_stock all
--   agree with stock_balance; no negative stock anywhere; stock at cost + in transit = GL 1020; COGS = cost of what
--   left through sales less what came back.
-- UUID prefix c1.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-0000000c10a1'''
\set U   '''00000000-0000-0000-0000-0000000c10a2'''
\set O   '''00000000-0000-0000-0000-0000000c10a3'''
\set L   '''00000000-0000-0000-0000-0000000c10c1'''
\set L2  '''00000000-0000-0000-0000-0000000c10c2'''
\set CF  '''00000000-0000-0000-0000-0000000c10c3'''
\set P1  '''00000000-0000-0000-0000-0000000c10d1'''
\set P2  '''00000000-0000-0000-0000-0000000c10d2'''
\set S1  '''00000000-0000-0000-0000-0000000c10e1'''
\set RT  '''00000000-0000-0000-0000-0000000c10e2'''
\set AG  '''00000000-0000-0000-0000-0000000c10e3'''
\set FA  '''00000000-0000-0000-0000-0000000c10f1'''
\set PI1 '''00000000-0000-0000-0000-0000000c11a1'''
\set PI2 '''00000000-0000-0000-0000-0000000c11a2'''
\set PI3 '''00000000-0000-0000-0000-0000000c11a3'''
\set M1  '''00000000-0000-0000-0000-0000000c12a1'''
\set ML1 '''00000000-0000-0000-0000-0000000c12b1'''
\set SI1 '''00000000-0000-0000-0000-0000000c13a1'''
\set CN1 '''00000000-0000-0000-0000-0000000c14a1'''
\set DN1 '''00000000-0000-0000-0000-0000000c15a1'''
\set FS1 '''00000000-0000-0000-0000-0000000c16a1'''
\set FS2 '''00000000-0000-0000-0000-0000000c16a2'''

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
-- GL balance of an account up to a date
CREATE OR REPLACE FUNCTION public.t_bal_at(code text, d date) RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0)
    FROM journal_voucher_lines l
    JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED' AND v.voucher_date <= d
    JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id()
$$;
CREATE OR REPLACE FUNCTION public.t_bal(code text) RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0)
    FROM journal_voucher_lines l
    JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
    JOIN chart_of_accounts a ON a.id = l.account_id
   WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id()
$$;
-- units on hand (ledger) for a batch, optionally at one location
CREATE OR REPLACE FUNCTION public.t_qty(batch text, loc uuid DEFAULT NULL) RETURNS numeric
LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(sb.balance_qty), 0) FROM stock_balance sb JOIN batch_register b ON b.id = sb.batch_id
   WHERE b.batch_number = batch AND b.tenant_id = public.get_tenant_id() AND (loc IS NULL OR sb.location_id = loc)
$$;
CREATE OR REPLACE FUNCTION public.t_bid(batch text) RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT id FROM batch_register WHERE batch_number = batch AND tenant_id = public.get_tenant_id() $$;
-- draft tax invoice to the licensed retailer: one urea line at 15 + 5% GST (intrastate)
CREATE OR REPLACE FUNCTION public.t_si(id uuid, line_id uuid, no text, loc uuid, batch text, qty numeric) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE tx numeric := qty * 15; g numeric := round(qty * 15 * 0.025, 2);
BEGIN
  INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
     gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
  VALUES (id, '00000000-0000-0000-0000-0000000c10a1', '00000000-0000-0000-0000-0000000c10a3', no, CURRENT_DATE, 'CREDIT',
     '00000000-0000-0000-0000-0000000c10e2', loc, tx, tx, g, g, tx + 2 * g, 'DRAFT');
  INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
     taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
  VALUES (line_id, id, '00000000-0000-0000-0000-0000000c10a1', 1, '00000000-0000-0000-0000-0000000c10d1', '3102', public.t_bid(batch), qty,
     'BAG', 15, tx, 5, g, g, tx + 2 * g);
  RETURN id;
END $$;
-- draft intrastate purchase invoice, one line
CREATE OR REPLACE FUNCTION public.t_pi(id uuid, no text, dt date, prod uuid, hsn text, qty numeric, rate numeric, batch text) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE tx numeric := qty * rate; g numeric := round(qty * rate * 0.025, 2);
BEGIN
  INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, supplier_gstin,
     received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
  VALUES (id, '00000000-0000-0000-0000-0000000c10a1', '00000000-0000-0000-0000-0000000c10a3', no, 'S/' || no, dt,
     '00000000-0000-0000-0000-0000000c10e1', '19AAACL7777A1Z1', '00000000-0000-0000-0000-0000000c10c1', tx, tx, g, g, tx + 2 * g, 'DRAFT');
  INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
     taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
  VALUES (id, '00000000-0000-0000-0000-0000000c10a1', 1, prod, hsn, qty, 'BAG', rate, tx, 5, g, g, tx + 2 * g, batch);
  PERFORM public.post_purchase_invoice(id);
  RETURN id;
END $$;
-- draft transfer, one line from a batch; dispatched at once
CREATE OR REPLACE FUNCTION public.t_xfer(no text, src uuid, dst uuid, batch text, qty numeric) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE id uuid := gen_random_uuid();
BEGIN
  INSERT INTO stock_transfers(id, tenant_id, organisation_id, transfer_no, transfer_type, source_location_id, destination_location_id)
  VALUES (id, '00000000-0000-0000-0000-0000000c10a1', '00000000-0000-0000-0000-0000000c10a3', no, 'INTER_BRANCH', src, dst);
  INSERT INTO stock_transfer_items(tenant_id, transfer_id, product_id, source_batch_id, unit_of_measure, requested_qty)
  VALUES ('00000000-0000-0000-0000-0000000c10a1', id, (SELECT br.product_id FROM batch_register br WHERE br.id = public.t_bid(batch)),
     public.t_bid(batch), 'BAG', qty);
  PERFORM public.rpc_dispatch_stock_transfer('00000000-0000-0000-0000-0000000c10a1', id, '00000000-0000-0000-0000-0000000c10a2');
  RETURN id;
END $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_fails(text,text,text), public.t_bal_at(text,date), public.t_bal(text), public.t_qty(text,uuid), public.t_bid(text),
  public.t_si(uuid,uuid,text,uuid,text,numeric), public.t_pi(uuid,text,date,uuid,text,numeric,numeric,text),
  public.t_xfer(text,uuid,uuid,text,numeric) TO authenticated;

-- ── setup (superuser) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'e2e-inv', 'E2E Inventory');
SELECT onboard_tenant(:T, 'E2E Inventory');
INSERT INTO auth.users(id, email) VALUES (:U, 'inv@e2e.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Inv Admin');
INSERT INTO organisations(id, tenant_id, legal_name, gstin) VALUES (:O, :T, 'E2E Inventory Agro', '19AAACE6666F1Z6');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, gstin, fert_authorization) VALUES
  (:S1, :T, :O, 'Inv Supplier',      'SUPPLIER', '19AAACL7777A1Z1', NULL),
  (:RT, :T, :O, 'Inv Village Shop',  'CUSTOMER', '19AAACR9999C1Z3', 'RETAILER'),
  (:AG, :T, :O, 'Inv C&F Agency',    'CF_AGENT', NULL, NULL);
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, entity_type, entity_id, verification_status, status)
  VALUES (:T, :O, 'INV-R-1', 'FERTILIZER_RETAIL', CURRENT_DATE - 60, CURRENT_DATE + 365, 'PARTY', :RT, 'VERIFIED', 'ACTIVE');
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type, code, custodian_party_id) VALUES
  (:L,  :T, :O, 'Inv Main Godown',   'OWN',      'IWH1', NULL),
  (:L2, :T, :O, 'Inv Second Godown', 'OWN',      'IWH2', NULL),
  (:CF, :T, :O, 'Inv C&F Depot',     'CF_DEPOT', 'ICF1', :AG);
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P1, :T, :O, 'Inv Urea 45kg', 'FERTILIZER', '3102', 'BAG', 5, true),
         (:P2, :T, :O, 'Inv Wheat seed', 'SEED', '1001', 'BAG', 5, true);
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name) VALUES (:FA, :T, :O, 'Inv', 'Farmer');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('1040','Subsidy Receivable','ASSET',NULL),('2001','Creditors','LIABILITY','CREDITOR'),('2005','Goods Received Invoice Pending','LIABILITY',NULL),
 ('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),('2012','IGST Payable','LIABILITY','TAX'),
 ('2100','Capital','EQUITY',NULL),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),
 ('4040','ITC CGST','ASSET','TAX'),('4041','ITC SGST','ASSET','TAX'),('4042','ITC IGST','ASSET','TAX'),
 ('4050','Transit / Stock Loss','EXPENSE',NULL)) v(c,n,t,ctl);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── 1. stock comes in ──
-- opening: 50 urea @ 9 in batch OP-1
SELECT post_opening_balances(:O, NULL, CURRENT_DATE - 20,
  format('[{"product_id":"%s","location_id":"%s","batch_number":"OP-1","qty":50,"rate":9}]', :P1, :L)::jsonb);
-- purchases: 100 urea @ 10 (A-1), 60 seed @ 20 (W-1)
SELECT t_pi(:PI1, 'PI-INV-1', CURRENT_DATE - 15, :P1, '3102', 100, 10, 'A-1');
SELECT t_pi(:PI2, 'PI-INV-2', CURRENT_DATE - 15, :P2, '1001', 60, 20, 'W-1');
-- memo: 40 urea @ 8 on challan, before the bill
INSERT INTO memo_purchases(id, tenant_id, organisation_id, memo_no, memo_date, supplier_id, received_at_location, supplier_ref, narration)
VALUES (:M1, :T, :O, 'MEMO-INV-1', CURRENT_DATE - 10, :S1, :L, 'CH-INV-1', 'Urea on challan');
INSERT INTO memo_purchase_lines(id, tenant_id, memo_id, line_no, product_id, qty, free_qty, unit_of_measure, rate, discount_percent, discount_amount, batch_number)
VALUES (:ML1, :T, :M1, 1, :P1, 40, 0, 'BAG', 8, 0, 0, 'M-1');
SELECT post_memo_purchase(:M1);
SELECT t_eq('in: urea units', (SELECT SUM(balance_qty) FROM stock_balance WHERE product_id = :P1), 190);
SELECT t_eq('in: GL stock = 450 + 1000 + 1200 + 320', t_bal('1020'), 2970);

-- ── 2. sales, returns, supplier return ──
-- 5 memo bags sold before the bill, then 30 bags of A-1
SELECT t_si(gen_random_uuid(), gen_random_uuid(), 'SI-INV-M', :L, 'M-1', 5);
SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-INV-M'));
SELECT t_si(:SI1, '00000000-0000-0000-0000-0000000c13b1', 'SI-INV-1', :L, 'A-1', 30);
SELECT post_sales_invoice(:SI1);
-- the supplier's bill for the memo arrives: 40 bags @ 8.5 (batch A-3); settle (35 on hand, 5 already sold)
SELECT t_pi(:PI3, 'PI-INV-3', CURRENT_DATE - 5, :P1, '3102', 40, 8.5, 'A-3');
SELECT settle_memo_with_invoice(:M1, :PI3,
  jsonb_build_array(jsonb_build_object('memo_line_id', :ML1, 'invoice_line_id',
    (SELECT id FROM purchase_invoice_lines WHERE invoice_id = :PI3), 'units', 40)), 'Bill received');
SELECT t_eq('memo: memo batch emptied', t_qty('M-1'), 0);
SELECT t_eq('memo: invoice batch keeps 40 - 5 already sold', t_qty('A-3'), 35);
-- 6 bags of SI-1 come back through an approved request
DO $$
DECLARE rq uuid;
BEGIN
  rq := (create_return_request('00000000-0000-0000-0000-0000000c13a1',
          '{"reason_code":"NOT_SOLD","reason_detail":"Shop could not sell before the season ended","party_letter_ref":"LTR-INV-1","goods_delivered":true}',
          '[{"original_line_id":"00000000-0000-0000-0000-0000000c13b1","requested_qty":6}]')).id;
  PERFORM verify_return_compliance(rq, true, null, 'NOT_APPLICABLE');
  PERFORM verify_return_custody(rq, 'RETURNED_PHYSICALLY', '00000000-0000-0000-0000-0000000c10c1',
          (SELECT jsonb_agg(jsonb_build_object('line_id', id, 'verified_qty', requested_qty)) FROM sales_return_request_lines WHERE request_id = rq));
  PERFORM approve_return_request(rq, 'Branch Manager', 'Bags checked at the godown');
END $$;
INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id,
   goods_returned, return_to_location, taxable_amount, cgst_amount, sgst_amount, total_amount, status, return_request_id)
VALUES (:CN1, :T, :O, 'CN-INV-1', CURRENT_DATE, 'RETURN_OF_GOODS', :SI1, :RT, true, :L, 90, 2.25, 2.25, 94.5, 'DRAFT',
   (SELECT id FROM sales_return_requests WHERE party_letter_ref = 'LTR-INV-1'));
INSERT INTO credit_note_lines(credit_note_id, tenant_id, original_line_id, product_id, hsn_code, batch_id, return_qty, unit_of_measure,
   unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:CN1, :T, '00000000-0000-0000-0000-0000000c13b1', :P1, '3102', t_bid('A-1'), 6, 'BAG', 15, 90, 5, 2.25, 2.25, 94.5);
SELECT post_credit_note(:CN1);
-- 5 bags of A-1 go back to the supplier
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id,
   return_from_location, return_reason, return_type, goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES (:DN1, :T, :O, 'PR-INV-1', CURRENT_DATE, :PI1, :S1, :L, 'Torn bags', 'DAMAGED', true, 50, 1.25, 1.25, 52.5, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, hsn_code, return_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, gst_amount, cgst_amount, sgst_amount, line_total)
VALUES (:DN1, :T, (SELECT id FROM purchase_invoice_lines WHERE invoice_id = :PI1), :P1, '3102', 5, 'BAG', 10, 50, 5, 2.5, 1.25, 1.25, 52.5);
SELECT post_purchase_return(:DN1);
SELECT t_eq('A-1 = 100 - 30 sold + 6 back - 5 to supplier', t_qty('A-1'), 71);

-- ── 3. movements between locations ──
-- 20 bags of A-1 to the second godown: 18 arrive, 1 damaged, 1 short
SELECT t_xfer('TR-INV-1', :L, :L2, 'A-1', 20);
SELECT receive_stock_transfer((SELECT id FROM stock_transfers WHERE transfer_no = 'TR-INV-1'),
   jsonb_build_array(jsonb_build_object('item_id', (SELECT i.id FROM stock_transfer_items i JOIN stock_transfers t ON t.id = i.transfer_id
     WHERE t.transfer_no = 'TR-INV-1'), 'received', 18, 'damaged', 1)), 'One torn, one missing');
SELECT t_eq('transfer: A-1 at the second godown', t_qty('A-1', :L2), 18);
SELECT t_eq('transfer: A-1 at the main godown', t_qty('A-1', :L), 51);
-- 30 bags of OP-1 to the C&F depot, all arrive; 10 are sold straight from the depot
SELECT t_xfer('TR-INV-2', :L, :CF, 'OP-1', 30);
SELECT receive_stock_transfer((SELECT id FROM stock_transfers WHERE transfer_no = 'TR-INV-2'),
   jsonb_build_array(jsonb_build_object('item_id', (SELECT i.id FROM stock_transfer_items i JOIN stock_transfers t ON t.id = i.transfer_id
     WHERE t.transfer_no = 'TR-INV-2'), 'received', 30, 'damaged', 0)));
SELECT t_si(gen_random_uuid(), gen_random_uuid(), 'SI-INV-CF', :CF, 'OP-1', 10);
UPDATE sales_invoices SET cf_delivery_order_ref = 'DO-INV-1', cf_withdrawal_req_no = 'REQ-INV-1' WHERE invoice_number = 'SI-INV-CF';
SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-INV-CF'));
SELECT t_eq('C&F: OP-1 at the depot', t_qty('OP-1', :CF), 20);
SELECT t_eq('C&F: vw_cf_stock agrees', (SELECT SUM(system_qty) FROM vw_cf_stock WHERE location_id = :CF), 20);

-- ── 4. corrections ──
SELECT post_stock_adjustment(:O, NULL, CURRENT_DATE, :P2, t_bid('W-1'), :L, 'DAMAGE', -2, 'Rats got two bags');
SELECT post_stock_adjustment(:O, NULL, CURRENT_DATE, :P2, t_bid('W-1'), :L, 'RECOUNT', 1, 'One bag found on recount');
-- stock journal: 5 seed bags out, 5 urea bags in (value carried across)
SELECT post_stock_journal(:O, CURRENT_DATE, :L, 'Supplier delivered urea against the seed bill',
   jsonb_build_array(jsonb_build_object('batch_id', t_bid('W-1'), 'qty', 5)),
   jsonb_build_array(jsonb_build_object('product_id', :P1, 'qty', 5, 'batch_number', 'SJ-1')));
SELECT t_eq('W-1 = 60 - 2 + 1 - 5', t_qty('W-1'), 54);
SELECT t_eq('stock journal batch', t_qty('SJ-1'), 5);
-- batch put on hold and released (no stock movement)
SELECT set_batch_status(t_bid('W-1'), 'QUARANTINE', 'Suspected germination problem');
SELECT set_batch_status(t_bid('W-1'), 'OPEN', 'Lab test passed');
-- a batch on hold cannot be sold or sent anywhere
SELECT set_batch_status(t_bid('A-3'), 'QUARANTINE', 'Caked bags reported');
SELECT t_si(gen_random_uuid(), gen_random_uuid(), 'SI-INV-HOLD', :L, 'A-3', 2);
SELECT t_fails('held batch cannot be sold', $q$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-INV-HOLD'))$q$, 'QUARANTINE');
SELECT t_fails('held batch cannot be transferred', $q$SELECT t_xfer('TR-INV-HOLD', '00000000-0000-0000-0000-0000000c10c1', '00000000-0000-0000-0000-0000000c10c2', 'A-3', 2)$q$, 'QUARANTINE');
SELECT t_fails('held batch cannot go out on a stock journal', $q$SELECT post_stock_journal('00000000-0000-0000-0000-0000000c10a3', CURRENT_DATE,
   '00000000-0000-0000-0000-0000000c10c1', 'Swap the caked bags', jsonb_build_array(jsonb_build_object('batch_id', t_bid('A-3'), 'qty', 2)),
   jsonb_build_array(jsonb_build_object('product_id', '00000000-0000-0000-0000-0000000c10d2', 'qty', 2)))$q$, 'QUARANTINE');
SELECT set_batch_status(t_bid('A-3'), 'OPEN', 'Bags inspected, fine');
-- stock is checked per location: A-1 has 18 bags at the second godown even though the batch holds more
SELECT t_si(gen_random_uuid(), gen_random_uuid(), 'SI-INV-L2', :L2, 'A-1', 19);
SELECT t_fails('cannot sell more than the location holds', $q$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-INV-L2'))$q$, 'stock');

-- ── 5. farmer sales ──
INSERT INTO farmer_sales(id, tenant_id, organisation_id, sale_number, sale_date, farmer_id, farmer_name, sale_at_location,
   product_id, hsn_code, batch_id, batch_number, qty_sold, unit_of_measure, selling_price_per_unit, subsidy_per_unit,
   gross_amount, total_subsidy_amount, farmer_payable_amount, gst_rate, gst_amount, net_amount, cash_received, credit_amount,
   subsidy_type, fms_dealer_id, fms_product_code, pos_transaction_id, status)
VALUES
  (:FS1, :T, :O, 'FS-INV-1', CURRENT_DATE, :FA, 'Inv Farmer', :L, :P1, '3102', t_bid('A-1'), 'A-1', 10, 'BAG', 20, 15,
   200, 150, 50, 5, 2.5, 52.5, 52.5, 0, 'NEEM_COATED_UREA', 'DLR-INV', 'UREA45', 'POS-INV-1', 'POS_RECORDED'),
  (:FS2, :T, :O, 'FS-INV-2', CURRENT_DATE, :FA, 'Inv Farmer', :L, :P1, '3102', t_bid('A-1'), 'A-1', 4, 'BAG', 20, 15,
   80, 60, 20, 5, 1, 21, 21, 0, 'NEEM_COATED_UREA', 'DLR-INV', 'UREA45', 'POS-INV-2', 'POS_RECORDED');
SELECT post_farmer_sale(:FS1);
SELECT post_farmer_sale(:FS2);
SELECT cancel_farmer_sale(:FS2, 'Entered against the wrong farmer');
SELECT t_eq('farmer: A-1 at the main godown = 51 - 10', t_qty('A-1', :L), 41);

-- ── 6. one transfer left on the road ──
SELECT t_xfer('TR-INV-3', :L, :L2, 'A-1', 8);
SELECT t_eq('in transit: A-1 left the main godown', t_qty('A-1', :L), 33);
SELECT t_eq('in transit: rpt_stock_in_transit = 8 x 10', rpt_stock_in_transit(CURRENT_DATE), 80);

-- ── 7. fractional unit cost: 10 bags + 2 free for 100 (8.3333 each), sold one bag at a time ──
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, supplier_gstin,
   received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES ('00000000-0000-0000-0000-0000000c11a4', :T, :O, 'PI-INV-4', 'S/4', CURRENT_DATE - 2, :S1, '19AAACL7777A1Z1', :L, 100, 100, 2.5, 2.5, 105, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, free_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-0000000c11a4', :T, 1, :P1, '3102', 10, 2, 'BAG', 10, 100, 5, 2.5, 2.5, 105, 'FR-1');
SELECT post_purchase_invoice('00000000-0000-0000-0000-0000000c11a4');
SELECT t_eq('fractional: landing cost', (SELECT landing_cost_per_unit FROM batch_register WHERE id = t_bid('FR-1')), 8.3333);
DO $$ BEGIN
  FOR k IN 1..12 LOOP
    PERFORM post_sales_invoice(t_si(gen_random_uuid(), gen_random_uuid(), 'SI-FR-' || k, '00000000-0000-0000-0000-0000000c10c1', 'FR-1', 1));
  END LOOP;
END $$;
SELECT t_eq('fractional: batch sold out', t_qty('FR-1'), 0);
-- 100 went into stock, 12 x round(8.3333, 2) = 99.96 came out: 0.04 stays in GL 1020 with nothing on hand
SELECT t_eq('fractional: GL 1020 keeps 0.04 of rounding',
  t_bal('1020') - (SELECT SUM(value) FROM rpt_stock_valuation(CURRENT_DATE)) - rpt_stock_in_transit(CURRENT_DATE), 0.04);
SELECT t_fails('rounding cannot be booked for a future date', $q$SELECT post_stock_rounding('00000000-0000-0000-0000-0000000c10a3', CURRENT_DATE + 1)$q$, 'future');
SELECT t_eq('rounding booked', (post_stock_rounding(:O, CURRENT_DATE)->>'amount')::numeric, 0.04);
SELECT t_eq('rounding went to stock loss 4050', (SELECT l.debit_amount FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id
   JOIN chart_of_accounts a ON a.id = l.account_id WHERE v.reference_type = 'STOCK_ROUNDING' AND a.account_code = '4050' AND v.tenant_id = :T), 0.04);
SELECT t_fails('nothing left to round', $q$SELECT post_stock_rounding('00000000-0000-0000-0000-0000000c10a3', CURRENT_DATE)$q$, 'nothing to adjust');
-- a real error (Rs 100 posted straight to Stock in Hand) is not rounding: refused, then the entry is reversed
RESET ROLE;
SELECT _create_posted_jv(:T, :O, NULL, CURRENT_DATE, 'JOURNAL', 'TEST', NULL, 'wrong entry',
  '[{"code":"1020","debit":100},{"code":"2100","credit":100}]');
SET ROLE authenticated;
SELECT t_fails('a large difference is not rounding', $q$SELECT post_stock_rounding('00000000-0000-0000-0000-0000000c10a3', CURRENT_DATE)$q$, 'too large');
RESET ROLE;
SELECT _create_posted_jv(:T, :O, NULL, CURRENT_DATE, 'JOURNAL', 'TEST', NULL, 'reverse wrong entry',
  '[{"code":"2100","debit":100},{"code":"1020","credit":100}]');
SET ROLE authenticated;

-- ════════════════════════ every report must agree ════════════════════════
SELECT t_eq('no negative stock anywhere', (SELECT COUNT(*) FROM stock_balance WHERE balance_qty < 0), 0);
SELECT t_eq('batch current_qty = ledger balance (every batch)',
  (SELECT COUNT(*) FROM batch_register b
    WHERE b.tenant_id = :T
      AND b.current_qty IS DISTINCT FROM (SELECT COALESCE(SUM(balance_qty), 0) FROM stock_balance sb WHERE sb.batch_id = b.id)), 0);
SELECT t_eq('vw_batch_register = batch current_qty (every batch)',
  (SELECT COUNT(*) FROM vw_batch_register v JOIN batch_register b ON b.id = v.batch_id
    WHERE b.tenant_id = :T AND v.qty_on_hand IS DISTINCT FROM b.current_qty), 0);
SELECT t_eq('batch status back to OPEN after release', (SELECT (status::text = 'OPEN')::int FROM batch_register WHERE id = t_bid('W-1')), 1);
SELECT t_eq('vw_stock_summary = stock_balance (every product + location)',
  (SELECT COUNT(*) FROM vw_stock_summary v
    WHERE v.tenant_id = :T
      AND v.qty_on_hand IS DISTINCT FROM (SELECT SUM(balance_qty) FROM stock_balance sb
                                          WHERE sb.product_id = v.product_id AND sb.location_id IS NOT DISTINCT FROM v.location_id)), 0);
SELECT t_eq('get_stock_balance = stock_balance (every batch + location)',
  (SELECT COUNT(*) FROM stock_balance sb
    WHERE sb.tenant_id = :T AND get_stock_balance(:T, sb.product_id, sb.location_id, sb.batch_id) IS DISTINCT FROM sb.balance_qty), 0);
SELECT t_eq('vw_stock_ledger last running balance = stock on hand (every product + location)',
  (SELECT COUNT(*) FROM (
     SELECT DISTINCT ON (product_id, location_id) product_id, location_id, running_balance
       FROM vw_stock_ledger v
      WHERE v.tenant_id = :T
      ORDER BY product_id, location_id, (SELECT movement_ts FROM stock_ledger WHERE id = v.txn_id) DESC, txn_id DESC) x
    WHERE x.running_balance IS DISTINCT FROM (SELECT SUM(balance_qty) FROM stock_balance sb
                                              WHERE sb.product_id = x.product_id AND sb.location_id IS NOT DISTINCT FROM x.location_id)), 0);
SELECT t_eq('valuation qty = stock_balance (every batch + location)',
  (SELECT COUNT(*) FROM (
     SELECT sb.batch_id, sb.location_id, sb.balance_qty, v.qty
       FROM (SELECT * FROM stock_balance WHERE tenant_id = :T AND balance_qty <> 0) sb
       FULL JOIN rpt_stock_valuation(CURRENT_DATE) v ON v.batch_id = sb.batch_id AND v.location_id = sb.location_id) x
    WHERE x.balance_qty IS DISTINCT FROM x.qty), 0);
SELECT t_eq('valuation units total', (SELECT SUM(qty) FROM rpt_stock_valuation(CURRENT_DATE)),
  (SELECT SUM(balance_qty) FROM stock_balance WHERE tenant_id = :T));
SELECT t_eq('ageing qty total = valuation', (SELECT SUM(qty) FROM rpt_stock_ageing(CURRENT_DATE)),
  (SELECT SUM(qty) FROM rpt_stock_valuation(CURRENT_DATE)));
SELECT t_eq('ageing value total = valuation', (SELECT SUM(value) FROM rpt_stock_ageing(CURRENT_DATE)),
  (SELECT SUM(value) FROM rpt_stock_valuation(CURRENT_DATE)));
SELECT t_eq('GL 1020 = stock at batch cost + in transit',
  (SELECT SUM(value) FROM rpt_stock_valuation(CURRENT_DATE)) + rpt_stock_in_transit(CURRENT_DATE), t_bal('1020'));
SELECT t_eq('GL 2005 cleared by the memo settlement', t_bal('2005'), 0);
SELECT t_eq('books balance', (SELECT SUM(period_debit) - SUM(period_credit) FROM vw_trial_balance), 0);
-- as of a past date (after the purchases, before the memo bill and everything after it)
SELECT t_eq('as of 6 days ago: GL 1020 = valuation + in transit',
  (SELECT COALESCE(SUM(value), 0) FROM rpt_stock_valuation(CURRENT_DATE - 6)) + rpt_stock_in_transit(CURRENT_DATE - 6), t_bal_at('1020', CURRENT_DATE - 6));
SELECT t_eq('as of 6 days ago: valuation = 450 + 1000 + 1200 + 320', (SELECT SUM(value) FROM rpt_stock_valuation(CURRENT_DATE - 6)), 2970);
SELECT t_eq('as of 6 days ago: ageing = valuation', (SELECT SUM(value) FROM rpt_stock_ageing(CURRENT_DATE - 6)), 2970);
SELECT t_eq('fert ledger opening of a later window = closing of the earlier one',
  (SELECT SUM(opening) FROM rpt_fert_ledger(CURRENT_DATE - 6, CURRENT_DATE, true)),
  (SELECT SUM(closing) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE - 7, true)));
-- statutory ledger (fertilizers): closing = ledger, and opening + ins - outs = closing for every row
SELECT t_eq('fert ledger closing = urea on hand (own + C&F; in transit excluded)',
  (SELECT SUM(closing) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE, false)),
  (SELECT SUM(balance_qty) FROM stock_balance WHERE product_id = :P1));
SELECT t_eq('fert ledger rows add up',
  (SELECT COUNT(*) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE, true)
    WHERE opening + receipt_own + receipt_cf + opening_entry + transfer_in + sales_return + excess + other_in
        - sale_wholesale - sale_retail - sale_farmer - sale_other - purchase_return - transfer_out - damaged - expired - shortage - other_out
        IS DISTINCT FROM closing), 0);
SELECT t_eq('fert ledger, all categories: closing = everything on hand',
  (SELECT SUM(closing) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE, true)),
  (SELECT SUM(balance_qty) FROM stock_balance WHERE tenant_id = :T));
-- a cancelled farmer sale stays a sale on its own date and comes back as a return on the cancellation date
-- (so a period already reported is never rewritten)
SELECT t_eq('fert ledger: farmer sales 10 + 4 (later cancelled)', (SELECT SUM(sale_farmer) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE, false)), 14);
SELECT t_eq('fert ledger: returns = 6 credit note + 4 farmer sale cancelled', (SELECT SUM(sales_return) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE, false)), 10);
SELECT t_eq('fert ledger: retail sales 5 + 30 + 10 from C&F + 12 single bags', (SELECT SUM(sale_retail) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE, false)), 57);
SELECT t_eq('fert ledger: purchase return', (SELECT SUM(purchase_return) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE, false)), 5);
-- custody: on hand + in transit = everything we own
SELECT t_eq('custody total = on hand + in transit', (SELECT SUM(qty) FROM vw_stock_custody WHERE organisation_id = :O),
  (SELECT SUM(balance_qty) FROM stock_balance WHERE tenant_id = :T) + 8);
-- COGS: cost of everything that left through sales, less what came back, plus the memo cost difference on units sold
-- before the bill (5 x (8.50 - 8.00))
SELECT t_eq('COGS = cost of goods sold',
  t_bal('4001') + t_bal('4002'),
  (SELECT SUM(CASE WHEN sl.movement_type IN ('SALE', 'FMS_SUBSIDY_OUT') THEN 1 ELSE -1 END * round(sl.qty * b.landing_cost_per_unit, 2))
     FROM stock_ledger sl JOIN batch_register b ON b.id = sl.batch_id
    WHERE sl.tenant_id = :T AND sl.movement_type IN ('SALE', 'FMS_SUBSIDY_OUT', 'RETURN_FROM_SALE', 'FMS_RETURN')) + 2.5);

RESET ROLE;
