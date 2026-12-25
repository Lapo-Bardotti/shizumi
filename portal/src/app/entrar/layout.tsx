import type { ReactNode } from "react";
import { Scene } from "@/components/scene";

export default function Layout({ children }: { children: ReactNode }) {
  return <><Scene />{children}</>;
}
