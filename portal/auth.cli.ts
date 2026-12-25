// Only for the better-auth CLI, which needs an exported instance to generate `src/db/auth-schema.ts`:
//   npx auth@latest generate --config auth.cli.ts --output src/db/auth-schema.ts
import { auth as build } from "./src/lib/auth";

export const auth = build();
