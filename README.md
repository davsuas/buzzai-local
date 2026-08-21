# buzzai-local

A self-hosted [Buzz](https://github.com/block/buzz) relay running on Docker Desktop.

Buzz is a self-hostable workspace where humans and AI agents share the same rooms.
It is a Nostr relay: every message, reaction, workflow step, review approval, and
git event is a signed event in one unified log.

This repo contains **only deployment config** — no application source. The relay
itself is the prebuilt `ghcr.io/block/buzz` image.

**Connecting the desktop app?** See [`QUICKSTART.md`](QUICKSTART.md) — this file
covers running the relay; that one covers getting a client onto it.

---

## Stack

| Service | Image | Host port | Purpose |
|---|---|---|---|
| `relay` | `ghcr.io/block/buzz:main` | **3090** → 3000 | Nostr WebSocket + REST + web bundle |
| | | 8080 | `/_liveness`, `/_readiness`, `/_status` |
| | | 9102 | Prometheus `/metrics` |
| `postgres` | `postgres:17-alpine` | 5432 | Events, full-text search, ref manifests |
| `redis` | `redis:7-alpine` | 6379 | Pub/sub, rate limits, cache invalidation |
| `minio` | `minio/minio:RELEASE.2025-09-07T16-13-09Z` | 9000 / 9001 | S3 media + git pack objects |
| `minio-init` | `minio/mc:RELEASE.2025-08-13T08-35-41Z` | — | Creates the `buzz-media` bucket, then exits 0 |

Every port is bound to `127.0.0.1`, not `0.0.0.0` — this is a laptop, not a VPS.

Relay version in use: **0.2.1**. Supported NIPs: 1, 2, 10, 11, 16, 17, 23, 25, 29,
33, 38, 42, 43, 50, 56, plus the `nip-er` extension.

### Why not the upstream compose file?

Upstream ships two, and picking the wrong one silently breaks things:

- **`docker-compose.yml`** (repo root) — dev infra *only*. Postgres/Redis/MinIO/
  Keycloak/Adminer/Prometheus, no relay. It expects you to run the relay natively
  with `just dev`. Its `.env.example` is a **native-dev** file: every URL is
  `localhost`, which is wrong inside a container.
- **`deploy/compose/compose.yml`** — the single-node bundle that actually runs the
  relay in a container.

**This repo is adapted from `deploy/compose/`**, with production TLS/Caddy dropped
and everything pointed at `localhost`.

---

## Prerequisites

- Docker Desktop with Compose v2.24.4+
- Nothing else. No Rust, Node, or `just` — the image is prebuilt.

---

## Quick start (fresh install)

```bash
cp .env.example .env
```

Generate the two Nostr identities. **`--entrypoint` is mandatory** (see [Gotchas](#gotchas)):

```bash
docker run --rm --entrypoint /usr/local/bin/buzz-admin \
  ghcr.io/block/buzz:main generate-key
```

Run it **twice** — these are separate identities:

| Run | Use |
|---|---|
| 1st | Secret → `BUZZ_RELAY_PRIVATE_KEY`. The relay's own signing key. |
| 2nd | Public → `RELAY_OWNER_PUBKEY`. **Keep its secret** — that is your owner login. |

Generate the remaining secrets. **Use hex** — see the URL-safety gotcha below:

```bash
openssl rand -hex 24   # POSTGRES_PASSWORD
openssl rand -hex 24   # REDIS_PASSWORD
openssl rand -hex 24   # BUZZ_S3_ACCESS_KEY  (prefix with letters if you like)
openssl rand -hex 24   # BUZZ_S3_SECRET_KEY
openssl rand -hex 64   # BUZZ_GIT_HOOK_HMAC_SECRET
```

Start it:

```bash
docker compose up -d --wait
curl -fsS http://127.0.0.1:8080/_liveness
```

Open **`http://localhost:3090/`** — not `127.0.0.1`. See the host gotcha below.

---

## Daily operations

```bash
docker compose up -d --wait          # start
docker compose down                  # stop, keep data
docker compose logs -f relay         # follow relay logs
docker compose ps                    # health status
docker compose pull && \
  docker compose up -d --wait        # upgrade

# Membership (no --entrypoint needed: exec bypasses ENTRYPOINT)
docker compose exec relay /usr/local/bin/buzz-admin list-members
docker compose exec relay /usr/local/bin/buzz-admin add-member --pubkey <npub-or-hex>
docker compose exec relay /usr/local/bin/buzz-admin remove-member --pubkey <npub-or-hex>
```

Adding several members in a loop? Put `sleep 1` between calls — same-second
timestamps collide in the kind:13534 roster event. Never parallelise with `xargs -P`.

**`docker compose down -v` destroys all four volumes.** That is the only command
here that loses data.

---

## Connecting

The relay is not a chat website. Its clients are the **Buzz desktop app**, the CLI,
and ACP agents, all speaking Nostr over:

```
ws://localhost:3090
```

For an ACP agent, point the harness at this relay:

```bash
BUZZ_PRIVATE_KEY=<agent hex key> \
BUZZ_RELAY_URL=ws://localhost:3090 \
buzz-acp
```

Note the two similarly-named variables: the relay reads `RELAY_URL` (its own public
identity); the ACP harness reads `BUZZ_RELAY_URL` (its connection target).

---

## Configuration

All settings live in `.env`, which is gitignored. `.env.example` is the committed
template and documents every field.

### Identity — changing these has consequences

| Variable | Notes |
|---|---|
| `RELAY_URL` | `ws://localhost:3090`. **Part of the tenant key** — see gotchas. |
| `RELAY_OWNER_PUBKEY` | 64-hex. Deliberately *not* `BUZZ_`-prefixed. |
| `BUZZ_RELAY_PRIVATE_KEY` | 64-hex. Rotating it breaks author resolution on stored events. |
| `BUZZ_GIT_HOOK_HMAC_SECRET` | Shared secret for git hooks. |

### Behaviour

| Variable | Value here | Effect |
|---|---|---|
| `BUZZ_REQUIRE_AUTH_TOKEN` | `true` | REST requests need token auth |
| `BUZZ_REQUIRE_RELAY_MEMBERSHIP` | `true` | Closed relay — roster required |
| `BUZZ_AUTO_MIGRATE` | `true` | Runs embedded SQLx migrations at boot |
| `BUZZ_SERVE_GIT_WEB_GUI` | `true` | Serves the repo-browser SPA at `/` and `/repos/*` |
| `BUZZ_GIT_CONFORMANCE_PROBE` | `true` | Git conformance check at startup |

`BUZZ_AUTO_MIGRATE=true` is right for a local box that you recreate freely. Upstream
defaults it off in production so migrations are a deliberate step.

### Storage

`BUZZ_S3_ENDPOINT`, `BUZZ_S3_ADDRESSING_STYLE`, and `BUZZ_GIT_REPO_PATH` are pinned
in `docker-compose.yml`, not `.env` — they are wiring, not preference.

`BUZZ_MEDIA_SERVER_DOMAIN` is **inert**: no code reads it. It is kept only to match
upstream's file.

---

## Gotchas

Each of these cost real debugging time. They are all verified against the source.

### 1. `buzz-admin` needs `--entrypoint`

The image's `ENTRYPOINT` is `/usr/local/bin/buzz-relay`, so a trailing command is
appended as *arguments to the relay* rather than replacing it. The relay then boots,
finds no database, and dies:

```
Error: DB connection failed: pool timed out while waiting for an open connection
```

```bash
# Wrong — boots the relay
docker run --rm ghcr.io/block/buzz:main /usr/local/bin/buzz-admin generate-key

# Right
docker run --rm --entrypoint /usr/local/bin/buzz-admin \
  ghcr.io/block/buzz:main generate-key
```

`docker compose exec` does not use `ENTRYPOINT`, so no flag is needed there.

### 2. Passwords in URLs must be URL-safe

`DATABASE_URL` and `REDIS_URL` are built by **string-interpolating** the password
into a URL. A `#`, `%`, `@`, `/`, or `?` corrupts it. A `#` in `REDIS_PASSWORD`
terminates the URL at the fragment delimiter:

```
Error: Redis pool creation failed: Config: Redis: Redis URL did not parse - InvalidClientConfig
```

`%` is worse — it may parse as a percent-escape and fail intermittently rather than
loudly. **Use `openssl rand -hex`.**

This applies *only* to URL-interpolated credentials. `BUZZ_S3_ACCESS_KEY` and
`BUZZ_S3_SECRET_KEY` are passed as plain env vars and never re-parsed by a shell, so
symbols like `\ " ^ :` are fine there — verified working with MinIO.

### 3. Use `localhost`, never `127.0.0.1`

```
http://localhost:3090/   → 200  (SPA)
http://127.0.0.1:3090/   → 404  "relay: no community is configured for this host"
```

The relay resolves the community from the request `Host` header and **fails closed**
on an unmapped host. Your community is seeded from `RELAY_URL` as `localhost:3090`,
so `127.0.0.1:3090` is a genuinely different, unmapped host. It refuses to fall back
to a default tenant, and it will not echo the host back, so callers cannot probe
which communities exist.

Health (8080) and metrics (9102) are plain listeners with no tenant binding — any
host works there.

### 4. `RELAY_URL` is part of the tenant key

`relay_url_authority()` keeps the host **plus any non-default port**, and that string
is the community lookup key. `localhost:3000` and `localhost:3090` are different
communities.

On a fresh database this is free. **After the community is seeded, changing the port
orphans it** and `buzz-admin` fails closed:

```
RELAY_URL host 'localhost:NNNN' is not mapped to a community.
```

The fix is to change `RELAY_URL` back, not to guess. Confirm what got seeded:

```
Deployment community ensured  host=localhost:3090  community=<uuid>
```

### 5. `GET /` is 404 unless the GUI flag is on

The bundled web bundle is not a general web client. By default it serves only
`/invite/<code>` and `/assets/*`. `/` and `/repos/*` require
`BUZZ_SERVE_GIT_WEB_GUI=true` — and that is a **git repo browser**, not chat.

`GET /` with `Accept: application/nostr+json` always returns the NIP-11 document
regardless of the flag.

### 6. `BUZZ_GIT_REPO_PATH` is scratch, not storage

Despite the name, this holds **no durable data**. Repos are hydrated on demand into
a `TempDir` under this path, served, then discarded. Durable git state is Postgres
(ref manifests) + MinIO (pack objects).

What it actually holds: ephemeral bare repos, subprocess temp files, and the
pack/index cache (`.pack-cache`, up to 5 GiB by default).

It still deserves the volume — without it the path falls back to `./repos` inside
the container's overlay layer, so the cache is wiped on every recreate and every
clone re-downloads packs from MinIO. Losing this volume costs cache warmth and
nothing else.

### 7. `$$` in compose entrypoints

In `minio-init`, container env vars are written `$${VAR}`. A single `$` would be
interpolated by Compose at parse time from the **host** environment — which is
empty — producing blank credentials.

---

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `pool timed out while waiting for an open connection` from a `docker run` | Missing `--entrypoint`; you started the relay by accident | Use `--entrypoint /usr/local/bin/buzz-admin` |
| `Redis URL did not parse - InvalidClientConfig` | `#`/`%`/`@` in `REDIS_PASSWORD` | Rotate to hex; free — see below |
| `relay: no community is configured for this host` | Reached via `127.0.0.1`, or `RELAY_URL` port changed after seeding | Use `localhost:3090`, or restore `RELAY_URL` |
| `GET /` → 404 | `BUZZ_SERVE_GIT_WEB_GUI` unset | Set it `true`, recreate relay |
| `set POSTGRES_PASSWORD` at `up` | `.env` missing or placeholder left | `cp .env.example .env`, fill every `CHANGE_ME` |
| relay `unhealthy`, restart-looping | Read the actual error | `docker compose logs relay \| tail -30` |

### Rotating credentials

**Redis — free.** The password is a `--requirepass` flag, not volume state:

```bash
# edit REDIS_PASSWORD in .env, then
docker compose up -d --wait
```

**Postgres — needs `ALTER USER`.** The image applies `POSTGRES_PASSWORD` only when
initializing an *empty* data dir, so editing `.env` alone leaves the role on the old
password and breaks relay auth. Correct order:

```bash
OLD=$(grep '^POSTGRES_PASSWORD=' .env | cut -d= -f2-)
NEW=$(openssl rand -hex 24)

docker compose exec -T -e PGPASSWORD="$OLD" postgres \
  psql -U buzz -d buzz -h 127.0.0.1 -v ON_ERROR_STOP=1 \
  -c "ALTER USER buzz WITH PASSWORD '$NEW';"

# now update POSTGRES_PASSWORD in .env, then
docker compose up -d --wait --force-recreate postgres relay
```

`-h 127.0.0.1` forces TCP so scram auth is actually exercised; the local unix socket
is trust-auth in the official image and would not prove the password works.

Verify the community UUID is unchanged in the relay log — that confirms no data loss.

---

## Backup

`.env` is the single most important file. Losing `BUZZ_RELAY_PRIVATE_KEY` breaks
author resolution on every event already stored.

Back up together, from one maintenance window:

1. **`.env`** — relay key, DB/Redis/S3 secrets, git hook HMAC
2. **Owner secret key** — your login; see below
3. **Postgres** — `pg_dump`, or a quiesced volume snapshot
4. **MinIO bucket** — media and git pack objects

The `buzz-git-data` volume is a disposable cache and needs no backup.

Volumes: `buzz-local_buzz-{postgres,redis,minio,git}-data`.

### Your owner key

`.env.owner-key` (mode 600, gitignored via the `.env.*` rule) holds the keypair whose
**secret key is your owner login**. It exists nowhere else and is not recoverable.

**Move it into a password manager and delete the file.**

---

## Security notes

- Every port binds `127.0.0.1`. Do not widen this without putting TLS in front —
  upstream's `deploy/compose/compose.caddy.yml` does that with Let's Encrypt.
- `.env` and `.env.owner-key` are mode 600 and gitignored. Verify before pushing:
  `git status --short`.
- `ghcr.io/block/buzz:main` is a **pre-release** tag that moves. Pin
  `ghcr.io/block/buzz:sha-<7>` or a semver tag once your setup settles.
- The `buzz-media` bucket is set to `anonymous: none` on purpose. Making it public
  contradicts Blossom auth, which requires a `t=get` token on `GET /media/*`.

---

## Upstream reference

- Repo — <https://github.com/block/buzz>
- Compose bundle this is based on — `deploy/compose/` (its `README.md` covers TLS,
  Helm, and the production backup checklist)
- Architecture — `ARCHITECTURE.md`
- Nostr event kinds — `NOSTR.md`

Source paths cited above, for re-verification against a newer image:

| Claim | Location |
|---|---|
| S3 env var names, defaults | `crates/buzz-relay/src/config.rs:737` |
| `BUZZ_GIT_REPO_PATH` default | `crates/buzz-relay/src/config.rs:822` |
| Tenant key keeps the port | `crates/buzz-core/src/tenant.rs:156` |
| SPA route allowlist | `crates/buzz-relay/src/router.rs:229` |
| Host fails closed | `crates/buzz-relay/src/router.rs:308` |
| Git scratch dir is a `TempDir` | `crates/buzz-relay/src/api/git/hydrate.rs:299` |
| `buzz-admin` never dials `RELAY_URL` | `crates/buzz-admin/src/main.rs:452` |
