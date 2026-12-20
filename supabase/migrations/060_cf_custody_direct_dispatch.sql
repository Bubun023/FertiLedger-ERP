-- ============================================================
-- 060: Phase C - C&F ownership and custody, direct dispatch, delivery proof,
--      monthly C&F statement vs iFMS, shortage / damage claims.
--      Also: an admin can unblock a BLOCKED fertilizer sale with a written approval reference
--      (product-owner decision 2026-12-20, docs/srs/agri-wholesale-addendum.md Part 4).
--
-- Rules kept from earlier phases:
--   * nothing here changes stock: differences are reported, and losses are booked separately
--     through a stock adjustment once the claim is decided (053);
--   * new tables are read-only to users; every write goes through a SECURITY DEFINER function.
--
-- 1. is_cf_location_type(): one rule for "held by a C&F agent / third party" (same as 059).
-- 2. vw_stock_custody: owner, custodian, reserved, in transit and available-for-sale per batch.
-- 3. C&F receipt acknowledgement for purchases / memo receipts booked straight into a C&F location
--    (Company invoice -> C&F receipt confirmation -> C&F stock ledger). Shortage / damage opens a claim.
-- 4. cf_claims: shortage, damage and other claims against the supplier / transporter / C&F agent.
-- 5. Direct dispatch: a sales invoice dispatched from a C&F location needs the company delivery order
--    and the C&F withdrawal request number; stock leaves the C&F location only (no movement through
--    our own warehouse). Bill-to = customer_id, ship-to = ship_to_customer_id / ship_to_address.
-- 6. sales_deliveries: delivery proof (who received it, POD / LR reference); vw_dispatch_register.
-- 7. cf_monthly_statements: ERP stock (batch-wise) vs the C&F agent's statement vs iFMS (product-wise),
--    with pending acknowledgements, pending withdrawals, undelivered dispatches, charges and open claims.
-- 8. Sale eligibility override: HOLD as before; BLOCK only with an approval reference.
-- ============================================================

-- ── 1. C&F location rule ──────────────────────────────────────
CREATE OR REPLACE FUNCTION public.is_cf_location_type(p_type text, p_ownership text)
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(p_type IN ('CF_DEPOT', 'THIRD_PARTY', 'COMPANY_DEPOT') OR p_ownership = 'CF_AGENT', false)
$$;
GRANT EXECUTE ON FUNCTION public.is_cf_location_type(text, text) TO authenticated;

-- C&F stock view and confirmations follow the same rule (044 only knew CF_DEPOT / THIRD_PARTY)
CREATE OR REPLACE VIEW vw_cf_stock WITH (security_invoker = true) AS
SELECT
  sb.tenant_id, sb.organisation_id,
  sb.location_id, l.name AS location_name, l.location_type::text AS location_type,
  l.custodian_party_id AS cf_agent_id, a.name AS cf_agent_name,
  l.stock_confirmation_freq_days,
  sb.product_id, p.name AS product_name, p.product_code, p.unit_of_measure,
  sb.batch_id, bt.batch_number, bt.expiry_date,
  sb.balance_qty AS system_qty,
  sb.last_movement_date,
  r.qty_confirmed, r.qty_held AS qty_at_confirmation, r.last_confirmed_date, r.next_confirmation_due,
  r.confirmation_ref, r.discrepancy_noted, r.discrepancy_remarks,
  (sb.balance_qty - COALESCE(r.qty_confirmed, sb.balance_qty)) AS unconfirmed_difference,
  CASE
    WHEN r.id IS NULL                                                    THEN 'NEVER_CONFIRMED'
    WHEN r.next_confirmation_due IS NOT NULL AND r.next_confirmation_due < CURRENT_DATE THEN 'CONFIRMATION_OVERDUE'
    WHEN sb.balance_qty <> r.qty_held                                    THEN 'CHANGED_SINCE_CONFIRMED'
    WHEN r.discrepancy_noted                                             THEN 'DISCREPANCY'
    ELSE 'CONFIRMED'
  END AS confirmation_status
FROM stock_balance sb
JOIN locations l  ON l.id = sb.location_id AND public.is_cf_location_type(l.location_type::text, l.ownership::text)
JOIN products p   ON p.id = sb.product_id
LEFT JOIN batch_register bt ON bt.id = sb.batch_id
LEFT JOIN parties a ON a.id = l.custodian_party_id
LEFT JOIN cf_stock_register r
       ON r.tenant_id = sb.tenant_id AND r.location_id = sb.location_id AND r.product_id = sb.product_id
      AND r.batch_id IS NOT DISTINCT FROM sb.batch_id
WHERE sb.balance_qty <> 0 OR r.id IS NOT NULL;

DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.record_cf_confirmation(uuid,uuid,uuid,numeric,text,text,date)'::regprocedure);
  newdef := replace(def, 'IF l.location_type NOT IN (''CF_DEPOT'', ''THIRD_PARTY'') THEN',
                         'IF NOT public.is_cf_location_type(l.location_type::text, l.ownership::text) THEN');
  IF newdef <> def THEN EXECUTE newdef; END IF;
END $$;

-- ── 2. Ownership and custody ──────────────────────────────────
-- Every unit in the stock ledger is owned by the organisation (accounting owner, GL 1020).
-- custody_type says who physically holds it; available_for_sale excludes reserved and unsaleable stock.
CREATE OR REPLACE VIEW vw_stock_custody WITH (security_invoker = true) AS
WITH res AS (
  SELECT t.tenant_id, t.source_location_id AS location_id, i.product_id, i.source_batch_id AS batch_id,
         SUM(CASE WHEN t.status = 'APPROVED' THEN i.requested_qty ELSE 0 END) AS reserved_qty,
         SUM(CASE WHEN t.status = 'DRAFT'    THEN i.requested_qty ELSE 0 END) AS requested_qty
    FROM stock_transfers t JOIN stock_transfer_items i ON i.transfer_id = t.id
   WHERE t.status IN ('DRAFT', 'APPROVED')
   GROUP BY 1, 2, 3, 4
), onhand AS (
  SELECT sb.*, l.name AS location_name, l.code AS location_code, l.location_type::text AS location_type,
         l.ownership::text AS ownership, l.custodian_party_id,
         public.is_cf_location_type(l.location_type::text, l.ownership::text) AS is_cf,
         b.batch_number, b.expiry_date, b.status::text AS batch_status,
         COALESCE(b.landing_cost_per_unit, b.purchase_rate, p.purchase_price, 0) AS unit_cost,
         COALESCE(r.reserved_qty, 0) AS reserved_qty, COALESCE(r.requested_qty, 0) AS requested_qty,
         (l.location_type::text NOT IN ('DAMAGED', 'EXPIRED', 'QUARANTINE', 'IN_TRANSIT')
          AND COALESCE(b.status::text, 'OPEN') NOT IN ('QUARANTINE', 'EXPIRED', 'RECALLED')
          AND (b.expiry_date IS NULL OR b.expiry_date >= CURRENT_DATE)) AS saleable
    FROM stock_balance sb
    JOIN locations l ON l.id = sb.location_id
    JOIN products p  ON p.id = sb.product_id
    LEFT JOIN batch_register b ON b.id = sb.batch_id
    LEFT JOIN res r ON r.tenant_id = sb.tenant_id AND r.location_id = sb.location_id AND r.product_id = sb.product_id
                   AND r.batch_id IS NOT DISTINCT FROM sb.batch_id
   WHERE sb.balance_qty <> 0
)
SELECT 'ON_HAND'::text AS stock_position,
       h.tenant_id, h.organisation_id, o.legal_name AS owner_name,
       h.location_id, h.location_name, h.location_code, h.location_type,
       CASE WHEN h.location_type = 'CUSTOMER_CONSIGNMENT' THEN 'CUSTOMER'
            WHEN h.is_cf AND h.ownership = 'OWN' THEN 'CF_AGENT'
            ELSE h.ownership END AS custody_type,
       COALESCE(a.name, CASE WHEN NOT h.is_cf AND h.ownership = 'OWN' THEN 'Own staff' END) AS custodian_name,
       h.is_cf,
       h.product_id, p.name AS product_name, p.product_code, p.category::text AS category,
       p.fertilizer_ext->>'fertilizer_grade' AS grade,
       COALESCE((p.fertilizer_ext->>'is_subsidised')::boolean, false) AS is_subsidised,
       p.unit_of_measure,
       h.batch_id, h.batch_number, h.expiry_date, h.batch_status,
       h.balance_qty AS qty,
       h.reserved_qty, h.requested_qty, h.saleable,
       CASE WHEN h.saleable THEN GREATEST(h.balance_qty - h.reserved_qty, 0) ELSE 0 END AS available_for_sale,
       round(h.balance_qty * h.unit_cost, 2) AS value_at_cost,
       NULL::text AS transfer_no
  FROM onhand h
  JOIN organisations o ON o.id = h.organisation_id
  JOIN products p ON p.id = h.product_id
  LEFT JOIN parties a ON a.id = h.custodian_party_id
UNION ALL
SELECT 'IN_TRANSIT', t.tenant_id, t.organisation_id, o.legal_name,
       t.destination_location_id, dl.name, dl.code, dl.location_type::text,
       'IN_TRANSIT', 'In transit from ' || sl.name,
       public.is_cf_location_type(dl.location_type::text, dl.ownership::text),
       i.product_id, p.name, p.product_code, p.category::text,
       p.fertilizer_ext->>'fertilizer_grade',
       COALESCE((p.fertilizer_ext->>'is_subsidised')::boolean, false),
       p.unit_of_measure,
       i.source_batch_id, b.batch_number, b.expiry_date, b.status::text,
       i.dispatched_qty, 0, 0, false, 0,
       round(i.dispatched_qty * COALESCE(NULLIF(i.unit_cost, 0), b.landing_cost_per_unit, b.purchase_rate, 0), 2),
       t.transfer_no
  FROM stock_transfers t
  JOIN stock_transfer_items i ON i.transfer_id = t.id
  JOIN organisations o ON o.id = t.organisation_id
  JOIN locations dl ON dl.id = t.destination_location_id
  JOIN locations sl ON sl.id = t.source_location_id
  JOIN products p ON p.id = i.product_id
  LEFT JOIN batch_register b ON b.id = i.source_batch_id
 WHERE t.status = 'IN_TRANSIT' AND i.dispatched_qty > 0;
GRANT SELECT ON vw_stock_custody TO authenticated;

-- ── 3. Claims (shortage / damage / handling) ──────────────────
CREATE TABLE IF NOT EXISTS cf_claims (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id        uuid NOT NULL REFERENCES tenants(id),
  organisation_id  uuid NOT NULL REFERENCES organisations(id),
  claim_no         text NOT NULL,
  claim_type       text NOT NULL CHECK (claim_type IN ('SHORTAGE', 'DAMAGE', 'SHORTAGE_AND_DAMAGE', 'HANDLING', 'OTHER')),
  location_id      uuid REFERENCES locations(id),
  against_party_id uuid REFERENCES parties(id),
  product_id       uuid REFERENCES products(id),
  batch_id         uuid REFERENCES batch_register(id),
  qty              numeric(15,3) NOT NULL DEFAULT 0 CHECK (qty >= 0),
  claim_value      numeric(15,2) NOT NULL DEFAULT 0 CHECK (claim_value >= 0),
  source           text NOT NULL DEFAULT 'MANUAL' CHECK (source IN ('RECEIPT_ACK', 'MONTHLY_STATEMENT', 'MANUAL')),
  source_id        uuid,
  description      text NOT NULL,
  status           text NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'SUBMITTED', 'SETTLED', 'REJECTED', 'WRITTEN_OFF')),
  submitted_on     date,
  settled_amount   numeric(15,2) CHECK (settled_amount IS NULL OR settled_amount >= 0),
  settlement_ref   text,
  settlement_note  text,
  closed_at        timestamptz,
  closed_by        uuid REFERENCES auth.users(id),
  created_at       timestamptz NOT NULL DEFAULT now(),
  created_by       uuid REFERENCES auth.users(id),
  CONSTRAINT uq_cf_claim_no UNIQUE (tenant_id, claim_no)
);
CREATE INDEX IF NOT EXISTS idx_cf_claims_loc ON cf_claims(tenant_id, location_id, status);
ALTER TABLE cf_claims ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS cf_claims_select ON cf_claims;
CREATE POLICY cf_claims_select ON cf_claims FOR SELECT USING (tenant_id = public.get_tenant_id());

-- internal: numbered claim row (callers have already checked permission and inputs)
CREATE OR REPLACE FUNCTION public._new_cf_claim(
  p_tenant uuid, p_org uuid, p_type text, p_location uuid, p_party uuid, p_product uuid, p_batch uuid,
  p_qty numeric, p_value numeric, p_source text, p_source_id uuid, p_description text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_no text; v_id uuid;
BEGIN
  PERFORM pg_advisory_xact_lock(hashtextextended('cfclaim:' || p_tenant::text, 0));
  SELECT 'CFC-' || lpad((COUNT(*) + 1)::text, 5, '0') INTO v_no FROM cf_claims WHERE tenant_id = p_tenant;
  INSERT INTO cf_claims (tenant_id, organisation_id, claim_no, claim_type, location_id, against_party_id, product_id, batch_id,
                         qty, claim_value, source, source_id, description, created_by)
  VALUES (p_tenant, p_org, v_no, p_type, p_location, p_party, p_product, p_batch,
          COALESCE(p_qty, 0), COALESCE(p_value, 0), p_source, p_source_id, p_description, auth.uid())
  RETURNING id INTO v_id;
  RETURN v_id;
END $$;
REVOKE ALL ON FUNCTION public._new_cf_claim(uuid,uuid,text,uuid,uuid,uuid,uuid,numeric,numeric,text,uuid,text) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.raise_cf_claim(
  p_location uuid, p_against_party uuid, p_type text, p_product uuid, p_batch uuid,
  p_qty numeric, p_value numeric, p_description text)
RETURNS cf_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  v_org    uuid;
  v_id     uuid;
  c        cf_claims%ROWTYPE;
BEGIN
  PERFORM public.require_permission('inventory', 'post');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  IF p_type IS NULL OR p_type NOT IN ('SHORTAGE', 'DAMAGE', 'SHORTAGE_AND_DAMAGE', 'HANDLING', 'OTHER') THEN
    RAISE EXCEPTION 'Unknown claim type %', p_type;
  END IF;
  SELECT organisation_id INTO v_org FROM locations WHERE id = p_location AND tenant_id = v_tenant;
  IF v_org IS NULL THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF p_against_party IS NULL OR NOT EXISTS (SELECT 1 FROM parties WHERE id = p_against_party AND tenant_id = v_tenant) THEN
    RAISE EXCEPTION 'Choose who the claim is against (supplier, transporter or C&F agent)';
  END IF;
  IF p_product IS NOT NULL AND NOT EXISTS (SELECT 1 FROM products WHERE id = p_product AND tenant_id = v_tenant) THEN
    RAISE EXCEPTION 'Product not found';
  END IF;
  IF p_batch IS NOT NULL AND NOT EXISTS (SELECT 1 FROM batch_register WHERE id = p_batch AND tenant_id = v_tenant
                                          AND product_id IS NOT DISTINCT FROM p_product) THEN
    RAISE EXCEPTION 'Batch not found for this product';
  END IF;
  IF COALESCE(p_qty, 0) < 0 OR COALESCE(p_value, 0) < 0 THEN RAISE EXCEPTION 'Quantity and value cannot be negative'; END IF;
  IF COALESCE(p_value, 0) = 0 AND COALESCE(p_qty, 0) = 0 THEN RAISE EXCEPTION 'Give the quantity or the value claimed'; END IF;
  IF length(btrim(COALESCE(p_description, ''))) < 10 THEN
    RAISE EXCEPTION 'Describe the claim in at least 10 characters';
  END IF;

  v_id := public._new_cf_claim(v_tenant, v_org, p_type, p_location, p_against_party, p_product, p_batch,
                               p_qty, p_value, 'MANUAL', NULL, btrim(p_description));
  SELECT * INTO c FROM cf_claims WHERE id = v_id;
  RETURN c;
END $$;

-- OPEN -> SUBMITTED | SETTLED | REJECTED | WRITTEN_OFF ; SUBMITTED -> SETTLED | REJECTED | WRITTEN_OFF.
-- The money is booked through a normal receipt / journal; this only records the outcome.
CREATE OR REPLACE FUNCTION public.update_cf_claim(
  p_claim uuid, p_status text, p_amount numeric DEFAULT NULL, p_ref text DEFAULT NULL, p_note text DEFAULT NULL)
RETURNS cf_claims LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  c        cf_claims%ROWTYPE;
BEGIN
  PERFORM public.require_permission('inventory', 'approve');
  SELECT * INTO c FROM cf_claims WHERE id = p_claim AND tenant_id = v_tenant FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Claim not found'; END IF;
  IF c.status NOT IN ('OPEN', 'SUBMITTED') THEN RAISE EXCEPTION 'Claim % is already %', c.claim_no, c.status; END IF;
  IF p_status IS NULL OR p_status NOT IN ('SUBMITTED', 'SETTLED', 'REJECTED', 'WRITTEN_OFF') THEN
    RAISE EXCEPTION 'A claim can be set to SUBMITTED, SETTLED, REJECTED or WRITTEN_OFF';
  END IF;
  IF p_status = 'SUBMITTED' AND c.status = 'SUBMITTED' THEN RAISE EXCEPTION 'Claim % is already submitted', c.claim_no; END IF;

  IF p_status = 'SUBMITTED' THEN
    IF COALESCE(btrim(p_ref), '') = '' THEN RAISE EXCEPTION 'Give the claim letter / reference number'; END IF;
    UPDATE cf_claims SET status = 'SUBMITTED', submitted_on = CURRENT_DATE, settlement_ref = btrim(p_ref),
           settlement_note = NULLIF(btrim(p_note), '')
     WHERE id = p_claim RETURNING * INTO c;
  ELSIF p_status = 'SETTLED' THEN
    IF p_amount IS NULL OR p_amount < 0 THEN RAISE EXCEPTION 'Give the amount settled (zero or more)'; END IF;
    IF COALESCE(btrim(p_ref), '') = '' THEN RAISE EXCEPTION 'Give the settlement reference (credit note / receipt number)'; END IF;
    UPDATE cf_claims SET status = 'SETTLED', settled_amount = round(p_amount, 2), settlement_ref = btrim(p_ref),
           settlement_note = NULLIF(btrim(p_note), ''), closed_at = now(), closed_by = auth.uid()
     WHERE id = p_claim RETURNING * INTO c;
  ELSE
    IF length(btrim(COALESCE(p_note, ''))) < 10 THEN
      RAISE EXCEPTION 'Explain why the claim is % (at least 10 characters)', lower(replace(p_status, '_', ' '));
    END IF;
    UPDATE cf_claims SET status = p_status, settlement_note = btrim(p_note),
           settlement_ref = COALESCE(NULLIF(btrim(p_ref), ''), settlement_ref), closed_at = now(), closed_by = auth.uid()
     WHERE id = p_claim RETURNING * INTO c;
  END IF;
  RETURN c;
END $$;

-- ── 4. C&F receipt acknowledgement ────────────────────────────
-- One row per receipt line (stock_ledger GRN row) booked straight into a C&F location.
CREATE TABLE IF NOT EXISTS cf_receipt_acks (
  id                   uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id            uuid NOT NULL REFERENCES tenants(id),
  organisation_id      uuid NOT NULL REFERENCES organisations(id),
  stock_ledger_id      uuid NOT NULL REFERENCES stock_ledger(id),
  location_id          uuid NOT NULL REFERENCES locations(id),
  cf_agent_id          uuid REFERENCES parties(id),
  product_id           uuid NOT NULL REFERENCES products(id),
  batch_id             uuid REFERENCES batch_register(id),
  source_document_type text,
  source_document_id   uuid,
  source_document_no   text,
  movement_date        date NOT NULL,
  book_qty             numeric(15,3) NOT NULL,
  received_qty         numeric(15,3) NOT NULL CHECK (received_qty >= 0),
  damaged_qty          numeric(15,3) NOT NULL DEFAULT 0 CHECK (damaged_qty >= 0),
  shortage_qty         numeric(15,3) GENERATED ALWAYS AS (book_qty - received_qty - damaged_qty) STORED,
  ack_date             date NOT NULL,
  ack_ref              text NOT NULL,
  remarks              text,
  claim_id             uuid REFERENCES cf_claims(id),
  created_at           timestamptz NOT NULL DEFAULT now(),
  created_by           uuid REFERENCES auth.users(id),
  CONSTRAINT uq_cf_ack_ledger UNIQUE (stock_ledger_id)
);
CREATE INDEX IF NOT EXISTS idx_cf_acks_loc ON cf_receipt_acks(tenant_id, location_id, ack_date);
ALTER TABLE cf_receipt_acks ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS cf_acks_select ON cf_receipt_acks;
CREATE POLICY cf_acks_select ON cf_receipt_acks FOR SELECT USING (tenant_id = public.get_tenant_id());

-- Receipts at C&F locations still waiting for the agent's acknowledgement
CREATE OR REPLACE VIEW vw_cf_receipts_pending WITH (security_invoker = true) AS
SELECT sl.tenant_id, sl.organisation_id, sl.id AS ledger_id, sl.movement_date,
       sl.source_document_type, sl.source_document_id, sl.source_document_no,
       sl.to_location_id AS location_id, l.name AS location_name, l.custodian_party_id AS cf_agent_id, a.name AS cf_agent_name,
       sl.party_id AS supplier_id, s.name AS supplier_name,
       sl.product_id, p.name AS product_name, p.product_code, sl.unit_of_measure,
       sl.batch_id, b.batch_number, sl.qty,
       (CURRENT_DATE - sl.movement_date) AS days_pending
  FROM stock_ledger sl
  JOIN locations l ON l.id = sl.to_location_id AND public.is_cf_location_type(l.location_type::text, l.ownership::text)
  JOIN products p  ON p.id = sl.product_id
  LEFT JOIN batch_register b ON b.id = sl.batch_id
  LEFT JOIN parties a ON a.id = l.custodian_party_id
  LEFT JOIN parties s ON s.id = sl.party_id
 WHERE sl.movement_type = 'GRN' AND sl.is_reversal = FALSE
   AND NOT EXISTS (SELECT 1 FROM cf_receipt_acks k WHERE k.stock_ledger_id = sl.id);
GRANT SELECT ON vw_cf_receipts_pending TO authenticated;

-- p_lines: [{"ledger_id": "...", "received": n, "damaged": n}]  (received defaults to the booked quantity)
CREATE OR REPLACE FUNCTION public.acknowledge_cf_receipt(
  p_ack_ref text, p_ack_date date, p_lines jsonb, p_remarks text DEFAULT NULL)
RETURNS int LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  e        jsonb;
  sl       stock_ledger%ROWTYPE;
  l        locations%ROWTYPE;
  v_recv   numeric;
  v_dmg    numeric;
  v_lost   numeric;
  v_cost   numeric;
  v_ack    uuid;
  v_claim  uuid;
  v_n      int := 0;
BEGIN
  PERFORM public.require_permission('inventory', 'post');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  IF COALESCE(btrim(p_ack_ref), '') = '' THEN
    RAISE EXCEPTION 'Give the C&F acknowledgement reference (the agent''s receipt / GRN number)';
  END IF;
  IF p_ack_date IS NULL OR p_ack_date > CURRENT_DATE THEN RAISE EXCEPTION 'The acknowledgement date cannot be in the future'; END IF;
  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' OR jsonb_array_length(p_lines) = 0 THEN
    RAISE EXCEPTION 'Nothing to acknowledge';
  END IF;

  FOR e IN SELECT * FROM jsonb_array_elements(p_lines) LOOP
    SELECT * INTO sl FROM stock_ledger WHERE id = NULLIF(e->>'ledger_id', '')::uuid AND tenant_id = v_tenant;
    IF NOT FOUND THEN RAISE EXCEPTION 'Receipt line not found'; END IF;
    IF sl.movement_type <> 'GRN' OR sl.is_reversal THEN
      RAISE EXCEPTION 'Only purchase and memo receipts are acknowledged here (transfers are received on the transfer)';
    END IF;
    SELECT * INTO l FROM locations WHERE id = sl.to_location_id;
    IF NOT FOUND OR NOT public.is_cf_location_type(l.location_type::text, l.ownership::text) THEN
      RAISE EXCEPTION 'Receipt % was not booked at a C&F location', sl.source_document_no;
    END IF;
    IF EXISTS (SELECT 1 FROM cf_receipt_acks WHERE stock_ledger_id = sl.id) THEN
      RAISE EXCEPTION 'Receipt % (batch line) is already acknowledged', sl.source_document_no;
    END IF;
    IF p_ack_date < sl.movement_date THEN
      RAISE EXCEPTION 'The acknowledgement date is before the receipt date (%)', sl.movement_date;
    END IF;

    v_recv := COALESCE(NULLIF(e->>'received', '')::numeric, sl.qty);
    v_dmg  := COALESCE(NULLIF(e->>'damaged', '')::numeric, 0);
    IF v_recv < 0 OR v_dmg < 0 THEN RAISE EXCEPTION 'Received and damaged quantities cannot be negative'; END IF;
    IF v_recv + v_dmg > sl.qty THEN
      RAISE EXCEPTION 'Received (%) + damaged (%) is more than the % booked on %: book any excess separately',
        v_recv, v_dmg, sl.qty, sl.source_document_no;
    END IF;
    IF v_recv <> sl.qty AND length(btrim(COALESCE(p_remarks, ''))) < 5 THEN
      RAISE EXCEPTION 'The agent received % of % on %: give a remark explaining the difference', v_recv, sl.qty, sl.source_document_no;
    END IF;

    v_ack   := gen_random_uuid();
    v_claim := NULL;
    v_lost  := sl.qty - v_recv;
    IF v_lost > 0 THEN
      SELECT COALESCE(b.landing_cost_per_unit, b.purchase_rate, sl.rate_per_unit, 0) INTO v_cost
        FROM (SELECT 1) x LEFT JOIN batch_register b ON b.id = sl.batch_id;
      v_claim := public._new_cf_claim(v_tenant, sl.organisation_id,
        CASE WHEN v_dmg > 0 AND v_dmg = v_lost THEN 'DAMAGE' WHEN v_dmg > 0 THEN 'SHORTAGE_AND_DAMAGE' ELSE 'SHORTAGE' END,
        sl.to_location_id, sl.party_id, sl.product_id, sl.batch_id, v_lost, round(v_lost * COALESCE(v_cost, 0), 2),
        'RECEIPT_ACK', v_ack,
        'Receipt ' || COALESCE(sl.source_document_no, '') || ' at ' || l.name || ': damaged ' || v_dmg
          || ', short ' || (v_lost - v_dmg) || '. ' || COALESCE(btrim(p_remarks), ''));
    END IF;

    INSERT INTO cf_receipt_acks (id, tenant_id, organisation_id, stock_ledger_id, location_id, cf_agent_id, product_id, batch_id,
                                 source_document_type, source_document_id, source_document_no, movement_date,
                                 book_qty, received_qty, damaged_qty, ack_date, ack_ref, remarks, claim_id, created_by)
    VALUES (v_ack, v_tenant, sl.organisation_id, sl.id, sl.to_location_id, l.custodian_party_id, sl.product_id, sl.batch_id,
            sl.source_document_type, sl.source_document_id, sl.source_document_no, sl.movement_date,
            sl.qty, v_recv, v_dmg, p_ack_date, btrim(p_ack_ref), NULLIF(btrim(p_remarks), ''), v_claim, auth.uid());
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END $$;

-- ── 5. Direct dispatch from C&F (sales invoice) ───────────────
ALTER TABLE sales_invoices ADD COLUMN IF NOT EXISTS cf_delivery_order_ref text;
ALTER TABLE sales_invoices ADD COLUMN IF NOT EXISTS cf_withdrawal_req_no  text;

CREATE OR REPLACE FUNCTION public.require_dispatch_rules(p_invoice_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv sales_invoices%ROWTYPE;
  l   locations%ROWTYPE;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id;
  IF NOT FOUND OR inv.from_location IS NULL THEN RETURN; END IF;   -- post_sales_invoice reports these
  SELECT * INTO l FROM locations WHERE id = inv.from_location AND tenant_id = inv.tenant_id;
  IF NOT FOUND THEN RETURN; END IF;

  IF l.location_type::text IN ('DAMAGED', 'EXPIRED', 'QUARANTINE', 'IN_TRANSIT') THEN
    RAISE EXCEPTION 'Stock at "%" (% location) cannot be sold', l.name, l.location_type;
  END IF;
  IF public.is_cf_location_type(l.location_type::text, l.ownership::text) THEN
    IF COALESCE(btrim(inv.cf_delivery_order_ref), '') = '' THEN
      RAISE EXCEPTION 'Direct dispatch from C&F location "%" needs the company delivery order / release reference', l.name;
    END IF;
    IF COALESCE(btrim(inv.cf_withdrawal_req_no), '') = '' THEN
      RAISE EXCEPTION 'Direct dispatch from C&F location "%" needs the C&F withdrawal request number', l.name;
    END IF;
  END IF;
  IF inv.ship_to_customer_id IS NOT NULL
     AND NOT EXISTS (SELECT 1 FROM parties WHERE id = inv.ship_to_customer_id AND tenant_id = inv.tenant_id) THEN
    RAISE EXCEPTION 'Ship-to party not found';
  END IF;
END $$;
REVOKE ALL ON FUNCTION public.require_dispatch_rules(uuid) FROM PUBLIC, anon, authenticated;

DO $$
DECLARE def text; newdef text;
BEGIN
  def := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);
  IF def LIKE '%require_dispatch_rules%' THEN RETURN; END IF;
  IF def ~ 'PERFORM public\.require_sale_eligibility\(p_invoice_id\);' THEN
    newdef := regexp_replace(def, '(PERFORM public\.require_sale_eligibility\(p_invoice_id\);)(\r?\n)',
                             '\1\2  PERFORM public.require_dispatch_rules(p_invoice_id);\2');
  ELSE
    newdef := regexp_replace(def, '(\r?\n)BEGIN(\r?\n)', '\1BEGIN\2  PERFORM public.require_dispatch_rules(p_invoice_id);\2');
  END IF;
  IF newdef NOT LIKE '%require_dispatch_rules%' THEN
    RAISE EXCEPTION 'Could not place the dispatch check in post_sales_invoice';
  END IF;
  EXECUTE newdef;
END $$;

-- ── 6. Delivery proof ─────────────────────────────────────────
CREATE TABLE IF NOT EXISTS sales_deliveries (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id         uuid NOT NULL REFERENCES tenants(id),
  organisation_id   uuid NOT NULL REFERENCES organisations(id),
  invoice_id        uuid NOT NULL REFERENCES sales_invoices(id),
  delivery_status   text NOT NULL CHECK (delivery_status IN ('DELIVERED', 'PARTLY_DELIVERED', 'REFUSED')),
  delivered_on      date NOT NULL,
  received_by_name  text NOT NULL,
  receiver_party_id uuid REFERENCES parties(id),
  receiver_phone    text,
  proof_ref         text NOT NULL,
  vehicle_number    text,
  remarks           text,
  created_at        timestamptz NOT NULL DEFAULT now(),
  created_by        uuid REFERENCES auth.users(id),
  CONSTRAINT uq_sales_delivery_invoice UNIQUE (invoice_id)
);
ALTER TABLE sales_deliveries ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS sales_deliveries_select ON sales_deliveries;
CREATE POLICY sales_deliveries_select ON sales_deliveries FOR SELECT USING (tenant_id = public.get_tenant_id());

-- Recorded by sales (sales.create) or stores / logistics (inventory.create). One record per invoice; immutable.
CREATE OR REPLACE FUNCTION public.confirm_sales_delivery(
  p_invoice_id uuid, p_status text, p_delivered_on date, p_received_by text, p_proof_ref text,
  p_receiver_party uuid DEFAULT NULL, p_receiver_phone text DEFAULT NULL, p_vehicle text DEFAULT NULL, p_remarks text DEFAULT NULL)
RETURNS sales_deliveries LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  inv      sales_invoices%ROWTYPE;
  v_phone  text;
  v_party  uuid;
  d        sales_deliveries%ROWTYPE;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT (public.has_permission('sales', 'create') OR public.has_permission('inventory', 'create')) THEN
    RAISE EXCEPTION 'You do not have permission to record deliveries (sales.create or inventory.create)' USING ERRCODE = '42501';
  END IF;
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id AND tenant_id = v_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status <> 'POSTED' THEN RAISE EXCEPTION 'Delivery can only be recorded for a posted invoice'; END IF;
  IF EXISTS (SELECT 1 FROM sales_deliveries WHERE invoice_id = p_invoice_id) THEN
    RAISE EXCEPTION 'Delivery of % is already recorded', inv.invoice_number;
  END IF;
  IF p_status IS NULL OR p_status NOT IN ('DELIVERED', 'PARTLY_DELIVERED', 'REFUSED') THEN
    RAISE EXCEPTION 'Delivery status must be DELIVERED, PARTLY_DELIVERED or REFUSED';
  END IF;
  IF p_delivered_on IS NULL OR p_delivered_on > CURRENT_DATE THEN RAISE EXCEPTION 'The delivery date cannot be in the future'; END IF;
  IF p_delivered_on < inv.invoice_date THEN RAISE EXCEPTION 'The delivery date is before the invoice date (%)', inv.invoice_date; END IF;
  IF length(btrim(COALESCE(p_received_by, ''))) < 2 THEN RAISE EXCEPTION 'Give the name of the person who received the goods'; END IF;
  IF COALESCE(btrim(p_proof_ref), '') = '' THEN RAISE EXCEPTION 'Give the proof of delivery reference (POD / LR / acknowledgement number)'; END IF;
  IF p_status <> 'DELIVERED' AND length(btrim(COALESCE(p_remarks, ''))) < 10 THEN
    RAISE EXCEPTION 'Explain the partial delivery or refusal (at least 10 characters); returned goods are handled with a credit note';
  END IF;

  v_party := COALESCE(p_receiver_party, inv.ship_to_customer_id, inv.customer_id);
  IF v_party IS NOT NULL AND NOT EXISTS (SELECT 1 FROM parties WHERE id = v_party AND tenant_id = v_tenant) THEN
    RAISE EXCEPTION 'Receiver party not found';
  END IF;
  v_phone := NULLIF(regexp_replace(COALESCE(p_receiver_phone, ''), '\D', '', 'g'), '');
  IF v_phone IS NOT NULL THEN
    IF length(v_phone) = 12 AND v_phone LIKE '91%' THEN v_phone := substr(v_phone, 3); END IF;
    IF v_phone !~ '^[6-9][0-9]{9}$' THEN RAISE EXCEPTION 'Receiver mobile must be a 10-digit Indian mobile number'; END IF;
  END IF;

  INSERT INTO sales_deliveries (tenant_id, organisation_id, invoice_id, delivery_status, delivered_on, received_by_name,
                                receiver_party_id, receiver_phone, proof_ref, vehicle_number, remarks, created_by)
  VALUES (v_tenant, inv.organisation_id, inv.id, p_status, p_delivered_on, btrim(p_received_by),
          v_party, v_phone, btrim(p_proof_ref), NULLIF(upper(regexp_replace(COALESCE(p_vehicle, ''), '[^A-Za-z0-9]', '', 'g')), ''),
          NULLIF(btrim(p_remarks), ''), auth.uid())
  RETURNING * INTO d;
  RETURN d;
END $$;

-- Posted invoices with where they left from, bill-to / ship-to, references, gate pass and delivery proof
CREATE OR REPLACE VIEW vw_dispatch_register WITH (security_invoker = true) AS
SELECT si.tenant_id, si.organisation_id, si.id AS invoice_id, si.invoice_number, si.invoice_date, si.net_receivable,
       si.from_location AS location_id, l.name AS location_name, l.location_type::text AS location_type,
       public.is_cf_location_type(l.location_type::text, l.ownership::text) AS from_cf,
       CASE WHEN public.is_cf_location_type(l.location_type::text, l.ownership::text) THEN 'CF_DIRECT' ELSE 'OWN_WAREHOUSE' END AS dispatch_mode,
       ag.name AS cf_agent_name,
       si.customer_id AS bill_to_id, COALESCE(bt.name, si.customer_name) AS bill_to_name,
       si.ship_to_customer_id AS ship_to_id, COALESCE(st.name, bt.name, si.customer_name) AS ship_to_name, si.ship_to_address,
       si.cf_delivery_order_ref, si.cf_withdrawal_req_no, si.eway_bill_number,
       gp.gate_pass_no, gp.vehicle_no,
       COALESCE(d.delivery_status, 'PENDING') AS delivery_status, d.delivered_on, d.received_by_name, d.proof_ref,
       d.remarks AS delivery_remarks,
       (COALESCE(d.delivered_on, CURRENT_DATE) - si.invoice_date) AS days_to_deliver
  FROM sales_invoices si
  JOIN locations l ON l.id = si.from_location
  LEFT JOIN parties ag ON ag.id = l.custodian_party_id
  LEFT JOIN parties bt ON bt.id = si.customer_id
  LEFT JOIN parties st ON st.id = si.ship_to_customer_id
  LEFT JOIN sales_deliveries d ON d.invoice_id = si.id
  LEFT JOIN LATERAL (
    SELECT g.gate_pass_no, g.vehicle_no FROM gate_passes g
     WHERE g.tenant_id = si.tenant_id AND g.reference_doc_type = 'SALE_INVOICE' AND g.reference_doc_id = si.id
       AND g.voided_at IS NULL
     ORDER BY g.created_at DESC LIMIT 1) gp ON true
 WHERE si.status = 'POSTED';
GRANT SELECT ON vw_dispatch_register TO authenticated;

-- ── 7. Monthly C&F statement ──────────────────────────────────
CREATE TABLE IF NOT EXISTS cf_monthly_statements (
  id                       uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id                uuid NOT NULL REFERENCES tenants(id),
  organisation_id          uuid NOT NULL REFERENCES organisations(id),
  location_id              uuid NOT NULL REFERENCES locations(id),
  cf_agent_id              uuid REFERENCES parties(id),
  period_from              date NOT NULL,
  period_to                date NOT NULL,
  statement_ref            text NOT NULL,
  ifms_statement_id        uuid REFERENCES ifms_stock_statements(id),
  handling_charges         numeric(15,2) NOT NULL DEFAULT 0,
  storage_charges          numeric(15,2) NOT NULL DEFAULT 0,
  other_charges            numeric(15,2) NOT NULL DEFAULT 0,
  pending_ack_count        int NOT NULL DEFAULT 0,
  pending_ack_qty          numeric(15,3) NOT NULL DEFAULT 0,
  pending_withdrawal_count int NOT NULL DEFAULT 0,
  pending_withdrawal_qty   numeric(15,3) NOT NULL DEFAULT 0,
  in_transit_out_qty       numeric(15,3) NOT NULL DEFAULT 0,
  undelivered_count        int NOT NULL DEFAULT 0,
  open_claims_count        int NOT NULL DEFAULT 0,
  open_claims_value        numeric(15,2) NOT NULL DEFAULT 0,
  lines_total              int NOT NULL DEFAULT 0,
  lines_with_difference    int NOT NULL DEFAULT 0,
  status                   text NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'CLOSED')),
  remarks                  text,
  closing_note             text,
  closed_at                timestamptz,
  closed_by                uuid REFERENCES auth.users(id),
  created_at               timestamptz NOT NULL DEFAULT now(),
  created_by               uuid REFERENCES auth.users(id),
  CHECK (period_from <= period_to),
  CONSTRAINT uq_cf_monthly UNIQUE (tenant_id, location_id, period_from, period_to)
);
CREATE TABLE IF NOT EXISTS cf_monthly_statement_lines (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id    uuid NOT NULL REFERENCES tenants(id),
  statement_id uuid NOT NULL REFERENCES cf_monthly_statements(id) ON DELETE CASCADE,
  line_level   text NOT NULL CHECK (line_level IN ('PRODUCT', 'BATCH')),
  product_id   uuid NOT NULL REFERENCES products(id),
  batch_id     uuid REFERENCES batch_register(id),
  erp_qty      numeric(15,3) NOT NULL DEFAULT 0,
  cf_qty       numeric(15,3),     -- NULL: the agent did not report it
  ifms_qty     numeric(15,3),     -- product lines only; NULL: no iFMS statement for the period
  cf_diff      numeric(15,3) GENERATED ALWAYS AS (cf_qty - erp_qty) STORED,
  ifms_diff    numeric(15,3) GENERATED ALWAYS AS (ifms_qty - erp_qty) STORED
);
CREATE INDEX IF NOT EXISTS idx_cf_monthly_lines ON cf_monthly_statement_lines(statement_id, product_id);
ALTER TABLE cf_monthly_statements ENABLE ROW LEVEL SECURITY;
ALTER TABLE cf_monthly_statement_lines ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS cf_monthly_select ON cf_monthly_statements;
DROP POLICY IF EXISTS cf_monthly_lines_select ON cf_monthly_statement_lines;
CREATE POLICY cf_monthly_select ON cf_monthly_statements FOR SELECT USING (tenant_id = public.get_tenant_id());
CREATE POLICY cf_monthly_lines_select ON cf_monthly_statement_lines FOR SELECT USING (tenant_id = public.get_tenant_id());

-- p_lines: [{"product_id": "...", "batch_id": "..." | null, "cf_qty": n}]
--   batch_id given -> the agent's quantity for that batch; batch_id null -> the agent's product total.
-- Recording again for the same location + period replaces an OPEN statement.
CREATE OR REPLACE FUNCTION public.record_cf_monthly_statement(
  p_location uuid, p_period_from date, p_period_to date, p_statement_ref text, p_lines jsonb,
  p_handling numeric DEFAULT 0, p_storage numeric DEFAULT 0, p_other numeric DEFAULT 0,
  p_remarks text DEFAULT NULL, p_ifms_statement_id uuid DEFAULT NULL)
RETURNS cf_monthly_statements LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_tenant uuid := public.get_tenant_id();
  l        locations%ROWTYPE;
  st       cf_monthly_statements%ROWTYPE;
  v_id     uuid;
  v_new    boolean;
  v_ifms   uuid;
BEGIN
  PERFORM public.require_permission('inventory', 'post');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not signed in to a company'; END IF;
  SELECT * INTO l FROM locations WHERE id = p_location AND tenant_id = v_tenant;
  IF NOT FOUND THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF NOT public.is_cf_location_type(l.location_type::text, l.ownership::text) THEN
    RAISE EXCEPTION '"%" is not a C&F location', l.name;
  END IF;
  IF p_period_from IS NULL OR p_period_to IS NULL OR p_period_from > p_period_to THEN
    RAISE EXCEPTION 'Give a valid statement period';
  END IF;
  IF p_period_to > CURRENT_DATE THEN RAISE EXCEPTION 'The statement period cannot end in the future'; END IF;
  IF COALESCE(btrim(p_statement_ref), '') = '' THEN RAISE EXCEPTION 'Give the C&F statement reference'; END IF;
  IF COALESCE(p_handling, 0) < 0 OR COALESCE(p_storage, 0) < 0 OR COALESCE(p_other, 0) < 0 THEN
    RAISE EXCEPTION 'Charges cannot be negative';
  END IF;
  IF p_lines IS NOT NULL AND jsonb_typeof(p_lines) <> 'array' THEN RAISE EXCEPTION 'Statement lines must be a list'; END IF;

  SELECT * INTO st FROM cf_monthly_statements
   WHERE tenant_id = v_tenant AND location_id = p_location AND period_from = p_period_from AND period_to = p_period_to
   FOR UPDATE;
  v_new := NOT FOUND;
  IF NOT v_new AND st.status = 'CLOSED' THEN
    RAISE EXCEPTION 'The statement for this period is already closed';
  END IF;
  v_id := CASE WHEN v_new THEN gen_random_uuid() ELSE st.id END;
  IF EXISTS (SELECT 1 FROM cf_monthly_statements
              WHERE tenant_id = v_tenant AND location_id = p_location AND id <> v_id
                AND daterange(period_from, period_to, '[]') && daterange(p_period_from, p_period_to, '[]')) THEN
    RAISE EXCEPTION 'Another statement for "%" overlaps this period', l.name;
  END IF;

  IF p_ifms_statement_id IS NOT NULL THEN
    SELECT id INTO v_ifms FROM ifms_stock_statements WHERE id = p_ifms_statement_id AND tenant_id = v_tenant;
    IF v_ifms IS NULL THEN RAISE EXCEPTION 'iFMS statement not found'; END IF;
  ELSE
    SELECT id INTO v_ifms FROM ifms_stock_statements
     WHERE tenant_id = v_tenant AND organisation_id = l.organisation_id
       AND period_from = p_period_from AND period_to = p_period_to
     ORDER BY created_at DESC LIMIT 1;
  END IF;

  -- the agent's figures
  DROP TABLE IF EXISTS _cfs_in;
  CREATE TEMP TABLE _cfs_in ON COMMIT DROP AS
  SELECT NULLIF(x->>'product_id', '')::uuid AS product_id, NULLIF(x->>'batch_id', '')::uuid AS batch_id,
         NULLIF(x->>'cf_qty', '')::numeric AS cf_qty
    FROM jsonb_array_elements(COALESCE(p_lines, '[]'::jsonb)) x;
  IF EXISTS (SELECT 1 FROM _cfs_in WHERE product_id IS NULL OR cf_qty IS NULL OR cf_qty < 0) THEN
    RAISE EXCEPTION 'Each statement line needs a product and a quantity of zero or more';
  END IF;
  IF EXISTS (SELECT 1 FROM _cfs_in i LEFT JOIN products p ON p.id = i.product_id AND p.tenant_id = v_tenant WHERE p.id IS NULL) THEN
    RAISE EXCEPTION 'A statement line names an unknown product';
  END IF;
  IF EXISTS (SELECT 1 FROM _cfs_in i LEFT JOIN batch_register b ON b.id = i.batch_id AND b.tenant_id = v_tenant AND b.product_id = i.product_id
              WHERE i.batch_id IS NOT NULL AND b.id IS NULL) THEN
    RAISE EXCEPTION 'A statement line names a batch that does not belong to its product';
  END IF;
  IF EXISTS (SELECT 1 FROM _cfs_in GROUP BY product_id, batch_id HAVING count(*) > 1) THEN
    RAISE EXCEPTION 'A product / batch is listed twice in the statement';
  END IF;
  IF EXISTS (SELECT 1 FROM _cfs_in a JOIN _cfs_in b ON a.product_id = b.product_id AND a.batch_id IS NULL AND b.batch_id IS NOT NULL) THEN
    RAISE EXCEPTION 'For each product give either its total or its batch quantities, not both';
  END IF;

  -- ERP book stock at the end of the period, by batch
  DROP TABLE IF EXISTS _cfs_erp;
  CREATE TEMP TABLE _cfs_erp ON COMMIT DROP AS
  SELECT sl.product_id, sl.batch_id,
         SUM(CASE WHEN sl.movement_type IN ('GRN','OPENING','RETURN_FROM_SALE','TRANSFER_IN','QUARANTINE_RELEASE','ADJ_INCREASE','FMS_RETURN')
                       AND COALESCE(sl.to_location_id, sl.from_location_id) = p_location THEN sl.qty
                  WHEN sl.movement_type IN ('SALE','RETURN_TO_SUPPLIER','TRANSFER_OUT','QUARANTINE_HOLD','ADJ_DECREASE','EXPIRY_WRITE_OFF','DAMAGE_WRITE_OFF','FMS_SUBSIDY_OUT')
                       AND COALESCE(sl.from_location_id, sl.to_location_id) = p_location THEN -sl.qty
                  ELSE 0 END) AS qty
    FROM stock_ledger sl
   WHERE sl.tenant_id = v_tenant AND sl.is_reversal = FALSE AND sl.movement_date <= p_period_to
     AND (sl.from_location_id = p_location OR sl.to_location_id = p_location)
   GROUP BY sl.product_id, sl.batch_id;

  DROP TABLE IF EXISTS _cfs_ifms;
  CREATE TEMP TABLE _cfs_ifms ON COMMIT DROP AS
  SELECT il.product_id, SUM(il.closing_qty) AS qty
    FROM ifms_stock_lines il
   WHERE v_ifms IS NOT NULL AND il.statement_id = v_ifms AND il.map_status = 'OK' AND il.location_id = p_location
   GROUP BY il.product_id;

  IF v_new THEN
    INSERT INTO cf_monthly_statements (id, tenant_id, organisation_id, location_id, cf_agent_id, period_from, period_to,
                                       statement_ref, ifms_statement_id, handling_charges, storage_charges, other_charges,
                                       remarks, created_by)
    VALUES (v_id, v_tenant, l.organisation_id, p_location, l.custodian_party_id, p_period_from, p_period_to,
            btrim(p_statement_ref), v_ifms, round(COALESCE(p_handling, 0), 2), round(COALESCE(p_storage, 0), 2),
            round(COALESCE(p_other, 0), 2), NULLIF(btrim(p_remarks), ''), auth.uid());
  ELSE
    DELETE FROM cf_monthly_statement_lines WHERE statement_id = v_id;
    UPDATE cf_monthly_statements SET cf_agent_id = l.custodian_party_id, statement_ref = btrim(p_statement_ref),
           ifms_statement_id = v_ifms, handling_charges = round(COALESCE(p_handling, 0), 2),
           storage_charges = round(COALESCE(p_storage, 0), 2), other_charges = round(COALESCE(p_other, 0), 2),
           remarks = NULLIF(btrim(p_remarks), ''), created_by = auth.uid(), created_at = now()
     WHERE id = v_id;
  END IF;

  -- batch lines: everything on the books or reported by the agent
  INSERT INTO cf_monthly_statement_lines (tenant_id, statement_id, line_level, product_id, batch_id, erp_qty, cf_qty)
  SELECT v_tenant, v_id, 'BATCH', k.product_id, k.batch_id, COALESCE(e.qty, 0), i.cf_qty
    FROM (SELECT product_id, batch_id FROM _cfs_erp WHERE qty <> 0 AND batch_id IS NOT NULL
          UNION
          SELECT product_id, batch_id FROM _cfs_in WHERE batch_id IS NOT NULL) k
    LEFT JOIN _cfs_erp e ON e.product_id = k.product_id AND e.batch_id = k.batch_id
    LEFT JOIN _cfs_in i  ON i.product_id = k.product_id AND i.batch_id = k.batch_id;

  -- product lines: ERP total vs the agent's total vs iFMS closing
  INSERT INTO cf_monthly_statement_lines (tenant_id, statement_id, line_level, product_id, erp_qty, cf_qty, ifms_qty)
  SELECT v_tenant, v_id, 'PRODUCT', k.product_id,
         COALESCE((SELECT SUM(qty) FROM _cfs_erp e WHERE e.product_id = k.product_id), 0),
         COALESCE((SELECT cf_qty FROM _cfs_in i WHERE i.product_id = k.product_id AND i.batch_id IS NULL),
                  (SELECT SUM(cf_qty) FROM _cfs_in i WHERE i.product_id = k.product_id AND i.batch_id IS NOT NULL)),
         CASE WHEN v_ifms IS NULL THEN NULL
              ELSE COALESCE((SELECT qty FROM _cfs_ifms f WHERE f.product_id = k.product_id), 0) END
    FROM (SELECT product_id FROM _cfs_erp GROUP BY product_id HAVING SUM(qty) <> 0 OR bool_or(qty <> 0)
          UNION SELECT product_id FROM _cfs_in
          UNION SELECT product_id FROM _cfs_ifms) k;

  UPDATE cf_monthly_statements s SET
    pending_ack_count = q.n, pending_ack_qty = q.qty
    FROM (SELECT count(*) AS n, COALESCE(SUM(sl.qty), 0) AS qty
            FROM stock_ledger sl
           WHERE sl.tenant_id = v_tenant AND sl.movement_type = 'GRN' AND sl.is_reversal = FALSE
             AND sl.to_location_id = p_location AND sl.movement_date <= p_period_to
             AND NOT EXISTS (SELECT 1 FROM cf_receipt_acks k WHERE k.stock_ledger_id = sl.id AND k.ack_date <= p_period_to)) q
   WHERE s.id = v_id;

  UPDATE cf_monthly_statements s SET
    pending_withdrawal_count = q.n, pending_withdrawal_qty = q.qty, in_transit_out_qty = q.transit
    FROM (SELECT count(DISTINCT t.id) FILTER (WHERE t.status IN ('DRAFT', 'APPROVED') AND t.transfer_date <= p_period_to) AS n,
                 COALESCE(SUM(i.requested_qty) FILTER (WHERE t.status IN ('DRAFT', 'APPROVED') AND t.transfer_date <= p_period_to), 0) AS qty,
                 COALESCE(SUM(i.dispatched_qty) FILTER (WHERE t.status = 'IN_TRANSIT'), 0) AS transit
            FROM stock_transfers t JOIN stock_transfer_items i ON i.transfer_id = t.id
           WHERE t.tenant_id = v_tenant AND t.source_location_id = p_location) q
   WHERE s.id = v_id;

  UPDATE cf_monthly_statements s SET
    undelivered_count = (SELECT count(*) FROM sales_invoices si
                          WHERE si.tenant_id = v_tenant AND si.status = 'POSTED' AND si.from_location = p_location
                            AND si.invoice_date <= p_period_to
                            AND NOT EXISTS (SELECT 1 FROM sales_deliveries d WHERE d.invoice_id = si.id AND d.delivered_on <= p_period_to)),
    open_claims_count = (SELECT count(*) FROM cf_claims c WHERE c.tenant_id = v_tenant AND c.location_id = p_location
                            AND c.status IN ('OPEN', 'SUBMITTED')),
    open_claims_value = (SELECT COALESCE(SUM(claim_value), 0) FROM cf_claims c WHERE c.tenant_id = v_tenant AND c.location_id = p_location
                            AND c.status IN ('OPEN', 'SUBMITTED')),
    lines_total = (SELECT count(*) FROM cf_monthly_statement_lines WHERE statement_id = v_id AND line_level = 'PRODUCT'),
    lines_with_difference = (SELECT count(*) FROM cf_monthly_statement_lines WHERE statement_id = v_id
                              AND (COALESCE(cf_diff, 0) <> 0 OR COALESCE(ifms_diff, 0) <> 0))
   WHERE s.id = v_id;

  SELECT * INTO st FROM cf_monthly_statements WHERE id = v_id;
  RETURN st;
END $$;

CREATE OR REPLACE FUNCTION public.close_cf_monthly_statement(p_statement_id uuid, p_note text DEFAULT NULL)
RETURNS cf_monthly_statements LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  st cf_monthly_statements%ROWTYPE;
BEGIN
  PERFORM public.require_permission('inventory', 'approve');
  SELECT * INTO st FROM cf_monthly_statements WHERE id = p_statement_id AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Statement not found'; END IF;
  IF st.status <> 'OPEN' THEN RAISE EXCEPTION 'The statement is already closed'; END IF;
  IF (st.lines_with_difference > 0 OR st.pending_ack_count > 0) AND length(btrim(COALESCE(p_note, ''))) < 10 THEN
    RAISE EXCEPTION 'The statement has % difference(s) and % unacknowledged receipt(s): explain how they were dealt with (at least 10 characters)',
      st.lines_with_difference, st.pending_ack_count;
  END IF;
  UPDATE cf_monthly_statements SET status = 'CLOSED', closing_note = NULLIF(btrim(p_note), ''),
         closed_at = now(), closed_by = auth.uid()
   WHERE id = p_statement_id RETURNING * INTO st;
  RETURN st;
END $$;

-- ── 8. Sale eligibility override: admins can also unblock a BLOCKED sale ──
ALTER TABLE sales_eligibility_overrides ADD COLUMN IF NOT EXISTS override_level text NOT NULL DEFAULT 'HOLD';
ALTER TABLE sales_eligibility_overrides ADD COLUMN IF NOT EXISTS approval_ref text;
ALTER TABLE sales_eligibility_overrides ADD COLUMN IF NOT EXISTS verdict_reasons text;
DO $$ BEGIN
  ALTER TABLE sales_eligibility_overrides ADD CONSTRAINT ck_override_level CHECK (override_level IN ('HOLD', 'BLOCK'));
EXCEPTION WHEN duplicate_object THEN NULL;
END $$;

DROP FUNCTION IF EXISTS public.approve_sale_eligibility_override(uuid, text);
CREATE OR REPLACE FUNCTION public.approve_sale_eligibility_override(p_invoice_id uuid, p_reason text, p_approval_ref text DEFAULT NULL)
RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv       sales_invoices%ROWTYPE;
  pid       uuid;
  res       record;
  v_worst   text := 'ALLOW';
  v_reasons text[] := '{}';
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

  FOR pid IN SELECT DISTINCT product_id FROM sales_invoice_lines WHERE invoice_id = p_invoice_id LOOP
    SELECT * INTO res FROM public.sale_eligibility(inv.customer_id, pid, inv.invoice_date);
    IF res.verdict = 'BLOCK' THEN v_worst := 'BLOCK';
    ELSIF res.verdict = 'HOLD' AND v_worst <> 'BLOCK' THEN v_worst := 'HOLD';
    END IF;
    IF res.verdict <> 'ALLOW' AND NOT (res.reason = ANY (v_reasons)) THEN v_reasons := v_reasons || res.reason; END IF;
  END LOOP;

  IF v_worst = 'ALLOW' THEN RAISE EXCEPTION 'This sale passes the licence check; no override is needed'; END IF;
  IF v_worst = 'BLOCK' AND COALESCE(btrim(p_approval_ref), '') = '' THEN
    RAISE EXCEPTION 'Unblocking a blocked sale needs the reference of the written approval (letter / order number) from the competent authority';
  END IF;

  INSERT INTO sales_eligibility_overrides (tenant_id, organisation_id, invoice_id, reason, approved_by,
                                           override_level, approval_ref, verdict_reasons)
  VALUES (inv.tenant_id, inv.organisation_id, inv.id, btrim(p_reason), auth.uid(),
          v_worst, NULLIF(btrim(p_approval_ref), ''), array_to_string(v_reasons, '; '))
  ON CONFLICT (invoice_id) DO UPDATE SET reason = EXCLUDED.reason, approved_by = EXCLUDED.approved_by, approved_at = now(),
         override_level = EXCLUDED.override_level, approval_ref = EXCLUDED.approval_ref, verdict_reasons = EXCLUDED.verdict_reasons;
  RETURN v_worst;
END;
$$;
REVOKE ALL ON FUNCTION public.approve_sale_eligibility_override(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_sale_eligibility_override(uuid, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.require_sale_eligibility(p_invoice_id UUID)
RETURNS VOID
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public
AS $$
DECLARE
  inv     sales_invoices%ROWTYPE;
  pid     UUID;
  res     RECORD;
  v_level TEXT;
BEGIN
  SELECT * INTO inv FROM sales_invoices WHERE id = p_invoice_id;
  IF NOT FOUND THEN RETURN; END IF;
  SELECT override_level INTO v_level FROM sales_eligibility_overrides o WHERE o.invoice_id = p_invoice_id;

  FOR pid IN SELECT DISTINCT product_id FROM sales_invoice_lines WHERE invoice_id = p_invoice_id LOOP
    SELECT * INTO res FROM public.sale_eligibility(inv.customer_id, pid, inv.invoice_date);
    IF res.verdict = 'BLOCK' AND v_level IS DISTINCT FROM 'BLOCK' THEN
      RAISE EXCEPTION 'Sale blocked: %. Only a Super Admin or Branch Admin can unblock it, with the reference of a written approval.', res.reason;
    ELSIF res.verdict = 'HOLD' AND v_level IS NULL THEN
      RAISE EXCEPTION 'Sale on hold for compliance approval: %. A Super Admin or Branch Admin can record an override.', res.reason;
    END IF;
  END LOOP;
END;
$$;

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
  EXISTS (SELECT 1 FROM sales_eligibility_overrides o WHERE o.invoice_id = si.id) AS admin_override,
  (SELECT o.override_level FROM sales_eligibility_overrides o WHERE o.invoice_id = si.id) AS override_level,
  (SELECT o.approval_ref   FROM sales_eligibility_overrides o WHERE o.invoice_id = si.id) AS override_approval_ref
FROM sales_invoices si
JOIN sales_invoice_lines sil ON sil.invoice_id = si.id
JOIN products pr             ON pr.id = sil.product_id
JOIN parties p               ON p.id = si.customer_id
WHERE si.status = 'POSTED' AND pr.category = 'FERTILIZER';

-- ── 9. Grants and the read-only guard ─────────────────────────
REVOKE ALL ON cf_claims, cf_receipt_acks, sales_deliveries, cf_monthly_statements, cf_monthly_statement_lines FROM anon, authenticated;
GRANT SELECT ON cf_claims, cf_receipt_acks, sales_deliveries, cf_monthly_statements, cf_monthly_statement_lines TO authenticated;

REVOKE ALL ON FUNCTION
  public.raise_cf_claim(uuid,uuid,text,uuid,uuid,numeric,numeric,text),
  public.update_cf_claim(uuid,text,numeric,text,text),
  public.acknowledge_cf_receipt(text,date,jsonb,text),
  public.confirm_sales_delivery(uuid,text,date,text,text,uuid,text,text,text),
  public.record_cf_monthly_statement(uuid,date,date,text,jsonb,numeric,numeric,numeric,text,uuid),
  public.close_cf_monthly_statement(uuid,text)
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.raise_cf_claim(uuid,uuid,text,uuid,uuid,numeric,numeric,text),
  public.update_cf_claim(uuid,text,numeric,text,text),
  public.acknowledge_cf_receipt(text,date,jsonb,text),
  public.confirm_sales_delivery(uuid,text,date,text,text,uuid,text,text,text),
  public.record_cf_monthly_statement(uuid,date,date,text,jsonb,numeric,numeric,numeric,text,uuid),
  public.close_cf_monthly_statement(uuid,text)
TO authenticated;

SELECT public.attach_readonly_guard();
