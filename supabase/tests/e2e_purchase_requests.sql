-- ============================================================
-- Migration 080: purchase requests, the owner's approval, and orders that need them.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000d801'''
\set U   '''00000000-0000-0000-0000-00000000d802'''
\set O   '''00000000-0000-0000-0000-00000000d803'''
\set UA  '''00000000-0000-0000-0000-00000000d804'''
\set UK  '''00000000-0000-0000-0000-00000000d805'''
\set US  '''00000000-0000-0000-0000-00000000d806'''
\set UV  '''00000000-0000-0000-0000-00000000d807'''
\set SUP '''00000000-0000-0000-0000-00000000d811'''
\set P1  '''00000000-0000-0000-0000-00000000d821'''
\set P2  '''00000000-0000-0000-0000-00000000d822'''
\set PX  '''00000000-0000-0000-0000-00000000d823'''
\set T2  '''00000000-0000-0000-0000-00000000d831'''
\set O2  '''00000000-0000-0000-0000-00000000d832'''
\set U2  '''00000000-0000-0000-0000-00000000d833'''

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
-- a request for a of P1 and b of P2 (0 = leave out); returns its id
CREATE OR REPLACE FUNCTION public.t0_req(a numeric, b numeric, p_id uuid DEFAULT NULL) RETURNS uuid LANGUAGE sql AS $$
  SELECT (save_purchase_request(p_id, 'Stock for the season', ist_today() + 5, '00000000-0000-0000-0000-00000000d811', NULL,
    (SELECT jsonb_agg(jsonb_build_object('product_id', p, 'qty', q, 'est_rate', 100)) FROM (VALUES
      ('00000000-0000-0000-0000-00000000d821', a), ('00000000-0000-0000-0000-00000000d822', b)) x(p, q) WHERE q > 0))).id $$;
-- approve everything as asked, or the given quantity on each line
CREATE OR REPLACE FUNCTION public.t0_ok(r uuid, q numeric DEFAULT NULL) RETURNS text LANGUAGE sql AS $$
  SELECT (decide_purchase_request(r, true, (SELECT jsonb_object_agg(id, COALESCE(q, qty)) FROM purchase_request_lines WHERE request_id = r))).status $$;
CREATE OR REPLACE FUNCTION public.t0_line(r uuid, p uuid) RETURNS uuid LANGUAGE sql AS $$ SELECT id FROM purchase_request_lines WHERE request_id = r AND product_id = p $$;
-- a draft order with one line
CREATE OR REPLACE FUNCTION public.t0_po(num text, prod uuid, q numeric, rl uuid, u text DEFAULT 'BAG') RETURNS uuid LANGUAGE plpgsql AS $$ DECLARE v uuid; BEGIN
  INSERT INTO purchase_orders(tenant_id, organisation_id, po_number, supplier_id) VALUES (get_tenant_id(), '00000000-0000-0000-0000-00000000d803', num,
    '00000000-0000-0000-0000-00000000d811') RETURNING id INTO v;
  INSERT INTO purchase_order_lines(po_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price, request_line_id)
  VALUES (v, get_tenant_id(), 1, prod, q, u, 100, rl);
  RETURN v; END $$;
CREATE OR REPLACE FUNCTION public.t0_send(num text) RETURNS void LANGUAGE sql AS $$ UPDATE purchase_orders SET status = 'SENT' WHERE po_number = num $$;

INSERT INTO tenants(id, slug, name) VALUES (:T, 'pq-1', 'Requests One'), (:T2, 'pq-2', 'Requests Two');
SELECT onboard_tenant(:T, 'Requests One');
SELECT onboard_tenant(:T2, 'Requests Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@pq.test'), (:UA, 'c@pq.test'), (:UK, 'k@pq.test'), (:US, 's@pq.test'), (:UV, 'v@pq.test'), (:U2, 'x@pq.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'PQ Owner'), (:UA, :T, 'PQ Accounts'), (:UK, :T, 'PQ Stock'), (:US, :T, 'PQ Sales'), (:UV, :T, 'PQ Viewer'), (:U2, :T2, 'Other');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Requests Ltd'), (:O2, :T2, 'Other Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT u.t::uuid, u.id::uuid, r.id, u.o::uuid FROM (VALUES (:U, 'SUPER_ADMIN', :T, :O), (:UA, 'ACCOUNTANT', :T, :O), (:UK, 'STOCK_MANAGER', :T, :O),
     (:US, 'SALES_MANAGER', :T, :O), (:UV, 'VIEWER', :T, :O), (:U2, 'SUPER_ADMIN', :T2, :O2)) u(id, role, t, o)
    JOIN roles r ON r.tenant_id = u.t::uuid AND r.name = u.role;
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_supplier) VALUES (:SUP, :T, :O, 'Request Supplier', 'SUPPLIER', true);
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate) VALUES
  (:P1, :T, :O, 'PQ Urea', 'FERTILIZER', '3102', 'BAG', 5), (:P2, :T, :O, 'PQ Seed', 'SEED', '1209', 'BAG', 0), (:PX, :T2, :O2, 'Other Product', 'SEED', '1209', 'BAG', 0);

SET ROLE authenticated;
-- ── raise ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t0_fails('sales cannot raise one', 'SELECT t0_req(10, 0)', 'Only an admin, accountant or stock manager');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t0_fails('nor a viewer', 'SELECT t0_req(10, 0)', 'Only an admin, accountant or stock manager');
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT set_config('t.r1', t0_req(100, 20)::text, false);
SELECT t0_is('numbered by financial year', (SELECT (request_number = 'PRQ/' || fy_label(ist_today()) || '/00001')::text FROM purchase_requests WHERE id = current_setting('t.r1')::uuid), 'true');
SELECT t0_fails('needs a purpose', format('SELECT save_purchase_request(NULL, %L, NULL, NULL, NULL, %L)', ' ', '[{"product_id":"00000000-0000-0000-0000-00000000d821","qty":1}]'), 'what the purchase is for');
SELECT t0_fails('needs a product', format('SELECT save_purchase_request(NULL, %L, NULL, NULL, NULL, %L)', 'For stock', '[]'), 'at least one product');
SELECT t0_fails('needs a quantity', format('SELECT save_purchase_request(NULL, %L, NULL, NULL, NULL, %L)', 'For stock', '[{"product_id":"00000000-0000-0000-0000-00000000d821"}]'), 'enter the quantity');
SELECT t0_fails('one line per product', format('SELECT save_purchase_request(NULL, %L, NULL, NULL, NULL, %L)', 'For stock',
  '[{"product_id":"00000000-0000-0000-0000-00000000d821","qty":1},{"product_id":"00000000-0000-0000-0000-00000000d821","qty":2}]'), 'twice');
SELECT t0_fails('own products only', format('SELECT save_purchase_request(NULL, %L, NULL, NULL, NULL, %L)', 'For stock', '[{"product_id":"00000000-0000-0000-0000-00000000d823","qty":1}]'), 'choose a product');
SELECT t0_fails('not needed yesterday', format('SELECT save_purchase_request(NULL, %L, ist_today() - 1, NULL, NULL, %L)', 'For stock', '[{"product_id":"00000000-0000-0000-0000-00000000d821","qty":1}]'), 'in the past');
SELECT t0_fails('tables are written by the functions only', 'UPDATE purchase_requests SET status = ''APPROVED''', 'permission denied');
SELECT t0_fails('lines too', 'UPDATE purchase_request_lines SET approved_qty = 999', 'permission denied');
SELECT t0_is('checklist: one to decide', (SELECT pending::text FROM rpt_daily_checklist() WHERE item = 'PURCHASE_REQUESTS'), '1');

-- ── decide ──
SELECT t0_fails('the raiser cannot approve', format('SELECT t0_ok(%L)', current_setting('t.r1')), 'Only a Super Admin or Branch Admin');
SELECT t0_fails('no order before approval', format('SELECT t0_po(%L, %L, 10, %L)', 'PQ-0', :P1, t0_line(current_setting('t.r1')::uuid, :P1)), 'not approved');
SELECT set_config('t.old', (SELECT jsonb_object_agg(id, qty)::text FROM purchase_request_lines WHERE request_id = current_setting('t.r1')::uuid), false);
SELECT t0_req(120, 20, current_setting('t.r1')::uuid);
SELECT set_config('request.jwt.claim.sub', :UA, false);
SELECT t0_fails('someone else cannot change it', format('SELECT t0_req(1, 0, %L)', current_setting('t.r1')), 'Only the person who raised');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t0_fails('an outdated version is not approved', format('SELECT decide_purchase_request(%L, true, %L)', current_setting('t.r1'), current_setting('t.old')), 'was changed after you opened it');
SELECT t0_fails('all zero is a rejection', format('SELECT t0_ok(%L, 0)', current_setting('t.r1')), 'reject the request instead');
SELECT t0_fails('rejecting needs a reason', format('SELECT decide_purchase_request(%L, false, NULL, NULL)', current_setting('t.r1')), 'why the request is rejected');
SELECT decide_purchase_request(current_setting('t.r1')::uuid, false, NULL, 'Too much urea');
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t0_req(100, 20, current_setting('t.r1')::uuid);
SELECT t0_is('corrected: waits again, old decision gone', (SELECT status || COALESCE(decision_note, '') FROM purchase_requests WHERE id = current_setting('t.r1')::uuid), 'PENDING');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT decide_purchase_request(current_setting('t.r1')::uuid, true, jsonb_build_object(t0_line(current_setting('t.r1')::uuid, :P1), 80, t0_line(current_setting('t.r1')::uuid, :P2), 0), 'Less for now');
SELECT t0_fails('decided once', format('SELECT t0_ok(%L)', current_setting('t.r1')), 'already approved');
SELECT t0_is('list for the screen', (SELECT status || '/' || supplier_name || '/' || created_by_name || '/' || decided_by_name || '/' || (lines->0->>'approved_qty')::numeric::int || '/' || (lines->0->>'remaining_qty')::numeric::int
  FROM rpt_purchase_requests(current_setting('t.r1')::uuid)), 'APPROVED/Request Supplier/PQ Stock/PQ Owner/80/80');
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t0_fails('approved: no more changes', format('SELECT t0_req(500, 0, %L)', current_setting('t.r1')), 'no longer be changed');
SELECT t0_is('checklist: none to decide, one to order', (SELECT string_agg(pending::text, ',' ORDER BY item) FROM rpt_daily_checklist() WHERE item IN ('PURCHASE_REQUESTS', 'REQUESTS_TO_ORDER')), '0,1');

-- ── orders ──
SELECT t0_po('PQ-1', :P1, 50, t0_line(current_setting('t.r1')::uuid, :P1));
SELECT t0_po('PQ-2', :P1, 40, t0_line(current_setting('t.r1')::uuid, :P1));
SELECT t0_po('PQ-3', :P1, 5, NULL);
SELECT t0_po('PQ-4', :P2, 5, t0_line(current_setting('t.r1')::uuid, :P2));
SELECT t0_po('PQ-5', :P1, 5, t0_line(current_setting('t.r1')::uuid, :P1), 'TON');
SELECT t0_send('PQ-1');
SELECT t0_fails('over the approved quantity', 'SELECT t0_send(''PQ-2'')', '80 BAG of PQ Urea approved, 50 already ordered - this order asks for 40');
SELECT t0_fails('without a request', 'SELECT t0_send(''PQ-3'')', 'No approved purchase request for PQ Urea');
SELECT t0_fails('a product not approved', 'SELECT t0_send(''PQ-4'')', '0 BAG of PQ Seed approved');
SELECT t0_fails('another unit', 'SELECT t0_send(''PQ-5'')', 'use the same unit');
SELECT t0_fails('no way round by another status', 'UPDATE purchase_orders SET status = ''ACKNOWLEDGED'' WHERE po_number = ''PQ-3''', 'No approved purchase request');
SELECT t0_fails('nor by closing', 'UPDATE purchase_orders SET status = ''CLOSED'' WHERE po_number = ''PQ-3''', 'No approved purchase request');
SELECT t0_fails('nor by starting as sent', format('INSERT INTO purchase_orders(tenant_id, organisation_id, po_number, supplier_id, status) VALUES (%L, %L, %L, %L, %L)', :T, :O, 'PQ-9', :SUP, 'SENT'), 'starts as a draft');
SELECT t0_fails('a sent order keeps its lines', 'UPDATE purchase_order_lines SET ordered_qty = 500 WHERE po_id = (SELECT id FROM purchase_orders WHERE po_number = ''PQ-1'')', 'already sent');
SELECT t0_fails('and gets no new ones', format('INSERT INTO purchase_order_lines(po_id, tenant_id, line_no, product_id, ordered_qty, unit_of_measure, unit_price) SELECT id, tenant_id, 2, %L, 1, %L, 1 FROM purchase_orders WHERE po_number = %L', :P2, 'BAG', 'PQ-1'), 'already sent');
SELECT t0_fails('nor goes back to draft', 'UPDATE purchase_orders SET status = ''DRAFT'' WHERE po_number = ''PQ-1''', 'already sent');
SELECT t0_fails('a line names its own product''s request', format('SELECT t0_po(%L, %L, 1, %L)', 'PQ-8', :P2, t0_line(current_setting('t.r1')::uuid, :P1)), 'another product');
UPDATE purchase_orders SET request_waived_by = :UK, request_waived_reason = 'I say so' WHERE po_number = 'PQ-3';
SELECT t0_is('a user cannot write the waiver', (SELECT COALESCE(request_waived_reason, 'none') FROM purchase_orders WHERE po_number = 'PQ-3'), 'none');
SELECT t0_fails('stock manager cannot send without a request', 'SELECT send_po_without_request((SELECT id FROM purchase_orders WHERE po_number = ''PQ-3''), ''Urgent, farmers waiting'')', 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t0_fails('an admin needs a reason', 'SELECT send_po_without_request((SELECT id FROM purchase_orders WHERE po_number = ''PQ-3''), ''urgent'')', 'at least 10');
SELECT t0_fails('even an admin: not by the plain button', 'SELECT t0_send(''PQ-3'')', 'No approved purchase request');
SELECT send_po_without_request((SELECT id FROM purchase_orders WHERE po_number = 'PQ-3'), 'Urgent, farmers waiting');
SELECT t0_is('sent, with who and why', (SELECT status || '/' || request_waived_reason || '/' || (request_waived_by = :U)::text FROM purchase_orders WHERE po_number = 'PQ-3'), 'SENT/Urgent, farmers waiting/true');
-- cancelling gives the quantity back; cancelled stays cancelled
UPDATE purchase_orders SET status = 'CANCELLED' WHERE po_number IN ('PQ-1', 'PQ-4', 'PQ-5');
SELECT t0_send('PQ-2');
SELECT t0_is('40 of 80 ordered', (SELECT trim_scale(ordered_qty) || '/' || trim_scale(remaining_qty) FROM vw_purchase_request_lines WHERE id = t0_line(current_setting('t.r1')::uuid, :P1)), '40/40');
SELECT t0_fails('a cancelled order is not reopened', 'SELECT t0_send(''PQ-1'')', 'is cancelled');
UPDATE purchase_orders SET status = 'ACKNOWLEDGED' WHERE po_number = 'PQ-2';

-- ── close ──
SELECT set_config('request.jwt.claim.sub', :UA, false);
SELECT t0_fails('only the raiser or an admin closes', format('SELECT close_purchase_request(%L, %L)', current_setting('t.r1'), 'enough stock'), 'Only the person who raised');
SELECT set_config('request.jwt.claim.sub', :UK, false);
SELECT t0_po('PQ-6', :P1, 5, t0_line(current_setting('t.r1')::uuid, :P1));
SELECT t0_is('part ordered: closed', (SELECT (close_purchase_request(current_setting('t.r1')::uuid, 'enough stock')).status), 'CLOSED');
SELECT t0_fails('its drafts are not sent any more', 'SELECT t0_send(''PQ-6'')', 'is closed');
SELECT t0_is('nothing ordered: cancelled', (SELECT (close_purchase_request(t0_req(5, 0), 'not needed')).status), 'CANCELLED');
SELECT t0_is('checklist is clear', (SELECT string_agg(pending::text, ',') FROM rpt_daily_checklist() WHERE item IN ('PURCHASE_REQUESTS', 'REQUESTS_TO_ORDER')), '0,0');

-- ── others ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
CREATE TEMP TABLE lst AS SELECT rpt_purchase_orders() AS j;      -- the list, page by page (migration 096)
SELECT t0_is('list: total, open, drafts, value', (SELECT concat_ws(' ', j->>'total', j->'counts'->>'OPEN', COALESCE(j->'counts'->>'DRAFT', '0'), j->'totals'->>'value', j->'totals'->>'open') FROM lst),
  (SELECT concat_ws(' ', count(*), count(*) FILTER (WHERE status IN ('SENT', 'ACKNOWLEDGED', 'PARTIALLY_RECEIVED')), count(*) FILTER (WHERE status = 'DRAFT'),
     sum(total_amount) FILTER (WHERE status <> 'CANCELLED'), sum(total_amount) FILTER (WHERE status IN ('SENT', 'ACKNOWLEDGED', 'PARTIALLY_RECEIVED'))) FROM purchase_orders WHERE is_active));
SELECT t0_is('list: orders of one request', rpt_purchase_orders(p_q => (SELECT request_number FROM purchase_requests WHERE id = current_setting('t.r1')::uuid))->>'total',
  (SELECT count(DISTINCT l.po_id)::text FROM purchase_order_lines l JOIN purchase_request_lines r ON r.id = l.request_line_id WHERE r.request_id = current_setting('t.r1')::uuid));
SELECT t0_is('list: pages of one hold every order once', (SELECT count(DISTINCT x->>'id')::text FROM lst, generate_series(1, (j->>'total')::int) g,
  LATERAL jsonb_array_elements(rpt_purchase_orders(p_page => g, p_size => 1)->'rows') x), (SELECT j->>'total' FROM lst));
SELECT t0_is('viewer reads', (SELECT count(*)::text FROM rpt_purchase_requests()), '2');
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t0_is('another company sees nothing', (SELECT count(*)::text FROM rpt_purchase_requests()) || (SELECT count(*) FROM purchase_requests) || (SELECT count(*) FROM vw_purchase_request_lines) || (rpt_purchase_orders()->>'total') || (rpt_purchase_invoices()->>'total'), '00000');
SELECT t0_fails('nor decides', format('SELECT decide_purchase_request(%L, false, NULL, %L)', current_setting('t.r1'), 'no way'), 'not found');
SELECT t0_fails('nor sends its orders', 'SELECT send_po_without_request((SELECT gen_random_uuid()), ''Urgent, farmers waiting'')', 'not found');

RESET ROLE;
DROP FUNCTION public.t0_is(text,text,text), public.t0_fails(text,text,text), public.t0_req(numeric,numeric,uuid), public.t0_ok(uuid,numeric), public.t0_line(uuid,uuid),
  public.t0_po(text,uuid,numeric,uuid,text), public.t0_send(text);
\echo 'e2e_purchase_requests: ALL PASSED'
