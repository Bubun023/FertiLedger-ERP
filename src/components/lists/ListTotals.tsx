/** The boxes above a paged list: figures over everything that matches the filters. */
export default function ListTotals({ items }: { items: [label: string, value: string][] }) {
  return (
    <div className={`grid grid-cols-2 gap-4 ${items.length > 3 ? "lg:grid-cols-4" : "lg:grid-cols-3"}`}>
      {items.map(([label, value]) => (
        <div key={label} className="card p-4">
          <p className="text-xs uppercase tracking-wide text-ink-muted">{label}</p>
          <p className="mt-1 break-words text-xl font-bold text-ink">{value}</p>
        </div>
      ))}
    </div>
  );
}
