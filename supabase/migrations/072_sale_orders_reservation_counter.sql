-- ============================================================
-- 072: Sale order improvements (client fertilizer sale workflow, step 2)
--
--  1. Stock location per line on sales orders and tax invoices (NULL = the document's location). Full cases can
--     leave the wholesale godown and loose units the retail counter on one invoice. products.units_per_case gives
--     the case size (products.pack_size is the CONTENT of one unit, e.g. 45 kg per bag, and is left alone);
--     locations.is_retail_counter marks the counter.
--  2. Stock reservation against confirmed sales orders. confirm_sales_order / reserve_sales_order reserve what is
--     available (saleable stock at the line's location less other orders' reservations) and report shortages;
--     release_sales_order_reservation frees it; cancelling / closing an order frees it. Posting a sales invoice or
--     a farmer sale that would eat into stock reserved for OTHER orders is refused. Users cannot write the
--     reserved / invoiced quantities, nor move an order's status except to CANCELLED / CLOSED.
--  3. Posting an invoice against an order updates the order lines (invoiced qty, reservation used) and the order
--     status (PARTIALLY_INVOICED / FULLY_INVOICED). An invoice line linked to an order line must be the same
--     product, the order must be open and the quantity within what is still pending.
--  4. MFMS DD number (dispatch id from the MFMS portal) on the invoice: set_invoice_mfms_dd (also after posting;
--     a change needs a reason and is kept in mfms_dd_history); unique per company; vw_mfms_dd_pending lists posted
--     fertilizer invoices still without one.
--  5. Retail counter memo: a cash invoice (own number series, made by the app) to a walk-in buyer. No GSTIN, no
--     order, not from a C&F depot, and no FERTILIZER lines (subsidised fertilizer to farmers goes through Farmer
--     Sales with the PoS). Pending the client's answer on who buys at the counter.
-- ============================================================

-- ── 1. Columns ────────────────────────────────────────────────
ALTER TABLE products  ADD COLUMN IF NOT EXISTS units_per_case numeric(12,3);
DO $$ BEGIN
  ALTER TABLE products ADD CONSTRAINT products_units_per_case_pos CHECK (units_per_case IS NULL OR units_per_case > 0);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;

ALTER TABLE locations ADD COLUMN IF NOT EXISTS is_retail_counter boolean NOT NULL DEFAULT false;

ALTER TABLE sales_order_lines
  ADD COLUMN IF NOT EXISTS location_id  uuid REFERENCES locations(id),
  ADD COLUMN IF NOT EXISTS reserved_qty numeric(15,3) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS reserved_at  timestamptz;
DO $$ BEGIN
  ALTER TABLE sales_order_lines ADD CONSTRAINT so_reserved_within_pending
    CHECK (reserved_qty >= 0 AND reserved_qty <= ordered_qty - invoiced_qty - cancelled_qty);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE INDEX IF NOT EXISTS idx_sol_reserved ON sales_order_lines(product_id, location_id) WHERE reserved_qty > 0;

ALTER TABLE sales_invoice_lines ADD COLUMN IF NOT EXISTS location_id uuid REFERENCES locations(id);

ALTER TABLE sales_invoices
  ADD COLUMN IF NOT EXISTS is_counter_memo     boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS mfms_dd_number      text,
  ADD COLUMN IF NOT EXISTS mfms_dd_recorded_at timestamptz,
  ADD COLUMN IF NOT EXISTS mfms_dd_recorded_by uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS mfms_dd_history     jsonb NOT NULL DEFAULT '[]'::jsonb;
CREATE UNIQUE INDEX IF NOT EXISTS uq_si_mfms_dd ON sales_invoices(tenant_id, organisation_id, upper(mfms_dd_number))
  WHERE mfms_dd_number IS NOT NULL;

-- ── 2. Stock helpers ──────────────────────────────────────────
-- saleable stock: batches not on hold and not expired (stock without a batch counts)
CREATE OR REPLACE FUNCTION public._saleable_on_hand(p_org uuid, p_product uuid, p_location uuid)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(SUM(sb.balance_qty), 0)
    FROM stock_balance sb LEFT JOIN batch_register b ON b.id = sb.batch_id
   WHERE sb.organisation_id = p_org AND sb.product_id = p_product AND sb.location_id = p_location
     AND (b.id IS NULL OR (b.status::text NOT IN ('QUARANTINE', 'EXPIRED', 'RECALLED')
                           AND (b.expiry_date IS NULL OR b.expiry_date >= CURRENT_DATE)))
$$;

-- stock reserved by open orders at a location (optionally leaving one order out)
CREATE OR REPLACE FUNCTION public._so_reserved(p_org uuid, p_product uuid, p_location uuid, p_exclude_so uuid DEFAULT NULL)
RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(SUM(l.reserved_qty), 0)
    FROM sales_order_lines l JOIN sales_orders s ON s.id = l.so_id
   WHERE s.organisation_id = p_org AND l.product_id = p_product
     AND COALESCE(l.location_id, s.from_location) = p_location
     AND s.status::text IN ('CONFIRMED', 'PARTIALLY_INVOICED') AND NOT l.is_closed AND l.reserved_qty > 0
     AND (p_exclude_so IS NULL OR s.id <> p_exclude_so)
$$;
REVOKE ALL ON FUNCTION public._saleable_on_hand(uuid,uuid,uuid), public._so_reserved(uuid,uuid,uuid,uuid) FROM PUBLIC, anon, authenticated;

-- on hand / reserved / available per product and location (for the order and invoice screens)
CREATE OR REPLACE VIEW vw_stock_available WITH (security_invoker = true) AS
WITH onhand AS (
  SELECT sb.tenant_id, sb.organisation_id, sb.product_id, sb.location_id,
         SUM(sb.balance_qty) FILTER (WHERE b.id IS NULL OR (b.status::text NOT IN ('QUARANTINE', 'EXPIRED', 'RECALLED')
                                      AND (b.expiry_date IS NULL OR b.expiry_date >= CURRENT_DATE))) AS saleable_qty,
         SUM(sb.balance_qty) AS on_hand_qty
    FROM stock_balance sb LEFT JOIN batch_register b ON b.id = sb.batch_id
   GROUP BY 1, 2, 3, 4
), res AS (
  SELECT l.tenant_id, s.organisation_id, l.product_id, COALESCE(l.location_id, s.from_location) AS location_id,
         SUM(l.reserved_qty) AS reserved_qty
    FROM sales_order_lines l JOIN sales_orders s ON s.id = l.so_id
   WHERE s.status::text IN ('CONFIRMED', 'PARTIALLY_INVOICED') AND NOT l.is_closed AND l.reserved_qty > 0
   GROUP BY 1, 2, 3, 4
)
SELECT COALESCE(o.tenant_id, r.tenant_id) AS tenant_id, COALESCE(o.organisation_id, r.organisation_id) AS organisation_id,
       COALESCE(o.product_id, r.product_id) AS product_id, COALESCE(o.location_id, r.location_id) AS location_id,
       COALESCE(o.on_hand_qty, 0) AS on_hand_qty, COALESCE(o.saleable_qty, 0) AS saleable_qty,
       COALESCE(r.reserved_qty, 0) AS reserved_qty,
       COALESCE(o.saleable_qty, 0) - COALESCE(r.reserved_qty, 0) AS available_qty
  FROM onhand o FULL JOIN res r
    ON r.tenant_id = o.tenant_id AND r.organisation_id = o.organisation_id
   AND r.product_id = o.product_id AND r.location_id = o.location_id;
GRANT SELECT ON vw_stock_available TO authenticated;

-- ── 3. Order guards: reserved / invoiced quantities and status are kept by the system ──
CREATE OR REPLACE FUNCTION public._so_internal() RETURNS boolean LANGUAGE sql STABLE AS $$
  SELECT COALESCE(current_setting('fl.so_internal', true), '') = 'on'
$$;

CREATE OR REPLACE FUNCTION public.trg_so_line_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE v_status text;
BEGIN
  IF public._so_internal() OR auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.reserved_qty <> 0 OR NEW.invoiced_qty <> 0 OR NEW.delivered_qty <> 0 OR NEW.cancelled_qty <> 0 THEN
      RAISE EXCEPTION 'Reserved / invoiced quantities on an order line are kept by the system';
    END IF;
    SELECT status::text INTO v_status FROM sales_orders WHERE id = NEW.so_id;
    IF v_status IS DISTINCT FROM 'DRAFT' THEN RAISE EXCEPTION 'Lines can be added only to a DRAFT order'; END IF;
    RETURN NEW;
  END IF;
  IF NEW.reserved_qty IS DISTINCT FROM OLD.reserved_qty OR NEW.reserved_at IS DISTINCT FROM OLD.reserved_at
     OR NEW.invoiced_qty IS DISTINCT FROM OLD.invoiced_qty OR NEW.delivered_qty IS DISTINCT FROM OLD.delivered_qty
     OR NEW.cancelled_qty IS DISTINCT FROM OLD.cancelled_qty THEN
    RAISE EXCEPTION 'Reserved / invoiced quantities on an order line are kept by the system';
  END IF;
  SELECT status::text INTO v_status FROM sales_orders WHERE id = NEW.so_id;
  IF v_status <> 'DRAFT' AND (NEW.product_id IS DISTINCT FROM OLD.product_id OR NEW.ordered_qty IS DISTINCT FROM OLD.ordered_qty
       OR NEW.location_id IS DISTINCT FROM OLD.location_id OR NEW.unit_price IS DISTINCT FROM OLD.unit_price
       OR NEW.so_id IS DISTINCT FROM OLD.so_id OR NEW.is_closed IS DISTINCT FROM OLD.is_closed) THEN
    RAISE EXCEPTION 'Order lines can be changed only while the order is DRAFT';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_so_line_guard ON sales_order_lines;
CREATE TRIGGER b_so_line_guard BEFORE INSERT OR UPDATE ON sales_order_lines
  FOR EACH ROW EXECUTE FUNCTION public.trg_so_line_guard();

CREATE OR REPLACE FUNCTION public.trg_so_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF public._so_internal() OR auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.status::text <> 'DRAFT' THEN RAISE EXCEPTION 'A new order starts as DRAFT'; END IF;
    RETURN NEW;
  END IF;
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    IF OLD.status::text IN ('CANCELLED', 'CLOSED', 'FULLY_INVOICED') THEN
      RAISE EXCEPTION 'Order % is % and cannot change', OLD.order_number, OLD.status;
    END IF;
    IF NEW.status::text NOT IN ('CANCELLED', 'CLOSED') THEN
      RAISE EXCEPTION 'Confirm an order with confirm_sales_order; invoicing moves it on by itself';
    END IF;
    IF NEW.status::text = 'CANCELLED' AND EXISTS (SELECT 1 FROM sales_order_lines WHERE so_id = OLD.id AND invoiced_qty > 0) THEN
      RAISE EXCEPTION 'Order % is partly invoiced: close it instead of cancelling', OLD.order_number;
    END IF;
  END IF;
  IF OLD.status::text <> 'DRAFT' AND (NEW.from_location IS DISTINCT FROM OLD.from_location
       OR NEW.customer_id IS DISTINCT FROM OLD.customer_id OR NEW.organisation_id IS DISTINCT FROM OLD.organisation_id) THEN
    RAISE EXCEPTION 'The customer and location of a confirmed order cannot change';
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_so_guard ON sales_orders;
CREATE TRIGGER b_so_guard BEFORE INSERT OR UPDATE ON sales_orders
  FOR EACH ROW EXECUTE FUNCTION public.trg_so_guard();

-- a cancelled / closed order frees its reservation
CREATE OR REPLACE FUNCTION public.trg_so_release_on_close()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status::text IN ('CANCELLED', 'CLOSED', 'FULLY_INVOICED') AND OLD.status IS DISTINCT FROM NEW.status THEN
    PERFORM set_config('fl.so_internal', 'on', true);
    UPDATE sales_order_lines SET reserved_qty = 0, reserved_at = NULL WHERE so_id = NEW.id AND reserved_qty <> 0;
    PERFORM set_config('fl.so_internal', 'off', true);
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.trg_so_release_on_close() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS z_so_release_on_close ON sales_orders;
CREATE TRIGGER z_so_release_on_close AFTER UPDATE OF status ON sales_orders
  FOR EACH ROW EXECUTE FUNCTION public.trg_so_release_on_close();

-- ── 4. Confirm / reserve / release ────────────────────────────
-- Reserves, line by line, the pending quantity or as much of it as is available. Returns
-- {"order_number", "fully_reserved", "lines": [{line_no, product, location, pending, reserved, short}]}.
CREATE OR REPLACE FUNCTION public.reserve_sales_order(p_so uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  so   sales_orders%ROWTYPE;
  r    record;
  v_loc uuid;
  v_avail numeric;
  v_res numeric;
  v_out jsonb := '[]'::jsonb;
  v_full boolean := true;
BEGIN
  PERFORM public.require_permission('sales', 'create');
  SELECT * INTO so FROM sales_orders WHERE id = p_so AND tenant_id = v_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sales order not found'; END IF;
  IF so.status::text NOT IN ('CONFIRMED', 'PARTIALLY_INVOICED') THEN
    RAISE EXCEPTION 'Order % is %: only a confirmed order holds stock', so.order_number, so.status;
  END IF;

  PERFORM set_config('fl.so_internal', 'on', true);
  FOR r IN
    SELECT l.*, p.name AS product_name
      FROM sales_order_lines l JOIN products p ON p.id = l.product_id
     WHERE l.so_id = p_so AND NOT l.is_closed ORDER BY l.product_id, l.line_no
  LOOP
    v_loc := COALESCE(r.location_id, so.from_location);
    IF r.pending_qty <= 0 THEN
      UPDATE sales_order_lines SET reserved_qty = 0, reserved_at = NULL WHERE id = r.id AND reserved_qty <> 0;
      CONTINUE;
    END IF;
    IF v_loc IS NULL THEN
      RAISE EXCEPTION 'Line % (%): choose the location the stock is to be held at', r.line_no, r.product_name;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || v_tenant::text || ':' || r.product_id::text, 0));
    -- this line's own reservation is recomputed from scratch
    v_avail := public._saleable_on_hand(so.organisation_id, r.product_id, v_loc)
             - public._so_reserved(so.organisation_id, r.product_id, v_loc, NULL) + r.reserved_qty;
    v_res := GREATEST(0, LEAST(r.pending_qty, v_avail));
    UPDATE sales_order_lines SET reserved_qty = v_res, reserved_at = CASE WHEN v_res > 0 THEN now() END WHERE id = r.id;
    IF v_res < r.pending_qty THEN v_full := false; END IF;
    v_out := v_out || jsonb_build_object('line_no', r.line_no, 'product', r.product_name,
               'location', (SELECT name FROM locations WHERE id = v_loc),
               'pending', r.pending_qty, 'reserved', v_res, 'short', r.pending_qty - v_res);
  END LOOP;
  PERFORM set_config('fl.so_internal', 'off', true);
  RETURN jsonb_build_object('order_number', so.order_number, 'fully_reserved', v_full, 'lines', v_out);
END $$;

CREATE OR REPLACE FUNCTION public.confirm_sales_order(p_so uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  so sales_orders%ROWTYPE;
  bad record;
BEGIN
  PERFORM public.require_permission('sales', 'create');
  SELECT * INTO so FROM sales_orders WHERE id = p_so AND tenant_id = v_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Sales order not found'; END IF;
  IF so.status::text <> 'DRAFT' THEN RAISE EXCEPTION 'Order % is already %', so.order_number, so.status; END IF;
  IF NOT EXISTS (SELECT 1 FROM sales_order_lines WHERE so_id = p_so) THEN RAISE EXCEPTION 'The order has no lines'; END IF;
  SELECT l.line_no, lo.name, lo.location_type::text AS t, (lo.organisation_id = so.organisation_id) AS same_org INTO bad
    FROM sales_order_lines l JOIN locations lo ON lo.id = COALESCE(l.location_id, so.from_location)
   WHERE l.so_id = p_so
     AND (lo.organisation_id <> so.organisation_id OR lo.location_type::text IN ('DAMAGED', 'EXPIRED', 'QUARANTINE', 'IN_TRANSIT'))
   LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'Line %: stock cannot be sold from "%"', bad.line_no, bad.name;
  END IF;
  PERFORM set_config('fl.so_internal', 'on', true);
  UPDATE sales_orders SET status = 'CONFIRMED', updated_by = auth.uid(), updated_at = now() WHERE id = p_so;
  PERFORM set_config('fl.so_internal', 'off', true);
  RETURN public.reserve_sales_order(p_so);
END $$;

CREATE OR REPLACE FUNCTION public.release_sales_order_reservation(p_so uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  PERFORM public.require_permission('sales', 'create');
  IF NOT EXISTS (SELECT 1 FROM sales_orders WHERE id = p_so AND tenant_id = public.get_tenant_id()) THEN
    RAISE EXCEPTION 'Sales order not found';
  END IF;
  PERFORM set_config('fl.so_internal', 'on', true);
  UPDATE sales_order_lines SET reserved_qty = 0, reserved_at = NULL WHERE so_id = p_so AND reserved_qty <> 0;
  PERFORM set_config('fl.so_internal', 'off', true);
END $$;

REVOKE ALL ON FUNCTION public.reserve_sales_order(uuid), public.confirm_sales_order(uuid),
  public.release_sales_order_reservation(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reserve_sales_order(uuid), public.confirm_sales_order(uuid),
  public.release_sales_order_reservation(uuid) TO authenticated;

-- ── 5. Rules checked before an invoice posts ──────────────────
CREATE OR REPLACE FUNCTION public.require_sales_doc_rules(p_invoice_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv  sales_invoices%ROWTYPE;
  hl   locations%ROWTYPE;
  so   sales_orders%ROWTYPE;
  r    record;
  v_hcf boolean;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RETURN; END IF;   -- post_sales_invoice reports it
  SELECT * INTO hl FROM locations WHERE id = inv.from_location;
  v_hcf := FOUND AND public.is_cf_location_type(hl.location_type::text, hl.ownership::text);

  -- per-line stock locations
  FOR r IN
    SELECT l.line_no, lo.* FROM sales_invoice_lines l JOIN locations lo ON lo.id = l.location_id
     WHERE l.invoice_id = p_invoice_id AND l.location_id IS NOT NULL AND l.location_id IS DISTINCT FROM inv.from_location
  LOOP
    IF r.tenant_id <> inv.tenant_id OR r.organisation_id <> inv.organisation_id THEN
      RAISE EXCEPTION 'Line %: location not found', r.line_no;
    END IF;
    IF r.location_type::text IN ('DAMAGED', 'EXPIRED', 'QUARANTINE', 'IN_TRANSIT') THEN
      RAISE EXCEPTION 'Line %: stock cannot be sold from "%" (%)', r.line_no, r.name, r.location_type;
    END IF;
    IF v_hcf THEN
      RAISE EXCEPTION 'A direct dispatch from a C&F depot takes every line from the depot (line % is from "%")', r.line_no, r.name;
    END IF;
    IF public.is_cf_location_type(r.location_type::text, r.ownership::text) THEN
      RAISE EXCEPTION 'Line % is from the C&F depot "%": make it a separate invoice dispatched from the depot', r.line_no, r.name;
    END IF;
  END LOOP;

  -- retail counter memo
  IF inv.is_counter_memo THEN
    IF inv.sale_type::text <> 'CASH' THEN RAISE EXCEPTION 'A counter memo is a cash sale'; END IF;
    IF NULLIF(btrim(inv.customer_gstin), '') IS NOT NULL THEN
      RAISE EXCEPTION 'A buyer with a GSTIN gets a tax invoice, not a counter memo';
    END IF;
    IF inv.so_id IS NOT NULL THEN RAISE EXCEPTION 'A counter memo is not made against a sales order'; END IF;
    IF v_hcf THEN RAISE EXCEPTION 'A counter memo cannot be dispatched from a C&F depot'; END IF;
    IF EXISTS (SELECT 1 FROM sales_invoice_lines l JOIN products p ON p.id = l.product_id
                WHERE l.invoice_id = p_invoice_id AND p.category::text = 'FERTILIZER') THEN
      RAISE EXCEPTION 'Fertilizer is not sold on a counter memo: sell it to the farmer through Farmer Sales (PoS)';
    END IF;
  END IF;

  -- against a sales order
  IF inv.so_id IS NOT NULL THEN
    SELECT * INTO so FROM sales_orders WHERE id = inv.so_id AND tenant_id = inv.tenant_id;
    IF NOT FOUND OR so.organisation_id <> inv.organisation_id THEN RAISE EXCEPTION 'Sales order not found'; END IF;
    IF so.status::text NOT IN ('CONFIRMED', 'PARTIALLY_INVOICED') THEN
      RAISE EXCEPTION 'Sales order % is %: it cannot be invoiced', so.order_number, so.status;
    END IF;
    IF so.customer_id IS NOT NULL AND so.customer_id IS DISTINCT FROM inv.customer_id THEN
      RAISE EXCEPTION 'The invoice is for a different customer than sales order %', so.order_number;
    END IF;
  END IF;
  FOR r IN
    SELECT l.so_line_id, SUM(l.qty) AS qty, min(l.line_no) AS line_no, bool_and(l.product_id = ol.product_id) AS same_product,
           min(ol.so_id::text)::uuid AS so_id, min(ol.pending_qty) AS pending, bool_or(ol.is_closed) AS closed
      FROM sales_invoice_lines l JOIN sales_order_lines ol ON ol.id = l.so_line_id
     WHERE l.invoice_id = p_invoice_id AND l.so_line_id IS NOT NULL
     GROUP BY l.so_line_id
  LOOP
    IF inv.so_id IS NULL OR r.so_id <> inv.so_id THEN
      RAISE EXCEPTION 'Line % is linked to a line of another sales order', r.line_no;
    END IF;
    IF NOT r.same_product THEN RAISE EXCEPTION 'Line % is a different product from its order line', r.line_no; END IF;
    IF r.closed THEN RAISE EXCEPTION 'Line %: its order line is closed', r.line_no; END IF;
    IF r.qty > r.pending THEN
      RAISE EXCEPTION 'Line %: % is more than the % still pending on the order', r.line_no, r.qty, r.pending;
    END IF;
  END LOOP;
  IF EXISTS (SELECT 1 FROM sales_invoice_lines l LEFT JOIN sales_order_lines ol ON ol.id = l.so_line_id
              WHERE l.invoice_id = p_invoice_id AND l.so_line_id IS NOT NULL AND ol.id IS NULL) THEN
    RAISE EXCEPTION 'An invoice line refers to an unknown order line';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.require_sales_doc_rules(uuid) FROM PUBLIC, anon, authenticated;

-- post_sales_invoice: take stock from each line's location, and check the rules above first
DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);
  IF def LIKE '%require_sales_doc_rules%' THEN RETURN; END IF;
  newdef := def;
  -- right after the permission check, so a counter-memo / order / location problem is reported before eligibility
  newdef := regexp_replace(newdef, '(PERFORM public\.require_permission\(''sales'', ''post''\);)(\r?\n)',
                           E'\\1\\2  PERFORM public.require_sales_doc_rules(p_invoice_id);\\2');
  newdef := replace(newdef,
    'SELECT l.product_id, l.batch_id, SUM(l.qty + COALESCE(l.free_qty,0)) AS need,',
    'SELECT l.product_id, l.batch_id, COALESCE(l.location_id, v_inv.from_location) AS loc, SUM(l.qty + COALESCE(l.free_qty,0)) AS need,');
  newdef := replace(newdef,
    'GROUP BY l.product_id, l.batch_id, p.batch_required, p.name',
    'GROUP BY l.product_id, l.batch_id, COALESCE(l.location_id, v_inv.from_location), p.batch_required, p.name');
  newdef := replace(newdef,
    'AND product_id = r.product_id AND location_id = v_inv.from_location',
    'AND product_id = r.product_id AND location_id = r.loc');
  newdef := replace(newdef,
    'v_inv.from_location, v_inv.customer_id, l.qty + COALESCE(l.free_qty,0)',
    'COALESCE(l.location_id, v_inv.from_location), v_inv.customer_id, l.qty + COALESCE(l.free_qty,0)');
  IF newdef NOT LIKE '%require_sales_doc_rules%'
     OR newdef NOT LIKE '%AS loc, SUM(l.qty%'
     OR newdef NOT LIKE '%location_id = r.loc%'
     OR newdef NOT LIKE '%COALESCE(l.location_id, v_inv.from_location), v_inv.customer_id%' THEN
    RAISE EXCEPTION 'Could not place the per-line location changes in post_sales_invoice';
  END IF;
  EXECUTE newdef;
END $$;

-- ── 6. After the stock has left: order lines, and reserved stock of other orders ──
-- refuses a sale that leaves less saleable stock at a location than is reserved there (or makes a shortage worse)
CREATE OR REPLACE FUNCTION public._check_reservation_after_sale(p_org uuid, p_product uuid, p_location uuid,
                                                                p_qty_out numeric, p_reserved_before numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_left numeric := public._saleable_on_hand(p_org, p_product, p_location);
  v_res  numeric := public._so_reserved(p_org, p_product, p_location, NULL);
BEGIN
  IF v_res > v_left AND (v_res - v_left) > GREATEST(0, p_reserved_before - (v_left + p_qty_out)) THEN
    RAISE EXCEPTION 'Stock of "%" at "%" is reserved for sales orders: % reserved, % would be left. Invoice it against its order, or release the reservation first.',
      (SELECT name FROM products WHERE id = p_product), (SELECT name FROM locations WHERE id = p_location), v_res, v_left;
  END IF;
END $$;
REVOKE ALL ON FUNCTION public._check_reservation_after_sale(uuid,uuid,uuid,numeric,numeric) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.trg_si_after_post()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r record;
  v_before jsonb := '{}'::jsonb;
  v_key text;
BEGIN
  -- reservations before this invoice used its order's share
  FOR r IN SELECT DISTINCT l.product_id, COALESCE(l.location_id, NEW.from_location) AS loc
             FROM sales_invoice_lines l WHERE l.invoice_id = NEW.id LOOP
    v_before := v_before || jsonb_build_object(r.product_id::text || '/' || r.loc::text,
                                               public._so_reserved(NEW.organisation_id, r.product_id, r.loc, NULL));
  END LOOP;

  IF NEW.so_id IS NOT NULL THEN
    PERFORM set_config('fl.so_internal', 'on', true);
    FOR r IN SELECT l.so_line_id, SUM(l.qty) AS q FROM sales_invoice_lines l
              WHERE l.invoice_id = NEW.id AND l.so_line_id IS NOT NULL GROUP BY l.so_line_id LOOP
      UPDATE sales_order_lines SET
        invoiced_qty = invoiced_qty + r.q,
        reserved_qty = GREATEST(0, LEAST(reserved_qty - r.q, ordered_qty - invoiced_qty - r.q - cancelled_qty))
       WHERE id = r.so_line_id;
    END LOOP;
    UPDATE sales_orders s SET
      status = CASE WHEN NOT EXISTS (SELECT 1 FROM sales_order_lines l WHERE l.so_id = s.id AND NOT l.is_closed AND l.pending_qty > 0)
                    THEN 'FULLY_INVOICED' ELSE 'PARTIALLY_INVOICED' END::sales_order_status,
      updated_at = now()
     WHERE s.id = NEW.so_id;
    PERFORM set_config('fl.so_internal', 'off', true);
  END IF;

  FOR r IN SELECT l.product_id, COALESCE(l.location_id, NEW.from_location) AS loc, SUM(l.qty + COALESCE(l.free_qty, 0)) AS q
             FROM sales_invoice_lines l WHERE l.invoice_id = NEW.id GROUP BY 1, 2 LOOP
    v_key := r.product_id::text || '/' || r.loc::text;
    PERFORM public._check_reservation_after_sale(NEW.organisation_id, r.product_id, r.loc, r.q, (v_before ->> v_key)::numeric);
  END LOOP;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.trg_si_after_post() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS z_si_after_post ON sales_invoices;
CREATE TRIGGER z_si_after_post AFTER UPDATE OF status ON sales_invoices
  FOR EACH ROW WHEN (OLD.status::text = 'DRAFT' AND NEW.status::text = 'POSTED')
  EXECUTE FUNCTION public.trg_si_after_post();

CREATE OR REPLACE FUNCTION public.trg_fs_after_post()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.sale_at_location IS NOT NULL THEN
    PERFORM public._check_reservation_after_sale(NEW.organisation_id, NEW.product_id, NEW.sale_at_location, NEW.qty_sold,
              public._so_reserved(NEW.organisation_id, NEW.product_id, NEW.sale_at_location, NULL));
  END IF;
  RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.trg_fs_after_post() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS z_fs_after_post ON farmer_sales;
CREATE TRIGGER z_fs_after_post AFTER UPDATE OF status ON farmer_sales
  FOR EACH ROW WHEN (OLD.status::text = 'DRAFT' AND NEW.status::text = 'POSTED')
  EXECUTE FUNCTION public.trg_fs_after_post();

-- ── 7. MFMS DD number ─────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.set_invoice_mfms_dd(p_invoice uuid, p_dd text, p_reason text DEFAULT NULL)
RETURNS sales_invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv sales_invoices%ROWTYPE;
  v_dd text := upper(btrim(COALESCE(p_dd, '')));
BEGIN
  PERFORM public.require_permission('sales', 'create');
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status::text NOT IN ('DRAFT', 'POSTED') THEN RAISE EXCEPTION 'Invoice % is %', inv.invoice_number, inv.status; END IF;
  IF v_dd !~ '^[A-Z0-9][A-Z0-9/-]{3,29}$' THEN
    RAISE EXCEPTION 'MFMS DD number: 4-30 letters / digits (/ and - allowed)';
  END IF;
  IF inv.mfms_dd_number IS NOT NULL THEN
    IF upper(inv.mfms_dd_number) = v_dd THEN RETURN inv; END IF;
    IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN
      RAISE EXCEPTION 'Invoice % already has MFMS DD number %: give the reason for changing it', inv.invoice_number, inv.mfms_dd_number;
    END IF;
  END IF;
  UPDATE sales_invoices SET
    mfms_dd_history = mfms_dd_history || CASE WHEN inv.mfms_dd_number IS NULL THEN '[]'::jsonb ELSE
      jsonb_build_array(jsonb_build_object('old', inv.mfms_dd_number, 'new', v_dd, 'reason', btrim(p_reason),
                                           'by', auth.uid(), 'at', now())) END,
    mfms_dd_number = v_dd, mfms_dd_recorded_at = now(), mfms_dd_recorded_by = auth.uid()
   WHERE id = p_invoice RETURNING * INTO inv;
  RETURN inv;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'MFMS DD number % is already on another invoice', v_dd;
END $$;
REVOKE ALL ON FUNCTION public.set_invoice_mfms_dd(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_invoice_mfms_dd(uuid, text, text) TO authenticated;

-- posted fertilizer invoices (not counter memos) without a DD number yet
CREATE OR REPLACE VIEW vw_mfms_dd_pending WITH (security_invoker = true) AS
SELECT si.id, si.tenant_id, si.organisation_id, si.invoice_number, si.invoice_date,
       si.customer_id, COALESCE(pa.display_name, pa.name, si.customer_name) AS customer_name, si.net_receivable,
       (CURRENT_DATE - si.invoice_date) AS days_pending,
       (SELECT SUM(l.qty) FROM sales_invoice_lines l JOIN products p ON p.id = l.product_id
         WHERE l.invoice_id = si.id AND p.category::text = 'FERTILIZER') AS fertilizer_qty
  FROM sales_invoices si LEFT JOIN parties pa ON pa.id = si.customer_id
 WHERE si.status::text = 'POSTED' AND NOT si.is_counter_memo AND si.mfms_dd_number IS NULL
   AND EXISTS (SELECT 1 FROM sales_invoice_lines l JOIN products p ON p.id = l.product_id
                WHERE l.invoice_id = si.id AND p.category::text = 'FERTILIZER');
GRANT SELECT ON vw_mfms_dd_pending TO authenticated;
