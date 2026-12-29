-- ============================================================
-- Migration 091: two FMS (MFMS) IDs for a shop that is wholesaler and retailer (client, 2026-12-30).
--   * parties.mfms_id stays the main ID: the wholesale one, or the only one.
--   * parties.mfms_id_retail: the retail ID (the same as mfms_id for a shop that is only a retailer; NULL = not told apart yet).
--   * Names, the sales export and the list of invoices waiting for a DD number show both ("1234567/2345678").
--   * The duplicate check compares both IDs.
-- Needs 090. Safe to run twice.
-- ============================================================
CREATE OR REPLACE FUNCTION public._patch_function(p_fn regprocedure, p_at text, p_new text) RETURNS void LANGUAGE plpgsql AS $$
DECLARE d text := pg_get_functiondef(p_fn); n int;
BEGIN
  IF position(p_new IN d) > 0 THEN RETURN; END IF;       -- already done
  n := (length(d) - length(replace(d, p_at, ''))) / length(p_at);
  IF n <> 1 THEN RAISE EXCEPTION '% has changed (% times): %', p_fn, n, p_at; END IF;
  EXECUTE replace(d, p_at, p_new);
END $$;

ALTER TABLE parties ADD COLUMN IF NOT EXISTS mfms_id_retail text;
COMMENT ON COLUMN parties.mfms_id_retail IS 'Retail FMS ID; equals mfms_id when it is the only one; NULL = not told apart yet';
ALTER TABLE parties DROP CONSTRAINT IF EXISTS parties_mfms_id_retail_format;
ALTER TABLE parties ADD CONSTRAINT parties_mfms_id_retail_format CHECK (mfms_id_retail IS NULL OR mfms_id_retail ~ '^[0-9]{6,7}$');

/** Both FMS IDs of a party in one text; one ID when there is only one. Mirrored by fmsIdText (src/lib/party-master.ts). */
CREATE OR REPLACE FUNCTION public._party_fms_ids(p_main text, p_retail text) RETURNS text
LANGUAGE sql IMMUTABLE SET search_path = public AS $$
  SELECT CASE WHEN p_main IS NULL THEN p_retail WHEN p_retail IS NULL OR p_retail = p_main THEN p_main ELSE p_main || '/' || p_retail END
$$;
GRANT EXECUTE ON FUNCTION public._party_fms_ids(text, text) TO authenticated;

SELECT _patch_function('trg_party_derive()', a, n) FROM (VALUES
  ($a$NEW.mfms_id := NULLIF(btrim(NEW.mfms_id), '');$a$,
   $n$NEW.mfms_id_retail := NULLIF(btrim(NEW.mfms_id_retail), ''); NEW.mfms_id := COALESCE(NULLIF(btrim(NEW.mfms_id), ''), NEW.mfms_id_retail);$n$),
  ($a$NEW.mfms_id, NEW.loa_applicable);$a$, $n$public._party_fms_ids(NEW.mfms_id, NEW.mfms_id_retail), NEW.loa_applicable);$n$),
  ($a$NEW.gst_proprietor_name, NEW.mfms_id);$a$, $n$NEW.gst_proprietor_name, public._party_fms_ids(NEW.mfms_id, NEW.mfms_id_retail));$n$)) x(a, n);
SELECT _patch_function('trg_licence_party_display()', $a$p.addr_village, p.mfms_id, p.loa_applicable)$a$,
  $n$p.addr_village, public._party_fms_ids(p.mfms_id, p.mfms_id_retail), p.loa_applicable)$n$);
SELECT _patch_function((SELECT oid::regprocedure FROM pg_proc WHERE proname = 'rpt_sales_export' AND pronamespace = 'public'::regnamespace),
  $a$pa.mfms_id AS mid$a$, $n$public._party_fms_ids(pa.mfms_id, pa.mfms_id_retail) AS mid$n$);
SELECT _patch_function('_party_issues(parties)', a, n) FROM (VALUES
  ($a$CASE WHEN o.mfms_id = p.mfms_id THEN$a$, $n$CASE WHEN ARRAY[o.mfms_id, o.mfms_id_retail] && ARRAY[p.mfms_id, p.mfms_id_retail] THEN$n$),
  ($a$AND (o.mfms_id = p.mfms_id OR$a$, $n$AND (ARRAY[o.mfms_id, o.mfms_id_retail] && ARRAY[p.mfms_id, p.mfms_id_retail] OR$n$)) x(a, n);

DO $do$
DECLARE d text := pg_get_viewdef('vw_mfms_pending'::regclass);
BEGIN
  IF d LIKE '%mfms_id_retail%' THEN RETURN; END IF;
  IF position('pa.mfms_id,' IN d) = 0 THEN RAISE EXCEPTION 'vw_mfms_pending has changed'; END IF;
  EXECUTE 'CREATE OR REPLACE VIEW vw_mfms_pending WITH (security_invoker = true) AS '
    || replace(d, 'pa.mfms_id,', 'public._party_fms_ids(pa.mfms_id, pa.mfms_id_retail) AS mfms_id,');
END $do$;

DROP FUNCTION public._patch_function(regprocedure, text, text);
NOTIFY pgrst, 'reload schema';
SELECT count(*) AS parties_with_fms_id FROM parties WHERE mfms_id IS NOT NULL;
