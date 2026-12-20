-- ============================================================
-- 063: Phase F - agriculture dashboard, anomaly reports and the subsidy claim-period lock
--      (docs/srs/agri-wholesale-addendum.md sections 8-9)
--
-- Reports (security invoker: RLS decides what the caller sees; nothing here changes data):
--   rpt_qty_per_acre        farmer purchases per product vs cultivated land (limit per acre, product override)
--   rpt_above_mrp           farmer sales and invoice lines priced above MRP (tax-inclusive)
--   rpt_high_quantity       farmers buying more than the high-quantity threshold of a product in the period
--   rpt_frequent_buyers     farmers with N or more purchases inside any D-day window
--   rpt_duplicate_farmers   likely duplicate farmer registrations (same name + father + village, same name +
--                           Aadhaar last 4, shared mobile, same KCC / registration / land record)
--   rpt_farmer_sales_breakdown  farmer sales by district / block / village / product / crop / season
--   rpt_sales_by_buyer_category invoice sales by buyer authorization, GST registered or not, admin override
--   rpt_agri_dashboard      one JSON summary for the dashboard
-- Thresholds are organisation settings (set_anomaly_settings, admin only); per-product limits can be put in
-- products.fertilizer_ext (max_qty_per_acre, high_qty_threshold).
--
-- Subsidy claim-period lock: once a claim period is closed (close_subsidy_period), a subsidised farmer sale dated
-- in it cannot be posted or cancelled unless an admin records a late-adjustment approval for that sale
-- (approve_subsidy_late_adjustment, with a written reason and approval reference). Each approval is used once.
-- ============================================================

-- ── 1. Settings ───────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.anomaly_settings()
RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_build_object(
    'qty_per_acre',    public._kyc_setting(public._my_org(), 'anomaly_qty_per_acre', '5')::numeric,
    'high_qty',        public._kyc_setting(public._my_org(), 'anomaly_high_qty', '100')::numeric,
    'frequent_count',  public._kyc_setting(public._my_org(), 'anomaly_frequent_count', '4')::int,
    'frequent_days',   public._kyc_setting(public._my_org(), 'anomaly_frequent_days', '30')::int)
$$;

CREATE OR REPLACE FUNCTION public.set_anomaly_settings(p_qty_per_acre numeric, p_high_qty numeric, p_frequent_count integer, p_frequent_days integer)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_org uuid := public._my_org();
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can change the anomaly thresholds';
  END IF;
  IF p_qty_per_acre IS NULL OR p_qty_per_acre <= 0 OR p_high_qty IS NULL OR p_high_qty <= 0 THEN
    RAISE EXCEPTION 'Thresholds must be above zero';
  END IF;
  IF p_frequent_count IS NULL OR p_frequent_count < 2 OR p_frequent_days IS NULL OR p_frequent_days < 1 OR p_frequent_days > 366 THEN
    RAISE EXCEPTION 'Frequent buyer: at least 2 purchases within 1 to 366 days';
  END IF;
  INSERT INTO organisation_settings(tenant_id, organisation_id, setting_key, setting_value, updated_by) VALUES
    (public.get_tenant_id(), v_org, 'anomaly_qty_per_acre',   p_qty_per_acre::text,   auth.uid()),
    (public.get_tenant_id(), v_org, 'anomaly_high_qty',       p_high_qty::text,       auth.uid()),
    (public.get_tenant_id(), v_org, 'anomaly_frequent_count', p_frequent_count::text, auth.uid()),
    (public.get_tenant_id(), v_org, 'anomaly_frequent_days',  p_frequent_days::text,  auth.uid())
  ON CONFLICT (organisation_id, setting_key) DO UPDATE SET setting_value = EXCLUDED.setting_value, updated_by = auth.uid();
END $$;

-- farmer sales that count as made (posted, claimed or subsidy received)
CREATE OR REPLACE FUNCTION public._fs_counts(s farmer_sale_status)
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$ SELECT s::text IN ('POSTED', 'SUBSIDY_CLAIMED', 'SUBSIDY_RECEIVED') $$;

-- ── 2. Quantity per acre ──────────────────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_qty_per_acre(p_from date, p_to date)
RETURNS TABLE(organisation_id uuid, farmer_id uuid, farmer_code text, farmer_name text, village text, district text,
              acres numeric, product_id uuid, product_name text, unit_of_measure text, sales bigint, qty numeric,
              qty_per_acre numeric, limit_per_acre numeric, flag text)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH cfg AS (SELECT (public.anomaly_settings()->>'qty_per_acre')::numeric AS lim),
  agg AS (
    SELECT s.organisation_id, s.farmer_id, s.product_id, count(*) AS sales, sum(s.qty_sold) AS qty
      FROM farmer_sales s
     WHERE public._fs_counts(s.status) AND s.sale_date BETWEEN p_from AND p_to
     GROUP BY s.organisation_id, s.farmer_id, s.product_id)
  SELECT a.organisation_id, f.id, f.farmer_code, btrim(f.first_name || ' ' || COALESCE(f.last_name, '')), f.village, f.district,
         COALESCE(f.cultivated_area_acres, f.land_area_acres), p.id, p.name, p.unit_of_measure, a.sales, a.qty,
         round(a.qty / NULLIF(COALESCE(f.cultivated_area_acres, f.land_area_acres), 0), 2),
         COALESCE(NULLIF(p.fertilizer_ext->>'max_qty_per_acre', '')::numeric, cfg.lim),
         CASE WHEN COALESCE(f.cultivated_area_acres, f.land_area_acres, 0) = 0 THEN 'NO_LAND_RECORDED'
              WHEN a.qty / COALESCE(f.cultivated_area_acres, f.land_area_acres)
                   > COALESCE(NULLIF(p.fertilizer_ext->>'max_qty_per_acre', '')::numeric, cfg.lim) THEN 'ABOVE_LIMIT'
              ELSE 'OK' END
    FROM agg a CROSS JOIN cfg
    JOIN farmers f  ON f.id = a.farmer_id
    JOIN products p ON p.id = a.product_id
$$;

-- ── 3. Above MRP ──────────────────────────────────────────────
-- MRP is tax-inclusive: farmer sales compare what the farmer pays per unit (price less subsidy, plus GST);
-- invoice lines compare the net unit price after discount, plus GST.
CREATE OR REPLACE FUNCTION public.rpt_above_mrp(p_from date, p_to date)
RETURNS TABLE(organisation_id uuid, source text, document_id uuid, document_no text, document_date date, buyer text,
              product_name text, batch_number text, qty numeric, price_incl_tax numeric, mrp numeric, excess_per_unit numeric,
              excess_total numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT s.organisation_id, 'FARMER_SALE', s.id, s.sale_number, s.sale_date, s.farmer_name, p.name, s.batch_number, s.qty_sold,
         round(s.farmer_price_per_unit * (1 + s.gst_rate / 100), 2), m.mrp,
         round(s.farmer_price_per_unit * (1 + s.gst_rate / 100) - m.mrp, 2),
         round((s.farmer_price_per_unit * (1 + s.gst_rate / 100) - m.mrp) * s.qty_sold, 2)
    FROM farmer_sales s
    JOIN products p ON p.id = s.product_id
    CROSS JOIN LATERAL (SELECT COALESCE(NULLIF(s.mrp_per_unit, 0), NULLIF(p.mrp, 0)) AS mrp) m
   WHERE public._fs_counts(s.status) AND s.sale_date BETWEEN p_from AND p_to
     AND m.mrp IS NOT NULL AND s.farmer_price_per_unit * (1 + s.gst_rate / 100) > m.mrp + 0.005
  UNION ALL
  SELECT si.organisation_id, 'TAX_INVOICE', si.id, si.invoice_number, si.invoice_date, COALESCE(pa.name, si.customer_name), p.name,
         COALESCE(b.batch_number, l.batch_number), l.qty,
         round(l.unit_price * (1 - l.discount_percent / 100) * (1 + l.gst_rate / 100), 2), m.mrp,
         round(l.unit_price * (1 - l.discount_percent / 100) * (1 + l.gst_rate / 100) - m.mrp, 2),
         round((l.unit_price * (1 - l.discount_percent / 100) * (1 + l.gst_rate / 100) - m.mrp) * l.qty, 2)
    FROM sales_invoice_lines l
    JOIN sales_invoices si ON si.id = l.invoice_id
    JOIN products p ON p.id = l.product_id
    LEFT JOIN parties pa ON pa.id = si.customer_id
    LEFT JOIN batch_register b ON b.id = l.batch_id
    CROSS JOIN LATERAL (SELECT COALESCE(NULLIF(l.mrp, 0), NULLIF(p.mrp, 0)) AS mrp) m
   WHERE si.status = 'POSTED' AND si.invoice_date BETWEEN p_from AND p_to
     AND m.mrp IS NOT NULL AND l.unit_price * (1 - l.discount_percent / 100) * (1 + l.gst_rate / 100) > m.mrp + 0.005
$$;

-- ── 4. High quantity ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_high_quantity(p_from date, p_to date)
RETURNS TABLE(organisation_id uuid, farmer_id uuid, farmer_code text, farmer_name text, village text, acres numeric,
              product_name text, unit_of_measure text, sales bigint, qty numeric, largest_sale numeric, threshold numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH cfg AS (SELECT (public.anomaly_settings()->>'high_qty')::numeric AS thr)
  SELECT s.organisation_id, f.id, f.farmer_code, btrim(f.first_name || ' ' || COALESCE(f.last_name, '')), f.village,
         COALESCE(f.cultivated_area_acres, f.land_area_acres), p.name, p.unit_of_measure, count(*), sum(s.qty_sold), max(s.qty_sold),
         COALESCE(NULLIF(p.fertilizer_ext->>'high_qty_threshold', '')::numeric, max(cfg.thr))
    FROM farmer_sales s CROSS JOIN cfg
    JOIN farmers f  ON f.id = s.farmer_id
    JOIN products p ON p.id = s.product_id
   WHERE public._fs_counts(s.status) AND s.sale_date BETWEEN p_from AND p_to
   GROUP BY s.organisation_id, f.id, p.id
  HAVING sum(s.qty_sold) > COALESCE(NULLIF(p.fertilizer_ext->>'high_qty_threshold', '')::numeric, max(cfg.thr))
$$;

-- ── 5. Frequent buyers ────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_frequent_buyers(p_from date, p_to date)
RETURNS TABLE(organisation_id uuid, farmer_id uuid, farmer_code text, farmer_name text, village text, phone text,
              total_sales bigint, max_in_window bigint, window_days integer, first_sale date, last_sale date, total_qty numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH cfg AS (SELECT (public.anomaly_settings()->>'frequent_count')::int AS n, (public.anomaly_settings()->>'frequent_days')::int AS d),
  s AS (
    SELECT fs.organisation_id, fs.farmer_id, fs.sale_date, fs.qty_sold FROM farmer_sales fs
     WHERE public._fs_counts(fs.status) AND fs.sale_date BETWEEN p_from AND p_to),
  w AS (
    SELECT s.*, (SELECT count(*) FROM s s2, cfg WHERE s2.farmer_id = s.farmer_id
                   AND s2.sale_date BETWEEN s.sale_date - (cfg.d - 1) AND s.sale_date) AS in_window
      FROM s)
  SELECT w.organisation_id, f.id, f.farmer_code, btrim(f.first_name || ' ' || COALESCE(f.last_name, '')), f.village, f.phone,
         count(*), max(w.in_window), max(cfg.d), min(w.sale_date), max(w.sale_date), sum(w.qty_sold)
    FROM w CROSS JOIN cfg JOIN farmers f ON f.id = w.farmer_id
   GROUP BY w.organisation_id, f.id
  HAVING max(w.in_window) >= max(cfg.n)
$$;

-- ── 6. Possible duplicate farmers ─────────────────────────────
CREATE OR REPLACE FUNCTION public._norm(t text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT NULLIF(regexp_replace(lower(btrim(COALESCE(t, ''))), '[^a-z0-9]+', '', 'g'), '') $$;

CREATE OR REPLACE FUNCTION public.rpt_duplicate_farmers()
RETURNS TABLE(organisation_id uuid, match_type text, match_key text, farmers integer, farmer_ids uuid[], farmer_codes text[], farmer_names text[])
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH f AS (
    SELECT id, organisation_id, farmer_code, btrim(first_name || ' ' || COALESCE(last_name, '')) AS nm,
           public._norm(first_name || COALESCE(last_name, '')) AS n_name, public._norm(father_spouse_name) AS n_father,
           public._norm(village) AS n_village, aadhaar_last4, phone, alt_phone,
           public._norm(kisan_credit_card_ref) AS n_kcc, public._norm(farmer_registration_no) AS n_reg, public._norm(land_record_ref) AS n_land
      FROM farmers WHERE is_active),
  keys AS (
    SELECT id, organisation_id, farmer_code, nm, 'SAME_NAME_FATHER_VILLAGE' AS t, n_name || '|' || n_father || '|' || n_village AS k,
           initcap(nm) || ' / ' || COALESCE(n_father, '') || ' / ' || COALESCE(n_village, '') AS shown
      FROM f WHERE n_name IS NOT NULL AND n_father IS NOT NULL AND n_village IS NOT NULL
    UNION ALL
    SELECT id, organisation_id, farmer_code, nm, 'SAME_NAME_AADHAAR_LAST4', n_name || '|' || aadhaar_last4, initcap(nm) || ' / XXXX-XXXX-' || aadhaar_last4
      FROM f WHERE n_name IS NOT NULL AND aadhaar_last4 IS NOT NULL
    UNION ALL
    SELECT id, organisation_id, farmer_code, nm, 'SHARED_MOBILE', m, m
      FROM f CROSS JOIN LATERAL (VALUES (phone), (alt_phone)) v(m) WHERE m IS NOT NULL AND btrim(m) <> ''
    UNION ALL
    SELECT id, organisation_id, farmer_code, nm, 'SAME_KCC', n_kcc, n_kcc FROM f WHERE n_kcc IS NOT NULL
    UNION ALL
    SELECT id, organisation_id, farmer_code, nm, 'SAME_REGISTRATION_NO', n_reg, n_reg FROM f WHERE n_reg IS NOT NULL
    UNION ALL
    SELECT id, organisation_id, farmer_code, nm, 'SAME_LAND_RECORD', n_land, n_land FROM f WHERE n_land IS NOT NULL)
  -- one row per farmer per key (a farmer whose phone equals their alt phone counts once); arrays share one order
  SELECT organisation_id, t, min(shown), count(*)::int,
         array_agg(id ORDER BY farmer_code, id), array_agg(COALESCE(farmer_code, '') ORDER BY farmer_code, id),
         array_agg(nm ORDER BY farmer_code, id)
    FROM (SELECT DISTINCT ON (organisation_id, t, k, id) * FROM keys ORDER BY organisation_id, t, k, id) x
   GROUP BY organisation_id, t, k HAVING count(*) > 1
$$;

-- ── 7. Sales breakdowns ───────────────────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_farmer_sales_breakdown(p_from date, p_to date, p_dimension text)
RETURNS TABLE(organisation_id uuid, dimension_value text, sales bigint, farmers bigint, qty numeric, amount numeric, subsidy numeric)
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = public AS $$
BEGIN
  IF p_dimension NOT IN ('DISTRICT', 'BLOCK', 'VILLAGE', 'PRODUCT', 'CROP', 'SEASON') THEN
    RAISE EXCEPTION 'Unknown breakdown %', p_dimension;
  END IF;
  RETURN QUERY
  SELECT s.organisation_id,
         COALESCE(NULLIF(btrim(CASE p_dimension
           WHEN 'DISTRICT' THEN COALESCE(s.farmer_district, f.district)
           WHEN 'BLOCK'    THEN f.block_name
           WHEN 'VILLAGE'  THEN COALESCE(s.farmer_village, f.village)
           WHEN 'PRODUCT'  THEN p.name
           WHEN 'CROP'     THEN f.primary_crop
           ELSE s.season END), ''), '(not recorded)'),
         count(*), count(DISTINCT s.farmer_id), sum(s.qty_sold), sum(s.net_amount), sum(s.total_subsidy_amount)
    FROM farmer_sales s
    JOIN farmers f  ON f.id = s.farmer_id
    JOIN products p ON p.id = s.product_id
   WHERE public._fs_counts(s.status) AND s.sale_date BETWEEN p_from AND p_to
   GROUP BY 1, 2;
END $$;

CREATE OR REPLACE FUNCTION public.rpt_sales_by_buyer_category(p_from date, p_to date)
RETURNS TABLE(organisation_id uuid, buyer_category text, gst_registered boolean, under_override boolean,
              invoices bigint, buyers bigint, taxable numeric, total numeric)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT si.organisation_id, COALESCE(pa.fert_authorization::text, 'UNCLASSIFIED'),
         NULLIF(btrim(COALESCE(si.customer_gstin, pa.gstin, '')), '') IS NOT NULL,
         EXISTS (SELECT 1 FROM sales_eligibility_overrides o WHERE o.invoice_id = si.id),
         count(*), count(DISTINCT si.customer_id), sum(si.taxable_amount), sum(si.net_receivable)
    FROM sales_invoices si LEFT JOIN parties pa ON pa.id = si.customer_id
   WHERE si.status = 'POSTED' AND si.invoice_date BETWEEN p_from AND p_to
   GROUP BY 1, 2, 3, 4
$$;

-- ── 8. Subsidy claim-period lock ──────────────────────────────
CREATE TABLE IF NOT EXISTS subsidy_period_closures (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES tenants(id),
  organisation_id uuid NOT NULL REFERENCES organisations(id),
  subsidy_type    text CHECK (subsidy_type IS NULL OR subsidy_type IN ('NEEM_COATED_UREA', 'NBS_FERTILIZER', 'STATE_SUBSIDY')),
  period_from     date NOT NULL,
  period_to       date NOT NULL CHECK (period_to >= period_from),
  status          text NOT NULL DEFAULT 'CLOSED' CHECK (status IN ('CLOSED', 'REOPENED')),
  note            text,
  closed_by       uuid REFERENCES auth.users(id),
  closed_at       timestamptz NOT NULL DEFAULT now(),
  reopened_by     uuid REFERENCES auth.users(id),
  reopened_at     timestamptz,
  reopen_reason   text
);
CREATE INDEX IF NOT EXISTS idx_spc_org ON subsidy_period_closures(organisation_id, period_from, period_to);

CREATE TABLE IF NOT EXISTS subsidy_late_adjustments (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES tenants(id),
  organisation_id uuid NOT NULL REFERENCES organisations(id),
  farmer_sale_id  uuid NOT NULL REFERENCES farmer_sales(id),
  closure_id      uuid NOT NULL REFERENCES subsidy_period_closures(id),
  action          text NOT NULL CHECK (action IN ('POST', 'CANCEL')),
  reason          text NOT NULL CHECK (length(btrim(reason)) >= 10),
  approval_ref    text NOT NULL,
  approved_by     uuid REFERENCES auth.users(id),
  approved_at     timestamptz NOT NULL DEFAULT now(),
  used_at         timestamptz
);
CREATE INDEX IF NOT EXISTS idx_sla_sale ON subsidy_late_adjustments(farmer_sale_id, action);

ALTER TABLE subsidy_period_closures ENABLE ROW LEVEL SECURITY;
ALTER TABLE subsidy_late_adjustments ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS spc_select ON subsidy_period_closures;
DROP POLICY IF EXISTS sla_select ON subsidy_late_adjustments;
CREATE POLICY spc_select ON subsidy_period_closures  FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY sla_select ON subsidy_late_adjustments FOR SELECT USING (tenant_id = public.get_tenant_id());
REVOKE ALL ON subsidy_period_closures, subsidy_late_adjustments FROM anon, authenticated;
GRANT SELECT ON subsidy_period_closures, subsidy_late_adjustments TO authenticated;

CREATE OR REPLACE FUNCTION public._closed_subsidy_period(p_org uuid, p_type text, p_date date)
RETURNS subsidy_period_closures LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT * FROM subsidy_period_closures
   WHERE organisation_id = p_org AND status = 'CLOSED' AND p_date BETWEEN period_from AND period_to
     AND (subsidy_type IS NULL OR subsidy_type = p_type)
   ORDER BY closed_at LIMIT 1
$$;
REVOKE ALL ON FUNCTION public._closed_subsidy_period(uuid, text, date) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.close_subsidy_period(p_subsidy_type text, p_from date, p_to date, p_note text)
RETURNS subsidy_period_closures LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org uuid := public._my_org();
  c     subsidy_period_closures%ROWTYPE;
BEGIN
  PERFORM public.require_permission('fms', 'approve');
  IF v_org IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Give a valid claim period'; END IF;
  IF p_to > CURRENT_DATE THEN RAISE EXCEPTION 'A claim period can only be closed once it has ended'; END IF;
  IF p_subsidy_type IS NOT NULL AND p_subsidy_type NOT IN ('NEEM_COATED_UREA', 'NBS_FERTILIZER', 'STATE_SUBSIDY') THEN
    RAISE EXCEPTION 'Unknown subsidy type';
  END IF;
  IF EXISTS (SELECT 1 FROM subsidy_period_closures x
              WHERE x.organisation_id = v_org AND x.status = 'CLOSED' AND x.period_from <= p_to AND x.period_to >= p_from
                AND (x.subsidy_type IS NULL OR p_subsidy_type IS NULL OR x.subsidy_type = p_subsidy_type)) THEN
    RAISE EXCEPTION 'This period overlaps a claim period that is already closed';
  END IF;
  INSERT INTO subsidy_period_closures(tenant_id, organisation_id, subsidy_type, period_from, period_to, note, closed_by)
  VALUES (public.get_tenant_id(), v_org, p_subsidy_type, p_from, p_to, NULLIF(btrim(p_note), ''), auth.uid())
  RETURNING * INTO c;
  RETURN c;
END $$;

CREATE OR REPLACE FUNCTION public.reopen_subsidy_period(p_closure uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can reopen a closed claim period';
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Explain why the period is reopened (at least 10 characters)'; END IF;
  UPDATE subsidy_period_closures SET status = 'REOPENED', reopened_by = auth.uid(), reopened_at = now(), reopen_reason = btrim(p_reason)
   WHERE id = p_closure AND tenant_id = public.get_tenant_id() AND status = 'CLOSED';
  IF NOT FOUND THEN RAISE EXCEPTION 'Closed claim period not found'; END IF;
END $$;

CREATE OR REPLACE FUNCTION public.approve_subsidy_late_adjustment(p_sale uuid, p_action text, p_reason text, p_approval_ref text)
RETURNS subsidy_late_adjustments LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  s  farmer_sales%ROWTYPE;
  c  subsidy_period_closures%ROWTYPE;
  a  subsidy_late_adjustments%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve a late subsidy adjustment';
  END IF;
  SELECT * INTO s FROM farmer_sales WHERE id = p_sale AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Farmer sale not found'; END IF;
  IF p_action NOT IN ('POST', 'CANCEL') THEN RAISE EXCEPTION 'Choose POST or CANCEL'; END IF;
  c := public._closed_subsidy_period(s.organisation_id, s.subsidy_type::text, s.sale_date);
  IF c.id IS NULL OR s.total_subsidy_amount <= 0 THEN
    RAISE EXCEPTION 'Sale % is not in a closed subsidy claim period: no approval is needed', s.sale_number;
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give a written reason of at least 10 characters'; END IF;
  IF COALESCE(btrim(p_approval_ref), '') = '' THEN RAISE EXCEPTION 'Give the reference of the written approval'; END IF;
  INSERT INTO subsidy_late_adjustments(tenant_id, organisation_id, farmer_sale_id, closure_id, action, reason, approval_ref, approved_by)
  VALUES (s.tenant_id, s.organisation_id, s.id, c.id, p_action, btrim(p_reason), btrim(p_approval_ref), auth.uid())
  RETURNING * INTO a;
  RETURN a;
END $$;

CREATE OR REPLACE FUNCTION public.trg_fs_subsidy_period_lock()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_action text;
  c        subsidy_period_closures%ROWTYPE;
  v_adj    uuid;
BEGIN
  IF NEW.total_subsidy_amount <= 0 THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    IF public._fs_counts(NEW.status) THEN v_action := 'POST'; END IF;
  ELSIF NOT public._fs_counts(OLD.status) AND public._fs_counts(NEW.status) THEN
    v_action := 'POST';
  ELSIF public._fs_counts(OLD.status) AND NEW.status::text = 'CANCELLED' THEN
    v_action := 'CANCEL';
  END IF;
  IF v_action IS NULL THEN RETURN NEW; END IF;

  c := public._closed_subsidy_period(NEW.organisation_id, NEW.subsidy_type::text, NEW.sale_date);
  IF c.id IS NULL THEN RETURN NEW; END IF;

  SELECT id INTO v_adj FROM subsidy_late_adjustments
   WHERE farmer_sale_id = NEW.id AND action = v_action AND used_at IS NULL ORDER BY approved_at LIMIT 1;
  IF v_adj IS NULL THEN
    RAISE EXCEPTION 'The subsidy claim period % to % is closed: % sale % needs a late-adjustment approval from a Super Admin or Branch Admin',
      c.period_from, c.period_to, CASE v_action WHEN 'POST' THEN 'posting' ELSE 'cancelling' END, NEW.sale_number;
  END IF;
  UPDATE subsidy_late_adjustments SET used_at = now() WHERE id = v_adj;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS fs_subsidy_period_lock ON farmer_sales;
CREATE TRIGGER fs_subsidy_period_lock BEFORE INSERT OR UPDATE OF status ON farmer_sales
  FOR EACH ROW EXECUTE FUNCTION public.trg_fs_subsidy_period_lock();

-- ── 9. Dashboard summary ──────────────────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_agri_dashboard(p_from date, p_to date)
RETURNS jsonb LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  SELECT jsonb_build_object(
    'stock', (SELECT jsonb_build_object(
        'own_qty',          COALESCE(sum(qty) FILTER (WHERE stock_position = 'ON_HAND' AND NOT is_cf), 0),
        'cf_qty',           COALESCE(sum(qty) FILTER (WHERE stock_position = 'ON_HAND' AND is_cf), 0),
        'in_transit_qty',   COALESCE(sum(qty) FILTER (WHERE stock_position = 'IN_TRANSIT'), 0),
        'subsidised_qty',   COALESCE(sum(qty) FILTER (WHERE stock_position = 'ON_HAND' AND is_subsidised), 0),
        'unsaleable_qty',   COALESCE(sum(qty) FILTER (WHERE stock_position = 'ON_HAND' AND NOT saleable), 0),
        'reserved_qty',     COALESCE(sum(reserved_qty), 0),
        'requested_qty',    COALESCE(sum(requested_qty), 0),
        'value',            COALESCE(sum(value_at_cost), 0)) FROM vw_stock_custody),
    'farmer_sales', (SELECT jsonb_build_object(
        'sales', count(*), 'farmers', count(DISTINCT farmer_id), 'qty', COALESCE(sum(qty_sold), 0),
        'amount', COALESCE(sum(net_amount), 0), 'subsidy', COALESCE(sum(total_subsidy_amount), 0))
        FROM farmer_sales WHERE public._fs_counts(status) AND sale_date BETWEEN p_from AND p_to),
    'subsidy', (SELECT jsonb_build_object(
        'unclaimed', COALESCE(sum(total_subsidy_amount) FILTER (WHERE status::text = 'POSTED' AND subsidy_claim_id IS NULL), 0),
        'claimed_pending', COALESCE(sum(total_subsidy_amount) FILTER (WHERE status::text = 'SUBSIDY_CLAIMED'), 0))
        FROM farmer_sales WHERE total_subsidy_amount > 0),
    'invoice_sales', (SELECT jsonb_build_object(
        'invoices', count(*), 'taxable', COALESCE(sum(taxable_amount), 0),
        'overrides', count(*) FILTER (WHERE EXISTS (SELECT 1 FROM sales_eligibility_overrides o WHERE o.invoice_id = si.id)))
        FROM sales_invoices si WHERE status = 'POSTED' AND invoice_date BETWEEN p_from AND p_to),
    'open_items', jsonb_build_object(
        'recon_exceptions',  (SELECT count(*) FROM agri_recon_exceptions WHERE status = 'OPEN'),
        'cf_receipts_pending', (SELECT count(*) FROM vw_cf_receipts_pending),
        'cf_claims_open',    (SELECT count(*) FROM cf_claims WHERE status IN ('OPEN', 'SUBMITTED')),
        'undelivered',       (SELECT count(*) FROM vw_dispatch_register WHERE delivery_status = 'PENDING'),
        'returns_open',      (SELECT count(*) FROM sales_return_requests WHERE status IN ('SUBMITTED', 'APPROVED')),
        'licences_expiring', (SELECT count(*) FROM licences WHERE is_active AND status::text NOT IN ('CANCELLED', 'SUSPENDED')
                                AND valid_to BETWEEN CURRENT_DATE AND CURRENT_DATE + 30),
        'licences_expired',  (SELECT count(*) FROM licences WHERE is_active AND status::text NOT IN ('CANCELLED', 'SUSPENDED')
                                AND valid_to < CURRENT_DATE)),
    'anomalies', jsonb_build_object(
        'qty_per_acre',  (SELECT count(*) FROM public.rpt_qty_per_acre(p_from, p_to) WHERE flag = 'ABOVE_LIMIT'),
        'no_land',       (SELECT count(*) FROM public.rpt_qty_per_acre(p_from, p_to) WHERE flag = 'NO_LAND_RECORDED'),
        'above_mrp',     (SELECT count(*) FROM public.rpt_above_mrp(p_from, p_to)),
        'high_quantity', (SELECT count(*) FROM public.rpt_high_quantity(p_from, p_to)),
        'frequent',      (SELECT count(*) FROM public.rpt_frequent_buyers(p_from, p_to)),
        'duplicates',    (SELECT count(*) FROM public.rpt_duplicate_farmers())),
    'settings', public.anomaly_settings())
$$;

-- ── 10. Grants ────────────────────────────────────────────────
REVOKE ALL ON FUNCTION
  public.anomaly_settings(), public.set_anomaly_settings(numeric, numeric, integer, integer),
  public.rpt_qty_per_acre(date, date), public.rpt_above_mrp(date, date), public.rpt_high_quantity(date, date),
  public.rpt_frequent_buyers(date, date), public.rpt_duplicate_farmers(), public.rpt_farmer_sales_breakdown(date, date, text),
  public.rpt_sales_by_buyer_category(date, date), public.rpt_agri_dashboard(date, date),
  public.close_subsidy_period(text, date, date, text), public.reopen_subsidy_period(uuid, text),
  public.approve_subsidy_late_adjustment(uuid, text, text, text)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.anomaly_settings(), public.set_anomaly_settings(numeric, numeric, integer, integer),
  public.rpt_qty_per_acre(date, date), public.rpt_above_mrp(date, date), public.rpt_high_quantity(date, date),
  public.rpt_frequent_buyers(date, date), public.rpt_duplicate_farmers(), public.rpt_farmer_sales_breakdown(date, date, text),
  public.rpt_sales_by_buyer_category(date, date), public.rpt_agri_dashboard(date, date),
  public.close_subsidy_period(text, date, date, text), public.reopen_subsidy_period(uuid, text),
  public.approve_subsidy_late_adjustment(uuid, text, text, text)
TO authenticated;

SELECT public.attach_readonly_guard();
