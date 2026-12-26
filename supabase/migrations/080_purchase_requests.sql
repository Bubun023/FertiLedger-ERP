-- ============================================================
-- Migration 080: purchase requests with the owner's approval
--
-- 1. purchase_requests / purchase_request_lines (read-only to users). save_purchase_request: SUPER_ADMIN, BRANCH_ADMIN,
--    ACCOUNTANT, STOCK_MANAGER raise and correct one while it is PENDING; correcting a REJECTED one sends it in again.
-- 2. decide_purchase_request: only SUPER_ADMIN / BRANCH_ADMIN. The owner may approve another quantity than asked, line by line.
-- 3. A purchase order leaves DRAFT only when every line is covered by an approved request: same product and unit, and all
--    sent orders together within the approved quantity. An admin may send one without a request with a written reason
--    (send_po_without_request). Sent orders cannot be edited, reopened or turned back into drafts.
--    Orders that were already sent before this migration are not touched.
-- 4. close_purchase_request: nothing (more) will be bought on it.
-- 5. Morning checklist: PURCHASE_REQUESTS (waiting for approval), REQUESTS_TO_ORDER (approved, not fully ordered).
-- ============================================================

CREATE TABLE IF NOT EXISTS public.purchase_requests (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  request_number  text NOT NULL,                 -- PRQ/26-27/00001
  request_date    date NOT NULL,
  needed_by       date,
  supplier_id     uuid REFERENCES public.parties(id),      -- suggested, the order may go to another one
  location_id     uuid REFERENCES public.locations(id),
  reason          text NOT NULL CHECK (length(btrim(reason)) BETWEEN 5 AND 500),
  status          text NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'APPROVED', 'REJECTED', 'CANCELLED', 'CLOSED')),
  decided_by      uuid REFERENCES auth.users(id),
  decided_at      timestamptz,
  decision_note   text,
  closed_by       uuid REFERENCES auth.users(id),
  closed_at       timestamptz,
  close_reason    text,
  created_by      uuid REFERENCES auth.users(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, organisation_id, request_number)
);
CREATE TABLE IF NOT EXISTS public.purchase_request_lines (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  request_id      uuid NOT NULL REFERENCES public.purchase_requests(id) ON DELETE CASCADE,
  line_no         smallint NOT NULL,
  product_id      uuid NOT NULL REFERENCES public.products(id),
  unit_of_measure text NOT NULL,
  qty             numeric(15,3) NOT NULL CHECK (qty > 0),
  est_rate        numeric(15,4) CHECK (est_rate >= 0),
  note            text,
  approved_qty    numeric(15,3) CHECK (approved_qty >= 0),
  UNIQUE (request_id, line_no),
  UNIQUE (request_id, product_id)
);
CREATE INDEX IF NOT EXISTS idx_prq_status ON public.purchase_requests (organisation_id, status, request_date DESC);

ALTER TABLE public.purchase_orders
  ADD COLUMN IF NOT EXISTS request_waived_by     uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS request_waived_at     timestamptz,
  ADD COLUMN IF NOT EXISTS request_waived_reason text;
ALTER TABLE public.purchase_order_lines
  ADD COLUMN IF NOT EXISTS request_line_id uuid REFERENCES public.purchase_request_lines(id);
CREATE INDEX IF NOT EXISTS idx_pol_request_line ON public.purchase_order_lines (request_line_id) WHERE request_line_id IS NOT NULL;

ALTER TABLE public.purchase_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_request_lines ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.purchase_requests, public.purchase_request_lines FROM anon, authenticated;
GRANT SELECT ON public.purchase_requests, public.purchase_request_lines TO authenticated;
DROP POLICY IF EXISTS prq_tenant_read ON public.purchase_requests;
CREATE POLICY prq_tenant_read ON public.purchase_requests FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id());
DROP POLICY IF EXISTS prql_tenant_read ON public.purchase_request_lines;
CREATE POLICY prql_tenant_read ON public.purchase_request_lines FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id());

-- what is ordered on each request line; a cancelled order gives its quantity back
CREATE OR REPLACE VIEW public.vw_purchase_request_lines WITH (security_invoker = true) AS
SELECT l.id, l.tenant_id, l.organisation_id, l.request_id, r.request_number, r.request_date, r.status, l.line_no, l.product_id, l.unit_of_measure,
       l.qty, l.est_rate, l.note, l.approved_qty, o.ordered_qty, o.draft_qty,
       CASE WHEN r.status = 'APPROVED' THEN GREATEST(COALESCE(l.approved_qty, 0) - o.ordered_qty - o.draft_qty, 0) ELSE 0 END AS remaining_qty
  FROM purchase_request_lines l
  JOIN purchase_requests r ON r.id = l.request_id
  CROSS JOIN LATERAL (
    SELECT COALESCE(sum(pl.ordered_qty) FILTER (WHERE po.status::text NOT IN ('DRAFT', 'CANCELLED')), 0) AS ordered_qty,
           COALESCE(sum(pl.ordered_qty) FILTER (WHERE po.status::text = 'DRAFT' AND po.is_active), 0)    AS draft_qty
      FROM purchase_order_lines pl JOIN purchase_orders po ON po.id = pl.po_id
     WHERE pl.request_line_id = l.id) o;
REVOKE ALL ON public.vw_purchase_request_lines FROM anon, authenticated;
GRANT SELECT ON public.vw_purchase_request_lines TO authenticated;

-- ─── 1. raise / correct ───────────────────────────────────────
-- p_lines: [{product_id, qty, est_rate, note}]; the unit is always the product's own
CREATE OR REPLACE FUNCTION public.save_purchase_request(
  p_id uuid, p_reason text, p_needed_by date, p_supplier uuid, p_location uuid, p_lines jsonb)
RETURNS purchase_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org uuid := public._my_org();
  v_ten uuid := public.get_tenant_id();
  r     purchase_requests%ROWTYPE;
  l     record;
  pr    products%ROWTYPE;
BEGIN
  IF v_org IS NULL OR NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN', 'ACCOUNTANT', 'STOCK_MANAGER']) THEN
    RAISE EXCEPTION 'Only an admin, accountant or stock manager can raise a purchase request' USING ERRCODE = '42501';
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) NOT BETWEEN 5 AND 500 THEN RAISE EXCEPTION 'Write what the purchase is for (5 to 500 letters)'; END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) NOT BETWEEN 1 AND 100 THEN
    RAISE EXCEPTION 'Add at least one product (100 at most)';
  END IF;
  IF p_supplier IS NOT NULL AND NOT EXISTS (SELECT 1 FROM parties WHERE id = p_supplier AND tenant_id = v_ten AND organisation_id = v_org AND is_active
                                              AND approval_status <> 'REJECTED') THEN
    RAISE EXCEPTION 'That supplier cannot be used (not found, archived or rejected)';
  END IF;
  IF p_location IS NOT NULL AND NOT EXISTS (SELECT 1 FROM locations WHERE id = p_location AND tenant_id = v_ten AND organisation_id = v_org) THEN
    RAISE EXCEPTION 'Location not found';
  END IF;

  IF p_id IS NOT NULL THEN
    SELECT * INTO r FROM purchase_requests WHERE id = p_id AND tenant_id = v_ten AND organisation_id = v_org FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Purchase request not found'; END IF;
    IF r.status NOT IN ('PENDING', 'REJECTED') THEN RAISE EXCEPTION 'Request % is % - it can no longer be changed', r.request_number, lower(r.status); END IF;
    IF r.created_by IS DISTINCT FROM auth.uid() AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
      RAISE EXCEPTION 'Only the person who raised this request, or an admin, can change it' USING ERRCODE = '42501';
    END IF;
  END IF;
  IF p_needed_by < public.ist_today() AND p_needed_by IS DISTINCT FROM r.needed_by THEN RAISE EXCEPTION 'The needed-by date cannot be in the past'; END IF;

  IF p_id IS NULL THEN
    INSERT INTO purchase_requests (tenant_id, organisation_id, request_number, request_date, needed_by, supplier_id, location_id, reason, created_by)
    VALUES (v_ten, v_org, public._next_doc_number(v_ten, v_org, 'PRQ', public.ist_today(), 'purchase_requests', 'request_number', 'request_date', 'PRQ'),
            public.ist_today(), p_needed_by, p_supplier, p_location, btrim(p_reason), auth.uid()) RETURNING * INTO r;
  ELSE
    UPDATE purchase_requests SET needed_by = p_needed_by, supplier_id = p_supplier, location_id = p_location, reason = btrim(p_reason),
           status = 'PENDING', decided_by = NULL, decided_at = NULL, decision_note = NULL, updated_at = now()
     WHERE id = p_id RETURNING * INTO r;
    -- new line ids: an owner who still has the old version open cannot approve it by mistake
    DELETE FROM purchase_request_lines WHERE request_id = r.id;
  END IF;

  FOR l IN SELECT x.ord, (x.j->>'product_id')::uuid AS product_id, (x.j->>'qty')::numeric AS qty, (x.j->>'est_rate')::numeric AS est_rate,
                  left(NULLIF(btrim(x.j->>'note'), ''), 200) AS note
             FROM jsonb_array_elements(p_lines) WITH ORDINALITY x(j, ord) ORDER BY x.ord
  LOOP
    SELECT * INTO pr FROM products WHERE id = l.product_id AND tenant_id = v_ten AND organisation_id = v_org AND is_active;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line %: choose a product', l.ord; END IF;
    IF l.qty IS NULL OR round(l.qty, 3) <= 0 THEN RAISE EXCEPTION 'Line %: enter the quantity of %', l.ord, pr.name; END IF;
    IF l.est_rate < 0 THEN RAISE EXCEPTION 'Line %: the rate cannot be negative', l.ord; END IF;
    IF EXISTS (SELECT 1 FROM purchase_request_lines WHERE request_id = r.id AND product_id = pr.id) THEN
      RAISE EXCEPTION '% is on the request twice: put it on one line', pr.name;
    END IF;
    INSERT INTO purchase_request_lines (tenant_id, organisation_id, request_id, line_no, product_id, unit_of_measure, qty, est_rate, note)
    VALUES (v_ten, v_org, r.id, l.ord, pr.id, pr.unit_of_measure::text, l.qty, l.est_rate, l.note);
  END LOOP;
  RETURN r;
END $$;

-- ─── 2. the owner's decision ──────────────────────────────────
-- p_qty: {"<line id>": approved quantity, ...} for every line; 0 = this product is not approved
CREATE OR REPLACE FUNCTION public.decide_purchase_request(p_id uuid, p_approve boolean, p_qty jsonb DEFAULT NULL, p_note text DEFAULT NULL)
RETURNS purchase_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  r      purchase_requests%ROWTYPE;
  v_note text := left(NULLIF(btrim(p_note), ''), 500);
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can decide on a purchase request' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO r FROM purchase_requests
   WHERE id = p_id AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase request not found'; END IF;
  IF r.status <> 'PENDING' THEN RAISE EXCEPTION 'Request % is already %', r.request_number, lower(r.status); END IF;
  IF p_approve IS NULL THEN RAISE EXCEPTION 'Approve or reject?'; END IF;

  IF NOT p_approve THEN
    IF length(COALESCE(v_note, '')) < 5 THEN RAISE EXCEPTION 'Write why the request is rejected (at least 5 letters)'; END IF;
  ELSE
    IF p_qty IS NULL OR jsonb_typeof(p_qty) <> 'object'
       OR (SELECT array_agg(k ORDER BY k) FROM jsonb_object_keys(p_qty) k)
          IS DISTINCT FROM (SELECT array_agg(id::text ORDER BY id::text) FROM purchase_request_lines WHERE request_id = r.id) THEN
      RAISE EXCEPTION 'Request % was changed after you opened it: open it again and check it', r.request_number;
    END IF;
    UPDATE purchase_request_lines SET approved_qty = (p_qty->>id::text)::numeric WHERE request_id = r.id;
    IF EXISTS (SELECT 1 FROM purchase_request_lines WHERE request_id = r.id AND approved_qty IS NULL) THEN
      RAISE EXCEPTION 'Enter the approved quantity of every product (0 = not approved)';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM purchase_request_lines WHERE request_id = r.id AND approved_qty > 0) THEN
      RAISE EXCEPTION 'Every quantity is 0: reject the request instead';
    END IF;
  END IF;
  UPDATE purchase_requests SET status = CASE WHEN p_approve THEN 'APPROVED' ELSE 'REJECTED' END,
         decided_by = auth.uid(), decided_at = now(), decision_note = v_note, updated_at = now()
   WHERE id = r.id RETURNING * INTO r;
  RETURN r;
END $$;

-- ─── 3. nothing (more) will be bought on it ───────────────────
CREATE OR REPLACE FUNCTION public.close_purchase_request(p_id uuid, p_reason text)
RETURNS purchase_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r purchase_requests%ROWTYPE;
BEGIN
  SELECT * INTO r FROM purchase_requests
   WHERE id = p_id AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase request not found'; END IF;
  IF NOT public.can_write() OR (r.created_by IS DISTINCT FROM auth.uid() AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN'])) THEN
    RAISE EXCEPTION 'Only the person who raised this request, or an admin, can close it' USING ERRCODE = '42501';
  END IF;
  IF r.status NOT IN ('PENDING', 'APPROVED') THEN RAISE EXCEPTION 'Request % is already %', r.request_number, lower(r.status); END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Write why (at least 5 letters)'; END IF;
  UPDATE purchase_requests SET closed_by = auth.uid(), closed_at = now(), close_reason = left(btrim(p_reason), 500), updated_at = now(),
         status = CASE WHEN EXISTS (SELECT 1 FROM vw_purchase_request_lines v WHERE v.request_id = r.id AND v.ordered_qty > 0) THEN 'CLOSED' ELSE 'CANCELLED' END
   WHERE id = r.id RETURNING * INTO r;
  RETURN r;
END $$;

-- ─── 4. purchase orders ───────────────────────────────────────
-- A user (not a database function) never writes the waiver, and a sent order is final except for its later statuses.
CREATE OR REPLACE FUNCTION public.trg_po_guard()
RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    IF NEW.status::text <> 'DRAFT' THEN RAISE EXCEPTION 'A purchase order starts as a draft'; END IF;
    NEW.request_waived_by := NULL; NEW.request_waived_at := NULL; NEW.request_waived_reason := NULL;
    RETURN NEW;
  END IF;
  NEW.request_waived_by := OLD.request_waived_by; NEW.request_waived_at := OLD.request_waived_at; NEW.request_waived_reason := OLD.request_waived_reason;
  IF OLD.status::text = 'CANCELLED' AND NEW.status IS DISTINCT FROM OLD.status THEN
    RAISE EXCEPTION 'Order % is cancelled: make a new one', OLD.po_number;
  END IF;
  IF OLD.status::text <> 'DRAFT' AND (NEW.status::text = 'DRAFT' OR NEW.supplier_id IS DISTINCT FROM OLD.supplier_id
       OR (NEW.tenant_id, NEW.organisation_id) IS DISTINCT FROM (OLD.tenant_id, OLD.organisation_id)) THEN
    RAISE EXCEPTION 'Order % was already sent: cancel it and make a new one', OLD.po_number;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_po_guard ON public.purchase_orders;
CREATE TRIGGER b_po_guard BEFORE INSERT OR UPDATE ON public.purchase_orders FOR EACH ROW EXECUTE FUNCTION public.trg_po_guard();

CREATE OR REPLACE FUNCTION public.trg_po_line_guard()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po purchase_orders%ROWTYPE; rl purchase_request_lines%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' THEN
    IF (NEW.po_id, NEW.product_id, NEW.ordered_qty, NEW.unit_of_measure, NEW.unit_price, NEW.discount_percent, NEW.gst_rate, NEW.request_line_id)
       IS NOT DISTINCT FROM
       (OLD.po_id, OLD.product_id, OLD.ordered_qty, OLD.unit_of_measure, OLD.unit_price, OLD.discount_percent, OLD.gst_rate, OLD.request_line_id) THEN
      RETURN NEW;
    END IF;
    IF NEW.po_id IS DISTINCT FROM OLD.po_id THEN RAISE EXCEPTION 'A line stays on its own order'; END IF;
  END IF;
  -- the lock makes a change wait for (and then see) an order that is being sent
  SELECT * INTO po FROM purchase_orders WHERE id = NEW.po_id FOR UPDATE;
  IF po.status::text <> 'DRAFT' THEN RAISE EXCEPTION 'Order % was already sent: its lines cannot be changed', po.po_number; END IF;
  IF NEW.request_line_id IS NOT NULL THEN
    SELECT * INTO rl FROM purchase_request_lines WHERE id = NEW.request_line_id AND tenant_id = po.tenant_id AND organisation_id = po.organisation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Line %: purchase request not found', NEW.line_no; END IF;
    -- so the lines of a request that can still be corrected are never in use
    IF NOT EXISTS (SELECT 1 FROM purchase_requests WHERE id = rl.request_id AND status = 'APPROVED') THEN
      RAISE EXCEPTION 'Line %: the purchase request is not approved', NEW.line_no;
    END IF;
    IF rl.product_id <> NEW.product_id THEN RAISE EXCEPTION 'Line %: another product than on the purchase request', NEW.line_no; END IF;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_po_line_guard ON public.purchase_order_lines;
CREATE TRIGGER b_po_line_guard BEFORE INSERT OR UPDATE ON public.purchase_order_lines FOR EACH ROW EXECUTE FUNCTION public.trg_po_line_guard();

CREATE OR REPLACE FUNCTION public.trg_po_needs_request()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE l record;
BEGIN
  IF auth.uid() IS NULL OR OLD.status::text <> 'DRAFT' OR NEW.status::text IN ('DRAFT', 'CANCELLED') THEN RETURN NEW; END IF;
  IF NOT EXISTS (SELECT 1 FROM purchase_order_lines WHERE po_id = NEW.id) THEN RAISE EXCEPTION 'Order % has no products', NEW.po_number; END IF;
  IF NEW.request_waived_by IS NOT NULL THEN RETURN NEW; END IF;

  -- two orders on the same request are checked one after the other
  PERFORM 1 FROM purchase_requests r
    WHERE r.id IN (SELECT rl.request_id FROM purchase_order_lines pl JOIN purchase_request_lines rl ON rl.id = pl.request_line_id WHERE pl.po_id = NEW.id)
    ORDER BY r.id FOR UPDATE;

  SELECT p.name INTO l FROM purchase_order_lines pl JOIN products p ON p.id = pl.product_id
   WHERE pl.po_id = NEW.id AND pl.request_line_id IS NULL ORDER BY pl.line_no LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'No approved purchase request for % on order %: raise one under Purchases, Purchase Requests, or ask an admin to send the order', l.name, NEW.po_number;
  END IF;
  FOR l IN SELECT p.name, v.request_number, v.status, v.approved_qty, v.ordered_qty, v.unit_of_measure AS uom, sum(pl.ordered_qty) AS qty,
                  bool_or(upper(btrim(pl.unit_of_measure)) <> upper(btrim(v.unit_of_measure))) AS other_unit
             FROM purchase_order_lines pl JOIN products p ON p.id = pl.product_id
             JOIN vw_purchase_request_lines v ON v.id = pl.request_line_id
            WHERE pl.po_id = NEW.id
            GROUP BY p.name, v.id, v.request_number, v.status, v.approved_qty, v.ordered_qty, v.unit_of_measure
            ORDER BY p.name
  LOOP
    IF l.status <> 'APPROVED' THEN RAISE EXCEPTION 'Purchase request % is % - order % cannot be sent on it', l.request_number, lower(l.status), NEW.po_number; END IF;
    IF l.other_unit THEN RAISE EXCEPTION '% was approved in %: use the same unit on the order', l.name, l.uom; END IF;
    IF l.qty + l.ordered_qty > COALESCE(l.approved_qty, 0) THEN
      RAISE EXCEPTION 'Purchase request %: % % of % approved, % already ordered - this order asks for %', l.request_number,
        trim_scale(COALESCE(l.approved_qty, 0)), l.uom, l.name, trim_scale(l.ordered_qty), trim_scale(l.qty);
    END IF;
  END LOOP;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS e_po_needs_request ON public.purchase_orders;
CREATE TRIGGER e_po_needs_request BEFORE UPDATE OF status ON public.purchase_orders FOR EACH ROW EXECUTE FUNCTION public.trg_po_needs_request();

CREATE OR REPLACE FUNCTION public.send_po_without_request(p_po uuid, p_reason text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE po purchase_orders%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can send an order without an approved request' USING ERRCODE = '42501';
  END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Write the reason for sending it without an approved request (at least 10 letters)'; END IF;
  SELECT * INTO po FROM purchase_orders WHERE id = p_po AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase order not found'; END IF;
  IF po.status::text <> 'DRAFT' THEN RAISE EXCEPTION 'Order % is already %', po.po_number, lower(replace(po.status::text, '_', ' ')); END IF;
  UPDATE purchase_orders SET status = 'SENT', request_waived_by = auth.uid(), request_waived_at = now(),
         request_waived_reason = left(btrim(p_reason), 500), updated_by = auth.uid() WHERE id = po.id;
END $$;

-- ─── 5. list ──────────────────────────────────────────────────
-- one request, or (without an id) the latest 300, those waiting for a decision first. SECURITY DEFINER for the people's names.
CREATE OR REPLACE FUNCTION public.rpt_purchase_requests(p_id uuid DEFAULT NULL)
RETURNS TABLE (id uuid, request_number text, request_date date, needed_by date, supplier_id uuid, supplier_name text, location_id uuid, location_name text,
               reason text, status text, created_by uuid, created_by_name text, decided_by_name text, decided_at timestamptz, decision_note text,
               closed_by_name text, close_reason text, lines jsonb, orders jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH r AS (
    SELECT * FROM purchase_requests q
     WHERE q.tenant_id = public.get_tenant_id() AND q.organisation_id = public._my_org() AND (p_id IS NULL OR q.id = p_id)
     ORDER BY (q.status <> 'PENDING'), (q.status <> 'APPROVED'), q.request_date DESC, q.created_at DESC LIMIT 300)
  SELECT r.id, r.request_number, r.request_date, r.needed_by, r.supplier_id, COALESCE(s.display_name, s.name)::text, r.location_id, lo.name::text,
         r.reason, r.status, r.created_by, uc.full_name::text, ud.full_name::text, r.decided_at, r.decision_note, ux.full_name::text, r.close_reason,
         (SELECT jsonb_agg(jsonb_build_object('id', v.id, 'product_id', v.product_id, 'product', p.name, 'uom', v.unit_of_measure, 'qty', v.qty,
                   'est_rate', v.est_rate, 'note', v.note, 'approved_qty', v.approved_qty, 'ordered_qty', v.ordered_qty, 'draft_qty', v.draft_qty,
                   'remaining_qty', v.remaining_qty,
                   'stock', COALESCE((SELECT sum(sb.balance_qty) FROM stock_balance sb WHERE sb.product_id = v.product_id AND sb.organisation_id = v.organisation_id), 0),
                   'last_rate', (SELECT il.unit_price FROM purchase_invoice_lines il JOIN purchase_invoices i ON i.id = il.invoice_id
                                  WHERE il.product_id = v.product_id AND i.organisation_id = v.organisation_id AND i.status::text = 'POSTED'
                                  ORDER BY i.invoice_date DESC, i.posted_at DESC NULLS LAST LIMIT 1)) ORDER BY v.line_no)
            FROM vw_purchase_request_lines v JOIN products p ON p.id = v.product_id WHERE v.request_id = r.id),
         (SELECT COALESCE(jsonb_agg(DISTINCT jsonb_build_object('po_number', po.po_number, 'status', po.status)), '[]'::jsonb)
            FROM purchase_order_lines pl JOIN purchase_orders po ON po.id = pl.po_id JOIN purchase_request_lines rl ON rl.id = pl.request_line_id
           WHERE rl.request_id = r.id)
    FROM r
    LEFT JOIN parties s ON s.id = r.supplier_id
    LEFT JOIN locations lo ON lo.id = r.location_id
    LEFT JOIN user_profiles uc ON uc.id = r.created_by
    LEFT JOIN user_profiles ud ON ud.id = r.decided_by
    LEFT JOIN user_profiles ux ON ux.id = r.closed_by
   ORDER BY (r.status <> 'PENDING'), (r.status <> 'APPROVED'), r.request_date DESC, r.created_at DESC
$$;

REVOKE ALL ON FUNCTION public.trg_po_guard(), public.trg_po_line_guard(), public.trg_po_needs_request() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.save_purchase_request(uuid, text, date, uuid, uuid, jsonb), public.decide_purchase_request(uuid, boolean, jsonb, text),
  public.close_purchase_request(uuid, text), public.send_po_without_request(uuid, text), public.rpt_purchase_requests(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_purchase_request(uuid, text, date, uuid, uuid, jsonb), public.decide_purchase_request(uuid, boolean, jsonb, text),
  public.close_purchase_request(uuid, text), public.send_po_without_request(uuid, text), public.rpt_purchase_requests(uuid) TO authenticated;

-- ─── 6. morning checklist ─────────────────────────────────────
DO $$
DECLARE
  v_def text := pg_get_functiondef('public.rpt_daily_checklist()'::regprocedure);
  v_at  text := 'UNION ALL SELECT ''BANK_UNMATCHED''';
BEGIN
  IF position('PURCHASE_REQUESTS' IN v_def) > 0 THEN RETURN; END IF;
  IF position('ORDER_TASKS' IN v_def) = 0 OR position(v_at IN v_def) = 0 THEN RAISE EXCEPTION '080: apply migration 079 first'; END IF;
  EXECUTE replace(v_def, v_at, 'UNION ALL SELECT ''PURCHASE_REQUESTS'', count(*), min(request_date) FROM purchase_requests
             WHERE organisation_id = (SELECT id FROM org) AND status = ''PENDING''
  UNION ALL SELECT ''REQUESTS_TO_ORDER'', count(DISTINCT request_id), min(request_date) FROM vw_purchase_request_lines
             WHERE organisation_id = (SELECT id FROM org) AND remaining_qty > 0' || E'\n  ' || v_at);
END $$;

SELECT attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
