-- ============================================================
-- Migration 086: edit / cancel / delete of gate passes, C&F claims, sales return requests and licences.
-- UUID prefix e86.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000e860001'''
\set O   '''00000000-0000-0000-0000-00000e860002'''
\set T2  '''00000000-0000-0000-0000-00000e860003'''
\set U   '''00000000-0000-0000-0000-00000e860011'''
\set US  '''00000000-0000-0000-0000-00000e860012'''
\set UV  '''00000000-0000-0000-0000-00000e860013'''
\set U2  '''00000000-0000-0000-0000-00000e860014'''
\set WH  '''00000000-0000-0000-0000-00000e860021'''
\set CF  '''00000000-0000-0000-0000-00000e860022'''
\set P   '''00000000-0000-0000-0000-00000e860031'''
\set Q   '''00000000-0000-0000-0000-00000e860032'''
\set SUP '''00000000-0000-0000-0000-00000e860041'''
\set C1  '''00000000-0000-0000-0000-00000e860042'''
\set AG  '''00000000-0000-0000-0000-00000e860043'''
\set PI  '''00000000-0000-0000-0000-00000e860051'''
\set SI  '''00000000-0000-0000-0000-00000e860052'''
\set L1  '''00000000-0000-0000-0000-00000e860053'''
\set L2  '''00000000-0000-0000-0000-00000e860054'''
\set CN  '''00000000-0000-0000-0000-00000e860055'''
\set LC  '''00000000-0000-0000-0000-00000e860061'''
\set LN  '''00000000-0000-0000-0000-00000e860062'''

CREATE FUNCTION public.t86_eq(label text, got numeric, want numeric) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t86_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t86_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM; END;
  RAISE EXCEPTION 'FAIL [%]: expected "%", but it succeeded', label, expect; END $$;
CREATE FUNCTION public.t86_gp() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT id FROM gate_passes WHERE tenant_id = public.get_tenant_id() ORDER BY gate_pass_no DESC LIMIT 1 $$;
CREATE FUNCTION public.t86_cl(no text) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT id FROM cf_claims WHERE claim_no = no AND tenant_id = public.get_tenant_id() $$;
CREATE FUNCTION public.t86_rq(no text) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT id FROM sales_return_requests WHERE request_no = no AND tenant_id = public.get_tenant_id() $$;
/** the request's items as the form sends them, one of them changed */
CREATE FUNCTION public.t86_ln(rq uuid, no int DEFAULT 0, chg jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE sql STABLE AS $$
  SELECT jsonb_agg(jsonb_build_object('id', id, 'original_line_id', original_line_id, 'requested_qty', requested_qty, 'sold_by_buyer_qty', sold_by_buyer_qty) || CASE WHEN line_no = no THEN chg ELSE '{}' END ORDER BY line_no)
    FROM sales_return_request_lines WHERE request_id = rq $$;
CREATE FUNCTION public.t86_checks(rq uuid, q1 numeric) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  PERFORM verify_return_compliance(rq, true, 'All in order', 'NOT_APPLICABLE');
  PERFORM verify_return_custody(rq, 'RETURNED_PHYSICALLY', '00000000-0000-0000-0000-00000e860021',
    (SELECT jsonb_agg(jsonb_build_object('line_id', id, 'verified_qty', CASE WHEN line_no = 1 THEN q1 ELSE requested_qty END)) FROM sales_return_request_lines WHERE request_id = rq), 'counted at the gate'); END $$;
DO $$ DECLARE f text; BEGIN FOR f IN SELECT oid::regprocedure::text FROM pg_proc WHERE proname LIKE 't86\_%' LOOP EXECUTE 'GRANT EXECUTE ON FUNCTION ' || f || ' TO authenticated'; END LOOP; END $$;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'er-3', 'Entry Rights Papers'), (:T2, 'er-3b', 'Somebody Else');
SELECT onboard_tenant(:T, 'Entry Rights Papers'); SELECT onboard_tenant(:T2, 'Somebody Else');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@ep.test'), (:US, 's@ep.test'), (:UV, 'v@ep.test'), (:U2, 'x@ep.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'EP Admin'), (:US, :T, 'EP Stock'), (:UV, :T, 'EP Viewer'), (:U2, :T2, 'Other Admin');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Entry Rights Papers Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, u.id, r.id, :O FROM (VALUES (:U::uuid, 'SUPER_ADMIN'), (:US::uuid, 'STOCK_MANAGER'), (:UV::uuid, 'VIEWER')) u(id, n) JOIN roles r ON r.tenant_id = :T AND r.name = u.n;
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),('2001','Creditors','LIABILITY'),
 ('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),
 ('3020','Other Income','INCOME'),('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),('4050','Loss','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type, code) VALUES (:WH, :T, :O, 'Godown', 'OWN', 'E1'), (:CF, :T, :O, 'Agent Depot', 'CF_DEPOT', 'E2');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate) VALUES (:P, :T, :O, 'Zinc', 'PESTICIDE', '3808', 'KG', 18), (:Q, :T, :O, 'Boron', 'PESTICIDE', '3808', 'KG', 18);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type) VALUES (:SUP, :T, :O, 'Zinc Works', 'SUPPLIER'), (:C1, :T, :O, 'Village Shop', 'CUSTOMER'), (:AG, :T, :O, 'Depot Agent', 'SUPPLIER');
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI, :T, :O, 'PI-E86', CURRENT_DATE - 3, :SUP, :WH, 1500, 1500, 135, 135, 1770, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number) VALUES
 (:PI, :T, 1, :P, '3808', 100, 'KG', 10, 1000, 18, 90, 90, 1180, 'E86-P'), (:PI, :T, 2, :Q, '3808', 50, 'KG', 10, 500, 18, 45, 45, 590, 'E86-Q');
SELECT post_purchase_invoice(:PI);
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI, :T, :O, 'SI-E86', CURRENT_DATE - 2, 'CREDIT', :C1, :WH, 1200, 1200, 108, 108, 1416, 'DRAFT');
INSERT INTO sales_invoice_lines(id, invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total) VALUES
 (:L1, :SI, :T, 1, :P, '3808', (SELECT id FROM batch_register WHERE batch_number = 'E86-P'), 40, 'KG', 20, 800, 18, 72, 72, 944),
 (:L2, :SI, :T, 2, :Q, '3808', (SELECT id FROM batch_register WHERE batch_number = 'E86-Q'), 20, 'KG', 20, 400, 18, 36, 36, 472);
SELECT post_sales_invoice(:SI);

-- ── 1. gate passes ──
SELECT issue_gate_pass('SALE_INVOICE', :SI, 'OUTWARD_SALE', 'WB 01 AB 1234', 'Ravi', '9876543210', 5);
SELECT t86_fails('a correction needs a reason', $$SELECT amend_entry('gate_passes', t86_gp(), '{"vehicle_no":"WB02CD5678"}', NULL)$$, 'reason');
SELECT t86_fails('the vehicle number is checked', $$SELECT amend_entry('gate_passes', t86_gp(), '{"vehicle_no":"??"}', NULL, 'Typed wrongly')$$, 'valid vehicle');
SELECT t86_fails('the mobile number is checked', $$SELECT amend_entry('gate_passes', t86_gp(), '{"driver_mobile":"abc"}', NULL, 'Typed wrongly')$$, '10-digit');
SELECT t86_fails('nothing changed', $$SELECT amend_entry('gate_passes', t86_gp(), '{"vehicle_no":"wb-01-ab-1234","driver_mobile":"+91 98765 43210"}', NULL, 'Typed wrongly')$$, 'Nothing was changed');
CREATE TEMP TABLE gp1 AS SELECT * FROM gate_passes WHERE id = t86_gp();
SELECT amend_entry('gate_passes', t86_gp(), '{"vehicle_no":"wb-02 cd 5678","driver_name":" ","total_packages":7,"reference_doc_no":"X","pass_type":"INWARD_PURCHASE"}', NULL, 'Typed wrongly', (SELECT updated_at FROM gp1));
SELECT t86_is('same number, corrected', (SELECT g.vehicle_no || '/' || COALESCE(g.driver_name, '-') || '/' || g.total_packages || '/' || g.driver_mobile || '/' || (g.gate_pass_no = o.gate_pass_no) || '/' || (g.corrected_at IS NOT NULL)
                                             FROM gate_passes g, gp1 o WHERE g.id = o.id), 'WB02CD5678/-/7/9876543210/true/true');
SELECT t86_is('document and kind of pass are fixed', (SELECT reference_doc_no || '/' || pass_type FROM gate_passes WHERE id = t86_gp()), 'SI-E86/OUTWARD_SALE');
SELECT t86_fails('somebody else changed it', format('SELECT amend_entry(''gate_passes'', t86_gp(), ''{"total_packages":8}'', NULL, ''Typed wrongly'', %L)', '2020-01-01'), 'somebody else');
SELECT t86_is('audit: before and after', (SELECT (old_values->>'vehicle_no') || '>' || (new_values->>'vehicle_no') || '/' || kind || '/' || reason FROM audit_logs WHERE record_id = t86_gp() AND kind = 'EDITED'), 'WB01AB1234>WB02CD5678/EDITED/Typed wrongly');
SELECT t86_fails('the invoice waits for its pass', format('SELECT cancel_entry(''sales_invoices'', %L, ''Not wanted'')', :SI), 'gate pass');
SELECT t86_fails('a pass is never deleted', $$SELECT delete_entry('gate_passes', t86_gp())$$, 'Cancel it instead');
SELECT cancel_entry('gate_passes', t86_gp(), 'Vehicle did not come');
SELECT t86_is('cancelled, with who and why', (SELECT status || '/' || cancelled_by_name || '/' || void_reason || '/' || (voided_at IS NOT NULL) || '/' || (voided_by = cancelled_by) FROM gate_passes WHERE id = t86_gp()), 'CANCELLED/EP Admin/Vehicle did not come/true/true');
SELECT t86_eq('one entry in the audit log', (SELECT count(*) FROM audit_logs WHERE record_id = t86_gp() AND kind = 'CANCELLED'), 1);
SELECT t86_eq('the invoice is on the worklist again', (SELECT count(*) FROM vw_gate_pass_pending WHERE reference_doc_id = :SI), 1);
SELECT t86_fails('a cancelled pass stays as it is', $$SELECT amend_entry('gate_passes', t86_gp(), '{"total_packages":9}', NULL, 'Typed wrongly')$$, 'cancelled');
SELECT issue_gate_pass('SALE_INVOICE', :SI, 'OUTWARD_SALE', 'WB03EF1111');
-- without the right: neither the new way nor the old one
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t86_fails('no right to edit', $$SELECT amend_entry('gate_passes', t86_gp(), '{"total_packages":9}', NULL, 'Typed wrongly')$$, 'do not have the right');
SELECT t86_fails('no right to cancel', $$SELECT cancel_entry('gate_passes', t86_gp(), 'Not wanted')$$, 'do not have the right');
SELECT t86_fails('void asks for the same right', $$SELECT void_gate_pass(t86_gp(), 'Not wanted')$$, 'do not have the right');
RESET ROLE; INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel) VALUES (:T, :US, 'gate_passes', true, true); SET ROLE authenticated;
SELECT amend_entry('gate_passes', t86_gp(), '{"total_packages":9}', NULL, 'Typed wrongly');
SELECT void_gate_pass(t86_gp(), 'Not wanted');
SELECT t86_is('void = cancel', (SELECT status || '/' || cancelled_by_name FROM gate_passes WHERE id = t86_gp()), 'CANCELLED/EP Stock');

-- ── 2. C&F claims ──
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT raise_cf_claim(:CF, :AG, 'SHORTAGE', :P, (SELECT id FROM batch_register WHERE batch_number = 'E86-P'), 5, 50, 'Five kilos short at the depot');
SELECT t86_fails('a claim needs a description', $$SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), '{"description":"short"}', NULL, 'Better text')$$, 'at least 10');
SELECT t86_fails('and something to claim', $$SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), '{"qty":0,"claim_value":0}', NULL, 'Better text')$$, 'quantity or the value');
SELECT t86_fails('and a party', $$SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), '{"against_party_id":null}', NULL, 'Better text')$$, 'who the claim is against');
SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), jsonb_build_object('qty', 6, 'claim_value', 60, 'product_id', :Q, 'settlement_ref', 'nonsense'), NULL, 'Six kilos of the other one');
SELECT t86_is('corrected; the old batch went with the old product', (SELECT trim_scale(qty) || '/' || trim_scale(claim_value) || '/' || (product_id = :Q) || '/' || COALESCE(batch_id::text, '-') || '/' || COALESCE(settlement_ref, '-') || '/' || status FROM cf_claims WHERE claim_no = 'CFC-00001'), '6/60/true/-/-/OPEN');
SELECT update_cf_claim(t86_cl('CFC-00001'), 'SUBMITTED', NULL, 'CL-LETTER-1');
SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), '{"claim_value":66}', NULL, 'Rate was wrong');
SELECT t86_is('a submitted claim stays submitted', (SELECT status || '/' || settlement_ref || '/' || trim_scale(claim_value) FROM cf_claims WHERE claim_no = 'CFC-00001'), 'SUBMITTED/CL-LETTER-1/66');
SELECT update_cf_claim(t86_cl('CFC-00001'), 'SETTLED', 40, 'CN-1');
SELECT t86_fails('a settled claim keeps its goods', $$SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), '{"claim_value":70}', NULL, 'Rate was wrong')$$, 'already settled');
SELECT t86_fails('and needs its reference', $$SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), '{"settlement_ref":""}', NULL, 'Rate was wrong')$$, 'amount and reference');
SELECT amend_entry('cf_claims', t86_cl('CFC-00001'), '{"settled_amount":45,"settlement_ref":"CN-11"}', NULL, 'Read the note wrongly');
SELECT t86_is('its outcome can be corrected', (SELECT status || '/' || trim_scale(settled_amount) || '/' || settlement_ref FROM cf_claims WHERE claim_no = 'CFC-00001'), 'SETTLED/45/CN-11');
SELECT t86_fails('a claim is never deleted', $$SELECT delete_entry('cf_claims', t86_cl('CFC-00001'))$$, 'Cancel it instead');
SELECT cancel_entry('cf_claims', t86_cl('CFC-00001'), 'Settled on another claim');
SELECT t86_is('cancelled', (SELECT status || '/' || cancelled_by_name || '/' || cancel_reason FROM cf_claims WHERE claim_no = 'CFC-00001'), 'CANCELLED/EP Admin/Settled on another claim');
SELECT t86_fails('it cannot move on', $$SELECT update_cf_claim(t86_cl('CFC-00001'), 'SUBMITTED', NULL, 'X')$$, 'already CANCELLED');
SELECT t86_is('the next claim gets the next number', (raise_cf_claim(:CF, :AG, 'HANDLING', NULL, NULL, 0, 80, 'Handling charged twice')).claim_no, 'CFC-00002');
RESET ROLE; UPDATE cf_claims SET source = 'RECEIPT_ACK' WHERE claim_no = 'CFC-00002' AND tenant_id = :T; SET ROLE authenticated;
SELECT t86_fails('what the agent reported is fixed', $$SELECT amend_entry('cf_claims', t86_cl('CFC-00002'), '{"qty":9}', NULL, 'Counted again')$$, 'agent reported');
SELECT amend_entry('cf_claims', t86_cl('CFC-00002'), '{"claim_value":85}', NULL, 'Rate was wrong');
SELECT t86_fails('users write claims through the functions only', $$UPDATE cf_claims SET qty = 1$$, 'permission denied');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t86_fails('no right to edit a claim', $$SELECT amend_entry('cf_claims', t86_cl('CFC-00002'), '{"claim_value":90}', NULL, 'Rate was wrong')$$, 'do not have the right');
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t86_fails('another company sees nothing', format('SELECT cancel_entry(''cf_claims'', %L, ''Not wanted'')', (SELECT id FROM cf_claims LIMIT 1)), 'not found');

-- ── 3. sales return requests ──
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT create_return_request(:SI, '{"reason_code":"NOT_SOLD","reason_detail":"Could not sell before the season ended","party_letter_ref":"LTR-1","goods_delivered":true}',
  jsonb_build_array(jsonb_build_object('original_line_id', :L1, 'requested_qty', 10)));
SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{"party_letter_ref":"LTR-1A"}', t86_ln(t86_rq('SRR-00001'), 1, '{"requested_qty":12}') || jsonb_build_array(jsonb_build_object('original_line_id', :L2, 'requested_qty', 4)), 'Read the letter again');
SELECT t86_is('items corrected and added', (SELECT string_agg(line_no || ':' || trim_scale(requested_qty) || ' of ' || trim_scale(invoiced_qty) || ' ' || (product_id = CASE line_no WHEN 1 THEN :P ELSE :Q END::uuid), ', ' ORDER BY line_no) FROM sales_return_request_lines WHERE request_id = t86_rq('SRR-00001')), '1:12 of 40 true, 2:4 of 20 true');
SELECT t86_is('and the letter', (SELECT party_letter_ref FROM sales_return_requests WHERE request_no = 'SRR-00001'), 'LTR-1A');
SELECT t86_fails('never more than was sold', $$SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{}', t86_ln(t86_rq('SRR-00001'), 1, '{"requested_qty":41}'), 'Read the letter again')$$, 'still open');
SELECT t86_fails('only items of the invoice', format($$SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{}', '[{"original_line_id":%s,"requested_qty":1}]', 'Read the letter again')$$, to_json(:U::text)), 'not on the invoice');
SELECT t86_fails('not before the invoice', format($$SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{"request_date":"%s"}', t86_ln(t86_rq('SRR-00001')), 'Read the letter again')$$, CURRENT_DATE - 9), 'before the invoice date');
SELECT t86_fails('at least one item', $$SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{}', t86_ln(t86_rq('SRR-00001'), 1, '{"requested_qty":0}') - 1, 'Read the letter again')$$, 'at least one item');
-- checks done: small corrections keep them, other quantities do not
SELECT t86_checks(t86_rq('SRR-00001'), 11);
SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{"reason_detail":"Could not sell it, the season was over"}', t86_ln(t86_rq('SRR-00001')), 'Better text');
SELECT t86_is('text only: the checks stand', (SELECT compliance_status || '/' || custody_status FROM sales_return_requests WHERE request_no = 'SRR-00001'), 'VERIFIED/VERIFIED');
SELECT approve_return_request(t86_rq('SRR-00001'), 'Owner', 'Approved as counted');
SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{}', t86_ln(t86_rq('SRR-00001'), 1, '{"requested_qty":10}'), 'Two bags stayed there');
SELECT t86_is('other quantities: checked and approved again', (SELECT status || '/' || compliance_status || '/' || custody_status || '/' || COALESCE(approval_authority, '-') || '/' || COALESCE(return_location_id::text, '-') FROM sales_return_requests WHERE request_no = 'SRR-00001'), 'SUBMITTED/PENDING/PENDING/-/-');
SELECT t86_eq('nothing is verified', (SELECT count(verified_qty) FROM sales_return_request_lines WHERE request_id = t86_rq('SRR-00001')), 0);
-- a check recorded wrongly is done again
SELECT t86_checks(t86_rq('SRR-00001'), 3);
SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{"redo_checks":true}', t86_ln(t86_rq('SRR-00001')), 'Counted wrongly at the gate');
SELECT t86_is('checks open again', (SELECT compliance_status || '/' || custody_status FROM sales_return_requests WHERE request_no = 'SRR-00001'), 'PENDING/PENDING');
SELECT t86_fails('no check to do again', $$SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{"redo_checks":true}', t86_ln(t86_rq('SRR-00001')), 'Counted wrongly')$$, 'Nothing was changed');
SELECT t86_checks(t86_rq('SRR-00001'), 10); SELECT approve_return_request(t86_rq('SRR-00001'), 'Owner', 'Approved as counted');
-- a credit note stands on it
INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id, goods_returned, return_to_location, taxable_amount, cgst_amount, sgst_amount, total_amount, status, return_request_id)
VALUES (:CN, :T, :O, 'CN-E86', CURRENT_DATE, 'RETURN_OF_GOODS', :SI, :C1, true, :WH, 280, 25.2, 25.2, 330.4, 'DRAFT', t86_rq('SRR-00001'));
INSERT INTO credit_note_lines(credit_note_id, tenant_id, original_line_id, product_id, hsn_code, batch_id, return_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
SELECT :CN, :T, x.original_line_id, x.product_id, '3808', x.batch_id, x.verified_qty, 'KG', 20, x.verified_qty * 20, 18, x.verified_qty * 1.8, x.verified_qty * 1.8, x.verified_qty * 23.6 FROM sales_return_request_lines x WHERE request_id = t86_rq('SRR-00001');
SELECT t86_fails('a draft credit note fixes the request', $$SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{}', t86_ln(t86_rq('SRR-00001'), 1, '{"requested_qty":9}'), 'Counted again')$$, 'CN-E86');
SELECT t86_fails('and it cannot be cancelled', $$SELECT cancel_entry('sales_return_requests', t86_rq('SRR-00001'), 'Not wanted')$$, 'CN-E86');
SELECT post_credit_note(:CN);
SELECT t86_fails('credited: the same', $$SELECT cancel_entry('sales_return_requests', t86_rq('SRR-00001'), 'Not wanted')$$, 'CN-E86');
SELECT amend_entry('sales_return_requests', t86_rq('SRR-00001'), '{"party_letter_ref":"LTR-1B"}', t86_ln(t86_rq('SRR-00001')), 'Number on the letter');
SELECT t86_is('credited: the letter can still be corrected', (SELECT status || '/' || party_letter_ref FROM sales_return_requests WHERE request_no = 'SRR-00001'), 'CREDITED/LTR-1B');
SELECT cancel_entry('credit_notes', :CN, 'Wrong date on it');
SELECT t86_is('without the credit note it is open again', (SELECT status FROM sales_return_requests WHERE request_no = 'SRR-00001'), 'APPROVED');
SELECT t86_fails('the invoice waits for the request', format('SELECT cancel_entry(''sales_invoices'', %L, ''Not wanted'')', :SI), 'cancel that first');
SELECT cancel_entry('sales_return_requests', t86_rq('SRR-00001'), 'The party keeps the goods');
SELECT t86_is('cancelled', (SELECT status || '/' || cancelled_by_name || '/' || cancel_reason FROM vw_return_register WHERE request_no = 'SRR-00001'), 'CANCELLED/EP Admin/The party keeps the goods');
SELECT t86_fails('it cannot be checked or approved', $$SELECT approve_return_request(t86_rq('SRR-00001'), 'Owner', 'Approved as counted')$$, 'is CANCELLED');
SELECT t86_is('its quantity is free, its number is not', (create_return_request(:SI, '{"reason_code":"DAMAGED","reason_detail":"Bags were torn on the way","party_letter_ref":"LTR-2","goods_delivered":true}',
  jsonb_build_array(jsonb_build_object('original_line_id', :L1, 'requested_qty', 40)))).request_no, 'SRR-00002');
SELECT t86_eq('a cancelled request does not count as a return', (SELECT party_returns_12m FROM vw_return_register WHERE request_no = 'SRR-00002'), 1);
SELECT reject_return_request(t86_rq('SRR-00002'), 'Not torn when delivered');
SELECT t86_fails('a rejected request is over', $$SELECT amend_entry('sales_return_requests', t86_rq('SRR-00002'), '{"party_letter_ref":"L"}', t86_ln(t86_rq('SRR-00002')), 'Try once more')$$, 'record a new request');
SELECT t86_fails('and not cancelled either', $$SELECT cancel_entry('sales_return_requests', t86_rq('SRR-00002'), 'Not wanted')$$, 'cannot be cancelled');
SELECT cancel_entry('sales_invoices', :SI, 'Everything on it is settled');
SELECT t86_is('nothing holds the invoice any more', (SELECT status::text FROM sales_invoices WHERE id = :SI), 'CANCELLED');

-- ── 4. licences ──
INSERT INTO licences(id, tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, entity_type, entity_id, party_id, verification_status, status, created_by) VALUES
  (:LC, :T, :O, 'LIC-1', 'PESTICIDE', CURRENT_DATE - 30, CURRENT_DATE + 300, 'PARTY', :C1, :C1, 'VERIFIED', 'ACTIVE', :U), (:LN, :T, :O, 'LIC-2', 'PESTICIDE', CURRENT_DATE - 30, CURRENT_DATE + 300, 'PARTY', :AG, :AG, 'VERIFIED', 'ACTIVE', :U);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t86_fails('no right to change a licence', format('UPDATE licences SET valid_to = valid_to + 1 WHERE id = %L', :LC), 'do not have the right');
SELECT t86_fails('nor to archive it by hand', format('UPDATE licences SET is_active = false WHERE id = %L', :LC), 'do not have the right');
SELECT t86_fails('nobody verifies his own licence', format('INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, verification_status) VALUES (%L, %L, ''LIC-3'', ''SEED'', CURRENT_DATE, CURRENT_DATE, ''VERIFIED'')', :T, :O), 'mark a licence as verified');
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, created_by) VALUES (:T, :O, 'LIC-3', 'SEED', CURRENT_DATE, CURRENT_DATE + 9, :US);
UPDATE licences SET valid_to = valid_to + 1 WHERE licence_number = 'LIC-3';
SELECT t86_fails('nor by an update', $$UPDATE licences SET verification_status = 'VERIFIED' WHERE licence_number = 'LIC-3'$$, 'mark a licence as verified');
RESET ROLE; INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete) VALUES (:T, :US, 'licences', true, true, true); SET ROLE authenticated;
UPDATE licences SET issuing_authority = 'District office' WHERE id = :LC;
SELECT t86_is('a small change keeps it verified', (SELECT verification_status::text FROM licences WHERE id = :LC), 'VERIFIED');
UPDATE licences SET valid_to = valid_to + 100 WHERE id = :LC;
SELECT t86_is('longer validity has to be verified again', (SELECT verification_status || '/' || COALESCE(verified_by::text, '-') FROM licences WHERE id = :LC), 'UNVERIFIED/-');
SELECT set_config('request.jwt.claim.sub', :U, false);
UPDATE licences SET valid_to = valid_to + 1, verification_status = 'VERIFIED' WHERE id = :LC;
SELECT t86_is('an admin verifies it', (SELECT verification_status::text FROM licences WHERE id = :LC), 'VERIFIED');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT cancel_entry('licences', :LC, 'Given up by the party');
SELECT t86_is('archived', (SELECT is_active || '/' || (archived_at IS NOT NULL) || '/' || status FROM licences WHERE id = :LC), 'false/true/ACTIVE');
SELECT t86_is('restored', restore_entry('licences', :LC), 'LIC-1');
SELECT t86_is('in use again', (SELECT is_active || '/' || COALESCE(archived_at::text, '-') FROM licences WHERE id = :LC), 'true/-');
SELECT t86_is('an unused one can go', delete_entry('licences', :LN, 'Entered twice'), 'LIC-2');
SELECT set_config('request.jwt.claim.sub', :U, false);
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:LN, :T, :O, 'SI-E86-2', CURRENT_DATE, 'CREDIT', :C1, :WH, 20, 20, 1.8, 1.8, 23.6, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:LN, :T, 1, :P, '3808', (SELECT id FROM batch_register WHERE batch_number = 'E86-P'), 1, 'KG', 20, 20, 18, 1.8, 1.8, 23.6);
SELECT post_sales_invoice(:LN);
SELECT t86_fails('one that sales were made on stays', format('SELECT delete_entry(''licences'', %L)', :LC), 'Archive it instead');
-- LOAs: on the party's form, by whoever may edit the party
UPDATE parties SET mfms_id = '123456' WHERE id = :C1;
SELECT save_party_loas(:C1, true, '[{"type":"FERTILIZER","number":"F05189","issue_date":"2024-04-01","expiry_date":"2029-03-31"}]');
SELECT t86_fails('an LOA is not changed here', $$UPDATE licences SET valid_to = '2031-03-31' WHERE licence_number = 'F05189'$$, 'form of its party');
SELECT t86_fails('nor archived', $$SELECT cancel_entry('licences', (SELECT id FROM licences WHERE licence_number = 'F05189'), 'Not wanted')$$, 'form of its party');
SELECT t86_fails('nor deleted', $$SELECT delete_entry('licences', (SELECT id FROM licences WHERE licence_number = 'F05189'))$$, 'form of its party');
RESET ROLE; DELETE FROM entry_rights WHERE user_id = :US AND entry_type = 'licences'; INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit) VALUES (:T, :US, 'parties', true); SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT save_party_loas(:C1, true, '[{"type":"FERTILIZER","number":"F05189","issue_date":"2024-04-01","expiry_date":"2030-03-31"}]');
SELECT t86_is('the party form saves LOAs with the right on parties', (SELECT valid_to::text FROM licences WHERE licence_number = 'F05189'), '2030-03-31');
SELECT save_party_loas(:C1, false, '[]');
SELECT t86_is('and archives them', (SELECT is_active::text FROM licences WHERE licence_number = 'F05189'), 'false');
SELECT t86_fails('afterwards a direct change is refused again', $$UPDATE licences SET is_active = true WHERE licence_number = 'F05189'$$, 'form of its party');

-- ── 5. a viewer never may; the rights screen knows the new kinds ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t86_fails('a viewer', $$SELECT cancel_entry('cf_claims', t86_cl('CFC-00002'), 'Not wanted')$$, 'do not have the right');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT save_entry_rights(:US, '{"licences":{"edit":true},"gate_passes":{"cancel":true},"cf_claims":{"edit":true},"sales_return_requests":{"cancel":true}}');
SELECT t86_eq('23 kinds of entry', (SELECT count(*) FROM jsonb_object_keys(my_entry_rights())), 23);
SELECT t86_eq('no gap in the audit log', (SELECT count(*) FROM audit_logs WHERE reason LIKE 'Details could not be recorded%' AND tenant_id = :T), 0);
RESET ROLE;
