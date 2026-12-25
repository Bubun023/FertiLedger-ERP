-- ============================================================
-- 076: party approval, GST name on invoices, place of business, party documents (client chart 05, 26-12-26)
--
--  * Names. display_name (071) stays the LOA name shown on screen. gst_name = GST CONCERN(GST PROPRIETOR)-MFMS ID is
--    derived for a party with a GSTIN / GST names. Invoice: Bill to = GST name and GST address, Ship to = LOA name and
--    address. Both are fixed on the invoice when it is posted, so a later change of the party never alters an old bill.
--    The GST registers use the GST name.
--  * Place of business (may differ from the village on the documents), a contact name for each phone number, and for a
--    party without an LOA how it was verified (trade licence + PAN, or Aadhaar + PAN).
--  * Approval. A party a user adds is PENDING until a Super Admin / Branch Admin approves it. A change made by anybody
--    else (phone, email and contact names excepted) sends it back to PENDING. PENDING: only an admin can post / confirm
--    documents for it. REJECTED: nobody can. Parties already on file are APPROVED. Approving a party with missing
--    details or a possible duplicate needs a written note.
--  * Every change is kept in party_change_log (written by triggers only).
--  * Party documents (LOA, trade licence, GST certificate, PAN, masked Aadhaar, O-Form): encrypted by the app server in
--    the private kyc-documents bucket, as farmer documents are (064). Downloads need a purpose and are logged.
-- ============================================================

-- ── 1. Columns ────────────────────────────────────────────────
ALTER TABLE parties
  ADD COLUMN IF NOT EXISTS place_of_business text,
  ADD COLUMN IF NOT EXISTS phone_contact     text,
  ADD COLUMN IF NOT EXISTS alt_phone_contact text,
  ADD COLUMN IF NOT EXISTS verification_mode text,
  ADD COLUMN IF NOT EXISTS trade_licence_no  text,
  ADD COLUMN IF NOT EXISTS gst_name          text,
  ADD COLUMN IF NOT EXISTS approval_status   text NOT NULL DEFAULT 'APPROVED',   -- a user's insert is forced to PENDING below
  ADD COLUMN IF NOT EXISTS approval_note     text,
  ADD COLUMN IF NOT EXISTS approved_by       uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS approved_at       timestamptz;

DO $$ BEGIN
  ALTER TABLE parties ADD CONSTRAINT parties_approval_status_check CHECK (approval_status IN ('PENDING', 'APPROVED', 'REJECTED'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
DO $$ BEGIN
  ALTER TABLE parties ADD CONSTRAINT parties_verification_mode_check
    CHECK (verification_mode IS NULL OR verification_mode IN ('LOA', 'TRADE_LICENCE_PAN', 'AADHAAR_PAN'));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE INDEX IF NOT EXISTS idx_parties_approval ON parties(tenant_id, approval_status) WHERE approval_status <> 'APPROVED';

ALTER TABLE sales_invoices
  ADD COLUMN IF NOT EXISTS bill_to_name    text,
  ADD COLUMN IF NOT EXISTS bill_to_address text,
  ADD COLUMN IF NOT EXISTS ship_to_name    text,
  ADD COLUMN IF NOT EXISTS ship_to_full_address text;

-- ── 2. Names and addresses ────────────────────────────────────
CREATE OR REPLACE FUNCTION public._party_gst_name(p_name text, p_proprietor text, p_gstin text, p_gst_concern text,
                                                   p_gst_proprietor text, p_mfms text)
RETURNS text LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT CASE WHEN COALESCE(NULLIF(btrim(p_gstin), ''), NULLIF(btrim(p_gst_concern), ''), NULLIF(btrim(p_gst_proprietor), '')) IS NULL
              THEN NULL
              ELSE x.concern || COALESCE('(' || x.prop || ')', '') || COALESCE('-' || NULLIF(btrim(p_mfms), ''), '') END
    FROM (SELECT COALESCE(NULLIF(btrim(p_gst_concern), ''), btrim(p_name)) AS concern,
                 COALESCE(NULLIF(btrim(p_gst_proprietor), ''), NULLIF(btrim(p_proprietor), '')) AS prop) x
$$;

CREATE OR REPLACE FUNCTION public.trg_party_derive()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.gstin := NULLIF(upper(btrim(NEW.gstin)), '');
  IF NEW.gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$' THEN
    NEW.pan := substr(NEW.gstin, 3, 10);
    IF NULLIF(btrim(NEW.state_code), '') IS NULL THEN NEW.state_code := left(NEW.gstin, 2); END IF;
  END IF;
  NEW.mfms_id := NULLIF(btrim(NEW.mfms_id), '');
  -- an LOA dealer is verified by its LOA; anybody else by trade licence or Aadhaar
  IF NEW.loa_applicable THEN NEW.verification_mode := 'LOA';
  ELSIF NEW.verification_mode = 'LOA' THEN NEW.verification_mode := NULL;
  END IF;
  NEW.display_name := public._party_display_name(NEW.id, NEW.name, NEW.proprietor_name, NEW.addr_village,
                                                 NEW.mfms_id, NEW.loa_applicable);
  NEW.gst_name := public._party_gst_name(NEW.name, NEW.proprietor_name, NEW.gstin, NEW.gst_concern_name,
                                         NEW.gst_proprietor_name, NEW.mfms_id);
  RETURN NEW;
END $$;

-- fill the new derived columns (the approval and history triggers do not exist yet)
UPDATE parties SET display_name = NULL;

CREATE OR REPLACE FUNCTION public._party_address(p parties)
RETURNS text LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT NULLIF(concat_ws(', ',
    NULLIF(btrim(p.address), ''),
    CASE WHEN NULLIF(btrim(p.place_of_business), '') IS NOT NULL
          AND lower(btrim(p.place_of_business)) IS DISTINCT FROM lower(btrim(p.addr_village))
         THEN 'Place of business ' || btrim(p.place_of_business) END,
    'AT ' || NULLIF(btrim(p.addr_village), ''), 'PO ' || NULLIF(btrim(p.post_office), ''),
    'PS ' || NULLIF(btrim(p.police_station), ''), NULLIF(btrim(p.sub_division), ''),
    NULLIF(btrim(p.district), ''), NULLIF(btrim(p.state), ''), NULLIF(btrim(p.pincode), '')), '')
$$;

-- who the invoice is billed to and shipped to, from the party master as it is now
CREATE OR REPLACE FUNCTION public._invoice_bill_ship(inv sales_invoices)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path = public AS $$
DECLARE b parties%ROWTYPE; s parties%ROWTYPE;
BEGIN
  SELECT * INTO b FROM parties WHERE id = inv.customer_id;
  SELECT * INTO s FROM parties WHERE id = COALESCE(inv.ship_to_customer_id, inv.customer_id);
  RETURN jsonb_build_object(
    'bill_to_name',    COALESCE(b.gst_name, b.display_name, b.name, inv.customer_name),
    'bill_to_address', COALESCE(CASE WHEN b.gst_name IS NOT NULL THEN NULLIF(btrim(b.gst_address), '') END,
                                public._party_address(b), inv.customer_address),
    'ship_to_name',    COALESCE(s.display_name, s.name, inv.customer_name),
    'ship_to_address', COALESCE(NULLIF(btrim(inv.ship_to_address), ''), public._party_address(s), inv.customer_address));
END $$;

-- for printing: what was fixed at posting, else (draft, or posted before this migration) the party master
CREATE OR REPLACE FUNCTION public.invoice_bill_ship(p_invoice uuid)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT CASE WHEN si.status::text <> 'DRAFT' AND si.bill_to_name IS NOT NULL
              THEN jsonb_build_object('bill_to_name', si.bill_to_name, 'bill_to_address', si.bill_to_address,
                                      'ship_to_name', si.ship_to_name, 'ship_to_address', si.ship_to_full_address)
              ELSE public._invoice_bill_ship(si) END
    FROM sales_invoices si WHERE si.id = p_invoice
$$;
REVOKE ALL ON FUNCTION public._party_gst_name(text, text, text, text, text, text), public._party_address(parties),
  public._invoice_bill_ship(sales_invoices), public.invoice_bill_ship(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._party_gst_name(text, text, text, text, text, text), public._party_address(parties),
  public._invoice_bill_ship(sales_invoices), public.invoice_bill_ship(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.trg_invoice_fix_names()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb;
BEGIN
  j := public._invoice_bill_ship(NEW);
  NEW.bill_to_name := j->>'bill_to_name';  NEW.bill_to_address      := j->>'bill_to_address';
  NEW.ship_to_name := j->>'ship_to_name';  NEW.ship_to_full_address := j->>'ship_to_address';
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.trg_invoice_fix_names() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS y_invoice_fix_names ON sales_invoices;
CREATE TRIGGER y_invoice_fix_names BEFORE UPDATE OF status ON sales_invoices FOR EACH ROW
  WHEN (NEW.status = 'POSTED' AND OLD.status IS DISTINCT FROM NEW.status) EXECUTE FUNCTION public.trg_invoice_fix_names();

-- GST registers carry the GST name (same views, only the name expression changes)
DO $$
DECLARE def text;
BEGIN
  def := pg_get_viewdef('public.vw_gst_sales_register'::regclass);
  IF position('p.gst_name' IN def) = 0 THEN
    IF position('COALESCE(p.name,' IN def) = 0 THEN RAISE EXCEPTION '076: vw_gst_sales_register is not as expected'; END IF;
    EXECUTE 'CREATE OR REPLACE VIEW public.vw_gst_sales_register WITH (security_invoker = true) AS '
            || replace(def, 'COALESCE(p.name,', 'COALESCE(p.gst_name, p.name,');
  END IF;
  def := pg_get_viewdef('public.vw_gst_purchase_register'::regclass);
  IF position('p.gst_name' IN def) = 0 THEN
    IF position('p.name AS supplier_name' IN def) = 0 THEN RAISE EXCEPTION '076: vw_gst_purchase_register is not as expected'; END IF;
    EXECUTE 'CREATE OR REPLACE VIEW public.vw_gst_purchase_register WITH (security_invoker = true) AS '
            || replace(def, 'p.name AS supplier_name', 'COALESCE(p.gst_name, p.name) AS supplier_name');
  END IF;
END $$;

-- ── 3. Change history ─────────────────────────────────────────
CREATE TABLE IF NOT EXISTS party_change_log (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES tenants(id),
  organisation_id uuid REFERENCES organisations(id),
  party_id        uuid NOT NULL REFERENCES parties(id),
  changes         jsonb NOT NULL,          -- {"field": [old, new], ...}
  note            text,
  changed_by      uuid REFERENCES auth.users(id),
  changed_at      timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX IF NOT EXISTS idx_party_change_log ON party_change_log(party_id, changed_at DESC);
ALTER TABLE party_change_log ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS pcl_select ON party_change_log;
CREATE POLICY pcl_select ON party_change_log FOR SELECT USING (tenant_id = public.get_tenant_id());
REVOKE ALL ON party_change_log FROM anon, authenticated;
GRANT SELECT ON party_change_log TO authenticated;

-- fields that differ, without the housekeeping and derived ones
CREATE OR REPLACE FUNCTION public._party_diff(o parties, n parties)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT COALESCE(jsonb_object_agg(a.key, jsonb_build_array(b.value, a.value)), '{}'::jsonb)
    FROM jsonb_each(to_jsonb(n)) a JOIN jsonb_each(to_jsonb(o)) b USING (key)
   WHERE a.value IS DISTINCT FROM b.value
     AND a.key NOT IN ('updated_at', 'updated_by', 'display_name', 'gst_name', 'approved_by', 'approved_at', 'approval_note', 'archived_at')
$$;

CREATE OR REPLACE FUNCTION public.trg_party_log()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d jsonb;
BEGIN
  IF TG_OP = 'INSERT' THEN d := jsonb_build_object('created', jsonb_build_array(NULL, NEW.display_name));
  ELSE
    d := public._party_diff(OLD, NEW);
    IF d = '{}'::jsonb THEN RETURN NULL; END IF;
  END IF;
  INSERT INTO party_change_log(tenant_id, organisation_id, party_id, changes, note, changed_by)
  VALUES (NEW.tenant_id, NEW.organisation_id, NEW.id, d,
          CASE WHEN d ? 'approval_status' THEN NEW.approval_note END, auth.uid());
  RETURN NULL;
END $$;

-- ── 4. Approval ───────────────────────────────────────────────
-- A user (not a database function) can never set the approval columns; a non-admin's change sends the party back.
CREATE OR REPLACE FUNCTION public.trg_party_approval()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.approval_status := 'PENDING'; NEW.approval_note := NULL; NEW.approved_by := NULL; NEW.approved_at := NULL;
    RETURN NEW;
  END IF;
  NEW.approval_status := OLD.approval_status; NEW.approval_note := OLD.approval_note;
  NEW.approved_by := OLD.approved_by; NEW.approved_at := OLD.approved_at;
  IF OLD.approval_status <> 'PENDING' AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN'])
     AND (public._party_diff(OLD, NEW) - ARRAY['phone', 'alt_phone', 'phone_contact', 'alt_phone_contact', 'email', 'website', 'is_active'])
         <> '{}'::jsonb THEN
    NEW.approval_status := 'PENDING'; NEW.approved_by := NULL; NEW.approved_at := NULL;
    NEW.approval_note := 'Changed after it was ' || lower(OLD.approval_status);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS c_party_approval ON parties;      -- after b_party_derive
CREATE TRIGGER c_party_approval BEFORE INSERT OR UPDATE ON parties
  FOR EACH ROW EXECUTE FUNCTION public.trg_party_approval();
DROP TRIGGER IF EXISTS z_party_log ON parties;
CREATE TRIGGER z_party_log AFTER INSERT OR UPDATE ON parties
  FOR EACH ROW EXECUTE FUNCTION public.trg_party_log();

-- LOA numbers and dates are part of the party: same history, same rule
CREATE OR REPLACE FUNCTION public.trg_party_loa_changed()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_old text; v_new text; v_type text; pty parties%ROWTYPE;
BEGIN
  IF TG_OP = 'UPDATE' AND OLD.is_loa AND OLD.is_active THEN
    v_old := format('%s, %s to %s', OLD.licence_number, OLD.valid_from, OLD.valid_to) || COALESCE(', renewal ' || OLD.renewal_date, '');
  END IF;
  IF NEW.is_loa AND NEW.is_active THEN
    v_new := format('%s, %s to %s', NEW.licence_number, NEW.valid_from, NEW.valid_to) || COALESCE(', renewal ' || NEW.renewal_date, '');
  END IF;
  IF v_old IS NOT DISTINCT FROM v_new THEN RETURN NULL; END IF;
  SELECT * INTO pty FROM parties WHERE id = NEW.party_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  v_type := initcap(NEW.licence_type::text) || ' LOA';
  INSERT INTO party_change_log(tenant_id, organisation_id, party_id, changes, changed_by)
  VALUES (pty.tenant_id, pty.organisation_id, pty.id, jsonb_build_object(v_type, jsonb_build_array(v_old, v_new)), auth.uid());
  IF pty.approval_status <> 'PENDING' AND auth.uid() IS NOT NULL
     AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    UPDATE parties SET approval_status = 'PENDING', approved_by = NULL, approved_at = NULL,
                       approval_note = v_type || ' changed after it was ' || lower(pty.approval_status)
     WHERE id = pty.id;
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS y_party_loa_changed ON licences;
CREATE TRIGGER y_party_loa_changed AFTER INSERT OR UPDATE ON licences
  FOR EACH ROW EXECUTE FUNCTION public.trg_party_loa_changed();

-- ── 5. Party documents ────────────────────────────────────────
CREATE TABLE IF NOT EXISTS party_documents (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         uuid NOT NULL REFERENCES tenants(id),
  organisation_id   uuid NOT NULL REFERENCES organisations(id),
  party_id          uuid NOT NULL REFERENCES parties(id),
  doc_type          text NOT NULL CHECK (doc_type IN ('LOA', 'TRADE_LICENCE', 'GST_CERTIFICATE', 'PAN_CARD', 'AADHAAR_CARD',
                                                      'O_FORM', 'OTHER')),
  title             text,
  original_name     text NOT NULL,
  mime_type         text NOT NULL CHECK (mime_type IN ('application/pdf', 'image/jpeg', 'image/png')),
  size_bytes        integer NOT NULL CHECK (size_bytes > 0 AND size_bytes <= 3145728),
  page_count        integer NOT NULL DEFAULT 1 CHECK (page_count BETWEEN 1 AND 20),
  sha256            text NOT NULL CHECK (sha256 ~ '^[0-9a-f]{64}$'),
  storage_path      text NOT NULL UNIQUE,
  status            text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'DELETED')),
  uploaded_by       uuid REFERENCES auth.users(id),
  uploaded_at       timestamptz NOT NULL DEFAULT now(),
  removed_by        uuid REFERENCES auth.users(id),
  removed_at        timestamptz,
  remove_reason     text,
  object_removed_at timestamptz
);
CREATE INDEX IF NOT EXISTS idx_party_docs ON party_documents(party_id, status);
CREATE UNIQUE INDEX IF NOT EXISTS uq_party_docs_sha ON party_documents(party_id, sha256) WHERE status = 'ACTIVE';
ALTER TABLE party_documents ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS pd_select ON party_documents;
CREATE POLICY pd_select ON party_documents FOR SELECT
  USING (tenant_id = public.get_tenant_id() AND public.has_permission('master_data', 'read'));
REVOKE ALL ON party_documents FROM anon, authenticated;
GRANT SELECT ON party_documents TO authenticated;

ALTER TABLE kyc_access_log ADD COLUMN IF NOT EXISTS party_id uuid REFERENCES parties(id);
ALTER TABLE kyc_access_log ADD COLUMN IF NOT EXISTS party_document_id uuid REFERENCES party_documents(id);

CREATE OR REPLACE FUNCTION public.register_party_document(
  p_party uuid, p_doc_type text, p_title text, p_original_name text, p_mime text, p_size integer, p_pages integer,
  p_sha256 text, p_storage_path text, p_aadhaar_masked boolean)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE p parties%ROWTYPE; v_id uuid;
BEGIN
  IF NOT (public.has_permission('master_data', 'create') OR public.has_permission('master_data', 'update')) THEN
    RAISE EXCEPTION 'You do not have permission to add party documents (master_data.update)' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO p FROM parties WHERE id = p_party AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Party not found'; END IF;
  IF NOT p.is_active THEN RAISE EXCEPTION 'This party is archived: documents cannot be added'; END IF;
  IF p_storage_path IS NULL OR p_storage_path NOT LIKE p.tenant_id::text || '/party-' || p.id::text || '/%' THEN
    RAISE EXCEPTION 'Invalid storage location';
  END IF;
  -- nobody needs the full number of a dealer's Aadhaar: only masked copies are kept
  IF p_doc_type = 'AADHAAR_CARD' AND NOT COALESCE(p_aadhaar_masked, false) THEN
    RAISE EXCEPTION 'Upload an Aadhaar copy with the first 8 digits blacked out';
  END IF;
  IF EXISTS (SELECT 1 FROM party_documents WHERE party_id = p_party AND sha256 = p_sha256 AND status = 'ACTIVE') THEN
    RAISE EXCEPTION 'This file is already attached to this party';
  END IF;
  INSERT INTO party_documents(tenant_id, organisation_id, party_id, doc_type, title, original_name, mime_type, size_bytes,
                              page_count, sha256, storage_path, uploaded_by)
  VALUES (p.tenant_id, p.organisation_id, p.id, p_doc_type, NULLIF(btrim(p_title), ''), left(btrim(p_original_name), 200),
          p_mime, p_size, p_pages, p_sha256, p_storage_path, auth.uid())
  RETURNING id INTO v_id;
  INSERT INTO kyc_access_log(tenant_id, organisation_id, party_id, party_document_id, action, purpose, user_id)
  VALUES (p.tenant_id, p.organisation_id, p.id, v_id, 'UPLOAD_DOC', p_doc_type, auth.uid());
  RETURN v_id;
END $$;

CREATE OR REPLACE FUNCTION public.authorise_party_document_download(p_doc uuid, p_purpose text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d party_documents%ROWTYPE; p parties%ROWTYPE; v_log uuid;
BEGIN
  IF NOT public.has_permission('master_data', 'read') THEN
    RAISE EXCEPTION 'You do not have permission to read party documents (master_data.read)' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO d FROM party_documents WHERE id = p_doc AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Document not found'; END IF;
  IF d.status <> 'ACTIVE' THEN RAISE EXCEPTION 'This document was deleted and can no longer be downloaded'; END IF;
  IF d.doc_type IN ('PAN_CARD', 'AADHAAR_CARD') AND NOT public.has_permission('farmer_kyc_sensitive', 'read') THEN
    RAISE EXCEPTION 'You do not have permission to download identity documents (farmer_kyc_sensitive.read)' USING ERRCODE = '42501';
  END IF;
  IF length(btrim(COALESCE(p_purpose, ''))) < 10 THEN RAISE EXCEPTION 'Give the purpose of the download (at least 10 characters)'; END IF;
  SELECT * INTO p FROM parties WHERE id = d.party_id;
  INSERT INTO kyc_access_log(tenant_id, organisation_id, party_id, party_document_id, action, purpose, user_id)
  VALUES (d.tenant_id, d.organisation_id, d.party_id, d.id, 'DOWNLOAD_DOC', btrim(p_purpose), auth.uid())
  RETURNING id INTO v_log;
  RETURN jsonb_build_object(
    'storage_path', d.storage_path, 'mime_type', d.mime_type, 'doc_type', d.doc_type, 'sha256', d.sha256,
    'party_code', p.code, 'party_name', p.display_name, 'copy_ref', upper(left(replace(v_log::text, '-', ''), 12)),
    'user_name', COALESCE((SELECT full_name FROM user_profiles WHERE id = auth.uid()), (SELECT email FROM auth.users WHERE id = auth.uid())),
    'company', (SELECT legal_name FROM organisations WHERE id = d.organisation_id));
END $$;

CREATE OR REPLACE FUNCTION public.delete_party_document(p_doc uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE d party_documents%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can delete a party document';
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give the reason for deleting (at least 10 characters)'; END IF;
  UPDATE party_documents SET status = 'DELETED', removed_by = auth.uid(), removed_at = now(), remove_reason = btrim(p_reason)
   WHERE id = p_doc AND tenant_id = public.get_tenant_id() AND status = 'ACTIVE' RETURNING * INTO d;
  IF NOT FOUND THEN RAISE EXCEPTION 'Document not found (or already removed)'; END IF;
  INSERT INTO kyc_access_log(tenant_id, organisation_id, party_id, party_document_id, action, purpose, user_id)
  VALUES (d.tenant_id, d.organisation_id, d.party_id, d.id, 'DELETE_DOC', btrim(p_reason), auth.uid());
END $$;

-- files of deleted documents the server still has to remove; marking them done
CREATE OR REPLACE FUNCTION public.pending_party_document_removals()
RETURNS TABLE(id uuid, storage_path text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT d.id, d.storage_path FROM party_documents d
   WHERE d.tenant_id = public.get_tenant_id() AND d.status = 'DELETED' AND d.object_removed_at IS NULL
     AND public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN'])
   ORDER BY d.removed_at LIMIT 500
$$;
CREATE OR REPLACE FUNCTION public.mark_party_document_objects_removed(p_ids uuid[])
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE party_documents SET object_removed_at = now()
   WHERE id = ANY (p_ids) AND tenant_id = public.get_tenant_id() AND status = 'DELETED' AND object_removed_at IS NULL
     AND public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN'])
$$;

-- ── 6. What is still missing, and approving ───────────────────
CREATE OR REPLACE FUNCTION public._party_issues(p parties)
RETURNS text[] LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  x      text[] := ARRAY[]::text[];
  v_cust boolean := p.is_customer OR p.party_type::text IN ('CUSTOMER', 'BOTH');
  v_docs text[];
  r      record;
BEGIN
  SELECT COALESCE(array_agg(DISTINCT doc_type), ARRAY[]::text[]) INTO v_docs
    FROM party_documents WHERE party_id = p.id AND status = 'ACTIVE';
  IF COALESCE(NULLIF(btrim(p.addr_village), ''), NULLIF(btrim(p.address), '')) IS NULL THEN x := x || 'address'::text; END IF;
  IF NULLIF(btrim(p.district), '') IS NULL THEN x := x || 'district'::text; END IF;
  IF NULLIF(btrim(p.pincode), '') IS NULL THEN x := x || 'PIN'::text; END IF;
  IF NULLIF(btrim(p.phone), '') IS NULL THEN x := x || 'phone'::text; END IF;
  IF p.gstin IS NOT NULL AND NULLIF(btrim(p.gst_concern_name), '') IS NULL THEN x := x || 'concern name as on GST'::text; END IF;
  IF v_cust THEN
    IF p.loa_applicable THEN
      IF NOT EXISTS (SELECT 1 FROM licences WHERE party_id = p.id AND is_loa AND is_active) THEN x := x || 'LOA number and dates'::text; END IF;
      IF NOT 'LOA' = ANY (v_docs) THEN x := x || 'LOA copy'::text; END IF;
    ELSE
      IF p.verification_mode IS NULL THEN x := x || 'how the party was verified'::text;
      ELSE
        IF NULLIF(btrim(p.pan), '') IS NULL THEN x := x || 'PAN'::text; END IF;
        IF NOT 'PAN_CARD' = ANY (v_docs) THEN x := x || 'PAN card copy'::text; END IF;
        IF p.verification_mode = 'TRADE_LICENCE_PAN' THEN
          IF NULLIF(btrim(p.trade_licence_no), '') IS NULL THEN x := x || 'trade licence number'::text; END IF;
          IF NOT 'TRADE_LICENCE' = ANY (v_docs) THEN x := x || 'trade licence copy'::text; END IF;
        ELSIF NOT 'AADHAAR_CARD' = ANY (v_docs) THEN x := x || 'Aadhaar copy'::text;
        END IF;
      END IF;
    END IF;
  ELSIF NULLIF(btrim(p.pan), '') IS NULL THEN
    x := x || 'GSTIN or PAN'::text;
  END IF;
  -- (the GSTIN itself is unique per company already)
  FOR r IN SELECT o.display_name, o.name,
                  CASE WHEN o.mfms_id = p.mfms_id THEN 'MFMS ID' WHEN o.pan = p.pan THEN 'PAN'
                       ELSE 'name and village' END AS what
             FROM parties o
            WHERE o.tenant_id = p.tenant_id AND o.id <> p.id AND o.is_active
              AND (o.mfms_id = p.mfms_id OR upper(btrim(o.pan)) = upper(btrim(p.pan))
                   OR (lower(btrim(o.name)) = lower(btrim(p.name))
                       AND lower(btrim(COALESCE(o.proprietor_name, ''))) = lower(btrim(COALESCE(p.proprietor_name, '')))
                       AND lower(btrim(COALESCE(o.addr_village, ''))) = lower(btrim(COALESCE(p.addr_village, '')))))
            ORDER BY o.display_name LIMIT 3
  LOOP
    x := x || format('possible duplicate of %s (same %s)', COALESCE(r.display_name, r.name), r.what);
  END LOOP;
  RETURN x;
END $$;
REVOKE ALL ON FUNCTION public._party_issues(parties) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.rpt_party_approvals()
RETURNS TABLE(party_id uuid, issues text[]) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.id, public._party_issues(p) FROM parties p
   WHERE p.tenant_id = public.get_tenant_id() AND p.is_active AND p.approval_status <> 'APPROVED'
$$;

-- Approves the parties that are complete. With a note (10+ characters) also those with something missing.
CREATE OR REPLACE FUNCTION public.approve_parties(p_ids uuid[], p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  p         parties%ROWTYPE;
  v_note    text := NULLIF(btrim(p_note), '');
  v_issues  text[];
  v_done    integer := 0;
  v_skipped jsonb := '[]'::jsonb;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve a party' USING ERRCODE = '42501';
  END IF;
  IF v_note IS NOT NULL AND length(v_note) < 10 THEN RAISE EXCEPTION 'The approval note must be at least 10 characters'; END IF;
  FOR p IN SELECT * FROM parties WHERE id = ANY (p_ids) AND tenant_id = public.get_tenant_id() AND is_active
                                   AND approval_status <> 'APPROVED' ORDER BY display_name FOR UPDATE
  LOOP
    v_issues := public._party_issues(p);
    IF cardinality(v_issues) > 0 AND v_note IS NULL THEN
      v_skipped := v_skipped || jsonb_build_object('id', p.id, 'name', p.display_name, 'issues', to_jsonb(v_issues));
      CONTINUE;
    END IF;
    UPDATE parties SET approval_status = 'APPROVED', approved_by = auth.uid(), approved_at = now(),
           approval_note = NULLIF(concat_ws('; ', v_note, 'missing: ' || NULLIF(array_to_string(v_issues, ', '), '')), '')
     WHERE id = p.id;
    v_done := v_done + 1;
  END LOOP;
  RETURN jsonb_build_object('approved', v_done, 'skipped', v_skipped);
END $$;

CREATE OR REPLACE FUNCTION public.reject_party(p_party uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can reject a party' USING ERRCODE = '42501';
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give the reason for rejecting (at least 10 characters)'; END IF;
  UPDATE parties SET approval_status = 'REJECTED', approval_note = btrim(p_reason), approved_by = auth.uid(), approved_at = now()
   WHERE id = p_party AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Party not found'; END IF;
END $$;

-- ── 7. No business with a party that is not approved ──────────
-- arguments: the status being entered, then the party columns
CREATE OR REPLACE FUNCTION public.trg_require_party_approval()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE i integer; p parties%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NEW.status::text <> TG_ARGV[0] OR OLD.status::text = TG_ARGV[0] THEN RETURN NEW; END IF;
  FOR i IN 1 .. TG_NARGS - 1 LOOP
    SELECT * INTO p FROM parties WHERE id = (to_jsonb(NEW)->>TG_ARGV[i])::uuid;
    CONTINUE WHEN NOT FOUND;
    IF p.approval_status = 'REJECTED' THEN
      RAISE EXCEPTION 'Party % was rejected (%): no new business with it', p.display_name, COALESCE(p.approval_note, 'no reason given');
    ELSIF p.approval_status = 'PENDING' AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
      RAISE EXCEPTION 'Party % is waiting for approval: ask an admin to approve it (Master Data, Parties)', p.display_name;
    END IF;
  END LOOP;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS d_party_approval ON sales_invoices;
CREATE TRIGGER d_party_approval BEFORE UPDATE OF status ON sales_invoices FOR EACH ROW
  EXECUTE FUNCTION public.trg_require_party_approval('POSTED', 'customer_id', 'ship_to_customer_id');
DROP TRIGGER IF EXISTS d_party_approval ON sales_orders;
CREATE TRIGGER d_party_approval BEFORE UPDATE OF status ON sales_orders FOR EACH ROW
  EXECUTE FUNCTION public.trg_require_party_approval('CONFIRMED', 'customer_id', 'ship_to_customer_id');
DROP TRIGGER IF EXISTS d_party_approval ON purchase_invoices;
CREATE TRIGGER d_party_approval BEFORE UPDATE OF status ON purchase_invoices FOR EACH ROW
  EXECUTE FUNCTION public.trg_require_party_approval('POSTED', 'supplier_id');
DROP TRIGGER IF EXISTS d_party_approval ON memo_purchases;
CREATE TRIGGER d_party_approval BEFORE UPDATE OF status ON memo_purchases FOR EACH ROW
  EXECUTE FUNCTION public.trg_require_party_approval('POSTED', 'supplier_id');
DROP TRIGGER IF EXISTS d_party_approval ON purchase_orders;
CREATE TRIGGER d_party_approval BEFORE UPDATE OF status ON purchase_orders FOR EACH ROW
  EXECUTE FUNCTION public.trg_require_party_approval('SENT', 'supplier_id');

-- ── 8. Grants ─────────────────────────────────────────────────
REVOKE ALL ON FUNCTION public.trg_party_log(), public.trg_party_loa_changed(), public.trg_require_party_approval()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public._party_diff(parties, parties),
  public.register_party_document(uuid, text, text, text, text, integer, integer, text, text, boolean),
  public.authorise_party_document_download(uuid, text), public.delete_party_document(uuid, text),
  public.pending_party_document_removals(), public.mark_party_document_objects_removed(uuid[]),
  public.rpt_party_approvals(), public.approve_parties(uuid[], text), public.reject_party(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._party_diff(parties, parties),
  public.register_party_document(uuid, text, text, text, text, integer, integer, text, text, boolean),
  public.authorise_party_document_download(uuid, text), public.delete_party_document(uuid, text),
  public.pending_party_document_removals(), public.mark_party_document_objects_removed(uuid[]),
  public.rpt_party_approvals(), public.approve_parties(uuid[], text), public.reject_party(uuid, text) TO authenticated;

SELECT public.attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
