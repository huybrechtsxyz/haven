# Haven Forge

> Deploying and operating the Forge VPS — the Haven workload node.

[← Back to Guide](./index.md)

Forge is the workload VPS: a single-node k3s cluster on a Hetzner CPX41 that hosts all self-hosted apps. Each app runs in its own Kubernetes namespace so they can be added, changed, or removed independently without touching anything else.

**Before you start:**

- `infra.yml` has run successfully, the Forge VPS and its firewall exist (see [infrastructure.md](./infrastructure.md))
- DNS A records for every app hostname point at Forge's public IP at INWX (see [domains.md](./domains.md))
- All Infisical secrets are populated (see [setup.md](./setup.md))

---

## Deployment sequence

### Step 1 — Bootstrap the server

Run **`31 - Forge - Init`** (`forge-init.yml`) with the flags below. This is idempotent — safe to re-run. On an existing server, `dry_run: true` runs the playbook with `--check --diff`: it shows what a re-run would change (a re-run upgrades every package) and changes nothing. On a brand-new server the preview stops at "Enable and start k3s".

**First run** (installs k3s, creates the `haven` user, hardens SSH — leave optional flags off):

| Input                       | Value         |
| --------------------------- | ------------- |
| `branch`                    | *your branch* |
| `dry_run`                   | `false`       |
| `configure_borg`            | `false`       |
| `configure_smb`             | `false`       |
| `configure_portainer_agent` | `false`       |

After this run completes, the BorgBackup SSH public key is printed in the workflow log. Copy it and **authorise it in Hetzner Robot** (Storage Box → SSH Keys) before continuing. Store the key securely in Bitwarden.

**Second run** (after SSH key is authorised — enables Borg, SMB mounts, and optionally the Portainer agent):

| Input                       | Value         | Notes                                                                                    |
| --------------------------- | ------------- | ---------------------------------------------------------------------------------------- |
| `branch`                    | *your branch* |                                                                                          |
| `dry_run`                   | `false`       |                                                                                          |
| `configure_borg`            | `true`        | Initialises the BorgBackup repo on the `haven-backup` Storage Box                        |
| `configure_smb`             | `true`        | Mounts the `haven-data` SMB shares at `/mnt/haven-data-media` and `/mnt/haven-data-docs` |
| `configure_portainer_agent` | `true`        | Only if you have completed Step 2 below first                                            |

---

### Step 2 — Connect Portainer

Forge's k3s API has no public exposure — the Portainer Kubernetes Edge Agent polls *out* to Portainer over HTTPS, so no new firewall rules are needed.

1. In Portainer (on Hearth): **Environments → Add environment → Kubernetes → Edge Agent**. Name it `forge`.
2. When asked for a command to generate the Edge ID, use `cat /proc/sys/kernel/random/uuid`.
   Leave the "URL where containers are reachable" field blank — cosmetic only.
3. Portainer shows an install command with `<EDGE_ID>` and `<EDGE_KEY>`. Save both to Infisical as `PORTAINER_EDGE_ID` and `PORTAINER_EDGE_KEY` — do **not** commit them. Store securely in Bitwarden.
4. Re-run **`31 - Forge - Init`** with `configure_portainer_agent: true` (all other flags can stay `false` — the playbook skips already-completed steps).
5. The environment changes from pending to connected in Portainer's Environments list within a minute.

| Input                       | Value         |
| --------------------------- | ------------- |
| `branch`                    | *your branch* |
| `dry_run`                   | `false`       |
| `configure_borg`            | `false`       |
| `configure_smb`             | `false`       |
| `configure_portainer_agent` | `true`        |

---

### Step 3 — Configure LAN routing

Run **`32 - Forge - Config`** (`forge-config.yml`):

| Input            | Value         | Notes                                                                                                                       |
| ---------------- | ------------- | --------------------------------------------------------------------------------------------------------------------------- |
| `branch`         | *your branch* | Must match the branch the workflow is running on                                                                            |
| `dry_run`        | `false`       | `true` runs the playbook with `--check --diff`: shows what would change, changes nothing (the backup script's diff is hidden) |
| `configure_borg` | `true`        | Installs/refreshes the BorgBackup script, passphrase and cron; set `false` only before `31` has initialised the repository   |

This adds a static `/etc/hosts` entry on the Forge VM routing `auth.{domain}` to Hearth's private IP, keeping Authentik traffic on the internal network. This is an optimisation — app SSO works over public DNS too (see [Architecture notes](#architecture-notes) below).

---

### Step 4 — Deploy app namespaces

Run **`33 - Forge - Deploy`** (`forge-deploy.yml`):

| Input     | Value         | Notes                                                                     |
| --------- | ------------- | ------------------------------------------------------------------------- |
| `branch`  | *your branch* |                                                                           |
| `dry_run` | `false`       | `true` runs validate + build only, skips the actual Helm deploy (preview) |

This runs `strata deploy run haven_deploy_prd --stage applications_forge` — tunnels to the k3s API over SSH and deploys the namespaces listed in the `applications_forge` step of `config/workspace.yaml`, in that order.











---

## What runs on Forge

| Namespace   | Guide                                                                                                                                           | Purpose                                                                                                                                                                                                                  |
| ----------- | ----------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `system`    | *(this doc)*                                                                                                                                    | cert-manager + ClusterIssuers (TLS for all apps), Portainer Kubernetes Edge Agent, Gatus (status dashboard), Homarr (family dashboard/landing page), FileBrowser Quantum (Storage Box browser), pgAdmin (Postgres admin) |
| `immich`    | [services/immich.md](../services/immich.md)                                                                                                     | Photo/video management                                                                                                                                                                                                   |
| `media`     | [services/jellyfin.md](../services/jellyfin.md)                                                                                                 | Media streaming (Jellyfin), library on `haven-data` `docs` sub-account (see note below)                                                                                                                                  |
| `documents` | [services/nextcloud.md](../services/nextcloud.md), [services/kavita.md](../services/kavita.md), [services/grimoire.md](../services/grimoire.md) | Nextcloud (file archive) + Kavita (PDF/TTRPG library) + Grimoire (TTRPG library manager), all on `haven-data` `docs` sub-account                                                                                         |
| `finance`   | [services/firefly.md](../services/firefly.md)                                                                                                   | Firefly III (personal finance), own local-path PVC — no Storage Box mount needed                                                                                                                                         |
| `gaming`    | [services/foundryvtt.md](../services/foundryvtt.md)                                                                                             | Foundry Virtual Tabletop (VTT server), own local-path PVC — no Storage Box mount needed (see note below)                                                                                                                 |  | `family` | [services/yuvomi.md](../services/yuvomi.md) | Yuvomi (family organizer — tasks, calendar, shopping, meals, budget, documents), own local-path PVCs — no Storage Box mount needed |  | *(future)* | — | New apps each get their own namespace |

Storage Box SMB mounts used by app namespaces:

| Mount path              | Storage Box  | Sub-account | Used by                               |
| ----------------------- | ------------ | ----------- | ------------------------------------- |
| `/mnt/haven-data-media` | `haven-data` | `media`     | Immich only                           |
| `/mnt/haven-data-docs`  | `haven-data` | `docs`      | Nextcloud, Kavita, Jellyfin, Grimoire |

> **Note:** the `media` sub-account/mount is Immich's own dedicated photo/video library — despite the k8s namespace being named `media`, Jellyfin itself actually reads `/mnt/haven-data-docs/media` (moved there 2026-08-29, a free move since Jellyfin had zero live data at the time — see `config/forge/modules/jellyfin.yaml`). The `docs` sub-account is really this repo's general-purpose shared family library tree (documents, media, books, and now TTRPG content) — the name predates Jellyfin/Kavita/Grimoire joining it. **FoundryVTT is deliberately NOT part of this tree** — its `/data` volume is a live, frequently-written datastore (worlds, saves, uploaded assets), not read-only reference content, so SMB/CIFS risks locking/corruption there; it gets its own dedicated local-path PVC instead (automatically covered by the generic local-path-PVC backup sweep, no shared-storage dependency at all).

---

## Service Configurations

### Immich Setup

See [Immich](../services/immich.md##initial-setup) for detailed setup instructions.

### Jellyfin Setup

See [Jellyfin](../services/jellyfin.md##initial-setup) for detailed setup instructions.

### NextCloud Setup

See [NextCloud](../services/nextcloud.md##initial-setup) for detailed setup instructions.

### Kavita Setup

See [Kavita](../services/kavita.md##initial-setup) for detailed setup instructions.

### Grimoire Setup

See [Grimoire](../services/grimoire.md##initial-setup) for detailed setup instructions.

---

## Secrets

| Secret                             | Store     | Used by                                                                            |
| ---------------------------------- | --------- | ---------------------------------------------------------------------------------- |
| `BORG_PASSPHRASE_FORGE`            | Infisical | BorgBackup repo init (`configure_borg: true`)                                      |
| `STORAGEBOX_BACKUP_FORGE_PASSWORD` | Infisical | Storage Box SSH key upload for BorgBackup                                          |
| `STORAGEBOX_DATA_MEDIA_PASSWORD`   | Infisical | SMB mount credentials for `haven-data` `media` sub-account                         |
| `STORAGEBOX_DATA_DOCS_PASSWORD`    | Infisical | SMB mount credentials for `haven-data` `docs` sub-account                          |
| `PORTAINER_EDGE_ID`                | Infisical | Portainer Edge Agent bootstrap (literal value from Portainer's environment wizard) |
| `PORTAINER_EDGE_KEY`               | Infisical | Portainer Edge Agent bootstrap (paired with the ID above)                          |

Per-app secrets (e.g. `IMMICH_DB_PASSWORD`, `JELLYFIN_SSO_CLIENT_SECRET`) are in each service's own doc under [docs/services/](../services/).

---

## Verification checklist

- [ ] `kubectl get nodes` shows the Forge node `Ready`
- [ ] `kubectl get pods -A` shows Traefik and cert-manager running in `kube-system`
- [ ] `haven-data` Storage Box SMB shares mounted on the host (`mount | grep haven-data`)
- [ ] BorgBackup repokey saved to Infisical: export it on the server (see the comment in `deploy/ansible-forge/forge-init.yml`), never from a workflow log (the repository and its logs are public)
- [ ] `/etc/hosts` on Forge maps `auth.{domain}` to Hearth's private IP
- [ ] Forge environment shows as connected (not pending) in Portainer's Environments list

---

## Architecture notes

### Forge terminates its own ingress

Forge apps are reached directly — Forge's firewall has inbound `80`/`443` open to the internet and k3s runs **Traefik** (its built-in default) as the ingress controller. TLS is issued by cert-manager + Let's Encrypt ClusterIssuers (`letsencrypt-staging`/`letsencrypt-prod`) in the `system` namespace.

This keeps the two-node split's purpose intact: **Hearth stays stable** (never touched when Forge's app set changes) while **Forge changes freely** — adding or removing apps never requires touching Hearth's Caddy config. Caddy on Hearth and cert-manager on Forge are independent TLS renewal paths.

**Security headers.** Every HTTPS route passes through one Traefik Middleware, `kube-system/security-headers`, attached to the `websecure` entry point: `Strict-Transport-Security` (one year, each site's own name and the names under it, no `preload`) and `X-Content-Type-Options: nosniff`. Traefik overwrites what an app sends, so it sets only those two; `X-Frame-Options` and `Referrer-Policy` stay with each app (Homarr frames other apps' pages; Nextcloud, Jellyfin and Foundry set their own). Both files live in k3s's manifests folder, written by [`deploy/ansible-forge/tasks/traefik.yml`](../../deploy/ansible-forge/tasks/traefik.yml), which `31` and `32 - Forge - Config` share; `32` then reads the two headers from every host in `forge_public_hosts` (`deploy/ansible-forge/vars/main.yml`, kept in step with the ingress hosts by a test) and fails when one is missing. To take the headers off: remove the `middlewares` entry from that file and run `32`.

### LAN routing between Hearth and Forge

Both VPSes share a private Hetzner network. Without intervention, Forge pods authenticating against Hearth's Authentik resolve `auth.{domain}` via public DNS — traffic leaves the server and comes back, despite both sitting on the same private network.

`forge-config.yml` fixes this for VM-level processes: it adds a static `/etc/hosts` entry mapping `auth.{domain}` to Hearth's private LAN IP. TLS still validates correctly because the hostname is unchanged.

**Important:** this `/etc/hosts` override only affects processes running directly on the Forge VM. Kubernetes pods manage their own `/etc/hosts` independently — pod-level OIDC calls (Immich, Jellyfin) resolve via public DNS regardless. Running Forge Config is a networking optimisation, not a prerequisite for SSO. The Portainer Edge Agent pod is an exception — it needed an explicit `hostAliases` patch, now automated in `forge-config.yml`.

### Documents storage

Nextcloud, Kavita, and Grimoire all need a plain filesystem path — none has a native object-storage backend. The `haven-data` Storage Box `docs` sub-account is SMB-mounted on the Forge host at `/mnt/haven-data-docs`, visible node-wide. Apps hostPath-mount into it:

- **Nextcloud** → `/mnt/haven-data-docs` (External Storage root)
- **Kavita** → `/mnt/haven-data-docs/books` (read-only)
- **Grimoire** → `/mnt/haven-data-docs/ttrpg` (read-only, maps/tokens/audio/models) **and** `/mnt/haven-data-docs/books/ttrpg` (read-only, bind-mounted at `/library/books` — only the TTRPG subset of Kavita's `books/` tree, not the whole ~20K-book library)

SMB is a proper shared filesystem — both apps see the same state at all times with no caching concerns.

---

## Development notes

- `system`/`immich`/`media`/`documents` namespaces are all deployed and running in production (Immich, Jellyfin, Nextcloud, Kavita all healthy, HTTPS working). The `documents` namespace's SMB storage migration (removing the old `rclone-mount` module, re-pointing Nextcloud/Kavita hostPaths to `/mnt/haven-data-docs`, wiring `STORAGEBOX_DATA_DOCS_PASSWORD`) is complete and confirmed end-to-end (2026-08-30): a file uploaded via Nextcloud's web UI landed on the real Storage Box and was picked up by Kavita's library scan. The `haven-docs` S3 bucket was decommissioned; `haven-data`'s `docs` sub-account is the replacement.
- `finance` namespace (Firefly III) added 2026-09-06 — **confirmed live and working** (2026-09-26), including the `/api` forwardAuth bypass fix for Personal Access Token clients (e.g. Abacus). First use of Traefik forwardAuth -> Authentik SSO in this repo (every other app uses native OIDC); see [services/firefly.md](../services/firefly.md) for the full design.
- `gaming` namespace (FoundryVTT) added 2026-09-25 — **confirmed live and working**, including the cross-host outpost bypass pattern shared with Firefly. RPGKeeper was added to this namespace the same day, then decommissioned 2026-09-27 (didn't cover the intended D&D 5e use case) — see [services/foundryvtt.md](../services/foundryvtt.md).
- Jellyfin's SSO plugin requires the server's `image.tag` to stay at or above the plugin's `targetAbi` (see [jellyfin.md](../services/jellyfin.md#what-gets-deployed)) — Jellyfin silently disables plugins that fail this check rather than erroring, so a stale/unset image tag is an easy way to reintroduce a silent SSO outage. Check `docs/services/jellyfin.md` for current SSO status before assuming it's working.

- **CIFS Unix Extensions silently override client permission options (2026-08-30, fixed):** Hetzner Storage Box's CIFS server negotiates the "Unix Extensions" capability, which makes the *server's* stored file mode/owner authoritative — the client-side `file_mode`/`dir_mode` cifs mount options are silently ignored while this is active. This caused a long-lived bug: directories were created at `0755 root:root` by an early Ansible run, and no combination of `file_mode=0777,dir_mode=0777` mount options in later runs changed that, because Unix Extensions kept reporting the original stored mode. The fix is the `nounix` mount option in `deploy/ansible-forge/forge-init.yml`'s docs-share mount task — it disables Unix Extensions client-side, falling back to standard SMB semantics where `file_mode`/`dir_mode`/`uid`/`gid` become the sole source of truth regardless of what's stored server-side. **Applies to any future Storage Box SMB mount that needs writes from a non-root container user** (e.g. Nextcloud's `www-data`) — add `nounix` alongside `file_mode`/`dir_mode` from the start rather than debugging the same symptom again.

- **Stale pod bind-mounts after a host-level remount (2026-08-30):** after fixing the mount options above and re-running `31 - Forge - Init`, the Nextcloud/Kavita pods still showed the old (pre-fix) mount when checked from inside the pod — because a pod's hostPath bind-mount is a snapshot taken at container start, and doesn't automatically pick up a host-side remount that happens afterward. Fix: `kubectl rollout restart deployment/<name> -n documents` after any host-level mount change to this path.

- **Traefik gotcha (2026-08-27, fixed):** An earlier `--disable traefik` flag in the k3s install task was removed at some point but never took effect on the already-provisioned server (the install task is gated on the binary not existing). `forge-init.yml` now has a catch-up task that detects a missing Traefik deployment and re-runs the k3s installer — confirmed fixed.

- **Portainer Edge Agent + `/etc/hosts` (2026-08-27, fixed):** The VM-level `/etc/hosts` LAN-routing trick does not propagate into pods. The Portainer Edge Agent needed a `kubectl patch ... hostAliases` to resolve Hearth over the private network — now automated in `forge-config.yml`. The same pattern applies to any future pod that needs LAN routing to Hearth.
