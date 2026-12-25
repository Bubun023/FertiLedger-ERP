type Reply<T> = { data: T[] | null; error: { message: string } | null };

/**
 * Reads rows by a list of ids, 100 at a time. A `.in("id", ids)` filter travels in the web address, which the API
 * refuses ("URI too long") once there are a few hundred ids. Throws on a failed query.
 */
export async function selectInChunks<T>(ids: string[], query: (part: string[]) => PromiseLike<Reply<T>>, size = 100): Promise<T[]> {
  const parts = Array.from({ length: Math.ceil(ids.length / size) }, (_, i) => ids.slice(i * size, (i + 1) * size));
  const replies = await Promise.all(parts.map((p) => query(p)));
  for (const r of replies) if (r.error) throw new Error(r.error.message);
  return replies.flatMap((r) => r.data ?? []);
}
