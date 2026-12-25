import { maskEmail, pendingInvitation } from "@/lib/invitations";
import { single } from "@/lib/portal";
import { accept, confirm } from "../actions";
import { Invalid } from "../page";

export const metadata = { title: "Confirmar convite" };

type Props = { params: Promise<{ token: string }>; searchParams: Promise<Record<string, string | string[] | undefined>> };

export default async function InvitationCode({ params, searchParams }: Props) {
  const { token } = await params;
  const pending = await pendingInvitation(token);
  if (!pending) return <Invalid />;
  const error = single((await searchParams).erro);
  return (
    <main className="wrap narrow" id="conteudo">
      <h1 className="voice">Digite o código</h1>
      <p className="lead">Enviamos um código de 6 dígitos para {maskEmail(pending.email)}. Ele vale por 5 minutos.</p>
      {error === "codigo" ? <p className="error" role="alert">Este código não vale. Ele pode estar errado, vencido ou já ter sido usado.</p> : null}
      {error === "limite" ? <p className="error" role="alert">Muitas tentativas em pouco tempo. Aguarde alguns minutos.</p> : null}
      <form action={confirm.bind(null, token)}>
        <div>
          <label htmlFor="codigo">Código de 6 dígitos</label>
          <input id="codigo" name="codigo" className="code" type="text" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9 ]{6,7}" maxLength={7} required autoFocus />
        </div>
        <button type="submit">Entrar no portal</button>
      </form>
      <form action={accept.bind(null, token)}>
        <button type="submit" className="quiet">Enviar outro código</button>
      </form>
    </main>
  );
}
