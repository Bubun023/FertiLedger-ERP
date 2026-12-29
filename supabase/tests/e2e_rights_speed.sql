-- ============================================================
-- Migration 092: the table rules ask who is signed in once per query, and still keep companies apart.
-- UUID prefix e92.
-- ============================================================
\set ON_ERROR_STOP on
\set TA  '''00000000-0000-0000-0000-00000e920001'''
\set TB  '''00000000-0000-0000-0000-00000e920002'''
\set OA  '''00000000-0000-0000-0000-00000e920003'''
\set OB  '''00000000-0000-0000-0000-00000e920004'''
\set UA  '''00000000-0000-0000-0000-00000e920011'''
\set UB  '''00000000-0000-0000-0000-00000e920012'''
\set UN  '''00000000-0000-0000-0000-00000e920013'''

CREATE FUNCTION public.t92_eq(label text, got numeric, want numeric) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;
CREATE FUNCTION public.t92_as(u uuid) RETURNS void LANGUAGE sql AS $$ SELECT set_config('request.jwt.claim.sub', COALESCE(u::text, ''), false) $$;
/** Rows of a company the present user can see, over every table with a tenant_id. */
CREATE FUNCTION public.t92_sees(p_tenant uuid) RETURNS bigint LANGUAGE plpgsql AS $$
DECLARE t text; n bigint; total bigint := 0; BEGIN
  FOR t IN SELECT c.relname FROM pg_class c JOIN pg_attribute a ON a.attrelid = c.oid AND a.attname = 'tenant_id' AND NOT a.attisdropped
            WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'r' LOOP
    BEGIN EXECUTE format('SELECT count(*) FROM public.%I WHERE tenant_id = $1', t) INTO n USING p_tenant; total := total + n;
    EXCEPTION WHEN insufficient_privilege THEN NULL; END;
  END LOOP; RETURN total; END $$;
GRANT EXECUTE ON FUNCTION public.t92_eq(text, numeric, numeric), public.t92_as(uuid), public.t92_sees(uuid) TO authenticated, anon;

SELECT t92_eq('no table rule asks once per row (new table? run speed_up_policies())', (SELECT count(*) FROM pg_policies WHERE schemaname = 'public'
  AND (qual ~ '(?<!SELECT )get_tenant_id\(\)' OR with_check ~ '(?<!SELECT )get_tenant_id\(\)')), 0);
SELECT t92_eq('a second run changes nothing', speed_up_policies(), 0);
SELECT t92_eq('users cannot call it', has_function_privilege('authenticated', 'speed_up_policies()', 'execute')::int, 0);

INSERT INTO tenants(id, slug, name) VALUES (:TA, 'speed-a', 'A'), (:TB, 'speed-b', 'B');
SELECT onboard_tenant(:TA, 'A'); SELECT onboard_tenant(:TB, 'B');
INSERT INTO auth.users(id, email) VALUES (:UA, 'a@sp.test'), (:UB, 'b@sp.test'), (:UN, 'n@sp.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:UA, :TA, 'a'), (:UB, :TB, 'b'), (:UN, :TA, 'no role');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:OA, :TA, 'A Ltd'), (:OB, :TB, 'B Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT r.tenant_id, u.id, r.id, u.o
  FROM (VALUES (:UA::uuid, :TA::uuid, :OA::uuid, 'CO_1'), (:UB::uuid, :TB::uuid, :OB::uuid, 'SUPER_ADMIN')) u(id, t, o, n) JOIN roles r ON r.tenant_id = u.t AND r.name = u.n;
INSERT INTO parties(tenant_id, organisation_id, name, party_type, is_customer)
  SELECT v.t, v.o, 'P' || g, 'CUSTOMER', true FROM (VALUES (:TA::uuid, :OA::uuid, 3), (:TB::uuid, :OB::uuid, 5)) v(t, o, n), generate_series(1, v.n) g;

SET ROLE authenticated;
SELECT t92_as(:UA);
SELECT t92_eq('A sees its parties', (SELECT count(*) FROM parties), 3);
SELECT t92_eq('A sees nothing of B', t92_sees(:TB), 0);
SELECT t92_eq('CO-1 rights: sales post', has_permission('sales', 'post')::int, 1);
SELECT t92_eq('CO-1 acts as sales manager', has_any_role(ARRAY['SALES_MANAGER'])::int, 1);
SELECT t92_eq('CO-1 is no admin', is_tenant_admin()::int, 0);
WITH u AS (UPDATE parties SET alias = 'x' WHERE tenant_id = :TB RETURNING 1) SELECT t92_eq('A changes nothing of B', (SELECT count(*) FROM u), 0);
DO $$ BEGIN
  INSERT INTO parties(tenant_id, organisation_id, name, party_type) VALUES ('00000000-0000-0000-0000-00000e920002', '00000000-0000-0000-0000-00000e920004', 'Bad', 'CUSTOMER');
  RAISE EXCEPTION 'FAIL [A writes into B]';
EXCEPTION WHEN insufficient_privilege THEN RAISE NOTICE 'ok   A cannot write into B'; END $$;
-- another person on the same connection, as the API does it
SELECT t92_as(:UB);
SELECT t92_eq('B sees its parties', (SELECT count(*) FROM parties), 5);
SELECT t92_eq('B sees nothing of A', t92_sees(:TA), 0);
SELECT t92_eq('B is an admin', is_tenant_admin()::int, 1);
SELECT t92_as(:UN);
SELECT t92_eq('without a role nothing of A is seen', t92_sees(:TA), 0);
SELECT t92_as(NULL);
SELECT t92_eq('without a login nothing is seen', t92_sees(:TA) + t92_sees(:TB), 0);
RESET ROLE;
SET ROLE anon;
SELECT t92_eq('the public key sees nothing', t92_sees(:TA) + t92_sees(:TB), 0);
RESET ROLE;
\echo 'RIGHTS SPEED TEST PASSED'
