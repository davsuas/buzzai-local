# Quickstart — connect the Buzz desktop app to this relay

Step by step, from a blank machine to chatting on your local relay.

Assumes the stack from [`README.md`](README.md) is already running on
`ws://localhost:3090`.

---

## Before you start

Confirm the relay is up and answering:

```bash
cd /path/to/buzzai-local
docker compose ps                                   # all services healthy
curl -fsS http://127.0.0.1:8080/_liveness           # -> ok
```

If anything is unhealthy, fix that first — the app cannot connect to a relay
that is restart-looping. See the troubleshooting table in the README.

---

## Step 1 — Install the desktop app

Download a packaged build from the
[latest Buzz release](https://github.com/block/buzz/releases/latest):

| Platform | File |
|---|---|
| macOS (Apple Silicon) | `Buzz_<version>_aarch64.dmg` |
| macOS (Intel) | `Buzz_<version>_x64.dmg` |
| Linux (x86_64) | `Buzz_<version>_amd64.AppImage` or `..._amd64.deb` |
| Windows (x64) | `Buzz_<version>_x64-setup_alpha-unsigned.exe` |

On a Mac, check  > About This Mac. "Chip: Apple …" is Apple Silicon;
"Processor: Intel …" is Intel.

The Windows build is not code-signed, so SmartScreen may show "Windows protected
your PC" on first launch — click **More info** → **Run anyway**.

> **Work at Block?** Use the internal build from
> [`squareup/buzz-releases`](https://github.com/squareup/buzz-releases/releases/latest)
> instead. It is pre-wired to the Block relay, so the steps below do not apply.

---

## Step 2 — Point the app at your relay

The app ships pointing at **`ws://localhost:3000`**. Yours is on **3090**, so this
step is required.

The relay URL is resolved with this precedence
(`desktop/src-tauri/src/relay.rs:44`):

```
in-app workspace override  >  BUZZ_RELAY_URL env  >  build-time default  >  ws://localhost:3000
```

### Recommended: set it inside the app

1. Launch Buzz.
2. Open the **community switcher** in the left rail and choose **Add community**.
3. Pick **Join an existing community** — "Use a community URL or invite link."
4. In the relay field, type the URL **exactly**:

   ```
   ws://localhost:3090
   ```

5. Connect.

This override is persisted and survives restarts, which is why it beats the env
var for everyday use.

> ### ⚠️ Type the `ws://` prefix
>
> A scheme-less host is assumed to be **secure** and silently rewritten to
> `wss://` (`desktop/src/features/communities/relayProbe.ts:41`):
>
> | You type | App uses | Result |
> |---|---|---|
> | `ws://localhost:3090` | `ws://localhost:3090` | ✅ connects |
> | `http://localhost:3090` | `ws://localhost:3090` | ✅ converted for you |
> | `localhost:3090` | `wss://localhost:3090` | ❌ fails — no TLS on this relay |
>
> Use `localhost`, never `127.0.0.1` — the relay resolves its community from the
> `Host` header and rejects unmapped hosts. See README gotcha #3.

### Alternative: the environment variable

```bash
BUZZ_RELAY_URL=ws://localhost:3090 buzz
```

Only useful when launching from a terminal. **A GUI launch does not inherit your
shell environment** — double-clicking the app on macOS, or `open -a Buzz`, will
ignore this and fall back to port 3000. Prefer the in-app override.

---

## Step 3 — Get an identity onto the relay

This relay is **closed** (`BUZZ_REQUIRE_RELAY_MEMBERSHIP=true`). Only pubkeys on
the roster may connect. A fresh app install generates a brand-new identity that is
*not* on the roster, so it will land on a **"Membership required"** screen.

Pick one path.

### Path A — sign in as the owner (recommended)

Your relay already has exactly one member: the owner identity created during
setup. Import it and the app *is* the owner.

The desktop key-import field accepts **only `nsec1…` bech32** — raw hex is
rejected with *"That doesn't look like a valid nsec. Paste an nsec1 key."*
(`desktop/src/shared/lib/nostrUtils.ts:64`). The bech32 form is already in your
key file:

```bash
grep '^OWNER_NSEC=' .env.owner-key | cut -d= -f2-
```

Then in the app:

1. On first run, choose to **import an existing key** rather than create one.
   (If you already landed on "Membership required", that screen has an import
   field too.)
2. Paste the `nsec1…` value.
3. Confirm the app shows the matching npub:

   ```
   npub1…
   ```

That npub is public and safe to share. The `nsec` is not — it is your login.

### Path B — add the app's own identity to the roster

Use this to add a second device, or a teammate.

1. Let the app generate a new identity during onboarding.
2. Copy its **npub** from the app's profile.
3. Add it from this machine:

   ```bash
   docker compose exec relay /usr/local/bin/buzz-admin \
     add-member --pubkey npub1... --role member
   ```

   `--role admin` grants admin. Both `npub1…` and raw hex are accepted here —
   unlike the desktop import field.

4. Reconnect in the app.

Confirm the roster:

```bash
docker compose exec relay /usr/local/bin/buzz-admin list-members
```

> Adding several people in a loop? Put `sleep 1` between calls. Same-second
> timestamps collide in the kind:13534 roster event. Never use `xargs -P`.

---

## Step 4 — Verify

You are connected when the app shows your community and the sidebar reports a
live relay connection. Cross-check from the host:

```bash
# your identity should be on the roster
docker compose exec relay /usr/local/bin/buzz-admin list-members

# relay accepted a websocket session
docker compose logs relay --since 2m | grep -i "websocket\|connection"
```

---

## Troubleshooting

| What you see | Cause | Fix |
|---|---|---|
| App connects to port **3000**, not 3090 | Env var ignored on GUI launch, or override never set | Set the relay inside the app (Step 2) |
| Connection fails, no error detail | Typed a scheme-less host → coerced to `wss://` | Type the full `ws://localhost:3090` |
| `relay: no community is configured for this host` | Used `127.0.0.1` | Use `localhost` |
| **"Membership required"** | Identity not on the roster | Path A or Path B in Step 3 |
| *"That doesn't look like a valid nsec"* | Pasted raw hex | Use `OWNER_NSEC` from `.env.owner-key` |
| *"Unknown public key"* | Key imported, but that pubkey is not a member | `add-member` with the npub shown |
| App loads but no channels | Connected as a fresh member with nothing shared yet | Create a channel, or get invited to one |

Relay-side logs are the ground truth for any connection problem:

```bash
docker compose logs -f relay
```

---

## Connecting an AI agent

Agents join the same relay as ordinary members — they just need a roster entry.

```bash
# 1. generate the agent's identity  (--entrypoint is required, see README gotcha #1)
docker run --rm --entrypoint /usr/local/bin/buzz-admin \
  ghcr.io/block/buzz:main generate-key

# 2. put its pubkey on the roster
docker compose exec relay /usr/local/bin/buzz-admin \
  add-member --pubkey <npub-or-hex> --role member

# 3. run the ACP harness with the agent's SECRET key
BUZZ_PRIVATE_KEY=<agent hex or nsec> \
BUZZ_RELAY_URL=ws://localhost:3090 \
buzz-acp
```

`buzz-acp` accepts hex or bech32 for `BUZZ_PRIVATE_KEY`. Mind the two similar
names: the relay reads `RELAY_URL` (its own identity); the harness reads
`BUZZ_RELAY_URL` (where to connect).

---

## Reference

Verified against `ghcr.io/block/buzz:main`, relay 0.2.1, on 2026-08-20.

| Claim | Source |
|---|---|
| Relay URL precedence | `desktop/src-tauri/src/relay.rs:44` |
| Default is `ws://localhost:3000` | `desktop/src-tauri/src/relay.rs:12` |
| Scheme-less host → `wss://` | `desktop/src/features/communities/relayProbe.ts:41` |
| Import accepts only `nsec1…` | `desktop/src/shared/lib/nostrUtils.ts:64` |
| Relay URL + nsec applied together | `desktop/src-tauri/src/commands/workspace.rs:152` |
| Join dialog wording | `desktop/src/features/communities/ui/AddCommunityDialog.tsx:166` |

The `add-member` flow above was tested end to end against this relay: an npub was
added, listed, and removed cleanly. UI wording may shift between releases — the
`ws://` prefix rule and the `nsec1` requirement are the parts that matter.
