#!/usr/bin/env node
/**
 * Runs a SQL test file (e.g. supabase/tests/eligibility.sql) against DATABASE_URL and prints
 * its NOTICE lines. The test files BEGIN ... ROLLBACK themselves, so nothing is kept.
 *
 *   PowerShell:  $env:DATABASE_URL = "postgresql://postgres.<ref>:<password>@<host>:5432/postgres"
 *                node scripts/run-sql-test.mjs supabase/tests/eligibility.sql
 *
 * Requires the `pg` package (see scripts/apply-migrations.mjs).
 */
import fs from "node:fs";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
let pg;
try {
  pg = require("pg");
} catch {
  console.error("The 'pg' package is missing. Install it outside the project and set NODE_PATH to its node_modules.");
  process.exit(1);
}

const file = process.argv[2];
if (!file) {
  console.error("Usage: node scripts/run-sql-test.mjs <file.sql>");
  process.exit(1);
}
if (!process.env.DATABASE_URL) {
  console.error("Set DATABASE_URL first (see the header of this file).");
  process.exit(1);
}

const client = new pg.Client({ connectionString: process.env.DATABASE_URL, ssl: { rejectUnauthorized: false } });
client.on("notice", (n) => console.log(n.message));
await client.connect();
try {
  await client.query(fs.readFileSync(file, "utf8"));
  console.log("TEST FINISHED WITHOUT ERRORS");
} catch (err) {
  console.error(`TEST FAILED: ${err.message}`);
  await client.query("ROLLBACK").catch(() => {});
  process.exitCode = 1;
}
await client.end();
