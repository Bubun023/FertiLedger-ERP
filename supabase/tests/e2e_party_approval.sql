-- ============================================================
-- Migration 076: party approval, GST name / LOA name on invoices, change history, party documents.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000d201'''
\set U   '''00000000-0000-0000-0000-00000000d202'''
\set O   '''00000000-0000-0000-0000-00000000d203'''
\set US  '''00000000-0000-0000-0000-00000000d204'''
\set UV  '''00000000-0000-0000-0000-00000000d205'''
\set T2  '''00000000-0000-0000-0000-00000000d211'''
\set O2  '''00000000-0000-0000-0000-00000000d213'''
\set PA  '''00000000-0000-0000-0000-00000000d2a1'''
\set PB  '''00000000-0000-0000-0000-00000000d2a2'''
\set PC  '''00000000-0000-0000-0000-00000000d2a3'''
\set PO  '''00000000-0000-0000-0000-00000000d2a4'''
\set PX  '''00000000-0000-0000-0000-00000000d2a6'''
\set L   '''00000000-0000-0000-0000-00000000d2c1'''
\set S1  '''00000000-0000-0000-0000-00000000d2e1'''
\set S2  '''00000000-0000-0000-0000-00000000d2e2'''
\set S3  '''00000000-0000-0000-0000-00000000d2e3'''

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
INSERT INTO tenants(id, slug, name) VALUES (:T, 'pa-1', 'Party Approval One'), (:T2, 'pa-2', 'Party Approval Two');
SELECT onboard_tenant(:T, 'Party Approval One');
SELECT onboard_tenant(:T2, 'Party Approval Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@pa.test'), (:US, 's@pa.test'), (:UV, 'v@pa.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES (:U, :T, 'PA Admin'), (:US, :T, 'PA Sales'), (:UV, :T, 'PA Viewer');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi PA Ltd'), (:O2, :T2, 'Other PA Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :U,  id, :O FROM roles WHERE tenant_id = :T AND name = 'SUPER_ADMIN';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :US, id, :O FROM roles WHERE tenant_id = :T AND name = 'SALES_MANAGER';
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id) SELECT :T, :UV, id, :O FROM roles WHERE tenant_id = :T AND name = 'VIEWER';
INSERT INTO locations(id, tenant_id, organisation_id, name, code, location_type) VALUES (:L, :T, :O, 'PA Godown', 'PAG', 'OWN');
-- entered by a migration / before 076: stays usable
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer) VALUES (:PO, :T, :O, 'Old Customer', 'CUSTOMER', true),
                                                                                         (:PX, :T2, :O2, 'Elsewhere', 'CUSTOMER', true);
SELECT t_txt('a party already on file is approved', (SELECT approval_status FROM parties WHERE id = :PO), 'APPROVED');

-- since 085 staff change master data only with the right given to them
INSERT INTO entry_rights(tenant_id, user_id, entry_type, can_edit, can_cancel) VALUES (:T, :US, 'parties', true, true), (:T, :US, 'farmers', true, true);
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :US, false);

-- ── 1. names (the client's own example) ──
INSERT INTO parties(id, tenant_id, organisation_id, name, proprietor_name, party_type, is_customer, addr_village, post_office, district,
                    pincode, phone, place_of_business, mfms_id, gstin, gst_concern_name, gst_proprietor_name, gst_address, approval_status)
  VALUES (:PA, :T, :O, 'KRISHI BHANDAR', 'ASHOKE DHARA', 'CUSTOMER', true, 'Kalna', 'Kalna', 'Purba Bardhaman', '713409', '9000000001',
          'Nadanghat', '484284', '19AAACM1234B1Z5', 'KRISHI BHANDAR', 'ASHOKE DHARA', 'Main Road, Kalna', 'APPROVED');
SELECT t_txt('GST name', (SELECT gst_name FROM parties WHERE id = :PA), 'KRISHI BHANDAR(ASHOKE DHARA)-484284');
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', CURRENT_DATE - 30, CURRENT_DATE + 300)));
SELECT t_txt('LOA name', (SELECT display_name FROM parties WHERE id = :PA), 'ASHOKE DHARA(KRISHI BHANDAR) - 484284');
SELECT t_txt('LOA dealer: verified by LOA', (SELECT verification_mode FROM parties WHERE id = :PA), 'LOA');
SELECT t_txt('a user cannot approve by writing the column', (SELECT approval_status FROM parties WHERE id = :PA), 'PENDING');
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_customer, verification_mode)
  VALUES (:PB, :T, :O, 'Village Shop', 'CUSTOMER', true, 'LOA');
SELECT t_txt('no GST: no GST name', (SELECT gst_name FROM parties WHERE id = :PB), NULL);
SELECT t_txt('not an LOA dealer: mode LOA dropped', (SELECT verification_mode FROM parties WHERE id = :PB), NULL);

-- ── 2. pending: only an admin may do business; approval needs admin, completeness or a note ──
RESET ROLE;
INSERT INTO sales_invoices(id, tenant_id, organisation_id, invoice_number, invoice_date, customer_id, from_location, status) VALUES
  (:S1, :T, :O, 'PA-1', CURRENT_DATE, :PA, :L, 'DRAFT'), (:S2, :T, :O, 'PA-2', CURRENT_DATE, :PA, :L, 'DRAFT'),
  (:S3, :T, :O, 'PA-3', CURRENT_DATE, :PB, :L, 'DRAFT');
SELECT t_fails('sales user cannot post for a pending party', $$UPDATE sales_invoices SET status = 'POSTED', posted_at = now(), posted_by = auth.uid() WHERE invoice_number = 'PA-1'$$, 'waiting for approval');
SELECT t_fails('ship-to is checked too', $$UPDATE sales_invoices SET customer_id = '00000000-0000-0000-0000-00000000d2a4',
  ship_to_customer_id = '00000000-0000-0000-0000-00000000d2a1', status = 'POSTED', posted_at = now(), posted_by = auth.uid() WHERE invoice_number = 'PA-1'$$, 'waiting for approval');
SELECT set_config('request.jwt.claim.sub', :U, false);
UPDATE sales_invoices SET status = 'POSTED', posted_at = now(), posted_by = auth.uid() WHERE id = :S1;
SELECT t_txt('admin may post for a pending party', (SELECT status::text FROM sales_invoices WHERE id = :S1), 'POSTED');
SET ROLE authenticated;
SELECT t_txt('bill to = GST name', (SELECT bill_to_name FROM sales_invoices WHERE id = :S1), 'KRISHI BHANDAR(ASHOKE DHARA)-484284');
SELECT t_txt('bill to address = GST address', (SELECT bill_to_address FROM sales_invoices WHERE id = :S1), 'Main Road, Kalna');
SELECT t_txt('ship to = LOA name', (SELECT ship_to_name FROM sales_invoices WHERE id = :S1), 'ASHOKE DHARA(KRISHI BHANDAR) - 484284');
SELECT t_txt('ship to address with place of business', (SELECT ship_to_full_address FROM sales_invoices WHERE id = :S1),
             'Place of business Nadanghat, AT Kalna, PO Kalna, Purba Bardhaman, 713409');
SELECT t_txt('GST register carries the GST name', (SELECT customer_name FROM vw_gst_sales_register WHERE id = :S1), 'KRISHI BHANDAR(ASHOKE DHARA)-484284');
SELECT t_txt('draft print: from the party master', (invoice_bill_ship(:S3)->>'bill_to_name'), 'Village Shop');

SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('sales user cannot approve', $$SELECT approve_parties(ARRAY['00000000-0000-0000-0000-00000000d2a1'::uuid])$$, 'Only a Super Admin');
SELECT t_fails('sales user cannot reject', $$SELECT reject_party('00000000-0000-0000-0000-00000000d2a1', 'because I say so')$$, 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_txt('missing for the LOA dealer', (SELECT array_to_string(issues, ', ') FROM rpt_party_approvals() WHERE party_id = :PA), 'LOA copy');
SELECT t_txt('missing for the shop', (SELECT array_to_string(issues, ', ') FROM rpt_party_approvals() WHERE party_id = :PB),
             'address, district, PIN, phone, how the party was verified');
SELECT t_eq('incomplete parties are not approved without a note',
            (approve_parties(ARRAY[:PA::uuid, :PB::uuid, :PX::uuid])->>'approved')::numeric, 0);
SELECT t_fails('short note refused', $$SELECT approve_parties(ARRAY['00000000-0000-0000-0000-00000000d2a1'::uuid], 'ok')$$, 'at least 10');
SELECT t_eq('another company''s party is not touched', (approve_parties(ARRAY[:PX::uuid], 'should not work at all')->>'approved')::numeric, 0);

-- ── 3. documents ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT register_party_document(:PA, 'LOA', 'LOA 2026', 'loa.pdf', 'application/pdf', 1000, 1, repeat('a', 64),
         '00000000-0000-0000-0000-00000000d201/party-00000000-0000-0000-0000-00000000d2a1/x.bin', false) AS doc \gset
SELECT t_fails('same file twice', format($$SELECT register_party_document(%L, 'LOA', NULL, 'loa.pdf', 'application/pdf', 1000, 1, repeat('a', 64), %L, false)$$,
         :PA, '00000000-0000-0000-0000-00000000d201/party-00000000-0000-0000-0000-00000000d2a1/y.bin'), 'already attached');
SELECT t_fails('unmasked Aadhaar refused', format($$SELECT register_party_document(%L, 'AADHAAR_CARD', NULL, 'a.pdf', 'application/pdf', 1000, 1, repeat('b', 64), %L, false)$$,
         :PA, '00000000-0000-0000-0000-00000000d201/party-00000000-0000-0000-0000-00000000d2a1/z.bin'), 'blacked out');
SELECT t_fails('file of another party''s folder refused', format($$SELECT register_party_document(%L, 'OTHER', NULL, 'a.pdf', 'application/pdf', 1000, 1, repeat('c', 64), %L, false)$$,
         :PA, '00000000-0000-0000-0000-00000000d201/party-00000000-0000-0000-0000-00000000d2a2/z.bin'), 'Invalid storage');
SELECT register_party_document(:PA, 'PAN_CARD', NULL, 'pan.pdf', 'application/pdf', 1000, 1, repeat('d', 64),
         '00000000-0000-0000-0000-00000000d201/party-00000000-0000-0000-0000-00000000d2a1/p.bin', false) AS pan \gset
SELECT t_fails('download needs a purpose', format($$SELECT authorise_party_document_download(%L, 'x')$$, :'doc'), 'purpose');
SELECT t_txt('download is authorised', authorise_party_document_download(:'doc', 'Checking the renewal date')->>'party_name', 'ASHOKE DHARA(KRISHI BHANDAR) - 484284');
SELECT t_fails('PAN copy needs the sensitive permission', format($$SELECT authorise_party_document_download(%L, 'Checking the PAN number')$$, :'pan'), 'identity documents');
SELECT t_fails('sales user cannot delete a document', format($$SELECT delete_party_document(%L, 'uploaded by mistake')$$, :'pan'), 'Only a Super Admin');
SELECT t_fails('no direct write', $$INSERT INTO party_documents(tenant_id) VALUES (NULL)$$, 'permission denied');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('viewer cannot add a document', format($$SELECT register_party_document(%L, 'OTHER', NULL, 'a.pdf', 'application/pdf', 1000, 1, repeat('e', 64), %L, false)$$,
         :PA, '00000000-0000-0000-0000-00000000d201/party-00000000-0000-0000-0000-00000000d2a1/v.bin'), 'permission');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT delete_party_document(:'pan', 'uploaded by mistake');
SELECT t_eq('deleted file waits for removal', (SELECT count(*) FROM pending_party_document_removals()), 1);
SELECT mark_party_document_objects_removed(ARRAY[:'pan'::uuid]);
SELECT t_eq('removed', (SELECT count(*) FROM pending_party_document_removals()), 0);
SELECT t_eq('every access is logged', (SELECT count(*) FROM kyc_access_log WHERE party_id = :PA), 4);

-- ── 4. approve, change, reject ──
SELECT t_eq('complete party approved without a note', (approve_parties(ARRAY[:PA::uuid])->>'approved')::numeric, 1);
SELECT t_eq('incomplete one with a note', (approve_parties(ARRAY[:PB::uuid], 'Papers are kept in the office')->>'approved')::numeric, 1);
SELECT t_txt('the note says what was missing', (SELECT approval_note FROM parties WHERE id = :PB),
             'Papers are kept in the office; missing: address, district, PIN, phone, how the party was verified');
SELECT set_config('request.jwt.claim.sub', :US, false);
UPDATE parties SET phone = '9000000009', phone_contact = 'Son', updated_at = now() WHERE id = :PA;
SELECT t_txt('a new phone number needs no approval', (SELECT approval_status FROM parties WHERE id = :PA), 'APPROVED');
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', CURRENT_DATE - 30, CURRENT_DATE + 300)));
SELECT t_txt('saving the same LOA needs no approval', (SELECT approval_status FROM parties WHERE id = :PA), 'APPROVED');
UPDATE parties SET credit_limit = 500000 WHERE id = :PA;
SELECT t_txt('a new credit limit does', (SELECT approval_status FROM parties WHERE id = :PA), 'PENDING');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT approve_parties(ARRAY[:PA::uuid]);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT save_party_loas(:PA, true, jsonb_build_array(t_loa('FERTILIZER', 'F05189', CURRENT_DATE - 30, CURRENT_DATE + 600)));
SELECT t_txt('a changed LOA does', (SELECT approval_status || ': ' || approval_note FROM parties WHERE id = :PA), 'PENDING: Fertilizer LOA changed after it was approved');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT approve_parties(ARRAY[:PA::uuid]);
UPDATE parties SET name = 'KRISHI BHANDAR NEW', gst_concern_name = 'KRISHI BHANDAR NEW' WHERE id = :PA;
SELECT t_txt('an admin''s change stays approved', (SELECT approval_status FROM parties WHERE id = :PA), 'APPROVED');
SELECT t_txt('the posted invoice keeps its name', (invoice_bill_ship(:S1)->>'bill_to_name'), 'KRISHI BHANDAR(ASHOKE DHARA)-484284');
SELECT t_txt('the change is in the history', (SELECT changes->'name'->>0 FROM party_change_log WHERE party_id = :PA AND changes ? 'name'), 'KRISHI BHANDAR');
SELECT t_eq('approvals are in the history', (SELECT count(*) FROM party_change_log WHERE party_id = :PA AND changes->'approval_status'->>1 = 'APPROVED'), 3);
SELECT t_fails('history cannot be written', $$DELETE FROM party_change_log$$, 'permission denied');
SELECT t_fails('reject needs a reason', format($$SELECT reject_party(%L, 'no')$$, :PB), 'reason');
SELECT reject_party(:PB, 'Trade licence is not genuine');
RESET ROLE;
SELECT t_fails('nobody posts for a rejected party', $$UPDATE sales_invoices SET status = 'POSTED', posted_at = now(), posted_by = auth.uid() WHERE invoice_number = 'PA-3'$$, 'was rejected');
SELECT set_config('request.jwt.claim.sub', :US, false);
UPDATE sales_invoices SET status = 'POSTED', posted_at = now(), posted_by = auth.uid() WHERE id = :S2;
SELECT t_txt('sales user posts for an approved party', (SELECT status::text FROM sales_invoices WHERE id = :S2), 'POSTED');

-- ── 5. duplicates ──
SET ROLE authenticated;
INSERT INTO parties(id, tenant_id, organisation_id, name, party_type, is_supplier, address, district, pincode, phone, pan)
  VALUES (:PC, :T, :O, 'Another Name', 'SUPPLIER', true, 'Main Road', 'Kolkata', '700001', '9000000002', 'AAACM1234B');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_txt('same PAN is pointed out', (SELECT array_to_string(issues, ', ') FROM rpt_party_approvals() WHERE party_id = :PC),
             'possible duplicate of ASHOKE DHARA(KRISHI BHANDAR NEW) - 484284 (same PAN)');
RESET ROLE;

-- ── 6. the list, page by page (103) ──
SET ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_eq('only the company''s own parties', (rpt_parties()->>'total')::numeric, (SELECT count(*) FROM parties WHERE tenant_id = :T AND is_active));
SELECT t_eq('another company''s party is not found', (rpt_parties(p_q => 'elsewhere')->>'total')::numeric, 0);
SELECT t_txt('words in any order, any field', rpt_parties(p_q => '  DHARA  krishi 484284 ')->'rows'->0->>'id', :PA);
SELECT t_txt('by LOA number', rpt_parties(p_q => 'f05189')->'rows'->0->>'id', :PA);
SELECT t_eq('with its LOA in the row', jsonb_array_length(rpt_parties(p_q => 'f05189')->'rows'->0->'loas'), 1);
SELECT t_txt('waiting: the ids to approve together', rpt_parties(p_approval => 'PENDING')->>'waiting', jsonb_build_array(:PC)::text);
SELECT t_txt('and what is missing', rpt_parties(p_approval => 'PENDING')->'rows'->0->>'issues', (SELECT to_jsonb(issues)::text FROM rpt_party_approvals(ARRAY[:PC::uuid])));
SELECT t_eq('only the parties asked for', (SELECT count(*) FROM rpt_party_approvals(ARRAY[:PA::uuid])), 0);
SELECT t_eq('counts stay while one approval is chosen', (rpt_parties(p_approval => 'PENDING')->'counts'->>'REJECTED')::numeric, 1);
SELECT t_eq('district', (rpt_parties(p_district => 'Kolkata', p_q => 'another')->>'total')::numeric, 1);
SELECT t_eq('a page after the last one is the last one', (rpt_parties(p_page => 99, p_size => 1)->>'page')::numeric, (rpt_parties()->>'total')::numeric);
SELECT t_eq('pages do not overlap', (SELECT count(DISTINCT rpt_parties(p_page => g, p_size => 1)->'rows'->0->>'id') FROM generate_series(1, (rpt_parties()->>'total')::int) g), (rpt_parties()->>'total')::numeric);
SELECT t_eq('nothing archived', (rpt_parties(p_archived => true)->>'total')::numeric, 0);

-- ── 7. the search box of a form (105) ──
SELECT t_txt('found by LOA number', rpt_find_parties('f05189')->'rows'->0->>'id', :PA);
SELECT t_eq('customers only', (rpt_find_parties(NULL, 'CUSTOMER')->>'total')::numeric, (SELECT count(*) FROM parties WHERE is_active AND (is_customer OR party_type IN ('CUSTOMER', 'BOTH'))));
SELECT t_txt('suppliers only', rpt_find_parties('another', 'SUPPLIER')->'rows'->0->>'id', :PC);
SELECT t_eq('a supplier is not offered as a customer', (rpt_find_parties('another name', 'CUSTOMER')->>'total')::numeric, 0);
SELECT t_eq('one shown, all counted', jsonb_array_length(rpt_find_parties(p_size => 1)->'rows') * 100 + (rpt_find_parties(p_size => 1)->>'total')::numeric, 100 + (rpt_parties()->>'total')::numeric);
SELECT t_eq('by id, whatever it is', (rpt_find_parties('nonsense', 'CUSTOMER', ARRAY[:PC::uuid])->>'total')::numeric, 1);
SELECT t_eq('never another company''s party', (rpt_find_parties(p_ids => ARRAY[:PX::uuid])->>'total')::numeric, 0);
SELECT t_eq('searches the same fields as the Parties list', (SELECT count(*) FROM parties p, jsonb_each_text(to_jsonb(p)) f(k, v), unnest(regexp_split_to_array(lower(v), '\s+')) w
  WHERE length(w) > 2 AND (rpt_find_parties(w)->>'total') IS DISTINCT FROM (rpt_parties(p_q => w)->>'total')), 0);
RESET ROLE;
\echo 'party approval: all checks passed'
