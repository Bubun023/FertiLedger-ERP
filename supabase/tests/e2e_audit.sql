-- ============================================================
-- Migration 082: who created / edited / deleted / cancelled what, when, with old and new values.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000ca01'''
\set T2  '''00000000-0000-0000-0000-00000000ca21'''
\set U   '''00000000-0000-0000-0000-00000000ca02'''
\set O   '''00000000-0000-0000-0000-00000000ca03'''
\set US  '''00000000-0000-0000-0000-00000000ca04'''
\set UB  '''00000000-0000-0000-0000-00000000ca05'''
\set C   '''00000000-0000-0000-0000-00000000ca07'''
\set P1  '''00000000-0000-0000-0000-00000000ca08'''
\set P2  '''00000000-0000-0000-0000-00000000ca09'''
\set S1  '''00000000-0000-0000-0000-00000000ca11'''
\set F   '''00000000-0000-0000-0000-00000000ca12'''

CREATE OR REPLACE FUNCTION public.ta_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE OR REPLACE FUNCTION public.ta_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: it succeeded', label; END $$;
-- newest entry of a record as "kind|user|role|label|reason"
CREATE OR REPLACE FUNCTION public.ta_last(rec uuid) RETURNS text LANGUAGE sql AS $$
  SELECT concat_ws('|', e->>'kind', e->>'user_name', e->>'user_role', e->>'record_label', COALESCE(e->>'reason', '-')) FROM (SELECT rpt_audit_log(p_record => rec)->'rows'->0 e) x $$;
CREATE OR REPLACE FUNCTION public.ta_change(rec uuid, f text) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(c->>'old', '') || ' > ' || COALESCE(c->>'new', '') FROM jsonb_array_elements(rpt_audit_log(p_record => rec)->'rows'->0->'changes') c WHERE c->>'field' = f $$;
GRANT EXECUTE ON FUNCTION public.ta_is(text,text,text), public.ta_fails(text,text,text), public.ta_last(uuid), public.ta_change(uuid,text) TO authenticated;

INSERT INTO tenants(id, slug, name) VALUES (:T, 'au-1', 'Audit One'), (:T2, 'au-2', 'Audit Two');
SELECT onboard_tenant(:T, 'Audit One');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@au.test'), (:US, 's@au.test'), (:UB, 'b@au.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Asha Admin'), (:US, :T, 'Sujit Sales'), (:UB, :T, 'Bina Branch');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Audit Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, u.id::uuid, r.id, :O FROM (VALUES (:U, 'SUPER_ADMIN'), (:US, 'SALES_MANAGER'), (:UB, 'BRANCH_ADMIN')) u(id, role)
    JOIN roles r ON r.tenant_id = :T AND r.name = u.role;
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate) VALUES
  (:P1, :T, :O, 'Urea 45', 'FERTILIZER', '3102', 'BAG', 5), (:P2, :T, :O, 'DAP 50', 'FERTILIZER', '3105', 'BAG', 5);

-- every tenant table is recorded, except the ones left out on purpose
SELECT ta_is('tables with tenant_id that are not recorded', (
  SELECT string_agg(c.table_name, ' ' ORDER BY c.table_name) FROM information_schema.columns c
    JOIN information_schema.tables t ON t.table_schema = c.table_schema AND t.table_name = c.table_name AND t.table_type = 'BASE TABLE'
   WHERE c.table_schema = 'public' AND c.column_name = 'tenant_id'
     AND NOT EXISTS (SELECT 1 FROM pg_trigger g WHERE g.tgrelid = ('public.' || quote_ident(c.table_name))::regclass AND g.tgname = 'zz_audit')),
  'agri_recon_lines audit_logs cf_monthly_statement_lines cf_stock_register credit_excess document_series fms_import_lines gstr2b_items ifms_stock_lines invoice_series kyc_access_log party_change_log sale_challan_billing stock_ledger');

SET ROLE authenticated;
-- ── a party: created by one user, changed by another, archived ──
SELECT set_config('request.jwt.claim.sub', :US, false);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer, credit_limit) VALUES (:C, :T, :O, 'Audit Buyer', 'CUSTOMER', true, 1000);
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT ta_is('created: name and role of the person', split_part(ta_last(:C), '|', 1) || '|' || split_part(ta_last(:C), '|', 2) || '|' || split_part(ta_last(:C), '|', 3), 'CREATED|Sujit Sales|SALES_MANAGER');
SELECT ta_is('created: values are there', ta_change(:C, 'name'), ' > Audit Buyer');
UPDATE parties SET credit_limit = 5000, phone = '9800000001' WHERE id = :C;
SELECT ta_is('edited: by the admin', split_part(ta_last(:C), '|', 1) || '|' || split_part(ta_last(:C), '|', 2), 'EDITED|Asha Admin');
SELECT ta_is('edited: old and new value', ta_change(:C, 'credit_limit'), '1000.00 > 5000.00');
SELECT ta_is('edited: only what changed (credit limit, phone)', jsonb_array_length(rpt_audit_log(p_record => :C)->'rows'->0->'changes')::text, '2');
UPDATE parties SET credit_limit = 5000 WHERE id = :C;
SELECT ta_is('saving without a change is no entry', rpt_audit_log(p_record => :C)->>'total', '2');
SELECT approve_parties(ARRAY[:C]::uuid[], 'papers seen, all in order');
SELECT ta_is('approved', split_part(ta_last(:C), '|', 1), 'APPROVED');
UPDATE parties SET is_active = false, archived_at = now() WHERE id = :C;
SELECT ta_is('archived = deleted', split_part(ta_last(:C), '|', 1), 'DELETED');
UPDATE parties SET is_active = true, archived_at = NULL WHERE id = :C;
SELECT ta_is('restored', split_part(ta_last(:C), '|', 1), 'RESTORED');

-- ── an order: items sit under the order, the reason comes along ──
SELECT set_config('request.jwt.claim.sub', :US, false);
INSERT INTO sales_orders(id, tenant_id, organisation_id, order_number, order_date, customer_id, status) VALUES (:S1, :T, :O, 'AU-SO-1', ist_today(), :C, 'DRAFT');
INSERT INTO sales_order_lines(tenant_id, so_id, line_no, product_id, ordered_qty, unit_price, unit_of_measure)
  VALUES (:T, :S1, 1, :P1, 10, 100, 'BAG'), (:T, :S1, 2, :P2, 5, 200, 'BAG');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT ta_is('order: number and party', ta_last(:S1), 'CREATED|Sujit Sales|SALES_MANAGER|AU-SO-1 - ' || (SELECT display_name FROM parties WHERE id = :C) || '|-');
SELECT ta_is('order: one entry with 2 items', (rpt_audit_log(p_record => :S1)->>'total') || '/' || (rpt_audit_log(p_record => :S1)->'rows'->0->>'items'), '1/2');
SELECT ta_is('order: customer by name, not by id', ta_change(:S1, 'customer_id'), ' > ' || (SELECT display_name FROM parties WHERE id = :C));
SELECT ta_is('items: product names', (SELECT string_agg(e->>'record_label', ', ' ORDER BY e->>'record_label')
  FROM jsonb_array_elements(rpt_audit_log(p_group => (rpt_audit_log(p_record => :S1)->'rows'->0->>'id')::uuid)->'rows') e), 'DAP 50, Urea 45');
UPDATE sales_order_lines SET ordered_qty = 12 WHERE so_id = :S1 AND line_no = 1;
SELECT ta_is('only an item changed: the order shows as edited', split_part(ta_last(:S1), '|', 1) || (rpt_audit_log(p_record => :S1)->'rows'->0->>'items'), 'EDITED1');
UPDATE sales_orders SET status = 'CANCELLED' WHERE id = :S1;
INSERT INTO audit_logs(tenant_id, user_id, user_name, action, table_name, record_id, reason, source, created_at)
  VALUES (:T, :US, 'Somebody Else', 'CANCEL', 'sales_orders', :S1, 'customer called it off', 'app', '2020-01-01');
SELECT ta_is('cancelled: once, by whom, with the reason of the screen', ta_last(:S1), 'CANCELLED|Asha Admin|SUPER_ADMIN|AU-SO-1 - ' || (SELECT display_name FROM parties WHERE id = :C) || '|customer called it off');
SELECT ta_is('cancelled: status before and after', ta_change(:S1, 'status'), 'DRAFT > CANCELLED');
SELECT ta_is('order history = 3 entries', rpt_audit_log(p_record => :S1)->>'total', '3');

-- ── nothing secret is copied ──
RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '', false);
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, aadhaar_encrypted, aadhaar_hash, aadhaar_last4) VALUES (:F, :T, :O, 'Kamal', 'Das', 'v1:SECRETCIPHER', 'HASHVALUE', '4321');
UPDATE farmers SET aadhaar_encrypted = 'v1:OTHERCIPHER' WHERE id = :F;
INSERT INTO user_invitations(tenant_id, organisation_id, email, role_name, invited_by) VALUES (:T, :O, 'new@au.test', 'VIEWER', :U);
SELECT ta_is('no Aadhaar, cipher, hash or invitation token in the log', (SELECT count(*)::text FROM audit_logs a WHERE a.tenant_id = :T
  AND (concat(a.old_values, a.new_values) ~ '(SECRETCIPHER|OTHERCIPHER|HASHVALUE|4321)' OR concat(a.old_values, a.new_values) LIKE '%' || (SELECT invite_token FROM user_invitations WHERE email = 'new@au.test') || '%')), '0');
SELECT ta_is('but that it was changed is recorded', (SELECT a.new_values->>'aadhaar_encrypted' FROM audit_logs a WHERE a.record_id = :F AND a.kind = 'EDITED'), '[not shown]');
SELECT ta_is('without a login: System', (SELECT DISTINCT a.user_name FROM audit_logs a WHERE a.record_id = :F), 'System');
-- deleting a document takes its items along in one entry
DELETE FROM sales_orders WHERE id = :S1;
SELECT ta_is('deleted for good: old values and items', (SELECT a.kind || '|' || (a.old_values->>'order_number') || '|' || (SELECT count(*) FROM audit_logs i WHERE i.group_id = a.id)
  FROM audit_logs a WHERE a.record_id = :S1 AND a.action = 'DELETE'), 'DELETED|AU-SO-1|2');
SELECT ta_is('no entry anywhere was cut short', (SELECT count(*)::text FROM audit_logs WHERE reason LIKE 'Details could not be recorded%'), '0');

-- ── reading, filters, forging ──
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT ta_is('filter: person', (SELECT string_agg(DISTINCT e->>'user_name', ',') FROM jsonb_array_elements(rpt_audit_log(p_user => :US)->'rows') e), 'Sujit Sales');
SELECT ta_is('filter: cancelled', rpt_audit_log(p_kinds => ARRAY['CANCELLED'])->>'total', '1');
SELECT ta_is('counts do not depend on the chosen kind', rpt_audit_log(p_kinds => ARRAY['CANCELLED'])->'counts'->>'CANCELLED', '1');
SELECT ta_is('filter: type and search in the values', rpt_audit_log(p_tables => ARRAY['parties'], p_search => '9800000001')->>'total', '1');
SELECT ta_is('% is not a wildcard', rpt_audit_log(p_search => '100%')->>'total', '0');
SELECT ta_is('filter: day', rpt_audit_log(p_from => ist_today() + 1)->>'total', '0');
SELECT ta_is('people for the filter', (SELECT string_agg(name, ', ' ORDER BY name) FROM audit_people()), 'Asha Admin, Bina Branch, Sujit Sales');
SELECT ta_fails('nobody imitates an entry of the trigger', format('INSERT INTO audit_logs(tenant_id, action, table_name, source) VALUES (%L, ''DELETE'', ''parties'', ''db'')', :T), 'row-level security');
UPDATE audit_logs SET reason = 'x' WHERE tenant_id = :T;
DELETE FROM audit_logs WHERE tenant_id = :T;
SELECT ta_is('nobody changes or deletes entries', (SELECT (count(*) > 5 AND count(*) FILTER (WHERE reason = 'x') = 0)::text FROM audit_logs), 'true');
SELECT ta_fails('internal helpers are closed', format('SELECT _audit_row(''farmers'', %L)', :F), 'permission denied');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT ta_is('Branch Admin: reads the audit log (083)', ((rpt_audit_log()->>'total')::int > 5)::text, 'true');
UPDATE audit_logs SET reason = 'x' WHERE tenant_id = :T;
SELECT ta_is('Branch Admin: cannot change it', (SELECT count(*)::text FROM audit_logs WHERE reason = 'x'), '0');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT ta_fails('Sales Manager: no audit log', 'SELECT rpt_audit_log()', 'permission');
SELECT ta_is('Sales Manager: not from the table either', (SELECT count(*)::text FROM audit_logs), '0');
SELECT ta_is('Sales Manager: no people list', (SELECT count(*)::text FROM audit_people()), '0');
RESET ROLE;
DROP FUNCTION public.ta_is(text,text,text), public.ta_fails(text,text,text), public.ta_last(uuid), public.ta_change(uuid,text);
\echo 'AUDIT LOG TESTS PASSED'
