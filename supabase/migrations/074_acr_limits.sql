-- ============================================================
-- 074  ACR limits: how much of a product one farmer may buy in a season
-- ------------------------------------------------------------
-- Client: "ACR is different for each product, measured per season". The actual values, and whether they are
-- per farmer or per acre, are still to come from the client, so both are supported and entered by the user:
--   agri_seasons   dated seasons (Kharif 2027: 15 Jun - 15 Oct ...), type KHARIF / RABI / ZAID / OTHER, no overlap
--   acr_limits     per product and season type: max qty per farmer and/or per acre of cultivated land,
--                  enforcement WARN (report only) or BLOCK (posting refused without an admin exception)
-- The check runs on REAL farmer sales only (farmer_sales entering a posted state, incl. re-issues):
--   used this season + this sale  vs  the limit (the smaller of per-farmer and per-acre x farmers.cultivated_area_acres).
--   A per-acre-only limit cannot be checked for a farmer with no land recorded (NO_LAND).
--   BLOCK + over limit (or NO_LAND) needs approve_acr_override (Super/Branch Admin, written reason + approval
--   reference), used once. The result is kept on the sale (farmer_sales.acr_snapshot).
-- rpt_acr_usage(season, retailer) reports use per farmer per product, optionally for the farmers linked to one
-- non-LOA retailer (farmers.linked_retailer_id, migration 071).
-- Nothing here creates sales: it only checks and reports the farmer sales that were really made.
-- ============================================================

-- ─── 1. seasons ───────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.agri_seasons (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  name            text NOT NULL CHECK (length(btrim(name)) BETWEEN 2 AND 60),
  season_type     text NOT NULL CHECK (season_type IN ('KHARIF', 'RABI', 'ZAID', 'OTHER')),
  start_date      date NOT NULL,
  end_date        date NOT NULL,
  is_active       boolean NOT NULL DEFAULT true,
  created_by      uuid,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT agri_seasons_dates CHECK (end_date >= start_date AND end_date - start_date <= 366)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_agri_season_name ON public.agri_seasons (organisation_id, upper(btrim(name)));
CREATE INDEX IF NOT EXISTS idx_agri_season_dates ON public.agri_seasons (organisation_id, start_date, end_date) WHERE is_active;

-- ─── 2. limits ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.acr_limits (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id    uuid NOT NULL REFERENCES public.organisations(id),
  product_id         uuid NOT NULL REFERENCES public.products(id),
  season_type        text NOT NULL CHECK (season_type IN ('KHARIF', 'RABI', 'ZAID', 'OTHER')),
  max_qty_per_farmer numeric(15,3) CHECK (max_qty_per_farmer > 0),
  max_qty_per_acre   numeric(15,3) CHECK (max_qty_per_acre > 0),
  enforcement        text NOT NULL DEFAULT 'WARN' CHECK (enforcement IN ('WARN', 'BLOCK')),
  is_active          boolean NOT NULL DEFAULT true,
  note               text,
  updated_by         uuid,
  updated_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT acr_limits_some_max CHECK (max_qty_per_farmer IS NOT NULL OR max_qty_per_acre IS NOT NULL),
  CONSTRAINT acr_limits_one_per_product UNIQUE (organisation_id, product_id, season_type)
);

-- ─── 3. exceptions approved by an admin (one per sale, used once) ──
CREATE TABLE IF NOT EXISTS public.acr_overrides (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  farmer_sale_id  uuid NOT NULL REFERENCES public.farmer_sales(id),
  acr_at_approval jsonb NOT NULL,
  reason          text NOT NULL,
  approval_ref    text NOT NULL,
  approved_by     uuid NOT NULL,
  approved_at     timestamptz NOT NULL DEFAULT now(),
  used_at         timestamptz
);
CREATE INDEX IF NOT EXISTS idx_acr_overrides_sale ON public.acr_overrides (farmer_sale_id) WHERE used_at IS NULL;

ALTER TABLE public.farmer_sales ADD COLUMN IF NOT EXISTS acr_snapshot jsonb;

-- read-only to users: only the functions below write
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['agri_seasons', 'acr_limits', 'acr_overrides'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_tenant_read', t);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id())', t || '_tenant_read', t);
  END LOOP;
END $$;

-- ─── 4. maintenance (FMS compliance / admins) ─────────────────
CREATE OR REPLACE FUNCTION public.save_agri_season(p_id uuid, p_name text, p_season_type text, p_start date, p_end date,
                                                   p_active boolean DEFAULT true)
RETURNS agri_seasons LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org uuid := public._my_org();
  s     agri_seasons%ROWTYPE;
BEGIN
  PERFORM public.require_permission('fms', 'approve');
  IF v_org IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  IF length(btrim(COALESCE(p_name, ''))) < 2 THEN RAISE EXCEPTION 'Give the season a name, e.g. Kharif 2027'; END IF;
  IF p_season_type NOT IN ('KHARIF', 'RABI', 'ZAID', 'OTHER') THEN RAISE EXCEPTION 'Season type must be KHARIF, RABI, ZAID or OTHER'; END IF;
  IF p_start IS NULL OR p_end IS NULL OR p_end < p_start THEN RAISE EXCEPTION 'The season must end on or after its start'; END IF;
  IF p_end - p_start > 366 THEN RAISE EXCEPTION 'A season cannot be longer than a year'; END IF;
  IF COALESCE(p_active, true) AND EXISTS (
       SELECT 1 FROM agri_seasons x WHERE x.organisation_id = v_org AND x.is_active AND x.id IS DISTINCT FROM p_id
          AND x.start_date <= p_end AND x.end_date >= p_start) THEN
    RAISE EXCEPTION 'These dates overlap another active season';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO agri_seasons(tenant_id, organisation_id, name, season_type, start_date, end_date, is_active, created_by)
    VALUES (public.get_tenant_id(), v_org, btrim(p_name), p_season_type, p_start, p_end, COALESCE(p_active, true), auth.uid())
    RETURNING * INTO s;
  ELSE
    UPDATE agri_seasons SET name = btrim(p_name), season_type = p_season_type, start_date = p_start, end_date = p_end,
           is_active = COALESCE(p_active, true), updated_at = now()
     WHERE id = p_id AND organisation_id = v_org
    RETURNING * INTO s;
    IF NOT FOUND THEN RAISE EXCEPTION 'Season not found'; END IF;
  END IF;
  RETURN s;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'A season called "%" already exists', btrim(p_name);
END $$;

CREATE OR REPLACE FUNCTION public.save_acr_limit(p_product uuid, p_season_type text, p_max_per_farmer numeric, p_max_per_acre numeric,
                                                 p_enforcement text DEFAULT 'WARN', p_active boolean DEFAULT true, p_note text DEFAULT NULL)
RETURNS acr_limits LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org uuid := public._my_org();
  l     acr_limits%ROWTYPE;
BEGIN
  PERFORM public.require_permission('fms', 'approve');
  IF v_org IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  IF NOT EXISTS (SELECT 1 FROM products WHERE id = p_product AND organisation_id = v_org) THEN RAISE EXCEPTION 'Product not found'; END IF;
  IF p_season_type NOT IN ('KHARIF', 'RABI', 'ZAID', 'OTHER') THEN RAISE EXCEPTION 'Season type must be KHARIF, RABI, ZAID or OTHER'; END IF;
  IF p_enforcement NOT IN ('WARN', 'BLOCK') THEN RAISE EXCEPTION 'Enforcement must be WARN or BLOCK'; END IF;
  IF COALESCE(p_max_per_farmer, 0) <= 0 AND COALESCE(p_max_per_acre, 0) <= 0 THEN
    RAISE EXCEPTION 'Give a maximum per farmer, per acre, or both (more than 0)';
  END IF;
  IF p_max_per_farmer < 0 OR p_max_per_acre < 0 THEN RAISE EXCEPTION 'Limits cannot be negative'; END IF;
  INSERT INTO acr_limits(tenant_id, organisation_id, product_id, season_type, max_qty_per_farmer, max_qty_per_acre,
                         enforcement, is_active, note, updated_by)
  VALUES (public.get_tenant_id(), v_org, p_product, p_season_type, NULLIF(p_max_per_farmer, 0), NULLIF(p_max_per_acre, 0),
          p_enforcement, COALESCE(p_active, true), NULLIF(btrim(p_note), ''), auth.uid())
  ON CONFLICT (organisation_id, product_id, season_type) DO UPDATE
    SET max_qty_per_farmer = EXCLUDED.max_qty_per_farmer, max_qty_per_acre = EXCLUDED.max_qty_per_acre,
        enforcement = EXCLUDED.enforcement, is_active = EXCLUDED.is_active, note = EXCLUDED.note,
        updated_by = auth.uid(), updated_at = now()
  RETURNING * INTO l;
  RETURN l;
END $$;

-- ─── 5. the check ─────────────────────────────────────────────
-- status: NO_SEASON (date in no active season) | NO_LIMIT (no active limit for this product + season type)
--         | WITHIN | OVER | NO_LAND (per-acre limit only and no cultivated area recorded)
CREATE OR REPLACE FUNCTION public.acr_check(p_farmer uuid, p_product uuid, p_date date, p_qty numeric, p_exclude_sale uuid DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  f      record;
  s      agri_seasons%ROWTYPE;
  l      acr_limits%ROWTYPE;
  v_used numeric;
  v_lim  numeric;
  v_acre numeric;
  v_basis text;
  v_status text;
BEGIN
  SELECT id, tenant_id, organisation_id, cultivated_area_acres INTO f FROM farmers WHERE id = p_farmer;
  IF NOT FOUND THEN RAISE EXCEPTION 'Farmer not found'; END IF;
  IF auth.uid() IS NOT NULL AND f.tenant_id IS DISTINCT FROM public.get_tenant_id() THEN RAISE EXCEPTION 'Farmer not found'; END IF;

  SELECT * INTO s FROM agri_seasons
   WHERE organisation_id = f.organisation_id AND is_active AND COALESCE(p_date, CURRENT_DATE) BETWEEN start_date AND end_date
   ORDER BY start_date DESC LIMIT 1;
  IF NOT FOUND THEN RETURN jsonb_build_object('status', 'NO_SEASON'); END IF;

  SELECT * INTO l FROM acr_limits
   WHERE organisation_id = f.organisation_id AND product_id = p_product AND season_type = s.season_type AND is_active;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('status', 'NO_LIMIT', 'season_id', s.id, 'season', s.name, 'season_type', s.season_type);
  END IF;

  SELECT COALESCE(sum(qty_sold), 0) INTO v_used FROM farmer_sales
   WHERE farmer_id = p_farmer AND product_id = p_product AND public._fs_counts(status)
     AND sale_date BETWEEN s.start_date AND s.end_date AND id IS DISTINCT FROM p_exclude_sale;

  v_acre := NULLIF(f.cultivated_area_acres, 0);
  IF l.max_qty_per_farmer IS NOT NULL THEN v_lim := l.max_qty_per_farmer; v_basis := 'PER_FARMER'; END IF;
  IF l.max_qty_per_acre IS NOT NULL AND v_acre IS NOT NULL AND (v_lim IS NULL OR l.max_qty_per_acre * v_acre < v_lim) THEN
    v_lim := round(l.max_qty_per_acre * v_acre, 3); v_basis := 'PER_ACRE';
  END IF;

  v_status := CASE WHEN v_lim IS NULL THEN 'NO_LAND'
                   WHEN v_used + COALESCE(p_qty, 0) > v_lim + 0.0005 THEN 'OVER' ELSE 'WITHIN' END;
  RETURN jsonb_build_object(
    'status', v_status, 'season_id', s.id, 'season', s.name, 'season_type', s.season_type,
    'season_start', s.start_date, 'season_end', s.end_date,
    'used', v_used, 'this_qty', COALESCE(p_qty, 0), 'limit', v_lim, 'basis', v_basis,
    'remaining', CASE WHEN v_lim IS NULL THEN NULL ELSE greatest(v_lim - v_used, 0) END,               -- before this sale
    'remaining_after', CASE WHEN v_lim IS NULL THEN NULL ELSE greatest(v_lim - v_used - COALESCE(p_qty, 0), 0) END,
    'acres', f.cultivated_area_acres, 'max_per_farmer', l.max_qty_per_farmer, 'max_per_acre', l.max_qty_per_acre,
    'enforcement', l.enforcement);
END $$;

-- ─── 6. enforced when a farmer sale is posted ─────────────────
CREATE OR REPLACE FUNCTION public.trg_fs_acr_limit()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r     jsonb;
  v_ovr uuid;
  v_unit text;
  v_prod text;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NOT public._fs_counts(NEW.status) THEN RETURN NEW; END IF;
  ELSIF public._fs_counts(OLD.status) OR NOT public._fs_counts(NEW.status) THEN
    RETURN NEW;
  END IF;

  r := public.acr_check(NEW.farmer_id, NEW.product_id, NEW.sale_date, NEW.qty_sold, NEW.id);
  NEW.acr_snapshot := r || jsonb_build_object('checked_at', now());

  IF r->>'enforcement' = 'BLOCK' AND r->>'status' IN ('OVER', 'NO_LAND') THEN
    SELECT id INTO v_ovr FROM acr_overrides WHERE farmer_sale_id = NEW.id AND used_at IS NULL ORDER BY approved_at LIMIT 1;
    IF v_ovr IS NULL THEN
      SELECT name, unit_of_measure INTO v_prod, v_unit FROM products WHERE id = NEW.product_id;
      IF r->>'status' = 'NO_LAND' THEN
        RAISE EXCEPTION 'ACR limit for % is set per acre, and farmer % has no cultivated area recorded: record the land, or a Super Admin / Branch Admin can approve an exception',
          v_prod, NEW.farmer_name;
      END IF;
      RAISE EXCEPTION 'ACR limit: % has bought % % of % in % (limit %); this sale of % would exceed it. A Super Admin or Branch Admin can approve an exception',
        NEW.farmer_name, (r->>'used')::numeric, v_unit, v_prod, r->>'season', (r->>'limit')::numeric, NEW.qty_sold;
    END IF;
    UPDATE acr_overrides SET used_at = now() WHERE id = v_ovr;
    NEW.acr_snapshot := NEW.acr_snapshot || jsonb_build_object('override_id', v_ovr);
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS fs_acr_limit ON public.farmer_sales;
CREATE TRIGGER fs_acr_limit BEFORE INSERT OR UPDATE OF status ON public.farmer_sales
  FOR EACH ROW EXECUTE FUNCTION public.trg_fs_acr_limit();

CREATE OR REPLACE FUNCTION public.approve_acr_override(p_sale uuid, p_reason text, p_approval_ref text)
RETURNS acr_overrides LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  s farmer_sales%ROWTYPE;
  r jsonb;
  o acr_overrides%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve an ACR exception';
  END IF;
  SELECT * INTO s FROM farmer_sales WHERE id = p_sale AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Farmer sale not found'; END IF;
  IF public._fs_counts(s.status) OR s.status::text = 'CANCELLED' THEN
    RAISE EXCEPTION 'Sale % is already %: no approval is needed', s.sale_number, s.status;
  END IF;
  r := public.acr_check(s.farmer_id, s.product_id, s.sale_date, s.qty_sold, s.id);
  IF NOT (r->>'enforcement' = 'BLOCK' AND r->>'status' IN ('OVER', 'NO_LAND')) THEN
    RAISE EXCEPTION 'Sale % is within its ACR limit (or the limit only warns): no approval is needed', s.sale_number;
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give a written reason of at least 10 characters'; END IF;
  IF COALESCE(btrim(p_approval_ref), '') = '' THEN RAISE EXCEPTION 'Give the reference of the written approval'; END IF;
  INSERT INTO acr_overrides(tenant_id, organisation_id, farmer_sale_id, acr_at_approval, reason, approval_ref, approved_by)
  VALUES (s.tenant_id, s.organisation_id, s.id, r, btrim(p_reason), btrim(p_approval_ref), auth.uid())
  RETURNING * INTO o;
  RETURN o;
END $$;

-- ─── 7. usage report ──────────────────────────────────────────
-- one row per farmer x limited product with purchases in the season; p_retailer = only farmers linked to that retailer
CREATE OR REPLACE FUNCTION public.rpt_acr_usage(p_season uuid, p_retailer uuid DEFAULT NULL)
RETURNS TABLE(farmer_id uuid, farmer_code text, farmer_name text, village text, acres numeric,
              linked_retailer_id uuid, linked_retailer text, product_id uuid, product_name text, unit_of_measure text,
              sales bigint, qty numeric, limit_qty numeric, basis text, remaining numeric, used_pct numeric, status text,
              enforcement text, overrides bigint)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH s AS (SELECT * FROM agri_seasons WHERE id = p_season),
  sold AS (
    SELECT fs.farmer_id, fs.product_id, count(*) AS sales, sum(fs.qty_sold) AS qty,
           count(*) FILTER (WHERE fs.acr_snapshot ? 'override_id') AS overrides
      FROM farmer_sales fs, s
     WHERE fs.organisation_id = s.organisation_id AND public._fs_counts(fs.status)
       AND fs.sale_date BETWEEN s.start_date AND s.end_date
     GROUP BY fs.farmer_id, fs.product_id),
  calc AS (
    SELECT so.*, f.farmer_code, btrim(f.first_name || ' ' || COALESCE(f.last_name, '')) AS farmer_name, f.village, f.cultivated_area_acres AS acres, f.linked_retailer_id,
           p.name AS product_name, p.unit_of_measure, l.enforcement,
           CASE WHEN l.max_qty_per_acre IS NOT NULL AND NULLIF(f.cultivated_area_acres, 0) IS NOT NULL
                     AND (l.max_qty_per_farmer IS NULL OR l.max_qty_per_acre * f.cultivated_area_acres < l.max_qty_per_farmer)
                THEN round(l.max_qty_per_acre * f.cultivated_area_acres, 3) ELSE l.max_qty_per_farmer END AS limit_qty,
           CASE WHEN l.max_qty_per_acre IS NOT NULL AND NULLIF(f.cultivated_area_acres, 0) IS NOT NULL
                     AND (l.max_qty_per_farmer IS NULL OR l.max_qty_per_acre * f.cultivated_area_acres < l.max_qty_per_farmer)
                THEN 'PER_ACRE' WHEN l.max_qty_per_farmer IS NOT NULL THEN 'PER_FARMER' END AS basis
      FROM sold so
      JOIN s ON true
      JOIN farmers f ON f.id = so.farmer_id
      JOIN products p ON p.id = so.product_id
      JOIN acr_limits l ON l.organisation_id = s.organisation_id AND l.product_id = so.product_id
                       AND l.season_type = s.season_type AND l.is_active
     WHERE p_retailer IS NULL OR f.linked_retailer_id = p_retailer)
  SELECT c.farmer_id, c.farmer_code, c.farmer_name, c.village, c.acres,
         c.linked_retailer_id, COALESCE(pa.display_name, pa.name), c.product_id, c.product_name, c.unit_of_measure,
         c.sales, c.qty, c.limit_qty, c.basis,
         CASE WHEN c.limit_qty IS NULL THEN NULL ELSE greatest(c.limit_qty - c.qty, 0) END,
         CASE WHEN c.limit_qty IS NULL THEN NULL ELSE round(100 * c.qty / c.limit_qty, 1) END,
         CASE WHEN c.limit_qty IS NULL THEN 'NO_LAND'
              WHEN c.qty > c.limit_qty + 0.0005 THEN 'OVER'
              WHEN c.qty >= 0.8 * c.limit_qty THEN 'NEAR'
              ELSE 'WITHIN' END,
         c.enforcement, c.overrides
    FROM calc c
    LEFT JOIN parties pa ON pa.id = c.linked_retailer_id
   ORDER BY (c.limit_qty IS NOT NULL AND c.qty > c.limit_qty) DESC, c.farmer_name, c.product_name
$$;

-- ─── 8. grants ────────────────────────────────────────────────
REVOKE ALL ON FUNCTION
  public.save_agri_season(uuid, text, text, date, date, boolean),
  public.save_acr_limit(uuid, text, numeric, numeric, text, boolean, text),
  public.acr_check(uuid, uuid, date, numeric, uuid),
  public.approve_acr_override(uuid, text, text),
  public.rpt_acr_usage(uuid, uuid)
FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.trg_fs_acr_limit() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION
  public.save_agri_season(uuid, text, text, date, date, boolean),
  public.save_acr_limit(uuid, text, numeric, numeric, text, boolean, text),
  public.acr_check(uuid, uuid, date, numeric, uuid),
  public.approve_acr_override(uuid, text, text),
  public.rpt_acr_usage(uuid, uuid)
TO authenticated;

SELECT public.attach_readonly_guard();
