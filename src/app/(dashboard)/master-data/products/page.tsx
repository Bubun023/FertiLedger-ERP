// Products master-data page — server component
// Fetches data server-side and passes to ProductsClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getProducts } from "@/actions/products";
import LoadError from "@/components/LoadError";
import ProductsClient from "./ProductsClient";
import { getMyEntryRights } from "@/actions/entries";

export const metadata: Metadata = { title: "Products" };

export default async function ProductsPage({ searchParams }: { searchParams: { archived?: string } }) {
  const archived = searchParams.archived === "1";
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  let items: Awaited<ReturnType<typeof getProducts>>, rights: Awaited<ReturnType<typeof getMyEntryRights>>;
  try {
    [items, rights] = await Promise.all([getProducts(archived), getMyEntryRights()]);
    items = items.filter((x) => x.is_active === !archived);
  } catch (e) {
    return <LoadError title="Products" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  return <ProductsClient initialData={items} right={rights.products} archived={archived} />;
}
