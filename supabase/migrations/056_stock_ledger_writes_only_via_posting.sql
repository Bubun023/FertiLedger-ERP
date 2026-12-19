-- 056: stock_ledger is written only by the posting functions (SECURITY DEFINER).
--
-- 020 let any tenant user INSERT into stock_ledger directly (policy stock_ledger_tenant_insert).
-- That bypassed the posting engine: a stock movement could be recorded with no journal entry,
-- so stock on hand would stop matching GL 1020 (Stock-in-Trade).
--
-- Every posting path is a SECURITY DEFINER function, which runs as the table owner and is not
-- affected by row-level security, so removing this policy does not stop posting. Direct inserts
-- from the app (src/actions/stock-ledger.ts, src/actions/batches.ts) are not reachable from any
-- screen, and now fail on purpose.
--
-- SELECT stays tenant-scoped. UPDATE and DELETE were already denied (stock_ledger_no_update/_no_delete).

DROP POLICY IF EXISTS "stock_ledger_tenant_insert" ON public.stock_ledger;
