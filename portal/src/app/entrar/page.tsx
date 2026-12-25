import { redirect } from "next/navigation";
import { PasskeySignIn } from "@/components/passkey";
import { currentUser, single } from "@/lib/portal";
import { requestCode } from "./actions";

export const metadata = { title: "Entrar" };

const errors: Record<string, string> = {
  email: "Confira o endereço de e-mail e tente de novo.",
  limite: "Muitas tentativas em pouco tempo. Aguarde alguns minutos antes de pedir outro código.",
};

export default async function SignIn({ searchParams }: { searchParams: Promise<Record<string, string | string[] | undefined>> }) {
  if (await currentUser()) redirect("/");
  const error = errors[single((await searchParams).erro) ?? ""];
  return (
    <main className="wrap narrow" id="conteudo">
      <h1 className="voice">Entrar no portal</h1>
      <p className="lead">O acesso é por convite. Informe o e-mail em que você recebeu o convite e enviaremos um código de 6 dígitos.</p>
      {error ? <p className="error" role="alert">{error}</p> : null}
      <form action={requestCode}>
        <div>
          <label htmlFor="email">E-mail</label>
          <input id="email" name="email" type="email" autoComplete="email" inputMode="email" required autoFocus />
        </div>
        <button type="submit">Enviar código</button>
      </form>
      <PasskeySignIn />
    </main>
  );
}
