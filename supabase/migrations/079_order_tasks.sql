-- ============================================================
-- Migration 079: tasks linked to a sales order ("collect the payment", "arrange a vehicle")
--
-- 1. sales_order_tasks: written only by save_order_task / set_order_task_status. Any user who may write can add a task to an
--    order that is not cancelled, give it a due date and a person. A task given to a person is closed by that person, by
--    whoever added it, or by an admin; a task given to nobody can be closed by anyone.
-- 2. A cancelled order cancels its open tasks. Invoicing or closing an order does not: collecting money or delivering
--    the goods comes after the invoice.
-- 3. rpt_order_tasks(order): with an order = all its tasks; without = open tasks and those closed today.
-- 4. list_company_people(): names for the "assigned to" list (users cannot read each other's profiles).
-- 5. Morning checklist line ORDER_TASKS: open tasks due today or earlier.
-- ============================================================

CREATE TABLE IF NOT EXISTS public.sales_order_tasks (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  organisation_id uuid NOT NULL REFERENCES public.organisations(id),
  so_id           uuid NOT NULL REFERENCES public.sales_orders(id) ON DELETE CASCADE,
  title           text NOT NULL CHECK (length(btrim(title)) BETWEEN 3 AND 150),
  due_date        date NOT NULL,
  assigned_to     uuid REFERENCES auth.users(id),
  status          text NOT NULL DEFAULT 'OPEN' CHECK (status IN ('OPEN', 'DONE', 'CANCELLED')),
  note            text,                          -- what was done, or why it was dropped
  closed_by       uuid REFERENCES auth.users(id),
  closed_at       timestamptz,
  created_by      uuid REFERENCES auth.users(id),
  created_at      timestamptz NOT NULL DEFAULT now(),
  updated_at      timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT sales_order_tasks_closed CHECK ((status = 'OPEN') = (closed_at IS NULL))
);
CREATE INDEX IF NOT EXISTS idx_so_tasks_order ON public.sales_order_tasks (so_id);
CREATE INDEX IF NOT EXISTS idx_so_tasks_open ON public.sales_order_tasks (organisation_id, due_date) WHERE status = 'OPEN';
ALTER TABLE public.sales_order_tasks ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.sales_order_tasks FROM anon, authenticated;
GRANT SELECT ON public.sales_order_tasks TO authenticated;
DROP POLICY IF EXISTS sot_tenant_read ON public.sales_order_tasks;
CREATE POLICY sot_tenant_read ON public.sales_order_tasks FOR SELECT TO authenticated USING (tenant_id = public.get_tenant_id());

-- ─── 1. add or change a task ──────────────────────────────────
CREATE OR REPLACE FUNCTION public.save_order_task(p_id uuid, p_so uuid, p_title text, p_due date, p_assigned_to uuid DEFAULT NULL)
RETURNS sales_order_tasks LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  v_org uuid := public._my_org();
  so    sales_orders%ROWTYPE;
  t     sales_order_tasks%ROWTYPE;
BEGIN
  IF v_org IS NULL OR NOT public.can_write() THEN
    RAISE EXCEPTION 'Your role is read-only - you cannot change order tasks' USING ERRCODE = '42501';
  END IF;
  IF p_id IS NOT NULL THEN
    SELECT * INTO t FROM sales_order_tasks WHERE id = p_id AND organisation_id = v_org AND tenant_id = public.get_tenant_id() FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
    IF t.status <> 'OPEN' THEN RAISE EXCEPTION 'This task is closed: open it again before changing it'; END IF;
    IF t.created_by IS DISTINCT FROM auth.uid() AND t.assigned_to IS DISTINCT FROM auth.uid()
       AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
      RAISE EXCEPTION 'Only the person who added this task, the person it is given to, or an admin can change it' USING ERRCODE = '42501';
    END IF;
  END IF;
  SELECT * INTO so FROM sales_orders
   WHERE id = COALESCE(t.so_id, p_so) AND tenant_id = public.get_tenant_id() AND organisation_id = v_org FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Order not found'; END IF;
  IF so.status::text = 'CANCELLED' THEN RAISE EXCEPTION 'Order % is cancelled - no task can be added', so.order_number; END IF;
  IF length(btrim(COALESCE(p_title, ''))) NOT BETWEEN 3 AND 150 THEN RAISE EXCEPTION 'Write what has to be done (3 to 150 letters)'; END IF;
  IF p_due IS NULL THEN RAISE EXCEPTION 'Give the task a due date'; END IF;
  IF p_due < public.ist_today() AND p_due IS DISTINCT FROM t.due_date THEN RAISE EXCEPTION 'The due date cannot be in the past'; END IF;
  IF p_assigned_to IS NOT NULL AND p_assigned_to IS DISTINCT FROM t.assigned_to AND NOT EXISTS (
       SELECT 1 FROM user_roles ur JOIN user_profiles up ON up.id = ur.user_id AND up.is_active
        WHERE ur.user_id = p_assigned_to AND ur.organisation_id = v_org) THEN
    RAISE EXCEPTION 'That user does not belong to this company';
  END IF;
  IF p_id IS NULL THEN
    INSERT INTO sales_order_tasks (tenant_id, organisation_id, so_id, title, due_date, assigned_to, created_by)
    VALUES (so.tenant_id, so.organisation_id, so.id, btrim(p_title), p_due, p_assigned_to, auth.uid()) RETURNING * INTO t;
  ELSE
    UPDATE sales_order_tasks SET title = btrim(p_title), due_date = p_due, assigned_to = p_assigned_to, updated_at = now()
     WHERE id = p_id RETURNING * INTO t;
  END IF;
  RETURN t;
END $$;

-- ─── 2. done / dropped / open again ───────────────────────────
CREATE OR REPLACE FUNCTION public.set_order_task_status(p_id uuid, p_status text, p_note text DEFAULT NULL)
RETURNS sales_order_tasks LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE
  t       sales_order_tasks%ROWTYPE;
  v_note  text := NULLIF(btrim(p_note), '');
BEGIN
  IF auth.uid() IS NULL OR NOT public.can_write() THEN
    RAISE EXCEPTION 'Your role is read-only - you cannot change order tasks' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO t FROM sales_order_tasks
   WHERE id = p_id AND tenant_id = public.get_tenant_id() AND organisation_id = public._my_org() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Task not found'; END IF;
  IF p_status IS NULL OR p_status NOT IN ('OPEN', 'DONE', 'CANCELLED') THEN RAISE EXCEPTION 'Unknown task status'; END IF;
  IF t.status = p_status THEN RETURN t; END IF;
  IF t.assigned_to IS NOT NULL AND auth.uid() IS DISTINCT FROM t.assigned_to AND auth.uid() IS DISTINCT FROM t.created_by
     AND NOT public.has_any_role(ARRAY['SUPER_ADMIN', 'BRANCH_ADMIN']) THEN
    RAISE EXCEPTION 'This task is given to someone else' USING ERRCODE = '42501';
  END IF;
  IF p_status = 'CANCELLED' AND length(COALESCE(v_note, '')) < 5 THEN RAISE EXCEPTION 'Write why the task is not needed (at least 5 letters)'; END IF;
  IF p_status = 'OPEN' AND EXISTS (SELECT 1 FROM sales_orders WHERE id = t.so_id AND status::text = 'CANCELLED') THEN
    RAISE EXCEPTION 'The order is cancelled - its tasks stay closed';
  END IF;
  UPDATE sales_order_tasks SET status = p_status, updated_at = now(),
         note = CASE WHEN p_status = 'OPEN' THEN NULL ELSE left(v_note, 500) END,
         closed_by = CASE WHEN p_status = 'OPEN' THEN NULL ELSE auth.uid() END,
         closed_at = CASE WHEN p_status = 'OPEN' THEN NULL ELSE now() END
   WHERE id = p_id RETURNING * INTO t;
  RETURN t;
END $$;

-- ─── 3. a cancelled order cancels its open tasks ──────────────
CREATE OR REPLACE FUNCTION public.trg_so_cancel_tasks()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
BEGIN
  IF NEW.status::text = 'CANCELLED' AND OLD.status IS DISTINCT FROM NEW.status THEN
    UPDATE sales_order_tasks SET status = 'CANCELLED', note = 'Order cancelled', closed_by = auth.uid(), closed_at = now(), updated_at = now()
     WHERE so_id = NEW.id AND status = 'OPEN';
  END IF;
  RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS z_so_cancel_tasks ON public.sales_orders;
CREATE TRIGGER z_so_cancel_tasks AFTER UPDATE OF status ON public.sales_orders
  FOR EACH ROW EXECUTE FUNCTION public.trg_so_cancel_tasks();

-- ─── 4. lists ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.rpt_order_tasks(p_so uuid DEFAULT NULL)
RETURNS TABLE (id uuid, so_id uuid, order_number text, order_status text, customer_name text, title text, due_date date, days_overdue int,
               assigned_to uuid, assigned_name text, status text, note text, created_by uuid, created_by_name text,
               closed_by_name text, closed_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT t.id, t.so_id, so.order_number::text, so.status::text, COALESCE(pa.display_name, pa.name, so.customer_name)::text, t.title, t.due_date,
         CASE WHEN t.status = 'OPEN' THEN GREATEST(public.ist_today() - t.due_date, 0) ELSE 0 END,
         t.assigned_to, ua.full_name::text, t.status, t.note, t.created_by, uc.full_name::text, ud.full_name::text, t.closed_at
    FROM sales_order_tasks t
    JOIN sales_orders so ON so.id = t.so_id
    LEFT JOIN parties pa ON pa.id = so.customer_id
    LEFT JOIN user_profiles ua ON ua.id = t.assigned_to
    LEFT JOIN user_profiles uc ON uc.id = t.created_by
    LEFT JOIN user_profiles ud ON ud.id = t.closed_by
   WHERE t.tenant_id = public.get_tenant_id() AND t.organisation_id = public._my_org()
     AND CASE WHEN p_so IS NOT NULL THEN t.so_id = p_so
              ELSE t.status = 'OPEN' OR (t.closed_at AT TIME ZONE 'Asia/Kolkata')::date = public.ist_today() END
   ORDER BY (t.status <> 'OPEN'), t.due_date, t.created_at, t.id
$$;

CREATE OR REPLACE FUNCTION public.list_company_people()
RETURNS TABLE (id uuid, name text) LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT DISTINCT up.id, COALESCE(NULLIF(btrim(up.full_name), ''), 'User without a name')
    FROM user_roles ur JOIN user_profiles up ON up.id = ur.user_id AND up.is_active
   WHERE ur.organisation_id = public._my_org() AND ur.tenant_id = public.get_tenant_id()
   ORDER BY 2
$$;

REVOKE ALL ON FUNCTION public.trg_so_cancel_tasks() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.save_order_task(uuid, uuid, text, date, uuid), public.set_order_task_status(uuid, text, text),
  public.rpt_order_tasks(uuid), public.list_company_people() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.save_order_task(uuid, uuid, text, date, uuid), public.set_order_task_status(uuid, text, text),
  public.rpt_order_tasks(uuid), public.list_company_people() TO authenticated;

-- ─── 5. morning checklist ─────────────────────────────────────
DO $$
DECLARE
  v_def text := pg_get_functiondef('public.rpt_daily_checklist()'::regprocedure);
  v_at  text := 'UNION ALL SELECT ''BANK_UNMATCHED''';
BEGIN
  IF position('ORDER_TASKS' IN v_def) > 0 THEN RETURN; END IF;
  IF position('CREDIT_HOLDS' IN v_def) = 0 OR position(v_at IN v_def) = 0 THEN RAISE EXCEPTION '079: apply migration 078 first'; END IF;
  EXECUTE replace(v_def, v_at, 'UNION ALL SELECT ''ORDER_TASKS'', count(*), min(due_date) FROM sales_order_tasks
             WHERE organisation_id = (SELECT id FROM org) AND status = ''OPEN'' AND due_date <= public.ist_today()' || E'\n  ' || v_at);
END $$;

SELECT attach_readonly_guard();
NOTIFY pgrst, 'reload schema';
