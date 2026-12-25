"use client";

export default function ErrorPage({ reset }: { error: Error; reset: () => void }) {
  return (
    <main className="wrap narrow" id="conteudo">
      <h1 className="page">Não foi possível carregar esta página</h1>
      <p className="lead">O conteúdo publicado continua guardado. Tente de novo; se o problema continuar, avise quem enviou o seu convite.</p>
      <p className="lead"><button type="button" onClick={reset}>Tentar de novo</button></p>
    </main>
  );
}
