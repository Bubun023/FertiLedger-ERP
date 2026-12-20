-- ============================================================
-- 057: Phase A — fertilizer authorization and sale eligibility
--
-- GST status (parties.gst_status) and fertilizer authorization are separate.
-- A party's fertilizer authorization says what it may buy/resell; its licences say
-- whether that is valid today, for which products and where.
--
-- sale_eligibility() gives ALLOW / HOLD / BLOCK per party and product.
-- require_sale_eligibility() is called at the top of post_sales_invoice():
--   BLOCK -> the invoice cannot post
--   HOLD  -> the invoice cannot post unless a senior compliance override is recorded
--
-- Product categories that need a licence are decided in is_licence_controlled().
-- Today: FERTILIZER only (decision 4 in docs/srs/agri-wholesale-addendum.md is open).
-- ============================================================

-- ── 1. Party fertilizer authorization ─────────────────────────
DO $$ BEGIN
  CREATE TYPE fert_authorization_enum AS ENUM (
    'WHOLESALER', 'RETAILER', 'WHOLESALE_RETAIL',
    'FARMER', 'COOPERATIVE', 'FPO', 'INSTITUTIONAL'
  );
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

-- NULL = not yet classified (treated as HOLD for licence-controlled goods).
-- The older is_wholesaler_licensed / is_retailer_licensed flags (013) are superseded by this column.
ALTER TABLE parties ADD COLUMN IF NOT EXISTS fert_authorization fert_authorization_enum;

-- ── 2. Licence coverage ───────────────────────────────────────
-- approved_categories (016) already holds the product categories a licence covers.
ALTER TABLE licences ADD COLUMN IF NOT EXISTS approved_districts TEXT[];

-- ── 3. Which products need a licence ──────────────────────────
CREATE OR REPLACE FUNCTION public.is_licence_controlled(p_product_id UUID)
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.products p
     WHERE p.id = p_product_id AND p.category = 'FERTILIZER'
  );
$$;

-- ── 4. Eligibility for one party and one product ──────────────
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
    SELECT * FROM licences
     WHERE entity_type = 'PARTY' AND entity_id = p_party_id
       AND is_active
       AND licence_type::TEXT = ANY (need_types)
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
          AND NOT (prod.category::TEXT = ANY (lic.approved_categories)) THEN
      v := 'BLOCK'; r := 'Product category is outside licence ' || lic.licence_number;
    ELSIF lic.approved_districts IS NOT NULL AND cardinality(lic.approved_districts) > 0
          AND NOT (COALESCE(pty.district, '') = ANY (lic.approved_districts)) THEN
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

-- ── 5. Senior compliance override (HOLD only) ─────────────────
CREATE TABLE IF NOT EXISTS sales_eligibility_overrides (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  organisation_id UUID NOT NULL REFERENCES organisations(id) ON DELETE CASCADE,
  invoice_id      UUID NOT NULL REFERENCES sales_invoices(id) ON DELETE CASCADE,
  reason          TEXT NOT NULL CHECK (length(btrim(reason)) >= 10),
  approved_by     UUID REFERENCES auth.users(id),
  approved_at     TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE (invoice_id)
);
ALTER TABLE sales_eligibility_overrides ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS sales_eligibility_overrides_read ON sales_eligibility_overrides;
CREATE POLICY sales_eligibility_overrides_read ON sales_eligibility_overrides
  FOR SELECT USING (tenant_id = public.get_tenant_id());
-- no INSERT/UPDATE/DELETE policy: rows are written only by approve_sale_eligibility_override()

CREATE OR REPLACE FUNCTION public.approve_sale_eligibility_override(p_invoice_id UUID, p_reason TEXT)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  inv sales_invoices%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve a compliance override';
  END IF;
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status <> 'DRAFT' THEN RAISE EXCEPTION 'Overrides can only be recorded on a draft invoice'; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN
    RAISE EXCEPTION 'Give a written reason of at least 10 characters';
  END IF;

  INSERT INTO sales_eligibility_overrides (tenant_id, organisation_id, invoice_id, reason, approved_by)
  VALUES (inv.tenant_id, inv.organisation_id, inv.id, btrim(p_reason), auth.uid())
  ON CONFLICT (invoice_id) DO UPDATE SET reason = EXCLUDED.reason, approved_by = EXCLUDED.approved_by,
                                         approved_at = now();
END;
$$;

-- ── 6. Called by post_sales_invoice ───────────────────────────
CREATE OR REPLACE FUNCTION public.require_sale_eligibility(p_invoice_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  inv        sales_invoices%ROWTYPE;
  pid        UUID;
  res        RECORD;
  overridden BOOLEAN;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id;
  IF NOT FOUND THEN RETURN; END IF;
  overridden := EXISTS (SELECT 1 FROM sales_eligibility_overrides o WHERE o.invoice_id = p_invoice_id);

  FOR pid IN SELECT DISTINCT product_id FROM sales_invoice_lines WHERE invoice_id = p_invoice_id LOOP
    SELECT * INTO res FROM public.sale_eligibility(inv.customer_id, pid, inv.invoice_date);
    IF res.verdict = 'BLOCK' THEN
      RAISE EXCEPTION 'Sale blocked: %', res.reason;
    ELSIF res.verdict = 'HOLD' AND NOT overridden THEN
      RAISE EXCEPTION 'Sale on hold for compliance approval: %. A Super Admin or Branch Admin can record an override.', res.reason;
    END IF;
  END LOOP;
END;
$$;

-- ── 7. Wire the check into post_sales_invoice (same method as 049) ─
DO $$
DECLARE
  def    TEXT;
  newdef TEXT;
BEGIN
  def := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);
  IF def LIKE '%require_sale_eligibility%' THEN RETURN; END IF;     -- already wired (re-run)
  newdef := regexp_replace(def, '(\r?\n)BEGIN(\r?\n)',
                           '\1BEGIN\2  PERFORM public.require_sale_eligibility(p_invoice_id);\2');
  IF newdef = def THEN RAISE EXCEPTION 'Could not insert the eligibility check into post_sales_invoice'; END IF;
  EXECUTE newdef;
END $$;

-- ── 8. Licence-check report ───────────────────────────────────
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
    WHERE l.entity_type = 'PARTY' AND l.entity_id = p.id AND l.is_active) AS licence_numbers,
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

-- ── 9. Read-only guard for the new table (as in 049) ──────────
SELECT public.attach_readonly_guard();
