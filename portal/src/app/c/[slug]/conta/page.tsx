import { headers } from "next/headers";
import Link from "next/link";
import { signOut } from "@/app/entrar/actions";
import { PasskeyAdd } from "@/components/passkey";
import { portalsOf, reportMailOf, type ReportMail } from "@/lib/access";
import { auth } from "@/lib/auth";
import { formatInstant } from "@/lib/format";
import { currentUser, requireViewer } from "@/lib/portal";
import { endSession, removePasskey, saveReportMail } from "./actions";

const reportMailOptions: { value: ReportMail; label: string }[] = [
  { value: "all", label: "Relatórios novos e correções" },
  { value: "new", label: "Só relatórios novos" },
  { value: "none", label: "Nenhum" },
];

export const metadata = { title: "Conta" };

export default async function Account({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params;
  const viewer = await requireViewer(slug, "conta");
  const me = (await currentUser())!;
  const all = await headers();
  const [sessions, passkeys, portals, reportMail] = await Promise.all([
    auth().api.listSessions({ headers: all }), auth().api.listPasskeys({ headers: all }), portalsOf(me.id), reportMailOf(viewer),
  ]);
  return (
    <>
      <h1 className="page">Conta</h1>
      <p className="lead">{viewer.memberName}, com acesso pelo e-mail {me.email}</p>

      {portals.length > 1 ? (
        <>
          <h2>Seus portais</h2>
          <ul className="rows">{portals.map((portal) => <li key={portal.slug}><Link href={`/c/${portal.slug}`} prefetch={false}>{portal.name}</Link></li>)}</ul>
        </>
      ) : null}

      {viewer.scope.sections.reports ? (
        <>
          <h2>Avisos de relatório</h2>
          <p className="meta">Escolha quando receber um e-mail sobre os relatórios que você pode ler. O e-mail não traz o conteúdo, só o link.</p>
          <form action={saveReportMail.bind(null, slug)}>
            <fieldset>
              <legend>Receber e-mail</legend>
              <div className="checks">
                {reportMailOptions.map((option) => (
                  <label key={option.value}><input type="radio" name="reportMail" value={option.value} defaultChecked={reportMail === option.value} />{option.label}</label>
                ))}
              </div>
            </fieldset>
            <button type="submit">Salvar avisos</button>
          </form>
        </>
      ) : null}

      <h2>Sessões abertas</h2>
      <ul className="rows">
        {sessions.map((session) => (
          <li key={session.id} className="inline">
            <span>Aberta em {formatInstant(new Date(session.createdAt).toISOString(), viewer.timezone)}{session.id === me.sessionId ? " · esta sessão" : ""}</span>
            {session.id === me.sessionId ? null : (
              <form action={endSession.bind(null, session.token)}><button type="submit" className="quiet">Encerrar</button></form>
            )}
          </li>
        ))}
      </ul>

      <h2>Passkey</h2>
      <p className="meta">Opcional. Com uma passkey você entra sem esperar o código por e-mail.</p>
      {passkeys.length > 0 ? (
        <ul className="rows">
          {passkeys.map((key) => (
            <li key={key.id} className="inline">
              <span>{key.name ?? "Passkey"} · criada em {formatInstant(new Date(key.createdAt ?? Date.now()).toISOString(), viewer.timezone)}</span>
              <form action={removePasskey.bind(null, key.id)}><button type="submit" className="quiet">Remover</button></form>
            </li>
          ))}
        </ul>
      ) : null}
      <PasskeyAdd />

      <h2>Sair</h2>
      <form action={signOut}><button type="submit" className="quiet">Sair deste dispositivo</button></form>
    </>
  );
}
