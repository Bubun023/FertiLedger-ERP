-- ============================================================
-- Migration 101: "today" is the Indian date everywhere. The database runs in UTC, so CURRENT_DATE is still yesterday from midnight
-- to 5:30 in the morning in India: an entry made then got yesterday's date (or last month's), today's date was refused as
-- "in the future", and ageing and expiry were a day behind.
--   * use_ist_dates() puts ist_today() in place of CURRENT_DATE in all functions, views and column defaults, and takes the day of a
--     moment (..._at::date) in Indian time. Run it again after adding a function or view that uses CURRENT_DATE (e2e_dates.sql checks).
-- No entry already made is changed. Needs 075. Safe to run twice.
-- ============================================================
CREATE OR REPLACE FUNCTION public.use_ist_dates() RETURNS integer LANGUAGE plpgsql SET search_path = public AS $$
DECLARE r record; n int := 0;
  today constant text := '\mCURRENT' || '_DATE\M';                       -- in two pieces, so that this function is not rewritten itself
  moment constant text := '\(?\m((\w+\.)?\w+_at)\)?::da' || 'te\M';
BEGIN
  FOR r IN SELECT pg_get_functiondef(p.oid) AS def FROM pg_proc p
            WHERE p.pronamespace = 'public'::regnamespace AND p.prokind IN ('f', 'p')
              AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e') LOOP
    CONTINUE WHEN r.def !~* today AND r.def !~* moment;
    EXECUTE regexp_replace(regexp_replace(r.def, today, 'public.ist_today()', 'gi'), moment, '(\1 AT TIME ZONE ''Asia/Kolkata'')::date', 'gi');
    n := n + 1;
  END LOOP;
  FOR r IN SELECT c.relname, c.reloptions, pg_get_viewdef(c.oid) AS def FROM pg_class c
            WHERE c.relnamespace = 'public'::regnamespace AND c.relkind = 'v'
              AND NOT EXISTS (SELECT 1 FROM pg_depend d WHERE d.classid = 'pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e') LOOP
    CONTINUE WHEN r.def !~* today AND r.def !~* moment;
    -- the options (security_invoker) are lost unless they are given again
    EXECUTE format('CREATE OR REPLACE VIEW public.%I %s AS %s', r.relname, 'WITH (' || array_to_string(r.reloptions, ', ') || ')',
      regexp_replace(regexp_replace(r.def, today, 'public.ist_today()', 'gi'), moment, '(\1 AT TIME ZONE ''Asia/Kolkata'')::date', 'gi'));
    n := n + 1;
  END LOOP;
  FOR r IN SELECT c.relname, a.attname, pg_get_expr(d.adbin, d.adrelid) AS def FROM pg_attrdef d JOIN pg_class c ON c.oid = d.adrelid
             JOIN pg_attribute a ON a.attrelid = d.adrelid AND a.attnum = d.adnum
            WHERE c.relnamespace = 'public'::regnamespace AND c.relkind IN ('r', 'p') AND pg_get_expr(d.adbin, d.adrelid) ~* today LOOP
    EXECUTE format('ALTER TABLE public.%I ALTER COLUMN %I SET DEFAULT %s', r.relname, r.attname, regexp_replace(r.def, today, 'public.ist_today()', 'gi'));
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.use_ist_dates() FROM PUBLIC, anon, authenticated;
SELECT public.use_ist_dates() AS places_changed;
