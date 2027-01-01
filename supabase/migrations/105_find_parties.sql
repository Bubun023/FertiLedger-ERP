-- ============================================================
-- Migration 105: the search box for a customer / supplier on a form.
--   * rpt_find_parties(...): the first parties that match what is typed, or the parties with the given ids.
-- Reads only; no party is changed. Needs 103. Safe to run twice.
-- ============================================================

/** p_kind: CUSTOMER, SUPPLIER or NULL = any. Active parties by name; every word of p_q must be found in the same fields as in rpt_parties.
 *  With p_ids: exactly these parties, archived ones too (an order or an entry being corrected may name one), whatever p_kind and p_q say. */
CREATE OR REPLACE FUNCTION public.rpt_find_parties(p_q text DEFAULT NULL, p_kind text DEFAULT NULL, p_ids uuid[] DEFAULT NULL, p_size integer DEFAULT 20)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
  WITH arg AS MATERIALIZED (
    SELECT public.get_tenant_id() AS tenant, CASE WHEN p_ids IS NULL THEN regexp_split_to_array(lower(btrim(NULLIF(btrim(p_q), ''))), '\s+') END AS words),
  loa AS MATERIALIZED (
    SELECT l.party_id, string_agg(l.licence_number, ' | ') AS numbers FROM arg JOIN licences l ON l.tenant_id = arg.tenant
     WHERE arg.words IS NOT NULL AND l.is_loa AND l.is_active AND l.party_id IS NOT NULL GROUP BY 1),
  found AS MATERIALIZED (
    SELECT p.id, p.display_name FROM arg JOIN parties p ON p.tenant_id = arg.tenant LEFT JOIN loa ON loa.party_id = p.id
     WHERE CASE WHEN p_ids IS NOT NULL THEN p.id = ANY (p_ids) ELSE p.is_active
       AND (p_kind IS NULL OR (p_kind = 'CUSTOMER' AND (p.is_customer OR p.party_type::text IN ('CUSTOMER', 'BOTH')))
                           OR (p_kind = 'SUPPLIER' AND (p.is_supplier OR p.party_type::text IN ('SUPPLIER', 'BOTH'))))
       AND (arg.words IS NULL OR NOT EXISTS (SELECT 1 FROM unnest(arg.words) w WHERE position(w IN
             lower(concat_ws(' | ', p.display_name, p.name, p.proprietor_name, p.alias, p.code, p.gst_name, p.gst_concern_name,
             p.gst_proprietor_name, p.gst_address, p.gstin, p.pan, p.mfms_id, p.mfms_id_retail, p.trade_licence_no, p.place_of_business, p.addr_village, p.post_office,
             p.police_station, p.sub_division, p.district, p.state, p.pincode, p.address, p.phone, p.phone_contact, p.alt_phone, p.alt_phone_contact, p.email, loa.numbers))) = 0)) END)
  SELECT jsonb_build_object('total', (SELECT count(*) FROM found), 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object('id', p.id, 'name', COALESCE(p.display_name, p.name), 'code', p.code, 'gstin', p.gstin, 'phone', p.phone, 'address', p.address,
             'place', COALESCE(NULLIF(btrim(p.addr_village), ''), NULLIF(btrim(p.place_of_business), '')), 'district', NULLIF(btrim(p.district), ''),
             'fert_authorization', p.fert_authorization, 'state_code', p.state_code, 'credit_days', p.credit_days,
             'approval', p.approval_status, 'is_active', p.is_active) ORDER BY s.display_name, s.id)
      FROM (SELECT * FROM found ORDER BY display_name, id LIMIT CASE WHEN p_ids IS NULL THEN LEAST(GREATEST(COALESCE(p_size, 20), 1), 100) END) s JOIN parties p ON p.id = s.id), '[]'::jsonb))
$$;
REVOKE ALL ON FUNCTION public.rpt_find_parties(text, text, uuid[], integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_find_parties(text, text, uuid[], integer) TO authenticated;
