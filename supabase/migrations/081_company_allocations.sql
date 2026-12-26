-- ============================================================
-- Migration 081: company allocation - fertilizer lifted from the company's rail-rack point or godown (client's "Case 2")
--
-- 1. company_allocations / _lines: what a company has allotted to us. Raised by SUPER_ADMIN, BRANCH_ADMIN, ACCOUNTANT,
--    STOCK_MANAGER; an admin approves it (an admin's own entry is approved at once). It is not stock until it is lifted.
-- 2. company_allocation_orders: quantity set aside for a line of a confirmed sales order that is short of stock.
-- 3. record_company_lifting: goods taken by lorry. Books them in as a memo receipt (047: stock at cost, liability 2005,
--    invoice pending) and reserves them for the linked orders. A lifting never exceeds what is allotted and never moves
--    stock in any other way. The company's invoice is matched on the memo (settle_memo_with_invoice), its MFMS reference
--    is kept on the lifting; until both are there the lifting is in the pending documents.
-- 4. A cancelled / closed / fully invoiced order gives back what was set aside for it.
-- 5. Morning checklist: ORDERS_SHORT, ALLOCATIONS_TO_APPROVE, ALLOCATIONS_TO_LIFT, COMPANY_DOCS.
-- ============================================================

CREATE TABLE IF NOT EXISTS public.company_allocations (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id   uuid NOT NULL REFERENCES public.organisations(id),
  allocation_number text NOT NULL,                       -- ALC/26-27/00001
  supplier_id       uuid NOT NULL REFERENCES public.parties(id),
  company_ref       text NOT NULL CHECK (btrim(company_ref) <> ''),      -- the company's allotment / release order number
  allocation_date   date NOT NULL,
  valid_until       date,
  source_type       text NOT NULL CHECK (source_type IN ('RAIL_RACK', 'COMPANY_GODOWN')),
  source_name       text NOT NULL CHECK (btrim(source_name) <> ''),
  note              text,
  version           integer NOT NULL DEFAULT 1,          -- goes up with every correction: an outdated version cannot be approved
  status            text NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'APPROVED', 'REJECTED', 'CANCELLED', 'CLOSED')),
  decided_by        uuid REFERENCES auth.users(id),
  decided_at        timestamptz,
  decision_note     text,
  closed_by         uuid REFERENCES auth.users(id),
  closed_at         timestamptz,
  close_reason      text,
  created_by        uuid REFERENCES auth.users(id),
  created_at        timestamptz NOT NULL DEFAULT now(),
  updated_at        timestamptz NOT NULL DEFAULT now(),
  CHECK (valid_until >= allocation_date),
  UNIQUE (tenant_id, organisation_id, allocation_number)
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_company_allocation_ref ON public.company_allocations (organisation_id, supplier_id, upper(btrim(company_ref)))
  WHERE status NOT IN ('REJECTED', 'CANCELLED');

CREATE TABLE IF NOT EXISTS public.company_allocation_lines (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  allocation_id   uuid NOT NULL REFERENCES public.company_allocations(id) ON DELETE CASCADE,
  line_no         smallint NOT NULL,
  product_id      uuid NOT NULL REFERENCES public.products(id),
  unit_of_measure text NOT NULL,
  qty             numeric(15,3) NOT NULL CHECK (qty > 0),
  rate            numeric(15,4) CHECK (rate >= 0),       -- expected cost without GST
  lifted_qty      numeric(15,3) NOT NULL DEFAULT 0,
  CHECK (lifted_qty BETWEEN 0 AND qty),
  UNIQUE (allocation_id, line_no),
  UNIQUE (allocation_id, product_id)
);

CREATE TABLE IF NOT EXISTS public.company_allocation_orders (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id    uuid NOT NULL REFERENCES public.organisations(id),
  allocation_line_id uuid NOT NULL REFERENCES public.company_allocation_lines(id) ON DELETE CASCADE,
  so_line_id         uuid NOT NULL REFERENCES public.sales_order_lines(id) ON DELETE CASCADE,
  qty                numeric(15,3) NOT NULL CHECK (qty > 0),
  lifted_qty         numeric(15,3) NOT NULL DEFAULT 0,
  created_by         uuid REFERENCES auth.users(id),
  created_at         timestamptz NOT NULL DEFAULT now(),
  CHECK (lifted_qty BETWEEN 0 AND qty),
  UNIQUE (allocation_line_id, so_line_id)
);
CREATE INDEX IF NOT EXISTS idx_cao_so_line ON public.company_allocation_orders (so_line_id);

CREATE TABLE IF NOT EXISTS public.company_liftings (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  allocation_id   uuid NOT NULL REFERENCES public.company_allocations(id),
  lift_date       date NOT NULL,
  location_id     uuid NOT NULL REFERENCES public.locations(id),
  dispatch_ref    text NOT NULL,                         -- company challan / railway receipt / delivery order number
  vehicle_number  text NOT NULL,
  transporter_id  uuid REFERENCES public.transporters(id),
  memo_id         uuid NOT NULL REFERENCES public.memo_purchases(id),
  mfms_ref        text,                                  -- the company's MFMS dispatch reference
  mfms_ref_at     timestamptz,
  mfms_ref_by     uuid REFERENCES auth.users(id),
  mfms_history    jsonb NOT NULL DEFAULT '[]'::jsonb,
  created_by      uuid REFERENCES auth.users(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (memo_id)
);
CREATE INDEX IF NOT EXISTS idx_company_liftings_alloc ON public.company_liftings (allocation_id);

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['company_allocations', 'company_allocation_lines', 'company_allocation_orders', 'company_liftings'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS ca_tenant_read ON public.%I', t);
    EXECUTE format('CREATE POLICY ca_tenant_read ON public.%I FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id())', t);
  END LOOP;
END $$;

-- fertilizer still to be found for confirmed orders: neither reserved from stock nor set aside on an allocation
CREATE OR REPLACE VIEW public.vw_orders_short WITH (security_invoker = true) AS
SELECT * FROM (
  SELECT l.id AS so_line_id, l.tenant_id, s.organisation_id, s.id AS so_id, s.order_number, s.order_date, s.customer_id, l.product_id,
         l.unit_of_measure::text AS unit_of_measure, l.pending_qty, l.reserved_qty, COALESCE(o.waiting, 0) AS allocated_qty,
         GREATEST(l.pending_qty - l.reserved_qty - COALESCE(o.waiting, 0), 0) AS short_qty,
         COALESCE(l.location_id, s.from_location) AS location_id
    FROM sales_order_lines l
    JOIN sales_orders s ON s.id = l.so_id
    JOIN products p ON p.id = l.product_id AND p.category::text = 'FERTILIZER'
    LEFT JOIN LATERAL (SELECT sum(x.qty - x.lifted_qty) AS waiting FROM company_allocation_orders x WHERE x.so_line_id = l.id) o ON true
   WHERE s.status::text IN ('CONFIRMED', 'PARTIALLY_INVOICED') AND NOT l.is_closed) q
 WHERE short_qty > 0;

-- one row per lifting with the company papers still missing
CREATE OR REPLACE VIEW public.vw_company_docs_pending WITH (security_invoker = true) AS
SELECT * FROM (
  SELECT f.id AS lifting_id, f.tenant_id, f.organisation_id, f.allocation_id, f.lift_date, f.memo_id,
         EXISTS (SELECT 1 FROM memo_purchase_lines m WHERE m.memo_id = f.memo_id AND m.pending_units > 0) AS invoice_pending,
         f.mfms_ref IS NULL AND EXISTS (SELECT 1 FROM memo_purchase_lines m JOIN products p ON p.id = m.product_id
                                         WHERE m.memo_id = f.memo_id AND p.category::text = 'FERTILIZER' AND m.total_units > m.returned_units) AS mfms_pending
    FROM company_liftings f) q
 WHERE invoice_pending OR mfms_pending;
REVOKE ALL ON public.vw_orders_short, public.vw_company_docs_pending FROM anon, authenticated;
GRANT SELECT ON public.vw_orders_short, public.vw_company_docs_pending TO authenticated;

-- ─── 1. the allocation ────────────────────────────────────────
CREATE OR REPLACE FUNCTION public._require_allocation_role()
RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF public._my_org() IS NULL OR NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN', 'ACCOUNTANT', 'STOCK_MANAGER']) THEN
    RAISE EXCEPTION 'Only an admin, accountant or stock manager can do this' USING ERRCODE = '42501';
  END IF;
END $$;

-- the caller's own allocation, locked
CREATE OR REPLACE FUNCTION public._lock_allocation(p_id uuid)
RETURNS company_allocations LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a company_allocations%ROWTYPE;
BEGIN
  SELECT * INTO a FROM company_allocations WHERE id = p_id AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Allocation not found'; END IF;
  RETURN a;
END $$;

-- p_lines: [{product_id, qty, rate}]
CREATE OR REPLACE FUNCTION public.save_company_allocation(
  p_id uuid, p_supplier uuid, p_company_ref text, p_date date, p_valid_until date, p_source_type text, p_source_name text, p_note text, p_lines jsonb)
RETURNS company_allocations LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org   uuid := public._my_org();
  v_ten   uuid := public.get_tenant_id();
  v_admin boolean := public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']);
  a       company_allocations%ROWTYPE;
  pr      products%ROWTYPE;
  l       record;
BEGIN
  PERFORM public._require_allocation_role();
  IF NOT EXISTS (SELECT 1 FROM parties WHERE id = p_supplier AND tenant_id = v_ten AND organisation_id = v_org AND is_active AND is_supplier
                   AND approval_status <> 'REJECTED') THEN
    RAISE EXCEPTION 'Choose the company (an active supplier that is not rejected)';
  END IF;
  IF btrim(COALESCE(p_company_ref, '')) = '' THEN RAISE EXCEPTION 'Enter the company''s allocation or release order number'; END IF;
  IF btrim(COALESCE(p_source_name, '')) = '' OR COALESCE(p_source_type, '') NOT IN ('RAIL_RACK', 'COMPANY_GODOWN') THEN
    RAISE EXCEPTION 'Enter where the goods are lifted from (rail-rack point or company godown, and its name)';
  END IF;
  IF p_date IS NULL OR p_date > public.ist_today() THEN RAISE EXCEPTION 'The allocation date cannot be empty or in the future'; END IF;
  IF p_valid_until < p_date THEN RAISE EXCEPTION 'The last lifting date is before the allocation date'; END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) NOT BETWEEN 1 AND 50 THEN
    RAISE EXCEPTION 'Add at least one product (50 at most)';
  END IF;
  IF p_id IS NOT NULL THEN
    a := public._lock_allocation(p_id);
    IF a.status NOT IN ('PENDING', 'REJECTED') THEN RAISE EXCEPTION 'Allocation % is % - it can no longer be changed', a.allocation_number, lower(a.status); END IF;
    IF a.created_by IS DISTINCT FROM auth.uid() AND NOT v_admin THEN
      RAISE EXCEPTION 'Only the person who entered this allocation, or an admin, can change it' USING ERRCODE = '42501';
    END IF;
  END IF;
  SELECT allocation_number INTO l FROM company_allocations
   WHERE organisation_id = v_org AND supplier_id = p_supplier AND upper(btrim(company_ref)) = upper(btrim(p_company_ref))
     AND status NOT IN ('REJECTED', 'CANCELLED') AND id IS DISTINCT FROM p_id;
  IF FOUND THEN RAISE EXCEPTION 'Company reference % is already entered as %', btrim(p_company_ref), l.allocation_number; END IF;

  IF p_id IS NULL THEN
    INSERT INTO company_allocations (tenant_id, organisation_id, allocation_number, supplier_id, company_ref, allocation_date, valid_until, source_type, source_name, note, created_by)
    VALUES (v_ten, v_org, public._next_doc_number(v_ten, v_org, 'ALC', p_date, 'company_allocations', 'allocation_number', 'allocation_date', 'ALC'),
            p_supplier, left(btrim(p_company_ref), 60), p_date, p_valid_until, p_source_type, left(btrim(p_source_name), 120), left(NULLIF(btrim(p_note), ''), 500), auth.uid())
    RETURNING * INTO a;
  ELSE
    UPDATE company_allocations SET supplier_id = p_supplier, company_ref = left(btrim(p_company_ref), 60), allocation_date = p_date, valid_until = p_valid_until,
           source_type = p_source_type, source_name = left(btrim(p_source_name), 120), note = left(NULLIF(btrim(p_note), ''), 500),
           status = 'PENDING', decided_by = NULL, decided_at = NULL, decision_note = NULL, version = version + 1, updated_at = now()
     WHERE id = p_id RETURNING * INTO a;
    DELETE FROM company_allocation_lines WHERE allocation_id = a.id;      -- nothing hangs on them before approval
  END IF;

  FOR l IN SELECT x.ord, (x.j->>'product_id')::uuid AS product_id, (x.j->>'qty')::numeric AS qty, (x.j->>'rate')::numeric AS rate
             FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(j, ord) ORDER BY x.ord
  LOOP
    SELECT * INTO pr FROM products WHERE id = l.product_id AND tenant_id = v_ten AND organisation_id = v_org AND is_active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line %: choose a product', l.ord; END IF;
    IF l.qty IS NULL OR round(l.qty, 3) <= 0 THEN RAISE EXCEPTION 'Line %: enter the quantity of %', l.ord, pr.name; END IF;
    IF l.rate < 0 THEN RAISE EXCEPTION 'Line %: the rate cannot be negative', l.ord; END IF;
    IF EXISTS (SELECT 1 FROM company_allocation_lines WHERE allocation_id = a.id AND product_id = pr.id) THEN
      RAISE EXCEPTION '% is on the allocation twice: put it on one line', pr.name;
    END IF;
    INSERT INTO company_allocation_lines (tenant_id, organisation_id, allocation_id, line_no, product_id, unit_of_measure, qty, rate)
    VALUES (v_ten, v_org, a.id, l.ord, pr.id, pr.unit_of_measure::text, l.qty, l.rate);
  END LOOP;
  IF v_admin THEN
    UPDATE company_allocations SET status = 'APPROVED', decided_by = auth.uid(), decided_at = now() WHERE id = a.id RETURNING * INTO a;
  END IF;
  RETURN a;
END $$;

CREATE OR REPLACE FUNCTION public.decide_company_allocation(p_id uuid, p_approve boolean, p_version integer, p_note text DEFAULT NULL)
RETURNS company_allocations LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a company_allocations%ROWTYPE; v_note text := left(NULLIF(btrim(p_note), ''), 500);
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve an allocation' USING ERRCODE = '42501';
  END IF;
  a := public._lock_allocation(p_id);
  IF a.status <> 'PENDING' THEN RAISE EXCEPTION 'Allocation % is already %', a.allocation_number, lower(a.status); END IF;
  IF p_version IS DISTINCT FROM a.version THEN RAISE EXCEPTION 'Allocation % was changed after you opened it: open it again and check it', a.allocation_number; END IF;
  IF p_approve IS NULL THEN RAISE EXCEPTION 'Approve or reject?'; END IF;
  IF NOT p_approve AND length(COALESCE(v_note, '')) < 5 THEN RAISE EXCEPTION 'Write why the allocation is rejected (at least 5 letters)'; END IF;
  UPDATE company_allocations SET status = CASE WHEN p_approve THEN 'APPROVED' ELSE 'REJECTED' END,
         decided_by = auth.uid(), decided_at = now(), decision_note = v_note, updated_at = now() WHERE id = a.id RETURNING * INTO a;
  RETURN a;
END $$;

-- nothing (more) will be lifted; what was set aside for orders and not lifted is free again
CREATE OR REPLACE FUNCTION public.close_company_allocation(p_id uuid, p_reason text)
RETURNS company_allocations LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a company_allocations%ROWTYPE;
BEGIN
  PERFORM public._require_allocation_role();
  a := public._lock_allocation(p_id);
  IF a.created_by IS DISTINCT FROM auth.uid() AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only the person who entered this allocation, or an admin, can close it' USING ERRCODE = '42501';
  END IF;
  IF a.status NOT IN ('PENDING', 'APPROVED') THEN RAISE EXCEPTION 'Allocation % is already %', a.allocation_number, lower(a.status); END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Write why (at least 5 letters)'; END IF;
  DELETE FROM company_allocation_orders o USING company_allocation_lines l WHERE l.id = o.allocation_line_id AND l.allocation_id = a.id AND o.lifted_qty = 0;
  UPDATE company_allocation_orders o SET qty = o.lifted_qty FROM company_allocation_lines l
   WHERE l.id = o.allocation_line_id AND l.allocation_id = a.id AND o.qty > o.lifted_qty;
  UPDATE company_allocations SET closed_by = auth.uid(), closed_at = now(), close_reason = left(btrim(p_reason), 500), updated_at = now(),
         status = CASE WHEN EXISTS (SELECT 1 FROM company_liftings WHERE allocation_id = a.id) THEN 'CLOSED' ELSE 'CANCELLED' END
   WHERE id = a.id RETURNING * INTO a;
  RETURN a;
END $$;

-- ─── 2. set aside for a sales order ───────────────────────────
-- p_qty = the whole quantity of this allocation line meant for the order line; what is already lifted stays, 0 = nothing more
CREATE OR REPLACE FUNCTION public.set_allocation_order(p_line uuid, p_so_line uuid, p_qty numeric)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  a      company_allocations%ROWTYPE;
  al     company_allocation_lines%ROWTYPE;
  so     record;
  cur    company_allocation_orders%ROWTYPE;
  v_qty  numeric := round(p_qty, 3);
  v_free numeric;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN', 'ACCOUNTANT', 'STOCK_MANAGER', 'SALES_MANAGER']) THEN
    RAISE EXCEPTION 'You do not have permission to set goods aside for an order' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO al FROM company_allocation_lines WHERE id = p_line AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Allocation not found'; END IF;
  a := public._lock_allocation(al.allocation_id);
  SELECT * INTO al FROM company_allocation_lines WHERE id = p_line;
  IF a.status <> 'APPROVED' THEN RAISE EXCEPTION 'Allocation % is % - only an approved one can be used for orders', a.allocation_number, lower(a.status); END IF;
  IF v_qty IS NULL OR v_qty < 0 THEN RAISE EXCEPTION 'Enter the quantity for the order'; END IF;
  SELECT l.id, l.product_id, l.pending_qty, l.reserved_qty, l.is_closed, l.unit_of_measure::text AS uom, s.order_number, s.status::text AS status INTO so
    FROM sales_order_lines l JOIN sales_orders s ON s.id = l.so_id
   WHERE l.id = p_so_line AND s.tenant_id = a.tenant_id AND s.organisation_id = a.organisation_id FOR UPDATE OF l;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order line not found'; END IF;
  SELECT * INTO cur FROM company_allocation_orders WHERE allocation_line_id = p_line AND so_line_id = p_so_line;
  IF v_qty < COALESCE(cur.lifted_qty, 0) THEN RAISE EXCEPTION '% already lifted for order %', trim_scale(cur.lifted_qty), so.order_number; END IF;

  IF v_qty > COALESCE(cur.qty, 0) THEN
    IF so.product_id <> al.product_id THEN RAISE EXCEPTION 'The order line is for another product'; END IF;
    IF upper(btrim(so.uom)) <> upper(btrim(al.unit_of_measure)) THEN RAISE EXCEPTION 'The order is in % and the allocation in %', so.uom, al.unit_of_measure; END IF;
    IF so.is_closed OR so.status NOT IN ('CONFIRMED', 'PARTIALLY_INVOICED') THEN RAISE EXCEPTION 'Order % is not a confirmed open order', so.order_number; END IF;
    v_free := al.qty - al.lifted_qty - COALESCE((SELECT sum(qty - lifted_qty) FROM company_allocation_orders WHERE allocation_line_id = p_line AND so_line_id <> p_so_line), 0);
    IF v_qty - COALESCE(cur.lifted_qty, 0) > v_free THEN
      RAISE EXCEPTION 'Only % % of % is free (to lift and not set aside for another order)', trim_scale(GREATEST(v_free, 0)), al.unit_of_measure, a.allocation_number;
    END IF;
    v_free := so.pending_qty - so.reserved_qty - COALESCE((SELECT sum(qty - lifted_qty) FROM company_allocation_orders WHERE so_line_id = p_so_line AND allocation_line_id <> p_line), 0);
    IF v_qty - COALESCE(cur.lifted_qty, 0) > v_free THEN
      RAISE EXCEPTION 'Order % is short of only % %', so.order_number, trim_scale(GREATEST(v_free, 0)), al.unit_of_measure;
    END IF;
  END IF;
  IF v_qty = 0 THEN
    DELETE FROM company_allocation_orders WHERE id = cur.id;
  ELSE
    INSERT INTO company_allocation_orders (tenant_id, organisation_id, allocation_line_id, so_line_id, qty, created_by)
    VALUES (a.tenant_id, a.organisation_id, p_line, p_so_line, v_qty, auth.uid())
    ON CONFLICT (allocation_line_id, so_line_id) DO UPDATE SET qty = EXCLUDED.qty;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.trg_so_free_allocation()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status::text IN ('CANCELLED', 'CLOSED', 'FULLY_INVOICED') AND OLD.status IS DISTINCT FROM NEW.status THEN
    DELETE FROM company_allocation_orders o USING sales_order_lines l WHERE l.id = o.so_line_id AND l.so_id = NEW.id AND o.lifted_qty = 0;
    UPDATE company_allocation_orders o SET qty = o.lifted_qty FROM sales_order_lines l WHERE l.id = o.so_line_id AND l.so_id = NEW.id AND o.qty > o.lifted_qty;
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS z_so_free_allocation ON public.sales_orders;
CREATE TRIGGER z_so_free_allocation AFTER UPDATE OF status ON public.sales_orders FOR EACH ROW EXECUTE FUNCTION public.trg_so_free_allocation();

-- ─── 3. lifting ───────────────────────────────────────────────
-- p_lines: [{line_id, qty, rate, batch_number, manufacture_date, expiry_date}]. Returns
-- {lifting_id, memo_no, orders: [{order_number, product, qty, reserved, location}]}; reserved < qty when the order is held at another place.
CREATE OR REPLACE FUNCTION public.record_company_lifting(
  p_id uuid, p_date date, p_location uuid, p_dispatch_ref text, p_vehicle text, p_transporter uuid, p_mfms_ref text, p_lines jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  a       company_allocations%ROWTYPE;
  al      company_allocation_lines%ROWTYPE;
  l       record;
  o       record;
  m       memo_purchases%ROWTYPE;
  v_loc   record;
  v_no    text;
  v_like  text;
  v_lift  uuid;
  v_left  numeric;
  v_take  numeric;
  v_res   numeric;
  v_at    uuid;
  v_out   jsonb := '[]'::jsonb;
BEGIN
  PERFORM public._require_allocation_role();
  a := public._lock_allocation(p_id);
  IF a.status <> 'APPROVED' THEN RAISE EXCEPTION 'Allocation % is % - goods can be lifted only on an approved one', a.allocation_number, lower(a.status); END IF;
  IF p_date IS NULL OR p_date > public.ist_today() OR p_date < a.allocation_date THEN
    RAISE EXCEPTION 'The lifting date must be between the allocation date and today';
  END IF;
  IF btrim(COALESCE(p_dispatch_ref, '')) = '' THEN RAISE EXCEPTION 'Enter the company''s challan, delivery order or railway receipt number'; END IF;
  IF btrim(COALESCE(p_vehicle, '')) = '' THEN RAISE EXCEPTION 'Enter the lorry number'; END IF;
  SELECT name, location_type::text AS t INTO v_loc FROM locations WHERE id = p_location AND tenant_id = a.tenant_id AND organisation_id = a.organisation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Choose where the goods were unloaded'; END IF;
  IF v_loc.t IN ('DAMAGED', 'EXPIRED', 'QUARANTINE', 'IN_TRANSIT') THEN RAISE EXCEPTION 'Goods cannot be received at "%"', v_loc.name; END IF;
  IF p_transporter IS NOT NULL AND NOT EXISTS (SELECT 1 FROM transporters WHERE id = p_transporter AND tenant_id = a.tenant_id) THEN RAISE EXCEPTION 'Transporter not found'; END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION 'Enter the quantity lifted'; END IF;
  IF (SELECT count(DISTINCT j->>'line_id') FROM jsonb_array_elements(p_lines) j) <> jsonb_array_length(p_lines) THEN RAISE EXCEPTION 'A product is on the lifting twice'; END IF;

  -- the receipt itself: a memo purchase, in the memo's own number series
  PERFORM pg_advisory_xact_lock(hashtextextended('memo_no:' || a.organisation_id::text, 0));
  v_like := 'MEMO-' || extract(year FROM p_date)::int || '-';
  SELECT v_like || lpad((COALESCE(max(substring(memo_no FROM '(\d{1,9})$')::int), 0) + 1)::text, 5, '0') INTO v_no
    FROM memo_purchases WHERE tenant_id = a.tenant_id AND organisation_id = a.organisation_id AND memo_no LIKE v_like || '%';
  INSERT INTO memo_purchases (tenant_id, organisation_id, memo_no, memo_date, supplier_id, received_at_location, supplier_ref, narration, created_by)
  VALUES (a.tenant_id, a.organisation_id, v_no, p_date, a.supplier_id, p_location, left(btrim(p_dispatch_ref), 100),
          'Lifted on allocation ' || a.allocation_number || ' from ' || a.source_name || ', lorry ' || upper(btrim(p_vehicle)), auth.uid()) RETURNING * INTO m;

  FOR l IN SELECT x.ord, (x.j->>'line_id')::uuid AS line_id, round((x.j->>'qty')::numeric, 3) AS qty, (x.j->>'rate')::numeric AS rate,
                  NULLIF(btrim(x.j->>'batch_number'), '') AS batch, NULLIF(x.j->>'manufacture_date', '')::date AS mfg, NULLIF(x.j->>'expiry_date', '')::date AS exp
             FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(j, ord) ORDER BY x.ord
  LOOP
    SELECT * INTO al FROM company_allocation_lines WHERE id = l.line_id AND allocation_id = a.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line %: not on this allocation', l.ord; END IF;
    IF l.qty IS NULL OR l.qty <= 0 THEN RAISE EXCEPTION 'Line %: enter the quantity lifted', l.ord; END IF;
    IF l.rate IS NULL OR l.rate <= 0 THEN RAISE EXCEPTION 'Line %: enter the rate (the expected cost without GST)', l.ord; END IF;
    IF l.qty > al.qty - al.lifted_qty THEN
      RAISE EXCEPTION 'Line %: only % % left to lift on %', l.ord, trim_scale(al.qty - al.lifted_qty), al.unit_of_measure, a.allocation_number;
    END IF;
    IF l.exp <= l.mfg THEN RAISE EXCEPTION 'Line %: the expiry date is before the manufacture date', l.ord; END IF;
    INSERT INTO memo_purchase_lines (tenant_id, memo_id, line_no, product_id, unit_of_measure, qty, rate, batch_number, manufacture_date, expiry_date)
    VALUES (a.tenant_id, m.id, l.ord, al.product_id, al.unit_of_measure, l.qty, l.rate, l.batch, l.mfg, l.exp);
    UPDATE company_allocation_lines SET lifted_qty = lifted_qty + l.qty WHERE id = al.id;
  END LOOP;
  m := public.post_memo_purchase(m.id);
  INSERT INTO company_liftings (tenant_id, organisation_id, allocation_id, lift_date, location_id, dispatch_ref, vehicle_number, transporter_id, memo_id,
                                mfms_ref, mfms_ref_at, mfms_ref_by, created_by)
  VALUES (a.tenant_id, a.organisation_id, a.id, p_date, p_location, m.supplier_ref, upper(btrim(p_vehicle)), p_transporter, m.id,
          NULLIF(btrim(p_mfms_ref), ''), CASE WHEN btrim(p_mfms_ref) <> '' THEN now() END, CASE WHEN btrim(p_mfms_ref) <> '' THEN auth.uid() END, auth.uid())
  RETURNING id INTO v_lift;

  -- the goods go to the orders they were set aside for, the oldest order first
  PERFORM set_config('fl.so_internal', 'on', true);
  FOR l IN SELECT ml.product_id, ml.qty, x.id AS line_id FROM memo_purchase_lines ml
             JOIN company_allocation_lines x ON x.allocation_id = a.id AND x.product_id = ml.product_id WHERE ml.memo_id = m.id ORDER BY ml.product_id
  LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || a.tenant_id::text || ':' || l.product_id::text, 0));
    v_left := l.qty;
    FOR o IN SELECT c.id, c.qty - c.lifted_qty AS waiting, sl.id AS so_line_id, sl.pending_qty, sl.reserved_qty, sl.location_id, s.from_location, s.order_number, p.name AS product
               FROM company_allocation_orders c JOIN sales_order_lines sl ON sl.id = c.so_line_id JOIN sales_orders s ON s.id = sl.so_id JOIN products p ON p.id = sl.product_id
              WHERE c.allocation_line_id = l.line_id AND c.qty > c.lifted_qty ORDER BY s.order_date, s.created_at, sl.line_no FOR UPDATE OF c, sl
    LOOP
      EXIT WHEN v_left <= 0;
      v_take := LEAST(v_left, o.waiting);
      v_left := v_left - v_take;
      UPDATE company_allocation_orders SET lifted_qty = lifted_qty + v_take WHERE id = o.id;
      v_at := COALESCE(o.location_id, o.from_location);
      -- an order that holds nothing yet is served from where its goods were unloaded
      IF v_at IS DISTINCT FROM p_location AND o.reserved_qty = 0 THEN
        UPDATE sales_order_lines SET location_id = p_location WHERE id = o.so_line_id;
        v_at := p_location;
      END IF;
      v_res := CASE WHEN v_at = p_location THEN GREATEST(0, LEAST(v_take, o.pending_qty - o.reserved_qty,
                 public._saleable_on_hand(a.organisation_id, l.product_id, p_location) - public._so_reserved(a.organisation_id, l.product_id, p_location, NULL))) ELSE 0 END;
      IF v_res > 0 THEN UPDATE sales_order_lines SET reserved_qty = reserved_qty + v_res, reserved_at = now() WHERE id = o.so_line_id; END IF;
      v_out := v_out || jsonb_build_object('order_number', o.order_number, 'product', o.product, 'qty', v_take, 'reserved', v_res,
                                           'location', (SELECT name FROM locations WHERE id = v_at));
    END LOOP;
  END LOOP;
  PERFORM set_config('fl.so_internal', 'off', true);
  RETURN jsonb_build_object('lifting_id', v_lift, 'memo_no', m.memo_no, 'orders', v_out);
END $$;

-- the company's MFMS dispatch reference; a change needs a reason and is kept
CREATE OR REPLACE FUNCTION public.set_lifting_mfms_ref(p_lifting uuid, p_ref text, p_reason text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE f company_liftings%ROWTYPE; v_ref text := left(NULLIF(btrim(p_ref), ''), 60);
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN', 'ACCOUNTANT', 'STOCK_MANAGER', 'FMS_COMPLIANCE']) THEN
    RAISE EXCEPTION 'You do not have permission to enter the MFMS reference' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO f FROM company_liftings WHERE id = p_lifting AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Lifting not found'; END IF;
  IF v_ref IS NULL THEN RAISE EXCEPTION 'Enter the company''s MFMS reference'; END IF;
  IF f.mfms_ref = v_ref THEN RETURN; END IF;
  IF f.mfms_ref IS NOT NULL AND length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Write why the MFMS reference is changed (at least 5 letters)'; END IF;
  UPDATE company_liftings SET mfms_ref = v_ref, mfms_ref_at = now(), mfms_ref_by = auth.uid(),
         mfms_history = CASE WHEN f.mfms_ref IS NULL THEN mfms_history
                             ELSE mfms_history || jsonb_build_object('old', f.mfms_ref, 'by', auth.uid(), 'at', now(), 'reason', btrim(p_reason)) END
   WHERE id = f.id;
END $$;

-- ─── 4. lists (SECURITY DEFINER for the people's names) ───────
CREATE OR REPLACE FUNCTION public.rpt_company_allocations(p_id uuid DEFAULT NULL)
RETURNS TABLE (id uuid, allocation_number text, supplier_id uuid, supplier_name text, company_ref text, allocation_date date, valid_until date, source_type text,
               source_name text, note text, version integer, status text, created_by uuid, created_by_name text, decided_by_name text, decision_note text,
               close_reason text, lines jsonb, liftings jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH a AS (
    SELECT * FROM company_allocations q
     WHERE q.tenant_id = public.get_tenant_id() AND q.organisation_id = public._my_org() AND (p_id IS NULL OR q.id = p_id)
     ORDER BY (q.status NOT IN ('PENDING', 'APPROVED')
               AND NOT EXISTS (SELECT 1 FROM vw_company_docs_pending d WHERE d.allocation_id = q.id)), q.allocation_date DESC, q.created_at DESC LIMIT 300)
  SELECT a.id, a.allocation_number, a.supplier_id, COALESCE(s.display_name, s.name)::text, a.company_ref, a.allocation_date, a.valid_until, a.source_type,
         a.source_name, a.note, a.version, a.status, a.created_by, uc.full_name::text, ud.full_name::text, a.decision_note, a.close_reason,
         (SELECT jsonb_agg(jsonb_build_object('id', l.id, 'product_id', l.product_id, 'product', p.name, 'uom', l.unit_of_measure, 'qty', l.qty, 'rate', l.rate, 'lifted_qty', l.lifted_qty,
                   'orders', (SELECT COALESCE(jsonb_agg(jsonb_build_object('so_line_id', c.so_line_id, 'order_number', so.order_number,
                                      'customer', COALESCE(cu.display_name, cu.name), 'qty', c.qty, 'lifted_qty', c.lifted_qty) ORDER BY so.order_date, so.created_at), '[]'::jsonb)
                                FROM company_allocation_orders c JOIN sales_order_lines sl ON sl.id = c.so_line_id JOIN sales_orders so ON so.id = sl.so_id
                                LEFT JOIN parties cu ON cu.id = so.customer_id WHERE c.allocation_line_id = l.id)) ORDER BY l.line_no)
            FROM company_allocation_lines l JOIN products p ON p.id = l.product_id WHERE l.allocation_id = a.id),
         (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', f.id, 'lift_date', f.lift_date, 'dispatch_ref', f.dispatch_ref, 'vehicle_number', f.vehicle_number,
                   'transporter', t.legal_name, 'location', lo.name, 'memo_id', f.memo_id, 'memo_no', m.memo_no, 'mfms_ref', f.mfms_ref,
                   'invoice_pending', COALESCE(d.invoice_pending, false), 'mfms_pending', COALESCE(d.mfms_pending, false),
                   'invoices', (SELECT string_agg(DISTINCT COALESCE(pi.supplier_invoice_no, pi.invoice_number), ', ') FROM memo_settlements ms
                                  JOIN purchase_invoices pi ON pi.id = ms.purchase_invoice_id WHERE ms.memo_id = f.memo_id),
                   'items', (SELECT jsonb_agg(jsonb_build_object('product', p.name, 'uom', ml.unit_of_measure, 'qty', ml.total_units, 'billed', ml.settled_units,
                                      'returned', ml.returned_units, 'waived', ml.waived_units, 'pending', ml.pending_units) ORDER BY ml.line_no)
                               FROM memo_purchase_lines ml JOIN products p ON p.id = ml.product_id WHERE ml.memo_id = f.memo_id)) ORDER BY f.lift_date, f.created_at), '[]'::jsonb)
            FROM company_liftings f JOIN memo_purchases m ON m.id = f.memo_id JOIN locations lo ON lo.id = f.location_id
            LEFT JOIN transporters t ON t.id = f.transporter_id LEFT JOIN vw_company_docs_pending d ON d.lifting_id = f.id
           WHERE f.allocation_id = a.id)
    FROM a
    JOIN parties s ON s.id = a.supplier_id
    LEFT JOIN user_profiles uc ON uc.id = a.created_by
    LEFT JOIN user_profiles ud ON ud.id = a.decided_by
   ORDER BY a.allocation_date DESC, a.created_at DESC
$$;

-- in_stock: free stock where the order is served from, it only has to be reserved on the order; elsewhere: free at other places
CREATE OR REPLACE FUNCTION public.rpt_orders_short()
RETURNS TABLE (so_line_id uuid, so_id uuid, order_number text, order_date date, customer text, product_id uuid, product text, uom text,
               pending_qty numeric, reserved_qty numeric, allocated_qty numeric, short_qty numeric, in_stock numeric, elsewhere numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT v.so_line_id, v.so_id, v.order_number, v.order_date, COALESCE(c.display_name, c.name)::text, v.product_id, p.name::text, v.unit_of_measure,
         v.pending_qty, v.reserved_qty, v.allocated_qty, v.short_qty,
         GREATEST(public._saleable_on_hand(v.organisation_id, v.product_id, v.location_id) - public._so_reserved(v.organisation_id, v.product_id, v.location_id, NULL), 0),
         COALESCE((SELECT sum(GREATEST(a.available_qty, 0)) FROM vw_stock_available a JOIN locations lo ON lo.id = a.location_id
                    WHERE a.organisation_id = v.organisation_id AND a.product_id = v.product_id AND a.location_id IS DISTINCT FROM v.location_id
                      AND lo.location_type::text NOT IN ('DAMAGED', 'EXPIRED', 'QUARANTINE', 'IN_TRANSIT')), 0)
    FROM vw_orders_short v JOIN products p ON p.id = v.product_id LEFT JOIN parties c ON c.id = v.customer_id
   WHERE v.tenant_id = public.get_tenant_id() AND v.organisation_id = public._my_org()
   ORDER BY v.order_date, v.order_number, p.name LIMIT 500
$$;

REVOKE ALL ON FUNCTION public._require_allocation_role(), public._lock_allocation(uuid), public.trg_so_free_allocation() FROM PUBLIC, anon, authenticated;
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['save_company_allocation(uuid,uuid,text,date,date,text,text,text,jsonb)', 'decide_company_allocation(uuid,boolean,integer,text)',
    'close_company_allocation(uuid,text)', 'set_allocation_order(uuid,uuid,numeric)', 'record_company_lifting(uuid,date,uuid,text,text,uuid,text,jsonb)',
    'set_lifting_mfms_ref(uuid,text,text)', 'rpt_company_allocations(uuid)', 'rpt_orders_short()'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || f || ' TO authenticated';
  END LOOP;
END $$;

-- ─── 5. morning checklist ─────────────────────────────────────
DO $$
DECLARE
  v_def text := pg_get_functiondef('public.rpt_daily_checklist()'::regprocedure);
  v_at  text := 'UNION ALL SELECT ''BANK_UNMATCHED''';
BEGIN
  IF position('COMPANY_DOCS' IN v_def) > 0 THEN RETURN; END IF;
  IF position('REQUESTS_TO_ORDER' IN v_def) = 0 OR position(v_at IN v_def) = 0 THEN RAISE EXCEPTION '081: apply migration 080 first'; END IF;
  EXECUTE replace(v_def, v_at, 'UNION ALL SELECT ''ORDERS_SHORT'', count(DISTINCT so_id), min(order_date) FROM vw_orders_short
             WHERE organisation_id = (SELECT id FROM org)
  UNION ALL SELECT ''ALLOCATIONS_TO_APPROVE'', count(*), min(allocation_date) FROM company_allocations
             WHERE organisation_id = (SELECT id FROM org) AND status = ''PENDING''
  UNION ALL SELECT ''ALLOCATIONS_TO_LIFT'', count(*), min(allocation_date) FROM company_allocations a
             WHERE organisation_id = (SELECT id FROM org) AND status = ''APPROVED''
               AND EXISTS (SELECT 1 FROM company_allocation_lines l WHERE l.allocation_id = a.id AND l.lifted_qty < l.qty)
  UNION ALL SELECT ''COMPANY_DOCS'', count(*), min(lift_date) FROM vw_company_docs_pending
             WHERE organisation_id = (SELECT id FROM org)' || E'\n  ' || v_at);
END $$;

SELECT attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
