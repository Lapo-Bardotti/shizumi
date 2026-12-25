import Link from "next/link";
import { redirect } from "next/navigation";
import { portalsOf } from "@/lib/access";
import { currentUser } from "@/lib/portal";
import { signOut } from "./entrar/actions";

export const metadata = { title: "Seus portais" };

export default async function Start() {
  const me = await currentUser();
  if (!me) redirect("/entrar");
  const portals = await portalsOf(me.id);
  if (portals.length === 1) redirect(`/c/${portals[0]!.slug}`);
  return (
    <main className="wrap narrow" id="conteudo">
      {portals.length === 0 ? (
        <>
          <h1 className="page">Nenhum portal disponível</h1>
          <p className="lead">A conta {me.email} não tem acesso ativo a nenhum portal. Se você esperava ter, peça um novo convite a quem compartilhou o acompanhamento com você.</p>
        </>
      ) : (
        <>
          <h1 className="page">Qual portal você quer abrir?</h1>
          <ul className="rows">
            {portals.map((portal) => (
              <li key={portal.slug}><Link href={`/c/${portal.slug}`}>{portal.name}</Link></li>
            ))}
          </ul>
        </>
      )}
      <form action={signOut}><button type="submit" className="quiet">Sair</button></form>
    </main>
  );
}
