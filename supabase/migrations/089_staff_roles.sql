-- ============================================================
-- 089: staff grades of the client's office as roles.
--   MANAGER, CO_1 / CO_2 (counter operator), DO_1 / DO_2 (data operator).
--   A recruit starts as CO-2 / DO-2 and makes DRAFTS ONLY; a CO-1, DO-1, the Manager or an admin checks and posts them.
-- Also closes gaps found on the way: users could write to `roles`, `tenants` and `period_locks`, call the company set-up
-- functions, and a Branch Admin could make a Super Admin.
-- Safe to run more than once.
-- ============================================================

CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

-- ─── 1. Roles ─────────────────────────────────────────────────
ALTER TABLE roles ADD COLUMN IF NOT EXISTS drafts_only boolean NOT NULL DEFAULT false;
ALTER TABLE roles ADD COLUMN IF NOT EXISTS acts_as text[] NOT NULL DEFAULT '{}';
COMMENT ON COLUMN roles.drafts_only IS 'May only make and correct drafts (enforced by trg_readonly_guard)';
COMMENT ON COLUMN roles.acts_as IS 'Older roles whose role-name checks (has_any_role) this role also passes; never an admin role';

CREATE OR REPLACE FUNCTION public.has_any_role(p_roles text[]) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM user_roles ur JOIN roles r ON r.id = ur.role_id
                  WHERE ur.user_id = auth.uid() AND (r.name = ANY (p_roles) OR r.acts_as && p_roles))
$$;

/** The five staff roles of one company with their permissions. */
CREATE OR REPLACE FUNCTION public._add_staff_roles(p_tenant uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  INSERT INTO roles (tenant_id, name, description, is_system, drafts_only, acts_as) VALUES
    (p_tenant, 'MANAGER', 'Runs the office: posts and approves everything except what only an admin decides', true, false, ARRAY['ACCOUNTANT', 'SALES_MANAGER', 'STOCK_MANAGER', 'FMS_COMPLIANCE']),
    (p_tenant, 'CO_1',    'Counter Operator 1: sales, receipts and farmers; posts them and the drafts of CO-2',    true, false, ARRAY['SALES_MANAGER']),
    (p_tenant, 'DO_1',    'Data Operator 1: purchases, stock, sales and receipts; posts them and the drafts of DO-2', true, false, ARRAY['SALES_MANAGER', 'STOCK_MANAGER']),
    (p_tenant, 'CO_2',    'Counter Operator 2 (new staff): drafts only, sales side',                              true, true,  '{}'),
    (p_tenant, 'DO_2',    'Data Operator 2 (new staff): drafts only, sales and purchase side',                    true, true,  '{}')
  ON CONFLICT (tenant_id, name) DO UPDATE SET description = EXCLUDED.description, is_system = true, drafts_only = EXCLUDED.drafts_only, acts_as = EXCLUDED.acts_as;

  INSERT INTO role_permissions (role_id, permission_id)
  SELECT r.id, p.id
    FROM (VALUES
      ('MANAGER', 'master_data', 'read,create,update'), ('MANAGER', 'farmer_kyc', 'read,create,update'), ('MANAGER', 'purchases', 'read,create,approve,post'),
      ('MANAGER', 'sales', 'read,create,approve,post,cancel'), ('MANAGER', 'inventory', 'read,create,approve,post'), ('MANAGER', 'batch_management', 'update'),
      ('MANAGER', 'accounting', 'read,create,approve,post'), ('MANAGER', 'gst', 'read,export'), ('MANAGER', 'fms', 'read,import,approve'),
      ('MANAGER', 'bank', 'read,import,approve'), ('MANAGER', 'reports', 'read,export'),
      ('CO_1', 'master_data', 'read,create,update'), ('CO_1', 'farmer_kyc', 'read,create,update'), ('CO_1', 'farmer_kyc_sensitive', 'read'),
      ('CO_1', 'sales', 'read,create,post'), ('CO_1', 'inventory', 'read,create'), ('CO_1', 'accounting', 'read,create,post'), ('CO_1', 'reports', 'read'),
      ('DO_1', 'master_data', 'read,create,update'), ('DO_1', 'farmer_kyc', 'read,create,update'), ('DO_1', 'farmer_kyc_sensitive', 'read'),
      ('DO_1', 'purchases', 'read,create,approve,post'), ('DO_1', 'sales', 'read,create,post'), ('DO_1', 'inventory', 'read,create,post'), ('DO_1', 'batch_management', 'update'),
      ('DO_1', 'accounting', 'read,create,post'), ('DO_1', 'gst', 'read,export'), ('DO_1', 'fms', 'read,import'), ('DO_1', 'bank', 'read,import'), ('DO_1', 'reports', 'read,export'),
      ('CO_2', 'master_data', 'read,create'), ('CO_2', 'farmer_kyc', 'read,create'), ('CO_2', 'sales', 'read,create'), ('CO_2', 'inventory', 'read,create'), ('CO_2', 'accounting', 'read,create'),
      ('DO_2', 'master_data', 'read,create'), ('DO_2', 'farmer_kyc', 'read,create'), ('DO_2', 'sales', 'read,create'), ('DO_2', 'inventory', 'read,create'), ('DO_2', 'accounting', 'read,create'),
      ('DO_2', 'purchases', 'read,create')
    ) v(role, module, actions)
    JOIN roles r ON r.tenant_id = p_tenant AND r.name = v.role
    JOIN permissions p ON p.module = v.module AND p.action = ANY (string_to_array(v.actions, ','))
  ON CONFLICT DO NOTHING;
END $$;
SELECT _patch_function('onboard_tenant(uuid,text)', $a$PERFORM public.apply_default_permission_extras(p_tenant_id);$a$,
  $n$PERFORM public.apply_default_permission_extras(p_tenant_id); PERFORM public._add_staff_roles(p_tenant_id);$n$);
SELECT _add_staff_roles(t.id) FROM tenants t WHERE EXISTS (SELECT 1 FROM roles r WHERE r.tenant_id = t.id);

-- a manual journal can move any account, so posting one needs the approve right too (admin, accountant, manager)
SELECT _patch_function('rpc_post_journal_voucher(uuid,uuid,uuid)', $a$PERFORM public.require_permission('accounting', 'post');$a$,
  $n$PERFORM public.require_permission('accounting', 'post'); PERFORM public.require_permission('accounting', 'approve');$n$);

-- ─── 2. Drafts only ───────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.is_drafts_only() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT COALESCE(bool_and(r.drafts_only), false) FROM user_roles ur JOIN roles r ON r.id = ur.role_id WHERE ur.user_id = auth.uid()
$$;

/** What a drafts-only user may write. Called for every row, also from inside posting functions, so there is no way round it. */
CREATE OR REPLACE FUNCTION public._require_draft_write(p_table text, p_op text, p_old jsonb, p_new jsonb) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = public AS $$
DECLARE
  k_senior CONSTANT text := 'A CO-1, DO-1, the Manager or an admin does this.';
  v_module text; v_parent text; v_fk text; v_status text; j jsonb;
  k_draft CONSTANT text[] := ARRAY['DRAFT', 'POS_PENDING', 'POS_RECORDED'];
BEGIN
  -- documents: from draft to draft, or a draft that is cancelled
  v_module := CASE
    WHEN p_table IN ('sales_invoices', 'sales_orders', 'sales_quotations', 'farmer_sales', 'credit_notes', 'sale_challans') THEN 'sales'
    WHEN p_table IN ('purchase_invoices', 'purchase_orders', 'memo_purchases', 'purchase_returns') THEN 'purchases'
    WHEN p_table IN ('payment_receipts', 'journal_vouchers') THEN 'accounting'
    WHEN p_table IN ('stock_transfers', 'delivery_challans') THEN 'inventory' END;
  IF v_module IS NOT NULL THEN
    IF NOT has_permission(v_module, 'create') THEN
      RAISE EXCEPTION 'Your role does not make % (%.create)', replace(p_table, '_', ' '), v_module USING ERRCODE = '42501';
    END IF;
    IF (p_old IS NOT NULL AND NOT COALESCE(p_old->>'status', '') = ANY (k_draft))
       OR (p_new IS NOT NULL AND NOT COALESCE(p_new->>'status', '') = ANY (k_draft) AND NOT (p_op = 'UPDATE' AND p_new->>'status' = 'CANCELLED')) THEN
      RAISE EXCEPTION 'Your role makes drafts only: the entry stays a draft until it is checked. %', k_senior USING ERRCODE = '42501';
    END IF;
    RETURN;
  END IF;

  -- their lines: only while the document is a draft
  SELECT v.parent, v.fk INTO v_parent, v_fk FROM (VALUES
    ('sales_invoice_lines', 'sales_invoices', 'invoice_id'), ('sales_order_lines', 'sales_orders', 'so_id'), ('sales_quotation_lines', 'sales_quotations', 'quotation_id'),
    ('credit_note_lines', 'credit_notes', 'credit_note_id'), ('sale_challan_lines', 'sale_challans', 'challan_id'), ('purchase_invoice_lines', 'purchase_invoices', 'invoice_id'),
    ('purchase_order_lines', 'purchase_orders', 'po_id'), ('memo_purchase_lines', 'memo_purchases', 'memo_id'), ('purchase_return_lines', 'purchase_returns', 'return_id'),
    ('journal_voucher_lines', 'journal_vouchers', 'voucher_id'), ('stock_transfer_items', 'stock_transfers', 'transfer_id'), ('delivery_challan_lines', 'delivery_challans', 'challan_id'),
    ('delivery_challan_items', 'delivery_challans', 'challan_id'), ('receipt_allocations', 'payment_receipts', 'receipt_id')) v(line, parent, fk) WHERE v.line = p_table;
  IF v_parent IS NOT NULL THEN
    FOREACH j IN ARRAY ARRAY[p_old, p_new] LOOP
      CONTINUE WHEN j IS NULL;
      v_status := NULL;
      EXECUTE format('SELECT status::text FROM public.%I WHERE id = $1', v_parent) INTO v_status USING (j->>v_fk)::uuid;
      CONTINUE WHEN v_status IS NULL AND p_op = 'DELETE';          -- the draft itself is being deleted
      IF v_status IS NULL OR NOT v_status = ANY (k_draft) THEN
        RAISE EXCEPTION 'Your role makes drafts only: this entry is no longer a draft. %', k_senior USING ERRCODE = '42501';
      END IF;
    END LOOP;
    RETURN;
  END IF;

  -- customers, suppliers, farmers (parties wait for an admin's approval anyway) and what is written along with an entry
  IF p_table IN ('parties', 'farmers', 'farmer_consents', 'farmer_documents', 'party_documents', 'transporters',
                 'document_series', 'party_change_log', 'kyc_access_log', 'sales_order_tasks', 'work_task_logs')
     OR (p_table = 'licences' AND COALESCE(p_new, p_old)->>'is_loa' = 'true') THEN RETURN; END IF;

  RAISE EXCEPTION 'Your role makes drafts only, so you cannot change %. %', replace(p_table, '_', ' '), k_senior USING ERRCODE = '42501';
END $$;

-- the posting functions ask for the post right first: say the same thing there
SELECT _patch_function('require_permission(text,text)', $a$    RAISE EXCEPTION 'You do not have permission to % (%.%)',$a$,
  $n$    IF p_action IN ('post', 'approve') AND public.is_drafts_only() THEN
      RAISE EXCEPTION 'Your role makes drafts only: the entry stays a draft until it is checked. A CO-1, DO-1, the Manager or an admin does this.' USING ERRCODE = '42501';
    END IF;
    RAISE EXCEPTION 'You do not have permission to % (%.%)',$n$);

CREATE OR REPLACE FUNCTION public.trg_readonly_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF auth.uid() IS NOT NULL THEN
    IF NOT public.can_write() THEN
      RAISE EXCEPTION 'Your role is read-only - you cannot change %', replace(TG_TABLE_NAME, '_', ' ') USING ERRCODE = '42501';
    END IF;
    IF public.is_drafts_only() THEN
      PERFORM public._require_draft_write(TG_TABLE_NAME::text, TG_OP, CASE WHEN TG_OP <> 'INSERT' THEN to_jsonb(OLD) END, CASE WHEN TG_OP <> 'DELETE' THEN to_jsonb(NEW) END);
    END IF;
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;

-- ─── 3. Drafts waiting to be checked ──────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_open_drafts()
RETURNS TABLE (entry_type text, id uuid, doc_no text, doc_date date, party text, amount numeric, maker text, maker_role text, junior boolean, created_at timestamptz)
LANGUAGE sql STABLE SET search_path = public AS $$
  WITH org AS (SELECT ur.organisation_id AS id FROM user_roles ur
                WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1),
  d AS (
              SELECT 'sales_invoices' AS t, x.id, x.organisation_id AS o, x.invoice_number::text AS no, x.invoice_date AS dt, x.customer_id AS p, NULL::text AS nm, x.net_receivable::numeric AS amt, x.created_by AS cb, x.created_at AS ca FROM sales_invoices x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'sales_orders', x.id, x.organisation_id, x.order_number, x.order_date, x.customer_id, NULL, x.total_amount, x.created_by, x.created_at FROM sales_orders x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'sales_quotations', x.id, x.organisation_id, x.quotation_number, x.quotation_date, x.customer_id, NULL, x.total_amount, x.created_by, x.created_at FROM sales_quotations x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'farmer_sales', x.id, x.organisation_id, x.sale_number, x.sale_date, NULL, x.farmer_name, x.net_amount, x.created_by, x.created_at FROM farmer_sales x WHERE x.status::text IN ('DRAFT', 'POS_PENDING', 'POS_RECORDED')
    UNION ALL SELECT 'credit_notes', x.id, x.organisation_id, x.credit_note_number, x.credit_note_date, x.customer_id, NULL, x.total_amount, x.created_by, x.created_at FROM credit_notes x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'sale_challans', x.id, x.organisation_id, x.challan_no, x.challan_date, x.party_id, NULL, NULL, x.created_by, x.created_at FROM sale_challans x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'payment_receipts', x.id, x.organisation_id, x.receipt_no, x.receipt_date, x.party_id, NULL, x.amount, x.created_by, x.created_at FROM payment_receipts x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'journal_vouchers', x.id, x.organisation_id, x.voucher_no, x.voucher_date, NULL, NULL, x.total_debit, x.created_by, x.created_at FROM journal_vouchers x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'purchase_invoices', x.id, x.organisation_id, x.invoice_number, x.invoice_date, x.supplier_id, NULL, x.net_payable, x.created_by, x.created_at FROM purchase_invoices x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'purchase_orders', x.id, x.organisation_id, x.po_number, x.po_date, x.supplier_id, NULL, x.total_amount, x.created_by, x.created_at FROM purchase_orders x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'memo_purchases', x.id, x.organisation_id, x.memo_no, x.memo_date, x.supplier_id, NULL, x.total_value, x.created_by, x.created_at FROM memo_purchases x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'purchase_returns', x.id, x.organisation_id, x.return_number, x.return_date, x.supplier_id, NULL, x.total_amount, x.created_by, x.created_at FROM purchase_returns x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'stock_transfers', x.id, x.organisation_id, x.transfer_no, x.transfer_date, NULL, NULL, NULL, x.created_by, x.created_at FROM stock_transfers x WHERE x.status::text = 'DRAFT'
    UNION ALL SELECT 'delivery_challans', x.id, x.organisation_id, x.challan_number, x.challan_date, x.party_id, x.party_name, NULL, x.created_by, x.created_at FROM delivery_challans x WHERE x.status::text = 'DRAFT'
  )
  SELECT d.t, d.id, d.no, d.dt, COALESCE(p.display_name, p.name, d.nm), d.amt, up.full_name, m.role_name, COALESCE(m.junior, false), d.ca
    FROM d LEFT JOIN parties p ON p.id = d.p
    LEFT JOIN user_profiles up ON up.id = d.cb
    LEFT JOIN LATERAL (SELECT (array_agg(r.name ORDER BY ur.created_at))[1] AS role_name, bool_and(r.drafts_only) AS junior
                         FROM user_roles ur JOIN roles r ON r.id = ur.role_id WHERE ur.user_id = d.cb) m ON true
   WHERE d.o = (SELECT id FROM org)
   ORDER BY COALESCE(m.junior, false) DESC, d.ca
$$;
SELECT _patch_function('rpt_daily_checklist()', $a$  UNION ALL SELECT 'CREDIT_HOLDS',$a$, $n$  UNION ALL SELECT 'STAFF_DRAFTS', count(*), min(doc_date) FROM public.rpt_open_drafts() WHERE junior
  UNION ALL SELECT 'CREDIT_HOLDS',$n$);

-- ─── 4. Gaps closed ───────────────────────────────────────────
-- roles / companies: read only for users (a user could rename their own role to SUPER_ADMIN)
DROP POLICY IF EXISTS roles_tenant_isolation ON roles;
DROP POLICY IF EXISTS roles_tenant_read ON roles;
CREATE POLICY roles_tenant_read ON roles FOR SELECT USING (tenant_id = get_tenant_id());
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON roles FROM anon, authenticated;
DROP POLICY IF EXISTS tenant_isolation ON tenants;
DROP POLICY IF EXISTS tenants_own_read ON tenants;
CREATE POLICY tenants_own_read ON tenants FOR SELECT USING (id = get_tenant_id());
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON tenants FROM anon, authenticated;

-- month locks: admins only, in the database as on the screen
DROP POLICY IF EXISTS period_locks_tenant_insert ON period_locks;
DROP POLICY IF EXISTS period_locks_tenant_update ON period_locks;
CREATE POLICY period_locks_tenant_insert ON period_locks FOR INSERT WITH CHECK (tenant_id = get_tenant_id() AND is_tenant_admin());
CREATE POLICY period_locks_tenant_update ON period_locks FOR UPDATE USING (tenant_id = get_tenant_id() AND is_tenant_admin()) WITH CHECK (tenant_id = get_tenant_id() AND is_tenant_admin());

/** Only a Super Admin makes, invites or changes a Super Admin; a role must belong to the user's own company. */
CREATE OR REPLACE FUNCTION public.trg_super_admin_guard() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE v_super boolean := false;
BEGIN
  IF auth.uid() IS NOT NULL THEN
    IF TG_TABLE_NAME = 'user_roles' THEN
      IF TG_OP <> 'DELETE' AND NOT EXISTS (SELECT 1 FROM roles WHERE id = NEW.role_id AND tenant_id = NEW.tenant_id) THEN
        RAISE EXCEPTION 'This role does not belong to the company' USING ERRCODE = '42501';
      END IF;
      SELECT EXISTS (SELECT 1 FROM roles WHERE name = 'SUPER_ADMIN'
                       AND id IN (CASE WHEN TG_OP <> 'INSERT' THEN OLD.role_id END, CASE WHEN TG_OP <> 'DELETE' THEN NEW.role_id END)) INTO v_super;
    ELSE
      v_super := NEW.role_name = 'SUPER_ADMIN' AND NEW.status::text = 'PENDING';       -- revoking one is allowed
    END IF;
    IF v_super AND NOT has_any_role(ARRAY['SUPER_ADMIN']) THEN
      RAISE EXCEPTION 'Only a Super Admin can give or change the Super Admin role' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN CASE WHEN TG_OP = 'DELETE' THEN OLD ELSE NEW END;
END $$;
DROP TRIGGER IF EXISTS b_super_admin_guard ON user_roles;
CREATE TRIGGER b_super_admin_guard BEFORE INSERT OR UPDATE OR DELETE ON user_roles FOR EACH ROW EXECUTE FUNCTION trg_super_admin_guard();
DROP TRIGGER IF EXISTS b_super_admin_guard ON user_invitations;
CREATE TRIGGER b_super_admin_guard BEFORE INSERT OR UPDATE ON user_invitations FOR EACH ROW EXECUTE FUNCTION trg_super_admin_guard();

DROP FUNCTION public._patch_function(regprocedure, text, text);

DO $$ DECLARE f text; BEGIN
  -- setting up a company is done with the service key or in the SQL editor, never by a signed-in user
  FOREACH f IN ARRAY ARRAY['onboard_tenant(uuid,text)', 'onboard_tenant_base(uuid,text)', 'apply_default_permission_extras(uuid)', 'seed_standard_uom(uuid)', '_add_staff_roles(uuid)'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon, authenticated';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || f || ' TO service_role';
  END LOOP;
  FOREACH f IN ARRAY ARRAY['is_drafts_only()', '_require_draft_write(text,text,jsonb,jsonb)', 'rpt_open_drafts()'] LOOP
    EXECUTE 'REVOKE ALL ON FUNCTION public.' || f || ' FROM PUBLIC, anon';
    EXECUTE 'GRANT EXECUTE ON FUNCTION public.' || f || ' TO authenticated, service_role';
  END LOOP;
END $$;

SELECT attach_readonly_guard();
SELECT attach_audit_log() AS tables_recorded;
NOTIFY pgrst, 'reload schema';
SELECT name, count(DISTINCT rp.permission_id) AS permissions, drafts_only FROM roles r LEFT JOIN role_permissions rp ON rp.role_id = r.id
 WHERE name IN ('MANAGER', 'CO_1', 'DO_1', 'CO_2', 'DO_2') GROUP BY r.tenant_id, name, drafts_only ORDER BY 1;
