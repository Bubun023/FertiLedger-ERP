-- ============================================================
-- Migration 092: faster rights checks. Nobody may see or do anything more or less than before.
--   * Every table rule asks get_tenant_id() for every row, and the function decoded the login again for every user of the
--     company it looked at: the morning checklist took 6 seconds for the staff. The login is now read once per call.
--   * The table rules ask once per query instead of once per row.
-- Needs 089. Safe to run twice. Moves no data.
-- ============================================================
CREATE OR REPLACE FUNCTION public.get_tenant_id() RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT p.tenant_id
    FROM public.user_profiles p
   WHERE p.id = (SELECT auth.uid())
     AND EXISTS (SELECT 1 FROM public.user_roles r WHERE r.user_id = p.id AND r.tenant_id = p.tenant_id)
$$;

CREATE OR REPLACE FUNCTION public._my_org() RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT organisation_id FROM user_roles WHERE user_id = (SELECT auth.uid()) AND tenant_id = (SELECT public.get_tenant_id())
     AND organisation_id IS NOT NULL ORDER BY created_at LIMIT 1
$$;

CREATE OR REPLACE FUNCTION public.has_any_role(p_roles text[]) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (SELECT 1 FROM user_roles ur JOIN roles r ON r.id = ur.role_id
                  WHERE ur.user_id = (SELECT auth.uid()) AND (r.name = ANY (p_roles) OR r.acts_as && p_roles))
$$;

CREATE OR REPLACE FUNCTION public.has_permission(p_module text, p_action text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM user_roles ur
      JOIN role_permissions rp ON rp.role_id = ur.role_id
      JOIN permissions p ON p.id = rp.permission_id
     WHERE ur.user_id = (SELECT auth.uid()) AND p.module = p_module AND p.action = p_action)
$$;

CREATE OR REPLACE FUNCTION public.is_tenant_admin() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.user_roles ur JOIN public.roles r ON r.id = ur.role_id
     WHERE ur.user_id = (SELECT auth.uid()) AND r.name IN ('SUPER_ADMIN', 'BRANCH_ADMIN'))
$$;

/** Table rules: get_tenant_id() -> (SELECT get_tenant_id()), asked once per query. Run it again after adding tables; returns how many it changed. */
CREATE OR REPLACE FUNCTION public.speed_up_policies() RETURNS integer LANGUAGE plpgsql SET search_path = public AS $$
DECLARE r record; n int := 0;
  slow constant text := '(?<!SELECT )(?:public\.)?get_tenant_id\(\)';
  fast constant text := '(SELECT public.get_tenant_id())';
BEGIN
  FOR r IN SELECT tablename, policyname, qual, with_check FROM pg_policies
            WHERE schemaname = 'public' AND (qual ~ slow OR with_check ~ slow) LOOP
    EXECUTE format('ALTER POLICY %I ON public.%I', r.policyname, r.tablename)
      || COALESCE(' USING (' || regexp_replace(r.qual, slow, fast, 'g') || ')', '')
      || COALESCE(' WITH CHECK (' || regexp_replace(r.with_check, slow, fast, 'g') || ')', '');
    n := n + 1;
  END LOOP;
  RETURN n;
END $$;
REVOKE ALL ON FUNCTION public.speed_up_policies() FROM PUBLIC, anon, authenticated;
SELECT public.speed_up_policies() AS rules_changed;
