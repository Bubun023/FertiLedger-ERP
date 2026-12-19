-- 055: root tenant tables read the tenant through get_tenant_id(), not tenant_id().
--
-- tenant_id() reads a top-level "tenant_id" claim from the JWT. Nothing in this
-- project sets that claim (no custom access-token hook; app_metadata is nested
-- under "app_metadata"), so it is NULL for every user. Policies that still call it
-- hide a user's own role / organisation rows, and the app shows "Account not set up".
--
-- get_tenant_id() (054) is SECURITY DEFINER and returns the tenant only when the
-- user holds a role, so it is the same tenant check every other table uses.
--
-- Policy names differ between databases built from different migration histories,
-- so this finds the affected policies by their definition, on the root tables only.

DO $$
DECLARE
  p RECORD;
  stmt TEXT;
BEGIN
  FOR p IN
    SELECT tablename, policyname, qual, with_check
      FROM pg_policies
     WHERE schemaname = 'public'
       AND tablename IN ('tenants', 'organisations', 'branches', 'financial_years',
                         'invoice_series', 'roles', 'role_permissions',
                         'user_profiles', 'user_roles')
       AND (qual LIKE '%tenant_id()%' OR with_check LIKE '%tenant_id()%')
  LOOP
    -- Only a bare tenant_id() is rewritten; an existing get_tenant_id() is left alone.
    -- Each clause is added only if the policy has it (INSERT policies have no USING).
    stmt := format('ALTER POLICY %I ON public.%I', p.policyname, p.tablename);
    IF p.qual IS NOT NULL THEN
      stmt := stmt || format(' USING (%s)',
        regexp_replace(p.qual, '(^|[^a-z_])tenant_id\(\)', '\1get_tenant_id()', 'g'));
    END IF;
    IF p.with_check IS NOT NULL THEN
      stmt := stmt || format(' WITH CHECK (%s)',
        regexp_replace(p.with_check, '(^|[^a-z_])tenant_id\(\)', '\1get_tenant_id()', 'g'));
    END IF;
    EXECUTE stmt;
    RAISE NOTICE 'repointed %.%', p.tablename, p.policyname;
  END LOOP;
END $$;
