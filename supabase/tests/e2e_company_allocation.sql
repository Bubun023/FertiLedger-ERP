-- ============================================================
-- Migration 081: company allocation -> set aside for short orders -> lifting (memo receipt) -> company papers.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000d901'''
\set U   '''00000000-0000-0000-0000-00000000d902'''
\set O   '''00000000-0000-0000-0000-00000000d903'''
\set UK  '''00000000-0000-0000-0000-00000000d905'''
\set US  '''00000000-0000-0000-0000-00000000d906'''
\set UV  '''00000000-0000-0000-0000-00000000d907'''
\set UF  '''00000000-0000-0000-0000-00000000d908'''
\set SUP '''00000000-0000-0000-0000-00000000d911'''
\set CU  '''00000000-0000-0000-0000-00000000d912'''
\set P1  '''00000000-0000-0000-0000-00000000d921'''
\set P2  '''00000000-0000-0000-0000-00000000d922'''
\set G   '''00000000-0000-0000-0000-00000000d941'''
\set R   '''00000000-0000-0000-0000-00000000d942'''
\set DM  '''00000000-0000-0000-0000-00000000d943'''
\set S1  '''00000000-0000-0000-0000-00000000d951'''
\set S2  '''00000000-0000-0000-0000-00000000d952'''
\set S3  '''00000000-0000-0000-0000-00000000d953'''
\set L1  '''00000000-0000-0000-0000-00000000d961'''
\set L2  '''00000000-0000-0000-0000-00000000d962'''
\set L3  '''00000000-0000-0000-0000-00000000d963'''
\set T2  '''00000000-0000-0000-0000-00000000d931'''
\set O2  '''00000000-0000-0000-0000-00000000d932'''
\set U2  '''00000000-0000-0000-0000-00000000d933'''

CREATE OR REPLACE FUNCTION public.t0_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE OR REPLACE FUNCTION public.t0_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: it succeeded', label; END $$;

-- an allocation of a of P1 (urea) and b of P2 (seed), 0 = leave out
CREATE OR REPLACE FUNCTION public.t0_alc(ref text, a numeric, b numeric, p_id uuid DEFAULT NULL) RETURNS uuid LANGUAGE sql AS $$
  SELECT (save_company_allocation(p_id, '00000000-0000-0000-0000-00000000d911', ref, ist_today(), ist_today() + 3, 'RAIL_RACK', 'Bongaon rail rack', NULL,
    (SELECT jsonb_agg(jsonb_build_object('product_id', p, 'qty', q, 'rate', 10)) FROM (VALUES
      ('00000000-0000-0000-0000-00000000d921', a), ('00000000-0000-0000-0000-00000000d922', b)) x(p, q) WHERE q > 0))).id $$;
CREATE OR REPLACE FUNCTION public.t0_al(a uuid, p uuid) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM company_allocation_lines WHERE allocation_id = a AND product_id = p $$;
-- lift q of P1 to a location
CREATE OR REPLACE FUNCTION public.t0_lift(a uuid, q numeric, loc uuid, ref text DEFAULT 'CH-1', mfms text DEFAULT NULL, rate numeric DEFAULT 10) RETURNS jsonb LANGUAGE sql AS $$
  SELECT record_company_lifting(a, ist_today(), loc, ref, 'wb 25 a 1234', NULL, mfms,
    jsonb_build_array(jsonb_build_object('line_id', t0_al(a, '00000000-0000-0000-0000-00000000d921'), 'qty', q, 'rate', rate))) $$;
CREATE OR REPLACE FUNCTION public.t0_res(l uuid) RETURNS text LANGUAGE sql AS $$ SELECT trim_scale(reserved_qty)::text FROM sales_order_lines WHERE id = l $$;
CREATE OR REPLACE FUNCTION public.t0_todo(i text) RETURNS text LANGUAGE sql AS $$ SELECT pending::text FROM rpt_daily_checklist() WHERE item = i $$;

INSERT INTO tenants(id, slug, name) VALUES (:T, 'ca-1', 'Alloc One'), (:T2, 'ca-2', 'Alloc Two');
SELECT onboard_tenant(:T, 'Alloc One');
SELECT onboard_tenant(:T2, 'Alloc Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@ca.test'), (:UK, 'k@ca.test'), (:US, 's@ca.test'), (:UV, 'v@ca.test'), (:UF, 'f@ca.test'), (:U2, 'x@ca.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'CA Owner'), (:UK, :T, 'CA Stock'), (:US, :T, 'CA Sales'), (:UV, :T, 'CA Viewer'), (:UF, :T, 'CA Fms'), (:U2, :T2, 'Other');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Alloc Ltd'), (:O2, :T2, 'Other Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT u.t::uuid, u.id::uuid, r.id, u.o::uuid FROM (VALUES (:U, 'SUPER_ADMIN', :T, :O), (:UK, 'STOCK_MANAGER', :T, :O), (:US, 'SALES_MANAGER', :T, :O),
     (:UV, 'VIEWER', :T, :O), (:UF, 'FMS_COMPLIANCE', :T, :O), (:U2, 'SUPER_ADMIN', :T2, :O2)) u(id, role, t, o)
    JOIN roles r ON r.tenant_id = u.t::uuid AND r.name = u.role;
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:G, :T, :O, 'Main Godown', 'OWN'), (:R, :T, :O, 'Rack Yard', 'OWN'), (:DM, :T, :O, 'Damaged', 'DAMAGED');
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_supplier, is_customer) VALUES
  (:SUP, :T, :O, 'Fert Company', 'SUPPLIER', true, false), (:CU, :T, :O, 'Dealer One', 'CUSTOMER', false, true);
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate) VALUES
  (:P1, :T, :O, 'CA Urea', 'FERTILIZER', '3102', 'BAG', 5), (:P2, :T, :O, 'CA Seed', 'SEED', '1209', 'BAG', 0);
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),('2001','Creditors','LIABILITY'),('2005','Invoice Pending','LIABILITY'),
 ('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('3020','Other Income','INCOME'),
 ('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t) ON CONFLICT DO NOTHING;

SET ROLE authenticated;
-- ── three confirmed orders, no stock at all ──
SELECT set_config('request.jwt.claim.sub', :US, false);
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, from_location, status) VALUES
  (:S1, :T, :O, 'CA-1', ist_today() - 1, :CU, :G, 'DRAFT'), (:S2, :T, :O, 'CA-2', ist_today(), :CU, :G, 'DRAFT'), (:S3, :T, :O, 'CA-3', ist_today(), :CU, :G, 'DRAFT');
INSERT INTO sales_order_lines(id, so_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price) VALUES
  (:L1, :S1, :T, 1, :P1, 100, 'BAG', 12), (:L2, :S2, :T, 1, :P1, 60, 'BAG', 12), (:L3, :S3, :T, 1, :P2, 5, 'BAG', 12);
SELECT confirm_sales_order(:S1); SELECT confirm_sales_order(:S2); SELECT confirm_sales_order(:S3);
SELECT t0_is('fertilizer orders without stock are listed, seed is not', (SELECT string_agg(order_number || ':' || trim_scale(short_qty) || ':' || in_stock, ' ' ORDER BY order_number) FROM rpt_orders_short()), 'CA-1:100:0 CA-2:60:0');
SELECT t0_is('checklist: two orders short', t0_todo('ORDERS_SHORT'), '2');
SELECT t0_fails('sales cannot enter an allocation', 'SELECT t0_alc(''RO-1'', 120, 0)', 'Only an admin, accountant or stock manager');

-- ── enter and approve ──
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT set_config('t.a', t0_alc('RO-1', 100, 20)::text, false);
SELECT t0_is('numbered by financial year, waiting', (SELECT status || (allocation_number = 'ALC/' || fy_label(ist_today()) || '/00001')::text FROM company_allocations WHERE id = current_setting('t.a')::uuid), 'PENDINGtrue');
SELECT t0_fails('the same company reference once', 'SELECT t0_alc('' ro-1 '', 5, 0)', 'already entered as ALC/');
SELECT t0_fails('a product is needed', 'SELECT t0_alc(''RO-9'', 0, 0)', 'at least one product');
SELECT t0_fails('tables are written by the functions only', 'UPDATE company_allocations SET status = ''APPROVED''', 'permission denied');
SELECT t0_fails('lifted quantity too', 'UPDATE company_allocation_lines SET lifted_qty = 0', 'permission denied');
SELECT t0_fails('the raiser cannot approve', format('SELECT decide_company_allocation(%L, true, 1)', current_setting('t.a')), 'Only a Super Admin or Branch Admin');
SELECT t0_fails('nothing is lifted before approval', format('SELECT t0_lift(%L, 10, %L)', current_setting('t.a'), :G), 'only on an approved one');
SELECT t0_fails('nor set aside', format('SELECT set_allocation_order(t0_al(%L, %L), %L, 10)', current_setting('t.a'), :P1, :L1), 'only an approved one');
SELECT t0_is('checklist: one to approve', t0_todo('ALLOCATIONS_TO_APPROVE'), '1');
SELECT t0_alc('RO-1', 120, 20, current_setting('t.a')::uuid);
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t0_fails('an outdated version is not approved', format('SELECT decide_company_allocation(%L, true, 1)', current_setting('t.a')), 'was changed after you opened it');
SELECT t0_fails('a rejection needs a reason', format('SELECT decide_company_allocation(%L, false, 2)', current_setting('t.a')), 'why the allocation is rejected');
SELECT t0_is('approved', (decide_company_allocation(current_setting('t.a')::uuid, true, 2)).status, 'APPROVED');
SELECT t0_fails('an approved one is final', format('SELECT t0_alc(%L, 500, 0, %L)', 'RO-1', current_setting('t.a')), 'can no longer be changed');
SELECT set_config('t.x', t0_alc('RO-2', 0, 7)::text, false);
SELECT t0_is('an admin''s own entry is approved at once', (SELECT status FROM company_allocations WHERE id = current_setting('t.x')::uuid), 'APPROVED');
SELECT t0_is('checklist: two to lift', t0_todo('ALLOCATIONS_TO_LIFT'), '2');

-- ── set aside for the orders ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT set_config('t.l', t0_al(current_setting('t.a')::uuid, :P1)::text, false);
SELECT t0_fails('not more than the order is short of', format('SELECT set_allocation_order(%L, %L, 101)', current_setting('t.l'), :L1), 'short of only 100');
SELECT t0_fails('the right product', format('SELECT set_allocation_order(%L, %L, 1)', current_setting('t.l'), :L3), 'another product');
SELECT set_allocation_order(current_setting('t.l')::uuid, :L1, 100);
SELECT t0_fails('not more than is allotted', format('SELECT set_allocation_order(%L, %L, 21)', current_setting('t.l'), :L2), 'Only 20 BAG');
SELECT set_allocation_order(current_setting('t.l')::uuid, :L2, 20);
SELECT t0_is('what is still short', (SELECT string_agg(order_number || ':' || trim_scale(short_qty), ' ') FROM rpt_orders_short()), 'CA-2:40');
SELECT t0_is('it is not stock', (SELECT count(*)::text FROM stock_balance WHERE product_id = :P1), '0');
SELECT t0_fails('sales cannot book a lifting', format('SELECT t0_lift(%L, 10, %L)', current_setting('t.a'), :G), 'Only an admin, accountant or stock manager');

-- ── first lorry: 70 to the godown ──
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t0_fails('not more than is left', format('SELECT t0_lift(%L, 121, %L)', current_setting('t.a'), :G), 'only 120 BAG left');
SELECT t0_fails('a rate is needed', format('SELECT t0_lift(%L, 5, %L, %L, NULL, 0)', current_setting('t.a'), :G, 'CH-1'), 'enter the rate');
SELECT t0_fails('a company document is needed', format('SELECT t0_lift(%L, 5, %L, %L)', current_setting('t.a'), :G, ' '), 'challan');
SELECT t0_fails('not into the damaged store', format('SELECT t0_lift(%L, 5, %L)', current_setting('t.a'), :DM), 'cannot be received');
SELECT t0_is('nothing was left behind by the refusals', (SELECT count(*)::text FROM memo_purchases) || (SELECT lifted_qty::int::text FROM company_allocation_lines WHERE id = current_setting('t.l')::uuid), '00');
SELECT set_config('t.f1', t0_lift(current_setting('t.a')::uuid, 70, :G)::text, false);
SELECT t0_is('the oldest order first, reserved', (current_setting('t.f1')::jsonb #>> '{orders,0,order_number}') || ' ' || (current_setting('t.f1')::jsonb #>> '{orders,0,reserved}') || ' ' || t0_res(:L1) || ' ' || t0_res(:L2), 'CA-1 70.000 70 0');
SELECT t0_is('stock came in as a memo receipt', (SELECT m.status || trim_scale(m.total_value) || (SELECT trim_scale(sum(balance_qty)) FROM stock_balance WHERE product_id = :P1) FROM memo_purchases m JOIN company_liftings f ON f.memo_id = m.id), 'POSTED70070');
SELECT t0_is('liability to the company, invoice pending', (SELECT trim_scale(sum(l.credit_amount - l.debit_amount))::text FROM journal_voucher_lines l JOIN chart_of_accounts c ON c.id = l.account_id WHERE c.account_code = '2005' AND l.party_id = :SUP), '700');
SELECT t0_is('order 1 needs nothing more', (SELECT count(*)::text FROM rpt_orders_short() WHERE order_number = 'CA-1'), '0');
SELECT t0_fails('what is lifted stays with the order', format('SELECT set_allocation_order(%L, %L, 60)', current_setting('t.l'), :L1), '70 already lifted');
SELECT t0_is('checklist: papers of one lifting', t0_todo('COMPANY_DOCS'), '1');

-- ── second lorry: the rest, unloaded in the yard ──
SELECT set_config('t.f2', t0_lift(current_setting('t.a')::uuid, 50, :R, 'CH-2', 'MFMS-77')::text, false);
SELECT t0_is('order 1 holds stock at the godown: its 30 stay free in the yard', t0_res(:L1) || ' ' || (current_setting('t.f2')::jsonb #>> '{orders,0,reserved}'), '70 0');
SELECT t0_is('order 2 held nothing: served from the yard', t0_res(:L2) || ' ' || (SELECT lo.name FROM sales_order_lines l JOIN locations lo ON lo.id = l.location_id WHERE l.id = :L2), '20 Rack Yard');
SELECT t0_fails('fully lifted', format('SELECT t0_lift(%L, 1, %L)', current_setting('t.a'), :G), 'only 0 BAG left');
SELECT t0_is('reservations never exceed stock', (SELECT bool_and(available_qty >= 0)::text FROM vw_stock_available), 'true');
SELECT t0_is('books = stock', (SELECT trim_scale(sum(l.debit_amount - l.credit_amount))::text FROM journal_voucher_lines l JOIN chart_of_accounts c ON c.id = l.account_id WHERE c.account_code = '1020' AND l.tenant_id = :T),
  (SELECT trim_scale(sum(b.current_qty * b.landing_cost_per_unit))::text FROM batch_register b));

-- ── company papers ──
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT set_lifting_mfms_ref((current_setting('t.f1')::jsonb->>'lifting_id')::uuid, 'MFMS-76');
SELECT t0_fails('a change needs a reason', format('SELECT set_lifting_mfms_ref(%L, %L)', current_setting('t.f1')::jsonb->>'lifting_id', 'MFMS-75'), 'why the MFMS reference is changed');
SELECT set_lifting_mfms_ref((current_setting('t.f1')::jsonb->>'lifting_id')::uuid, 'MFMS-75', 'typing mistake');
SELECT t0_is('history kept', (SELECT mfms_ref || (mfms_history #>> '{0,old}') FROM company_liftings WHERE id = (current_setting('t.f1')::jsonb->>'lifting_id')::uuid), 'MFMS-75MFMS-76');
SELECT t0_is('invoices still missing', (SELECT string_agg(invoice_pending::text || mfms_pending, ' ') FROM vw_company_docs_pending), 'truefalse truefalse');
SELECT set_config('request.jwt.claim.sub', :U, false);
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, supplier_invoice_no, invoice_date, supplier_id, received_at_location, gross_amount, taxable_amount, net_payable, status)
  VALUES ('00000000-0000-0000-0000-00000000d971', :T, :O, 'CA-PI-1', 'FC/501', ist_today(), :SUP, :G, 770, 770, 770, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, line_total)
  VALUES ('00000000-0000-0000-0000-00000000d971', :T, 1, :P1, '3102', 70, 'BAG', 11, 770, 0, 770);
SELECT post_purchase_invoice('00000000-0000-0000-0000-00000000d971');
SELECT settle_memo_with_invoice(f.memo_id, '00000000-0000-0000-0000-00000000d971', jsonb_build_array(jsonb_build_object('memo_line_id', m.id,
    'invoice_line_id', (SELECT id FROM purchase_invoice_lines WHERE invoice_id = '00000000-0000-0000-0000-00000000d971'), 'units', 70)))
  FROM company_liftings f JOIN memo_purchase_lines m ON m.memo_id = f.memo_id WHERE f.dispatch_ref = 'CH-1';
SELECT t0_is('the first lifting is complete', (SELECT x->>'invoices' || (x->>'invoice_pending') || (x->>'mfms_pending') FROM rpt_company_allocations(current_setting('t.a')::uuid) r, jsonb_array_elements(r.liftings) x WHERE x->>'dispatch_ref' = 'CH-1'), 'FC/501falsefalse');
SELECT t0_is('stock is not counted twice', (SELECT trim_scale(sum(balance_qty))::text FROM stock_balance WHERE product_id = :P1), '120');
SELECT t0_is('one lifting left in the pending papers', t0_todo('COMPANY_DOCS'), '1');

-- ── a cancelled order and a closed allocation give back what was set aside ──
SELECT set_config('t.b', t0_alc('RO-3', 40, 0)::text, false);
SELECT set_allocation_order(t0_al(current_setting('t.b')::uuid, :P1), :L2, 40);
SELECT t0_is('only order 1 is short, and its 30 are in the yard', (SELECT string_agg(order_number || ' ' || trim_scale(short_qty) || ' ' || trim_scale(in_stock) || ' ' || trim_scale(elsewhere), ',') FROM rpt_orders_short()), 'CA-1 30 0 30');
UPDATE sales_orders SET status = 'CANCELLED' WHERE id = :S2;
SELECT t0_is('freed by the cancelled order, lifted part kept', (SELECT string_agg(trim_scale(o.qty) || '/' || trim_scale(o.lifted_qty), ' ') FROM company_allocation_orders o WHERE so_line_id = :L2), '20/20');
SELECT t0_fails('a cancelled order takes nothing', format('SELECT set_allocation_order(%L, %L, 5)', t0_al(current_setting('t.b')::uuid, :P1), :L2), 'not a confirmed open order');
SELECT t0_fails('closing needs a reason', format('SELECT close_company_allocation(%L, %L)', current_setting('t.b'), ''), 'Write why');
SELECT t0_is('never lifted = cancelled', (close_company_allocation(current_setting('t.b')::uuid, 'company withdrew it')).status, 'CANCELLED');
SELECT set_config('t.x', t0_alc('RO-3', 10, 0)::text, false);
SELECT t0_is('its reference is free again', (SELECT status FROM company_allocations WHERE id = current_setting('t.x')::uuid), 'APPROVED');
SELECT t0_is('lifted = closed', (close_company_allocation(current_setting('t.a')::uuid, 'seed not needed')).status, 'CLOSED');

-- ── viewer and another company ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t0_is('a viewer reads', (SELECT (count(*) > 0)::text FROM rpt_company_allocations()), 'true');
SELECT t0_fails('and writes nothing', format('SELECT set_lifting_mfms_ref(%L, %L)', current_setting('t.f2')::jsonb->>'lifting_id', 'X'), 'permission');
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t0_is('another company sees nothing', ((SELECT count(*) FROM rpt_company_allocations()) + (SELECT count(*) FROM rpt_orders_short()) + (SELECT count(*) FROM company_liftings))::text, '0');
SELECT t0_fails('nor lifts', format('SELECT close_company_allocation(%L, %L)', current_setting('t.a'), 'not mine'), 'not found');

RESET ROLE;
\echo 'e2e_company_allocation: ALL PASSED'
