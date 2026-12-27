-- ============================================================
-- Migration 086: edit / cancel / delete rights (084, 085) for the last kinds of entry.
--   gate_passes            corrected under the same number (vehicle, driver, packages, remarks); cancel = the old "void".
--   cf_claims              corrected while open or submitted; a closed claim only in its outcome; cancel at any time (a claim books no money).
--   sales_return_requests  corrected until it is credited: when goods or quantities change, both checks and the approval are done again.
--   licences               master data: edit, archive / restore, delete only when no sale was made on it. LOAs stay on the party's form.
-- None of these is ever a draft, so there is nothing to delete on the first three: they are cancelled and keep their number.
-- Also: a licence is marked verified by an admin only (so far only the screen checked that), and a verified licence that somebody else changes
-- has to be verified again.
-- ============================================================

-- ─── 1. Columns ──────────────────────────────────────────────
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['gate_passes', 'cf_claims', 'sales_return_requests'] LOOP
    EXECUTE format('ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS cancelled_at timestamptz, ADD COLUMN IF NOT EXISTS cancelled_by uuid REFERENCES auth.users(id),
                    ADD COLUMN IF NOT EXISTS cancelled_by_name text, ADD COLUMN IF NOT EXISTS cancel_reason text, ADD COLUMN IF NOT EXISTS corrected_at timestamptz,
                    ADD COLUMN IF NOT EXISTS updated_at timestamptz NOT NULL DEFAULT now()', t);
    EXECUTE format('DROP TRIGGER IF EXISTS set_updated_at ON public.%I', t);
  END LOOP;
END $$;

ALTER TABLE gate_passes ADD COLUMN IF NOT EXISTS status text NOT NULL DEFAULT 'ISSUED';
ALTER TABLE gate_passes DROP CONSTRAINT IF EXISTS gate_passes_status_check;
ALTER TABLE gate_passes ADD CONSTRAINT gate_passes_status_check CHECK (status IN ('ISSUED', 'CANCELLED') AND (status = 'CANCELLED') = (voided_at IS NOT NULL)) NOT VALID;
ALTER TABLE cf_claims DROP CONSTRAINT IF EXISTS cf_claims_status_check;
ALTER TABLE cf_claims ADD CONSTRAINT cf_claims_status_check CHECK (status IN ('OPEN', 'SUBMITTED', 'SETTLED', 'REJECTED', 'WRITTEN_OFF', 'CANCELLED'));
ALTER TABLE sales_return_requests DROP CONSTRAINT IF EXISTS sales_return_requests_status_check;
ALTER TABLE sales_return_requests ADD CONSTRAINT sales_return_requests_status_check CHECK (status IN ('SUBMITTED', 'APPROVED', 'REJECTED', 'CREDITED', 'CANCELLED'));
ALTER TABLE sales_return_request_lines ADD COLUMN IF NOT EXISTS line_no integer;

-- what older rows need; nobody changed them, so the audit log stays silent
ALTER TABLE gate_passes DISABLE TRIGGER zz_audit;
ALTER TABLE sales_return_request_lines DISABLE TRIGGER zz_audit;
UPDATE gate_passes g SET status = 'CANCELLED', cancelled_at = voided_at, cancelled_by = voided_by, cancel_reason = void_reason,
       cancelled_by_name = (SELECT full_name FROM user_profiles p WHERE p.id = g.voided_by)
 WHERE voided_at IS NOT NULL AND status <> 'CANCELLED';
UPDATE sales_return_request_lines t SET line_no = n.n
  FROM (SELECT x.id, row_number() OVER (PARTITION BY x.request_id ORDER BY s.line_no, x.id) n FROM sales_return_request_lines x JOIN sales_invoice_lines s ON s.id = x.original_line_id) n
 WHERE n.id = t.id AND t.line_no IS NULL;
ALTER TABLE gate_passes ENABLE TRIGGER zz_audit;
ALTER TABLE sales_return_request_lines ENABLE TRIGGER zz_audit;
ALTER TABLE gate_passes VALIDATE CONSTRAINT gate_passes_status_check;

DROP TRIGGER IF EXISTS b_next_line_no ON sales_return_request_lines;
CREATE TRIGGER b_next_line_no BEFORE INSERT ON sales_return_request_lines FOR EACH ROW EXECUTE FUNCTION public.trg_next_line_no('request_id');
DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['gate_passes', 'cf_claims', 'sales_return_requests'] LOOP
    EXECUTE format('CREATE TRIGGER set_updated_at BEFORE UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.set_updated_at()', t);
  END LOOP;
END $$;

/** The older "void" columns follow the cancelling: views and the one-pass-per-document rule read them. */
CREATE OR REPLACE FUNCTION public.trg_gate_pass_void() RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF NEW.status = 'CANCELLED' AND OLD.status <> 'CANCELLED' THEN
    NEW.voided_at := COALESCE(NEW.cancelled_at, now()); NEW.voided_by := NEW.cancelled_by; NEW.void_reason := NEW.cancel_reason;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS b_gate_pass_void ON gate_passes;
CREATE TRIGGER b_gate_pass_void BEFORE UPDATE ON gate_passes FOR EACH ROW EXECUTE FUNCTION public.trg_gate_pass_void();

-- ─── 2. The new kinds of entry ───────────────────────────────
CREATE OR REPLACE FUNCTION public._entry_types() RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY['sales_invoices','sales_orders','sales_quotations','credit_notes','purchase_invoices','purchase_orders','purchase_returns','payment_receipts','journal_vouchers',
               'sales_return_requests','memo_purchases','stock_transfers','stock_adjustments','stock_journals','delivery_challans','gate_passes','cf_claims',
               'parties','farmers','products','locations','transporters','licences'] $$;

/** Changes one line of an existing function; stops the migration when that line is not there exactly once. */
CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

SELECT _patch_function('_entry_cfg(text)', $a$WHEN 'parties'      THEN$a$, $n$WHEN 'gate_passes' THEN '{"num":"gate_pass_no","date":"pass_date","edit":true,"name":"Gate pass",
      "h":["vehicle_no","driver_name","driver_mobile","total_packages","security_officer_name","remarks"],
      "light":["vehicle_no","driver_name","driver_mobile","total_packages","security_officer_name","remarks"]}'::jsonb
    WHEN 'cf_claims' THEN '{"num":"claim_no","date":"created_at","edit":true,"name":"C&F claim",
      "h":["claim_type","location_id","against_party_id","product_id","batch_id","qty","claim_value","description","settled_amount","settlement_ref","settlement_note"],
      "light":["settled_amount","settlement_ref","settlement_note"]}'::jsonb
    WHEN 'sales_return_requests' THEN '{"num":"request_no","date":"request_date","lines":"sales_return_request_lines","fk":"request_id","edit":true,"name":"Return request",
      "h":["request_date","reason_code","reason_detail","party_letter_ref","goods_delivered","goods_marketable","buyer_itc_claimed","current_location_note","subsidy_pos_status"],
      "light":["reason_detail","party_letter_ref","current_location_note","subsidy_pos_status"],
      "l":["original_line_id","product_id","batch_id","invoiced_qty","previously_returned_qty","requested_qty","sold_by_buyer_qty"]}'::jsonb
    WHEN 'licences'     THEN '{"num":"licence_number","master":true,"edit":true,"name":"Licence","h":[],"light":[]}'::jsonb
    WHEN 'parties'      THEN$n$);
SELECT _patch_function('_audit_derived(text)', $a$'qty_before', 'cancelled_at'$a$, $n$'qty_before', 'voided_at', 'voided_by', 'void_reason', 'cancelled_at'$n$);

-- ─── 3. Licences: rights, LOAs and verification ──────────────
SELECT _patch_function('trg_entry_rights()', $a$IF cfg ? 'master' THEN$a$, $n$IF TG_TABLE_NAME = 'licences' AND ((o->>'is_loa')::boolean OR (n->>'is_loa')::boolean) THEN      -- save_party_loas asks for the right on the party
    IF current_setting('fl.loa_internal', true) = 'on' THEN RETURN NEW; END IF;
    RAISE EXCEPTION '% is an LOA: change it on the form of its party (Master Data, Parties)', o->>'licence_number';
  END IF;
  IF cfg ? 'master' THEN$n$);
SELECT _patch_function('save_party_loas(uuid,boolean,jsonb)', a, n) FROM (VALUES
  ($a$PERFORM public.require_master_edit('parties', p_party);$a$, $n$PERFORM public.require_master_edit('parties', p_party); PERFORM set_config('fl.loa_internal', 'on', true);$n$),
  ($a$UPDATE parties SET display_name = NULL WHERE id = p_party;$a$, $n$PERFORM set_config('fl.loa_internal', 'off', true); UPDATE parties SET display_name = NULL WHERE id = p_party;$n$)) v(a, n);

/** Fertilizer is sold on a verified licence only, so an admin verifies it, and verifies it again after somebody else changed it. */
CREATE OR REPLACE FUNCTION public.trg_licence_rules() RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') OR current_setting('fl.loa_internal', true) = 'on' THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' AND NEW.is_loa THEN RAISE EXCEPTION 'An LOA is entered on the form of its party (Master Data, Parties)'; END IF;
  IF has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) OR NEW.verification_status::text <> 'VERIFIED' THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' OR OLD.verification_status::text <> 'VERIFIED' THEN RAISE EXCEPTION 'Only a Super Admin or Branch Admin can mark a licence as verified' USING ERRCODE = '42501'; END IF;
  IF (NEW.licence_number, NEW.licence_type, NEW.entity_type, NEW.entity_id, NEW.party_id, NEW.location_id, NEW.valid_from, NEW.valid_to, NEW.approved_categories, NEW.approved_districts, NEW.status)
     IS DISTINCT FROM (OLD.licence_number, OLD.licence_type, OLD.entity_type, OLD.entity_id, OLD.party_id, OLD.location_id, OLD.valid_from, OLD.valid_to, OLD.approved_categories, OLD.approved_districts, OLD.status) THEN
    NEW.verification_status := 'UNVERIFIED'; NEW.verified_by := NULL; NEW.verified_at := NULL;
  ELSE
    NEW.verified_by := OLD.verified_by; NEW.verified_at := OLD.verified_at;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS f_licence_rules ON licences;
CREATE TRIGGER f_licence_rules BEFORE INSERT OR UPDATE ON licences FOR EACH ROW EXECUTE FUNCTION public.trg_licence_rules();

CREATE OR REPLACE FUNCTION public._master_guard(p_type text, j jsonb) RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_type = 'licences' AND (j->>'is_loa')::boolean THEN RAISE EXCEPTION '% is an LOA: change it on the form of its party (Master Data, Parties)', j->>'licence_number'; END IF;
END $$;
SELECT _patch_function('_archive_master(text,uuid,text)', $a$v_name := _audit_label(p_type, j, true);$a$, $n$v_name := _audit_label(p_type, j, true); PERFORM _master_guard(p_type, j);$n$);
SELECT _patch_function('_delete_master(text,uuid,text)',  $a$v_name := _audit_label(p_type, j, true);$a$, $n$v_name := _audit_label(p_type, j, true); PERFORM _master_guard(p_type, j);$n$);
SELECT _patch_function('restore_entry(text,uuid)', $a$IF j IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF;$a$, $n$IF j IS NULL THEN RAISE EXCEPTION 'Record not found'; END IF; PERFORM _master_guard(p_type, j);$n$);
-- no table points at a licence, but the sales to its party were made on it
SELECT _patch_function('_master_used(text,uuid)', $a$IF cardinality(v_out) = 0 THEN RETURN NULL; END IF;$a$, $n$IF p_type = 'licences' AND EXISTS (SELECT 1 FROM licences l JOIN sales_invoices i ON i.customer_id IN (l.party_id, l.entity_id) AND i.tenant_id = l.tenant_id
                                          AND i.status::text = 'POSTED' AND i.invoice_date BETWEEN l.valid_from AND l.valid_to WHERE l.id = p_id) THEN
    v_out := v_out || 'sales to its party while it was valid'::text; END IF;
  IF cardinality(v_out) = 0 THEN RETURN NULL; END IF;$n$);

-- ─── 4. The same rights for direct changes ───────────────────
DO $$ DECLARE t text; c jsonb; BEGIN
  FOREACH t IN ARRAY ARRAY['gate_passes', 'cf_claims', 'sales_return_requests', 'licences'] LOOP
    c := _entry_cfg(t);
    EXECUTE format('DROP TRIGGER IF EXISTS e_entry_rights ON public.%I', t);
    EXECUTE format('CREATE TRIGGER e_entry_rights BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.trg_entry_rights()', t);
    CONTINUE WHEN c->>'lines' IS NULL;
    EXECUTE format('DROP TRIGGER IF EXISTS e_entry_rights ON public.%I', c->>'lines');
    EXECUTE format('CREATE TRIGGER e_entry_rights BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.trg_entry_line_rights(%L, %L)', c->>'lines', t, c->>'fk');
  END LOOP;
END $$;

/** Voiding a pass is cancelling it: the same right, the same trace. */
CREATE OR REPLACE FUNCTION public.void_gate_pass(p_id uuid, p_reason text) RETURNS gate_passes
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE g gate_passes%ROWTYPE;
BEGIN
  PERFORM public.require_permission('inventory', 'create');
  IF public.get_tenant_id() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF COALESCE(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'A reason is required to void a gate pass'; END IF;
  IF NOT EXISTS (SELECT 1 FROM gate_passes WHERE id = p_id AND tenant_id = public.get_tenant_id() AND voided_at IS NULL) THEN RAISE EXCEPTION 'Gate pass not found or already voided'; END IF;
  PERFORM cancel_entry('gate_passes', p_id, p_reason);
  SELECT * INTO g FROM gate_passes WHERE id = p_id;
  RETURN g;
END $$;

-- ─── 5. What stands in the way ───────────────────────────────
SELECT _patch_function('_entry_blocker(text,uuid)', a, n) FROM (VALUES
  ($a$FROM sales_return_requests WHERE original_invoice_id = p_id AND status <> 'REJECTED' LIMIT 1;$a$, $n$FROM sales_return_requests WHERE original_invoice_id = p_id AND status NOT IN ('REJECTED', 'CANCELLED') LIMIT 1;$n$),
  ($a$return request %s is made on it: reject that first$a$, $n$return request %s is made on it: cancel that first$n$),
  ($a$ELSIF p_type = 'purchase_orders' THEN$a$, $n$ELSIF p_type = 'sales_return_requests' THEN
    SELECT credit_note_number INTO v FROM credit_notes WHERE return_request_id = p_id AND status <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('credit note %s is made on it: cancel or delete that first', v); END IF;
  ELSIF p_type = 'cf_claims' THEN
    IF j->>'status' IN ('SETTLED', 'REJECTED', 'WRITTEN_OFF') THEN RETURN format('the claim is already %s', lower(replace(j->>'status', '_', ' '))); END IF;
  ELSIF p_type = 'purchase_orders' THEN$n$)) v(a, n);

-- ─── 6. Correcting ───────────────────────────────────────────
/** The sent fields as they are stored; refuses what can never be corrected. */
CREATE OR REPLACE FUNCTION public._entry_clean_header(p_type text, p_old jsonb, h jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE v text; k text;
BEGIN
  IF p_type NOT IN ('gate_passes', 'cf_claims', 'sales_return_requests') THEN RETURN h; END IF;
  FOREACH k IN ARRAY ARRAY['driver_name', 'security_officer_name', 'remarks', 'description', 'settlement_ref', 'settlement_note', 'reason_detail', 'party_letter_ref', 'current_location_note', 'subsidy_pos_status'] LOOP
    IF h ? k THEN h := h || jsonb_build_object(k, NULLIF(btrim(h->>k), '')); END IF;
  END LOOP;
  IF p_type = 'gate_passes' THEN
    IF h ? 'vehicle_no' THEN
      v := upper(regexp_replace(COALESCE(h->>'vehicle_no', ''), '[\s\-]', '', 'g'));
      IF v !~ '^[A-Z0-9]{6,12}$' THEN RAISE EXCEPTION 'Enter a valid vehicle number (e.g. MH12AB1234)'; END IF;
      h := h || jsonb_build_object('vehicle_no', v);
    END IF;
    IF h ? 'driver_mobile' THEN
      v := NULLIF(regexp_replace(COALESCE(h->>'driver_mobile', ''), '\D', '', 'g'), '');
      IF length(v) = 12 AND left(v, 2) = '91' THEN v := right(v, 10); END IF;
      IF v !~ '^[0-9]{10}$' OR (v IS NULL AND btrim(h->>'driver_mobile') <> '') THEN RAISE EXCEPTION 'Driver mobile must be a 10-digit number'; END IF;
      h := h || jsonb_build_object('driver_mobile', v);
    END IF;
  ELSIF p_type = 'cf_claims' THEN
    IF p_old->>'status' IN ('OPEN', 'SUBMITTED') THEN h := h - 'settled_amount' - 'settlement_ref' - 'settlement_note';       -- recorded when the claim is submitted or closed
    ELSIF p_old->>'status' <> 'SETTLED' THEN h := h - 'settled_amount'; END IF;
    -- another product: the old batch does not belong to it
    IF h ? 'product_id' AND NOT h ? 'batch_id' AND _audit_uuid(h->>'product_id') IS DISTINCT FROM _audit_uuid(p_old->>'product_id') THEN h := h || '{"batch_id":null}'; END IF;
  ELSIF p_old->>'status' = 'REJECTED' THEN
    RAISE EXCEPTION '% is rejected and cannot be changed: record a new request', p_old->>'request_no';
  END IF;
  RETURN h;
END $$;

/** The items of a return request: product, batch and quantity sold always come from the invoice. */
CREATE OR REPLACE FUNCTION public._return_lines(p_id uuid, p_lines jsonb) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE e jsonb; out_ jsonb := '[]'::jsonb; v_inv uuid; x sales_return_request_lines%ROWTYPE; s sales_invoice_lines%ROWTYPE; v_prev numeric;
BEGIN
  SELECT original_invoice_id INTO v_inv FROM sales_return_requests WHERE id = p_id;
  FOR e IN SELECT value FROM jsonb_array_elements(p_lines) LOOP
    CONTINUE WHEN e ? 'requested_qty' AND COALESCE(NULLIF(e->>'requested_qty', '')::numeric, 0) = 0;       -- nothing of this item comes back any more
    e := e - 'product_id' - 'batch_id' - 'invoiced_qty' - 'previously_returned_qty';
    SELECT * INTO x FROM sales_return_request_lines WHERE id = _audit_uuid(e->>'id') AND request_id = p_id;
    IF x.id IS NOT NULL AND COALESCE(_audit_uuid(e->>'original_line_id'), x.original_line_id) = x.original_line_id THEN out_ := out_ || jsonb_build_array(e); CONTINUE; END IF;
    SELECT * INTO s FROM sales_invoice_lines WHERE id = _audit_uuid(e->>'original_line_id') AND invoice_id = v_inv;
    IF NOT FOUND THEN RAISE EXCEPTION 'An item is not on the invoice of this return'; END IF;
    SELECT COALESCE(SUM(l.return_qty), 0) INTO v_prev FROM credit_note_lines l JOIN credit_notes c ON c.id = l.credit_note_id WHERE l.original_line_id = s.id AND c.status = 'POSTED';
    out_ := out_ || jsonb_build_array(jsonb_build_object('sold_by_buyer_qty', 0) || jsonb_strip_nulls(e) || jsonb_build_object('product_id', s.product_id, 'batch_id', s.batch_id, 'invoiced_qty', s.qty, 'previously_returned_qty', v_prev));
  END LOOP;
  IF jsonb_array_length(out_) = 0 THEN RAISE EXCEPTION 'A return needs at least one item: cancel the request if nothing comes back'; END IF;
  RETURN out_;
END $$;
SELECT _patch_function('_entry_clean_lines(text,uuid,text,jsonb)', $a$ELSE p_lines END$a$, $n$WHEN p_type = 'sales_return_requests' THEN _return_lines(p_id, p_lines)
    ELSE p_lines END$n$);

/** The rules of the form once more on the corrected entry (these entries are not posted, so no posting function checks them). */
CREATE OR REPLACE FUNCTION public._entry_check(p_type text, p_id uuid, p_old jsonb, p_heavy boolean) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE c cf_claims%ROWTYPE; q sales_return_requests%ROWTYPE; v_inv sales_invoices%ROWTYPE; r record; v_prev numeric; v_open numeric;
BEGIN
  IF p_type = 'cf_claims' THEN
    SELECT * INTO c FROM cf_claims WHERE id = p_id;
    IF p_heavy THEN
      IF c.source <> 'MANUAL' AND (c.claim_type, c.location_id, c.product_id, c.batch_id, c.qty) IS DISTINCT FROM
         (p_old->>'claim_type', (p_old->>'location_id')::uuid, (p_old->>'product_id')::uuid, (p_old->>'batch_id')::uuid, (p_old->>'qty')::numeric) THEN
        RAISE EXCEPTION 'Type, location, product and quantity of % come from what the C&F agent reported: only the party, the value and the description can be corrected', c.claim_no;
      END IF;
      IF NOT EXISTS (SELECT 1 FROM locations WHERE id = c.location_id AND tenant_id = c.tenant_id AND organisation_id = c.organisation_id) THEN RAISE EXCEPTION 'Location not found'; END IF;
      IF NOT EXISTS (SELECT 1 FROM parties WHERE id = c.against_party_id AND tenant_id = c.tenant_id) THEN RAISE EXCEPTION 'Choose who the claim is against (supplier, transporter or C&F agent)'; END IF;
      IF c.product_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM products WHERE id = c.product_id AND tenant_id = c.tenant_id) THEN RAISE EXCEPTION 'Product not found'; END IF;
      IF c.batch_id IS NOT NULL AND NOT EXISTS (SELECT 1 FROM batch_register WHERE id = c.batch_id AND tenant_id = c.tenant_id AND product_id IS NOT DISTINCT FROM c.product_id) THEN
        RAISE EXCEPTION 'Batch not found for this product'; END IF;
      IF c.qty = 0 AND c.claim_value = 0 THEN RAISE EXCEPTION 'Give the quantity or the value claimed'; END IF;
      IF length(COALESCE(c.description, '')) < 10 THEN RAISE EXCEPTION 'Describe the claim in at least 10 characters'; END IF;
    END IF;
    IF c.status = 'SETTLED' AND (c.settled_amount IS NULL OR c.settlement_ref IS NULL) THEN RAISE EXCEPTION 'A settled claim needs its amount and reference'; END IF;
    IF c.status IN ('REJECTED', 'WRITTEN_OFF') AND length(COALESCE(c.settlement_note, '')) < 10 THEN RAISE EXCEPTION 'Explain why the claim is % (at least 10 characters)', lower(replace(c.status, '_', ' ')); END IF;

  ELSIF p_type = 'sales_return_requests' THEN
    SELECT * INTO q FROM sales_return_requests WHERE id = p_id;
    IF length(q.reason_detail) < 10 THEN RAISE EXCEPTION 'Describe the reason in at least 10 characters'; END IF;
    IF NOT p_heavy THEN RETURN; END IF;
    SELECT * INTO v_inv FROM sales_invoices WHERE id = q.original_invoice_id;
    IF q.request_date > GREATEST(CURRENT_DATE, ist_today()) THEN RAISE EXCEPTION 'The request date cannot be in the future'; END IF;
    IF q.request_date < v_inv.invoice_date THEN RAISE EXCEPTION 'The request date is before the invoice date (%)', to_char(v_inv.invoice_date, 'DD-MM-YYYY'); END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended('srr:' || q.tenant_id::text, 0));
    FOR r IN SELECT x.*, s.qty AS sold, s.line_no AS inv_line FROM sales_return_request_lines x JOIN sales_invoice_lines s ON s.id = x.original_line_id WHERE x.request_id = p_id LOOP
      SELECT COALESCE(SUM(l.return_qty), 0) INTO v_prev FROM credit_note_lines l JOIN credit_notes n ON n.id = l.credit_note_id WHERE l.original_line_id = r.original_line_id AND n.status = 'POSTED';
      SELECT COALESCE(SUM(COALESCE(x.verified_qty, x.requested_qty)), 0) INTO v_open FROM sales_return_request_lines x JOIN sales_return_requests o ON o.id = x.request_id
       WHERE x.original_line_id = r.original_line_id AND o.status IN ('SUBMITTED', 'APPROVED') AND o.id <> p_id;
      IF r.requested_qty + r.sold_by_buyer_qty > r.sold - v_prev - v_open THEN
        RAISE EXCEPTION 'Line %: % to return + % sold by the buyer is more than the % still open on the invoice (% sold, % already credited, % on other open requests)',
          r.inv_line, trim_scale(r.requested_qty), trim_scale(r.sold_by_buyer_qty), trim_scale(r.sold - v_prev - v_open), trim_scale(r.sold), trim_scale(v_prev), trim_scale(v_open);
      END IF;
    END LOOP;
    -- the checks and the approval were made on the old goods and quantities
    UPDATE sales_return_request_lines SET verified_qty = NULL WHERE request_id = p_id AND verified_qty IS NOT NULL;
    UPDATE sales_return_requests SET status = 'SUBMITTED', buyer_sold_any = EXISTS (SELECT 1 FROM sales_return_request_lines WHERE request_id = p_id AND sold_by_buyer_qty > 0),
           compliance_status = 'PENDING', ifms_status = NULL, ifms_correction_ref = NULL, itc_declaration_ref = NULL, compliance_note = NULL, compliance_by = NULL, compliance_at = NULL,
           custody_status = 'PENDING', actual_status = NULL, return_location_id = NULL, custody_note = NULL, custody_by = NULL, custody_at = NULL,
           approval_authority = NULL, approval_note = NULL, approved_by = NULL, approved_at = NULL
     WHERE id = p_id;
  END IF;
END $$;

SELECT _patch_function('amend_entry(text,uuid,jsonb,jsonb,text,timestamptz,text)', a, n) FROM (VALUES
  ($a$SELECT array_agg(c) INTO v_hcols FROM jsonb_array_elements_text(cfg->'h') c WHERE p_header ? c;$a$,
   $n$p_header := _entry_clean_header(p_type, v_old, p_header);
  SELECT array_agg(c) INTO v_hcols FROM jsonb_array_elements_text(cfg->'h') c WHERE p_header ? c;$n$),
  -- a check that was recorded wrongly is done again although the request itself was right
  ($a$IF v_lines_same AND NOT EXISTS (SELECT 1 FROM unnest(v_hcols) c WHERE v_old->c IS DISTINCT FROM v_new->c) THEN$a$,
   $n$v_heavy := v_heavy OR (p_type = 'sales_return_requests' AND COALESCE(p_header->>'redo_checks', '') = 'true' AND 'VERIFIED' IN (v_old->>'compliance_status', v_old->>'custody_status'));
  IF NOT v_heavy AND v_lines_same AND NOT EXISTS (SELECT 1 FROM unnest(v_hcols) c WHERE v_old->c IS DISTINCT FROM v_new->c) THEN$n$),
  ($a$'sales_quotations', 'delivery_challans') AND NOT$a$, $n$'sales_quotations', 'delivery_challans', 'gate_passes', 'cf_claims', 'sales_return_requests') AND NOT$n$),
  ($a$PERFORM _audit_corrected(p_type, p_id, v_why);$a$, $n$PERFORM _entry_check(p_type, p_id, v_old, v_heavy);
  PERFORM _audit_corrected(p_type, p_id, v_why);$n$)) v(a, n);

-- ─── 7. Cancelling ───────────────────────────────────────────
SELECT _patch_function('cancel_entry(text,uuid,text)', a, n) FROM (VALUES
  ($a$'DELIVERED', 'RETURNED', 'INVOICED') THEN$a$, $n$'DELIVERED', 'RETURNED', 'INVOICED') OR (p_type = 'sales_return_requests' AND v_st = 'REJECTED') THEN$n$),
  -- a claim books no money: even a closed one can be taken out
  ($a$IF v_st <> 'DRAFT' OR p_type = 'journal_vouchers' THEN$a$, $n$IF (v_st <> 'DRAFT' OR p_type = 'journal_vouchers') AND p_type <> 'cf_claims' THEN$n$)) v(a, n);

-- ─── 8. Views ────────────────────────────────────────────────
DROP VIEW IF EXISTS vw_gate_passes;
CREATE VIEW vw_gate_passes WITH (security_invoker = true) AS
SELECT g.*, l.name AS location_name, (g.voided_at IS NOT NULL) AS is_voided
  FROM gate_passes g JOIN locations l ON l.id = g.location_id;
GRANT SELECT ON vw_gate_passes TO authenticated;

-- as in 061, without cancelled requests in the party's count, and with who cancelled or corrected it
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
       (SELECT COUNT(*) FROM sales_return_requests o WHERE o.tenant_id = rq.tenant_id AND o.customer_id = rq.customer_id AND o.status <> 'CANCELLED'
           AND o.request_date > rq.request_date - 365 AND o.request_date <= rq.request_date) AS party_returns_12m,
       (rq.request_date - si.invoice_date) AS days_after_invoice,
       rq.cancelled_at, rq.cancelled_by_name, rq.cancel_reason, rq.corrected_at
  FROM sales_return_requests rq
  JOIN sales_invoices si ON si.id = rq.original_invoice_id
  LEFT JOIN parties p ON p.id = rq.customer_id
  LEFT JOIN LATERAL (SELECT c.* FROM credit_notes c WHERE c.return_request_id = rq.id AND c.status <> 'CANCELLED'
                      ORDER BY (c.status = 'POSTED') DESC, c.created_at DESC LIMIT 1) cn ON true;
GRANT SELECT ON vw_return_register TO authenticated;

DROP FUNCTION public._patch_function(regprocedure, text, text);
DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['_entry_clean_header(text,jsonb,jsonb)', '_return_lines(uuid,jsonb)', '_entry_check(text,uuid,jsonb,boolean)', '_master_guard(text,jsonb)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon, authenticated';
  END LOOP;
END $$;

SELECT attach_readonly_guard();
SELECT attach_audit_log() AS tables_recorded;
NOTIFY pgrst, 'reload schema';
