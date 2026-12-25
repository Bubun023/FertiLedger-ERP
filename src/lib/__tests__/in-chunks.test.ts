import { describe, expect, it } from "vitest";
import { selectInChunks } from "@/lib/in-chunks";

describe("selectInChunks", () => {
  it("splits long id lists and joins the rows", async () => {
    const sizes: number[] = [];
    const ids = Array.from({ length: 250 }, (_, i) => `id${i}`);
    const rows = await selectInChunks(ids, async (p) => { sizes.push(p.length); return { data: p.map((id) => ({ id })), error: null }; });
    expect(sizes).toEqual([100, 100, 50]);
    expect(rows.map((r) => r.id)).toEqual(ids);
  });
  it("asks nothing for an empty list and throws on an error", async () => {
    expect(await selectInChunks([], async () => { throw new Error("called"); })).toEqual([]);
    await expect(selectInChunks(["a"], async () => ({ data: null, error: { message: "boom" } }))).rejects.toThrow("boom");
  });
});
