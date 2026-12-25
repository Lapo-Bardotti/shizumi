"use client";

import { useRouter } from "next/navigation";
import { useState } from "react";
import { authClient } from "@/lib/auth-client";

/// Optional second way in, offered after the first access by code.
export function PasskeySignIn() {
  const router = useRouter();
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  return (
    <div className="no-print">
      <button
        type="button" className="quiet" disabled={busy}
        onClick={async () => {
          setBusy(true);
          setMessage("");
          const result = await authClient.signIn.passkey();
          setBusy(false);
          if (result?.error) setMessage("Não foi possível entrar com a passkey. Use o código por e-mail.");
          else router.replace("/");
        }}
      >
        Entrar com passkey
      </button>
      <p className="meta" role="status">{message}</p>
    </div>
  );
}

export function PasskeyAdd() {
  const router = useRouter();
  const [message, setMessage] = useState("");
  const [busy, setBusy] = useState(false);
  return (
    <div>
      <button
        type="button" className="quiet" disabled={busy}
        onClick={async () => {
          setBusy(true);
          setMessage("");
          const result = await authClient.passkey.addPasskey();
          setBusy(false);
          if (result?.error) setMessage("A passkey não foi criada. Nada mudou na sua conta.");
          else {
            setMessage("Passkey criada.");
            router.refresh();
          }
        }}
      >
        Adicionar passkey neste dispositivo
      </button>
      <p className="meta" role="status">{message}</p>
    </div>
  );
}

export function PrintButton() {
  return <button type="button" className="quiet no-print" onClick={() => window.print()}>Imprimir</button>;
}
