-- ============================================================
-- Migration 064: farmer KYC documents - upload rules, consent for identity copies, permission-gated and logged
-- download with a copy reference, admin delete, purge on consent withdrawal and retention, pending file removals.
-- The app server stores the encrypted file in Storage; here only the database side is exercised.
-- ============================================================
\set ON_ERROR_STOP on
\set T   '''00000000-0000-0000-0000-00000000ba01'''
\set U   '''00000000-0000-0000-0000-00000000ba02'''
\set O   '''00000000-0000-0000-0000-00000000ba03'''
\set UV  '''00000000-0000-0000-0000-00000000ba04'''
\set US  '''00000000-0000-0000-0000-00000000ba05'''
\set UB  '''00000000-0000-0000-0000-00000000ba06'''
\set UF  '''00000000-0000-0000-0000-00000000ba07'''
\set T2  '''00000000-0000-0000-0000-00000000ba11'''
\set U2  '''00000000-0000-0000-0000-00000000ba12'''
\set F1  '''00000000-0000-0000-0000-00000000baf1'''
\set F2  '''00000000-0000-0000-0000-00000000baf2'''
\set F3  '''00000000-0000-0000-0000-00000000baf3'''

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
-- what the app server sends after storing a file: path <tenant>/<farmer>/<seed>.bin, sha = stand-in of the right shape
CREATE OR REPLACE FUNCTION public.t_reg(farmer uuid, doc_type text, seed text, masked boolean DEFAULT false,
                                       mime text DEFAULT 'application/pdf', size integer DEFAULT 1000, pages integer DEFAULT 1,
                                       path text DEFAULT NULL) RETURNS uuid LANGUAGE sql AS $$
  SELECT (public.register_farmer_document(farmer, doc_type, 'Doc ' || seed, seed || '.pdf', mime, size, pages,
          md5(seed) || md5(seed || '2'),
          COALESCE(path, '00000000-0000-0000-0000-00000000ba01/' || farmer::text || '/' || seed || '.bin'), masked)).id $$;
CREATE OR REPLACE FUNCTION public.t_doc(seed text) RETURNS uuid LANGUAGE sql STABLE AS $$
  SELECT id FROM farmer_documents WHERE original_name = seed || '.pdf' ORDER BY uploaded_at DESC LIMIT 1 $$;
GRANT EXECUTE ON FUNCTION public.t_eq(text,numeric,numeric), public.t_txt(text,text,text), public.t_fails(text,text,text),
  public.t_reg(uuid,text,text,boolean,text,integer,integer,text), public.t_doc(text) TO authenticated;

-- ── setup ──
INSERT INTO tenants(id, slug, name) VALUES (:T, 'kdoc-1', 'KDoc One'), (:T2, 'kdoc-2', 'KDoc Two');
SELECT onboard_tenant(:T, 'KDoc One');
SELECT onboard_tenant(:T2, 'KDoc Two');
INSERT INTO auth.users(id, email) VALUES (:U, 'a@kdoc.test'), (:UV, 'v@kdoc.test'), (:US, 's@kdoc.test'), (:UB, 'b@kdoc.test'),
                                          (:UF, 'f@kdoc.test'), (:U2, 'o@kdoc.test');
INSERT INTO user_profiles(id, tenant_id, full_name) VALUES
  (:U, :T, 'Doc Admin'), (:UV, :T, 'Doc Viewer'), (:US, :T, 'Doc Sales'), (:UB, :T, 'Doc Branch'), (:UF, :T, 'Doc FMS'), (:U2, :T2, 'Other');
INSERT INTO organisations(id, tenant_id, legal_name) VALUES (:O, :T, 'Krishi Docs Ltd');
INSERT INTO user_roles(tenant_id, user_id, role_id, organisation_id)
  SELECT :T, v.u, r.id, :O FROM (VALUES (:U::uuid, 'SUPER_ADMIN'), (:UV::uuid, 'VIEWER'), (:US::uuid, 'SALES_MANAGER'),
                                        (:UB::uuid, 'BRANCH_ADMIN'), (:UF::uuid, 'FMS_COMPLIANCE')) v(u, rn)
  JOIN roles r ON r.tenant_id = :T AND r.name = v.rn;
INSERT INTO user_roles(tenant_id, user_id, role_id) SELECT :T2, :U2, id FROM roles WHERE tenant_id = :T2 AND name = 'SUPER_ADMIN';
INSERT INTO farmers(id, tenant_id, organisation_id, first_name, last_name, farmer_code, phone, is_active, created_at) VALUES
  (:F1, :T, :O, 'Asha', 'Mondal', 'FRM-D1', '9100000001', true, now()),
  (:F2, :T, :O, 'Gone', 'Farmer', 'FRM-D2', '9100000002', false, now()),
  (:F3, :T, :O, 'Old', 'Farmer', 'FRM-D3', '9100000003', true, now() - interval '10 years');

SET ROLE authenticated;

-- ── 1. upload rules ──
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('FMS compliance (read only) cannot upload', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'LAND_RECORD', 'x1')$$, 'farmer_kyc.update');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('a viewer cannot upload', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'LAND_RECORD', 'x1')$$, 'permission');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('file outside the farmer folder rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'LAND_RECORD', 'x1', path => 'elsewhere/x1.bin')$$, 'Invalid storage location');
SELECT t_fails('another farmer''s folder rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'LAND_RECORD', 'x1',
   path => '00000000-0000-0000-0000-00000000ba01/00000000-0000-0000-0000-00000000baf3/x1.bin')$$, 'Invalid storage location');
SELECT t_fails('GIF rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'LAND_RECORD', 'x1', mime => 'image/gif')$$, 'Only PDF, JPG or PNG');
SELECT t_fails('over 3 MB rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'LAND_RECORD', 'x1', size => 3145729)$$, 'at most 3 MB');
SELECT t_fails('more than 20 pages rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'LAND_RECORD', 'x1', pages => 21)$$, '20 pages');
SELECT t_fails('unknown type rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'PASSPORT', 'x1')$$, 'document type');
SELECT t_fails('archived farmer rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf2', 'LAND_RECORD', 'x1')$$, 'archived');
SELECT t_fails('unmasked Aadhaar copy needs consent', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'AADHAAR_CARD', 'x1')$$, 'consent');
SELECT t_fails('PAN copy needs consent', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'PAN_CARD', 'x1')$$, 'consent');
SELECT t_reg(:F1, 'AADHAAR_CARD', 'aad-masked', true);
SELECT t_reg(:F1, 'LAND_RECORD', 'land-1', true, 'image/jpeg');
SELECT t_fails('same file twice rejected', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'OTHER', 'land-1')$$, 'already attached');
SELECT t_eq('masked flag kept only for Aadhaar cards', (SELECT count(*) FROM farmer_documents WHERE aadhaar_masked), 1);
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT record_farmer_consent(:F1, 'KYC_IDENTITY', 'WRITTEN', CURRENT_DATE, 'v1', 'FORM-D1');
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_reg(:F1, 'AADHAAR_CARD', 'aad-full');
SELECT t_reg(:F1, 'PAN_CARD', 'pan-1', mime => 'image/png');
SELECT t_eq('four documents on file', (SELECT count(*) FROM farmer_documents WHERE status = 'ACTIVE'), 4);
SELECT set_config('request.jwt.claim.sub', :U, false);   -- the access log is visible to admins / auditors only
SELECT t_eq('four uploads logged', (SELECT count(*) FROM kyc_access_log WHERE action = 'UPLOAD_DOC' AND document_id IS NOT NULL), 4);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_txt('uploader recorded', (SELECT DISTINCT uploaded_by::text FROM farmer_documents), :US);
SELECT t_fails('table cannot be written directly', format($$INSERT INTO farmer_documents(tenant_id, organisation_id, farmer_id, doc_type, original_name, mime_type, size_bytes, sha256, storage_path)
   VALUES (%L, %L, %L, 'OTHER', 'x', 'application/pdf', 1, repeat('a', 64), 'p')$$, :T, :O, :F1), 'permission denied');
SELECT t_fails('status cannot be changed directly', $$UPDATE farmer_documents SET status = 'DELETED'$$, 'permission denied');

-- ── 2. download: permission, purpose, log, copy reference ──
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_eq('FMS compliance can list documents', (SELECT count(*) FROM farmer_documents), 4);
SELECT t_fails('purpose required', $$SELECT authorise_farmer_document_download(t_doc('land-1'), 'check')$$, 'purpose');
SELECT t_txt('land record download returns the file location',
  (SELECT authorise_farmer_document_download(t_doc('land-1'), 'Subsidy verification by DAO')->>'storage_path'),
  '00000000-0000-0000-0000-00000000ba01/00000000-0000-0000-0000-00000000baf1/land-1.bin');
SELECT t_txt('watermark details: who and which company',
  (SELECT j->>'user_name' || ' / ' || (j->>'company') || ' / ' || (j->>'farmer_code') || ' / ' || length(j->>'copy_ref')
     FROM (SELECT authorise_farmer_document_download(t_doc('land-1'), 'Second copy for the bank') j) x),
  'Doc FMS / Krishi Docs Ltd / FRM-D1 / 12');
SELECT t_eq('masked Aadhaar copy needs no sensitive permission',
  (SELECT count(*) FROM (SELECT authorise_farmer_document_download(t_doc('aad-masked'), 'Identity check for PoS sale')) x), 1);
SELECT t_fails('unmasked Aadhaar copy needs sensitive permission', $$SELECT authorise_farmer_document_download(t_doc('aad-full'), 'Identity check for PoS sale')$$, 'farmer_kyc_sensitive');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_eq('three downloads logged with document and purpose',
  (SELECT count(*) FROM kyc_access_log WHERE action = 'DOWNLOAD_DOC' AND document_id IS NOT NULL AND length(purpose) >= 10), 3);
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT authorise_farmer_document_download(t_doc('land-1'), 'Third copy for audit')->>'copy_ref' AS ref \gset
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_txt('copy reference points to its log entry',
  (SELECT upper(left(replace(id::text, '-', ''), 12)) FROM kyc_access_log WHERE action = 'DOWNLOAD_DOC' AND purpose = 'Third copy for audit'),
  :'ref');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT t_fails('branch admin cannot download a PAN copy', $$SELECT authorise_farmer_document_download(t_doc('pan-1'), 'Income tax verification')$$, 'farmer_kyc_sensitive');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_txt('super admin downloads the PAN copy',
  (SELECT authorise_farmer_document_download(t_doc('pan-1'), 'Income tax verification')->>'mime_type'), 'image/png');
SELECT set_config('request.jwt.claim.sub', :UV, false);
SELECT t_fails('a viewer cannot download', $$SELECT authorise_farmer_document_download(t_doc('land-1'), 'Just looking around')$$, 'read-only');

-- ── 3. delete (admin) + pending file removals ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_fails('sales manager cannot delete', $$SELECT delete_farmer_document(t_doc('land-1'), 'Uploaded by mistake')$$, 'Only a Super Admin');
SELECT set_config('request.jwt.claim.sub', :UB, false);
SELECT t_fails('reason required', $$SELECT delete_farmer_document(t_doc('land-1'), 'oops')$$, 'reason');
SELECT delete_farmer_document(t_doc('land-1'), 'Wrong farmer selected at upload');
SELECT t_txt('document marked deleted', (SELECT status || ' ' || remove_reason FROM farmer_documents WHERE id = t_doc('land-1')), 'DELETED Wrong farmer selected at upload');
SELECT t_fails('deleted document cannot be downloaded', $$SELECT authorise_farmer_document_download(t_doc('land-1'), 'Subsidy verification')$$, 'deleted');
SELECT t_fails('cannot delete twice', $$SELECT delete_farmer_document(t_doc('land-1'), 'Wrong farmer selected')$$, 'already removed');
SELECT t_eq('delete logged (branch admin sees the log)', (SELECT count(*) FROM kyc_access_log WHERE action = 'DELETE_DOC'), 1);
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_eq('one file waiting to be removed', (SELECT count(*) FROM pending_document_removals()), 1);
SELECT t_eq('active documents are never marked removed', mark_document_objects_removed(ARRAY[t_doc('aad-masked')]), 0);
SELECT t_eq('server marks the file removed', mark_document_objects_removed(ARRAY[t_doc('land-1')]), 1);
SELECT t_eq('nothing left to remove', (SELECT count(*) FROM pending_document_removals()), 0);
SELECT set_config('request.jwt.claim.sub', :UF, false);
SELECT t_fails('read-only role cannot mark removals', $$SELECT mark_document_objects_removed(ARRAY[t_doc('land-1')])$$, 'permission');

-- ── 4. withdrawing the KYC consent purges identity copies, not other documents ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_reg(:F1, 'LAND_RECORD', 'land-2');
SELECT withdraw_farmer_consent((SELECT id FROM farmer_consents WHERE farmer_id = :F1 AND purpose = 'KYC_IDENTITY' AND status = 'ACTIVE'), 'Farmer asked to remove');
SELECT t_eq('Aadhaar and PAN copies purged', (SELECT count(*) FROM farmer_documents WHERE status = 'PURGED' AND doc_type IN ('AADHAAR_CARD', 'PAN_CARD')), 3);
SELECT t_txt('land record stays', (SELECT status FROM farmer_documents WHERE id = t_doc('land-2')), 'ACTIVE');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_eq('purge logged once with the document count', (SELECT count(*) FROM kyc_access_log WHERE action = 'PURGE' AND purpose LIKE '%(3 document(s))'), 1);
SELECT t_eq('three purged files waiting to be removed', (SELECT count(*) FROM pending_document_removals()), 3);

-- ── 5. retention purges all documents of inactive farmers ──
SELECT set_config('request.jwt.claim.sub', :US, false);
SELECT t_reg(:F3, 'OTHER', 'old-1');
SELECT set_config('request.jwt.claim.sub', :U, false);
SELECT t_eq('dry run lists the old farmer only', (SELECT count(*) FROM run_kyc_retention(false) WHERE farmer_code = 'FRM-D3'), 1);
SELECT t_eq('dry run changes nothing', (SELECT count(*) FROM farmer_documents WHERE id = t_doc('old-1') AND status = 'ACTIVE'), 1);
SELECT t_eq('the recent farmer is not a candidate', (SELECT count(*) FROM run_kyc_retention(false) WHERE farmer_code = 'FRM-D1'), 0);
SELECT t_eq('apply purges', (SELECT count(*) FROM run_kyc_retention(true) WHERE purged), 1);
SELECT t_txt('old farmer''s document purged', (SELECT status FROM farmer_documents WHERE id = t_doc('old-1')), 'PURGED');
SELECT t_eq('retention purge logged', (SELECT count(*) FROM kyc_access_log WHERE action = 'PURGE' AND farmer_id = :F3 AND purpose LIKE 'Retention%'), 1);

-- ── 6. isolation ──
SELECT set_config('request.jwt.claim.sub', :U2, false);
SELECT t_eq('other company sees no documents', (SELECT count(*) FROM farmer_documents), 0);
SELECT t_eq('other company has nothing to remove', (SELECT count(*) FROM pending_document_removals()), 0);
SELECT t_fails('other company cannot download ours', $$SELECT authorise_farmer_document_download(
   (SELECT id FROM farmer_documents LIMIT 1), 'Some purpose here')$$, 'not found');
SELECT t_fails('other company cannot register on our farmer', $$SELECT t_reg('00000000-0000-0000-0000-00000000baf1', 'OTHER', 'zz')$$, 'not found');

RESET ROLE;
\echo E2E PASSED
