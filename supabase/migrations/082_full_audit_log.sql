-- ============================================================
-- Migration 082: full audit log.
-- Until now the log was written by the screens (best effort): user id only, rarely the old values, many tables not at all.
--  * zz_audit trigger on every business table: who (name, email, role at that time), when, what (created / edited / deleted /
--    cancelled / posted / approved ...), which record (number or name) and the old and new value of every changed field.
--  * Item lines are kept under their document (group_id). Several updates of one record in one transaction are one entry.
--  * Secrets (Aadhaar, encrypted numbers, hashes, tokens, file paths) are never copied: only "changed" is recorded.
--  * Entries of the screens are stamped with the real user; when the trigger has already recorded the change, only the
--    reason is taken over, so nothing shows twice. Users cannot write entries of the triggers.
--  * Reading needs audit_log.read (Super Admin by default). rpt_audit_log / audit_people feed the page.
--  * Older records: who created / posted / cancelled / approved / voided them, as far as the records themselves say so.
-- After adding a table with tenant_id run: SELECT attach_audit_log();
-- ============================================================

ALTER TABLE public.audit_logs
  ADD COLUMN IF NOT EXISTS user_name    text,
  ADD COLUMN IF NOT EXISTS kind         text,
  ADD COLUMN IF NOT EXISTS record_label text,
  ADD COLUMN IF NOT EXISTS parent_table text,
  ADD COLUMN IF NOT EXISTS parent_id    uuid,
  ADD COLUMN IF NOT EXISTS group_id     uuid,
  ADD COLUMN IF NOT EXISTS txid         bigint;

CREATE INDEX IF NOT EXISTS idx_audit_record_time ON public.audit_logs (record_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_group       ON public.audit_logs (group_id) WHERE group_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_audit_parent      ON public.audit_logs (parent_id, created_at DESC) WHERE parent_id IS NOT NULL;

-- ─── 1. helpers (internal) ────────────────────────────────────
-- Item tables: the document they belong to.
CREATE OR REPLACE FUNCTION public._audit_parent(p_table text)
RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT CASE p_table
    WHEN 'sales_invoice_lines'        THEN ARRAY['sales_invoices', 'invoice_id']
    WHEN 'sales_order_lines'          THEN ARRAY['sales_orders', 'so_id']
    WHEN 'sales_quotation_lines'      THEN ARRAY['sales_quotations', 'quotation_id']
    WHEN 'purchase_invoice_lines'     THEN ARRAY['purchase_invoices', 'invoice_id']
    WHEN 'purchase_order_lines'       THEN ARRAY['purchase_orders', 'po_id']
    WHEN 'purchase_request_lines'     THEN ARRAY['purchase_requests', 'request_id']
    WHEN 'purchase_return_lines'      THEN ARRAY['purchase_returns', 'return_id']
    WHEN 'credit_note_lines'          THEN ARRAY['credit_notes', 'credit_note_id']
    WHEN 'sales_return_request_lines' THEN ARRAY['sales_return_requests', 'request_id']
    WHEN 'delivery_challan_lines'     THEN ARRAY['delivery_challans', 'challan_id']
    WHEN 'delivery_challan_items'     THEN ARRAY['delivery_challans', 'challan_id']
    WHEN 'stock_transfer_items'       THEN ARRAY['stock_transfers', 'transfer_id']
    WHEN 'journal_voucher_lines'      THEN ARRAY['journal_vouchers', 'voucher_id']
    WHEN 'receipt_allocations'        THEN ARRAY['payment_receipts', 'receipt_id']
    WHEN 'memo_purchase_lines'        THEN ARRAY['memo_purchases', 'memo_id']
    WHEN 'memo_settlement_lines'      THEN ARRAY['memo_settlements', 'settlement_id']
    WHEN 'stock_journal_lines'        THEN ARRAY['stock_journals', 'journal_id']
    WHEN 'company_allocation_lines'   THEN ARRAY['company_allocations', 'allocation_id']
    WHEN 'company_scheme_products'    THEN ARRAY['company_schemes', 'scheme_id']
  END $$;

CREATE OR REPLACE FUNCTION public._audit_row(p_table text, p_id uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path = public AS $$
DECLARE j jsonb;
BEGIN
  IF p_id IS NULL OR p_table IS NULL THEN RETURN NULL; END IF;
  EXECUTE format('SELECT to_jsonb(t) FROM public.%I t WHERE t.id = $1', p_table) INTO j USING p_id;
  RETURN j;
EXCEPTION WHEN undefined_table OR undefined_column THEN RETURN NULL;
END $$;

CREATE OR REPLACE FUNCTION public._audit_uuid(p text)
RETURNS uuid LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE WHEN p ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN p::uuid END $$;

-- The number or name a person knows a record by. "p_short" leaves the party out.
CREATE OR REPLACE FUNCTION public._audit_label(p_table text, j jsonb, p_short boolean DEFAULT false, p_depth int DEFAULT 0)
RETURNS text LANGUAGE plpgsql STABLE SET search_path = public AS $$
DECLARE own text; who text; k text; ref text;
BEGIN
  IF j IS NULL THEN RETURN NULL; END IF;
  own := CASE p_table
    WHEN 'user_profiles'      THEN j->>'full_name'
    WHEN 'organisations'      THEN j->>'legal_name'
    WHEN 'transporters'       THEN j->>'legal_name'
    WHEN 'parties'            THEN COALESCE(j->>'display_name', j->>'name')
    WHEN 'farmers'            THEN concat_ws(' ', j->>'first_name', j->>'last_name') || COALESCE(' (' || (j->>'farmer_code') || ')', '')
    WHEN 'chart_of_accounts'  THEN concat_ws(' ', j->>'account_code', j->>'account_name')
    WHEN 'bank_accounts'      THEN concat_ws(' ', j->>'account_name', j->>'account_no')
    WHEN 'licences'           THEN j->>'licence_number'
    WHEN 'tax_profiles'       THEN 'HSN ' || (j->>'hsn_code')
    WHEN 'sales_invoices'     THEN j->>'invoice_number'
    WHEN 'purchase_invoices'  THEN concat_ws(' / bill ', j->>'invoice_number', j->>'supplier_invoice_no')
    WHEN 'sales_orders'       THEN j->>'order_number'
    WHEN 'sales_quotations'   THEN j->>'quotation_number'
    WHEN 'credit_notes'       THEN j->>'credit_note_number'
    WHEN 'purchase_orders'    THEN j->>'po_number'
    WHEN 'purchase_requests'  THEN j->>'request_number'
    WHEN 'purchase_returns'   THEN COALESCE(j->>'debit_note_number', j->>'return_number')
    WHEN 'sales_return_requests' THEN j->>'request_no'
    WHEN 'farmer_sales'       THEN j->>'sale_number'
    WHEN 'payment_receipts'   THEN j->>'receipt_no'
    WHEN 'cheque_diary'       THEN 'Cheque ' || COALESCE(j->>'cheque_no', '')
    WHEN 'journal_vouchers'   THEN j->>'voucher_no'
    WHEN 'delivery_challans'  THEN j->>'challan_number'
    WHEN 'stock_transfers'    THEN j->>'transfer_no'
    WHEN 'stock_adjustments'  THEN j->>'adjustment_no'
    WHEN 'stock_journals'     THEN j->>'journal_no'
    WHEN 'gate_passes'        THEN j->>'gate_pass_no'
    WHEN 'memo_purchases'     THEN j->>'memo_no'
    WHEN 'batch_register'     THEN 'Batch ' || COALESCE(j->>'batch_number', '')
    WHEN 'company_allocations' THEN j->>'allocation_number'
    WHEN 'scheme_claims'      THEN j->>'claim_no'
    WHEN 'cf_claims'          THEN j->>'claim_no'
    WHEN 'subsidy_claims'     THEN j->>'claim_number'
    WHEN 'user_invitations'   THEN concat_ws(' as ', j->>'email', j->>'role_name')
    WHEN 'organisation_settings' THEN j->>'setting_key'
    WHEN 'period_locks'       THEN concat_ws(' to ', j->>'period_from', j->>'period_to')
    WHEN 'subsidy_period_closures' THEN concat_ws(' to ', j->>'period_from', j->>'period_to')
    WHEN 'gst_return_periods' THEN concat_ws(' ', j->>'return_type', j->>'return_period')
    WHEN 'user_roles'         THEN concat_ws(' - ', _audit_row('user_profiles', _audit_uuid(j->>'user_id'))->>'full_name',
                                                    _audit_row('roles', _audit_uuid(j->>'role_id'))->>'name')
    ELSE COALESCE(j->>'name', j->>'title', j->>'label', j->>'filename', j->>'statement_ref', j->>'narration', j->>'description',
                  NULLIF(concat_ws(' to ', j->>'period_from', j->>'period_to'), ''))
  END;
  own := NULLIF(btrim(own), '');
  IF p_short AND own IS NOT NULL THEN RETURN own; END IF;
  IF p_table NOT IN ('parties', 'farmers', 'user_profiles', 'user_roles', 'products') AND _audit_parent(p_table) IS NULL THEN
    IF _audit_uuid(COALESCE(j->>'customer_id', j->>'supplier_id', j->>'party_id')) IS NOT NULL THEN
      who := _audit_label('parties', _audit_row('parties', _audit_uuid(COALESCE(j->>'customer_id', j->>'supplier_id', j->>'party_id'))), true, 1);
    ELSIF _audit_uuid(j->>'farmer_id') IS NOT NULL THEN
      who := _audit_label('farmers', _audit_row('farmers', _audit_uuid(j->>'farmer_id')), true, 1);
    ELSE
      who := NULLIF(j->>'customer_name', '');
    END IF;
  END IF;
  IF own IS NULL AND p_depth < 2 THEN       -- no number of its own: say what it is about
    FOREACH k IN ARRAY ARRAY['product_id', 'account_id', 'invoice_id', 'sales_invoice_id', 'purchase_invoice_id', 'so_id', 'farmer_sale_id', 'receipt_id', 'memo_id', 'allocation_id', 'claim_id',
                             'task_id', 'so_line_id', 'memo_line_id', 'location_id', 'cf_agent_id'] LOOP
      IF _audit_uuid(j->>k) IS NOT NULL THEN
        ref := _audit_ref_table(p_table, k);
        own := _audit_label(ref, _audit_row(ref, _audit_uuid(j->>k)), true, p_depth + 1);
        EXIT WHEN own IS NOT NULL;
      END IF;
    END LOOP;
  END IF;
  RETURN NULLIF(concat_ws(' - ', own, who), '');
END $$;

-- The table a reference column points to (people for auth.users).
CREATE OR REPLACE FUNCTION public._audit_ref_table(p_table text, p_column text)
RETURNS text LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT COALESCE(
    (SELECT CASE WHEN n.nspname = 'auth' THEN 'user_profiles' ELSE r.relname::text END
       FROM pg_constraint c
       JOIN pg_class t ON t.oid = c.conrelid AND t.relname = p_table AND t.relnamespace = 'public'::regnamespace
       JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1] AND a.attname = p_column
       JOIN pg_class r ON r.oid = c.confrelid JOIN pg_namespace n ON n.oid = r.relnamespace
      WHERE c.contype = 'f' AND cardinality(c.conkey) = 1 ORDER BY c.oid LIMIT 1),
    CASE WHEN p_column ~ '(_by|^user_id|^assigned_to)$' THEN 'user_profiles' END) $$;

CREATE OR REPLACE FUNCTION public._audit_kind(p_action text)
RETURNS text LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE
    WHEN p_action IN ('INSERT', 'CREATE', 'IMPORT', 'INVITE_USER', 'GATE_PASS_ISSUE') OR p_action LIKE '%\_CREATE' THEN 'CREATED'
    WHEN p_action IN ('UPDATE', 'UPSERT', 'CHANGE_USER_ROLE') THEN 'EDITED'
    WHEN p_action IN ('ARCHIVE', 'DELETE', 'PURGE') THEN 'DELETED'
    WHEN p_action IN ('CANCEL', 'GATE_PASS_VOID') OR p_action LIKE '%\_CANCEL' THEN 'CANCELLED'
    WHEN p_action = 'RESTORE' THEN 'RESTORED'
    WHEN p_action = 'POST' THEN 'POSTED'
    WHEN p_action IN ('APPROVE', 'OVERRIDE', 'ACR_OVERRIDE') THEN 'APPROVED'
    WHEN p_action = 'REJECT' OR p_action LIKE '%\_REJECT' THEN 'REJECTED'
    WHEN p_action LIKE 'VIEW%' THEN 'VIEWED'
    ELSE 'OTHER' END $$;

-- What an update means to a person.
CREATE OR REPLACE FUNCTION public._audit_update_kind(o jsonb, n jsonb)
RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
DECLARE k text; v text;
BEGIN
  IF (o->>'is_active') = 'true' AND (n->>'is_active') = 'false' THEN RETURN 'DELETED'; END IF;
  IF (o->>'is_active') = 'false' AND (n->>'is_active') = 'true' THEN RETURN 'RESTORED'; END IF;
  IF n ? 'voided_at' AND o->>'voided_at' IS NULL AND n->>'voided_at' IS NOT NULL THEN RETURN 'CANCELLED'; END IF;
  FOREACH k IN ARRAY ARRAY['status', 'claim_status', 'approval_status', 'verification_status', 'reconciliation_status', 'recon_status'] LOOP
    IF n ? k AND o->>k IS DISTINCT FROM n->>k THEN
      v := n->>k;
      RETURN CASE WHEN v IN ('CANCELLED', 'REVOKED', 'WITHDRAWN', 'VOID') THEN 'CANCELLED'
                  WHEN v IN ('DELETED', 'PURGED') THEN 'DELETED'
                  WHEN v IN ('POSTED', 'APPROVED', 'REJECTED') THEN v
                  ELSE 'STATUS' END;
    END IF;
  END LOOP;
  RETURN 'EDITED';
END $$;

-- Fields worth keeping, without empty ones; secrets become a marker.
CREATE OR REPLACE FUNCTION public._audit_clean(j jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(jsonb_object_agg(e.key, CASE
           WHEN e.key ~ '(aadhaar|encrypted|_hash$|token|secret|password|storage_path|doc_path|sha256)' AND e.value <> 'null'::jsonb
             THEN '"[not shown]"'::jsonb ELSE e.value END), '{}'::jsonb)
    FROM jsonb_each(j) e
   WHERE e.key NOT IN ('id', 'tenant_id', 'organisation_id', 'updated_at', 'updated_by', 'mfms_dd_history', 'mfms_receipt_history', 'mfms_history',
                       'history', 'acr_snapshot', 'released_allocations', 'display_name', 'gst_name') $$;

-- Changes the system works out by itself: never an entry on their own.
CREATE OR REPLACE FUNCTION public._audit_derived(p_key text)
RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
  SELECT p_key IN ('id', 'tenant_id', 'organisation_id', 'created_at', 'created_by', 'updated_at', 'updated_by', 'current_qty', 'reserved_qty',
                   'reserved_at', 'invoiced_qty', 'pending_qty', 'delivered_qty', 'lifted_qty', 'outstanding_amount', 'paid_amount', 'amount_paid', 'version',
                   'journal_voucher_id', 'posted_at', 'posted_by', 'mfms_dd_history', 'mfms_receipt_history', 'mfms_history', 'history',
                   'acr_snapshot', 'released_allocations', 'display_name', 'gst_name') $$;

-- ─── 2. the trigger ───────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.trg_audit_log()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  t      text := TG_TABLE_NAME;
  uid    uuid := auth.uid();
  o      jsonb; n jsonb; j jsonb;
  olds   jsonb; news jsonb;
  k      text; knd text; why text;
  tid    uuid; rid uuid; oid_ uuid;
  par    text[]; pid uuid; prow jsonb;
  prev   audit_logs%ROWTYPE;
  grp    uuid; new_id uuid := gen_random_uuid();
  u_name text; u_mail text; u_role text;
  tx     bigint := txid_current();
BEGIN
  IF TG_OP <> 'INSERT' THEN o := to_jsonb(OLD); END IF;
  IF TG_OP <> 'DELETE' THEN n := to_jsonb(NEW); END IF;
  j := COALESCE(n, o);
  tid := _audit_uuid(j->>'tenant_id');
  IF tid IS NULL THEN RETURN NULL; END IF;

  -- vouchers the system makes for a document: the document itself is the entry
  IF t = 'journal_vouchers' AND COALESCE(j->>'reference_type', 'OPENING_BALANCE') NOT IN ('OPENING_BALANCE', 'STOCK_ROUNDING') THEN RETURN NULL; END IF;

  IF TG_OP = 'UPDATE' THEN
    SELECT jsonb_object_agg(e.key, o->e.key), jsonb_object_agg(e.key, e.value) INTO olds, news
      FROM jsonb_each(n) e WHERE e.value IS DISTINCT FROM o->e.key AND NOT _audit_derived(e.key);
    IF news IS NULL THEN RETURN NULL; END IF;
    knd := _audit_update_kind(olds, news);
    SELECT e.value #>> '{}' INTO why FROM jsonb_each(news) e
     WHERE e.key ~ '(reason|_note|remark|remarks)$' AND e.key NOT LIKE 'location%' AND jsonb_typeof(e.value) = 'string'
     ORDER BY (e.key ~ 'reason') DESC, e.key LIMIT 1;
    olds := _audit_clean(olds); news := _audit_clean(news);
  ELSIF TG_OP = 'INSERT' THEN
    knd := 'CREATED';
    news := _audit_clean(jsonb_strip_nulls(n) - 'created_at' - 'created_by');
    IF t IN ('sales_eligibility_overrides', 'credit_approvals', 'acr_overrides', 'reinvoice_overrides', 'subsidy_late_adjustments') THEN
      knd := 'APPROVED'; why := n->>'reason';
    END IF;
  ELSE
    knd := 'DELETED';
    olds := _audit_clean(jsonb_strip_nulls(o));
  END IF;

  rid := _audit_uuid(j->>'id');
  par := _audit_parent(t);
  IF uid IS NOT NULL THEN
    SELECT p.full_name INTO u_name FROM user_profiles p WHERE p.id = uid;
    SELECT au.email INTO u_mail FROM auth.users au WHERE au.id = uid;
    IF NOT FOUND THEN uid := NULL; END IF;
    SELECT r.name INTO u_role FROM user_roles ur JOIN roles r ON r.id = ur.role_id WHERE ur.user_id = auth.uid() ORDER BY ur.created_at LIMIT 1;
  END IF;
  u_name := COALESCE(NULLIF(btrim(u_name), ''), u_mail, 'System');

  -- the same record again in this transaction: one entry
  IF TG_OP = 'UPDATE' AND rid IS NOT NULL THEN
    SELECT * INTO prev FROM audit_logs a WHERE a.record_id = rid AND a.txid = tx AND a.table_name = t AND a.source = 'db' AND a.kind <> 'DELETED'
     ORDER BY a.created_at DESC LIMIT 1;
    IF FOUND THEN
      UPDATE audit_logs SET
        old_values = CASE WHEN prev.kind = 'CREATED' THEN NULL ELSE olds || COALESCE(prev.old_values, '{}'::jsonb) END,
        new_values = COALESCE(prev.new_values, '{}'::jsonb) || news,
        kind   = CASE WHEN prev.kind IN ('EDITED', 'STATUS') AND NOT (prev.kind = 'STATUS' AND knd = 'EDITED') THEN knd ELSE prev.kind END,
        reason = COALESCE(why, prev.reason),
        record_label = CASE WHEN par IS NULL THEN _audit_label(t, n) ELSE prev.record_label END
      WHERE id = prev.id;
      RETURN NULL;
    END IF;
  END IF;

  BEGIN oid_ := _audit_uuid(CASE WHEN t = 'organisations' THEN j->>'id' ELSE j->>'organisation_id' END); END;
  IF TG_OP = 'DELETE' AND t = 'organisations' THEN oid_ := NULL; END IF;

  -- an item: kept under the entry of its document
  IF par IS NOT NULL THEN
    pid := _audit_uuid(j->>par[2]);
    SELECT a.id INTO grp FROM audit_logs a
     WHERE a.record_id = pid AND a.table_name = par[1] AND a.source = 'db'
       AND (a.txid = tx OR (a.kind IN ('CREATED', 'EDITED') AND a.user_id IS NOT DISTINCT FROM uid AND a.created_at > clock_timestamp() - interval '15 seconds'))
     ORDER BY a.created_at DESC LIMIT 1;
    IF grp IS NULL THEN
      prow := _audit_row(par[1], pid);
      IF par[1] = 'journal_vouchers' AND COALESCE(prow->>'reference_type', 'OPENING_BALANCE') NOT IN ('OPENING_BALANCE', 'STOCK_ROUNDING') THEN RETURN NULL; END IF;
      IF prow IS NOT NULL THEN             -- only the items were changed: an "edited" entry for the document
        grp := gen_random_uuid();
        INSERT INTO audit_logs(id, tenant_id, organisation_id, user_id, user_email, user_name, user_role, action, kind, table_name, record_id,
                               record_label, source, txid, created_at)
        VALUES (grp, tid, _audit_uuid(prow->>'organisation_id'), uid, u_mail, u_name, u_role, 'UPDATE', 'EDITED', par[1], pid,
                _audit_label(par[1], prow), 'db', tx, clock_timestamp());
      END IF;                              -- document already gone: its own "deleted" entry adopts the item below
    END IF;
  END IF;

  INSERT INTO audit_logs(id, tenant_id, organisation_id, user_id, user_email, user_name, user_role, action, kind, table_name, record_id, record_label,
                         old_values, new_values, changed_fields, reason, source, parent_table, parent_id, group_id, txid, created_at)
  VALUES (new_id, tid, oid_, uid, u_mail, u_name, u_role, TG_OP, knd, t, rid, _audit_label(t, j),
          olds, news, CASE WHEN TG_OP = 'UPDATE' THEN ARRAY(SELECT jsonb_object_keys(news)) END, NULLIF(btrim(why), ''),
          'db', par[1], pid, grp, tx, clock_timestamp());

  IF TG_OP = 'DELETE' AND par IS NULL AND rid IS NOT NULL THEN
    UPDATE audit_logs SET group_id = new_id WHERE parent_id = rid AND parent_table = t AND txid = tx AND group_id IS NULL;
  END IF;
  RETURN NULL;
EXCEPTION WHEN OTHERS THEN
  -- the work itself must not fail because of the log, but the gap must be visible in it
  RAISE WARNING 'audit log: % on % could not be recorded in full: %', TG_OP, t, SQLERRM;
  BEGIN
    INSERT INTO audit_logs(tenant_id, user_name, action, kind, table_name, record_id, reason, source, txid, created_at)
    VALUES (tid, COALESCE(u_name, 'Unknown'), TG_OP, COALESCE(knd, 'OTHER'), t, rid, 'Details could not be recorded: ' || left(SQLERRM, 200), 'db', tx, clock_timestamp());
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  RETURN NULL;
END $$;

-- Every table with tenant_id, except the logs themselves and what the system only derives or imports in bulk.
CREATE OR REPLACE FUNCTION public.attach_audit_log()
RETURNS int LANGUAGE plpgsql SET search_path = public AS $$
DECLARE r record; c int := 0; ev text;
BEGIN
  FOR r IN
    SELECT col.table_name AS t FROM information_schema.columns col
      JOIN information_schema.tables tb ON tb.table_schema = col.table_schema AND tb.table_name = col.table_name AND tb.table_type = 'BASE TABLE'
     WHERE col.table_schema = 'public' AND col.column_name = 'tenant_id'
       AND col.table_name NOT IN ('audit_logs', 'kyc_access_log', 'party_change_log', 'document_series', 'invoice_series', 'stock_ledger',
                                  'cf_stock_register', 'fms_import_lines', 'ifms_stock_lines',
                                  'gstr2b_items', 'agri_recon_lines', 'cf_monthly_statement_lines')
  LOOP
    -- rows the system creates by itself: only what people do with them afterwards
    ev := CASE WHEN r.t IN ('batch_register', 'bank_statement_lines', 'agri_recon_exceptions', 'fms_reconciliation')
               THEN 'UPDATE OR DELETE' ELSE 'INSERT OR UPDATE OR DELETE' END;
    EXECUTE format('DROP TRIGGER IF EXISTS zz_audit ON public.%I', r.t);
    EXECUTE format('CREATE TRIGGER zz_audit AFTER %s ON public.%I FOR EACH ROW EXECUTE FUNCTION public.trg_audit_log()', ev, r.t);
    c := c + 1;
  END LOOP;
  RETURN c;
END $$;

-- ─── 3. entries written by the screens ────────────────────────
CREATE OR REPLACE FUNCTION public.trg_audit_stamp()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE uid uuid := auth.uid(); hit uuid;
BEGIN
  NEW.kind := _audit_kind(NEW.action);
  NEW.group_id := NULL; NEW.parent_id := NULL; NEW.parent_table := NULL; NEW.txid := NULL;
  IF uid IS NOT NULL THEN                       -- never trust the caller for who and when
    NEW.created_at := clock_timestamp();
    NEW.user_id := uid;
    SELECT p.full_name INTO NEW.user_name FROM user_profiles p WHERE p.id = uid;
    SELECT au.email INTO NEW.user_email FROM auth.users au WHERE au.id = uid;
    SELECT r.name INTO NEW.user_role FROM user_roles ur JOIN roles r ON r.id = ur.role_id WHERE ur.user_id = uid ORDER BY ur.created_at LIMIT 1;
  ELSIF NEW.user_id IS NOT NULL THEN
    SELECT p.full_name INTO NEW.user_name FROM user_profiles p WHERE p.id = NEW.user_id;
  END IF;
  NEW.user_name := COALESCE(NULLIF(btrim(NEW.user_name), ''), NEW.user_email, 'System');

  IF NEW.kind <> 'VIEWED' THEN
    -- already recorded by the trigger a moment ago, with more detail: only the reason is new
    SELECT a.id INTO hit FROM audit_logs a
     WHERE a.tenant_id = NEW.tenant_id AND a.user_id = NEW.user_id AND a.source = 'db' AND a.table_name = NEW.table_name
       AND a.created_at > clock_timestamp() - interval '10 seconds'
       AND (a.record_id = NEW.record_id OR NEW.record_id IS NULL OR NEW.action = 'INSERT')
     ORDER BY (a.record_id = NEW.record_id) DESC NULLS LAST, a.created_at DESC LIMIT 1;
    IF hit IS NOT NULL THEN
      IF NULLIF(btrim(NEW.reason), '') IS NOT NULL THEN
        UPDATE audit_logs SET reason = NEW.reason WHERE id = hit AND reason IS NULL;
      END IF;
      RETURN NULL;
    END IF;
    -- the screen says so, but the database saw nothing change: saved as it was, or refused
    IF NEW.kind IN ('EDITED', 'APPROVED', 'POSTED', 'CANCELLED', 'DELETED', 'RESTORED', 'REJECTED') AND NEW.record_id IS NOT NULL AND EXISTS (
         SELECT 1 FROM pg_trigger g WHERE g.tgname = 'zz_audit' AND g.tgrelid = to_regclass('public.' || quote_ident(NEW.table_name))) THEN
      RETURN NULL;
    END IF;
  END IF;
  IF NEW.record_label IS NULL AND NEW.record_id IS NOT NULL AND to_regclass('public.' || quote_ident(NEW.table_name)) IS NOT NULL THEN
    SELECT _audit_label(NEW.table_name, r) INTO NEW.record_label FROM _audit_row(NEW.table_name, NEW.record_id) r
     WHERE r->>'tenant_id' = NEW.tenant_id::text;
  END IF;
  RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS a_audit_stamp ON public.audit_logs;
CREATE TRIGGER a_audit_stamp BEFORE INSERT ON public.audit_logs FOR EACH ROW WHEN (NEW.source = 'app') EXECUTE FUNCTION public.trg_audit_stamp();

-- ─── 4. who may read and write ────────────────────────────────
DROP POLICY IF EXISTS audit_logs_tenant_select ON public.audit_logs;
CREATE POLICY audit_logs_tenant_select ON public.audit_logs FOR SELECT
  USING (tenant_id = get_tenant_id() AND public.has_permission('audit_log', 'read'));
DROP POLICY IF EXISTS audit_logs_insert_trigger ON public.audit_logs;
CREATE POLICY audit_logs_insert_trigger ON public.audit_logs FOR INSERT
  WITH CHECK (tenant_id = get_tenant_id() AND source = 'app');   -- entries of the triggers cannot be imitated

-- ─── 5. the report ────────────────────────────────────────────
-- One value as text: names instead of ids. NULL for an id that means nothing to a reader.
CREATE OR REPLACE FUNCTION public._audit_value(p_table text, p_key text, v jsonb)
RETURNS text LANGUAGE plpgsql STABLE SET search_path = public AS $$
DECLARE s text := v #>> '{}'; u uuid; ref text;
BEGIN
  IF v IS NULL OR v = 'null'::jsonb OR s = '' THEN RETURN NULL; END IF;
  u := CASE WHEN jsonb_typeof(v) = 'string' THEN _audit_uuid(s) END;
  IF u IS NULL THEN RETURN s; END IF;
  ref := _audit_ref_table(p_table, p_key);
  IF ref IS NULL THEN RETURN NULL; END IF;
  RETURN COALESCE(_audit_label(ref, _audit_row(ref, u), true), '(no longer exists)');
END $$;

CREATE OR REPLACE FUNCTION public._audit_changes(p_table text, o jsonb, n jsonb)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('field', x.k, 'old', x.a, 'new', x.b) ORDER BY x.k), '[]'::jsonb)
    FROM (SELECT k, _audit_value(p_table, k, o->k) AS a, _audit_value(p_table, k, n->k) AS b
            FROM (SELECT jsonb_object_keys(CASE WHEN jsonb_typeof(o) = 'object' THEN o ELSE '{}' END || CASE WHEN jsonb_typeof(n) = 'object' THEN n ELSE '{}' END) AS k) q) x
   WHERE x.a IS NOT NULL OR x.b IS NOT NULL $$;

-- {total, counts by kind, rows}. p_record: the whole life of one record. p_group: the items of one entry. p_items: items as rows of their own (export).
CREATE OR REPLACE FUNCTION public.rpt_audit_log(
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_kinds text[] DEFAULT NULL, p_tables text[] DEFAULT NULL, p_user uuid DEFAULT NULL,
  p_search text DEFAULT NULL, p_record uuid DEFAULT NULL, p_group uuid DEFAULT NULL, p_items boolean DEFAULT false,
  p_limit int DEFAULT 50, p_offset int DEFAULT 0)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE tid uuid := get_tenant_id(); q text := NULLIF(btrim(p_search), ''); pat text; res jsonb;
BEGIN
  IF tid IS NULL OR NOT has_permission('audit_log', 'read') THEN
    RAISE EXCEPTION 'You do not have permission to read the audit log (audit_log.read)';
  END IF;
  pat := '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%';
  WITH f AS MATERIALIZED (
    SELECT a.id, a.kind, a.created_at FROM audit_logs a
     WHERE a.tenant_id = tid
       AND CASE WHEN p_group IS NOT NULL THEN a.group_id = p_group ELSE p_items OR a.group_id IS NULL END
       AND (p_record IS NULL OR a.record_id = p_record)
       AND (p_from IS NULL OR a.created_at >= p_from::timestamp AT TIME ZONE 'Asia/Kolkata')
       AND (p_to   IS NULL OR a.created_at < (p_to + 1)::timestamp AT TIME ZONE 'Asia/Kolkata')
       AND (p_tables IS NULL OR COALESCE(a.parent_table, a.table_name) = ANY (p_tables))
       AND (p_user IS NULL OR a.user_id = p_user)
       AND (q IS NULL OR a.record_label ILIKE pat OR a.user_name ILIKE pat OR a.user_email ILIKE pat OR a.reason ILIKE pat
            OR a.new_values::text ILIKE pat OR a.old_values::text ILIKE pat)
  ), page AS (
    SELECT f.id FROM f WHERE p_kinds IS NULL OR f.kind = ANY (p_kinds)
     ORDER BY f.created_at DESC, f.id LIMIT LEAST(GREATEST(p_limit, 1), 500) OFFSET GREATEST(p_offset, 0)
  )
  SELECT jsonb_build_object(
    'total',  (SELECT count(*) FROM f WHERE p_kinds IS NULL OR f.kind = ANY (p_kinds)),
    'counts', (SELECT COALESCE(jsonb_object_agg(c.kind, c.n), '{}'::jsonb) FROM (SELECT COALESCE(kind, 'OTHER') AS kind, count(*) AS n FROM f GROUP BY 1) c),
    'rows',   (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                 'id', a.id, 'at', a.created_at, 'user_name', a.user_name, 'user_email', a.user_email, 'user_role', a.user_role,
                 'kind', COALESCE(a.kind, 'OTHER'), 'action', a.action, 'table_name', a.table_name, 'record_id', a.record_id,
                 'record_label', a.record_label, 'reason', a.reason, 'source', a.source, 'parent_table', a.parent_table,
                 'parent_label', CASE WHEN p_items AND a.group_id IS NOT NULL THEN (SELECT g.record_label FROM audit_logs g WHERE g.id = a.group_id) END,
                 'changes', _audit_changes(a.table_name, a.old_values, a.new_values),
                 'items', (SELECT count(*) FROM audit_logs i WHERE i.group_id = a.id)) ORDER BY a.created_at DESC, a.id), '[]'::jsonb)
                 FROM page JOIN audit_logs a ON a.id = page.id))
  INTO res;
  RETURN res;
END $$;

-- Everyone who ever had a login in this company, for the filter.
CREATE OR REPLACE FUNCTION public.audit_people()
RETURNS TABLE(id uuid, name text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.id, COALESCE(NULLIF(btrim(p.full_name), ''), u.email, 'User')::text FROM user_profiles p LEFT JOIN auth.users u ON u.id = p.id
   WHERE p.tenant_id = get_tenant_id() AND has_permission('audit_log', 'read') ORDER BY 2 $$;

-- The helpers read any table, so only the functions above may use them.
DO $$
DECLARE f text;
BEGIN
  FOREACH f IN ARRAY ARRAY['_audit_parent(text)', '_audit_row(text,uuid)', '_audit_uuid(text)', '_audit_label(text,jsonb,boolean,int)', '_audit_ref_table(text,text)',
    '_audit_kind(text)', '_audit_update_kind(jsonb,jsonb)', '_audit_clean(jsonb)', '_audit_derived(text)', '_audit_value(text,text,jsonb)',
    '_audit_changes(text,jsonb,jsonb)', 'trg_audit_log()', 'trg_audit_stamp()', 'attach_audit_log()'] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION public.%s FROM PUBLIC, anon, authenticated', f);
  END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.rpt_audit_log(date,date,text[],text[],uuid,text,uuid,uuid,boolean,int,int), public.audit_people() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_audit_log(date,date,text[],text[],uuid,text,uuid,uuid,boolean,int,int), public.audit_people() TO authenticated;

-- ─── 6. what older records and entries can still tell ─────────
UPDATE public.audit_logs a SET
    kind = _audit_kind(a.action),
    user_email = COALESCE(a.user_email, (SELECT u.email FROM auth.users u WHERE u.id = a.user_id)),
    user_name = COALESCE((SELECT NULLIF(btrim(p.full_name), '') FROM user_profiles p WHERE p.id = a.user_id),
                         (SELECT u.email FROM auth.users u WHERE u.id = a.user_id), 'System'),
    record_label = CASE WHEN a.record_id IS NOT NULL AND to_regclass('public.' || quote_ident(a.table_name)) IS NOT NULL
                        THEN _audit_label(a.table_name, _audit_row(a.table_name, a.record_id)) END
 WHERE a.kind IS NULL;

DO $$
DECLARE r record; w record; cols text[];
BEGIN
  FOR r IN SELECT col.table_name AS t, array_agg(col.column_name::text) AS cols FROM information_schema.columns col
             JOIN information_schema.tables tb ON tb.table_schema = col.table_schema AND tb.table_name = col.table_name AND tb.table_type = 'BASE TABLE'
            WHERE col.table_schema = 'public'
              AND col.table_name NOT IN ('audit_logs', 'kyc_access_log', 'party_change_log', 'document_series', 'invoice_series', 'stock_ledger', 'batch_register',
                                         'cf_stock_register', 'agri_recon_exceptions', 'fms_reconciliation')
              AND _audit_parent(col.table_name) IS NULL
            GROUP BY 1 HAVING bool_or(col.column_name = 'tenant_id') AND bool_or(col.column_name = 'id')
  LOOP
    FOR w IN SELECT * FROM (VALUES ('created', 'CREATED', 'INSERT'), ('posted', 'POSTED', 'POST'), ('cancelled', 'CANCELLED', 'CANCEL'),
                                   ('voided', 'CANCELLED', 'CANCEL'), ('approved', 'APPROVED', 'APPROVE')) v(p, kind, action) LOOP
      CONTINUE WHEN NOT (r.cols @> ARRAY[w.p || '_by', w.p || '_at']);
      EXECUTE format($q$
        INSERT INTO public.audit_logs(tenant_id, user_id, user_email, user_name, action, kind, table_name, record_id, record_label, source, created_at)
        SELECT t.tenant_id, u.id, u.email, COALESCE(NULLIF(btrim(p.full_name), ''), u.email, 'System'), %1$L, %2$L, %3$L, t.id,
               public._audit_label(%3$L, to_jsonb(t)), 'backfill', t.%4$I
          FROM public.%3$I t JOIN auth.users u ON u.id = t.%5$I LEFT JOIN public.user_profiles p ON p.id = u.id
         WHERE t.%4$I IS NOT NULL AND t.tenant_id IS NOT NULL %6$s
           AND NOT EXISTS (SELECT 1 FROM public.audit_logs a WHERE a.record_id = t.id AND a.kind = %2$L)$q$,
        w.action, w.kind, r.t, w.p || '_at', w.p || '_by',
        CASE WHEN r.t = 'journal_vouchers' THEN 'AND COALESCE(t.reference_type, ''OPENING_BALANCE'') IN (''OPENING_BALANCE'', ''STOCK_ROUNDING'')' ELSE '' END);
    END LOOP;
  END LOOP;
END $$;

-- from here on everything is recorded
SELECT public.attach_audit_log() AS tables_recorded;
NOTIFY pgrst, 'reload schema';
