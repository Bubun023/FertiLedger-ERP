-- ============================================================
-- Phase C (migration 060): C&F receipt acknowledgement, claims, ownership / custody view,
-- direct dispatch from C&F, delivery proof, monthly C&F statement vs iFMS, and the admin
-- override of a BLOCKED sale. Run like the other e2e tests (run_db_tests.sh).
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000b601'''
\set U   '''00000000-0000-0000-0000-00000000b602'''
\set O   '''00000000-0000-0000-0000-00000000b603'''
\set UV  '''00000000-0000-0000-0000-00000000b604'''
\set US  '''00000000-0000-0000-0000-00000000b605'''
\set T2  '''00000000-0000-0000-0000-00000000b611'''
\set U2  '''00000000-0000-0000-0000-00000000b612'''
\set WH  '''00000000-0000-0000-0000-00000000b6c1'''
\set CF  '''00000000-0000-0000-0000-00000000b6c2'''
\set DMG '''00000000-0000-0000-0000-00000000b6c3'''
\set UREA '''00000000-0000-0000-0000-00000000b6d1'''
\set SUP '''00000000-0000-0000-0000-00000000b6e1'''
\set AG  '''00000000-0000-0000-0000-00000000b6e2'''
\set RT  '''00000000-0000-0000-0000-00000000b6e3'''
\set RT2 '''00000000-0000-0000-0000-00000000b6e4'''
\set BAD '''00000000-0000-0000-0000-00000000b6e5'''
\set UNC '''00000000-0000-0000-0000-00000000b6e6'''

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
-- stock of the urea product at a location
CREATE OR REPLACE FUNCTION public.t_at(loc uuid) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(balance_qty), 0) FROM stock_balance WHERE location_id = loc $$;
-- new draft sales invoice: one urea line of qty bags at 15, batch by number
CREATE OR REPLACE FUNCTION public.t_si(no text, cust uuid, loc uuid, qty numeric, batch text) RETURNS uuid
LANGUAGE plpgsql AS $$
DECLARE id uuid := gen_random_uuid(); tx numeric := qty * 15; g numeric := round(qty * 15 * 0.025, 2);
BEGIN
  INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
     gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
  VALUES (id, '00000000-0000-0000-0000-00000000b601', '00000000-0000-0000-0000-00000000b603', no, CURRENT_DATE, 'CREDIT', cust, loc,
     tx, tx, g, g, tx + 2 * g, 'DRAFT');
  INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
     taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
  VALUES (id, '00000000-0000-0000-0000-00000000b601', 1, '00000000-0000-0000-0000-00000000b6d1', '3102',
     (SELECT b.id FROM batch_register b WHERE b.batch_number = batch), qty, 'BAG', 15, tx, 5, g, g, tx + 2 * g);
  RETURN id;
END $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_at(uuid), public.t_si(text,uuid,uuid,numeric,text) TO authenticated;

-- ── setup (as superuser) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'cfd-1', 'CFD One'), (:T2, 'cfd-2', 'CFD Two');
SELECT onboard_tenant(:T, 'CFD One');
SELECT onboard_tenant(:T2, 'CFD Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@cfd.test'), (:UV, 'v@cfd.test'), (:US, 's@cfd.test'), (:U2, 'b@cfd.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES
  (:U, :T, 'CFD Admin'), (:UV, :T, 'CFD Viewer'), (:US, :T, 'CFD Stores'), (:U2, :T2, 'Other Admin');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi Wholesale');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'STOCK_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';

INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, fert_authorization) VALUES
  (:SUP, :T, :O, 'Fertilizer Company Ltd', 'SUPPLIER', NULL),
  (:AG,  :T, :O, 'Sharma C&F Agency', 'CF_AGENT', NULL),
  (:RT,  :T, :O, 'Village Shop', 'CUSTOMER', 'RETAILER'),
  (:RT2, :T, :O, 'Village Shop Godown 2', 'CUSTOMER', 'RETAILER'),
  (:BAD, :T, :O, 'Unlicensed Dealer', 'CUSTOMER', 'WHOLESALER'),
  (:UNC, :T, :O, 'Unclassified Buyer', 'CUSTOMER', NULL);
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type, code, custodian_party_id) VALUES
  (:WH,  :T, :O, 'Main Godown', 'OWN', 'WH1', NULL),
  (:CF,  :T, :O, 'Sharma C&F Depot', 'CF_DEPOT', 'CF1', :AG),
  (:DMG, :T, :O, 'Damaged Stock', 'DAMAGED', 'DM1', NULL);
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required,
                     pack_size, pack_uom, manufacturer, fms_product_code, fertilizer_ext) VALUES
  (:UREA, :T, :O, 'Urea 50kg', 'FERTILIZER', '3102', 'BAG', 5, true, 50, 'KG', 'IFFCO', 'U01',
   '{"fertilizer_grade":"46-0-0","is_subsidised":true}');
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, entity_type, entity_id, verification_status, status) VALUES
  (:T, :O, 'AG-R-1', 'FERTILIZER_RETAIL', CURRENT_DATE - 30, CURRENT_DATE + 365, 'PARTY', :RT,  'VERIFIED', 'ACTIVE'),
  (:T, :O, 'AG-R-2', 'FERTILIZER_RETAIL', CURRENT_DATE - 30, CURRENT_DATE + 365, 'PARTY', :RT2, 'VERIFIED', 'ACTIVE');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),
 ('2001','Creditors','LIABILITY'),('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('3020','Other Income','INCOME'),
 ('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),('4050','Transit Loss','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── purchases: 100 bags billed straight into the C&F depot, 50 into our godown ──
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status) VALUES
  ('00000000-0000-0000-0000-00000000b6f1', :T, :O, 'PI-CF-1', CURRENT_DATE, :SUP, :CF, 1000, 1000, 25, 25, 1050, 'DRAFT'),
  ('00000000-0000-0000-0000-00000000b6f2', :T, :O, 'PI-WH-1', CURRENT_DATE, :SUP, :WH,  500,  500, 12.5, 12.5, 525, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number) VALUES
  ('00000000-0000-0000-0000-00000000b6f1', :T, 1, :UREA, '3102', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'U-1'),
  ('00000000-0000-0000-0000-00000000b6f2', :T, 1, :UREA, '3102',  50, 'BAG', 10,  500, 5, 12.5, 12.5, 525, 'U-2');
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000b6f1');
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000b6f2');
SELECT t_eq('purchase: stock sits at the C&F depot, no receipt at our godown', t_at(:CF), 100);
SELECT t_eq('purchase: own godown has only its own receipt', t_at(:WH), 50);

-- ── 1. C&F receipt acknowledgement ──
SELECT t_eq('pending: the C&F receipt waits for acknowledgement', (SELECT count(*) FROM vw_cf_receipts_pending), 1);
SELECT t_eq('pending: shows the booked quantity', (SELECT qty FROM vw_cf_receipts_pending), 100);
SELECT t_txt('pending: names the agent', (SELECT cf_agent_name FROM vw_cf_receipts_pending), 'Sharma C&F Agency');
\set CFL '(SELECT id FROM stock_ledger WHERE source_document_no = ''PI-CF-1'')'
\set WHL '(SELECT id FROM stock_ledger WHERE source_document_no = ''PI-WH-1'')'
SELECT t_fails('ack needs the agent''s reference',
  format($f$SELECT acknowledge_cf_receipt(' ', CURRENT_DATE, jsonb_build_array(jsonb_build_object('ledger_id', %L)))$f$, :CFL), 'acknowledgement reference');
SELECT t_fails('ack cannot be dated in the future',
  format($f$SELECT acknowledge_cf_receipt('CF-GRN-1', CURRENT_DATE + 1, jsonb_build_array(jsonb_build_object('ledger_id', %L)))$f$, :CFL), 'future');
SELECT t_fails('ack cannot exceed what was booked',
  format($f$SELECT acknowledge_cf_receipt('CF-GRN-1', CURRENT_DATE, jsonb_build_array(jsonb_build_object('ledger_id', %L, 'received', 100, 'damaged', 1)), 'one extra')$f$, :CFL), 'more than');
SELECT t_fails('a short receipt needs a remark',
  format($f$SELECT acknowledge_cf_receipt('CF-GRN-1', CURRENT_DATE, jsonb_build_array(jsonb_build_object('ledger_id', %L, 'received', 97, 'damaged', 1)))$f$, :CFL), 'remark');
SELECT t_fails('own-godown receipts are not C&F receipts',
  format($f$SELECT acknowledge_cf_receipt('CF-GRN-1', CURRENT_DATE, jsonb_build_array(jsonb_build_object('ledger_id', %L)))$f$, :WHL), 'not booked at a C&F');
SELECT t_fails('the stores user is allowed, the viewer is not', $$SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000b604', false),
  acknowledge_cf_receipt('X', CURRENT_DATE, jsonb_build_array(jsonb_build_object('ledger_id', (SELECT id FROM stock_ledger WHERE source_document_no = 'PI-CF-1'))))$$, 'permission');
SELECT set_config('request.jwt.claim.sub', :U, false);

SELECT t_eq('ack: 97 received, 1 damaged, 1 line acknowledged', acknowledge_cf_receipt('CF-GRN-1', CURRENT_DATE,
  jsonb_build_array(jsonb_build_object('ledger_id', (SELECT id FROM stock_ledger WHERE source_document_no = 'PI-CF-1'), 'received', 97, 'damaged', 1)),
  'One bag torn, two missing on arrival'), 1);
SELECT t_eq('ack: shortage derived', (SELECT shortage_qty FROM cf_receipt_acks), 2);
SELECT t_eq('ack: nothing pending now', (SELECT count(*) FROM vw_cf_receipts_pending), 0);
SELECT t_eq('ack: stock is NOT changed automatically', t_at(:CF), 100);
SELECT t_fails('ack only once',
  format($f$SELECT acknowledge_cf_receipt('CF-GRN-1', CURRENT_DATE, jsonb_build_array(jsonb_build_object('ledger_id', %L)))$f$, :CFL), 'already acknowledged');

-- ── 2. claims ──
SELECT t_eq('claim: opened automatically for the 3 bags lost', (SELECT qty FROM cf_claims WHERE source = 'RECEIPT_ACK'), 3);
SELECT t_eq('claim: valued at batch cost (3 x 10)', (SELECT claim_value FROM cf_claims WHERE source = 'RECEIPT_ACK'), 30);
SELECT t_txt('claim: type', (SELECT claim_type FROM cf_claims WHERE source = 'RECEIPT_ACK'), 'SHORTAGE_AND_DAMAGE');
SELECT t_eq('claim: against the supplier', (SELECT count(*) FROM cf_claims WHERE against_party_id = :SUP), 1);
SELECT t_eq('claim: linked from the acknowledgement', (SELECT count(*) FROM cf_receipt_acks k JOIN cf_claims c ON c.id = k.claim_id), 1);
\set CL1 '(SELECT id FROM cf_claims WHERE claim_no = ''CFC-00001'')'
SELECT t_fails('submit needs a claim letter reference', format($f$SELECT update_cf_claim(%L, 'SUBMITTED')$f$, :CL1), 'reference');
SELECT update_cf_claim((SELECT id FROM cf_claims WHERE claim_no = 'CFC-00001'), 'SUBMITTED', NULL, 'CLM/2026/01');
SELECT t_fails('settle needs the amount', format($f$SELECT update_cf_claim(%L, 'SETTLED', NULL, 'CN-77')$f$, :CL1), 'amount');
SELECT t_fails('a viewer cannot settle claims', $$SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000b604', false),
  update_cf_claim((SELECT id FROM cf_claims WHERE claim_no = 'CFC-00001'), 'SETTLED', 30, 'CN-77')$$, 'permission');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT update_cf_claim((SELECT id FROM cf_claims WHERE claim_no = 'CFC-00001'), 'SETTLED', 30, 'CN-77', 'Supplier credit note received');
SELECT t_txt('claim settled', (SELECT status FROM cf_claims WHERE claim_no = 'CFC-00001'), 'SETTLED');
SELECT t_fails('a settled claim is final', format($f$SELECT update_cf_claim(%L, 'REJECTED', NULL, NULL, 'changed our mind')$f$, :CL1), 'already SETTLED');
SELECT t_fails('manual claim needs a description', $$SELECT raise_cf_claim('00000000-0000-0000-0000-00000000b6c2', '00000000-0000-0000-0000-00000000b6e2',
  'HANDLING', NULL, NULL, 0, 500, 'short')$$, '10 characters');
SELECT raise_cf_claim(:CF, :AG, 'HANDLING', NULL, NULL, 0, 500, 'Excess handling charge billed in November');
SELECT t_eq('manual claim numbered in sequence', (SELECT count(*) FROM cf_claims WHERE claim_no = 'CFC-00002' AND status = 'OPEN'), 1);
SELECT t_fails('rejecting needs a reason', $$SELECT update_cf_claim((SELECT id FROM cf_claims WHERE claim_no = 'CFC-00002'), 'REJECTED')$$, '10 characters');

-- ── 3. ownership and custody ──
SELECT t_txt('custody: C&F stock held by the agent', (SELECT custody_type FROM vw_stock_custody WHERE location_id = :CF), 'CF_AGENT');
SELECT t_txt('custody: custodian named', (SELECT custodian_name FROM vw_stock_custody WHERE location_id = :CF), 'Sharma C&F Agency');
SELECT t_txt('custody: still owned by us', (SELECT owner_name FROM vw_stock_custody WHERE location_id = :CF), 'Krishi Wholesale');
SELECT t_txt('custody: own godown held by own staff', (SELECT custodian_name FROM vw_stock_custody WHERE location_id = :WH), 'Own staff');
SELECT t_eq('custody: value at cost (100 x 10)', (SELECT value_at_cost FROM vw_stock_custody WHERE location_id = :CF), 1000);

INSERT INTO stock_transfers(id, tenant_id, organisation_id, transfer_no, transfer_type, source_location_id, destination_location_id, cnf_withdrawal_req_no)
VALUES ('00000000-0000-0000-0000-00000000b6a1', :T, :O, 'WD-1', 'CNF_TO_OWN_WAREHOUSE', :CF, :WH, 'REQ-1');
INSERT INTO stock_transfer_items(tenant_id, transfer_id, product_id, source_batch_id, unit_of_measure, requested_qty)
VALUES (:T, '00000000-0000-0000-0000-00000000b6a1', :UREA, (SELECT id FROM batch_register WHERE batch_number = 'U-1'), 'BAG', 20);
SELECT t_eq('custody: a draft withdrawal is only requested', (SELECT requested_qty FROM vw_stock_custody WHERE location_id = :CF), 20);
SELECT t_eq('custody: ... and does not reduce what is available', (SELECT available_for_sale FROM vw_stock_custody WHERE location_id = :CF), 100);
SELECT approve_stock_transfer('00000000-0000-0000-0000-00000000b6a1', 'CO-APP-1');
SELECT t_eq('custody: an approved withdrawal reserves stock', (SELECT reserved_qty FROM vw_stock_custody WHERE location_id = :CF), 20);
SELECT t_eq('custody: available = on hand - reserved', (SELECT available_for_sale FROM vw_stock_custody WHERE location_id = :CF), 80);
SELECT rpc_dispatch_stock_transfer(:T, '00000000-0000-0000-0000-00000000b6a1', :U);
SELECT t_eq('custody: dispatched stock shows in transit to the godown',
  (SELECT qty FROM vw_stock_custody WHERE stock_position = 'IN_TRANSIT' AND location_id = :WH), 20);
SELECT t_eq('custody: in-transit stock is not for sale',
  (SELECT available_for_sale FROM vw_stock_custody WHERE stock_position = 'IN_TRANSIT'), 0);
SELECT t_eq('custody: C&F on hand after dispatch', (SELECT qty FROM vw_stock_custody WHERE location_id = :CF AND stock_position = 'ON_HAND'), 80);
SELECT t_eq('custody: on hand + in transit = everything we own',
  (SELECT SUM(qty) FROM vw_stock_custody), 150);

-- ── 4. direct dispatch from the C&F depot ──
SELECT t_si('SI-CF-1', :RT, :CF, 30, 'U-1');
UPDATE sales_invoices SET ship_to_customer_id = :RT2, ship_to_address = 'Godown 2, Village Road' WHERE invoice_number = 'SI-CF-1';
SELECT t_fails('C&F dispatch needs the company delivery order',
  $$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'))$$, 'delivery order');
UPDATE sales_invoices SET cf_delivery_order_ref = 'DO-555' WHERE invoice_number = 'SI-CF-1';
SELECT t_fails('C&F dispatch needs the withdrawal request number',
  $$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'))$$, 'withdrawal request');
UPDATE sales_invoices SET cf_withdrawal_req_no = 'REQ-2' WHERE invoice_number = 'SI-CF-1';
SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'));
SELECT t_eq('direct dispatch: stock leaves the C&F depot', t_at(:CF), 50);
SELECT t_eq('direct dispatch: nothing moves through our godown', t_at(:WH), 50);
SELECT t_eq('direct dispatch: exactly one stock movement, out of the depot',
  (SELECT count(*) FROM stock_ledger WHERE source_document_no = 'SI-CF-1' AND from_location_id = :CF AND movement_type = 'SALE'), 1);
SELECT t_eq('direct dispatch: no movement at the godown',
  (SELECT count(*) FROM stock_ledger WHERE source_document_no = 'SI-CF-1' AND (from_location_id = :WH OR to_location_id = :WH)), 0);
SELECT t_txt('register: marked as C&F direct', (SELECT dispatch_mode FROM vw_dispatch_register WHERE invoice_number = 'SI-CF-1'), 'CF_DIRECT');
SELECT t_txt('register: bill-to is the buyer', (SELECT bill_to_name FROM vw_dispatch_register WHERE invoice_number = 'SI-CF-1'), 'Village Shop');
SELECT t_txt('register: ship-to is the receiver', (SELECT ship_to_name FROM vw_dispatch_register WHERE invoice_number = 'SI-CF-1'), 'Village Shop Godown 2');
SELECT t_txt('register: delivery pending', (SELECT delivery_status FROM vw_dispatch_register WHERE invoice_number = 'SI-CF-1'), 'PENDING');

SELECT t_si('SI-DMG', :RT, :DMG, 1, 'U-1');
SELECT t_fails('stock at a damaged location cannot be sold',
  $$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-DMG'))$$, 'cannot be sold');
SELECT t_si('SI-WH-1', :RT, :WH, 5, 'U-2');
SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-WH-1'));
SELECT t_txt('own-godown sale needs no C&F references', (SELECT dispatch_mode FROM vw_dispatch_register WHERE invoice_number = 'SI-WH-1'), 'OWN_WAREHOUSE');

-- ── 5. delivery proof ──
SELECT t_fails('delivery only for posted invoices', $$SELECT confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-DMG'),
  'DELIVERED', CURRENT_DATE, 'Ramesh', 'POD-1')$$, 'posted invoice');
SELECT t_fails('delivery date cannot be in the future', $$SELECT confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'),
  'DELIVERED', CURRENT_DATE + 1, 'Ramesh', 'POD-1')$$, 'future');
SELECT t_fails('delivery needs proof', $$SELECT confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'),
  'DELIVERED', CURRENT_DATE, 'Ramesh', ' ')$$, 'proof of delivery');
SELECT t_fails('a refusal needs an explanation', $$SELECT confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'),
  'REFUSED', CURRENT_DATE, 'Ramesh', 'POD-1')$$, 'Explain');
SELECT t_fails('receiver mobile is validated', $$SELECT confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'),
  'DELIVERED', CURRENT_DATE, 'Ramesh', 'POD-1', NULL, '12345')$$, 'mobile');
SELECT t_fails('a viewer cannot record deliveries', $$SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000b604', false),
  confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'), 'DELIVERED', CURRENT_DATE, 'Ramesh', 'POD-1')$$, 'permission');
SELECT set_config('request.jwt.claim.sub', :US, false);   -- stores (inventory.create) may record it
SELECT confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'),
  'DELIVERED', CURRENT_DATE, 'Ramesh Kumar', 'LR-9001', NULL, '+91 98765 43210', 'wb 12 ab 3456');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_txt('delivery: mobile normalised', (SELECT receiver_phone FROM sales_deliveries), '9876543210');
SELECT t_txt('delivery: vehicle normalised', (SELECT vehicle_number FROM sales_deliveries), 'WB12AB3456');
SELECT t_eq('delivery: receiver defaults to the ship-to party', (SELECT count(*) FROM sales_deliveries WHERE receiver_party_id = :RT2), 1);
SELECT t_txt('register: delivered', (SELECT delivery_status FROM vw_dispatch_register WHERE invoice_number = 'SI-CF-1'), 'DELIVERED');
SELECT t_fails('delivery recorded once', $$SELECT confirm_sales_delivery((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-CF-1'),
  'DELIVERED', CURRENT_DATE, 'Ramesh', 'POD-2')$$, 'already recorded');

-- ── 6. blocked / held sales: only an admin can release them ──
SELECT t_si('SI-BAD', :BAD, :WH, 5, 'U-2');
SELECT t_fails('unlicensed wholesaler is blocked', $$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-BAD'))$$, 'Sale blocked');
SELECT t_fails('unblocking needs the written approval reference', $$SELECT approve_sale_eligibility_override(
  (SELECT id FROM sales_invoices WHERE invoice_number = 'SI-BAD'), 'District officer allowed one-off supply')$$, 'written approval');
SELECT t_fails('a non-admin cannot unblock', $$SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000b605', false),
  approve_sale_eligibility_override((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-BAD'), 'District officer allowed one-off supply', 'DAO/45/2026')$$, 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_txt('admin unblocks with an approval reference', approve_sale_eligibility_override(
  (SELECT id FROM sales_invoices WHERE invoice_number = 'SI-BAD'), 'District officer allowed one-off supply', 'DAO/45/2026'), 'BLOCK');
SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-BAD'));
SELECT t_txt('report shows the unblock and its reference',
  (SELECT override_level || ' ' || override_approval_ref FROM vw_sales_licence_check WHERE invoice_number = 'SI-BAD'), 'BLOCK DAO/45/2026');

SELECT t_si('SI-UNC', :UNC, :WH, 2, 'U-2');
SELECT t_fails('unclassified buyer is on hold', $$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-UNC'))$$, 'on hold');
SELECT t_txt('a hold is released without a reference', approve_sale_eligibility_override(
  (SELECT id FROM sales_invoices WHERE invoice_number = 'SI-UNC'), 'Classification pending, buyer known for years'), 'HOLD');
SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-UNC'));

SELECT t_si('SI-OK', :RT, :WH, 1, 'U-2');
SELECT t_fails('no override for a sale that passes', $$SELECT approve_sale_eligibility_override(
  (SELECT id FROM sales_invoices WHERE invoice_number = 'SI-OK'), 'Not needed at all here')$$, 'no override is needed');

-- a HOLD override does not cover a sale that is later BLOCKED (licence suspended after the override)
SELECT t_si('SI-RT2', :RT2, :WH, 1, 'U-2');
RESET ROLE;
UPDATE parties SET fert_authorization = NULL WHERE id = :RT2;
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT approve_sale_eligibility_override((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-RT2'), 'Classification is being updated now');
RESET ROLE;
UPDATE parties SET fert_authorization = 'RETAILER' WHERE id = :RT2;
UPDATE licences SET status = 'SUSPENDED' WHERE licence_number = 'AG-R-2';
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('a hold override does not release a block', $$SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-RT2'))$$, 'Sale blocked');

-- ── 7. monthly C&F statement vs iFMS ──
-- iFMS: 2.5 MT of urea at warehouse CF1 = 50 bags of 50 kg
SELECT import_ifms_stock(:O, 'ifms-dec.csv', 'DLR-1', CURRENT_DATE, CURRENT_DATE, 'MT',
  '[{"product_code":"U01","warehouse":"CF1","opening":0,"receipts":5,"sales":1.5,"closing":2.5}]');
SELECT t_fails('statements are for C&F locations only', $$SELECT record_cf_monthly_statement('00000000-0000-0000-0000-00000000b6c1',
  CURRENT_DATE, CURRENT_DATE, 'ST-1', '[]')$$, 'not a C&F location');
SELECT t_fails('period cannot end in the future', $$SELECT record_cf_monthly_statement('00000000-0000-0000-0000-00000000b6c2',
  CURRENT_DATE, CURRENT_DATE + 1, 'ST-1', '[]')$$, 'future');
SELECT t_fails('statement needs a reference', $$SELECT record_cf_monthly_statement('00000000-0000-0000-0000-00000000b6c2',
  CURRENT_DATE, CURRENT_DATE, '', '[]')$$, 'reference');
SELECT t_fails('charges cannot be negative', $$SELECT record_cf_monthly_statement('00000000-0000-0000-0000-00000000b6c2',
  CURRENT_DATE, CURRENT_DATE, 'ST-1', '[]', -1)$$, 'negative');
SELECT t_fails('product total and batch lines not both', format($f$SELECT record_cf_monthly_statement('00000000-0000-0000-0000-00000000b6c2',
  CURRENT_DATE, CURRENT_DATE, 'ST-1', jsonb_build_array(
    jsonb_build_object('product_id', '00000000-0000-0000-0000-00000000b6d1', 'cf_qty', 48),
    jsonb_build_object('product_id', '00000000-0000-0000-0000-00000000b6d1', 'batch_id', %L, 'cf_qty', 48)))$f$,
  (SELECT id FROM batch_register WHERE batch_number = 'U-1')), 'not both');

-- the agent reports 48 bags of batch U-1 (books: 50)
SELECT record_cf_monthly_statement(:CF, CURRENT_DATE, CURRENT_DATE, 'SHARMA/DEC/26',
  jsonb_build_array(jsonb_build_object('product_id', :UREA, 'batch_id', (SELECT id FROM batch_register WHERE batch_number = 'U-1'), 'cf_qty', 48)),
  1200, 800, 0, 'December statement');
SELECT t_eq('statement: batch line ERP 50', (SELECT erp_qty FROM cf_monthly_statement_lines WHERE line_level = 'BATCH'), 50);
SELECT t_eq('statement: batch line agent 48', (SELECT cf_qty FROM cf_monthly_statement_lines WHERE line_level = 'BATCH'), 48);
SELECT t_eq('statement: batch difference', (SELECT cf_diff FROM cf_monthly_statement_lines WHERE line_level = 'BATCH'), -2);
SELECT t_eq('statement: iFMS converted to bags', (SELECT ifms_qty FROM cf_monthly_statement_lines WHERE line_level = 'PRODUCT'), 50);
SELECT t_eq('statement: iFMS agrees with the books', (SELECT ifms_diff FROM cf_monthly_statement_lines WHERE line_level = 'PRODUCT'), 0);
SELECT t_eq('statement: differences counted (batch + product)', (SELECT lines_with_difference FROM cf_monthly_statements), 2);
SELECT t_eq('statement: in transit out of the depot', (SELECT in_transit_out_qty FROM cf_monthly_statements), 20);
SELECT t_eq('statement: no pending withdrawals (WD-1 is in transit)', (SELECT pending_withdrawal_count FROM cf_monthly_statements), 0);
SELECT t_eq('statement: no unacknowledged receipts', (SELECT pending_ack_count FROM cf_monthly_statements), 0);
SELECT t_eq('statement: all dispatches delivered', (SELECT undelivered_count FROM cf_monthly_statements), 0);
SELECT t_eq('statement: open claims at the depot', (SELECT open_claims_count FROM cf_monthly_statements), 1);
SELECT t_eq('statement: open claim value', (SELECT open_claims_value FROM cf_monthly_statements), 500);
SELECT t_eq('statement: charges recorded', (SELECT handling_charges + storage_charges FROM cf_monthly_statements), 2000);
SELECT t_eq('statement: nothing changed in stock', t_at(:CF), 50);
SELECT t_fails('closing with differences needs a note', $$SELECT close_cf_monthly_statement((SELECT id FROM cf_monthly_statements))$$, 'difference');
SELECT t_fails('overlapping period rejected', $$SELECT record_cf_monthly_statement('00000000-0000-0000-0000-00000000b6c2',
  CURRENT_DATE - 1, CURRENT_DATE, 'ST-2', '[]')$$, 'overlaps');

-- revised statement from the agent: 50 bags -> replaces the open one
SELECT record_cf_monthly_statement(:CF, CURRENT_DATE, CURRENT_DATE, 'SHARMA/DEC/26-R1',
  jsonb_build_array(jsonb_build_object('product_id', :UREA, 'cf_qty', 50)), 1200, 800);
SELECT t_eq('revised: still one statement for the period', (SELECT count(*) FROM cf_monthly_statements), 1);
SELECT t_eq('revised: product total used for the product line', (SELECT cf_qty FROM cf_monthly_statement_lines WHERE line_level = 'PRODUCT'), 50);
SELECT t_eq('revised: batch line not reported by batch', (SELECT count(*) FROM cf_monthly_statement_lines WHERE line_level = 'BATCH' AND cf_qty IS NULL), 1);
SELECT t_eq('revised: no differences', (SELECT lines_with_difference FROM cf_monthly_statements), 0);
SELECT close_cf_monthly_statement((SELECT id FROM cf_monthly_statements));
SELECT t_txt('statement closed', (SELECT status FROM cf_monthly_statements), 'CLOSED');
SELECT t_fails('a closed statement cannot be replaced', $$SELECT record_cf_monthly_statement('00000000-0000-0000-0000-00000000b6c2',
  CURRENT_DATE, CURRENT_DATE, 'ST-3', '[]')$$, 'already closed');

-- ── 8. lock-down and isolation ──
SELECT t_fails('users cannot write claims directly', $$INSERT INTO cf_claims(tenant_id, organisation_id, claim_no, claim_type, description)
  VALUES ('00000000-0000-0000-0000-00000000b601', '00000000-0000-0000-0000-00000000b603', 'X', 'OTHER', 'forged claim row')$$, 'permission denied');
SELECT t_fails('users cannot edit deliveries directly', $$UPDATE sales_deliveries SET proof_ref = 'X'$$, 'permission denied');
SELECT t_fails('users cannot call the internal claim helper', $$SELECT _new_cf_claim('00000000-0000-0000-0000-00000000b601',
  '00000000-0000-0000-0000-00000000b603', 'OTHER', NULL, NULL, NULL, NULL, 0, 1, 'MANUAL', NULL, 'x')$$, 'permission denied');
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_eq('isolation: claims', (SELECT count(*) FROM cf_claims), 0);
SELECT t_eq('isolation: acknowledgements', (SELECT count(*) FROM cf_receipt_acks), 0);
SELECT t_eq('isolation: custody view', (SELECT count(*) FROM vw_stock_custody), 0);
SELECT t_eq('isolation: dispatch register', (SELECT count(*) FROM vw_dispatch_register), 0);
SELECT t_eq('isolation: statements', (SELECT count(*) FROM cf_monthly_statements), 0);
SELECT t_fails('isolation: cannot touch the other company''s claim', $$SELECT update_cf_claim(
  (SELECT id FROM cf_claims LIMIT 1), 'SUBMITTED', NULL, 'X')$$, 'not found');
SELECT t_fails('isolation: cannot record delivery on the other company''s invoice', $$SELECT confirm_sales_delivery(
  '00000000-0000-0000-0000-00000000b6f1', 'DELIVERED', CURRENT_DATE, 'X', 'Y')$$, 'not found');

-- ── 9. books still balance ──
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_eq('books balance', (SELECT SUM(period_debit) - SUM(period_credit) FROM vw_trial_balance), 0);
RESET ROLE;
\echo E2E PASSED
