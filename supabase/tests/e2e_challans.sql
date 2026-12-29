-- ============================================================
-- Migration 088: goods delivered on a handwritten challan and invoiced afterwards.
-- After every step: trial balance 0, batches = ledger, 1020 = stock at cost, 1025 = cost of what is still to be invoiced.
-- UUID prefix e88.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000e880001'''
\set O   '''00000000-0000-0000-0000-00000e880002'''
\set U   '''00000000-0000-0000-0000-00000e880011'''
\set US  '''00000000-0000-0000-0000-00000e880012'''
\set UV  '''00000000-0000-0000-0000-00000e880013'''
\set L   '''00000000-0000-0000-0000-00000e880021'''
\set L2  '''00000000-0000-0000-0000-00000e880022'''
\set LC  '''00000000-0000-0000-0000-00000e880023'''
\set LD  '''00000000-0000-0000-0000-00000e880024'''
\set P   '''00000000-0000-0000-0000-00000e880031'''
\set Q   '''00000000-0000-0000-0000-00000e880032'''
\set F   '''00000000-0000-0000-0000-00000e880033'''
\set SUP '''00000000-0000-0000-0000-00000e880041'''
\set C   '''00000000-0000-0000-0000-00000e880042'''
\set C2  '''00000000-0000-0000-0000-00000e880043'''
\set CF  '''00000000-0000-0000-0000-00000e880044'''
\set CC  '''00000000-0000-0000-0000-00000e880045'''
\set M   '''00000000-0000-0000-0000-00000e880051'''
\set SO  '''00000000-0000-0000-0000-00000e880061'''
\set I1  '''00000000-0000-0000-0000-00000e880071'''
\set I2  '''00000000-0000-0000-0000-00000e880072'''
\set I3  '''00000000-0000-0000-0000-00000e880073'''

CREATE FUNCTION public.t88_eq(label text, got numeric, want numeric) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t88_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t88_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM; END;
  RAISE EXCEPTION 'FAIL [%]: expected "%", but it succeeded', label, expect; END $$;
CREATE FUNCTION public.t88_bal(code text) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0) FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
    JOIN chart_of_accounts a ON a.id = l.account_id WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id() $$;
CREATE FUNCTION public.t88_at(p uuid, l uuid) RETURNS numeric LANGUAGE sql STABLE AS $$ SELECT COALESCE(SUM(balance_qty), 0) FROM stock_balance WHERE product_id = p AND location_id = l $$;
CREATE FUNCTION public.t88_batch(p uuid) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT batch_id FROM memo_purchase_lines WHERE product_id = p LIMIT 1 $$;
/** challan by its paper number */
CREATE FUNCTION public.t88_id(no text) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT id FROM sale_challans WHERE manual_no = no ORDER BY created_at DESC LIMIT 1 $$;
CREATE FUNCTION public.t88_line(no text, n int DEFAULT 1) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT id FROM sale_challan_lines WHERE challan_id = t88_id(no) AND line_no = n $$;
CREATE FUNCTION public.t88_pend(no text) RETURNS numeric LANGUAGE sql STABLE AS $$ SELECT pending_qty FROM vw_sale_challans WHERE id = t88_id(no) $$;
CREATE FUNCTION public.t88_state(no text) RETURNS text LANGUAGE sql STABLE AS $$ SELECT state FROM vw_sale_challans WHERE id = t88_id(no) $$;
/** one-item challan from the godown */
CREATE FUNCTION public.t88_ch(no text, party uuid, prod uuid, q numeric, d date DEFAULT CURRENT_DATE - 4, post boolean DEFAULT true, more jsonb DEFAULT '{}', sol uuid DEFAULT NULL) RETURNS uuid LANGUAGE sql AS $$
  SELECT (save_sale_challan(jsonb_build_object('manual_no', no, 'challan_date', d, 'party_id', party, 'from_location', '00000000-0000-0000-0000-00000e880021') || more,
    jsonb_build_array(jsonb_build_object('product_id', prod, 'batch_id', t88_batch(prod), 'qty', q, 'unit_rate', 20, 'so_line_id', sol)), post)->>'id')::uuid $$;
/** an invoice line for a challan line, or without one */
CREATE FUNCTION public.t88_il(inv uuid, cl uuid, prod uuid, q numeric, loc uuid DEFAULT NULL) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, line_total, challan_line_id, location_id)
  SELECT inv, get_tenant_id(), COALESCE(max(line_no), 0) + 1, prod, '3808', t88_batch(prod), q, 'KG', 20, q * 20, 0, q * 20, cl, loc FROM sales_invoice_lines WHERE invoice_id = inv;
  UPDATE sales_invoices SET taxable_amount = t.x, gross_amount = t.x, net_receivable = t.x FROM (SELECT SUM(taxable_amount) x FROM sales_invoice_lines WHERE invoice_id = inv) t WHERE id = inv; END $$;
CREATE FUNCTION public.t88_books(label text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE t uuid := public.get_tenant_id(); x numeric; y numeric; r record; BEGIN
  SELECT SUM(l.debit_amount - l.credit_amount) INTO x FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED' WHERE v.tenant_id = t;
  IF COALESCE(x, 0) <> 0 THEN RAISE EXCEPTION 'FAIL [%]: trial balance %', label, x; END IF;
  SELECT b.batch_number, b.current_qty, COALESCE((SELECT SUM(balance_qty) FROM stock_balance s WHERE s.batch_id = b.id), 0) AS q INTO r FROM batch_register b
   WHERE b.tenant_id = t AND b.current_qty <> COALESCE((SELECT SUM(balance_qty) FROM stock_balance s WHERE s.batch_id = b.id), 0) LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'FAIL [%]: batch % says %, the locations %', label, r.batch_number, r.current_qty, r.q; END IF;
  IF EXISTS (SELECT 1 FROM stock_balance WHERE tenant_id = t AND balance_qty < 0) THEN RAISE EXCEPTION 'FAIL [%]: negative stock', label; END IF;
  SELECT COALESCE(SUM(current_qty * landing_cost_per_unit), 0) INTO x FROM batch_register WHERE tenant_id = t; y := t88_bal('1020');
  IF abs(x - y) > 0.05 THEN RAISE EXCEPTION 'FAIL [%]: stock at cost % but account 1020 %', label, x, y; END IF;
  SELECT COALESCE(SUM(pending_cost), 0) INTO x FROM vw_sale_challan_lines; y := t88_bal('1025');
  IF x <> y THEN RAISE EXCEPTION 'FAIL [%]: challans pending % but account 1025 %', label, x, y; END IF;
  IF EXISTS (SELECT 1 FROM vw_sale_challan_lines WHERE pending_qty < 0 OR pending_cost < 0 OR (pending_qty = 0 AND pending_cost <> 0)) THEN RAISE EXCEPTION 'FAIL [%]: a challan line does not add up', label; END IF;
  RAISE NOTICE 'ok   books agree: %', label; END $$;
DO $$ DECLARE f text; BEGIN FOR f IN SELECT oid::regprocedure::text FROM pg_proc WHERE proname LIKE 't88\_%' LOOP EXECUTE 'GRANT EXECUTE ON FUNCTION ' || f || ' TO authenticated'; END LOOP; END $$;

-- ── setup (account 1025 is left out on purpose: the first challan makes it) ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'sch-1', 'Challans');
SELECT onboard_tenant(:T, 'Challans');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@sch.test'), (:US, 's@sch.test'), (:UV, 'v@sch.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'CH Admin'), (:US, :T, 'CH Stock'), (:UV, :T, 'CH Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Challans Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, u.id, r.id, :O FROM (VALUES (:U::uuid, 'SUPER_ADMIN'), (:US::uuid, 'STOCK_MANAGER'), (:UV::uuid, 'VIEWER')) u(id, n) JOIN roles r ON r.tenant_id = :T AND r.name = u.n;
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1003','Cheques in Hand','ASSET',NULL),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2005','GRIP','LIABILITY',NULL),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),('2012','IGST Payable','LIABILITY','TAX'),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),('4050','Loss','EXPENSE',NULL)) v(c,n,t,ctl)
 WHERE NOT EXISTS (SELECT 1 FROM chart_of_accounts a WHERE a.tenant_id = :T AND a.account_code = v.c);
DELETE FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '1025';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Godown', 'OWN'), (:L2, :T, :O, 'Shop', 'OWN'), (:LC, :T, :O, 'C&F Depot', 'CF_DEPOT'), (:LD, :T, :O, 'Damaged goods', 'DAMAGED');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, selling_price) VALUES
  (:P, :T, :O, 'Zinc', 'PESTICIDE', '3808', 'KG', 18, 20), (:Q, :T, :O, 'Boron', 'PESTICIDE', '3808', 'KG', 18, 10), (:F, :T, :O, 'Urea', 'FERTILIZER', '3102', 'KG', 5, 6);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_supplier, is_customer, fert_authorization, credit_cash_only) VALUES
  (:SUP, :T, :O, 'Zinc Works', 'SUPPLIER', true, false, NULL, false), (:C, :T, :O, 'Dealer One', 'CUSTOMER', false, true, 'RETAILER', false), (:C2, :T, :O, 'Dealer Two', 'CUSTOMER', false, true, NULL, false),
  (:CF, :T, :O, 'Farmer Das', 'CUSTOMER', false, true, 'FARMER', false), (:CC, :T, :O, 'Cash Only', 'CUSTOMER', false, true, NULL, true);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
INSERT INTO memo_purchases(id, tenant_id, organisation_id, memo_no, memo_date, supplier_id, received_at_location, supplier_ref, created_by) VALUES (:M, :T, :O, 'MEMO-SCH', CURRENT_DATE - 10, :SUP, :L, 'RAKE-1', :U);
-- a cost that does not divide evenly: 100 for 30 kg = 3.3333 each
INSERT INTO memo_purchase_lines(tenant_id, memo_id, line_no, product_id, qty, free_qty, unit_of_measure, rate) VALUES
  (:T, :M, 1, :P, 100, 0, 'KG', 10), (:T, :M, 2, :Q, 25, 5, 'KG', 4), (:T, :M, 3, :F, 200, 0, 'KG', 5);
SELECT post_memo_purchase(:M);
SELECT t88_books('goods in');

-- ── a stock manager enters and sends out ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t88_ch('101', :C, :P, 30);
SELECT t88_books('first challan');
SELECT t88_eq('goods left the godown', t88_at(:P, :L), 70);
SELECT t88_eq('their cost waits in 1025', t88_bal('1025'), 300);
SELECT t88_eq('no sale yet', t88_bal('3003') + t88_bal('1010') + t88_bal('4003'), 0);
SELECT t88_eq('on the delivery date', (SELECT count(*) FROM stock_ledger WHERE source_document_id = t88_id('101') AND movement_date = CURRENT_DATE - 4), 1);
SELECT t88_is('pending, four days old, past three', (SELECT state || age_days || overdue FROM vw_sale_challans WHERE id = t88_id('101')), 'PENDING4true');
SELECT t88_is('number', (SELECT challan_no FROM sale_challans WHERE manual_no = '101'), 'SCH/' || fy_label(CURRENT_DATE - 4) || '/00001');
SELECT t88_eq('value with GST', (SELECT pending_value FROM vw_sale_challans WHERE id = t88_id('101')), 708);
SELECT t88_fails('the same paper challan again', format('SELECT t88_ch(''101 '', %L, %L, 1)', :C, :P), 'already entered');
SELECT t88_ch('101', :C, :P, 1, CURRENT_DATE - 2, true, '{"book_no":"b2"}');
SELECT t88_fails('more than there is', format('SELECT t88_ch(''102'', %L, %L, 70)', :C, :P), 'Not enough stock');
SELECT t88_eq('and nothing of it was kept', (SELECT count(*) FROM sale_challans WHERE manual_no = '102'), 0);
SELECT t88_fails('no paper number', format('SELECT t88_ch('' '', %L, %L, 1)', :C, :P), 'number written on the paper');
SELECT t88_fails('tomorrow', format('SELECT t88_ch(''103'', %L, %L, 1, CURRENT_DATE + 2)', :C, :P), 'future');
SELECT t88_fails('a C&F depot', format('SELECT t88_ch(''103'', %L, %L, 1, CURRENT_DATE, true, jsonb_build_object(''from_location'', %L))', :C, :P, :LC), 'C&F depot');
SELECT t88_fails('a batch is needed', format('SELECT save_sale_challan(jsonb_build_object(''manual_no'', ''103'', ''challan_date'', CURRENT_DATE, ''party_id'', %L, ''from_location'', %L), jsonb_build_array(jsonb_build_object(''product_id'', %L, ''qty'', 1)), true)', :C, :L, :P), 'batch');
SELECT t88_fails('tables are read-only', format('UPDATE sale_challans SET manual_no = ''9'' WHERE id = %L', t88_id('101')), 'permission denied');
SELECT t88_fails('no edit right yet', format('SELECT cancel_entry(''sale_challans'', %L, ''not sent'')', t88_id('101')), 'right');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t88_fails('a viewer', format('SELECT t88_ch(''104'', %L, %L, 1)', :C, :P), 'permission');
SELECT t88_fails('a viewer cannot take goods back', format('SELECT return_challan_goods(%L, CURRENT_DATE, %L, ''came back'', ''[]'')', t88_id('101'), :L), 'permission');

-- ── licence, farmer, cash only ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t88_fails('no licence', format('SELECT t88_ch(''201'', %L, %L, 10)', :C, :F), 'Challan blocked');
SELECT t88_fails('a farmer buys fertilizer through the PoS', format('SELECT t88_ch(''201'', %L, %L, 10)', :CF, :F), 'PoS');
SELECT t88_ch('201', :C, :F, 10, CURRENT_DATE - 1, false);
SELECT t88_eq('a draft moves nothing', t88_at(:F, :L), 200);
SELECT t88_fails('only an admin approves', format('SELECT approve_sale_challan(%L, ''licence is being renewed'', ''DDA/12'')', t88_id('201')), 'Only a Super Admin');
SELECT t88_fails('cash only', format('SELECT t88_ch(''202'', %L, %L, 5)', :CC, :P), 'cash-only customer');
SELECT t88_ch('202', :CC, :P, 5, CURRENT_DATE - 1, false);
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t88_fails('blocked: the written approval is needed', format('SELECT approve_sale_challan(%L, ''licence is being renewed'')', t88_id('201')), 'reference of the written approval');
SELECT approve_sale_challan(t88_id('201'), 'licence is being renewed', 'DDA/12');
SELECT amend_entry('sale_challans', t88_id('201'), '{}', (SELECT jsonb_agg(to_jsonb(l) || '{"qty":50}') FROM sale_challan_lines l WHERE challan_id = t88_id('201')));
SELECT t88_fails('approved for ten, not for fifty', format('SELECT post_sale_challan(%L)', t88_id('201')), 'Challan blocked');
SELECT approve_sale_challan(t88_id('201'), 'licence is being renewed', 'DDA/13');
SELECT post_sale_challan(t88_id('201'));
SELECT set_config('request.jwt.claim.sub', :US, false);
RESET ROLE; INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete) VALUES (:T, :US, 'sale_challans', true, false, false); SET ROLE authenticated;
SELECT t88_fails('approved goods: only an admin changes them', format('SELECT amend_entry(''sale_challans'', %L, ''{}'', (SELECT jsonb_agg(to_jsonb(l) || ''{"qty":49}'') FROM sale_challan_lines l WHERE challan_id = %L), ''one fewer'')', t88_id('201'), t88_id('201')), 'Only a Super Admin');
RESET ROLE; DELETE FROM entry_rights WHERE tenant_id = :T; SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT amend_entry('sale_challans', t88_id('201'), '{}', (SELECT jsonb_agg(to_jsonb(l) || '{"qty":48}') FROM sale_challan_lines l WHERE challan_id = t88_id('201')), 'two fewer were loaded');
SELECT approve_sale_challan(t88_id('202'), 'pays when the lorry is unloaded');
SELECT post_sale_challan(t88_id('202'));
SELECT t88_books('approved ones went out');
SELECT t88_fails('nothing to approve twice', format('SELECT approve_sale_challan(%L, ''licence is being renewed'')', t88_id('201')), 'already');
SELECT t88_eq('statutory ledger: sold to a retailer', (SELECT SUM(sale_retail) FROM rpt_fert_ledger(CURRENT_DATE - 30, CURRENT_DATE)), 48);

-- ── one invoice from several challans, in parts ──
SELECT t88_ch('105', :C, :Q, 7);
SELECT t88_ch('106', :C2, :P, 3);
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, taxable_amount, net_receivable, status, created_by) VALUES
  (:I1, :T, :O, 'SCH-I1', CURRENT_DATE - 1, 'CREDIT', :C, :L, 0, 0, 'DRAFT', :U), (:I2, :T, :O, 'SCH-I2', CURRENT_DATE, 'CREDIT', :C, :L, 0, 0, 'DRAFT', :U), (:I3, :T, :O, 'SCH-I3', CURRENT_DATE, 'CREDIT', :C, :L, 0, 0, 'DRAFT', :U);
SELECT t88_il(:I1, t88_line('105'), :Q, 3);
SELECT t88_il(:I1, t88_line('101'), :P, 30);      -- 101 is the later one (book B2, 1 kg): too much
SELECT t88_fails('more than was delivered', format('SELECT post_sales_invoice(%L)', :I1), 'more than the 1 of the challan');
DELETE FROM sales_invoice_lines WHERE invoice_id = :I1 AND product_id = :P;
CREATE TEMP TABLE first101 AS SELECT l.id, l.challan_id FROM sale_challan_lines l JOIN sale_challans c ON c.id = l.challan_id WHERE c.manual_no = '101' AND c.book_no IS NULL;
RESET ROLE; DELETE FROM sales_invoice_lines WHERE invoice_id = :I1 AND product_id = :P; SET ROLE authenticated;
SELECT t88_il(:I1, (SELECT id FROM first101), :P, 30);
SELECT t88_il(:I1, NULL, :P, 2);                  -- sold straight from the godown, no challan
CREATE TEMP TABLE before AS SELECT t88_at(:P, :L) AS p, t88_at(:Q, :L) AS q, t88_bal('1025') AS w;
SELECT post_sales_invoice(:I1);
SELECT t88_books('invoice on two challans');
SELECT t88_eq('only the direct line moved stock', (SELECT p - t88_at(:P, :L) FROM before), 2);
SELECT t88_eq('and nothing of the other product', (SELECT q - t88_at(:Q, :L) FROM before), 0);
SELECT t88_eq('sale booked', -t88_bal('3003'), 700);
SELECT t88_eq('debtor', t88_bal('1010'), 700);
SELECT t88_eq('cost of goods sold = 32 x 10 + 3 x 3.3333', t88_bal('4003'), 330);
SELECT t88_eq('1025 went down', (SELECT w - t88_bal('1025') FROM before), 310);
SELECT t88_is('challan done', (SELECT state || '/' || invoices FROM vw_sale_challans WHERE id = (SELECT challan_id FROM first101)), 'INVOICED/SCH-I1');
SELECT t88_is('challan in part', t88_state('105') || t88_pend('105'), 'PART_INVOICED4.000');
SELECT t88_fails('an invoiced challan is fixed', format('SELECT cancel_entry(''sale_challans'', %L, ''not sent'')', t88_id('105')), 'SCH-I1');
SELECT t88_eq('GST register has the whole invoice', (SELECT SUM(taxable_amount) FROM vw_gst_sales_register WHERE invoice_number = 'SCH-I1'), 700);

SELECT t88_il(:I2, t88_line('106'), :P, 3);
SELECT t88_fails('another party''s goods', format('SELECT post_sales_invoice(%L)', :I2), 'another party');
UPDATE sales_invoices SET customer_id = :C2, invoice_date = CURRENT_DATE - 6 WHERE id = :I2;
SELECT t88_fails('invoiced before it was delivered', format('SELECT post_sales_invoice(%L)', :I2), 'after the invoice');
UPDATE sales_invoices SET invoice_date = CURRENT_DATE, from_location = :L2 WHERE id = :I2;
SELECT t88_fails('from another place', format('SELECT post_sales_invoice(%L)', :I2), 'another location');
UPDATE sales_invoices SET from_location = :L WHERE id = :I2;
SELECT post_sales_invoice(:I2);
SELECT t88_books('second party');

-- ── goods come back ──
SELECT t88_fails('more than is out', format('SELECT return_challan_goods(%L, CURRENT_DATE, %L, ''not needed'', jsonb_build_array(jsonb_build_object(''line_id'', %L, ''qty'', 5)))', t88_id('105'), :L, t88_line('105')), 'only 4');
SELECT t88_fails('before the delivery', format('SELECT return_challan_goods(%L, CURRENT_DATE - 9, %L, ''not needed'', jsonb_build_array(jsonb_build_object(''line_id'', %L, ''qty'', 1)))', t88_id('105'), :L, t88_line('105')), 'return date');
SELECT return_challan_goods(t88_id('105'), CURRENT_DATE, :LD, 'two bags torn', jsonb_build_array(jsonb_build_object('line_id', t88_line('105'), 'qty', 2)));
SELECT t88_books('returned'); SELECT t88_eq('put with the damaged goods', t88_at(:Q, :LD), 2); SELECT t88_eq('still to invoice', t88_pend('105'), 2);
SELECT t88_il(:I3, t88_line('105'), :Q, 2);
SELECT post_sales_invoice(:I3);
SELECT t88_books('the rest invoiced: 1025 has nothing left of it'); SELECT t88_is('done', t88_state('105'), 'INVOICED');
SELECT t88_fails('a return cannot make room twice', format('SELECT return_challan_goods(%L, CURRENT_DATE, %L, ''not needed'', jsonb_build_array(jsonb_build_object(''line_id'', %L, ''qty'', 1)))', t88_id('105'), :L, t88_line('105')), 'only 0');

-- ── correcting and cancelling invoices ──
SELECT amend_entry('sales_invoices', :I1, '{"taxable_amount":600,"gross_amount":600,"net_receivable":600}',
  (SELECT jsonb_agg(CASE WHEN qty = 30 THEN to_jsonb(l) || '{"qty":25,"taxable_amount":500,"line_total":500}' ELSE to_jsonb(l) END ORDER BY line_no) FROM sales_invoice_lines l WHERE invoice_id = :I1), 'five are billed later');
SELECT t88_books('invoice corrected'); SELECT t88_eq('five wait again', (SELECT pending_qty FROM vw_sale_challans WHERE id = (SELECT challan_id FROM first101)), 5);
SELECT t88_eq('still linked to the challan', (SELECT count(*) FROM sales_invoice_lines WHERE invoice_id = :I1 AND challan_line_id IS NOT NULL), 2);
SELECT cancel_entry('sales_invoices', :I1, 'wrong rates');
SELECT t88_books('invoice cancelled'); SELECT t88_is('the goods wait for an invoice again', (SELECT state FROM vw_sale_challans WHERE id = (SELECT challan_id FROM first101)), 'PENDING');
SELECT t88_eq('only the direct line came back', t88_at(:P, :L), (SELECT p FROM before) - 0);

-- ── cancelling a return ──
SELECT return_challan_goods((SELECT challan_id FROM first101), CURRENT_DATE, :L, 'not wanted', jsonb_build_array(jsonb_build_object('line_id', (SELECT id FROM first101), 'qty', 30)));
SELECT t88_is('all came back', (SELECT state FROM vw_sale_challans WHERE id = (SELECT challan_id FROM first101)), 'RETURNED');
SELECT t88_fails('no cancelling under a return', format('SELECT cancel_entry(''sale_challans'', %L, ''not sent'')', (SELECT challan_id FROM first101)), 'came back');
SELECT cancel_challan_return((SELECT id FROM sale_challan_returns WHERE challan_line_id = (SELECT id FROM first101)), 'another dealer''s goods');
SELECT t88_books('return cancelled'); SELECT t88_eq('out again', (SELECT pending_qty FROM vw_sale_challans WHERE id = (SELECT challan_id FROM first101)), 30);

-- ── correcting and cancelling a challan ──
SELECT amend_entry('sale_challans', (SELECT challan_id FROM first101), '{"vehicle_number":"wb 12-3456"}', (SELECT jsonb_agg(to_jsonb(l)) FROM sale_challan_lines l WHERE challan_id = (SELECT challan_id FROM first101)), 'lorry number');
SELECT t88_is('lorry', (SELECT vehicle_number FROM sale_challans WHERE id = (SELECT challan_id FROM first101)), 'WB123456');
SELECT amend_entry('sale_challans', (SELECT challan_id FROM first101), '{}', (SELECT jsonb_agg(to_jsonb(l) || '{"qty":28}') FROM sale_challan_lines l WHERE challan_id = (SELECT challan_id FROM first101)), 'two fewer were loaded');
SELECT t88_books('challan corrected'); SELECT t88_eq('two are back in the godown', t88_at(:P, :L), (SELECT p + 2 FROM before));
SELECT t88_eq('one voucher', (SELECT count(*) FROM journal_vouchers WHERE reference_id = (SELECT challan_id FROM first101) AND status = 'POSTED'), 1);
SELECT t88_fails('more than there is', format('SELECT amend_entry(''sale_challans'', %L, ''{}'', (SELECT jsonb_agg(to_jsonb(l) || ''{"qty":900}'') FROM sale_challan_lines l WHERE challan_id = %L), ''typing'')', (SELECT challan_id FROM first101), (SELECT challan_id FROM first101)), 'Not enough stock');
SELECT cancel_entry('sale_challans', (SELECT challan_id FROM first101), 'lorry never left');
SELECT t88_books('challan cancelled'); SELECT t88_eq('all back', t88_at(:P, :L), (SELECT p + 30 FROM before));
SELECT t88_is('kept in the list', (SELECT state || cancel_reason FROM vw_sale_challans WHERE id = (SELECT challan_id FROM first101)), 'CANCELLEDlorry never left');
SELECT t88_eq('one audit entry for the cancellation', (SELECT count(*) FROM audit_logs WHERE record_id = (SELECT challan_id FROM first101) AND kind = 'CANCELLED'), 1);

-- ── against a sales order ──
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, from_location, status, created_by) VALUES (:SO, :T, :O, 'SCH-SO', CURRENT_DATE - 3, :C, :L, 'DRAFT', :U);
INSERT INTO sales_order_lines(tenant_id, so_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price) VALUES (:T, :SO, 1, :P, 40, 'KG', 20);
SELECT confirm_sales_order(:SO);
CREATE TEMP TABLE sol AS SELECT id FROM sales_order_lines WHERE so_id = :SO;
SELECT t88_eq('reserved', (SELECT reserved_qty FROM sales_order_lines WHERE so_id = :SO), 40);
SELECT t88_fails('stock kept for the order', format('SELECT t88_ch(''301'', %L, %L, %s)', :C2, :P, t88_at(:P, :L) - 39), 'reserved for sales orders');
SELECT t88_fails('more than was ordered', format('SELECT t88_ch(''301'', %L, %L, 41, CURRENT_DATE, true, jsonb_build_object(''so_id'', %L), (SELECT id FROM sol))', :C, :P, :SO), 'still pending on the order');
SELECT t88_ch('301', :C, :P, 25, CURRENT_DATE, true, jsonb_build_object('so_id', :SO), (SELECT id FROM sol));
SELECT t88_is('order followed', (SELECT s.status || '/' || trim_scale(l.pending_qty) || '/' || trim_scale(l.reserved_qty) FROM sales_orders s JOIN sales_order_lines l ON l.so_id = s.id WHERE s.id = :SO), 'PARTIALLY_INVOICED/15/15');
SELECT t88_fails('the order cannot be cancelled', format('SELECT cancel_entry(''sales_orders'', %L, ''not wanted'')', :SO), 'delivered on challan');
SELECT amend_entry('sale_challans', t88_id('301'), '{}', (SELECT jsonb_agg(to_jsonb(l) || '{"qty":40}') FROM sale_challan_lines l WHERE challan_id = t88_id('301')), 'the whole order went');
SELECT t88_is('order complete', (SELECT status::text FROM sales_orders WHERE id = :SO), 'FULLY_INVOICED');
SELECT cancel_entry('sale_challans', t88_id('301'), 'wrong dealer');
SELECT t88_is('order open again', (SELECT s.status || '/' || trim_scale(l.pending_qty) FROM sales_orders s JOIN sales_order_lines l ON l.so_id = s.id WHERE s.id = :SO), 'CONFIRMED/40');
SELECT t88_books('order');

-- ── numbers missing in the book, the setting, the checklist ──
SELECT t88_is('102 to 104 were never entered', (SELECT string_agg(missing_from || '-' || missing_to || '(' || missing || ')', ' ') FROM rpt_challan_book_gaps() WHERE missing_from < 200 AND book_no IS NULL), '102-104(3) 107-200(94)');
SELECT set_challan_invoice_days(0);
SELECT t88_is('one day is too long now', (SELECT overdue::text FROM vw_sale_challans WHERE id = t88_id('201')), 'true');
SELECT set_challan_invoice_days(15);
SELECT t88_eq('nothing late with fifteen', (SELECT count(*) FROM vw_sale_challans WHERE overdue), 0);
SELECT t88_eq('checklist: all still to be invoiced', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'CHALLANS_TO_INVOICE'), (SELECT count(*) FROM vw_sale_challans WHERE pending_qty > 0));
SELECT t88_ch('401', :C, :P, 1, CURRENT_DATE, false);
SELECT t88_eq('checklist: draft', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'DRAFT_CHALLANS'), 1);
SELECT delete_entry('sale_challans', t88_id('401'));
SELECT t88_eq('draft deleted', (SELECT count(*) FROM sale_challans WHERE manual_no = '401'), 0);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t88_fails('the setting is the admin''s', 'SELECT set_challan_invoice_days(100)', 'Only a Super Admin');

-- ── a locked month ──
RESET ROLE;
INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete) VALUES (:T, :US, 'sale_challans', true, true, true);
INSERT INTO period_locks(tenant_id, organisation_id, lock_type, period_from, period_to, is_locked, locked_by) VALUES (:T, :O, 'FINANCIAL', CURRENT_DATE - 3, CURRENT_DATE - 1, true, :U);
SET ROLE authenticated;
SELECT t88_fails('no delivery in a locked period', format('SELECT t88_ch(''501'', %L, %L, 1, CURRENT_DATE - 2)', :C, :P), 'lock');
SELECT t88_fails('no cancelling either', format('SELECT cancel_entry(''sale_challans'', %L, ''not sent'')', t88_id('202')), 'lock');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t88_books('end');
RESET ROLE;
SELECT t88_eq('helpers are not open to users', (SELECT count(*) FROM pg_proc WHERE proname IN ('_post_sale_challan', '_bill_challan_lines', '_sale_challan_reverse', '_challan_share') AND has_function_privilege('authenticated', oid, 'EXECUTE')), 0);
