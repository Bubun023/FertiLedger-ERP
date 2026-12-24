-- ============================================================
-- 071: Party and farmer master as the client keeps it (FERTILEDGER PARTY+FARMER CHANGES, 10-11-26)
--
-- Party
--  * Concern name = parties.name; new proprietor_name.
--  * Address split: AT (village) / PO / PS / sub-division / district / PIN, for area-wise summaries.
--  * LOA (letter of authorisation) per category: Fertilizer / Pesticide / Seed, each with number, issue, renewal and
--    expiry date. Stored in the licences table (is_loa = true), so the fertilizer sale eligibility check (057/058)
--    keeps reading them. Number format: F/P/S + 5 digits, the letter must match the category. One active LOA per
--    party and category. Saved only through save_party_loas().
--  * MFMS ID: 6-7 digits (new column mfms_id; the old free-text fms_dealer_id is left as it was).
--  * GST block: GSTIN, PAN taken from the GSTIN (chars 3-12), state code from the GSTIN, GST concern name,
--    GST proprietor name, GST address.
--  * display_name, kept by triggers, used in every picker:
--      with LOA:     PROPRIETOR(CONCERN) - <MFMS ID if fertilizer LOA>, <pesticide LOA>, <seed LOA>
--      without LOA:  PROPRIETOR(CONCERN) - <village>
--    (no proprietor name -> just the concern name, e.g. a supplier company)
-- Farmer
--  * PO and PS in the address.
--  * farmer_type INDEPENDENT / LINKED; a linked farmer is mapped to a non-LOA retailer (linked_retailer_id).
-- ============================================================

-- ── 1. Party columns ──────────────────────────────────────────
ALTER TABLE parties
  ADD COLUMN IF NOT EXISTS proprietor_name     text,
  ADD COLUMN IF NOT EXISTS mfms_id             text,
  ADD COLUMN IF NOT EXISTS loa_applicable      boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS addr_village        text,          -- AT
  ADD COLUMN IF NOT EXISTS post_office         text,          -- PO
  ADD COLUMN IF NOT EXISTS police_station      text,          -- PS
  ADD COLUMN IF NOT EXISTS sub_division        text,
  ADD COLUMN IF NOT EXISTS gst_concern_name    text,
  ADD COLUMN IF NOT EXISTS gst_proprietor_name text,
  ADD COLUMN IF NOT EXISTS gst_address         text,
  ADD COLUMN IF NOT EXISTS display_name        text;

-- the old dealer id becomes the MFMS ID where it already has the right shape
UPDATE parties SET mfms_id = btrim(fms_dealer_id)
 WHERE mfms_id IS NULL AND btrim(fms_dealer_id) ~ '^[0-9]{6,7}$';

DO $$ BEGIN
  ALTER TABLE parties ADD CONSTRAINT parties_mfms_id_format CHECK (mfms_id IS NULL OR mfms_id ~ '^[0-9]{6,7}$');
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE INDEX IF NOT EXISTS idx_parties_area ON parties(tenant_id, organisation_id, district, sub_division);

-- ── 2. LOA rows in licences ───────────────────────────────────
ALTER TABLE licences
  ADD COLUMN IF NOT EXISTS is_loa       boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS renewal_date date;

DO $$ BEGIN
  ALTER TABLE licences ADD CONSTRAINT licences_loa_format CHECK (
    NOT is_loa OR (licence_type::text IN ('FERTILIZER', 'PESTICIDE', 'SEED')
                   AND licence_number ~ '^[FPS][0-9]{5}$'
                   AND left(licence_number, 1) = left(licence_type::text, 1)
                   AND party_id IS NOT NULL));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

DO $$ BEGIN
  ALTER TABLE licences ADD CONSTRAINT licences_renewal_date_range CHECK (
    renewal_date IS NULL OR (renewal_date >= valid_from AND renewal_date <= valid_to));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

CREATE UNIQUE INDEX IF NOT EXISTS uq_party_loa_active ON licences(party_id, licence_type) WHERE is_loa AND is_active;

-- ── 3. Display name ───────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._party_display_name(p_id uuid, p_name text, p_proprietor text, p_village text,
                                                       p_mfms text, p_loa_applicable boolean)
RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_concern text := NULLIF(btrim(p_name), '');
  v_prop    text := NULLIF(btrim(p_proprietor), '');
  v_head    text;
  v_ids     text[] := ARRAY[]::text[];
  v_fert    text; v_pest text; v_seed text;
BEGIN
  v_head := CASE WHEN v_prop IS NULL THEN COALESCE(v_concern, '')
                 ELSE v_prop || '(' || COALESCE(v_concern, v_prop) || ')' END;
  IF p_loa_applicable AND p_id IS NOT NULL THEN
    SELECT max(licence_number) FILTER (WHERE licence_type::text = 'FERTILIZER'),
           max(licence_number) FILTER (WHERE licence_type::text = 'PESTICIDE'),
           max(licence_number) FILTER (WHERE licence_type::text = 'SEED')
      INTO v_fert, v_pest, v_seed
      FROM licences
     WHERE party_id = p_id AND is_loa AND is_active AND status::text <> 'CANCELLED';
    IF v_fert IS NOT NULL THEN v_ids := v_ids || COALESCE(NULLIF(btrim(p_mfms), ''), v_fert); END IF;
    IF v_pest IS NOT NULL THEN v_ids := v_ids || v_pest; END IF;
    IF v_seed IS NOT NULL THEN v_ids := v_ids || v_seed; END IF;
  END IF;
  IF cardinality(v_ids) > 0 THEN
    RETURN v_head || ' - ' || array_to_string(v_ids, ', ');
  ELSIF NULLIF(btrim(p_village), '') IS NOT NULL THEN
    RETURN v_head || ' - ' || btrim(p_village);
  END IF;
  RETURN v_head;
END $$;
REVOKE ALL ON FUNCTION public._party_display_name(uuid, text, text, text, text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public._party_display_name(uuid, text, text, text, text, boolean) TO authenticated;

-- PAN and state code come from the GSTIN; display name is always derived
CREATE OR REPLACE FUNCTION public.trg_party_derive()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  NEW.gstin := NULLIF(upper(btrim(NEW.gstin)), '');
  IF NEW.gstin ~ '^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][1-9A-Z]Z[0-9A-Z]$' THEN
    NEW.pan := substr(NEW.gstin, 3, 10);
    IF NULLIF(btrim(NEW.state_code), '') IS NULL THEN NEW.state_code := left(NEW.gstin, 2); END IF;
  END IF;
  NEW.mfms_id := NULLIF(btrim(NEW.mfms_id), '');
  NEW.display_name := public._party_display_name(NEW.id, NEW.name, NEW.proprietor_name, NEW.addr_village,
                                                 NEW.mfms_id, NEW.loa_applicable);
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS b_party_derive ON parties;
CREATE TRIGGER b_party_derive BEFORE INSERT OR UPDATE ON parties
  FOR EACH ROW EXECUTE FUNCTION public.trg_party_derive();

-- a change to a party's LOA re-derives the party's display name
CREATE OR REPLACE FUNCTION public.trg_licence_party_display()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_ids uuid[];
BEGIN
  IF TG_OP IN ('UPDATE', 'DELETE') AND OLD.is_loa THEN v_ids := v_ids || OLD.party_id; END IF;
  IF TG_OP IN ('INSERT', 'UPDATE') AND NEW.is_loa THEN v_ids := v_ids || NEW.party_id; END IF;
  IF v_ids IS NOT NULL THEN
    UPDATE parties p
       SET display_name = public._party_display_name(p.id, p.name, p.proprietor_name, p.addr_village, p.mfms_id, p.loa_applicable)
     WHERE p.id = ANY (v_ids);
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.trg_licence_party_display() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS z_licence_party_display ON licences;
CREATE TRIGGER z_licence_party_display AFTER INSERT OR UPDATE OR DELETE ON licences
  FOR EACH ROW EXECUTE FUNCTION public.trg_licence_party_display();

-- fill display_name (and PAN / state code from GSTIN) for existing parties
UPDATE parties SET display_name = NULL;

-- ── 4. Saving a party's LOAs ──────────────────────────────────
-- p_loas: [{"type":"FERTILIZER","number":"F05189","issue_date":"2024-04-01","renewal_date":null,
--           "expiry_date":"2027-03-31","verified":false}, ...]; a category left out has no LOA (an existing one is archived).
-- A LOA starts UNVERIFIED (a fertilizer sale needs a VERIFIED one); "verified": true needs Super Admin / Branch Admin.
-- Changing the number or dates of a verified LOA sets it back to UNVERIFIED unless verified again.
CREATE OR REPLACE FUNCTION public.save_party_loas(p_party uuid, p_applicable boolean, p_loas jsonb)
RETURNS void LANGUAGE plpgsql SET search_path = public AS $$
DECLARE
  pty      parties%ROWTYPE;
  e        jsonb;
  v_type   text;
  v_no     text;
  v_issue  date;
  v_renew  date;
  v_expiry date;
  v_ver    boolean;
  cur      licences%ROWTYPE;
  v_seen   text[] := ARRAY[]::text[];
  v_status text;
  v_found  boolean;
  v_admin  boolean := public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']);
BEGIN
  SELECT * INTO pty FROM parties WHERE id = p_party AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Party not found'; END IF;

  UPDATE parties SET loa_applicable = COALESCE(p_applicable, false) WHERE id = p_party;

  IF COALESCE(p_applicable, false) THEN
    IF p_loas IS NULL OR jsonb_typeof(p_loas) <> 'array' OR jsonb_array_length(p_loas) = 0 THEN
      RAISE EXCEPTION 'LOA is marked applicable: tick at least one of Fertilizer, Pesticide or Seed';
    END IF;
    FOR e IN SELECT * FROM jsonb_array_elements(p_loas) LOOP
      v_type   := upper(btrim(e->>'type'));
      v_no     := upper(btrim(e->>'number'));
      v_issue  := NULLIF(e->>'issue_date', '')::date;
      v_renew  := NULLIF(e->>'renewal_date', '')::date;
      v_expiry := NULLIF(e->>'expiry_date', '')::date;
      v_ver    := COALESCE((e->>'verified')::boolean, false);

      IF v_type IS NULL OR v_type NOT IN ('FERTILIZER', 'PESTICIDE', 'SEED') THEN
        RAISE EXCEPTION 'LOA category must be FERTILIZER, PESTICIDE or SEED';
      END IF;
      IF v_type = ANY (v_seen) THEN RAISE EXCEPTION 'Only one % LOA per party', initcap(v_type); END IF;
      v_seen := v_seen || v_type;
      IF v_no IS NULL OR v_no !~ '^[FPS][0-9]{5}$' THEN
        RAISE EXCEPTION '% LOA number must be a letter and 5 digits, e.g. %05189', initcap(v_type), left(v_type, 1);
      END IF;
      IF left(v_no, 1) <> left(v_type, 1) THEN
        RAISE EXCEPTION '% LOA number must start with % (got %)', initcap(v_type), left(v_type, 1), v_no;
      END IF;
      IF v_issue IS NULL OR v_expiry IS NULL THEN
        RAISE EXCEPTION '% LOA %: enter the issue date and the expiry date', initcap(v_type), v_no;
      END IF;
      IF v_expiry < v_issue THEN
        RAISE EXCEPTION '% LOA %: the expiry date is before the issue date', initcap(v_type), v_no;
      END IF;
      IF v_renew IS NOT NULL AND (v_renew < v_issue OR v_renew > v_expiry) THEN
        RAISE EXCEPTION '% LOA %: the renewal date must be between the issue date and the expiry date', initcap(v_type), v_no;
      END IF;
      IF v_type = 'FERTILIZER' AND pty.mfms_id IS NULL THEN
        RAISE EXCEPTION 'Enter the MFMS ID (6-7 digits) for a party with a fertilizer LOA';
      END IF;
      IF v_ver AND NOT v_admin THEN
        RAISE EXCEPTION 'Only a Super Admin or Branch Admin can mark an LOA as verified';
      END IF;
      v_status := CASE WHEN v_expiry < CURRENT_DATE THEN 'EXPIRED' ELSE 'ACTIVE' END;

      SELECT * INTO cur FROM licences
       WHERE party_id = p_party AND is_loa AND is_active AND licence_type::text = v_type;
      v_found := FOUND;
      IF NOT v_found THEN
        -- the same number already on file for THIS party (an archived LOA, or a licence entered on the Licences
        -- screen): take that row over instead of tripping the unique licence number
        SELECT * INTO cur FROM licences
         WHERE party_id = p_party AND tenant_id = pty.tenant_id AND organisation_id = pty.organisation_id
           AND upper(btrim(licence_number)) = v_no
         ORDER BY is_active DESC, created_at DESC LIMIT 1;
        v_found := FOUND;
      END IF;
      IF v_found THEN
        UPDATE licences SET
          is_loa = true, is_active = true, archived_at = NULL, licence_type = v_type::licence_type_enum,
          entity_type = 'PARTY', entity_id = p_party,
          approved_categories = CASE WHEN COALESCE(cardinality(approved_categories), 0) = 0 THEN ARRAY[v_type]
                                     ELSE approved_categories END,
          licence_number = v_no, valid_from = v_issue, valid_to = v_expiry, renewal_date = v_renew,
          status = v_status::licence_status_enum,
          verification_status = CASE
            WHEN v_ver THEN 'VERIFIED'::licence_verification_status_enum
            WHEN cur.is_active AND cur.licence_number = v_no AND cur.valid_from = v_issue AND cur.valid_to = v_expiry
                 AND cur.renewal_date IS NOT DISTINCT FROM v_renew THEN cur.verification_status
            ELSE 'UNVERIFIED'::licence_verification_status_enum END,
          verified_by = CASE WHEN v_ver AND cur.verification_status <> 'VERIFIED' THEN auth.uid() ELSE verified_by END,
          verified_at = CASE WHEN v_ver AND cur.verification_status <> 'VERIFIED' THEN now() ELSE verified_at END,
          updated_by = auth.uid()
         WHERE id = cur.id;
      ELSE
        INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, renewal_date,
                             entity_type, entity_id, party_id, approved_categories, status, verification_status,
                             verified_by, verified_at, is_loa, created_by)
        VALUES (pty.tenant_id, pty.organisation_id, v_no, v_type::licence_type_enum, v_issue, v_expiry, v_renew,
                'PARTY', p_party, p_party, ARRAY[v_type], v_status::licence_status_enum,
                CASE WHEN v_ver THEN 'VERIFIED' ELSE 'UNVERIFIED' END::licence_verification_status_enum,
                CASE WHEN v_ver THEN auth.uid() END, CASE WHEN v_ver THEN now() END, true, auth.uid());
      END IF;
    END LOOP;
  END IF;

  -- categories not given (or LOA not applicable): archive the old LOA
  UPDATE licences SET is_active = false, archived_at = now(), updated_by = auth.uid()
   WHERE party_id = p_party AND is_loa AND is_active AND NOT (licence_type::text = ANY (v_seen));

  -- recompute after loa_applicable / LOAs changed
  UPDATE parties SET display_name = NULL WHERE id = p_party;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'LOA number % is already recorded for another party or licence', v_no;
END $$;
REVOKE ALL ON FUNCTION public.save_party_loas(uuid, boolean, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_party_loas(uuid, boolean, jsonb) TO authenticated;

-- ── 5. Farmer columns ─────────────────────────────────────────
ALTER TABLE farmers
  ADD COLUMN IF NOT EXISTS post_office        text,
  ADD COLUMN IF NOT EXISTS police_station     text,
  ADD COLUMN IF NOT EXISTS farmer_type        text NOT NULL DEFAULT 'INDEPENDENT',
  ADD COLUMN IF NOT EXISTS linked_retailer_id uuid REFERENCES parties(id);

DO $$ BEGIN
  ALTER TABLE farmers ADD CONSTRAINT farmers_type_link CHECK (
    (farmer_type = 'INDEPENDENT' AND linked_retailer_id IS NULL) OR (farmer_type = 'LINKED' AND linked_retailer_id IS NOT NULL));
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE INDEX IF NOT EXISTS idx_farmers_linked_retailer ON farmers(linked_retailer_id) WHERE linked_retailer_id IS NOT NULL;

-- a linked farmer must point at an active non-LOA retailer of the same company
CREATE OR REPLACE FUNCTION public.trg_farmer_linked_retailer()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE pty parties%ROWTYPE;
BEGIN
  IF NEW.linked_retailer_id IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND NEW.linked_retailer_id IS NOT DISTINCT FROM OLD.linked_retailer_id THEN RETURN NEW; END IF;
  SELECT * INTO pty FROM parties WHERE id = NEW.linked_retailer_id;
  IF NOT FOUND OR pty.tenant_id <> NEW.tenant_id THEN RAISE EXCEPTION 'Linked retailer not found'; END IF;
  IF NOT pty.is_active THEN RAISE EXCEPTION 'Retailer % is archived', pty.name; END IF;
  IF NOT (pty.is_customer OR pty.party_type::text IN ('CUSTOMER', 'BOTH')) THEN
    RAISE EXCEPTION '% is not a customer, so a farmer cannot be linked to it', pty.name;
  END IF;
  IF pty.loa_applicable THEN
    RAISE EXCEPTION '% holds an LOA: farmers are linked only to non-LOA retailers', pty.name;
  END IF;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.trg_farmer_linked_retailer() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS c_farmers_linked_retailer ON farmers;
CREATE TRIGGER c_farmers_linked_retailer BEFORE INSERT OR UPDATE ON farmers
  FOR EACH ROW EXECUTE FUNCTION public.trg_farmer_linked_retailer();

-- farmers has column-level privileges (062): grant the new columns
GRANT SELECT (post_office, police_station, farmer_type, linked_retailer_id) ON farmers TO authenticated;
GRANT INSERT (post_office, police_station, farmer_type, linked_retailer_id) ON farmers TO authenticated;
GRANT UPDATE (post_office, police_station, farmer_type, linked_retailer_id) ON farmers TO authenticated;
