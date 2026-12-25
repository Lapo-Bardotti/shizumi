# Client portal

Read-only portal for the owner's clients. One Next.js application with PostgreSQL, Drizzle and
better-auth, deployed as a compose service. The owner's Mac publishes through `/api/v1`, described in `docs/portal/api.md`.

## Run locally

```sh
cp .env.example .env            # fill the three secrets with `openssl rand -base64 32` (48 for the owner token)
docker run -d --name portal-dev-db -e POSTGRES_USER=portal -e POSTGRES_PASSWORD=portal -e POSTGRES_DB=portal \
  -p 127.0.0.1:5432:5432 postgres:17-alpine
npm ci
npm run dev                     # migrations run at boot; codes and invitations print to the terminal
```

## Checks

All three run against a disposable PostgreSQL. They empty it first: never point them at real data.

```sh
export DATABASE_URL=postgres://portal:portal@127.0.0.1:5432/portal
npm run typecheck
npm test                        # unit, isolation, publication, lifecycle and API tests (vitest)
npm run test:e2e                # real browser over HTTP: isolation, revocation, sign-in (headless Chromium)
```

`test:e2e` uses `playwright-core` pinned to a version whose browser is already installed on the
development Mac. On another machine run `npx playwright-core install chromium-headless-shell` once.

Isolation is the gate before any real data: every one of these must pass.

## Deploy

`Dockerfile` (multi-stage, non-root, healthcheck on `/api/health`) and the compose file in this folder (the app
and PostgreSQL 17, no public database port, no proxy). HTTPS ends at the server's reverse proxy, which
sends the domain to `app` on port 3000. Set every variable of `.env.example` in the service environment. Schedule `POST /api/cron/purge` with
`Authorization: Bearer $CRON_SECRET` once a day. With the GitHub mode on, also schedule
`POST /api/cron/github` every minute. The full procedure is in `docs/portal/deploy.md`. After restoring a backup, start with
`PORTAL_LOCKED=true`, run "Reconciliar servidor" on the Mac, then unlock.

## Connected GitHub mode

Optional; needs a registered GitHub App. The code is in
`src/lib/github.ts`, the routes in `docs/portal/api.md`, the tests in `tests/github.test.ts`.

1. `POST /api/github/webhook` checks the HMAC signature, records the delivery once in
   `github_delivery` and answers. A delivery for a repository the Mac did not declare is kept only
   as an id and a body hash, for dedup.
2. `POST /api/cron/github` works the queue. Each delivery is checked again against the monitored
   list and the installation state before it is used, then normalised into `github_evidence`, one
   row per object. The stored payload is cleared once processed.
3. The same call reads back, through the GitHub App, pull requests known only from webhooks and
   their check runs. Requests go only to `https://api.github.com`, with paths built from ids the
   service holds, without following redirects. Installation tokens live in memory only.
4. The Mac pulls `GET /api/v1/github/evidence` by cursor and decides what each piece of evidence
   means for a task.

The service never links evidence to tasks, never writes to GitHub and never fetches a URL found in
a payload.

## Owner console

`ADMIN_CONSOLE=true` opens `/admin`, a minimal console for emergencies away from the Mac:
sign in with `OWNER_API_TOKEN`, then suspend or revoke a member's link. The change applies on the
person's next request; revoking is final and cancels pending invitations. The session lasts 15 minutes,
is limited to `/admin`, and every sign-in, refusal and action goes to the administration log. The
console stays reachable while `PORTAL_LOCKED=true`. Mirror the change on the Mac afterwards: it is the
canonical record. Leave the console off when it is not needed.

## Row-level security

Migration `0002` creates the role `portal_reader` and row-level security on `entity`, `client` and
`membership`. Every portal read switches to that role inside a transaction that names the client, so
PostgreSQL itself returns rows of that client only. The migration needs a database user that can create
roles (the compose file's user can). The filters in `src/lib/access.ts` remain the first wall.

## Report e-mails

Each member chooses in the account page which report notices they get: new reports and corrections, new reports
only, or none (the default). The choice lives on the server, in `membership.report_mail`. When a report
is published for the first time, or a later revision changes its content, the audience is read again at
that moment: only members whose choice covers the change and who can read the report right now get a
message, with the link only. Nothing of the report's content is mailed.
