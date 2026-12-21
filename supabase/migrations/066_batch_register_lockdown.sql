-- ============================================================
-- 066: batch_register is written only by the posting functions and two controlled functions
--
-- 056 took away the direct INSERT on stock_ledger, but 019's policies still let any tenant user with write rights
-- INSERT batches and UPDATE every column of a batch: current_qty, landing_cost_per_unit, purchase_rate, product,
-- location. Changing a batch's cost revalues stock with no journal entry (stock at batch cost stops matching GL 1020)
-- and changing its status could release a quarantined / recalled batch for sale without any record.
--
-- Every posting path that creates or changes a batch is SECURITY DEFINER (runs as the owner, not subject to RLS or
-- to the grants below), so posting is unaffected. Users keep SELECT. The legitimate edits now go through:
--   update_batch_details(batch, mfg date, expiry date, fms code, pos ref, reason)   batch_management.update
--   set_batch_status(batch, QUARANTINE | RECALLED | EXPIRED | OPEN, reason)          batch_management.update
-- Status changes move no stock (posting already refuses QUARANTINE / EXPIRED / RECALLED batches); a batch whose
-- expiry date has passed cannot be released; CLOSED is set only by the stock trigger.
-- Defence in depth: table privileges for writes are revoked too, on batch_register and stock_ledger.
-- ============================================================

DROP POLICY IF EXISTS "batch_tenant_insert" ON public.batch_register;
DROP POLICY IF EXISTS "batch_tenant_update" ON public.batch_register;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.batch_register FROM anon, authenticated;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.stock_ledger   FROM anon, authenticated;
GRANT SELECT ON public.batch_register, public.stock_ledger TO authenticated;

-- ── correct the paperwork on a batch (no quantity, cost, product or location) ──
CREATE OR REPLACE FUNCTION public.update_batch_details(
  p_batch_id uuid, p_manufacture_date date, p_expiry_date date,
  p_fms_batch_code text DEFAULT NULL, p_pos_batch_ref text DEFAULT NULL, p_reason text DEFAULT NULL
) RETURNS batch_register
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b batch_register%ROWTYPE;
BEGIN
  PERFORM public.require_permission('batch_management', 'update');
  SELECT * INTO b FROM batch_register WHERE id = p_batch_id AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Batch not found'; END IF;
  IF p_expiry_date IS NOT NULL AND p_manufacture_date IS NOT NULL AND p_expiry_date < p_manufacture_date THEN
    RAISE EXCEPTION 'Expiry date cannot be before the manufacture date';
  END IF;
  IF p_manufacture_date IS NOT NULL AND p_manufacture_date > CURRENT_DATE THEN
    RAISE EXCEPTION 'Manufacture date cannot be in the future';
  END IF;
  IF (p_expiry_date IS DISTINCT FROM b.expiry_date OR p_manufacture_date IS DISTINCT FROM b.manufacture_date)
     AND length(btrim(COALESCE(p_reason, ''))) < 5 THEN
    RAISE EXCEPTION 'Give the reason for changing the batch dates';
  END IF;
  UPDATE batch_register SET
         manufacture_date = p_manufacture_date,
         expiry_date      = p_expiry_date,
         fms_batch_code   = CASE WHEN p_fms_batch_code IS NULL THEN fms_batch_code ELSE NULLIF(btrim(p_fms_batch_code), '') END,
         pos_batch_ref    = CASE WHEN p_pos_batch_ref  IS NULL THEN pos_batch_ref  ELSE NULLIF(btrim(p_pos_batch_ref), '')  END,
         updated_by = auth.uid(), updated_at = now()
   WHERE id = b.id RETURNING * INTO b;
  RETURN b;
END $$;

-- ── hold / recall / mark expired / release ──
CREATE OR REPLACE FUNCTION public.set_batch_status(p_batch_id uuid, p_status text, p_reason text)
RETURNS batch_register
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public AS $$
DECLARE b batch_register%ROWTYPE;
BEGIN
  PERFORM public.require_permission('batch_management', 'update');
  SELECT * INTO b FROM batch_register WHERE id = p_batch_id AND tenant_id = public.get_tenant_id() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Batch not found'; END IF;
  IF p_status NOT IN ('QUARANTINE', 'RECALLED', 'EXPIRED', 'OPEN') THEN
    RAISE EXCEPTION 'Status must be QUARANTINE, RECALLED, EXPIRED or OPEN (CLOSED is set automatically when the batch runs out)';
  END IF;
  IF b.status::text = 'CLOSED' THEN RAISE EXCEPTION 'Batch % has no stock left (closed)', b.batch_number; END IF;
  IF b.status::text = p_status THEN RAISE EXCEPTION 'Batch % is already %', b.batch_number, p_status; END IF;
  IF length(btrim(COALESCE(p_reason, ''))) < 5 THEN RAISE EXCEPTION 'Give the reason (at least 5 characters)'; END IF;

  IF p_status = 'OPEN' THEN
    IF b.expiry_date IS NOT NULL AND b.expiry_date < CURRENT_DATE THEN
      RAISE EXCEPTION 'Batch % expired on %: it cannot be released for sale', b.batch_number, b.expiry_date;
    END IF;
    UPDATE batch_register SET status = 'OPEN', released_date = CURRENT_DATE,
           quarantine_reason = COALESCE(quarantine_reason || ' | ', '') || 'Released: ' || btrim(p_reason),
           updated_by = auth.uid(), updated_at = now()
     WHERE id = b.id RETURNING * INTO b;
  ELSE
    UPDATE batch_register SET status = p_status::batch_status_enum, quarantine_date = CURRENT_DATE, released_date = NULL,
           quarantine_reason = p_status || ': ' || btrim(p_reason),
           updated_by = auth.uid(), updated_at = now()
     WHERE id = b.id RETURNING * INTO b;
  END IF;
  RETURN b;
END $$;

REVOKE ALL ON FUNCTION public.update_batch_details(uuid, date, date, text, text, text),
                       public.set_batch_status(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_batch_details(uuid, date, date, text, text, text),
                          public.set_batch_status(uuid, text, text) TO authenticated;
