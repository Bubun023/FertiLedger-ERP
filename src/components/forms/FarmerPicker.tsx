"use client";

import { findFarmers, type FoundFarmer } from "@/actions/farmers";
import SearchPicker from "./SearchPicker";

const about = (f: FoundFarmer) => [f.father && `c/o ${f.father}`, f.village, f.phone && `…${f.phone}`, f.code].filter(Boolean).join(" · ");
const find = (q: string) => findFarmers(q);

/** Choose one active farmer. */
export default function FarmerPicker(p: { name: string; value: FoundFarmer | null; onChange: (f: FoundFarmer | null) => void; required?: boolean }) {
  return <SearchPicker {...p} find={find} about={about} what="farmer" placeholder="Type name, phone, village or code…" notFound="add them under Master Data > Farmers" />;
}
