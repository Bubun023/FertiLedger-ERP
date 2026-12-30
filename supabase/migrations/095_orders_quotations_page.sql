-- ============================================================
-- Migration 095: Sales Orders and Quotations, one page at a time (same pattern as 093 and 094).
--   * rpt_sales_orders(...) and rpt_sales_quotations(...) search (number, customer, GSTIN, phone, reference), filter, count and
--     total in the database and return one page. The totals are over everything that matches, not over the page.
-- Reads only; table rules apply (security invoker). Needs 076 and 084. Safe to run twice.
-- ============================================================
/** p_show OPEN = confirmed and not fully invoiced, SHORT = open and not all of its goods are held; NULL = all.
 *  Each count says how many orders pressing that button would list with the other filters as they are. */
CREATE OR REPLACE FUNCTION public.rpt_sales_orders(p_status text DEFAULT NULL, p_show text DEFAULT NULL, p_q text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  held AS (
    SELECT l.so_id, sum(l.pending_qty) FILTER (WHERE NOT l.is_closed) AS pending, sum(l.reserved_qty) AS reserved,
           sum(round(l.pending_qty * l.unit_price * (1 - l.discount_percent / 100) * (1 + l.gst_rate / 100), 2)) FILTER (WHERE NOT l.is_closed) AS value
      FROM sales_order_lines l GROUP BY 1),
  found AS MATERIALIZED (
    SELECT o.id, o.order_date, o.created_at, o.status::text AS status, o.total_amount, COALESCE(p.display_name, p.name, o.customer_name) AS customer,
           s.is_open, CASE WHEN s.is_open THEN COALESCE(h.pending, 0) ELSE 0 END AS pending, COALESCE(h.reserved, 0) AS reserved,
           CASE WHEN s.is_open THEN COALESCE(h.value, 0) ELSE 0 END AS to_invoice
      FROM arg JOIN sales_orders o ON o.tenant_id = arg.tenant AND o.organisation_id = arg.org AND o.is_active
      CROSS JOIN LATERAL (SELECT o.status::text IN ('CONFIRMED', 'PARTIALLY_INVOICED') AS is_open) s
      LEFT JOIN parties p ON p.id = o.customer_id
      LEFT JOIN held h ON h.so_id = o.id
     WHERE (p_from IS NULL OR o.order_date >= p_from) AND (p_to IS NULL OR o.order_date <= p_to)
       AND (arg.pat IS NULL OR o.order_number ILIKE arg.pat OR o.customer_name ILIKE arg.pat OR p.name ILIKE arg.pat OR p.display_name ILIKE arg.pat
            OR p.gst_name ILIKE arg.pat OR o.customer_gstin ILIKE arg.pat OR p.gstin ILIKE arg.pat OR o.customer_phone ILIKE arg.pat
            OR p.phone ILIKE arg.pat OR o.reference_no ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, f.is_open AND f.reserved < f.pending AS short, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'OPEN' THEN f.is_open WHEN 'SHORT' THEN f.is_open AND f.reserved < f.pending ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM flagged WHERE in_show GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('OPEN', count(*) FILTER (WHERE in_status AND is_open), 'SHORT', count(*) FILTER (WHERE in_status AND short)) AS counts,
           jsonb_build_object(
             'value', COALESCE(sum(total_amount) FILTER (WHERE in_status AND in_show AND status <> 'CANCELLED'), 0),
             'to_invoice', COALESCE(sum(to_invoice) FILTER (WHERE in_status AND in_show), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS MATERIALIZED (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY order_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg)),
  items AS (
    SELECT l.so_id, jsonb_agg(jsonb_build_object(
        'id', l.id, 'line_no', l.line_no, 'product', COALESCE(pr.name, l.description), 'units_per_case', pr.units_per_case, 'location', lo.name,
        'ordered_qty', l.ordered_qty, 'invoiced_qty', l.invoiced_qty, 'pending_qty', l.pending_qty, 'reserved_qty', l.reserved_qty,
        'unit_of_measure', l.unit_of_measure, 'is_closed', l.is_closed) ORDER BY l.line_no) AS lines
      FROM shown x JOIN sales_order_lines l ON l.so_id = x.id
      LEFT JOIN products pr ON pr.id = l.product_id LEFT JOIN locations lo ON lo.id = l.location_id GROUP BY 1)
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', o.id, 'order_number', o.order_number, 'order_date', o.order_date, 'delivery_date', o.delivery_date, 'status', o.status,
        'customer_id', o.customer_id, 'customer', x.customer, 'customer_gstin', o.customer_gstin, 'customer_phone', o.customer_phone,
        'location', lo.name, 'is_credit_sale', o.is_credit_sale, 'total_amount', o.total_amount,
        'is_open', x.is_open, 'pending', x.pending, 'reserved', x.reserved, 'lines', COALESCE(i.lines, '[]'::jsonb),
        'cancelled_at', o.cancelled_at, 'cancelled_by_name', o.cancelled_by_name, 'cancel_reason', o.cancel_reason, 'corrected_at', o.corrected_at)
      ORDER BY x.order_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN sales_orders o ON o.id = x.id LEFT JOIN items i ON i.so_id = x.id LEFT JOIN locations lo ON lo.id = o.from_location), '[]'::jsonb))
    FROM sums s, pg
$$;

/** p_show LAPSED = not answered yet and the validity date is over; NULL = all. */
CREATE OR REPLACE FUNCTION public.rpt_sales_quotations(p_status text DEFAULT NULL, p_show text DEFAULT NULL, p_q text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size, public.ist_today() AS today,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  found AS MATERIALIZED (
    SELECT q.id, q.quotation_date, q.created_at, q.status::text AS status, q.total_amount, COALESCE(p.display_name, p.name, q.customer_name) AS customer,
           q.status::text IN ('DRAFT', 'SENT') AS waiting, COALESCE(q.valid_until < arg.today, false) AS over
      FROM arg JOIN sales_quotations q ON q.tenant_id = arg.tenant AND q.organisation_id = arg.org AND q.is_active
      LEFT JOIN parties p ON p.id = q.customer_id
     WHERE (p_from IS NULL OR q.quotation_date >= p_from) AND (p_to IS NULL OR q.quotation_date <= p_to)
       AND (arg.pat IS NULL OR q.quotation_number ILIKE arg.pat OR q.customer_name ILIKE arg.pat OR p.name ILIKE arg.pat OR p.display_name ILIKE arg.pat
            OR p.gst_name ILIKE arg.pat OR q.customer_gstin ILIKE arg.pat OR p.gstin ILIKE arg.pat OR q.customer_phone ILIKE arg.pat
            OR p.phone ILIKE arg.pat OR q.reference_no ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'LAPSED' THEN f.waiting AND f.over ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM flagged WHERE in_show GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('LAPSED', count(*) FILTER (WHERE in_status AND waiting AND over)) AS counts,
           jsonb_build_object(
             'value', COALESCE(sum(total_amount) FILTER (WHERE in_status AND in_show AND status <> 'CANCELLED'), 0),
             'waiting', COALESCE(sum(total_amount) FILTER (WHERE in_status AND in_show AND waiting AND NOT over), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY quotation_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', q.id, 'quotation_number', q.quotation_number, 'quotation_date', q.quotation_date, 'valid_until', q.valid_until, 'status', q.status,
        'customer_id', q.customer_id, 'customer', x.customer, 'customer_phone', q.customer_phone, 'total_amount', q.total_amount,
        'cancelled_at', q.cancelled_at, 'cancelled_by_name', q.cancelled_by_name, 'cancel_reason', q.cancel_reason, 'corrected_at', q.corrected_at)
      ORDER BY x.quotation_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN sales_quotations q ON q.id = x.id), '[]'::jsonb))
    FROM sums s, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_sales_orders(text, text, text, date, date, integer, integer), public.rpt_sales_quotations(text, text, text, date, date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_sales_orders(text, text, text, date, date, integer, integer), public.rpt_sales_quotations(text, text, text, date, date, integer, integer) TO authenticated;
