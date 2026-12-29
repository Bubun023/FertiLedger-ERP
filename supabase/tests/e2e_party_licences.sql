-- ============================================================
-- Migration 090: one shop with a wholesale and a retail fertilizer licence.
-- Two numbers side by side, one paper for both, moving a number, renumbering, removing, eligibility per level,
-- verification, history, older callers without a level.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000d901'''
\set U   '''00000000-0000-0000-0000-00000000d902'''
\set O   '''00000000-0000-0000-0000-00000000d903'''
\set US  '''00000000-0000-0000-0000-00000000d904'''
\set PA  '''00000000-0000-0000-0000-00000000d9a1'''
\set PB  '''00000000-0000-0000-0000-00000000d9a2'''
\set PR  '''00000000-0000-0000-0000-00000000d9b1'''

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
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text) TO authenticated;


CREATE OR REPLACE FUNCTION public.t90(lvl text, num text, verified boolean DEFAULT false, typ text DEFAULT 'FERTILIZER')
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object('type', typ, 'level', lvl, 'number', num, 'issue_date', '2024-04-01', 'expiry_date', '2029-03-31', 'verified', verified) $$;
CREATE OR REPLACE FUNCTION public.t90_on(p uuid) RETURNS text LANGUAGE sql STABLE AS $$
  SELECT string_agg(licence_number || ' ' || COALESCE(loa_level, '-') || ' ' || verification_status, ', ' ORDER BY licence_number)
    FROM licences WHERE party_id = p AND is_loa AND is_active $$;
GRANT EXECUTE ON FUNCTION public.t90(text,text,boolean,text), public.t90_on(uuid) TO authenticated;

INSERT INTO tenants(id, slug, name) VALUES (:T, 'pl-1', 'Party Licences');
SELECT onboard_tenant(:T, 'Party Licences');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@pl.test'), (:US, 's@pl.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'PL Admin'), (:US, :T, 'PL Sales');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi PL Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit) VALUES (:T, :US, 'parties', true);
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate) VALUES (:PR, :T, :O, 'PL Urea 45kg', 'FERTILIZER', '3102', 'BAG', 5);
INSERT INTO parties(id, tenant_id, organisation_id, name, proprietor_name, party_type, is_customer, fert_authorization, mfms_id)
  VALUES (:PA, :T, :O, 'Kalna Krishi', 'Ramesh Ghosh', 'CUSTOMER', true, 'WHOLESALE_RETAIL', '7654321'),
         (:PB, :T, :O, 'Katwa Krishi', 'Bimal Roy', 'CUSTOMER', true, 'WHOLESALER', '7654322');

SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);

-- ── 1. two numbers for one shop ──
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('WHOLESALE', 'F90001', true), t90('RETAIL', 'F90002'), t90(NULL, 'S90001', false, 'SEED'), t90(NULL, 'P90001', false, 'PESTICIDE')));
SELECT t_txt('wholesale, retail, seed and pesticide together', t90_on(:PA), 'F90001 WHOLESALE VERIFIED, F90002 RETAIL UNVERIFIED, P90001 - UNVERIFIED, S90001 - UNVERIFIED');
SELECT t_txt('name shows the MFMS ID once', (SELECT display_name FROM parties WHERE id = :PA), 'Ramesh Ghosh(Kalna Krishi) - 7654321, P90001, S90001');
SELECT t_txt('one verified licence is enough for a shop that is both', (SELECT verdict FROM sale_eligibility(:PA, :PR, '2026-06-01')), 'ALLOW');
SELECT t_fails('two retail licences', format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t90('RETAIL', 'F90001'), t90('RETAIL', 'F90002'))), 'One wholesale and one retail');
SELECT t_fails('both plus retail', format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t90('BOTH', 'F90001'), t90('RETAIL', 'F90002'))), 'One wholesale and one retail');
SELECT t_fails('unknown level', format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t90('SHOP', 'F90001'))), 'WHOLESALE, RETAIL or BOTH');
SELECT t_txt('nothing changed by the refused ones', t90_on(:PA), 'F90001 WHOLESALE VERIFIED, F90002 RETAIL UNVERIFIED, P90001 - UNVERIFIED, S90001 - UNVERIFIED');

-- ── 2. corrections ──
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('WHOLESALE', 'F90002'), t90('RETAIL', 'F90001')));
SELECT t_txt('numbers entered the wrong way round are swapped; to be verified again; the others removed', t90_on(:PA), 'F90001 RETAIL UNVERIFIED, F90002 WHOLESALE UNVERIFIED');
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('WHOLESALE', 'F90002', true), t90('RETAIL', 'F90003')));
SELECT t_txt('a new number replaces only its own licence', t90_on(:PA), 'F90002 WHOLESALE VERIFIED, F90003 RETAIL UNVERIFIED');
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('WHOLESALE', 'F90002'), t90('RETAIL', 'F90003')));
SELECT t_txt('saving again keeps the verification', t90_on(:PA), 'F90002 WHOLESALE VERIFIED, F90003 RETAIL UNVERIFIED');
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('RETAIL', 'F90002')));
SELECT t_txt('one dropped, its number moved to the other place', t90_on(:PA), 'F90002 RETAIL UNVERIFIED');
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('BOTH', 'F90002')));
SELECT t_txt('one paper for both', t90_on(:PA), 'F90002 BOTH UNVERIFIED');
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('WHOLESALE', 'F90002'), t90('RETAIL', 'F90001')));
SELECT t_txt('one paper split again; the archived number comes back', t90_on(:PA), 'F90001 RETAIL UNVERIFIED, F90002 WHOLESALE UNVERIFIED');
SELECT t_eq('history says which licence', (SELECT count(*) FROM party_change_log WHERE party_id = :PA AND changes::text LIKE '%, wholesale%'), (SELECT count(*) FROM party_change_log WHERE party_id = :PA AND changes::text LIKE '%, wholesale%' AND changes ? 'Fertilizer LOA'));
SELECT t_txt('history written', (SELECT (count(*) > 3)::text FROM party_change_log WHERE party_id = :PA AND changes::text LIKE '%, wholesale%'), 'true');
SELECT t_fails('a number of another party', format('SELECT save_party_loas(%L, true, %L)', :PB, jsonb_build_array(t90('WHOLESALE', 'F90001'))), 'already recorded');

-- ── 3. what the licence allows; callers that do not say the level ──
SELECT save_party_loas(:PB, true, jsonb_build_array(t90(NULL, 'F90010', true)));
SELECT t_txt('no level given: as the party is classified', t90_on(:PB), 'F90010 WHOLESALE VERIFIED');
SELECT t_txt('wholesaler with a wholesale licence', (SELECT verdict FROM sale_eligibility(:PB, :PR, '2026-06-01')), 'ALLOW');
UPDATE parties SET fert_authorization = 'RETAILER' WHERE id = :PB;
SELECT t_txt('retailer with only a wholesale licence', (SELECT verdict FROM sale_eligibility(:PB, :PR, '2026-06-01')), 'BLOCK');
SELECT save_party_loas(:PB, true, jsonb_build_array(t90('BOTH', 'F90010', true)));
SELECT t_txt('one paper for both serves the retailer', (SELECT verdict FROM sale_eligibility(:PB, :PR, '2026-06-01')), 'ALLOW');

-- ── 4. staff ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('staff cannot verify', format('SELECT save_party_loas(%L, true, %L)', :PB, jsonb_build_array(t90('BOTH', 'F90010', true))), 'Super Admin or Branch Admin');
SELECT save_party_loas(:PB, true, jsonb_build_array(t90('BOTH', 'F90010'), t90(NULL, 'S90010', false, 'SEED')));
SELECT t_txt('staff add a seed licence, the verified one stays verified', t90_on(:PB), 'F90010 BOTH VERIFIED, S90010 - UNVERIFIED');
SELECT save_party_loas(:PB, true, jsonb_build_array(t90('RETAIL', 'F90010'), t90(NULL, 'S90010', false, 'SEED')));
SELECT t_txt('staff change what it is for: verify again', t90_on(:PB), 'F90010 RETAIL UNVERIFIED, S90010 - UNVERIFIED');


-- ── 5. two FMS IDs (091) ──
SELECT set_config('request.jwt.claim.sub', :U, false);
UPDATE parties SET mfms_id_retail = '8654321', gst_concern_name = 'Kalna GST' WHERE id = :PA;
SELECT t_txt('both IDs in the name', (SELECT display_name FROM parties WHERE id = :PA), 'Ramesh Ghosh(Kalna Krishi) - 7654321/8654321');
SELECT t_txt('and in the GST name', (SELECT gst_name FROM parties WHERE id = :PA), 'Kalna GST(Ramesh Ghosh)-7654321/8654321');
SELECT save_party_loas(:PA, true, jsonb_build_array(t90('WHOLESALE', 'F90002'), t90('RETAIL', 'F90001'), t90(NULL, 'S90001', false, 'SEED')));
SELECT t_txt('a licence change keeps both', (SELECT display_name FROM parties WHERE id = :PA), 'Ramesh Ghosh(Kalna Krishi) - 7654321/8654321, S90001');
SELECT t_fails('format', format('UPDATE parties SET mfms_id_retail = %L WHERE id = %L', '12', :PA), 'mfms_id_retail_format');
UPDATE parties SET mfms_id = NULL, mfms_id_retail = '8654321' WHERE id = :PB;
SELECT t_txt('the main ID is filled', (SELECT mfms_id FROM parties WHERE id = :PB), '8654321');

RESET ROLE;
SELECT t_txt('duplicate found on the retail ID', (SELECT (_party_issues(p)::text LIKE '%possible duplicate of Ramesh Ghosh%MFMS ID%')::text FROM parties p WHERE id = :PB), 'true');
\echo 'e2e_party_licences: ALL PASSED'
