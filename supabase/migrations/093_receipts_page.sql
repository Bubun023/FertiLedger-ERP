-- ============================================================
-- Migration 093: the Receipts and Payments list, one page at a time.
--   * rpt_receipts(...) searches (number, paper MR, party, UTR, cheque, order, narration), filters, counts and totals in the
--     database and returns one page of entries. The totals are over everything that matches, not over the page.
-- Reads only; table rules apply (security invoker). Needs 077 and 084. Safe to run twice.
-- ============================================================
/** p_type RECEIPT / PAYMENT, p_status DRAFT / POSTED / CANCELLED, p_show UNIDENTIFIED / UNUSED; NULL = all.
 *  enable_nestloop: the planner expects one row here and would otherwise read all allocations again for every receipt.
 *  Each count says how many entries pressing that button would list with the other filters as they are. */
CREATE OR REPLACE FUNCTION public.rpt_receipts(p_type text DEFAULT NULL, p_status text DEFAULT NULL, p_show text DEFAULT NULL,
  p_q text DEFAULT NULL, p_from date DEFAULT NULL, p_to date DEFAULT NULL, p_page integer DEFAULT 1, p_size integer DEFAULT 50)
RETURNS jsonb LANGUAGE sql STABLE SET search_path = public SET enable_nestloop = off AS $$
  WITH arg AS MATERIALIZED (
    SELECT (SELECT ur.organisation_id FROM user_roles ur WHERE ur.user_id = (SELECT auth.uid()) AND ur.organisation_id IS NOT NULL
             ORDER BY ur.created_at LIMIT 1) AS org,
           public.get_tenant_id() AS tenant, LEAST(GREATEST(COALESCE(p_size, 50), 1), 200) AS size,
           '%' || replace(replace(replace(NULLIF(btrim(p_q), ''), '\', '\\'), '%', '\%'), '_', '\_') || '%' AS pat),
  used AS (SELECT a.receipt_id, sum(a.allocated_amount) AS amount FROM receipt_allocations a GROUP BY 1),
  found AS MATERIALIZED (
    SELECT r.id, r.receipt_date, r.created_at, r.receipt_type::text AS type, r.status::text AS status, r.amount, c.status AS cheque_status,
           COALESCE(p.display_name, p.name) AS party_name, p.gstin, o.order_number,
           r.receipt_purpose = 'UNIDENTIFIED' AND r.status::text = 'POSTED' AND r.party_id IS NULL AS unidentified,
           -- not yet set against an invoice; a bounced or returned cheque brought no money
           CASE WHEN r.status::text = 'POSTED' AND r.party_id IS NOT NULL AND COALESCE(c.status, '') NOT IN ('BOUNCED', 'GIVEN_BACK')
                THEN GREATEST(r.amount - COALESCE(u.amount, 0), 0) ELSE 0 END AS unused
      FROM arg JOIN payment_receipts r ON r.tenant_id = arg.tenant AND r.organisation_id = arg.org
      LEFT JOIN parties p ON p.id = r.party_id
      LEFT JOIN sales_orders o ON o.id = r.sales_order_id
      LEFT JOIN cheque_diary c ON c.receipt_id = r.id
      LEFT JOIN used u ON u.receipt_id = r.id
     WHERE (p_type IS NULL OR r.receipt_type::text = p_type)
       AND (p_from IS NULL OR r.receipt_date >= p_from) AND (p_to IS NULL OR r.receipt_date <= p_to)
       AND (arg.pat IS NULL OR r.receipt_no ILIKE arg.pat OR r.mr_no ILIKE arg.pat OR p.name ILIKE arg.pat OR p.display_name ILIKE arg.pat
            OR r.utr_no ILIKE arg.pat OR r.cheque_no ILIKE arg.pat OR o.order_number ILIKE arg.pat OR r.narration ILIKE arg.pat)),
  flagged AS (
    SELECT f.*, p_status IS NULL OR f.status = p_status AS in_status,
           CASE p_show WHEN 'UNIDENTIFIED' THEN f.unidentified WHEN 'UNUSED' THEN f.unused > 0 ELSE true END AS in_show FROM found f),
  sums AS (
    SELECT count(*) FILTER (WHERE in_status AND in_show) AS total,
           jsonb_build_object(
             'DRAFT', count(*) FILTER (WHERE in_show AND status = 'DRAFT'), 'POSTED', count(*) FILTER (WHERE in_show AND status = 'POSTED'),
             'CANCELLED', count(*) FILTER (WHERE in_show AND status = 'CANCELLED'),
             'UNIDENTIFIED', count(*) FILTER (WHERE in_status AND unidentified), 'UNUSED', count(*) FILTER (WHERE in_status AND unused > 0)) AS counts,
           jsonb_build_object(
             'received', COALESCE(sum(amount) FILTER (WHERE in_status AND in_show AND type = 'RECEIPT' AND status = 'POSTED'
                                                        AND COALESCE(cheque_status, '') NOT IN ('BOUNCED', 'GIVEN_BACK')), 0),
             'uncleared', COALESCE(sum(amount) FILTER (WHERE in_status AND in_show AND status = 'POSTED' AND cheque_status IN ('RECEIVED', 'DEPOSITED')), 0),
             'paid', COALESCE(sum(amount) FILTER (WHERE in_status AND in_show AND type = 'PAYMENT' AND status = 'POSTED'), 0)) AS totals
      FROM flagged),
  pg AS (SELECT LEAST(GREATEST(COALESCE(p_page, 1), 1), GREATEST(ceil(s.total::numeric / arg.size), 1))::int AS page FROM sums s, arg),
  shown AS (
    SELECT * FROM flagged WHERE in_status AND in_show ORDER BY receipt_date DESC, created_at DESC, id
     LIMIT (SELECT size FROM arg) OFFSET (SELECT (pg.page - 1) * arg.size FROM pg, arg))
  SELECT jsonb_build_object('total', s.total, 'page', pg.page, 'counts', s.counts, 'totals', s.totals, 'rows', COALESCE((
    SELECT jsonb_agg(jsonb_build_object(
        'id', r.id, 'receipt_no', r.receipt_no, 'receipt_date', r.receipt_date, 'receipt_type', r.receipt_type, 'receipt_purpose', r.receipt_purpose,
        'payment_mode', r.payment_mode, 'amount', r.amount, 'status', r.status, 'cheque_no', r.cheque_no, 'utr_no', r.utr_no, 'mr_no', r.mr_no,
        'party_id', r.party_id, 'party_name', x.party_name, 'gstin', x.gstin, 'sales_order_id', r.sales_order_id, 'order_number', x.order_number,
        'cheque_status', x.cheque_status, 'unidentified', x.unidentified, 'unused', x.unused,
        'cancelled_at', r.cancelled_at, 'cancelled_by_name', r.cancelled_by_name, 'cancel_reason', r.cancel_reason, 'corrected_at', r.corrected_at)
      ORDER BY x.receipt_date DESC, x.created_at DESC, x.id)
      FROM shown x JOIN payment_receipts r ON r.id = x.id), '[]'::jsonb))
    FROM sums s, pg
$$;
REVOKE ALL ON FUNCTION public.rpt_receipts(text, text, text, text, date, date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rpt_receipts(text, text, text, text, date, date, integer, integer) TO authenticated;
