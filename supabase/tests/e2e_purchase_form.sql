-- ============================================================
-- Purchase form and accounts that set themselves up (migration 097).
--   A company without any account posts its first purchase: the 36 standard accounts are created, one that exists stays as it is.
--   Discount after GST, typed total, item and invoice round-off: the voucher balances, the supplier is owed the rounded amount and
--   the round-off goes to 3020; correcting the draft and the posted invoice keeps how it was typed.
-- UUID prefix c97.
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-0000000c97a1'''
\set U  '''00000000-0000-0000-0000-0000000c97a2'''
\set O  '''00000000-0000-0000-0000-0000000c97a3'''
\set L  '''00000000-0000-0000-0000-0000000c97c1'''
\set P  '''00000000-0000-0000-0000-0000000c97d1'''
\set S  '''00000000-0000-0000-0000-0000000c97e1'''
\set PI '''00000000-0000-0000-0000-0000000c97f1'''

CREATE OR REPLACE FUNCTION public.t97_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF;
  RAISE NOTICE 'ok   % = %', label, got;
END $$;
CREATE OR REPLACE FUNCTION public.t97_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt;
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (refused: %)', label, SQLERRM; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL [%]: expected "%"', label, expect;
END $$;
CREATE OR REPLACE FUNCTION public.t97_books() RETURNS text LANGUAGE sql STABLE AS $$
  SELECT string_agg(x.c || ' ' || trim_scale(x.v), ', ' ORDER BY x.c) FROM (
    SELECT a.account_code AS c, SUM(l.debit_amount - l.credit_amount) AS v FROM journal_voucher_lines l
      JOIN journal_vouchers j ON j.id = l.voucher_id AND j.status = 'POSTED' JOIN chart_of_accounts a ON a.id = l.account_id
     WHERE a.tenant_id = get_tenant_id() GROUP BY 1 HAVING SUM(l.debit_amount - l.credit_amount) <> 0) x $$;
GRANT EXECUTE ON FUNCTION public.t97_is(text,text,text), public.t97_fails(text,text,text), public.t97_books() TO authenticated;

INSERT INTO tenants(id, slug, name) VALUES (:T, 'e2e-c97', 'E2E Purchase form');
SELECT onboard_tenant(:T, 'E2E Purchase form');
INSERT INTO auth.users(id, email) VALUES (:U, 'c97@e2e.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'C97 Admin');
INSERT INTO organisations(id, tenant_id, legal_name, gstin) VALUES (:O, :T, 'E2E C97 Agro', '19AAACE5555F1Z5');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO locations(id, tenant_id, organisation_id, name, location_type) VALUES (:L, :T, :O, 'C97 Godown', 'OWN');
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required)
  VALUES (:P, :T, :O, 'C97 Urea 45kg', 'FERTILIZER', '3102', 'BAG', 5, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, gstin) VALUES (:S, :T, :O, 'C97 Supplier', 'SUPPLIER', '19AAACL7777A1Z1');
-- one account of their own making with a standard code
INSERT INTO chart_of_accounts(tenant_id, organisation_id, account_code, account_name, account_type, account_group) VALUES (:T, :O, '4020', 'Staff pay', 'EXPENSE', 'Ours');

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t97_fails('users cannot call the set-up', format('SELECT _ensure_system_accounts(%L)', :T), 'permission denied');

-- 100 bags, total with GST 29,790 typed after a discount of Rs 210 on the price with GST; item rounded by -0.50, invoice by +0.12
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location, gross_amount, total_discount, taxable_amount,
                              cgst_amount, sgst_amount, round_off, round_off_auto, net_payable, status)
VALUES (:PI, :T, :O, generate_pi_number(:T, :O), ist_today(), :S, :L, 28571.43, 200, 28371.43, 709.29, 709.28, -0.38, false, 29789.62, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, unit_of_measure, unit_price, discount_type, discount_basis, discount_value,
                              entered_total, total_basis, round_off, discount_percent, discount_amount, taxable_amount, gst_rate, cgst_rate, sgst_rate, cgst_amount, sgst_amount, line_total, batch_number)
VALUES (:PI, :T, 1, :P, '3102', 100, 'BAG', 285.7143, 'AMOUNT', 'AFTER_TAX', 210, 29790, 'AFTER_TAX', -0.5, 0.7, 200, 28371.43, 5, 2.5, 2.5, 709.29, 709.28, 29789.5, 'C97-B');
SELECT t97_is('the number carries the Indian year', (SELECT left(invoice_number, 8) FROM purchase_invoices WHERE id = :PI), 'PI-' || to_char(ist_today(), 'YYYY') || '-');

SELECT post_purchase_invoice(:PI) IS NOT NULL;
SELECT t97_is('the standard accounts are there', (SELECT count(*)::text FROM chart_of_accounts WHERE tenant_id = :T), '36');
SELECT t97_is('an account that existed is untouched', (SELECT account_name FROM chart_of_accounts WHERE tenant_id = :T AND account_code = '4020'), 'Staff pay');
SELECT t97_is('books', t97_books(), '1020 28371.43, 2001 -29789.62, 3020 -0.38, 4040 709.29, 4041 709.28');
SELECT t97_is('owed', (SELECT outstanding_amount::text FROM purchase_invoices WHERE id = :PI), '29789.62');
SELECT t97_is('cost of the batch', (SELECT trim_scale(landing_cost_per_unit)::text FROM batch_register WHERE batch_number = 'C97-B' AND tenant_id = :T), '283.7143');

-- correcting the posted invoice: invoice round-off automatic, item round-off gone
SELECT amend_entry('purchase_invoices', :PI,
  (SELECT to_jsonb(i) || '{"round_off":0,"round_off_auto":true,"net_payable":29790}' FROM purchase_invoices i WHERE id = :PI),
  (SELECT jsonb_agg(to_jsonb(l) || '{"round_off":0,"line_total":29790}') FROM purchase_invoice_lines l WHERE invoice_id = :PI), 'Round-off was wrong') IS NOT NULL;
SELECT t97_is('books after the correction', t97_books(), '1020 28371.43, 2001 -29790, 4040 709.29, 4041 709.28');
SELECT t97_is('how it was typed is kept', (SELECT concat_ws(' ', l.discount_type, l.discount_basis, trim_scale(l.discount_value), l.entered_total, l.total_basis, l.round_off, i.round_off_auto)
  FROM purchase_invoice_lines l JOIN purchase_invoices i ON i.id = l.invoice_id WHERE i.id = :PI), 'AMOUNT AFTER_TAX 210 29790.00 AFTER_TAX 0.00 t');

-- a standard account that was switched off is not switched on again behind the admin's back
RESET ROLE;
UPDATE chart_of_accounts SET is_active = false WHERE tenant_id = :T AND account_code = '1040';
SELECT t97_fails('switched off', format('SELECT _sys_account(%L, %L)', :T, '1040'), 'switched off');
SELECT t97_is('every company has the accounts posting needs', (SELECT count(*)::text FROM organisations o JOIN tenants t ON t.id = o.tenant_id
  WHERE t.id = :T AND NOT EXISTS (SELECT 1 FROM chart_of_accounts a WHERE a.tenant_id = t.id AND a.account_code = '1020')), '0');
\echo 'e2e_purchase_form: ALL CHECKS PASSED'

-- ── Purchase analytics (098) ──
\set S2  '''00000000-0000-0000-0000-0000000c97e2'''
\set P2  '''00000000-0000-0000-0000-0000000c97d2'''
\set PI2 '''00000000-0000-0000-0000-0000000c97f2'''
UPDATE products SET pack_size = 45, pack_uom = 'kg' WHERE id = :P;
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate, batch_required) VALUES (:P2, :T, :O, 'C97 Spray 1L', 'PESTICIDE', '3808', 'BTL', 18, true);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, fert_authorization) VALUES (:S2, :T, :O, 'C97 Other wholesaler', 'SUPPLIER', 'WHOLESALER');
UPDATE parties SET approval_status = 'APPROVED' WHERE id IN (:S, :S2);
SET ROLE authenticated;
INSERT INTO purchase_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, supplier_id, received_at_location, gross_amount, taxable_amount, cgst_amount, sgst_amount, net_payable, status)
VALUES (:PI2, :T, :O, 'C97-2', ist_today(), :S2, :L, 1200, 1200, 115, 115, 1430, 'DRAFT');
INSERT INTO purchase_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, received_qty, free_qty, unit_of_measure, unit_price, taxable_amount, gst_rate, cgst_amount, sgst_amount, line_total)
VALUES (:PI2, :T, 1, :P, '3102', 18, 2, 'BAG', 11.1111, 200, 5, 5, 5, 210), (:PI2, :T, 2, :P2, '3808', 10, 0, 'BTL', 100, 1000, 22, 110, 110, 1220);
CREATE OR REPLACE FUNCTION pg_temp.an(p_by text, p_kind text DEFAULT NULL, p_cat text DEFAULT NULL, p_s uuid DEFAULT NULL) RETURNS jsonb LANGUAGE sql AS $$
  SELECT rpt_purchase_analytics(ist_today(), ist_today(), p_by, p_kind, p_cat, p_s) $$;
CREATE OR REPLACE FUNCTION pg_temp.brief(j jsonb) RETURNS text LANGUAGE sql AS $$
  SELECT string_agg(concat_ws(' ', r->>'name', r->>'kind', c->>'bills', trim_scale((c->>'qty')::numeric), trim_scale((c->>'tonnes')::numeric), c->>'value', c->>'gross'), ' | ' ORDER BY r->>'name')
    FROM jsonb_array_elements(j->'rows') r, LATERAL (SELECT r->'months'->to_char(ist_today(), 'YYYY-MM') AS c) x $$;
SELECT t97_is('a draft is not counted, but told', (pg_temp.an('SUPPLIER')->>'drafts') || ' ' || jsonb_array_length(pg_temp.an('SUPPLIER')->'rows'), '1 1');
SELECT post_purchase_invoice(:PI2) IS NOT NULL;
SELECT t97_is('by supplier', pg_temp.brief(pg_temp.an('SUPPLIER')), 'C97 Other wholesaler WHOLESALER 1 30 0.9 1200.00 1430.00 | C97 Supplier UNMARKED 1 100 4.5 28371.43 29790.00');
SELECT t97_is('by product', pg_temp.brief(pg_temp.an('PRODUCT')), 'C97 Spray 1L 1 10 1000.00 1220.00 | C97 Urea 45kg 2 120 5.4 28571.43 30000.00');
SELECT t97_is('a bill with two products is one bill', pg_temp.an('PRODUCT')->'totals'->to_char(ist_today(), 'YYYY-MM')->>'bills', '2');
SELECT t97_is('what has no weight is named', pg_temp.an('PRODUCT')->>'not_weighed', '["C97 Spray 1L"]');
SELECT t97_is('agrees with the GST purchase register', pg_temp.an('SUPPLIER')->'totals'->to_char(ist_today(), 'YYYY-MM')->>'value',
  (SELECT sum(taxable_amount)::text FROM vw_gst_purchase_register WHERE doc_type = 'PURCHASE_INVOICE' AND organisation_id = :O));
SELECT t97_is('filters', concat_ws(' / ', pg_temp.brief(pg_temp.an('SUPPLIER', 'UNMARKED')), pg_temp.brief(pg_temp.an('SUPPLIER', NULL, 'PESTICIDE')), jsonb_array_length(pg_temp.an('PRODUCT', NULL, NULL, :S)->'rows')),
  'C97 Supplier UNMARKED 1 100 4.5 28371.43 29790.00 / C97 Other wholesaler WHOLESALER 1 10 1000.00 1220.00 / 1');
-- marking a supplier does not take its approval away, whoever does it
RESET ROLE;
UPDATE user_roles SET role_id = (SELECT id FROM roles WHERE tenant_id = :T AND name = 'ACCOUNTANT') WHERE user_id = :U;
INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit) VALUES (:T, :U, 'parties', true);
SET ROLE authenticated;
UPDATE parties SET supplier_kind = 'COMPANY' WHERE id = :S;
SELECT t97_is('marked, still approved', (SELECT supplier_kind || ' ' || approval_status FROM parties WHERE id = :S), 'COMPANY APPROVED');
SELECT t97_is('counts as a company', jsonb_array_length(pg_temp.an('SUPPLIER', 'COMPANY')->'rows')::text, '1');
RESET ROLE;
SELECT t97_is('another company sees nothing', (SELECT set_config('request.jwt.claim.sub', gen_random_uuid()::text, false) IS NOT NULL)::text || (pg_temp.an('SUPPLIER')->>'rows'), 'true[]');
\echo 'purchase analytics: ALL CHECKS PASSED'
