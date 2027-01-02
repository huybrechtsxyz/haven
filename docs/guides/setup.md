# Haven Setup

> The following steps are required to prepare the Haven platform for deployment. All secrets must be generated and stored in Bitwarden before provisioning infrastructure and services. All variables must be configured in the strata environment configuration.

[← Back to Guide](./index.md)

## Secrets and Credential Management

Generate all secrets once, store every value in Bitwarden, then configure them in GitHub and Terraform Cloud.

### Secrets Overview

Complete list of what goes in GitHub Secrets vs Infisical Cloud.

**Rule:** GitHub Secrets hold only what is needed to connect to Infisical, plus a couple of documented exceptions (see the notes column below) — credentials read directly by a CLI/API call before Infisical is ever involved. Everything else is a secret that lives in Infisical Cloud.

**GitHub Secrets** are Used by GitHub Actions to provision infrastructure and connect to Infisical Cloud. Store the secrets in Bitwarden, then add them to GitHub Secrets.

| GitHub Secret             | Value                                         | Notes                                                                                                                                                                                                                                                                                                                                                                   |
| ------------------------- | --------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `INFISICAL_CLIENT_ID`     | Machine identity client ID                    | Infisical Cloud → Machine Identities → Universal Auth                                                                                                                                                                                                                                                                                                                   |
| `INFISICAL_CLIENT_SECRET` | Machine identity client secret                | Infisical Cloud → Machine Identities → Universal Auth                                                                                                                                                                                                                                                                                                                   |
| `TERRAFORM_API_TOKEN`     | Terraform Cloud API token                     | Created in Terraform Cloud → User Settings → Tokens. **Exception to the rule above** — read directly by the `terraform`/`tofu` CLI (`TF_TOKEN_app_terraform_io`) before strata/Infisical is ever involved, so it can't live in Infisical like other secrets.                                                                                                            |
| `HETZNER_API_TOKEN`       | Hetzner Cloud project API token               | **Dual-use, unlike the rule above** — also stored in Infisical (used by Terraform via strata's secret resolution), but the `hetzner-ssh-open`/`hetzner-ssh-close` composite actions call the Hetzner API directly with plain `curl`, bypassing Infisical entirely. Must be set in **both** places with the same value.                                                  |
| `HETZNER_PRIVATE_KEY`     | Hetzner SSH deployment key (private, ed25519) | **Dual-use, same reason as above** — also stored in Infisical (used by Terraform for the `hcloud_ssh_key` resource), but every Ansible-based workflow (Hearth/Forge init/config/deploy) writes it directly to `~/.ssh/haven_ed25519` on the runner via `secrets.HETZNER_PRIVATE_KEY`, bypassing Infisical entirely. Must be set in **both** places with the same value. |

**GitHub Variables** are non-sensitive values used by GitHub Actions. Store the values in Bitwarden, then add them to GitHub Variables.

| GitHub Variable                | Value                                                           | Notes                                                 |
| ------------------------------ | --------------------------------------------------------------- | ----------------------------------------------------- |
| `INFISICAL_PROJECT_ID`         | Infisical project UUID                                          | Settings → Project ID in your haven Infisical project |


**Infisical Secrets** are secrets stored in Infisical Cloud. All secrets are fetched at runtime via machine identity (Universal Auth). Store every value in Bitwarden as a backup.

| Infisical Key                                                        | Value             | Notes                                                                                                                                                                                                                                          |
| -------------------------------------------------------------------- | ----------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Hetzner**                                                          |                   |                                                                                                                                                                                                                                                |
| `HETZNER_API_TOKEN`                                                  | API token         | Created in Hetzner Cloud → Project → Security → API Tokens                                                                                                                                                                                     |
| `HETZNER_PRIVATE_KEY`                                                | Private Key       | Hetzner SSH deployment key (ed25519)                                                                                                                                                                                                           |
| `HEARTH_SSH_PRIVATE_KEY`                                             | Private Key       | Same value as `HETZNER_PRIVATE_KEY` — reused under this name to satisfy a separate (legacy) Terraform variable in `deploy/terraform/variables.tf`. Do not store a second key; point it at the same Infisical value.                            |
| `HETZNER_PUBLIC_KEY`                                                 | Public Key        | Hetzner SSH deployment key (ed25519)                                                                                                                                                                                                           |
| `HETZNER_S3_ACCESS_KEY`                                              | Access Key ID     | Hetzner Object Storage project-level (all buckets)                                                                                                                                                                                             |
| `HETZNER_S3_SECRET_KEY`                                              | Secret Access Key | Hetzner Object Storage project-level (all buckets)                                                                                                                                                                                             |
| `HETZNER_ROOT_PASSWORD`                                              | Random password   | `token_urlsafe(32)` initial root access only                                                                                                                                                                                                   |
|                                                                      |                   |                                                                                                                                                                                                                                                |
| **Storagebox — backups (`haven-backup` box)**                        |                   |                                                                                                                                                                                                                                                |
| `STORAGEBOX_BACKUP_HOST`                                             | Hostname          | `haven-backup` box hostname (`uXXXXXX.your-storagebox.de`). In Infisical, not GitHub: GitHub prints variables in its public logs                                                                                                               |
| `STORAGEBOX_BACKUP_HEARTH_SUB`                                       | Username          | Hearth's backup-only sub-account (`uXXXXXX-sub1`)                                                                                                                                                                                              |
| `STORAGEBOX_BACKUP_FORGE_SUB`                                        | Username          | Forge's backup-only sub-account (`uXXXXXX-sub2`)                                                                                                                                                                                               |
| `STORAGEBOX_BACKUP_HEARTH_PASSWORD`                                  | Password          | Hearth's backup-only sub-account password (unchanged)                                                                                                                                                                                          |
| `STORAGEBOX_BACKUP_FORGE_PASSWORD`                                   | Password          | Forge's backup-only sub-account password (unchanged — previously also served live data; that responsibility now moves to the new `haven-data` box below, so this sub-account goes back to backup-only, matching its `/forge-backup/` base dir) |
|                                                                      |                   |                                                                                                                                                                                                                                                |
| **Storagebox — live data (`haven-data` box, new, separate product)** |                   |                                                                                                                                                                                                                                                |
| `STORAGEBOX_DATA_HOST`                                               | Hostname          | `haven-data` box hostname (`uYYYYYY.your-storagebox.de`)                                                                                                                                                                                       |
| `STORAGEBOX_DATA_MEDIA_SUB`                                          | Username          | Sub-account for the media share (`uYYYYYY-sub1`)                                                                                                                                                                                               |
| `STORAGEBOX_DATA_DOCS_SUB`                                           | Username          | Sub-account for the docs share (`uYYYYYY-sub2`)                                                                                                                                                                                                |
| `STORAGEBOX_DATA_MEDIA_PASSWORD`                                     | Password          | Sub-account for Immich (photo library)                                                                                                                                                                                                         |
| `STORAGEBOX_DATA_DOCS_PASSWORD`                                      | Password          | Sub-account for Nextcloud + Kavita + Jellyfin (shared documents/media tree — Jellyfin moved here 2026-08-29, see jellyfin.md)                                                                                                                  |
|                                                                      |                   |                                                                                                                                                                                                                                                |
| **Borg backup**                                                      |                   |                                                                                                                                                                                                                                                |
| `BORG_PASSPHRASE_HEARTH`                                             | Passphrase        | `token_urlsafe(48)` — Used to encrypt/decrypt Borg backup archives                                                                                                                                                                             |
| `BORG_PASSPHRASE_FORGE`                                              | Passphrase        | `token_urlsafe(48)` — Used to encrypt/decrypt Borg backup archives                                                                                                                                                                             |
|                                                                      |                   |                                                                                                                                                                                                                                                |
| **Authentik**                                                        |                   |                                                                                                                                                                                                                                                |
| `AUTHENTIK_EMAIL__USERNAME`                                          | Email             | See [infomaniak.md → SMTP Server Configuration](../services/infomaniak.md#smtp-server-configuration-for-authentik)                                                                                                                             |
| `AUTHENTIK_EMAIL__PASSWORD`                                          | Password          | See [infomaniak.md → SMTP Server Configuration](../services/infomaniak.md#smtp-server-configuration-for-authentik)                                                                                                                             |
| `AUTHENTIK_POSTGRESQL__PASSWORD`                                     | Password          | `token_urlsafe(48)` — Used for Authentik PostgreSQL database (double underscore — matches Authentik's own env var convention)                                                                                                                  |
| `AUTHENTIK_SECRET_KEY`                                               | Secret Key        | `token_urlsafe(64)` — Used for Authentik session signing (86 chars)                                                                                                                                                                            |
|                                                                      |                   |                                                                                                                                                                                                                                                |
| **Portainer**                                                        |                   | No secrets of its own in the compose file — SSO secret below; see [portainer.md → Authentication](../services/portainer.md#authentication) |
| `PORTAINER_SSO_CLIENT_SECRET`                                        | Secret            | Secret used for Portainer SSO (also typed into Portainer's OAuth settings once) |
|                                                                      |                   |                                                                                                                                                                                                                                                |
| **Vaultwarden**                                                      |                   |                                                                                                                                                                                                                                                |
| `VAULTWARDEN_ADMIN_TOKEN`                                            | Token             | Raw admin token for Vaultwarden — strata auto-generates/stores this; used to log in to the admin panel                                                                                                                                         |
| `VAULTWARDEN_ADMIN_ARGON`                                            | Hash              | Argon2 hash of `VAULTWARDEN_ADMIN_TOKEN` — this is what Vaultwarden's `ADMIN_TOKEN` env var actually needs; precomputed once and stored directly (see [Secrets for Vaultwarden](#secrets-for-vaultwarden))                                     |
| `VAULTWARDEN_SSO_CLIENT_SECRET`                                      | Secret            | Secret used for Vaultwarden SSO                                                                                                                                                                                                                |
|                                                                      |                   |                                                                                                                                                                                                                                                |
| **Healthcheck**                                                      |                   |                                                                                                                                                                                                                                                |
| `HEALTHCHECK_PING_HEARTH`                                            | URL               | Hearth backup ping URL for Healthcheck                                                                                                                                                                                                         |
| `HEALTHCHECK_PING_BORG_CHECK_HEARTH`, `HEALTHCHECK_PING_BORG_CHECK_FORGE` | URL          | Ping URLs of the monthly Borg repository check, one Healthchecks.io check per server (simple schedule, period 30 days, grace 7 days): see [backup.md, Repository check](backup.md#repository-check-monthly) |
| `HEALTHCHECK_PING_FIREFLY_IMPORT`                                    | URL               | Ping URL of the nightly Firefly import (simple schedule, period 1 day, grace 6 hours): see [firefly.md, Bank imports](../services/firefly.md#bank-imports-data-importer) |

### Generating Secrets

> Note. Strata can generate random secrets for you during provisioning. So no extra tools are needed.
> You do need to generate the secrets at least once and store them in Bitwarden and Infisical Cloud,

**Option 1 — Print a random value only (copy into Bitwarden/Infisical manually):**

```powershell
strata values generate --format urlsafe --length 64
strata values generate --format hex --length 64

# Or using Python's secrets module (available in all Python installations)
python -c "from secrets import token_urlsafe, token_hex; print('urlsafe(64):', token_urlsafe(64)); print('hex(32):', token_hex(32))"
```

**Option 2 — Generate and store in one step:**

For any secret declared in the environment YAML (`spec.secrets`) with an integration-backed store (`infisical` here; `azure-keyvault` also works) and a `generate:` spec, `strata values set ... --generate` creates the value and writes it directly to the store — no manual copy/paste needed. strata also generates it by itself the first time the key is missing from the store:

```yaml
# config/environments/prd.yaml
spec:
  secrets:
    - key: AUTHENTIK_SECRET_KEY
      store: infisical
      value: AUTHENTIK_SECRET_KEY
      generate:
        type: urlsafe
        length: 64
```

```powershell
strata values set haven_deploy_prd --key AUTHENTIK_SECRET_KEY --generate
```

`generate:` is only valid on integration-backed stores — not on `constant`/`environment`/`github`. Still store a copy of the generated value in Bitwarden as backup.

### Infisical Cloud Setup

> **ACTION:** Create a new project in Infisical Cloud for Haven. Store the project ID in Bitwarden and GitHub Variables.

See [Infisical Setup](../services/infisical.md#initial-setup) for instructions on creating a new project and configuring the GitHub integration.

**Create a machine identity in Infisical Cloud:**

1. [app.infisical.com](https://app.infisical.com) → Organization → Access Control → Machine Identities → Create
2. Name: `haven-github-actions`
3. Auth method: **Universal Auth**
4. Assign to your haven project with `read` role
5. Copy the **Client ID** and **Client Secret** → store in Bitwarden → add to GitHub Secrets

### Secrets for Hetzner API Token

> **ACTION:** Generate a Hetzner Cloud project token. Store it in Bitwarden and Infisical Cloud.

See [Hetzner Setup](../services/hetzner.md#initial-setup) for instructions on creating a new project and generating an API token.

### Secrets for Hetzner SSH Deployment Key

> **ACTION:** Generate an ed25519 SSH key pair. Store the public key in the Hetzner Cloud project and the private key in Bitwarden. Create Infisical secrets.

Create an ed25519 SSH key pair for deployment. The public key goes to Hetzner (for Terraform provisioning and BorgBackup), the private key goes to Infisical Cloud and Bitwarden. You can generate the key pair using PowerShell or any SSH key generation tool. Bitwarden also has a built-in SSH key generator that can create and store the key pair directly in your vault.

See [Hetzner Setup](../services/hetzner.md#create-a-hetzner-cloud-ssh-key-pair) for instructions on creating an SSH key pair and storing it in Bitwarden and Infisical Cloud.

```powershell
# Generate ed25519 SSH key pair
ssh-keygen -t ed25519 -C "haven-deploy" -f ~/.ssh/haven_ed25519 -N ""

# Public key → Hetzner Cloud project
Get-Content ~/.ssh/haven_ed25519.pub

# Private key → Infisical Cloud
Get-Content ~/.ssh/haven_ed25519 -Raw
```

### Secrets for Hetzner Storagebox

> **ACTION:** Two separate Storage Box products, each with their own sub-accounts. Store passwords in Bitwarden and Infisical Cloud.
>
> **Box 1 — `haven-backup`** (existing): `uXXXXXX-sub1` = Hearth's backup-only sub-account, `uXXXXXX-sub2` = Forge's backup-only sub-account. Both unchanged from before.
>
> **Box 2 — `haven-data`** (new, separate product, 1 TB box): dedicated to Immich/Jellyfin/Nextcloud/Kavita's live data. Two sub-accounts are used, grouped by data type rather than one-per-app — Nextcloud and Kavita already share the same underlying documents tree, so they share a sub-account too:
>
> - **`sub1`** — media sub-account — Immich
> - **`sub2`** — docs sub-account — Nextcloud + Kavita + Jellyfin
>
> Both sub-accounts are created. This split exists because Storage Box billing is per-box/fixed-tier, and backups vs. live media/documents have very different growth curves — see [architecture.md](../architecture.md) for the full reasoning.

See [Hetzner Setup](../services/hetzner.md#create-a-hetzner-cloud-storagebox) for the full explanation of creating a Storage Box and sub-accounts (BX11 order, external reachability, hostname pattern).

Sub-accounts are created in **Hetzner Robot** (not the Cloud Console) — one per box per purpose, each with its own password and hostname. These are externally-created values, so push them to Infisical Cloud via strata with `--value` (no `generate:` spec needed):

```yaml
# config/environments/prd.yaml
spec:
  secrets:
    - key: STORAGEBOX_BACKUP_HEARTH_PASSWORD
      store: infisical
    - key: STORAGEBOX_BACKUP_FORGE_PASSWORD
      store: infisical
    - key: STORAGEBOX_DATA_MEDIA_PASSWORD
      store: infisical
    - key: STORAGEBOX_DATA_DOCS_PASSWORD
      store: infisical
```

```powershell
strata values set haven_deploy_prd --key STORAGEBOX_BACKUP_HEARTH_PASSWORD --value "<hearth-sub-account-password>"
strata values set haven_deploy_prd --key STORAGEBOX_BACKUP_FORGE_PASSWORD --value "<forge-backup-sub-account-password>"
strata values set haven_deploy_prd --key STORAGEBOX_DATA_MEDIA_PASSWORD --value "<haven-data-media-sub-account-password>"
strata values set haven_deploy_prd --key STORAGEBOX_DATA_DOCS_PASSWORD --value "<haven-data-docs-sub-account-password>"
```

`STORAGEBOX_BACKUP_HOST` (the `haven-backup` box's hostname), `STORAGEBOX_BACKUP_HEARTH_SUB`, `STORAGEBOX_BACKUP_FORGE_SUB`, `STORAGEBOX_DATA_HOST` (the `haven-data` box's own, different hostname), `STORAGEBOX_DATA_MEDIA_SUB` and `STORAGEBOX_DATA_DOCS_SUB` are not secret in themselves, but this repository's Actions logs are public: they are Infisical secrets too (declared in `config/environments/prd.yaml`), and every workflow that reads them masks them (`::add-mask::`) before using them. Set them in Infisical (`prod`) or with `strata values set`, never as GitHub Variables.

### Secrets for Terraform Cloud API Token

> **ACTION:** Generate a Terraform Cloud API token. Store it in Bitwarden and Infisical Cloud.

### Secrets for Healthcheck

> **ACTION:** Create a check in Healthchecks.io for backup monitoring. Store the ping URL in Bitwarden and Infisical Cloud.

1. [healthchecks.io](https://healthchecks.io) → New Check → name it `haven-backup`
2. Set the period to match the backup schedule (e.g. 24h) with a grace period (e.g. 1h)
3. Copy the **Ping URL** → store in Bitwarden and Infisical as `HEALTHCHECK_PING_HEARTH`

### Automated Secrets Generation

> **ACTION:** For each service that requires a random secret, declare the key in the environment YAML with a `generate:` spec. Strata will generate the value and write it directly to Infisical Cloud in one step.

Other services (Authentik, Vaultwarden) require random secrets for SSO and database access. These are generated automatically via `strata values set haven_deploy_prd --key <KEY> --generate` and stored in Infisical Cloud. No manual steps are required. Strata will create the value and writes them directly to Infisical Cloud in one step (see [Generating Secrets](#generating-secrets) above for the mechanism). Portainer needs no secrets at all — it uses local admin auth by design, not SSO.

**Vaultwarden admin token is automated, hashing is a one-time manual step.** Strata auto-generates the **raw** token (`VAULTWARDEN_ADMIN_TOKEN`) like any other secret. Vaultwarden's container needs the **Argon2 hash** of that token in its own `ADMIN_TOKEN` env var, not the raw value — this hash is precomputed **once**, interactively, via [Cookbook: Storing a Hashed Secret Before Storage](../cookbooks/hash-secret-before-storage.md) (one pipe: `strata values get ... --format raw | python scripts/hash_argon2.py | strata values set ... --stdin`) and stored directly as `VAULTWARDEN_ADMIN_ARGON`. The Vaultwarden module references `${secret:VAULTWARDEN_ADMIN_ARGON}`, so `hearth-deploy.yml` fetches it at deploy time — no hashing happens in the pipeline itself. Still copy the raw token from Infisical into Bitwarden once (you need it to log in and it isn't recoverable from the hash).

Every key in the **Infisical Secrets** table above that needs a random value is declared the same way: one entry per key, with a `generate:` spec on it. There's no separate list to maintain here; the table above is the single source of truth for which keys exist, and the environment YAML just adds the `generate:` block to each:

```yaml
# config/environments/prd.yaml
spec:
  secrets:
    - key: AUTHENTIK_SECRET_KEY
      store: infisical
      value: AUTHENTIK_SECRET_KEY # the secret's name inside Infisical
      generate:
        type: urlsafe
        length: 64
    # ...repeat for every other key marked as generated in the table above
```

```powershell
strata values set haven_deploy_prd --key AUTHENTIK_SECRET_KEY --generate
# ...repeat for each key declared with a generate: spec
```

Still store a copy of every generated value in Bitwarden as backup.

#### Secrets for Authentik

> **ACTION:** Generated automatically via `strata values set haven_deploy_prd --key <KEY> --generate` (see above). No manual steps required.

#### Secrets for Portainer

> **ACTION:** generate `PORTAINER_SSO_CLIENT_SECRET` with `strata values set haven_deploy_prd --key PORTAINER_SSO_CLIENT_SECRET --generate`, then follow [portainer.md → Authentication](../services/portainer.md#authentication) to enter it in Portainer once.

#### Secrets for Vaultwarden

> **ACTION:** `VAULTWARDEN_SSO_CLIENT_SECRET` and `VAULTWARDEN_ADMIN_TOKEN` are generated automatically via `strata values set haven_deploy_prd --key <KEY> --generate`. No manual steps required for generation.
>
> The **hash** that Vaultwarden's container actually needs (`VAULTWARDEN_ADMIN_ARGON`) is a one-time manual step, not part of any pipeline — run [Cookbook: Storing a Hashed Secret Before Storage](../cookbooks/hash-secret-before-storage.md) (a one-line pipe through `scripts/hash_argon2.py`) once, interactively, and again after rotating the raw token. `hearth-deploy.yml` fetches `VAULTWARDEN_ADMIN_ARGON` at deploy time via `strata values get` — it does not hash anything itself.
>
> Copy the raw token from Infisical into Bitwarden once (you need it to log in — it cannot be recovered from the hash).
