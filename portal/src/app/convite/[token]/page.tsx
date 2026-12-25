import { maskEmail, pendingInvitation } from "@/lib/invitations";
import { single } from "@/lib/portal";
import { accept } from "./actions";

export const metadata = { title: "Convite" };

type Props = { params: Promise<{ token: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> };

export function Invalid() {
  return (
    <main className="wrap narrow" id="conteudo">
      <h1 className="page">Este convite não está disponível</h1>
      <p className="lead">Ele pode ter vencido, já ter sido usado ou ter sido substituído por outro. Peça um novo convite a quem compartilhou o acompanhamento com você.</p>
    </main>
  );
}

// Reading this page changes nothing: e-mail scanners open links, and that must not use up the invitation.
export default async function Invitation({ params, searchParams }: Props) {
  const { token } = await params;
  const pending = await pendingInvitation(token);
  if (!pending) return <Invalid />;
  const limited = single((await searchParams).erro) === "limite";
  return (
    <main className="wrap narrow" id="conteudo">
      <h1 className="voice">Olá, {pending.memberName}.</h1>
      <p className="lead">Este é o seu convite para acompanhar o andamento dos projetos de {pending.clientName}. O portal é só para leitura.</p>
      <p className="lead">Ao confirmar, enviaremos um código de 6 dígitos para {maskEmail(pending.email)}, o endereço deste convite.</p>
      {limited ? <p className="error" role="alert">Muitas tentativas em pouco tempo. Aguarde alguns minutos.</p> : null}
      <form action={accept.bind(null, token)}>
        <button type="submit">Confirmar convite e receber o código</button>
      </form>
      <p className="meta">Este portal registra a data e a página de cada acesso, para segurança e prestação de contas.</p>
    </main>
  );
}
