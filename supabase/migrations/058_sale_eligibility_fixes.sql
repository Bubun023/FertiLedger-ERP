-- ============================================================
-- 058: Phase A rectifications to sale eligibility (057)
--
-- 0. parties.district did not exist (only farmers have it), yet 057 reads it: every sale to a
--    party with a valid verified licence failed with "record pty has no field district".
--    The column is added here and is editable on the party form.
-- 1. A licence counts for a party when it is linked EITHER the new way
--    (entity_type = 'PARTY' AND entity_id = party) OR the old way (party_id = party).
--    Rows saved with only party_id (before 016's backfill ran, or by older code) were ignored,
--    which blocked sales to correctly licensed parties.
-- 2. Only licences of the party's own tenant are considered.
-- 3. Approved categories / districts are compared ignoring case and surrounding spaces,
--    because they are typed by hand ("Fertilizer", " pune").
-- 4. In post_sales_invoice the eligibility check now runs AFTER the permission check,
--    so a user without sales.post gets "permission denied", not a compliance message.
-- 5. vw_sales_licence_check lists licences linked either way.
-- ============================================================

ALTER TABLE parties ADD COLUMN IF NOT EXISTS district TEXT;

CREATE OR REPLACE FUNCTION public.sale_eligibility(p_party_id UUID, p_product_id UUID, p_on DATE)
RETURNS TABLE (verdict TEXT, reason TEXT)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  pty        parties%ROWTYPE;
  prod       products%ROWTYPE;
  lic        licences%ROWTYPE;
  need_types TEXT[];
  best_rank  INT := 0;          -- ALLOW 3 > HOLD 2 > BLOCK 1 ; keep the most permissive licence
  best_v     TEXT := 'BLOCK';
  best_r     TEXT := 'No fertilizer licence on file for this party';
  v          TEXT;
  r          TEXT;
  rank       INT;
BEGIN
  SELECT * INTO prod FROM products WHERE id = p_product_id;
  IF NOT FOUND OR NOT public.is_licence_controlled(p_product_id) THEN
    RETURN QUERY SELECT 'ALLOW'::TEXT, 'Product does not need a licence check'::TEXT;
    RETURN;
  END IF;

  SELECT * INTO pty FROM parties WHERE id = p_party_id;
  IF NOT FOUND THEN
    RETURN QUERY SELECT 'BLOCK'::TEXT, 'Party not found'::TEXT;
    RETURN;
  END IF;

  IF pty.fert_authorization IS NULL THEN
    RETURN QUERY SELECT 'HOLD'::TEXT, 'Party has no fertilizer authorization classification'::TEXT;
    RETURN;
  END IF;
  IF pty.fert_authorization = 'FARMER' THEN
    RETURN QUERY SELECT 'HOLD'::TEXT, 'Farmers buy through the farmer PoS process, not a tax invoice'::TEXT;
    RETURN;
  END IF;
  IF pty.fert_authorization IN ('COOPERATIVE', 'FPO', 'INSTITUTIONAL') THEN
    RETURN QUERY SELECT 'HOLD'::TEXT,
      ('Manual authorization check required for ' || pty.fert_authorization)::TEXT;
    RETURN;
  END IF;

  need_types := CASE pty.fert_authorization
    WHEN 'WHOLESALER'        THEN ARRAY['FERTILIZER_WHOLESALE', 'FERTILIZER']
    WHEN 'RETAILER'          THEN ARRAY['FERTILIZER_RETAIL', 'FERTILIZER']
    ELSE                          ARRAY['FERTILIZER_WHOLESALE', 'FERTILIZER_RETAIL', 'FERTILIZER']
  END;

  FOR lic IN
    SELECT * FROM licences l
     WHERE l.tenant_id = pty.tenant_id
       AND ((l.entity_type = 'PARTY' AND l.entity_id = p_party_id) OR l.party_id = p_party_id)
       AND l.is_active
       AND l.licence_type::TEXT = ANY (need_types)
  LOOP
    IF lic.status IN ('SUSPENDED', 'CANCELLED') THEN
      v := 'BLOCK'; r := 'Licence ' || lic.licence_number || ' is ' || lic.status::TEXT;
    ELSIF lic.status = 'EXPIRED' OR lic.valid_to < p_on THEN
      v := 'BLOCK'; r := 'Licence ' || lic.licence_number || ' expired on ' || lic.valid_to::TEXT;
    ELSIF lic.valid_from > p_on THEN
      v := 'BLOCK'; r := 'Licence ' || lic.licence_number || ' not valid until ' || lic.valid_from::TEXT;
    ELSIF lic.verification_status <> 'VERIFIED' THEN
      v := 'HOLD'; r := 'Licence ' || lic.licence_number || ' is not verified yet';
    ELSIF lic.approved_categories IS NOT NULL AND cardinality(lic.approved_categories) > 0
          AND NOT EXISTS (SELECT 1 FROM unnest(lic.approved_categories) c
                           WHERE upper(btrim(c)) = prod.category::TEXT) THEN
      v := 'BLOCK'; r := 'Product category is outside licence ' || lic.licence_number;
    ELSIF lic.approved_districts IS NOT NULL AND cardinality(lic.approved_districts) > 0
          AND NOT EXISTS (SELECT 1 FROM unnest(lic.approved_districts) d
                           WHERE lower(btrim(d)) = lower(btrim(COALESCE(pty.district, '')))) THEN
      v := 'BLOCK'; r := 'Party district is outside licence ' || lic.licence_number || ' coverage';
    ELSE
      v := 'ALLOW'; r := 'Licence ' || lic.licence_number || ' valid';
    END IF;

    rank := CASE v WHEN 'ALLOW' THEN 3 WHEN 'HOLD' THEN 2 ELSE 1 END;
    IF rank > best_rank THEN
      best_rank := rank; best_v := v; best_r := r;
    END IF;
  END LOOP;

  RETURN QUERY SELECT best_v, best_r;
END;
$$;

-- ── Move the eligibility check after the permission check ─────
DO $$
DECLARE
  def    TEXT;
  newdef TEXT;
  line   CONSTANT TEXT := 'PERFORM public.require_sale_eligibility(p_invoice_id);';
BEGIN
  def := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);

  -- take the existing call out (wherever 057 put it)
  newdef := regexp_replace(def, '[ \t]*PERFORM public\.require_sale_eligibility\(p_invoice_id\);\r?\n', '', 'g');

  IF newdef ~ 'PERFORM public\.require_permission\([^;]*\);' THEN
    -- put it straight after the permission check
    newdef := regexp_replace(newdef, '(PERFORM public\.require_permission\([^;]*\);)(\r?\n)',
                             '\1\2  ' || line || '\2');
  ELSE
    -- no permission check in this database: keep it at the top
    newdef := regexp_replace(newdef, '(\r?\n)BEGIN(\r?\n)', '\1BEGIN\2  ' || line || '\2');
  END IF;

  IF newdef NOT LIKE '%require_sale_eligibility%' THEN
    RAISE EXCEPTION 'Could not place the eligibility check in post_sales_invoice';
  END IF;
  EXECUTE newdef;
END $$;

-- ── Report: licences linked either way ────────────────────────
CREATE OR REPLACE VIEW vw_sales_licence_check
WITH (security_invoker = true) AS
SELECT
  si.tenant_id,
  si.organisation_id,
  si.id              AS invoice_id,
  si.invoice_number,
  si.invoice_date,
  p.id               AS party_id,
  p.name             AS party_name,
  p.gstin            AS party_gstin,
  p.gst_status,
  p.fert_authorization,
  (SELECT string_agg(l.licence_number, ', ' ORDER BY l.licence_number)
     FROM licences l
    WHERE l.tenant_id = p.tenant_id
      AND ((l.entity_type = 'PARTY' AND l.entity_id = p.id) OR l.party_id = p.id)
      AND l.is_active) AS licence_numbers,
  sil.product_id,
  pr.name            AS product_name,
  sil.batch_number,
  sil.qty,
  EXISTS (SELECT 1 FROM sales_eligibility_overrides o WHERE o.invoice_id = si.id) AS admin_override
FROM sales_invoices si
JOIN sales_invoice_lines sil ON sil.invoice_id = si.id
JOIN products pr             ON pr.id = sil.product_id
JOIN parties p               ON p.id = si.customer_id
WHERE si.status = 'POSTED' AND pr.category = 'FERTILIZER';
