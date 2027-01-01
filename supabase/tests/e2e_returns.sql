-- ============================================================
-- Phase D (migration 061): sales return requests, compliance + goods verification, admin approval,
-- the approval gate on credit notes, and controlled re-invoicing. Run like the other e2e tests.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000b701'''
\set U   '''00000000-0000-0000-0000-00000000b702'''
\set O   '''00000000-0000-0000-0000-00000000b703'''
\set UV  '''00000000-0000-0000-0000-00000000b704'''
\set US  '''00000000-0000-0000-0000-00000000b705'''
\set UK  '''00000000-0000-0000-0000-00000000b706'''
\set UF  '''00000000-0000-0000-0000-00000000b707'''
\set T2  '''00000000-0000-0000-0000-00000000b711'''
\set U2  '''00000000-0000-0000-0000-00000000b712'''
\set WH  '''00000000-0000-0000-0000-00000000b7c1'''
\set DMG '''00000000-0000-0000-0000-00000000b7c2'''
\set UREA '''00000000-0000-0000-0000-00000000b7d1'''
\set SUP '''00000000-0000-0000-0000-00000000b7e1'''
\set C1  '''00000000-0000-0000-0000-00000000b7e2'''
\set C2  '''00000000-0000-0000-0000-00000000b7e3'''
\set SI1 '''00000000-0000-0000-0000-00000000b7a1'''
\set L1  '''00000000-0000-0000-0000-00000000b7b1'''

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
-- urea stock at a location
CREATE OR REPLACE FUNCTION public.t_rat(loc uuid) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(balance_qty), 0) FROM stock_balance WHERE location_id = loc $$;
-- request id by the party's letter reference
CREATE OR REPLACE FUNCTION public.t_rq(ref text) RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT id FROM sales_return_requests WHERE party_letter_ref = ref $$;
-- all request lines verified at qty
CREATE OR REPLACE FUNCTION public.t_vlines(rq uuid, qty numeric) RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_agg(jsonb_build_object('line_id', id, 'verified_qty', qty)) FROM sales_return_request_lines WHERE request_id = rq $$;
-- draft credit note against SI-1, one line of qty bags at 15 (5% GST)
CREATE OR REPLACE FUNCTION public.t_rcn(no text, rq uuid, goods boolean, loc uuid, qty numeric, batch text, reason text DEFAULT 'RETURN_OF_GOODS')
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE id uuid := gen_random_uuid(); tx numeric := qty * 15; g numeric := round(qty * 15 * 0.025, 2);
BEGIN
  INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id,
     goods_returned, return_to_location, taxable_amount, cgst_amount, sgst_amount, total_amount, status, return_request_id)
  VALUES (id, '00000000-0000-0000-0000-00000000b701', '00000000-0000-0000-0000-00000000b703', no, CURRENT_DATE, reason::credit_note_reason,
     '00000000-0000-0000-0000-00000000b7a1', '00000000-0000-0000-0000-00000000b7e2', goods, loc, tx, g, g, tx + 2 * g, 'DRAFT', rq);
  INSERT INTO credit_note_lines(credit_note_id, tenant_id, original_line_id, product_id, hsn_code, batch_id, return_qty, unit_of_measure,
     unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
  VALUES (id, '00000000-0000-0000-0000-00000000b701', '00000000-0000-0000-0000-00000000b7b1', '00000000-0000-0000-0000-00000000b7d1', '3102',
     (SELECT b.id FROM batch_register b WHERE b.batch_number = batch), qty, 'BAG', 15, tx, 5, g, g, tx + 2 * g);
  RETURN id;
END $$;
-- draft fresh invoice from the godown: one urea line of qty bags at 16, batch U-1
CREATE OR REPLACE FUNCTION public.t_rsi(no text, cust uuid, qty numeric, rq uuid, gst numeric DEFAULT 5, dt date DEFAULT CURRENT_DATE)
RETURNS uuid LANGUAGE plpgsql AS $$
DECLARE id uuid := gen_random_uuid(); tx numeric := qty * 16; g numeric := round(qty * 16 * gst / 200, 2);
BEGIN
  INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
     gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status, reinvoice_of_request_id)
  VALUES (id, '00000000-0000-0000-0000-00000000b701', '00000000-0000-0000-0000-00000000b703', no, dt, 'CREDIT', cust,
     '00000000-0000-0000-0000-00000000b7c1', tx, tx, g, g, tx + 2 * g, 'DRAFT', rq);
  INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
     taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
  VALUES (id, '00000000-0000-0000-0000-00000000b701', 1, '00000000-0000-0000-0000-00000000b7d1', '3102',
     (SELECT b.id FROM batch_register b WHERE b.batch_number = 'U-1'), qty, 'BAG', 16, tx, gst, g, g, tx + 2 * g);
  RETURN id;
END $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_rat(uuid), public.t_rq(text), public.t_vlines(uuid,numeric),
  public.t_rcn(text,uuid,boolean,uuid,numeric,text,text), public.t_rsi(text,uuid,numeric,uuid,numeric,date) TO authenticated;

-- ── setup (as superuser) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'ret-1', 'RET One'), (:T2, 'ret-2', 'RET Two');
SELECT onboard_tenant(:T, 'RET One');
SELECT onboard_tenant(:T2, 'RET Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@ret.test'), (:UV, 'v@ret.test'), (:US, 's@ret.test'), (:UK, 'k@ret.test'),
                                          (:UF, 'f@ret.test'), (:U2, 'b@ret.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES
  (:U, :T, 'RET Admin'), (:UV, :T, 'RET Viewer'), (:US, :T, 'RET Sales'), (:UK, :T, 'RET Stores'), (:UF, :T, 'RET Compliance'),
  (:U2, :T2, 'Other Admin');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi Returns Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UK, id, :O FROM roles WHERE tenant_id = :T AND name = 'STOCK_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UF, id, :O FROM roles WHERE tenant_id = :T AND name = 'FMS_COMPLIANCE';
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';

INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, fert_authorization) VALUES
  (:SUP, :T, :O, 'Fertilizer Company Ltd', 'SUPPLIER', NULL),
  (:C1,  :T, :O, 'Village Shop', 'CUSTOMER', 'RETAILER'),
  (:C2,  :T, :O, 'Town Agro Centre', 'CUSTOMER', 'RETAILER');
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type, code) VALUES
  (:WH,  :T, :O, 'Main Godown', 'OWN', 'WH1'),
  (:DMG, :T, :O, 'Damaged Stock', 'DAMAGED', 'DM1');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:UREA, :T, :O, 'Urea 45kg', 'FERTILIZER', '3102', 'BAG', 5, true);
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, entity_type, entity_id, verification_status, status) VALUES
  (:T, :O, 'RT-R-1', 'FERTILIZER_RETAIL', CURRENT_DATE - 30, CURRENT_DATE + 365, 'PARTY', :C1, 'VERIFIED', 'ACTIVE'),
  (:T, :O, 'RT-R-2', 'FERTILIZER_RETAIL', CURRENT_DATE - 30, CURRENT_DATE + 365, 'PARTY', :C2, 'VERIFIED', 'ACTIVE');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),
 ('2001','Creditors','LIABILITY'),('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('3020','Other Income','INCOME'),
 ('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),('4050','Transit Loss','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- 100 bags in, 40 sold to the Village Shop at 15
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES ('00000000-0000-0000-0000-00000000b7f1', :T, :O, 'PI-RT-1', CURRENT_DATE, :SUP, :WH, 1000, 1000, 25, 25, 1050, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES ('00000000-0000-0000-0000-00000000b7f1', :T, 1, :UREA, '3102', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'U-1');
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000b7f1');
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location,
   gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI1, :T, :O, 'SI-RT-1', CURRENT_DATE, 'CREDIT', :C1, :WH, 600, 600, 15, 15, 630, 'DRAFT');
INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
   taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:L1, :SI1, :T, 1, :UREA, '3102', (SELECT id FROM batch_register WHERE batch_number = 'U-1'), 40, 'BAG', 15, 600, 5, 15, 15, 630);

\set H1 '''{"reason_code":"NOT_SOLD","reason_detail":"Could not sell before the season ended","party_letter_ref":"LTR-1","goods_delivered":true}'''
\set LN10 '''[{"original_line_id":"00000000-0000-0000-0000-00000000b7b1","requested_qty":10}]'''

-- ── 1. creating a request ──
SELECT t_fails('a draft invoice cannot be returned', format('SELECT create_return_request(%L, %L, %L)', :SI1, :H1, :LN10), 'posted invoice');
SELECT post_sales_invoice(:SI1);
SELECT t_eq('stock after the sale', t_rat(:WH), 60);

SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('a viewer cannot request a return', format('SELECT create_return_request(%L, %L, %L)', :SI1, :H1, :LN10), 'permission');
SELECT t_fails('a viewer cannot write requests directly',
  format('INSERT INTO sales_return_requests(tenant_id, organisation_id, request_no, original_invoice_id, request_date, reason_code, reason_detail, party_letter_ref, goods_delivered) VALUES (%L, %L, ''X'', %L, CURRENT_DATE, ''OTHER'', ''xxxxxxxxxxxx'', ''x'', true)', :T, :O, :SI1),
  'permission denied');

SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('reason must be explained',
  format('SELECT create_return_request(%L, %L, %L)', :SI1, '{"reason_code":"NOT_SOLD","reason_detail":"short","party_letter_ref":"L","goods_delivered":true}', :LN10), 'at least 10');
SELECT t_fails('party letter is required',
  format('SELECT create_return_request(%L, %L, %L)', :SI1, '{"reason_code":"NOT_SOLD","reason_detail":"Could not sell before the season","goods_delivered":true}', :LN10), 'request letter');
SELECT t_fails('unknown reason refused',
  format('SELECT create_return_request(%L, %L, %L)', :SI1, '{"reason_code":"BORED","reason_detail":"Could not sell before the season","party_letter_ref":"L","goods_delivered":true}', :LN10), 'reason for the return');
SELECT t_fails('cannot return more than sold',
  format('SELECT create_return_request(%L, %L, %L)', :SI1, :H1, '[{"original_line_id":"00000000-0000-0000-0000-00000000b7b1","requested_qty":35,"sold_by_buyer_qty":6}]'), 'still open');
SELECT t_fails('a line of another invoice refused',
  format('SELECT create_return_request(%L, %L, %L)', :SI1, :H1, '[{"original_line_id":"00000000-0000-0000-0000-00000000b7b9","requested_qty":1}]'), 'not a line of invoice');
SELECT t_txt('the sales manager raises a request', (create_return_request(:SI1, :H1, :LN10)).request_no, 'SRR-00001');
SELECT t_txt('request starts SUBMITTED', (SELECT status FROM sales_return_requests WHERE id = t_rq('LTR-1')), 'SUBMITTED');
SELECT t_eq('line keeps the invoiced quantity', (SELECT invoiced_qty FROM sales_return_request_lines WHERE request_id = t_rq('LTR-1')), 40);
SELECT t_fails('open requests count against the invoice',
  format('SELECT create_return_request(%L, %L, %L)', :SI1, replace(:H1, 'LTR-1', 'LTR-X'), '[{"original_line_id":"00000000-0000-0000-0000-00000000b7b1","requested_qty":31}]'), 'other open requests');

-- ── 2. the gate on credit notes ──
SELECT t_fails('a return credit note without a request is refused',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-0', NULL, true, :WH, 5, 'U-1')), 'approved return request');
SELECT t_fails('a defective-goods credit note without a request is refused',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-0b', NULL, false, NULL, 5, 'U-1', 'GOODS_DEFECTIVE')), 'approved return request');
SELECT t_fails('a credit note on a request that is not approved is refused',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-0c', t_rq('LTR-1'), true, :WH, 5, 'U-1')), 'only an approved request');

-- ── 3. verification and approval ──
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('approval waits for compliance', format('SELECT approve_return_request(%L, ''GM'', ''Checked by the GM office'')', t_rq('LTR-1')), 'Compliance has not been verified');

SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t_fails('stores cannot verify compliance', format('SELECT verify_return_compliance(%L, true, null, ''NOT_APPLICABLE'')', t_rq('LTR-1')), 'permission');
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('an iFMS correction needs its reference',
  format('SELECT verify_return_compliance(%L, true, null, ''CORRECTION_REQUESTED'')', t_rq('LTR-1')), 'correction');
SELECT t_fails('an unknown iFMS status is refused',
  format('SELECT verify_return_compliance(%L, true, null, ''WHATEVER'')', t_rq('LTR-1')), 'iFMS / PoS status');
SELECT verify_return_compliance(t_rq('LTR-1'), true, 'Correction raised on portal', 'CORRECTION_REQUESTED', 'IFMS-COR-77');
SELECT t_txt('compliance verified', (SELECT compliance_status FROM sales_return_requests WHERE id = t_rq('LTR-1')), 'VERIFIED');
SELECT t_fails('compliance cannot be verified twice',
  format('SELECT verify_return_compliance(%L, true, null, ''NOT_APPLICABLE'')', t_rq('LTR-1')), 'already been checked');

SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('approval waits for the goods check', format('SELECT approve_return_request(%L, ''GM'', ''Checked by the GM office'')', t_rq('LTR-1')), 'goods have not been verified');

SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t_fails('verified cannot exceed requested',
  format('SELECT verify_return_custody(%L, ''RETURNED_PHYSICALLY'', %L, %L)', t_rq('LTR-1'), :WH, t_vlines(t_rq('LTR-1'), 12)), 'more than requested');
SELECT t_fails('goods held by the buyer have no return location',
  format('SELECT verify_return_custody(%L, ''HELD_BY_BUYER'', %L, %L, ''Buyer still holds the bags'')', t_rq('LTR-1'), :WH, t_vlines(t_rq('LTR-1'), 10)), 'no return location');
SELECT t_fails('delivered goods cannot be never dispatched',
  format('SELECT verify_return_custody(%L, ''NEVER_DISPATCHED'', %L, %L)', t_rq('LTR-1'), :WH, t_vlines(t_rq('LTR-1'), 10)), 'never dispatched');
SELECT t_fails('partly sold needs sold quantities',
  format('SELECT verify_return_custody(%L, ''PARTLY_SOLD'', %L, %L)', t_rq('LTR-1'), :WH, t_vlines(t_rq('LTR-1'), 10)), 'quantity the buyer sold');
SELECT t_fails('a short count needs a note',
  format('SELECT verify_return_custody(%L, ''RETURNED_PHYSICALLY'', %L, %L)', t_rq('LTR-1'), :WH, t_vlines(t_rq('LTR-1'), 8)), 'give a note');
SELECT verify_return_custody(t_rq('LTR-1'), 'RETURNED_PHYSICALLY', :WH, t_vlines(t_rq('LTR-1'), 8), 'Only 8 bags came back');
SELECT t_txt('actual status recorded', (SELECT actual_status FROM sales_return_requests WHERE id = t_rq('LTR-1')), 'RETURNED_PHYSICALLY');
SELECT t_eq('verified quantity recorded', (SELECT verified_qty FROM sales_return_request_lines WHERE request_id = t_rq('LTR-1')), 8);
SELECT t_eq('verification moves no stock', t_rat(:WH), 60);

SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('the sales manager cannot approve', format('SELECT approve_return_request(%L, ''GM'', ''Checked by the GM office'')', t_rq('LTR-1')), 'Super Admin or Branch Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('approval needs an authority', format('SELECT approve_return_request(%L, '' '', ''Checked by the GM office'')', t_rq('LTR-1')), 'approving authority');
SELECT t_fails('approval needs a note', format('SELECT approve_return_request(%L, ''GM'', ''ok'')', t_rq('LTR-1')), 'approval note');
SELECT approve_return_request(t_rq('LTR-1'), 'General Manager', 'Bags inspected and resaleable');
SELECT t_txt('request approved', (SELECT status FROM sales_return_requests WHERE id = t_rq('LTR-1')), 'APPROVED');

-- ── 4. credit note from the approved request ──
SELECT t_fails('a credit note cannot exceed the verified quantity',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-1a', t_rq('LTR-1'), true, :WH, 10, 'U-1')), 'more than the 8 verified');
SELECT t_fails('the goods go back to the verified location',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-1b', t_rq('LTR-1'), true, :DMG, 8, 'U-1')), 'location verified');
SELECT t_fails('goods that came back must be taken into stock',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-1c', t_rq('LTR-1'), false, NULL, 8, 'U-1')), 'must take them back');
SELECT post_credit_note(t_rcn('CN-RT-1', t_rq('LTR-1'), true, :WH, 8, 'U-1'));
SELECT t_eq('the return brings 8 bags back', t_rat(:WH), 68);
SELECT t_txt('the posted credit note closes the request', (SELECT status FROM sales_return_requests WHERE id = t_rq('LTR-1')), 'CREDITED');
SELECT t_fails('a credited request cannot be credited again',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-1d', t_rq('LTR-1'), true, :WH, 1, 'U-1')), 'only an approved request');
SELECT t_fails('a credited request cannot be rejected', format('SELECT reject_return_request(%L, ''Changed our mind about it'')', t_rq('LTR-1')), 'already CREDITED');
SELECT post_credit_note(t_rcn('CN-RT-PA', NULL, false, NULL, 1, 'U-1', 'PRICE_ADJUSTMENT'));
SELECT t_txt('a value-only credit note needs no request', (SELECT status FROM credit_notes WHERE credit_note_number = 'CN-RT-PA'), 'POSTED');
SELECT t_eq('a value-only credit note moves no stock', t_rat(:WH), 68);

-- ── 5. controlled re-invoicing ──
SELECT t_fails('re-invoicing the same buyer needs an override',
  format('SELECT post_sales_invoice(%L)', t_rsi('SI-RT-2', :C1, 8, t_rq('LTR-1'))), 'same buyer');
SELECT t_fails('a fresh invoice cannot pre-date the credit note',
  format('SELECT post_sales_invoice(%L)', t_rsi('SI-RT-3', :C2, 8, t_rq('LTR-1'), 5, CURRENT_DATE - 1)), 'dated before the credit note');
SELECT t_fails('a fresh invoice uses the current GST rate',
  format('SELECT post_sales_invoice(%L)', t_rsi('SI-RT-4', :C2, 8, t_rq('LTR-1'), 12)), 'current GST rate');
SELECT t_fails('cannot re-invoice more than came back',
  format('SELECT post_sales_invoice(%L)', t_rsi('SI-RT-5', :C2, 9, t_rq('LTR-1'))), 'more than the 8 returned');
SELECT post_sales_invoice(t_rsi('SI-RT-6', :C2, 5, t_rq('LTR-1')));
SELECT t_eq('re-invoice to a new buyer posts', t_rat(:WH), 63);
SELECT t_fails('re-invoices add up against the return',
  format('SELECT post_sales_invoice(%L)', t_rsi('SI-RT-7', :C2, 4, t_rq('LTR-1'))), '5 already re-invoiced');

SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('the sales manager cannot override',
  format('SELECT approve_reinvoice_override((SELECT id FROM sales_invoices WHERE invoice_number = ''SI-RT-2''), ''Buyer found a farmer group'', ''AO/2026/1'')'), 'Super Admin or Branch Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('an override needs the approval reference',
  format('SELECT approve_reinvoice_override((SELECT id FROM sales_invoices WHERE invoice_number = ''SI-RT-2''), ''Buyer found a farmer group'', '' '')'), 'written approval');
SELECT t_fails('an override to a new buyer is not needed',
  format('SELECT approve_reinvoice_override((SELECT id FROM sales_invoices WHERE invoice_number = ''SI-RT-7''), ''Buyer found a farmer group'', ''AO/2026/1'')'), 'no override is needed');
SELECT t_rsi('SI-RT-9', :C1, 3, t_rq('LTR-1')) IS NOT NULL AS drafted;
SELECT approve_reinvoice_override((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-RT-9'), 'Buyer found a farmer group', 'AO/2026/1');
SELECT post_sales_invoice((SELECT id FROM sales_invoices WHERE invoice_number = 'SI-RT-9'));
SELECT t_eq('same-buyer re-invoice posts after the override', t_rat(:WH), 60);

SELECT t_eq('register maps the old invoice to the fresh ones',
  (SELECT (fresh_invoices LIKE '%SI-RT-6 (POSTED)%' AND fresh_invoices LIKE '%SI-RT-9 (POSTED)%')::int FROM vw_return_register WHERE request_id = t_rq('LTR-1')), 1);
SELECT t_eq('register counts same-buyer re-invoices', (SELECT same_buyer_reinvoices FROM vw_return_register WHERE request_id = t_rq('LTR-1')), 1);
SELECT t_txt('register shows the credit note', (SELECT credit_note_number FROM vw_return_register WHERE request_id = t_rq('LTR-1')), 'CN-RT-1');

-- ── 6. goods held by the buyer: reversal without stock, nothing to re-invoice ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT create_return_request(:SI1,
  '{"reason_code":"SUBSIDY_NOT_COMPLETED","reason_detail":"PoS sale could not be completed for the farmer","party_letter_ref":"LTR-2","goods_delivered":true}',
  '[{"original_line_id":"00000000-0000-0000-0000-00000000b7b1","requested_qty":5}]');
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT verify_return_compliance(t_rq('LTR-2'), true, null, 'NOT_ACKNOWLEDGED');
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t_fails('a reversal without goods needs a note',
  format('SELECT verify_return_custody(%L, ''HELD_BY_BUYER'', NULL, %L)', t_rq('LTR-2'), t_vlines(t_rq('LTR-2'), 5)), 'Explain the invoice reversal');
SELECT verify_return_custody(t_rq('LTR-2'), 'HELD_BY_BUYER', NULL, t_vlines(t_rq('LTR-2'), 5), 'Bags stay at the shop, invoice value reversed');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT approve_return_request(t_rq('LTR-2'), 'General Manager', 'Reversal approved by accounts');
SELECT t_fails('goods that never came back cannot enter stock',
  format('SELECT post_credit_note(%L)', t_rcn('CN-RT-2a', t_rq('LTR-2'), true, :WH, 5, 'U-1')), 'cannot bring stock in');
SELECT post_credit_note(t_rcn('CN-RT-2', t_rq('LTR-2'), false, NULL, 5, 'U-1'));
SELECT t_txt('reversal credits the request', (SELECT status FROM sales_return_requests WHERE id = t_rq('LTR-2')), 'CREDITED');
SELECT t_eq('reversal moves no stock', t_rat(:WH), 60);
SELECT t_fails('nothing to re-invoice when no goods came back',
  format('SELECT post_sales_invoice(%L)', t_rsi('SI-RT-8', :C2, 1, t_rq('LTR-2'))), 'nothing to re-invoice');

-- ── 7. unmarketable goods go to a damaged location; rejection ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT create_return_request(:SI1,
  '{"reason_code":"DAMAGED","reason_detail":"Bags torn during unloading at the shop","party_letter_ref":"LTR-3","goods_delivered":true,"goods_marketable":false}',
  '[{"original_line_id":"00000000-0000-0000-0000-00000000b7b1","requested_qty":2}]');
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t_fails('damaged goods cannot go back to saleable stock',
  format('SELECT verify_return_custody(%L, ''RETURNED_PHYSICALLY'', %L, %L)', t_rq('LTR-3'), :WH, t_vlines(t_rq('LTR-3'), 2)), 'not marketable');
SELECT verify_return_custody(t_rq('LTR-3'), 'RETURNED_PHYSICALLY', :DMG, t_vlines(t_rq('LTR-3'), 2));
SELECT t_fails('stores cannot reject', format('SELECT reject_return_request(%L, ''Torn by the buyer themselves'')', t_rq('LTR-3')), 'permission');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('a rejection needs a reason', format('SELECT reject_return_request(%L, ''no'')', t_rq('LTR-3')), 'Explain the rejection');
SELECT reject_return_request(t_rq('LTR-3'), 'Torn by the buyer themselves, not in transit');
SELECT t_txt('request rejected', (SELECT status FROM sales_return_requests WHERE id = t_rq('LTR-3')), 'REJECTED');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('a rejected request cannot be approved', format('SELECT approve_return_request(%L, ''GM'', ''Approving it after all'')', t_rq('LTR-3')), 'REJECTED');

-- ── 8. compliance failure and buyer ITC ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT create_return_request(:SI1,
  '{"reason_code":"EXCESS_SUPPLY","reason_detail":"More bags were sent than were ordered","party_letter_ref":"LTR-4","goods_delivered":true,"buyer_itc_claimed":true}',
  '[{"original_line_id":"00000000-0000-0000-0000-00000000b7b1","requested_qty":2}]');
SELECT create_return_request(:SI1,
  '{"reason_code":"QUALITY","reason_detail":"Buyer says the granules are caked","party_letter_ref":"LTR-5","goods_delivered":true}',
  '[{"original_line_id":"00000000-0000-0000-0000-00000000b7b1","requested_qty":1}]');
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('buyer ITC needs the reversal declaration',
  format('SELECT verify_return_compliance(%L, true, null, ''NOT_APPLICABLE'')', t_rq('LTR-4')), 'ITC reversal declaration');
SELECT verify_return_compliance(t_rq('LTR-4'), true, null, 'NOT_APPLICABLE', null, 'ITC-DECL-9');
SELECT t_txt('ITC declaration recorded', (SELECT itc_declaration_ref FROM sales_return_requests WHERE id = t_rq('LTR-4')), 'ITC-DECL-9');
SELECT t_fails('a failed check needs a reason', format('SELECT verify_return_compliance(%L, false, ''no'', null)', t_rq('LTR-5')), 'fails compliance');
SELECT verify_return_compliance(t_rq('LTR-5'), false, 'Sale already acknowledged on iFMS by the farmer', null);
SELECT t_txt('failed compliance rejects the request', (SELECT status FROM sales_return_requests WHERE id = t_rq('LTR-5')), 'REJECTED');
SELECT t_eq('register counts the party''s returns', (SELECT max(party_returns_12m) FROM vw_return_register), 5);

-- the list, page by page (migration 099)
CREATE TEMP TABLE lst AS SELECT rpt_credit_notes() AS j;
SELECT t_eq('list: every one', (SELECT (j->>'total')::int FROM lst), (SELECT count(*) FROM credit_notes WHERE is_active));
SELECT t_eq('list: there are some', (SELECT ((j->>'total')::int > 1)::int FROM lst), 1);
SELECT t_eq('list: posted value', (SELECT (j->'totals'->>'posted')::numeric FROM lst), (SELECT sum(total_amount) FROM credit_notes WHERE status = 'POSTED'));
SELECT t_eq('list: ' || s || ' lists what its button counts', (rpt_credit_notes(p_show => s)->>'total')::int, (SELECT (j->'counts'->>s)::int FROM lst)) FROM unnest(ARRAY['RETURNS', 'VALUE']) s;
SELECT t_eq('list: pages of one hold each once', (SELECT count(DISTINCT x->>'id') FROM lst, generate_series(1, (j->>'total')::int) g,
  LATERAL jsonb_array_elements(rpt_credit_notes(p_page => g, p_size => 1)->'rows') x), (SELECT (j->>'total')::int FROM lst));
SELECT t_eq('list: a % is only a %', (rpt_credit_notes(p_q => '%')->>'total')::int, 0);

-- return requests, page by page (migration 100): agrees with the register
CREATE TEMP TABLE rl AS SELECT rpt_return_requests() AS j;
SELECT t_eq('returns list: every request', (SELECT (j->>'total')::int FROM rl), (SELECT count(*) FROM vw_return_register));
SELECT t_eq('returns list: open ones', (rpt_return_requests(p_show => 'OPEN')->>'total')::int, (SELECT count(*) FROM vw_return_register WHERE status IN ('SUBMITTED', 'APPROVED')
  OR (status = 'CREDITED' AND actual_status IN ('RETURNED_PHYSICALLY', 'NEVER_DISPATCHED', 'PARTLY_SOLD') AND COALESCE(fresh_invoices, '') NOT LIKE '%POSTED%')));
SELECT t_eq('returns list: OPEN button', (SELECT (j->'counts'->>'OPEN')::int FROM rl), (rpt_return_requests(p_show => 'OPEN')->>'total')::int);
SELECT t_eq('returns list: ' || s || ' button', (rpt_return_requests(p_status => s)->>'total')::int, (SELECT count(*) FROM vw_return_register WHERE status = s)) FROM unnest(ARRAY['SUBMITTED', 'CREDITED', 'REJECTED']) s;
SELECT t_eq('returns list: repeat parties', (SELECT (j->'totals'->>'repeat_parties')::int FROM rl), (SELECT count(DISTINCT customer_id) FROM vw_return_register WHERE party_returns_12m >= 3));
SELECT t_eq('returns list: same buyer', (SELECT (j->'totals'->>'same_buyer')::int FROM rl), (SELECT count(*) FROM vw_return_register WHERE same_buyer_reinvoices > 0));
SELECT t_eq('returns list: pages of one hold each once', (SELECT count(DISTINCT x->>'request_id') FROM rl, generate_series(1, (j->>'total')::int) g,
  LATERAL jsonb_array_elements(rpt_return_requests(p_page => g, p_size => 1)->'rows') x), (SELECT (j->>'total')::int FROM rl));
SELECT t_eq('returns list: found by its credit note', (SELECT count(*) FROM vw_return_register v WHERE v.credit_note_number IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(rpt_return_requests(p_q => v.credit_note_number)->'rows') x WHERE x->>'request_id' = v.request_id::text)), 0);
SELECT t_eq('returns list: a % is only a %', (rpt_return_requests(p_q => '%')->>'total')::int, 0);

-- ── 9. another company sees nothing ──
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_eq('other tenant sees no requests', (SELECT count(*) FROM sales_return_requests), 0);
SELECT t_eq('other tenant sees no return list', (rpt_return_requests()->>'total')::int, 0);
SELECT t_eq('other tenant sees no credit notes', (rpt_credit_notes()->>'total')::int, 0);
SELECT t_eq('other tenant sees no register', (SELECT count(*) FROM vw_return_register), 0);
SELECT t_fails('other tenant cannot approve', format('SELECT approve_return_request(%L, ''GM'', ''Approving from outside'')', '00000000-0000-0000-0000-00000000b7b1'), 'not found');
SELECT t_fails('other tenant cannot request on our invoice', format('SELECT create_return_request(%L, %L, %L)', :SI1, :H1, :LN10), 'Invoice not found');

RESET ROLE;
\echo E2E PASSED
