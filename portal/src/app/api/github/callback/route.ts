import { completeAuthorization } from "@/lib/github-oauth";
import { allow, clientAddress } from "@/lib/rate-limit";

export const dynamic = "force-dynamic";

const text = (status: number, body: string) =>
  new Response(body, {
    status,
    headers: { "Content-Type": "text/plain; charset=utf-8", "Cache-Control": "no-store", "Referrer-Policy": "no-referrer" },
  });

/// Where GitHub sends the browser back after the owner authorises the App. Nothing is believed before the
/// state matches one issued to the owner; the page says what happened and holds no data.
export async function GET(request: Request): Promise<Response> {
  const address = clientAddress(request.headers);
  if (!allow(`github-callback:${address}`, 20, 60)) return text(429, "Muitas tentativas. Espere um minuto.");
  const params = new URL(request.url).searchParams;
  const result = await completeAuthorization({ code: params.get("code"), state: params.get("state") });
  switch (result.code) {
    case "authorized": {
      const count = result.installations === 1 ? "1 instalação confirmada" : `${result.installations} instalações confirmadas`;
      return text(200, `Conta ${result.login} autorizada no GitHub. ${count}. Volte ao Mac para escolher os repositórios.`);
    }
    case "bad_state":
    case "bad_code":
      return text(400, "Este link não é válido ou já expirou. Nada foi conectado. Comece de novo pelo Mac.");
    case "github_refused":
      return text(502, "O GitHub não confirmou a autorização. Nada foi conectado.");
    case "not_configured":
      return text(503, "O GitHub App não está configurado neste portal.");
  }
}
