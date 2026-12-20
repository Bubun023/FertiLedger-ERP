-- ============================================================
-- Fertilizer sale eligibility (migrations 057 + 058). Paste into the SQL Editor of the
-- project the app uses. Everything runs inside ONE transaction and is ROLLED BACK at the
-- end, so no test rows are left behind.
--
-- It uses the first tenant that has a SUPER_ADMIN role. Run it only where that is intended.
-- ============================================================

BEGIN;

-- ── Preflight: say exactly what is missing instead of failing on a fixture ──
DO $$
DECLARE
  missing TEXT := '';
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'products' AND column_name = 'product_code') THEN
    missing := missing || E'\n  - products.product_code (migration 012): this database does not have the full schema. '
                       || 'Check that the SQL Editor is open on the SAME project as NEXT_PUBLIC_SUPABASE_URL.';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'licences' AND column_name = 'verification_status') THEN
    missing := missing || E'\n  - licences.verification_status (migration 016)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'parties' AND column_name = 'fert_authorization') THEN
    missing := missing || E'\n  - parties.fert_authorization (migration 057)';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns
                  WHERE table_schema = 'public' AND table_name = 'parties' AND column_name = 'district') THEN
    missing := missing || E'\n  - parties.district (migration 058)';
  END IF;
  IF to_regprocedure('public.sale_eligibility(uuid,uuid,date)') IS NULL THEN
    missing := missing || E'\n  - function sale_eligibility (migration 057)';
  END IF;
  IF missing <> '' THEN
    RAISE EXCEPTION 'Cannot run the eligibility test, missing:%', missing;
  END IF;
  RAISE NOTICE 'ok   preflight: schema has migrations 012, 016, 057 and 058';
END $$;

DO $$
DECLARE
  t UUID; o UUID;
  pid_fert UUID; pid_other UUID; party UUID; lic UUID; lic2 UUID;
  r RECORD;
  def TEXT;
BEGIN
  SELECT ur.tenant_id, ur.organisation_id INTO t, o
    FROM user_roles ur JOIN roles ro ON ro.id = ur.role_id
   WHERE ro.name = 'SUPER_ADMIN' AND ur.organisation_id IS NOT NULL
   LIMIT 1;
  IF t IS NULL THEN RAISE EXCEPTION 'No SUPER_ADMIN with an organisation found - nothing to test on'; END IF;

  -- fixtures (base columns only; everything else has defaults)
  INSERT INTO products (tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate)
  VALUES (t, o, 'TEST Urea 45kg ' || gen_random_uuid(), 'FERTILIZER', '3102', 'BAG', 5)
  RETURNING id INTO pid_fert;
  INSERT INTO products (tenant_id, organisation_id, name, category, hsn_code, unit_of_measure, gst_rate)
  VALUES (t, o, 'TEST Tool ' || gen_random_uuid(), 'OTHER', '8201', 'NOS', 18)
  RETURNING id INTO pid_other;

  INSERT INTO parties (tenant_id, organisation_id, name, party_type, gstin, district, fert_authorization)
  VALUES (t, o, 'TEST Dealer ' || gen_random_uuid(), 'CUSTOMER', NULL, 'Pune', 'WHOLESALER')
  RETURNING id INTO party;

  -- case 1: wholesaler with no licence -> BLOCK
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'BLOCK' THEN RAISE EXCEPTION 'FAIL no licence: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   no licence -> BLOCK';

  -- case 2: non-fertilizer product -> ALLOW regardless
  SELECT * INTO r FROM sale_eligibility(party, pid_other, CURRENT_DATE);
  IF r.verdict <> 'ALLOW' THEN RAISE EXCEPTION 'FAIL non-controlled product: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   non-fertilizer product -> ALLOW';

  -- case 3: valid, verified licence -> ALLOW (category typed in mixed case)
  INSERT INTO licences (tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                        entity_type, entity_id, verification_status, status, approved_categories)
  VALUES (t, o, 'TEST-WH-' || gen_random_uuid(), 'FERTILIZER_WHOLESALE', CURRENT_DATE - 30, CURRENT_DATE + 365,
          'PARTY', party, 'VERIFIED', 'ACTIVE', ARRAY[' Fertilizer'])
  RETURNING id INTO lic;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'ALLOW' THEN RAISE EXCEPTION 'FAIL valid licence: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   valid verified licence -> ALLOW';

  -- case 4: same licence, not yet verified -> HOLD
  UPDATE licences SET verification_status = 'PENDING_VERIFICATION' WHERE id = lic;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'HOLD' THEN RAISE EXCEPTION 'FAIL unverified: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   unverified licence -> HOLD';
  UPDATE licences SET verification_status = 'VERIFIED' WHERE id = lic;

  -- case 5: expired -> BLOCK
  UPDATE licences SET valid_to = CURRENT_DATE - 1, status = 'EXPIRED' WHERE id = lic;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'BLOCK' THEN RAISE EXCEPTION 'FAIL expired: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   expired licence -> BLOCK';
  UPDATE licences SET valid_to = CURRENT_DATE + 365, status = 'ACTIVE' WHERE id = lic;

  -- case 6: suspended -> BLOCK
  UPDATE licences SET status = 'SUSPENDED' WHERE id = lic;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'BLOCK' THEN RAISE EXCEPTION 'FAIL suspended: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   suspended licence -> BLOCK';
  UPDATE licences SET status = 'ACTIVE' WHERE id = lic;

  -- case 7: category outside licence -> BLOCK
  UPDATE licences SET approved_categories = ARRAY['PESTICIDE'] WHERE id = lic;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'BLOCK' THEN RAISE EXCEPTION 'FAIL category: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   category outside licence -> BLOCK';
  UPDATE licences SET approved_categories = NULL WHERE id = lic;

  -- case 8: district outside licence coverage -> BLOCK; inside (any case/spaces) -> ALLOW
  UPDATE licences SET approved_districts = ARRAY['Nashik'] WHERE id = lic;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);   -- party district is Pune
  IF r.verdict <> 'BLOCK' THEN RAISE EXCEPTION 'FAIL district: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   district outside coverage -> BLOCK';
  UPDATE licences SET approved_districts = ARRAY['Nashik', ' PUNE '] WHERE id = lic;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'ALLOW' THEN RAISE EXCEPTION 'FAIL district inside: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   district inside coverage -> ALLOW';

  -- case 9: licence linked the OLD way (party_id only) still counts
  UPDATE licences SET is_active = false WHERE id = lic;
  INSERT INTO licences (tenant_id, organisation_id, licence_number, licence_type, valid_from, valid_to,
                        entity_type, party_id, verification_status, status)
  VALUES (t, o, 'TEST-OLD-' || gen_random_uuid(), 'FERTILIZER', CURRENT_DATE - 30, CURRENT_DATE + 365,
          'ORGANISATION', party, 'VERIFIED', 'ACTIVE')
  RETURNING id INTO lic2;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'ALLOW' THEN RAISE EXCEPTION 'FAIL legacy party_id link: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   licence linked by party_id -> ALLOW';

  -- case 10: retail licence does not cover a wholesaler -> BLOCK
  UPDATE licences SET licence_type = 'FERTILIZER_RETAIL' WHERE id = lic2;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'BLOCK' THEN RAISE EXCEPTION 'FAIL wrong licence type: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   retail licence for a wholesaler -> BLOCK';

  -- case 11: unclassified party -> HOLD
  UPDATE parties SET fert_authorization = NULL WHERE id = party;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'HOLD' THEN RAISE EXCEPTION 'FAIL unclassified: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   unclassified party -> HOLD';

  -- case 12: farmer -> HOLD (farmer path, not a tax invoice)
  UPDATE parties SET fert_authorization = 'FARMER' WHERE id = party;
  SELECT * INTO r FROM sale_eligibility(party, pid_fert, CURRENT_DATE);
  IF r.verdict <> 'HOLD' THEN RAISE EXCEPTION 'FAIL farmer: got % (%)', r.verdict, r.reason; END IF;
  RAISE NOTICE 'ok   farmer -> HOLD';

  -- case 13: posting function calls the check, after the permission check
  def := pg_get_functiondef('public.post_sales_invoice(uuid)'::regprocedure);
  IF def NOT LIKE '%require_sale_eligibility%' THEN
    RAISE EXCEPTION 'FAIL post_sales_invoice is not wired to the eligibility check';
  END IF;
  IF position('require_permission' IN def) > 0
     AND position('require_sale_eligibility' IN def) < position('require_permission' IN def) THEN
    RAISE EXCEPTION 'FAIL eligibility runs before the permission check (apply migration 058)';
  END IF;
  IF (length(def) - length(replace(def, 'require_sale_eligibility', ''))) / length('require_sale_eligibility') <> 1 THEN
    RAISE EXCEPTION 'FAIL eligibility check appears more than once in post_sales_invoice';
  END IF;
  RAISE NOTICE 'ok   post_sales_invoice calls require_sale_eligibility once, after require_permission';

  RAISE NOTICE '--- all eligibility checks passed (transaction will be rolled back)';
END $$;

ROLLBACK;
