// The API's "missing column / table / function" errors mean the site's database has not had the latest migration.
// Tell the user that, instead of a message about a "schema cache".
const MISSING = [
  /Could not find the '([^']+)' column of '([^']+)' in the schema cache/i,
  /Could not find the (?:table|function) '?(?:public\.)?([\w.]+)[^]*in the schema cache/i,
  /column "?([\w.]+)"? (?:of relation "?\w+"? )?does not exist/i,
  /relation "?([\w.]+)"? does not exist/i,
];

export function isMissingUpdate(message: string): boolean {
  return MISSING.some((re) => re.test(message));
}

export function dbErrorMessage(err: unknown, fallback: string): string {
  const msg = err instanceof Error ? err.message : fallback;
  for (const re of MISSING) {
    const m = re.exec(msg);
    if (m) {
      const what = m[2] ? `${m[2]}.${m[1]}` : m[1];
      return `This site's database is missing an update (${what}), so nothing was saved or loaded. An admin can see what is missing under Administration > System Check.`;
    }
  }
  return msg;
}
