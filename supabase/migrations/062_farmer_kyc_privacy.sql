-- ============================================================
-- 062: Phase E - farmer master and KYC privacy (docs/srs/agri-wholesale-addendum.md sections 6-7)
--
-- Product-owner decision (2026-12-20): store the full Aadhaar number ENCRYPTED, show only the last 4 digits.
--
-- * Encryption happens in the app server (AES-256-GCM, key in the KYC_ENCRYPTION_KEY environment variable).
--   The database never receives the plain number or the key: it stores the ciphertext, the last 4 digits and a
--   keyed hash (HMAC) used only to detect the same Aadhaar / PAN on two farmers.
-- * Users can no longer read or write the encrypted / hash columns at all (column-level privileges). They are set
--   only through set_farmer_kyc() and handed out (still encrypted) only through reveal_farmer_kyc(), which needs
--   farmer_kyc_sensitive.read, a written purpose, and writes the KYC access log.
-- * Full numbers need an active KYC_IDENTITY consent. Withdrawing it purges the stored numbers.
-- * Retention: run_kyc_retention() purges stored numbers of farmers with no activity for N years
--   (organisation setting kyc_retention_years, default 8) and nothing pending on subsidy.
-- * Bulk export of farmer records is off by default (setting kyc_bulk_export); every export is logged.
-- * Farmer records are created / changed only by users with farmer_kyc.create / farmer_kyc.update.
-- ============================================================

-- ── 1. Farmer columns ─────────────────────────────────────────
ALTER TABLE farmers
  ADD COLUMN IF NOT EXISTS aadhaar_hash          text,
  ADD COLUMN IF NOT EXISTS aadhaar_ref           text,          -- verification reference / VID reference (never the number)
  ADD COLUMN IF NOT EXISTS aadhaar_set_at        timestamptz,
  ADD COLUMN IF NOT EXISTS aadhaar_set_by        uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS pan_hash              text,
  ADD COLUMN IF NOT EXISTS pan_collected_for     text,
  ADD COLUMN IF NOT EXISTS preferred_retailer_id uuid REFERENCES parties(id),
  ADD COLUMN IF NOT EXISTS fpo_membership_no     text,
  ADD COLUMN IF NOT EXISTS kyc_purged_at         timestamptz,
  ADD COLUMN IF NOT EXISTS kyc_purge_reason      text;

-- whether a full number is on file, readable by users without exposing the ciphertext
ALTER TABLE farmers ADD COLUMN IF NOT EXISTS has_full_aadhaar boolean GENERATED ALWAYS AS (aadhaar_encrypted IS NOT NULL) STORED;
ALTER TABLE farmers ADD COLUMN IF NOT EXISTS has_full_pan     boolean GENERATED ALWAYS AS (pan_encrypted IS NOT NULL) STORED;

CREATE UNIQUE INDEX IF NOT EXISTS uq_farmers_aadhaar_hash ON farmers(tenant_id, aadhaar_hash) WHERE aadhaar_hash IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS uq_farmers_pan_hash     ON farmers(tenant_id, pan_hash)     WHERE pan_hash IS NOT NULL;

COMMENT ON COLUMN farmers.aadhaar_encrypted IS
  'Full Aadhaar, AES-256-GCM ciphertext made by the app server ("v1:" + base64). Key only in the KYC_ENCRYPTION_KEY env var. Users cannot select this column; read it via reveal_farmer_kyc (logged).';
COMMENT ON COLUMN farmers.aadhaar_hash IS 'HMAC of the Aadhaar number (tenant-scoped key derived from KYC_ENCRYPTION_KEY): duplicate detection only.';

-- ── 2. Consent records ────────────────────────────────────────
CREATE TABLE IF NOT EXISTS farmer_consents (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        uuid NOT NULL REFERENCES tenants(id),
  organisation_id  uuid NOT NULL REFERENCES organisations(id),
  farmer_id        uuid NOT NULL REFERENCES farmers(id),
  purpose          text NOT NULL CHECK (purpose IN ('KYC_IDENTITY', 'SUBSIDY_POS', 'COMMUNICATION', 'OTHER')),
  consent_mode     text NOT NULL CHECK (consent_mode IN ('WRITTEN', 'DIGITAL', 'THUMB_IMPRESSION', 'VERBAL')),
  consent_date     date NOT NULL,
  notice_version   text,
  document_ref     text,
  status           text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE', 'WITHDRAWN')),
  recorded_by      uuid REFERENCES auth.users(id),
  created_at       timestamptz NOT NULL DEFAULT now(),
  withdrawn_at     timestamptz,
  withdrawn_by     uuid REFERENCES auth.users(id),
  withdrawn_reason text
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_farmer_consent_active ON farmer_consents(farmer_id, purpose) WHERE status = 'ACTIVE';

-- ── 3. KYC access log ─────────────────────────────────────────
CREATE TABLE IF NOT EXISTS kyc_access_log (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES tenants(id),
  organisation_id uuid REFERENCES organisations(id),
  farmer_id       uuid REFERENCES farmers(id),
  action          text NOT NULL CHECK (action IN ('SET_AADHAAR', 'SET_PAN', 'VIEW_AADHAAR', 'VIEW_PAN', 'PURGE', 'EXPORT',
                                                  'CONSENT_RECORDED', 'CONSENT_WITHDRAWN', 'SETTINGS')),
  purpose         text,
  row_count       integer,
  user_id         uuid REFERENCES auth.users(id),
  created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_kyc_log_tenant ON kyc_access_log(tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_kyc_log_farmer ON kyc_access_log(farmer_id);

ALTER TABLE farmer_consents ENABLE ROW LEVEL SECURITY;
ALTER TABLE kyc_access_log  ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS fc_select ON farmer_consents;
DROP POLICY IF EXISTS kal_select ON kyc_access_log;
CREATE POLICY fc_select ON farmer_consents FOR SELECT
  USING (tenant_id = public.get_tenant_id() AND public.has_permission('farmer_kyc', 'read'));
-- who looked at what: auditors, KYC-authorised users and admins only
CREATE POLICY kal_select ON kyc_access_log FOR SELECT
  USING (tenant_id = public.get_tenant_id()
         AND (public.has_permission('audit_log', 'read') OR public.has_permission('farmer_kyc_sensitive', 'read')
              OR public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN'])));
REVOKE ALL ON farmer_consents, kyc_access_log FROM anon, authenticated;
GRANT SELECT ON farmer_consents, kyc_access_log TO authenticated;

CREATE OR REPLACE FUNCTION public._kyc_log(p_farmer uuid, p_action text, p_purpose text, p_rows integer DEFAULT NULL)
RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  INSERT INTO kyc_access_log(tenant_id, organisation_id, farmer_id, action, purpose, row_count, user_id)
  SELECT public.get_tenant_id(),
         COALESCE((SELECT organisation_id FROM farmers WHERE id = p_farmer),
                  (SELECT organisation_id FROM user_roles WHERE user_id = auth.uid() AND tenant_id = public.get_tenant_id()
                    AND organisation_id IS NOT NULL LIMIT 1)),
         p_farmer, p_action, p_purpose, p_rows, auth.uid()
$$;
REVOKE ALL ON FUNCTION public._kyc_log(uuid, text, text, integer) FROM PUBLIC, anon, authenticated;

-- ── 4. Settings ───────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._kyc_setting(p_org uuid, p_key text, p_default text)
RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT setting_value FROM organisation_settings WHERE organisation_id = p_org AND setting_key = p_key), p_default)
$$;
REVOKE ALL ON FUNCTION public._kyc_setting(uuid, text, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public._my_org()
RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT organisation_id FROM user_roles WHERE user_id = auth.uid() AND tenant_id = public.get_tenant_id()
     AND organisation_id IS NOT NULL ORDER BY created_at LIMIT 1
$$;
REVOKE ALL ON FUNCTION public._my_org() FROM PUBLIC, anon, authenticated;

-- What the signed-in user may do with farmer KYC (drives the screens; the functions enforce it anyway)
CREATE OR REPLACE FUNCTION public.my_kyc_rights()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object(
    'can_read',     public.has_permission('farmer_kyc', 'read'),
    'can_create',   public.has_permission('farmer_kyc', 'create'),
    'can_update',   public.has_permission('farmer_kyc', 'update'),
    'can_reveal',   public.has_permission('farmer_kyc_sensitive', 'read'),
    'is_admin',     public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']),
    'bulk_export',  public._kyc_setting(public._my_org(), 'kyc_bulk_export', 'false') = 'true',
    'retention_years', public._kyc_setting(public._my_org(), 'kyc_retention_years', '8')::int)
$$;

CREATE OR REPLACE FUNCTION public.set_kyc_settings(p_retention_years integer, p_bulk_export boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_org uuid := public._my_org();
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can change KYC privacy settings';
  END IF;
  IF p_retention_years IS NULL OR p_retention_years < 1 OR p_retention_years > 30 THEN
    RAISE EXCEPTION 'Retention must be between 1 and 30 years';
  END IF;
  INSERT INTO organisation_settings(tenant_id, organisation_id, setting_key, setting_value, updated_by)
  VALUES (public.get_tenant_id(), v_org, 'kyc_retention_years', p_retention_years::text, auth.uid()),
         (public.get_tenant_id(), v_org, 'kyc_bulk_export', CASE WHEN p_bulk_export THEN 'true' ELSE 'false' END, auth.uid())
  ON CONFLICT (organisation_id, setting_key) DO UPDATE SET setting_value = EXCLUDED.setting_value, updated_by = auth.uid();
  PERFORM public._kyc_log(NULL, 'SETTINGS', format('retention %s years, bulk export %s', p_retention_years, CASE WHEN p_bulk_export THEN 'on' ELSE 'off' END));
END $$;

-- ── 5. Consent ────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.record_farmer_consent(
  p_farmer uuid, p_purpose text, p_mode text, p_date date, p_notice_version text DEFAULT NULL, p_document_ref text DEFAULT NULL)
RETURNS farmer_consents LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  f  farmers%ROWTYPE;
  c  farmer_consents%ROWTYPE;
BEGIN
  IF NOT (public.has_permission('farmer_kyc', 'create') OR public.has_permission('farmer_kyc', 'update')) THEN
    RAISE EXCEPTION 'You do not have permission to record farmer consent (farmer_kyc.update)' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO f FROM farmers WHERE id = p_farmer AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Farmer not found'; END IF;
  IF p_purpose IS NULL OR p_purpose NOT IN ('KYC_IDENTITY', 'SUBSIDY_POS', 'COMMUNICATION', 'OTHER') THEN
    RAISE EXCEPTION 'Choose what the consent is for';
  END IF;
  IF p_mode IS NULL OR p_mode NOT IN ('WRITTEN', 'DIGITAL', 'THUMB_IMPRESSION', 'VERBAL') THEN
    RAISE EXCEPTION 'Choose how the consent was given';
  END IF;
  IF p_date IS NULL OR p_date > CURRENT_DATE THEN RAISE EXCEPTION 'Give the consent date (not in the future)'; END IF;
  IF p_purpose = 'KYC_IDENTITY' AND p_mode = 'VERBAL' THEN
    RAISE EXCEPTION 'Consent to keep Aadhaar / PAN must be written, digital or a thumb impression, not verbal';
  END IF;
  IF p_purpose = 'KYC_IDENTITY' AND COALESCE(btrim(p_document_ref), '') = '' THEN
    RAISE EXCEPTION 'Give the reference of the signed consent form';
  END IF;

  UPDATE farmer_consents SET status = 'WITHDRAWN', withdrawn_at = now(), withdrawn_by = auth.uid(), withdrawn_reason = 'Replaced by a new consent'
   WHERE farmer_id = p_farmer AND purpose = p_purpose AND status = 'ACTIVE';
  INSERT INTO farmer_consents(tenant_id, organisation_id, farmer_id, purpose, consent_mode, consent_date, notice_version, document_ref, recorded_by)
  VALUES (f.tenant_id, f.organisation_id, p_farmer, p_purpose, p_mode, p_date, NULLIF(btrim(p_notice_version), ''), NULLIF(btrim(p_document_ref), ''), auth.uid())
  RETURNING * INTO c;
  UPDATE farmers SET consent_date = p_date, consent_mode = p_mode WHERE id = p_farmer;
  PERFORM public._kyc_log(p_farmer, 'CONSENT_RECORDED', p_purpose);
  RETURN c;
END $$;

-- clears stored full numbers; masked values stay (they appear on statutory sale records anyway)
CREATE OR REPLACE FUNCTION public._purge_farmer_kyc(p_farmer uuid, p_reason text)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_had boolean;
BEGIN
  SELECT (aadhaar_encrypted IS NOT NULL OR pan_encrypted IS NOT NULL OR aadhaar_hash IS NOT NULL OR pan_hash IS NOT NULL)
    INTO v_had FROM farmers WHERE id = p_farmer;
  IF NOT COALESCE(v_had, false) THEN RETURN false; END IF;
  UPDATE farmers SET aadhaar_encrypted = NULL, aadhaar_hash = NULL, pan_encrypted = NULL, pan_hash = NULL,
         kyc_purged_at = now(), kyc_purge_reason = p_reason,
         kyc_status = CASE WHEN kyc_status IN ('COMPLETE', 'VERIFIED') THEN 'PARTIAL'::kyc_status_enum ELSE kyc_status END
   WHERE id = p_farmer;
  PERFORM public._kyc_log(p_farmer, 'PURGE', p_reason);
  RETURN true;
END $$;
REVOKE ALL ON FUNCTION public._purge_farmer_kyc(uuid, text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.withdraw_farmer_consent(p_consent uuid, p_reason text)
RETURNS farmer_consents LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c farmer_consents%ROWTYPE;
BEGIN
  IF NOT public.has_permission('farmer_kyc', 'update') THEN
    RAISE EXCEPTION 'You do not have permission to change farmer consent (farmer_kyc.update)' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO c FROM farmer_consents WHERE id = p_consent AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Consent not found'; END IF;
  IF c.status <> 'ACTIVE' THEN RAISE EXCEPTION 'This consent is already withdrawn'; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Give the reason for the withdrawal'; END IF;
  UPDATE farmer_consents SET status = 'WITHDRAWN', withdrawn_at = now(), withdrawn_by = auth.uid(), withdrawn_reason = btrim(p_reason)
   WHERE id = p_consent RETURNING * INTO c;
  PERFORM public._kyc_log(c.farmer_id, 'CONSENT_WITHDRAWN', c.purpose || ': ' || btrim(p_reason));
  IF c.purpose = 'KYC_IDENTITY' THEN
    PERFORM public._purge_farmer_kyc(c.farmer_id, 'Consent withdrawn: ' || btrim(p_reason));
  END IF;
  RETURN c;
END $$;

-- ── 6. Store Aadhaar / PAN (already encrypted by the app server) ──
-- Each identity is optional: pass NULLs to leave it unchanged. p_aadhaar_last4 alone (no ciphertext) records a
-- masked Aadhaar without keeping the number.
CREATE OR REPLACE FUNCTION public.set_farmer_kyc(
  p_farmer uuid,
  p_aadhaar_last4 text, p_aadhaar_cipher text, p_aadhaar_hash text, p_aadhaar_ref text, p_aadhaar_purpose text,
  p_pan_masked text, p_pan_cipher text, p_pan_hash text, p_pan_purpose text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  f     farmers%ROWTYPE;
  other text;
BEGIN
  IF NOT (public.has_permission('farmer_kyc', 'create') OR public.has_permission('farmer_kyc', 'update')) THEN
    RAISE EXCEPTION 'You do not have permission to record farmer KYC (farmer_kyc.update)' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO f FROM farmers WHERE id = p_farmer AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Farmer not found'; END IF;

  IF (p_aadhaar_cipher IS NOT NULL OR p_pan_cipher IS NOT NULL)
     AND NOT EXISTS (SELECT 1 FROM farmer_consents WHERE farmer_id = p_farmer AND purpose = 'KYC_IDENTITY' AND status = 'ACTIVE') THEN
    RAISE EXCEPTION 'Record the farmer''s written consent (KYC / identity) before storing a full Aadhaar or PAN';
  END IF;

  -- Aadhaar
  IF p_aadhaar_cipher IS NOT NULL THEN
    IF p_aadhaar_last4 IS NULL OR p_aadhaar_last4 !~ '^\d{4}$' THEN RAISE EXCEPTION 'Aadhaar last 4 digits are missing'; END IF;
    IF p_aadhaar_cipher !~ '^v1:[A-Za-z0-9+/=]{40,}$' THEN RAISE EXCEPTION 'The Aadhaar number must be encrypted by the server before it is stored'; END IF;
    IF p_aadhaar_hash IS NULL OR p_aadhaar_hash !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'Aadhaar fingerprint is missing'; END IF;
    IF length(btrim(COALESCE(p_aadhaar_purpose, ''))) < 5 THEN RAISE EXCEPTION 'Say why the full Aadhaar is needed (e.g. DBT subsidy sale)'; END IF;
    SELECT COALESCE(farmer_code, first_name) INTO other FROM farmers
     WHERE tenant_id = f.tenant_id AND aadhaar_hash = p_aadhaar_hash AND id <> p_farmer LIMIT 1;
    IF other IS NOT NULL THEN RAISE EXCEPTION 'This Aadhaar is already recorded for farmer %: one person cannot be registered twice', other; END IF;
    UPDATE farmers SET aadhaar_encrypted = convert_to(p_aadhaar_cipher, 'UTF8'), aadhaar_hash = p_aadhaar_hash,
           aadhaar_last4 = p_aadhaar_last4, aadhaar_number = 'XXXX-XXXX-' || p_aadhaar_last4,
           aadhaar_collected_for = btrim(p_aadhaar_purpose), aadhaar_set_at = now(), aadhaar_set_by = auth.uid(),
           kyc_purged_at = NULL, kyc_purge_reason = NULL
     WHERE id = p_farmer;
    PERFORM public._kyc_log(p_farmer, 'SET_AADHAAR', btrim(p_aadhaar_purpose));
  ELSIF p_aadhaar_last4 IS NOT NULL THEN
    IF p_aadhaar_last4 = '' THEN
      IF f.aadhaar_encrypted IS NOT NULL THEN
        RAISE EXCEPTION 'A full Aadhaar is on file: withdraw the KYC consent to remove it';
      END IF;
      UPDATE farmers SET aadhaar_last4 = NULL, aadhaar_number = NULL WHERE id = p_farmer;
    ELSE
      IF p_aadhaar_last4 !~ '^\d{4}$' THEN RAISE EXCEPTION 'Enter exactly 4 digits'; END IF;
      IF f.aadhaar_encrypted IS NOT NULL AND f.aadhaar_last4 IS DISTINCT FROM p_aadhaar_last4 THEN
        RAISE EXCEPTION 'A full Aadhaar ending % is on file: enter the full new number to change it', f.aadhaar_last4;
      END IF;
      UPDATE farmers SET aadhaar_last4 = p_aadhaar_last4, aadhaar_number = 'XXXX-XXXX-' || p_aadhaar_last4 WHERE id = p_farmer;
    END IF;
  END IF;
  IF p_aadhaar_ref IS NOT NULL THEN
    UPDATE farmers SET aadhaar_ref = NULLIF(btrim(p_aadhaar_ref), '') WHERE id = p_farmer;
  END IF;

  -- PAN
  IF p_pan_cipher IS NOT NULL THEN
    IF p_pan_masked IS NULL OR p_pan_masked !~ '^X{6}[0-9]{3}[A-Z]$' THEN
      RAISE EXCEPTION 'PAN mask is missing';
    END IF;
    IF p_pan_cipher !~ '^v1:[A-Za-z0-9+/=]{30,}$' THEN RAISE EXCEPTION 'The PAN must be encrypted by the server before it is stored'; END IF;
    IF p_pan_hash IS NULL OR p_pan_hash !~ '^[0-9a-f]{64}$' THEN RAISE EXCEPTION 'PAN fingerprint is missing'; END IF;
    IF length(btrim(COALESCE(p_pan_purpose, ''))) < 5 THEN RAISE EXCEPTION 'Say why the PAN is needed'; END IF;
    SELECT COALESCE(farmer_code, first_name) INTO other FROM farmers
     WHERE tenant_id = f.tenant_id AND pan_hash = p_pan_hash AND id <> p_farmer LIMIT 1;
    IF other IS NOT NULL THEN RAISE EXCEPTION 'This PAN is already recorded for farmer %', other; END IF;
    UPDATE farmers SET pan_encrypted = convert_to(p_pan_cipher, 'UTF8'), pan_hash = p_pan_hash, pan_masked = p_pan_masked,
           pan_collected_for = btrim(p_pan_purpose)
     WHERE id = p_farmer;
    PERFORM public._kyc_log(p_farmer, 'SET_PAN', btrim(p_pan_purpose));
  END IF;
END $$;

-- ── 7. Reveal (authorised, purpose, logged) ───────────────────
-- Returns the CIPHERTEXT; only the app server (which holds the key) can turn it into the number.
CREATE OR REPLACE FUNCTION public.reveal_farmer_kyc(p_farmer uuid, p_field text, p_purpose text)
RETURNS text LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v bytea;
BEGIN
  PERFORM public.require_permission('farmer_kyc_sensitive', 'read');
  IF p_field NOT IN ('AADHAAR', 'PAN') THEN RAISE EXCEPTION 'Unknown KYC field'; END IF;
  IF length(btrim(COALESCE(p_purpose, ''))) < 10 THEN RAISE EXCEPTION 'Give the purpose for viewing the full number (at least 10 characters)'; END IF;
  SELECT CASE p_field WHEN 'AADHAAR' THEN aadhaar_encrypted ELSE pan_encrypted END INTO v
    FROM farmers WHERE id = p_farmer AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Farmer not found'; END IF;
  IF v IS NULL THEN RAISE EXCEPTION 'No full % is stored for this farmer', initcap(p_field); END IF;
  PERFORM public._kyc_log(p_farmer, 'VIEW_' || p_field, btrim(p_purpose));
  RETURN convert_from(v, 'UTF8');
END $$;

-- ── 8. Export gate ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.log_kyc_export(p_rows integer, p_purpose text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.require_permission('farmer_kyc', 'read');
  IF public._kyc_setting(public._my_org(), 'kyc_bulk_export', 'false') <> 'true' THEN
    RAISE EXCEPTION 'Bulk export of farmer records is switched off. A Super Admin or Branch Admin can allow it in Farmer KYC & Privacy.';
  END IF;
  IF length(btrim(COALESCE(p_purpose, ''))) < 10 THEN RAISE EXCEPTION 'Give the purpose of the export (at least 10 characters)'; END IF;
  PERFORM public._kyc_log(NULL, 'EXPORT', btrim(p_purpose), p_rows);
END $$;

-- ── 9. Retention ──────────────────────────────────────────────
-- Candidates: a full Aadhaar / PAN is stored, the last activity (latest farmer sale, else registration) is older than
-- the retention period, and no sale of the farmer still waits on PoS or subsidy money.
CREATE OR REPLACE FUNCTION public.run_kyc_retention(p_apply boolean DEFAULT false)
RETURNS TABLE(farmer_id uuid, farmer_code text, farmer_name text, last_activity date, purged boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org   uuid := public._my_org();
  v_years int;
  r       record;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can run KYC retention';
  END IF;
  v_years := public._kyc_setting(v_org, 'kyc_retention_years', '8')::int;
  FOR r IN
    SELECT f.id, f.farmer_code, btrim(f.first_name || ' ' || COALESCE(f.last_name, '')) AS nm,
           COALESCE((SELECT max(s.sale_date) FROM farmer_sales s WHERE s.farmer_id = f.id), f.created_at::date) AS last_act
      FROM farmers f
     WHERE f.tenant_id = public.get_tenant_id() AND f.organisation_id = v_org
       AND (f.aadhaar_encrypted IS NOT NULL OR f.pan_encrypted IS NOT NULL)
       AND NOT EXISTS (SELECT 1 FROM farmer_sales s WHERE s.farmer_id = f.id
                        AND (s.status::text IN ('POS_PENDING', 'POS_RECORDED', 'SUBSIDY_CLAIMED')
                             OR (s.status::text = 'POSTED' AND s.subsidy_per_unit > 0)))
  LOOP
    IF r.last_act < (CURRENT_DATE - make_interval(years => v_years))::date THEN
      farmer_id := r.id; farmer_code := r.farmer_code; farmer_name := r.nm; last_activity := r.last_act;
      purged := CASE WHEN p_apply THEN public._purge_farmer_kyc(r.id, format('Retention: no activity for %s years', v_years)) ELSE false END;
      RETURN NEXT;
    END IF;
  END LOOP;
END $$;

-- ── 10. Who may create / change farmer records ────────────────
CREATE OR REPLACE FUNCTION public.trg_farmers_permission()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' AND NOT public.has_permission('farmer_kyc', 'create') THEN
    RAISE EXCEPTION 'You do not have permission to register farmers (farmer_kyc.create)' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'UPDATE' AND NOT (public.has_permission('farmer_kyc', 'update') OR public.has_permission('farmer_kyc', 'create')) THEN
    RAISE EXCEPTION 'You do not have permission to change farmer records (farmer_kyc.update)' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_farmers_permission ON farmers;
CREATE TRIGGER b_farmers_permission BEFORE INSERT OR UPDATE ON farmers
  FOR EACH ROW EXECUTE FUNCTION public.trg_farmers_permission();

-- ── 11. Column-level privileges on farmers ────────────────────
-- Users never see the encrypted / hash columns or the legacy aadhaar_number; KYC columns are written only by the
-- functions above. NOTE: a column added to farmers later must be granted here too (or users cannot read it).
DO $$
DECLARE
  hidden    text[] := ARRAY['aadhaar_encrypted', 'aadhaar_hash', 'pan_encrypted', 'pan_hash', 'aadhaar_number'];
  protected text[] := ARRAY['aadhaar_last4', 'aadhaar_ref', 'aadhaar_collected_for', 'aadhaar_set_at', 'aadhaar_set_by',
                            'pan_masked', 'pan_collected_for', 'kyc_purged_at', 'kyc_purge_reason', 'consent_date', 'consent_mode',
                            'has_full_aadhaar', 'has_full_pan',
                            'id', 'tenant_id', 'created_at'];
  readable  text;
  writable  text;
BEGIN
  SELECT string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position) INTO readable
    FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'farmers' AND column_name <> ALL (hidden);
  SELECT string_agg(quote_ident(column_name), ', ' ORDER BY ordinal_position) INTO writable
    FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'farmers'
     AND column_name <> ALL (hidden) AND column_name <> ALL (protected);
  EXECUTE 'REVOKE SELECT, INSERT, UPDATE, DELETE ON farmers FROM anon, authenticated';
  EXECUTE format('GRANT SELECT (%s) ON farmers TO authenticated', readable);
  EXECUTE format('GRANT INSERT (id, tenant_id, %s) ON farmers TO authenticated', writable);
  EXECUTE format('GRANT UPDATE (%s) ON farmers TO authenticated', writable);
END $$;

-- the old helpers took the key as an argument (it would travel to the database): retired
REVOKE ALL ON FUNCTION public.encrypt_aadhaar(text, text), public.decrypt_aadhaar(bytea, text) FROM PUBLIC, anon, authenticated;

-- ── 12. Grants ────────────────────────────────────────────────
REVOKE ALL ON FUNCTION
  public.my_kyc_rights(), public.set_kyc_settings(integer, boolean),
  public.record_farmer_consent(uuid, text, text, date, text, text), public.withdraw_farmer_consent(uuid, text),
  public.set_farmer_kyc(uuid, text, text, text, text, text, text, text, text, text),
  public.reveal_farmer_kyc(uuid, text, text), public.log_kyc_export(integer, text), public.run_kyc_retention(boolean)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.my_kyc_rights(), public.set_kyc_settings(integer, boolean),
  public.record_farmer_consent(uuid, text, text, date, text, text), public.withdraw_farmer_consent(uuid, text),
  public.set_farmer_kyc(uuid, text, text, text, text, text, text, text, text, text),
  public.reveal_farmer_kyc(uuid, text, text), public.log_kyc_export(integer, text), public.run_kyc_retention(boolean)
TO authenticated;

SELECT public.attach_readonly_guard();
