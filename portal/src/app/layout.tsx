import type { Metadata, Viewport } from "next";
import type { ReactNode } from "react";
import "./globals.css";

// Every page is private and carries a per-request CSP nonce, so nothing is rendered ahead of time.
export const dynamic = "force-dynamic";

export const metadata: Metadata = {
  title: { default: "Portal de acompanhamento", template: "%s · Portal de acompanhamento" },
  robots: { index: false, follow: false },
};
export const viewport: Viewport = { width: "device-width", initialScale: 1 };

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="pt-BR">
      <body>{children}</body>
    </html>
  );
}
