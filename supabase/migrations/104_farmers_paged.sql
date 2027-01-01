-- ============================================================
-- Migration 104: the Farmers list stays fast with thousands of farmers.
--   * rpt_farmers(...): one page of the list, searched, filtered and counted in the database. Identity numbers stay masked.
-- Reads only; no farmer is changed. Needs 071 and 103. Safe to run twice.
-- ============================================================

/** One page by name. Every word of p_q must be found somewhere in the code, names, phones, address, registration no., last 4 digits of the
 *  Aadhaar or the linked retailer's name. `counts` (per KYC status) follow the other filters; `districts` are all districts of the list.
 *  Runs with the user's own rights: only columns open to users may be named here (never the encrypted ones, never f.*). */
CREATE OR REPLACE FUNCTION public.rpt_farmers(p_archived boolean DEFAULT false, p_kyc text DEFAULT NULL, p_district text DEFAULT NULL,
  p_q text DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
  WITH arg AS MATERIALIZED (
    SELECT public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 1000) AS size,
           regexp_split_to_array(lower(btrim(NULLIF(btrim(p_q), ''))), '\s+') AS words),
  every AS MATERIALIZED (
    SELECT f.id, lower(concat_ws(' ', f.first_name, f.last_name)) AS name, f.kyc_status::text AS kyc, NULLIF(btrim(f.district), '') AS district,
           CASE WHEN arg.words IS NOT NULL THEN lower(concat_ws(' | ', f.farmer_code, f.first_name, f.last_name, f.father_spouse_name, f.phone, f.alt_phone, f.village,
             f.post_office, f.police_station, f.gram_panchayat, f.block_name, f.district, f.state, f.pin, f.farmer_registration_no, f.aadhaar_last4,
             (SELECT concat_ws(' | ', r.display_name, r.name) FROM parties r WHERE r.id = f.linked_retailer_id))) END AS hay
      FROM arg JOIN farmers f ON f.tenant_id = arg.tenant AND f.is_active = NOT COALESCE(p_archived, false)),
  found AS MATERIALIZED (
    SELECT e.* FROM every e, arg
     WHERE (NULLIF(p_district, '') IS NULL OR e.district = p_district)
       AND (arg.words IS NULL OR NOT EXISTS (SELECT 1 FROM unnest(arg.words) w WHERE position(w IN e.hay) = 0))),
  picked AS MATERIALIZED (SELECT * FROM found WHERE p_kyc IS NULL OR kyc = p_kyc),
  n AS (SELECT count(*) AS total FROM picked),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(n.total::numeric / arg.size), 1))::int AS page FROM n, arg),
  shown AS MATERIALIZED (
    SELECT id, name FROM picked ORDER BY name, id LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', n.total, 'page', pg.page, 'all', (SELECT count(*) FROM every),
    'counts', COALESCE((SELECT jsonb_object_agg(c.kyc, c.k) FROM (SELECT kyc, count(*) AS k FROM found GROUP BY 1) c), '{}'::jsonb),
    'districts', COALESCE((SELECT jsonb_agg(d.district ORDER BY d.district) FROM (SELECT DISTINCT district FROM every WHERE district IS NOT NULL) d), '[]'::jsonb),
    'rows', COALESCE((SELECT jsonb_agg(to_jsonb(x) - 'sort_name' ORDER BY x.sort_name, x.id) FROM (
      SELECT s.name AS sort_name, f.id, f.farmer_code, f.first_name, f.last_name, f.father_spouse_name, f.phone, f.alt_phone, f.village, f.gram_panchayat, f.block_name,
             f.district, f.state, f.pin, f.farmer_registration_no, f.land_category, f.cultivated_area_acres, f.primary_crop, f.primary_season, f.land_record_ref,
             f.kisan_credit_card_ref, f.fpo_membership_no, f.preferred_retailer_id, f.aadhaar_last4, f.post_office, f.police_station, f.farmer_type,
             f.linked_retailer_id, f.aadhaar_ref, f.has_full_aadhaar, f.pan_masked, f.has_full_pan, f.kyc_status, f.consent_date, f.consent_mode, f.kyc_purged_at,
             f.is_active, f.created_at, COALESCE(r.display_name, r.name) AS linked_retailer_name,
             COALESCE(r.is_active AND r.is_customer AND NOT r.loa_applicable, false) AS linked_retailer_ok
        FROM shown s JOIN farmers f ON f.id = s.id LEFT JOIN parties r ON r.id = f.linked_retailer_id) x), '[]'::jsonb))
    FROM n, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_farmers(boolean, text, text, text, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_farmers(boolean, text, text, text, integer, integer) TO authenticated;
