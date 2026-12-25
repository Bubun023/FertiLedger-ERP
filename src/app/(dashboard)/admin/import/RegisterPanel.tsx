"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { toast } from "sonner";
import { Download, Upload } from "lucide-react";
import { importRegisterDealers, type RegisterOutcome } from "@/actions/party-register";
import { downloadCsv } from "@/lib/csv-export";
import { istToday } from "@/lib/daily-work";
import { parseRegister, type ParsedRegister, type RegisterDealer, type RegisterIssue } from "@/lib/party-register";
import { formatDate } from "@/lib/utils";

const BATCH = 10;

export default function RegisterPanel() {
  const router = useRouter();
  const [file, setFile] = useState<{ name: string; reg: ParsedRegister } | null>(null);
  const [withPending, setWithPending] = useState(true);
  const [progress, setProgress] = useState<number | null>(null);
  const [outcomes, setOutcomes] = useState<RegisterOutcome[] | null>(null);
  const reg = file?.reg;
  const today = istToday();

  const dated = reg?.dealers.filter((d) => d.dates) ?? [];
  const pending = reg?.dealers.filter((d) => !d.dates) ?? [];
  const expired = dated.filter((d) => d.dates!.expiry_date < today);
  const chosen = withPending ? [...dated, ...pending] : dated;

  async function run() {
    const all: RegisterOutcome[] = [];
    setOutcomes(null);
    try {
      for (let i = 0; i < chosen.length; i += BATCH) {
        setProgress(i);
        const r = await importRegisterDealers(chosen.slice(i, i + BATCH));
        if ("error" in r) { toast.error(r.error); break; }
        all.push(...r.outcomes);
      }
    } catch {
      toast.error("The connection was lost. Import the same file again: dealers already added are skipped.");
    }
    setProgress(null);
    setOutcomes(all);
    router.refresh();
  }

  function corrections() {
    const rows: unknown[][] = [
      ...reg!.corrections.map((c) => [c.rows, c.loa, c.mfms_id, c.proprietor, c.concern, "Not imported", c.problem]),
      ...reg!.dealers.filter((d) => d.notes.length).map((d) => [d.rows, d.loa, d.mfms_id, d.proprietor_name, d.name, d.dates ? "Imported" : "LOA details missing", d.notes.join("; ")]),
      ...expired.map((d) => [d.rows, d.loa, d.mfms_id, d.proprietor_name, d.name, "LOA expired", `Expired on ${formatDate(d.dates!.expiry_date)}`]),
    ];
    downloadCsv("register-corrections.csv", ["Sl. no.", "LOA", "MFMS ID", "Proprietor", "Concern", "Status", "What to correct"], rows);
  }

  const count = (r: RegisterOutcome["result"]) => outcomes?.filter((o) => o.result === r).length ?? 0;
  const failed = outcomes?.filter((o) => o.result === "FAILED") ?? [];

  return (
    <div className="space-y-4">
      <p className="text-sm text-slate-600">
        Reads your O-form register as it is (sheet MAIN-OFORM saved as CSV). A dealer with several entries becomes one party, using the latest details, with the
        LOA number as party code. You can upload a corrected register again at any time: new dealers are added, and dealers already here only get newer LOA dates.
      </p>
      <label className="inline-flex cursor-pointer items-center gap-2 rounded-md border border-slate-300 bg-white px-3 py-2 text-sm hover:bg-slate-50 focus-within:ring-2 focus-within:ring-emerald-600">
        <Upload size={16} /> Choose register CSV
        <input type="file" accept=".csv,text/csv" className="sr-only" disabled={progress !== null}
          onChange={async (e) => {
            const f = e.target.files?.[0];
            e.target.value = "";
            if (f) { setOutcomes(null); setFile({ name: f.name, reg: parseRegister(await f.text()) }); }
          }} />
      </label>

      {reg?.error && <p className="text-sm text-red-700" role="alert">{reg.error}</p>}
      {reg && !reg.error && (
        <>
          <p className="text-sm font-medium">{file!.name}: {reg.rowCount} entries, {reg.dealers.length + reg.corrections.length} dealers</p>
          <ul className="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-4">
            <Tile n={dated.length} label="Ready, with LOA dates" note={expired.length ? `${expired.length} of these LOAs have expired` : undefined} />
            <Tile n={pending.length} label="LOA details missing" note="Can be added now; fertilizer stays blocked until the dates are entered" />
            <Tile n={reg.corrections.length} label="Need correction" note="Not imported" />
            <Tile n={reg.applicants.length} label="New licence applicants" note="Not imported: no LOA number yet" />
          </ul>
          <label className="flex items-center gap-2 text-sm">
            <input type="checkbox" checked={withPending} onChange={(e) => setWithPending(e.target.checked)} disabled={progress !== null} />
            Also add the {pending.length} dealers whose LOA details are missing
          </label>
          <div className="flex flex-wrap items-center gap-3">
            <button type="button" onClick={run} disabled={progress !== null || chosen.length === 0}
              className="rounded-md bg-emerald-600 px-4 py-2 text-sm font-medium text-white disabled:opacity-50">
              {progress === null ? `Import ${chosen.length} dealers` : `Importing… ${progress} of ${chosen.length}`}
            </button>
            <button type="button" onClick={corrections} className="inline-flex items-center gap-2 rounded-md border border-slate-300 bg-white px-3 py-2 text-sm hover:bg-slate-50">
              <Download size={16} /> Download correction list
            </button>
            {progress !== null && <span className="text-xs text-slate-500">Keep this page open until it finishes.</span>}
          </div>

          {outcomes && (
            <div className={`rounded-lg border p-3 text-sm ${failed.length || outcomes.length < chosen.length ? "border-amber-200 bg-amber-50" : "border-emerald-200 bg-emerald-50"}`} role="status">
              <p><b>{count("ADDED")}</b> added, <b>{count("LOA_UPDATED")}</b> given newer LOA dates, <b>{count("UNCHANGED")}</b> already up to date, <b>{failed.length}</b> not imported.
                {outcomes.length < chosen.length && " The import stopped early: import the same file again to continue."}</p>
              {failed.length > 0 && <ul className="mt-2 list-disc pl-5">{failed.map((f) => <li key={f.loa}><span className="font-mono">{f.loa}</span>: {f.message}</li>)}</ul>}
              {count("ADDED") > 0 && <p className="mt-2">New dealers wait for approval: on the Parties page choose &ldquo;Waiting for approval&rdquo; and approve them. The LOAs are unverified. An admin opens each party and ticks &ldquo;Verified&rdquo; after checking the original. The register has no GSTINs: add them on the party before invoicing registered dealers.</p>}
            </div>
          )}

          <IssueTable title="Need correction" rows={reg.corrections} />
          <PendingTable rows={pending} />
          <IssueTable title="New licence applicants" rows={reg.applicants} />
        </>
      )}
    </div>
  );
}

function Tile({ n, label, note }: { n: number; label: string; note?: string }) {
  return <li className="rounded-lg border border-slate-200 p-3"><span className="block text-2xl font-semibold tabular-nums">{n}</span>{label}{note && <span className="block text-xs text-slate-500">{note}</span>}</li>;
}

function Fold({ title, n, head, children }: { title: string; n: number; head: string[]; children: React.ReactNode }) {
  if (!n) return null;
  return (
    <details className="rounded-lg border border-slate-200">
      <summary className="cursor-pointer px-3 py-2 text-sm font-medium">{title} ({n})</summary>
      <div className="max-h-80 overflow-auto">
        <table className="data-table w-full text-sm"><thead><tr>{head.map((h) => <th key={h}>{h}</th>)}</tr></thead><tbody>{children}</tbody></table>
      </div>
    </details>
  );
}
const HEAD = ["Sl. no.", "LOA", "MFMS ID", "Dealer", "Problem"];
function IssueTable({ title, rows }: { title: string; rows: RegisterIssue[] }) {
  return <Fold title={title} n={rows.length} head={HEAD}>{rows.map((r) => (
    <tr key={r.rows}><td>{r.rows}</td><td className="font-mono">{r.loa || "—"}</td><td className="font-mono">{r.mfms_id || "—"}</td><td>{r.proprietor}{r.concern && r.concern !== r.proprietor && ` (${r.concern})`}</td><td>{r.problem}</td></tr>
  ))}</Fold>;
}
function PendingTable({ rows }: { rows: RegisterDealer[] }) {
  return <Fold title="LOA details missing" n={rows.length} head={HEAD}>{rows.map((r) => (
    <tr key={r.loa}><td>{r.rows}</td><td className="font-mono">{r.loa}</td><td className="font-mono">{r.mfms_id || "—"}</td><td>{r.proprietor_name} ({r.name})</td><td>{r.notes.join("; ")}</td></tr>
  ))}</Fold>;
}
