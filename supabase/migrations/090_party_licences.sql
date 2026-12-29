-- ============================================================
-- Migration 090: a wholesale and a retail fertilizer licence for one shop.
-- Until now a party could hold one fertilizer LOA. A shop that is wholesaler and retailer has a number for each.
--   * licences.loa_level: WHOLESALE / RETAIL / BOTH (one paper for both), only on fertilizer LOAs. Older ones get it
--     from the party's fertilizer authorization; NULL = not known, counts as before.
--   * save_party_loas takes "level" per fertilizer LOA; without it (CSV file, dealer register) the party's classification decides.
--   * sale_eligibility: a wholesaler needs a wholesale licence, a retailer a retail one.
-- Safe to run twice.
-- ============================================================
CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

ALTER TABLE licences ADD COLUMN IF NOT EXISTS loa_level text;
COMMENT ON COLUMN licences.loa_level IS 'Fertilizer LOA only: WHOLESALE, RETAIL or BOTH; NULL = not known';
ALTER TABLE licences DROP CONSTRAINT IF EXISTS licences_loa_level_check;
ALTER TABLE licences ADD CONSTRAINT licences_loa_level_check
  CHECK (loa_level IS NULL OR (loa_level IN ('WHOLESALE', 'RETAIL', 'BOTH') AND licence_type::text = 'FERTILIZER'));

-- existing LOAs (nobody changed them, so no history entry and no new approval)
ALTER TABLE licences DISABLE TRIGGER USER;
UPDATE licences l SET loa_level = CASE p.fert_authorization::text WHEN 'WHOLESALER' THEN 'WHOLESALE' WHEN 'RETAILER' THEN 'RETAIL' ELSE 'BOTH' END
  FROM parties p
 WHERE p.id = l.party_id AND l.is_loa AND l.licence_type::text = 'FERTILIZER' AND l.loa_level IS NULL
   AND p.fert_authorization::text IN ('WHOLESALER', 'RETAILER', 'WHOLESALE_RETAIL');
ALTER TABLE licences ENABLE TRIGGER USER;

DROP INDEX IF EXISTS uq_party_loa_active;
CREATE UNIQUE INDEX uq_party_loa_active ON licences(party_id, licence_type, loa_level) WHERE (is_loa AND is_active);
CREATE UNIQUE INDEX IF NOT EXISTS uq_party_loa_active_other ON licences(party_id, licence_type) WHERE (is_loa AND is_active AND licence_type <> 'FERTILIZER');

CREATE OR REPLACE FUNCTION public.save_party_loas(p_party uuid, p_applicable boolean, p_loas jsonb)
 RETURNS void
 LANGUAGE plpgsql SET search_path = public AS $$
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
  v_level  text;
  v_seen   text[] := ARRAY[]::text[];     -- category, or category and level for fertilizer
  v_kept   uuid[] := ARRAY[]::uuid[];     -- the LOAs that stay
  v_nos    text[];
  v_status text;
  v_found  boolean;
  v_id     uuid;
  v_admin  boolean := public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']);
BEGIN
  SELECT * INTO pty FROM parties WHERE id = p_party AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Party not found'; END IF; PERFORM public.require_master_edit('parties', p_party); PERFORM set_config('fl.loa_internal', 'on', true);

  UPDATE parties SET loa_applicable = COALESCE(p_applicable, false) WHERE id = p_party;

  IF COALESCE(p_applicable, false) THEN
    IF p_loas IS NULL OR jsonb_typeof(p_loas) <> 'array' OR jsonb_array_length(p_loas) = 0 THEN
      RAISE EXCEPTION 'LOA is marked applicable: tick at least one of Fertilizer, Pesticide or Seed';
    END IF;
    SELECT array_agg(upper(btrim(x->>'number'))) INTO v_nos FROM jsonb_array_elements(p_loas) x;
    -- a number that moves between wholesale and retail while the shop holds two licences: free both places first
    IF (SELECT count(*) FROM licences WHERE party_id = p_party AND is_loa AND is_active AND licence_type::text = 'FERTILIZER') > 1
       AND EXISTS (SELECT 1 FROM licences l JOIN jsonb_array_elements(p_loas) x ON upper(btrim(x->>'number')) = l.licence_number
                    WHERE l.party_id = p_party AND l.is_loa AND l.is_active AND l.licence_type::text = 'FERTILIZER'
                      AND l.loa_level IS DISTINCT FROM NULLIF(upper(btrim(x->>'level')), '')) THEN
      UPDATE licences l SET loa_level = NULL, updated_by = auth.uid(),
             verification_status = CASE WHEN EXISTS (SELECT 1 FROM jsonb_array_elements(p_loas) x
                                                      WHERE upper(btrim(x->>'number')) = l.licence_number AND upper(btrim(x->>'level')) = l.loa_level)
                                        THEN l.verification_status ELSE 'UNVERIFIED'::licence_verification_status_enum END
       WHERE party_id = p_party AND is_loa AND is_active AND licence_type::text = 'FERTILIZER';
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
      v_level := NULL;
      IF v_type = 'FERTILIZER' THEN
        -- not said (CSV file, dealer register): as the party is classified
        v_level := COALESCE(NULLIF(upper(btrim(e->>'level')), ''),
                            CASE pty.fert_authorization::text WHEN 'WHOLESALER' THEN 'WHOLESALE' WHEN 'RETAILER' THEN 'RETAIL' WHEN 'WHOLESALE_RETAIL' THEN 'BOTH' END);
        IF v_level NOT IN ('WHOLESALE', 'RETAIL', 'BOTH') THEN RAISE EXCEPTION 'A fertilizer licence is for WHOLESALE, RETAIL or BOTH'; END IF;
        IF v_seen && (CASE v_level WHEN 'WHOLESALE' THEN ARRAY['WHOLESALE', 'BOTH'] WHEN 'RETAIL' THEN ARRAY['RETAIL', 'BOTH']
                                  ELSE ARRAY['WHOLESALE', 'RETAIL', 'BOTH'] END) THEN
          RAISE EXCEPTION 'One wholesale and one retail fertilizer licence per party';
        END IF;
        v_seen := v_seen || COALESCE(v_level, 'BOTH');
      ELSE
        IF v_type = ANY (v_seen) THEN RAISE EXCEPTION 'Only one % LOA per party', initcap(v_type); END IF;
        v_seen := v_seen || v_type;
      END IF;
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
       WHERE party_id = p_party AND is_loa AND is_active AND licence_type::text = v_type
         AND (licence_number = v_no                                                   -- the same licence, or a new number in its place
              OR (NOT licence_number = ANY (v_nos) AND NOT id = ANY (v_kept)
                  AND (v_type <> 'FERTILIZER' OR loa_level IS NOT DISTINCT FROM v_level OR loa_level IS NULL)))
       ORDER BY licence_number = v_no DESC, loa_level NULLS LAST LIMIT 1;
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
          licence_number = v_no, loa_level = v_level, valid_from = v_issue, valid_to = v_expiry, renewal_date = v_renew,
          status = v_status::licence_status_enum,
          verification_status = CASE
            WHEN v_ver THEN 'VERIFIED'::licence_verification_status_enum
            WHEN cur.is_active AND cur.licence_number = v_no AND cur.valid_from = v_issue AND cur.valid_to = v_expiry
                 AND cur.renewal_date IS NOT DISTINCT FROM v_renew AND (cur.loa_level IS NULL OR cur.loa_level = v_level) THEN cur.verification_status
            ELSE 'UNVERIFIED'::licence_verification_status_enum END,
          verified_by = CASE WHEN v_ver AND cur.verification_status <> 'VERIFIED' THEN auth.uid() ELSE verified_by END,
          verified_at = CASE WHEN v_ver AND cur.verification_status <> 'VERIFIED' THEN now() ELSE verified_at END,
          updated_by = auth.uid()
         WHERE id = cur.id;
        v_kept := v_kept || cur.id;
      ELSE
        INSERT INTO licences(tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to, renewal_date,
                             entity_type, entity_id, party_id, approved_categories, status, verification_status,
                             verified_by, verified_at, is_loa, loa_level, created_by)
        VALUES (pty.tenant_id, pty.organisation_id, v_no, v_type::licence_type_enum, v_issue, v_expiry, v_renew,
                'PARTY', p_party, p_party, ARRAY[v_type], v_status::licence_status_enum,
                CASE WHEN v_ver THEN 'VERIFIED' ELSE 'UNVERIFIED' END::licence_verification_status_enum,
                CASE WHEN v_ver THEN auth.uid() END, CASE WHEN v_ver THEN now() END, true, v_level, auth.uid())
        RETURNING id INTO v_id;
        v_kept := v_kept || v_id;
      END IF;
    END LOOP;
  END IF;

  -- licences not given (or LOA not applicable): archive the old LOA
  UPDATE licences SET is_active = false, archived_at = now(), updated_by = auth.uid()
   WHERE party_id = p_party AND is_loa AND is_active AND NOT id = ANY (v_kept);

  -- recompute after loa_applicable / LOAs changed
  PERFORM set_config('fl.loa_internal', 'off', true); UPDATE parties SET display_name = NULL WHERE id = p_party;
EXCEPTION
  WHEN unique_violation THEN
    RAISE EXCEPTION 'LOA number % is already recorded for another party or licence', v_no;
END $$;

SELECT _patch_function('sale_eligibility(uuid,uuid,date)', $a$AND l.licence_type::TEXT = ANY (need_types)$a$,
  $n$AND l.licence_type::TEXT = ANY (need_types) AND (l.loa_level IS NULL OR l.loa_level = 'BOTH' OR pty.fert_authorization = 'WHOLESALE_RETAIL' OR l.loa_level = CASE pty.fert_authorization WHEN 'WHOLESALER' THEN 'WHOLESALE' ELSE 'RETAIL' END)$n$);

-- wholesale / retail in the party's change history
SELECT _patch_function('trg_party_loa_changed()', a, n) FROM (VALUES
  ($a$|| COALESCE(', renewal ' || OLD.renewal_date, '')$a$, $n$|| COALESCE(', renewal ' || OLD.renewal_date, '') || COALESCE(', ' || lower(OLD.loa_level), '')$n$),
  ($a$|| COALESCE(', renewal ' || NEW.renewal_date, '')$a$, $n$|| COALESCE(', renewal ' || NEW.renewal_date, '') || COALESCE(', ' || lower(NEW.loa_level), '')$n$)) x(a, n);

DROP FUNCTION public._patch_function(regprocedure, text, text);
NOTIFY pgrst, 'reload schema';
SELECT count(*) AS fertilizer_loas, count(loa_level) AS with_wholesale_or_retail FROM licences WHERE is_loa AND licence_type::text = 'FERTILIZER';
