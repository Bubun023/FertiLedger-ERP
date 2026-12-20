-- ============================================================
-- 061: Phase D - sales return requests, approval gate on credit notes, controlled re-invoicing
--      (docs/srs/agri-wholesale-addendum.md section 3)
--
-- Return Request -> Compliance Verification -> Goods / Custody Verification -> Admin Approval
--   -> Credit Note (linked to the request) -> Fresh Invoice (linked to the request)
--
-- * A posted invoice is never deleted or re-dated (039 already makes it immutable).
-- * A credit note that brings goods back (goods_returned, or reason RETURN_OF_GOODS / GOODS_DEFECTIVE)
--   can only be posted from an APPROVED return request: quantities up to what was verified, back to
--   the exact batch sold, at the location verified. When the goods never came back (held by the buyer,
--   reversal only) the credit note cannot bring stock in. Credit notes without a request are value
--   adjustments only (price / discount / excess billed), with no goods.
-- * A fresh invoice linked to a request posts only after the request is credited, only for goods that
--   actually came back, not dated before the credit note, not above the credited quantity, at the
--   current GST rate; re-invoicing the SAME buyer needs an admin override with a written approval
--   reference (product-owner decision: only admins release blocked / special cases).
-- * Buyer eligibility is rechecked by the normal sale checks (057/058); stock availability by posting.
-- ============================================================

-- ── 1. Return requests ────────────────────────────────────────
CREATE TABLE IF NOT EXISTS sales_return_requests (
  id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            uuid NOT NULL REFERENCES tenants(id),
  organisation_id      uuid NOT NULL REFERENCES organisations(id),
  request_no           text NOT NULL,
  original_invoice_id  uuid NOT NULL REFERENCES sales_invoices(id),
  customer_id          uuid REFERENCES parties(id),
  request_date         date NOT NULL,
  reason_code          text NOT NULL CHECK (reason_code IN ('NOT_SOLD', 'DAMAGED', 'QUALITY', 'WRONG_PRODUCT', 'EXCESS_SUPPLY',
                                                            'SUBSIDY_NOT_COMPLETED', 'PRICE_DISPUTE', 'OTHER')),
  reason_detail        text NOT NULL,
  party_letter_ref     text NOT NULL,
  goods_delivered      boolean NOT NULL,
  buyer_sold_any       boolean NOT NULL DEFAULT false,
  goods_marketable     boolean NOT NULL DEFAULT true,
  buyer_itc_claimed    boolean NOT NULL DEFAULT false,
  current_location_note text,
  subsidy_pos_status   text,
  -- compliance verification
  compliance_status    text NOT NULL DEFAULT 'PENDING' CHECK (compliance_status IN ('PENDING', 'VERIFIED', 'FAILED')),
  ifms_status          text CHECK (ifms_status IN ('NOT_APPLICABLE', 'NOT_ACKNOWLEDGED', 'CORRECTION_REQUESTED', 'CORRECTED')),
  ifms_correction_ref  text,
  itc_declaration_ref  text,
  compliance_note      text,
  compliance_by        uuid REFERENCES auth.users(id),
  compliance_at        timestamptz,
  -- goods / custody verification
  custody_status       text NOT NULL DEFAULT 'PENDING' CHECK (custody_status IN ('PENDING', 'VERIFIED')),
  actual_status        text CHECK (actual_status IN ('RETURNED_PHYSICALLY', 'NEVER_DISPATCHED', 'HELD_BY_BUYER', 'PARTLY_SOLD', 'REVERSAL_ONLY')),
  return_location_id   uuid REFERENCES locations(id),
  custody_note         text,
  custody_by           uuid REFERENCES auth.users(id),
  custody_at           timestamptz,
  -- decision
  status               text NOT NULL DEFAULT 'SUBMITTED' CHECK (status IN ('SUBMITTED', 'APPROVED', 'REJECTED', 'CREDITED')),
  approval_authority   text,
  approval_note        text,
  approved_by          uuid REFERENCES auth.users(id),
  approved_at          timestamptz,
  rejection_note       text,
  rejected_by          uuid REFERENCES auth.users(id),
  rejected_at          timestamptz,
  credited_at          timestamptz,
  created_at           timestamptz NOT NULL DEFAULT now(),
  created_by           uuid REFERENCES auth.users(id),
  CONSTRAINT uq_return_request_no UNIQUE (tenant_id, request_no)
);
CREATE INDEX IF NOT EXISTS idx_srr_invoice ON sales_return_requests(original_invoice_id);
CREATE INDEX IF NOT EXISTS idx_srr_party ON sales_return_requests(tenant_id, customer_id, request_date);

CREATE TABLE IF NOT EXISTS sales_return_request_lines (
  id                      uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id               uuid NOT NULL REFERENCES tenants(id),
  request_id              uuid NOT NULL REFERENCES sales_return_requests(id) ON DELETE CASCADE,
  original_line_id        uuid NOT NULL REFERENCES sales_invoice_lines(id),
  product_id              uuid NOT NULL REFERENCES products(id),
  batch_id                uuid REFERENCES batch_register(id),
  invoiced_qty            numeric(15,3) NOT NULL,
  previously_returned_qty numeric(15,3) NOT NULL DEFAULT 0,
  requested_qty           numeric(15,3) NOT NULL CHECK (requested_qty > 0),
  sold_by_buyer_qty       numeric(15,3) NOT NULL DEFAULT 0 CHECK (sold_by_buyer_qty >= 0),
  verified_qty            numeric(15,3) CHECK (verified_qty IS NULL OR verified_qty >= 0),
  CONSTRAINT uq_srr_line UNIQUE (request_id, original_line_id)
);

ALTER TABLE credit_notes   ADD COLUMN IF NOT EXISTS return_request_id       uuid REFERENCES sales_return_requests(id);
ALTER TABLE sales_invoices ADD COLUMN IF NOT EXISTS reinvoice_of_request_id uuid REFERENCES sales_return_requests(id);

CREATE TABLE IF NOT EXISTS reinvoice_overrides (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES tenants(id),
  organisation_id uuid NOT NULL REFERENCES organisations(id),
  invoice_id      uuid NOT NULL REFERENCES sales_invoices(id),
  reason          text NOT NULL CHECK (length(btrim(reason)) >= 10),
  approval_ref    text NOT NULL,
  approved_by     uuid REFERENCES auth.users(id),
  approved_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT uq_reinvoice_override UNIQUE (invoice_id)
);

ALTER TABLE sales_return_requests ENABLE ROW LEVEL SECURITY;
ALTER TABLE sales_return_request_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE reinvoice_overrides ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS srr_select ON sales_return_requests;
DROP POLICY IF EXISTS srrl_select ON sales_return_request_lines;
DROP POLICY IF EXISTS rio_select ON reinvoice_overrides;
CREATE POLICY srr_select  ON sales_return_requests      FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY srrl_select ON sales_return_request_lines FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY rio_select  ON reinvoice_overrides        FOR SELECT USING (tenant_id = public.get_tenant_id());

-- ── 2. Create a request ───────────────────────────────────────
-- p_header: {request_date, reason_code, reason_detail, party_letter_ref, goods_delivered, goods_marketable,
--            buyer_itc_claimed, current_location_note, subsidy_pos_status}
-- p_lines:  [{original_line_id, requested_qty, sold_by_buyer_qty}]
CREATE OR REPLACE FUNCTION public.create_return_request(p_invoice_id uuid, p_header jsonb, p_lines jsonb)
RETURNS sales_return_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  inv      sales_invoices%ROWTYPE;
  rq       sales_return_requests%ROWTYPE;
  e        jsonb;
  sil      sales_invoice_lines%ROWTYPE;
  v_id     uuid := gen_random_uuid();
  v_no     text;
  v_date   date;
  v_req    numeric;
  v_sold   numeric;
  v_prev   numeric;
  v_open   numeric;
  v_any_sold boolean := false;
BEGIN
  PERFORM public.require_permission('sales', 'create');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = v_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status <> 'POSTED' THEN RAISE EXCEPTION 'A return can only be requested against a posted invoice'; END IF;
  IF p_header IS NULL THEN RAISE EXCEPTION 'Return details are missing'; END IF;

  v_date := COALESCE(NULLIF(p_header->>'request_date', '')::date, CURRENT_DATE);
  IF v_date > CURRENT_DATE THEN RAISE EXCEPTION 'The request date cannot be in the future'; END IF;
  IF v_date < inv.invoice_date THEN RAISE EXCEPTION 'The request date is before the invoice date (%)', inv.invoice_date; END IF;
  IF COALESCE(p_header->>'reason_code', '') NOT IN ('NOT_SOLD', 'DAMAGED', 'QUALITY', 'WRONG_PRODUCT', 'EXCESS_SUPPLY',
                                                    'SUBSIDY_NOT_COMPLETED', 'PRICE_DISPUTE', 'OTHER') THEN
    RAISE EXCEPTION 'Choose the reason for the return';
  END IF;
  IF length(btrim(COALESCE(p_header->>'reason_detail', ''))) < 10 THEN
    RAISE EXCEPTION 'Describe the reason in at least 10 characters';
  END IF;
  IF COALESCE(btrim(p_header->>'party_letter_ref'), '') = '' THEN
    RAISE EXCEPTION 'Give the reference of the party''s request letter';
  END IF;
  IF p_header->>'goods_delivered' IS NULL THEN RAISE EXCEPTION 'Say whether the goods were delivered'; END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Choose at least one invoice line to return';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('srr:' || v_tenant::text, 0));
  SELECT 'SRR-' || lpad((COUNT(*) + 1)::text, 5, '0') INTO v_no FROM sales_return_requests WHERE tenant_id = v_tenant;

  INSERT INTO sales_return_requests (id, tenant_id, organisation_id, request_no, original_invoice_id, customer_id, request_date,
                                     reason_code, reason_detail, party_letter_ref, goods_delivered, goods_marketable,
                                     buyer_itc_claimed, current_location_note, subsidy_pos_status, created_by)
  VALUES (v_id, v_tenant, inv.organisation_id, v_no, inv.id, inv.customer_id, v_date,
          p_header->>'reason_code', btrim(p_header->>'reason_detail'), btrim(p_header->>'party_letter_ref'),
          (p_header->>'goods_delivered')::boolean, COALESCE((p_header->>'goods_marketable')::boolean, true),
          COALESCE((p_header->>'buyer_itc_claimed')::boolean, false),
          NULLIF(btrim(p_header->>'current_location_note'), ''), NULLIF(btrim(p_header->>'subsidy_pos_status'), ''), auth.uid());

  FOR e IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    SELECT * INTO sil FROM sales_invoice_lines WHERE id = NULLIF(e->>'original_line_id', '')::uuid AND invoice_id = inv.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'A return line is not a line of invoice %', inv.invoice_number; END IF;
    v_req  := NULLIF(e->>'requested_qty', '')::numeric;
    v_sold := COALESCE(NULLIF(e->>'sold_by_buyer_qty', '')::numeric, 0);
    IF v_req IS NULL OR v_req <= 0 THEN RAISE EXCEPTION 'Each return line needs a quantity above zero'; END IF;
    IF v_sold < 0 THEN RAISE EXCEPTION 'Quantity sold by the buyer cannot be negative'; END IF;
    IF v_sold > 0 THEN v_any_sold := true; END IF;

    SELECT COALESCE(SUM(l.return_qty), 0) INTO v_prev
      FROM credit_note_lines l JOIN credit_notes c ON c.id = l.credit_note_id
     WHERE l.original_line_id = sil.id AND c.status = 'POSTED';
    SELECT COALESCE(SUM(COALESCE(x.verified_qty, x.requested_qty)), 0) INTO v_open
      FROM sales_return_request_lines x JOIN sales_return_requests r ON r.id = x.request_id
     WHERE x.original_line_id = sil.id AND r.status IN ('SUBMITTED', 'APPROVED') AND r.id <> v_id;
    IF v_req + v_sold > sil.qty - v_prev - v_open THEN
      RAISE EXCEPTION 'Line %: % to return + % sold by the buyer is more than the % still open on the invoice (% sold, % already credited, % on other open requests)',
        sil.line_no, trim_scale(v_req), trim_scale(v_sold), trim_scale(sil.qty - v_prev - v_open), trim_scale(sil.qty), trim_scale(v_prev), trim_scale(v_open);
    END IF;

    INSERT INTO sales_return_request_lines (tenant_id, request_id, original_line_id, product_id, batch_id, invoiced_qty,
                                            previously_returned_qty, requested_qty, sold_by_buyer_qty)
    VALUES (v_tenant, v_id, sil.id, sil.product_id, sil.batch_id, sil.qty, v_prev, v_req, v_sold);
  END LOOP;

  UPDATE sales_return_requests SET buyer_sold_any = v_any_sold WHERE id = v_id RETURNING * INTO rq;
  RETURN rq;
END $$;

-- ── 3. Compliance verification (iFMS / PoS status, buyer ITC) ─
CREATE OR REPLACE FUNCTION public.verify_return_compliance(
  p_request uuid, p_passed boolean, p_note text, p_ifms_status text,
  p_ifms_ref text DEFAULT NULL, p_itc_declaration_ref text DEFAULT NULL)
RETURNS sales_return_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  rq sales_return_requests%ROWTYPE;
BEGIN
  PERFORM public.require_permission('fms', 'approve');
  SELECT * INTO rq FROM sales_return_requests WHERE id = p_request AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return request not found'; END IF;
  IF rq.status <> 'SUBMITTED' OR rq.compliance_status <> 'PENDING' THEN
    RAISE EXCEPTION 'Compliance has already been checked on % (status %)', rq.request_no, rq.status;
  END IF;

  IF p_passed IS NOT TRUE THEN
    IF length(btrim(COALESCE(p_note, ''))) < 10 THEN RAISE EXCEPTION 'Explain why the return fails compliance (at least 10 characters)'; END IF;
    UPDATE sales_return_requests SET compliance_status = 'FAILED', compliance_note = btrim(p_note), compliance_by = auth.uid(),
           compliance_at = now(), status = 'REJECTED', rejection_note = 'Compliance: ' || btrim(p_note),
           rejected_by = auth.uid(), rejected_at = now()
     WHERE id = p_request RETURNING * INTO rq;
    RETURN rq;
  END IF;

  IF p_ifms_status IS NULL OR p_ifms_status NOT IN ('NOT_APPLICABLE', 'NOT_ACKNOWLEDGED', 'CORRECTION_REQUESTED', 'CORRECTED') THEN
    RAISE EXCEPTION 'Give the iFMS / PoS status of the original sale';
  END IF;
  IF p_ifms_status IN ('CORRECTION_REQUESTED', 'CORRECTED') AND COALESCE(btrim(p_ifms_ref), '') = '' THEN
    RAISE EXCEPTION 'Give the reference of the iFMS / PoS correction (only the official correction process may change iFMS)';
  END IF;
  IF rq.buyer_itc_claimed AND COALESCE(btrim(p_itc_declaration_ref), '') = '' THEN
    RAISE EXCEPTION 'The buyer claimed input tax credit: record the reference of their ITC reversal declaration';
  END IF;

  UPDATE sales_return_requests SET compliance_status = 'VERIFIED', ifms_status = p_ifms_status,
         ifms_correction_ref = NULLIF(btrim(p_ifms_ref), ''), itc_declaration_ref = NULLIF(btrim(p_itc_declaration_ref), ''),
         compliance_note = NULLIF(btrim(p_note), ''), compliance_by = auth.uid(), compliance_at = now()
   WHERE id = p_request RETURNING * INTO rq;
  RETURN rq;
END $$;

-- ── 4. Goods / custody verification (what actually happened) ──
-- p_lines: [{line_id, verified_qty}] for every request line
CREATE OR REPLACE FUNCTION public.verify_return_custody(
  p_request uuid, p_actual_status text, p_return_location uuid, p_lines jsonb, p_note text DEFAULT NULL)
RETURNS sales_return_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  rq       sales_return_requests%ROWTYPE;
  l        locations%ROWTYPE;
  x        sales_return_request_lines%ROWTYPE;
  v_q      numeric;
  v_back   boolean;
  v_diff   boolean := false;
  v_total  numeric := 0;
BEGIN
  PERFORM public.require_permission('inventory', 'post');
  SELECT * INTO rq FROM sales_return_requests WHERE id = p_request AND tenant_id = v_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return request not found'; END IF;
  IF rq.status <> 'SUBMITTED' OR rq.custody_status <> 'PENDING' THEN
    RAISE EXCEPTION 'The goods have already been verified on % (status %)', rq.request_no, rq.status;
  END IF;
  IF p_actual_status IS NULL OR p_actual_status NOT IN ('RETURNED_PHYSICALLY', 'NEVER_DISPATCHED', 'HELD_BY_BUYER', 'PARTLY_SOLD', 'REVERSAL_ONLY') THEN
    RAISE EXCEPTION 'Choose what actually happened to the goods';
  END IF;
  IF p_actual_status = 'NEVER_DISPATCHED' AND rq.goods_delivered THEN
    RAISE EXCEPTION 'The request says the goods were delivered, so they cannot be "never dispatched"';
  END IF;
  IF p_actual_status <> 'NEVER_DISPATCHED' AND NOT rq.goods_delivered THEN
    RAISE EXCEPTION 'The request says the goods were never delivered: the actual status must be "never dispatched"';
  END IF;
  IF p_actual_status = 'PARTLY_SOLD' AND NOT EXISTS (SELECT 1 FROM sales_return_request_lines WHERE request_id = p_request AND sold_by_buyer_qty > 0) THEN
    RAISE EXCEPTION '"Partly sold" needs the quantity the buyer sold on the request lines';
  END IF;

  v_back := p_actual_status IN ('RETURNED_PHYSICALLY', 'NEVER_DISPATCHED', 'PARTLY_SOLD');
  IF v_back THEN
    SELECT * INTO l FROM locations WHERE id = p_return_location AND tenant_id = v_tenant AND organisation_id = rq.organisation_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Choose the location the goods are back at'; END IF;
    IF NOT rq.goods_marketable AND l.location_type::text NOT IN ('DAMAGED', 'QUARANTINE', 'EXPIRED') THEN
      RAISE EXCEPTION 'The goods are not marketable: return them to a damaged / quarantine location, not "%"', l.name;
    END IF;
  ELSE
    IF p_return_location IS NOT NULL THEN RAISE EXCEPTION 'No goods came back, so there is no return location'; END IF;
    IF length(btrim(COALESCE(p_note, ''))) < 10 THEN
      RAISE EXCEPTION 'Explain the invoice reversal without goods (at least 10 characters)';
    END IF;
  END IF;

  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN RAISE EXCEPTION 'Give the verified quantity of every line'; END IF;
  FOR x IN SELECT * FROM sales_return_request_lines WHERE request_id = p_request LOOP
    SELECT NULLIF(e->>'verified_qty', '')::numeric INTO v_q FROM jsonb_array_elements(p_lines) e
     WHERE NULLIF(e->>'line_id', '')::uuid = x.id LIMIT 1;
    IF v_q IS NULL THEN RAISE EXCEPTION 'Give the verified quantity of every line'; END IF;
    IF v_q < 0 THEN RAISE EXCEPTION 'Verified quantities cannot be negative'; END IF;
    IF v_q > x.requested_qty THEN
      RAISE EXCEPTION 'Verified quantity (%) is more than requested (%)', trim_scale(v_q), trim_scale(x.requested_qty);
    END IF;
    IF v_q <> x.requested_qty THEN v_diff := true; END IF;
    v_total := v_total + v_q;
    UPDATE sales_return_request_lines SET verified_qty = v_q WHERE id = x.id;
  END LOOP;
  IF v_total = 0 THEN RAISE EXCEPTION 'Nothing was verified: reject the request instead'; END IF;
  IF v_diff AND length(btrim(COALESCE(p_note, ''))) < 5 THEN
    RAISE EXCEPTION 'The verified quantities differ from the request: give a note';
  END IF;

  UPDATE sales_return_requests SET custody_status = 'VERIFIED', actual_status = p_actual_status,
         return_location_id = CASE WHEN v_back THEN p_return_location END,
         custody_note = NULLIF(btrim(p_note), ''), custody_by = auth.uid(), custody_at = now()
   WHERE id = p_request RETURNING * INTO rq;
  RETURN rq;
END $$;

-- ── 5. Approval (admin only) and rejection ────────────────────
CREATE OR REPLACE FUNCTION public.approve_return_request(p_request uuid, p_authority text, p_note text)
RETURNS sales_return_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  rq sales_return_requests%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve a sales return';
  END IF;
  SELECT * INTO rq FROM sales_return_requests WHERE id = p_request AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return request not found'; END IF;
  IF rq.status <> 'SUBMITTED' THEN RAISE EXCEPTION 'Return request % is %', rq.request_no, rq.status; END IF;
  IF rq.compliance_status <> 'VERIFIED' THEN RAISE EXCEPTION 'Compliance has not been verified on % yet', rq.request_no; END IF;
  IF rq.custody_status <> 'VERIFIED' THEN RAISE EXCEPTION 'The goods have not been verified on % yet', rq.request_no; END IF;
  IF COALESCE(btrim(p_authority), '') = '' THEN RAISE EXCEPTION 'Give the approving authority (name / designation)'; END IF;
  IF length(btrim(COALESCE(p_note, ''))) < 10 THEN RAISE EXCEPTION 'Give an approval note of at least 10 characters'; END IF;
  UPDATE sales_return_requests SET status = 'APPROVED', approval_authority = btrim(p_authority), approval_note = btrim(p_note),
         approved_by = auth.uid(), approved_at = now()
   WHERE id = p_request RETURNING * INTO rq;
  RETURN rq;
END $$;

CREATE OR REPLACE FUNCTION public.reject_return_request(p_request uuid, p_note text)
RETURNS sales_return_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  rq sales_return_requests%ROWTYPE;
BEGIN
  PERFORM public.require_permission('sales', 'approve');
  SELECT * INTO rq FROM sales_return_requests WHERE id = p_request AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return request not found'; END IF;
  IF rq.status NOT IN ('SUBMITTED', 'APPROVED') THEN RAISE EXCEPTION 'Return request % is already %', rq.request_no, rq.status; END IF;
  IF EXISTS (SELECT 1 FROM credit_notes WHERE return_request_id = p_request AND status = 'DRAFT') THEN
    RAISE EXCEPTION 'Cancel the draft credit note of % first', rq.request_no;
  END IF;
  IF length(btrim(COALESCE(p_note, ''))) < 10 THEN RAISE EXCEPTION 'Explain the rejection (at least 10 characters)'; END IF;
  UPDATE sales_return_requests SET status = 'REJECTED', rejection_note = btrim(p_note), rejected_by = auth.uid(), rejected_at = now()
   WHERE id = p_request RETURNING * INTO rq;
  RETURN rq;
END $$;

-- ── 6. Gate on post_credit_note ───────────────────────────────
CREATE OR REPLACE FUNCTION public.require_return_approval(p_cn_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  cn     credit_notes%ROWTYPE;
  rq     sales_return_requests%ROWTYPE;
  v_back boolean;
  r      record;
BEGIN
  SELECT * INTO cn FROM credit_notes WHERE id = p_cn_id;
  IF NOT FOUND THEN RETURN; END IF;     -- post_credit_note reports it

  IF cn.return_request_id IS NULL THEN
    IF cn.goods_returned OR cn.reason::text IN ('RETURN_OF_GOODS', 'GOODS_DEFECTIVE') THEN
      RAISE EXCEPTION 'A sales return needs an approved return request (Sales > Sales Returns). Credit notes without one are value adjustments only (price, discount, excess billed) with no goods returned.';
    END IF;
    RETURN;
  END IF;

  SELECT * INTO rq FROM sales_return_requests WHERE id = cn.return_request_id AND tenant_id = cn.tenant_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return request not found'; END IF;
  IF rq.original_invoice_id <> cn.original_invoice_id THEN
    RAISE EXCEPTION 'The credit note and return request % are for different invoices', rq.request_no;
  END IF;
  IF rq.status <> 'APPROVED' THEN
    RAISE EXCEPTION 'Return request % is %: only an approved request can be credited', rq.request_no, rq.status;
  END IF;

  v_back := rq.actual_status IN ('RETURNED_PHYSICALLY', 'NEVER_DISPATCHED', 'PARTLY_SOLD');
  IF cn.goods_returned AND NOT v_back THEN
    RAISE EXCEPTION 'No goods came back on return request % (%): the credit note cannot bring stock in', rq.request_no, rq.actual_status;
  END IF;
  IF v_back AND NOT cn.goods_returned THEN
    RAISE EXCEPTION 'Goods came back on return request %: the credit note must take them back into stock', rq.request_no;
  END IF;
  IF v_back AND cn.return_to_location IS DISTINCT FROM rq.return_location_id THEN
    RAISE EXCEPTION 'The goods must go back to the location verified on return request %', rq.request_no;
  END IF;
  IF EXISTS (SELECT 1 FROM credit_note_lines l
              WHERE l.credit_note_id = p_cn_id
                AND (l.original_line_id IS NULL
                     OR NOT EXISTS (SELECT 1 FROM sales_return_request_lines x WHERE x.request_id = rq.id AND x.original_line_id = l.original_line_id))) THEN
    RAISE EXCEPTION 'Every credit note line must be a line of return request %', rq.request_no;
  END IF;
  IF v_back AND EXISTS (SELECT 1 FROM credit_note_lines l JOIN sales_invoice_lines s ON s.id = l.original_line_id
                         WHERE l.credit_note_id = p_cn_id AND (l.batch_id IS DISTINCT FROM s.batch_id OR l.product_id <> s.product_id)) THEN
    RAISE EXCEPTION 'Returned goods must go back to the product and batch they were sold from';
  END IF;
  FOR r IN SELECT l.original_line_id, SUM(l.return_qty) AS q, MAX(x.verified_qty) AS verified
             FROM credit_note_lines l JOIN sales_return_request_lines x ON x.request_id = rq.id AND x.original_line_id = l.original_line_id
            WHERE l.credit_note_id = p_cn_id GROUP BY l.original_line_id LOOP
    IF r.q > COALESCE(r.verified, 0) THEN
      RAISE EXCEPTION 'Credit note quantity (%) is more than the % verified on return request %', trim_scale(r.q), trim_scale(COALESCE(r.verified, 0)), rq.request_no;
    END IF;
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.require_return_approval(uuid) FROM PUBLIC, anon, authenticated;

DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.post_credit_note(uuid)'::regprocedure);
  IF def LIKE '%require_return_approval%' THEN RETURN; END IF;
  IF def ~ 'PERFORM public\.require_permission\([^;]*\);' THEN
    newdef := regexp_replace(def, '(PERFORM public\.require_permission\([^;]*\);)(\r?\n)',
                             '\1\2  PERFORM public.require_return_approval(p_cn_id);\2');
  ELSE
    newdef := regexp_replace(def, '(\r?\n)BEGIN(\r?\n)', '\1BEGIN\2  PERFORM public.require_return_approval(p_cn_id);\2');
  END IF;
  IF newdef NOT LIKE '%require_return_approval%' THEN RAISE EXCEPTION 'Could not place the return check in post_credit_note'; END IF;
  EXECUTE newdef;
END $$;

-- a posted credit note closes its request
CREATE OR REPLACE FUNCTION public.trg_credit_note_closes_return()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status = 'POSTED' AND OLD.status IS DISTINCT FROM 'POSTED' AND NEW.return_request_id IS NOT NULL THEN
    UPDATE sales_return_requests SET status = 'CREDITED', credited_at = now() WHERE id = NEW.return_request_id;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS trg_credit_note_closes_return ON credit_notes;
CREATE TRIGGER trg_credit_note_closes_return AFTER UPDATE OF status ON credit_notes
  FOR EACH ROW EXECUTE FUNCTION public.trg_credit_note_closes_return();

-- ── 7. Controlled re-invoicing ────────────────────────────────
CREATE OR REPLACE FUNCTION public.require_reinvoice_rules(p_invoice_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv     sales_invoices%ROWTYPE;
  rq      sales_return_requests%ROWTYPE;
  v_cn_dt date;
  r       record;
  v_cred  numeric;
  v_done  numeric;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id;
  IF NOT FOUND OR inv.reinvoice_of_request_id IS NULL THEN RETURN; END IF;

  SELECT * INTO rq FROM sales_return_requests WHERE id = inv.reinvoice_of_request_id AND tenant_id = inv.tenant_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Return request not found'; END IF;
  IF rq.status <> 'CREDITED' THEN
    RAISE EXCEPTION 'A fresh invoice can only be posted after return request % is approved and credited (now %)', rq.request_no, rq.status;
  END IF;
  IF rq.actual_status NOT IN ('RETURNED_PHYSICALLY', 'NEVER_DISPATCHED', 'PARTLY_SOLD') THEN
    RAISE EXCEPTION 'No goods came back on return request % (%): there is nothing to re-invoice', rq.request_no, rq.actual_status;
  END IF;
  SELECT MIN(credit_note_date) INTO v_cn_dt FROM credit_notes WHERE return_request_id = rq.id AND status = 'POSTED';
  IF inv.invoice_date < v_cn_dt THEN
    RAISE EXCEPTION 'The fresh invoice cannot be dated before the credit note (%)', v_cn_dt;
  END IF;

  FOR r IN SELECT l.product_id, p.name, SUM(l.qty + COALESCE(l.free_qty, 0)) AS need
             FROM sales_invoice_lines l JOIN products p ON p.id = l.product_id
            WHERE l.invoice_id = p_invoice_id GROUP BY l.product_id, p.name LOOP
    SELECT COALESCE(SUM(cl.return_qty), 0) INTO v_cred
      FROM credit_note_lines cl JOIN credit_notes c ON c.id = cl.credit_note_id
     WHERE c.return_request_id = rq.id AND c.status = 'POSTED' AND cl.product_id = r.product_id;
    IF v_cred = 0 THEN RAISE EXCEPTION '"%" was not returned on request %', r.name, rq.request_no; END IF;
    SELECT COALESCE(SUM(l.qty + COALESCE(l.free_qty, 0)), 0) INTO v_done
      FROM sales_invoice_lines l JOIN sales_invoices s ON s.id = l.invoice_id
     WHERE s.reinvoice_of_request_id = rq.id AND s.status = 'POSTED' AND s.id <> p_invoice_id AND l.product_id = r.product_id;
    IF v_done + r.need > v_cred THEN
      RAISE EXCEPTION 'Re-invoicing % of "%" (% already re-invoiced) is more than the % returned on request %',
        trim_scale(r.need), r.name, trim_scale(v_done), trim_scale(v_cred), rq.request_no;
    END IF;
  END LOOP;

  SELECT p.name, COALESCE(p.gst_rate, 0) AS gst_rate, l.gst_rate AS line_rate INTO r
    FROM sales_invoice_lines l JOIN products p ON p.id = l.product_id
   WHERE l.invoice_id = p_invoice_id AND l.gst_rate <> COALESCE(p.gst_rate, 0) LIMIT 1;
  IF FOUND THEN
    RAISE EXCEPTION 'A fresh invoice must use the current GST rate: "%" is % %%, the invoice has % %%', r.name, r.gst_rate, r.line_rate;
  END IF;

  IF inv.customer_id IS NOT DISTINCT FROM rq.customer_id
     AND NOT EXISTS (SELECT 1 FROM reinvoice_overrides o WHERE o.invoice_id = p_invoice_id) THEN
    RAISE EXCEPTION 'Re-invoicing returned goods to the same buyer needs a senior compliance override: a Super Admin or Branch Admin must record it with the written approval reference';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.require_reinvoice_rules(uuid) FROM PUBLIC, anon, authenticated;

DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);
  IF def LIKE '%require_reinvoice_rules%' THEN RETURN; END IF;
  IF def ~ 'PERFORM public\.require_dispatch_rules\(p_invoice_id\);' THEN
    newdef := regexp_replace(def, '(PERFORM public\.require_dispatch_rules\(p_invoice_id\);)(\r?\n)',
                             '\1\2  PERFORM public.require_reinvoice_rules(p_invoice_id);\2');
  ELSE
    newdef := regexp_replace(def, '(\r?\n)BEGIN(\r?\n)', '\1BEGIN\2  PERFORM public.require_reinvoice_rules(p_invoice_id);\2');
  END IF;
  IF newdef NOT LIKE '%require_reinvoice_rules%' THEN RAISE EXCEPTION 'Could not place the re-invoice check in post_sales_invoice'; END IF;
  EXECUTE newdef;
END $$;

CREATE OR REPLACE FUNCTION public.approve_reinvoice_override(p_invoice_id uuid, p_reason text, p_approval_ref text)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv sales_invoices%ROWTYPE;
  rq  sales_return_requests%ROWTYPE;
BEGIN
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can approve a re-invoice override';
  END IF;
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = public.get_tenant_id();
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status <> 'DRAFT' THEN RAISE EXCEPTION 'Overrides can only be recorded on a draft invoice'; END IF;
  IF inv.reinvoice_of_request_id IS NULL THEN RAISE EXCEPTION 'This invoice is not a re-invoice of a return'; END IF;
  SELECT * INTO rq FROM sales_return_requests WHERE id = inv.reinvoice_of_request_id;
  IF inv.customer_id IS DISTINCT FROM rq.customer_id THEN RAISE EXCEPTION 'The buyer is different from the original buyer: no override is needed'; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 10 THEN RAISE EXCEPTION 'Give a written reason of at least 10 characters'; END IF;
  IF COALESCE(btrim(p_approval_ref), '') = '' THEN
    RAISE EXCEPTION 'Give the reference of the written approval (accountant, company or agriculture authority)';
  END IF;
  INSERT INTO reinvoice_overrides (tenant_id, organisation_id, invoice_id, reason, approval_ref, approved_by)
  VALUES (inv.tenant_id, inv.organisation_id, inv.id, btrim(p_reason), btrim(p_approval_ref), auth.uid())
  ON CONFLICT (invoice_id) DO UPDATE SET reason = EXCLUDED.reason, approval_ref = EXCLUDED.approval_ref,
         approved_by = EXCLUDED.approved_by, approved_at = now();
END $$;

-- ── 8. Return register ────────────────────────────────────────
CREATE OR REPLACE VIEW vw_return_register WITH (security_invoker = true) AS
SELECT rq.tenant_id, rq.organisation_id, rq.id AS request_id, rq.request_no, rq.request_date, rq.status,
       rq.reason_code, rq.reason_detail, rq.party_letter_ref, rq.actual_status,
       rq.compliance_status, rq.custody_status, rq.ifms_status, rq.ifms_correction_ref,
       rq.buyer_itc_claimed, rq.itc_declaration_ref, rq.approval_authority, rq.approved_at,
       si.id AS original_invoice_id, si.invoice_number AS original_invoice_no, si.invoice_date AS original_invoice_date,
       rq.customer_id, COALESCE(p.name, si.customer_name) AS customer_name,
       (SELECT SUM(requested_qty) FROM sales_return_request_lines x WHERE x.request_id = rq.id) AS requested_qty,
       (SELECT SUM(verified_qty)  FROM sales_return_request_lines x WHERE x.request_id = rq.id) AS verified_qty,
       (SELECT SUM(sold_by_buyer_qty) FROM sales_return_request_lines x WHERE x.request_id = rq.id) AS sold_by_buyer_qty,
       cn.id AS credit_note_id, cn.credit_note_number, cn.credit_note_date, cn.total_amount AS credit_amount, cn.status AS credit_note_status,
       (SELECT string_agg(f.invoice_number || ' (' || f.status || ')', ', ' ORDER BY f.invoice_date)
          FROM sales_invoices f WHERE f.reinvoice_of_request_id = rq.id) AS fresh_invoices,
       (SELECT COUNT(*) FROM sales_invoices f WHERE f.reinvoice_of_request_id = rq.id AND f.status = 'POSTED'
           AND f.customer_id IS NOT DISTINCT FROM rq.customer_id) AS same_buyer_reinvoices,
       (SELECT COUNT(*) FROM sales_return_requests o WHERE o.tenant_id = rq.tenant_id AND o.customer_id = rq.customer_id
           AND o.request_date > rq.request_date - 365 AND o.request_date <= rq.request_date) AS party_returns_12m,
       (rq.request_date - si.invoice_date) AS days_after_invoice
  FROM sales_return_requests rq
  JOIN sales_invoices si ON si.id = rq.original_invoice_id
  LEFT JOIN parties p ON p.id = rq.customer_id
  LEFT JOIN LATERAL (SELECT c.* FROM credit_notes c WHERE c.return_request_id = rq.id AND c.status <> 'CANCELLED'
                      ORDER BY (c.status = 'POSTED') DESC, c.created_at DESC LIMIT 1) cn ON true;
GRANT SELECT ON vw_return_register TO authenticated;

-- ── 9. Grants and the read-only guard ─────────────────────────
REVOKE ALL ON sales_return_requests, sales_return_request_lines, reinvoice_overrides FROM anon, authenticated;
GRANT SELECT ON sales_return_requests, sales_return_request_lines, reinvoice_overrides TO authenticated;

REVOKE ALL ON FUNCTION
  public.create_return_request(uuid,jsonb,jsonb),
  public.verify_return_compliance(uuid,boolean,text,text,text,text),
  public.verify_return_custody(uuid,text,uuid,jsonb,text),
  public.approve_return_request(uuid,text,text),
  public.reject_return_request(uuid,text),
  public.approve_reinvoice_override(uuid,text,text)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.create_return_request(uuid,jsonb,jsonb),
  public.verify_return_compliance(uuid,boolean,text,text,text,text),
  public.verify_return_custody(uuid,text,uuid,jsonb,text),
  public.approve_return_request(uuid,text,text),
  public.reject_return_request(uuid,text),
  public.approve_reinvoice_override(uuid,text,text)
TO authenticated;

SELECT public.attach_readonly_guard();
