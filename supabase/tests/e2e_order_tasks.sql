-- ============================================================
-- Migration 079: tasks linked to a sales order.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000c901'''
\set U   '''00000000-0000-0000-0000-00000000c902'''
\set O   '''00000000-0000-0000-0000-00000000c903'''
\set US  '''00000000-0000-0000-0000-00000000c904'''
\set UK  '''00000000-0000-0000-0000-00000000c905'''
\set UV  '''00000000-0000-0000-0000-00000000c906'''
\set C   '''00000000-0000-0000-0000-00000000c907'''
\set S1  '''00000000-0000-0000-0000-00000000c911'''
\set S2  '''00000000-0000-0000-0000-00000000c912'''

CREATE OR REPLACE FUNCTION public.t9_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE OR REPLACE FUNCTION public.t9_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: it succeeded', label; END $$;
GRANT EXECUTE ON FUNCTION public.t9_is(text,text,text), public.t9_fails(text,text,text) TO authenticated;

INSERT INTO tenants(id, slug, name) VALUES (:T, 'ot-1', 'Order Tasks One');
SELECT onboard_tenant(:T, 'Order Tasks One');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@ot.test'), (:US, 's@ot.test'), (:UK, 'k@ot.test'), (:UV, 'v@ot.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'OT Admin'), (:US, :T, 'OT Sales'), (:UK, :T, 'OT Stock'), (:UV, :T, 'OT Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Order Tasks Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, u.id::uuid, r.id, :O FROM (VALUES (:U, 'SUPER_ADMIN'), (:US, 'SALES_MANAGER'), (:UK, 'STOCK_MANAGER'), (:UV, 'VIEWER')) u(id, role)
    JOIN roles r ON r.tenant_id = :T AND r.name = u.role;
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer) VALUES (:C, :T, :O, 'Task Buyer', 'CUSTOMER', true);
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, status) VALUES
  (:S1, :T, :O, 'OT-1', ist_today(), :C, 'DRAFT'), (:S2, :T, :O, 'OT-2', ist_today(), :C, 'DRAFT');

INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete) VALUES (:T, :US, 'sales_orders', true, true, true);   -- 084
SET ROLE authenticated;
-- ── add ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT set_config('t.a', (save_order_task(NULL, :S1, '  Collect the payment ', ist_today(), NULL)).id::text, false);
SELECT set_config('t.b', (save_order_task(NULL, :S1, 'Arrange a vehicle', ist_today() + 1, :UK)).id::text, false);
SELECT t9_fails('needs a title', format('SELECT save_order_task(NULL, %L, %L, ist_today())', :S1, ' x '), 'what has to be done');
SELECT t9_fails('needs a date', format('SELECT save_order_task(NULL, %L, %L, NULL)', :S1, 'Call him'), 'due date');
SELECT t9_fails('not in the past', format('SELECT save_order_task(NULL, %L, %L, ist_today() - 1)', :S1, 'Call him'), 'in the past');
SELECT t9_fails('only people of the company', format('SELECT save_order_task(NULL, %L, %L, ist_today(), %L)', :S1, 'Call him', gen_random_uuid()), 'does not belong');
SELECT t9_fails('needs an order', format('SELECT save_order_task(NULL, %L, %L, ist_today())', gen_random_uuid(), 'Call him'), 'Order not found');
SELECT t9_fails('table is written by the functions only', format('UPDATE sales_order_tasks SET status = %L', 'DONE'), 'permission denied');
SELECT t9_is('list with names', (SELECT string_agg(title || '/' || customer_name || '/' || COALESCE(assigned_name, 'anyone') || '/' || created_by_name, ', ')
  FROM rpt_order_tasks()), 'Collect the payment/Task Buyer/anyone/OT Sales, Arrange a vehicle/Task Buyer/OT Stock/OT Sales');
SELECT t9_is('checklist counts what is due', (SELECT pending::text FROM rpt_daily_checklist() WHERE item = 'ORDER_TASKS'), '1');
SELECT t9_is('people to choose from', (SELECT string_agg(name, ',') FROM list_company_people()), 'OT Admin,OT Sales,OT Stock,OT Viewer');

-- ── who may close and change ──
SELECT set_config('t.c', (save_order_task(NULL, :S1, 'Get the signed copy', ist_today(), :U)).id::text, false);
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t9_fails('someone else''s task', format('SELECT set_order_task_status(%L, %L)', current_setting('t.c'), 'DONE'), 'given to someone else');
SELECT t9_fails('nor change it', format('SELECT save_order_task(%L, NULL, %L, ist_today())', current_setting('t.c'), 'Other words'), 'Only the person who added');
SELECT set_order_task_status(current_setting('t.b')::uuid, 'DONE', 'truck booked');
SELECT set_order_task_status(current_setting('t.a')::uuid, 'DONE');
SELECT t9_is('closed with name and note', (SELECT status || '/' || closed_by_name || '/' || note FROM rpt_order_tasks(:S1) WHERE title = 'Arrange a vehicle'), 'DONE/OT Stock/truck booked');
SELECT t9_fails('a closed task is not changed', format('SELECT save_order_task(%L, NULL, %L, ist_today())', current_setting('t.b'), 'Other words'), 'closed');
SELECT set_order_task_status(current_setting('t.a')::uuid, 'OPEN');
SELECT t9_is('open again', (SELECT status || COALESCE(closed_by_name, '') FROM rpt_order_tasks(:S1) WHERE title = 'Collect the payment'), 'OPEN');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t9_fails('dropping needs a reason', format('SELECT set_order_task_status(%L, %L)', current_setting('t.c'), 'CANCELLED'), 'why the task');
SELECT set_order_task_status(current_setting('t.c')::uuid, 'CANCELLED', 'copy already here');
SELECT save_order_task(current_setting('t.a')::uuid, NULL, 'Collect half the payment', ist_today() + 2, :US);
SELECT t9_is('changed and moved: not due today', (SELECT pending::text FROM rpt_daily_checklist() WHERE item = 'ORDER_TASKS'), '0');

-- ── overdue ──
RESET ROLE; UPDATE sales_order_tasks SET due_date = ist_today() - 2 WHERE id = current_setting('t.a')::uuid; SET ROLE authenticated;
SELECT t9_is('two days late', (SELECT days_overdue::text FROM rpt_order_tasks(:S1) WHERE status = 'OPEN'), '2');
SELECT save_order_task(current_setting('t.a')::uuid, NULL, 'Collect all the payment', ist_today() - 2, :US);   -- a late task keeps its date

-- ── the order ends ──
SELECT save_order_task(NULL, :S2, 'Call the buyer', ist_today());
UPDATE sales_orders SET status = 'CANCELLED' WHERE id = :S2;
SELECT t9_is('a cancelled order cancels its tasks', (SELECT status || '/' || note FROM rpt_order_tasks(:S2)), 'CANCELLED/Order cancelled');
SELECT t9_fails('and takes no new ones', format('SELECT save_order_task(NULL, %L, %L, ist_today())', :S2, 'Call him'), 'is cancelled');
SELECT t9_fails('nor opens old ones', format('SELECT set_order_task_status((SELECT id FROM rpt_order_tasks(%L)), %L)', :S2, 'OPEN'), 'order is cancelled');
UPDATE sales_orders SET status = 'CLOSED' WHERE id = :S1;
SELECT t9_is('a closed order keeps its tasks', (SELECT count(*)::text FROM rpt_order_tasks(:S1) WHERE status = 'OPEN'), '1');

-- ── viewer and stranger ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t9_is('viewer reads', (SELECT count(*)::text FROM rpt_order_tasks(:S1)), '3');
SELECT t9_fails('viewer cannot add', format('SELECT save_order_task(NULL, %L, %L, ist_today())', :S1, 'Call him'), 'read-only');
SELECT t9_fails('viewer cannot close', format('SELECT set_order_task_status(%L, %L)', current_setting('t.a'), 'DONE'), 'read-only');
SELECT set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false);
SELECT t9_is('stranger sees no task', (SELECT count(*)::text FROM rpt_order_tasks()), '0');
SELECT t9_is('stranger sees no order''s tasks', (SELECT count(*)::text FROM rpt_order_tasks(:S1)), '0');
SELECT t9_is('stranger sees nobody', (SELECT count(*)::text FROM list_company_people()), '0');

RESET ROLE;
DROP FUNCTION public.t9_is(text,text,text), public.t9_fails(text,text,text);
\echo 'e2e_order_tasks: ALL PASSED'
