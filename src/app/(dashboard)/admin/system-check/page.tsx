import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getSystemCheck } from "@/actions/system-check";
import { cn } from "@/lib/utils";

export const metadata: Metadata = { title: "System Check" };
export const dynamic = "force-dynamic";

export default async function SystemCheckPage() {
  try { await getUserContext(); } catch { redirect("/login"); }
  const check = await getSystemCheck();
  if (!check) return <p className="card p-8 text-sm text-ink-muted max-w-xl mx-auto">Only a Super Admin or Branch Admin can open this page.</p>;

  const missing = Array.from(new Set(check.rows.filter((r) => r.status === "MISSING").map((r) => r.migration)));
  const errors = check.rows.filter((r) => r.status === "ERROR").length;
  return (
    <div className="max-w-4xl mx-auto space-y-6">
      <div className="page-header">
        <div>
          <h1 className="page-title">System Check</h1>
          <p className="page-subtitle">Which database this site uses, and whether it has every update.</p>
        </div>
      </div>
      <div className="card p-5 space-y-2 text-sm">
        <p>Supabase project: <span className="font-mono font-semibold">{check.project}</span></p>
        {missing.length > 0 ? (
          <p className="text-danger-600">
            Missing migrations: <strong>{missing.join(", ")}</strong>. Open project <span className="font-mono">{check.project}</span> in
            Supabase (its address contains this id), run these files in number order in the SQL Editor, then reload this page.
          </p>
        ) : errors > 0 ? (
          <p className="text-danger-600">{errors} check{errors === 1 ? "" : "s"} could not be completed; see below.</p>
        ) : (
          <p className="text-leaf-700">All updates checked here are installed.</p>
        )}
      </div>
      <div className="card overflow-x-auto">
        <table className="data-table w-full text-sm">
          <thead><tr><th>Migration</th><th>Update</th><th>Checked</th><th>Result</th></tr></thead>
          <tbody>
            {check.rows.map((r) => (
              <tr key={r.object}>
                <td className="font-mono">{r.migration}</td>
                <td>{r.what}</td>
                <td className="font-mono text-xs">{r.object}</td>
                <td>
                  <span className={cn(r.status === "OK" ? "badge-success" : "badge-danger")}>
                    {r.status === "OK" ? "Installed" : r.status === "MISSING" ? "Missing" : "Could not check"}
                  </span>
                  {r.status === "ERROR" && <p className="text-xs text-ink-muted mt-1">{r.detail}</p>}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </div>
  );
}
