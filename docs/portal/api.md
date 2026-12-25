# Publication API `/api/v1`

The contract between the owner's Mac and the portal.
The source of truth for every schema is `portal/src/lib/schemas.ts`; this file describes it, it does not
replace it. Clients, links, invitations, revocations and every published item are born on the Mac
and only travel through this API. The portal never writes anything the Mac did not send.

## Authentication

Every route takes `Authorization: Bearer <OWNER_API_TOKEN>`. The token is compared in constant time.
There is one token per installation (one owner). A missing or wrong token answers `401 unauthorized`.
Wrong tokens are rate limited per address (10 per minute); valid traffic, 600 requests per minute.
Every response carries `Cache-Control: no-store`.

## `POST /api/v1/operations`

One operation per request, at most 256 KB of JSON. It is applied in one transaction.

```json
{
  "operationId": "op_7f3c2a9e1b4d5c6f",
  "type": "upsert",
  "kind": "scheduleItem",
  "id": "item_0a1b2c3d4e5f",
  "clientId": "client_9f8e7d6c5b4a",
  "revision": 3,
  "policyVersion": 2,
  "republish": false,
  "payload": { }
}
```

| Field | Rule |
|---|---|
| `operationId` | `[A-Za-z0-9_-]{16,64}`. The idempotency key, minted on the Mac and kept until the ACK arrives. |
| `type` | `upsert`, `withdraw` or `invite`. `invite` only with kind `invitation`, and that kind only with `invite`. |
| `kind` | `client`, `project`, `task`, `activity`, `scheduleItem`, `dependency`, `report`, `membership`, `invitation`. |
| `id`, `clientId` | `[A-Za-z0-9_-]{8,64}`. For kind `client`, `id` equals `clientId`. An id never moves to another client. |
| `revision` | Integer from 1, per entity, strictly increasing. |
| `policyVersion` | Integer from 1. The publication policy the Mac used to build this payload. |
| `republish` | Optional. Required to publish again something that was withdrawn. |
| `payload` | Required for `upsert` and `invite`, forbidden for `withdraw`. Membership is never withdrawn: it is revoked by an upsert with `access: "revoked"`. |

Every object is strict: a field the schema does not name is refused with `422`, never ignored.

### Payloads

All text is trimmed and non-empty. Days are `yyyy-mm-dd` civil days; instants are ISO 8601 with offset.

- `client`: `slug` (`[a-z0-9-]`, 3 to 40, starts and ends with a letter or digit), `name` (≤120), `timezone` (IANA), `logo?` `{ contentType: image/png|image/jpeg, data }` with `data` base64 of at most 48 KB whose first bytes match the type.
- `project`: `name` (≤160), `description?` (≤2000), `status` (`todo|doing|review|done|waiting`), `lastProgress?` (≤500), `nextSteps?` (≤10 × ≤300), `progress?` `{ done, total ≥ 1, method }` with `done ≤ total`, `archived?` (only `true`: archived on the Mac and kept on the portal by choice).
- `task`: `projectId`, `title` (≤200), `description?`, `status`, `estimatedDate?` (day).
- `activity`: `projectId`, `additionalProjectIds?` (≤10), `taskId?`, `title`, `type` (`implementation|fix|maintenance|meeting|training|research|support|review|delivery|other`), `description?` (≤4000), `state` (`planned|done|canceled`), `outcome?` (`progress|completion|blocker|decision|meeting_held|other`), `occurredOn` (day), `durationMinutes?` (1 to 1440), `corrected?`.
- `scheduleItem`: `projectId`, `kind` (`milestone|delivery|interval|meeting`), `title`, `start` (day), `end?` (day ≥ start), `dateKind` (`fixed|estimate`), `done`, `detail` (`milestones|selected|all`: the lowest level of detail at which it appears), `note?` (≤500, editorial explanation of a change of forecast). `end` is present if and only if `kind` is `interval`: a date without a duration is never a bar.
- `dependency`: `projectId`, `fromId`, `toId` (different). Both ends must be published schedule items of the same client.
- `report`: `projectIds` (1 to 50), `title`, `cadence` (`daily|weekly|monthly|custom`), `period` `{ from, to }`, `version` (≥1), `cutoffAt` (instant), `sections` (1 to 30 × `{ heading, items ≤ 100 }`), `sources?` (≤500 × `{ kind: project|task|activity|scheduleItem, id }`), `attachments?` (≤10 × `{ id, sha256 }`, ids unique). If a source is withdrawn, so is the report. Every listed attachment must have been uploaded for this report with this hash (`422 unknown_attachment`); a copy the new revision no longer lists is deleted.
- `membership`: `email`, `name`, `access` (`enabled|suspended|revoked`), `scope`, `expiresAt?` (instant). `scope` is `{ projects: id[] (≤200), sections: { activities, schedule, reports }, scheduleDetail: milestones|selected|all, show: { durations, estimatedDates, dependencies, meetings, progress, forecastNotes } }`, all booleans required, plus `byProject` (≤200 × `{ project, sections, scheduleDetail, show }`): each item is shown only when the entry of every project it draws from allows it. A schedule item's `note` is shown only where `show.forecastNotes` is true.
- `invitation`: `membershipId`, `token` (`[A-Za-z0-9_-]{43,128}`: 32 random bytes or more, base64url, minted on the Mac; the server keeps only its SHA-256), `sendEmail`.

### Rules applied by the server

- **Idempotency.** The same `operationId` with the same content returns the stored ACK with `200` and `Idempotent-Replay: true`. The same `operationId` with different content is `409 operation_conflict`.
- **Order.** A revision lower than or equal to the stored one is `409 stale_revision` (with `currentRevision`).
- **Policy.** A `policyVersion` lower than the client's current one is `409 stale_policy` (with `currentPolicyVersion`): a tightened policy wins over queued messages. A client's policy version cannot go back.
- **Withdrawal wins.** `withdraw` erases the content and keeps a tombstone at that revision. A later or older `upsert` does not bring it back unless it carries `republish: true` and a higher revision. A withdrawal that arrives before its publication still wins. Withdrawing a project withdraws everything under it; withdrawing an item withdraws the reports built from it; withdrawing a client closes its portal for every member.
- **Revocation is final.** A membership with `access: "revoked"` cannot change again (`409 revoked`); giving access again takes a new membership and a new invitation. Revocation is effective on the member's next request. Revoking before acceptance kills the pending invitation.
- **References.** Every `projectId` must be a published project of the same `clientId` (`422 scope_mismatch`).
- **Invitations.** Sending a new invitation for a membership invalidates the previous one. A token is single use and never reused (`409 token_reused`). An accepted membership's address cannot change (`422 email_locked`).

### Acknowledgement

`201` when applied now, `200` on replay. Same body both times:

```json
{
  "operationId": "op_7f3c2a9e1b4d5c6f",
  "status": "applied",
  "type": "upsert",
  "kind": "scheduleItem",
  "id": "item_0a1b2c3d4e5f",
  "revision": 3,
  "policyVersion": 2,
  "state": "published",
  "appliedAt": "2026-12-03T20:15:00.000Z",
  "expiresAt": "2026-12-06T20:15:00.000Z"
}
```

`state` is `published` or `withdrawn` for content and clients, the membership state (`invited`, `active`, `suspended`, `revoked`) for memberships, and `invited` for invitations. `expiresAt` appears only for invitations. The Mac marks an outbox item delivered only on this ACK; on a network failure it retries with the same `operationId`.

## `PUT /api/v1/attachments/{id}`

One copy of a file attached to a report. Upload it before the report revision that lists it. The body is the raw file, at most 10 MB, read only up to that limit.

| Header | Value |
|---|---|
| `Content-Type` | `application/pdf`, `image/png` or `image/jpeg`. The first bytes must match it (`422 type_mismatch`). |
| `X-Client-Id` | The client's public id. It must be published and not withdrawn. |
| `X-Report-Id` | The report this copy belongs to. It may not be published yet; if it is, it must be of the same client. |
| `X-Content-SHA256` | Lower-case hex SHA-256 of the body (`422 hash_mismatch`). |
| `X-File-Name` | Percent-encoded UTF-8 name, ≤200 characters, no `/`, `\` or control characters. |

`201 { id, sha256, size }` when stored, `200` with `Idempotent-Replay: true` when the same id already holds the same content, name and report. The same id with anything different is `409 attachment_conflict`. Uploads and refusals go to the administration log.

A member downloads a listed copy at `/c/{slug}/relatorios/{reportId}/anexos/{id}`, with a session only. Every download checks again the link, the report's projects and sections, the report's current list and the file's hash; any failure is the same `404`, logged as a denial. The file is always sent as `Content-Disposition: attachment`, `no-store`, `nosniff`, under a sandboxed CSP. There is no public or signed link. Withdrawing the report or the client, or the daily purge, deletes the copy.

## `GET /api/v1/state?clientId=`

What the server holds, without content: `clients[] { id, slug, revision, policyVersion, withdrawn }`, `entities[] { kind, id, clientId, revision, withdrawn }`, `memberships[] { id, clientId, state, revision, policyVersion, acceptedAt, lastAccessAt, expiresAt, pendingInvitation: { id, expiresAt } | null }`. Used for "Reconciliar servidor" after a restore and for the access panel. `clientId` is optional.

## `GET /api/v1/events?log=access|admin&since=&clientId=&limit=`

The two logs, read apart. `access`: what visitors did (sign-in, invitation acceptance, views, denials). `admin`: every operation of this API, applied or refused, with no content. A refusal is filed under the client the operation names, so `clientId` finds it too. `limit` 1 to 1000, default 200. Newest first.

## `GET /api/v1/preview?membershipId=`

"Ver como cliente": the read model that one member gets, built by the same access module the pages use: `{ client, member, overview, activities, projects, schedule, reports }`. Writes nothing to the access log. `404 unknown_membership` for an unknown or revoked link.

## Connected GitHub mode

Optional. The service receives GitHub's webhooks, keeps them in a
durable queue and normalises them into evidence about objects. Linking evidence to tasks, attribution
and status rules stay on the Mac, which pulls the evidence. Nothing here reaches a client.

### `PUT /api/v1/github/repositories`

The whole list of monitored repositories. Deliveries for anything else are acknowledged and dropped
without their content. A repository left out loses its queued deliveries and its evidence at once.

```json
{ "repositories": [{ "id": 123456, "installationId": 7890, "fullName": "owner/name" }] }
```

`id` and `installationId` are GitHub's numeric ids: names change on rename or transfer, ids do not.
Answers `{ monitored, removed }`. `GET` returns `{ repositories, installations: [{ id, state }] }`,
where `state` is `active`, `suspended` or `revoked`.

### `GET /api/v1/github/evidence?cursor=&limit=`

Evidence that changed after `cursor` (start at `0`), oldest change first, at most `limit` (200 by
default, 1000 at most). Keep `nextCursor` and send it on the next call.

```json
{
  "items": [{ "cursor": 41, "installationId": 7890, "repositoryId": 123456, "kind": "pullRequest", "externalId": "555",
              "sourceUpdatedAt": "…", "ingestedAt": "…", "source": "webhook", "needsReconcile": true, "fields": { "number": 12, "state": "open" } }],
  "nextCursor": 41,
  "queue": { "queued": 0, "dead": 0 }
}
```

`kind` is `commit`, `pullRequest`, `review`, `checkRun` or `issue`; there is one item per object,
not per event, and an older event never overwrites a newer state. `source: "webhook"` with
`needsReconcile: true` means the state came only from a webhook and was not read back from the API
yet. Treat it as a signal, not as proof. URLs in `fields` are text to show; the service
never fetches them. A commit's `fields.files` lists the paths the push said it added, changed or
removed (at most 300), so the Mac can apply the paths a project excludes.

### `POST /api/github/webhook`

Called by GitHub only. Checked in this order: declared size (5 MB, `413`), `X-Hub-Signature-256`
(HMAC SHA-256 of the raw body with `GITHUB_WEBHOOK_SECRET`, compared in constant time, `401`),
`X-GitHub-Delivery` and `X-GitHub-Event` (`400`), a JSON object (`400`). Then the delivery is
written to the queue and the answer is `202 { outcome: "queued" | "ignored" }`. The same delivery id,
or the same signed body under another id (a replay), answers `200 { outcome: "duplicate" }` and
changes nothing. Without the secret the route answers `503 not_configured`. Repeated bad signatures
from one address get `429`.

Events kept: `push`, `pull_request`, `pull_request_review`, `check_run`, `issues`, and the access
events `installation` and `installation_repositories`. A suspended or deleted installation, or a
removed repository, drops what is queued for it; a deleted installation id never comes back.

### `POST /api/v1/github/authorize`

Owner token. Answers `{ url, expiresAt }`: the GitHub address where the owner authorises the App in the
browser, with a fresh `state` that is good once, for ten minutes. The service keeps only its hash.
Without `GITHUB_APP_CLIENT_ID` and `GITHUB_APP_CLIENT_SECRET` it answers `503 not_configured`.

### `GET /api/github/callback`

Where GitHub sends the browser back with `code` and `state`. The state is checked and spent first: a
missing, unknown, expired or already used one answers `400` and GitHub is not called. Then the code is
exchanged for a user token, `/user` and `/user/installations` are read, and those installations are
recorded (`active`, or `suspended`; a revoked id stays revoked). The token is used for these two reads and
never stored. An `installation_id` in the query is ignored: GitHub warns it can be forged. The answer is a
short text page; `502` when GitHub refuses, `429` after 20 tries a minute from one address.

## Errors

```json
{ "error": { "code": "stale_revision", "message": "A newer or equal revision is already stored.", "details": { "currentRevision": 4 } } }
```

Values that failed validation are never echoed: `details.issues` has paths and messages only.

| Status | Code |
|---|---|
| 400 | `invalid_json` |
| 401 | `unauthorized` |
| 404 | `unknown_client`, `unknown_membership` |
| 409 | `operation_conflict`, `stale_revision`, `stale_policy`, `withdrawn`, `client_withdrawn`, `slug_taken`, `revoked`, `already_accepted`, `token_reused`, `attachment_conflict` |
| 413 | `too_large` |
| 422 | `invalid_schema`, `scope_mismatch`, `email_locked`, `unknown_attachment`, `empty_file`, `type_mismatch`, `hash_mismatch` |
| 429 | `rate_limited` |
| 500 | `internal` (nothing was stored) |

Retry only `429`, `500` and network failures, with the same `operationId`. Every `4xx` other than `429` needs a change on the Mac before trying again.

## Maintenance routes

- `GET /api/health`: `{ ok: true }` or `503`. No credentials, nothing else said.
- `POST /api/cron/purge` with `Authorization: Bearer <CRON_SECRET>`: deletes access events past `ACCESS_LOG_RETENTION_DAYS`, administration events past `ADMIN_LOG_RETENTION_DAYS`, acknowledgements older than 30 days, expired codes, attachment copies no published report lists a day after upload, and files without a record an hour after they were written.
- `POST /api/cron/github` with `Authorization: Bearer <CRON_SECRET>`: works the GitHub queue (failures back off from 1 minute to 1 hour and become `dead` after 8 attempts), then reads back pull requests known only from webhooks, with their check runs, through the GitHub App. Without `GITHUB_APP_ID` and `GITHUB_APP_PRIVATE_KEY` it reports `reconciliation.status: "unconfigured"`. When GitHub answers a rate limit (`403` or `429`), that installation is left alone until `retry-after`, or until `x-ratelimit-reset` when `x-ratelimit-remaining` is `0`; without either it waits 1 minute, doubled for each limit in a row, at most 1 hour. `reconciliation.limited` counts those answers; a later read that goes through clears the pause. The purge also deletes processed deliveries after 30 days.
- `PORTAL_LOCKED=true`: visitors get a `503` maintenance page; this API keeps answering the owner so the Mac can reconcile after a restore.
