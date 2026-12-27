-- ============================================================
-- Migration 085: edit / cancel / delete rights (084) for the remaining entries.
--   Stock and transport: stock_transfers, stock_adjustments, stock_journals, memo_purchases, delivery_challans. Same rules as 084: a correction keeps
--   the number, stock and accounts are reversed and posted again; cancel reverses and keeps the entry in the list; delete = drafts only.
--   Master data: parties, farmers, products, locations, transporters. "Cancel" = archive / restore; delete only when the record was never used.
-- Also corrects _recount_batches (084): goods on the way (transfer dispatched, not yet received) were counted back into the batch when another
-- entry on the same batch was corrected or cancelled.
-- ============================================================

-- ─── 1. Columns ──────────────────────────────────────────────
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['stock_transfers','stock_adjustments','stock_journals','memo_purchases','delivery_challans'] LOOP
    EXECUTE format('ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS cancelled_at timestamptz, ADD COLUMN IF NOT EXISTS cancelled_by uuid REFERENCES auth.users(id),
                    ADD COLUMN IF NOT EXISTS cancelled_by_name text, ADD COLUMN IF NOT EXISTS cancel_reason text, ADD COLUMN IF NOT EXISTS corrected_at timestamptz,
                    ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now()', t);
  END LOOP;
  FOREACH t IN ARRAY ARRAY['stock_adjustments','stock_journals'] LOOP
    EXECUTE format('ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT ''POSTED''', t);
    EXECUTE format('ALTER TABLE public.%1$I DROP CONSTRAINT IF EXISTS %1$s_status_check', t);
    EXECUTE format('ALTER TABLE public.%1$I ADD CONSTRAINT %1$s_status_check CHECK (status IN (''DRAFT'', ''POSTED'', ''CANCELLED''))', t);     -- DRAFT only inside a correction
  END LOOP;
  FOREACH t IN ARRAY ARRAY['stock_adjustments','stock_journals','memo_purchases'] LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS set_updated_at ON public.%I', t);
    EXECUTE format('CREATE TRIGGER set_updated_at BEFORE UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.set_updated_at()', t);
  END LOOP;
END $$;

ALTER TABLE stock_transfer_items   ADD COLUMN IF NOT EXISTS line_no integer;
ALTER TABLE delivery_challan_items ADD COLUMN IF NOT EXISTS line_no integer;
ALTER TABLE stock_journal_lines    ADD COLUMN IF NOT EXISTS line_no integer, ADD COLUMN IF NOT EXISTS batch_number text,
  ADD COLUMN IF NOT EXISTS manufacture_date date, ADD COLUMN IF NOT EXISTS expiry_date date;
UPDATE stock_transfer_items t   SET line_no = n.n FROM (SELECT id, row_number() OVER (PARTITION BY transfer_id ORDER BY created_at, id) n FROM stock_transfer_items) n WHERE n.id = t.id AND t.line_no IS NULL;
UPDATE delivery_challan_items t SET line_no = n.n FROM (SELECT id, row_number() OVER (PARTITION BY challan_id ORDER BY created_at, id) n FROM delivery_challan_items) n WHERE n.id = t.id AND t.line_no IS NULL;
UPDATE stock_journal_lines t SET line_no = n.n, batch_number = n.batch_number, manufacture_date = n.manufacture_date, expiry_date = n.expiry_date
  FROM (SELECT l.id, row_number() OVER (PARTITION BY l.journal_id ORDER BY l.direction DESC, b.batch_number, l.id) n, b.batch_number, b.manufacture_date, b.expiry_date
          FROM stock_journal_lines l JOIN batch_register b ON b.id = l.batch_id) n WHERE n.id = t.id AND t.line_no IS NULL;
ALTER TABLE stock_journal_lines ALTER COLUMN batch_id DROP NOT NULL, ALTER COLUMN unit_cost SET DEFAULT 0, ALTER COLUMN value SET DEFAULT 0;

/** Items get the next number when the screen sends none. */
CREATE OR REPLACE FUNCTION public.trg_next_line_no() RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF NEW.line_no IS NULL THEN
    EXECUTE format('SELECT COALESCE(max(line_no), 0) + 1 FROM %I WHERE %I = $1', TG_TABLE_NAME, TG_ARGV[0]) INTO NEW.line_no USING (to_jsonb(NEW)->>TG_ARGV[0])::uuid;
  END IF;
  RETURN NEW;
END $$;
DO $$ DECLARE r record; BEGIN
  FOR r IN SELECT * FROM (VALUES ('stock_transfer_items', 'transfer_id'), ('delivery_challan_items', 'challan_id'), ('stock_journal_lines', 'journal_id')) v(t, fk) LOOP
    EXECUTE format('ALTER TABLE public.%I ALTER COLUMN line_no DROP NOT NULL', r.t);
    EXECUTE format('DROP TRIGGER IF EXISTS b_next_line_no ON public.%I', r.t);
    EXECUTE format('CREATE TRIGGER b_next_line_no BEFORE INSERT ON public.%I FOR EACH ROW EXECUTE FUNCTION public.trg_next_line_no(%L)', r.t, r.fk);
  END LOOP;
END $$;

-- while a received transfer is corrected its damaged / short quantities stand before it is dispatched again
ALTER TABLE stock_transfer_items DROP CONSTRAINT IF EXISTS chk_recv_reconcile;
ALTER TABLE stock_transfer_items ADD CONSTRAINT chk_recv_reconcile CHECK (dispatched_qty = 0 OR received_qty + shortage_qty + damaged_qty <= dispatched_qty);

-- an adjustment is only ever made by post_stock_adjustment; a row typed in directly would move no stock
DROP POLICY IF EXISTS stock_adj_tenant_insert ON stock_adjustments;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON stock_adjustments FROM anon, authenticated;
-- its stock movement knows the adjustment it belongs to
UPDATE stock_ledger s SET source_document_id = a.id FROM stock_adjustments a WHERE a.ledger_entry_id = s.id AND s.source_document_id IS NULL;

-- ─── 2. The new kinds of entry ───────────────────────────────
CREATE OR REPLACE FUNCTION public._entry_types() RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY['sales_invoices','sales_orders','sales_quotations','credit_notes','purchase_invoices','purchase_orders','purchase_returns','payment_receipts','journal_vouchers',
               'memo_purchases','stock_transfers','stock_adjustments','stock_journals','delivery_challans',
               'parties','farmers','products','locations','transporters'] $$;

/** Changes one line of an existing function; stops the migration when that line is not there exactly once. */
CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

SELECT _patch_function('_entry_cfg(text)', $a$WHEN 'credit_notes' THEN '{"num"$a$, $n$WHEN 'stock_transfers' THEN '{"num":"transfer_no","date":"transfer_date","lines":"stock_transfer_items","fk":"transfer_id","edit":true,"name":"Stock transfer",
      "h":["transfer_date","transfer_type","source_location_id","destination_location_id","cf_agent_id","cnf_withdrawal_req_no","cnf_company_approval_ref","cnf_delivery_order_no","transporter_id","vehicle_no","driver_name","driver_mobile","lr_rr_no","eway_bill_no","remarks"],
      "light":["cnf_delivery_order_no","transporter_id","vehicle_no","driver_name","driver_mobile","lr_rr_no","eway_bill_no","remarks"],
      "l":["product_id","source_batch_id","unit_of_measure","requested_qty","unit_cost","damaged_qty","shortage_qty","remarks"]}'::jsonb
    WHEN 'stock_adjustments' THEN '{"num":"adjustment_no","date":"adjustment_date","edit":true,"name":"Stock adjustment",
      "h":["adjustment_date","product_id","batch_id","location_id","reason","qty_adjustment","notes"],"light":["notes"]}'::jsonb
    WHEN 'stock_journals' THEN '{"num":"journal_no","date":"journal_date","lines":"stock_journal_lines","fk":"journal_id","edit":true,"name":"Stock journal",
      "h":["journal_date","location_id","reason"],"light":["reason"],
      "l":["direction","product_id","batch_id","qty","batch_number","manufacture_date","expiry_date"]}'::jsonb
    WHEN 'memo_purchases' THEN '{"num":"memo_no","date":"memo_date","lines":"memo_purchase_lines","fk":"memo_id","edit":true,"name":"Memo purchase",
      "h":["memo_date","supplier_id","received_at_location","supplier_ref","narration"],"light":["supplier_ref","narration"],
      "l":["product_id","batch_number","manufacture_date","expiry_date","qty","free_qty","unit_of_measure","rate","discount_percent","discount_amount"]}'::jsonb
    WHEN 'delivery_challans' THEN '{"num":"challan_number","date":"challan_date","lines":"delivery_challan_items","fk":"challan_id","edit":true,"name":"Delivery challan",
      "h":["challan_date","purpose","from_location","bill_to_party_id","ship_to_party_id","party_id","party_name","consignee_name","consignee_gstin","delivery_address","place_of_supply_state","transporter_id","vehicle_number","driver_name","driver_mobile","distance_km","eway_bill_number","total_qty","approximate_value","narration"],
      "light":["transporter_id","vehicle_number","driver_name","driver_mobile","distance_km","eway_bill_number","narration"],
      "l":["product_id","batch_id","unit_of_measure","qty","declared_unit_rate","remarks"]}'::jsonb
    WHEN 'parties'      THEN '{"num":"name","master":true,"edit":true,"name":"Party","h":[],"light":[]}'::jsonb
    WHEN 'farmers'      THEN '{"num":"farmer_code","master":true,"edit":true,"name":"Farmer","h":[],"light":[]}'::jsonb
    WHEN 'products'     THEN '{"num":"name","master":true,"edit":true,"name":"Product","h":[],"light":[]}'::jsonb
    WHEN 'locations'    THEN '{"num":"name","master":true,"edit":true,"name":"Location","h":[],"light":[]}'::jsonb
    WHEN 'transporters' THEN '{"num":"legal_name","master":true,"edit":true,"name":"Transporter","h":[],"light":[]}'::jsonb
    WHEN 'credit_notes' THEN '{"num"$n$);

-- ─── 3. The same rights for direct changes ───────────────────
/** Master data: whoever has just added a record may finish it within 30 minutes; after that it takes the edit right. */
CREATE OR REPLACE FUNCTION public.require_master_edit(p_type text, p_id uuid) RETURNS void LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb := _audit_row(p_type, p_id);
BEGIN
  IF (j->>'tenant_id')::uuid IS NOT DISTINCT FROM get_tenant_id() AND (j->>'created_by')::uuid = auth.uid() AND (j->>'created_at')::timestamptz > now() - interval '30 minutes' THEN RETURN; END IF;
  PERFORM require_entry_right(p_type, 'edit');
END $$;

SELECT _patch_function('trg_entry_rights()', $a$IF n->>'status' = 'CANCELLED' AND o->>'status' <> 'CANCELLED' THEN$a$, $n$IF cfg ? 'master' THEN
    IF o->'is_active' IS DISTINCT FROM n->'is_active' THEN PERFORM require_entry_right(TG_TABLE_NAME, 'cancel'); END IF;
    IF EXISTS (SELECT 1 FROM jsonb_each(n) e WHERE e.value IS DISTINCT FROM o->e.key AND e.key NOT IN ('updated_at', 'updated_by', 'is_active', 'archived_at', 'archived_reason',
                 'display_name', 'gst_name', 'approval_status', 'approval_note', 'approved_by', 'approved_at')) THEN PERFORM require_master_edit(TG_TABLE_NAME, OLD.id); END IF;
    RETURN NEW;
  END IF;
  IF n->>'status' = 'CANCELLED' AND o->>'status' <> 'CANCELLED' THEN$n$);
SELECT _patch_function('save_party_loas(uuid,boolean,jsonb)', $a$IF NOT FOUND THEN RAISE EXCEPTION 'Party not found'; END IF;$a$,
  $n$IF NOT FOUND THEN RAISE EXCEPTION 'Party not found'; END IF; PERFORM public.require_master_edit('parties', p_party);$n$);

DO $$ DECLARE t text; c jsonb; BEGIN
  FOREACH t IN ARRAY _entry_types() LOOP
    c := _entry_cfg(t);
    EXECUTE format('DROP TRIGGER IF EXISTS e_entry_rights ON public.%I', t);
    EXECUTE format('CREATE TRIGGER e_entry_rights BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.trg_entry_rights()', t);
    CONTINUE WHEN c->>'lines' IS NULL;
    EXECUTE format('DROP TRIGGER IF EXISTS e_entry_rights ON public.%I', c->>'lines');
    EXECUTE format('CREATE TRIGGER e_entry_rights BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.trg_entry_line_rights(%L, %L)', c->>'lines', t, c->>'fk');
  END LOOP;
END $$;

-- ─── 4. Batch quantities: the ledger less what is on the way ─
CREATE OR REPLACE FUNCTION public._batch_on_hand(p_batch uuid) RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE((SELECT SUM(stock_batch_delta(s.movement_type, s.qty)) FROM stock_ledger s WHERE s.batch_id = p_batch AND NOT s.is_reversal), 0)
       - COALESCE((SELECT SUM(i.dispatched_qty) FROM stock_transfer_items i JOIN stock_transfers t ON t.id = i.transfer_id AND t.status = 'IN_TRANSIT' WHERE i.source_batch_id = p_batch), 0) $$;

/** Sets the batches to what the ledger says, without judging it (in the middle of a correction). */
CREATE OR REPLACE FUNCTION public._set_batches(p_batches uuid[]) RETURNS void LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  UPDATE batch_register b SET opening_qty = GREATEST(b.opening_qty, x.q), current_qty = x.q, status = CASE WHEN b.status = 'CLOSED' AND x.q > 0 THEN 'OPEN'::batch_status_enum ELSE b.status END
    FROM (SELECT id, GREATEST(_batch_on_hand(id), 0) AS q FROM batch_register WHERE id = ANY (p_batches)) x
   WHERE x.id = b.id AND (b.current_qty <> x.q OR (b.status = 'CLOSED' AND x.q > 0)) $$;

CREATE OR REPLACE FUNCTION public._recount_batches(p_batches uuid[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r record;
BEGIN
  SELECT b.batch_number, p.name INTO r FROM batch_register b JOIN products p ON p.id = b.product_id WHERE b.id = ANY (p_batches) AND _batch_on_hand(b.id) < 0 LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'Batch % of "%": these goods are already sold or moved on, so this is not possible any more', r.batch_number, r.name; END IF;
  PERFORM _set_batches(p_batches);
  SELECT b.batch_number, p.name, l.name AS loc INTO r FROM stock_balance s JOIN batch_register b ON b.id = s.batch_id JOIN products p ON p.id = b.product_id
    LEFT JOIN locations l ON l.id = s.location_id WHERE s.batch_id = ANY (p_batches) AND s.balance_qty < 0 LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'Batch % of "%": the goods are no longer at % (sold or moved on), so this is not possible any more', r.batch_number, r.name, COALESCE(r.loc, 'that location'); END IF;
END $$;

-- ─── 5. Posting from the stored entry (first time and after a correction) ──
CREATE OR REPLACE FUNCTION public._post_adjustment(p_id uuid) RETURNS stock_adjustments
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a stock_adjustments%ROWTYPE; v_uom text; v_cost numeric(15,4); v_before numeric(15,3); v_after numeric(15,3); v_type stock_movement_type; v_value numeric(15,2); v_ledger uuid; v_jv uuid;
BEGIN
  SELECT * INTO a FROM stock_adjustments WHERE id = p_id;
  SELECT unit_of_measure, COALESCE(purchase_price, 0) INTO v_uom, v_cost FROM products WHERE id = a.product_id AND tenant_id = a.tenant_id AND organisation_id = a.organisation_id;
  IF v_uom IS NULL THEN RAISE EXCEPTION 'Product not found'; END IF;
  PERFORM 1 FROM locations WHERE id = a.location_id AND tenant_id = a.tenant_id AND organisation_id = a.organisation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF a.batch_id IS NOT NULL THEN
    SELECT COALESCE(landing_cost_per_unit, purchase_rate, v_cost) INTO v_cost FROM batch_register WHERE id = a.batch_id AND tenant_id = a.tenant_id AND product_id = a.product_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Batch does not belong to this product'; END IF;
  END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || a.tenant_id::text || ':' || a.product_id::text, 0));
  SELECT COALESCE(SUM(balance_qty), 0) INTO v_before FROM stock_balance
   WHERE tenant_id = a.tenant_id AND organisation_id = a.organisation_id AND product_id = a.product_id AND location_id = a.location_id AND batch_id IS NOT DISTINCT FROM a.batch_id;
  v_after := v_before + a.qty_adjustment;
  IF v_after < 0 THEN RAISE EXCEPTION 'Adjustment would make stock negative (%). Current stock: %', v_after, v_before; END IF;
  v_type := CASE WHEN a.qty_adjustment > 0 THEN 'ADJ_INCREASE' WHEN a.reason = 'EXPIRY' THEN 'EXPIRY_WRITE_OFF' WHEN a.reason = 'DAMAGE' THEN 'DAMAGE_WRITE_OFF' ELSE 'ADJ_DECREASE' END;

  INSERT INTO stock_ledger (tenant_id, organisation_id, branch_id, movement_type, movement_date, product_id, batch_id, from_location_id, to_location_id,
                            qty, unit_of_measure, rate_per_unit, source_document_type, source_document_id, source_document_no, narration, created_by)
  VALUES (a.tenant_id, a.organisation_id, a.branch_id, v_type, a.adjustment_date, a.product_id, a.batch_id, CASE WHEN a.qty_adjustment < 0 THEN a.location_id END, CASE WHEN a.qty_adjustment > 0 THEN a.location_id END,
          abs(a.qty_adjustment), v_uom, v_cost, 'STOCK_ADJUSTMENT', a.id, a.adjustment_no, COALESCE(a.notes, a.reason::text), auth.uid()) RETURNING id INTO v_ledger;
  v_value := round(abs(a.qty_adjustment) * v_cost, 2);
  IF v_value > 0 THEN
    v_jv := _create_posted_jv(a.tenant_id, a.organisation_id, a.branch_id, a.adjustment_date, 'JOURNAL', 'STOCK_ADJUSTMENT', a.id, 'Stock adjustment ' || a.adjustment_no || ' (' || a.reason::text || ')',
              CASE WHEN a.qty_adjustment < 0 THEN jsonb_build_array(jsonb_build_object('code', '4050', 'debit', v_value), jsonb_build_object('code', '1020', 'credit', v_value))
                   ELSE jsonb_build_array(jsonb_build_object('code', '1020', 'debit', v_value), jsonb_build_object('code', '3020', 'credit', v_value)) END);
  END IF;
  UPDATE stock_adjustments SET status = 'POSTED', qty_before = v_before, qty_after = v_after, unit_of_measure = v_uom, ledger_entry_id = v_ledger, journal_voucher_id = v_jv, unit_cost = v_cost
   WHERE id = p_id RETURNING * INTO a;
  RETURN a;
END $$;

CREATE OR REPLACE FUNCTION public.post_stock_adjustment(p_organisation_id uuid, p_branch_id uuid, p_date date, p_product_id uuid, p_batch_id uuid, p_location_id uuid,
                                                        p_reason stock_adjustment_reason, p_qty_adjustment numeric, p_notes text DEFAULT NULL) RETURNS stock_adjustments
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_tenant uuid := public.get_tenant_id(); v_seq int; v_id uuid;
BEGIN
  PERFORM public.require_permission('inventory', 'post');
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF p_qty_adjustment IS NULL OR p_qty_adjustment = 0 THEN RAISE EXCEPTION 'Adjustment quantity must be non-zero'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('stock_adj:' || p_organisation_id::text, 0));
  PERFORM 1 FROM products WHERE id = p_product_id AND tenant_id = v_tenant AND organisation_id = p_organisation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found'; END IF;
  PERFORM 1 FROM locations WHERE id = p_location_id AND tenant_id = v_tenant AND organisation_id = p_organisation_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Location not found'; END IF;
  SELECT COALESCE(MAX(NULLIF(regexp_replace(adjustment_no, '\D', '', 'g'), '')::int), 0) + 1 INTO v_seq FROM stock_adjustments WHERE organisation_id = p_organisation_id;
  INSERT INTO stock_adjustments (tenant_id, organisation_id, branch_id, adjustment_no, adjustment_date, product_id, batch_id, location_id, reason, qty_before, qty_adjustment, qty_after,
                                 unit_of_measure, notes, created_by)
  VALUES (v_tenant, p_organisation_id, p_branch_id, 'ADJ-' || lpad(v_seq::text, 5, '0'), p_date, p_product_id, p_batch_id, p_location_id, p_reason, 0, p_qty_adjustment, 0, '-', p_notes, auth.uid())
  RETURNING id INTO v_id;
  RETURN _post_adjustment(v_id);
END $$;

/** Posts the lines of a stock journal. An incoming line that already has a batch (a correction) keeps that batch. */
CREATE OR REPLACE FUNCTION public._post_stock_journal(p_id uuid) RETURNS stock_journals
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  j stock_journals%ROWTYPE; l record; b batch_register%ROWTYPE; p products%ROWTYPE; v_bal numeric; v_need numeric; v_cost numeric; v_out numeric(15,2) := 0; v_in numeric := 0; v_unit numeric(15,4);
  v_bno text; v_batch uuid; v_seq int := 0;
BEGIN
  IF NOT has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN', 'ACCOUNTANT']) THEN RAISE EXCEPTION 'Only an admin or accountant can post a stock journal' USING ERRCODE = '42501'; END IF;
  SELECT * INTO j FROM stock_journals WHERE id = p_id;
  IF j.journal_date > CURRENT_DATE THEN RAISE EXCEPTION 'Journal date cannot be in the future'; END IF;
  IF NOT EXISTS (SELECT 1 FROM locations WHERE id = j.location_id AND tenant_id = j.tenant_id AND organisation_id = j.organisation_id) THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM stock_journal_lines WHERE journal_id = p_id AND direction = 'OUT') THEN RAISE EXCEPTION 'Add at least one product going out'; END IF;
  IF NOT EXISTS (SELECT 1 FROM stock_journal_lines WHERE journal_id = p_id AND direction = 'IN')  THEN RAISE EXCEPTION 'Add at least one product coming in'; END IF;
  PERFORM assert_period_not_locked(j.tenant_id, j.organisation_id, j.journal_date);

  -- validate everything and total the outgoing value BEFORE writing anything
  FOR l IN SELECT * FROM stock_journal_lines WHERE journal_id = p_id ORDER BY direction DESC, line_no LOOP
    IF l.direction = 'OUT' THEN
      SELECT * INTO b FROM batch_register WHERE id = l.batch_id AND tenant_id = j.tenant_id AND organisation_id = j.organisation_id;
      IF NOT FOUND THEN RAISE EXCEPTION 'An outgoing batch was not found'; END IF;
      -- HELD_BATCH_JOURNAL_RULE: a batch on hold cannot be swapped into fresh stock
      IF b.status::text IN ('QUARANTINE', 'RECALLED', 'EXPIRED') THEN RAISE EXCEPTION 'Batch % is % and cannot go out on a stock journal (release the batch first)', b.batch_number, b.status; END IF;
      PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || j.tenant_id::text || ':' || b.product_id::text, 0));
      SELECT COALESCE(SUM(balance_qty), 0) INTO v_bal FROM stock_balance WHERE tenant_id = j.tenant_id AND batch_id = b.id AND location_id = j.location_id;
      SELECT SUM(qty) INTO v_need FROM stock_journal_lines WHERE journal_id = p_id AND direction = 'OUT' AND batch_id = b.id;
      IF v_bal < v_need THEN RAISE EXCEPTION 'Batch % has only % available at this location (need %)', b.batch_number, v_bal, v_need; END IF;
      v_out := v_out + round(l.qty * COALESCE(b.landing_cost_per_unit, b.purchase_rate, 0), 2);
    ELSE
      IF NOT EXISTS (SELECT 1 FROM products WHERE id = l.product_id AND tenant_id = j.tenant_id AND organisation_id = j.organisation_id) THEN RAISE EXCEPTION 'An incoming product was not found'; END IF;
      v_in := v_in + l.qty;
    END IF;
  END LOOP;
  v_unit := round(v_out / v_in, 4);

  FOR l IN SELECT * FROM stock_journal_lines WHERE journal_id = p_id AND direction = 'OUT' ORDER BY line_no LOOP
    SELECT * INTO b FROM batch_register WHERE id = l.batch_id;
    v_cost := COALESCE(b.landing_cost_per_unit, b.purchase_rate, 0);
    INSERT INTO stock_ledger (tenant_id, organisation_id, movement_type, movement_date, product_id, batch_id, from_location_id, qty, unit_of_measure,
                              rate_per_unit, source_document_type, source_document_id, source_document_no, narration, created_by)
    VALUES (j.tenant_id, j.organisation_id, 'ADJ_DECREASE', j.journal_date, b.product_id, b.id, j.location_id, l.qty, b.unit_of_measure, v_cost, 'STOCK_JOURNAL', j.id, j.journal_no, 'Stock journal out: ' || btrim(j.reason), auth.uid());
    UPDATE stock_journal_lines SET product_id = b.product_id, batch_number = b.batch_number, manufacture_date = b.manufacture_date, expiry_date = b.expiry_date,
           unit_cost = v_cost, value = round(l.qty * v_cost, 2) WHERE id = l.id;
  END LOOP;

  FOR l IN SELECT * FROM stock_journal_lines WHERE journal_id = p_id AND direction = 'IN' ORDER BY line_no LOOP
    v_seq := v_seq + 1;
    SELECT * INTO p FROM products WHERE id = l.product_id;
    v_bno := NULLIF(btrim(l.batch_number), '');
    IF v_bno IS NULL THEN
      SELECT batch_number INTO v_bno FROM batch_register WHERE id = l.batch_id;
      WHILE v_bno IS NULL LOOP
        IF NOT EXISTS (SELECT 1 FROM batch_register WHERE tenant_id = j.tenant_id AND organisation_id = j.organisation_id AND product_id = p.id AND batch_number = j.journal_no || '-L' || v_seq) THEN v_bno := j.journal_no || '-L' || v_seq;
        ELSE v_seq := v_seq + 1; END IF;
      END LOOP;
    END IF;
    IF EXISTS (SELECT 1 FROM batch_register WHERE tenant_id = j.tenant_id AND organisation_id = j.organisation_id AND product_id = p.id AND batch_number = v_bno AND id IS DISTINCT FROM l.batch_id) THEN
      RAISE EXCEPTION 'Batch % already exists for %. Stock coming in through a journal always starts a new batch', v_bno, p.name;
    END IF;
    IF l.batch_id IS NOT NULL THEN
      UPDATE batch_register SET batch_number = v_bno, product_id = p.id, location_id = j.location_id, unit_of_measure = p.unit_of_measure, purchase_rate = v_unit, purchase_rate_with_tax = v_unit,
             landing_cost_per_unit = v_unit, manufacture_date = l.manufacture_date, expiry_date = l.expiry_date, opening_qty = GREATEST(l.qty, current_qty) WHERE id = l.batch_id;
      v_batch := l.batch_id;
    ELSE
      INSERT INTO batch_register (tenant_id, organisation_id, batch_number, product_id, location_id, opening_qty, current_qty, unit_of_measure,
                                  purchase_rate, purchase_rate_with_tax, landing_cost_per_unit, manufacture_date, expiry_date, status, created_by)
      VALUES (j.tenant_id, j.organisation_id, v_bno, p.id, j.location_id, l.qty, 0, p.unit_of_measure, v_unit, v_unit, v_unit, l.manufacture_date, l.expiry_date, 'OPEN', auth.uid()) RETURNING id INTO v_batch;
    END IF;
    INSERT INTO stock_ledger (tenant_id, organisation_id, movement_type, movement_date, product_id, batch_id, to_location_id, qty, unit_of_measure,
                              rate_per_unit, source_document_type, source_document_id, source_document_no, narration, created_by)
    VALUES (j.tenant_id, j.organisation_id, 'ADJ_INCREASE', j.journal_date, p.id, v_batch, j.location_id, l.qty, p.unit_of_measure, v_unit, 'STOCK_JOURNAL', j.id, j.journal_no, 'Stock journal in: ' || btrim(j.reason), auth.uid());
    UPDATE stock_journal_lines SET batch_id = v_batch, batch_number = v_bno, unit_cost = v_unit, value = round(l.qty * v_unit, 2) WHERE id = l.id;
  END LOOP;
  UPDATE stock_journals SET status = 'POSTED', total_value = v_out WHERE id = p_id RETURNING * INTO j;
  RETURN j;
END $$;

CREATE OR REPLACE FUNCTION public.post_stock_journal(p_organisation_id uuid, p_date date, p_location_id uuid, p_reason text, p_out jsonb, p_in jsonb,
                                                     p_memo_settlement_id uuid DEFAULT NULL, p_purchase_invoice_id uuid DEFAULT NULL) RETURNS stock_journals
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_tenant uuid := public.get_tenant_id(); j stock_journals%ROWTYPE; v_n int;
BEGIN
  IF v_tenant IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN', 'ACCOUNTANT']) THEN
    RAISE EXCEPTION 'Only an admin or accountant can post a stock journal' USING ERRCODE = '42501';
  END IF;
  IF COALESCE(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'A reason is required for a stock journal'; END IF;
  IF p_date IS NULL OR p_date > CURRENT_DATE THEN RAISE EXCEPTION 'Journal date cannot be in the future'; END IF;
  IF p_out IS NULL OR jsonb_typeof(p_out) <> 'array' OR jsonb_array_length(p_out) = 0 THEN RAISE EXCEPTION 'Add at least one product going out'; END IF;
  IF p_in  IS NULL OR jsonb_typeof(p_in)  <> 'array' OR jsonb_array_length(p_in)  = 0 THEN RAISE EXCEPTION 'Add at least one product coming in'; END IF;
  IF NOT EXISTS (SELECT 1 FROM organisations WHERE id = p_organisation_id AND tenant_id = v_tenant) THEN RAISE EXCEPTION 'Organisation not found'; END IF;
  IF NOT EXISTS (SELECT 1 FROM locations WHERE id = p_location_id AND tenant_id = v_tenant AND organisation_id = p_organisation_id) THEN RAISE EXCEPTION 'Location not found'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_out) e WHERE COALESCE((e->>'qty')::numeric, 0) <= 0) THEN RAISE EXCEPTION 'Outgoing quantities must be positive'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_in) e WHERE COALESCE((e->>'qty')::numeric, 0) <= 0) THEN RAISE EXCEPTION 'Incoming quantities must be positive'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_out) e WHERE NOT EXISTS (SELECT 1 FROM batch_register b WHERE b.id = (e->>'batch_id')::uuid AND b.tenant_id = v_tenant AND b.organisation_id = p_organisation_id)) THEN
    RAISE EXCEPTION 'An outgoing batch was not found'; END IF;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_in) e WHERE NOT EXISTS (SELECT 1 FROM products p WHERE p.id = (e->>'product_id')::uuid AND p.tenant_id = v_tenant AND p.organisation_id = p_organisation_id)) THEN
    RAISE EXCEPTION 'An incoming product was not found'; END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended('stock_journal:' || p_organisation_id::text, 0));
  SELECT COALESCE(MAX(NULLIF(regexp_replace(journal_no, '^SJ-\d{4}-', ''), '')::int), 0) + 1 INTO v_n
    FROM stock_journals WHERE tenant_id = v_tenant AND organisation_id = p_organisation_id AND journal_no LIKE 'SJ-' || to_char(p_date, 'YYYY') || '-%';
  INSERT INTO stock_journals (tenant_id, organisation_id, journal_no, journal_date, location_id, reason, memo_settlement_id, purchase_invoice_id, total_value, created_by)
  VALUES (v_tenant, p_organisation_id, 'SJ-' || to_char(p_date, 'YYYY') || '-' || lpad(v_n::text, 5, '0'), p_date, p_location_id, btrim(p_reason), p_memo_settlement_id, p_purchase_invoice_id, 0, auth.uid())
  RETURNING * INTO j;
  INSERT INTO stock_journal_lines (tenant_id, journal_id, line_no, direction, product_id, batch_id, qty)
    SELECT v_tenant, j.id, e.n, 'OUT', b.product_id, b.id, (e.v->>'qty')::numeric FROM jsonb_array_elements(p_out) WITH ORDINALITY e(v, n) JOIN batch_register b ON b.id = (e.v->>'batch_id')::uuid ORDER BY e.n;
  INSERT INTO stock_journal_lines (tenant_id, journal_id, line_no, direction, product_id, qty, batch_number, manufacture_date, expiry_date)
    SELECT v_tenant, j.id, jsonb_array_length(p_out) + e.n, 'IN', (e.v->>'product_id')::uuid, (e.v->>'qty')::numeric, NULLIF(btrim(e.v->>'batch_number'), ''),
           NULLIF(e.v->>'manufacture_date', '')::date, NULLIF(e.v->>'expiry_date', '')::date FROM jsonb_array_elements(p_in) WITH ORDINALITY e(v, n) ORDER BY e.n;
  RETURN _post_stock_journal(j.id);
END $$;

-- a memo line that already has a batch (a correction) keeps that batch
SELECT _patch_function('post_memo_purchase(uuid)', $a$v_bno := COALESCE(NULLIF(btrim(l.batch_number), ''), m.memo_no || '-L' || l.line_no);$a$,
  $n$v_bno := COALESCE(NULLIF(btrim(l.batch_number), ''), (SELECT k.batch_number FROM batch_register k WHERE k.id = l.batch_id), m.memo_no || '-L' || l.line_no);$n$);
SELECT _patch_function('post_memo_purchase(uuid)', $a$AND product_id = l.product_id AND batch_number = v_bno) THEN$a$, $n$AND product_id = l.product_id AND batch_number = v_bno AND id IS DISTINCT FROM l.batch_id) THEN$n$);
SELECT _patch_function('post_memo_purchase(uuid)', $a$RETURNING id INTO v_batch;$a$, $n$ON CONFLICT (id) DO UPDATE SET batch_number = EXCLUDED.batch_number, product_id = EXCLUDED.product_id, supplier_id = EXCLUDED.supplier_id, location_id = EXCLUDED.location_id,
        opening_qty = GREATEST(EXCLUDED.opening_qty, batch_register.current_qty), unit_of_measure = EXCLUDED.unit_of_measure, purchase_rate = EXCLUDED.purchase_rate, purchase_rate_with_tax = EXCLUDED.purchase_rate_with_tax,
        landing_cost_per_unit = EXCLUDED.landing_cost_per_unit, manufacture_date = EXCLUDED.manufacture_date, expiry_date = EXCLUDED.expiry_date
    RETURNING id INTO v_batch;$n$);
SELECT _patch_function('post_memo_purchase(uuid)', $a$INSERT INTO batch_register (tenant_id,$a$, $n$INSERT INTO batch_register (id, tenant_id,$n$);
SELECT _patch_function('post_memo_purchase(uuid)', $a$VALUES (v_tenant, m.organisation_id, m.branch_id, v_bno,$a$, $n$VALUES (COALESCE(l.batch_id, gen_random_uuid()), v_tenant, m.organisation_id, m.branch_id, v_bno,$n$);

/** The day a corrected transfer was received; today for a new receipt. */
CREATE OR REPLACE FUNCTION public._receipt_day() RETURNS date LANGUAGE sql STABLE AS $$ SELECT COALESCE(NULLIF(current_setting('fl.receipt_day', true), '')::date, CURRENT_DATE) $$;
DO $$ DECLARE d text := pg_get_functiondef('receive_stock_transfer(uuid,jsonb,text)'::regprocedure); BEGIN
  IF position('_receipt_day()' IN d) = 0 THEN
    IF position('CURRENT_DATE' IN d) = 0 THEN RAISE EXCEPTION 'receive_stock_transfer has changed'; END IF;
    EXECUTE replace(d, 'CURRENT_DATE', 'public._receipt_day()');
  END IF;
END $$;

-- ─── 6. What stands in the way ───────────────────────────────
SELECT _patch_function('_entry_blocker(text,uuid)', $a$FROM stock_journals WHERE purchase_invoice_id = p_id LIMIT 1;$a$, $n$FROM stock_journals WHERE purchase_invoice_id = p_id AND status <> 'CANCELLED' LIMIT 1;$n$);
SELECT _patch_function('_entry_blocker(text,uuid)', $a$ELSIF p_type = 'purchase_orders' THEN$a$, $n$ELSIF p_type = 'memo_purchases' THEN
    SELECT i.invoice_number INTO v FROM memo_settlements s JOIN purchase_invoices i ON i.id = s.purchase_invoice_id WHERE s.memo_id = p_id LIMIT 1;
    IF FOUND THEN RETURN format('it is matched with purchase invoice %s', v); END IF;
    IF EXISTS (SELECT 1 FROM memo_purchase_lines WHERE memo_id = p_id AND (returned_units > 0 OR waived_units > 0)) THEN RETURN 'a part of it was already returned to the supplier or closed without an invoice'; END IF;
    SELECT a.allocation_number INTO v FROM company_liftings f JOIN company_allocations a ON a.id = f.allocation_id WHERE f.memo_id = p_id LIMIT 1;
    IF FOUND THEN RETURN format('the goods were lifted on company allocation %s and given to its orders: use Return to supplier on the memo for what goes back', v); END IF;
    IF EXISTS (SELECT 1 FROM cf_receipt_acks WHERE source_document_id = p_id) THEN RETURN 'the C&F agent has acknowledged the goods'; END IF;
  ELSIF p_type = 'purchase_orders' THEN$n$);

-- ─── 7. Reversing and posting again ──────────────────────────
CREATE OR REPLACE FUNCTION public._stock_entry_reverse(p_type text, p_id uuid, p_cancel boolean, p_why text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb := _audit_row(p_type, p_id); v_batches uuid[]; v_products uuid[]; keep jsonb := '{}'::jsonb; r record; v_day date; v_doc text; v_lt text; v_fk text;
BEGIN
  IF p_type = 'stock_transfers' THEN
    SELECT min(movement_date) INTO v_day FROM stock_ledger WHERE source_document_id = p_id AND source_document_type = 'TRANSFER' AND movement_type = 'TRANSFER_IN';
    IF v_day IS NOT NULL THEN PERFORM assert_period_not_locked((j->>'tenant_id')::uuid, (j->>'organisation_id')::uuid, v_day); END IF;
    FOR r IN SELECT id FROM journal_vouchers WHERE reference_type = 'STOCK_TRANSFER' AND reference_id = p_id AND status = 'POSTED' LOOP PERFORM _cancel_voucher(r.id, p_why); END LOOP;
    v_batches := _drop_movements(p_id, 'TRANSFER');
    UPDATE stock_transfers SET status = CASE WHEN p_cancel THEN 'CANCELLED' WHEN approved_at IS NULL THEN 'DRAFT' ELSE 'APPROVED' END::transfer_status_enum WHERE id = p_id;
    IF NOT p_cancel THEN UPDATE stock_transfer_items SET dispatched_qty = 0, received_qty = 0, dest_batch_id = NULL WHERE transfer_id = p_id; END IF;
    keep := jsonb_build_object('day', v_day);

  ELSIF p_type = 'stock_adjustments' THEN
    v_products := ARRAY[(j->>'product_id')::uuid];
    UPDATE stock_adjustments SET status = CASE WHEN p_cancel THEN 'CANCELLED' ELSE 'DRAFT' END, ledger_entry_id = NULL WHERE id = p_id;
    v_batches := _drop_movements(p_id, 'STOCK_ADJUSTMENT');

  ELSE                                          -- memo purchase, stock journal: they brought in batches of their own
    v_doc := CASE p_type WHEN 'memo_purchases' THEN 'MEMO_PURCHASE' ELSE 'STOCK_JOURNAL' END;
    v_lt := _entry_cfg(p_type)->>'lines'; v_fk := _entry_cfg(p_type)->>'fk';
    EXECUTE format($q$SELECT jsonb_agg(jsonb_build_object('line', l.id, 'batch', b.id, 'batch_no', b.batch_number, 'product', b.product_id, 'cost', b.landing_cost_per_unit, 'mfg', b.manufacture_date, 'exp', b.expiry_date,
                        'line_mfg', l.manufacture_date, 'line_exp', l.expiry_date,
                        'moved', (SELECT min(s.movement_date) FROM stock_ledger s WHERE s.batch_id = b.id AND s.source_document_id IS DISTINCT FROM $1)))
                        FROM public.%I l JOIN batch_register b ON b.id = l.batch_id WHERE l.%I = $1 AND COALESCE(to_jsonb(l)->>'direction', 'IN') = 'IN'$q$, v_lt, v_fk) INTO keep USING p_id;
    keep := jsonb_build_object('own', COALESCE(keep, '[]'::jsonb));
    v_batches := _drop_movements(p_id, v_doc);
    EXECUTE format('UPDATE public.%I SET status = $1 WHERE id = $2', p_type) USING CASE WHEN p_cancel THEN 'CANCELLED' ELSE 'DRAFT' END, p_id;
    IF p_cancel THEN
      SELECT e->>'batch_no' AS no INTO r FROM jsonb_array_elements(keep->'own') e WHERE e->>'moved' IS NOT NULL LIMIT 1;
      IF FOUND THEN RAISE EXCEPTION 'Batch %: these goods are already sold or moved on, so the entry cannot be cancelled any more', r.no; END IF;
    END IF;
  END IF;

  IF NOT p_cancel THEN PERFORM _set_batches(v_batches);
  ELSE
    PERFORM _recount_batches(v_batches);
    IF v_products IS NOT NULL THEN PERFORM _check_loose_stock(v_products); END IF;
    IF keep ? 'own' THEN
      EXECUTE format('UPDATE public.%I SET batch_id = NULL WHERE %I = $1 AND batch_id = ANY ($2)', v_lt, v_fk) USING p_id, ARRAY(SELECT (e->>'batch')::uuid FROM jsonb_array_elements(keep->'own') e);
      PERFORM _drop_batches(ARRAY(SELECT (e->>'batch')::uuid FROM jsonb_array_elements(keep->'own') e), j->>(_entry_cfg(p_type)->>'num'));
    END IF;
  END IF;
  RETURN keep || jsonb_build_object('batches', to_jsonb(v_batches), 'products', to_jsonb(v_products));
END $$;

/** Batches of a cancelled entry go; one that is listed somewhere (a count, a draft) stays, empty, under another number. */
CREATE OR REPLACE FUNCTION public._drop_batches(p_batches uuid[], p_no text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b uuid;
BEGIN
  FOREACH b IN ARRAY COALESCE(p_batches, '{}') LOOP
    BEGIN DELETE FROM batch_register WHERE id = b;
    EXCEPTION WHEN foreign_key_violation THEN UPDATE batch_register SET batch_number = batch_number || ' (cancelled ' || p_no || ')' WHERE id = b; END;
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public._stock_entry_repost(p_type text, p_id uuid, p_old jsonb, keep jsonb) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb := _audit_row(p_type, p_id); cfg jsonb := _entry_cfg(p_type); k jsonb; l jsonb; b batch_register%ROWTYPE; v_date date := (j->>(cfg->>'date'))::date; v_all uuid[]; t stock_transfers%ROWTYPE; r record;
BEGIN
  PERFORM assert_period_not_locked((j->>'tenant_id')::uuid, (j->>'organisation_id')::uuid, v_date);
  IF v_date > ist_today() THEN RAISE EXCEPTION 'The date cannot be in the future'; END IF;
  v_all := ARRAY(SELECT x::uuid FROM jsonb_array_elements_text(COALESCE(keep->'batches', '[]')) x);

  IF p_type = 'stock_transfers' THEN
    SELECT * INTO t FROM stock_transfers WHERE id = p_id;
    IF (keep->>'day')::date < v_date THEN RAISE EXCEPTION 'The goods were received on %, so the transfer cannot be dated later', to_char((keep->>'day')::date, 'DD-MM-YYYY'); END IF;
    IF t.transfer_type IN ('CNF_TO_OWN_WAREHOUSE', 'CNF_DIRECT_TO_CUSTOMER') AND (COALESCE(btrim(t.cnf_company_approval_ref), '') = '' OR COALESCE(btrim(t.cnf_withdrawal_req_no), '') = '') THEN
      RAISE EXCEPTION 'A C&F withdrawal needs the company approval reference and the withdrawal request number'; END IF;
    -- the cost is that of the batch
    UPDATE stock_transfer_items i SET unit_cost = COALESCE(q.landing_cost_per_unit, q.purchase_rate, 0) FROM batch_register q
     WHERE i.transfer_id = p_id AND q.id = i.source_batch_id AND i.unit_cost IS DISTINCT FROM COALESCE(q.landing_cost_per_unit, q.purchase_rate, 0);
    SELECT line_no INTO r FROM stock_transfer_items WHERE transfer_id = p_id AND damaged_qty + shortage_qty > requested_qty LIMIT 1;
    IF FOUND THEN RAISE EXCEPTION 'Item %: damaged and short are more than the quantity sent', r.line_no; END IF;
    PERFORM rpc_dispatch_stock_transfer(t.tenant_id, p_id, auth.uid());
    IF keep->>'day' IS NOT NULL THEN
      PERFORM set_config('fl.receipt_day', keep->>'day', true);
      PERFORM receive_stock_transfer(p_id, (SELECT jsonb_agg(jsonb_build_object('item_id', id, 'received', dispatched_qty - damaged_qty - shortage_qty, 'damaged', damaged_qty)) FROM stock_transfer_items WHERE transfer_id = p_id),
                                     p_old->>'receipt_remarks');
      PERFORM set_config('fl.receipt_day', '', true);
    END IF;
    UPDATE stock_transfers SET dispatched_at = (p_old->>'dispatched_at')::timestamptz, dispatched_by = (p_old->>'dispatched_by')::uuid,
           received_at = (p_old->>'received_at')::timestamptz, received_by = (p_old->>'received_by')::uuid WHERE id = p_id;
    v_all := v_all || ARRAY(SELECT source_batch_id FROM stock_transfer_items WHERE transfer_id = p_id);

  ELSIF p_type = 'stock_adjustments' THEN
    PERFORM require_permission('inventory', 'post');
    PERFORM _post_adjustment(p_id);
    v_all := v_all || COALESCE(ARRAY[(j->>'batch_id')::uuid], '{}');
    PERFORM _check_loose_stock(ARRAY[(j->>'product_id')::uuid, (p_old->>'product_id')::uuid]);

  ELSE
    -- a batch whose item was taken off
    FOR k IN SELECT * FROM jsonb_array_elements(keep->'own') LOOP
      CONTINUE WHEN _audit_row(cfg->>'lines', (k->>'line')::uuid) IS NOT NULL;
      IF k->>'moved' IS NOT NULL THEN RAISE EXCEPTION 'Batch %: goods of this item are already sold or moved on, so the item cannot be removed', k->>'batch_no'; END IF;
      v_all := array_remove(v_all, (k->>'batch')::uuid);
      BEGIN DELETE FROM batch_register WHERE id = (k->>'batch')::uuid;
      EXCEPTION WHEN foreign_key_violation THEN RAISE EXCEPTION 'Batch % is already used in a stock count or list, so its item cannot be removed', k->>'batch_no'; END;
    END LOOP;
    IF p_type = 'memo_purchases' THEN PERFORM post_memo_purchase(p_id); ELSE PERFORM _post_stock_journal(p_id); END IF;
    FOR k IN SELECT * FROM jsonb_array_elements(keep->'own') LOOP
      SELECT * INTO b FROM batch_register WHERE id = (k->>'batch')::uuid;
      CONTINUE WHEN NOT FOUND;
      IF k->>'moved' IS NOT NULL THEN
        IF b.product_id <> (k->>'product')::uuid THEN RAISE EXCEPTION 'Batch %: goods are already sold or moved on, so the product cannot change any more', k->>'batch_no'; END IF;
        IF b.batch_number <> k->>'batch_no' THEN RAISE EXCEPTION 'Batch %: goods are already sold or moved on, so its number cannot change any more', k->>'batch_no'; END IF;
        IF abs(b.landing_cost_per_unit - (k->>'cost')::numeric) > 0.0001 THEN
          RAISE EXCEPTION 'Batch %: goods are already sold or moved on at a cost of Rs % each, so the rate cannot change any more (it would become Rs %)', k->>'batch_no', trim_scale((k->>'cost')::numeric), trim_scale(b.landing_cost_per_unit); END IF;
        IF v_date > (k->>'moved')::date THEN RAISE EXCEPTION 'Batch %: goods moved on already on %, so the entry cannot be dated later', k->>'batch_no', to_char((k->>'moved')::date, 'DD-MM-YYYY'); END IF;
      END IF;
      -- dates corrected on the batch itself stay, unless they are changed here now
      l := _audit_row(cfg->>'lines', (k->>'line')::uuid);
      UPDATE batch_register SET manufacture_date = CASE WHEN l->'manufacture_date' IS NOT DISTINCT FROM k->'line_mfg' THEN (k->>'mfg')::date ELSE manufacture_date END,
                                expiry_date      = CASE WHEN l->'expiry_date' IS NOT DISTINCT FROM k->'line_exp' THEN (k->>'exp')::date ELSE expiry_date END WHERE id = b.id;
    END LOOP;
    v_all := v_all || CASE p_type WHEN 'memo_purchases' THEN ARRAY(SELECT batch_id FROM memo_purchase_lines WHERE memo_id = p_id) ELSE ARRAY(SELECT batch_id FROM stock_journal_lines WHERE journal_id = p_id) END;
  END IF;
  PERFORM _recount_batches(v_all);
END $$;

/** Takes out of the sent items what the form may not decide. */
CREATE OR REPLACE FUNCTION public._entry_clean_lines(p_type text, p_id uuid, p_status text, p_lines jsonb) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE
    WHEN p_type = 'stock_transfers' AND p_status <> 'RECEIVED' THEN (SELECT jsonb_agg(e.v - 'damaged_qty' - 'shortage_qty' ORDER BY e.n) FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(v, n))
    -- the batch of incoming goods is the journal's own: it is never chosen
    WHEN p_type = 'stock_journals' THEN (SELECT jsonb_agg(CASE WHEN COALESCE(l.direction, e.v->>'direction') = 'IN' THEN e.v - 'batch_id' ELSE e.v - 'batch_number' - 'manufacture_date' - 'expiry_date' END
                                                          || CASE WHEN l.id IS NULL THEN '{}'::jsonb ELSE jsonb_build_object('direction', l.direction) END ORDER BY e.n)
                                           FROM jsonb_array_elements(p_lines) WITH ORDINALITY e(v, n) LEFT JOIN stock_journal_lines l ON l.id = _audit_uuid(e.v->>'id') AND l.journal_id = p_id)
    ELSE p_lines END $$;

SELECT _patch_function('_entry_reverse(text,uuid,boolean,text)', $a$IF p_type = 'sales_invoices' THEN$a$,
  $n$IF p_type IN ('stock_transfers', 'stock_adjustments', 'stock_journals', 'memo_purchases') THEN RETURN _stock_entry_reverse(p_type, p_id, p_cancel, p_why) || '{"freed":0}'; END IF;
  IF p_type = 'sales_invoices' THEN$n$);

SELECT _patch_function('amend_entry(text,uuid,jsonb,jsonb,text,timestamptz,text)', a, n) FROM (VALUES
  ($a$IF cfg IS NULL OR NOT (cfg->>'edit')::boolean THEN$a$, $n$IF cfg IS NULL OR cfg ? 'master' OR NOT (cfg->>'edit')::boolean THEN$n$),
  ($a$SELECT array_agg(c) INTO v_lcols FROM jsonb_array_elements_text(cfg->'l') c;$a$, $n$SELECT array_agg(c) INTO v_lcols FROM jsonb_array_elements_text(cfg->'l') c; p_lines := _entry_clean_lines(p_type, p_id, v_st, p_lines);$n$),
  ($a$IF p_type NOT IN ('sales_orders', 'purchase_orders', 'sales_quotations') THEN$a$, $n$IF p_type NOT IN ('sales_orders', 'purchase_orders', 'sales_quotations', 'delivery_challans') AND NOT (p_type = 'stock_transfers' AND v_st = 'APPROVED') THEN$n$),
  ($a$IF p_type IN ('sales_invoices', 'purchase_invoices', 'payment_receipts', 'journal_vouchers') THEN$a$, $n$IF p_type = 'stock_transfers' AND v_st = 'APPROVED' THEN       -- it was approved as it stood: approve it again
      UPDATE stock_transfers SET status = 'DRAFT', approved_at = NULL, approved_by = NULL WHERE id = p_id;
    ELSIF p_type IN ('sales_invoices', 'purchase_invoices', 'payment_receipts', 'journal_vouchers', 'stock_transfers', 'stock_adjustments', 'stock_journals', 'memo_purchases') THEN$n$),
  ($a$v_res := confirm_sales_order(p_id);$a$, $n$v_res := confirm_sales_order(p_id);
    ELSIF p_type IN ('stock_transfers', 'stock_adjustments', 'stock_journals', 'memo_purchases') AND v_st <> 'APPROVED' THEN
      PERFORM _stock_entry_repost(p_type, p_id, v_old, keep);$n$)) v(a, n);
-- the papers of a company lifting carry the memo's reference
SELECT _patch_function('amend_entry(text,uuid,jsonb,jsonb,text,timestamptz,text)', $a$PERFORM _audit_corrected(p_type, p_id, v_why);$a$, $n$IF p_type = 'memo_purchases' AND v_old->'supplier_ref' IS DISTINCT FROM v_new->'supplier_ref' THEN
    UPDATE company_liftings SET dispatch_ref = v_new->>'supplier_ref' WHERE memo_id = p_id; END IF;
  PERFORM _audit_corrected(p_type, p_id, v_why);$n$);

-- ─── 8. Master data: archive, restore, delete ────────────────
CREATE OR REPLACE FUNCTION public._archive_master(p_type text, p_id uuid, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb; v_why text := btrim(COALESCE(p_reason, '')); v_name text;
BEGIN
  EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE id = $1 AND tenant_id = $2 FOR UPDATE', p_type) INTO j USING p_id, get_tenant_id();
  IF j IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;
  v_name := _audit_label(p_type, j, true);
  IF NOT (j->>'is_active')::boolean THEN RAISE EXCEPTION '% is already archived', v_name; END IF;
  IF length(v_why) < 5 THEN RAISE EXCEPTION 'Write the reason for archiving (at least 5 letters)'; END IF;
  EXECUTE format('UPDATE public.%I SET is_active = false, updated_by = auth.uid()%s%s WHERE id = $1', p_type,
                 CASE WHEN j ? 'archived_at' THEN ', archived_at = now()' ELSE '' END, CASE WHEN j ? 'archived_reason' THEN ', archived_reason = $2' ELSE '' END) USING p_id, v_why;
  UPDATE audit_logs SET reason = v_why WHERE txid = txid_current() AND source = 'db' AND record_id = p_id AND table_name = p_type;
  RETURN jsonb_build_object('number', v_name, 'freed', 0);
END $$;

/** An archived record is in use again. */
CREATE OR REPLACE FUNCTION public.restore_entry(p_type text, p_id uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb;
BEGIN
  IF NOT COALESCE(_entry_cfg(p_type) ? 'master', false) THEN RAISE EXCEPTION 'Only master data can be restored'; END IF;
  PERFORM require_entry_right(p_type, 'cancel');
  EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE id = $1 AND tenant_id = $2 FOR UPDATE', p_type) INTO j USING p_id, get_tenant_id();
  IF j IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;
  EXECUTE format('UPDATE public.%I SET is_active = true, updated_by = auth.uid()%s%s WHERE id = $1', p_type,
                 CASE WHEN j ? 'archived_at' THEN ', archived_at = NULL' ELSE '' END, CASE WHEN j ? 'archived_reason' THEN ', archived_reason = NULL' ELSE '' END) USING p_id;
  RETURN _audit_label(p_type, j, true);
END $$;

/** Where a master record is used, in words; null = nowhere. Its own papers (LOAs, consents, change history) do not count. */
CREATE OR REPLACE FUNCTION public._master_used(p_type text, p_id uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE r record; v boolean; v_out text[] := '{}'; v_name text;
BEGIN
  FOR r IN SELECT c.conrelid::regclass::text AS tab, a.attname AS col FROM pg_constraint c JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
            WHERE c.contype = 'f' AND c.confrelid = ('public.' || p_type)::regclass AND cardinality(c.conkey) = 1 ORDER BY 1 LOOP
    CONTINUE WHEN (p_type = 'parties' AND r.tab IN ('licences', 'party_change_log', 'party_documents', 'kyc_access_log'))
               OR (p_type = 'farmers' AND r.tab IN ('farmer_consents', 'farmer_documents', 'kyc_access_log'));
    EXECUTE format('SELECT EXISTS (SELECT 1 FROM %s WHERE %I = $1)', r.tab, r.col) INTO v USING p_id;
    v_name := replace(regexp_replace(r.tab, '_(lines|items)$', 's'), '_', ' ');
    IF v AND NOT v_name = ANY (v_out) THEN v_out := v_out || v_name; END IF;
  END LOOP;
  IF cardinality(v_out) = 0 THEN RETURN NULL; END IF;
  RETURN array_to_string(v_out[1:4], ', ') || CASE WHEN cardinality(v_out) > 4 THEN ' and more' ELSE '' END;
END $$;

CREATE OR REPLACE FUNCTION public._delete_master(p_type text, p_id uuid, p_reason text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb; v_name text; v_used text; v_docs boolean := false;
BEGIN
  EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE id = $1 AND tenant_id = $2 FOR UPDATE', p_type) INTO j USING p_id, get_tenant_id();
  IF j IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;
  v_name := _audit_label(p_type, j, true);
  v_used := _master_used(p_type, p_id);
  IF v_used IS NOT NULL THEN RAISE EXCEPTION '% is already used (%), so it cannot be deleted. Archive it instead.', v_name, v_used; END IF;
  -- scanned papers are files as well: they are removed on the documents screen first
  IF p_type = 'parties' THEN v_docs := EXISTS (SELECT 1 FROM party_documents WHERE party_id = p_id AND object_removed_at IS NULL);
  ELSIF p_type = 'farmers' THEN v_docs := EXISTS (SELECT 1 FROM farmer_documents WHERE farmer_id = p_id AND object_removed_at IS NULL); END IF;
  IF v_docs THEN RAISE EXCEPTION '% has scanned documents on file. Remove them first, or archive the record.', v_name; END IF;
  BEGIN
    IF p_type = 'parties' THEN
      -- who looked at which papers stays on record
      UPDATE kyc_access_log SET party_id = NULL, party_document_id = NULL, purpose = concat_ws(' ', purpose, '(deleted party ' || v_name || ')') WHERE party_id = p_id;
      DELETE FROM party_documents WHERE party_id = p_id;
      DELETE FROM licences WHERE party_id = p_id OR (entity_type::text = 'PARTY' AND entity_id = p_id);
      DELETE FROM party_change_log WHERE party_id = p_id;
    ELSIF p_type = 'farmers' THEN
      UPDATE kyc_access_log SET farmer_id = NULL, document_id = NULL, purpose = concat_ws(' ', purpose, '(deleted farmer ' || v_name || ')') WHERE farmer_id = p_id;
      DELETE FROM farmer_documents WHERE farmer_id = p_id;
      DELETE FROM farmer_consents WHERE farmer_id = p_id;
    END IF;
    EXECUTE format('DELETE FROM public.%I WHERE id = $1', p_type) USING p_id;
  EXCEPTION WHEN foreign_key_violation THEN RAISE EXCEPTION '% is already used, so it cannot be deleted. Archive it instead.', v_name; END;
  UPDATE audit_logs SET reason = NULLIF(btrim(p_reason), '') WHERE txid = txid_current() AND source = 'db' AND record_id = p_id AND table_name = p_type AND p_reason IS NOT NULL;
  RETURN v_name;
END $$;

SELECT _patch_function('cancel_entry(text,uuid,text)', a, n) FROM (VALUES
  ($a$PERFORM require_entry_right(p_type, 'cancel');$a$, $n$PERFORM require_entry_right(p_type, 'cancel'); IF cfg ? 'master' THEN RETURN _archive_master(p_type, p_id, p_reason); END IF;$n$),
  ($a$IF v_st IN ('CLOSED', 'FULLY_RECEIVED', 'CONVERTED') THEN$a$, $n$IF v_st IN ('CLOSED', 'FULLY_RECEIVED', 'CONVERTED', 'DELIVERED', 'RETURNED', 'INVOICED') THEN$n$),
  ($a$IF v_st <> 'DRAFT' AND p_type IN ('sales_invoices', 'purchase_invoices', 'payment_receipts', 'journal_vouchers', 'credit_notes', 'purchase_returns') THEN$a$,
   $n$IF v_st NOT IN ('DRAFT', 'APPROVED') AND p_type IN ('sales_invoices', 'purchase_invoices', 'payment_receipts', 'journal_vouchers', 'credit_notes', 'purchase_returns', 'stock_transfers', 'stock_adjustments', 'stock_journals', 'memo_purchases') THEN$n$)) v(a, n);
SELECT _patch_function('delete_entry(text,uuid,text)', $a$PERFORM require_entry_right(p_type, 'delete');$a$,
  $n$PERFORM require_entry_right(p_type, 'delete'); IF cfg ? 'master' THEN RETURN _delete_master(p_type, p_id, p_reason); END IF;$n$);
SELECT _patch_function('_audit_derived(text)', $a$'corrected_at', 'cancelled_at'$a$, $n$'corrected_at', 'ledger_entry_id', 'qty_before', 'cancelled_at'$n$);

DROP FUNCTION public._patch_function(regprocedure, text, text);
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['_batch_on_hand(uuid)', '_set_batches(uuid[])', '_recount_batches(uuid[])', '_post_adjustment(uuid)', '_post_stock_journal(uuid)', '_stock_entry_reverse(text,uuid,boolean,text)', '_drop_batches(uuid[],text)',
      '_stock_entry_repost(text,uuid,jsonb,jsonb)', '_entry_clean_lines(text,uuid,text,jsonb)', '_archive_master(text,uuid,text)', '_master_used(text,uuid)', '_delete_master(text,uuid,text)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon, authenticated';
  END LOOP;
  FOREACH f IN ARRAY ARRAY['require_master_edit(text,uuid)', 'restore_entry(text,uuid)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || f || ' TO authenticated, service_role';
  END LOOP;
END $$;

SELECT attach_readonly_guard();
SELECT attach_audit_log() AS tables_recorded;
NOTIFY pgrst, 'reload schema';
