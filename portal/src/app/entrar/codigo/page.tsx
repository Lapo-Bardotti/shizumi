import Link from "next/link";
import { redirect } from "next/navigation";
import { single } from "@/lib/portal";
import { pendingEmail, verifyCode } from "../actions";

export const metadata = { title: "Código de acesso" };

const errors: Record<string, string> = {
  codigo: "Este código não vale. Ele pode estar errado, vencido ou já ter sido usado. Peça um novo se precisar.",
  limite: "Muitas tentativas em pouco tempo. Aguarde alguns minutos.",
};

export default async function Code({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  const email = await pendingEmail();
  if (!email) redirect("/entrar");
  const error = errors[single((await searchParams).erro) ?? ""];
  return (
    <main className="wrap narrow" id="conteudo">
      <h1 className="voice">Digite o código</h1>
      <p className="lead">Se {email} tiver acesso ao portal, um código de 6 dígitos chegou agora nesse endereço. Ele vale por 5 minutos.</p>
      {error ? <p className="error" role="alert">{error}</p> : null}
      <form action={verifyCode}>
        <div>
          <label htmlFor="codigo">Código de 6 dígitos</label>
          <input id="codigo" name="codigo" className="code" type="text" inputMode="numeric" autoComplete="one-time-code" pattern="[0-9 ]{6,7}" maxLength={7} required autoFocus />
        </div>
        <button type="submit">Entrar</button>
      </form>
      <p className="lead"><Link href="/entrar">Usar outro e-mail ou pedir novo código</Link></p>
    </main>
  );
}
