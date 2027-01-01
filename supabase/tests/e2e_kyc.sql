-- ============================================================
-- Phase E (migration 062): farmer KYC privacy - column-level hiding of encrypted Aadhaar / PAN, consent before
-- full numbers, duplicate detection, logged reveal, export gate, consent withdrawal purge, retention, permissions.
-- The app server does the real encryption; here ciphertexts / fingerprints are stand-ins of the right shape.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000b801'''
\set U   '''00000000-0000-0000-0000-00000000b802'''
\set O   '''00000000-0000-0000-0000-00000000b803'''
\set UV  '''00000000-0000-0000-0000-00000000b804'''
\set US  '''00000000-0000-0000-0000-00000000b805'''
\set UB  '''00000000-0000-0000-0000-00000000b806'''
\set UF  '''00000000-0000-0000-0000-00000000b807'''
\set T2  '''00000000-0000-0000-0000-00000000b811'''
\set U2  '''00000000-0000-0000-0000-00000000b812'''
\set F1  '''00000000-0000-0000-0000-00000000b8f1'''
\set F2  '''00000000-0000-0000-0000-00000000b8f2'''
\set F3  '''00000000-0000-0000-0000-00000000b8f3'''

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
-- stand-ins for what the app server sends
CREATE OR REPLACE FUNCTION public.t_cipher(seed text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT 'v1:' || encode(convert_to(rpad(seed, 42, 'x'), 'UTF8'), 'base64') $$;
CREATE OR REPLACE FUNCTION public.t_fp(seed text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT md5(seed) || md5(seed || '2') $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_cipher(text), public.t_fp(text) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'kyc-1', 'KYC One'), (:T2, 'kyc-2', 'KYC Two');
SELECT onboard_tenant(:T, 'KYC One');
SELECT onboard_tenant(:T2, 'KYC Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@kyc.test'), (:UV, 'v@kyc.test'), (:US, 's@kyc.test'), (:UB, 'b@kyc.test'),
                                          (:UF, 'f@kyc.test'), (:U2, 'o@kyc.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES
  (:U, :T, 'KYC Admin'), (:UV, :T, 'KYC Viewer'), (:US, :T, 'KYC Sales'), (:UB, :T, 'KYC Branch'), (:UF, :T, 'KYC FMS'), (:U2, :T2, 'Other');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi KYC Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UB, id, :O FROM roles WHERE tenant_id = :T AND name = 'BRANCH_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UF, id, :O FROM roles WHERE tenant_id = :T AND name = 'FMS_COMPLIANCE';
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';
-- an old registration for the retention check
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, farmer_code, phone, created_at)
  VALUES (:F3, :T, :O, 'Old', 'Farmer', 'FRM-OLD', '9000000003', now() - interval '10 years');

-- since 085 staff change master data only with the right given to them
INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel) VALUES (:T, :US, 'parties', true, true), (:T, :US, 'farmers', true, true);
SET ROLE authenticated;

-- ── 1. who may register farmers ──
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('FMS compliance cannot register farmers',
  format('INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name) VALUES (gen_random_uuid(), %L, %L, ''X'', ''Y'')', :T, :O), 'farmer_kyc.create');
SELECT t_eq('FMS compliance can read farmers', (SELECT count(*) FROM farmers), 1);
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('a viewer cannot register farmers',
  format('INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name) VALUES (gen_random_uuid(), %L, %L, ''X'', ''Y'')', :T, :O), 'read-only');

SELECT set_config('request.jwt.claim.sub', :US, false);
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, farmer_code, phone)
  VALUES (:F1, :T, :O, 'Ramesh', 'Patil', 'FRM-000001', '9000000001'), (:F2, :T, :O, 'Suresh', 'Jadhav', 'FRM-000002', '9000000002');
SELECT t_eq('sales registers farmers', (SELECT count(*) FROM farmers), 3);
UPDATE farmers SET village = 'Shirur' WHERE id = :F1;
SELECT t_txt('sales updates ordinary fields', (SELECT village FROM farmers WHERE id = :F1), 'Shirur');

-- ── 2. hidden and protected columns ──
SELECT t_fails('encrypted Aadhaar cannot be selected', 'SELECT aadhaar_encrypted FROM farmers', 'permission denied');
SELECT t_fails('Aadhaar fingerprint cannot be selected', 'SELECT aadhaar_hash FROM farmers', 'permission denied');
SELECT t_fails('encrypted PAN cannot be selected', 'SELECT pan_encrypted FROM farmers', 'permission denied');
SELECT t_fails('legacy Aadhaar column cannot be selected', 'SELECT aadhaar_number FROM farmers', 'permission denied');
SELECT t_fails('select * is refused (it would include hidden columns)', 'SELECT * FROM farmers', 'permission denied');
SELECT t_fails('last 4 cannot be written directly', format('UPDATE farmers SET aadhaar_last4 = ''1111'' WHERE id = %L', :F1), 'permission denied');
SELECT t_fails('ciphertext cannot be written directly', format('UPDATE farmers SET aadhaar_encrypted = ''x'' WHERE id = %L', :F1), 'permission denied');
SELECT t_fails('consent date is kept by the consent record', format('UPDATE farmers SET consent_date = CURRENT_DATE WHERE id = %L', :F1), 'permission denied');

-- ── 3. consent before full numbers ──
SELECT t_fails('a full Aadhaar needs consent first',
  format('SELECT set_farmer_kyc(%L, ''4321'', %L, %L, NULL, ''DBT subsidy sale'', NULL, NULL, NULL, NULL)', :F1, t_cipher('a1'), t_fp('a1')), 'consent');
SELECT t_fails('identity consent cannot be verbal',
  format('SELECT record_farmer_consent(%L, ''KYC_IDENTITY'', ''VERBAL'', CURRENT_DATE, ''v1'', ''CF-1'')', :F1), 'not verbal');
SELECT t_fails('identity consent needs the signed form ref',
  format('SELECT record_farmer_consent(%L, ''KYC_IDENTITY'', ''WRITTEN'', CURRENT_DATE, ''v1'', NULL)', :F1), 'signed consent form');
SELECT t_fails('consent cannot be future-dated',
  format('SELECT record_farmer_consent(%L, ''KYC_IDENTITY'', ''WRITTEN'', CURRENT_DATE + 1, ''v1'', ''CF-1'')', :F1), 'not in the future');
SELECT t_txt('written consent recorded', (record_farmer_consent(:F1, 'KYC_IDENTITY', 'WRITTEN', CURRENT_DATE, 'v1', 'CF-1')).status, 'ACTIVE');
SELECT t_txt('consent date kept on the farmer', (SELECT consent_mode FROM farmers WHERE id = :F1), 'WRITTEN');
SELECT record_farmer_consent(:F1, 'KYC_IDENTITY', 'THUMB_IMPRESSION', CURRENT_DATE, 'v2', 'CF-2');
SELECT t_eq('a new consent replaces the old one', (SELECT count(*) FROM farmer_consents WHERE farmer_id = :F1 AND status = 'ACTIVE'), 1);
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('FMS compliance cannot record consent',
  format('SELECT record_farmer_consent(%L, ''SUBSIDY_POS'', ''WRITTEN'', CURRENT_DATE)', :F2), 'permission');
SELECT set_config('request.jwt.claim.sub', :US, false);

-- ── 4. storing the numbers ──
SELECT t_fails('a plain number is refused',
  format('SELECT set_farmer_kyc(%L, ''4321'', ''234567890124'', %L, NULL, ''DBT subsidy sale'', NULL, NULL, NULL, NULL)', :F1, t_fp('a1')), 'encrypted by the server');
SELECT t_fails('a purpose is required',
  format('SELECT set_farmer_kyc(%L, ''4321'', %L, %L, NULL, NULL, NULL, NULL, NULL, NULL)', :F1, t_cipher('a1'), t_fp('a1')), 'why the full Aadhaar');
SELECT set_farmer_kyc(:F1, '4321', t_cipher('a1'), t_fp('a1'), 'UIDAI-REF-77', 'DBT subsidy sale', NULL, NULL, NULL, NULL);
SELECT t_txt('last 4 shown', (SELECT aadhaar_last4 FROM farmers WHERE id = :F1), '4321');
SELECT t_txt('verification reference kept', (SELECT aadhaar_ref FROM farmers WHERE id = :F1), 'UIDAI-REF-77');
SELECT t_fails('changing only the last 4 of a stored number is refused',
  format('SELECT set_farmer_kyc(%L, ''9999'', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL)', :F1), 'full new number');

SELECT record_farmer_consent(:F2, 'KYC_IDENTITY', 'DIGITAL', CURRENT_DATE, 'v2', 'eSign-9');
SELECT t_fails('the same Aadhaar on a second farmer is refused',
  format('SELECT set_farmer_kyc(%L, ''4321'', %L, %L, NULL, ''DBT subsidy sale'', NULL, NULL, NULL, NULL)', :F2, t_cipher('a1b'), t_fp('a1')), 'already recorded for farmer FRM-000001');
SELECT set_farmer_kyc(:F2, '8765', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL);
SELECT t_txt('last 4 alone can be recorded', (SELECT aadhaar_last4 FROM farmers WHERE id = :F2), '8765');

SELECT t_fails('a bad PAN mask is refused',
  format('SELECT set_farmer_kyc(%L, NULL, NULL, NULL, NULL, NULL, ''ABCDE1234F'', %L, %L, ''Income tax on large purchase'')', :F1, t_cipher('p1'), t_fp('p1')), 'PAN mask');
SELECT set_farmer_kyc(:F1, NULL, NULL, NULL, NULL, NULL, 'XXXXXX234F', t_cipher('p1'), t_fp('p1'), 'Income tax on large purchase');
SELECT t_txt('PAN shown masked', (SELECT pan_masked FROM farmers WHERE id = :F1), 'XXXXXX234F');

-- ── 5. reveal ──
SELECT t_fails('sales cannot reveal', format('SELECT reveal_farmer_kyc(%L, ''AADHAAR'', ''Subsidy claim query'')', :F1), 'permission');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT t_fails('a branch admin cannot reveal', format('SELECT reveal_farmer_kyc(%L, ''AADHAAR'', ''Subsidy claim query'')', :F1), 'permission');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('reveal needs a purpose', format('SELECT reveal_farmer_kyc(%L, ''AADHAAR'', ''look'')', :F1), 'purpose');
SELECT t_txt('the super admin gets the ciphertext', reveal_farmer_kyc(:F1, 'AADHAAR', 'Subsidy claim rejected, checking the number'), t_cipher('a1'));
SELECT t_txt('and the PAN ciphertext', reveal_farmer_kyc(:F1, 'PAN', 'Income tax query from the auditor'), t_cipher('p1'));
SELECT t_eq('every view is logged', (SELECT count(*) FROM kyc_access_log WHERE farmer_id = :F1 AND action LIKE 'VIEW_%'), 2);
SELECT t_txt('the purpose is logged', (SELECT purpose FROM kyc_access_log WHERE action = 'VIEW_PAN'), 'Income tax query from the auditor');
SELECT t_fails('nothing to reveal for a last-4-only farmer', format('SELECT reveal_farmer_kyc(%L, ''AADHAAR'', ''Subsidy claim query'')', :F2), 'No full Aadhaar');
SELECT t_eq('the admin sees the access log', (SELECT (count(*) > 5)::int FROM kyc_access_log), 1);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_eq('sales does not see the access log', (SELECT count(*) FROM kyc_access_log), 0);

-- ── 6. export gate and settings ──
SELECT t_fails('bulk export is off by default', 'SELECT log_kyc_export(3, ''Season mailing list'')', 'switched off');
SELECT t_fails('sales cannot change privacy settings', 'SELECT set_kyc_settings(5, true)', 'Super Admin or Branch Admin');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT t_fails('retention must be sensible', 'SELECT set_kyc_settings(0, true)', 'between 1 and 30');
SELECT set_kyc_settings(5, true);
SELECT t_eq('settings readable by the user', (my_kyc_rights()->>'retention_years')::int, 5);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('export needs a purpose', 'SELECT log_kyc_export(3, ''x'')', 'purpose');
SELECT log_kyc_export(3, 'Season mailing list for Rabi');
SELECT t_txt('rights reflect the role', (SELECT my_kyc_rights()->>'can_reveal'), 'false');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_eq('exports are logged with the row count', (SELECT row_count FROM kyc_access_log WHERE action = 'EXPORT'), 3);

-- ── 7. withdrawal purges, retention ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('a withdrawal needs a reason',
  format('SELECT withdraw_farmer_consent(%L, ''x'')', (SELECT id FROM farmer_consents WHERE farmer_id = :F1 AND status = 'ACTIVE')), 'reason');
SELECT withdraw_farmer_consent((SELECT id FROM farmer_consents WHERE farmer_id = :F1 AND status = 'ACTIVE'), 'Farmer asked to remove it');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_fails('withdrawal removed the stored Aadhaar', format('SELECT reveal_farmer_kyc(%L, ''AADHAAR'', ''Subsidy claim query'')', :F1), 'No full Aadhaar');
SELECT t_fails('and the stored PAN', format('SELECT reveal_farmer_kyc(%L, ''PAN'', ''Subsidy claim query'')', :F1), 'No full Pan');
SELECT t_txt('the masked last 4 stays', (SELECT aadhaar_last4 FROM farmers WHERE id = :F1), '4321');
SELECT t_eq('the purge is logged', (SELECT count(*) FROM kyc_access_log WHERE farmer_id = :F1 AND action = 'PURGE'), 1);
SELECT t_eq('a purged Aadhaar can be stored again on another farmer',
  (SELECT 1 FROM (SELECT set_farmer_kyc(:F2, '4321', t_cipher('a1c'), t_fp('a1'), NULL, 'DBT subsidy sale', NULL, NULL, NULL, NULL)) x), 1);

SELECT record_farmer_consent(:F3, 'KYC_IDENTITY', 'WRITTEN', CURRENT_DATE - 3000, 'v1', 'CF-OLD');
SELECT set_farmer_kyc(:F3, '1357', t_cipher('a3'), t_fp('a3'), NULL, 'DBT subsidy sale', NULL, NULL, NULL, NULL);
SELECT t_eq('retention dry run lists only the inactive farmer', (SELECT count(*) FROM run_kyc_retention(false)), 1);
SELECT t_txt('the dry run names it', (SELECT farmer_code FROM run_kyc_retention(false)), 'FRM-OLD');
SELECT t_eq('a dry run purges nothing', (SELECT count(*) FROM kyc_access_log WHERE farmer_id = :F3 AND action = 'PURGE'), 0);
SELECT t_eq('applying purges it', (SELECT count(*) FROM run_kyc_retention(true) WHERE purged), 1);
SELECT t_fails('the old number is gone', format('SELECT reveal_farmer_kyc(%L, ''AADHAAR'', ''Subsidy claim query'')', :F3), 'No full Aadhaar');
SELECT t_txt('the active farmer keeps theirs', reveal_farmer_kyc(:F2, 'AADHAAR', 'Subsidy claim query on new number'), t_cipher('a1c'));
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('sales cannot run retention', 'SELECT * FROM run_kyc_retention(true)', 'Super Admin or Branch Admin');

-- ── 7b. the list, page by page (104) ──
SELECT t_eq('the list has the company''s active farmers', (rpt_farmers()->>'total')::numeric, (SELECT count(*) FROM farmers WHERE is_active));
SELECT t_txt('words in any order, any field', rpt_farmers(p_q => ' shirur  PATIL 90000 ')->'rows'->0->>'id', :F1);
SELECT t_eq('every word must be found', (rpt_farmers(p_q => 'patil jadhav')->>'total')::numeric, 0);
SELECT t_eq('a page after the last one is the last one', (rpt_farmers(p_page => 99, p_size => 1)->>'page')::numeric, (rpt_farmers()->>'total')::numeric);
SELECT t_eq('counts stay while one KYC status is chosen', (SELECT sum(v::int) FROM jsonb_each_text(rpt_farmers(p_kyc => 'VERIFIED')->'counts') c(k, v)), (rpt_farmers()->>'total')::numeric);
SELECT t_eq('no encrypted number or fingerprint in the rows', (SELECT count(*) FROM jsonb_array_elements(rpt_farmers()->'rows') r, jsonb_object_keys(r) k
  WHERE k ~ 'encrypted|hash' OR k = 'aadhaar_number'), 0);
SELECT t_eq('nothing archived', (rpt_farmers(p_archived => true)->>'total')::numeric, 0);

-- ── 8. another company ──
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_eq('other tenant sees no farmers', (SELECT count(*) FROM farmers), 0);
SELECT t_eq('nor in the list', (rpt_farmers()->>'all')::numeric, 0);
SELECT t_eq('other tenant sees no consents', (SELECT count(*) FROM farmer_consents), 0);
SELECT t_eq('other tenant sees no access log', (SELECT count(*) FROM kyc_access_log), 0);
SELECT t_fails('other tenant cannot reveal', format('SELECT reveal_farmer_kyc(%L, ''AADHAAR'', ''Subsidy claim query'')', :F2), 'Farmer not found');
SELECT t_fails('other tenant cannot store KYC',
  format('SELECT set_farmer_kyc(%L, ''1111'', NULL, NULL, NULL, NULL, NULL, NULL, NULL, NULL)', :F2), 'Farmer not found');

RESET ROLE;
\echo E2E PASSED
