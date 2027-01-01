-- ============================================================
-- Migration 101: "today" is the Indian date, whatever the time zone of the database or the connection.
-- ============================================================
\set ON_ERROR_STOP on
CREATE FUNCTION public.t101_eq(label text, got text, want text) RETURNS void LANGUAGE plpgsql AS $$ BEGIN
  IF got IS DISTINCT FROM want THEN RAISE EXCEPTION 'FAIL [%]: got %, want %', label, got, want; END IF; RAISE NOTICE 'ok   %  = %', label, got; END $$;

SELECT t101_eq('no function, view or default takes the UTC date (new one? run use_ist_dates())', (
  SELECT string_agg(what, ', ') FROM (
    SELECT proname::text AS what FROM pg_proc p WHERE pronamespace = 'public'::regnamespace AND prokind IN ('f', 'p')
       AND pg_get_functiondef(oid) ~* '\mcurrent_date\M|\w_at\)?::date|now\(\)::date|to_char\(now\(\)|''today'''
    UNION ALL SELECT relname FROM pg_class WHERE relnamespace = 'public'::regnamespace AND relkind IN ('v', 'm')
       AND pg_get_viewdef(oid) ~* '\mcurrent_date\M|\w_at\)?::date|now\(\)::date'
    UNION ALL SELECT adrelid::regclass::text FROM pg_attrdef WHERE pg_get_expr(adbin, adrelid) ~* '\mcurrent_date\M|now\(\)::date'
       AND adrelid IN (SELECT oid FROM pg_class WHERE relnamespace = 'public'::regnamespace)) x), NULL);
SELECT t101_eq('a second run changes nothing', use_ist_dates()::text, '0');
SELECT t101_eq('users cannot call it', has_function_privilege('authenticated', 'use_ist_dates()', 'execute')::text, 'false');
SELECT t101_eq('every view still follows the table rules', (SELECT string_agg(relname, ', ') FROM pg_class
  WHERE relnamespace = 'public'::regnamespace AND relkind = 'v' AND NOT COALESCE(reloptions @> '{security_invoker=true}' OR reloptions @> '{security_invoker=on}', false)
    AND relname IN (SELECT viewname FROM pg_views WHERE schemaname = 'public' AND definition ~ 'ist_today')), NULL);

-- a new function, view and table are put right
CREATE TABLE public.t101 (id int, d date DEFAULT CURRENT_DATE, made_at timestamptz DEFAULT now());
CREATE VIEW public.t101_v WITH (security_invoker = true) AS SELECT id, CURRENT_DATE AS today, made_at::date AS made_on FROM public.t101;
CREATE FUNCTION public.t101_f() RETURNS date LANGUAGE sql STABLE AS $$ SELECT CURRENT_DATE $$;
SELECT t101_eq('three places changed', use_ist_dates()::text, '3');
SELECT t101_eq('the view keeps its option', (SELECT reloptions::text FROM pg_class WHERE relname = 't101_v'), '{security_invoker=true}');

-- 14 hours ahead of UTC and 12 behind: at any moment one of the two has another date than India
SELECT t101_eq('the two zones have different dates', ((now() AT TIME ZONE 'Pacific/Kiritimati')::date <> (now() AT TIME ZONE 'Etc/GMT+12')::date)::text, 'true');
SET timezone = 'Pacific/Kiritimati';
INSERT INTO t101 (id) VALUES (1);
INSERT INTO t101 (id, made_at) VALUES (2, '2026-12-31 18:29:59+00'), (3, '2026-12-31 18:30:00+00');
SELECT t101_eq('ahead: function, default and view', (SELECT concat_ws(' ', t101_f() - ist_today(), d - ist_today(), today - ist_today()) FROM t101 JOIN t101_v USING (id) WHERE id = 1), '0 0 0');
SET timezone = 'Etc/GMT+12';
INSERT INTO t101 (id) VALUES (4);
SELECT t101_eq('behind: function, default and view', (SELECT concat_ws(' ', t101_f() - ist_today(), d - ist_today(), today - ist_today()) FROM t101 JOIN t101_v USING (id) WHERE id = 4), '0 0 0');
SELECT t101_eq('23:59:59 and 00:00 in India', (SELECT string_agg(made_on::text, ' ' ORDER BY id) FROM t101_v WHERE id IN (2, 3)), '2026-12-31 2027-01-01');
SELECT t101_eq('a farmer sale number takes the Indian year', split_part(generate_fs_number(gen_random_uuid(), gen_random_uuid()), '-', 2), to_char(ist_today(), 'YYYY'));
RESET timezone;
DROP VIEW t101_v; DROP TABLE t101; DROP FUNCTION t101_f(); DROP FUNCTION t101_eq(text, text, text);
