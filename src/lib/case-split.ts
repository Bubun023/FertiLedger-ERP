/**
 * Case / loose split for sale lines (migration 072): full cases leave the wholesale godown, the remaining loose
 * units leave the retail counter. Pure functions, shared by the order and invoice forms.
 */

export interface CaseSplit {
  /** number of full cases */
  cases: number;
  /** units in those full cases (cases x units per case) */
  caseUnits: number;
  /** units left over, sold loose */
  looseUnits: number;
}

const EPS = 1e-9;
const r3 = (n: number) => Math.round(n * 1000) / 1000;

/** Splits a quantity into full cases and loose units. Null when the product has no case size or the qty is invalid. */
export function splitCaseLoose(qty: number, unitsPerCase: number | null | undefined): CaseSplit | null {
  if (!unitsPerCase || unitsPerCase <= 0 || !Number.isFinite(qty) || qty <= 0) return null;
  const cases = Math.floor(qty / unitsPerCase + EPS);
  const caseUnits = r3(cases * unitsPerCase);
  return { cases, caseUnits, looseUnits: r3(qty - caseUnits) };
}

/** True when the quantity needs two locations (some full cases AND some loose units). */
export function needsSplit(qty: number, unitsPerCase: number | null | undefined): boolean {
  const s = splitCaseLoose(qty, unitsPerCase);
  return !!s && s.cases > 0 && s.looseUnits > 0;
}

/** "2 cases + 7 loose" / "3 cases" / "7 loose" for hints next to the quantity. */
export function describeSplit(qty: number, unitsPerCase: number | null | undefined): string | null {
  const s = splitCaseLoose(qty, unitsPerCase);
  if (!s) return null;
  const parts: string[] = [];
  if (s.cases) parts.push(`${s.cases} case${s.cases === 1 ? "" : "s"} (${s.caseUnits})`);
  if (s.looseUnits) parts.push(`${s.looseUnits} loose`);
  return parts.join(" + ");
}

/**
 * Turns one line into the lines to save: the full-case part keeps the line's (godown) location, the loose part goes
 * to the counter. Without a counter, a case size or a mixed quantity, the line is returned unchanged.
 */
export function splitLine<T extends { qty: number; locationId: string }>(
  line: T, unitsPerCase: number | null | undefined, counterLocationId: string | null | undefined,
): T[] {
  const s = splitCaseLoose(line.qty, unitsPerCase);
  if (!s || !counterLocationId || s.cases === 0 || s.looseUnits === 0) return [line];
  return [
    { ...line, qty: s.caseUnits },
    { ...line, qty: s.looseUnits, locationId: counterLocationId },
  ];
}
