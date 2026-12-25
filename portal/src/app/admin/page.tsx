import { cookies } from "next/headers";
import { notFound } from "next/navigation";
import { adminCookie, consoleClients, consoleEnabled, isAdminSession } from "@/lib/admin";
import { formatInstant } from "@/lib/format";
import { single } from "@/lib/portal";
import { revokeMember, signInConsole, signOutConsole, suspendMember } from "./actions";

export const metadata = { title: "Console do proprietário" };

const errors: Record<string, string> = {
  token: "Token não confere. Nada foi alterado.",
  limite: "Muitas tentativas. Aguarde 15 minutos.",
};

const states: Record<string, string> = { invited: "Convidado", active: "Ativo", suspended: "Suspenso", revoked: "Revogado" };

export default async function Console({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  // Off, the console does not exist: the same answer as any unknown address.
  if (!consoleEnabled()) notFound();
  if (!isAdminSession((await cookies()).get(adminCookie)?.value)) {
    const error = errors[single((await searchParams).erro) ?? ""];
    return (
      <main className="wrap narrow" id="conteudo">
        <h1 className="voice">Console do proprietário</h1>
        <p className="lead">Para suspender ou revogar um acesso com urgência, longe do Mac. Entre com o token do Mac.</p>
        {error ? <p className="error" role="alert">{error}</p> : null}
        <form action={signInConsole}>
          <div>
            <label htmlFor="token">Token do proprietário</label>
            <input id="token" name="token" type="password" autoComplete="off" required autoFocus />
          </div>
          <button type="submit">Entrar</button>
        </form>
      </main>
    );
  }
  const clients = await consoleClients();
  return (
    <main className="wrap" id="conteudo">
      <h1 className="voice">Console do proprietário</h1>
      <p className="lead">
        Suspender ou revogar vale no próximo acesso da pessoa. Revogar é definitivo. Depois, faça o mesmo no Mac: ele é o registro
        principal e mostra a mudança na próxima reconciliação.
      </p>
      <form action={signOutConsole}><button type="submit" className="quiet">Sair do console</button></form>
      {clients.length === 0 ? <p className="meta">Nenhum cliente publicado.</p> : null}
      {clients.map((client) => (
        <section key={client.id} aria-labelledby={`client-${client.id}`}>
          <h2 id={`client-${client.id}`}>{client.name}{client.withdrawn ? " · retirado" : ""}</h2>
          {client.members.length === 0 ? <p className="meta">Ninguém com acesso.</p> : null}
          <ul className="rows">
            {client.members.map((member) => (
              <li key={member.id} className="inline">
                <span>
                  {member.name} · {member.email} · {states[member.state] ?? member.state}
                  {member.lastAccessAt ? ` · último acesso ${formatInstant(member.lastAccessAt.toISOString(), client.timezone)}` : ""}
                </span>
                {member.state === "active" || member.state === "invited" ? (
                  <form action={suspendMember.bind(null, member.id)}>
                    <button type="submit" className="quiet" aria-label={`Suspender ${member.name}`}>Suspender</button>
                  </form>
                ) : null}
                {member.state !== "revoked" ? (
                  <form action={revokeMember.bind(null, member.id)} className="inline">
                    <label>
                      <input type="checkbox" name="definitivo" required /> Revogar é definitivo
                    </label>
                    <button type="submit" className="quiet" aria-label={`Revogar ${member.name}`}>Revogar</button>
                  </form>
                ) : null}
              </li>
            ))}
          </ul>
        </section>
      ))}
    </main>
  );
}
