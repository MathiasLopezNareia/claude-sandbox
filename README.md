# Claude Sandbox

A fully sandboxed Docker environment for running [Claude Code](https://github.com/anthropics/claude-code). Nothing from your host is exposed: there are no bind mounts. Code lives inside named Docker volumes, so even files Claude generates never touch your host filesystem.

Workflow: open a shell in the container, `git clone` whatever project you want to work on into `/workspace`, let Claude do its thing, commit and push back to the remote. When you're done, the volume keeps your work for next time, or you wipe it and start fresh.

The container supports **both** authentication methods:

- **Subscription (Pro / Max / Team):** log in once via OAuth; the token persists in a named volume.
- **API key (pay-per-token):** export `ANTHROPIC_API_KEY` on the host and Compose passes it through.

If both are available, claude-code prefers the API key. Unset the env var on the host to force subscription auth.

## Requirements

- Docker Desktop (or Docker Engine + Compose v2)
- An Anthropic account — Pro/Max/Team subscription **or** an API key

## Project layout

```
.
├── Dockerfile          # node:24-slim + git + ripgrep + firewall tools + claude-code CLI
├── docker-compose.yml  # firewall sidecar + claude service, two named volumes, hardening
├── entrypoint.sh       # firewall sidecar: applies the allowlist, then holds the netns
├── init-firewall.sh    # iptables/ipset egress allowlist (adapted from Anthropic's devcontainer)
├── .env.example        # template for ANTHROPIC_API_KEY + firewall options (copy to .env)
├── .gitignore          # ignores .env
├── .dockerignore       # trims the build context sent to the Docker daemon
└── README.md
```

There is **no shared directory** between your host and the container. Two Docker-managed named volumes hold all container state:

- `claude-sandbox_home` → mounted at `/home/claude` — Claude login token, `gh` token, shell history, npm cache, anything else under the user's home.
- `claude-sandbox_workspace` → mounted at `/workspace` — every project you clone and every file Claude writes.

Neither volume is reachable from Finder/Spotlight. The only way out of the sandbox is `git push` to a remote.

## 1. Build the image

```bash
docker compose build
```

This installs `git`, `ripgrep`, `curl`, `ca-certificates` and the `@anthropic-ai/claude-code` npm package on top of `node:24-slim`. Git user identity is written to `/etc/gitconfig` (system-wide, edit the `Dockerfile` to change it).

## 2. Start the container

```bash
docker compose up -d
```

On first run, Compose creates both named volumes. They persist across container restarts and `docker compose down`. Check it is running:

```bash
docker compose ps
```

## 3. Open a shell inside the container

```bash
docker compose exec claude bash
```

Your working directory is `/workspace`, backed by the `workspace` named volume. It is empty on the first run — clone projects into it as described below.

## 4. Authenticate

### Option A — Subscription (Pro / Max / Team)

Make sure `ANTHROPIC_API_KEY` is **not** set in your host shell, then inside the container run:

```bash
claude
```

The first time, the CLI prints a URL and a code. Open the URL in your host browser, sign in with the Anthropic account that owns your subscription, and paste the code back into the prompt. After approval, the token is stored at `/home/claude/.claude.json` inside the named volume — you will not have to log in again as long as the volume exists.

### Option B — API key (pay-per-token)

Two ways to provide the key:

**Via `.env` file (recommended, persistent):**

```bash
cp .env.example .env
# edit .env and set ANTHROPIC_API_KEY=sk-ant-...
docker compose up -d
```

Compose auto-loads `.env` from the project directory and passes the variable through to the container. The `.env` file is gitignored / dockerignored so the key never leaves your machine.

**Via host shell export (one-off):**

```bash
export ANTHROPIC_API_KEY=sk-ant-...
docker compose up -d
```

> **Heads up:** if both an API key and a subscription token are available, claude-code uses the API key. Remove the line from `.env` (or `unset ANTHROPIC_API_KEY` and restart) to switch back to subscription auth.

## 5. Clone a project to work on

Inside the container shell:

```bash
cd /workspace
git clone https://github.com/<you>/<repo>.git
cd <repo>
claude
```

To push commits back, you need a git credential inside the container. GitHub CLI is baked into the image; authenticate it once and the token persists in the `/home/claude` volume:

```bash
# inside the container, one time
gh auth login
```

After that, `git push` works for any repo cloned via HTTPS.

## 6. Daily flow

After the initial setup (sections 1-5), this is the everyday loop:

```bash
# start the container if it's not already running
docker compose up -d

# open a shell as the `claude` user, with cwd /workspace
docker compose exec claude bash

# inside the container: pick a project and launch Claude
cd /workspace/<repo>
claude
```

Exit the shell with `exit` or Ctrl+D. The container keeps running in the background — you can re-enter at any time with another `docker compose exec claude bash`, even from a different terminal window. Multiple shells against the same container are fine.

When you're done for the day (or want to free RAM), stop the container:

```bash
docker compose down
```

Both volumes survive `down`, so your login, session history, and any work in progress in `/workspace` come back when you `up` again.

## 7. Reset

To wipe everything (login, history, all cloned projects, all Claude-generated files) and start fresh:

```bash
docker compose down -v
```

The `-v` flag removes the named volumes too. The next `up` will recreate them empty, and you will have to re-authenticate Claude and `gh`.

## Updating Claude Code

The CLI version is **baked into the image at build time** and updated by
rebuilding — not by the in-container auto-updater. Auto-update is intentionally
left disabled-by-failure: Claude runs as an unprivileged user that can't write to
the root-owned global npm directory, and the egress firewall blocks the native
installer's download hosts. This is by design — runtime egress stays minimal and
the version is reproducible.

You'll still see Claude's **"new version available"** notice when a release comes
out (the update *check* works; only the *install* fails). That notice is the
signal: whoever is using the sandbox decides whether to update, then rebuilds.

To update to the latest release:

```bash
docker compose build --build-arg CLAUDE_VERSION=latest --no-cache
docker compose up -d
```

To update to (or pin) a specific version — faster, since it invalidates only the
npm layer instead of the whole image:

```bash
CLAUDE_VERSION=2.1.161 docker compose build
docker compose up -d
```

`CLAUDE_VERSION` can also be set in `.env` to make a pin persistent across
rebuilds. The volumes survive the rebuild, so your login, `gh` token, and
`/workspace` are untouched.

## What's isolated, what's shared

The container sees:

- `/workspace` — named Docker volume (not visible from your host filesystem)
- `/home/claude` — named Docker volume for Claude credentials and shell state
- Outbound internet (required by the Claude API and for `git clone`)

The container does **not** see:

- Any file on your host — no bind mounts of any kind
- Your home directory, SSH keys, AWS/GCP credentials, browser profiles
- The Docker socket

Additional hardening applied:

- `cap_drop: ALL` on both containers — the `claude` container runs with **zero**
  capabilities; the firewall sidecar adds back only `NET_ADMIN`/`NET_RAW`
- `security_opt: no-new-privileges:true` — blocks privilege escalation via setuid binaries
- Resource caps (`cpus`, `mem_limit`, `pids_limit`) — a runaway process can't take down the host
- **Egress firewall** — see below

### Egress firewall (the important part for autonomous use)

The host filesystem isolation above protects your *files*. But the most valuable
secrets live **inside** the sandbox: your `ANTHROPIC_API_KEY`, the Claude OAuth
token in `/home/claude`, and any `gh`/git credential. Without network controls, a
prompt-injected or misled Claude — especially one run with
`--dangerously-skip-permissions` in a loop — could exfiltrate those with a single
`curl`, or abuse a broadly-scoped GitHub token across all your repos.

So this sandbox ships an **egress allowlist firewall** (`init-firewall.sh`,
adapted from [Anthropic's official devcontainer](https://github.com/anthropics/claude-code/blob/main/.devcontainer/init-firewall.sh)),
applied by a **separate privileged sidecar** rather than from inside the workspace:

- The **`firewall`** container runs as root with only `NET_ADMIN`/`NET_RAW`, applies
  the allowlist to its network namespace, then holds that namespace open.
- The **`claude`** container joins that namespace (`network_mode: service:firewall`),
  runs as the unprivileged `claude` user with **no capabilities and no sudo**, and
  only starts once the firewall's healthcheck is green (no startup race).

Default policy is **DROP**; only these are allowed outbound:

- DNS, SSH, localhost, and the local Docker network
- GitHub's published IP ranges (for `git clone`/`push` over HTTPS)
- Anthropic APIs and auth (`api.anthropic.com`, `console.anthropic.com`, `claude.ai`), npm, and telemetry
- Anything you add via `ADDITIONAL_ALLOWED_DOMAINS` (e.g. `gitlab.com pypi.org`)

Because the rules live in a namespace owned by a container Claude can't enter, and
the `claude` user has no `CAP_NET_ADMIN`, **Claude cannot flush or modify the
firewall** — even in bypass mode. Verified: from inside the `claude` container,
`iptables -F` returns *"Permission denied (you must be root)"*, reaching
`example.com` or a raw IP is blocked, and `api.github.com` / `api.anthropic.com`
still work.

Note that `docker compose up` now starts **two** containers (`firewall` and
`claude`); `docker compose exec claude bash` still drops you into the workspace as
the `claude` user exactly as before.

`FIREWALL_MODE` controls failure behaviour (set in `.env`):

- `enforce` (default) — **fail closed**: if the firewall can't be applied (e.g. you
  forgot the capabilities), the container refuses to start.
- `warn` — start without a firewall but log loudly (unsafe).
- `off` — skip the firewall (unsafe; debugging only).

> **Caveat (from Anthropic's own docs):** an egress allowlist greatly reduces, but
> does not eliminate, exfiltration risk — data can still leave through any allowed
> destination (e.g. pushing to a GitHub repo you control). Treat anything inside the
> sandbox as reachable by a sufficiently determined malicious project, scope your
> tokens to a single repo, and only point Claude at repositories you trust.

The host filesystem boundary itself is only crossed by what you allow over the
network. If you never run files Claude wrote on your host, your host's *files* stay
unreachable.

## Customization

- **Set the git identity:** set `GIT_USER_EMAIL` and `GIT_USER_NAME` in `.env`, then `docker compose build`. The values are applied at build time via Docker build args and baked into `/etc/gitconfig`. If not set, defaults to `claude@sandbox.local` / `Claude Sandbox`.
- **Add tools Claude can use:** append packages to the `apt-get install` line or add a new `RUN` step.
- **Expose ports / add services:** edit `docker-compose.yml`.
