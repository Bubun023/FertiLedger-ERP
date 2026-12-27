-- ============================================================
-- Migration 085: edit / cancel / delete of memo purchases, transfers, adjustments, stock journals, challans and master data.
-- After every step: trial balance 0, batches = ledger less goods on the way, stock at cost + in transit = account 1020, 2005 = memos without an invoice.
-- UUID prefix e85.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000e850001'''
\set O   '''00000000-0000-0000-0000-00000e850002'''
\set U   '''00000000-0000-0000-0000-00000e850011'''
\set US  '''00000000-0000-0000-0000-00000e850012'''
\set UV  '''00000000-0000-0000-0000-00000e850013'''
\set L   '''00000000-0000-0000-0000-00000e850021'''
\set L2  '''00000000-0000-0000-0000-00000e850022'''
\set P   '''00000000-0000-0000-0000-00000e850031'''
\set Q   '''00000000-0000-0000-0000-00000e850032'''
\set X   '''00000000-0000-0000-0000-00000e850033'''
\set Y   '''00000000-0000-0000-0000-00000e850034'''
\set SUP '''00000000-0000-0000-0000-00000e850041'''
\set PX  '''00000000-0000-0000-0000-00000e850042'''
\set F   '''00000000-0000-0000-0000-00000e850043'''
\set M1  '''00000000-0000-0000-0000-00000e850051'''
\set M2  '''00000000-0000-0000-0000-00000e850052'''
\set TR  '''00000000-0000-0000-0000-00000e850061'''
\set TR2 '''00000000-0000-0000-0000-00000e850062'''
\set DC  '''00000000-0000-0000-0000-00000e850071'''

CREATE FUNCTION public.t85_eq(label text, got numeric, want numeric) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t85_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t85_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM; END;
  RAISE EXCEPTION 'FAIL [%]: expected "%", but it succeeded', label, expect; END $$;
CREATE FUNCTION public.t85_bal(code text) RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(l.debit_amount - l.credit_amount), 0) FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED'
    JOIN chart_of_accounts a ON a.id = l.account_id WHERE a.account_code = code AND a.tenant_id = public.get_tenant_id() $$;
/** items of a document with some values of one line replaced */
CREATE FUNCTION public.t85_lines(tab text, fk text, id uuid, no int DEFAULT 0, chg jsonb DEFAULT '{}') RETURNS jsonb LANGUAGE plpgsql STABLE AS $$ DECLARE j jsonb; BEGIN
  EXECUTE format('SELECT jsonb_agg(to_jsonb(l) || CASE WHEN line_no = $2 THEN $3 ELSE ''{}'' END ORDER BY line_no) FROM %I l WHERE %I = $1', tab, fk) INTO j USING id, no, chg; RETURN j; END $$;
CREATE FUNCTION public.t85_at(p uuid, l uuid) RETURNS numeric LANGUAGE sql STABLE AS $$ SELECT COALESCE(SUM(balance_qty), 0) FROM stock_balance WHERE product_id = p AND location_id = l $$;
CREATE FUNCTION public.t85_books(label text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE t uuid := public.get_tenant_id(); x numeric; y numeric; r record; BEGIN
  SELECT SUM(l.debit_amount - l.credit_amount) INTO x FROM journal_voucher_lines l JOIN journal_vouchers v ON v.id = l.voucher_id AND v.status = 'POSTED' WHERE v.tenant_id = t;
  IF COALESCE(x, 0) <> 0 THEN RAISE EXCEPTION 'FAIL [%]: trial balance %', label, x; END IF;
  SELECT b.batch_number, b.current_qty, COALESCE((SELECT SUM(balance_qty) FROM stock_balance s WHERE s.batch_id = b.id), 0) AS q INTO r FROM batch_register b
   WHERE b.tenant_id = t AND b.current_qty <> COALESCE((SELECT SUM(balance_qty) FROM stock_balance s WHERE s.batch_id = b.id), 0) LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'FAIL [%]: batch % says %, the locations %', label, r.batch_number, r.current_qty, r.q; END IF;
  IF EXISTS (SELECT 1 FROM stock_balance WHERE tenant_id = t AND balance_qty < 0) THEN RAISE EXCEPTION 'FAIL [%]: negative stock', label; END IF;
  SELECT COALESCE(SUM(current_qty * landing_cost_per_unit), 0) + COALESCE((SELECT SUM(i.dispatched_qty * i.unit_cost) FROM stock_transfer_items i JOIN stock_transfers h ON h.id = i.transfer_id AND h.status = 'IN_TRANSIT' WHERE h.tenant_id = t), 0)
    INTO x FROM batch_register WHERE tenant_id = t; y := t85_bal('1020');
  IF round(x, 2) <> y THEN RAISE EXCEPTION 'FAIL [%]: stock at cost % but account 1020 %', label, x, y; END IF;
  SELECT COALESCE(SUM(pending_value), 0) INTO x FROM vw_memo_pending; y := -t85_bal('2005');
  IF x <> y THEN RAISE EXCEPTION 'FAIL [%]: memos pending % but account 2005 %', label, x, y; END IF;
  RAISE NOTICE 'ok   books agree: %', label; END $$;
DO $$ DECLARE f text; BEGIN FOR f IN SELECT oid::regprocedure::text FROM pg_proc WHERE proname LIKE 't85\_%' LOOP EXECUTE 'GRANT EXECUTE ON FUNCTION ' || f || ' TO authenticated'; END LOOP; END $$;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'er-2', 'Entry Rights Stock');
SELECT onboard_tenant(:T, 'Entry Rights Stock');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@es.test'), (:US, 's@es.test'), (:UV, 'v@es.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'ES Admin'), (:US, :T, 'ES Stock'), (:UV, :T, 'ES Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Entry Rights Stock Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, u.id, r.id, :O FROM (VALUES (:U::uuid, 'SUPER_ADMIN'), (:US::uuid, 'STOCK_MANAGER'), (:UV::uuid, 'VIEWER')) u(id, n) JOIN roles r ON r.tenant_id = :T AND r.name = u.n;
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group, is_control_account, control_type)
SELECT :T, :O, c, n, t::account_type_enum, 'g', ctl IS NOT NULL, ctl::control_account_type FROM (VALUES
 ('1001','Cash','ASSET','CASH'),('1002','Bank','ASSET','BANK'),('1003','Cheques in Hand','ASSET',NULL),('1010','Debtors','ASSET','DEBTOR'),('1020','Stock','ASSET','STOCK'),
 ('2001','Creditors','LIABILITY','CREDITOR'),('2010','CGST Payable','LIABILITY','TAX'),('2011','SGST Payable','LIABILITY','TAX'),('2012','IGST Payable','LIABILITY','TAX'),('2100','Capital','EQUITY',NULL),
 ('3001','Sales Fert','INCOME',NULL),('3002','Sales Seeds','INCOME',NULL),('3003','Sales Pest','INCOME',NULL),('3020','Other Income','INCOME',NULL),
 ('4001','COGS Fert','EXPENSE',NULL),('4002','COGS Seeds','EXPENSE',NULL),('4003','COGS Pest','EXPENSE',NULL),('4030','Rent','EXPENSE',NULL),
 ('2005','GRIP','LIABILITY',NULL),('4050','Loss','EXPENSE',NULL),('4040','ITC CGST','ASSET','TAX'),('4041','ITC SGST','ASSET','TAX'),('4042','ITC IGST','ASSET','TAX')) v(c,n,t,ctl)
 WHERE NOT EXISTS (SELECT 1 FROM chart_of_accounts a WHERE a.tenant_id = :T AND a.organisation_id = :O AND a.account_code = v.c);
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'Godown', 'OWN'), (:L2, :T, :O, 'Shop', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate) VALUES (:P, :T, :O, 'Zinc', 'PESTICIDE', '3808', 'KG', 18), (:Q, :T, :O, 'Boron', 'PESTICIDE', '3808', 'KG', 18), (:X, :T, :O, 'Never used', 'PESTICIDE', '3808', 'KG', 18);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_supplier) VALUES (:SUP, :T, :O, 'Zinc Works', 'SUPPLIER', true), (:PX, :T, :O, 'Typed twice', 'CUSTOMER', false);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── memo purchase ──
INSERT INTO memo_purchases(id, tenant_id, organisation_id, memo_no, memo_date, supplier_id, received_at_location, supplier_ref, created_by) VALUES (:M1, :T, :O, 'MEMO-T-1', CURRENT_DATE - 5, :SUP, :L, 'CH-1', :U);
INSERT INTO memo_purchase_lines(tenant_id, memo_id, line_no, product_id, qty, unit_of_measure, rate) VALUES (:T, :M1, 1, :P, 90, 'KG', 10);
SELECT amend_entry('memo_purchases', :M1, '{}', t85_lines('memo_purchase_lines', 'memo_id', :M1, 1, '{"qty":100}'));
SELECT t85_eq('a draft memo is changed in place', (SELECT qty FROM memo_purchase_lines WHERE memo_id = :M1), 100);
SELECT t85_eq('no stock yet', t85_at(:P, :L), 0);
SELECT post_memo_purchase(:M1);
CREATE TEMP TABLE b1 AS SELECT batch_id FROM memo_purchase_lines WHERE memo_id = :M1;
SELECT t85_fails('a posted memo needs a reason', format('SELECT amend_entry(''memo_purchases'', %L, ''{}'', t85_lines(''memo_purchase_lines'', ''memo_id'', %L, 1, ''{"qty":120}''))', :M1, :M1), 'reason');
SELECT amend_entry('memo_purchases', :M1, '{"supplier_ref":"CH-1A"}', t85_lines('memo_purchase_lines', 'memo_id', :M1, 1, '{"qty":120,"rate":11}') || jsonb_build_array(jsonb_build_object('product_id', :Q, 'qty', 10, 'unit_of_measure', 'KG', 'rate', 5)), 'counted again');
SELECT t85_books('memo corrected'); SELECT t85_eq('stock follows', t85_at(:P, :L), 120); SELECT t85_eq('the new item too', t85_at(:Q, :L), 10); SELECT t85_eq('value', t85_bal('1020'), 1370);
SELECT t85_eq('same batch', (SELECT count(*) FROM memo_purchase_lines l JOIN b1 USING (batch_id) WHERE memo_id = :M1), 1);
SELECT t85_is('same number, posted', (SELECT memo_no || status || supplier_ref FROM memo_purchases WHERE id = :M1), 'MEMO-T-1POSTEDCH-1A');
SELECT amend_entry('memo_purchases', :M1, '{}', (SELECT jsonb_agg(to_jsonb(l)) FROM memo_purchase_lines l WHERE memo_id = :M1 AND line_no = 1), 'Boron did not come');
SELECT t85_books('item removed'); SELECT t85_eq('its batch is gone', (SELECT count(*) FROM batch_register WHERE product_id = :Q), 0);
SELECT t85_eq('one audit entry per correction', (SELECT count(*) FROM audit_logs WHERE record_id = :M1 AND kind = 'EDITED' AND reason = 'Boron did not come'), 1);

-- ── transfer ──
INSERT INTO stock_transfers(id, tenant_id, organisation_id, transfer_no, transfer_date, source_location_id, destination_location_id, created_by) VALUES (:TR, :T, :O, 'TR-1', CURRENT_DATE - 3, :L, :L2, :U);
INSERT INTO stock_transfer_items(tenant_id, transfer_id, product_id, source_batch_id, unit_of_measure, requested_qty) SELECT :T, :TR, :P, batch_id, 'KG', 40 FROM b1;
SELECT t85_eq('items are numbered', (SELECT line_no FROM stock_transfer_items WHERE transfer_id = :TR), 1);
SELECT rpc_dispatch_stock_transfer(:T, :TR, :U);
SELECT t85_books('dispatched');
SELECT amend_entry('stock_transfers', :TR, '{}', t85_lines('stock_transfer_items', 'transfer_id', :TR, 1, '{"requested_qty":50,"damaged_qty":9}'), 'fifty were loaded');
SELECT t85_books('changed on the way'); SELECT t85_eq('left', t85_at(:P, :L), 70); SELECT t85_eq('not arrived', t85_at(:P, :L2), 0);
SELECT t85_eq('damage cannot be entered before the receipt', (SELECT damaged_qty FROM stock_transfer_items WHERE transfer_id = :TR), 0);
-- goods on the way stay out of the batch when the memo is corrected (084 counted them back in)
SELECT amend_entry('memo_purchases', :M1, '{}', t85_lines('memo_purchase_lines', 'memo_id', :M1, 1, '{"qty":130}'), 'ten more');
SELECT t85_books('memo corrected with goods on the way'); SELECT t85_eq('batch on hand', (SELECT current_qty FROM batch_register JOIN b1 ON b1.batch_id = id), 80);
SELECT t85_fails('its rate is fixed now', format('SELECT amend_entry(''memo_purchases'', %L, ''{}'', t85_lines(''memo_purchase_lines'', ''memo_id'', %L, 1, ''{"rate":12}''), ''wrong rate'')', :M1, :M1), 'rate cannot change');
SELECT t85_fails('nor less than what moved on', format('SELECT amend_entry(''memo_purchases'', %L, ''{}'', t85_lines(''memo_purchase_lines'', ''memo_id'', %L, 1, ''{"qty":45}''), ''fewer came'')', :M1, :M1), 'sold or moved on');
SELECT t85_fails('nor dated after the transfer', format('SELECT amend_entry(''memo_purchases'', %L, jsonb_build_object(''memo_date'', CURRENT_DATE - 1), t85_lines(''memo_purchase_lines'', ''memo_id'', %L), ''wrong date'')', :M1, :M1), 'cannot be dated later');
SELECT t85_fails('nor cancelled', format('SELECT cancel_entry(''memo_purchases'', %L, ''not ours'')', :M1), 'sold or moved on');

SELECT receive_stock_transfer(:TR, (SELECT jsonb_agg(jsonb_build_object('item_id', id, 'received', 47, 'damaged', 2)) FROM stock_transfer_items WHERE transfer_id = :TR));
SELECT t85_books('received'); SELECT t85_eq('loss booked', t85_bal('4050'), 33);
SELECT amend_entry('stock_transfers', :TR, '{}', t85_lines('stock_transfer_items', 'transfer_id', :TR, 1, '{"requested_qty":30,"damaged_qty":1,"shortage_qty":0}'), 'thirty, one bag torn');
SELECT t85_books('received transfer corrected'); SELECT t85_eq('at the shop', t85_at(:P, :L2), 29); SELECT t85_eq('at the godown', t85_at(:P, :L), 100); SELECT t85_eq('loss follows', t85_bal('4050'), 11);
SELECT t85_is('still received', (SELECT status::text FROM stock_transfers WHERE id = :TR), 'RECEIVED');
SELECT t85_eq('received quantity', (SELECT received_qty FROM stock_transfer_items WHERE transfer_id = :TR), 29);
SELECT t85_fails('damaged more than sent', format('SELECT amend_entry(''stock_transfers'', %L, ''{}'', t85_lines(''stock_transfer_items'', ''transfer_id'', %L, 1, ''{"damaged_qty":31}''), ''all torn'')', :TR, :TR), 'more than the quantity sent');
SELECT amend_entry('stock_transfers', :TR, '{"vehicle_no":"WB-1"}', t85_lines('stock_transfer_items', 'transfer_id', :TR), 'lorry number');
SELECT t85_eq('a lorry number moves nothing', (SELECT count(*) FROM stock_ledger WHERE source_document_id = :TR), 3);
SELECT t85_fails('more than there is', format('SELECT amend_entry(''stock_transfers'', %L, ''{}'', t85_lines(''stock_transfer_items'', ''transfer_id'', %L, 1, ''{"requested_qty":500}''), ''typing'')', :TR, :TR), 'Insufficient stock');

-- ── adjustment ──
SELECT post_stock_adjustment(:O, NULL, CURRENT_DATE, :P, (SELECT batch_id FROM b1), :L2, 'DAMAGE', -5, 'wet');
CREATE TEMP TABLE a1 AS SELECT id, adjustment_no FROM stock_adjustments;
SELECT t85_books('adjusted'); SELECT t85_eq('shop', t85_at(:P, :L2), 24);
SELECT t85_fails('goods used at the shop: the transfer stays', format('SELECT cancel_entry(''stock_transfers'', %L, ''never sent'')', :TR), 'no longer at');
SELECT amend_entry('stock_adjustments', (SELECT id FROM a1), '{"qty_adjustment":-8,"reason":"THEFT"}', NULL, 'eight, stolen');
SELECT t85_books('adjustment corrected'); SELECT t85_eq('shop', t85_at(:P, :L2), 21); SELECT t85_eq('loss', t85_bal('4050'), 99);
SELECT t85_is('same number', (SELECT s.adjustment_no || s.status || s.qty_before::int || '/' || s.qty_after::int FROM stock_adjustments s JOIN a1 USING (id)), (SELECT adjustment_no || 'POSTED29/21' FROM a1));
SELECT amend_entry('stock_adjustments', (SELECT id FROM a1), '{"qty_adjustment":3}', NULL, 'found three more');
SELECT t85_books('now an increase'); SELECT t85_eq('shop', t85_at(:P, :L2), 32);
SELECT cancel_entry('stock_adjustments', (SELECT id FROM a1), 'not a real count');
SELECT t85_books('adjustment cancelled'); SELECT t85_eq('shop', t85_at(:P, :L2), 29);
SELECT t85_fails('cancelled once', format('SELECT cancel_entry(''stock_adjustments'', %L, ''once more'')', (SELECT id FROM a1)), 'already cancelled');
SELECT t85_fails('nobody types an adjustment into the table', format('INSERT INTO stock_adjustments(tenant_id, organisation_id, adjustment_no, product_id, location_id, qty_adjustment, qty_after, unit_of_measure) VALUES (%L, %L, ''X'', %L, %L, 1, 1, ''KG'')', :T, :O, :P, :L), 'permission denied');
SELECT cancel_entry('stock_transfers', :TR, 'never sent');
SELECT t85_books('transfer cancelled'); SELECT t85_eq('all back', t85_at(:P, :L), 130); SELECT t85_eq('loss undone', t85_bal('4050'), 0);

-- ── stock journal ──
SELECT post_stock_journal(:O, CURRENT_DATE, :L, 'Zinc billed as Boron', (SELECT jsonb_build_array(jsonb_build_object('batch_id', batch_id, 'qty', 10)) FROM b1), jsonb_build_array(jsonb_build_object('product_id', :Q, 'qty', 11)));
CREATE TEMP TABLE j1 AS SELECT id, journal_no, (SELECT batch_id FROM stock_journal_lines l WHERE l.journal_id = j.id AND direction = 'IN') AS batch FROM stock_journals j;
SELECT t85_books('journal'); SELECT t85_is('automatic batch number', (SELECT batch_number FROM batch_register WHERE id = (SELECT batch FROM j1)), (SELECT journal_no || '-L1' FROM j1));
-- the incoming batch is the journal's own: naming another batch or direction for that line changes nothing
SELECT amend_entry('stock_journals', (SELECT id FROM j1), '{}', jsonb_build_array(t85_lines('stock_journal_lines', 'journal_id', (SELECT id FROM j1))->0 || '{"qty":20}',
  t85_lines('stock_journal_lines', 'journal_id', (SELECT id FROM j1))->1 || jsonb_build_object('qty', 40, 'batch_id', (SELECT batch_id FROM b1), 'direction', 'OUT')), 'twenty went out');
SELECT t85_books('journal corrected'); SELECT t85_eq('out', t85_at(:P, :L), 110); SELECT t85_eq('in', t85_at(:Q, :L), 40);
SELECT t85_eq('value carried', (SELECT landing_cost_per_unit FROM batch_register WHERE id = (SELECT batch FROM j1)), 5.5);
SELECT post_stock_adjustment(:O, NULL, CURRENT_DATE, :Q, (SELECT batch FROM j1), :L, 'SAMPLE', -1, NULL);
SELECT t85_fails('incoming goods moved: the value stays', format('SELECT amend_entry(''stock_journals'', %L, ''{}'', t85_lines(''stock_journal_lines'', ''journal_id'', %L, 1, ''{"qty":30}''), ''thirty'')', (SELECT id FROM j1), (SELECT id FROM j1)), 'rate cannot change');
SELECT t85_fails('and it cannot be cancelled', format('SELECT cancel_entry(''stock_journals'', %L, ''wrong one'')', (SELECT id FROM j1)), 'sold or moved on');
SELECT amend_entry('stock_journals', (SELECT id FROM j1), '{"reason":"Billed under the other name"}', t85_lines('stock_journal_lines', 'journal_id', (SELECT id FROM j1)), 'better wording');
SELECT cancel_entry('stock_adjustments', (SELECT id FROM stock_adjustments WHERE product_id = :Q), 'no sample given');
SELECT cancel_entry('stock_journals', (SELECT id FROM j1), 'wrong one');
SELECT t85_books('journal cancelled'); SELECT t85_eq('Zinc back', t85_at(:P, :L), 130); SELECT t85_eq('Boron gone', t85_at(:Q, :L), 0);

-- ── an approved transfer goes back to draft; a draft can be deleted ──
INSERT INTO stock_transfers(id, tenant_id, organisation_id, transfer_no, source_location_id, destination_location_id, created_by) VALUES (:TR2, :T, :O, 'TR-2', :L, :L2, :U);
INSERT INTO stock_transfer_items(tenant_id, transfer_id, product_id, source_batch_id, unit_of_measure, requested_qty) SELECT :T, :TR2, :P, batch_id, 'KG', 5 FROM b1;
SELECT approve_stock_transfer(:TR2);
SELECT amend_entry('stock_transfers', :TR2, '{}', t85_lines('stock_transfer_items', 'transfer_id', :TR2, 1, '{"requested_qty":6}'), 'six bags');
SELECT t85_is('approved again after a change', (SELECT status::text FROM stock_transfers WHERE id = :TR2), 'DRAFT');
SELECT delete_entry('stock_transfers', :TR2);
SELECT t85_eq('deleted', (SELECT count(*) FROM stock_transfers WHERE id = :TR2), 0);
SELECT t85_fails('a posted one is not deleted', format('SELECT delete_entry(''memo_purchases'', %L)', :M1), 'only a draft');

-- ── challan ──
INSERT INTO delivery_challans(id, tenant_id, organisation_id, challan_number, purpose, status, from_location, party_name, total_qty, created_by) VALUES (:DC, :T, :O, 'DC-1', 'OTHER_PERMITTED', 'DISPATCHED', :L, 'Somebody', 5, :U);
INSERT INTO delivery_challan_items(tenant_id, challan_id, product_id, batch_id, unit_of_measure, qty) SELECT :T, :DC, :P, batch_id, 'KG', 5 FROM b1;
SELECT amend_entry('delivery_challans', :DC, '{"total_qty":7,"consignee_name":"Somebody else"}', t85_lines('delivery_challan_items', 'challan_id', :DC, 1, '{"qty":7}'), 'seven bags');
SELECT t85_is('challan corrected, no stock moved', (SELECT status || '/' || total_qty::int || '/' || consignee_name FROM delivery_challans WHERE id = :DC), 'DISPATCHED/7/Somebody else');
SELECT cancel_entry('delivery_challans', :DC, 'lorry did not go'); SELECT t85_books('challan');

-- ── rights ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t85_is('staff start without rights', (SELECT string_agg(DISTINCT v::text, ' ') FROM jsonb_each(my_entry_rights()) e(k, v)), '{"edit": false, "cancel": false, "delete": false}');
SELECT t85_fails('no right to cancel a memo', format('SELECT cancel_entry(''memo_purchases'', %L, ''my mistake'')', :M1), 'do not have the right');
SELECT t85_fails('no right to change a product', format('UPDATE products SET mrp = 5 WHERE id = %L', :P), 'do not have the right');
SELECT t85_fails('no right to archive', format('UPDATE products SET is_active = false WHERE id = %L', :P), 'do not have the right');
SELECT t85_fails('nor through the LOA form', format('SELECT save_party_loas(%L, false, NULL)', :PX), 'do not have the right');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, created_by) VALUES (:Y, :T, :O, 'New by staff', 'PESTICIDE', '3808', 'KG', 18, :US);
UPDATE products SET mrp = 5 WHERE id = :Y;
SELECT t85_eq('what somebody has just added can be finished', (SELECT mrp FROM products WHERE id = :Y), 5);
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT save_entry_rights(:US, '{"memo_purchases":{"edit":true},"products":{"edit":true,"cancel":true}}');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT amend_entry('memo_purchases', :M1, '{"narration":"by lorry"}', t85_lines('memo_purchase_lines', 'memo_id', :M1), 'remark');
UPDATE products SET mrp = 6 WHERE id = :P;
SELECT cancel_entry('products', :P, 'no longer sold');
SELECT t85_is('archived', (SELECT is_active::text FROM products WHERE id = :P), 'false');
SELECT restore_entry('products', :P); SELECT t85_is('in use again', (SELECT is_active::text FROM products WHERE id = :P), 'true');
SELECT t85_fails('archive is not delete', format('SELECT delete_entry(''products'', %L)', :X), 'do not have the right');
SELECT t85_fails('archive is not edit elsewhere', format('SELECT cancel_entry(''parties'', %L, ''duplicate'')', :PX), 'do not have the right');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t85_fails('a viewer changes nothing', format('SELECT cancel_entry(''products'', %L, ''go away'')', :X), 'do not have the right');

-- ── master data: delete only what was never used ──
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t85_fails('a used product stays', format('SELECT delete_entry(''products'', %L)', :P), 'already used (batch register');
SELECT t85_fails('a used supplier stays', format('SELECT delete_entry(''parties'', %L)', :SUP), 'Archive it instead');
SELECT t85_fails('a used location stays', format('SELECT delete_entry(''locations'', %L)', :L), 'Archive it instead');
SELECT t85_is('an unused product goes', delete_entry('products', :X, 'typed by mistake'), 'Never used');
SELECT t85_is('the Audit Log keeps it', (SELECT record_label || '/' || reason FROM audit_logs WHERE record_id = :X AND kind = 'DELETED'), 'Never used/typed by mistake');
UPDATE parties SET phone = '9000000001', mfms_id = '654321' WHERE id = :PX;
SELECT save_party_loas(:PX, true, '[{"type":"FERTILIZER","number":"F09999","issue_date":"2025-01-01","expiry_date":"2030-01-01"}]');
SELECT delete_entry('parties', :PX, 'typed twice');
SELECT t85_eq('party and its LOA are gone', (SELECT count(*) FROM parties WHERE id = :PX) + (SELECT count(*) FROM licences WHERE licence_number = 'F09999'), 0);
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, farmer_code, created_by) VALUES (:F, :T, :O, 'Ram', 'Das', 'FRM-X', :U);
SELECT record_farmer_consent(:F, 'KYC_IDENTITY', p_mode => 'WRITTEN', p_date => CURRENT_DATE, p_document_ref => 'FORM-1');
SELECT delete_entry('farmers', :F, 'typed twice');
SELECT t85_eq('farmer gone', (SELECT count(*) FROM farmers WHERE id = :F), 0);
SELECT t85_eq('the KYC log stays', (SELECT count(*) FROM kyc_access_log WHERE purpose LIKE '%deleted farmer Ram Das%'), 1);
SELECT t85_fails('master data is not corrected through amend_entry', format('SELECT amend_entry(''products'', %L, ''{}'', NULL)', :P), 'cannot be edited');

-- ── a locked month ──
RESET ROLE;
INSERT INTO period_locks(tenant_id, organisation_id, lock_type, period_from, period_to, is_locked) VALUES (:T, :O, 'FINANCIAL', CURRENT_DATE - 6, CURRENT_DATE - 2, true);
SET ROLE authenticated;
SELECT t85_fails('locked: no change', format('SELECT amend_entry(''memo_purchases'', %L, ''{}'', t85_lines(''memo_purchase_lines'', ''memo_id'', %L, 1, ''{"qty":131}''), ''one more'')', :M1, :M1), 'locked');
SELECT t85_fails('locked: no cancelling', format('SELECT cancel_entry(''memo_purchases'', %L, ''not ours'')', :M1), 'locked');
RESET ROLE; UPDATE period_locks SET is_locked = false WHERE tenant_id = :T; SET ROLE authenticated;
SELECT cancel_entry('memo_purchases', :M1, 'not ours');
SELECT t85_books('memo cancelled'); SELECT t85_eq('nothing left', t85_bal('1020'), 0); SELECT t85_eq('no Zinc', t85_at(:P, :L), 0);
RESET ROLE;
