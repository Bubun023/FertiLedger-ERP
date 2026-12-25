-- ============================================================
-- 075  Daily work: MFMS receipt, order carry-over, recurring tasks, sales export, morning checklist
-- ------------------------------------------------------------
-- From the client's workflow (paper order -> MFMS entry -> daily billing report) and their task calendar:
--  1. MFMS receipt / dispatch acknowledgement id on fertilizer invoices to dealers (delivery proof on the portal):
--     set_invoice_mfms_receipt, only after the DD number is on the invoice; a change needs a reason and is kept.
--     vw_mfms_pending = every fertilizer invoice still waiting: stage DD, then stage RECEIPT (dealers only).
--  2. An order is to be invoiced within 1 day. Later than that it is overdue until carry_over_sales_order gives it a
--     new date with a remark (each carry-over is kept). vw_orders_due.
--  3. work_tasks (daily / weekly / monthly / quarterly / once) + work_task_logs (one tick per period).
--     rpt_work_tasks lists the current period and the recent periods that were missed.
--  4. rpt_sales_export: line-wise sales for the tax admin; totals equal vw_gst_sales_register (tested).
--  5. rpt_daily_checklist: what is waiting this morning.
-- Dates are Indian dates (the database clock is UTC).
-- ============================================================

CREATE OR REPLACE FUNCTION public.ist_today() RETURNS date LANGUAGE sql STABLE AS $$
  SELECT (now() AT TIME ZONE 'Asia/Kolkata')::date $$;
GRANT EXECUTE ON FUNCTION public.ist_today() TO authenticated;

-- ─── 1. MFMS receipt ──────────────────────────────────────────
ALTER TABLE public.sales_invoices
  ADD COLUMN IF NOT EXISTS mfms_receipt_ref     text,
  ADD COLUMN IF NOT EXISTS mfms_receipt_date    date,
  ADD COLUMN IF NOT EXISTS mfms_receipt_by      uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS mfms_receipt_history jsonb NOT NULL DEFAULT '[]'::jsonb;
CREATE UNIQUE INDEX IF NOT EXISTS uq_si_mfms_receipt
  ON public.sales_invoices (tenant_id, organisation_id, upper(mfms_receipt_ref)) WHERE mfms_receipt_ref IS NOT NULL;

CREATE OR REPLACE FUNCTION public.set_invoice_mfms_receipt(p_invoice uuid, p_ref text, p_date date, p_reason text DEFAULT NULL)
RETURNS sales_invoices LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  inv   sales_invoices%ROWTYPE;
  v_ref text := upper(btrim(COALESCE(p_ref, '')));
BEGIN
  PERFORM public.require_permission('sales', 'create');
  SELECT * INTO inv FROM sales_invoices
   WHERE id = p_invoice AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Invoice not found'; END IF;
  IF inv.status::text <> 'POSTED' THEN RAISE EXCEPTION 'Post invoice % before recording its MFMS receipt', inv.invoice_number; END IF;
  IF inv.mfms_dd_number IS NULL THEN
    RAISE EXCEPTION 'Record the MFMS DD number of invoice % first', inv.invoice_number;
  END IF;
  IF v_ref !~ '^[A-Z0-9][A-Z0-9/-]{3,29}$' THEN
    RAISE EXCEPTION 'MFMS receipt id: 4-30 letters / digits (/ and - allowed)';
  END IF;
  IF p_date IS NULL OR p_date < inv.invoice_date OR p_date > public.ist_today() THEN
    RAISE EXCEPTION 'The receipt date must be between the invoice date (%) and today', to_char(inv.invoice_date, 'DD-MM-YYYY');
  END IF;
  IF inv.mfms_receipt_ref IS NOT NULL THEN
    IF inv.mfms_receipt_ref = v_ref AND inv.mfms_receipt_date = p_date THEN RETURN inv; END IF;
    IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN
      RAISE EXCEPTION 'Invoice % already has MFMS receipt %: give the reason for changing it', inv.invoice_number, inv.mfms_receipt_ref;
    END IF;
  END IF;
  UPDATE sales_invoices SET
    mfms_receipt_history = mfms_receipt_history || CASE WHEN inv.mfms_receipt_ref IS NULL THEN '[]'::jsonb ELSE
      jsonb_build_array(jsonb_build_object('old', inv.mfms_receipt_ref, 'old_date', inv.mfms_receipt_date, 'new', v_ref,
                                           'reason', btrim(p_reason), 'by', auth.uid(), 'at', now())) END,
    mfms_receipt_ref = v_ref, mfms_receipt_date = p_date, mfms_receipt_by = auth.uid()
   WHERE id = p_invoice RETURNING * INTO inv;
  RETURN inv;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'MFMS receipt % is already on another invoice', v_ref;
END $$;

-- a dealer (LOA holder / wholesaler / retailer) acknowledges receipt on MFMS; other buyers do not
CREATE OR REPLACE VIEW public.vw_mfms_pending WITH (security_invoker = true) AS
SELECT si.id, si.tenant_id, si.organisation_id, si.invoice_number, si.invoice_date, so.order_number,
       si.customer_id, COALESCE(pa.display_name, pa.name, si.customer_name) AS customer_name, pa.mfms_id,
       si.net_receivable, f.qty AS fertilizer_qty, f.products,
       si.mfms_dd_number,
       CASE WHEN si.mfms_dd_number IS NULL THEN 'DD' ELSE 'RECEIPT' END AS stage,
       (public.ist_today() - si.invoice_date) AS days_pending
  FROM sales_invoices si
  JOIN LATERAL (SELECT SUM(l.qty) AS qty, string_agg(DISTINCT p.name, ', ') AS products
                  FROM sales_invoice_lines l JOIN products p ON p.id = l.product_id
                 WHERE l.invoice_id = si.id AND p.category::text = 'FERTILIZER') f ON f.qty IS NOT NULL
  LEFT JOIN parties pa ON pa.id = si.customer_id
  LEFT JOIN sales_orders so ON so.id = si.so_id
 WHERE si.status::text = 'POSTED' AND NOT COALESCE(si.is_counter_memo, false)
   AND (si.mfms_dd_number IS NULL
        OR (si.mfms_receipt_ref IS NULL
            AND (COALESCE(pa.loa_applicable, false) OR pa.fert_authorization::text IN ('WHOLESALER', 'RETAILER'))));
GRANT SELECT ON public.vw_mfms_pending TO authenticated;

-- ─── 2. order deadline and carry-over ─────────────────────────
CREATE TABLE IF NOT EXISTS public.sales_order_carryovers (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  so_id           uuid NOT NULL REFERENCES public.sales_orders(id) ON DELETE CASCADE,
  carried_to      date NOT NULL,
  remark          text NOT NULL,
  created_by      uuid,
  created_at      timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_so_carryovers ON public.sales_order_carryovers (so_id, created_at DESC);

CREATE OR REPLACE FUNCTION public.carry_over_sales_order(p_so uuid, p_to date, p_remark text)
RETURNS sales_order_carryovers LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  so sales_orders%ROWTYPE;
  c  sales_order_carryovers%ROWTYPE;
BEGIN
  PERFORM public.require_permission('sales', 'create');
  SELECT * INTO so FROM sales_orders
   WHERE id = p_so AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF so.status::text NOT IN ('DRAFT', 'CONFIRMED', 'PARTIALLY_INVOICED') THEN
    RAISE EXCEPTION 'Order % is % - nothing to carry over', so.order_number, so.status;
  END IF;
  IF p_to IS NULL OR p_to < public.ist_today() OR p_to > public.ist_today() + 30 THEN
    RAISE EXCEPTION 'Carry the order over to a date from today up to 30 days ahead';
  END IF;
  IF length(btrim(COALESCE(p_remark, ''))) < 5 THEN RAISE EXCEPTION 'Write why the order is carried over (a remark is required)'; END IF;
  INSERT INTO sales_order_carryovers (tenant_id, organisation_id, so_id, carried_to, remark, created_by)
  VALUES (so.tenant_id, so.organisation_id, p_so, p_to, btrim(p_remark), auth.uid()) RETURNING * INTO c;
  RETURN c;
END $$;

CREATE OR REPLACE VIEW public.vw_orders_due WITH (security_invoker = true) AS
SELECT so.id, so.tenant_id, so.organisation_id, so.order_number, so.order_date, so.status::text AS status,
       so.customer_id, COALESCE(pa.display_name, pa.name, so.customer_name) AS customer_name, so.total_amount,
       d.due_date, GREATEST(public.ist_today() - d.due_date, 0) AS days_overdue,
       COALESCE(n.times, 0) AS carried_times, lc.remark AS last_remark
  FROM sales_orders so
  LEFT JOIN parties pa ON pa.id = so.customer_id
  LEFT JOIN LATERAL (SELECT c.carried_to, c.remark FROM sales_order_carryovers c
                      WHERE c.so_id = so.id ORDER BY c.created_at DESC, c.id LIMIT 1) lc ON true
  LEFT JOIN LATERAL (SELECT count(*) AS times FROM sales_order_carryovers c WHERE c.so_id = so.id) n ON true
  CROSS JOIN LATERAL (SELECT COALESCE(lc.carried_to, so.order_date + 1) AS due_date) d
 WHERE so.is_active AND so.status::text IN ('DRAFT', 'CONFIRMED', 'PARTIALLY_INVOICED');
GRANT SELECT ON public.vw_orders_due TO authenticated;

-- ─── 3. recurring tasks ───────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.work_tasks (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  name            text NOT NULL CHECK (length(btrim(name)) BETWEEN 3 AND 100),
  description     text,
  recurrence      text NOT NULL CHECK (recurrence IN ('DAILY', 'WEEKLY', 'MONTHLY', 'QUARTERLY', 'ONCE')),
  start_date      date NOT NULL,
  assigned_to     uuid REFERENCES auth.users(id),
  priority        text NOT NULL DEFAULT 'MEDIUM' CHECK (priority IN ('CRITICAL', 'HIGH', 'MEDIUM', 'LOW')),
  tag             text NOT NULL DEFAULT 'OTHER' CHECK (tag IN ('INVENTORY', 'COMPLIANCE', 'FINANCIAL', 'SALES', 'OTHER')),
  is_active       boolean NOT NULL DEFAULT true,
  created_by      uuid,
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_work_task_name ON public.work_tasks (organisation_id, upper(btrim(name)));

CREATE TABLE IF NOT EXISTS public.work_task_logs (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  task_id         uuid NOT NULL REFERENCES public.work_tasks(id) ON DELETE CASCADE,
  period_start    date NOT NULL,
  note            text,
  done_by         uuid NOT NULL,
  done_at         timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT work_task_logs_once UNIQUE (task_id, period_start)
);

DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['sales_order_carryovers', 'work_tasks', 'work_task_logs'] LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('REVOKE ALL ON public.%I FROM anon, authenticated', t);
    EXECUTE format('GRANT SELECT ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', t || '_tenant_read', t);
    EXECUTE format('CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id())', t || '_tenant_read', t);
  END LOOP;
END $$;

-- first day of the period a date falls in (weeks start on Monday)
CREATE OR REPLACE FUNCTION public._task_period_start(p_recurrence text, p_start date, p_day date)
RETURNS date LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_recurrence WHEN 'DAILY' THEN p_day
                           WHEN 'WEEKLY' THEN date_trunc('week', p_day)::date
                           WHEN 'MONTHLY' THEN date_trunc('month', p_day)::date
                           WHEN 'QUARTERLY' THEN date_trunc('quarter', p_day)::date
                           ELSE p_start END $$;
CREATE OR REPLACE FUNCTION public._task_period_end(p_recurrence text, p_period date)
RETURNS date LANGUAGE sql IMMUTABLE AS $$
  SELECT CASE p_recurrence WHEN 'WEEKLY' THEN p_period + 6
                           WHEN 'MONTHLY' THEN (p_period + interval '1 month')::date - 1
                           WHEN 'QUARTERLY' THEN (p_period + interval '3 months')::date - 1
                           ELSE p_period END $$;

CREATE OR REPLACE FUNCTION public.save_work_task(p_id uuid, p_name text, p_description text, p_recurrence text, p_start date,
                                                 p_assigned_to uuid, p_priority text, p_tag text, p_active boolean DEFAULT true)
RETURNS work_tasks LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org uuid := public._my_org();
  t     work_tasks%ROWTYPE;
BEGIN
  IF v_org IS NULL OR NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'Only a Super Admin or Branch Admin can change the task list' USING ERRCODE = '42501';
  END IF;
  IF length(btrim(COALESCE(p_name, ''))) < 3 THEN RAISE EXCEPTION 'Give the task a name'; END IF;
  IF p_start IS NULL THEN RAISE EXCEPTION 'Give the task a start date'; END IF;
  IF p_assigned_to IS NOT NULL AND NOT EXISTS (SELECT 1 FROM user_roles WHERE user_id = p_assigned_to AND organisation_id = v_org) THEN
    RAISE EXCEPTION 'That user does not belong to this company';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO work_tasks (tenant_id, organisation_id, name, description, recurrence, start_date, assigned_to, priority, tag, is_active, created_by)
    VALUES (public.get_tenant_id(), v_org, btrim(p_name), NULLIF(btrim(p_description), ''), p_recurrence, p_start, p_assigned_to,
            p_priority, p_tag, COALESCE(p_active, true), auth.uid()) RETURNING * INTO t;
  ELSE
    SELECT * INTO t FROM work_tasks WHERE id = p_id AND organisation_id = v_org FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
    IF (t.recurrence <> p_recurrence OR (p_recurrence = 'ONCE' AND t.start_date <> p_start))
       AND EXISTS (SELECT 1 FROM work_task_logs WHERE task_id = p_id) THEN
      RAISE EXCEPTION 'This task has already been ticked: switch it off and add a new one to change how often it repeats';
    END IF;
    UPDATE work_tasks SET name = btrim(p_name), description = NULLIF(btrim(p_description), ''), recurrence = p_recurrence,
           start_date = p_start, assigned_to = p_assigned_to, priority = p_priority, tag = p_tag,
           is_active = COALESCE(p_active, true), updated_at = now()
     WHERE id = p_id RETURNING * INTO t;
  END IF;
  RETURN t;
EXCEPTION WHEN unique_violation THEN
  RAISE EXCEPTION 'A task named "%" already exists', btrim(p_name);
END $$;

-- tick (p_done) or untick one period of a task: anyone who may write; an assigned task only by that person or an admin
CREATE OR REPLACE FUNCTION public.set_work_task_done(p_task uuid, p_period date, p_done boolean, p_note text DEFAULT NULL)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  t       work_tasks%ROWTYPE;
  v_admin boolean := public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']);
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not signed in'; END IF;
  SELECT * INTO t FROM work_tasks WHERE id = p_task AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org();
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF t.assigned_to IS NOT NULL AND t.assigned_to <> auth.uid() AND NOT v_admin THEN
    RAISE EXCEPTION 'This task is assigned to someone else' USING ERRCODE = '42501';
  END IF;
  IF p_period IS NULL OR p_period <> public._task_period_start(t.recurrence, t.start_date, p_period)
     OR (t.recurrence <> 'ONCE' AND p_period > public.ist_today())
     OR public._task_period_end(t.recurrence, p_period) < t.start_date THEN
    RAISE EXCEPTION 'That is not a period of this task';
  END IF;
  IF p_done THEN
    INSERT INTO work_task_logs (tenant_id, organisation_id, task_id, period_start, note, done_by)
    VALUES (t.tenant_id, t.organisation_id, t.id, p_period, NULLIF(btrim(p_note), ''), auth.uid())
    ON CONFLICT (task_id, period_start) DO NOTHING;
  ELSE
    DELETE FROM work_task_logs WHERE task_id = t.id AND period_start = p_period AND (done_by = auth.uid() OR v_admin);
    IF NOT FOUND THEN RAISE EXCEPTION 'Only the person who ticked this task, or an admin, can untick it'; END IF;
  END IF;
END $$;

-- current period of every active task, and the missed ones of the last 7 days / 5 weeks / 3 months / 2 quarters
CREATE OR REPLACE FUNCTION public.rpt_work_tasks()
RETURNS TABLE (task_id uuid, name text, description text, recurrence text, priority text, tag text, assigned_to uuid, assigned_name text,
               period_start date, period_end date, status text, done_by_name text, done_at timestamptz, note text)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  WITH t AS (
    SELECT w.*, public.ist_today() AS today,
           public.ist_today() - CASE w.recurrence WHEN 'DAILY' THEN 7 WHEN 'WEEKLY' THEN 35 WHEN 'MONTHLY' THEN 92 ELSE 184 END AS back
      FROM work_tasks w
     WHERE w.is_active AND w.tenant_id = public.get_tenant_id() AND w.organisation_id = public._my_org()
  ), p AS (
    SELECT DISTINCT t.id, public._task_period_start(t.recurrence, t.start_date, d::date) AS ps
      FROM t CROSS JOIN LATERAL generate_series(GREATEST(t.start_date, t.back)::timestamp, t.today::timestamp, interval '1 day') d
     WHERE t.recurrence <> 'ONCE'
    UNION
    SELECT t.id, t.start_date FROM t WHERE t.recurrence = 'ONCE'
  )
  SELECT t.id, t.name, t.description, t.recurrence, t.priority, t.tag, t.assigned_to, ua.full_name,
         p.ps, e.pe,
         CASE WHEN l.id IS NOT NULL THEN 'DONE' WHEN e.pe < t.today THEN 'OVERDUE' ELSE 'OPEN' END,
         ud.full_name, l.done_at, l.note
    FROM p JOIN t ON t.id = p.id
    CROSS JOIN LATERAL (SELECT public._task_period_end(t.recurrence, p.ps) AS pe) e
    LEFT JOIN work_task_logs l ON l.task_id = t.id AND l.period_start = p.ps
    LEFT JOIN user_profiles ua ON ua.id = t.assigned_to
    LEFT JOIN user_profiles ud ON ud.id = l.done_by
   WHERE l.id IS NULL OR e.pe >= t.today OR (l.done_at AT TIME ZONE 'Asia/Kolkata')::date = t.today
   ORDER BY (l.id IS NOT NULL), e.pe, CASE t.priority WHEN 'CRITICAL' THEN 1 WHEN 'HIGH' THEN 2 WHEN 'MEDIUM' THEN 3 ELSE 4 END, t.name
$$;

-- ─── 4. line-wise sales export ────────────────────────────────
-- doc_total is on the first line of each document only, so the column can be added up.
CREATE OR REPLACE FUNCTION public.rpt_sales_export(p_from date, p_to date)
RETURNS TABLE (doc_date date, doc_type text, doc_number text, original_number text, order_number text, party text, gstin text, mfms_id text,
               product text, category text, hsn_code text, qty numeric, unit text, rate numeric, taxable numeric, gst_rate numeric,
               cgst numeric, sgst numeric, igst numeric, cess numeric, line_total numeric, doc_total numeric,
               mfms_dd_number text, mfms_receipt_ref text, eway_bill text)
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH org AS (SELECT ur.organisation_id AS id FROM user_roles ur
                WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1),
  x AS (
    SELECT si.invoice_date AS d, CASE WHEN si.is_counter_memo THEN 'COUNTER_MEMO' ELSE 'INVOICE' END AS ty, si.invoice_number AS num,
           NULL::text AS orig, so.order_number AS so_no, COALESCE(pa.display_name, pa.name, si.customer_name) AS pty,
           NULLIF(btrim(si.customer_gstin), '') AS gst, pa.mfms_id AS mid,
           p.name AS prod, p.category::text AS cat, l.hsn_code AS hsn, l.qty AS q, l.unit_of_measure AS u, l.unit_price AS r,
           l.taxable_amount AS tax, l.gst_rate AS gr, l.cgst_amount AS c, l.sgst_amount AS s, l.igst_amount AS i, l.cess_amount AS ce,
           l.line_total AS lt,
           CASE WHEN row_number() OVER (PARTITION BY si.id ORDER BY l.line_no, l.id) = 1 THEN si.net_receivable END AS dt,
           si.mfms_dd_number AS dd, si.mfms_receipt_ref AS rc, si.eway_bill_number AS ew, l.line_no::int AS ln
      FROM sales_invoices si
      JOIN sales_invoice_lines l ON l.invoice_id = si.id
      JOIN products p ON p.id = l.product_id
      LEFT JOIN parties pa ON pa.id = si.customer_id
      LEFT JOIN sales_orders so ON so.id = si.so_id
     WHERE si.organisation_id = (SELECT id FROM org) AND si.status::text = 'POSTED' AND si.invoice_date BETWEEN p_from AND p_to
    UNION ALL
    -- credit notes are negative; a value-only note has no product line
    SELECT cn.credit_note_date, 'CREDIT_NOTE', cn.credit_note_number, oi.invoice_number, NULL,
           COALESCE(pa.display_name, pa.name, cn.customer_name, oi.customer_name),
           COALESCE(NULLIF(btrim(cn.customer_gstin), ''), NULLIF(btrim(oi.customer_gstin), '')), pa.mfms_id,
           p.name, p.category::text, l.hsn_code, CASE WHEN cn.goods_returned THEN -l.return_qty END, l.unit_of_measure, l.unit_price,
           -COALESCE(l.taxable_amount, cn.taxable_amount), l.gst_rate, -COALESCE(l.cgst_amount, cn.cgst_amount),
           -COALESCE(l.sgst_amount, cn.sgst_amount), -COALESCE(l.igst_amount, cn.igst_amount), 0,
           -COALESCE(l.line_total, cn.total_amount),
           CASE WHEN row_number() OVER (PARTITION BY cn.id ORDER BY l.id) = 1 THEN -cn.total_amount END,
           NULL, NULL, NULL, 1
      FROM credit_notes cn
      LEFT JOIN credit_note_lines l ON l.credit_note_id = cn.id
      LEFT JOIN products p ON p.id = l.product_id
      LEFT JOIN sales_invoices oi ON oi.id = cn.original_invoice_id
      LEFT JOIN parties pa ON pa.id = cn.customer_id
     WHERE cn.organisation_id = (SELECT id FROM org) AND cn.status::text = 'POSTED' AND cn.credit_note_date BETWEEN p_from AND p_to
    UNION ALL
    -- farmer sales and their cancellations, as the GST register books them
    SELECT g.invoice_date, g.doc_type, g.invoice_number, g.original_invoice_number, NULL, g.customer_name, NULL, NULL,
           p.name, p.category::text, fs.hsn_code, sign(g.sg) * fs.qty_sold, fs.unit_of_measure, fs.farmer_price_per_unit,
           g.taxable_amount, fs.gst_rate, g.cgst_amount, g.sgst_amount, g.igst_amount, g.cess_amount,
           g.taxable_amount + g.total_gst_amount, g.net_receivable, NULL, NULL, NULL, 1
      FROM (SELECT v.*, CASE WHEN v.doc_type = 'FARMER_SALE_CANCEL' THEN -1 ELSE 1 END AS sg FROM vw_gst_sales_register v
             WHERE v.doc_type IN ('FARMER_SALE', 'FARMER_SALE_CANCEL')) g
      JOIN farmer_sales fs ON fs.id = g.id
      JOIN products p ON p.id = fs.product_id
     WHERE g.organisation_id = (SELECT id FROM org) AND g.invoice_date BETWEEN p_from AND p_to
  )
  SELECT d, ty, num, orig, so_no, pty, gst, mid, prod, cat, hsn, q, u, r, tax, gr, c, s, i, ce, lt, dt, dd, rc, ew
    FROM x ORDER BY d, ty, num, ln
$$;

-- ─── 5. morning checklist ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_daily_checklist()
RETURNS TABLE (item text, pending bigint, oldest date) LANGUAGE sql STABLE SECURITY INVOKER SET search_path = public AS $$
  WITH org AS (SELECT ur.organisation_id AS id FROM user_roles ur
                WHERE ur.user_id = auth.uid() AND ur.organisation_id IS NOT NULL ORDER BY ur.created_at LIMIT 1)
  SELECT 'ORDERS_OVERDUE', count(*), min(due_date) FROM vw_orders_due WHERE organisation_id = (SELECT id FROM org) AND days_overdue > 0
  UNION ALL SELECT 'MFMS_DD', count(*), min(invoice_date) FROM vw_mfms_pending WHERE organisation_id = (SELECT id FROM org) AND stage = 'DD'
  UNION ALL SELECT 'MFMS_RECEIPT', count(*), min(invoice_date) FROM vw_mfms_pending WHERE organisation_id = (SELECT id FROM org) AND stage = 'RECEIPT'
  UNION ALL SELECT 'DRAFT_SALES', count(*), min(invoice_date) FROM sales_invoices
             WHERE organisation_id = (SELECT id FROM org) AND status::text = 'DRAFT' AND invoice_date < public.ist_today()
  UNION ALL SELECT 'DRAFT_FARMER_SALES', count(*), min(sale_date) FROM farmer_sales
             WHERE organisation_id = (SELECT id FROM org) AND status::text = 'DRAFT' AND sale_date < public.ist_today()
  UNION ALL SELECT 'DRAFT_PURCHASES', count(*), min(invoice_date) FROM purchase_invoices
             WHERE organisation_id = (SELECT id FROM org) AND status::text = 'DRAFT' AND invoice_date < public.ist_today()
  UNION ALL SELECT 'DRAFT_RECEIPTS', count(*), min(receipt_date) FROM payment_receipts
             WHERE organisation_id = (SELECT id FROM org) AND status::text = 'DRAFT' AND receipt_date < public.ist_today()
  UNION ALL SELECT 'BANK_UNMATCHED', count(*), min(txn_date) FROM bank_statement_lines
             WHERE organisation_id = (SELECT id FROM org) AND recon_status::text = 'UNMATCHED'
  UNION ALL SELECT 'IN_TRANSIT', count(*), min(transfer_date) FROM stock_transfers
             WHERE organisation_id = (SELECT id FROM org) AND status::text = 'IN_TRANSIT'
  UNION ALL SELECT 'MEMO_UNBILLED', count(DISTINCT memo_id), min(memo_date) FROM vw_memo_pending
             WHERE organisation_id = (SELECT id FROM org) AND age_days > 30
  UNION ALL SELECT 'LOA_EXPIRED', count(*), min(l.valid_to) FROM licences l JOIN parties p ON p.id = l.party_id
             WHERE l.is_loa AND l.is_active AND p.is_active AND l.valid_to < public.ist_today()
  UNION ALL SELECT 'LOA_EXPIRING', count(*), min(l.valid_to) FROM licences l JOIN parties p ON p.id = l.party_id
             WHERE l.is_loa AND l.is_active AND p.is_active
               AND l.valid_to BETWEEN public.ist_today() AND public.ist_today() + 30
$$;

REVOKE ALL ON FUNCTION
  public.set_invoice_mfms_receipt(uuid, text, date, text), public.carry_over_sales_order(uuid, date, text),
  public.save_work_task(uuid, text, text, text, date, uuid, text, text, boolean),
  public.set_work_task_done(uuid, date, boolean, text), public.rpt_work_tasks(),
  public.rpt_sales_export(date, date), public.rpt_daily_checklist()
FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION
  public.set_invoice_mfms_receipt(uuid, text, date, text), public.carry_over_sales_order(uuid, date, text),
  public.save_work_task(uuid, text, text, text, date, uuid, text, text, boolean),
  public.set_work_task_done(uuid, date, boolean, text), public.rpt_work_tasks(),
  public.rpt_sales_export(date, date), public.rpt_daily_checklist()
TO authenticated;

SELECT public.attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
