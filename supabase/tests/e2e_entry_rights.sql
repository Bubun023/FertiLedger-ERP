-- ============================================================
-- Migration 084: who may edit / cancel / delete, and what a correction or cancellation does to stock and accounts.
-- After every step the books must agree: trial balance 0, batches = ledger, stock at cost = account 1020, GST registers = tax accounts.
-- UUID prefix e84.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000e840001'''
\set O   '''00000000-0000-0000-0000-00000e840002'''
\set U   '''00000000-0000-0000-0000-00000e840011'''
\set UB  '''00000000-0000-0000-0000-00000e840012'''
\set UA  '''00000000-0000-0000-0000-00000e840013'''
\set US  '''00000000-0000-0000-0000-00000e840014'''
\set UV  '''00000000-0000-0000-0000-00000e840015'''
\set L   '''00000000-0000-0000-0000-00000e840021'''
\set L2  '''00000000-0000-0000-0000-00000e840022'''
\set P   '''00000000-0000-0000-0000-00000e840031'''
\set Q   '''00000000-0000-0000-0000-00000e840032'''
\set SUP '''00000000-0000-0000-0000-00000e840041'''
\set CUS '''00000000-0000-0000-0000-00000e840042'''
\set CU2 '''00000000-0000-0000-0000-00000e840043'''
\set PI1 '''00000000-0000-0000-0000-00000e840051'''
\set PI2 '''00000000-0000-0000-0000-00000e840052'''
\set SI1 '''00000000-0000-0000-0000-00000e840061'''
\set SI2 '''00000000-0000-0000-0000-00000e840062'''
\set SI3 '''00000000-0000-0000-0000-00000e840063'''
\set R1  '''00000000-0000-0000-0000-00000e840071'''
\set R2  '''00000000-0000-0000-0000-00000e840072'''
\set R3  '''00000000-0000-0000-0000-00000e840073'''
\set J1  '''00000000-0000-0000-0000-00000e840081'''
\set SO1 '''00000000-0000-0000-0000-00000e840091'''
\set PO1 '''00000000-0000-0000-0000-00000e8400a1'''
\set CN1 '''00000000-0000-0000-0000-00000e8400b1'''
\set DN1 '''00000000-0000-0000-0000-00000e8400c1'''

CREATE FUNCTION public.t84_eq(label text, got numeric, want numeric) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t84_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t84_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM; END;
  RAISE EXCEPTION 'FAIL [%]: expected "%", but it succeeded', label, expect; END $$;
CREATE FUNCTION public.t84_bal(code text) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0) FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
    JOIN chart_of_accounts a ON a.id = l.account_id WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id() $$;
CREATE FUNCTION public.t84_lines(tab text, fk text, id uuid) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$ DECLARE j jsonb; BEGIN
  EXECUTE format('SELECT jsonb_agg(to_jsonb(l) ORDER BY line_no) FROM %I l WHERE %I = $1', tab, fk) INTO j USING id; RETURN j; END $$;
/** an invoice line with its arithmetic (5% intrastate) */
CREATE FUNCTION public.t84_line(p_old jsonb, qty numeric, rate numeric, qcol text DEFAULT 'qty') RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT p_old || jsonb_build_object(qcol, qty, 'unit_price', rate, 'taxable_amount', qty * rate, 'cgst_amount', round(qty * rate * 0.025, 2), 'sgst_amount', round(qty * rate * 0.025, 2),
                                     'line_total', qty * rate + 2 * round(qty * rate * 0.025, 2)) $$;
CREATE FUNCTION public.t84_head(p_lines jsonb, net text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object('gross_amount', SUM((e->>'taxable_amount')::numeric), 'taxable_amount', SUM((e->>'taxable_amount')::numeric), 'cgst_amount', SUM((e->>'cgst_amount')::numeric),
                            'sgst_amount', SUM((e->>'sgst_amount')::numeric), net, SUM((e->>'line_total')::numeric)) FROM jsonb_array_elements(p_lines) e $$;
/** the books agree with each other */
CREATE FUNCTION public.t84_books(label text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE t uuid := public.get_tenant_id(); x numeric; y numeric; BEGIN
  SELECT SUM(l.debit_amount - l.credit_amount) INTO x FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED' WHERE v.tenant_id = t;
  IF COALESCE(x, 0) <> 0 THEN RAISE EXCEPTION 'FAIL [%]: trial balance %', label, x; END IF;
  IF EXISTS (SELECT 1 FROM batch_register b WHERE b.tenant_id = t AND b.current_qty <> COALESCE((SELECT SUM(stock_batch_delta(movement_type, qty)) FROM stock_ledger s WHERE s.batch_id = b.id AND NOT is_reversal), 0)) THEN
    RAISE EXCEPTION 'FAIL [%]: a batch differs from the stock ledger', label; END IF;
  IF EXISTS (SELECT 1 FROM stock_balance WHERE tenant_id = t AND balance_qty < 0) THEN RAISE EXCEPTION 'FAIL [%]: negative stock', label; END IF;
  SELECT COALESCE(SUM(current_qty * landing_cost_per_unit), 0) INTO x FROM batch_register WHERE tenant_id = t; y := t84_bal('1020');
  IF round(x, 2) <> y THEN RAISE EXCEPTION 'FAIL [%]: stock at cost % but account 1020 %', label, x, y; END IF;
  SELECT COALESCE(SUM(cgst_amount), 0) INTO x FROM vw_gst_sales_register; y := -t84_bal('2010');
  IF x <> y THEN RAISE EXCEPTION 'FAIL [%]: GST sales register % but account 2010 %', label, x, y; END IF;
  SELECT COALESCE(SUM(cgst_amount), 0) INTO x FROM vw_gst_purchase_register; y := t84_bal('4040');
  IF x <> y THEN RAISE EXCEPTION 'FAIL [%]: GST purchase register % but account 4040 %', label, x, y; END IF;
  IF EXISTS (SELECT 1 FROM sales_invoices WHERE tenant_id = t AND (amount_received < 0 OR amount_received > net_receivable)) THEN RAISE EXCEPTION 'FAIL [%]: amount received', label; END IF;
  RAISE NOTICE 'ok   books agree: %', label; END $$;
DO $$ DECLARE f text; BEGIN FOR f IN SELECT oid::regprocedure::text FROM pg_proc WHERE proname LIKE 't84\_%' LOOP EXECUTE 'GRANT EXECUTE ON FUNCTION ' || f || ' TO authenticated'; END LOOP; END $$;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'er-1', 'Entry Rights');
SELECT onboard_tenant(:T, 'Entry Rights');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@er.test'), (:UB, 'b@er.test'), (:UA, 'c@er.test'), (:US, 's@er.test'), (:UV, 'v@er.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'ER Admin'), (:UB, :T, 'ER Branch'), (:UA, :T, 'ER Accountant'), (:US, :T, 'ER Sales'), (:UV, :T, 'ER Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Entry Rights Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, u.id::uuid, r.id, :O FROM (VALUES (:U, 'SUPER_ADMIN'), (:UB, 'BRANCH_ADMIN'), (:UA, 'ACCOUNTANT'), (:US, 'SALES_MANAGER'), (:UV, 'VIEWER')) u(id, role)
    JOIN roles r ON r.tenant_id = :T AND r.name = u.role;
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'ER Godown', 'OWN'), (:L2, :T, :O, 'ER Shop', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P, :T, :O, 'ER Seed', 'SEED', '1209', 'BAG', 5, true), (:Q, :T, :O, 'ER Spray', 'PESTICIDE', '3808', 'NOS', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type) VALUES (:SUP, :T, :O, 'ER Supplier', 'SUPPLIER'), (:CUS, :T, :O, 'ER Buyer', 'CUSTOMER'), (:CU2, :T, :O, 'ER Buyer Two', 'CUSTOMER');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1003','Cheques in Hand','ASSET',NULL),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),('2012','IGST Payable','LIABILITY','TAX'),('2100','Capital','EQUITY',NULL),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),('4030','Rent','EXPENSE',NULL),
 ('4040','ITC CGST','ASSET','TAX'),('4041','ITC SGST','ASSET','TAX'),('4042','ITC IGST','ASSET','TAX')) v(c,n,t,ctl)
 WHERE NOT EXISTS (SELECT 1 FROM chart_of_accounts a WHERE a.tenant_id = :T AND a.organisation_id = :O AND a.account_code = v.c);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── rights ──
SELECT t84_is('a Super Admin may do everything', (my_entry_rights()->'sales_invoices')::text, '{"edit": true, "cancel": true, "delete": true}');
SELECT t84_is('credit notes have no edit', my_entry_rights()->'credit_notes'->>'edit', 'false');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT t84_is('a Branch Admin may by default', my_entry_rights()->'journal_vouchers'->>'cancel', 'true');
SELECT t84_fails('but does not give rights', format('SELECT save_entry_rights(%L, %L)', :UB, '{"sales_invoices":{"edit":true}}'), 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t84_is('others have none until given', (my_entry_rights()->'sales_invoices')::text, '{"edit": false, "cancel": false, "delete": false}');
SELECT t84_fails('and cannot write the table', format('INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit) VALUES (%L, %L, %L, true)', :T, :US, 'sales_invoices'), 'permission denied');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t84_fails('a viewer gets none', format('SELECT save_entry_rights(%L, %L)', :UV, '{"sales_invoices":{"edit":true}}'), 'only read');
SELECT t84_fails('a Super Admin keeps all', format('SELECT save_entry_rights(%L, %L)', :U, '{"sales_invoices":{"edit":false}}'), 'always has all');
SELECT t84_fails('unknown type', format('SELECT save_entry_rights(%L, %L)', :US, '{"farmer_sales":{"edit":true}}'), 'Unknown entry type');
SELECT t84_eq('rights saved', save_entry_rights(:US, '{"sales_invoices":{"edit":true,"cancel":false,"delete":false},"credit_notes":{"edit":true,"cancel":true}}'), 2);
SELECT save_entry_rights(:UB, '{"journal_vouchers":{"edit":true,"cancel":false,"delete":true}}');
SELECT t84_is('the audit log names the kind', (SELECT count(*)::text FROM audit_logs WHERE table_name = 'entry_rights' AND tenant_id = :T AND user_id = :U AND record_label LIKE '% - Invoice'), '1');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT t84_is('taken from a Branch Admin', my_entry_rights()->'journal_vouchers'->>'cancel', 'false');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t84_is('sales: edit yes, cancel no', (my_entry_rights()->'sales_invoices')::text, '{"edit": true, "cancel": false, "delete": false}');
SELECT t84_is('edit of a credit note is never given', my_entry_rights()->'credit_notes'->>'edit', 'false');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t84_is('viewer', my_entry_rights()->'sales_invoices'->>'edit', 'false');

-- ── documents: purchase 100 seed @ 10 + 50 spray @ 20; sale 40 seed @ 15; receipt 300 ──
SELECT set_config('request.jwt.claim.sub', :U, false);
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI1, :T, :O, 'PI-ER-1', CURRENT_DATE, :SUP, :L, 2000, 2000, 50, 50, 2100, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI1, :T, 1, :P, '1209', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'ER-B1'), (:PI1, :T, 2, :Q, '3808', 50, 'NOS', 20, 1000, 5, 25, 25, 1050, NULL);
SELECT post_purchase_invoice(:PI1);
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI1, :T, :O, 'SI-ER-1', CURRENT_DATE, 'CREDIT', :CUS, :L, 600, 600, 15, 15, 630, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:SI1, :T, 1, :P, '1209', (SELECT id FROM batch_register WHERE batch_number = 'ER-B1' AND tenant_id = :T), 40, 'BAG', 15, 600, 5, 15, 15, 630);
SELECT post_sales_invoice(:SI1);
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_date, receipt_type, receipt_purpose, party_id, payment_mode, amount, status)
VALUES (:R1, :T, :O, CURRENT_DATE, 'RECEIPT', 'INVOICE', :CUS, 'CASH', 300, 'DRAFT');
INSERT INTO receipt_allocations(tenant_id, receipt_id, invoice_type, invoice_id, allocated_amount) VALUES (:T, :R1, 'SALES_INVOICE', :SI1, 300);
SELECT rpc_post_payment_receipt(:T, :R1, :U, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1001'), (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1010'));
SELECT t84_books('start');

-- ── edit a posted sale: 40 -> 70 bags, rate 15 -> 16, a second item ──
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI1)->0, 70, 16),
  t84_line(jsonb_build_object('product_id', :Q, 'hsn_code', '3808', 'unit_of_measure', 'NOS', 'gst_rate', 5, 'batch_id', (SELECT id FROM batch_register WHERE product_id = :Q AND tenant_id = :T)), 10, 30))::text, false);
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t84_fails('a viewer cannot edit', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI1, '{}', current_setting('t.l'), 'wrong quantity'), 'do not have the right');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t84_fails('a reason is needed', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI1, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l'), ''), 'reason for the correction');
SELECT t84_fails('nothing changed', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI1, '{}', t84_lines('sales_invoice_lines', 'invoice_id', :SI1), 'wrong quantity'), 'Nothing was changed');
SELECT t84_fails('someone else was faster', format('SELECT amend_entry(%L, %L, %L, %L, %L, %L)', 'sales_invoices', :SI1, '{}', current_setting('t.l'), 'wrong quantity', now() - interval '1 day'), 'somebody else');
SELECT t84_fails('totals must fit the items', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI1, '{}', current_setting('t.l'), 'wrong quantity'), 'totals');
SELECT t84_is('sales manager with the right edits', amend_entry('sales_invoices', :SI1, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l')::jsonb, 'Wrong quantity typed')->>'reposted', 'true');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t84_is('same number, posted, marked corrected', (SELECT invoice_number || '/' || status || '/' || (corrected_at IS NOT NULL) FROM sales_invoices WHERE id = :SI1), 'SI-ER-1/POSTED/true');
SELECT t84_eq('new total', (SELECT net_receivable FROM sales_invoices WHERE id = :SI1), 1491);
SELECT t84_eq('receipt still set against it', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 1191);
SELECT t84_eq('debtors', t84_bal('1010'), 1191);
SELECT t84_eq('seed left', (SELECT current_qty FROM batch_register WHERE batch_number = 'ER-B1' AND tenant_id = :T), 30);
SELECT t84_eq('one live voucher', (SELECT count(*) FROM journal_vouchers WHERE reference_id = :SI1 AND status = 'POSTED'), 1);
SELECT t84_eq('the first one is kept, cancelled', (SELECT count(*) FROM journal_vouchers WHERE reference_id = :SI1 AND status = 'CANCELLED'), 1);
SELECT t84_books('after editing a sale');
SELECT t84_is('audit: one Edited entry with user and reason', (SELECT string_agg(kind || '/' || user_name || '/' || reason, ', ') FROM audit_logs WHERE record_id = :SI1 AND source = 'db' AND kind <> 'CREATED' AND user_name = 'ER Sales'), 'EDITED/ER Sales/Wrong quantity typed');
SELECT t84_is('audit: before and after', (SELECT (old_values->>'net_receivable') || ' > ' || (new_values->>'net_receivable') || ' ' || (new_values ? 'status')::text FROM audit_logs WHERE record_id = :SI1 AND kind = 'EDITED' AND user_name = 'ER Sales'), '630.00 > 1491.00 false');
SELECT t84_eq('audit: item changed from 40 to 70', (SELECT (new_values->>'qty')::numeric - (old_values->>'qty')::numeric FROM audit_logs WHERE parent_id = :SI1 AND kind = 'EDITED' AND user_name = 'ER Sales' AND table_name = 'sales_invoice_lines'), 30);

-- too much stock: everything stays as it was
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI1)->0, 700, 16))::text, false);
SELECT t84_fails('not more than there is', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI1, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l'), 'more bags'), 'stock');
SELECT t84_eq('unchanged', (SELECT net_receivable FROM sales_invoices WHERE id = :SI1), 1491);
-- fewer goods than paid for: the money goes free
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI1)->0, 10, 16))::text, false);
SELECT t84_eq('money set free', (amend_entry('sales_invoices', :SI1, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l')::jsonb, 'Only ten bags went')->>'freed')::numeric, 132);
SELECT t84_eq('invoice paid', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 0);
SELECT t84_eq('party has 132 in advance', t84_bal('1010'), -132);
SELECT t84_books('after reducing a sale');
-- a light change moves nothing
SELECT t84_is('narration only', amend_entry('sales_invoices', :SI1, '{"narration":"By van"}', t84_lines('sales_invoice_lines', 'invoice_id', :SI1), 'Note added')->>'reposted', 'false');
-- another buyer
SELECT amend_entry('sales_invoices', :SI1, jsonb_build_object('customer_id', :CU2, 'customer_name', 'ER Buyer Two'), t84_lines('sales_invoice_lines', 'invoice_id', :SI1), 'Wrong buyer picked');
SELECT t84_eq('first buyer has all his money free', (SELECT running_balance FROM rpt_party_statement(:CUS, CURRENT_DATE - 30, CURRENT_DATE) ORDER BY seq DESC LIMIT 1), -300);
SELECT t84_eq('second owes the invoice', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 168);
SELECT t84_books('after changing the buyer');

-- ── edit a posted purchase whose seed is partly sold ──
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('purchase_invoice_lines', 'invoice_id', :PI1)->0, 100, 11, 'received_qty'), t84_lines('purchase_invoice_lines', 'invoice_id', :PI1)->1)::text, false);
SELECT t84_fails('rate of sold goods is fixed', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'purchase_invoices', :PI1, t84_head(current_setting('t.l')::jsonb, 'net_payable'), current_setting('t.l'), 'rate was 11'), 'debit note');
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('purchase_invoice_lines', 'invoice_id', :PI1)->0, 5, 10, 'received_qty'), t84_lines('purchase_invoice_lines', 'invoice_id', :PI1)->1)::text, false);
SELECT t84_fails('nor fewer than sold', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'purchase_invoices', :PI1, t84_head(current_setting('t.l')::jsonb, 'net_payable'), current_setting('t.l'), 'only five'), 'already sold');
SELECT set_config('t.l', jsonb_build_array(t84_lines('purchase_invoice_lines', 'invoice_id', :PI1)->1)::text, false);
SELECT t84_fails('nor the item removed', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'purchase_invoices', :PI1, t84_head(current_setting('t.l')::jsonb, 'net_payable'), current_setting('t.l'), 'no seed'), 'cannot be removed');
-- 120 seed came, and the spray cost 22: listed the other way round
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('purchase_invoice_lines', 'invoice_id', :PI1)->1, 50, 22, 'received_qty'), t84_line(t84_lines('purchase_invoice_lines', 'invoice_id', :PI1)->0, 120, 10, 'received_qty'))::text, false);
SELECT amend_entry('purchase_invoices', :PI1, t84_head(current_setting('t.l')::jsonb, 'net_payable'), current_setting('t.l')::jsonb, 'Bill read wrongly');
SELECT t84_is('batches keep their numbers', (SELECT string_agg(batch_number || ' ' || trim_scale(current_qty) || ' @ ' || trim_scale(landing_cost_per_unit), ', ' ORDER BY batch_number) FROM batch_register WHERE tenant_id = :T), 'ER-B1 110 @ 10, PI-ER-1-L2 50 @ 22');
SELECT t84_eq('creditors', t84_bal('2001'), -2415);
SELECT t84_books('after editing a purchase');
SELECT t84_fails('cannot be cancelled once sold', format('SELECT cancel_entry(%L, %L, %L)', 'purchase_invoices', :PI1, 'entered twice'), 'already sold');
-- a second purchase, corrected freely, then cancelled
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI2, :T, :O, 'PI-ER-2', CURRENT_DATE, :SUP, :L, 1000, 1000, 25, 25, 1050, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI2, :T, 1, :P, '1209', 100, 'BAG', 10, 1000, 5, 25, 25, 1050, 'ER-B2');
SELECT post_purchase_invoice(:PI2);
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('purchase_invoice_lines', 'invoice_id', :PI2)->0 || '{"batch_number":"ER-B3","expiry_date":"2030-01-31"}', 60, 12, 'received_qty'))::text, false);
SELECT amend_entry('purchase_invoices', :PI2, t84_head(current_setting('t.l')::jsonb, 'net_payable') || jsonb_build_object('received_at_location', :L2), current_setting('t.l')::jsonb, 'Batch and rate wrong');
SELECT t84_is('batch corrected in place', (SELECT string_agg(batch_number || ' ' || trim_scale(current_qty) || '/' || trim_scale(opening_qty) || ' @ ' || trim_scale(landing_cost_per_unit) || ' ' || expiry_date, ', ') FROM batch_register WHERE purchase_invoice_id = :PI2), 'ER-B3 60/60 @ 12 2030-01-31');
SELECT t84_books('after correcting a fresh purchase');
SELECT t84_fails('cancelling needs a reason', format('SELECT cancel_entry(%L, %L, %L)', 'purchase_invoices', :PI2, ' '), 'reason for cancelling');
SELECT cancel_entry('purchase_invoices', :PI2, 'Entered twice');
SELECT t84_is('cancelled with name and reason', (SELECT status || '/' || cancelled_by_name || '/' || cancel_reason FROM purchase_invoices WHERE id = :PI2), 'CANCELLED/ER Admin/Entered twice');
SELECT t84_eq('its batch is gone', (SELECT count(*) FROM batch_register WHERE batch_number LIKE 'ER-B3%' AND tenant_id = :T), 0);
SELECT t84_is('audit: Cancelled', (SELECT string_agg(kind || '/' || reason, ', ') FROM audit_logs WHERE record_id = :PI2 AND source = 'db' AND kind = 'CANCELLED'), 'CANCELLED/Entered twice');
SELECT t84_fails('not twice', format('SELECT cancel_entry(%L, %L, %L)', 'purchase_invoices', :PI2, 'entered twice'), 'already cancelled');
SELECT t84_fails('and not edited', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'purchase_invoices', :PI2, '{}', current_setting('t.l'), 'again again'), 'is cancelled');
SELECT t84_books('after cancelling a purchase');

-- ── receipts ──
SELECT t84_eq('receipt set against the second invoice', (SELECT count(*) FROM receipt_allocations WHERE receipt_id = :R1), 0);
SELECT amend_entry('sales_invoices', :SI1, jsonb_build_object('customer_id', :CUS, 'customer_name', 'ER Buyer'), t84_lines('sales_invoice_lines', 'invoice_id', :SI1), 'It was the first buyer');
SELECT allocate_posted_receipt(:R1, jsonb_build_array(jsonb_build_object('invoice_id', :SI1, 'amount', 168)));
SELECT t84_eq('paid', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 0);
SELECT t84_eq('receipt 300 was 100', (amend_entry('payment_receipts', :R1, '{"amount":100}', NULL, 'Typed 300 for 100')->>'freed')::numeric, 68);
SELECT t84_eq('invoice open again', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 68);
SELECT t84_eq('cash', t84_bal('1001'), 100);
SELECT t84_books('after editing a receipt');
SELECT t84_fails('its type is fixed: unknown fields are ignored', format('SELECT amend_entry(%L, %L, %L, NULL, %L)', 'payment_receipts', :R1, '{"receipt_type":"PAYMENT","status":"DRAFT"}', 'try it out'), 'Nothing was changed');
-- a cheque
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_date, receipt_type, receipt_purpose, party_id, payment_mode, amount, cheque_no, cheque_date, bank_name, status)
VALUES (:R2, :T, :O, CURRENT_DATE, 'RECEIPT', 'ADVANCE', :CUS, 'CHEQUE', 500, '000123', CURRENT_DATE, 'SBI', 'DRAFT');
SELECT rpc_post_payment_receipt(:T, :R2, :U, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1002'), (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1010'));
SELECT allocate_posted_receipt(:R2, jsonb_build_array(jsonb_build_object('invoice_id', :SI1, 'amount', 68)));
SELECT amend_entry('payment_receipts', :R2, '{"amount":450,"cheque_no":"000124"}', NULL, 'Cheque number wrong');
SELECT t84_is('diary follows', (SELECT string_agg(cheque_no || ' ' || trim_scale(amount) || ' ' || status, ', ') FROM cheque_diary WHERE receipt_id = :R2), '000124 450 RECEIVED');
SELECT t84_eq('advance still set against the invoice', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 0);
SELECT t84_eq('cheques in hand', t84_bal('1003'), 450);
SELECT t84_is('audit: one entry', (SELECT string_agg(kind || ' ' || (new_values->>'amount'), ', ') FROM audit_logs WHERE record_id = :R2 AND source = 'db' AND kind = 'EDITED'), 'EDITED 450.00');
SELECT t84_eq('audit: nothing about the diary', (SELECT count(*) FROM audit_logs a JOIN audit_logs b ON b.txid = a.txid AND b.table_name = 'cheque_diary' WHERE a.record_id = :R2 AND a.kind = 'EDITED'), 0);
SELECT cancel_entry('payment_receipts', :R2, 'Cheque never came');
SELECT t84_eq('no cheque left', t84_bal('1003') + (SELECT count(*) FROM cheque_diary WHERE receipt_id = :R2), 0);
SELECT t84_eq('invoice open again after cancelling', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 68);
SELECT t84_books('after cancelling a cheque');

-- ── vouchers ──
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, narration, status, total_debit, total_credit)
VALUES (:J1, :T, :O, 'JV-ER-1', CURRENT_DATE, 'JOURNAL', 'Rent', 'DRAFT', 50, 50);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount)
SELECT :T, :J1, n, (SELECT id FROM chart_of_accounts WHERE tenant_id = :T AND account_code = c), dr, cr FROM (VALUES (1,'4030',50,0),(2,'1001',0,50)) v(n,c,dr,cr);
SELECT rpc_post_journal_voucher(:T, :J1, :U);
SELECT set_config('t.l', jsonb_build_array(t84_lines('journal_voucher_lines', 'voucher_id', :J1)->0 || '{"debit_amount":80}', t84_lines('journal_voucher_lines', 'voucher_id', :J1)->1 || '{"credit_amount":70}')::text, false);
SELECT t84_fails('must balance', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'journal_vouchers', :J1, '{"total_debit":80,"total_credit":80}', current_setting('t.l'), 'rent is 80'), 'balance');
SELECT set_config('t.l', jsonb_build_array(t84_lines('journal_voucher_lines', 'voucher_id', :J1)->0 || '{"debit_amount":80}', t84_lines('journal_voucher_lines', 'voucher_id', :J1)->1 || '{"credit_amount":80}')::text, false);
SELECT amend_entry('journal_vouchers', :J1, '{"total_debit":80,"total_credit":80}', current_setting('t.l')::jsonb, 'rent is 80');
SELECT t84_eq('rent', t84_bal('4030'), 80);
SELECT t84_fails('system vouchers follow their document', format('SELECT cancel_entry(%L, %L, %L)', 'journal_vouchers', (SELECT journal_voucher_id FROM sales_invoices WHERE id = :SI1), 'just because'), 'for another entry');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT t84_fails('the Branch Admin lost this right', format('SELECT cancel_entry(%L, %L, %L)', 'journal_vouchers', :J1, 'just because'), 'do not have the right');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT cancel_entry('journal_vouchers', :J1, 'Paid by the owner');
SELECT t84_eq('no rent', t84_bal('4030'), 0);

-- ── later entries stand in the way ──
INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id, goods_returned, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES (:CN1, :T, :O, 'CN-ER-1', CURRENT_DATE, 'PRICE_ADJUSTMENT', :SI1, :CUS, false, 40, 1, 1, 42, 'DRAFT');
INSERT INTO credit_note_lines(credit_note_id, tenant_id, hsn_code, product_id, return_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:CN1, :T, '1209', :P, 10, 'BAG', 4, 40, 5, 1, 1, 42);
SELECT post_credit_note(:CN1);
SELECT t84_eq('open after the credit note', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 26);
SELECT t84_fails('credit note first', format('SELECT cancel_entry(%L, %L, %L)', 'sales_invoices', :SI1, 'buyer refused'), 'credit note CN-ER-1');
SELECT t84_fails('also for an edit', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI1, jsonb_build_object('customer_id', :CU2), t84_lines('sales_invoice_lines', 'invoice_id', :SI1), 'other buyer'), 'credit note CN-ER-1');
SELECT t84_fails('no edit of a credit note', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'credit_notes', :CN1, '{}', '[]', 'other value'), 'cancel it and make a new one');
SELECT cancel_entry('credit_notes', :CN1, 'Price was right');
SELECT t84_eq('open again', (SELECT outstanding_amount FROM sales_invoices WHERE id = :SI1), 68);
SELECT t84_books('after cancelling a credit note');
-- debit note
INSERT INTO purchase_returns(id, tenant_id, organisation_id, return_number, return_date, original_invoice_id, supplier_id, return_reason, return_type, goods_returned, return_from_location, taxable_amount, cgst_amount, sgst_amount, total_amount, status)
VALUES (:DN1, :T, :O, 'DN-ER-1', CURRENT_DATE, :PI1, :SUP, 'Torn bags', 'DAMAGED', true, :L, 100, 2.5, 2.5, 105, 'DRAFT');
INSERT INTO purchase_return_lines(return_id, tenant_id, invoice_line_id, product_id, batch_id, return_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
SELECT :DN1, :T, l.id, :P, l.batch_id, 10, 'BAG', 10, 100, 5, 2.5, 2.5, 105 FROM purchase_invoice_lines l WHERE l.invoice_id = :PI1 AND l.product_id = :P;
SELECT post_purchase_return(:DN1);
SELECT t84_books('debit note');
SELECT t84_eq('seed after the return', (SELECT current_qty FROM batch_register WHERE batch_number = 'ER-B1' AND tenant_id = :T), 100);
SELECT t84_fails('debit note first', format('SELECT cancel_entry(%L, %L, %L)', 'purchase_invoices', :PI1, 'entered twice'), 'debit note DN-ER-1');
SELECT cancel_entry('purchase_returns', :DN1, 'Supplier refused');
SELECT t84_eq('seed back', (SELECT current_qty FROM batch_register WHERE batch_number = 'ER-B1' AND tenant_id = :T), 110);
SELECT t84_eq('bill open in full', (SELECT outstanding_amount FROM purchase_invoices WHERE id = :PI1), 2415);
SELECT t84_books('after cancelling a debit note');
-- a locked month
INSERT INTO period_locks(tenant_id, organisation_id, lock_type, period_from, period_to, is_locked) VALUES (:T, :O, 'FINANCIAL', CURRENT_DATE, CURRENT_DATE, true);
SELECT t84_fails('locked month: no cancel', format('SELECT cancel_entry(%L, %L, %L)', 'sales_invoices', :SI1, 'buyer refused'), 'locked');
SELECT t84_fails('locked month: no edit, not even a note', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI1, '{"narration":"x"}', t84_lines('sales_invoice_lines', 'invoice_id', :SI1), 'other text'), 'locked');
UPDATE period_locks SET is_locked = false WHERE tenant_id = :T;
-- a filed return
RESET ROLE;
INSERT INTO gst_return_periods(tenant_id, organisation_id, gstin, return_period, return_type, status) VALUES (:T, :O, '19ABCDE1234F1Z5', to_char(CURRENT_DATE, 'MMYYYY'), 'GSTR1', 'FILED');
SET ROLE authenticated;
SELECT t84_fails('filed GSTR-1', format('SELECT cancel_entry(%L, %L, %L)', 'sales_invoices', :SI1, 'buyer refused'), 'already filed');
RESET ROLE;
DELETE FROM gst_return_periods WHERE tenant_id = :T;
SET ROLE authenticated;
-- the sales manager edits but does not cancel
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t84_fails('sales manager cannot cancel', format('SELECT cancel_entry(%L, %L, %L)', 'sales_invoices', :SI1, 'buyer refused'), 'do not have the right');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t84_eq('money set free', (cancel_entry('sales_invoices', :SI1, 'Buyer refused the goods')->>'freed')::numeric, 100);
SELECT t84_eq('stock is back', (SELECT current_qty FROM batch_register WHERE batch_number = 'ER-B1' AND tenant_id = :T), 120);
SELECT t84_eq('not in the GST register', (SELECT count(*) FROM vw_gst_sales_register), 0);
SELECT t84_books('after cancelling a sale');
-- now nothing hangs on the purchase any more
SELECT cancel_entry('purchase_invoices', :PI1, 'Whole bill was wrong');
SELECT t84_eq('no stock value', t84_bal('1020'), 0);
SELECT t84_books('after cancelling the purchase');

-- ── drafts: delete, and direct changes ──
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI2, :T, :O, 'SI-ER-2', CURRENT_DATE, 'CREDIT', :CUS, :L, 100, 100, 2.5, 2.5, 105, 'DRAFT'), (:SI3, :T, :O, 'SI-ER-3', CURRENT_DATE, 'CREDIT', :CUS, :L, 100, 100, 2.5, 2.5, 105, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
SELECT i::uuid, :T, 1, :P, '1209', 5, 'BAG', 20, 100, 5, 2.5, 2.5, 105 FROM (VALUES (:SI2), (:SI3)) v(i);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t84_fails('delete needs the right', format('SELECT delete_entry(%L, %L)', 'sales_invoices', :SI2), 'do not have the right');
SELECT t84_fails('cancelling a draft directly needs it too', format('UPDATE sales_invoices SET status = %L WHERE id = %L', 'CANCELLED', :SI2), 'do not have the right');
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI2)->0, 6, 20))::text, false);
SELECT t84_is('a draft is corrected without a reason', amend_entry('sales_invoices', :SI2, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l')::jsonb)->>'reposted', 'false');
SELECT t84_eq('draft total', (SELECT net_receivable FROM sales_invoices WHERE id = :SI2 AND status = 'DRAFT'), 126);
SELECT set_config('request.jwt.claim.sub', :UA, false);
SELECT t84_fails('direct edit of a draft needs the right', format('UPDATE sales_invoices SET narration = %L WHERE id = %L', 'x', :SI2), 'do not have the right');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t84_fails('a posted or cancelled one is not deleted', format('SELECT delete_entry(%L, %L)', 'sales_invoices', :SI1), 'only a draft can be deleted');
SELECT t84_is('draft deleted', delete_entry('sales_invoices', :SI2, 'Not needed'), 'SI-ER-2');
SELECT t84_eq('gone with its items', (SELECT count(*) FROM sales_invoices WHERE id = :SI2) + (SELECT count(*) FROM sales_invoice_lines WHERE invoice_id = :SI2), 0);
SELECT t84_is('audit: Deleted, with reason', (SELECT kind || '/' || reason FROM audit_logs WHERE record_id = :SI2 AND kind = 'DELETED' AND source = 'db'), 'DELETED/Not needed');
SELECT cancel_entry('sales_invoices', :SI3, 'Buyer changed his mind');
SELECT t84_is('a draft can be cancelled', (SELECT status::text FROM sales_invoices WHERE id = :SI3), 'CANCELLED');

-- ── orders ──
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, customer_name, from_location, total_taxable_amount, total_gst_amount, total_amount, status)
VALUES (:SO1, :T, :O, generate_so_number(:T, :O), CURRENT_DATE, :CUS, 'ER Buyer', :L, 100, 5, 105, 'DRAFT');
INSERT INTO sales_order_lines(so_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, gst_amount, line_total) VALUES (:SO1, :T, 1, :P, 5, 'BAG', 20, 100, 5, 5, 105);
SELECT confirm_sales_order(:SO1);
SELECT t84_is('confirmed order: 8 bags instead of 5', amend_entry('sales_orders', :SO1, '{"total_taxable_amount":160,"total_gst_amount":8,"total_amount":168}',
  jsonb_build_array(t84_lines('sales_order_lines', 'so_id', :SO1)->0 || '{"ordered_qty":8,"taxable_amount":160,"gst_amount":8,"line_total":168}'), 'Buyer wants more')->>'reposted', 'true');
SELECT t84_is('still confirmed', (SELECT o.status || ' ' || trim_scale(l.ordered_qty) FROM sales_orders o JOIN sales_order_lines l ON l.so_id = o.id WHERE o.id = :SO1), 'CONFIRMED 8');
SELECT cancel_entry('sales_orders', :SO1, 'Buyer went elsewhere');
SELECT t84_is('order cancelled', (SELECT status::text FROM sales_orders WHERE id = :SO1), 'CANCELLED');

INSERT INTO purchase_orders(id, tenant_id, organisation_id, po_number, po_date, supplier_id, total_taxable_amount, total_gst_amount, total_amount, status)
VALUES (:PO1, :T, :O, generate_po_number(:T, :O), CURRENT_DATE, :SUP, 100, 5, 105, 'DRAFT');
INSERT INTO purchase_order_lines(po_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price, gst_rate, gst_amount, total_amount) VALUES (:PO1, :T, 1, :P, 10, 'BAG', 10, 5, 5, 105);
SELECT send_po_without_request(:PO1, 'Urgent, season starts');
SELECT amend_entry('purchase_orders', :PO1, '{"total_taxable_amount":200,"total_gst_amount":10,"total_amount":210}', jsonb_build_array(t84_lines('purchase_order_lines', 'po_id', :PO1)->0 || '{"ordered_qty":20,"gst_amount":10,"total_amount":210}'), 'Twenty, not ten');
SELECT t84_is('sent order corrected', (SELECT o.status || ' ' || trim_scale(l.ordered_qty) FROM purchase_orders o JOIN purchase_order_lines l ON l.po_id = o.id WHERE o.id = :PO1), 'SENT 20');
SELECT cancel_entry('purchase_orders', :PO1, 'Supplier has none');

-- numbers do not repeat after a delete
INSERT INTO sales_quotations(tenant_id, organisation_id, quotation_number, quotation_date, status) VALUES (:T, :O, generate_sq_number(:T, :O), CURRENT_DATE, 'DRAFT');
INSERT INTO sales_quotations(tenant_id, organisation_id, quotation_number, quotation_date, status) VALUES (:T, :O, generate_sq_number(:T, :O), CURRENT_DATE, 'DRAFT');
SELECT delete_entry('sales_quotations', (SELECT id FROM sales_quotations WHERE tenant_id = :T AND quotation_number LIKE '%-00001'));
SELECT t84_is('next number', right(generate_sq_number(:T, :O), 5), '00003');
SELECT cancel_entry('sales_quotations', (SELECT id FROM sales_quotations WHERE tenant_id = :T AND quotation_number LIKE '%-00002'), 'Not wanted');

-- ── an invoice on an order, closed order, credit limit, goods return, two items in one batch ──
\set PI3 '''00000000-0000-0000-0000-00000e840053'''
\set SI4 '''00000000-0000-0000-0000-00000e840064'''
\set SO2 '''00000000-0000-0000-0000-00000e840092'''
\set CN2 '''00000000-0000-0000-0000-00000e8400b2'''
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI3, :T, :O, 'PI-ER-3', CURRENT_DATE, :SUP, :L, 1000, 1000, 25, 25, 1050, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI3, :T, 1, :P, '1209', 60, 'BAG', 10, 600, 5, 15, 15, 630, 'ER-B9'), (:PI3, :T, 2, :P, '1209', 40, 'BAG', 10, 400, 5, 10, 10, 420, 'ER-B9');
SELECT post_purchase_invoice(:PI3);
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, customer_name, from_location, total_taxable_amount, total_gst_amount, total_amount, status)
VALUES (:SO2, :T, :O, generate_so_number(:T, :O), CURRENT_DATE, :CUS, 'ER Buyer', :L, 1000, 50, 1050, 'DRAFT');
INSERT INTO sales_order_lines(so_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, gst_amount, line_total) VALUES (:SO2, :T, 1, :P, 50, 'BAG', 20, 1000, 5, 50, 1050);
SELECT confirm_sales_order(:SO2);
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, so_id, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status)
VALUES (:SI4, :T, :O, 'SI-ER-4', CURRENT_DATE, 'CREDIT', :CUS, :L, :SO2, 800, 800, 20, 20, 840, 'DRAFT');
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, so_line_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
SELECT :SI4, :T, 1, :P, (SELECT id FROM sales_order_lines WHERE so_id = :SO2), '1209', (SELECT id FROM batch_register WHERE batch_number = 'ER-B9' AND tenant_id = :T), 40, 'BAG', 20, 800, 5, 20, 20, 840;
SELECT post_sales_invoice(:SI4);
SELECT t84_fails('an invoiced order is not cancelled', format('SELECT cancel_entry(%L, %L, %L)', 'sales_orders', :SO2, 'not wanted'), 'SI-ER-4');
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI4)->0, 30, 20))::text, false);
SELECT amend_entry('sales_invoices', :SI4, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l')::jsonb, 'Thirty went');
SELECT t84_is('order follows the correction', (SELECT o.status || ' ' || trim_scale(l.invoiced_qty) FROM sales_orders o JOIN sales_order_lines l ON l.so_id = o.id WHERE o.id = :SO2), 'PARTIALLY_INVOICED 30');
UPDATE sales_orders SET status = 'CLOSED' WHERE id = :SO2;
SELECT set_config('t.l', jsonb_build_array(t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI4)->0, 50, 20))::text, false);
SELECT amend_entry('sales_invoices', :SI4, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l')::jsonb, 'Fifty went');
SELECT t84_is('a closed order stays closed', (SELECT o.status || ' ' || trim_scale(l.invoiced_qty) FROM sales_orders o JOIN sales_order_lines l ON l.so_id = o.id WHERE o.id = :SO2), 'CLOSED 50');
-- two items in one batch: more of the second is fine although some is sold
SELECT set_config('t.l', jsonb_build_array(t84_lines('purchase_invoice_lines', 'invoice_id', :PI3)->0, t84_line(t84_lines('purchase_invoice_lines', 'invoice_id', :PI3)->1, 50, 10, 'received_qty'))::text, false);
SELECT amend_entry('purchase_invoices', :PI3, t84_head(current_setting('t.l')::jsonb, 'net_payable'), current_setting('t.l')::jsonb, 'Fifty in the second');
SELECT t84_eq('batch holds both', (SELECT current_qty FROM batch_register WHERE batch_number = 'ER-B9' AND tenant_id = :T), 60);
SELECT t84_books('order, shared batch');
-- credit limit: a bigger invoice goes over and is recorded; cancelling or shrinking takes the record away (087). Cash only: needs the admin's reason
UPDATE parties SET credit_cash_only = true WHERE id = :CUS;
SELECT set_config('t.l', jsonb_build_array((t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI4)->0, 50, 40)))::text, false);
SELECT t84_fails('over the limit', format('SELECT amend_entry(%L, %L, %L, %L, %L)', 'sales_invoices', :SI4, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l'), 'Rate is 40'), 'Credit limit');
SELECT amend_entry('sales_invoices', :SI4, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l')::jsonb, 'Rate is 40', NULL, 'Good payer, agreed by phone');
SELECT t84_eq('posted on approval', (SELECT net_receivable FROM sales_invoices WHERE id = :SI4 AND status = 'POSTED'), 2100);
SELECT t84_eq('recorded', (SELECT count(*) FROM credit_excess WHERE invoice_id = :SI4 AND cash_only), 1);
UPDATE parties SET credit_cash_only = false, credit_limit = 1200 WHERE id = :CUS;
SELECT set_config('t.l2', jsonb_build_array((t84_line(t84_lines('sales_invoice_lines', 'invoice_id', :SI4)->0, 50, 1)))::text, false);
SELECT amend_entry('sales_invoices', :SI4, t84_head(current_setting('t.l2')::jsonb, 'net_receivable'), current_setting('t.l2')::jsonb, 'Rate is 1');
SELECT t84_eq('fits now: no record', (SELECT count(*) FROM credit_excess WHERE invoice_id = :SI4), 0);
SELECT amend_entry('sales_invoices', :SI4, t84_head(current_setting('t.l')::jsonb, 'net_receivable'), current_setting('t.l')::jsonb, 'Rate is 40 after all');
SELECT t84_eq('over again: recorded, no approval', (SELECT count(*) FROM credit_excess WHERE invoice_id = :SI4 AND NOT cash_only AND dues_after > 1200), 1);
-- goods came back; the credit note is cancelled: the goods leave again and the request can be credited afresh
DO $$ DECLARE rq uuid; BEGIN
  rq := (create_return_request('00000000-0000-0000-0000-00000e840064', '{"reason_code":"NOT_SOLD","reason_detail":"Ten bags not sold","party_letter_ref":"LTR-ER-1","goods_delivered":true}',
          (SELECT jsonb_agg(jsonb_build_object('original_line_id', id, 'requested_qty', 10)) FROM sales_invoice_lines WHERE invoice_id = '00000000-0000-0000-0000-00000e840064'))).id;
  PERFORM verify_return_compliance(rq, true, null, 'NOT_APPLICABLE');
  PERFORM verify_return_custody(rq, 'RETURNED_PHYSICALLY', '00000000-0000-0000-0000-00000e840021', (SELECT jsonb_agg(jsonb_build_object('line_id', id, 'verified_qty', requested_qty)) FROM sales_return_request_lines WHERE request_id = rq));
  PERFORM approve_return_request(rq, 'Branch Manager', 'Checked the goods at the godown');
END $$;
SELECT t84_fails('return request first', format('SELECT cancel_entry(%L, %L, %L)', 'sales_invoices', :SI4, 'buyer refused'), 'return request');
INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id, goods_returned, return_to_location, taxable_amount, cgst_amount, sgst_amount, total_amount, status, return_request_id)
VALUES (:CN2, :T, :O, 'CN-ER-2', CURRENT_DATE, 'RETURN_OF_GOODS', :SI4, :CUS, true, :L, 400, 10, 10, 420, 'DRAFT', (SELECT id FROM sales_return_requests WHERE original_invoice_id = :SI4));
INSERT INTO credit_note_lines(credit_note_id, tenant_id, original_line_id, hsn_code, product_id, batch_id, return_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
SELECT :CN2, :T, l.id, '1209', :P, l.batch_id, 10, 'BAG', 40, 400, 5, 10, 10, 420 FROM sales_invoice_lines l WHERE l.invoice_id = :SI4;
SELECT post_credit_note(:CN2);
SELECT t84_books('goods returned');
SELECT cancel_entry('credit_notes', :CN2, 'Goods went back to him');
SELECT t84_is('request can be credited again', (SELECT status FROM sales_return_requests WHERE original_invoice_id = :SI4), 'APPROVED');
SELECT t84_eq('stock as before the return', (SELECT current_qty FROM batch_register WHERE batch_number = 'ER-B9' AND tenant_id = :T), 60);
SELECT t84_books('after cancelling the return credit note');

-- another company
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '', false);
DROP FUNCTION t84_eq(text,numeric,numeric), t84_is(text,text,text), t84_fails(text,text,text), t84_bal(text), t84_lines(text,text,uuid), t84_line(jsonb,numeric,numeric,text), t84_head(jsonb,text), t84_books(text);
\echo 'entry rights: all checks passed'
