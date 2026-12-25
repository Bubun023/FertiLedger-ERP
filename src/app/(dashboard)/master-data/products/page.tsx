// Products master-data page — server component
// Fetches data server-side and passes to ProductsClient for interactivity.

import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { getUserContext } from "@/actions/context";
import { getProducts } from "@/actions/products";
import LoadError from "@/components/LoadError";
import ProductsClient from "./ProductsClient";

export const metadata: Metadata = { title: "Products" };

export default async function ProductsPage() {
  try {
    await getUserContext();
  } catch {
    redirect("/login");
  }

  let items: Awaited<ReturnType<typeof getProducts>>;
  try {
    items = await getProducts();
  } catch (e) {
    return <LoadError title="Products" message={e instanceof Error ? e.message : "Please try again."} />;
  }
  return <ProductsClient initialData={items} />;
}
