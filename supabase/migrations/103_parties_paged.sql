-- ============================================================
-- Migration 103: the Parties list stays fast with thousands of parties.
--   * _party_issues: the search for a possible duplicate read every party once for each party waiting for approval (2.7 s with 900 waiting,
--     four times that with twice as many: the page then fails). It now looks duplicates up through indexes. Same answers as before.
--   * rpt_party_approvals takes the parties it is asked for (none given = all that are not approved).
--   * rpt_parties(...): one page of the list, searched, filtered and counted in the database.
-- Reads only; no party is changed. Needs 091 and 102. Safe to run twice.
-- ============================================================
CREATE INDEX IF NOT EXISTS idx_parties_mfms        ON parties (tenant_id, mfms_id)        WHERE mfms_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_parties_mfms_retail ON parties (tenant_id, mfms_id_retail) WHERE mfms_id_retail IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_parties_pan_key     ON parties (tenant_id, upper(btrim(pan)));
CREATE INDEX IF NOT EXISTS idx_parties_name_key    ON parties (tenant_id, lower(btrim(name)));

DO $$
DECLARE d text := pg_get_functiondef('public._party_issues(parties)'::regprocedure); i int; j int;
  a text := 'WHERE o.tenant_id = p.tenant_id AND o.id <> p.id AND o.is_active'; z text := 'ORDER BY o.display_name LIMIT 3';
BEGIN
  IF d LIKE '%UNION SELECT d.id%' THEN RETURN; END IF;
  i := position(a IN d); j := position(z IN d);
  IF i = 0 OR j < i THEN RAISE EXCEPTION '_party_issues has changed'; END IF;
  EXECUTE left(d, i + length(a) - 1) || $n$
              AND o.id IN (      -- one index for each: together in one OR they would mean reading every party
                    SELECT d.id FROM parties d WHERE d.tenant_id = p.tenant_id AND d.mfms_id = ANY (ARRAY[p.mfms_id, p.mfms_id_retail])
                    UNION SELECT d.id FROM parties d WHERE d.tenant_id = p.tenant_id AND d.mfms_id_retail = ANY (ARRAY[p.mfms_id, p.mfms_id_retail])
                    UNION SELECT d.id FROM parties d WHERE d.tenant_id = p.tenant_id AND upper(btrim(d.pan)) = upper(btrim(p.pan))
                    UNION SELECT d.id FROM parties d WHERE d.tenant_id = p.tenant_id AND lower(btrim(d.name)) = lower(btrim(p.name))
                       AND lower(btrim(COALESCE(d.proprietor_name, ''))) = lower(btrim(COALESCE(p.proprietor_name, '')))
                       AND lower(btrim(COALESCE(d.addr_village, ''))) = lower(btrim(COALESCE(p.addr_village, ''))))
            $n$ || substr(d, j);
END $$;

DROP FUNCTION IF EXISTS public.rpt_party_approvals();
CREATE OR REPLACE FUNCTION public.rpt_party_approvals(p_ids uuid[] DEFAULT NULL)
RETURNS TABLE(party_id uuid, issues text[]) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.id, public._party_issues(p) FROM parties p
   WHERE p.tenant_id = public.get_tenant_id() AND p.is_active AND p.approval_status <> 'APPROVED' AND (p_ids IS NULL OR p.id = ANY (p_ids))
$$;
REVOKE ALL ON FUNCTION public.rpt_party_approvals(uuid[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_party_approvals(uuid[]) TO authenticated;

/** One page by name. Every word of p_q must be found somewhere in the names, numbers, addresses or LOA numbers of a party (the same
 *  fields as partySearchText in src/lib/party-master.ts). `counts` follow the other filters; `areas` are all districts and sub-divisions of
 *  the list; `waiting` = every matching party when p_approval is PENDING (to approve them together). */
CREATE OR REPLACE FUNCTION public.rpt_parties(p_archived boolean DEFAULT false, p_approval text DEFAULT NULL, p_district text DEFAULT NULL,
  p_sub_division text DEFAULT NULL, p_q text DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
  WITH arg AS MATERIALIZED (
    SELECT public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size,
           regexp_split_to_array(lower(btrim(NULLIF(btrim(p_q), ''))), '\s+') AS words),
  loa AS MATERIALIZED (
    SELECT l.party_id, string_agg(l.licence_number, ' | ') AS numbers FROM arg JOIN licences l ON l.tenant_id = arg.tenant
     WHERE arg.words IS NOT NULL AND l.is_loa AND l.is_active AND l.party_id IS NOT NULL GROUP BY 1),
  every AS MATERIALIZED (
    SELECT p.id, p.display_name, p.approval_status, NULLIF(btrim(p.district), '') AS district, NULLIF(btrim(p.sub_division), '') AS sub_division,
           CASE WHEN arg.words IS NOT NULL THEN lower(concat_ws(' | ', p.display_name, p.name, p.proprietor_name, p.alias, p.code, p.gst_name, p.gst_concern_name,
             p.gst_proprietor_name, p.gst_address, p.gstin, p.pan, p.mfms_id, p.mfms_id_retail, p.trade_licence_no, p.place_of_business, p.addr_village, p.post_office,
             p.police_station, p.sub_division, p.district, p.state, p.pincode, p.address, p.phone, p.phone_contact, p.alt_phone, p.alt_phone_contact, p.email, loa.numbers)) END AS hay
      FROM arg JOIN parties p ON p.tenant_id = arg.tenant AND p.is_active = NOT COALESCE(p_archived, false) LEFT JOIN loa ON loa.party_id = p.id),
  found AS MATERIALIZED (
    SELECT e.* FROM every e, arg
     WHERE (NULLIF(p_district, '') IS NULL OR e.district = p_district) AND (NULLIF(p_sub_division, '') IS NULL OR e.sub_division = p_sub_division)
       AND (arg.words IS NULL OR NOT EXISTS (SELECT 1 FROM unnest(arg.words) w WHERE position(w IN e.hay) = 0))),
  picked AS MATERIALIZED (SELECT * FROM found WHERE p_approval IS NULL OR approval_status = p_approval),
  n AS (SELECT count(*) AS total FROM picked),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(n.total::numeric / arg.size), 1))::int AS page FROM n, arg),
  shown AS MATERIALIZED (
    SELECT id, display_name FROM picked ORDER BY display_name, id LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', n.total, 'page', pg.page, 'all', (SELECT count(*) FROM every),
    'counts', COALESCE((SELECT jsonb_object_agg(c.approval_status, c.k) FROM (SELECT approval_status, count(*) AS k FROM found GROUP BY 1) c), '{}'::jsonb),
    'areas', COALESCE((SELECT jsonb_agg(jsonb_build_array(a.district, a.sub_division) ORDER BY a.district, a.sub_division)
                         FROM (SELECT DISTINCT district, sub_division FROM every WHERE district IS NOT NULL OR sub_division IS NOT NULL) a), '[]'::jsonb),
    'waiting', CASE WHEN p_approval = 'PENDING' THEN COALESCE((SELECT jsonb_agg(k.id ORDER BY k.display_name, k.id) FROM picked k), '[]'::jsonb) ELSE '[]'::jsonb END,
    'rows', COALESCE((
      SELECT jsonb_agg(to_jsonb(p) - 'tenant_id' - 'organisation_id' || jsonb_build_object('issues', COALESCE(to_jsonb(i.issues), '[]'::jsonb), 'loas', COALESCE((
          SELECT jsonb_agg(jsonb_build_object('id', l.id, 'licence_type', l.licence_type, 'licence_number', l.licence_number, 'valid_from', l.valid_from, 'valid_to', l.valid_to,
                   'renewal_date', l.renewal_date, 'loa_level', l.loa_level, 'verification_status', l.verification_status, 'status', l.status, 'is_loa', l.is_loa, 'is_active', l.is_active)
                   ORDER BY l.licence_type, l.loa_level DESC, l.id)
            FROM licences l WHERE l.party_id = p.id AND l.is_loa AND l.is_active), '[]'::jsonb)) ORDER BY s.display_name, s.id)
        FROM shown s JOIN parties p ON p.id = s.id LEFT JOIN public.rpt_party_approvals(ARRAY(SELECT id FROM shown)) i ON i.party_id = s.id), '[]'::jsonb))
    FROM n, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_parties(boolean, text, text, text, text, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_parties(boolean, text, text, text, text, integer, integer) TO authenticated;
