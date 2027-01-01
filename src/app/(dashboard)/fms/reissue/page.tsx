import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getReissueList } from "@/actions/fms";
import { dbErrorMessage } from "@/lib/db-error";
import type { RawFilters } from "@/lib/voucher-list";
import LoadError from "@/components/LoadError";
import FmsReissueClient from "./FmsReissueClient";

export const metadata: Metadata = { title: "Cancel & Reissue — FertiLedger ERP" };
export const dynamic = "force-dynamic";

export default async function FmsReissuePage({ searchParams = {} }: { searchParams?: RawFilters }) {
  try { await getUserContext(); } catch { redirect("/login"); }
  let list: Awaited<ReturnType<typeof getReissueList>>;
  try { list = await getReissueList(searchParams); }
  catch (e) { return <LoadError title="Cancel & Reissue" message={dbErrorMessage(e, "Please try again.")} />; }

  return (
    <div className="max-w-7xl mx-auto">
      <div className="page-header">
        <div>
          <h1 className="page-title">Cancel &amp; Reissue</h1>
          <p className="page-subtitle">Correct a wrong farmer sale: reverse it properly and reissue it under a new PoS transaction ID</p>
        </div>
      </div>
      <FmsReissueClient list={list} />
    </div>
  );
}
