-- ============================================================
-- 059: Phase B - statutory fertilizer ledger, four-way reconciliation and the
--      Agriculture Reconciliation Exception Register
--
-- Nothing in this migration changes stock or the books. Differences are only
-- REPORTED, in agri_recon_exceptions; correcting them is done with the normal
-- documents (stock adjustment, credit note, portal correction...).
--
--  1. rpt_fert_ledger(from, to)          statutory ledger per product / location / batch, built from stock_ledger
--  2. agri_physical_counts               physical counts (own godowns); C&F counts already live in cf_stock_confirmations
--     record_physical_count()            the only way to record one (book quantity is snapshotted)
--  3. ifms_stock_statements / _lines     the dealer stock statement downloaded from the iFMS portal
--     import_ifms_stock()                stores it and maps portal product / warehouse codes to ERP products / locations
--  4. agri_recon_runs / _lines / _exceptions
--     run_agri_reconciliation()          compares, per fertilizer product, ERP stock, physical counts,
--                                        accounting value, GST registers and iFMS / PoS data
--     resolve_agri_exception()           marks an exception RESOLVED or ACCEPTED with a written note
--
-- Product attributes used: products.manufacturer, pack_size, pack_uom, unit_of_measure,
-- fertilizer_ext->>'fertilizer_grade', fertilizer_ext->>'is_subsidised', fms_product_code.
-- Locations count as C&F when location_type is CF_DEPOT / THIRD_PARTY / COMPANY_DEPOT or ownership is CF_AGENT.
-- iFMS warehouse codes are matched to locations.code.
-- ============================================================

-- ── 1. Statutory fertilizer ledger ────────────────────────────
-- One row per product + location + batch with any opening balance or movement up to p_to.
-- closing = opening + receipt_own + receipt_cf + opening_entry + transfer_in + sales_return + excess + other_in
--         - sale_wholesale - sale_retail - sale_farmer - sale_other - purchase_return - transfer_out
--         - damaged - expired - shortage - other_out
-- Sales are split by the buyer's CURRENT fertilizer authorization (parties.fert_authorization);
-- farmer PoS sales (source FARMER_SALE) are always farmer sales.
-- other_in / other_out are memo-settlement and stock-journal swaps (not physical gains or losses).
CREATE OR REPLACE FUNCTION public.rpt_fert_ledger(p_from date, p_to date, p_all_categories boolean DEFAULT false)
RETURNS TABLE (
  product_id uuid, product_name text, product_code text, category text, manufacturer text, grade text,
  is_subsidised boolean, pack_size numeric, pack_uom text, uom text,
  location_id uuid, location_name text, location_kind text, batch_id uuid, batch_number text,
  opening numeric, receipt_own numeric, receipt_cf numeric, opening_entry numeric, transfer_in numeric,
  sale_wholesale numeric, sale_retail numeric, sale_farmer numeric, sale_other numeric,
  sales_return numeric, purchase_return numeric, transfer_out numeric,
  damaged numeric, expired numeric, shortage numeric, excess numeric, other_in numeric, other_out numeric,
  closing numeric)
LANGUAGE sql STABLE AS $$
  WITH mv AS (
    SELECT sl.product_id, sl.batch_id, sl.movement_type::text AS mt, sl.qty,
           COALESCE(sl.source_document_type, '') AS src,
           CASE WHEN sl.movement_type IN ('SALE','RETURN_TO_SUPPLIER','TRANSFER_OUT','QUARANTINE_HOLD','ADJ_DECREASE','EXPIRY_WRITE_OFF','DAMAGE_WRITE_OFF','FMS_SUBSIDY_OUT')
                THEN COALESCE(sl.from_location_id, sl.to_location_id) ELSE COALESCE(sl.to_location_id, sl.from_location_id) END AS loc,
           CASE WHEN sl.movement_type IN ('GRN','OPENING','RETURN_FROM_SALE','TRANSFER_IN','QUARANTINE_RELEASE','ADJ_INCREASE','FMS_RETURN') THEN sl.qty
                WHEN sl.movement_type IN ('SALE','RETURN_TO_SUPPLIER','TRANSFER_OUT','QUARANTINE_HOLD','ADJ_DECREASE','EXPIRY_WRITE_OFF','DAMAGE_WRITE_OFF','FMS_SUBSIDY_OUT') THEN -sl.qty
                ELSE 0 END AS signed,
           sl.movement_date >= p_from AS in_period,
           pa.fert_authorization::text AS fa
      FROM stock_ledger sl
      JOIN products pr ON pr.id = sl.product_id
      LEFT JOIN parties pa ON pa.id = sl.party_id
     WHERE sl.tenant_id = public.get_tenant_id() AND sl.is_reversal = FALSE AND sl.movement_date <= p_to
       AND (p_all_categories OR pr.category = 'FERTILIZER')
  ), c AS (
    SELECT mv.*,
           CASE WHEN l.location_type::text IN ('CF_DEPOT','THIRD_PARTY','COMPANY_DEPOT') OR l.ownership::text = 'CF_AGENT' THEN 'CF' ELSE 'OWN' END AS kind,
           (mv.mt IN ('SALE','FMS_SUBSIDY_OUT')) AS is_sale
      FROM mv LEFT JOIN locations l ON l.id = mv.loc
  ), agg AS (
    SELECT c.product_id, c.loc, c.batch_id, MAX(c.kind) AS kind,
      SUM(CASE WHEN NOT in_period THEN signed ELSE 0 END) AS opening,
      SUM(CASE WHEN in_period AND mt = 'GRN' AND kind = 'OWN' THEN qty ELSE 0 END) AS receipt_own,
      SUM(CASE WHEN in_period AND mt = 'GRN' AND kind = 'CF' THEN qty ELSE 0 END) AS receipt_cf,
      SUM(CASE WHEN in_period AND mt = 'OPENING' THEN qty ELSE 0 END) AS opening_entry,
      SUM(CASE WHEN in_period AND mt IN ('TRANSFER_IN','QUARANTINE_RELEASE') THEN qty ELSE 0 END) AS transfer_in,
      SUM(CASE WHEN in_period AND is_sale AND src <> 'FARMER_SALE' AND fa IN ('WHOLESALER','WHOLESALE_RETAIL') THEN qty ELSE 0 END) AS sale_wholesale,
      SUM(CASE WHEN in_period AND is_sale AND src <> 'FARMER_SALE' AND fa = 'RETAILER' THEN qty ELSE 0 END) AS sale_retail,
      SUM(CASE WHEN in_period AND is_sale AND (src = 'FARMER_SALE' OR fa = 'FARMER') THEN qty ELSE 0 END) AS sale_farmer,
      SUM(CASE WHEN in_period AND is_sale AND src <> 'FARMER_SALE'
                AND (fa IS NULL OR fa IN ('COOPERATIVE','FPO','INSTITUTIONAL')) THEN qty ELSE 0 END) AS sale_other,
      SUM(CASE WHEN in_period AND mt IN ('RETURN_FROM_SALE','FMS_RETURN') THEN qty ELSE 0 END) AS sales_return,
      SUM(CASE WHEN in_period AND mt = 'RETURN_TO_SUPPLIER' THEN qty ELSE 0 END) AS purchase_return,
      SUM(CASE WHEN in_period AND mt IN ('TRANSFER_OUT','QUARANTINE_HOLD') THEN qty ELSE 0 END) AS transfer_out,
      SUM(CASE WHEN in_period AND mt = 'DAMAGE_WRITE_OFF' THEN qty ELSE 0 END) AS damaged,
      SUM(CASE WHEN in_period AND mt = 'EXPIRY_WRITE_OFF' THEN qty ELSE 0 END) AS expired,
      SUM(CASE WHEN in_period AND mt = 'ADJ_DECREASE' AND src NOT IN ('MEMO_SETTLEMENT','STOCK_JOURNAL') THEN qty ELSE 0 END) AS shortage,
      SUM(CASE WHEN in_period AND mt = 'ADJ_INCREASE' AND src NOT IN ('MEMO_SETTLEMENT','STOCK_JOURNAL') THEN qty ELSE 0 END) AS excess,
      SUM(CASE WHEN in_period AND mt = 'ADJ_INCREASE' AND src IN ('MEMO_SETTLEMENT','STOCK_JOURNAL') THEN qty ELSE 0 END) AS other_in,
      SUM(CASE WHEN in_period AND mt = 'ADJ_DECREASE' AND src IN ('MEMO_SETTLEMENT','STOCK_JOURNAL') THEN qty ELSE 0 END) AS other_out,
      SUM(signed) AS closing,
      BOOL_OR(in_period) AS moved
      FROM c GROUP BY c.product_id, c.loc, c.batch_id
  )
  SELECT p.id, p.name, p.product_code, p.category::text, p.manufacturer,
         p.fertilizer_ext->>'fertilizer_grade',
         COALESCE((p.fertilizer_ext->>'is_subsidised')::boolean, false),
         p.pack_size, p.pack_uom, p.unit_of_measure,
         a.loc, l.name, a.kind, a.batch_id, b.batch_number,
         a.opening, a.receipt_own, a.receipt_cf, a.opening_entry, a.transfer_in,
         a.sale_wholesale, a.sale_retail, a.sale_farmer, a.sale_other,
         a.sales_return, a.purchase_return, a.transfer_out,
         a.damaged, a.expired, a.shortage, a.excess, a.other_in, a.other_out,
         a.closing
    FROM agg a
    JOIN products p ON p.id = a.product_id
    LEFT JOIN locations l ON l.id = a.loc
    LEFT JOIN batch_register b ON b.id = a.batch_id
   WHERE a.opening <> 0 OR a.closing <> 0 OR a.moved
   ORDER BY p.name, l.name, b.batch_number
$$;

-- book quantity of one product at one location (optionally one batch) at the end of a day, for the caller's tenant
CREATE OR REPLACE FUNCTION public.agri_book_qty(p_location uuid, p_product uuid, p_batch uuid, p_as_of date)
RETURNS numeric LANGUAGE sql STABLE AS $$
  SELECT COALESCE(SUM(
           CASE WHEN sl.movement_type IN ('GRN','OPENING','RETURN_FROM_SALE','TRANSFER_IN','QUARANTINE_RELEASE','ADJ_INCREASE','FMS_RETURN')
                     AND COALESCE(sl.to_location_id, sl.from_location_id) = p_location THEN sl.qty
                WHEN sl.movement_type IN ('SALE','RETURN_TO_SUPPLIER','TRANSFER_OUT','QUARANTINE_HOLD','ADJ_DECREASE','EXPIRY_WRITE_OFF','DAMAGE_WRITE_OFF','FMS_SUBSIDY_OUT')
                     AND COALESCE(sl.from_location_id, sl.to_location_id) = p_location THEN -sl.qty
                ELSE 0 END), 0)
    FROM stock_ledger sl
   WHERE sl.tenant_id = public.get_tenant_id() AND sl.is_reversal = FALSE
     AND sl.product_id = p_product AND (p_batch IS NULL OR sl.batch_id = p_batch)
     AND sl.movement_date <= p_as_of
     AND (sl.from_location_id = p_location OR sl.to_location_id = p_location)
$$;

-- ── 2. Physical counts ────────────────────────────────────────
CREATE TABLE IF NOT EXISTS agri_physical_counts (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        uuid NOT NULL REFERENCES tenants(id),
  organisation_id  uuid NOT NULL REFERENCES organisations(id),
  location_id      uuid NOT NULL REFERENCES locations(id),
  product_id       uuid NOT NULL REFERENCES products(id),
  batch_id         uuid REFERENCES batch_register(id),
  count_date       date NOT NULL,
  counted_qty      numeric(15,3) NOT NULL CHECK (counted_qty >= 0),
  book_qty         numeric(15,3) NOT NULL,
  variance_qty     numeric(15,3) GENERATED ALWAYS AS (counted_qty - book_qty) STORED,
  remarks          text,
  created_at       timestamptz NOT NULL DEFAULT now(),
  created_by       uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_agri_counts_key ON agri_physical_counts(tenant_id, location_id, product_id, count_date DESC);
ALTER TABLE agri_physical_counts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS agri_counts_select ON agri_physical_counts;
CREATE POLICY agri_counts_select ON agri_physical_counts FOR SELECT USING (tenant_id = public.get_tenant_id());

CREATE OR REPLACE FUNCTION public.record_physical_count(
  p_location uuid, p_product uuid, p_batch uuid, p_count_date date, p_counted numeric, p_remarks text)
RETURNS agri_physical_counts
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  v_org    uuid;
  v_book   numeric;
  r        agri_physical_counts%ROWTYPE;
BEGIN
  PERFORM public.require_permission('inventory', 'create');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  SELECT organisation_id INTO v_org FROM locations WHERE id = p_location AND tenant_id = v_tenant;
  IF v_org IS NULL THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM products WHERE id = p_product AND tenant_id = v_tenant) THEN
    RAISE EXCEPTION 'Product not found';
  END IF;
  IF p_batch IS NOT NULL AND NOT EXISTS (SELECT 1 FROM batch_register WHERE id = p_batch AND tenant_id = v_tenant AND product_id = p_product) THEN
    RAISE EXCEPTION 'Batch not found for this product';
  END IF;
  IF p_count_date IS NULL OR p_count_date > CURRENT_DATE THEN RAISE EXCEPTION 'Count date cannot be in the future'; END IF;
  IF p_counted IS NULL OR p_counted < 0 THEN RAISE EXCEPTION 'Counted quantity must be zero or more'; END IF;

  v_book := public.agri_book_qty(p_location, p_product, p_batch, p_count_date);
  IF round(p_counted, 3) <> round(v_book, 3) AND length(btrim(COALESCE(p_remarks, ''))) < 5 THEN
    RAISE EXCEPTION 'Counted % but the books show %: give a remark explaining the difference', p_counted, v_book;
  END IF;

  INSERT INTO agri_physical_counts (tenant_id, organisation_id, location_id, product_id, batch_id, count_date,
                                    counted_qty, book_qty, remarks, created_by)
  VALUES (v_tenant, v_org, p_location, p_product, p_batch, p_count_date, p_counted, v_book, NULLIF(btrim(p_remarks), ''), auth.uid())
  RETURNING * INTO r;
  RETURN r;
END $$;

-- ── 3. iFMS stock statement ───────────────────────────────────
CREATE TABLE IF NOT EXISTS ifms_stock_statements (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        uuid NOT NULL REFERENCES tenants(id),
  organisation_id  uuid NOT NULL REFERENCES organisations(id),
  fms_dealer_id    text NOT NULL,
  period_from      date NOT NULL,
  period_to        date NOT NULL,
  filename         text,
  qty_unit         text NOT NULL CHECK (qty_unit IN ('ERP', 'MT')),
  total_lines      int NOT NULL DEFAULT 0,
  mapped_lines     int NOT NULL DEFAULT 0,
  unmapped_lines   int NOT NULL DEFAULT 0,
  created_at       timestamptz NOT NULL DEFAULT now(),
  created_by       uuid REFERENCES auth.users(id),
  CHECK (period_to >= period_from)
);
CREATE TABLE IF NOT EXISTS ifms_stock_lines (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        uuid NOT NULL REFERENCES tenants(id),
  statement_id     uuid NOT NULL REFERENCES ifms_stock_statements(id) ON DELETE CASCADE,
  line_no          int NOT NULL,
  fms_product_code text,
  product_name     text,
  warehouse_code   text,
  raw_opening      numeric(15,3),
  raw_receipts     numeric(15,3),
  raw_sales        numeric(15,3),
  raw_closing      numeric(15,3),
  product_id       uuid REFERENCES products(id),
  location_id      uuid REFERENCES locations(id),
  factor           numeric(15,6),
  opening_qty      numeric(15,3),
  receipt_qty      numeric(15,3),
  sale_qty         numeric(15,3),
  closing_qty      numeric(15,3),
  map_status       text NOT NULL CHECK (map_status IN ('OK','PRODUCT_NOT_MAPPED','WAREHOUSE_NOT_MAPPED','UNIT_NOT_CONVERTIBLE','DUPLICATE_IN_FILE','INVALID')),
  note             text
);
CREATE INDEX IF NOT EXISTS idx_ifms_lines_stmt ON ifms_stock_lines(statement_id, map_status);
CREATE INDEX IF NOT EXISTS idx_ifms_stmt_org   ON ifms_stock_statements(organisation_id, created_at DESC);
ALTER TABLE ifms_stock_statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE ifms_stock_lines      ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS ifms_stmt_select ON ifms_stock_statements;
DROP POLICY IF EXISTS ifms_line_select ON ifms_stock_lines;
CREATE POLICY ifms_stmt_select ON ifms_stock_statements FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY ifms_line_select ON ifms_stock_lines      FOR SELECT USING (tenant_id = public.get_tenant_id());

-- p_lines: [{"product_code":"..","product_name":"..","warehouse":"..","opening":n,"receipts":n,"sales":n,"closing":n}]
-- quantities may be null when the report has no such column; closing is required.
-- p_qty_unit: 'ERP' = same unit as the product's unit of measure; 'MT' = metric tonnes, converted per product
-- (unit MT x1, KG x1000, QTL x10, otherwise bags of pack_size KG: x 1000 / pack_size).
CREATE OR REPLACE FUNCTION public.import_ifms_stock(
  p_organisation_id uuid, p_filename text, p_dealer_id text, p_period_from date, p_period_to date,
  p_qty_unit text, p_lines jsonb)
RETURNS ifms_stock_statements
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  st       ifms_stock_statements%ROWTYPE;
  ln       jsonb;
  i        int := 0;
  v_code   text; v_wh text;
  v_pid    uuid; v_loc uuid; v_n int;
  v_uom    text; v_pack numeric; v_pack_uom text;
  v_factor numeric;
  v_status text; v_note text;
  o numeric; rc numeric; sa numeric; cl numeric;
BEGIN
  PERFORM public.require_permission('fms', 'import');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  IF NOT EXISTS (SELECT 1 FROM organisations WHERE id = p_organisation_id AND tenant_id = v_tenant) THEN
    RAISE EXCEPTION 'Organisation not found';
  END IF;
  IF btrim(COALESCE(p_dealer_id, '')) = '' THEN RAISE EXCEPTION 'iFMS dealer ID is required'; END IF;
  IF p_period_from IS NULL OR p_period_to IS NULL OR p_period_to < p_period_from THEN RAISE EXCEPTION 'Give a valid period'; END IF;
  IF p_qty_unit NOT IN ('ERP', 'MT') THEN RAISE EXCEPTION 'Quantity unit must be ERP or MT'; END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'The statement has no lines';
  END IF;
  IF jsonb_array_length(p_lines) > 20000 THEN RAISE EXCEPTION 'Too many lines (max 20,000)'; END IF;

  INSERT INTO ifms_stock_statements (tenant_id, organisation_id, fms_dealer_id, period_from, period_to, filename, qty_unit, created_by)
  VALUES (v_tenant, p_organisation_id, btrim(p_dealer_id), p_period_from, p_period_to, NULLIF(btrim(p_filename), ''), p_qty_unit, auth.uid())
  RETURNING * INTO st;

  FOR ln IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    i := i + 1;
    v_code := NULLIF(btrim(ln->>'product_code'), '');
    v_wh   := NULLIF(btrim(ln->>'warehouse'), '');
    o  := NULLIF(ln->>'opening', '')::numeric;
    rc := NULLIF(ln->>'receipts', '')::numeric;
    sa := NULLIF(ln->>'sales', '')::numeric;
    cl := NULLIF(ln->>'closing', '')::numeric;
    v_pid := NULL; v_loc := NULL; v_factor := NULL; v_status := 'OK'; v_note := NULL;

    IF v_code IS NULL OR cl IS NULL THEN
      v_status := 'INVALID'; v_note := 'Line needs a product code and a closing quantity';
    ELSE
      SELECT count(*), min(p.id::text)::uuid INTO v_n, v_pid
        FROM products p
       WHERE p.tenant_id = v_tenant AND p.organisation_id = p_organisation_id
         AND (lower(btrim(p.fms_product_code)) = lower(v_code)
              OR lower(btrim(p.fertilizer_ext->>'fms_product_code')) = lower(v_code));
      IF v_n = 0 THEN
        v_status := 'PRODUCT_NOT_MAPPED'; v_note := 'No product has FMS product code ' || v_code; v_pid := NULL;
      ELSIF v_n > 1 THEN
        v_status := 'PRODUCT_NOT_MAPPED'; v_note := v_n || ' products share FMS product code ' || v_code; v_pid := NULL;
      END IF;
    END IF;

    IF v_status = 'OK' AND v_wh IS NOT NULL THEN
      SELECT id INTO v_loc FROM locations
       WHERE tenant_id = v_tenant AND organisation_id = p_organisation_id AND lower(btrim(code)) = lower(v_wh)
       LIMIT 1;
      IF v_loc IS NULL THEN v_status := 'WAREHOUSE_NOT_MAPPED'; v_note := 'No location has code ' || v_wh; END IF;
    END IF;

    IF v_status = 'OK' THEN
      IF p_qty_unit = 'ERP' THEN
        v_factor := 1;
      ELSE
        SELECT upper(btrim(unit_of_measure)), pack_size, upper(btrim(COALESCE(pack_uom, ''))) INTO v_uom, v_pack, v_pack_uom
          FROM products WHERE id = v_pid;
        v_factor := CASE
          WHEN v_uom IN ('MT', 'TONNE', 'TON') THEN 1
          WHEN v_uom IN ('KG', 'KGS') THEN 1000
          WHEN v_uom IN ('QTL', 'QUINTAL') THEN 10
          WHEN v_pack > 0 AND v_pack_uom IN ('KG', 'KGS') THEN 1000 / v_pack
          ELSE NULL END;
        IF v_factor IS NULL THEN
          v_status := 'UNIT_NOT_CONVERTIBLE';
          v_note := 'Cannot convert MT to ' || COALESCE(v_uom, '?') || ': set the product''s pack size in KG';
        END IF;
      END IF;
    END IF;

    IF v_status = 'OK' AND EXISTS (SELECT 1 FROM ifms_stock_lines x WHERE x.statement_id = st.id AND x.map_status = 'OK'
                                    AND x.product_id = v_pid AND x.location_id IS NOT DISTINCT FROM v_loc) THEN
      v_status := 'DUPLICATE_IN_FILE'; v_note := 'Same product and warehouse appear earlier in the file';
    END IF;

    INSERT INTO ifms_stock_lines (tenant_id, statement_id, line_no, fms_product_code, product_name, warehouse_code,
                                  raw_opening, raw_receipts, raw_sales, raw_closing, product_id, location_id, factor,
                                  opening_qty, receipt_qty, sale_qty, closing_qty, map_status, note)
    VALUES (v_tenant, st.id, i, v_code, NULLIF(btrim(ln->>'product_name'), ''), v_wh, o, rc, sa, cl,
            CASE WHEN v_status IN ('OK','WAREHOUSE_NOT_MAPPED','UNIT_NOT_CONVERTIBLE','DUPLICATE_IN_FILE') THEN v_pid END,
            v_loc, v_factor,
            CASE WHEN v_status = 'OK' THEN round(o * v_factor, 3) END,
            CASE WHEN v_status = 'OK' THEN round(rc * v_factor, 3) END,
            CASE WHEN v_status = 'OK' THEN round(sa * v_factor, 3) END,
            CASE WHEN v_status = 'OK' THEN round(cl * v_factor, 3) END,
            v_status, v_note);
  END LOOP;

  UPDATE ifms_stock_statements SET
    total_lines    = i,
    mapped_lines   = (SELECT count(*) FROM ifms_stock_lines WHERE statement_id = st.id AND map_status = 'OK'),
    unmapped_lines = (SELECT count(*) FROM ifms_stock_lines WHERE statement_id = st.id AND map_status <> 'OK')
   WHERE id = st.id RETURNING * INTO st;
  RETURN st;
END $$;

-- ── 4. Reconciliation runs and the exception register ────────
CREATE TABLE IF NOT EXISTS agri_recon_runs (
  id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id              uuid NOT NULL REFERENCES tenants(id),
  organisation_id        uuid NOT NULL REFERENCES organisations(id),
  period_from            date NOT NULL,
  period_to              date NOT NULL,
  ifms_statement_id      uuid REFERENCES ifms_stock_statements(id),
  fms_import_batch_id    uuid REFERENCES fms_import_batches(id),
  products_checked       int NOT NULL DEFAULT 0,
  exceptions             int NOT NULL DEFAULT 0,
  gl_stock_value         numeric(15,2),
  subledger_stock_value  numeric(15,2),
  created_at             timestamptz NOT NULL DEFAULT now(),
  created_by             uuid REFERENCES auth.users(id),
  CHECK (period_to >= period_from)
);
CREATE TABLE IF NOT EXISTS agri_recon_lines (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           uuid NOT NULL REFERENCES tenants(id),
  run_id              uuid NOT NULL REFERENCES agri_recon_runs(id) ON DELETE CASCADE,
  product_id          uuid NOT NULL REFERENCES products(id),
  erp_opening         numeric(15,3) NOT NULL DEFAULT 0,
  erp_receipts        numeric(15,3) NOT NULL DEFAULT 0,   -- purchases at own + C&F godowns and opening entries in the period
  erp_sales           numeric(15,3) NOT NULL DEFAULT 0,   -- all sales less sales returns
  erp_losses          numeric(15,3) NOT NULL DEFAULT 0,   -- purchase returns, damage, expiry, shortage, swaps (net of excess)
  erp_in_transit      numeric(15,3) NOT NULL DEFAULT 0,   -- dispatched on a transfer and not received by the period end
  erp_closing         numeric(15,3) NOT NULL DEFAULT 0,
  stock_value         numeric(15,2) NOT NULL DEFAULT 0,   -- closing at batch cost
  physical_qty        numeric(15,3),                      -- latest counts in the period (where counted)
  physical_book_qty   numeric(15,3),                      -- book stock at those locations on the count dates
  gst_purchase_qty    numeric(15,3) NOT NULL DEFAULT 0,   -- posted purchase invoices (billed + free)
  gst_sales_qty       numeric(15,3) NOT NULL DEFAULT 0,   -- posted sales invoices + farmer sales, less credit-note returns
  ifms_opening        numeric(15,3),
  ifms_receipts       numeric(15,3),
  ifms_sales          numeric(15,3),
  ifms_closing        numeric(15,3),
  pos_qty             numeric(15,3),                      -- PoS file quantity for the product
  erp_subsidised_qty  numeric(15,3) NOT NULL DEFAULT 0,   -- subsidised farmer sales less their returns
  exception_count     int NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS agri_recon_exceptions (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        uuid NOT NULL REFERENCES tenants(id),
  run_id           uuid NOT NULL REFERENCES agri_recon_runs(id) ON DELETE CASCADE,
  exception_type   text NOT NULL,
  source           text NOT NULL,            -- STOCK / PHYSICAL / ACCOUNTS / GST / IFMS / POS
  product_id       uuid REFERENCES products(id),
  location_id      uuid REFERENCES locations(id),
  reference        text,
  erp_value        numeric(15,3),
  other_value      numeric(15,3),
  difference       numeric(15,3),
  detail           text NOT NULL,
  status           text NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'RESOLVED', 'ACCEPTED')),
  resolution_note  text,
  resolved_by      uuid REFERENCES auth.users(id),
  resolved_at      timestamptz
);
CREATE INDEX IF NOT EXISTS idx_agri_runs_org   ON agri_recon_runs(organisation_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_agri_lines_run  ON agri_recon_lines(run_id);
CREATE INDEX IF NOT EXISTS idx_agri_exc_run    ON agri_recon_exceptions(run_id, status);
ALTER TABLE agri_recon_runs       ENABLE ROW LEVEL SECURITY;
ALTER TABLE agri_recon_lines      ENABLE ROW LEVEL SECURITY;
ALTER TABLE agri_recon_exceptions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS agri_runs_select ON agri_recon_runs;
DROP POLICY IF EXISTS agri_lines_select ON agri_recon_lines;
DROP POLICY IF EXISTS agri_exc_select ON agri_recon_exceptions;
CREATE POLICY agri_runs_select  ON agri_recon_runs       FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY agri_lines_select ON agri_recon_lines      FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY agri_exc_select   ON agri_recon_exceptions FOR SELECT USING (tenant_id = public.get_tenant_id());

CREATE OR REPLACE FUNCTION public.run_agri_reconciliation(
  p_organisation_id uuid, p_from date, p_to date, p_ifms_statement_id uuid DEFAULT NULL, p_fms_batch_id uuid DEFAULT NULL)
RETURNS agri_recon_runs
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  run      agri_recon_runs%ROWTYPE;
  st       ifms_stock_statements%ROWTYPE;
  fb       fms_import_batches%ROWTYPE;
  v_dealer text;
  v_gl     numeric;
  v_sub    numeric;
  tol      CONSTANT numeric := 0.001;
BEGIN
  PERFORM public.require_permission('fms', 'import');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  SELECT fms_dealer_id INTO v_dealer FROM organisations WHERE id = p_organisation_id AND tenant_id = v_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Organisation not found'; END IF;
  IF p_from IS NULL OR p_to IS NULL OR p_to < p_from THEN RAISE EXCEPTION 'Give a valid period'; END IF;
  IF p_to > CURRENT_DATE THEN RAISE EXCEPTION 'The period cannot end in the future'; END IF;

  -- iFMS statement: the one given, else the latest one for exactly this period
  IF p_ifms_statement_id IS NOT NULL THEN
    SELECT * INTO st FROM ifms_stock_statements WHERE id = p_ifms_statement_id AND tenant_id = v_tenant AND organisation_id = p_organisation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'iFMS statement not found'; END IF;
  ELSE
    SELECT * INTO st FROM ifms_stock_statements
     WHERE tenant_id = v_tenant AND organisation_id = p_organisation_id AND period_from = p_from AND period_to = p_to
     ORDER BY created_at DESC LIMIT 1;
  END IF;
  -- PoS file: the one given, else the latest import overlapping the period
  IF p_fms_batch_id IS NOT NULL THEN
    SELECT * INTO fb FROM fms_import_batches WHERE id = p_fms_batch_id AND tenant_id = v_tenant AND organisation_id = p_organisation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'PoS import not found'; END IF;
  ELSE
    SELECT * INTO fb FROM fms_import_batches
     WHERE tenant_id = v_tenant AND organisation_id = p_organisation_id AND period_from <= p_to AND period_to >= p_from
     ORDER BY created_at DESC LIMIT 1;
  END IF;

  INSERT INTO agri_recon_runs (tenant_id, organisation_id, period_from, period_to, ifms_statement_id, fms_import_batch_id, created_by)
  VALUES (v_tenant, p_organisation_id, p_from, p_to, st.id, fb.id, auth.uid())
  RETURNING * INTO run;

  -- ── ERP stock per product (fertilizer) ──
  CREATE TEMP TABLE _erp ON COMMIT DROP AS
  SELECT product_id,
         SUM(opening) AS opening,
         SUM(receipt_own + receipt_cf + opening_entry) AS receipts,
         SUM(sale_wholesale + sale_retail + sale_farmer + sale_other - sales_return) AS sales,
         SUM(purchase_return + damaged + expired + shortage + other_out - excess - other_in) AS losses,
         SUM(transfer_out - transfer_in) AS in_transit,
         SUM(closing) AS closing,
         SUM(receipt_own + receipt_cf) AS grn
    FROM public.rpt_fert_ledger(p_from, p_to) f
   WHERE EXISTS (SELECT 1 FROM products p WHERE p.id = f.product_id AND p.organisation_id = p_organisation_id)
   GROUP BY product_id;

  -- ── iFMS per product ──
  CREATE TEMP TABLE _ifms ON COMMIT DROP AS
  SELECT product_id, SUM(opening_qty) AS opening, SUM(receipt_qty) AS receipts, SUM(sale_qty) AS sales, SUM(closing_qty) AS closing
    FROM ifms_stock_lines WHERE statement_id = st.id AND map_status = 'OK'
   GROUP BY product_id;

  -- ── PoS file quantity per product (matched sale's product, else the FMS product code) ──
  CREATE TEMP TABLE _pos ON COMMIT DROP AS
  SELECT COALESCE(s.product_id, pm.id) AS product_id, SUM(fl.qty) AS qty
    FROM fms_import_lines fl
    LEFT JOIN farmer_sales s ON s.id = fl.matched_sale_id
    LEFT JOIN LATERAL (SELECT p.id FROM products p
                        WHERE p.tenant_id = v_tenant AND p.organisation_id = p_organisation_id
                          AND lower(btrim(p.fms_product_code)) = lower(btrim(fl.fms_product_code)) LIMIT 1) pm ON true
   WHERE fl.batch_id = fb.id AND fl.match_status NOT IN ('DUPLICATE_IN_FILE', 'INVALID')
   GROUP BY 1;

  -- ── GST registers per product ──
  CREATE TEMP TABLE _gst ON COMMIT DROP AS
  SELECT product_id, SUM(pq) AS purchase_qty, SUM(sq) AS sales_qty FROM (
    SELECT l.product_id, l.received_qty + COALESCE(l.free_qty, 0) AS pq, 0::numeric AS sq
      FROM purchase_invoice_lines l JOIN purchase_invoices i ON i.id = l.invoice_id
     WHERE i.tenant_id = v_tenant AND i.organisation_id = p_organisation_id AND i.status::text = 'POSTED'
       AND i.invoice_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT l.product_id, 0, l.qty + COALESCE(l.free_qty, 0)
      FROM sales_invoice_lines l JOIN sales_invoices i ON i.id = l.invoice_id
     WHERE i.tenant_id = v_tenant AND i.organisation_id = p_organisation_id AND i.status::text = 'POSTED'
       AND i.invoice_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT l.product_id, 0, -l.return_qty
      FROM credit_note_lines l JOIN credit_notes c ON c.id = l.credit_note_id
     WHERE c.tenant_id = v_tenant AND c.organisation_id = p_organisation_id AND c.status = 'POSTED' AND c.goods_returned
       AND c.credit_note_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT s.product_id, 0, s.qty_sold
      FROM farmer_sales s
     WHERE s.tenant_id = v_tenant AND s.organisation_id = p_organisation_id
       AND s.status::text IN ('POSTED', 'SUBSIDY_CLAIMED', 'SUBSIDY_RECEIVED')
       AND s.sale_date BETWEEN p_from AND p_to
  ) g GROUP BY product_id;

  -- ── subsidised farmer sales per product (net of their returns) ──
  CREATE TEMP TABLE _subs ON COMMIT DROP AS
  SELECT sl.product_id,
         SUM(CASE WHEN sl.movement_type = 'FMS_SUBSIDY_OUT' THEN sl.qty ELSE -sl.qty END) AS qty
    FROM stock_ledger sl
   WHERE sl.tenant_id = v_tenant AND sl.organisation_id = p_organisation_id AND NOT sl.is_reversal
     AND sl.movement_type IN ('FMS_SUBSIDY_OUT', 'FMS_RETURN') AND sl.movement_date BETWEEN p_from AND p_to
   GROUP BY sl.product_id;

  -- ── physical counts: latest count per location + product (+ batch) in the period, own counts and C&F counts ──
  CREATE TEMP TABLE _phys ON COMMIT DROP AS
  WITH cnt AS (
    SELECT location_id, product_id, batch_id, count_date AS d, counted_qty AS q, created_at FROM agri_physical_counts
     WHERE tenant_id = v_tenant AND organisation_id = p_organisation_id AND count_date BETWEEN p_from AND p_to
    UNION ALL
    SELECT location_id, product_id, batch_id, confirmed_on, confirmed_qty, created_at FROM cf_stock_confirmations
     WHERE tenant_id = v_tenant AND organisation_id = p_organisation_id AND confirmed_on BETWEEN p_from AND p_to
  ), last_per_key AS (
    SELECT DISTINCT ON (location_id, product_id, batch_id) location_id, product_id, batch_id, d, q
      FROM cnt ORDER BY location_id, product_id, batch_id, d DESC, created_at DESC
  ), last_date AS (
    SELECT location_id, product_id, MAX(d) AS d FROM last_per_key GROUP BY location_id, product_id
  )
  SELECT k.location_id, k.product_id, ld.d AS count_date, SUM(k.q) AS qty,
         public.agri_book_qty(k.location_id, k.product_id, NULL, ld.d) AS book
    FROM last_per_key k JOIN last_date ld ON ld.location_id = k.location_id AND ld.product_id = k.product_id AND ld.d = k.d
    JOIN products p ON p.id = k.product_id AND p.category = 'FERTILIZER'
   GROUP BY k.location_id, k.product_id, ld.d;

  -- ── closing value at batch cost per product ──
  CREATE TEMP TABLE _val ON COMMIT DROP AS
  SELECT v.product_id, SUM(v.value) AS value FROM public.rpt_stock_valuation(p_to) v GROUP BY v.product_id;

  -- ── one summary line per product seen anywhere ──
  INSERT INTO agri_recon_lines (tenant_id, run_id, product_id, erp_opening, erp_receipts, erp_sales, erp_losses, erp_in_transit, erp_closing,
                                stock_value, physical_qty, physical_book_qty, gst_purchase_qty, gst_sales_qty,
                                ifms_opening, ifms_receipts, ifms_sales, ifms_closing, pos_qty, erp_subsidised_qty)
  SELECT v_tenant, run.id, ids.product_id,
         COALESCE(e.opening, 0), COALESCE(e.receipts, 0), COALESCE(e.sales, 0), COALESCE(e.losses, 0),
         COALESCE(e.in_transit, 0), COALESCE(e.closing, 0),
         COALESCE((SELECT va.value FROM _val va WHERE va.product_id = ids.product_id), 0),
         (SELECT SUM(ph.qty) FROM _phys ph WHERE ph.product_id = ids.product_id),
         (SELECT SUM(ph.book) FROM _phys ph WHERE ph.product_id = ids.product_id),
         COALESCE(g.purchase_qty, 0), COALESCE(g.sales_qty, 0),
         i.opening, i.receipts, i.sales, i.closing,
         ps.qty, COALESCE(sb.qty, 0)
    FROM (SELECT product_id FROM _erp
          UNION SELECT product_id FROM _ifms
          UNION SELECT product_id FROM _pos WHERE product_id IS NOT NULL
          UNION SELECT g2.product_id FROM _gst g2 JOIN products p2 ON p2.id = g2.product_id AND p2.category = 'FERTILIZER') ids
    LEFT JOIN _erp  e  ON e.product_id  = ids.product_id
    LEFT JOIN _ifms i  ON i.product_id  = ids.product_id
    LEFT JOIN _pos  ps ON ps.product_id = ids.product_id
    LEFT JOIN _gst  g  ON g.product_id  = ids.product_id
    LEFT JOIN _subs sb ON sb.product_id = ids.product_id;

  -- ══ Exceptions ══════════════════════════════════════════════
  -- Physical vs book, per location
  INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, location_id, reference, erp_value, other_value, difference, detail)
  SELECT v_tenant, run.id, 'PHYSICAL_VS_BOOK', 'PHYSICAL', ph.product_id, ph.location_id, to_char(ph.count_date, 'YYYY-MM-DD'),
         ph.book, ph.qty, ph.qty - ph.book,
         'Physical count on ' || to_char(ph.count_date, 'DD-Mon-YYYY') || ' is ' || ph.qty || ' against book stock ' || ph.book
    FROM _phys ph WHERE abs(ph.qty - ph.book) > tol;

  -- Accounting value: stock account 1020 vs stock sub-ledger at batch cost (whole company, all categories)
  SELECT SUM(balance) INTO v_gl FROM public.rpt_account_balances(p_to) WHERE account_code = '1020';
  v_sub := COALESCE((SELECT SUM(value) FROM _val), 0) + public.rpt_stock_in_transit(p_to);
  IF v_gl IS NOT NULL AND abs(v_gl - v_sub) > 1 THEN
    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, erp_value, other_value, difference, detail)
    VALUES (v_tenant, run.id, 'INVENTORY_VALUE_MISMATCH', 'ACCOUNTS', v_sub, v_gl, v_gl - v_sub,
            'Stock account 1020 is ' || v_gl || ' but stock on hand at batch cost (plus goods in transit) is ' || v_sub);
  END IF;

  -- GST registers vs stock movements
  INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, erp_value, other_value, difference, detail)
  SELECT v_tenant, run.id, 'GST_PURCHASE_VS_ERP_RECEIPT', 'GST', e.product_id, e.grn, COALESCE(g.purchase_qty, 0), COALESCE(g.purchase_qty, 0) - e.grn,
         'Goods received ' || e.grn || ' but posted purchase invoices bill ' || COALESCE(g.purchase_qty, 0)
         || ' (memo receipts awaiting the supplier''s invoice show up here)'
    FROM _erp e LEFT JOIN _gst g ON g.product_id = e.product_id
   WHERE abs(e.grn - COALESCE(g.purchase_qty, 0)) > tol;

  INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, erp_value, other_value, difference, detail)
  SELECT v_tenant, run.id, 'GST_SALES_VS_ERP_SALES', 'GST', l.product_id, l.erp_sales, l.gst_sales_qty, l.gst_sales_qty - l.erp_sales,
         'Stock issued on sales (net of returns) ' || l.erp_sales || ' but GST sales registers show ' || l.gst_sales_qty
    FROM agri_recon_lines l WHERE l.run_id = run.id AND abs(l.erp_sales - l.gst_sales_qty) > tol;

  -- iFMS
  IF st.id IS NULL THEN
    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, detail)
    VALUES (v_tenant, run.id, 'IFMS_STATEMENT_MISSING', 'IFMS',
            'No iFMS stock statement imported for ' || to_char(p_from, 'DD-Mon-YYYY') || ' to ' || to_char(p_to, 'DD-Mon-YYYY')
            || ': import the dealer stock report from the portal to compare');
  ELSE
    IF st.period_from <> p_from OR st.period_to <> p_to THEN
      INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, reference, detail)
      VALUES (v_tenant, run.id, 'IFMS_PERIOD_DIFFERS', 'IFMS', st.period_from || ' to ' || st.period_to,
              'The iFMS statement covers a different period, so opening, receipts and sales will not agree');
    END IF;
    IF v_dealer IS NOT NULL AND lower(btrim(v_dealer)) <> lower(btrim(st.fms_dealer_id)) THEN
      INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, reference, detail)
      VALUES (v_tenant, run.id, 'DEALER_ID_MISMATCH', 'IFMS', st.fms_dealer_id,
              'iFMS statement is for dealer ' || st.fms_dealer_id || ' but the company''s dealer ID is ' || v_dealer);
    END IF;

    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, reference, detail)
    SELECT v_tenant, run.id, x.map_status, 'IFMS', x.product_id,
           'line ' || x.line_no || COALESCE(' / ' || x.fms_product_code, '') || COALESCE(' / ' || x.warehouse_code, ''),
           COALESCE(x.note, x.map_status)
      FROM ifms_stock_lines x WHERE x.statement_id = st.id AND x.map_status <> 'OK';

    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, erp_value, other_value, difference, detail)
    SELECT v_tenant, run.id, t.typ, 'IFMS', l.product_id, t.erp, t.oth, t.oth - t.erp, t.txt
      FROM agri_recon_lines l
      CROSS JOIN LATERAL (VALUES
        ('OPENING_MISMATCH', l.erp_opening, l.ifms_opening, 'Opening stock: ERP ' || l.erp_opening || ', iFMS ' || l.ifms_opening),
        (CASE WHEN l.erp_receipts > l.ifms_receipts THEN 'ERP_RECEIPT_MISSING_IN_IFMS' ELSE 'IFMS_RECEIPT_MISSING_IN_ERP' END,
         l.erp_receipts, l.ifms_receipts, 'Receipts: ERP ' || l.erp_receipts || ', iFMS ' || l.ifms_receipts),
        (CASE WHEN l.erp_sales > l.ifms_sales THEN 'ERP_SALE_MISSING_IN_IFMS' ELSE 'IFMS_SALE_MISSING_IN_ERP' END,
         l.erp_sales, l.ifms_sales, 'Sales: ERP ' || l.erp_sales || ', iFMS ' || l.ifms_sales),
        ('CLOSING_MISMATCH', l.erp_closing, l.ifms_closing, 'Closing stock: ERP ' || l.erp_closing || ', iFMS ' || l.ifms_closing),
        ('GST_VS_IFMS_QTY', l.gst_sales_qty, l.ifms_sales, 'GST sales registers ' || l.gst_sales_qty || ', iFMS sales ' || l.ifms_sales)
      ) AS t(typ, erp, oth, txt)
     WHERE l.run_id = run.id AND l.ifms_closing IS NOT NULL AND t.oth IS NOT NULL AND abs(t.erp - t.oth) > tol;

    -- warehouse-level closing where the statement gives warehouses
    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, location_id, erp_value, other_value, difference, detail)
    SELECT v_tenant, run.id, 'WAREHOUSE_CLOSING_MISMATCH', 'IFMS', x.product_id, x.location_id, b.q, x.closing_qty, x.closing_qty - b.q,
           'Closing stock at this warehouse: ERP ' || b.q || ', iFMS ' || x.closing_qty
      FROM ifms_stock_lines x
      CROSS JOIN LATERAL (SELECT public.agri_book_qty(x.location_id, x.product_id, NULL, p_to) AS q) b
     WHERE x.statement_id = st.id AND x.map_status = 'OK' AND x.location_id IS NOT NULL AND abs(b.q - x.closing_qty) > tol;

    -- fertilizer the ERP holds or moved that the portal does not show
    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, erp_value, detail)
    SELECT v_tenant, run.id, 'PRODUCT_MISSING_IN_IFMS', 'IFMS', l.product_id, l.erp_closing,
           'Product has stock or movements in the ERP but no line in the iFMS statement (check its FMS product code)'
      FROM agri_recon_lines l
     WHERE l.run_id = run.id AND l.ifms_closing IS NULL
       AND (l.erp_closing <> 0 OR l.erp_receipts <> 0 OR l.erp_sales <> 0)
       AND NOT EXISTS (SELECT 1 FROM ifms_stock_lines x WHERE x.statement_id = st.id AND x.product_id = l.product_id);
  END IF;

  -- PoS / farmer sales
  IF fb.id IS NULL THEN
    IF EXISTS (SELECT 1 FROM _subs WHERE qty <> 0) THEN
      INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, detail)
      VALUES (v_tenant, run.id, 'POS_FILE_MISSING', 'POS',
              'Subsidised farmer sales were made in this period but no PoS transaction file covering it has been imported');
    END IF;
  ELSE
    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, reference, erp_value, other_value, difference, detail)
    SELECT v_tenant, run.id,
           CASE fl.match_status WHEN 'MISSING_IN_SYSTEM' THEN 'POS_SALE_MISSING_IN_ERP'
                                WHEN 'QTY_MISMATCH' THEN 'POS_QTY_MISMATCH'
                                WHEN 'SUBSIDY_MISMATCH' THEN 'POS_SUBSIDY_MISMATCH'
                                WHEN 'CANCELLED_IN_SYSTEM' THEN 'POS_LIVE_BUT_CANCELLED'
                                WHEN 'NOT_POSTED' THEN 'POS_SALE_NOT_POSTED'
                                ELSE 'POS_' || fl.match_status END,
           'POS', s.product_id, fl.pos_transaction_id, fl.system_qty, fl.qty, fl.qty - fl.system_qty,
           COALESCE(fl.note, fl.match_status)
      FROM fms_import_lines fl LEFT JOIN farmer_sales s ON s.id = fl.matched_sale_id
     WHERE fl.batch_id = fb.id AND fl.match_status NOT IN ('MATCHED');

    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, reference, erp_value, detail)
    SELECT v_tenant, run.id, 'ERP_SALE_MISSING_IN_POS', 'POS', s.product_id, m.sale_number, m.qty_sold,
           'Farmer sale ' || m.sale_number || ' (' || COALESCE(m.pos_transaction_id, 'no PoS id') || ') is not in the PoS file'
      FROM public.fms_import_missing_in_portal(fb.id) m JOIN farmer_sales s ON s.id = m.sale_id;

    INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, erp_value, other_value, difference, detail)
    SELECT v_tenant, run.id, 'SUBSIDY_QTY_MISMATCH', 'POS', l.product_id, l.erp_subsidised_qty, COALESCE(l.pos_qty, 0),
           COALESCE(l.pos_qty, 0) - l.erp_subsidised_qty,
           'Subsidised quantity sold: ERP ' || l.erp_subsidised_qty || ', PoS file ' || COALESCE(l.pos_qty, 0)
      FROM agri_recon_lines l
     WHERE l.run_id = run.id AND (l.pos_qty IS NOT NULL OR l.erp_subsidised_qty <> 0)
       AND abs(l.erp_subsidised_qty - COALESCE(l.pos_qty, 0)) > tol;
  END IF;

  -- farmer sales booked under a different dealer ID
  INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, reference, detail)
  SELECT v_tenant, run.id, 'DEALER_ID_MISMATCH', 'POS', s.product_id, s.sale_number,
         'Farmer sale ' || s.sale_number || ' carries dealer ID ' || COALESCE(s.fms_dealer_id, '(none)')
         || ' but the company''s dealer ID is ' || COALESCE(fb.fms_dealer_id, v_dealer)
    FROM farmer_sales s
   WHERE s.tenant_id = v_tenant AND s.organisation_id = p_organisation_id AND s.sale_date BETWEEN p_from AND p_to
     AND s.status::text IN ('POSTED', 'SUBSIDY_CLAIMED', 'SUBSIDY_RECEIVED')
     AND COALESCE(fb.fms_dealer_id, v_dealer) IS NOT NULL
     AND lower(btrim(COALESCE(s.fms_dealer_id, ''))) <> lower(btrim(COALESCE(fb.fms_dealer_id, v_dealer)));

  -- fertilizer sold to a dealer or retailer that has no iFMS ID (the portal acknowledgement needs it)
  INSERT INTO agri_recon_exceptions (tenant_id, run_id, exception_type, source, product_id, reference, detail)
  SELECT v_tenant, run.id, 'PARTY_IFMS_ID_MISSING', 'IFMS', MIN(l.product_id::text)::uuid, i.invoice_number,
         'Invoice ' || i.invoice_number || ' sold fertilizer to ' || pa.name || ', who has no iFMS dealer / retailer ID on file'
    FROM sales_invoices i
    JOIN sales_invoice_lines l ON l.invoice_id = i.id
    JOIN products p ON p.id = l.product_id AND p.category = 'FERTILIZER'
    JOIN parties pa ON pa.id = i.customer_id
   WHERE i.tenant_id = v_tenant AND i.organisation_id = p_organisation_id AND i.status::text = 'POSTED'
     AND i.invoice_date BETWEEN p_from AND p_to
     AND pa.fert_authorization::text IN ('WHOLESALER', 'RETAILER', 'WHOLESALE_RETAIL')
     AND COALESCE(btrim(pa.fms_retailer_id), '') = '' AND COALESCE(btrim(pa.fms_dealer_id), '') = ''
   GROUP BY i.id, i.invoice_number, pa.name;

  -- ── totals ──
  UPDATE agri_recon_lines l SET exception_count =
    (SELECT count(*) FROM agri_recon_exceptions x WHERE x.run_id = run.id AND x.product_id = l.product_id)
   WHERE l.run_id = run.id;
  UPDATE agri_recon_runs SET
    products_checked      = (SELECT count(*) FROM agri_recon_lines WHERE run_id = run.id),
    exceptions            = (SELECT count(*) FROM agri_recon_exceptions WHERE run_id = run.id),
    gl_stock_value        = v_gl,
    subledger_stock_value = v_sub
   WHERE id = run.id RETURNING * INTO run;

  DROP TABLE IF EXISTS _erp, _ifms, _pos, _gst, _subs, _phys, _val;
  RETURN run;
END $$;

CREATE OR REPLACE FUNCTION public.resolve_agri_exception(p_id uuid, p_status text, p_note text)
RETURNS agri_recon_exceptions
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r agri_recon_exceptions%ROWTYPE;
BEGIN
  PERFORM public.require_permission('fms', 'approve');
  IF p_status NOT IN ('RESOLVED', 'ACCEPTED') THEN RAISE EXCEPTION 'Status must be RESOLVED or ACCEPTED'; END IF;
  IF length(btrim(COALESCE(p_note, ''))) < 10 THEN RAISE EXCEPTION 'Write a note of at least 10 characters'; END IF;
  SELECT * INTO r FROM agri_recon_exceptions WHERE id = p_id AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Exception not found'; END IF;
  IF r.status <> 'OPEN' THEN RAISE EXCEPTION 'This exception is already %', r.status; END IF;
  UPDATE agri_recon_exceptions SET status = p_status, resolution_note = btrim(p_note), resolved_by = auth.uid(), resolved_at = now()
   WHERE id = p_id RETURNING * INTO r;
  RETURN r;
END $$;

-- ── Privileges: users read, the functions above are the only writers ──
REVOKE ALL ON agri_physical_counts, ifms_stock_statements, ifms_stock_lines,
              agri_recon_runs, agri_recon_lines, agri_recon_exceptions FROM anon, authenticated;
GRANT SELECT ON agri_physical_counts, ifms_stock_statements, ifms_stock_lines,
                agri_recon_runs, agri_recon_lines, agri_recon_exceptions TO authenticated;

REVOKE ALL ON FUNCTION public.record_physical_count(uuid,uuid,uuid,date,numeric,text),
                       public.import_ifms_stock(uuid,text,text,date,date,text,jsonb),
                       public.run_agri_reconciliation(uuid,date,date,uuid,uuid),
                       public.resolve_agri_exception(uuid,text,text),
                       public.agri_book_qty(uuid,uuid,uuid,date),
                       public.rpt_fert_ledger(date,date,boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_physical_count(uuid,uuid,uuid,date,numeric,text),
                          public.import_ifms_stock(uuid,text,text,date,date,text,jsonb),
                          public.run_agri_reconciliation(uuid,date,date,uuid,uuid),
                          public.resolve_agri_exception(uuid,text,text),
                          public.agri_book_qty(uuid,uuid,uuid,date),
                          public.rpt_fert_ledger(date,date,boolean) TO authenticated;

SELECT public.attach_readonly_guard();
