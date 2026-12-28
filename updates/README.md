# Update service

A container that reads this repository's GitHub releases and serves, at the address of the app's feed
(`https://dl.shizumi.app`):

| Route | What |
|---|---|
| `GET /appcast.xml` | Sparkle feed, built from the published releases. |
| `GET /Shizumi.dmg` | Always the newest version (the site's Download button and `curl` command). |
| `GET /Shizumi-<version>.dmg`, `/<delta>` | Files of each version, fetched from GitHub once and served from disk. |
| `GET /changelog`, `/changelog.json` | Release notes as a page and as JSON (with open CORS, for the site). |
| `GET /health` | `{"ok":true,"latest":"0.2.0",...}`; 503 until the releases are first read. |
| `GET /stats?days=30` | Daily counters, with `Authorization: Bearer $STATS_TOKEN`. Without the token set, 404. |
| `POST /hooks/github` | GitHub webhook (Releases event): reads the releases again at once. Without `WEBHOOK_SECRET`, 404. |

The app reads it through its `SUFeedURL`, `https://dl.shizumi.app/appcast.xml`.

## How a release becomes an update

`app/scripts/release/release.sh <version> --publish` ([Releasing](../docs/development/releasing.md)) creates the `v<version>` release with the DMG, the deltas, the
notes (`app/scripts/release/notes/<version>.html`, which become the text of the release) and a `sparkle.json`:

```json
{"version":"0.2.0","build":"120","minimumSystemVersion":"26.0",
 "archive":{"file":"Shizumi-0.2.0.dmg","length":12345678,"edSignature":"..."},
 "deltas":[{"file":"Shizumi120-100.delta","from":"100","length":234567,"edSignature":"..."}]}
```

The EdDSA signatures are made on the Mac; the private key never reaches the server. The service ignores draft releases,
releases without a `sparkle.json` and files whose size does not match the manifest. Pre-releases stay out of the feed,
unless `INCLUDE_PRERELEASES=true`. The notes can be edited on GitHub after publishing: the feed and the changelog follow
on the next read.

## Database

A SQLite file at `/data/stats.sqlite`, with counters by day, kind and version only: `check` (the app looked for an
update; the version is the one it runs, taken from Sparkle's user agent), `update` (the app downloaded an update) and
`download` (someone downloaded the DMG outside the app). No IP, identifier or user agent is stored. The rest of the
volume (`catalog.json` and `assets/`) is a cache and comes back from GitHub on its own.

## Run

1. A public repository needs no GitHub token, but GitHub then allows 60 requests an hour, and each refresh makes one plus
   one per release: raise `REFRESH_MINUTES` as releases add up, or create a fine-grained token for this repository only,
   with **Contents: read-only**.
2. Set the variables of `.env.example` in the environment where compose runs. To generate the secrets:
   `openssl rand -hex 32`.
3. `docker compose -f updates/compose.yml up -d --build`. The service listens on port 3000 and publishes no port: the
   reverse proxy in front of it handles the domain and TLS.
4. Point `dl.shizumi.app` at that proxy and check: `curl https://dl.shizumi.app/health`.
5. Optional: in the repository, Settings › Webhooks › Add webhook, URL `https://dl.shizumi.app/hooks/github`, content
   type `application/json`, the same secret as `WEBHOOK_SECRET`, "Releases" event.

To see the numbers: `curl -H "Authorization: Bearer $STATS_TOKEN" https://dl.shizumi.app/stats?days=30`.

## Development

Node 24 runs the TypeScript directly, with no build.

```sh
cd updates
npm install
npm test           # the whole service against a fake GitHub
npm run typecheck
```
