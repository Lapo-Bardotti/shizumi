import { appendFile } from "node:fs/promises";
import { env } from "./env";

export type Mail = { to: string; subject: string; text: string };
export type MailSender = (mail: Mail) => Promise<void>;

const senders: Record<"resend" | "console" | "file", MailSender> = {
  async resend(mail) {
    const response = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${env().RESEND_API_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({ from: env().EMAIL_FROM, to: [mail.to], subject: mail.subject, text: mail.text }),
    });
    // The body of a failure may echo the message; only the status is kept.
    if (!response.ok) throw new Error(`Resend answered ${response.status}`);
  },
  // Development only: the message goes to the terminal instead of a mailbox.
  async console(mail) {
    console.info(`[mail] to=${mail.to} subject=${mail.subject}\n${mail.text}`);
  },
  // Tests only: one JSON line per message, read back by the test to get the code.
  async file(mail) {
    const file = env().EMAIL_FILE;
    if (!file) throw new Error("EMAIL_FILE is required by the file transport.");
    await appendFile(file, JSON.stringify(mail) + "\n");
  },
};

let override: MailSender | undefined;

/// Replaces the transport inside a test process.
export function setMailSender(sender: MailSender | undefined) {
  override = sender;
}

export const sendMail: MailSender = (mail) => (override ?? senders[env().EMAIL_TRANSPORT])(mail);

/// The same text whether or not the address has access, so the message reveals nothing either.
export function codeMail(to: string, code: string): Mail {
  return {
    to,
    subject: "Seu código de acesso ao portal",
    text: `Seu código de acesso é ${code}.\n\nEle vale por 5 minutos e só pode ser usado uma vez. Se você não pediu este código, ignore esta mensagem.`,
  };
}

export function invitationMail(to: string, name: string, clientName: string, link: string, hours: number): Mail {
  return {
    to,
    subject: `Convite para acompanhar ${clientName}`,
    text: `Olá, ${name}.\n\nEste é o seu convite para acompanhar o andamento dos projetos de ${clientName}.\n\nAbra o link abaixo e confirme o convite. Ele é pessoal, vale por ${hours} horas e só pode ser usado uma vez.\n\n${link}\n\nSe você não esperava este convite, ignore esta mensagem.`,
  };
}

/// Says that something new or corrected exists, never what it says: the report itself stays behind the sign-in.
export function reportMail(to: string, name: string, clientName: string, link: string, change: "new" | "corrected"): Mail {
  const what = change === "new"
    ? `Um novo relatório foi publicado no portal de ${clientName}. Para ler, entre no portal:`
    : `Um relatório do portal de ${clientName} foi corrigido. Para ler a versão nova, entre no portal:`;
  return {
    to,
    subject: `${change === "new" ? "Novo relatório" : "Relatório corrigido"} de ${clientName}`,
    text: `Olá, ${name}.\n\n${what}\n\n${link}\n\nVocê recebe este aviso porque pediu. Para mudar ou parar, escolha outra opção em Avisos de relatório, na página Conta do portal.`,
  };
}
