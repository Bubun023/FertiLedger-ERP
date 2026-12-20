import type { Metadata } from "next";
import { getKycAccessLog, getKycRights, type KycLogRow, type KycRights } from "@/actions/farmers";
import KycPrivacyClient from "./KycPrivacyClient";

export const metadata: Metadata = { title: "Farmer KYC & Privacy — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function KycPrivacyPage() {
  let rights: KycRights | null = null;
  let log: KycLogRow[] = [];
  let error: string | null = null;
  try {
    [rights, log] = await Promise.all([getKycRights(), getKycAccessLog()]);
  } catch (e) {
    error = e instanceof Error ? e.message : "Could not load KYC privacy.";
  }
  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Farmer KYC &amp; Privacy</h1>
          <p className="page-subtitle">
            Full Aadhaar / PAN are stored encrypted (key held only by the server) and shown only as the last digits. Viewing a full
            number needs the &quot;unmasked farmer KYC&quot; permission and a reason; every view, change, export and deletion is logged
            here. Retention deletes stored numbers of farmers inactive for the set period; masked digits stay on statutory records.
          </p>
        </div>
      </div>
      {error || !rights ? <div className="card p-4 text-sm text-danger-600">Could not load: {error}</div>
                       : <KycPrivacyClient rights={rights} log={log} />}
    </div>
  );
}
