-- ============================================================
-- Migration 071: party and farmer master (client sheet 10-11-26).
-- Display names, PAN / state code from the GSTIN, LOAs (format, letter, dates, MFMS ID, one per category,
-- verification by admins only and reset on change, archive when unticked, re-use of a number), fertilizer sale
-- eligibility with a verified LOA, Independent / Linked farmers (only non-LOA customers), viewers blocked.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000c201'''
\set U   '''00000000-0000-0000-0000-00000000c202'''
\set O   '''00000000-0000-0000-0000-00000000c203'''
\set US  '''00000000-0000-0000-0000-00000000c204'''
\set UV  '''00000000-0000-0000-0000-00000000c205'''
\set T2  '''00000000-0000-0000-0000-00000000c211'''
\set O2  '''00000000-0000-0000-0000-00000000c213'''
\set PA  '''00000000-0000-0000-0000-00000000c2a1'''
\set PB  '''00000000-0000-0000-0000-00000000c2a2'''
\set PC  '''00000000-0000-0000-0000-00000000c2a3'''
\set PD  '''00000000-0000-0000-0000-00000000c2a4'''
\set PS  '''00000000-0000-0000-0000-00000000c2a5'''
\set PX  '''00000000-0000-0000-0000-00000000c2a6'''
\set PR  '''00000000-0000-0000-0000-00000000c2b1'''
\set F1  '''00000000-0000-0000-0000-00000000c2f1'''
\set F2  '''00000000-0000-0000-0000-00000000c2f2'''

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

-- one LOA entry as the server action sends it
CREATE OR REPLACE FUNCTION public.t_loa(typ text, num text, issue date, expiry date, renewal date DEFAULT NULL, verified boolean DEFAULT false)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT jsonb_build_object('type', typ, 'number', num, 'issue_date', issue, 'renewal_date', renewal,
                            'expiry_date', expiry, 'verified', verified) $$;
GRANT EXECUTE ON FUNCTION public.t_loa(text,text,date,date,date,boolean) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'pm-1', 'Party Master One'), (:T2, 'pm-2', 'Party Master Two');
SELECT onboard_tenant(:T, 'Party Master One');
SELECT onboard_tenant(:T2, 'Party Master Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@pm.test'), (:US, 's@pm.test'), (:UV, 'v@pm.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'PM Admin'), (:US, :T, 'PM Sales'), (:UV, :T, 'PM Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi PM Ltd'), (:O2, :T2, 'Other PM Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
-- a party of another company (for the cross-tenant link check)
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer) VALUES (:PX, :T2, :O2, 'Elsewhere Traders', 'CUSTOMER', true);
INSERT INTO products(id, tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate)
  VALUES (:PR, :T, :O, 'PM Urea 45kg', 'FERTILIZER', '3102', 'BAG', 5);

-- since 085 staff change master data only with the right given to them
INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel) VALUES (:T, :US, 'parties', true, true), (:T, :US, 'farmers', true, true);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :US, false);

-- ── 1. display name and GST derivation ──
INSERT INTO parties(id, tenant_id, organisation_id, name, proprietor_name, party_type, is_customer, addr_village, district, sub_division,
                    gstin, fert_authorization)
  VALUES (:PA, :T, :O, 'Maa Tara Traders', 'Ramesh Ghosh', 'CUSTOMER', true, 'Kalna', 'Purba Bardhaman', 'Kalna', ' 19aaacm1234b1z5 ', 'RETAILER');
SELECT t_txt('non-LOA party: proprietor(concern) - village', (SELECT display_name FROM parties WHERE id = :PA), 'Ramesh Ghosh(Maa Tara Traders) - Kalna');
SELECT t_txt('GSTIN cleaned and upper-cased', (SELECT gstin FROM parties WHERE id = :PA), '19AAACM1234B1Z5');
SELECT t_txt('PAN taken from the GSTIN', (SELECT pan FROM parties WHERE id = :PA), 'AAACM1234B');
SELECT t_txt('state code taken from the GSTIN', (SELECT state_code FROM parties WHERE id = :PA), '19');

INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_supplier, pan)
  VALUES (:PS, :T, :O, 'IFFCO Ltd', 'SUPPLIER', true, 'AAAAI1111A');
SELECT t_txt('no proprietor, no village: just the concern', (SELECT display_name FROM parties WHERE id = :PS), 'IFFCO Ltd');
SELECT t_txt('typed PAN kept without a GSTIN', (SELECT pan FROM parties WHERE id = :PS), 'AAAAI1111A');
UPDATE parties SET gstin = '19AAAAI2222B1Z1' WHERE id = :PS;
SELECT t_txt('a GSTIN added later overrides the PAN', (SELECT pan FROM parties WHERE id = :PS), 'AAAAI2222B');
UPDATE parties SET addr_village = 'Haldia' WHERE id = :PS;
SELECT t_txt('display name follows an address edit', (SELECT display_name FROM parties WHERE id = :PS), 'IFFCO Ltd - Haldia');
UPDATE parties SET display_name = 'Fake' WHERE id = :PS;
SELECT t_txt('display name cannot be typed in', (SELECT display_name FROM parties WHERE id = :PS), 'IFFCO Ltd - Haldia');

SELECT t_fails('MFMS ID must be 6-7 digits', format('UPDATE parties SET mfms_id = %L WHERE id = %L', '12345', :PA), 'parties_mfms_id_format');
SELECT t_fails('MFMS ID digits only', format('UPDATE parties SET mfms_id = %L WHERE id = %L', '12345A7', :PA), 'parties_mfms_id_format');

-- ── 2. LOA rules ──
SELECT t_fails('applicable needs at least one LOA', format('SELECT save_party_loas(%L, true, %L)', :PA, '[]'), 'tick at least one');
SELECT t_fails('a fertilizer LOA needs the MFMS ID',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t_loa('FERTILIZER', 'F05189', '2024-04-01', '2029-03-31'))), 'MFMS ID');
UPDATE parties SET mfms_id = ' 1234567 ' WHERE id = :PA;
SELECT t_txt('MFMS ID trimmed', (SELECT mfms_id FROM parties WHERE id = :PA), '1234567');
SELECT t_fails('LOA number: letter + 5 digits',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t_loa('FERTILIZER', 'F0518', '2024-04-01', '2029-03-31'))), '5 digits');
SELECT t_fails('LOA letter must match the category',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t_loa('PESTICIDE', 'F05189', '2024-04-01', '2029-03-31'))), 'must start with P');
SELECT t_fails('expiry before issue',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t_loa('SEED', 'S00001', '2024-04-01', '2024-03-31'))), 'before the issue date');
SELECT t_fails('renewal outside the validity',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t_loa('SEED', 'S00001', '2024-04-01', '2029-03-31', '2030-01-01'))), 'renewal date');
SELECT t_fails('dates are required',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(jsonb_build_object('type', 'SEED', 'number', 'S00001'))), 'issue date');
SELECT t_fails('one LOA per category',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t_loa('SEED', 'S00001', '2024-04-01', '2029-03-31'), t_loa('SEED', 'S00002', '2024-04-01', '2029-03-31'))), 'Only one Seed');
SELECT t_fails('only an admin can verify',
  format('SELECT save_party_loas(%L, true, %L)', :PA, jsonb_build_array(t_loa('FERTILIZER', 'F05189', '2024-04-01', '2029-03-31', NULL, true))), 'Super Admin or Branch Admin');
SELECT t_fails('an LOA is entered on the party only',
  format('INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, party_id, is_loa) VALUES (%L, %L, %L, %L, CURRENT_DATE, CURRENT_DATE + 1, %L, true)',
         :T, :O, 'P12345', 'FERTILIZER', :PA), 'form of its party');
RESET ROLE;
SELECT t_fails('the format is also a table rule',
  format('INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, party_id, is_loa) VALUES (%L, %L, %L, %L, CURRENT_DATE, CURRENT_DATE + 1, %L, true)',
         :T, :O, 'P12345', 'FERTILIZER', :PA), 'licences_loa_format');
SET ROLE authenticated;

SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'f05189', '2024-04-01', '2029-03-31'),
                                                    t_loa('PESTICIDE', 'P00417', '2024-04-01', '2029-03-31', '2026-04-01')));
SELECT t_txt('LOA party: proprietor(concern) - MFMS, pesticide LOA', (SELECT display_name FROM parties WHERE id = :PA),
             'Ramesh Ghosh(Maa Tara Traders) - 1234567, P00417');
SELECT t_eq('two LOAs saved', (SELECT count(*) FROM licences WHERE party_id = :PA AND is_loa AND is_active), 2);
SELECT t_txt('LOA number upper-cased', (SELECT licence_number FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER' AND is_active), 'F05189');
SELECT t_txt('new LOA is unverified', (SELECT verification_status::text FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER' AND is_active), 'UNVERIFIED');
SELECT t_txt('LOA linked for the eligibility check', (SELECT entity_type::text || '/' || (entity_id = :PA)::text FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER' AND is_active), 'PARTY/true');
SELECT t_txt('renewal date kept', (SELECT renewal_date::text FROM licences WHERE party_id = :PA AND licence_type = 'PESTICIDE' AND is_active), '2026-04-01');
SELECT t_txt('unverified LOA: fertilizer sale is on HOLD', (SELECT verdict FROM sale_eligibility(:PA, :PR, CURRENT_DATE)), 'HOLD');

-- the admin verifies the fertilizer LOA
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', '2024-04-01', '2029-03-31', NULL, true),
                                                    t_loa('PESTICIDE', 'P00417', '2024-04-01', '2029-03-31', '2026-04-01')));
SELECT t_txt('admin verified the LOA', (SELECT verification_status::text FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER' AND is_active), 'VERIFIED');
SELECT t_txt('verified by the admin', (SELECT (verified_by = :U)::text FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER' AND is_active), 'true');
SELECT t_txt('verified LOA: fertilizer sale ALLOWED', (SELECT verdict FROM sale_eligibility(:PA, :PR, CURRENT_DATE)), 'ALLOW');

-- sales saves the party again unchanged: verification stays; changing the expiry resets it
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', '2024-04-01', '2029-03-31'),
                                                    t_loa('PESTICIDE', 'P00417', '2024-04-01', '2029-03-31', '2026-04-01')));
SELECT t_txt('unchanged LOA stays verified', (SELECT verification_status::text FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER' AND is_active), 'VERIFIED');
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', '2024-04-01', '2030-03-31'),
                                                    t_loa('PESTICIDE', 'P00417', '2024-04-01', '2029-03-31', '2026-04-01')));
SELECT t_txt('changed dates need verifying again', (SELECT verification_status::text FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER' AND is_active), 'UNVERIFIED');
SELECT t_eq('still one fertilizer LOA row (updated, not added)', (SELECT count(*) FROM licences WHERE party_id = :PA AND licence_type = 'FERTILIZER'), 1);

-- an expired LOA is stored as EXPIRED and blocks
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer, mfms_id, fert_authorization)
  VALUES (:PB, :T, :O, 'Old Licence Agro', 'CUSTOMER', true, '765432', 'RETAILER');
SELECT save_party_loas(:PB, true, jsonb_build_array(t_loa('FERTILIZER', 'F11111', '2019-04-01', '2024-03-31')));
SELECT t_txt('past expiry stored as EXPIRED', (SELECT status::text FROM licences WHERE party_id = :PB AND is_loa AND is_active), 'EXPIRED');
SELECT t_txt('no proprietor: concern - MFMS ID', (SELECT display_name FROM parties WHERE id = :PB), 'Old Licence Agro - 765432');

-- the same LOA number cannot belong to two parties
SELECT t_fails('duplicate LOA number across parties',
  format('SELECT save_party_loas(%L, true, %L)', :PB, jsonb_build_array(t_loa('PESTICIDE', 'P00417', '2024-04-01', '2029-03-31'))), 'already recorded');

-- unticking a category archives its LOA; ticking it again with the same number brings the row back
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', '2024-04-01', '2030-03-31')));
SELECT t_eq('pesticide LOA archived', (SELECT count(*) FROM licences WHERE party_id = :PA AND licence_type = 'PESTICIDE' AND is_active), 0);
SELECT t_eq('archived row kept for history', (SELECT count(*) FROM licences WHERE party_id = :PA AND licence_type = 'PESTICIDE'), 1);
SELECT t_txt('display name drops the archived LOA', (SELECT display_name FROM parties WHERE id = :PA), 'Ramesh Ghosh(Maa Tara Traders) - 1234567');
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', '2024-04-01', '2030-03-31'),
                                                    t_loa('PESTICIDE', 'P00417', '2024-04-01', '2029-03-31')));
SELECT t_eq('same number re-ticked: the old row is reused', (SELECT count(*) FROM licences WHERE party_id = :PA AND licence_type = 'PESTICIDE'), 1);
SELECT t_eq('and it is active again', (SELECT count(*) FROM licences WHERE party_id = :PA AND licence_type = 'PESTICIDE' AND is_active), 1);

-- a licence entered earlier on the Licences screen with the same number is taken over as the LOA
INSERT INTO parties(id, tenant_id, organisation_id, name, proprietor_name, party_type, is_customer, mfms_id)
  VALUES (:PD, :T, :O, 'Seed House', 'Anil Das', 'CUSTOMER', true, NULL);
INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, entity_type, entity_id, party_id)
  VALUES (:T, :O, 'S20202', 'SEED', '2025-01-01', '2028-12-31', 'PARTY', :PD, :PD);
SELECT save_party_loas(:PD, true, jsonb_build_array(t_loa('SEED', 'S20202', '2025-01-01', '2028-12-31')));
SELECT t_eq('existing licence adopted, not duplicated', (SELECT count(*) FROM licences WHERE party_id = :PD), 1);
SELECT t_txt('adopted licence is now the LOA', (SELECT is_loa::text FROM licences WHERE party_id = :PD), 'true');
SELECT t_txt('seed-only LOA party (no MFMS needed)', (SELECT display_name FROM parties WHERE id = :PD), 'Anil Das(Seed House) - S20202');

-- LOA switched off: every LOA archived, name back to the village form
UPDATE parties SET addr_village = 'Katwa' WHERE id = :PD;
SELECT save_party_loas(:PD, false, NULL);
SELECT t_eq('LOA not applicable: LOAs archived', (SELECT count(*) FROM licences WHERE party_id = :PD AND is_active), 0);
SELECT t_txt('display name back to village', (SELECT display_name FROM parties WHERE id = :PD), 'Anil Das(Seed House) - Katwa');
SELECT t_txt('flag stored', (SELECT loa_applicable::text FROM parties WHERE id = :PD), 'false');

-- ── 3. farmers: Independent / Linked ──
INSERT INTO parties(id, tenant_id, organisation_id, name, proprietor_name, party_type, is_customer, is_supplier, addr_village)
  VALUES (:PC, :T, :O, 'Gram Seva Kendra', 'Bimal Roy', 'CUSTOMER', true, false, 'Purbasthali');
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, farmer_code, post_office, police_station)
  VALUES (:F1, :T, :O, 'Haru', 'Mondal', 'FRM-C2-1', 'Nadanghat', 'Purbasthali');
SELECT t_txt('farmer defaults to INDEPENDENT', (SELECT farmer_type FROM farmers WHERE id = :F1), 'INDEPENDENT');
SELECT t_txt('PO / PS stored and readable', (SELECT post_office || '/' || police_station FROM farmers WHERE id = :F1), 'Nadanghat/Purbasthali');
SELECT t_fails('LINKED needs a retailer', format('UPDATE farmers SET farmer_type = %L WHERE id = %L', 'LINKED', :F1), 'farmers_type_link');
SELECT t_fails('INDEPENDENT cannot carry a retailer', format('UPDATE farmers SET linked_retailer_id = %L WHERE id = %L', :PC, :F1), 'farmers_type_link');
SELECT t_fails('farmer type is INDEPENDENT or LINKED', format('UPDATE farmers SET farmer_type = %L WHERE id = %L', 'OTHER', :F1), 'farmers_type_link');
SELECT t_fails('cannot link to an LOA party',
  format('UPDATE farmers SET farmer_type = %L, linked_retailer_id = %L WHERE id = %L', 'LINKED', :PA, :F1), 'holds an LOA');
SELECT t_fails('cannot link to a non-customer',
  format('UPDATE farmers SET farmer_type = %L, linked_retailer_id = %L WHERE id = %L', 'LINKED', :PS, :F1), 'not a customer');
SELECT t_fails('cannot link to another company''s party',
  format('UPDATE farmers SET farmer_type = %L, linked_retailer_id = %L WHERE id = %L', 'LINKED', :PX, :F1), 'not found');
UPDATE farmers SET farmer_type = 'LINKED', linked_retailer_id = :PC WHERE id = :F1;
SELECT t_txt('linked to a non-LOA retailer', (SELECT (linked_retailer_id = :PC)::text FROM farmers WHERE id = :F1), 'true');
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, farmer_code, farmer_type, linked_retailer_id)
  VALUES (:F2, :T, :O, 'Sona', 'Bibi', 'FRM-C2-2', 'LINKED', :PD);
SELECT t_txt('a party whose LOA was switched off can take linked farmers', (SELECT farmer_type FROM farmers WHERE id = :F2), 'LINKED');
-- an existing link is not re-checked on unrelated edits, even after the retailer gets an LOA
SELECT set_config('request.jwt.claim.sub', :U, false);
UPDATE parties SET mfms_id = '2345678' WHERE id = :PC;
SELECT save_party_loas(:PC, true, jsonb_build_array(t_loa('FERTILIZER', 'F07007', '2025-01-01', '2029-12-31')));
SELECT set_config('request.jwt.claim.sub', :US, false);
UPDATE farmers SET village = 'Nadanghat' WHERE id = :F1;
SELECT t_txt('unrelated edit of a linked farmer still works', (SELECT village FROM farmers WHERE id = :F1), 'Nadanghat');
UPDATE farmers SET farmer_type = 'INDEPENDENT', linked_retailer_id = NULL WHERE id = :F1;
SELECT t_txt('unlinked again', (SELECT farmer_type FROM farmers WHERE id = :F1), 'INDEPENDENT');

-- ── 4. viewers cannot change anything ──
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_eq('viewer reads parties', (SELECT count(*) FROM parties WHERE id = :PA), 1);
SELECT t_eq('viewer reads farmer PO', (SELECT count(*) FROM farmers WHERE post_office = 'Nadanghat'), 1);
SELECT t_fails('viewer cannot save LOAs',
  format('SELECT save_party_loas(%L, false, NULL)', :PA), 'do not have the right');
SELECT t_fails('viewer cannot link farmers',
  format('UPDATE farmers SET farmer_type = %L, linked_retailer_id = %L WHERE id = %L', 'LINKED', :PD, :F1), 'read-only');

RESET ROLE;
SELECT t_eq('LOA flag unchanged after the viewer attempt', (SELECT count(*) FROM parties WHERE id = :PA AND loa_applicable), 1);
\echo 'e2e_party_master: ALL PASSED'
