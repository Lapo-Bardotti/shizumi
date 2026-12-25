import Link from "next/link";
import type { ReactNode } from "react";
import { Tabs } from "@/components/tabs";
import { clientLogo, freshness } from "@/lib/access";
import { requireViewer } from "@/lib/portal";

export default async function PortalLayout({ children, params }: { children: ReactNode; params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  const viewer = await requireViewer(slug);
  const [fresh, logo] = await Promise.all([freshness(viewer), clientLogo(viewer)]);
  const base = `/c/${viewer.slug}`;
  // A section the link does not include is not offered at all.
  const tabs = [
    { href: base, label: "Início" },
    ...(viewer.scope.sections.activities ? [{ href: `${base}/atividades`, label: "Atividades" }] : []),
    { href: `${base}/projetos`, label: "Projetos" },
    ...(viewer.scope.sections.schedule ? [{ href: `${base}/cronograma`, label: "Cronograma" }] : []),
    ...(viewer.scope.sections.reports ? [{ href: `${base}/relatorios`, label: "Relatórios" }] : []),
    { href: `${base}/conta`, label: "Conta" },
  ];
  return (
    <>
      <a className="skip" href="#conteudo">Ir para o conteúdo</a>
      <header className="top">
        <div className="wrap">
          <Link className="brand" href={base}>
            {/* eslint-disable-next-line @next/next/no-img-element -- an inline data: image, nothing to optimise */}
            {logo ? <img className="logo" src={logo} alt="" height={28} /> : null}
            {viewer.clientName}
          </Link>
          <span className="who">{viewer.memberName}</span>
          <Tabs items={tabs} />
        </div>
      </header>
      <main className="wrap" id="conteudo">
        {fresh.syncError ? (
          <p className="error" role="status" data-test="sync-error">
            A última atualização enviada para este portal não pôde ser aplicada. Parte do que aparece aqui pode estar desatualizada.
          </p>
        ) : fresh.staleDays !== null ? (
          <p className="note" role="status" data-test="stale">
            Nenhuma atualização publicada há {fresh.staleDays} dias. O que aparece aqui pode não refletir o andamento atual.
          </p>
        ) : null}
        {children}
      </main>
      <footer className="foot">
        <div className="wrap">
          <p>Portal somente para leitura. Mostra o que foi publicado para você, na última versão confirmada. A data e a página de cada acesso ficam registradas, para segurança e prestação de contas.</p>
        </div>
      </footer>
    </>
  );
}
