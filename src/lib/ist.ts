// "Today" in India. Servers (Vercel, Postgres) run in UTC: from midnight to 5:30 in the morning their date is still yesterday's.
// Work out every default date with these, never with new Date().toISOString(), getMonth() or getFullYear(). In SQL: ist_today().

/** Today in India, whatever the clock zone of the server or the browser. */
export function istToday(now: Date = new Date()): string {
  return new Date(now.getTime() + 5.5 * 3600_000).toISOString().slice(0, 10);
}
const utc = (y: number, m: number, d: number) => new Date(Date.UTC(y, m, d)).toISOString().slice(0, 10);
const part = (day: string): [number, number, number] => [Number(day.slice(0, 4)), Number(day.slice(5, 7)) - 1, Number(day.slice(8, 10))];

export function addDays(day: string, n: number): string { const [y, m, d] = part(day); return utc(y, m, d + n); }
/** Whole days from one date to another (negative when `to` is earlier). */
export const daysBetween = (from: string, to: string): number => Math.round((Date.parse(to) - Date.parse(from)) / 864e5);
export const monthStart = (day: string = istToday()): string => `${day.slice(0, 7)}-01`;
/** First and last day of the month before. */
export function lastMonth(day: string = istToday()): { from: string; to: string } {
  const [y, m] = part(day); return { from: utc(y, m - 1, 1), to: utc(y, m, 0) };
}
/** 1 April of the financial year a date is in. */
export function fyStart(day: string = istToday()): string { const [y, m] = part(day); return `${m >= 3 ? y : y - 1}-04-01`; }
