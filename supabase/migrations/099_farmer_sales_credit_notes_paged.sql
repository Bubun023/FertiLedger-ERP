-- ============================================================
-- Migration 099: Farmer Sales and Credit Notes, one page at a time (same pattern as 093 to 096).
--   * rpt_farmer_sales(...) and rpt_credit_notes(...) search, filter, count and total in the database and return one page.
--     The totals are over everything that matches, not only the page.
--   * Daily checklist: a farmer sale waits for posting as DRAFT, POS_PENDING or POS_RECORDED. Only DRAFT was counted, which the
--     farmer sale form never uses, so sales that were not posted were never reported.
-- Reads only; table rules apply (security invoker). Needs 075 and 084. Safe to run twice.
-- ============================================================

DO $$
DECLARE d text := pg_get_functiondef('public.rpt_daily_checklist()'::regprocedure); a text := 'status::text = ''DRAFT'' AND sale_date <'; n text;
BEGIN
  IF d LIKE '%''POS_RECORDED'') AND sale_date <%' THEN RETURN; END IF;
  n := replace(d, a, 'is_active AND status::text IN (''DRAFT'', ''POS_PENDING'', ''POS_RECORDED'') AND sale_date <');
  IF length(n) - length(d) <> length('is_active AND status::text IN (''DRAFT'', ''POS_PENDING'', ''POS_RECORDED'') AND sale_date <') - length(a) THEN
    RAISE EXCEPTION 'rpt_daily_checklist has changed'; END IF;
  EXECUTE n;
END $$;

/** p_show WAITING = not posted yet, UNCLAIMED = posted with a subsidy that is on no claim yet; NULL = all.
 *  Each count says how many sales pressing that button would list with the other filters as they are. */
CREATE OR REPLACE FUNCTION public.rpt_farmer_sales(p_status text DEFAULT NULL, p_show text DEFAULT NULL, p_q text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  found AS MATERIALIZED (
    SELECT f.id, f.sale_date, f.created_at, f.status::text AS status, f.net_amount, f.total_subsidy_amount AS subsidy, g.name AS product, g.product_code,
           f.status::text IN ('DRAFT', 'POS_PENDING', 'POS_RECORDED') AS waiting,
           f.status::text IN ('POSTED', 'SUBSIDY_CLAIMED', 'SUBSIDY_RECEIVED') AS sold,
           f.status::text = 'POSTED' AND f.total_subsidy_amount > 0 AS unclaimed
      FROM arg JOIN farmer_sales f ON f.tenant_id = arg.tenant AND f.organisation_id = arg.org AND f.is_active
      LEFT JOIN products g ON g.id = f.product_id
     WHERE (p_from IS NULL OR f.sale_date >= p_from) AND (p_to IS NULL OR f.sale_date <= p_to)
       AND (arg.pat IS NULL OR f.sale_number ILIKE arg.pat OR f.farmer_name ILIKE arg.pat OR f.farmer_phone ILIKE arg.pat OR f.farmer_village ILIKE arg.pat
            OR f.pos_transaction_id ILIKE arg.pat OR f.batch_number ILIKE arg.pat OR g.name ILIKE arg.pat OR g.product_code ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'WAITING' THEN f.waiting WHEN 'UNCLAIMED' THEN f.unclaimed ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM flagged WHERE in_show GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('WAITING', count(*) FILTER (WHERE in_status AND waiting), 'UNCLAIMED', count(*) FILTER (WHERE in_status AND unclaimed)) AS counts,
           jsonb_build_object(
             'sold', COALESCE(sum(net_amount) FILTER (WHERE in_status AND in_show AND sold), 0),
             'subsidy', COALESCE(sum(subsidy) FILTER (WHERE in_status AND in_show AND sold), 0),
             'unclaimed', COALESCE(sum(subsidy) FILTER (WHERE in_status AND in_show AND unclaimed), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY sale_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', f.id, 'sale_number', f.sale_number, 'sale_date', f.sale_date, 'status', f.status, 'farmer_id', f.farmer_id, 'farmer_name', f.farmer_name,
        'farmer_phone', f.farmer_phone, 'farmer_village', f.farmer_village, 'farmer_aadhaar_last4', f.farmer_aadhaar_last4, 'product', x.product,
        'product_code', x.product_code, 'qty_sold', f.qty_sold, 'unit_of_measure', f.unit_of_measure, 'selling_price_per_unit', f.selling_price_per_unit,
        'subsidy_per_unit', f.subsidy_per_unit, 'farmer_payable_amount', f.farmer_payable_amount, 'net_amount', f.net_amount,
        'pos_transaction_id', f.pos_transaction_id, 'cancelled_at', f.cancelled_at, 'cancel_reason', f.cancellation_reason)
      ORDER BY x.sale_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN farmer_sales f ON f.id = x.id), '[]'::jsonb))
    FROM sums s, pg
$$;

/** p_show RETURNS = goods came back, VALUE = amount only; NULL = all. */
CREATE OR REPLACE FUNCTION public.rpt_credit_notes(p_status text DEFAULT NULL, p_show text DEFAULT NULL, p_q text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  found AS MATERIALIZED (
    SELECT c.id, c.credit_note_date, c.created_at, c.status::text AS status, c.total_amount, c.goods_returned, i.invoice_number,
           COALESCE(c.cgst_amount, 0) + COALESCE(c.sgst_amount, 0) + COALESCE(c.igst_amount, 0) AS gst, COALESCE(p.display_name, p.name, c.customer_name) AS customer
      FROM arg JOIN credit_notes c ON c.tenant_id = arg.tenant AND c.organisation_id = arg.org AND c.is_active
      LEFT JOIN parties p ON p.id = c.customer_id LEFT JOIN sales_invoices i ON i.id = c.original_invoice_id
     WHERE (p_from IS NULL OR c.credit_note_date >= p_from) AND (p_to IS NULL OR c.credit_note_date <= p_to)
       AND (arg.pat IS NULL OR c.credit_note_number ILIKE arg.pat OR i.invoice_number ILIKE arg.pat OR c.customer_name ILIKE arg.pat OR p.name ILIKE arg.pat
            OR p.display_name ILIKE arg.pat OR p.gst_name ILIKE arg.pat OR c.customer_gstin ILIKE arg.pat OR p.gstin ILIKE arg.pat OR p.phone ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'RETURNS' THEN f.goods_returned WHEN 'VALUE' THEN NOT f.goods_returned ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM flagged WHERE in_show GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('RETURNS', count(*) FILTER (WHERE in_status AND goods_returned), 'VALUE', count(*) FILTER (WHERE in_status AND NOT goods_returned)) AS counts,
           jsonb_build_object(
             'posted', COALESCE(sum(total_amount) FILTER (WHERE in_status AND in_show AND status = 'POSTED'), 0),
             'gst', COALESCE(sum(gst) FILTER (WHERE in_status AND in_show AND status = 'POSTED'), 0),
             'draft', COALESCE(sum(total_amount) FILTER (WHERE in_status AND in_show AND status = 'DRAFT'), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY credit_note_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', c.id, 'credit_note_number', c.credit_note_number, 'credit_note_date', c.credit_note_date, 'status', c.status, 'reason', c.reason,
        'customer', x.customer, 'customer_gstin', c.customer_gstin, 'invoice_number', x.invoice_number, 'goods_returned', c.goods_returned,
        'taxable_amount', c.taxable_amount, 'gst_amount', x.gst, 'total_amount', c.total_amount, 'cancelled_at', c.cancelled_at,
        'cancelled_by_name', c.cancelled_by_name, 'cancel_reason', c.cancel_reason)
      ORDER BY x.credit_note_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN credit_notes c ON c.id = x.id), '[]'::jsonb))
    FROM sums s, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_farmer_sales(text, text, text, date, date, integer, integer), public.rpt_credit_notes(text, text, text, date, date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_farmer_sales(text, text, text, date, date, integer, integer), public.rpt_credit_notes(text, text, text, date, date, integer, integer) TO authenticated;
