-- ============================================================
-- Migration 096: Purchase Invoices and Purchase Orders, one page at a time (same pattern as 093 to 095).
--   * rpt_purchase_invoices(...) and rpt_purchase_orders(...) search (number, supplier, GSTIN, phone, supplier's bill, reference,
--     purchase request), filter, count and total in the database and return one page. The totals are over everything that matches.
-- Reads only; table rules apply (security invoker). Needs 076, 080 and 084. Safe to run twice.
-- ============================================================
/** p_show UNPAID / OVERDUE (posted invoices only); NULL = all.
 *  Each count says how many invoices pressing that button would list with the other filters as they are. */
CREATE OR REPLACE FUNCTION public.rpt_purchase_invoices(p_status text DEFAULT NULL, p_show text DEFAULT NULL, p_q text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size, public.ist_today() AS today,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  found AS MATERIALIZED (
    SELECT i.id, i.invoice_date, i.created_at, i.status::text AS status, i.net_payable, COALESCE(p.display_name, p.name) AS supplier,
           CASE WHEN i.status::text = 'POSTED' THEN GREATEST(COALESCE(i.outstanding_amount, 0), 0) ELSE 0 END AS due,
           COALESCE(i.due_date < arg.today, false) AS late
      FROM arg JOIN purchase_invoices i ON i.tenant_id = arg.tenant AND i.organisation_id = arg.org AND i.is_active
      LEFT JOIN parties p ON p.id = i.supplier_id
     WHERE (p_from IS NULL OR i.invoice_date >= p_from) AND (p_to IS NULL OR i.invoice_date <= p_to)
       AND (arg.pat IS NULL OR i.invoice_number ILIKE arg.pat OR i.supplier_invoice_no ILIKE arg.pat OR p.name ILIKE arg.pat
            OR p.display_name ILIKE arg.pat OR p.gst_name ILIKE arg.pat OR i.supplier_gstin ILIKE arg.pat OR p.gstin ILIKE arg.pat OR p.phone ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'UNPAID' THEN f.due > 0 WHEN 'OVERDUE' THEN f.due > 0 AND f.late ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM flagged WHERE in_show GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('UNPAID', count(*) FILTER (WHERE in_status AND due > 0), 'OVERDUE', count(*) FILTER (WHERE in_status AND due > 0 AND late)) AS counts,
           jsonb_build_object(
             'posted', COALESCE(sum(net_payable) FILTER (WHERE in_status AND in_show AND status = 'POSTED'), 0),
             'outstanding', COALESCE(sum(due) FILTER (WHERE in_status AND in_show), 0),
             'overdue', COALESCE(sum(due) FILTER (WHERE in_status AND in_show AND late), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY invoice_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', i.id, 'invoice_number', i.invoice_number, 'invoice_date', i.invoice_date, 'status', i.status, 'supplier_id', i.supplier_id,
        'supplier', x.supplier, 'supplier_invoice_no', i.supplier_invoice_no, 'location', l.name, 'taxable_amount', i.taxable_amount,
        'gst_amount', COALESCE(i.cgst_amount, 0) + COALESCE(i.sgst_amount, 0) + COALESCE(i.igst_amount, 0), 'net_payable', i.net_payable,
        'outstanding', x.due, 'overdue', x.due > 0 AND x.late, 'due_date', i.due_date, 'posted_at', i.posted_at,
        'cancelled_at', i.cancelled_at, 'cancelled_by_name', i.cancelled_by_name, 'cancel_reason', i.cancel_reason, 'corrected_at', i.corrected_at)
      ORDER BY x.invoice_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN purchase_invoices i ON i.id = x.id LEFT JOIN locations l ON l.id = i.received_at_location), '[]'::jsonb))
    FROM sums s, pg
$$;

/** p_show OPEN = sent and not finished, LATE = open and the expected delivery date is over; NULL = all. */
CREATE OR REPLACE FUNCTION public.rpt_purchase_orders(p_status text DEFAULT NULL, p_show text DEFAULT NULL, p_q text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size, public.ist_today() AS today,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  asked AS MATERIALIZED (                        -- the purchase requests an order stands on
    SELECT DISTINCT l.po_id, r.request_number FROM purchase_order_lines l
      JOIN purchase_request_lines rl ON rl.id = l.request_line_id JOIN purchase_requests r ON r.id = rl.request_id),
  found AS MATERIALIZED (
    SELECT o.id, o.po_date, o.created_at, o.status::text AS status, o.total_amount, COALESCE(p.display_name, p.name) AS supplier,
           o.status::text IN ('SENT', 'ACKNOWLEDGED', 'PARTIALLY_RECEIVED') AS is_open, COALESCE(o.expected_delivery_date < arg.today, false) AS late
      FROM arg JOIN purchase_orders o ON o.tenant_id = arg.tenant AND o.organisation_id = arg.org AND o.is_active
      LEFT JOIN parties p ON p.id = o.supplier_id
     WHERE (p_from IS NULL OR o.po_date >= p_from) AND (p_to IS NULL OR o.po_date <= p_to)
       AND (arg.pat IS NULL OR o.po_number ILIKE arg.pat OR o.reference_no ILIKE arg.pat OR p.name ILIKE arg.pat OR p.display_name ILIKE arg.pat
            OR p.gst_name ILIKE arg.pat OR p.gstin ILIKE arg.pat OR p.phone ILIKE arg.pat
            OR o.id IN (SELECT a.po_id FROM asked a WHERE a.request_number ILIKE (SELECT pat FROM arg)))),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'OPEN' THEN f.is_open WHEN 'LATE' THEN f.is_open AND f.late ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM flagged WHERE in_show GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('OPEN', count(*) FILTER (WHERE in_status AND is_open), 'LATE', count(*) FILTER (WHERE in_status AND is_open AND late)) AS counts,
           jsonb_build_object(
             'value', COALESCE(sum(total_amount) FILTER (WHERE in_status AND in_show AND status <> 'CANCELLED'), 0),
             'open', COALESCE(sum(total_amount) FILTER (WHERE in_status AND in_show AND is_open), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY po_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg)),
  numbers AS (SELECT a.po_id, jsonb_agg(a.request_number ORDER BY a.request_number) AS requests FROM asked a GROUP BY 1)
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', o.id, 'po_number', o.po_number, 'po_date', o.po_date, 'status', o.status, 'supplier_id', o.supplier_id, 'supplier', x.supplier,
        'reference_no', o.reference_no, 'expected_delivery_date', o.expected_delivery_date, 'late', x.is_open AND x.late,
        'total_taxable_amount', o.total_taxable_amount, 'total_gst_amount', o.total_gst_amount, 'total_amount', o.total_amount,
        'requests', COALESCE(n.requests, '[]'::jsonb), 'request_waived_reason', o.request_waived_reason,
        'cancelled_at', o.cancelled_at, 'cancelled_by_name', o.cancelled_by_name, 'cancel_reason', o.cancel_reason, 'corrected_at', o.corrected_at)
      ORDER BY x.po_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN purchase_orders o ON o.id = x.id LEFT JOIN numbers n ON n.po_id = x.id), '[]'::jsonb))
    FROM sums s, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_purchase_invoices(text, text, text, date, date, integer, integer), public.rpt_purchase_orders(text, text, text, date, date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_purchase_invoices(text, text, text, date, date, integer, integer), public.rpt_purchase_orders(text, text, text, date, date, integer, integer) TO authenticated;
