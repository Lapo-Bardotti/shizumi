import { drizzleAdapter } from "@better-auth/drizzle-adapter";
import { passkey } from "@better-auth/passkey";
import { betterAuth } from "better-auth";
import { nextCookies } from "better-auth/next-js";
import { emailOTP } from "better-auth/plugins";
import { db, schema } from "@/db";
import { env } from "./env";
import { codeMail, sendMail } from "./mail";

function create() {
  const url = new URL(env().APP_URL);
  return betterAuth({
    appName: "Portal",
    baseURL: env().APP_URL,
    secret: env().BETTER_AUTH_SECRET,
    database: drizzleAdapter(db(), { provider: "pg", schema }),
    // No password is ever stored.
    emailAndPassword: { enabled: false },
    // Sessions live in the database and no cookie cache is configured, so a change of
    // authorisation is seen by the very next request.
    session: { expiresIn: 60 * 60 * 24 * 7, updateAge: 60 * 60 * 24 },
    rateLimit: {
      enabled: true,
      window: 60,
      max: 60,
      customRules: {
        "/email-otp/send-verification-otp": { window: 300, max: 5 },
        "/sign-in/email-otp": { window: 300, max: 10 },
      },
    },
    advanced: { useSecureCookies: url.protocol === "https:" },
    plugins: [
      emailOTP({
        // An address only exists here after an invitation was accepted; nobody signs up alone.
        disableSignUp: true,
        storeOTP: "hashed",
        allowedAttempts: 3,
        expiresIn: 300,
        async sendVerificationOTP({ email, otp, type }) {
          // Not awaited: the time the mail provider takes must not tell a known address from an unknown one.
          if (type === "sign-in") void sendMail(codeMail(email, otp)).catch(() => console.error("[mail] the access code could not be sent"));
        },
      }),
      passkey({ rpID: url.hostname, rpName: "Portal", origin: url.origin }),
      // Must stay last: it copies Set-Cookie headers into Next's cookie store for server actions.
      nextCookies(),
    ],
  });
}

type Auth = ReturnType<typeof create>;
const holder = globalThis as unknown as { portalAuth?: Auth };

/// Built on first use, so importing this module during `next build` needs no secrets.
export function auth(): Auth {
  return (holder.portalAuth ??= create());
}
