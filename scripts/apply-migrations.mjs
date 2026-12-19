#!/usr/bin/env node
/**
 * Applies every supabase/migrations/*.sql file, in order, to a Postgres database.
 *
 * Usage (the connection string stays in your shell, never in the code):
 *   PowerShell:  $env:DATABASE_URL = "postgresql://postgres.<ref>:<password>@<host>:5432/postgres"
 *                node scripts/apply-migrations.mjs
 *
 * - Each file runs in its own transaction; a failing file is rolled back and the run stops.
 * - Use the Supabase "Session pooler" or "Direct" connection (port 5432), not the transaction pooler.
 * - Run it against an EMPTY database. Files are not idempotent and are not tracked.
 * - Requires the `pg` package: npm install --no-save pg
 */
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
let pg;
try {
  pg = require("pg");
} catch {
  console.error("The 'pg' package is missing. Run: npm install --no-save pg");
  process.exit(1);
}

const url = process.env.DATABASE_URL;
if (!url) {
  console.error("Set DATABASE_URL first (see the header of this file).");
  process.exit(1);
}

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const dir = path.join(root, "supabase", "migrations");
// Optional: pass a migration number to run just that file, e.g. `node scripts/apply-migrations.mjs 055`
const only = process.argv[2];
const files = fs
  .readdirSync(dir)
  .filter((f) => /^\d+_.*\.sql$/.test(f))
  .filter((f) => !only || f.startsWith(`${only}_`))
  .sort();
if (files.length === 0) {
  console.error(`No migration matches "${only}".`);
  process.exit(1);
}

const client = new pg.Client({ connectionString: url, ssl: { rejectUnauthorized: false } });
await client.connect();

const { rows } = await client.query("select current_user, version()");
console.log(`connected as ${rows[0].current_user}; applying ${files.length} migrations`);

for (const file of files) {
  const sql = fs.readFileSync(path.join(dir, file), "utf8");
  process.stdout.write(`  ${file} ... `);
  try {
    await client.query("BEGIN");
    await client.query(sql);
    await client.query("COMMIT");
    console.log("ok");
  } catch (err) {
    await client.query("ROLLBACK").catch(() => {});
    console.log("FAILED");
    console.error(`\n${file} failed and was rolled back:\n${err.message}`);
    if (err.position) console.error(`(near character ${err.position} of the file)`);
    await client.end();
    process.exit(1);
  }
}

await client.end();
console.log("all migrations applied");
