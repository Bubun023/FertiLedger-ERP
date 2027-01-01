-- ============================================================
-- Migration 102: distributors are wholesalers for the licence check; the report adds up with the returns; companies kept apart.
-- ============================================================
\set ON_ERROR_STOP on
\set T  '''00000000-0000-0000-0000-00000e102001'''
\set U  '''00000000-0000-0000-0000-00000e102002'''
\set US '''00000000-0000-0000-0000-00000e102003'''
\set O  '''00000000-0000-0000-0000-00000e102004'''
\set D  '''00000000-0000-0000-0000-00000e1020a1'''
\set R  '''00000000-0000-0000-0000-00000e1020a2'''
\set PR '''00000000-0000-0000-0000-00000e1020b1'''
CREATE FUNCTION public.t102_is(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t102_fails(label text, stmt text, expect text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  BEGIN EXECUTE stmt; EXCEPTION WHEN OTHERS THEN
    IF SQLERRM ILIKE '%' || expect || '%' THEN RAISE NOTICE 'ok   % (rejected)', label; RETURN; END IF;
    RAISE EXCEPTION 'FAIL [%]: wrong error: %', label, SQLERRM; END;
  RAISE EXCEPTION 'FAIL [%]: it succeeded', label; END $$;
GRANT EXECUTE ON FUNCTION public.t102_is(text, text, text), public.t102_fails(text, text, text) TO authenticated;

INSERT INTO tenants(id, slug, name) VALUES (:T, 'dist-1', 'Dist');
SELECT onboard_tenant(:T, 'Dist');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@di.test'), (:US, 's@di.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'Admin'), (:US, :T, 'Sales');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Dist Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U, id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit) VALUES (:T, :US, 'parties', true);
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, pack_size, pack_uom, gst_rate) VALUES (:PR, :T, :O, 'DI Urea 45kg', 'FERTILIZER', '3102', 'BAG', 45, 'KG', 5);
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer, fert_authorization, mfms_id, is_distributor) VALUES
  (:D, :T, :O, 'Hooghly Agro', 'CUSTOMER', true, 'WHOLESALER', '7111111', true), (:R, :T, :O, 'Plain Wholesaler', 'CUSTOMER', true, 'WHOLESALER', '7111112', false);

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t102_fails('a distributor cannot be a retailer', format('UPDATE parties SET fert_authorization = ''RETAILER'' WHERE id = %L', :D), 'distributor_is_wholesaler');
SELECT t102_fails('nor unclassified', format('UPDATE parties SET fert_authorization = NULL WHERE id = %L', :D), 'distributor_is_wholesaler');
SELECT t102_is('no licence', (SELECT verdict FROM sale_eligibility(:D, :PR, '2026-06-01')), 'BLOCK');
SELECT save_party_loas(:D, true, '[{"type":"FERTILIZER","level":"RETAIL","number":"F10201","issue_date":"2024-04-01","expiry_date":"2029-03-31","verified":true}]');
SELECT t102_is('a retail licence is not enough', (SELECT verdict FROM sale_eligibility(:D, :PR, '2026-06-01')), 'BLOCK');
SELECT save_party_loas(:D, true, '[{"type":"FERTILIZER","level":"WHOLESALE","number":"F10202","issue_date":"2024-04-01","expiry_date":"2029-03-31","verified":true}]');
SELECT t102_is('a wholesale licence is', (SELECT verdict FROM sale_eligibility(:D, :PR, '2026-06-01')), 'ALLOW');
SELECT t102_is('not after it ends', (SELECT verdict FROM sale_eligibility(:D, :PR, '2029-04-01')), 'BLOCK');
SELECT set_config('request.jwt.claim.sub', :US, false);
UPDATE parties SET is_distributor = true WHERE id = :R;
SELECT t102_is('marked by staff: to be approved again', (SELECT approval_status FROM parties WHERE id = :R), 'PENDING');
RESET ROLE;
UPDATE parties SET is_distributor = false WHERE id = :R;

-- posted documents: 100 + 5 free to the distributor, 20 back, a value-only credit, 50 to the other wholesaler
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, customer_id, customer_name, sale_type, status, taxable_amount, net_receivable, posted_at, posted_by)
SELECT ('00000000-0000-0000-0000-00000e1020c' || n)::uuid, :T, :O, 'DI-' || n, d, p, 'x', 'CREDIT', s::invoice_status_enum, v, v, now(), :U FROM (VALUES
  (1, '2026-06-10'::date, :D::uuid, 'POSTED', 10000), (2, '2026-06-11', :R::uuid, 'POSTED', 5000), (3, '2026-06-12', :D::uuid, 'DRAFT', 700)) x(n, d, p, s, v);
INSERT INTO sales_invoice_lines(invoice_id, tenant_id, line_no, product_id, hsn_code, qty, free_qty, unit_of_measure, unit_price, taxable_amount)
SELECT ('00000000-0000-0000-0000-00000e1020c' || n)::uuid, :T, 1, :PR, '3102', q, f, 'BAG', 100, v FROM (VALUES (1, 100, 5, 10000), (2, 50, 0, 5000), (3, 7, 0, 700)) x(n, q, f, v);
INSERT INTO credit_notes(id, tenant_id, organisation_id, credit_note_number, credit_note_date, reason, original_invoice_id, customer_id, goods_returned, status)
SELECT ('00000000-0000-0000-0000-00000e1020d' || n)::uuid, :T, :O, 'DC-' || n, d, r::credit_note_reason, '00000000-0000-0000-0000-00000e1020c1', c, g, 'POSTED'
  FROM (VALUES (1, '2026-06-20'::date, 'RETURN_OF_GOODS', NULL::uuid, true), (2, '2026-07-02', 'PRICE_ADJUSTMENT', :D::uuid, false)) x(n, d, r, c, g);
INSERT INTO credit_note_lines(credit_note_id, tenant_id, product_id, hsn_code, return_qty, unit_of_measure, unit_price, taxable_amount)
SELECT ('00000000-0000-0000-0000-00000e1020d' || n)::uuid, :T, :PR, '3102', q, 'BAG', 100, v FROM (VALUES (1, 20, 2000), (2, 80, 400)) x(n, q, v);

CREATE FUNCTION pg_temp.tr(a date, b date) RETURNS text LANGUAGE sql AS $$
  SELECT COALESCE(string_agg(concat_ws(' ', r->>'product', trim_scale((r->>'sold')::numeric), trim_scale((r->>'sold_tonnes')::numeric), r->>'sold_value', r->>'bought'), ' | '), '-') FROM jsonb_array_elements(rpt_distributor_trade(a, b)->'rows') r $$;
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t102_is('June: free units in, returned units out, draft and other wholesaler left out', pg_temp.tr('2026-06-01', '2026-06-30'), 'DI Urea 45kg 85 3.825 8000.00 0');
SELECT t102_is('with July: a rate difference takes off value only', pg_temp.tr('2026-06-01', '2026-07-31'), 'DI Urea 45kg 85 3.825 7600.00 0');
SELECT t102_is('licence shown', (SELECT p->>'licence' FROM jsonb_array_elements(rpt_distributor_trade('2026-06-01', '2026-06-30')->'parties') p), 'F10202');
SELECT t102_is('kinds of buyers', (SELECT string_agg(buyer_category || ' ' || taxable, ', ' ORDER BY buyer_category) FROM rpt_sales_by_buyer_category('2026-06-01', '2026-06-30')), 'DISTRIBUTOR 10000.00, WHOLESALER 5000.00');
SELECT set_config('request.jwt.claim.sub', gen_random_uuid()::text, false);
SELECT t102_is('another company sees nothing', rpt_distributor_trade('2026-06-01', '2026-06-30')::text, '{"rows": [], "parties": []}');
RESET ROLE;
\echo 'e2e_distributors: ALL PASSED'
