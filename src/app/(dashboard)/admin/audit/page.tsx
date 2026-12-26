import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getAuditLog, getAuditPeople } from "@/actions/audit";
import { getUserContext } from "@/actions/context";
import { createClient } from "@/lib/supabase/server";
import { dbErrorMessage } from "@/lib/db-error";
import LoadError from "@/components/LoadError";
import AuditClient from "./AuditClient";

export const metadata: Metadata = { title: "Audit Log" };
export const dynamic = "force-dynamic";

const load = () => Promise.all([getAuditLog(), getAuditPeople()]);

export default async function AuditLogPage() {
  try { await getUserContext(); } catch { redirect("/login"); }
  const { data: allowed } = await createClient().rpc("has_permission", { p_module: "audit_log", p_action: "read" });
  if (allowed === false) {
    return (
      <div className="page-container">
        <h1 className="page-title">Audit Log</h1>
        <p className="card mt-4 p-6 text-sm text-ink-muted">Only a Super Admin or Branch Admin can open the audit log.</p>
      </div>
    );
  }
  let data: Awaited<ReturnType<typeof load>>;
  try { data = await load(); }
  catch (e) { return <LoadError title="Audit Log" message={dbErrorMessage(e, "Please try again.")} />; }
  return <AuditClient first={data[0]} people={data[1]} />;
}
