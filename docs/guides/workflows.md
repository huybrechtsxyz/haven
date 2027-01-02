# GitHub Actions workflows

Every workflow in [`.github/workflows/`](../../.github/workflows/), by number. All but CI and `05` are started by hand (`workflow_dispatch`) and refuse to run from `main`: run them from a feature branch and type that branch in the `branch` input. The one exception: every Monday at 05:00 UTC GitHub runs `25` and `35` with `check` on its own, from `main`; that changes nothing.

The number says what a workflow touches: `0x` the repository only (no server), `1x` infrastructure, `2x` Hearth, `3x` Forge. Within a server: `x1` init, `x2` config, `x3` deploy, `x4` restore, `x5` maintenance, `x6` operations.

**Lock** is the GitHub concurrency group: runs in the same group wait for each other instead of overlapping (a deploy during a reboot, a restore during a backup). Only one run can wait per group: a third run cancels the one that is waiting, never the one that is running. A job holds one lock only: a `10` run that replaces a server does not hold back a `2x` or `3x` run on it. **Limit** is `timeout-minutes`; without one GitHub stops a job after 6 hours.

Rules every hand-started workflow follows:

- **File and name:** `<area>-<kind>.yml`, named `<nn> - <Area> - <Kind>` (`hearth-config.yml` is `22 - Hearth - Config`).
- **First input `branch`**, checked by `branch-guard`: never `main`, always the running branch. A scheduled run passes only where the workflow allows one, and only for that action (`25` and `35`: `check`; `24` and `34`: `restore-test`).
- **One lock per area** (`infra`, `hearth`, `forge`) and a limit on every job.
- **`dry_run` is a real preview:** a Terraform plan (`10`), the playbook with `--check --diff` (`x1` on an existing server, `x2`, and `23` up to `.env`), or validate and build (`33`). It changes nothing.
- **Destructive actions need `confirm` = the action name**, checked before SSH opens.
- **SSH through the shared actions:** `hetzner-ssh-open` opens the firewall for the runner and writes the deploy key, `hetzner-ssh-close` removes both, also when a run fails.
- **Inputs reach scripts through `env:`**, never written into a script; files that hold secrets go to `$RUNNER_TEMP` and are deleted at the end.
- **Nothing private in the logs** (they are public): secrets and the Storage Box names come from Infisical through `strata values get` and are masked (`::add-mask::`) before use; a successful deploy prints no container logs (visitors' IPs and user names), only the gate prints them for a container that is not ready.
- **Third-party actions pinned by commit:** `uses: owner/name@<40-hex commit> # vX.Y.Z`, never a tag such as `@v6` that its owner can move to other code (the runs hold the deploy secrets). Dependabot bumps the commit and the comment together; a test fails on an action that is not pinned. The repository's own actions (`./.github/actions/…`) need no pin.

## Build and infrastructure

| # | File | Inputs / actions | What it does | Lock | Limit |
|---|---|---|---|---|---|
| — | `ci-build.yml` | runs on every pull request and push to `main` | Helm brace guard, `helm lint`, `strata validate --strict` and `build run`, `terraform fmt` / `validate`, shellcheck and [`scripts/test/run.sh`](../../scripts/test/run.sh) on the server scripts. No secrets; touches nothing. | — | — |
| 05 | `versions-check.yml` | none; also every Monday 05:30 UTC (schedule) | Report only, no server, no secret: `strata version update prd --check` (every pin names a real target, every target has a pin), then [`scripts/version-check.py`](../../scripts/version-check.py): for every pin, every image in the Forge modules' configuration, the Portainer agent and the CLIs in `VERSIONS.env` (strata, Terraform, Helm, ansible-core), the newest release in its line, its major and at all, on the run's summary page. Runs from `main` like CI | `versions-check` | 30 min |
| 10 | `infra.yml` | `dry_run` (Terraform plan, no apply) | Terraform: both servers, the private network, the firewalls (Hetzner API only, no SSH) | `infra` | 60 min |

## Hearth (Docker Compose)

| # | File | Inputs / actions | What it does | Lock | Limit |
|---|---|---|---|---|---|
| 21 | `hearth-init.yml` | `dry_run` (`--check --diff`, existing server only), `configure_borg` | One-time setup of a new server: user, Docker, system settings, Borg SSH key and repository. A real re-run upgrades every package, Docker included (containers restart) | `hearth` | 60 min |
| 22 | `hearth-config.yml` | `dry_run` (`--check --diff`), `configure_borg` | Repeatable configuration (Ansible playbook): updates, SSH hardening, packages, Borg script and cron, Authentik blueprint. `dry_run` shows what would change and changes nothing; diffs that hold secrets are hidden | `hearth` | 60 min |
| 23 | `hearth-deploy.yml` | `dry_run` (build, `docker compose config`, `--check --diff` up to `.env`), `full_restart`, `enabled_vaultwarden_admin` (serve Vaultwarden's `/admin` until the next deploy without it; off: 404) | Deploys the Compose stack (Ansible playbook): Caddy, Authentik, Vaultwarden, Portainer; restarts Caddy when the Caddyfile changed and checks that `/admin` is in the requested state. For a backup first, use `25` `backup` | `hearth` | 60 min |
| 24 | `hearth-restore.yml` | `list-archives`, `restore-test`; `restore-database`, `restore-volume`, `restore-all`, `restore-rollback`, `restore-cleanup` (confirm = the action name); `target`, `archive` (empty = latest); also `restore-test` on the 2nd of January, April, July and October, 06:00 UTC (schedule) | One script per action in [`scripts/hearth/restore/`](../../scripts/hearth/restore/): `restore-test` restores the newest archive into throwaway copies (files present, Vaultwarden `integrity_check`, Authentik's dump into a throwaway Postgres container) and checks them, changing nothing live; a database (`authentik` dump into an empty Postgres, `vaultwarden` copy) or a folder (`etc`, `authentik-media`, `vaultwarden-data`, `ksuite`) with only its services stopped, or everything; the replaced data is kept under `/opt/haven/var/restore/<time>/before` for `restore-rollback` until `restore-cleanup` | `hearth` | 60 min |
| 25 | `hearth-maintenance.yml` | `check`, `upgrade`, `upgrade-reboot`, `backup-log`, `backup`, `check-repo`; also `check` every Monday 05:00 UTC (schedule) | OS updates and reboot (Ansible playbook); `check` also reports Docker Engine, containerd, runc, the Compose plugin and each container's image; the report's `[summary]` lines go to the run's summary page ([`scripts/ansible-summary.sh`](../../scripts/ansible-summary.sh)); what starts the nightly backup, its last runs and the last 20 archives, and a backup now; the monthly repository check (`borg check --verify-data`) now ([`scripts/hearth/maintenance/`](../../scripts/hearth/maintenance/)) | `hearth` | 60 min |
| 26 | `hearth-operations.yml` | `postgres-reindex`, `authentik-version-history` | Authentik's database: rebuild its indexes, read its version history ([`scripts/hearth/operations/`](../../scripts/hearth/operations/)) | `hearth` | 60 min |

## Forge (k3s)

| # | File | Inputs / actions | What it does | Lock | Limit |
|---|---|---|---|---|---|
| 31 | `forge-init.yml` | `dry_run` (`--check --diff`, existing server only), `configure_borg`, `configure_smb`, `configure_portainer_agent` | One-time setup: k3s at the pinned release, user, Storage Box SMB mounts, SSH hardening, Borg key and repository. A real re-run upgrades every package | `forge` | 60 min |
| 32 | `forge-config.yml` | `dry_run` (`--check --diff`), `configure_borg` (default true) | Repeatable configuration (Ansible playbook): updates, LAN routing to Hearth, mount checks and app folders, Borg script and cron, image-prune cron, Traefik's chart values and security headers (then checks HSTS and nosniff on every Forge host). `dry_run` shows what would change and changes nothing; diffs that hold secrets are hidden | `forge` | 60 min |
| 33 | `forge-deploy.yml` | `dry_run` (validate and build only, no SSH) | strata Helm deploy of every Forge namespace over an SSH tunnel to the k3s API; switches single-pod apps to Recreate first | `forge` | 120 min (each `helm upgrade` may take 30, so a migration is never cut off) |
| 34 | `forge-restore.yml` | `list-archives`, `restore-test`; `restore-database`, `restore-volume`, `restore-all`, `restore-rollback`, `restore-cleanup` (confirm = the action name); `target`, `archive` (empty = latest); also `restore-test` on the 2nd of January, April, July and October, 06:30 UTC (schedule) | One script per action in [`scripts/forge/restore/`](../../scripts/forge/restore/): `restore-test` restores the newest archive into throwaway copies (each database's dump into a throwaway Postgres pod, `state.db` `integrity_check`, every PVC tar read) and checks them, changing nothing live; a database (`immich`, `nextcloud`, `firefly`: the dump into an empty Postgres, its apps scaled down) or a volume (`<namespace>/<pvc>`: the archive's folder in place of the live one, its workloads scaled down), or everything; the replaced data is kept under `/opt/haven/var/restore/<time>/before` for `restore-rollback` until `restore-cleanup` | `forge` | 60 min |
| 35 | `forge-maintenance.yml` | `check`, `upgrade`, `upgrade-reboot`, `k3s-upgrade`, `backup-log`, `backup`, `check-repo`; also `check` every Monday 05:00 UTC (schedule) | OS updates and reboot, k3s upgrade (Ansible playbook; `k3s-upgrade` runs that release's `install.sh`, downloaded from the k3s repository at its tag by [`deploy/ansible-forge/tasks/k3s-install.yml`](../../deploy/ansible-forge/tasks/k3s-install.yml) (not `get.k3s.io`), on every run, and also reinstalls the same release when the k3s server flags, `k3s_exec` in `deploy/ansible-forge/vars/main.yml`, differ from the running ones); `check` also reports the k3s flags and the kubeconfig's mode; the report's `[summary]` lines go to the run's summary page, as for `25`; what starts the nightly backup, its last runs (with their WARNING lines) and the last 20 archives, and a backup now; the monthly repository check (`borg check --verify-data`) now ([`scripts/forge/maintenance/`](../../scripts/forge/maintenance/)) | `forge` | 60 min |
| 36 | `forge-operations.yml` | `postgres-reindex`, `certificates`; `nextcloud-files-scan`, `nextcloud-files-cleanup`, `nextcloud-files-scan-and-cleanup`; `jellyfin-db-check`, `jellyfin-db-recreate`, `jellyfin-db-replaced-cleanup`; `immich-check`, `immich-restart`; `firefly-import`; `helm-uninstall` (`target` `<namespace>/<release>`). Destructive ones need confirm = the action name | App fixes and checks, one script per action in [`scripts/forge/operations/`](../../scripts/forge/operations/) (`helm-uninstall` runs on the runner over the k3s API tunnel) | `forge` | 60 min |

## Shared actions

[`.github/actions/`](../../.github/actions/) holds the steps the server workflows share:

| Action | Used for |
|---|---|
| `branch-guard` | Refuse a run from `main` or with a `branch` input that is not the running branch; a scheduled run only with the workflow's `scheduled_action` ([`scripts/branch-guard.sh`](../../scripts/branch-guard.sh)) |
| `hetzner-ssh-open` / `hetzner-ssh-close` | Add a temporary firewall rule for the runner's IP and remove it again (always, also when a run fails); with `ssh_private_key`, write the deploy key and remove it again |
| `run-remote` | Run one script from `scripts/<server>/` on the server through [`scripts/run-remote.sh`](../../scripts/run-remote.sh): secrets, `scripts/lib/` and the script over SSH stdin; the script's `[summary]` lines go to the run's summary page |
| `setup-tools` | Install the tool versions in `VERSIONS.env` (strata, Terraform, Helm, Ansible) |
| `ansible-collections` | Install the Ansible collections, from GitHub tags when Galaxy is down |
| `k3s-version` | Read the pinned k3s release for `31` and `35` |
