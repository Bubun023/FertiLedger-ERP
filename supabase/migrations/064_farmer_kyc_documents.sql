-- ============================================================
-- 064: farmer KYC documents (upload, watermarked download, deletion, purge)
--      (docs/srs/agri-wholesale-addendum.md section 7: "Watermark downloaded KYC documents")
--
-- * The FILE never reaches the database. The app server encrypts it (AES-256-GCM, key from KYC_ENCRYPTION_KEY)
--   and puts it in the private Supabase Storage bucket "kyc-documents" with the service key; the bucket has no
--   policies, so no user can read it directly. This table only describes the documents.
-- * register_farmer_document: farmer_kyc.create/update; Aadhaar card copies need an active KYC_IDENTITY consent
--   unless the uploader confirms the first 8 digits are masked; PAN card copies always need it.
-- * authorise_farmer_document_download: farmer_kyc.read, plus farmer_kyc_sensitive.read for PAN cards and
--   unmasked Aadhaar cards; a written purpose; logged. It returns a copy reference that the server prints in the
--   watermark of the downloaded copy, so a leaked copy can be traced to the user, time and purpose.
-- * delete_farmer_document: admin only, with a reason. Withdrawing the KYC consent purges the identity
--   documents; the retention run purges all documents of farmers inactive for the retention period.
--   Deleted / purged documents are listed by pending_document_removals until the server has removed the file.
-- ============================================================

-- ── 1. Table ──────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS farmer_documents (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         uuid NOT NULL REFERENCES tenants(id),
  organisation_id   uuid NOT NULL REFERENCES organisations(id),
  farmer_id         uuid NOT NULL REFERENCES farmers(id),
  doc_type          text NOT NULL CHECK (doc_type IN ('AADHAAR_CARD', 'PAN_CARD', 'LAND_RECORD', 'KCC', 'BANK_PASSBOOK',
                                                      'CONSENT_FORM', 'PHOTO', 'OTHER')),
  title             text,
  original_name     text NOT NULL,
  mime_type         text NOT NULL CHECK (mime_type IN ('application/pdf', 'image/jpeg', 'image/png')),
  size_bytes        integer NOT NULL CHECK (size_bytes > 0 AND size_bytes <= 3145728),
  page_count        integer NOT NULL DEFAULT 1 CHECK (page_count BETWEEN 1 AND 20),
  sha256            text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  storage_path      text NOT NULL UNIQUE,
  aadhaar_masked    boolean NOT NULL DEFAULT false,
  status            text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'DELETED', 'PURGED')),
  uploaded_by       uuid REFERENCES auth.users(id),
  uploaded_at       timestamptz NOT NULL DEFAULT now(),
  removed_by        uuid REFERENCES auth.users(id),
  removed_at        timestamptz,
  remove_reason     text,
  object_removed_at timestamptz
);
CREATE INDEX IF NOT EXISTS idx_farmer_docs_farmer ON farmer_documents(farmer_id, status);
CREATE INDEX IF NOT EXISTS idx_farmer_docs_pending ON farmer_documents(tenant_id) WHERE status <> 'ACTIVE' AND object_removed_at IS NULL;
-- the same file twice on one farmer is a mistake
CREATE UNIQUE INDEX IF NOT EXISTS uq_farmer_docs_sha ON farmer_documents(farmer_id, sha256) WHERE status = 'ACTIVE';

ALTER TABLE farmer_documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS fd_select ON farmer_documents;
CREATE POLICY fd_select ON farmer_documents FOR SELECT
  USING (tenant_id = public.get_tenant_id() AND public.has_permission('farmer_kyc', 'read'));
REVOKE ALL ON farmer_documents FROM anon, authenticated;
GRANT SELECT ON farmer_documents TO authenticated;

-- access log knows the document actions
ALTER TABLE kyc_access_log DROP CONSTRAINT IF EXISTS kyc_access_log_action_check;
ALTER TABLE kyc_access_log ADD CONSTRAINT kyc_access_log_action_check CHECK (action IN (
  'SET_AADHAAR', 'SET_PAN', 'VIEW_AADHAAR', 'VIEW_PAN', 'PURGE', 'EXPORT', 'CONSENT_RECORDED', 'CONSENT_WITHDRAWN', 'SETTINGS',
  'UPLOAD_DOC', 'DOWNLOAD_DOC', 'DELETE_DOC'));
ALTER TABLE kyc_access_log ADD COLUMN IF NOT EXISTS document_id uuid REFERENCES farmer_documents(id);

-- ── 2. Upload ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.register_farmer_document(
  p_farmer uuid, p_doc_type text, p_title text, p_original_name text, p_mime text, p_size integer, p_pages integer,
  p_sha256 text, p_storage_path text, p_aadhaar_masked boolean)
RETURNS farmer_documents LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  f farmers%ROWTYPE;
  d farmer_documents%ROWTYPE;
BEGIN
  IF NOT (public.has_permission('farmer_kyc', 'create') OR public.has_permission('farmer_kyc', 'update')) THEN
    RAISE EXCEPTION 'You do not have permission to add farmer documents (farmer_kyc.update)' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO f FROM farmers WHERE id = p_farmer AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Farmer not found'; END IF;
  IF NOT f.is_active THEN RAISE EXCEPTION 'This farmer is archived: documents cannot be added'; END IF;
  IF p_doc_type IS NULL OR p_doc_type NOT IN ('AADHAAR_CARD', 'PAN_CARD', 'LAND_RECORD', 'KCC', 'BANK_PASSBOOK', 'CONSENT_FORM', 'PHOTO', 'OTHER') THEN
    RAISE EXCEPTION 'Choose the document type';
  END IF;
  IF p_mime IS NULL OR p_mime NOT IN ('application/pdf', 'image/jpeg', 'image/png') THEN
    RAISE EXCEPTION 'Only PDF, JPG or PNG files can be uploaded';
  END IF;
  IF p_size IS NULL OR p_size <= 0 OR p_size > 3145728 THEN RAISE EXCEPTION 'The file must be at most 3 MB'; END IF;
  IF p_pages IS NULL OR p_pages < 1 OR p_pages > 20 THEN RAISE EXCEPTION 'A document can have at most 20 pages'; END IF;
  IF p_sha256 IS NULL OR p_sha256 !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'File fingerprint is missing'; END IF;
  -- the server stores files under <tenant>/<farmer>/
  IF p_storage_path IS NULL OR p_storage_path NOT LIKE f.tenant_id::text || '/' || f.id::text || '/%' THEN
    RAISE EXCEPTION 'Invalid storage location';
  END IF;
  IF p_doc_type = 'PAN_CARD' OR (p_doc_type = 'AADHAAR_CARD' AND NOT COALESCE(p_aadhaar_masked, false)) THEN
    IF NOT EXISTS (SELECT 1 FROM farmer_consents WHERE farmer_id = p_farmer AND purpose = 'KYC_IDENTITY' AND status = 'ACTIVE') THEN
      RAISE EXCEPTION 'Record the farmer''s written consent (KYC / identity) before keeping a copy of their % (or upload an Aadhaar copy with the first 8 digits masked)',
        CASE p_doc_type WHEN 'PAN_CARD' THEN 'PAN card' ELSE 'Aadhaar card' END;
    END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM farmer_documents WHERE farmer_id = p_farmer AND sha256 = p_sha256 AND status = 'ACTIVE') THEN
    RAISE EXCEPTION 'This file is already attached to this farmer';
  END IF;

  INSERT INTO farmer_documents(tenant_id, organisation_id, farmer_id, doc_type, title, original_name, mime_type, size_bytes,
                               page_count, sha256, storage_path, aadhaar_masked, uploaded_by)
  VALUES (f.tenant_id, f.organisation_id, f.id, p_doc_type, NULLIF(btrim(p_title), ''), left(btrim(p_original_name), 200), p_mime,
          p_size, p_pages, p_sha256, p_storage_path, p_doc_type = 'AADHAAR_CARD' AND COALESCE(p_aadhaar_masked, false), auth.uid())
  RETURNING * INTO d;
  INSERT INTO kyc_access_log(tenant_id, organisation_id, farmer_id, document_id, action, purpose, user_id)
  VALUES (f.tenant_id, f.organisation_id, f.id, d.id, 'UPLOAD_DOC', p_doc_type, auth.uid());
  RETURN d;
END $$;

-- ── 3. Download (authorised, purpose, logged, traceable) ──────
CREATE OR REPLACE FUNCTION public.authorise_farmer_document_download(p_doc uuid, p_purpose text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  d     farmer_documents%ROWTYPE;
  f     farmers%ROWTYPE;
  v_log uuid;
BEGIN
  PERFORM public.require_permission('farmer_kyc', 'read');
  SELECT * INTO d FROM farmer_documents WHERE id = p_doc AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Document not found'; END IF;
  IF d.status <> 'ACTIVE' THEN RAISE EXCEPTION 'This document was % and can no longer be downloaded', lower(d.status); END IF;
  IF (d.doc_type = 'PAN_CARD' OR (d.doc_type = 'AADHAAR_CARD' AND NOT d.aadhaar_masked))
     AND NOT public.has_permission('farmer_kyc_sensitive', 'read') THEN
    RAISE EXCEPTION 'You do not have permission to download identity documents (farmer_kyc_sensitive.read)' USING ERRCODE = '42501';
  END IF;
  IF length(btrim(COALESCE(p_purpose, ''))) < 10 THEN RAISE EXCEPTION 'Give the purpose of the download (at least 10 characters)'; END IF;
  SELECT * INTO f FROM farmers WHERE id = d.farmer_id;
  INSERT INTO kyc_access_log(tenant_id, organisation_id, farmer_id, document_id, action, purpose, user_id)
  VALUES (d.tenant_id, d.organisation_id, d.farmer_id, d.id, 'DOWNLOAD_DOC', btrim(p_purpose), auth.uid())
  RETURNING id INTO v_log;
  RETURN jsonb_build_object(
    'storage_path', d.storage_path, 'mime_type', d.mime_type, 'doc_type', d.doc_type, 'original_name', d.original_name,
    'sha256', d.sha256, 'farmer_code', f.farmer_code, 'farmer_name', btrim(f.first_name || ' ' || COALESCE(f.last_name, '')),
    'copy_ref', upper(left(replace(v_log::text, '-', ''), 12)), 'log_id', v_log,
    'user_name', COALESCE((SELECT full_name FROM user_profiles WHERE id = auth.uid()), (SELECT email FROM auth.users WHERE id = auth.uid())),
    'company', (SELECT legal_name FROM organisations WHERE id = d.organisation_id));
END $$;

-- ── 4. Delete / purge ─────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.delete_farmer_document(p_doc uuid, p_reason text)
RETURNS farmer_documents LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d farmer_documents%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can delete a KYC document';
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give the reason for deleting (at least 10 characters)'; END IF;
  UPDATE farmer_documents SET status = 'DELETED', removed_by = auth.uid(), removed_at = now(), remove_reason = btrim(p_reason)
   WHERE id = p_doc AND tenant_id = public.get_tenant_id() AND status = 'ACTIVE'
  RETURNING * INTO d;
  IF NOT FOUND THEN RAISE EXCEPTION 'Document not found (or already removed)'; END IF;
  INSERT INTO kyc_access_log(tenant_id, organisation_id, farmer_id, document_id, action, purpose, user_id)
  VALUES (d.tenant_id, d.organisation_id, d.farmer_id, d.id, 'DELETE_DOC', btrim(p_reason), auth.uid());
  RETURN d;
END $$;

-- marks documents purged (the file itself is removed by the server afterwards); returns how many
CREATE OR REPLACE FUNCTION public._purge_farmer_documents(p_farmer uuid, p_identity_only boolean, p_reason text)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE n integer;
BEGIN
  UPDATE farmer_documents SET status = 'PURGED', removed_at = now(), removed_by = auth.uid(), remove_reason = p_reason
   WHERE farmer_id = p_farmer AND status = 'ACTIVE'
     AND (NOT p_identity_only OR doc_type IN ('AADHAAR_CARD', 'PAN_CARD'));
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public._purge_farmer_documents(uuid, boolean, text) FROM PUBLIC, anon, authenticated;

-- 062's purge (stored numbers) now also purges the identity documents: used by consent withdrawal
CREATE OR REPLACE FUNCTION public._purge_farmer_kyc(p_farmer uuid, p_reason text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_had boolean; v_docs integer;
BEGIN
  SELECT (aadhaar_encrypted IS NOT NULL OR pan_encrypted IS NOT NULL OR aadhaar_hash IS NOT NULL OR pan_hash IS NOT NULL)
    INTO v_had FROM farmers WHERE id = p_farmer;
  v_docs := public._purge_farmer_documents(p_farmer, true, p_reason);
  IF COALESCE(v_had, false) THEN
    UPDATE farmers SET aadhaar_encrypted = NULL, aadhaar_hash = NULL, pan_encrypted = NULL, pan_hash = NULL,
           kyc_purged_at = now(), kyc_purge_reason = p_reason,
           kyc_status = CASE WHEN kyc_status IN ('COMPLETE', 'VERIFIED') THEN 'PARTIAL'::kyc_status_enum ELSE kyc_status END
     WHERE id = p_farmer;
  END IF;
  IF NOT COALESCE(v_had, false) AND v_docs = 0 THEN RETURN false; END IF;
  PERFORM public._kyc_log(p_farmer, 'PURGE', p_reason || CASE WHEN v_docs > 0 THEN format(' (%s document(s))', v_docs) ELSE '' END);
  RETURN true;
END $$;
REVOKE ALL ON FUNCTION public._purge_farmer_kyc(uuid, text) FROM PUBLIC, anon, authenticated;

-- retention: farmers with stored numbers OR documents, inactive for the retention period, nothing pending
CREATE OR REPLACE FUNCTION public.run_kyc_retention(p_apply boolean DEFAULT false)
RETURNS TABLE(farmer_id uuid, farmer_code text, farmer_name text, last_activity date, purged boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org    uuid := public._my_org();
  v_years  int;
  v_reason text;
  v_docs   integer;
  v_nums   boolean;
  r        record;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can run KYC retention';
  END IF;
  v_years := public._kyc_setting(v_org, 'kyc_retention_years', '8')::int;
  v_reason := format('Retention: no activity for %s years', v_years);
  FOR r IN
    SELECT f.id, f.farmer_code, btrim(f.first_name || ' ' || COALESCE(f.last_name, '')) AS nm,
           COALESCE((SELECT max(s.sale_date) FROM farmer_sales s WHERE s.farmer_id = f.id), f.created_at::date) AS last_act
      FROM farmers f
     WHERE f.tenant_id = public.get_tenant_id() AND f.organisation_id = v_org
       AND (f.aadhaar_encrypted IS NOT NULL OR f.pan_encrypted IS NOT NULL
            OR EXISTS (SELECT 1 FROM farmer_documents d WHERE d.farmer_id = f.id AND d.status = 'ACTIVE'))
       AND NOT EXISTS (SELECT 1 FROM farmer_sales s WHERE s.farmer_id = f.id
                        AND (s.status::text IN ('POS_PENDING', 'POS_RECORDED', 'SUBSIDY_CLAIMED')
                             OR (s.status::text = 'POSTED' AND s.subsidy_per_unit > 0)))
  LOOP
    IF r.last_act < (CURRENT_DATE - make_interval(years => v_years))::date THEN
      farmer_id := r.id; farmer_code := r.farmer_code; farmer_name := r.nm; last_activity := r.last_act;
      IF p_apply THEN
        v_docs := public._purge_farmer_documents(r.id, false, v_reason);   -- all documents, not just identity
        v_nums := public._purge_farmer_kyc(r.id, v_reason);                -- stored numbers (logs when it purges)
        IF NOT v_nums AND v_docs > 0 THEN
          PERFORM public._kyc_log(r.id, 'PURGE', v_reason || format(' (%s document(s))', v_docs));
        END IF;
        purged := v_nums OR v_docs > 0;
      ELSE
        purged := false;
      END IF;
      RETURN NEXT;
    END IF;
  END LOOP;
END $$;

-- files the server still has to delete from storage (removed documents of the caller's company)
CREATE OR REPLACE FUNCTION public.pending_document_removals()
RETURNS TABLE(id uuid, storage_path text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT d.id, d.storage_path FROM farmer_documents d
   WHERE d.tenant_id = public.get_tenant_id() AND d.status <> 'ACTIVE' AND d.object_removed_at IS NULL
     AND (public.has_permission('farmer_kyc', 'create') OR public.has_permission('farmer_kyc', 'update')
          OR public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']))
   ORDER BY d.removed_at LIMIT 500
$$;

CREATE OR REPLACE FUNCTION public.mark_document_objects_removed(p_ids uuid[])
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE n integer;
BEGIN
  IF NOT (public.has_permission('farmer_kyc', 'create') OR public.has_permission('farmer_kyc', 'update')
          OR public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN'])) THEN
    RAISE EXCEPTION 'You do not have permission to manage farmer documents' USING ERRCODE = '42501';
  END IF;
  UPDATE farmer_documents SET object_removed_at = now()
   WHERE id = ANY (p_ids) AND tenant_id = public.get_tenant_id() AND status <> 'ACTIVE' AND object_removed_at IS NULL;
  GET DIAGNOSTICS n = ROW_COUNT;
  RETURN n;
END $$;

-- ── 5. Grants ─────────────────────────────────────────────────
REVOKE ALL ON FUNCTION
  public.register_farmer_document(uuid, text, text, text, text, integer, integer, text, text, boolean),
  public.authorise_farmer_document_download(uuid, text), public.delete_farmer_document(uuid, text),
  public.pending_document_removals(), public.mark_document_objects_removed(uuid[]), public.run_kyc_retention(boolean)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.register_farmer_document(uuid, text, text, text, text, integer, integer, text, text, boolean),
  public.authorise_farmer_document_download(uuid, text), public.delete_farmer_document(uuid, text),
  public.pending_document_removals(), public.mark_document_objects_removed(uuid[]), public.run_kyc_retention(boolean)
TO authenticated;

SELECT public.attach_readonly_guard();
