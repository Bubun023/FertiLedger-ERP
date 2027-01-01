-- ============================================================
-- Migration 100: Cancel & Reissue and Sales Returns, one page at a time (same pattern as 093 to 099). Both showed only the latest
-- 500, so an older farmer sale could not be found to cancel it.
--   * rpt_farmer_sales(...) as in 099, plus p_show CANCELLABLE and DONE, and the subsidy and the replacement's number in the rows.
--   * rpt_return_requests(...): the rows are those of vw_return_register; p_show OPEN = something is still to be done.
-- Reads only; table rules apply (security invoker). Needs 086 and 099. Safe to run twice.
-- ============================================================
CREATE INDEX IF NOT EXISTS idx_cn_return_request ON credit_notes(return_request_id) WHERE return_request_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_si_reinvoice_of ON sales_invoices(reinvoice_of_request_id) WHERE reinvoice_of_request_id IS NOT NULL;

/** p_show WAITING = not posted yet, UNCLAIMED = posted with a subsidy that is on no claim yet,
 *  CANCELLABLE = may still be cancelled (the subsidy is not claimed), DONE = cancelled, latest cancellation first; NULL = all.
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
           f.status::text = 'POSTED' AND f.total_subsidy_amount > 0 AS unclaimed, f.status::text IN ('POS_PENDING', 'POS_RECORDED', 'POSTED') AS cancellable,
           CASE WHEN p_show = 'DONE' THEN f.cancelled_at END AS first
      FROM arg JOIN farmer_sales f ON f.tenant_id = arg.tenant AND f.organisation_id = arg.org AND f.is_active
      LEFT JOIN products g ON g.id = f.product_id
     WHERE (p_from IS NULL OR f.sale_date >= p_from) AND (p_to IS NULL OR f.sale_date <= p_to)
       AND (arg.pat IS NULL OR f.sale_number ILIKE arg.pat OR f.farmer_name ILIKE arg.pat OR f.farmer_phone ILIKE arg.pat OR f.farmer_village ILIKE arg.pat
            OR f.pos_transaction_id ILIKE arg.pat OR f.batch_number ILIKE arg.pat OR g.name ILIKE arg.pat OR g.product_code ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'WAITING' THEN f.waiting WHEN 'UNCLAIMED' THEN f.unclaimed WHEN 'CANCELLABLE' THEN f.cancellable WHEN 'DONE' THEN f.status = 'CANCELLED' ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM flagged WHERE in_show GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('WAITING', count(*) FILTER (WHERE in_status AND waiting), 'UNCLAIMED', count(*) FILTER (WHERE in_status AND unclaimed),
                  'CANCELLABLE', count(*) FILTER (WHERE in_status AND cancellable), 'DONE', count(*) FILTER (WHERE in_status AND status = 'CANCELLED')) AS counts,
           jsonb_build_object(
             'sold', COALESCE(sum(net_amount) FILTER (WHERE in_status AND in_show AND sold), 0),
             'subsidy', COALESCE(sum(subsidy) FILTER (WHERE in_status AND in_show AND sold), 0),
             'unclaimed', COALESCE(sum(subsidy) FILTER (WHERE in_status AND in_show AND unclaimed), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY first DESC NULLS LAST, sale_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', f.id, 'sale_number', f.sale_number, 'sale_date', f.sale_date, 'status', f.status, 'farmer_id', f.farmer_id, 'farmer_name', f.farmer_name,
        'farmer_phone', f.farmer_phone, 'farmer_village', f.farmer_village, 'farmer_aadhaar_last4', f.farmer_aadhaar_last4, 'product', x.product,
        'product_code', x.product_code, 'qty_sold', f.qty_sold, 'unit_of_measure', f.unit_of_measure, 'selling_price_per_unit', f.selling_price_per_unit,
        'subsidy_per_unit', f.subsidy_per_unit, 'farmer_payable_amount', f.farmer_payable_amount, 'net_amount', f.net_amount, 'total_subsidy_amount', f.total_subsidy_amount, 'reissued_as', r.sale_number,
        'pos_transaction_id', f.pos_transaction_id, 'cancelled_at', f.cancelled_at, 'cancel_reason', f.cancellation_reason)
      ORDER BY x.first DESC NULLS LAST, x.sale_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN farmer_sales f ON f.id = x.id LEFT JOIN farmer_sales r ON r.id = f.reissued_as_id), '[]'::jsonb))
    FROM sums s, pg
$$;

/** p_show OPEN = waiting for checks, approval or the credit note, or the goods came back and no fresh invoice is posted; NULL = all.
 *  The counts and totals follow the search and the dates, not the buttons. p_size up to 20000, for the export. */
CREATE OR REPLACE FUNCTION public.rpt_return_requests(p_status text DEFAULT NULL, p_show text DEFAULT NULL, p_q text DEFAULT NULL,
  p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 20000) AS size,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  fresh AS MATERIALIZED (                        -- posted fresh invoices of a request
    SELECT i.reinvoice_of_request_id AS request_id, i.customer_id FROM arg JOIN sales_invoices i ON i.tenant_id = arg.tenant
     WHERE i.reinvoice_of_request_id IS NOT NULL AND i.status::text = 'POSTED'),
  notes AS MATERIALIZED (                        -- the requests whose credit note has the number that is searched
    SELECT c.return_request_id AS request_id FROM arg JOIN credit_notes c ON c.tenant_id = arg.tenant
     WHERE c.return_request_id IS NOT NULL AND c.status::text <> 'CANCELLED' AND c.credit_note_number ILIKE arg.pat),
  found AS MATERIALIZED (
    SELECT r.id, r.request_no, r.request_date, r.status, r.customer_id,
           r.status IN ('SUBMITTED', 'APPROVED') OR (r.status = 'CREDITED' AND r.actual_status IN ('RETURNED_PHYSICALLY', 'NEVER_DISPATCHED', 'PARTLY_SOLD')
             AND r.id NOT IN (SELECT f.request_id FROM fresh f)) AS is_open,
           EXISTS (SELECT 1 FROM fresh f WHERE f.request_id = r.id AND f.customer_id IS NOT DISTINCT FROM r.customer_id) AS same_buyer
      FROM arg JOIN sales_return_requests r ON r.tenant_id = arg.tenant AND r.organisation_id = arg.org
      JOIN sales_invoices i ON i.id = r.original_invoice_id LEFT JOIN parties p ON p.id = r.customer_id
     WHERE (p_from IS NULL OR r.request_date >= p_from) AND (p_to IS NULL OR r.request_date <= p_to)
       AND (arg.pat IS NULL OR r.request_no ILIKE arg.pat OR i.invoice_number ILIKE arg.pat OR i.customer_name ILIKE arg.pat OR p.name ILIKE arg.pat
            OR p.display_name ILIKE arg.pat OR p.gst_name ILIKE arg.pat OR p.gstin ILIKE arg.pat OR p.phone ILIKE arg.pat OR r.party_letter_ref ILIKE arg.pat
            OR r.id IN (SELECT n.request_id FROM notes n))),
  many AS (                                      -- parties with 3 or more returns in the 12 months up to one of these requests
    SELECT count(DISTINCT f.customer_id) AS n FROM found f
     WHERE (SELECT count(*) FROM arg JOIN sales_return_requests o ON o.tenant_id = arg.tenant WHERE o.customer_id = f.customer_id AND o.status <> 'CANCELLED'
               AND o.request_date > f.request_date - 365 AND o.request_date <= f.request_date) >= 3),
  picked AS (SELECT * FROM found f WHERE (p_status IS NULL OR f.status = p_status) AND (p_show IS DISTINCT FROM 'OPEN' OR f.is_open)),
  sums AS (
    SELECT (SELECT count(*) FROM picked) AS total,
           COALESCE((SELECT jsonb_object_agg(c.status, c.n) FROM (SELECT status, count(*) AS n FROM found GROUP BY 1) c), '{}'::jsonb)
             || jsonb_build_object('OPEN', count(*) FILTER (WHERE is_open), 'EVERY', count(*)) AS counts,
           jsonb_build_object('repeat_parties', (SELECT n FROM many), 'same_buyer', count(*) FILTER (WHERE same_buyer)) AS totals
      FROM found),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT id FROM picked ORDER BY request_date DESC, request_no DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(to_jsonb(v) - 'tenant_id' - 'organisation_id' ORDER BY v.request_date DESC, v.request_no DESC, v.request_id)
      FROM vw_return_register v WHERE v.request_id = ANY (ARRAY(SELECT id FROM shown))), '[]'::jsonb))
    FROM sums s, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_farmer_sales(text, text, text, date, date, integer, integer), public.rpt_return_requests(text, text, text, date, date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_farmer_sales(text, text, text, date, date, integer, integer), public.rpt_return_requests(text, text, text, date, date, integer, integer) TO authenticated;
