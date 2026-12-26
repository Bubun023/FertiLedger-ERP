-- ============================================================
-- Migration 084: edit / cancel / delete entries, by the rights an admin gives each user.
-- Product owner's decisions (2026-12-26):
--   * EDIT: also a POSTED entry. It keeps its number; the old stock and ledger postings are reversed and the corrected ones
--     posted, in one transaction. Refused once the month is locked or a later entry depends on it.
--   * CANCEL: stock and accounts are reversed, the entry stays in the list as CANCELLED with its number, who and why.
--   * DELETE: drafts only.
--   * WHO: entry_rights, set per user and per type of entry. A Super Admin always may; a Branch Admin may unless somebody
--     changed it; everyone else only what was ticked for them.
-- Entry types = table names: sales_invoices, purchase_invoices, payment_receipts, journal_vouchers, sales_orders,
-- purchase_orders, sales_quotations, credit_notes, purchase_returns (credit and debit notes: cancel / delete, no edit).
-- ============================================================

-- ─── 1. Columns ──────────────────────────────────────────────
ALTER TYPE quotation_status ADD VALUE IF NOT EXISTS 'CANCELLED';

DO $$ DECLARE t text; BEGIN
  FOREACH t IN ARRAY ARRAY['sales_invoices','purchase_invoices','payment_receipts','journal_vouchers','sales_orders','purchase_orders',
                           'sales_quotations','credit_notes','purchase_returns'] LOOP
    EXECUTE format('ALTER TABLE public.%I ADD COLUMN IF NOT EXISTS cancelled_at timestamptz, ADD COLUMN IF NOT EXISTS cancelled_by uuid REFERENCES auth.users(id),
                    ADD COLUMN IF NOT EXISTS cancelled_by_name text, ADD COLUMN IF NOT EXISTS cancel_reason text, ADD COLUMN IF NOT EXISTS corrected_at timestamptz', t);
  END LOOP;
END $$;

-- a draft may be cancelled too (these two checks allowed DRAFT or a posted date only)
ALTER TABLE sales_invoices DROP CONSTRAINT IF EXISTS si_posting_guard;
ALTER TABLE sales_invoices ADD CONSTRAINT si_posting_guard CHECK (status::text IN ('DRAFT', 'CANCELLED') OR (posted_at IS NOT NULL AND posted_by IS NOT NULL));
ALTER TABLE purchase_invoices DROP CONSTRAINT IF EXISTS pi_posting_date_immutable;
ALTER TABLE purchase_invoices ADD CONSTRAINT pi_posting_date_immutable CHECK (status::text IN ('DRAFT', 'CANCELLED') OR posted_at IS NOT NULL);
-- the MFMS DD number of a cancelled invoice can go on the invoice that replaces it
DROP INDEX IF EXISTS uq_si_mfms_dd;
CREATE UNIQUE INDEX uq_si_mfms_dd ON sales_invoices (tenant_id, organisation_id, upper(mfms_dd_number)) WHERE mfms_dd_number IS NOT NULL AND status <> 'CANCELLED'::invoice_status_enum;

-- ─── 2. Rights ───────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS entry_rights (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id   uuid NOT NULL REFERENCES tenants(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  entry_type  text NOT NULL,
  can_edit    boolean NOT NULL DEFAULT false,
  can_cancel  boolean NOT NULL DEFAULT false,
  can_delete  boolean NOT NULL DEFAULT false,
  updated_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  uuid REFERENCES auth.users(id),
  UNIQUE (tenant_id, user_id, entry_type)
);
ALTER TABLE entry_rights ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS entry_rights_read ON entry_rights;
CREATE POLICY entry_rights_read ON entry_rights FOR SELECT USING (tenant_id = public.get_tenant_id());
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON entry_rights FROM anon, authenticated;
GRANT SELECT ON entry_rights TO authenticated;

/** What the screens may change on each type: h = header fields, light = header fields that touch neither stock nor accounts, l = item fields. */
CREATE OR REPLACE FUNCTION public._entry_cfg(p_type text) RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_type
    WHEN 'sales_invoices' THEN '{"num":"invoice_number","date":"invoice_date","lines":"sales_invoice_lines","fk":"invoice_id","edit":true,"name":"Invoice",
      "h":["invoice_date","invoice_type","sale_type","so_id","customer_id","customer_name","customer_gstin","customer_phone","customer_address","customer_state_code","from_location","ship_to_customer_id","ship_to_address","cf_delivery_order_ref","cf_withdrawal_req_no","eway_bill_number","place_of_supply","is_interstate","is_reverse_charge","payment_terms_days","due_date","gross_amount","total_discount","taxable_amount","cgst_amount","sgst_amount","igst_amount","other_charges","round_off","net_receivable","narration"],
      "light":["eway_bill_number","payment_terms_days","due_date","narration"],
      "l":["so_line_id","location_id","product_id","description","hsn_code","batch_id","batch_number","expiry_date","qty","unit_of_measure","unit_price","mrp","discount_percent","discount_amount","taxable_amount","gst_rate","cgst_rate","cgst_amount","sgst_rate","sgst_amount","igst_rate","igst_amount","line_total"]}'::jsonb
    WHEN 'purchase_invoices' THEN '{"num":"invoice_number","date":"invoice_date","lines":"purchase_invoice_lines","fk":"invoice_id","edit":true,"name":"Purchase invoice",
      "h":["invoice_date","supplier_id","supplier_type","supplier_invoice_no","supplier_invoice_date","received_at_location","place_of_supply","is_interstate","is_reverse_charge","payment_terms_days","due_date","gross_amount","total_discount","taxable_amount","cgst_amount","sgst_amount","igst_amount","other_charges","round_off","net_payable","narration"],
      "light":["supplier_invoice_no","supplier_invoice_date","payment_terms_days","due_date","narration"],
      "l":["product_id","description","hsn_code","batch_number","manufacture_date","expiry_date","received_qty","free_qty","unit_of_measure","unit_price","discount_percent","discount_amount","taxable_amount","gst_rate","cgst_rate","sgst_rate","igst_rate","cgst_amount","sgst_amount","igst_amount","line_total"]}'::jsonb
    WHEN 'payment_receipts' THEN '{"num":"receipt_no","date":"receipt_date","edit":true,"name":"Receipt",
      "h":["receipt_date","party_id","bank_account_id","payment_mode","amount","cheque_no","cheque_date","bank_name","bank_branch","utr_no","mr_no","narration"],"light":["utr_no"]}'::jsonb
    WHEN 'journal_vouchers' THEN '{"num":"voucher_no","date":"voucher_date","lines":"journal_voucher_lines","fk":"voucher_id","edit":true,"name":"Voucher",
      "h":["voucher_date","voucher_type","narration","total_debit","total_credit"],"light":["narration"],
      "l":["account_id","party_id","debit_amount","credit_amount","narration","cost_center"]}'::jsonb
    WHEN 'sales_orders' THEN '{"num":"order_number","date":"order_date","lines":"sales_order_lines","fk":"so_id","edit":true,"name":"Order",
      "h":["order_date","delivery_date","customer_id","customer_name","customer_gstin","customer_phone","from_location","payment_terms_days","is_credit_sale","advance_received","reference_no","narration","total_taxable_amount","total_gst_amount","total_amount"],
      "light":["delivery_date","customer_phone","payment_terms_days","advance_received","reference_no","narration"],
      "l":["product_id","description","ordered_qty","unit_of_measure","unit_price","discount_percent","taxable_amount","gst_rate","gst_amount","line_total","location_id"]}'::jsonb
    WHEN 'purchase_orders' THEN '{"num":"po_number","date":"po_date","lines":"purchase_order_lines","fk":"po_id","edit":true,"name":"Purchase order",
      "h":["po_date","supplier_id","expected_delivery_date","deliver_to_location","payment_terms_days","discount_percent","reference_no","narration","terms_and_conditions","total_taxable_amount","total_gst_amount","total_amount"],
      "light":["expected_delivery_date","payment_terms_days","reference_no","narration","terms_and_conditions"],
      "l":["product_id","description","ordered_qty","unit_of_measure","unit_price","discount_percent","gst_rate","gst_amount","total_amount","request_line_id"]}'::jsonb
    WHEN 'sales_quotations' THEN '{"num":"quotation_number","date":"quotation_date","lines":"sales_quotation_lines","fk":"quotation_id","edit":true,"name":"Quotation",
      "h":["quotation_date","valid_until","customer_id","customer_name","customer_phone","reference_no","narration","total_taxable_amount","total_gst_amount","total_amount"],"light":[],
      "l":["product_id","description","qty","unit_of_measure","unit_price","discount_percent","gst_rate","taxable_amount","gst_amount","line_total"]}'::jsonb
    WHEN 'credit_notes' THEN '{"num":"credit_note_number","date":"credit_note_date","lines":"credit_note_lines","fk":"credit_note_id","edit":false,"name":"Credit note","h":["credit_note_date","total_amount","taxable_amount","original_invoice_id","return_to_location"],"light":[]}'::jsonb
    WHEN 'purchase_returns' THEN '{"num":"return_number","date":"return_date","lines":"purchase_return_lines","fk":"return_id","edit":false,"name":"Debit note","h":["return_date","total_amount","taxable_amount","original_invoice_id","return_from_location"],"light":[]}'::jsonb
  END $$;
CREATE OR REPLACE FUNCTION public._entry_types() RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
  SELECT ARRAY['sales_invoices','sales_orders','sales_quotations','credit_notes','purchase_invoices','purchase_orders','purchase_returns','payment_receipts','journal_vouchers'] $$;

CREATE OR REPLACE FUNCTION public.entry_right(p_type text, p_action text) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE r entry_rights%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RETURN true; END IF;          -- migrations, service key
  IF NOT (p_type = ANY (_entry_types())) OR p_action NOT IN ('edit', 'cancel', 'delete') THEN RETURN false; END IF;
  IF p_action = 'edit' AND NOT (_entry_cfg(p_type)->>'edit')::boolean THEN RETURN false; END IF;
  IF NOT can_write() THEN RETURN false; END IF;
  IF has_any_role(ARRAY['SUPER_ADMIN']) THEN RETURN true; END IF;
  SELECT * INTO r FROM entry_rights WHERE user_id = auth.uid() AND entry_type = p_type AND tenant_id = get_tenant_id();
  IF FOUND THEN RETURN CASE p_action WHEN 'edit' THEN r.can_edit WHEN 'cancel' THEN r.can_cancel ELSE r.can_delete END; END IF;
  RETURN has_any_role(ARRAY['BRANCH_ADMIN']);
END $$;

CREATE OR REPLACE FUNCTION public.require_entry_right(p_type text, p_action text) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT entry_right(p_type, p_action) THEN
    RAISE EXCEPTION 'You do not have the right to % this entry. The Super Admin gives it under Admin, Users.', p_action USING ERRCODE = '42501';
  END IF;
END $$;

/** {"sales_invoices": {"edit": true, "cancel": false, "delete": false}, ...} of the signed-in user. */
CREATE OR REPLACE FUNCTION public.my_entry_rights() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT jsonb_object_agg(t, jsonb_build_object('edit', entry_right(t, 'edit'), 'cancel', entry_right(t, 'cancel'), 'delete', entry_right(t, 'delete')))
    FROM unnest(_entry_types()) t $$;

/** Only what was set by hand; the screen adds the defaults of the role. */
CREATE OR REPLACE FUNCTION public.save_entry_rights(p_user uuid, p_rights jsonb) RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_tenant uuid := get_tenant_id(); v_role text; t text; v jsonb; n int := 0;
BEGIN
  IF v_tenant IS NULL OR NOT has_permission('admin_users', 'update') THEN
    RAISE EXCEPTION 'Only a Super Admin can give rights' USING ERRCODE = '42501';
  END IF;
  SELECT r.name INTO v_role FROM user_roles ur JOIN roles r ON r.id = ur.role_id WHERE ur.user_id = p_user AND ur.tenant_id = v_tenant ORDER BY ur.created_at LIMIT 1;
  IF v_role IS NULL THEN RAISE EXCEPTION 'User not found in this company'; END IF;
  IF v_role = 'SUPER_ADMIN' THEN RAISE EXCEPTION 'A Super Admin always has all rights'; END IF;
  IF v_role = 'VIEWER' THEN RAISE EXCEPTION 'A Viewer can only read. Give the user another role first.'; END IF;
  FOR t, v IN SELECT * FROM jsonb_each(COALESCE(p_rights, '{}'::jsonb)) LOOP
    IF NOT (t = ANY (_entry_types())) THEN RAISE EXCEPTION 'Unknown entry type %', t; END IF;
    INSERT INTO entry_rights AS e (tenant_id, user_id, entry_type, can_edit, can_cancel, can_delete, updated_by)
    VALUES (v_tenant, p_user, t, COALESCE((v->>'edit')::boolean, false) AND (_entry_cfg(t)->>'edit')::boolean,
            COALESCE((v->>'cancel')::boolean, false), COALESCE((v->>'delete')::boolean, false), auth.uid())
    ON CONFLICT (tenant_id, user_id, entry_type) DO UPDATE
      SET can_edit = EXCLUDED.can_edit, can_cancel = EXCLUDED.can_cancel, can_delete = EXCLUDED.can_delete, updated_by = EXCLUDED.updated_by, updated_at = now()
      WHERE (e.can_edit, e.can_cancel, e.can_delete) IS DISTINCT FROM (EXCLUDED.can_edit, EXCLUDED.can_cancel, EXCLUDED.can_delete);
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;

-- ─── 3. The same rights for direct changes of drafts (the functions below run as the owner and check for themselves) ──
CREATE OR REPLACE FUNCTION public.trg_entry_rights() RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE cfg jsonb; o jsonb; n jsonb; v_lines int := 1;
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END; END IF;
  IF TG_OP = 'DELETE' THEN PERFORM require_entry_right(TG_TABLE_NAME, 'delete'); RETURN OLD; END IF;
  cfg := _entry_cfg(TG_TABLE_NAME); o := to_jsonb(OLD); n := to_jsonb(NEW);
  IF n->>'status' = 'CANCELLED' AND o->>'status' <> 'CANCELLED' THEN
    -- a form that failed half-way withdraws its own empty document
    EXECUTE format('SELECT count(*) FROM %I WHERE %I = $1', COALESCE(cfg->>'lines', 'receipt_allocations'), COALESCE(cfg->>'fk', 'receipt_id')) INTO v_lines USING OLD.id;
    IF cfg->>'lines' IS NULL OR v_lines > 0 OR o->>'created_by' IS DISTINCT FROM auth.uid()::text THEN PERFORM require_entry_right(TG_TABLE_NAME, 'cancel'); END IF;
  ELSIF EXISTS (SELECT 1 FROM jsonb_array_elements_text(cfg->'h') k WHERE o->k IS DISTINCT FROM n->k) THEN
    PERFORM require_entry_right(TG_TABLE_NAME, CASE WHEN (cfg->>'edit')::boolean THEN 'edit' ELSE 'cancel' END);
  END IF;
  RETURN NEW;
END $$;
/** Items: a new document gets its items right after it is made, by the same person; anything later is an edit. */
CREATE OR REPLACE FUNCTION public.trg_entry_line_rights() RETURNS trigger LANGUAGE plpgsql SET search_path = public AS $$
DECLARE j jsonb := to_jsonb(CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END); v_ok boolean := false;
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END; END IF;
  IF TG_OP = 'INSERT' THEN
    EXECUTE format('SELECT (created_by IS NULL OR created_by = auth.uid()) AND created_at > now() - interval ''10 minutes'' FROM %I WHERE id = $1', TG_ARGV[0])
      INTO v_ok USING (j->>TG_ARGV[1])::uuid;
  END IF;
  IF NOT COALESCE(v_ok, false) THEN PERFORM require_entry_right(TG_ARGV[0], CASE WHEN (_entry_cfg(TG_ARGV[0])->>'edit')::boolean THEN 'edit' ELSE 'cancel' END); END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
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

-- ─── 4. Numbers: highest + 1 (a count would hand out a number twice once a draft is deleted) ──
CREATE OR REPLACE FUNCTION public._next_year_number(p_table text, p_col text, p_prefix text, p_tenant uuid, p_org uuid) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_pre text := p_prefix || '-' || to_char(CURRENT_DATE, 'YYYY') || '-'; n bigint;
BEGIN
  IF auth.uid() IS NOT NULL AND p_tenant IS DISTINCT FROM get_tenant_id() THEN RAISE EXCEPTION 'Document number: not your company'; END IF;
  EXECUTE format('SELECT GREATEST(COUNT(*), COALESCE(MAX(CASE WHEN substr(%1$I, length($3) + 1) ~ ''^\d{1,9}$'' THEN substr(%1$I, length($3) + 1)::bigint END), 0)) + 1
                    FROM public.%2$I WHERE tenant_id = $1 AND organisation_id = $2 AND %1$I LIKE $3 || ''%%''', p_col, p_table) INTO n USING p_tenant, p_org, v_pre;
  RETURN v_pre || lpad(n::text, 5, '0');
END $$;
REVOKE ALL ON FUNCTION public._next_year_number(text, text, text, uuid, uuid) FROM PUBLIC, anon, authenticated;
CREATE OR REPLACE FUNCTION public.generate_pi_number(p_tenant_id uuid, p_organisation_id uuid) RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT _next_year_number('purchase_invoices', 'invoice_number', 'PI', p_tenant_id, p_organisation_id) $$;
CREATE OR REPLACE FUNCTION public.generate_po_number(p_tenant_id uuid, p_organisation_id uuid) RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT _next_year_number('purchase_orders', 'po_number', 'PO', p_tenant_id, p_organisation_id) $$;
CREATE OR REPLACE FUNCTION public.generate_so_number(p_tenant_id uuid, p_org_id uuid) RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT _next_year_number('sales_orders', 'order_number', 'SO', p_tenant_id, p_org_id) $$;
CREATE OR REPLACE FUNCTION public.generate_sq_number(p_tenant_id uuid, p_org_id uuid) RETURNS text LANGUAGE sql SECURITY DEFINER SET search_path = public AS $$
  SELECT _next_year_number('sales_quotations', 'quotation_number', 'SQ', p_tenant_id, p_org_id) $$;

-- ─── 5. What stands in the way ───────────────────────────────
/** The first later entry that depends on this one, in plain words; null = nothing. */
CREATE OR REPLACE FUNCTION public._entry_blocker(p_type text, p_id uuid) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE j jsonb := _audit_row(p_type, p_id); cfg jsonb := _entry_cfg(p_type); v text; v_date date; v_ret text;
BEGIN
  v_date := (j->>(cfg->>'date'))::date;

  -- a filed GST return
  IF p_type IN ('sales_invoices', 'credit_notes', 'purchase_invoices', 'purchase_returns') THEN
    SELECT g.return_type INTO v_ret FROM gst_return_periods g
     WHERE g.organisation_id = (j->>'organisation_id')::uuid AND g.return_period = to_char(v_date, 'MMYYYY') AND g.status IN ('SUBMITTED', 'FILED')
       AND g.return_type = ANY (CASE WHEN p_type IN ('sales_invoices', 'credit_notes') THEN ARRAY['GSTR1', 'GSTR3B'] ELSE ARRAY['GSTR3B'] END) LIMIT 1;
    IF FOUND THEN RETURN format('%s of %s is already filed: correct it with a credit or debit note', v_ret, to_char(v_date, 'MM-YYYY')); END IF;
  END IF;

  -- its voucher is matched with the bank statement
  IF EXISTS (SELECT 1 FROM bank_statement_lines b WHERE b.matched_receipt_id = p_id
                OR b.matched_jv_id IN (p_id, _audit_uuid(j->>'journal_voucher_id'))) THEN
    RETURN 'it is matched with a line of the bank statement: undo the match first';
  END IF;

  -- goods movements on paper
  SELECT gate_pass_no INTO v FROM gate_passes WHERE reference_doc_id = p_id AND voided_at IS NULL LIMIT 1;
  IF FOUND THEN RETURN format('gate pass %s is issued on it: void the gate pass first', v); END IF;

  IF p_type = 'sales_invoices' THEN
    SELECT credit_note_number INTO v FROM credit_notes WHERE original_invoice_id = p_id AND status <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('credit note %s is made on it: cancel or delete that first', v); END IF;
    SELECT request_no INTO v FROM sales_return_requests WHERE original_invoice_id = p_id AND status <> 'REJECTED' LIMIT 1;
    IF FOUND THEN RETURN format('return request %s is made on it: reject that first', v); END IF;
    IF EXISTS (SELECT 1 FROM sales_deliveries WHERE invoice_id = p_id) THEN RETURN 'its delivery is already confirmed: use a sales return or credit note'; END IF;
    IF j->>'mfms_receipt_ref' IS NOT NULL THEN RETURN 'the dealer has acknowledged it on MFMS: use a sales return or credit note'; END IF;
    SELECT challan_number INTO v FROM delivery_challans WHERE invoice_id = p_id AND status::text <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('delivery challan %s is made on it: cancel that first', v); END IF;
    SELECT sale_number INTO v FROM farmer_sales WHERE invoice_id = p_id AND status::text <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('farmer sale %s belongs to it', v); END IF;
  ELSIF p_type = 'purchase_invoices' THEN
    SELECT return_number INTO v FROM purchase_returns WHERE original_invoice_id = p_id AND status <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('debit note %s is made on it: cancel or delete that first', v); END IF;
    IF EXISTS (SELECT 1 FROM memo_settlements WHERE purchase_invoice_id = p_id) THEN RETURN 'it is matched with a memo purchase'; END IF;
    SELECT journal_no INTO v FROM stock_journals WHERE purchase_invoice_id = p_id LIMIT 1;
    IF FOUND THEN RETURN format('stock journal %s is made on it', v); END IF;
    IF EXISTS (SELECT 1 FROM cf_receipt_acks WHERE source_document_id = p_id) THEN RETURN 'the C&F agent has acknowledged the goods'; END IF;
  ELSIF p_type = 'payment_receipts' THEN
    IF j->>'identified_at' IS NOT NULL THEN RETURN 'the payer was found later and the money is on the party''s account: book a journal voucher instead'; END IF;
    IF EXISTS (SELECT 1 FROM cheque_diary WHERE receipt_id = p_id AND (status <> 'RECEIVED' OR times_returned > 0)) THEN
      RETURN 'its cheque was already deposited or returned: use the Cheque Diary';
    END IF;
  ELSIF p_type = 'journal_vouchers' THEN
    IF j->>'reference_type' IS NOT NULL THEN RETURN 'the system made this voucher for another entry: change that entry instead'; END IF;
  ELSIF p_type = 'credit_notes' THEN
    SELECT invoice_number INTO v FROM sales_invoices WHERE reinvoice_of_request_id = _audit_uuid(j->>'return_request_id') AND status::text <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('the returned goods are invoiced again on %s: cancel or delete that first', v); END IF;
  ELSIF p_type = 'sales_orders' THEN
    SELECT i.invoice_number INTO v FROM sales_invoices i WHERE i.so_id = p_id AND i.status::text <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('invoice %s is made on it: cancel or delete that first, or close the order', v); END IF;
    IF EXISTS (SELECT 1 FROM sales_order_lines WHERE so_id = p_id AND (invoiced_qty > 0 OR delivered_qty > 0)) THEN RETURN 'a part of it is already invoiced: close the order instead'; END IF;
  ELSIF p_type = 'purchase_orders' THEN
    SELECT i.invoice_number INTO v FROM purchase_invoices i WHERE i.po_id = p_id AND i.status::text <> 'CANCELLED' LIMIT 1;
    IF FOUND THEN RETURN format('purchase invoice %s is made on it', v); END IF;
    IF EXISTS (SELECT 1 FROM purchase_order_lines WHERE po_id = p_id AND received_qty > 0) THEN RETURN 'goods were already received on it'; END IF;
  END IF;
  RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION public.entry_blocker(p_type text, p_id uuid) RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NOT (p_type = ANY (_entry_types())) OR (_audit_row(p_type, p_id)->>'tenant_id')::uuid IS DISTINCT FROM get_tenant_id() THEN RETURN NULL; END IF;
  RETURN _entry_blocker(p_type, p_id);
END $$;

-- ─── 6. Reversing ────────────────────────────────────────────
/** Batch quantities from the ledger (after ledger rows of a document were taken out). */
CREATE OR REPLACE FUNCTION public._recount_batches(p_batches uuid[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r record;
BEGIN
  FOR r IN SELECT b.id, b.batch_number, p.name, b.current_qty, b.status::text AS st,
                  COALESCE((SELECT SUM(stock_batch_delta(s.movement_type, s.qty)) FROM stock_ledger s WHERE s.batch_id = b.id AND NOT s.is_reversal), 0) AS q
             FROM batch_register b JOIN products p ON p.id = b.product_id WHERE b.id = ANY (p_batches) LOOP
    IF r.q < 0 THEN RAISE EXCEPTION 'Batch % of "%": these goods are already sold or moved on, so this is not possible any more', r.batch_number, r.name; END IF;
    UPDATE batch_register SET opening_qty = GREATEST(opening_qty, r.q), current_qty = r.q,
           status = CASE WHEN r.st = 'CLOSED' AND r.q > 0 THEN 'OPEN'::batch_status_enum ELSE status END
     WHERE id = r.id AND (current_qty <> r.q OR (r.st = 'CLOSED' AND r.q > 0));
  END LOOP;
  SELECT b.batch_number, p.name, l.name AS loc INTO r FROM stock_balance s JOIN batch_register b ON b.id = s.batch_id JOIN products p ON p.id = b.product_id
    LEFT JOIN locations l ON l.id = s.location_id WHERE s.batch_id = ANY (p_batches) AND s.balance_qty < 0 LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'Batch % of "%": the goods are no longer at % (sold or moved on), so this is not possible any more', r.batch_number, r.name, COALESCE(r.loc, 'that location'); END IF;
END $$;

/** Takes the stock movements of a document out of the ledger. Returns the batches touched. */
CREATE OR REPLACE FUNCTION public._drop_movements(p_id uuid, p_doc_type text) RETURNS uuid[]
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v uuid[]; r record;
BEGIN
  FOR r IN SELECT DISTINCT tenant_id, product_id FROM stock_ledger WHERE source_document_id = p_id AND source_document_type = p_doc_type ORDER BY product_id LOOP
    PERFORM pg_advisory_xact_lock(hashtextextended('stock:' || r.tenant_id::text || ':' || r.product_id::text, 0));
  END LOOP;
  WITH d AS (DELETE FROM stock_ledger WHERE source_document_id = p_id AND source_document_type = p_doc_type RETURNING batch_id)
  SELECT array_agg(DISTINCT batch_id) FILTER (WHERE batch_id IS NOT NULL) INTO v FROM d;
  RETURN COALESCE(v, '{}');
END $$;

/** Products without batches: nothing may go below zero either. */
CREATE OR REPLACE FUNCTION public._check_loose_stock(p_products uuid[]) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE r record;
BEGIN
  SELECT p.name, l.name AS loc INTO r FROM stock_balance s JOIN products p ON p.id = s.product_id LEFT JOIN locations l ON l.id = s.location_id
   WHERE s.product_id = ANY (p_products) AND s.batch_id IS NULL AND s.balance_qty < 0 LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION '"%": the goods are no longer at % (sold or moved on), so this is not possible any more', r.name, COALESCE(r.loc, 'that location'); END IF;
END $$;

CREATE OR REPLACE FUNCTION public._cancel_voucher(p_jv uuid, p_why text) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  UPDATE journal_vouchers SET status = 'CANCELLED', cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = p_why, updated_by = auth.uid()
   WHERE id = p_jv AND status = 'POSTED';
END $$;

/** What an invoice has settled: its receipts / payments and the credit / debit notes on it. */
CREATE OR REPLACE FUNCTION public._settled_amount(p_type text, p_id uuid) RETURNS numeric LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT CASE WHEN p_type = 'sales_invoices' THEN
    (SELECT LEAST(i.net_receivable, CASE WHEN i.sale_type::text = 'CASH' THEN i.net_receivable ELSE
        COALESCE((SELECT SUM(a.allocated_amount) FROM receipt_allocations a JOIN payment_receipts r ON r.id = a.receipt_id AND r.status::text = 'POSTED'
                   WHERE a.invoice_id = i.id AND a.invoice_type = 'SALES_INVOICE'), 0) END
        + COALESCE((SELECT SUM(c.total_amount) FROM credit_notes c WHERE c.original_invoice_id = i.id AND c.status = 'POSTED'), 0))
       FROM sales_invoices i WHERE i.id = p_id)
  ELSE
    (SELECT LEAST(i.net_payable, COALESCE((SELECT SUM(a.allocated_amount) FROM receipt_allocations a JOIN payment_receipts r ON r.id = a.receipt_id AND r.status::text = 'POSTED'
                   WHERE a.invoice_id = i.id AND a.invoice_type = 'PURCHASE_INVOICE'), 0)
        + COALESCE((SELECT SUM(CASE WHEN i.is_reverse_charge THEN d.taxable_amount ELSE d.total_amount END) FROM purchase_returns d WHERE d.original_invoice_id = i.id AND d.status = 'POSTED'), 0))
       FROM purchase_invoices i WHERE i.id = p_id) END $$;

/** Receipts set against an invoice are cut back to p_keep, the newest first. Returns the money set free (it stays on the party's account). */
CREATE OR REPLACE FUNCTION public._free_allocations(p_invoice_type text, p_invoice uuid, p_keep numeric) RETURNS numeric
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a record; v_over numeric; v_free numeric := 0; x numeric;
BEGIN
  SELECT COALESCE(SUM(allocated_amount), 0) - GREATEST(p_keep, 0) INTO v_over FROM receipt_allocations WHERE invoice_id = p_invoice AND invoice_type = p_invoice_type;
  FOR a IN SELECT * FROM receipt_allocations WHERE invoice_id = p_invoice AND invoice_type = p_invoice_type ORDER BY created_at DESC, id LOOP
    EXIT WHEN v_over <= 0;
    x := LEAST(v_over, a.allocated_amount);
    IF x = a.allocated_amount THEN DELETE FROM receipt_allocations WHERE id = a.id;
    ELSE UPDATE receipt_allocations SET allocated_amount = allocated_amount - x WHERE id = a.id; END IF;
    v_over := v_over - x; v_free := v_free + x;
  END LOOP;
  RETURN v_free;
END $$;

/**
 * Undoes the postings of a posted entry. p_cancel: the entry ends CANCELLED; otherwise it is DRAFT for a moment, to be corrected and posted again.
 * Returns what the correction needs to know afterwards.
 */
CREATE OR REPLACE FUNCTION public._entry_reverse(p_type text, p_id uuid, p_cancel boolean, p_why text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  j jsonb := _audit_row(p_type, p_id); v_batches uuid[]; v_products uuid[]; v_free numeric := 0; keep jsonb := '{}'::jsonb; r record; b record;
  v_to text := CASE WHEN p_cancel THEN 'CANCELLED' ELSE 'DRAFT' END;
BEGIN
  IF j->>'journal_voucher_id' IS NOT NULL THEN PERFORM _cancel_voucher((j->>'journal_voucher_id')::uuid, p_why); END IF;

  IF p_type = 'sales_invoices' THEN
    v_batches := _drop_movements(p_id, 'SALES_INVOICE');
    PERFORM _recount_batches(v_batches);
    IF j->>'so_id' IS NOT NULL THEN
      SELECT status::text AS st INTO r FROM sales_orders WHERE id = (j->>'so_id')::uuid FOR UPDATE;
      keep := jsonb_build_object('so', j->>'so_id', 'so_status', r.st);
      PERFORM set_config('fl.so_internal', 'on', true);
      UPDATE sales_order_lines l SET invoiced_qty = GREATEST(0, l.invoiced_qty - x.q)
        FROM (SELECT so_line_id, SUM(qty) AS q FROM sales_invoice_lines WHERE invoice_id = p_id AND so_line_id IS NOT NULL GROUP BY 1) x WHERE l.id = x.so_line_id;
      IF r.st NOT IN ('CANCELLED') AND (r.st <> 'CLOSED' OR NOT p_cancel) THEN     -- an order closed by hand stays closed
        UPDATE sales_orders SET status = CASE WHEN EXISTS (SELECT 1 FROM sales_order_lines WHERE so_id = sales_orders.id AND invoiced_qty > 0)
                                              THEN 'PARTIALLY_INVOICED' ELSE 'CONFIRMED' END::sales_order_status WHERE id = (j->>'so_id')::uuid;
      END IF;
      PERFORM set_config('fl.so_internal', 'off', true);
    END IF;
    IF p_cancel THEN v_free := _free_allocations('SALES_INVOICE', p_id, 0); END IF;
    UPDATE sales_invoices SET status = v_to::invoice_status_enum, amount_received = 0 WHERE id = p_id;

  ELSIF p_type = 'purchase_invoices' THEN
    -- the batches it brought in, and whether anything else has moved in them
    SELECT jsonb_object_agg(x.id, x.v) INTO keep FROM (
      SELECT l.id, jsonb_build_object('batch', l.batch_id, 'batch_no', b0.batch_number, 'own', b0.purchase_invoice_id = p_id, 'line_no', l.line_no,
               'first', l.line_no = (SELECT min(f.line_no) FROM purchase_invoice_lines f WHERE f.invoice_id = p_id AND f.batch_id = l.batch_id),   -- it set the batch's cost
               'typed', NULLIF(btrim(l.batch_number), '') IS NOT NULL, 'product', l.product_id, 'cost', b0.landing_cost_per_unit, 'mfg', l.manufacture_date, 'exp', l.expiry_date, 'opening', b0.opening_qty,
               'moved', (SELECT min(s.movement_date) FROM stock_ledger s WHERE s.batch_id = l.batch_id AND s.source_document_id IS DISTINCT FROM p_id)) AS v
        FROM purchase_invoice_lines l JOIN batch_register b0 ON b0.id = l.batch_id WHERE l.invoice_id = p_id) x;
    keep := COALESCE(keep, '{}'::jsonb);
    SELECT array_agg(product_id) INTO v_products FROM purchase_invoice_lines WHERE invoice_id = p_id;
    v_batches := _drop_movements(p_id, 'PURCHASE_INVOICE');
    IF p_cancel THEN
      SELECT value->>'batch_no' AS no INTO r FROM jsonb_each(keep) WHERE (value->>'own')::boolean AND value->>'moved' IS NOT NULL LIMIT 1;
      IF FOUND THEN RAISE EXCEPTION 'Batch %: goods of this purchase are already sold or moved on, so it cannot be cancelled. Use a debit note for what goes back.', r.no; END IF;
      PERFORM _recount_batches(v_batches);
      PERFORM _check_loose_stock(v_products);
      UPDATE purchase_invoice_lines SET batch_id = NULL WHERE invoice_id = p_id;
      FOR b IN SELECT id FROM batch_register WHERE id = ANY (v_batches) AND purchase_invoice_id = p_id LOOP
        BEGIN DELETE FROM batch_register WHERE id = b.id;
        EXCEPTION WHEN foreign_key_violation THEN      -- counted or listed somewhere: kept empty, but out of the way of the same batch number
          UPDATE batch_register SET batch_number = batch_number || ' (cancelled ' || (j->>'invoice_number') || ')' WHERE id = b.id;
        END;
      END LOOP;
      v_free := _free_allocations('PURCHASE_INVOICE', p_id, 0);
    END IF;
    keep := jsonb_build_object('lines', keep, 'batches', to_jsonb(v_batches), 'products', to_jsonb(v_products));
    UPDATE purchase_invoices SET status = v_to::purchase_invoice_status, amount_paid = 0 WHERE id = p_id;

  ELSIF p_type = 'payment_receipts' THEN
    FOR r IN SELECT * FROM receipt_allocations WHERE receipt_id = p_id LOOP
      IF r.invoice_type = 'SALES_INVOICE' THEN UPDATE sales_invoices SET amount_received = GREATEST(0, amount_received - r.allocated_amount) WHERE id = r.invoice_id;
      ELSE UPDATE purchase_invoices SET amount_paid = GREATEST(0, amount_paid - r.allocated_amount) WHERE id = r.invoice_id; END IF;
      v_free := v_free + r.allocated_amount;
    END LOOP;
    DELETE FROM cheque_diary WHERE receipt_id = p_id;
    IF p_cancel THEN DELETE FROM receipt_allocations WHERE receipt_id = p_id; END IF;
    UPDATE payment_receipts SET status = v_to::receipt_status_enum WHERE id = p_id;

  ELSIF p_type = 'journal_vouchers' THEN
    UPDATE journal_vouchers SET status = v_to::voucher_status_enum WHERE id = p_id;

  ELSIF p_type = 'credit_notes' THEN
    v_batches := _drop_movements(p_id, 'CREDIT_NOTE');
    PERFORM _recount_batches(v_batches);
    PERFORM _check_loose_stock(ARRAY(SELECT product_id FROM credit_note_lines WHERE credit_note_id = p_id));
    UPDATE credit_notes SET status = v_to WHERE id = p_id;
    UPDATE sales_invoices i SET amount_received = LEAST(i.amount_received, _settled_amount('sales_invoices', i.id)) WHERE i.id = (j->>'original_invoice_id')::uuid;
    -- the return is approved again and can be credited afresh
    UPDATE sales_return_requests q SET status = 'APPROVED', credited_at = NULL WHERE q.id = _audit_uuid(j->>'return_request_id') AND q.status = 'CREDITED'
       AND NOT EXISTS (SELECT 1 FROM credit_notes c WHERE c.return_request_id = q.id AND c.status = 'POSTED');

  ELSIF p_type = 'purchase_returns' THEN
    v_batches := _drop_movements(p_id, 'PURCHASE_RETURN');
    PERFORM _recount_batches(v_batches);
    UPDATE purchase_returns SET status = v_to WHERE id = p_id;
    UPDATE purchase_invoices i SET amount_paid = LEAST(i.amount_paid, _settled_amount('purchase_invoices', i.id)) WHERE i.id = (j->>'original_invoice_id')::uuid;
  END IF;
  RETURN keep || jsonb_build_object('freed', v_free);
END $$;

-- ─── 7. Audit: a correction is one "Edited" entry with only what differs ──
CREATE OR REPLACE FUNCTION public._audit_derived(p_key text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
  SELECT p_key IN ('id', 'tenant_id', 'organisation_id', 'created_at', 'created_by', 'updated_at', 'updated_by', 'current_qty', 'reserved_qty',
                   'reserved_at', 'invoiced_qty', 'pending_qty', 'delivered_qty', 'lifted_qty', 'outstanding_amount', 'paid_amount', 'amount_paid', 'version',
                   'journal_voucher_id', 'posted_at', 'posted_by', 'mfms_dd_history', 'mfms_receipt_history', 'mfms_history', 'history',
                   'acr_snapshot', 'released_allocations', 'display_name', 'gst_name', 'corrected_at', 'cancelled_at', 'cancelled_by', 'cancelled_by_name') $$;

CREATE OR REPLACE FUNCTION public._audit_corrected(p_type text, p_id uuid, p_reason text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE a audit_logs%ROWTYPE; o jsonb; n jsonb;
BEGIN
  -- the cheque follows the receipt, which is the entry
  DELETE FROM audit_logs WHERE txid = txid_current() AND source = 'db' AND table_name = 'cheque_diary';
  FOR a IN SELECT * FROM audit_logs WHERE txid = txid_current() AND source = 'db' AND kind NOT IN ('CREATED', 'DELETED') AND new_values IS NOT NULL LOOP
    SELECT COALESCE(jsonb_object_agg(e.key, a.old_values->e.key), '{}'), COALESCE(jsonb_object_agg(e.key, e.value), '{}') INTO o, n
      FROM jsonb_each(a.new_values) e WHERE e.value IS DISTINCT FROM a.old_values->e.key;
    IF a.record_id = p_id AND a.table_name = p_type THEN
      UPDATE audit_logs SET old_values = o, new_values = n, kind = 'EDITED', reason = COALESCE(p_reason, reason), changed_fields = ARRAY(SELECT jsonb_object_keys(n)) WHERE id = a.id;
    ELSIF n = '{}'::jsonb THEN DELETE FROM audit_logs WHERE id = a.id;
    ELSE UPDATE audit_logs SET old_values = o, new_values = n, kind = CASE WHEN n ? 'status' THEN kind ELSE 'EDITED' END, changed_fields = ARRAY(SELECT jsonb_object_keys(n)) WHERE id = a.id;
    END IF;
  END LOOP;
  -- only items changed: the entry of the document has no values of its own
  UPDATE audit_logs SET reason = COALESCE(p_reason, reason) WHERE txid = txid_current() AND source = 'db' AND record_id = p_id AND table_name = p_type;
END $$;

-- ─── 8. Correct an entry ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.amend_entry(p_type text, p_id uuid, p_header jsonb, p_lines jsonb, p_reason text DEFAULT NULL,
                                              p_seen timestamptz DEFAULT NULL, p_credit_reason text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  cfg jsonb := _entry_cfg(p_type); v_tab text := p_type; v_lt text; v_fk text; v_num text; v_old jsonb; v_new jsonb; v_st text; v_why text := NULLIF(btrim(p_reason), '');
  v_hcols text[]; v_lcols text[]; v_set text; v_src text; v_items jsonb; v_heavy boolean; v_lines_same boolean := true; v_block text; keep jsonb := '{}'::jsonb;
  l record; b record; k jsonb; v_cost numeric; v_bno text; v_inv purchase_invoices%ROWTYPE; rc payment_receipts%ROWTYPE; v_free numeric := 0; v_mark timestamptz;
  v_adv jsonb; a record; v_left numeric; v_cut numeric; v_acc uuid; v_pacc uuid; v_res jsonb; v_admin boolean := has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']); v_big boolean;
BEGIN
  IF cfg IS NULL OR NOT (cfg->>'edit')::boolean THEN RAISE EXCEPTION 'This kind of entry cannot be edited: cancel it and make a new one'; END IF;
  PERFORM require_entry_right(p_type, 'edit');
  v_lt := cfg->>'lines'; v_fk := cfg->>'fk';
  EXECUTE format('SELECT to_jsonb(t) FROM %I t WHERE id = $1 AND tenant_id = $2 FOR UPDATE', v_tab) INTO v_old USING p_id, get_tenant_id();
  IF v_old IS NULL THEN RAISE EXCEPTION 'Entry not found'; END IF;
  v_num := v_old->>(cfg->>'num'); v_st := v_old->>'status';
  IF v_st = 'CANCELLED' THEN RAISE EXCEPTION '% is cancelled and cannot be changed', v_num; END IF;
  IF p_type = 'sales_quotations' AND v_st = 'CONVERTED' THEN RAISE EXCEPTION '% is already converted into an order', v_num; END IF;
  IF p_seen IS NOT NULL AND (v_old->>'updated_at')::timestamptz <> p_seen THEN
    RAISE EXCEPTION '% was changed by somebody else in the meantime. Open it again to see the latest figures.', v_num;
  END IF;
  IF p_type = 'journal_vouchers' AND v_old->>'reference_type' IS NOT NULL THEN RAISE EXCEPTION '% cannot be changed: %', v_num, _entry_blocker(p_type, p_id); END IF;

  -- what is asked for, field by field
  SELECT array_agg(c) INTO v_hcols FROM jsonb_array_elements_text(cfg->'h') c WHERE p_header ? c;
  EXECUTE format('SELECT to_jsonb(jsonb_populate_record(t, $1)) FROM %I t WHERE id = $2', v_tab)
    INTO v_new USING (SELECT COALESCE(jsonb_object_agg(c, p_header->c), '{}') FROM unnest(v_hcols) c), p_id;
  v_heavy := EXISTS (SELECT 1 FROM unnest(v_hcols) c WHERE v_old->c IS DISTINCT FROM v_new->c AND NOT cfg->'light' ? c);
  IF v_lt IS NOT NULL THEN
    IF jsonb_typeof(p_lines) IS DISTINCT FROM 'array' OR jsonb_array_length(p_lines) = 0 THEN RAISE EXCEPTION '% needs at least one item', v_num; END IF;
    SELECT array_agg(c) INTO v_lcols FROM jsonb_array_elements_text(cfg->'l') c;
    -- items in their new order, with the row they belong to (null = new) and the values they get
    EXECUTE format($q$SELECT jsonb_agg(jsonb_build_object('pos', n.pos, 'id', t.id, 'old_no', t.line_no, 'old', to_jsonb(t),
                        'new', to_jsonb(jsonb_populate_record(t, (SELECT COALESCE(jsonb_object_agg(e.key, e.value), '{}') FROM jsonb_each(n.v) e WHERE e.key = ANY ($3))))) ORDER BY n.pos)
                        FROM jsonb_array_elements($1) WITH ORDINALITY n(v, pos) LEFT JOIN public.%1$I t ON t.id = _audit_uuid(n.v->>'id') AND t.%2$I = $2$q$, v_lt, v_fk)
      INTO v_items USING p_lines, p_id, v_lcols;
    IF (SELECT count(*) - count(DISTINCT e->>'id') FROM jsonb_array_elements(v_items) e WHERE e->>'id' IS NOT NULL) > 0 THEN RAISE EXCEPTION 'An item is listed twice'; END IF;
    EXECUTE format('SELECT count(*) = jsonb_array_length($1) FROM %I WHERE %I = $2', v_lt, v_fk) INTO v_lines_same USING v_items, p_id;
    v_lines_same := v_lines_same AND NOT EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) e WHERE e->>'id' IS NULL OR (e->>'old_no')::int <> (e->>'pos')::int
                      OR EXISTS (SELECT 1 FROM unnest(v_lcols) c WHERE e->'old'->c IS DISTINCT FROM e->'new'->c));
  END IF;
  IF v_lines_same AND NOT EXISTS (SELECT 1 FROM unnest(v_hcols) c WHERE v_old->c IS DISTINCT FROM v_new->c) THEN RAISE EXCEPTION 'Nothing was changed on %', v_num; END IF;
  v_heavy := v_heavy OR NOT v_lines_same;

  IF p_type = 'sales_invoices' AND fy_label((v_old->>'invoice_date')::date) <> fy_label((v_new->>'invoice_date')::date) THEN
    RAISE EXCEPTION '% belongs to financial year %: its date must stay in that year. Cancel it and make a new one.', v_num, fy_label((v_old->>'invoice_date')::date);
  END IF;
  IF v_st <> 'DRAFT' THEN
    IF length(COALESCE(v_why, '')) < 5 THEN RAISE EXCEPTION 'Write the reason for the correction (at least 5 letters)'; END IF;
    IF p_type NOT IN ('sales_orders', 'purchase_orders', 'sales_quotations') THEN
      PERFORM assert_period_not_locked((v_old->>'tenant_id')::uuid, (v_old->>'organisation_id')::uuid, (v_old->>(cfg->>'date'))::date);
    END IF;
  END IF;
  IF v_st <> 'DRAFT' AND v_heavy AND p_type <> 'sales_quotations' THEN
    v_block := _entry_blocker(p_type, p_id);
    IF v_block IS NOT NULL THEN RAISE EXCEPTION '% cannot be changed: %', v_num, v_block; END IF;
  END IF;

  IF p_type = 'sales_invoices' AND v_heavy THEN
    -- an approval was given for that buyer and those goods, not for others
    v_big := v_old->'customer_id' IS DISTINCT FROM v_new->'customer_id' OR v_old->'ship_to_customer_id' IS DISTINCT FROM v_new->'ship_to_customer_id'
             OR (v_new->>'net_receivable')::numeric > (v_old->>'net_receivable')::numeric
             OR EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) e WHERE e->>'id' IS NULL OR e->'old'->'product_id' IS DISTINCT FROM e->'new'->'product_id'
                          OR (e->'new'->>'qty')::numeric > (e->'old'->>'qty')::numeric);
    IF v_big AND (EXISTS (SELECT 1 FROM sales_eligibility_overrides WHERE invoice_id = p_id) OR EXISTS (SELECT 1 FROM reinvoice_overrides WHERE invoice_id = p_id)) THEN
      IF v_st = 'DRAFT' THEN
        DELETE FROM sales_eligibility_overrides WHERE invoice_id = p_id; DELETE FROM reinvoice_overrides WHERE invoice_id = p_id;
      ELSIF NOT v_admin THEN
        RAISE EXCEPTION '% was posted on an admin''s approval: only an admin can change its buyer or goods', v_num;
      END IF;
    END IF;
  END IF;

  -- take the old postings back
  IF v_st <> 'DRAFT' AND v_heavy THEN
    IF p_type IN ('sales_invoices', 'purchase_invoices', 'payment_receipts', 'journal_vouchers') THEN
      keep := _entry_reverse(p_type, p_id, false, 'Replaced by a correction: ' || v_why);
    ELSIF p_type = 'sales_orders' THEN
      IF v_st <> 'CONFIRMED' THEN RAISE EXCEPTION 'Order % is % and cannot be changed', v_num, lower(replace(v_st, '_', ' ')); END IF;
      IF EXISTS (SELECT 1 FROM company_allocation_orders o JOIN sales_order_lines s ON s.id = o.so_line_id WHERE s.so_id = p_id) THEN
        RAISE EXCEPTION 'Order % cannot be changed: goods of a company allocation are set aside for it. Take them off first (Purchases, Company Allocations).', v_num;
      END IF;
      PERFORM set_config('fl.so_internal', 'on', true);
      UPDATE sales_order_lines SET reserved_qty = 0, reserved_at = NULL WHERE so_id = p_id AND reserved_qty <> 0;
      UPDATE sales_orders SET status = 'DRAFT' WHERE id = p_id;
      PERFORM set_config('fl.so_internal', 'off', true);
    ELSIF p_type = 'purchase_orders' THEN
      IF v_st NOT IN ('SENT', 'ACKNOWLEDGED') THEN RAISE EXCEPTION 'Order % is % and cannot be changed', v_num, lower(replace(v_st, '_', ' ')); END IF;
      UPDATE purchase_orders SET status = 'DRAFT', request_waived_by = CASE WHEN v_admin THEN request_waived_by END,
             request_waived_at = CASE WHEN v_admin THEN request_waived_at END, request_waived_reason = CASE WHEN v_admin THEN request_waived_reason END WHERE id = p_id;
    END IF;
  END IF;

  -- the new values
  SELECT COALESCE(string_agg(format('%I, ', c), ''), ''), COALESCE(string_agg(format('r.%I, ', c), ''), '') INTO v_set, v_src FROM unnest(v_hcols) c;
  EXECUTE format('UPDATE public.%1$I t SET (%2$s corrected_at) = (SELECT %3$s $3 FROM jsonb_populate_record(NULL::public.%1$I, $1) r) WHERE t.id = $2', v_tab, v_set, v_src)
    USING v_new, p_id, CASE WHEN v_st = 'DRAFT' THEN NULL ELSE now() END;
  IF v_new ? 'updated_by' THEN EXECUTE format('UPDATE public.%I SET updated_by = $1 WHERE id = $2', v_tab) USING auth.uid(), p_id; END IF;

  IF v_lt IS NOT NULL AND NOT v_lines_same THEN
    BEGIN
      EXECUTE format('DELETE FROM public.%I WHERE %I = $1 AND NOT (id = ANY ($2))', v_lt, v_fk)
        USING p_id, ARRAY(SELECT (e->>'id')::uuid FROM jsonb_array_elements(v_items) e WHERE e->>'id' IS NOT NULL);
    EXCEPTION WHEN foreign_key_violation THEN RAISE EXCEPTION '%: an item you removed is used by another entry', v_num; END;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_items) e WHERE (e->>'pos')::int > (e->>'old_no')::int OR (e->>'id' IS NULL AND EXISTS
                 (SELECT 1 FROM jsonb_array_elements(v_items) o WHERE (o->>'pos')::int > (e->>'pos')::int AND o->>'id' IS NOT NULL))) THEN
      EXECUTE format('UPDATE public.%I SET line_no = line_no + 10000 WHERE %I = $1', v_lt, v_fk) USING p_id;
    END IF;
    SELECT string_agg(format('%I', c), ', '), string_agg(format('r.%I', c), ', ') INTO v_set, v_src FROM unnest(v_lcols) c;
    FOR l IN SELECT e->>'id' AS id, (e->>'pos')::int AS pos, e->'new' AS n FROM jsonb_array_elements(v_items) e ORDER BY (e->>'pos')::int LOOP
      IF l.id IS NOT NULL THEN
        EXECUTE format('UPDATE public.%1$I t SET (%2$s, line_no) = (SELECT %3$s, $3 FROM jsonb_populate_record(NULL::public.%1$I, $1) r) WHERE t.id = $2', v_lt, v_set, v_src)
          USING l.n, l.id::uuid, l.pos;
      ELSE
        -- fields the form did not send keep the column's default
        SELECT string_agg(format('%I', c), ', '), string_agg(format('r.%I', c), ', ') INTO v_block, v_bno FROM unnest(v_lcols) c WHERE l.n->c <> 'null'::jsonb;
        EXECUTE format('INSERT INTO public.%1$I (tenant_id, %4$I, line_no, %2$s) SELECT $2, $3, $4, %3$s FROM jsonb_populate_record(NULL::public.%1$I, $1) r', v_lt, v_block, v_bno, v_fk)
          USING l.n, (v_old->>'tenant_id')::uuid, p_id, l.pos;
      END IF;
    END LOOP;
  END IF;

  -- post again
  IF v_st <> 'DRAFT' AND v_heavy THEN
    IF p_type = 'sales_invoices' THEN
      IF NULLIF(btrim(p_credit_reason), '') IS NOT NULL THEN PERFORM approve_credit_override(p_id, p_credit_reason); END IF;
      PERFORM post_sales_invoice(p_id);
      IF keep->>'so_status' = 'CLOSED' THEN      -- _entry_reverse opened it for the posting
        PERFORM set_config('fl.so_internal', 'on', true);
        UPDATE sales_orders SET status = 'CLOSED' WHERE id = (keep->>'so')::uuid AND status::text <> 'CLOSED';
        PERFORM set_config('fl.so_internal', 'off', true);
      END IF;
      v_free := _free_allocations('SALES_INVOICE', p_id, CASE WHEN v_new->>'sale_type' = 'CASH' OR v_old->'customer_id' IS DISTINCT FROM v_new->'customer_id' THEN 0 ELSE (v_new->>'net_receivable')::numeric END);
      UPDATE sales_invoices SET amount_received = _settled_amount('sales_invoices', p_id) WHERE id = p_id;

    ELSIF p_type = 'purchase_invoices' THEN
      SELECT * INTO v_inv FROM purchase_invoices WHERE id = p_id;
      FOR b IN SELECT key::uuid AS line_id, value AS v FROM jsonb_each(keep->'lines') ORDER BY (value->>'line_no')::int LOOP
        k := b.v;
        SELECT * INTO l FROM purchase_invoice_lines WHERE id = b.line_id;
        CONTINUE WHEN NOT (k->>'own')::boolean;       -- it only added to a batch that was there before
        v_bno := NULL;
        IF FOUND AND l.product_id = (k->>'product')::uuid THEN
          v_bno := NULLIF(btrim(l.batch_number), '');
          IF v_bno IS NULL AND NOT (k->>'typed')::boolean THEN      -- numbered by the system: it keeps the number it got
            v_bno := k->>'batch_no';
            IF v_bno <> v_inv.invoice_number || '-L' || l.line_no THEN UPDATE purchase_invoice_lines SET batch_number = v_bno WHERE id = l.id; END IF;
          END IF;
          v_bno := COALESCE(v_bno, v_inv.invoice_number || '-L' || l.line_no);
        END IF;
        IF v_bno IS NOT NULL THEN
          v_cost := round((l.taxable_amount + CASE WHEN v_inv.taxable_amount > 0 THEN v_inv.other_charges * l.taxable_amount / v_inv.taxable_amount ELSE 0 END)
                          / (l.received_qty + COALESCE(l.free_qty, 0)), 4);
        END IF;
        IF k->>'moved' IS NOT NULL THEN
          IF v_bno IS NULL THEN RAISE EXCEPTION 'Batch %: goods of this item are already sold or moved on, so the item cannot be removed or changed to another product', k->>'batch_no'; END IF;
          IF v_bno <> k->>'batch_no' THEN RAISE EXCEPTION 'Batch %: goods are already sold or moved on, so its number cannot change any more', k->>'batch_no'; END IF;
          IF (k->>'first')::boolean AND abs(v_cost - (k->>'cost')::numeric) > 0.0001 THEN
            RAISE EXCEPTION 'Batch %: goods are already sold or moved on at a cost of Rs % each, so the rate cannot change any more (it would become Rs %). Use a debit note for a rate difference.', k->>'batch_no', trim_scale((k->>'cost')::numeric), trim_scale(v_cost);
          END IF;
          IF v_inv.invoice_date > (k->>'moved')::date THEN RAISE EXCEPTION 'Batch %: goods moved on already on %, so the invoice cannot be dated later', k->>'batch_no', to_char((k->>'moved')::date, 'DD-MM-YYYY'); END IF;
        END IF;
        IF v_bno IS NULL OR (v_bno <> k->>'batch_no' AND EXISTS (SELECT 1 FROM batch_register WHERE tenant_id = v_inv.tenant_id AND organisation_id = v_inv.organisation_id
                                AND product_id = (k->>'product')::uuid AND batch_number = v_bno)) THEN
          UPDATE purchase_invoice_lines SET batch_id = NULL WHERE batch_id = (k->>'batch')::uuid AND invoice_id = p_id;
          IF NOT EXISTS (SELECT 1 FROM jsonb_each(keep->'lines') o WHERE o.key::uuid <> b.line_id AND o.value->>'batch' = k->>'batch') THEN
            BEGIN DELETE FROM batch_register WHERE id = (k->>'batch')::uuid;
            EXCEPTION WHEN foreign_key_violation THEN RAISE EXCEPTION 'Batch % is already used in a stock count or list, so this item cannot be changed any more', k->>'batch_no'; END;
          END IF;
        ELSIF (k->>'first')::boolean THEN
          UPDATE batch_register SET batch_number = v_bno, supplier_id = v_inv.supplier_id, location_id = v_inv.received_at_location, unit_of_measure = l.unit_of_measure,
                 purchase_rate = l.unit_price, landing_cost_per_unit = v_cost,
                 purchase_rate_with_tax = round((l.taxable_amount + l.cgst_amount + l.sgst_amount + l.igst_amount) / (l.received_qty + COALESCE(l.free_qty, 0)), 4),
                 -- dates corrected on the batch itself stay, unless the invoice's own date is changed now
                 manufacture_date = CASE WHEN l.manufacture_date IS DISTINCT FROM (k->>'mfg')::date THEN l.manufacture_date ELSE manufacture_date END,
                 expiry_date      = CASE WHEN l.expiry_date IS DISTINCT FROM (k->>'exp')::date THEN l.expiry_date ELSE expiry_date END
           WHERE id = (k->>'batch')::uuid;
        END IF;
      END LOOP;
      PERFORM post_purchase_invoice(p_id);
      PERFORM _recount_batches(ARRAY(SELECT x::uuid FROM jsonb_array_elements_text(keep->'batches') x UNION SELECT batch_id FROM purchase_invoice_lines WHERE invoice_id = p_id AND batch_id IS NOT NULL));
      PERFORM _check_loose_stock(ARRAY(SELECT x::uuid FROM jsonb_array_elements_text(keep->'products') x));
      -- the batches it brought in opened with what the invoice now says
      UPDATE batch_register r SET opening_qty = GREATEST(r.current_qty, q.n) FROM (SELECT batch_id, SUM(received_qty + COALESCE(free_qty, 0)) AS n FROM purchase_invoice_lines WHERE invoice_id = p_id GROUP BY 1) q
       WHERE r.id = q.batch_id AND r.purchase_invoice_id = p_id;
      UPDATE batch_register r SET opening_qty = GREATEST(r.current_qty, (o.value->>'opening')::numeric) FROM jsonb_each(keep->'lines') o
       WHERE r.id = (o.value->>'batch')::uuid AND NOT (o.value->>'own')::boolean;
      v_free := _free_allocations('PURCHASE_INVOICE', p_id, CASE WHEN v_old->'supplier_id' IS DISTINCT FROM v_new->'supplier_id' THEN 0 ELSE (v_new->>'net_payable')::numeric END);
      UPDATE purchase_invoices SET amount_paid = _settled_amount('purchase_invoices', p_id) WHERE id = p_id;

    ELSIF p_type = 'journal_vouchers' THEN
      PERFORM rpc_post_journal_voucher(get_tenant_id(), p_id, auth.uid());

    ELSIF p_type = 'payment_receipts' THEN
      SELECT * INTO rc FROM payment_receipts WHERE id = p_id;
      -- what it was set against stays, as far as the party and the amount allow
      IF v_old->'party_id' IS DISTINCT FROM v_new->'party_id' THEN
        SELECT COALESCE(SUM(allocated_amount), 0) INTO v_free FROM receipt_allocations WHERE receipt_id = p_id;
        DELETE FROM receipt_allocations WHERE receipt_id = p_id;
      ELSE
        SELECT COALESCE(SUM(allocated_amount), 0) - rc.amount INTO v_left FROM receipt_allocations WHERE receipt_id = p_id;
        FOR a IN SELECT * FROM receipt_allocations WHERE receipt_id = p_id ORDER BY created_at DESC, id LOOP
          EXIT WHEN v_left <= 0;
          v_cut := LEAST(v_left, a.allocated_amount);
          IF v_cut = a.allocated_amount THEN DELETE FROM receipt_allocations WHERE id = a.id;
          ELSE UPDATE receipt_allocations SET allocated_amount = allocated_amount - v_cut WHERE id = a.id; END IF;
          v_left := v_left - v_cut; v_free := v_free + v_cut;
        END LOOP;
      END IF;
      v_mark := clock_timestamp();
      IF rc.receipt_purpose <> 'INVOICE' THEN      -- an advance is posted first and set against invoices afterwards
        SELECT jsonb_agg(to_jsonb(t)) INTO v_adv FROM receipt_allocations t WHERE receipt_id = p_id;
        DELETE FROM receipt_allocations WHERE receipt_id = p_id;
      END IF;
      SELECT id INTO v_pacc FROM chart_of_accounts WHERE tenant_id = rc.tenant_id AND organisation_id = rc.organisation_id AND account_code = CASE WHEN rc.receipt_type::text = 'RECEIPT' THEN '1010' ELSE '2001' END;
      v_acc := COALESCE(rc.bank_account_id, (SELECT id FROM chart_of_accounts WHERE tenant_id = rc.tenant_id AND organisation_id = rc.organisation_id
                                              AND account_code = CASE WHEN rc.payment_mode::text = 'CASH' THEN '1001' ELSE '1002' END));
      PERFORM rpc_post_payment_receipt(rc.tenant_id, p_id, auth.uid(), CASE WHEN rc.receipt_type::text = 'RECEIPT' THEN v_acc ELSE v_pacc END,
                                       CASE WHEN rc.receipt_type::text = 'RECEIPT' THEN v_pacc ELSE v_acc END);
      IF v_adv IS NOT NULL THEN
        INSERT INTO receipt_allocations SELECT * FROM jsonb_populate_recordset(NULL::receipt_allocations, v_adv);
        UPDATE sales_invoices i SET amount_received = amount_received + q.s FROM (SELECT invoice_id, SUM(allocated_amount) s FROM receipt_allocations WHERE receipt_id = p_id AND invoice_type = 'SALES_INVOICE' GROUP BY 1) q WHERE i.id = q.invoice_id;
        UPDATE purchase_invoices i SET amount_paid = amount_paid + q.s FROM (SELECT invoice_id, SUM(allocated_amount) s FROM receipt_allocations WHERE receipt_id = p_id AND invoice_type = 'PURCHASE_INVOICE' GROUP BY 1) q WHERE i.id = q.invoice_id;
        DELETE FROM audit_logs WHERE txid = txid_current() AND source = 'db' AND table_name = 'receipt_allocations' AND created_at >= v_mark;
      END IF;

    ELSIF p_type = 'sales_orders' THEN
      v_res := confirm_sales_order(p_id);
    ELSIF p_type = 'purchase_orders' THEN
      UPDATE purchase_orders SET status = 'SENT' WHERE id = p_id;
      IF v_st <> 'SENT' THEN UPDATE purchase_orders SET status = v_st::po_status_enum WHERE id = p_id; END IF;
    END IF;
  END IF;

  PERFORM _audit_corrected(p_type, p_id, v_why);
  RETURN jsonb_build_object('number', v_num, 'reposted', v_st <> 'DRAFT' AND v_heavy, 'freed', v_free, 'reservation', v_res);
END $$;

-- ─── 9. Cancel and delete ────────────────────────────────────
CREATE OR REPLACE FUNCTION public.cancel_entry(p_type text, p_id uuid, p_reason text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE cfg jsonb := _entry_cfg(p_type); j jsonb; v_num text; v_st text; v_block text; keep jsonb := '{}'::jsonb; v_why text := btrim(COALESCE(p_reason, '')); v_name text;
BEGIN
  IF cfg IS NULL THEN RAISE EXCEPTION 'Unknown entry type'; END IF;
  PERFORM require_entry_right(p_type, 'cancel');
  EXECUTE format('SELECT to_jsonb(t) FROM %I t WHERE id = $1 AND tenant_id = $2 FOR UPDATE', p_type) INTO j USING p_id, get_tenant_id();
  IF j IS NULL THEN RAISE EXCEPTION 'Entry not found'; END IF;
  v_num := j->>(cfg->>'num'); v_st := j->>'status';
  IF v_st = 'CANCELLED' THEN RAISE EXCEPTION '% is already cancelled', v_num; END IF;
  IF v_st IN ('CLOSED', 'FULLY_RECEIVED', 'CONVERTED') THEN RAISE EXCEPTION '% is % and cannot be cancelled', v_num, lower(replace(v_st, '_', ' ')); END IF;
  IF length(v_why) < 5 THEN RAISE EXCEPTION 'Write the reason for cancelling (at least 5 letters)'; END IF;
  IF v_st <> 'DRAFT' OR p_type = 'journal_vouchers' THEN
    v_block := _entry_blocker(p_type, p_id);
    IF v_block IS NOT NULL THEN RAISE EXCEPTION '% cannot be cancelled: %', v_num, v_block; END IF;
  END IF;
  IF v_st <> 'DRAFT' AND p_type IN ('sales_invoices', 'purchase_invoices', 'payment_receipts', 'journal_vouchers', 'credit_notes', 'purchase_returns') THEN
    PERFORM assert_period_not_locked((j->>'tenant_id')::uuid, (j->>'organisation_id')::uuid, (j->>(cfg->>'date'))::date);
    keep := _entry_reverse(p_type, p_id, true, v_num || ' cancelled: ' || v_why);
  END IF;
  SELECT full_name INTO v_name FROM user_profiles WHERE id = auth.uid();
  EXECUTE format('UPDATE public.%I SET status = ''CANCELLED'', cancelled_at = now(), cancelled_by = $1, cancelled_by_name = $2, cancel_reason = $3 WHERE id = $4', p_type)
    USING auth.uid(), v_name, v_why, p_id;
  -- one entry "Cancelled", whatever else moved with it
  UPDATE audit_logs SET kind = 'CANCELLED', reason = v_why WHERE txid = txid_current() AND source = 'db' AND record_id = p_id AND table_name = p_type;
  RETURN jsonb_build_object('number', v_num, 'freed', COALESCE((keep->>'freed')::numeric, 0));
END $$;

CREATE OR REPLACE FUNCTION public.delete_entry(p_type text, p_id uuid, p_reason text DEFAULT NULL) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE cfg jsonb := _entry_cfg(p_type); j jsonb; v_num text;
BEGIN
  IF cfg IS NULL THEN RAISE EXCEPTION 'Unknown entry type'; END IF;
  PERFORM require_entry_right(p_type, 'delete');
  EXECUTE format('SELECT to_jsonb(t) FROM %I t WHERE id = $1 AND tenant_id = $2 FOR UPDATE', p_type) INTO j USING p_id, get_tenant_id();
  IF j IS NULL THEN RAISE EXCEPTION 'Entry not found'; END IF;
  v_num := j->>(cfg->>'num');
  IF j->>'status' <> 'DRAFT' THEN RAISE EXCEPTION '% is % : only a draft can be deleted. Cancel it instead.', v_num, lower(replace(j->>'status', '_', ' ')); END IF;
  BEGIN
    IF p_type = 'sales_invoices' THEN DELETE FROM reinvoice_overrides WHERE invoice_id = p_id; END IF;
    EXECUTE format('DELETE FROM public.%I WHERE id = $1', p_type) USING p_id;
  EXCEPTION WHEN foreign_key_violation THEN RAISE EXCEPTION '% is used by another entry and cannot be deleted. Cancel it instead.', v_num; END;
  UPDATE audit_logs SET reason = NULLIF(btrim(p_reason), '') WHERE txid = txid_current() AND source = 'db' AND record_id = p_id AND table_name = p_type AND p_reason IS NOT NULL;
  RETURN v_num;
END $$;

DO $$ DECLARE f text; BEGIN
  FOREACH f IN ARRAY ARRAY['_entry_blocker(text,uuid)', '_recount_batches(uuid[])', '_drop_movements(uuid,text)', '_check_loose_stock(uuid[])', '_cancel_voucher(uuid,text)',
      '_settled_amount(text,uuid)', '_free_allocations(text,uuid,numeric)', '_entry_reverse(text,uuid,boolean,text)', '_audit_corrected(text,uuid,text)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon, authenticated';
  END LOOP;
  FOREACH f IN ARRAY ARRAY['entry_right(text,text)', 'require_entry_right(text,text)', 'my_entry_rights()', 'entry_blocker(text,uuid)', 'save_entry_rights(uuid,jsonb)',
      'amend_entry(text,uuid,jsonb,jsonb,text,timestamptz,text)', 'cancel_entry(text,uuid,text)', 'delete_entry(text,uuid,text)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || f || ' TO authenticated, service_role';
  END LOOP;
END $$;

-- the Audit Log says whose rights and for what
DO $$ DECLARE v_def text := pg_get_functiondef('public._audit_label(text,jsonb,boolean,integer)'::regprocedure); v_at text := $q$    WHEN 'user_roles' $q$;
BEGIN
  IF position('entry_rights' IN v_def) > 0 THEN RETURN; END IF;
  IF position(v_at IN v_def) = 0 THEN RAISE EXCEPTION '_audit_label has changed: add entry_rights by hand'; END IF;
  EXECUTE replace(v_def, v_at, $q$    WHEN 'entry_rights'       THEN concat_ws(' - ', _audit_row('user_profiles', _audit_uuid(j->>'user_id'))->>'full_name', _entry_cfg(j->>'entry_type')->>'name')
$q$ || v_at);
END $$;

SELECT attach_readonly_guard();
SELECT attach_audit_log() AS tables_recorded;
NOTIFY pgrst, 'reload schema';
