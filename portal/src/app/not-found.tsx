import Link from "next/link";

export const metadata = { title: "Página não encontrada" };

// The same page for an address that does not exist and for one the person may not open.
export default function NotFound() {
  return (
    <main className="wrap narrow" id="conteudo">
      <h1 className="page">Página não encontrada</h1>
      <p className="lead">Este endereço não existe ou não está disponível para a sua conta.</p>
      <p className="lead"><Link href="/">Voltar ao início</Link></p>
    </main>
  );
}
