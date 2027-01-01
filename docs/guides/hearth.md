# Haven Hearth

> This document describes deploying and configuring the Hearth VPS — the core services node.

[← Back to Guide](./index.md)

Hearth is the core VPS. It runs as a single Docker Compose stack on a Hetzner CX23: Caddy, Authentik, Vaultwarden, and Portainer.

**Prerequisites:** `infra.yml` must have run successfully (VPS + firewall exist, see [infrastructure.md](./infrastructure.md)), DNS A records must be configured at INWX (see [Infrastructure DNS Records](./infrastructure.md#infrastructure-dns-records)), and all Infisical Cloud secrets must already be populated (see [setup.md](./setup.md)).

> **No bootstrap phase needed.** Infisical is a **SaaS** ([Infisical Cloud](./setup.md#infisical-cloud-setup)), so every secret already exists in Infisical *before* Hearth is ever provisioned. Hearth deploys in one pass. All bootstrap services (Infisical, Terraform Cloud, Bitwarden Cloud) are hosted externally and are not part of the Hearth VPS.

---

## What gets deployed

| Service                                        | Purpose                                       | URL                          |
| ---------------------------------------------- | --------------------------------------------- | ---------------------------- |
| Caddy                                          | Reverse proxy + automatic TLS (Let's Encrypt) | — (fronts everything below)  |
| Authentik (server + worker + Postgres + Redis) | SSO / OIDC identity provider                  | `https://auth.{domain}`      |
| Vaultwarden                                    | Password manager                              | `https://vault.{domain}`     |
| Portainer                                      | Container management UI                       | `https://portainer.{domain}` |

There is no `secrets.{domain}` entry. Infisical Cloud is hosted by Infisical, not by Hearth.

---

## Hearth Init (`hearth-init.yml`)

One-time bootstrap of a fresh server: creates the deploy user, installs Docker, configures system settings, and generates the BorgBackup SSH key pair. Safe to re-run — all tasks are idempotent, but normally only needed once per server. A real re-run on the live server upgrades every package (`upgrade: dist`), Docker Engine included, which restarts all containers: preview it with `dry_run` first.

| Task                    | Details                                                                    |
| ----------------------- | -------------------------------------------------------------------------- |
| Set timezone            | Configured via `haven_timezone` variable                                   |
| Install packages        | `curl`, `ca-certificates`, `gnupg`, `borgbackup`, `fail2ban`, `jq`, others |
| Install Docker          | Official Docker CE repository, pinned version                              |
| Create `haven` user     | System user, home `/opt/haven`, member of `docker` group                   |
| Create directory tree   | `/opt/haven/etc`, `/opt/haven/var/data`, `/opt/haven/var/certs`, etc.      |
| Generate BorgBackup key | `borg_ed25519` SSH key pair in `/opt/haven/.ssh/`                          |
| SSH hardening           | `PermitRootLogin prohibit-password`, `PasswordAuthentication no`           |

**Service directories:**

```ascii
/opt/haven/
├── etc/                    ← Config files (compose, Caddyfile, .env)
│   ├── caddy/
│   │   └── config/
│   └── authentik/
│       └── templates/      ← Owned by uid 1000 (authentik container user)
├── scripts/                ← Backup script (deployed by hearth-config)
└── var/
    ├── certs/              ← Caddy TLS certificates (root:root 0777)
    └── data/
        ├── authentik/
        │   ├── postgresql/ ← root-owned, postgres container initializes
        │   └── media/      ← Owned by uid 1000 (authentik container user)
        │       └── public/
        └── vaultwarden/
```

Optionally set `configure_borg: true` on this run to also initialise the BorgBackup repo on the Storage Box — only after the SSH key has been authorised (see below).

| Input            | Value                                                                  | Notes                                                                                                                                                       |
| ---------------- | ---------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `branch`         | *your branch*                                                          | Must match the branch the workflow is running on                                                                                                            |
| `dry_run`        | `false`                                                                | `true` runs the playbook with `--check --diff`: shows what would change, changes nothing. Existing server only: on a new one the preview stops at the `haven` user (no Docker yet) |
| `configure_borg` | `false` (first run), `true` (once SSH key authorised in Hetzner Robot) | Initialises the BorgBackup repo                                                                                                                             |

---

## Hearth Config (`hearth-config.yml`)

Idempotent configuration enforcement: security updates, SSH hardening, deploys the BorgBackup backup script + daily cron + passphrase file, (re-)applies the Authentik SSO blueprint, and runs post-config diagnostics. Run this on every routine deploy, immediately before `hearth-deploy.yml`.

The Storage Box SSH key itself is uploaded once by `hearth-init.yml` (see above) — this workflow only deploys the backup script/cron that *uses* that already-authorised key.

| Input            | Value         | Notes                                                                                                                                                                                        |
| ---------------- | ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `branch`         | *your branch* | Must match the branch the workflow is running on                                                                                                                                             |
| `dry_run`        | `false`       | `true` runs the playbook with `--check --diff`: shows what would change, changes nothing (the diffs of `backup.sh`, the blueprint and the passphrase are hidden)                              |
| `configure_borg` | `true`        | Deploys/refreshes the BorgBackup script, cron, and passphrase file — leave `true` once Borg has been initialised via `hearth-init.yml`, only set `false` before that's ever been done |

---

## Hearth Deploy (`hearth-deploy.yml`)

Deploys the Docker Compose stack (Caddy, Authentik, Vaultwarden, Portainer). Run after `hearth-config.yml` on every routine deploy.

GitHub Actions → Select `Hearth - Deploy` → Run workflow from your feature branch.

| Input          | Value         | Notes                                                                                                                                                                                                         |
| -------------- | ------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `branch`       | *your branch* | Must match the branch the workflow is running on                                                                                                                                                              |
| `dry_run`      | `false`       | `true` builds, checks the Compose file and runs the playbook with `--check --diff`: the secret checks, the folders and the diffs of `docker-compose.yml` and the Caddyfile on the server; no container is touched |
| `full_restart` | `false`       | Stops **all** containers (after the playbook's secret checks) and wipes Portainer's data before deploying — use only when containers have stale state                                                       |
| `enabled_vaultwarden_admin` | `false` | Serves Vaultwarden's `/admin` until the next deploy without it; off, Caddy answers `/admin` with 404 (see [bitwarden.md](../services/bitwarden.md#vaultwarden-steps)) |

Every run also checks the built `docker-compose.yml` with `docker compose config` (placeholder values, no secrets) before it opens SSH.

**Security headers.** The Caddyfile's `(security_headers)` snippet, imported by `auth`, `vault` and `portainer`, adds `Strict-Transport-Security` (one year, the site's own name and the names under it, no `preload`), `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin` and `X-Frame-Options: SAMEORIGIN` where the app sends none of its own, and drops the `Server` header. After Caddy is restarted, the play reads each site's headers through Caddy on Hearth and fails when one is missing. Forge's apps (Traefik) do not have them yet (Phase 6.5).

All secrets referenced by `hearth-deploy.yml` are declared in [setup.md](./setup.md) — `AUTHENTIK_SECRET_KEY`, `AUTHENTIK_POSTGRESQL__PASSWORD`, `VAULTWARDEN_ADMIN_ARGON` (the precomputed Argon2 hash, Vaultwarden's `ADMIN_TOKEN`), `VAULTWARDEN_SSO_CLIENT_SECRET` and the `INFOMANIAK_EMAIL__*` SMTP values, plus the per-node Storage Box (`STORAGEBOX_BACKUP_HEARTH_PASSWORD`) and BorgBackup (`BORG_PASSPHRASE_HEARTH`) values used by `hearth-init.yml`/`hearth-config.yml`. All three workflows resolve their secrets from Infisical Cloud at runtime via `strata values get` (machine identity auth) — none are read from raw GitHub Secrets. `hearth-deploy.yml` takes its list from the `${secret:KEY}` tokens in the built `docker-compose.yml`, so a secret added to a Hearth module needs no workflow change. Portainer has no SSO secret by design — see **Design decision** above.

**Routine deployments** (after `hearth-init.yml` has succeeded once): run `hearth-config.yml` then `hearth-deploy.yml`, in that order, every time. For a backup first (before a one-way migration, say), run `25 - Hearth - Maintenance` → `backup`.

**Verify the running containers** — via `docker ps` on the server, or through Portainer:

| Container                  | Service              | Port           |
| -------------------------- | -------------------- | -------------- |
| `haven-caddy-1`            | Caddy reverse proxy  | 80, 443        |
| `haven-authentik-server-1` | Authentik server     | (behind Caddy) |
| `haven-authentik-worker-1` | Authentik worker     | —              |
| `haven-authentik-redis-1`  | Authentik Redis      | —              |
| `haven-authentik-db-1`     | Authentik PostgreSQL | —              |
| `haven-vaultwarden-1`      | Vaultwarden          | (behind Caddy) |
| `haven-portainer-1`        | Portainer            | (behind Caddy) |

**Save the BorgBackup repokey** in Infisical (off-site: Vaultwarden runs on Hearth, the server it would help restore). The workflows no longer print it (this repository and its Actions logs are public): export it on the server as the haven user, as the comment in `deploy/ansible-hearth/hearth-init.yml` describes, and copy it from the terminal.

> ⚠️ Without this key + `BORG_PASSPHRASE`, backups **cannot be restored**. The key also lives inside the Borg repository; the Infisical copy is for when that copy is damaged.

---

## Post-deploy configuration

### Portainter setup

Setup [Portainer](../services/portainer.md#initial-setup): create the local admin account (it stays the break-glass login) and configure MFA, then turn on SSO as described in [portainer.md → Authentication](../services/portainer.md#authentication).

### Authentik setup

Setup [Authentik](../services/authentik.md##initial-setup) to create the initial admin account and configure OIDC providers for Vaultwarden and Portainer.

### Vaultwarden setup

Setup [Vaultwarden](../services/bitwarden.md##vaultwarden-setup) to create the initial admin account, enable SSO, and create family accounts.

## Verification checklist

- [ ] `https://auth.{domain}` — Authentik login page loads
- [ ] `https://vault.{domain}` — Vaultwarden loads, SSO via Authentik works
- [ ] `https://portainer.{domain}` — Portainer UI loads
- [ ] BorgBackup cron configured and first backup runs
- [ ] Healthchecks.io dead-man's switch receives first ping
