-- ============================================================
-- Migration 094: the Tax Invoices list, one page at a time.
--   * rpt_sales_invoices(...) searches (number, customer, GSTIN, phone, MFMS DD / receipt, sales order), filters, counts and
--     totals in the database and returns one page of invoices. The totals are over everything that matches, not over the page.
-- Reads only; table rules apply (security invoker). Needs 076 and 084. Safe to run twice.
-- ============================================================
/** p_status DRAFT / POSTED / CANCELLED, p_type B2B / B2C_LARGE / ..., p_show UNPAID / OVERDUE / COUNTER; NULL = all.
 *  Unpaid and overdue look at posted invoices only. enable_nestloop: the planner expects one row here (see 093).
 *  Each count says how many invoices pressing that button would list with the other filters as they are. */
CREATE OR REPLACE FUNCTION public.rpt_sales_invoices(p_status text DEFAULT NULL, p_type text DEFAULT NULL, p_show text DEFAULT NULL,
  p_q text DEFAULT NULL, p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size, public.ist_today() AS today,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  found AS MATERIALIZED (
    SELECT i.id, i.invoice_date, i.created_at, i.status::text AS status, i.net_receivable, COALESCE(i.is_counter_memo, false) AS counter,
           COALESCE(p.display_name, p.name, i.customer_name) AS customer,
           CASE WHEN i.status::text = 'POSTED' THEN GREATEST(COALESCE(i.outstanding_amount, 0), 0) ELSE 0 END AS due,
           COALESCE(i.due_date < arg.today, false) AS late
      FROM arg JOIN sales_invoices i ON i.tenant_id = arg.tenant AND i.organisation_id = arg.org AND i.is_active
      LEFT JOIN parties p ON p.id = i.customer_id
      LEFT JOIN sales_orders o ON o.id = i.so_id
     WHERE (p_type IS NULL OR i.invoice_type::text = p_type)
       AND (p_from IS NULL OR i.invoice_date >= p_from) AND (p_to IS NULL OR i.invoice_date <= p_to)
       AND (arg.pat IS NULL OR i.invoice_number ILIKE arg.pat OR i.customer_name ILIKE arg.pat OR p.name ILIKE arg.pat OR p.display_name ILIKE arg.pat
            OR p.gst_name ILIKE arg.pat OR i.customer_gstin ILIKE arg.pat OR i.customer_phone ILIKE arg.pat OR p.phone ILIKE arg.pat
            OR i.mfms_dd_number ILIKE arg.pat OR i.mfms_receipt_ref ILIKE arg.pat OR o.order_number ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'UNPAID' THEN f.due > 0 WHEN 'OVERDUE' THEN f.due > 0 AND f.late WHEN 'COUNTER' THEN f.counter ELSE true END AS in_show
      FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           jsonb_build_object(
             'DRAFT', count(*) FILTER (WHERE in_show AND status = 'DRAFT'), 'POSTED', count(*) FILTER (WHERE in_show AND status = 'POSTED'),
             'CANCELLED', count(*) FILTER (WHERE in_show AND status = 'CANCELLED'),
             'UNPAID', count(*) FILTER (WHERE in_status AND due > 0), 'OVERDUE', count(*) FILTER (WHERE in_status AND due > 0 AND late),
             'COUNTER', count(*) FILTER (WHERE in_status AND counter)) AS counts,
           jsonb_build_object(
             'posted', COALESCE(sum(net_receivable) FILTER (WHERE in_status AND in_show AND status = 'POSTED'), 0),
             'outstanding', COALESCE(sum(due) FILTER (WHERE in_status AND in_show), 0),
             'overdue', COALESCE(sum(due) FILTER (WHERE in_status AND in_show AND late), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY invoice_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', i.id, 'invoice_number', i.invoice_number, 'invoice_date', i.invoice_date, 'invoice_type', i.invoice_type, 'sale_type', i.sale_type,
        'status', i.status, 'customer_id', i.customer_id, 'customer', x.customer, 'customer_gstin', i.customer_gstin, 'location', l.name,
        'is_interstate', i.is_interstate, 'taxable_amount', i.taxable_amount, 'cgst_amount', i.cgst_amount, 'sgst_amount', i.sgst_amount,
        'igst_amount', i.igst_amount, 'net_receivable', i.net_receivable, 'outstanding', x.due, 'overdue', x.due > 0 AND x.late, 'due_date', i.due_date,
        'is_counter_memo', x.counter, 'mfms_dd_number', i.mfms_dd_number, 'mfms_receipt_ref', i.mfms_receipt_ref, 'mfms_receipt_date', i.mfms_receipt_date,
        'cancelled_at', i.cancelled_at, 'cancelled_by_name', i.cancelled_by_name, 'cancel_reason', i.cancel_reason, 'corrected_at', i.corrected_at)
      ORDER BY x.invoice_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN sales_invoices i ON i.id = x.id LEFT JOIN locations l ON l.id = i.from_location), '[]'::jsonb))
    FROM sums s, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_sales_invoices(text, text, text, text, date, date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_sales_invoices(text, text, text, text, date, date, integer, integer) TO authenticated;
