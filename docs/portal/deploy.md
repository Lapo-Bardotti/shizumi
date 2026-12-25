# Deploy guide

The portal runs as one Compose service: the Next.js app and PostgreSQL 17, built on the server from
`Dockerfile` and the compose file in this folder.

Gate before any real client data: every check in `portal/README.md` ("Checks") passes, isolation included.

## 1. Secrets

Generate each one on your own machine and paste it only into the service environment. Never commit them.

| Variable | How |
|---|---|
| `POSTGRES_PASSWORD` | `openssl rand -base64 32` |
| `BETTER_AUTH_SECRET` | `openssl rand -base64 32` |
| `OWNER_API_TOKEN` | `openssl rand -base64 48`. Also goes into the Mac's portal settings, which keep it in the Keychain. |
| `CRON_SECRET` | `openssl rand -base64 32` |
| `RESEND_API_KEY`, `EMAIL_FROM` | From Resend, with the sending domain verified. |
| `APP_URL` | The public `https://` address. The service refuses to start in production with `http`. |

Optional, only for the connected GitHub mode (step 5): `GITHUB_WEBHOOK_SECRET`, `GITHUB_APP_ID`,
`GITHUB_APP_PRIVATE_KEY`, `GITHUB_APP_CLIENT_ID`, `GITHUB_APP_CLIENT_SECRET`. Leave them empty otherwise.

## 2. Create the service

1. New Compose service, source this repository, compose path: the compose file in `portal/`. Build on
   the server and give the service its own isolated network.
2. Environment: every variable of `.env.example`. A variable set only in the environment and not
   declared in the compose file does not reach the container; all of them are already declared.
3. Domain: point it to service `app`, port 3000, with HTTPS at the server's reverse proxy. The compose
   file has no proxy and does not publish the database.
4. Deploy. Migrations run at boot, before the first request. A missing or weak secret stops the
   boot with a message in the logs.
5. Check: `curl https://<domain>/api/health` answers `{"ok":true}`.

## 3. Scheduled tasks

In any scheduler that can send a POST:

| Route | When | Header |
|---|---|---|
| `POST /api/cron/purge` | once a day | `Authorization: Bearer $CRON_SECRET` |
| `POST /api/cron/github` | every minute, only with the GitHub mode on | `Authorization: Bearer $CRON_SECRET` |

## 4. Backups and restore

Schedule a PostgreSQL backup of the `db` service to an S3-compatible destination outside the server. Report attachments live in the `portal-files` volume, not in the database: back it up
too. A restored database without its files only makes those
attachments answer 404; the Mac uploads them again when it reconciles, because each report is sent
with its copies.

An old dump can bring back a revoked link or withdrawn content. To restore:

1. Set `PORTAL_LOCKED=true` and redeploy. Visitors see a maintenance page; the owner's API keeps
   answering.
2. Restore the dump.
3. On the Mac, run "Reconciliar servidor". It sends the current policy, revocations and withdrawals
   again, idempotently.
4. Set `PORTAL_LOCKED=false` and redeploy.

## 5. Connected GitHub mode (optional)

Lets the service watch repositories while the Mac is closed.

1. Register a GitHub App owned by your account. Webhook URL `https://<domain>/api/github/webhook`,
   webhook secret = `GITHUB_WEBHOOK_SECRET` (`openssl rand -hex 32`).
2. Permissions, all read-only: Metadata, Contents, Pull requests, Issues, Checks. No write
   permission.
3. Events: Push, Pull request, Pull request review, Check run, Issues. Installation events arrive
   without subscribing.
4. Generate a private key. Put the app id in `GITHUB_APP_ID` and the PEM in
   `GITHUB_APP_PRIVATE_KEY` (newlines as `\n` if it has to fit one line). The key stays in the
   service: never in the Mac app or in the repository.
   Optional, to authorise the App from the Mac: set the callback URL to
   `https://<domain>/api/github/callback`, generate a client secret, and put the client id and secret in
   `GITHUB_APP_CLIENT_ID` and `GITHUB_APP_CLIENT_SECRET`. The secret stays in the service too.
5. Install the App only on the repositories you monitor, then declare them with
   `PUT /api/v1/github/repositories` (see `API.md`). Deliveries for anything else are dropped. The
   Mac sends this list and pulls the evidence when the connected mode is on in Configurações >
   Integrações. To send it by hand:

   ```sh
   curl -X PUT https://<domain>/api/v1/github/repositories -H "Authorization: Bearer $OWNER_API_TOKEN" \
     -H "Content-Type: application/json" -d '{"repositories":[{"id":123,"installationId":456,"fullName":"owner/name"}]}'
   ```
6. Schedule `POST /api/cron/github` (step 3) and redeploy.

Check: GitHub's "Recent deliveries" for the App shows `202`; after the next cron run,
`GET /api/v1/github/evidence?cursor=0` with the owner token lists the evidence.

To turn it off: uninstall the App on GitHub (the service marks the installation revoked and drops
its queue), then empty the three variables and redeploy.
