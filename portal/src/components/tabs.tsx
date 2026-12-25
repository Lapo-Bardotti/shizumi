"use client";

import Link from "next/link";
import { usePathname } from "next/navigation";

export function Tabs({ items }: { items: { href: string; label: string }[] }) {
  const path = usePathname();
  const root = items[0]?.href;
  return (
    <nav className="tabs" aria-label="Seções do portal">
      {items.map((item) => {
        const current = item.href === root ? path === root : path.startsWith(item.href);
        // No prefetch: a page that was never opened must not look opened in the access log.
        return <Link key={item.href} href={item.href} prefetch={false} aria-current={current ? "page" : undefined}>{item.label}</Link>;
      })}
    </nav>
  );
}
