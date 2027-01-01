-- ============================================================
-- Migration 089: staff grades. CO-2 / DO-2 make drafts only, by whatever route; CO-1, DO-1 and the Manager post them.
-- UUID prefix e89.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000e890001'''
\set O   '''00000000-0000-0000-0000-00000e890002'''
\set UA  '''00000000-0000-0000-0000-00000e890011'''
\set UB  '''00000000-0000-0000-0000-00000e890012'''
\set UM  '''00000000-0000-0000-0000-00000e890013'''
\set C1  '''00000000-0000-0000-0000-00000e890014'''
\set C2  '''00000000-0000-0000-0000-00000e890015'''
\set D1  '''00000000-0000-0000-0000-00000e890016'''
\set D2  '''00000000-0000-0000-0000-00000e890017'''
\set L   '''00000000-0000-0000-0000-00000e890021'''
\set L2  '''00000000-0000-0000-0000-00000e890022'''
\set P   '''00000000-0000-0000-0000-00000e890031'''
\set SUP '''00000000-0000-0000-0000-00000e890041'''
\set C   '''00000000-0000-0000-0000-00000e890042'''
\set M   '''00000000-0000-0000-0000-00000e890051'''
\set M2  '''00000000-0000-0000-0000-00000e890052'''
\set SI  '''00000000-0000-0000-0000-00000e890061'''
\set SI2 '''00000000-0000-0000-0000-00000e890062'''
\set PI  '''00000000-0000-0000-0000-00000e890063'''
\set SO  '''00000000-0000-0000-0000-00000e890064'''
\set R   '''00000000-0000-0000-0000-00000e890065'''
\set J   '''00000000-0000-0000-0000-00000e890066'''
\set ST  '''00000000-0000-0000-0000-00000e890067'''

CREATE FUNCTION public.t89_eq(label text, got numeric, want numeric) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t89_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t89_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM; END;
  RAISE EXCEPTION 'FAIL [%]: expected "%", but it succeeded', label, expect; END $$;
CREATE FUNCTION public.t89_as(u uuid) RETURNS void LANGUAGE sql AS $$ SELECT set_config('request.jwt.claim.sub', u::text, false) $$;
CREATE FUNCTION public.t89_status(t text, i uuid) RETURNS text LANGUAGE plpgsql AS $$ DECLARE s text; BEGIN EXECUTE format('SELECT status::text FROM %I WHERE id = $1', t) INTO s USING i; RETURN s; END $$;
CREATE FUNCTION public.t89_acc(c text) RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT id FROM chart_of_accounts WHERE account_code = c AND tenant_id = public.get_tenant_id() $$;
DO $$ DECLARE f text; BEGIN FOR f IN SELECT oid::regprocedure::text FROM pg_proc WHERE proname LIKE 't89\_%' LOOP EXECUTE 'GRANT EXECUTE ON FUNCTION ' || f || ' TO authenticated'; END LOOP; END $$;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'staff-1', 'Staff');
SELECT onboard_tenant(:T, 'Staff');
SELECT t89_eq('a new company has the staff roles', (SELECT count(*) FROM roles WHERE tenant_id = :T AND name IN ('MANAGER', 'CO_1', 'DO_1', 'CO_2', 'DO_2')), 5);
SELECT t89_is('two of them are drafts only', (SELECT string_agg(name, ',' ORDER BY name) FROM roles WHERE tenant_id = :T AND drafts_only), 'CO_2,DO_2');
SELECT t89_is('may see a full Aadhaar', (SELECT string_agg(r.name, ',' ORDER BY r.name) FROM roles r JOIN role_permissions rp ON rp.role_id = r.id JOIN permissions p ON p.id = rp.permission_id
  WHERE r.tenant_id = :T AND p.module = 'farmer_kyc_sensitive'), 'CO_1,DO_1,MANAGER,SUPER_ADMIN');
SELECT t89_is('may post a manual journal', (SELECT string_agg(r.name, ',' ORDER BY r.name) FROM roles r JOIN role_permissions rp ON rp.role_id = r.id JOIN permissions p ON p.id = rp.permission_id
  WHERE r.tenant_id = :T AND p.module = 'accounting' AND p.action = 'approve'), 'ACCOUNTANT,BRANCH_ADMIN,MANAGER,SUPER_ADMIN');
SELECT t89_eq('the 2s hold no post, approve or cancel right', (SELECT count(*) FROM roles r JOIN role_permissions rp ON rp.role_id = r.id JOIN permissions p ON p.id = rp.permission_id
  WHERE r.tenant_id = :T AND r.drafts_only AND p.action NOT IN ('read', 'create')), 0);
SELECT t89_eq('no role acts as an admin', (SELECT count(*) FROM roles WHERE acts_as && ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']), 0);

INSERT INTO auth.users(id, email) VALUES (:UA, 'a@st.test'), (:UB, 'b@st.test'), (:UM, 'm@st.test'), (:C1, 'c1@st.test'), (:C2, 'c2@st.test'), (:D1, 'd1@st.test'), (:D2, 'd2@st.test');
INSERT INTO user_profiles(id, tenant_id, full_name) SELECT id, :T, split_part(email, '@', 1) FROM auth.users WHERE email LIKE '%@st.test';
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Staff Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, u.id, r.id, :O
  FROM (VALUES (:UA::uuid, 'SUPER_ADMIN'), (:UB::uuid, 'BRANCH_ADMIN'), (:UM::uuid, 'MANAGER'), (:C1::uuid, 'CO_1'), (:C2::uuid, 'CO_2'), (:D1::uuid, 'DO_1'), (:D2::uuid, 'DO_2')) u(id, n)
  JOIN roles r ON r.tenant_id = :T AND r.name = u.n;
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1003','Cheques in Hand','ASSET',NULL),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2005','GRIP','LIABILITY',NULL),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),('2012','IGST Payable','LIABILITY','TAX'),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),('4030','Rent','EXPENSE',NULL),('4050','Loss','EXPENSE',NULL),
 ('4040','ITC C','ASSET','TAX'),('4041','ITC S','ASSET','TAX'),('4042','ITC I','ASSET','TAX')) v(c,n,t,ctl)
 WHERE NOT EXISTS (SELECT 1 FROM chart_of_accounts a WHERE a.tenant_id = :T AND a.account_code = v.c);
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Godown', 'OWN'), (:L2, :T, :O, 'Shop', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, selling_price) VALUES (:P, :T, :O, 'Zinc', 'PESTICIDE', '3808', 'KG', 18, 20);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_supplier, is_customer) VALUES (:SUP, :T, :O, 'Zinc Works', 'SUPPLIER', true, false), (:C, :T, :O, 'Dealer', 'CUSTOMER', false, true);

SET ROLE authenticated;

-- ── DO-2 drafts a goods receipt, DO-1 posts it ──
SELECT t89_as(:D2);
INSERT INTO memo_purchases(id, tenant_id, organisation_id, memo_no, memo_date, supplier_id, received_at_location, supplier_ref, created_by) VALUES (:M, :T, :O, 'MEMO-ST', CURRENT_DATE - 5, :SUP, :L, 'R1', :D2);
INSERT INTO memo_purchase_lines(tenant_id, memo_id, line_no, product_id, qty, unit_of_measure, rate) VALUES (:T, :M, 1, :P, 100, 'KG', 10);
SELECT t89_fails('DO-2 posts a memo', format('SELECT post_memo_purchase(%L)', :M), 'memo');
SELECT t89_as(:C2);
SELECT t89_fails('CO-2 makes no purchase entries', format('INSERT INTO memo_purchases(tenant_id, organisation_id, memo_no, memo_date, supplier_id, received_at_location, supplier_ref) VALUES (%L, %L, ''X'', CURRENT_DATE, %L, %L, ''R'')', :T, :O, :SUP, :L), 'does not make');
SELECT t89_as(:D1);
SELECT post_memo_purchase(:M);
SELECT t89_is('DO-1 posted it', t89_status('memo_purchases', :M), 'POSTED');

-- a supplier invoice
SELECT t89_as(:D2);
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status, created_by)
VALUES (:PI, :T, :O, 'PI-ST-1', CURRENT_DATE, :SUP, :L, 1000, 1000, 90, 90, 1180, 'DRAFT', :D2);
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI, :T, 1, :P, '3808', 100, 'KG', 10, 1000, 18, 90, 90, 1180, 'ST-B1');
SELECT t89_fails('DO-2 posts a purchase', format('SELECT post_purchase_invoice(%L)', :PI), 'drafts only');
SELECT t89_as(:C1);
SELECT t89_fails('CO-1 does not post purchases', format('SELECT post_purchase_invoice(%L)', :PI), 'permission');
SELECT t89_as(:D1);
SELECT post_purchase_invoice(:PI);

-- ── CO-2 drafts a sale ──
SELECT t89_as(:C2);
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_receivable, status, created_by)
VALUES (:SI, :T, :O, generate_invoice_number(:T, :O, 'INV', CURRENT_DATE), CURRENT_DATE, 'CREDIT', :C, :L, 200, 200, 18, 18, 236, 'DRAFT', :C2);
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:SI, :T, 1, :P, '3808', (SELECT id FROM batch_register WHERE batch_number = 'ST-B1' AND tenant_id = :T), 10, 'KG', 20, 200, 18, 18, 18, 236);
SELECT t89_fails('CO-2 posts a sale', format('SELECT post_sales_invoice(%L)', :SI), 'drafts only');
SELECT t89_fails('or marks it posted', format('UPDATE sales_invoices SET status = ''POSTED'' WHERE id = %L', :SI), 'drafts only');
SELECT t89_fails('or inserts a posted one', format('INSERT INTO sales_invoices(tenant_id, organisation_id, invoice_number, invoice_date, sale_type, status) VALUES (%L, %L, ''X9'', CURRENT_DATE, ''CASH'', ''POSTED'')', :T, :O), 'drafts only');

-- an order: confirming needs only "create", and is still refused
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, customer_name, from_location, total_taxable_amount, total_gst_amount, total_amount, status, created_by)
VALUES (:SO, :T, :O, generate_so_number(:T, :O), CURRENT_DATE, :C, 'Dealer', :L, 100, 18, 118, 'DRAFT', :C2);
INSERT INTO sales_order_lines(so_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, gst_amount, line_total) VALUES (:SO, :T, 1, :P, 5, 'KG', 20, 100, 18, 18, 118);
SELECT t89_fails('CO-2 confirms an order', format('SELECT confirm_sales_order(%L)', :SO), 'drafts only');

-- a challan: save works, send out does not
SELECT save_sale_challan(jsonb_build_object('manual_no', '901', 'challan_date', CURRENT_DATE, 'party_id', :C, 'from_location', :L),
  jsonb_build_array(jsonb_build_object('product_id', :P, 'batch_id', (SELECT id FROM batch_register WHERE batch_number = 'ST-B1' AND tenant_id = :T), 'qty', 5, 'unit_rate', 20)), false);
SELECT t89_fails('CO-2 sends goods out', (SELECT format('SELECT post_sale_challan(%L)', id) FROM sale_challans WHERE manual_no = '901'), 'permission to send');

-- money
INSERT INTO payment_receipts(id, tenant_id, organisation_id, receipt_date, receipt_type, receipt_purpose, party_id, payment_mode, amount, status, created_by)
VALUES (:R, :T, :O, CURRENT_DATE, 'RECEIPT', 'ADVANCE', :C, 'CASH', 100, 'DRAFT', :C2);
SELECT t89_fails('CO-2 posts a receipt', format('SELECT rpc_post_payment_receipt(%L, %L, %L, t89_acc(''1001''), t89_acc(''1010''))', :T, :R, :C2), 'drafts only');
INSERT INTO journal_vouchers(id, tenant_id, organisation_id, voucher_no, voucher_date, voucher_type, narration, status, total_debit, total_credit, created_by)
VALUES (:J, :T, :O, 'JV-ST-1', CURRENT_DATE, 'JOURNAL', 'Rent', 'DRAFT', 50, 50, :C2);
INSERT INTO journal_voucher_lines(tenant_id, voucher_id, line_no, account_id, debit_amount, credit_amount) VALUES (:T, :J, 1, t89_acc('4030'), 50, 0), (:T, :J, 2, t89_acc('1001'), 0, 50);

-- a transfer
INSERT INTO stock_transfers(id, tenant_id, organisation_id, transfer_no, transfer_date, source_location_id, destination_location_id, status, created_by) VALUES (:ST, :T, :O, 'ST-ST-1', CURRENT_DATE, :L, :L2, 'DRAFT', :C2);
INSERT INTO stock_transfer_items(tenant_id, transfer_id, product_id, source_batch_id, unit_of_measure, requested_qty) VALUES (:T, :ST, :P, (SELECT id FROM batch_register WHERE batch_number = 'ST-B1' AND tenant_id = :T), 'KG', 3);
SELECT t89_fails('CO-2 sends a transfer', format('SELECT rpc_dispatch_stock_transfer(%L, %L, %L)', :T, :ST, :C2), 'drafts only');
SELECT t89_fails('CO-2 approves a transfer', format('SELECT approve_stock_transfer(%L)', :ST), 'drafts only');

-- customers yes (waiting for approval), prices, places and licences no
INSERT INTO parties(tenant_id, organisation_id, name, party_type, is_customer, created_by) VALUES (:T, :O, 'New Dealer', 'CUSTOMER', true, :C2);
SELECT t89_is('a new customer waits for approval', (SELECT approval_status FROM parties WHERE name = 'New Dealer' AND tenant_id = :T), 'PENDING');
INSERT INTO farmers(tenant_id, organisation_id, farmer_code, first_name, last_name, village, created_by) VALUES (:T, :O, 'F-ST-1', 'Ram', 'Das', 'Bara', :C2);
SELECT t89_fails('a product', format('INSERT INTO products(tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate) VALUES (%L, %L, ''Z2'', ''PESTICIDE'', ''3808'', ''KG'', 18)', :T, :O), 'drafts only');
SELECT t89_fails('a price', format('UPDATE products SET selling_price = 1 WHERE id = %L', :P), 'drafts only');
SELECT t89_fails('a godown', format('INSERT INTO locations(tenant_id, organisation_id, name, location_type) VALUES (%L, %L, ''G9'', ''OWN'')', :T, :O), 'drafts only');
SELECT t89_fails('an account', format('INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group) VALUES (%L, %L, ''9999'', ''X'', ''EXPENSE'', ''g'')', :T, :O), 'drafts only');

-- every other table of the company is closed to them
SELECT t89_is('tables a drafts-only user may write', (WITH x AS (
    SELECT c.table_name::text AS t FROM information_schema.columns c JOIN information_schema.tables b USING (table_schema, table_name)
     WHERE table_schema = 'public' AND column_name = 'tenant_id' AND b.table_type = 'BASE TABLE' AND table_name NOT IN ('audit_logs', 'user_profiles')), y AS (
    SELECT t, public._require_draft_write(t, 'UPDATE', '{"status":"DRAFT"}', '{"status":"DRAFT"}') FROM x WHERE t IN ('parties', 'farmers', 'farmer_consents', 'farmer_documents', 'party_documents',
      'transporters', 'document_series', 'party_change_log', 'kyc_access_log', 'sales_order_tasks', 'work_task_logs', 'sales_invoices', 'sales_orders', 'sales_quotations', 'farmer_sales', 'credit_notes',
      'sale_challans', 'payment_receipts', 'journal_vouchers', 'stock_transfers', 'delivery_challans'))
  SELECT count(*)::text FROM y), '21');
DO $$ DECLARE t text; n int := 0; BEGIN
  FOR t IN SELECT c.table_name FROM information_schema.columns c JOIN information_schema.tables b USING (table_schema, table_name)
     WHERE table_schema = 'public' AND column_name = 'tenant_id' AND b.table_type = 'BASE TABLE' AND table_name NOT IN ('audit_logs', 'user_profiles', 'parties', 'farmers', 'farmer_consents', 'farmer_documents', 'party_documents',
      'transporters', 'document_series', 'party_change_log', 'kyc_access_log', 'sales_order_tasks', 'work_task_logs', 'sales_invoices', 'sales_orders', 'sales_quotations', 'farmer_sales', 'credit_notes',
      'sale_challans', 'payment_receipts', 'journal_vouchers', 'stock_transfers', 'delivery_challans') LOOP
    BEGIN PERFORM public._require_draft_write(t, 'UPDATE', '{"status":"DRAFT"}', '{"status":"DRAFT"}');
    EXCEPTION WHEN insufficient_privilege THEN n := n + 1; CONTINUE; END;
    RAISE EXCEPTION 'FAIL: a drafts-only user may write %', t;
  END LOOP;
  RAISE NOTICE 'ok   % other tables refused', n;
END $$;

-- own drafts: the edit right decides, as for everybody
SELECT t89_fails('no right to delete yet', format('SELECT delete_entry(''payment_receipts'', %L)', :R), 'right');
RESET ROLE; SELECT t89_as(:UA); INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete) SELECT :T, u, t, true, true, true FROM unnest(ARRAY[:C2, :C1]::uuid[]) u, unnest(ARRAY['sales_invoices', 'sales_orders', 'journal_vouchers', 'payment_receipts']) t; SET ROLE authenticated; SELECT t89_as(:C2);
SELECT amend_entry('sales_invoices', :SI, '{"narration":"as told on the phone"}', (SELECT jsonb_agg(to_jsonb(l)) FROM sales_invoice_lines l WHERE invoice_id = :SI));
SELECT t89_is('with the right a draft can be corrected', (SELECT narration FROM sales_invoices WHERE id = :SI), 'as told on the phone');

-- ── the seniors see the drafts and post them ──
SELECT t89_as(:C1);
SELECT t89_eq('drafts of the juniors', (SELECT count(*) FROM rpt_open_drafts() WHERE junior), 6);
SELECT t89_is('who made it', (SELECT maker || ' ' || maker_role || ' ' || party || ' ' || amount FROM rpt_open_drafts() WHERE id = :SI), 'c2 CO_2 ' || (SELECT display_name FROM parties WHERE id = :C) || ' 236.00');
SELECT t89_eq('and the morning list counts them', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'STAFF_DRAFTS'), 6);
SELECT post_sales_invoice(:SI);
SELECT confirm_sales_order(:SO);
SELECT post_sale_challan((SELECT id FROM sale_challans WHERE manual_no = '901'));
SELECT rpc_post_payment_receipt(:T, :R, :C1, t89_acc('1001'), t89_acc('1010'));
SELECT t89_is('posted by the senior', (SELECT t89_status('sales_invoices', :SI) || t89_status('sales_orders', :SO) || t89_status('payment_receipts', :R)), 'POSTEDCONFIRMEDPOSTED');
SELECT t89_is('the maker stays on record', (SELECT up.full_name FROM sales_invoices s JOIN user_profiles up ON up.id = s.created_by WHERE s.id = :SI), 'c2');
SELECT t89_fails('a manual journal is for the Manager', format('SELECT rpc_post_journal_voucher(%L, %L, %L)', :T, :J, :C1), 'approve accounting');
SELECT t89_fails('CO-1 approves no transfers', format('SELECT approve_stock_transfer(%L)', :ST), 'permission');
SELECT t89_as(:D1);
SELECT t89_fails('nor does DO-1 post journals', format('SELECT rpc_post_journal_voucher(%L, %L, %L)', :T, :J, :D1), 'approve accounting');
SELECT t89_as(:UM);
SELECT rpc_post_journal_voucher(:T, :J, :UM);
SELECT approve_stock_transfer(:ST);
SELECT t89_is('the Manager did both', t89_status('journal_vouchers', :J) || t89_status('stock_transfers', :ST), 'POSTEDAPPROVED');
SELECT t89_eq('nothing left to check', (SELECT count(*) FROM rpt_open_drafts() WHERE junior), 0);

-- posted entries are out of reach for a junior, even with every right ticked
SELECT t89_as(:C2);
SELECT t89_fails('cancel a posted sale', format('SELECT cancel_entry(''sales_invoices'', %L, ''by mistake'')', :SI), 'drafts only');
SELECT t89_fails('correct a posted sale', format('SELECT amend_entry(''sales_invoices'', %L, ''{"narration":"x"}'', (SELECT jsonb_agg(to_jsonb(l)) FROM sales_invoice_lines l WHERE invoice_id = %L), ''by mistake'')', :SI, :SI), 'drafts only');
SELECT t89_is('it is untouched', t89_status('sales_invoices', :SI) || (SELECT narration FROM sales_invoices WHERE id = :SI), 'POSTEDas told on the phone');
SELECT t89_fails('a manual line on a posted invoice', format('UPDATE receipt_allocations SET allocated_amount = 1; INSERT INTO receipt_allocations(tenant_id, receipt_id, invoice_type, invoice_id, allocated_amount) VALUES (%L, %L, ''SALES_INVOICE'', %L, 1)', :T, :R, :SI), 'drafts only');
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, from_location, gross_amount, taxable_amount, net_receivable, status, created_by)
VALUES (:SI2, :T, :O, 'SI-ST-2', CURRENT_DATE, 'CREDIT', :C, :L, 0, 0, 0, 'DRAFT', :C2);
SELECT cancel_entry('sales_invoices', :SI2, 'not needed');
SELECT t89_is('their own draft can be cancelled', t89_status('sales_invoices', :SI2), 'CANCELLED');

-- ── admin things stay with the admins ──
SELECT t89_as(:UM);
SELECT t89_fails('the Manager approves no party', format('SELECT approve_parties(ARRAY[(SELECT id FROM parties WHERE name = ''New Dealer'' AND tenant_id = %L)], ''address was checked'')', :T), 'Admin');
SELECT t89_fails('locks no month', format('INSERT INTO period_locks(tenant_id, organisation_id, lock_type, period_from, period_to, is_locked) VALUES (%L, %L, ''FINANCIAL'', ''2020-01-01'', ''2020-01-31'', true)', :T, :O), 'row-level security');
SELECT t89_fails('gives no roles', format('INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT %L, %L, id, %L FROM roles WHERE name = ''SUPER_ADMIN'' AND tenant_id = %L', :T, :UM, :O, :T), '');
SELECT t89_eq('but sees a full Aadhaar (102)', has_permission('farmer_kyc_sensitive', 'read')::int, 1);
SELECT t89_as(:C1);
SELECT t89_eq('CO-1 does', has_permission('farmer_kyc_sensitive', 'read')::int, 1);
SELECT t89_fails('roles are read-only', format('UPDATE roles SET name = ''SUPER_ADMIN'' WHERE tenant_id = %L AND name = ''CO_1''', :T), 'permission denied');
SELECT t89_fails('so is the company', format('DELETE FROM tenants WHERE id = %L', :T), 'permission denied');
SELECT t89_fails('company set-up', format('SELECT onboard_tenant(%L, ''x'')', :T), 'permission denied');
SELECT t89_as(:UB);
SELECT t89_fails('a Branch Admin makes no Super Admin', format('UPDATE user_roles SET role_id = (SELECT id FROM roles WHERE name = ''SUPER_ADMIN'' AND tenant_id = %L) WHERE user_id = %L', :T, :UB), 'Only a Super Admin');
SELECT t89_fails('nor invites one', format('INSERT INTO user_invitations(tenant_id, organisation_id, email, role_name, invited_by) VALUES (%L, %L, ''x@st.test'', ''SUPER_ADMIN'', %L)', :T, :O, :UB), 'Only a Super Admin');
SELECT t89_fails('nor demotes one', format('UPDATE user_roles SET role_id = (SELECT id FROM roles WHERE name = ''VIEWER'' AND tenant_id = %L) WHERE user_id = %L', :T, :UA), 'Only a Super Admin');
SELECT t89_fails('no role of another company', format('UPDATE user_roles SET role_id = %L WHERE user_id = %L', gen_random_uuid(), :C2), 'does not belong');
-- promotion after six months
UPDATE user_roles SET role_id = (SELECT id FROM roles WHERE name = 'CO_1' AND tenant_id = :T) WHERE user_id = :C2;
INSERT INTO user_invitations(tenant_id, organisation_id, email, role_name, invited_by) VALUES (:T, :O, 'new@st.test', 'CO_2', :UB);
SELECT t89_as(:C2);
SELECT t89_eq('promoted: no longer drafts only', is_drafts_only()::int, 0);
SELECT t89_eq('and may post', has_permission('sales', 'post')::int, 1);
RESET ROLE;
\echo 'staff roles: all checks passed'
