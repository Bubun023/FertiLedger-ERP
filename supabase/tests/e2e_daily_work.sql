-- ============================================================
-- Migration 075: MFMS receipt, order carry-over, recurring tasks, sales export, morning checklist.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000e501'''
\set U   '''00000000-0000-0000-0000-00000000e502'''
\set O   '''00000000-0000-0000-0000-00000000e503'''
\set US  '''00000000-0000-0000-0000-00000000e504'''
\set UV  '''00000000-0000-0000-0000-00000000e505'''
\set G   '''00000000-0000-0000-0000-00000000e511'''
\set K   '''00000000-0000-0000-0000-00000000e512'''
\set D   '''00000000-0000-0000-0000-00000000e513'''
\set X   '''00000000-0000-0000-0000-00000000e514'''
\set P   '''00000000-0000-0000-0000-00000000e521'''
\set F   '''00000000-0000-0000-0000-00000000e522'''
\set Q   '''00000000-0000-0000-0000-00000000e523'''
\set SUP '''00000000-0000-0000-0000-00000000e531'''
\set C   '''00000000-0000-0000-0000-00000000e532'''
\set C2  '''00000000-0000-0000-0000-00000000e533'''
\set S1  '''00000000-0000-0000-0000-00000000e541'''
\set S2  '''00000000-0000-0000-0000-00000000e542'''
\set S3  '''00000000-0000-0000-0000-00000000e543'''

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
-- stock of a product at a location
CREATE OR REPLACE FUNCTION public.t_stock(p uuid, l uuid) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(balance_qty), 0) FROM stock_balance WHERE product_id = p AND location_id = l $$;
-- a DRAFT invoice (header only); lines are added with t_line; totals follow the lines (GST 0)
CREATE OR REPLACE FUNCTION public.t_inv(num text, cust uuid, loc uuid, so uuid DEFAULT NULL, sale text DEFAULT 'CREDIT',
                                        counter boolean DEFAULT false, gstin text DEFAULT NULL) RETURNS uuid
LANGUAGE plpgsql AS $$ DECLARE v uuid; BEGIN
  INSERT INTO sales_invoices(tenant_id, organisation_id, invoice_number, invoice_date, sale_type, customer_id, customer_name, customer_gstin,
                             from_location, so_id, is_counter_memo, taxable_amount, net_receivable, status)
  VALUES (public.get_tenant_id(), '00000000-0000-0000-0000-00000000e503', num, CURRENT_DATE, sale::sale_type_enum, cust,
          CASE WHEN cust IS NULL THEN 'Walk-in' END, gstin, loc, so, counter, 0, 0, 'DRAFT') RETURNING id INTO v;
  RETURN v;
END $$;
CREATE OR REPLACE FUNCTION public.t_line(inv uuid, prod uuid, qty numeric, loc uuid DEFAULT NULL, so_line uuid DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$ DECLARE n int; b uuid; BEGIN
  SELECT COALESCE(max(line_no), 0) + 1 INTO n FROM sales_invoice_lines WHERE invoice_id = inv;
  -- the batch held at the line's location (each purchase brought one batch)
  SELECT sb.batch_id INTO b FROM stock_balance sb
   WHERE sb.product_id = prod AND sb.location_id = COALESCE(loc, (SELECT from_location FROM sales_invoices WHERE id = inv))
   ORDER BY sb.balance_qty DESC LIMIT 1;
  IF b IS NULL THEN SELECT id INTO b FROM batch_register WHERE product_id = prod LIMIT 1; END IF;
  INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, batch_id, qty, unit_of_measure, unit_price,
                                  taxable_amount, gst_rate, line_total, location_id, so_line_id)
  VALUES (inv, public.get_tenant_id(), n, prod, '3808', b, qty, 'NOS', 10, qty * 10, 0, qty * 10, loc, so_line);
  UPDATE sales_invoices SET taxable_amount = taxable_amount + qty * 10, gross_amount = gross_amount + qty * 10,
                            net_receivable = net_receivable + qty * 10 WHERE id = inv;
END $$;
-- an order line id
CREATE OR REPLACE FUNCTION public.t_sol(so uuid, n int) RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT id FROM sales_order_lines WHERE so_id = so AND line_no = n $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_stock(uuid,uuid), public.t_inv(text,uuid,uuid,uuid,text,boolean,text), public.t_line(uuid,uuid,numeric,uuid,uuid),
  public.t_sol(uuid,int) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'dw-1', 'Daily Work One');
SELECT onboard_tenant(:T, 'Daily Work One');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@dw.test'), (:US, 's@dw.test'), (:UV, 'v@dw.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'SO Admin'), (:US, :T, 'SO Sales'), (:UV, :T, 'SO Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi DW Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type, is_retail_counter) VALUES
  (:G, :T, :O, 'Wholesale Godown', 'OWN', false), (:K, :T, :O, 'Retail Counter', 'OWN', true);
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES
  (:D, :T, :O, 'CF Depot', 'CF_DEPOT'), (:X, :T, :O, 'Damaged Store', 'DAMAGED');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, units_per_case) VALUES
  (:P, :T, :O, 'Chlorpyriphos 1L', 'PESTICIDE', '3808', 'NOS', 0, 20),
  (:Q, :T, :O, 'Mancozeb 500g', 'PESTICIDE', '3808', 'NOS', 0, NULL),
  (:F, :T, :O, 'Urea 45kg', 'FERTILIZER', '3102', 'BAG', 0, NULL);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer, fert_authorization) VALUES
  (:SUP, :T, :O, 'Supplier Co', 'SUPPLIER', false, NULL),
  (:C, :T, :O, 'Krishi Bhandar', 'CUSTOMER', true, 'RETAILER'),
  (:C2, :T, :O, 'Other Buyer', 'CUSTOMER', true, NULL);
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                     entity_type, entity_id, party_id, verification_status, status)
  VALUES (:T, :O, 'T-LIC-DW', 'FERTILIZER_RETAIL', CURRENT_DATE - 365, CURRENT_DATE + 365, 'PARTY', :C, :C, 'VERIFIED', 'ACTIVE');
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group)
SELECT :T, :O, c, n, t::account_type_enum, 'g' FROM (VALUES
 ('1001','Cash','ASSET'),('1002','Bank','ASSET'),('1010','Debtors','ASSET'),('1020','Stock','ASSET'),
 ('2001','Creditors','LIABILITY'),('2010','CGST Payable','LIABILITY'),('2011','SGST Payable','LIABILITY'),('2012','IGST Payable','LIABILITY'),
 ('3001','Sales Fert','INCOME'),('3002','Sales Seeds','INCOME'),('3003','Sales Pest','INCOME'),('3020','Other Income','INCOME'),
 ('4001','COGS Fert','EXPENSE'),('4002','COGS Seeds','EXPENSE'),('4003','COGS Pest','EXPENSE'),
 ('4040','ITC CGST','ASSET'),('4041','ITC SGST','ASSET'),('4042','ITC IGST','ASSET')) v(c,n,t);

INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete) VALUES (:T, :US, 'sales_orders', true, true, true);   -- 084
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- stock: 100 P + 50 F + 40 Q at the godown, 30 P at the counter (cost 5, no GST)
DO $$
DECLARE r record; v uuid;
BEGIN
  FOR r IN SELECT * FROM (VALUES ('PI-DW-1', '00000000-0000-0000-0000-00000000e511'::uuid, '00000000-0000-0000-0000-00000000e521'::uuid, 100, 'PB1'),
                                 ('PI-DW-2', '00000000-0000-0000-0000-00000000e512'::uuid, '00000000-0000-0000-0000-00000000e521'::uuid, 30, 'PB2'),
                                 ('PI-DW-3', '00000000-0000-0000-0000-00000000e511'::uuid, '00000000-0000-0000-0000-00000000e522'::uuid, 50, 'FB1'),
                                 ('PI-DW-4', '00000000-0000-0000-0000-00000000e511'::uuid, '00000000-0000-0000-0000-00000000e523'::uuid, 40, 'QB1')) t(num, loc, prod, qty, batch)
  LOOP
    INSERT INTO purchase_invoices(tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location,
                                  gross_amount, taxable_amount, net_payable, status)
    VALUES (public.get_tenant_id(), '00000000-0000-0000-0000-00000000e503', r.num, CURRENT_DATE, '00000000-0000-0000-0000-00000000e531',
            r.loc, r.qty * 5, r.qty * 5, r.qty * 5, 'DRAFT') RETURNING id INTO v;
    INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price,
                                       taxable_amount, gst_rate, line_total, batch_number)
    VALUES (v, public.get_tenant_id(), 1, r.prod, '3808', r.qty, 'NOS', 5, r.qty * 5, 0, r.qty * 5, r.batch);
    PERFORM post_purchase_invoice(v);
  END LOOP;
END $$;

-- ── 1. MFMS: DD number, then the dealer's receipt ──
SELECT set_config('t.f1', t_inv('SI-DW-F1', :C, :G)::text, false);
SELECT t_line(current_setting('t.f1')::uuid, :F, 10);
SELECT t_line(current_setting('t.f1')::uuid, :P, 5);
SELECT t_fails('no receipt on a draft', format('SELECT set_invoice_mfms_receipt(%L, %L, CURRENT_DATE)', current_setting('t.f1'), 'RC-1001'), 'Post invoice');
SELECT post_sales_invoice(current_setting('t.f1')::uuid);
SELECT set_config('t.p1', t_inv('SI-DW-P1', :C2, :G)::text, false);
SELECT t_line(current_setting('t.p1')::uuid, :P, 4);
SELECT post_sales_invoice(current_setting('t.p1')::uuid);
SELECT t_txt('only the fertilizer invoice waits, for its DD number', (SELECT string_agg(invoice_number || ' ' || stage || ' ' || fertilizer_qty, ',')
  FROM vw_mfms_pending), 'SI-DW-F1 DD 10.000');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('receipt needs the DD number first', format('SELECT set_invoice_mfms_receipt(%L, %L, CURRENT_DATE)', current_setting('t.f1'), 'RC-1001'), 'DD number');
SELECT set_invoice_mfms_dd(current_setting('t.f1')::uuid, 'DD-7001');
SELECT t_txt('now it waits for the receipt', (SELECT stage FROM vw_mfms_pending), 'RECEIPT');
SELECT t_eq('checklist counts it', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'MFMS_RECEIPT'), 1);
SELECT t_fails('receipt before the invoice', format('SELECT set_invoice_mfms_receipt(%L, %L, CURRENT_DATE - 1)', current_setting('t.f1'), 'RC-1001'), 'receipt date');
SELECT t_fails('receipt in the future', format('SELECT set_invoice_mfms_receipt(%L, %L, CURRENT_DATE + 3)', current_setting('t.f1'), 'RC-1001'), 'receipt date');
SELECT t_fails('receipt format', format('SELECT set_invoice_mfms_receipt(%L, %L, CURRENT_DATE)', current_setting('t.f1'), 'x y'), 'MFMS receipt id');
SELECT set_invoice_mfms_receipt(current_setting('t.f1')::uuid, 'rc-1001', CURRENT_DATE);
SELECT t_eq('nothing left on MFMS', (SELECT count(*) FROM vw_mfms_pending), 0);
SELECT t_fails('a change needs a reason', format('SELECT set_invoice_mfms_receipt(%L, %L, CURRENT_DATE)', current_setting('t.f1'), 'RC-1002'), 'reason');
SELECT set_invoice_mfms_receipt(current_setting('t.f1')::uuid, 'RC-1002', CURRENT_DATE, 'typed wrongly');
SELECT t_txt('change kept', (SELECT mfms_receipt_ref || ' was ' || (mfms_receipt_history -> 0 ->> 'old') FROM sales_invoices WHERE id = current_setting('t.f1')::uuid), 'RC-1002 was RC-1001');

-- ── 2. order deadline ──
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, from_location, status) VALUES
  (:S1, :T, :O, 'DW-OLD', CURRENT_DATE - 3, :C2, :G, 'DRAFT'), (:S2, :T, :O, 'DW-NEW', ist_today(), :C2, :G, 'DRAFT');
SELECT t_txt('due the day after the order', (SELECT string_agg(order_number || ':' || (due_date - order_date) || ':' || (days_overdue > 0), ',' ORDER BY order_number)
  FROM vw_orders_due), 'DW-NEW:1:false,DW-OLD:1:true');
SELECT t_eq('checklist: one overdue order', (SELECT pending FROM rpt_daily_checklist() WHERE item = 'ORDERS_OVERDUE'), 1);
SELECT t_fails('a remark is required', format('SELECT carry_over_sales_order(%L, ist_today(), %L)', :S1, ' '), 'remark');
SELECT t_fails('not to a past date', format('SELECT carry_over_sales_order(%L, ist_today() - 1, %L)', :S1, 'no truck today'), 'from today');
SELECT carry_over_sales_order(:S1, ist_today() + 1, 'no truck today');
SELECT t_txt('carried over with its remark', (SELECT days_overdue || ' ' || carried_times || ' ' || last_remark FROM vw_orders_due WHERE id = :S1), '0 1 no truck today');
SELECT t_fails('carry-overs are written by the function only',
  format('INSERT INTO sales_order_carryovers(tenant_id, organisation_id, so_id, carried_to, remark) VALUES (%L, %L, %L, CURRENT_DATE, %L)', :T, :O, :S1, 'by hand'), 'permission denied');
UPDATE sales_orders SET status = 'CANCELLED' WHERE id = :S2;
SELECT t_fails('a cancelled order is not carried', format('SELECT carry_over_sales_order(%L, ist_today(), %L)', :S2, 'some remark'), 'nothing to carry');

-- ── 3. recurring tasks ──
SELECT t_fails('sales user cannot change the task list',
  'SELECT save_work_task(NULL, ''Cash book'', NULL, ''DAILY'', ist_today(), NULL, ''HIGH'', ''FINANCIAL'')', 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT set_config('t.k1', (save_work_task(NULL, 'Cash book update', NULL, 'DAILY', ist_today() - 2, NULL, 'HIGH', 'FINANCIAL')).id::text, false);
SELECT set_config('t.k2', (save_work_task(NULL, 'Purchase match', NULL, 'MONTHLY', ist_today(), :US, 'HIGH', 'COMPLIANCE')).id::text, false);
SELECT set_config('t.k3', (save_work_task(NULL, 'Old daily task', NULL, 'DAILY', ist_today() - 400, NULL, 'LOW', 'OTHER')).id::text, false);
SELECT set_config('t.k4', (save_work_task(NULL, 'Weekly sales', NULL, 'WEEKLY', ist_today() - 7, NULL, 'HIGH', 'SALES')).id::text, false);
SELECT t_fails('one task per name', 'SELECT save_work_task(NULL, '' cash BOOK update'', NULL, ''DAILY'', ist_today(), NULL, ''HIGH'', ''FINANCIAL'')', 'already exists');
SELECT t_txt('daily task: today open, two missed', (SELECT string_agg(status, ',' ORDER BY period_start) FROM rpt_work_tasks() WHERE task_id = current_setting('t.k1')::uuid), 'OVERDUE,OVERDUE,OPEN');
SELECT t_txt('monthly task: this month, open', (SELECT string_agg(status || extract(day FROM period_start), ',') FROM rpt_work_tasks() WHERE task_id = current_setting('t.k2')::uuid), 'OPEN1');
SELECT t_eq('an old task does not flood the list (today + 7 days)', (SELECT count(*) FROM rpt_work_tasks() WHERE task_id = current_setting('t.k3')::uuid), 8);
SELECT t_txt('weekly: last week missed, this week open; Monday to Sunday', (SELECT string_agg(status || extract(isodow FROM period_start) || extract(isodow FROM period_end), ',' ORDER BY period_start)
  FROM rpt_work_tasks() WHERE task_id = current_setting('t.k4')::uuid), 'OVERDUE17,OPEN17');
SELECT set_work_task_done(current_setting('t.k1')::uuid, ist_today() - 2, true, 'done late');
SELECT set_work_task_done(current_setting('t.k1')::uuid, ist_today(), true);
SELECT set_work_task_done(current_setting('t.k1')::uuid, ist_today(), true);
SELECT t_txt('ticks recorded once each', (SELECT string_agg(status, ',' ORDER BY period_start) FROM rpt_work_tasks() WHERE task_id = current_setting('t.k1')::uuid), 'DONE,OVERDUE,DONE');
SELECT t_fails('not a day in the future', format('SELECT set_work_task_done(%L, ist_today() + 1, true)', current_setting('t.k1')), 'not a period');
SELECT t_fails('not before the task began', format('SELECT set_work_task_done(%L, ist_today() - 5, true)', current_setting('t.k1')), 'not a period');
SELECT t_fails('a ticked task keeps its rhythm', format('SELECT save_work_task(%L, ''Cash book update'', NULL, ''WEEKLY'', ist_today(), NULL, ''HIGH'', ''FINANCIAL'')', current_setting('t.k1')), 'already been ticked');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT set_work_task_done(current_setting('t.k2')::uuid, date_trunc('month', ist_today())::date, true);
SELECT t_fails('someone else''s tick stays', format('SELECT set_work_task_done(%L, ist_today(), false)', current_setting('t.k1')), 'Only the person');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT set_work_task_done(current_setting('t.k1')::uuid, ist_today(), false);
SELECT save_work_task(current_setting('t.k3')::uuid, 'Old daily task', NULL, 'DAILY', ist_today() - 400, :U, 'LOW', 'OTHER', true);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('a task assigned to someone else', format('SELECT set_work_task_done(%L, ist_today(), true)', current_setting('t.k3')), 'assigned to someone else');

-- ── 4. sales export = GST register ──
SELECT t_eq('three lines', (SELECT count(*) FROM rpt_sales_export(CURRENT_DATE, CURRENT_DATE)), 3);
SELECT t_eq('taxable = GST register', (SELECT SUM(taxable) FROM rpt_sales_export(CURRENT_DATE, CURRENT_DATE)), (SELECT SUM(taxable_amount) FROM vw_gst_sales_register));
SELECT t_eq('document totals = GST register', (SELECT SUM(doc_total) FROM rpt_sales_export(CURRENT_DATE, CURRENT_DATE)), (SELECT SUM(net_receivable) FROM vw_gst_sales_register));
SELECT t_txt('carries the MFMS numbers', (SELECT mfms_dd_number || ' ' || mfms_receipt_ref FROM rpt_sales_export(CURRENT_DATE, CURRENT_DATE) WHERE category = 'FERTILIZER'), 'DD-7001 RC-1002');
SELECT t_eq('nothing yesterday', (SELECT count(*) FROM rpt_sales_export(CURRENT_DATE - 1, CURRENT_DATE - 1)), 0);

-- ── 5. viewer reads, never writes; another company sees nothing ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_eq('viewer sees the checklist', (SELECT count(*) FROM rpt_daily_checklist()), 23);
SELECT t_fails('viewer cannot tick', format('SELECT set_work_task_done(%L, ist_today(), true)', current_setting('t.k1')), 'read-only');
SELECT t_fails('viewer cannot record a receipt', format('SELECT set_invoice_mfms_receipt(%L, %L, CURRENT_DATE)', current_setting('t.f1'), 'RC-2'), 'permission');
SELECT t_fails('viewer cannot carry over', format('SELECT carry_over_sales_order(%L, ist_today(), %L)', :S1, 'some remark'), 'permission');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false);
SELECT t_eq('stranger: no tasks', (SELECT count(*) FROM rpt_work_tasks()), 0);
SELECT t_eq('stranger: no sales', (SELECT count(*) FROM rpt_sales_export(CURRENT_DATE, CURRENT_DATE)), 0);
SELECT t_eq('stranger: no orders', (SELECT count(*) FROM vw_orders_due), 0);

RESET ROLE;
\echo 'e2e_daily_work: ALL PASSED'
