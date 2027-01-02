# Haven — update plan

Step-by-step plan to bring every app and the system to the latest versions
known on 2026-12-23.

Two version files, two roles:

- **`config/versions.yaml` (`prd`) is the active set:** what production runs.
  Only this file is deployed.
- **`config/versions-latest.yaml` (`prd-latest`) is the target set:** the new
  versions we found, with the upgrade notes each one needs. No deployment
  uses it.

An update is always **find, then promote**: record a new version in
`versions-latest.yaml`, then move it into `versions.yaml` one component at a
time, deploying and checking after each. Forge images set in Helm values are
the exception for now: a version pin cannot reach them, so their active
version is the tag in `config/forge/modules/<module>.yaml`, and
`versions-latest.yaml` tracks them in its reference table.

Do the phases in order. Inside a phase, the steps are independent unless a
step says otherwise. Tick each box when it is done.

---

## How to update, by kind

Every update follows the same loop:

1. **Find.** The target version and its upgrade notes are in
   `config/versions-latest.yaml`. If it is not there yet, look it up and add
   it there first (version, `reviewed` date, what the upgrade needs).
2. **Branch.** Workflows refuse to run from `main`. Work on a branch, for
   example `update-<component>`.
3. **Backup.** Check that last night's Borg backup of that server succeeded
   (Healthchecks ping, or `/var/log/haven-backup-*.log`). For a database
   migration or a major version, make sure a backup exists from *after* the
   last change of data.
4. **Promote one component.** Copy its version from `versions-latest.yaml`
   into `versions.yaml` (or into the module file for a Forge image — see the
   table). Set `reviewed` to today, and drop `status: held` and `available`.
   One component per deploy, so a failure has one cause. For a big jump, the
   upgrade notes may name an intermediate version: promote that first.
5. **Validate.** `strata validate --deployment haven_deploy_prd --strict`.
6. **Deploy** with the workflow named below.
7. **Check.** The app loads, Authentik sign-in works, the data is there, and
   `25 - Hearth - Maintenance` or `35 - Forge - Maintenance` with `check` is
   green.
8. **Close the loop.** In `versions-latest.yaml`, update the `prd:` note (or
   the `prd` column) so both files agree on what runs now.
9. **PR** the branch into `main`.

Where each kind of version lives:

| Kind | Target (find) | Active (promote into) | Deploy with |
| --- | --- | --- | --- |
| Hearth image (authentik, caddy, portainer, vaultwarden) | `versions-latest.yaml` → `pins.images.<service>` | `versions.yaml` → `pins.images.<service>` | `23 - Hearth - Deploy` |
| Forge third-party chart (cert-manager, gatus, homarr, immich, jellyfin, nextcloud) | `versions-latest.yaml` → `pins.charts.<module>` | `versions.yaml` → `pins.charts.<module>` | `33 - Forge - Deploy` |
| Forge image in Helm values | `versions-latest.yaml` → reference table | `config/forge/modules/<module>.yaml` → `configuration.image` | `33 - Forge - Deploy` |
| Ubuntu and Docker packages | nothing to edit | `25` / `35` Maintenance, `upgrade-reboot` |
| k3s (and the Traefik / CoreDNS it bundles) | not managed yet — see Phase 3 | manual for now |
| Tools (strata, Terraform, Helm, Ansible) | `VERSIONS.env` | the next run of any workflow |

**Rollback.** Put the previous version back and deploy again. That works for
image-only changes. It does **not** work after a database migration: an app
that migrated its database can only go back by restoring the backup
(`24 - Hearth - Restore`, `34 - Forge - Restore`). Those steps are marked
**One-way** below.

**Pin, don't float.** Replace `latest` and bare major tags (`2-alpine`,
`7-alpine`) with an exact version when you touch a component. A floating tag
pulls a new release on every pod restart or reboot, without a deploy. That is
how Grimoire broke after the 2026-12-23 reboot.

---

## Phase 0 — Finish the work in progress (branch `reboot`)

- [x] **Grimoire — running again (2026-12-24).** The container failed to
      *start* after the reboot: `books/ttrpg` is mounted at `/library/books`
      inside the read-only `ttrpg` mount, and the empty `ttrpg/books`
      mountpoint folder had gone. `forge-config.yml` now ensures it. The
      `latest` it pulled was 1.12.1, which started without a `SECRET_KEY`
      change.
- [x] **Grimoire pin (2026-12-24).** `hunterreadca/grimoire:1.12.1` and
      `WORKERS: "1"` (1.9.1 note), deployed with `33`; runs 1.12.1.
- [ ] **Firefly pins.** `version-6.7.23` deployed with `33` and running
      (2026-12-24), importer `version-2.3.12` with it. Left: the next morning,
      check that a file dropped in `import/firefly` reached Firefly: that
      proves the 04:00 auto-import CronJob runs on the normal importer image.
- [x] **k3s version.** k3s `v1.36.3+k3s1`, Traefik 3.7.8, CoreDNS 1.14.6,
      containerd 2.3.2 (2026-12-24 `check`). Current; see Phase 3.
- [x] **PR `reboot` into `main`.** Squash-merged as #40 "Pin dependencies"
      (2026-12-25); the work continues on `pin`.

---

## Phase 1 — Security patches, low risk

Small steps, no data migrations unless noted. Do these first: they close
known security issues on internet-facing apps.

- [x] **Vaultwarden** `1.37.2-alpine` → `1.38.0-alpine` (Hearth image `vaultwarden`).
      Deployed with `23` and checked (2026-12-24).
      Needed by Bitwarden clients 2026.12.0+. Note:
      `ENFORCE_SINGLE_ORG_WITH_RESET_PW_POLICY` now defaults to `true`.
      Check: sign in from the web vault and a phone client.
- [x] **FileBrowser** `gtstef/filebrowser:2.0.6-beta` → `2.1.1-stable`
      Deployed with `33` and checked (2026-12-24).
      (`config/forge/modules/filebrowser.yaml`). Moves from a beta to the
      stable line, with security fixes. Read the 2.1 release notes for
      config changes before deploying. Check: sign in, browse both shares.
- [x] **Portainer** `2.39.3-alpine` → `2.45.6-alpine` (Hearth image
      `portainer`; 2.45 is the current LTS). Check: sign in with TOTP, the
      Forge edge environment is connected. Server deployed 2026-12-24
      (`TRUSTED_ORIGINS` needed a scheme). Then the Forge Edge Agent:
      `portainer_agent_image` in `deploy/ansible-forge/vars/main.yml`,
      applied by `32 - Forge - Config` (2.39.7 → 2.45.6, checked 2026-12-24).
      SSO through Authentik (admins only) active and checked 2026-12-24;
      the initial admin's password is the break-glass login.
- [x] **Caddy** `2-alpine` → `2.11.9-alpine` (Hearth image `caddy`). Pins
      the floating tag. Check: every site still gets its certificate.
      Deployed with `23` and checked (2026-12-24).
- [x] **Jellyfin init container** `alpine:3.20` (end of life 2026-04-01) →
      `alpine:3.25.1` (`config/forge/modules/jellyfin.yaml`,
      `extraInitContainers`).
- [x] **pgAdmin** `dpage/pgadmin4:9.14` → `9.20`
      (`config/forge/modules/pgadmin.yaml`). Supports PostgreSQL 15–19.
- [x] **Nextcloud scan cron** `alpine/kubectl:1.37.0` → a `1.36.x` or
      `1.37.x` tag (`config/forge/modules/nextcloud-scan-cron.yaml`). kubectl
      supports one minor either side of the cluster (k3s 1.36), so 1.38 would
      be out of range until k3s moves to 1.37.
      All three deployed with `33` and checked (2026-12-24); kubectl 1.36.8.
- [x] **PostgreSQL / Redis patch pins** (same major, no migration):
      - [x] Authentik `db` `postgres:16-alpine` → `16.16-alpine` (Hearth image `db`)
      - [x] `firefly-postgres` `postgres:16-alpine` → `16.16-alpine`
      - [x] `nextcloud-postgres` `postgres:16-alpine` → `16.16-alpine`
      - [x] `nextcloud-redis` `redis:7-alpine` → `7.4.12-alpine`
      - [x] Rebuild the indexes: `36` → `postgres-reindex` (Nextcloud,
            Firefly) and `26` → `postgres-reindex` (Authentik). 16.16 fixes
            index corruption bugs (bpchar B-tree, GIN, `gist_trgm_ops`, VACUUM)
            and asks for a REINDEX. Forge's DBs ran an older cached 16.x
            (`IfNotPresent`), so for them this is a real minor update.
      Deployed with `33` and `23`, re-indexed with `36` and `26`; all green
      (2026-12-25).
- [x] **Pin the remaining floating Forge images** to their current release.
      Check each project's tag format before pinning, as Firefly uses
      `version-x.y.z`:
      - [x] Kavita `lscr.io/linuxserver/kavita:latest` → `v0.9.2-ls137`
            (LinuxServer tags: `v<version>-ls<build>`). Deployed with `33`
            and checked (2026-12-25).
      - [x] FoundryVTT `ghcr.io/felddy/foundryvtt:14` → `14.371.2` (image tags
            have no `v`; the image pins the Foundry build it downloads).
            Deployed with `33` and checked (2026-12-25).
      - [x] Yuvomi `ghcr.io/ulsklyc/yuvomi:sha-e69964d` → `2.101.1` (image tags
            have no `v`). Release notes 2.70–2.101.1 read (2026-12-25):
            token scopes only changed for new tokens made in the UI (existing
            tokens and the API unchanged; nothing in haven uses one). 1187
            commits and many one-way migrations: the way back is the backup.
            Deployed with `33` and checked (2026-12-25).

---

## Phase 2 — Authentik (the front door)

Authentik signs everyone in to every app, so it gets its own phase and a
quiet moment: while it is down, nobody can sign in anywhere.

- [x] **Read the release notes** for every line between `2026.5` and
      `2026.11` (2026.8, 2026.11). Upgrade through each line in order, not in
      one jump: `2026.5.2` → `2026.8.7` → `2026.11.1`. Read 2026-12-25.
- [x] **Prepare on 2026.5.2** (release notes read 2026-12-25):
      - [x] Blueprint: the `groups` scope mapping returns a dict (2026.11 logs
            an error event for a list), and `user.groups` replaces the
            deprecated `user.ak_groups`. Apply with `22`.
      - [x] `AUTHENTIK_WEB__BASE_URL=https://auth.huybrechts.xyz` on `server`
            and `worker`: 2026.11 does not start without a base URL. Deploy
            `23`. Check System → Settings → Base URL.
      - Not needed: trusted proxies (Caddy reaches authentik over the Docker
        network, in the default trusted ranges); the compose file is the same
        up to 2026.11.1; `/media` stays (the image links `/data/media` to it);
        no SAML, RAC, Entra ID, tenants or API scripts.
      - Check Directory → Roles → authentik Read-only: from 2026.11 its
        members can open the Admin interface.
      Applied with `22` and `23` and checked (2026-12-25).
- [x] **Backup.** Confirm last night's Hearth backup holds the Authentik
      database. **One-way:** each Authentik release migrates its database.
- [x] **Step 1:** `server` and `worker` → `2026.8.7` (Hearth images
      `server` and `worker` — always the same version). Deploy `23`. Check:
      sign in to Authentik, then to two apps through SSO (one forward-auth:
      Firefly or FoundryVTT). System Tasks may now show errors that 2026.5 hid.
      First start refused ("Major version skips are not allowed … from
      2024.12.3": a stray 2024.12.3 start on 2026-06-06 left the newest
      version-history row); fixed with `26` authentik-version-history-fix.
      Deployed with `23` and checked (2026-12-26).
- [x] **Step 2:** `server` and `worker` → `2026.11.1`. Deploy `23`. Same check.
      Deployed with `23` and checked (2026-12-26).
- [x] **Remove Redis.** Authentik stopped using Redis in 2025.10. Remove the
      `redis` service and `AUTHENTIK_REDIS__HOST` from the authentik module
      and the `redis` pin from `config/versions.yaml`. Deploy `23`.
      Deployed with `23` (`--remove-orphans` removed the container) and
      checked (2026-12-26).
- [ ] **Later, its own task:** a new PostgreSQL major for Authentik
      (pg_upgrade or dump/restore). Rule: each service runs the PostgreSQL
      major its own project ships. Authentik's official compose.yml
      (2026.11.1) ships `postgres:16-alpine`, so stay on the newest 16.x
      until that file moves to a new major.

---

## Phase 3 — System: k3s, cert-manager, Ubuntu

### k3s (with Traefik, CoreDNS, local-path-provisioner, metrics-server)

On 2026-12-24 Forge ran k3s `v1.36.3+k3s1` with Traefik 3.7.8 (v3, so the
v2 → v3 move is behind us), CoreDNS 1.14.6, local-path-provisioner v0.0.36,
metrics-server v0.9.0 and containerd 2.3.2. Newer since: `v1.36.8+k3s1` and
`v1.37.4+k3s1` (2026-12-16), both with Traefik 3.8.1, CoreDNS 1.15.0,
containerd 2.3.8. The risk was drift: a rerun of the installer took the
newest release, unannounced.

- [x] **Current version:** k3s `v1.36.3+k3s1` (see above).
- [x] **Pin it.** In strata, like every other version: artifact `k3s`
      (`config/forge/k3s.yaml`, image `rancher/k3s`), pinned in
      `config/versions.yaml` under `artifacts` in the image tag form
      (`v1.36.3-k3s1`; the workflows turn `-k3s` into `+k3s`). The
      `.github/actions/k3s-version` action reads it (`strata deploy images`,
      offline). `31 - Forge - Init` passes it to forge-init.yml, which uses it
      in both installer calls and refuses to run without it. Check: `31` runs
      clean (k3s is installed, so nothing changes).
- [x] **Add an upgrade action.** `35 - Forge - Maintenance`, action
      `k3s-upgrade`: re-runs the installer at the pinned release, then waits
      for the node, the mounts and the pods, and fails unless k3s reports the
      pin. Refuses a downgrade and a skipped minor; does nothing when Forge
      already runs the pin. Check: run it now on `v1.36.3-k3s1` (no-op).
      Ran 2026-12-26: no-op, node, mounts and pods all ready.
- [x] **Upgrade one minor at a time** (Kubernetes does not support skipping
      minors): set the `k3s` pin in `config/versions.yaml` to the next step,
      push, run `35` with `k3s-upgrade`, check, repeat until current:
      - [x] `v1.36.3-k3s1` → `v1.36.8-k3s1` (patch). Ran 2026-12-26: Traefik
            3.8.1, CoreDNS 1.15.0, containerd 2.3.8, local-path v0.0.38,
            metrics-server v0.9.1; Firefly forward-auth and HTTPS checked.
      - [x] `v1.36.8-k3s1` → `v1.37.4-k3s1`. Ran 2026-12-26: node, mounts
            and pods ready; Firefly forward-auth and HTTPS checked.
            Notes read 2026-12-26:
            - Kubernetes 1.37 "urgent" notes: SELinuxMount GA (Ubuntu runs
              no SELinux), `scheduling.k8s.io/v1alpha2` dropped, user
              namespace ID ranges (`hostUsers: false`), kubelet cAdvisor
              flags: none used here. Forge charts use only GA APIs plus
              `traefik.io/v1alpha1` and `cert-manager.io/v1`.
            - k3s 1.37: bundles the Gateway API CRDs (new, unused); Traefik
              chart 40.1 → 42.4.1, image stays 3.8.1. Chart breaking changes
              (log keys, `providers.file.content`, Traefik Hub, k8s ≥ 1.30)
              do not touch our HelmChartConfig, whose only value,
              `providers.kubernetesIngress.allowExternalNameServices`, still
              exists in 42.4.1.
            - Check after: Firefly forward-auth (needs that value), one
              other app over HTTPS.
      - [x] Then `alpine/kubectl` in `nextcloud-scan-cron` 1.36.8 → 1.37.4
            (deploy `33`). 1.36.8 keeps working against 1.37 (kubectl
            supports one minor either side); confirm the tag on Docker Hub
            first (not reachable from the dev box). The image is rebuilt
            with whatever kubectl is Kubernetes' stable release and tagged
            with that version, so only some patches have a tag: `1.37.4`
            confirmed on Docker Hub 2026-12-26 (newest tag `1.38.0`, as
            Kubernetes 1.38.0 came out 2026-12-16; k3s 1.38 is still a
            release candidate). Check: within 15 minutes of the
            deploy, the newest `nextcloud-scan-cron-…` job in `documents` is
            Complete, its pod ran `alpine/kubectl:1.37.4`, and its log ends
            with the `files:scan` table (a missing tag shows as
            `ImagePullBackOff`; Nextcloud itself is unaffected).
            Done 2026-12-26: deploy `33` from `kubectl` (`9ec987c`),
            nextcloud-scan-cron rev 45; the next run used
            `alpine/kubectl:1.37.4`, Complete, `files:scan` table in the log.
      Current on 2026-12-26 (k3s `v1.37.4+k3s1`). k3s 1.38 is still a
      release candidate: when it is released, the same steps (pin, `35`
      `k3s-upgrade`, then `alpine/kubectl` 1.38.x).
      At each step: when the bundled Traefik changes major, check the
      `HelmChartConfig` that forge-init writes for Traefik, and the
      `traefik.io` middlewares the Forge charts use (forward auth).

### cert-manager

cert-manager's upgrade guide: one minor at a time, the latest patch of each,
reading each step's upgrade notes. Forge uses one Let's Encrypt
ClusterIssuer (HTTP-01 through Traefik), certificates from the Ingress
annotation, default RSA 2048 keys, and sets only `crds.enabled: true`
(Helm upgrades the CRDs with the chart). Notes read 2026-12-26: no step
needs a change here.

Each step: set the `cert-manager` pin in `config/versions.yaml` and
`chart_version` in `config/forge/modules/cert-manager.yaml`, push, deploy
`33`, then `36 - Forge - Operations` → `certificates` (fails unless every
ClusterIssuer and Certificate is `Ready`). Apps keep their certificates
while cert-manager upgrades.

- [x] **Baseline:** `36` → `certificates` on `v1.16.2`. Ran 2026-12-26:
      both ClusterIssuers and all 13 Certificates `Ready`.
- [x] `v1.16.2` → `v1.17.4`: SHA-384/512 for RSA 3072/4096 keys, log
      wording, `ValidateCAA` gate deprecated. Nothing for us. Deployed with
      `33` 2026-12-26; `certificates` all `Ready`, nothing re-issued.
- [x] `v1.17.4` → `v1.18.6`: `privateKey.rotationPolicy` default becomes
      `Always` (a new key at each renewal, from the next renewal on), and
      `revisionHistoryLimit` defaults to 1. Fine with Let's Encrypt.
      Deployed with `33` 2026-12-26; `certificates` all `Ready`, nothing
      re-issued, nothing in flight.
- [x] `v1.18.6` → `v1.19.6`: ACME metric label `path` → `action`;
      `cert-manager-edit` no longer creates Orders/Challenges (security
      fix). No dashboards, no hand-made Orders. Never `v1.19.0` (re-issue
      bug). Deployed with `33` 2026-12-26; `certificates` all `Ready`,
      nothing re-issued, nothing in flight.
- [x] `v1.19.6` → `v1.20.5`: same RBAC fix. Nothing for us. Deployed with
      `33` 2026-12-26; `certificates` all `Ready`, nothing re-issued,
      nothing in flight.
- [x] `v1.20.5` → `v1.21.4`: no default `serviceaccounts/token` Role for the
      controller (only Vault/Route53 auth needs it); metrics port renamed in
      the chart values. We set neither. Deployed with `33` 2026-12-26;
      `certificates` all `Ready`, nothing re-issued, nothing in flight.
- [x] **First renewal on v1.21.4.** `docs-tls` renews on 2026-12-27 and
      `status-tls` on 2026-12-29, the first with a new private key (the
      v1.18 default). On 2026-12-28 run `36` → `certificates`: `docs-tls`
      `Ready` with a new expiry (late March 2027), nothing in flight. Again
      after 2026-12-29 for `status-tls`.
      2026-12-28 (`36` `certificates`): `docs-tls` renewed, `Ready`, valid
      until 2027-03-27; nothing in flight. Left: `status-tls` (renewal due
      2026-12-29 19:41 UTC).
      2026-12-30 (`36` `certificates`, step 20): `status-tls` renewed,
      `Ready`, valid until 2027-03-29; 2 ClusterIssuers and 13
      Certificates all `Ready`, nothing in flight.
- [ ] **Later:** `v1.21.4` → `v1.22.x`. Default ECDSA curve P-384, ECDSA keys
      drop `key encipherment`, stricter validation; our RSA certificates are
      unaffected. `v1.22.0` is from 2026-12-17: wait for a patch release.

### Ubuntu 24.04 (both servers)

- [x] **Monthly:** `25 - Hearth - Maintenance` and `35 - Forge - Maintenance`
      with `check`; run `upgrade-reboot` when a reboot is pending. Daily
      security updates already install on their own, without reboots.
      Replaced by the weekly scheduled `check` (Phase 7.4 step 18) and
      "Keep it current".
- [ ] **Never** change `image: ubuntu-24.04` in `config/*/vm.yaml`:
      Terraform would replace the server and wipe it. 24.04 is supported until
      2029; an in-place move to 26.04 is optional and a separate project.

---

## Phase 4 — Major app migrations

Each item is its own project: a branch, a fresh backup, a quiet moment, and
time to restore if it goes wrong. All are **One-way**.

- [x] **First: merge `pin` into `main`** (PR). It holds Phases 1–3
      (Authentik, k3s, cert-manager). Each migration below then starts from
      a clean `main` on its own branch, so a rollback never mixes with the
      system work. Merged as #41 (2026-12-26).

Targets re-checked 2026-12-26 (all still the latest, except where noted).
Order, lowest risk first:

- [x] **1. Homarr** chart `8.29.0` → `8.47.1` (Homarr v1.77.0 → v2.17.1, a
      major). Branch `homarr`. Read 2026-12-26: the chart's `values.yaml`
      differs only in the image tag, so our module is unchanged apart from
      `chart_version`. v2 rebuilds board editing (Containers replace Groups
      and dynamic sections) and migrates the SQLite database on first start;
      the MySQL/MariaDB data-move warning does not apply. **One-way:** a
      rollback is a restore of the homarr PVC from the nightly Forge backup
      (it covers every local-path volume). Deploy `33`. Check: sign in with
      the Authentik button; boards still there (groups now containers);
      admins / parents / members each see what they should; app links and
      widgets load. Done 2026-12-26: deploy `33` from `homarr` ok (release
      rev 52, `homarr-8.47.1` / v2.17.1); all four checks ok.
- [x] **2. WUD: remove it** (decided 2026-12-26, instead of moving to
      `getwud/wud:9.11.0`). WUD watched only Hearth's 5 containers, not
      Forge; every version is pinned in `config/versions.yaml` and changed
      through this repo, so WUD only told us what we already track. It was
      public with the Docker socket (root on Hearth), and v9 would have
      needed an admin group, a `/store` volume and mandatory login. The
      weekly version check (Phase 7) replaces it for both servers.
      Branch `wud` removes: the module and its namespace entry, the Caddy
      site and alias, the Gatus endpoint, `WUD_SSO_CLIENT_SECRET` (prd.yaml
      and workflow `22`), the WUD tasks in `hearth-deploy.yml`, the pins,
      `docs/services/wud.md` and the doc mentions. The Authentik blueprint
      marks the WUD application and provider `absent` (leaving them out
      would not delete them).
      Deploy: `22 - Hearth - Config` (blueprint: deletes the WUD app and
      provider), `23 - Hearth - Deploy` (`--remove-orphans` removes
      `haven-wud-1`; Caddy drops the site), `33 - Forge - Deploy` (Gatus).
      Check: no `haven-wud-1` in the container list; WUD gone from Authentik
      (Applications and Providers) and from Gatus; the other Hearth sites
      still load. 2026-12-26: deployed (22, 23, 33); WUD gone from Authentik
      and Gatus.
      By hand afterwards:
      - [x] Delete the `wud` A record at INWX (done 2026-12-26).
      - [x] Delete the UptimeRobot WUD monitor (done 2026-12-26).
      - [x] Delete `WUD_SSO_CLIENT_SECRET` in Infisical (done 2026-12-26).
      - [x] Remove the two `absent` WUD entries from the blueprint (done;
            Authentik showed the WUD application and provider gone).
- [x] **3. Gatus** chart `1.0.0` → `1.5.0` (Gatus v5.34.0). The chart
      (2026-02-10) is still the newest but lags the app (v5.38.0). Confirm
      the chart in the `twin` index first (marked `unverified`). The build
      warns that `persistence.storageClassName`, `ingress.ingressClassName`
      and `config.storage/ui/security/alerting` are not in the chart's
      values: check they still take effect. Branch `gatus`. Read 2026-12-26:
      - Index: 1.0.0 (v5.11.0, today) and 1.5.0 (v5.34.0) both listed, so
        the `unverified` status is dropped.
      - Chart diff: only opt-in additions (Gateway API route, off;
        `envFrom`; `priorityClassName`; `externalConfigMap`;
        `revisionHistoryLimit`). No key renamed or removed.
      - Warnings are false: `storageClassName` / `ingressClassName` are only
        commented out in the chart's `values.yaml` but used by `pvc.yaml` /
        `ingress.yaml`; `config` is free-form, passed to Gatus as is.
      - App v5.11 → v5.34: every key we use is still in the v5.34 README.
        v5.23 has a new UI; v5.18 adds SQLite indices (data unchanged). The
        chart's v5.34.0 is used, not v5.38.0 via `image.tag`.

      Rollback: chart back to 1.0.0. Deploy `33`. Check:
      `status.huybrechts.xyz` goes through Authentik and back; all 12
      endpoints green; uptime history from before is still there (PVC
      kept); the new UI shows the hearth / forge groups. Done 2026-12-26:
      deploy `33` from `gatus`; all four checks ok.
- [x] **4. Nextcloud** 34.0.3 → 35.0.4, in two steps. Nextcloud wants the
      newest point release of the current major before the next major.
      Disable third-party apps that do not support 35 first. Check after
      each step: sign in through SSO, the Haven / Media / Books external
      storages, the `files:scan` cron. The build warns that
      `ingress.className/hosts/tls` and `persistence.storageClass` are not
      chart values: check them here.
      - [x] 34.0.3 → 34.0.7: `image.tag: 34.0.7` on chart `9.2.6` (no chart
            ships 34.0.7; the newest 34 chart, `9.3.0`, ships 34.0.4).
            Branch `nextcloud`. Read 2026-12-26: the chart uses `image.tag`
            verbatim (empty means `<appVersion>-<flavor>`), so the value is
            `34.0.7-apache`; `nextcloud/docker` lists 34.0.7 (apache). The
            build warnings: `ingress.className`, `ingress.tls` and
            `persistence.storageClass` are used by the chart's templates;
            `ingress.hosts` is not (the host comes from `nextcloud.host`),
            so it is removed. The image runs `occ upgrade` on start;
            Nextcloud will not downgrade, so rollback = restore. Backup:
            the 02:30 UTC Forge run (`pg_dumpall` in `nextcloud-postgres` +
            the data PVC); check it in Healthchecks first. Baseline deploy
            `33` from `nextcloud` at `main` (2026-12-26 13:53) ok. Deploy
            `33`. Check: Admin → Overview shows 34.0.7 with no new
            warnings; SSO login; Haven / Media / Books open; the next
            `nextcloud-scan-cron` run succeeds. Done 2026-12-26: deploy `33`
            from `nextcloud` (`f794826`) ok, 15 build warnings (was 16);
            all four checks ok.
      - [x] chart `9.2.6` → `9.4.7` (35.0.4), dropping the `image.tag`
            override. PostgreSQL 16 is supported (14–18). Read 2026-12-26:
            chart diff is only `cronjob.cronjob.suspend` (type `cronjob`;
            ours is `sidecar`), the collabora subchart and the metrics
            exporter tag (both disabled). Nextcloud 35 notes: PHP 8.3+
            (in the image), MariaDB/MySQL minimums (we run PostgreSQL 16),
            the rest is developer API; new "expensive" repair steps run
            only on request. `user_oidc` 8.13.0 supports 29–36.
            **Before deploying:** Apps → update all (so `user_oidc` is
            8.13.0) and check every enabled third-party app lists 35;
            confirm today's 02:30 UTC Forge backup in Healthchecks.
            Deploy `33`. Check: Admin → Overview shows 35.0.4 (if it asks
            for expensive repair steps: `occ maintenance:repair
            --include-expensive`); SSO login; Haven / Media / Books open;
            no app disabled by the upgrade (Apps → Disabled); the next
            `nextcloud-scan-cron` run succeeds. Done 2026-12-26: deploy
            `33` from `nextcloud` (`13efac9`) ok, release rev 69
            `nextcloud-9.4.7` / 35.0.4; all checks ok.
- [x] **5. Jellyfin** chart `3.2.0` → `3.7.0` (Jellyfin 10.11.11 → 12.4). No
      rollback without a full restore. Remove third-party repository plugins
      first.
      - [x] **Replace the SSO plugin with the server.** K0lin's SSO plugin
            v5.1.x targets Jellyfin 12.0 (installed: v5.0.0.0, targetAbi
            10.11.11). The `install-sso-plugin` initContainer in
            `config/forge/modules/jellyfin.yaml` skips the install whenever
            `/config/plugins/SSO-Auth` exists, so after the upgrade the old
            plugin would stay and sign-in would likely break. Make it compare
            versions (or pin the plugin release) and replace an older one.
      - [x] Read the Jellyfin 12.0 release notes (10.11 → 12 is a big jump).
            Read 2026-12-26 (12.0–12.4, chart 3.2.0 → 3.7.0, SSO 5.1.0/5.1.1):
            - Direct 10.11.x → 12.x is supported (no stop at 12.0). DB
              migrations: no rollback without a full restore. Remove
              third-party plugins first. **Full library scan required
              after** (alternate versions are dropped until then).
              Usernames differing only by case must be fixed first.
              `/emby/*` routes removed (old third-party clients).
            - **Legacy authorization is disabled**, so `?api_key=` gets
              401. The deploy step that registers SSO used it.
            - Chart: only additions (volume `type`, nfs, labels,
              `ingress.service`, `service.portName`); our values unchanged.
            - SSO 5.1.x: .NET 10, `targetAbi` 12.0.0.0 (12+ only), seals
              SSO accounts against empty-password login.
      - [x] **Step 1 (on 10.11.11):** the SSO registration step in
            `deploy-forge-deploy.yml` sends `Authorization: MediaBrowser
            Token="…"` instead of `?api_key=` (works on 10.11 and 12).
            Deploy `33`; the log must still show "Jellyfin SSO provider
            registered successfully (HTTP 200)". Done 2026-12-26: deploy
            `33` from `jellyfin` (`2d52cbd`), registered with HTTP 200 on
            the first attempt.
      - [x] **Step 2 (one-way):** chart `3.7.0`, drop `image.tag`; the
            initContainer pins SSO **5.1.1** (URL + manifest MD5
            `844bcd039954994abdef9ec4f08ce434`) and reinstalls when
            `meta.json`'s version differs. Before: remove other repository
            plugins, check usernames, confirm the 02:30 UTC Forge backup.
            After: Dashboard 12.4, Plugins shows SSO 5.1.1 active, SSO
            registered (HTTP 200), SSO login as admin and member, **full
            library scan**, playback in the family's apps.
            Done 2026-12-26, with an incident on the way:
            - Deploy `33` (rev 67, jellyfin-3.7.0/12.4, SSO HTTP 200):
              startup and migrations clean, then from 15:26 UTC
              `jellyfin.db` reported "malformed" and every query "disk
              I/O error". Cause: the chart's RollingUpdate default; the
              events show the 12.4 container started before the 10.11 pod
              was killed, so both had the database open while 12.4
              migrated it. Disk fine (13% used, no kernel I/O errors).
            - Fix: `deploymentStrategy: Recreate` in the jellyfin module.
              `33` switches the live Deployment first ("Switch
              single-pod Deployments to Recreate"): Helm's server-side
              apply fails with "spec.strategy.rollingUpdate: Forbidden".
            - The library was empty, so the database was recreated, not
              restored from Borg: `36` `jellyfin-db-recreate` (old
              copies kept in `data/db-replaced-<time>/`), wizard redone
              (a private window: the browser kept the old login), new
              `JELLYFIN_API_KEY` in Infisical.
            - SSO registration now sets `enableAllFolders: true`: every
              family member sees every library.
            - Deploy `33` rev 71 (already Recreate, SSO HTTP 200);
              `36` `jellyfin-db-check`: `quick_check` ok; all "After"
              checks ok.
- [ ] **5a. Follow-ups from the Jellyfin upgrade**
      - [x] Recreate for the other single-pod SQLite apps (Homarr, Gatus,
            Kavita): `deploymentStrategy` in each module and an entry in
            33's "Switch single-pod Deployments to Recreate" list.
            Checked 2026-12-26: Kavita and every other chart of our own
            (FileBrowser, FoundryVTT, Grimoire, pgAdmin, Yuvomi, Firefly,
            the Firefly importer) already set Recreate; Immich and
            Nextcloud are on Postgres. Left: Homarr (`strategyType`, chart
            8.47.1) and Gatus (`deployment.strategy`, chart 1.5.0), both
            added to 33's list as `system/homarr` and `system/gatus`.
            Check: 33's switch step logs "RollingUpdate -> Recreate" for
            both, the deploy passes, the dashboard and the status page
            (with its history) work.
            Done 2026-12-26: deploy `33` from `recreate` (`d6b7978`): both
            switched, gatus rev 72, homarr rev 67, nothing stuck; dashboard
            and status page with history ok.
      - [x] Remove the three `data/db-replaced-*` folders from the
            jellyfin-config volume.
            Done 2026-12-26 with the new `36` `jellyfin-db-replaced-cleanup`
            (confirm = DELETE, branch `followups`): three folders deleted
            (about 1.8 MB), the live `jellyfin.db` kept.
      - [x] Make the media mount read-only (the comment says read-only;
            the hostPath mount is not).
            Already read-only since chart 3.7.0 (its default
            `persistence.media.readOnly: true`; the note was from 3.2.0).
            Now set explicitly in `jellyfin.yaml`; deploy `33` from
            `followups`: jellyfin rev 77, mount unchanged.
      - [ ] "Close temporary SSH access" fails with a jq error when the
            run stopped before SSH was opened (empty firewall id): skip it
            then. Fixed 2026-12-26 in `hetzner-ssh-close` (branch
            `followups`): no firewall id logs "No SSH rule was opened" and
            exits 0. Left: see it on a run that stops at an input check
            (e.g. `36` `jellyfin-db-replaced-cleanup` without confirm).
      - [ ] Optional: a `jellyfin-wizard-reset` action (wizard only,
            database kept) as the "forgot admin password" fix.
      - [ ] Stale clients from the old database log "Invalid token" on
            `/socket`: sign out or clear site data on those devices.
      - [x] Forge backup (first run 2026-12-26, archive
            `forge-2026-12-26T20:17`): `system/pgadmin-data` is skipped with
            "tar: ./sessions: file changed as we read it". In
            `backup.sh.j2`, accept tar exit code 1 (files changed, archive
            still written) and fail only on 2.
            Done 2026-12-26 (branch `backup-fixes`): `32` with
            `configure_borg`, then `35` `backup`: "tarred
            system/pgadmin-data (…; files changed while reading)", archive
            `forge-2026-12-26T21:45`, rc 0.
      - [x] Backup log: every line shows the start time (20:17:27); the
            timestamp is taken once. Fixed per line in Forge and Hearth
            `backup.sh.j2` and Hearth `ksuite-backup.sh.j2`. Forge checked
            2026-12-26 (times 21:45:06 → 21:49:03). Left: Hearth's 02:00 run,
            `/var/log/haven-backup.log`, times that move.
            Hearth seen 2026-12-27 with the new `25` `backup`: 09:41:54 →
            09:42:00 over the run (archive `hearth-2026-12-27T09:41`, rc 0).
      - [x] Remove the stray `/opt/haven/{var` directory on Forge. Cause:
            the first-boot `mkdir -p .../{a,b}` in both Terraform modules
            (cloud-init's shell does not expand braces); Hearth had
            `/opt/haven/{etc,var`. Written out per folder in Terraform
            (user_data is ignored on the live servers); `forge-config.yml`
            and `hearth-config.yml` remove the folders. Done 2026-12-26:
            removed on both (`32`, `22`).
      - [x] Forge backup: the volume tars are gzipped, so Borg cannot
            deduplicate them across nights: the second archive of
            2026-12-26 added 1.19 GB of 2.07 GB. Write plain `.tar` (Borg
            compresses itself) and check the next archive adds little.
            Branch `backup-dedup`: `backup.sh.j2` writes `<ns>_<pvc>.tar`;
            `34` `restore-pvc` takes `.tar` or, for older archives,
            `.tar.gz`; `backup.md` says `tar xf`. Done 2026-12-27: `32`
            with `configure_borg`, then `35` `backup` twice. The first
            (`forge-2026-12-27T09:27`) lists the 13 volumes as new `.tar`
            files and added 2.06 GB; the second (`forge-2026-12-27T09:30`)
            added 77.36 MB of 3.26 GB, Borg in 18 s instead of 52 s.
            Not yet run: `34` `restore-pvc` with the new file lookup.
            Note: a manual `35` `backup` replaces that day's nightly
            archive (prune keeps one a day).
      - [x] **Borg repokey was public.** The repository and its Actions logs
            are public, and "Show BorgBackup repokey" printed the key (it is
            encrypted with the passphrase, which was never printed) on every
            `22` run with `configure_borg` and on `21`/`31` with it. Removed
            from `hearth-config.yml`, `hearth-init.yml`, `forge-init.yml` and
            the guides (branch `backup-fixes`). Done 2026-12-26: the logs
            of every `21`, `22` and `31` run deleted; both repokeys are in
            Infisical (off-site; the comments and guides now say so).
      - [x] Hearth nightly backup starts twice: every night (25, 26 and
            27 December) the log has two "starting archive" lines in the
            same second; on 2026-12-27 the second ended with "Archive
            hearth-2026-12-27T01:00 already exists", rc 2. The playbook
            installs one root job (`haven-borg-backup`); the other is an
            older entry on the server. Found 2026-12-27 with `25`
            `backup-log`: the same job in the `haven` user's crontab (file
            of 2026-06-05). Worse than a double run: as `haven`, Borg cannot
            read `authentik/postgresql`, `authentik/media`,
            `etc/caddy/config/caddy` and `etc/authentik/templates` and
            skips them (rc 1), so the night's archive lacked Authentik's
            database whenever that copy won the race
            (`hearth-2026-12-27T01:00`: 210 files, 3.56 MB; the manual root
            run 3985 files, 258 MB). Fix (branch `hearth-backup`):
            `hearth-config.yml` removes the job from `haven`'s crontab;
            `backup-log` also prints `borg info --last 20` (user, files,
            size per archive). Check: `22` with `configure_borg` (the task
            changed), `25` `backup-log` (only root's entry; which archives
            are short), next morning one 02:00 run with "completed
            successfully".
            Done 2026-12-27: `22` removed the `haven` entry (changed);
            `backup-log` shows only root's. `borg info` of the 17 archives:
            complete (root, 3747–5783 files, 225–301 MB): 06-30, 07-31,
            08-31, 09-30, 10-31, 11-29, 12-13, 12-21, 12-23, 12-25, 12-26,
            12-27T09:41. Short (`haven`, 208–210 files, 3.5–7.6 MB; no
            Authentik database or media): 11-30, 12-06, 12-20, 12-22,
            12-24. Kept as they are (they hold Vaultwarden and age out);
            11-30 is November's monthly, so once 11-29 leaves the weekly
            rule November has no Authentik restore point. Left: next
            morning `backup-log` shows one 02:00 run, rc 0, "completed
            successfully". Also: cron runs in
            the server's local time, so "02:00 UTC" (Hearth) and "02:30
            UTC" (Forge) in the comments are 02:00 / 02:30 Brussels time
            (archives `…T01:00`, `…T01:30`).
            Done 2026-12-28: `backup-log` shows one 02:00 run
            (`hearth-2026-12-28T01:00`, root, 211 files, "completed
            successfully"); only root's crontab entry starts it.
      - [x] Hearth backup copies live databases: `borg create` reads
            `var/data/authentik` (with `postgresql/`, the running data
            directory) and `var/data/vaultwarden` (SQLite and its WAL) as
            files, so a restore may not start cleanly. Forge dumps instead
            (`pg_dumpall`). Before `borg create`: a `pg_dumpall` of the
            Authentik Postgres and a `sqlite3 .backup` of Vaultwarden into a
            staging folder (0700, removed after the run), and exclude the
            raw `postgresql/` folder. Update `backup.md`'s Hearth restore.
            Branch `hearth-dumps`: `backup.sh.j2` dumps both into
            `/opt/haven/var/backup/hearth` (0700, removed on exit, also on
            failure with the healthchecks `/fail` ping) and excludes
            `postgresql/` and `db.sqlite3*`; a failed dump logs WARNING and
            keeps that night's raw files. `sqlite3` added to Hearth's
            packages. `backup.md`: what is backed up, the restore of both
            dumps, the repokey in Infisical (not Vaultwarden). Cron times in
            comments and docs are Europe/Brussels (cron uses the server's
            zone). Check: `22` with `configure_borg` (sqlite3 installed,
            backup script changed); `25` `backup`: "dumped authentik
            postgres (…)", "backed up vaultwarden sqlite (…)", no WARNING,
            the file list shows `var/backup/hearth/…` and no
            `authentik/postgresql/…` or `db.sqlite3`, rc 0, "completed
            successfully". Later: a restore test of the dump into a
            throwaway Postgres container (a `26` action).
            Done 2026-12-27: `22` installed sqlite3 and the script; `25`
            `backup`: "dumped authentik postgres (97M)", "backed up
            vaultwarden sqlite (900K)", no WARNING; the list shows both
            files under `var/backup/hearth/` and no raw database files;
            archive `hearth-2026-12-27T10:50`, 211 files, 105 MB (before:
            3985 files, 258 MB), rc 0. Left: the restore test above.
- [ ] **6. Immich** chart `0.13.1` → `0.14.0` (Immich v3.2.2 → v4.0.1). The
      biggest one; follow https://immich.app/blog/v4-migration.
      - [x] **Yuvomi first.** Checked 2026-12-26 against the v3.2.2 and
            v4.0.1 API specs: Yuvomi 2.101.1 only calls `POST
            /api/search/random` and `GET /api/assets/{id}/thumbnail?size=preview`
            from its server with the API key (`server/routes/screensaver.js`).
            Request, response fields and key permissions (`asset.read`,
            `asset.view`) are unchanged in v4: it keeps working, no Yuvomi
            upgrade needed. (`type` on the random search is deprecated since
            v3.2, still present in v4.)
      - [x] Read the guide and release notes (2026-12-26, from GitHub:
            immich-app/static-pages, the v4.0.0/v4.0.1 releases):
            - Straight from v3.2.2; no stop at the last v3. **v3.4.3 fixed a
              critical exiftool RCE on upload**: v3.2.2 is exposed.
            - Postgres 19 is optional for v4 (deprecated below 18 in v5).
              v4 needs VectorChord >= 0.4; we run 0.4.3.
            - ML defaults to the v2 models (downloaded once); helmet headers
              on by default (nothing frames Immich); mobile apps must be v3
              or v4; form bodies rejected (send JSON).
            - Chart 0.14.0: appVersion v4.0.0, sets
              `IMMICH_CONFIG_MACHINE_LEARNING_URLS`, `/cache` emptyDir on the
              server, valkey 9.2.2.
      - [x] **Step 1 (one-way):** chart `0.14.0`, image `v4.0.1`, the
            chart's Valkey instead of the `redis:7-alpine` override (and its
            `redis-cli` probes). Postgres stays on 14. Before: family apps on
            Immich v3+, the 02:30 UTC Forge backup ran. Deploy `33`. After:
            the server logs v4.0.1 and no migration errors, photos load,
            smart search returns results, "Login with OAuth" works, a mobile
            app uploads, Yuvomi's Immich "Test" shows a photo.
            Done 2026-12-26: deploy `33` from `immich` (`23c35f3`), release
            rev 85 `immich-0.14.0` (image v4.0.1); all checks ok.
      - [x] **Step 2a:** Postgres 14 → 19 with
            `ghcr.io/immich-app/postgres:19-vectorchord1.5.0-upgrade`. It
            upgrades in place: PG19 in `data/19`, PG14 kept in `data/14.bak`
            (same volume), vchord indexes dropped for Immich to rebuild.
            With it: a `startupProbe` in `services/forge/immich-postgres`
            (up to 30 min; the liveness probe restarted Postgres after about
            75 s) and `STRATA_TIMEOUT_APPLICATIONS_FORGE_APPLY=1800` in `33`
            (Helm waits 15m, not 5m, before it rolls back). Before: the
            02:30 UTC backup ran, nobody uploading. Deploy `33`. After: the
            Postgres log shows "Major upgrade 14 -> 19 complete"; the Immich
            server log "Reindexed clip_index", "Reindexed face_index", "No
            schema drift detected"; photos load, smart search and face
            search work.
            Done 2026-12-26. Forge had never run a Borg backup (`32` had
            never run with `configure_borg`): installed it with `32`
            (`configure_borg`), then the first archive with `35` `backup`
            (`forge-2026-12-26T20:17`, 2.00 GB). Deploy `33` from `immich`
            (`495872d`): immich-postgres rev 98, "Major upgrade 14 -> 19
            complete" (14.bak 415 MB, 19 203 MB). The Immich server was not
            restarted by the deploy, so vchord and the indexes were missing
            until `36` `immich-restart` (new): "Reindexed clip_index",
            "Reindexed face_index", "No schema drift detected"; `vchord
            1.5.0`, both indexes `vchordrq`, no invalid indexes, row counts
            unchanged (1716 assets, 1121 smart_search, 3603 face_search).
            Photos, smart search and faces ok.
      - [x] **Step 2b:** the same tag without `-upgrade`
            (`19-vectorchord1.5.0`); deploy `33`; then `36` `immich-check`
            (the warning "only for upgrading" gone, no restart needed: the
            extension and indexes stay) and Immich still works.
            Done 2026-12-26: deploy `33` from `immich` (`c162b05`); new
            Postgres pod on `19-vectorchord1.5.0`, log only "ready to
            accept connections"; `immich-check` ok (PG 19.0 on `data/19`,
            `vchord 1.5.0`, both indexes `vchordrq`, none invalid). Photos,
            smart search and faces ok.
      - [ ] **Later**, after some weeks on 19 and a few nightly backups:
            delete `data/14.bak` (415 MB) on the immich-postgres volume.
            From then on, rollback to 14 is only by restoring the Postgres
            dump from Borg.
- [ ] **Later, own tasks:** PostgreSQL for Nextcloud and Firefly, and Redis
      for Nextcloud. Rule: each service runs the image and major its own
      project ships. Check what Nextcloud's and Firefly's official
      compose files / charts ship, then match it (newest minor of that
      major).

---

## Phase 5 — Tools

`VERSIONS.env` pins the CLIs the workflows install. The weekly `05 -
Versions - Check` reports a newer strata, Terraform, Helm or ansible-core
(Plan B step 21). Bump one, run `CI - Build` and a dry run of the
workflows that use it:

- [x] **strata** — `STRATA_VERSION`, then `strata sln update` and commit the
      regenerated skill and schemas. 2.22.0 (2026-12-31, step 22).
- [x] **Terraform** — `TERRAFORM_VERSION`; then a `10 - Infra` plan, which
      must show no changes. 1.17.3 (2026-12-31, step 22).
- [x] **Helm** — `HELM_VERSION` (strata needs Helm 4). 4.3.3 (2026-12-31,
      step 22).
- [x] **ansible-core** — `ANSIBLE_CORE_VERSION`; read the porting guide
      (2.22 made broken conditionals errors; 2.24 stops injecting `ansible_*`
      facts). 2.22.1 (2026-12-31, step 22).

The next bumps come from the weekly `05` report, as a new Plan B step.

---

## Phase 6 — Security hardening

From a security review of the repo on 2026-12-25 (the live servers, GitHub
settings and Authentik's database were not checked). The base is sound: SSH
only from the private network or a per-run CI rule, deny-by-default
firewalls, MFA in Authentik, Vaultwarden sign-ups off, encrypted Borg
backups. These steps limit what one compromised app or server can reach.
Each is its own branch, like any update. Start with 6.1, 6.2 and 6.4.

### 6.1 Backups a compromised server cannot delete

Each server holds a full-access Borg key and runs `borg prune` / `compact`
itself (`deploy/ansible-*/templates/backup.sh.j2`), so an intruder or
ransomware on Hearth or Forge can wipe its own backup history.

- [x] Restrict each server's Borg key on the Storage Box to append-only.
      Only useful if the Storage Box honours `command="borg serve
      --append-only"` in `authorized_keys`: otherwise the same key still
      removes the repository over SFTP (Borg 1.4: "`rm` still works on the
      repository").
      Dropped (step 23): Hetzner does not document that the port 23
      service (a limited shell with fixed commands) honours `command=`;
      Borg's repository `append_only` setting is a file the same key can
      rewrite over SFTP. Snapshots (below) are the protection instead.
- [x] Move `prune` / `compact` out of the nightly script into a job with
      its own key (for example the `25` / `35` Maintenance workflows).
      Only with append-only above; Borg 1.4 warns an automated prune
      "will render append-only mode moot": `borg check --verify-data`
      first.
      Dropped with the item above (step 23): without append-only, a
      second key adds nothing.
- [x] Turn on Storage Box snapshots; the Borg key cannot delete them.
      Step 23.
- [ ] A second copy outside Hetzner: today one Hetzner account or token
      reaches both the servers and their backups.
      Steps 34–37.
- [x] Monthly `borg check --verify-data`; a test restore of Authentik to a
      scratch server once a quarter.
      Steps 32–33: the monthly check on both servers, and a quarterly
      `restore-test` of every database into throwaway copies (the full
      scratch-server drill stays yearly, `backup.md`).
- [ ] Added 2027-01-01: snapshots on `haven-data` too. Step 31.

#### 6.1 design (2027-01-01, branch `backups`)

**Where things stand.**

| Data | Where | History | Outside Hetzner |
|---|---|---|---|
| Hearth and Forge state (databases, config, volumes, kSuite mirror) | Borg on `haven-backup` (6.64 GB used of 1 TB), one sub-account per server | Borg 7 daily / 4 weekly / 6 monthly; box snapshots daily (step 23) | none |
| Photos (Immich) and documents (Nextcloud, Kavita, Jellyfin) | `haven-data` (55.64 GB used of 1 TB), SMB-mounted read-write on Forge (Immich, Nextcloud, Kavita, Jellyfin, FileBrowser) | **none** | none |

Sizes from the Console on 2027-01-02. A box holds at most 10 automatic
snapshots (and 10 manual ones): "keep 14" (step 23) is not possible, so
keep 10 on both boxes.

`backup.md`'s Tier 2 (rclone to kDrive) was never built and cannot be:
kDrive WebDAV is not in the plan (Phase 8).

**What can go wrong, and what covers it.**

| # | Threat | Today | After 6.1 |
|---|---|---|---|
| T1 | A compromised server deletes its own Borg repository | box snapshots (step 23) | the same, plus the off-site copy |
| T2 | Photos or documents deleted or encrypted through the SMB mount: an intruder on Forge, an app bug, a FileBrowser click (every member may delete) | **nothing** | `haven-data` snapshots (step 31), off-site versions (step 36) |
| T3 | The Hetzner account lost, locked or taken over (console, or the API token in GitHub), or a Storage Box lost | **nothing** | a copy at another provider, with keys the servers cannot use to delete (steps 34–36) |
| T4 | A Borg repository silently damaged | found at restore time | monthly `borg check --verify-data` (step 32) |
| T5 | A backup that does not restore | found at restore time | a restore test every quarter (step 33), from off-site once (step 37) |

**Decisions** (numbered, to answer before the step that needs it):

1. **Snapshots on `haven-data`** (step 31): yes, same as `haven-backup`:
   daily 06:00 UTC, keep 10 (the box's maximum). Photos change little, so
   the extra space is mostly what was deleted. Longer history for
   `haven-data` comes from the off-site versions (decision 3).
2. **Where the off-site copy goes** (step 34). **Decided 2027-01-02:
   Infomaniak**, in the account that already holds kSuite (one provider,
   one bill, outside Hetzner). The storage for the backups is paid on
   that account.
   - The product: **Infomaniak Object Storage** (Public Cloud, S3 API),
     not extra kDrive space. kDrive cannot be reached from the servers
     (WebDAV is not in the plan, Phase 8) and has no Object Lock: a key
     that can write there can also delete. Object Storage is billed per
     GB-hour (about CHF 11.70/TB/month), no request fees, 10 TB egress a
     month included.
   - Infomaniak's docs (2027-01-02): Object Lock COMPLIANCE with a default
     retention (GOVERNANCE not offered), versioning (automatic with Object
     Lock), endpoint `s3.gva2.infomaniak.cloud`. Not possible: limiting a
     key (every S3 key of a project has full rights on all its buckets);
     `NoncurrentVersionExpiration` is not documented. Decision 3 adapted.
     `docs/services/infomaniak.md`, "Object Storage (backups)".
   - If Infomaniak Object Storage turns out not to enforce Object Lock:
     back to this decision (Backblaze B2 EU, or BorgBase for the Borg
     repositories).
   - Not chosen: a second Storage Box at Hetzner under another account
     (a Hetzner-wide problem still takes both).
   - Keep in mind: the off-site copy and kSuite then share one Infomaniak
     account. Losing it takes kSuite and the off-site copy together; the
     kSuite mirror in Borg on `haven-backup` still covers that (T3 the
     other way round).
3. **How the servers write without being able to delete** (steps 35–36):
   the bucket has versioning and a default Object Lock retention
   (COMPLIANCE, 30 days). The servers' key may write and delete the
   current object (a sync must), but every version stays locked for 30
   days, whatever the key does. A restore picks the state of a given day
   (`rclone --s3-version-at`).
   - Adapted 2027-01-02 (Infomaniak cannot limit a key): the server's key
     is a full key of its own project, so Object Lock alone protects the
     history; **one project per server** (`haven-hearth`:
     `haven-hearth-borg`; `haven-forge`: `haven-forge-borg`,
     `haven-forge-data`), so one server's key cannot reach the other's
     buckets; the project quota (1 TB) caps what a stolen key can upload
     and lock.
   - Old versions: the Manager's per-bucket version setting (35 days) if
     it exists; otherwise the nightly job deletes versions older than 35
     days (step 35; locked ones are refused).
4. **What goes off-site and how** (steps 35–36):
   - Borg repositories: each server copies its own repository folder
     with `rclone sync` after its nightly Borg run (Hearth about 01:30 UTC,
     Forge about 02:00 UTC). Already encrypted by Borg; no second key.
   - `haven-data`: Forge syncs both shares (`/mnt/haven-data-media`,
     `/mnt/haven-data-docs`) through an rclone `crypt` remote, so the
     provider only sees encrypted names and contents. The crypt password
     and salt in Infisical (and Vaultwarden, like the Borg keys).
   - Each job its own Healthchecks.io check, like the Borg runs.
5. **The first upload** of `haven-data` is about 56 GB: hours, not days.
   The first nightly run does it, with `--bwlimit` so the apps stay
   usable, watched once through `35` `backup-log`. Hetzner traffic out of
   Forge counts towards its monthly included traffic (far below it).
6. **`borg check --verify-data`** (step 32): a monthly cron on each server
   (first Sunday, after the nightly run), its own Healthchecks.io check,
   and a `check-repo` action in `25` / `35` for a run on demand. It reads
   the whole repository from the Storage Box.
7. **The restore test** (step 33): a `restore-test` action in `24` and
   `34` that restores the newest archive's databases into throwaway
   containers next to the live ones (never touching them) and checks
   them: Authentik (dump loads, users present), Vaultwarden
   (`PRAGMA integrity_check`, items present), Immich, Nextcloud and
   Firefly (each dump loads into a scratch Postgres, tables present). It
   changes nothing live, so a quarterly schedule from `main` is safe
   (like the Monday `check`). The full drill on a scratch server stays
   yearly (`backup.md`, Restore Testing Schedule): it needs a second
   server from `10`.
8. **Sizes** (answered 2027-01-02): `haven-backup` 6.64 GB,
   `haven-data` 55.64 GB, about 62 GB together: well under €1/month at
   about €11.70/TB/month, plus the 30 days of old versions.

**Not in 6.1:** kDrive file backup (Phase 8, blocked); Hetzner Object
Storage for backups (same account, so no help against T3).

### 6.2 Forge: kubeconfig readable by every user

- [x] `--write-kubeconfig-mode=644` in both k3s installer calls in
      `deploy/ansible-forge/forge-init.yml` lets any local process read the
      kubeconfig and act as cluster-admin. Set `600` (or `640` with a
      dedicated group) and `chmod` the existing
      `/etc/rancher/k3s/k3s.yaml`. Do it with the k3s pin (Phase 3).
      Step 24: `600`, through `k3s_exec` and `35` `k3s-upgrade`
      (done 2027-01-01).
- [ ] With the same change: `--secrets-encryption` (Secrets encrypted at
      rest) and `--protect-kernel-defaults`. Check the k3s docs for the
      sysctls that `protect-kernel-defaults` expects first.

### 6.3 Docker socket on Hearth

Access to `/var/run/docker.sock` is root on Hearth.

- [x] WUD (internet-facing) mounted the socket directly. Resolved by
      removing WUD (Phase 4, item 2) instead of adding a socket proxy.
- [ ] Portainer needs full access: keep it, but take it off the internet
      (6.4).

### 6.4 Admin consoles off the public internet

Public today: Portainer, pgAdmin, Vaultwarden `/admin`, the Authentik
admin interface (WUD is being removed, Phase 4).

- [x] Vaultwarden: block `/admin` in the Caddyfile (`respond 404`), or
      remove `ADMIN_TOKEN` until it is needed.
      Step 25: 404 by default; `23` with `enabled_vaultwarden_admin`
      opens it until the next deploy. `ADMIN_TOKEN` stays. Done
      2027-01-01.
- [ ] Portainer (Caddy) and pgAdmin (Traefik): an Authentik
      forward-auth for `admins` or an IP allow-list in front of their own
      login.
- [ ] Better: reach admin tools only over Tailscale / Headscale (see
      `docs/future.md`), and close their public hostnames.

### 6.5 Security headers

Neither Caddy (`services/hearth/caddy/Caddyfile`) nor Traefik sets any.

- [x] A Caddy snippet imported by every site: `Strict-Transport-Security`,
      `X-Content-Type-Options: nosniff`, `Referrer-Policy`, and
      `X-Frame-Options` / `frame-ancestors` where the app allows it.
      Step 26 (done 2027-01-01).
- [x] A Traefik `headers` middleware with the same, added per ingress.
      One app at a time: Nextcloud, Jellyfin and FoundryVTT have their own
      framing and CSP needs. Check each with securityheaders.com.
      Step 27: HSTS and nosniff only, on the `websecure` entry point (every
      route); framing and referrer stay with each app. Done 2027-01-01.

### 6.6 Forge: contain one compromised pod

Today any pod can reach every PostgreSQL (Nextcloud, Firefly, Immich).

- [ ] NetworkPolicies (k3s enforces them out of the box): default-deny
      ingress per namespace, then allow Traefik → app and app → its own
      database / Redis. One namespace at a time, checking the app after each.
- [ ] Pod Security Admission labels per namespace: `enforce: baseline`
      (`restricted` where it fits), `warn: restricted` to see what is left.
- [ ] Where the chart allows: `runAsNonRoot`, `allowPrivilegeEscalation:
      false`, `capabilities.drop: [ALL]`.
- [ ] `readOnly: true` on `hostPath` media mounts the app only reads
      (Jellyfin, Kavita, Grimoire).

### 6.7 Detection and alerts

- [ ] fail2ban is installed but guards only SSH, which is closed to the
      internet. Point it (or CrowdSec) at the Caddy and Authentik logs.
- [ ] Authentik: check that a reputation policy is bound to the
      authentication flow.
- [ ] Authentik notification rules (email, later ntfy): bursts of failed
      logins, admin sign-ins, new MFA devices, new users.
- [ ] Authentik: require WebAuthn / passkeys (not TOTP) for `admins`.
- [ ] After 2026.11 (Phase 2): review the members of the authentik
      Read-only role, who can then open the Admin interface.

### 6.8 Supply chain and CI

- [x] Pin GitHub Actions to commit SHAs (`actions/checkout@<sha> # v6`);
      Dependabot keeps SHA pins current.
      Step 28: the six third-party actions, and Dependabot now also scans
      the composite actions. Done 2027-01-01.
- [ ] Pin images by digest (`tag@sha256:…`) so a re-pushed tag cannot
      change what runs. Renovate with a regex manager for the strata YAML
      (see `.github/dependabot.yml`) would keep tags and digests current.
- [x] The k3s installer runs as `curl get.k3s.io | sh`: pin it with the k3s
      version (Phase 3) and verify the script's checksum.
      Step 29: `install.sh` from the k3s repository at the pinned tag. No
      checksum of its own: k3s publishes none for the script (the script
      checks the binary against the release's `sha256sum-<arch>.txt`).
      Done 2027-01-01.
- [ ] GitHub: the `production` environment requires your approval and
      deploys only from protected branches.
- [ ] Hetzner: the API token in GitHub is scoped to the haven project only.

### 6.9 Small items

- [x] Firewalls (`config/*/firewall.yaml`): drop the outbound FTP `20/21`
      and GPG keyserver `11371` rules; apt uses HTTP(S). Deploy with
      `10 - Infra` (the plan should change only the firewall rules).
      Step 30 (done 2027-01-01).
- [ ] Ubuntu Pro Livepatch (free for personal use, up to 5 machines):
      kernel fixes without waiting for the monthly reboot.
- [ ] DMARC: move from `p=none` to `quarantine`, then `reject`, once the
      reports are clean (`docs/services/infomaniak.md`).

---

## Phase 7 — Maintenance and operations workflows

Four workflows today (2026-12-26):

| Workflow | Kind | How | Actions |
|---|---|---|---|
| `25 - Hearth - Maintenance` | routine | Ansible playbook | check, upgrade, upgrade-reboot |
| `26 - Hearth - Operations` | on demand | shell over SSH | postgres-reindex, authentik-version-history, authentik-version-history-fix |
| `35 - Forge - Maintenance` | routine | Ansible playbook | check, upgrade, upgrade-reboot, k3s-upgrade |
| `36 - Forge - Operations` | on demand | shell over SSH | nextcloud-files-scan / -cleanup / -scan-and-cleanup, helm-uninstall, postgres-reindex |

**Decision: keep them separate** (maintenance and operations, per server).
Maintenance is the same routine on both servers, safe to repeat and the
thing to schedule; operations are app-specific, some destructive, and grow
one action at a time. Merged, one dropdown would mix a monthly check with
`helm-uninstall`, and every action's inputs (`confirm`, `release`,
`namespace`) would show for all. Merging Hearth and Forge into one workflow
with a `server` input saves files but adds a way to hit the wrong server;
the playbooks differ (Docker vs k3s) anyway. Fix the gaps instead:

- [x] **Workflow index.** `docs/guides/workflows.md`: every workflow by
      number, its inputs and actions, what it does, its lock and limit
      (branch `hearth-restore`, 2026-12-27).
      Done in step 13 (#75): `docs/guides/workflows.md` lists every
      workflow with its lock, limit and the rules they all follow.
- [x] **`24 - Hearth - Restore` fits the dumps.** It extracted the whole
      archive over `/opt/haven` while the containers ran, and since the
      Hearth dumps (2026-12-27) it would put the dumps back without loading
      them. Now `scripts/hearth-restore.sh` (branch `hearth-restore`):
      extract into `/opt/haven/var/restore/<time>/archive`, stop the
      stack, swap each archived folder in (live one kept in `before/`),
      load the Authentik dump into a new empty Postgres and put the
      Vaultwarden copy in place (older archives: their raw files; an
      archive with neither keeps the current databases), start the stack.
      The passphrase goes over SSH stdin, no longer on the remote command
      line; `24` gets the `hearth-maintenance` lock and 60 minutes.
      Tested here with stand-ins for borg and docker (dump, raw, none).
      Check: `24` `list-archives` (passphrase over stdin works). A real
      restore replaces live data: right after a `25` `backup`, or on a
      scratch server (6.1).
      Done in step 1 (#58): `hearth-restore.yml` with one script per
      action under `scripts/hearth/restore/`.
      - [x] `list-archives` 2026-12-27: all 17 archives listed, the
            passphrase only as `***` in the log.
      - [x] A `restore-rollback` action in `24` (confirm `RESTORE`): stop
            the stack, swap the newest `/opt/haven/var/restore/<time>/before`
            folders back in, start the stack. Needed before a live test: a
            restore that fails halfway (stack stopped, Authentik database
            empty) can now only be undone from a shell on Hearth.
            Done in step 1 (#58), with `restore-cleanup`.
      - [x] Live test: `25` `backup`, `24` `restore-latest`, check
            Authentik sign-in and Vaultwarden, `restore-rollback` only if
            something is wrong. Or on a scratch server (6.1).
            Done in step 1 (#58): `restore-database vaultwarden` from
            the 02:00 dump, then `restore-rollback` and
            `restore-cleanup`. A full Authentik restore waits for a
            scratch server (6.1).
- [x] **One lock per server.** `36 - Forge - Operations` has no
      `concurrency` group and no `timeout-minutes`: it can run during a Forge
      reboot or `k3s-upgrade`. Give it `group: forge-maintenance` and a
      timeout, as `26` already does with `hearth-maintenance`.
      Done in steps 1–13 (#58–#75), F7: every workflow that touches a
      server takes its lock (`hearth`, `forge`; `10` takes `infra`) and
      has a `timeout-minutes`.
- [x] **Retire the one-off.** Remove `authentik-version-history-fix` from
      `26` (its guard makes it a no-op now; authentik runs 2026.11.1). Keep
      the read-only `authentik-version-history`. Note it in `docs/history.md`.
      Done in step 5 (#65), F11.
- [x] **One confirm rule.** Destructive actions need `confirm` = the action
      name (today: `FIX`, `UNINSTALL`). Say in each input's description
      which actions read it.
      Done in step 6 (#66), F8: `confirm` = the action name in `24`,
      `34`, `36`.
- [x] **Job summary.** (step 17) Write the report (pending updates and how many are
      security, reboot pending and why, disk, versions, containers/pods not
      ready) to `$GITHUB_STEP_SUMMARY` as well as the log, so a run can be
      read on its summary page without scrolling the log.
      Done in step 17.
- [x] **Hearth versions in `check`.** (step 16) Like Forge's k3s report: Docker
      Engine, containerd, Compose plugin, and each container's image tag.
      Done in step 16.
- [x] **Scheduled `check`.** (step 18) Weekly, both maintenance workflows, report
      only. Schedules run on `main`, which every workflow blocks: allow
      `main` for `check` on a `schedule` event only. A failed check (node not
      Ready, unhealthy container) then shows as a failed run and its email.
      Afterwards "Keep it current" says: read the weekly check, run
      `upgrade-reboot` when a reboot is pending.
      Done in step 18 (first scheduled runs still to read, see there).
- [x] **Weekly version check** (step 19) (replaces WUD, for both servers). A new
      read-only workflow, e.g. `05 - Versions - Check`: no SSH, no servers,
      no secrets beyond `GITHUB_TOKEN`. Weekly `schedule` plus
      `workflow_dispatch`; like the scheduled `check` above it runs on
      `main`, which is safe here because it deploys nothing. Steps:
      1. `strata version update prd --check`: every pin still names a real
         target and every image, chart and artifact has a pin (a stale pin,
         like WUD's would have been, fails the run).
      2. For each pin in `config/versions.yaml` (`strata version show prd
         --output json`), look up what is newest: image tags from the
         registry (`crane ls` or `skopeo list-tags`, Docker Hub / ghcr /
         lscr / quay), chart versions from each Helm repo's `index.yaml`,
         k3s from its GitHub releases. Respect the tag shape of each pin
         (`-alpine`, `-ls<build>`, `v` prefix, `-k3s1`) and ignore
         pre-releases.
      3. Report per component: pinned, newest patch, newest minor, newest
         major, and the `versions-latest.yaml` target if it differs, to
         `$GITHUB_STEP_SUMMARY`. Mark `status: held` pins as held.
      4. Optional: keep one GitHub issue ("Version check") updated with the
         table, so a change shows up as a notification, not a red run.
      Newer versions are information, not a failure; only step 1 and a
      lookup error fail the run. Later, if the report proves too manual,
      Renovate with a regex manager on `config/versions.yaml` (see
      `.github/dependabot.yml`) can open the PRs instead.
      Done in step 19 (without the optional issue; first scheduled run
      still to read, see there).
- [x] **On-demand backup.** A `backup` action in `35 - Forge -
      Maintenance` (and `25` for Hearth) that runs the installed
      `backup.sh` now and waits for it, then lists the newest archive. Each
      Phase 4 migration then starts from a backup taken minutes before,
      not the 02:30 UTC run. Shares the maintenance lock, so it cannot
      overlap a deploy or reboot.
      - [x] Forge: `backup` in `35` (2026-12-26, for Immich step 2a): runs
            `/opt/haven/scripts/backup.sh` over SSH, output also to the cron
            log. The archive's listing is the script's own `--stats`.
      - [x] Hearth: the same in `25` (branch `hearth-backup`): runs
            `/opt/haven/scripts/backup.sh` over SSH, output also to
            `/var/log/haven-backup.log`; first prints the earlier runs'
            timestamped lines and the end of the log. Check: `25` with
            `backup`, rc 0 and "completed successfully".
            Built in step 3 (#63) on the shared `backup_run`, which
            step 4 ran on Forge; first run on Hearth in step 16.
- [x] **Shared steps.** All 12 server workflows repeat the branch guard,
      the SSH key write/remove and the SSH rule open/close. Move the branch
      guard into a composite action (`.github/actions/branch-guard`) and
      the key write/remove into `hetzner-ssh-open` / `hetzner-ssh-close`.
      Then the four workflows are only their actions.
      Done in step 0 (`4eb42d8`): `branch-guard`, `run-remote`, and
      `hetzner-ssh-open` / `-close` writing and removing the key.
- [x] **Naming.** Same step names in all four ("Block run from main
      branch", not "Block deployment ..." in `36`); headers list every
      action the same way.
      Done in steps 7–13 (#67–#75), F10.

### 7.1 Review of all 15 workflows (2026-12-27)

The set is right: per server one workflow per kind of work, split by how
often it runs and how much it can break (x1 init once, x2 config
repeatable, x3 deploy apps, x4 restore rare and destructive, x5 routine
maintenance, x6 on-demand operations). Merging init into config, restore
into operations, or maintenance with operations was considered and
rejected (other prerequisites, other risk). What is wrong is that the two
servers do the same things differently. Findings:

- [x] **F1 `dry_run` does nothing in `21`, `22`, `31`, `32`:** it skips the
      playbook, so nothing is checked. (In `10` it is a Terraform plan and
      in `33` validate + build: useful.)
      `22` done in step 7 (#67), `32` in step 8 (#68): the playbook with
      `--check --diff`; `23` in step 9 (#69) too, up to `.env`; `21` in
      step 11 (#72), existing server only; `31` in step 12 (#73) too.
- [x] **F2 `configure_borg` defaults differ:** `22` true, `32` false. Forge
      ran without backups for weeks because of it.
      Done in step 8 (#68): `32` defaults to true too.
- [x] **F3 `23` `backup_before_deploy`:** runs `backup.sh` as an Ansible
      ad-hoc command (output not in the backup log); `33` has no such
      input. `25` / `35` `backup` does the same, properly.
      Done in step 9 (#69): the input is gone; `25` `backup` first.
- [x] **F4 `34` cannot restore Firefly:** `postgres_target` offers
      `immich` and `nextcloud` only, while Firefly is dumped every night.
      Done in step 2 (#60): `restore-database firefly`.
- [x] **F5 `34` `restore-postgres` loads `pg_dumpall` into the running
      database without emptying it:** existing objects give errors and the
      result is old and restored data mixed (the flaw `24` had).
      Done in step 2 (#60): the dump goes into an empty Postgres.
- [x] **F6 Hearth restores all or nothing:** `24` rolls back Authentik,
      Vaultwarden and `etc` together; restoring only Vaultwarden (a
      deleted item) also rolls back Authentik. Forge restores per database
      and per volume.
      Done in step 1 (#58): per database and per volume, only their
      services stopped; rollback since step 2 (#60) too.
- [x] **F7 Locks and limits:** only `24`, `25`, `26`, `35` have a lock; `21`–
      `23`, `31`–`34` and `36` none, and no limit (GitHub's 6 hours).
      `24`–`26` and `34`–`36` have the server lock and a 60-minute limit
      (steps 1–6), `22`, `32` and `23` too (steps 7–9: #67–#69); `33`
      has lock `forge` and 120 minutes (step 10, #71: each `helm upgrade`
      may take 30); `21` too (step 11, #72: `hearth`, 60 minutes); `31`
      in step 12 (#73: `forge`, 60 minutes). `10` gets lock `infra` in
      step 13.
- [x] **F8 Confirm words differ:** `RESTORE`, `FIX`, `UNINSTALL`,
      `RECREATE`, `DELETE`.
      Done in step 6 (#66): confirm = the action name in `24`, `34`, `36`;
      `26` has none.
- [x] **F9 `backup-log` exists on Hearth only** (`25`), not on Forge (`35`).
      Done in step 4 (#64): both servers, one shared report.
- [x] **F10 File names follow no pattern:** `deploy-hearth-init.yml`,
      `hearth-maintenance.yml`, `restore-forge.yml`.
      Done in steps 7–13 (#67–#75): every workflow is `<area>-<kind>.yml`,
      named `<nn> - <Area> - <Kind>`; `docs/guides/workflows.md` lists them
      with the rules they all follow.
- [x] **F11 One-off left in `26`:** `authentik-version-history-fix`.
      Done in step 5 (#65): removed with its `confirm` input.
- [x] **F12 Storage Box names in the public logs:** `STORAGEBOX_BACKUP_HOST`
      and the `STORAGEBOX_*_SUB` sub-accounts are repository variables, so
      GitHub prints them: in the script of the vars-file step (`21`, `22`,
      `31`, `32`) and in `BORG_REPO` (`24`, `34`). `env:` does not help
      (GitHub prints a step's `env:` too). Seen in the step 7 runs of `22`.
      Fix: make them repository secrets (masked) and use `secrets.` in
      every workflow at once (step 14).
      Done in step 14: Infisical secrets instead, fetched by strata and
      masked with `::add-mask::` before use; the variables deleted.
- [x] **F13 Visitor data in the public `23` log:** every deploy prints the
      last 200 Caddy log lines (and the Authentik server logs): visitors'
      IP addresses and browser headers (cookies redacted), the owner's own
      IP among them. Seen in the step 9 run. Also "Check port 80
      reachability from runner" always reports `000FAILED` (the firewall
      opens only SSH to the runner) and tells nothing.
      Fix: print those logs only when the container gate fails; drop or
      fix the port 80 check (step 14).
      Done in step 14: the log tasks and the port 80 check dropped; the
      gate prints 50 lines of a container that is not ready.

### 7.2 Target design: the same on both servers

Every server workflow, Hearth and Forge alike:

- **File and name:** `<server>-<kind>.yml`, named `<nn> - <Server> - <Kind>`
  (`hearth-init.yml` "21 - Hearth - Init" … `forge-operations.yml` "36 -
  Forge - Operations"; `10` becomes `infra.yml`). A rename starts a new
  run history per file in GitHub: do all renames at once.
- **First input `branch`,** refused from `main` (a shared
  `.github/actions/branch-guard`).
- **One lock per server:** `concurrency: group: hearth` or `forge`,
  `cancel-in-progress: false`, so no two runs touch one server at once.
- **A limit on every job:** init 60, config 45, deploy 60, restore 60,
  maintenance 60 (a reboot plus `k3s-upgrade`), operations 60 minutes.
- **Destructive actions need `confirm` = the action name** (for example
  `restore-database`), checked before SSH opens.
- **`dry_run` only where it shows something:** x2 config runs the playbook
  with `--check --diff`; x3 deploy validates and builds without deploying;
  x1 init has none.
- **SSH key and rule** written and removed by `hetzner-ssh-open` /
  `-close`; passphrases go over SSH stdin, never on a command line.
- **The report also goes to `$GITHUB_STEP_SUMMARY`.**

Per kind, inputs and actions (Hearth | Forge where they differ):

| # | Kind | Inputs and actions | Only on one server, and why |
|---|---|---|---|
| x1 | init | `configure_borg` (default false: needs the key authorised in Robot first) | Forge: `configure_smb`, `configure_portainer_agent` (Hearth runs Portainer itself; only Forge mounts the data box) |
| x2 | config | `dry_run`, `configure_borg` (default **true** on both) | — |
| x3 | deploy | `dry_run` | Hearth: `full_restart` (Compose; Helm has no equivalent). `backup_before_deploy` goes: use x5 `backup` |
| x4 | restore | `list-archives`, `restore-all`, `restore-database`, `restore-volume`, `restore-rollback`; inputs `archive` (empty = latest), `target`, `confirm` | targets: Hearth databases `authentik`, `vaultwarden`, volumes `etc`, `authentik-media`, `vaultwarden-data`, `ksuite`; Forge databases `immich`, `nextcloud`, `firefly`, volumes `<namespace>/<pvc>` |
| x5 | maintenance | `check`, `upgrade`, `upgrade-reboot`, `backup-log`, `backup` | Forge: `k3s-upgrade` |
| x6 | operations | `postgres-reindex`; app actions named `<app>-<verb>` | Hearth: `authentik-version-history`. Forge: `certificates`, `helm-uninstall`, `nextcloud-*`, `jellyfin-*`, `immich-*` |

x4 restore, the same steps on both servers:

- `restore-database`: stop the app, move its data aside, start an empty
  database, load the dump (Postgres) or put the copy in place (SQLite),
  start the app, report row counts.
- `restore-volume`: stop the app (scale to 0), move the folder aside, put
  the archived one in place, start it.
- `restore-all`: every database and volume in the archive (after a total
  loss: Hearth after `21`–`23`, Forge after `31`–`33`).
- `restore-rollback`: put the newest `…/restore/<time>/before` back.
- Everything moved aside goes to `/opt/haven/var/restore/<time>/before`.

Restore actions on both servers: `list-archives`, `restore-database`,
`restore-volume`, `restore-all`, `restore-rollback`, `restore-cleanup`
(delete the kept `before/` copies once a restore is checked).

### 7.3 Plan A: one file per action

Today the actions are shell inline in the workflows (`36` is 727 lines,
eleven actions in one file); they cannot be read side by side, tested here
or reused. Target: every action that runs on a server is one script, and
the Hearth and Forge scripts of the same action have the same name, so
the symmetry (and every gap in it) shows in the file tree.

```
scripts/
  lib/
    common.sh             log(), die(), borg_env (repo, rsh, passphrase from
                          stdin), restore_dir(), move_aside(), cleanup trap
    hearth.sh             compose(), hearth targets (databases, volumes)
    forge.sh              kubectl helpers, scale_down()/scale_up() with the
                          previous replica count, forge targets
  hearth/
    restore/              list-archives.sh  restore-database.sh
                          restore-volume.sh restore-all.sh
                          restore-rollback.sh restore-cleanup.sh
    maintenance/          backup.sh  backup-log.sh
    operations/           postgres-reindex.sh  authentik-version-history.sh
  forge/
    restore/              the same six names
    maintenance/          backup.sh  backup-log.sh
    operations/           postgres-reindex.sh  certificates.sh
                          nextcloud-files-scan.sh  nextcloud-files-cleanup.sh
                          jellyfin-db-check.sh  jellyfin-db-recreate.sh
                          jellyfin-db-replaced-cleanup.sh
                          immich-check.sh  immich-restart.sh
                          helm-uninstall.sh (runs on the runner: Helm over
                          the k3s API tunnel, not on Forge)
  test/
    run.sh                every script against stand-ins for borg, docker,
                          kubectl in a temporary root (HAVEN_ROOT), as done
                          for hearth-restore.sh; run here and in ci-build
```

- One shared step runs them: `.github/actions/run-remote` (inputs: the
  script path, its arguments, optional secrets). It sends
  `scripts/lib/common.sh`, the server's lib and the script over SSH stdin,
  secrets first, and the remote shell reads it all before it runs
  (`bash -c 'eval "$(cat)"'`, as `24` does now). A workflow step is then
  one line per action: `script: scripts/<server>/<kind>/<action>.sh`.
- The playbook actions stay playbooks (`check`, `upgrade`,
  `upgrade-reboot`, `k3s-upgrade` in `25` / `35`; init, config, deploy).
- `nextcloud-files-scan-and-cleanup` becomes the two scripts run in turn;
  `authentik-version-history-fix` is not carried over (F11).
- `scripts/hearth-restore.sh` (2026-12-27) is split into the six restore
  scripts and the libs.
- Every script starts with the same header: what it does, what it stops,
  what it changes, how to undo it.

### 7.4 Plan B: the workflows symmetric, one by one

Each step is one branch and one PR, checked with a run before the next.
Every server workflow it touches also gets the common rules of 7.2: file
name `<server>-<kind>.yml`, the shared `branch-guard`, lock `hearth` /
`forge`, a limit, `confirm` = the action name, the same step names, the
report in `$GITHUB_STEP_SUMMARY`. A rename starts a new run history for
that file; references to the old name (docs, error texts that name other
workflows) are updated in the same step.

0. [x] **Foundations** (no workflow changes yet): `scripts/lib/*`,
       `scripts/test/run.sh`, `.github/actions/branch-guard`,
       `.github/actions/run-remote`, and `hetzner-ssh-open` / `-close`
       writing and removing the deploy key. ci-build runs the tests.
       Done 2026-12-27 (`4eb42d8`): `scripts/run-remote.sh` builds the
       bundle (`--local` for the tests); a restore records what it moved
       aside in `<time>/moved`, which rollback reads; 19 tests and
       shellcheck pass in ci-build ("Server script tests"). Still open
       until step 1: secrets in the step's `env:` reaching the
       run-remote action.
1. [x] **`24` → `hearth-restore.yml`**: the six restore actions on
       `scripts/hearth/restore/*` (F6, rollback, cleanup). Check:
       `list-archives`; after a `25` `backup`: `restore-database
       vaultwarden`, `restore-rollback`, `restore-cleanup`.
       Done 2026-12-28 (#58): `list-archives` (17 archives; the
       secrets in the step's `env:` reach run-remote, so step 0's open
       point is closed), `restore-database vaultwarden` from the
       02:00 dump (only Vaultwarden stopped, 3 users, 354 items),
       `restore-rollback`, `restore-cleanup`. The `25` `backup` was
       skipped: the 02:00 archive already held the dumps. The branch
       guard refused a run started from `main` before SSH opened.
       Follow-up: `restore-rollback` stops the whole stack; it should
       stop only the services of the paths it puts back (next Hearth
       step, or with step 2's shared rollback).
2. [x] **`34` → `forge-restore.yml`**: the same six on
       `scripts/forge/restore/*`; `firefly` added; databases loaded into
       an empty Postgres, volumes swapped instead of untarred over (F4,
       F5); no dumps left on disk. Check: after a `35` `backup`:
       `restore-volume system/gatus`, `restore-database firefly`,
       `restore-cleanup`.
       Done 2026-12-28 (#60): after a `35` `backup`
       (`forge-2026-12-28T09:28`, 3 dumps, 14 volumes): `list-archives`,
       `restore-volume system/gatus` (only Gatus stopped, about 8 s),
       `restore-database firefly` (`firefly` then `firefly-postgres`
       stopped, dump loaded into an empty Postgres with the 2 expected
       errors, 81 tables; Firefly has no transactions yet, so only the
       mechanics were checked), `restore-rollback` twice (newest folder
       not yet rolled back, only the recorded workloads, in reverse
       order), `restore-cleanup` (both folders removed). The step 1
       follow-up is fixed in #60: Hearth `restore-rollback` stops only
       what the restore stopped; it is checked on Hearth with the next
       Hearth restore. Open: `BORG_REPO` is a variable, so the storage
       box address is shown in the public logs.
3. [x] **`25` → `hearth-maintenance.yml`**: `backup` and `backup-log` on
       `scripts/hearth/maintenance/*`; lock `hearth`, 60 minutes. Check:
       `backup-log`, `check`.
       Done 2026-12-28 (#63): `backup-log` twice (one starter, root's
       02:00 cron; last run `hearth-2026-12-28T01:00` completed; last 17
       archives root 12, haven 5). Fixed on the branch after the first
       run: Ubuntu's `dpkg-db-backup.timer` counted as a starter, and
       borg's `Creating archive at` / `Repository:` lines showed the
       Storage Box address in the public log; now neither. `check` with
       the key from `hetzner-ssh-open` (ok=12, failed=0; one security
       update pending, `sudo`). `backup` not run on Hearth: step 4's
       check runs the shared `backup_run` on Forge.
4. [x] **`35` → `forge-maintenance.yml`**: the same, and `backup-log` new
       on Forge (F9). Check: `backup-log`, `check`.
       Done 2026-12-28 (#64): `backup-log` (first on Forge: one starter,
       root's 02:30 cron; last runs `forge-2026-12-28T01:30` and `09:28`
       completed, no WARNING lines; 4 archives, all root, 65–66 files),
       `backup` (first live `backup_run`: `forge-2026-12-28T20:48`,
       completed, about 50 s). Fixed on the branch after the first
       `backup`: the live output showed borg's file list and the Storage
       Box address; it now goes through the report's filter (both
       servers), the log file keeps everything. The last-run summary
       counts WARNING lines (both servers). `check` with the key from
       `hetzner-ssh-open` (ok=19, failed=0; one security update pending,
       `sudo`).
5. [x] **`26` → `hearth-operations.yml`**: `scripts/hearth/operations/*`;
       the one-off fix removed (F11). Check: `authentik-version-history`.
       Done 2026-12-28 (#65): `authentik-version-history` (server and
       worker run 2026.11.1; newest history row 2026.11.1 of 2026-12-26
       08:10, the last migration 22 s later; the 2024.12.3 row of June is
       three rows deep, so the one-off fix is not needed any more),
       `postgres-reindex` (PostgreSQL 16.16; `authentik`, `postgres`,
       `template1` reindexed, no invalid indexes; about 17 s). `26` has no
       `confirm` left: no action changes data.
6. [x] **`36` → `forge-operations.yml`**: `scripts/forge/operations/*`;
       confirm words become the action names (F8); lock and 60 minutes
       (F7). Check: `certificates`, `immich-check`, and one destructive
       action without confirm (refused before SSH opens).
       Done 2026-12-28 (#66): `certificates` (cert-manager v1.21.4; 2
       ClusterIssuers and 13 Certificates Ready, nothing in flight; first
       to expire `system/status-tls` 2027-01-28, renewal due 2026-12-29
       19:41 UTC; `docs-tls` renewed, valid until 2027-03-27),
       `immich-check` (deployments ready, Postgres 19.0, vchord 1.5.0,
       both vector indexes, no invalid indexes, 1806 assets; `14.bak`
       still 415M), `postgres-reindex` (Nextcloud and Firefly, PostgreSQL
       16.16, 3 databases each, no invalid indexes). The refusal of a
       destructive action without `confirm` was not run on the server
       (the same input check as `34`'s); the tests cover `helm-uninstall
       --check`.
7. [x] **`22` → `hearth-config.yml`**: `dry_run` runs the playbook with
       `--check --diff` (F1). Check: a `dry_run`, then a normal run.
       Done 2026-12-28 (#67): `branch-guard`, the key from
       `hetzner-ssh-open`, lock `hearth`, 60 minutes. The playbook hides
       the `backup.sh` diff (healthcheck URL, Storage Box address), runs
       its read-only `Validate:` tasks in check mode too, and checks
       root's crontab for the Borg job (it read the haven user's). `dry_run`
       (ok=43, changed=2: apt cache and the `sudo` security update, nothing
       else), then a normal run (the same two changes, failed=0). Galaxy
       answered 503; the GitHub fallback installed the collections. Seen:
       the Storage Box host in the log (F12); the image-prune check shows
       only the `#Ansible:` line and the services check prints doubled
       lines (`systemctl` prints and exits non-zero), both fixed in step 8.
8. [x] **`32` → `forge-config.yml`**: the same, and `configure_borg`
       default true as on Hearth (F2). Check: a `dry_run`, then a normal
       run.
       Done 2026-12-28 (#68): `branch-guard`, the key from
       `hetzner-ssh-open`, lock `forge`, 60 minutes, `configure_borg`
       true. The playbook hides the backup script's diff and runs its
       read-only commands (Storage Box mounts, Edge Agent aliases and
       image) in check mode too. `dry_run` (ok=33, changed=4: apt cache,
       the `sudo` security update, the missing Grimoire folders `ttrpg`
       and `ttrpg/books`, the Borg staging folder; mounts assert held,
       Edge Agent 2.45.6 → 2.45.6), a normal run, and a second normal run
       (changed=0). Grimoire checked afterwards: fine. Hearth's report
       fixes (image-prune cron line, single services lines) are in #68
       but not yet seen in a `22` run. Left: the playbook's "Ensure backup
       staging directory exists" is redundant (`backup.sh` recreates the
       folder and removes it after every run, so the task reports a
       change after every nightly backup): remove it in step 9.
9. [x] **`23` → `hearth-deploy.yml`**: `backup_before_deploy` removed
       (F3; use x5 `backup`); `dry_run` renders and checks the Compose
       file without deploying, as `33` validates and builds. Check:
       `dry_run`, then a normal deploy.
       Done 2026-12-29 (#69): `branch-guard`, the key from
       `hetzner-ssh-open`, lock `hearth`, 60 minutes. Every run checks the
       built file with `docker compose config` (placeholder secrets);
       `dry_run` runs the playbook with `--check --diff` and ends after
       `.env` (ok=13, changed=0, no container touched). `full_restart`'s
       `docker compose down` is a playbook task now. Normal deploy:
       ok=69, changed=5 (pull, `up -d`, Caddy and Vaultwarden recreated,
       Authentik restarted), gate passed, certificates valid to
       2027-02/03. Forge's redundant Borg staging-folder task removed.
       The run showed F13 (visitor data in the log): fixed in step 14.
10. [x] **`33` → `forge-deploy.yml`**: common rules only. Check: `dry_run`,
        then a normal deploy.
        Done 2026-12-29 (#71): `branch-guard`, the key from
        `hetzner-ssh-open`, validate and build before SSH, lock `forge`,
        120 minutes (not 60: each `helm upgrade` may take 30, so a
        migration is never cut off). The IPs reach the scripts through
        `env:`; the kubeconfig and the Kavita settings sit in
        `$RUNNER_TEMP` and a clean-up step deletes them. `dry_run`:
        validate and build, no SSH rule opened. Normal deploy: all 26
        releases `deployed`, none pending, SSO steps fine (Nextcloud
        patch "no change"), about 5 minutes.
11. [x] **`21` → `hearth-init.yml`**: `dry_run` removed (F1). Check: a
        re-run on the live server changes only what is expected, or leave
        the check for the next new server.
        Done 2026-12-29 (#72), with `dry_run` kept as `--check --diff`
        instead of removed: a real re-run upgrades every package
        (`upgrade: dist`), Docker Engine included, which restarts every
        container, so the preview is the safe check. Existing server only
        (on a new one it stops at the `haven` user: no `docker` group
        yet). `branch-guard`, the key from `hetzner-ssh-open`, lock
        `hearth`, 60 minutes, vars file in `$RUNNER_TEMP`; with
        `configure_borg` the read-only Storage Box checks run in check
        mode too. `dry_run`: ok=20, changed=2 (4 packages to upgrade, not
        Docker; the Docker GPG key, a check-mode artefact), everything
        else `ok`: init and config agree on the live server. It showed a
        deprecation: `ansible_distribution_release` (top-level facts stop
        in ansible-core 2.24), fixed in step 12.
12. [x] **`31` → `forge-init.yml`**: the same (`dry_run` as `--check
        --diff`). Also: `ansible_facts['distribution_release']` in
        `hearth-init.yml` and `inject_facts_as_vars = False` in both
        `ansible.cfg`, so a fact used by its old name fails now, not at
        2.24. Check: `31` `dry_run`; `21`, `22` and `32` `dry_run` without
        the deprecation warning.
        Done 2026-12-29 (#73, #74): `branch-guard`, the key from
        `hetzner-ssh-open`, lock `forge`, 60 minutes, one `strata values
        get` for the chosen options, vars file in `$RUNNER_TEMP`. The
        playbook runs its read-only checks in check mode too (node Ready,
        Traefik, ExternalName, Edge Agent, mounts, Storage Box SSH test,
        borg info). The first `dry_run` showed two init bugs, fixed in
        #74: the mount-point task wanted the live shares at 0755 (their
        0777 comes from the mount options): now only while not mounted;
        and the Borg key was shown with an empty host: now only with a
        host and sub-account. Then `31` `dry_run`: ok=21, changed=0. Facts
        fix: `21` (ok=20, changed=2: 4 packages, the GPG key artefact),
        `22` (ok=33, changed=3: apt cache, the same 4 packages, the
        blueprint comment from step 10's rename) and `32` (ok=26,
        changed=1: apt cache) without the warning. The `22` run also
        showed the #68 report fixes (image-prune line, single service
        lines).
13. [x] **`10` → `infra.yml`** and `ci-build.yml`: name only; `10` gets
       lock `infra`. Then `docs/guides/workflows.md` rewritten for the
       new names and actions (F10 done).
       Done 2026-12-29 (#75): `infra.yml`, "10 - Infra - Deploy",
       `branch-guard`, lock `infra`, 60 minutes, `dry_run` through `env:`,
       the redundant download of the build removed. `ci-build.yml` needed
       nothing. workflows.md: row 10, the rules every workflow follows,
       open points down to step 14. `dry_run`: validate and build ok,
       Terraform "No changes".
14. [x] **Nothing private in the public logs** (F12, F13):
        - Storage Box names as secrets: `STORAGEBOX_BACKUP_HOST`,
          `STORAGEBOX_BACKUP_HEARTH_SUB`, `STORAGEBOX_BACKUP_FORGE_SUB` and
          the `STORAGEBOX_DATA_*` values become repository secrets (by hand
          in the settings); `21`, `22`, `24`, `31`, `32`, `34` use
          `secrets.`; the variables deleted.
        - `23` prints the Caddy and Authentik logs only when the container
          gate fails; the port 80 check dropped or fixed. Check `33` for
          the same.
        Check: a `24` `list-archives` and a `22` `dry_run` without the
        names in the log; a `23` deploy without Caddy access lines.
        Done 2026-12-30: the six names are Infisical secrets (`prod`), not
        repository secrets: `21`, `22`, `24`, `31`, `32`, `34` fetch them
        with the `strata values get` they already make, mask them, then
        check their shape (`u<id>.your-storagebox.de`, `u<id>-subN`; the
        restores also that host and sub-account share the box) and fail
        naming the key, never the value. The GitHub variables deleted; real
        IDs in the docs replaced by `uXXXXXX`/`uYYYYYY` (still in the git
        history). `23` lost 11 tasks (the four container log dumps, the
        port 80 check); `33` prints pod logs only on failure already.
        `scripts/test/workflows.test.sh` guards all three. `24`
        `list-archives`: 17 archives, `BORG_REPO` `***@***` (the first run
        found a host from the other box: the shape check came from it);
        `22` `dry_run`: ok=43, changed=2, `backup.sh` unchanged; `23`:
        ok=58, changed=5, failed=0, no access lines, no names.
15. [x] **Phase 7 list up to date**: the items above that steps 0–14
        did are ticked with where; the four still open become steps
        16–19. No code changes.
        Done 2026-12-30 (#77).
16. [x] **Hearth versions in `check`** (`25`): Docker Engine, containerd,
        the Compose plugin and each container's image tag, like Forge's
        k3s report. Check: `25` `check`; and a first `25` `backup` on
        Hearth (rc 0, "completed successfully"), which step 3 built but
        never ran there.
        Done 2026-12-30: two read-only tasks in `hearth-maintenance.yml`
        on every action; `upgrade` also reports the Engine after. `25`
        `check`: ok=13, failed=0; Docker Engine 29.10.2, containerd
        v2.4.3, runc 1.5.3, Compose 5.8.1; all six containers on their
        pinned images. `25` `backup`: `hearth-2026-12-30T16:47` (Authentik
        dump 101M, Vaultwarden 900K, 212 files), rc 0, "completed
        successfully". The prune then dropped that day's 01:00 archive:
        the daily rule keeps the newest per day, so an on-demand backup
        replaces that night's archive (Forge's `35` `backup` too).
17. [x] **Job summary** for `25` and `35` `check`: pending updates (and
        how many are security), reboot pending and why, disk, versions,
        containers or pods not ready, to `$GITHUB_STEP_SUMMARY` as well
        as the log. The run-remote actions already write one. Check: `25`
        and `35` `check`, read on the summary page.
        Done 2026-12-30: the playbooks mark their report lines `[summary]`
        (every action, the after-upgrade lines too);
        `scripts/ansible-summary.sh` writes them with the recap and a
        failed line, as run-remote does; the step uses `pipefail` so the
        exit code stays the playbook's. `25` `check`: ok=14, 16 lines
        (kernel, updates, disk, Docker versions, images, "6 of 6 running
        and healthy"). `35` `check`: ok=20, 13 lines (mounts, k3s, node,
        bundled components, "Pods: all ready"); 7 security updates
        pending on Forge.
18. [x] **Scheduled `check`**: weekly `25` and `35` `check`, report only.
        `branch-guard` lets `main` through for `check` on a `schedule`
        event only; every other run from `main` stays blocked (a test
        guards it). A failed check shows as a failed run and its email.
        Then "Keep it current" says: read the weekly check, run
        `upgrade-reboot` when a reboot is pending. Check: the first
        scheduled runs.
        Done 2026-12-30: `schedule` Monday 05:00 UTC in `25` and `35`;
        the job's `ACTION` is `check` on a schedule (no inputs then),
        `inputs.action` → `env.ACTION`. The guard's checks moved to
        `scripts/branch-guard.sh`: a scheduled run only where the workflow
        sets `scheduled_action`, and only that action; 9 tests (also: only
        `25` and `35` have a `schedule`). "Keep it current": weekly instead
        of monthly. Hand-started `25` `check` (ok=14, 16 summary lines)
        and `35` `check` (ok=20, 13 lines; strata and the k3s pin
        skipped) from the branch: the guard passes them as before.
        - [ ] Monday 2027-01-04 05:00 UTC: the first scheduled `25` and
              `35` `check` run from `main`, green, summary page filled
              ("Scheduled check from main." in the guard step).
19. [x] **Weekly version check** (`05 - Versions - Check`, replaces WUD):
        as described in the Phase 7 list above; no SSH, no servers.
        Check: a `workflow_dispatch` run, then the first scheduled one.
        Done 2026-12-30: `scripts/version-check.py` reads the pins
        (`strata version show prd`, plus `available:`), every
        `{repository, tag}` in the modules' `configuration` and
        `portainer_agent_image`: 28 components. Images via `skopeo`,
        charts via OCI or `index.yaml`, k3s via GitHub releases; only tags
        of the same shape count. Table to the summary page; a failed
        lookup fails the run after it. Monday 05:30 UTC and by hand, no
        secrets, no `branch-guard`. CI: tests get python + PyYAML,
        shellcheck now also covers `scripts/*.sh`. Hand-started run
        (after the merge): `--check` clean, 28 lookups, 18 ✓, 2 ⬆
        (firefly 6.7.25, kavita ls138), 8 ↗ (cert-manager 1.22, yuvomi,
        nextcloud-scan-cron, redis 8, postgres 19 ×3, portainer-agent
        3.2.1). Portainer: the server's `-alpine` tags show no 3.x, so
        upgrade agent and server together, checking the server's tag.
        - [ ] Monday 2027-01-04 05:30 UTC: the first scheduled `05` runs
              from `main`, green, table on the summary page.
20. [x] **Patch upgrades from the first `05` report** (branch
        `patch-upgrades`): the in-line (⬆) updates only.
        - Firefly `version-6.7.23` → `version-6.7.25` (2026-12-25 and
          12-29: fixes and security fixes, MFA and the rule engine; no
          breaking changes, migrations or new env). Importer stays
          `version-2.3.12` (current).
        - Kavita `v0.9.2-ls137` → `v0.9.2-ls138` (same Kavita, new
          LinuxServer build), in the module and the chart's own
          `values.yaml`.
        - Not now (↗): Postgres 19 and Redis 8 (each follows its upstream,
          see Phase 4), cert-manager 1.22 (Phase 3), Portainer 3 (agent
          and server together), yuvomi 2.104 (own step),
          nextcloud-scan-cron 1.38 (follows the k3s minor).
        Check: `33` deploy (firefly and kavita pods on the new tags, the
        apps open); a `05` run shows both ✓. Also close, without code:
        `status-tls` renewed (`36` `certificates`, Phase 3) and the
        Firefly auto-import (Phase 0: a file in `import/firefly` imported
        by the next 04:00 run).
        Done 2026-12-30: `33` deploy from the branch: firefly rev 67,
        kavita rev 84, all releases `deployed`, none pending; the Firefly
        "floating image tag" warnings come from strata's image scan
        reading `version-x.y.z` as floating (the unchanged importer gets
        them too). `05`: 20 ✓, 0 ⬆, the same 8 ↗. `36` `certificates`:
        `status-tls` renewed (Phase 3 item closed).
        - [ ] Firefly auto-import: a file dropped in `import/firefly`
              is in Firefly after the next 04:00 run (closes Phase 0's
              "Firefly pins").
21. [x] **The CLIs in the weekly report** (branch `tool-versions`): `05`
        also reads `VERSIONS.env`: strata, Terraform and Helm from their
        GitHub releases (the lookup k3s used, now for any repository; the
        tag's `v` stripped), ansible-core from PyPI (versions with a file
        not yanked; rc and beta have another shape). Not Python (3.13 is a
        minor pin setup-python resolves) nor `HAVEN_VERSION`. 32
        components. Test: strata ↗, Helm 3 not newer than 4, ansible-core
        rc/beta ignored, Python and `HAVEN_VERSION` absent. Tried locally
        on 2026-12-30: strata 2.22.0 (↗), Terraform 1.17.3, Helm 4.3.3,
        ansible-core 2.22.1 (⬆): the Phase 5 to-do list, a next step.
        Check: a `05` run from the branch, 32 rows, no lookup failed.
        Done 2026-12-30: `05` from the branch: `--check` clean, 32
        components, no lookup failed (GitHub API with the run's token,
        PyPI); 20 ✓, 3 ⬆, 9 ↗. The four CLI rows as tried locally.
22. [x] **Tool upgrades from the `05` report** (Phase 5, branch
        `tool-upgrades`), in `VERSIONS.env`, `GETTING_STARTED.md` and
        both tables in `docs/guides/prerequisites.md`:
        - strata 2.21.1 → 2.22.0 (2026-12-29): only `var_files` on a
          Terraform step (passed as `-var-file`); haven uses none.
          `integrations/helm.py` unchanged, so the project-gotchas note on
          `configuration` merging now says "through 2.22.0".
        - Terraform 1.17.2 → 1.17.3 (2026-12-02): dependency bumps, Go.
        - Helm 4.3.2 → 4.3.3 (2026-12-06): security release, 7 GHSAs.
        - ansible-core 2.22.0 → 2.22.1 (2026-11-30): CVE fix in
          `ansible-galaxy collection install`, a `crypt_r` buffer fix.
        Check: CI green (strata 2.22.0); `10 - Infra` plan, no changes;
        `33` deploy (Helm 4.3.3): all `deployed`, none pending; `32` dry
        run (ansible-core 2.22.1): no failure; `05`: the four CLI rows ✓.
        - [x] `strata sln update` with 2.22.0 and commit the regenerated
              skill and `.strata/schemas` (2.22.0 adds `var_files` to the
              workspace schema). Done 2026-12-30: 2.22.0 installed locally
              from public PyPI (`uv pip install --no-config --default-index
              https://pypi.org/simple …`: the configured uv index needs a
              sign-in); changed only the skill's version line and
              `workspace.json`; `validate --strict` and `version update
              prd --check` clean on 2.22.0, 83 tests pass.
        Done 2026-12-31, all from the branch: `10` plan "No changes"
        (runner Terraform 1.17.3; the plan runs in HCP Terraform, whose
        workspace setting picks the version that plans and applies);
        `33` deploy on Helm 4.3.3: 28 releases `deployed`, none pending,
        only the known strata warnings; `32` dry run on ansible-core
        2.22.1: ok=32 changed=1 (apt cache, check mode) failed=0; `05`:
        the four CLI rows ✓, 24 ✓, 0 ⬆, 8 ↗.
        - [ ] Optional: the Ansible warning "Host … is using the
              discovered Python interpreter at /usr/bin/python3.12":
              `interpreter_python` in both `ansible.cfg` (`auto_silent`,
              or `/usr/bin/python3` to fix it).
        - [ ] Optional: check the HCP workspace `haven_deploy_prd`'s
              Terraform version (latest or 1.17.3).
23. [x] **Storage Box snapshots** (Phase 6.1, branch
        `append-only-backups`): the protection that holds whatever the
        Borg keys can do.
        - [x] In the Hetzner Console: an automatic snapshot plan on
              `haven-backup`, daily 06:00 UTC, keep 14. On 2026-12-31.
              (A box keeps at most 10 automatic snapshots: keep 10, step
              31.)
        - [x] Find out: can a snapshot be deleted with sub-account SSH or
              SFTP access? Does the Storage Box honour `command=` in a
              sub-account's `authorized_keys` (docs: "Storage Box: SSH
              keys")? The answers decide 6.1's first two items (step 24,
              or closed as not possible on a Storage Box).
              2026-12-31 (Hetzner docs): snapshots are read-only under
              `/home/.zfs/snapshot`; nothing there can be written or
              deleted, by the main account or sub-accounts; only the
              Console or the API deletes one. `command=` is not
              documented, and the port 23 service is a limited shell with
              fixed commands: not to be relied on. 6.1's first two items
              dropped; the restore in `backup.md` copies the repository
              out of `/home/.zfs/snapshot/<snapshot>/`.
        - [x] Docs: "Storage Box snapshots" in `docs/guides/backup.md`
              (why, the plan, restoring one repository from a snapshot
              with Borg's cache reset); `docs/services/hetzner.md` step 7
              and no more "no API"; the Tier 2 kDrive sync marked not
              implemented (it said ✅, but no rclone job exists).
        - [x] Check: the first automatic snapshot is listed in the
              Console the next morning. 2027-01-02: 2 automatic snapshots
              on `haven-backup`.
24. [x] **Forge kubeconfig `600`** (Phase 6.2, branch `kubeconfig-mode`):
        k3s ran with `--write-kubeconfig-mode=644`, so every local process
        could read `/etc/rancher/k3s/k3s.yaml` (cluster-admin). Only root
        reads it: the workflows `scp` it as root (`33`, `36`), Ansible
        (`remote_user = root`), the backup cron (`user: root`),
        `scripts/lib/forge.sh` on the server.
        - The server flags in one place: `k3s_exec` in
          `deploy/ansible-forge/vars/main.yml` (`server
          --write-kubeconfig-mode=600`), used by both installer calls in
          `forge-init.yml` and by `35` `k3s-upgrade`. A test keeps the flag
          out of the playbooks.
        - `35` `k3s-upgrade` reads the running unit's flags (`systemctl
          show k3s -p ExecStart`) and also reinstalls the same release
          when they differ from `k3s_exec`: that is how a flag change
          reaches Forge. Summary: "(flags: … -> …, reinstalled)" and the
          kubeconfig's mode after the restart.
        - `35` `check` reports the flags and the kubeconfig's mode.
        - Not here: `--secrets-encryption` and `--protect-kernel-defaults`
          (6.2's second item): read the k3s docs first; with `k3s_exec`
          they become a one-line change, best with k3s 1.38.
        Check: `35` `k3s-upgrade` from the branch (same v1.37.4+k3s1,
        flags 644 -> 600, reinstalled; node Ready, pods healthy); `35`
        `check`: flags with `=600`, kubeconfig mode `600`; `33` deploy (the
        root `scp` of the kubeconfig still works).
        - [x] `35` `k3s-upgrade` (2027-01-01, from `8966a57`): "k3s
              v1.37.4+k3s1 -> v1.37.4+k3s1 (flags: server
              --write-kubeconfig-mode=644 -> server
              --write-kubeconfig-mode=600, reinstalled)"; the binary was
              kept (hash matched), kubeconfig mode `0600`, node Ready,
              all pods ready; ok=34 changed=1 failed=0.
        - [x] `35` `check`: flags `server --write-kubeconfig-mode=600`,
              kubeconfig mode `600`, node Ready, pods ready; changed=0.
        - [x] `33` deploy: the root `scp` of the kubeconfig works; strata
              ok (only "terraform not on PATH"), 28 releases deployed,
              none pending.
25. [x] **Vaultwarden `/admin` off the internet** (Phase 6.4, branch
        `vaultwarden-admin`): `/admin` was public, guarded only by
        `ADMIN_TOKEN`, and is needed rarely (signups, SMTP test, a user
        locked out of two-factor).
        - Caddyfile: `respond @vaultwarden_admin 404` for `/admin` and
          below, in the vault block; the request never reaches Vaultwarden.
        - `23` input `enabled_vaultwarden_admin` (off): the play leaves
          the two lines out of the copy on Hearth; the next deploy without
          it closes `/admin` again. The play checks the two lines are in
          the Caddyfile once each.
        - Caddy restarts when the Caddyfile changed: the file is
          bind-mounted on its own, and Ansible replaces it, so `caddy
          reload` could read the old one. The reload stays for the "no
          certificates" case.
        - After the deploy, the play reads `/admin` through Caddy on Hearth
          and fails unless it is 404 (closed) or not 404 (open).
        - Kept: `ADMIN_TOKEN`. Later: Headscale / Tailscale (6.4's third
          item) can serve `/admin` on the private network instead.
        - `docs/services/bitwarden.md`: settings come from
          `vaultwarden.yaml` (every `23` deletes `config.json`, where the
          admin panel saves them); `/admin` is for one-off actions only.
        Check: `23` dry run (Caddyfile diff: the two lines); `23` deploy
        (Caddy restarted, "Vaultwarden /admin: closed (HTTP 404)"; `/`
        and the Bitwarden apps still work); `23` with
        `enabled_vaultwarden_admin` ("open (HTTP 200)", the login page
        in a browser); `23` without it again (closed).
        - [x] `23` deploy (2027-01-01, from `bfd1ddf`): Caddyfile copied
              "closed", Caddy restarted, "Vaultwarden /admin: closed
              (HTTP 404)"; all containers up; ok=62 failed=0. The dry run
              was skipped: this run showed the same change.
        - [x] `23` with `enabled_vaultwarden_admin` (from `02eff6f`):
              "open (HTTP 200)"; the login page showed in a browser.
        - [x] `23` without it: "closed (HTTP 404)"; `/admin` not
              reachable in a browser.
26. [x] **Security headers on Hearth** (Phase 6.5, first item, branch
        `security-headers`): neither Caddy nor Traefik set any.
        - Caddyfile: a `(security_headers)` snippet imported by `auth`,
          `vault` and `portainer`: `Strict-Transport-Security` (one year,
          `includeSubDomains` of each site's own name, no `preload`),
          `X-Content-Type-Options: nosniff`, `Referrer-Policy:
          strict-origin-when-cross-origin`, `X-Frame-Options: SAMEORIGIN`,
          each with `?` (only when the app sends none), and `-Server`.
          Not on the outpost blocks (finance, foundry): Traefik serves
          those apps.
        - `23` reads each site's headers through Caddy on Hearth after the
          restart and fails when one is missing. A test checks the three
          sites import the snippet.
        - Docs: "Security headers" in `docs/guides/hearth.md` (and the
          `enabled_vaultwarden_admin` input in its table, missed in
          step 25).
        - Not here: Traefik (6.5's second item), one app at a time.
        Check: `23` from the branch (the header report: three sites, all
        four headers, no Server); Authentik login, Vaultwarden (web and a
        Bitwarden app), Portainer (UI, Forge environment connected);
        securityheaders.com for the three sites.
        - [x] `23` from the branch (2027-01-01, `2ed0f6b`): the header
              report passed for auth, vault and portainer (all four
              headers, no Server).
        - [x] Authentik login, Vaultwarden (web and a Bitwarden app),
              Portainer (UI, Forge environment connected) and
              securityheaders.com for the three sites: OK.
        - [x] Found on the way, not caused by the headers: Portainer's
              "Login with OAuth" answered "Unauthorized"; Portainer's log
              showed `invalid_client` on the token request (its client
              secret and the Authentik provider's differed). Fixed by
              bringing the two in line with `PORTAINER_SSO_CLIENT_SECRET`
              in Infisical; OAuth login works again.
27. [x] **Security headers on Forge** (Phase 6.5, second item, branch
        `forge-security-headers`): Traefik sets none.
        - One Middleware `kube-system/security-headers`: HSTS (one year,
          `includeSubDomains` of each site's own name, no `preload`) and
          `nosniff`, on the `websecure` entry point through the Traefik
          HelmChartConfig (`ports.websecure.http.middlewares`, chart 42.x):
          every route, no app chart touched. Traefik overwrites what the
          app sends, so not `X-Frame-Options` (Homarr frames other apps;
          Nextcloud, Jellyfin, Foundry set their own) nor `Referrer-Policy`
          (the browser default; Nextcloud's is stricter).
        - `deploy/ansible-forge/tasks/traefik.yml`, shared by `31` and
          `32`: the Middleware first (an entry point middleware that does
          not exist stops every route), then the HelmChartConfig (moved
          out of `forge-init.yml`), then waits for Traefik's rollout.
        - `32` reads HSTS and `nosniff` from the 13 hosts in
          `forge_public_hosts` and fails when one is missing; a test keeps
          the list in step with the ingress hosts.
        - Risk: `nosniff` breaks an app that serves a script or stylesheet
          with the wrong type. Rollback: drop the `middlewares` entry, `32`.
        Check: `32` dry run (the two manifest diffs); `32` (Traefik rolled
        out, 13 hosts with HSTS and nosniff); every app in a browser
        (Immich, Jellyfin, Nextcloud, Homarr with its widgets, Firefly
        with the Authentik sign-in, Foundry, Kavita, Grimoire, Yuvomi,
        FileBrowser, pgAdmin, Gatus); securityheaders.com for two or three.
        - [x] `32` dry run (2027-01-01, `8d671a5`): a new Middleware file;
              the HelmChartConfig diff adds only the `middlewares` entry.
        - [x] `32` (2027-01-01, `8d671a5`): the Middleware existed before
              the HelmChartConfig; Traefik rolled out with the entry point
              middleware; all 13 hosts report HSTS and nosniff.
        - [x] Every app in a browser and securityheaders.com: OK.
28. [x] **Pin GitHub Actions by commit** (Phase 6.8, first item, branch
        `pin-actions`): the runs hold the deploy secrets and the
        repository is public; a tag such as `@v6` can be moved by the
        action's owner.
        - The six third-party actions, at the commit their major tag
          points to today (no upgrade): `actions/checkout` v6.1.0,
          `actions/setup-python` v6.3.0, `actions/upload-artifact` v7.0.2,
          `hashicorp/setup-terraform` v4.0.1, `azure/setup-helm` v5.1.0,
          `raven-actions/actionlint` v2.3.0 (its job is still commented
          out in `ci-build.yml`). Form: `owner/name@<40-hex> # vX.Y.Z`.
        - `.github/dependabot.yml`: `directories: ["/",
          "/.github/actions/*"]`. `"/"` scans only `.github/workflows`, so
          the actions inside `setup-tools` (setup-python, setup-terraform,
          setup-helm) never got an update PR.
        - Test `test_actions_pinned_by_commit`; the rule in
          `docs/guides/workflows.md`.
        Check: CI on the PR (checkout, setup-python); `32` dry run from the
        branch (`setup-tools`: setup-python, setup-terraform, setup-helm);
        after the merge, Dependabot (Insights → Dependency graph →
        Dependabot) lists `/.github/actions/*`.
        - [x] CI on the PR (#91, merged as `50f6d36`): passed.
        - [x] The pinned `setup-tools` actions in a server workflow
              (2027-01-01): setup-python in `35`, setup-terraform in `10`,
              setup-helm in `33` (steps 29 and 30's runs).
        - [ ] Dependabot lists `/.github/actions/*`.
29. [x] **Pin the k3s installer** (Phase 6.8, third item, branch
        `k3s-installer-pin`): `31` and `35` ran `curl get.k3s.io | sh`,
        the newest installer from k3s's main branch whatever the release,
        straight into a root shell.
        - `deploy/ansible-forge/tasks/k3s-install.yml`, shared by the
          install and the Traefik catch-up in `forge-init.yml` and by
          `k3s-upgrade` in `forge-maintenance.yml`: downloads `install.sh`
          from `raw.githubusercontent.com/k3s-io/k3s/<k3s_version>/` to
          `/usr/local/lib/haven/k3s-install-<version>.sh` (0700) and runs
          that file with the same `INSTALL_K3S_VERSION` and
          `INSTALL_K3S_EXEC`. Installer and binary come from one release;
          the installer checks the binary's sha256.
        - `k3s-upgrade` downloads on every run, also with nothing to do,
          so each run proves the URL; it installs only when the release or
          the flags differ, as before.
        - Test `test_k3s_installer_pinned_to_the_release`.
        Check: `35` `k3s-upgrade` from the branch (v1.37.4+k3s1 is still
        the newest 1.37 patch: the installer downloaded, "already running:
        nothing to do"); `35` `check` (node Ready). The install itself runs
        at the next k3s bump or a rebuild.
        - [x] `35` `k3s-upgrade` from the branch (2027-01-01, `81e6fbf`):
              installer downloaded from the tag, "already running: nothing
              to do", node Ready, all pods ready; ok=32 changed=2 failed=0.
        - [ ] The installer run itself: the next k3s bump (`35`
              `k3s-upgrade`) or a rebuild (`31`).
30. [x] **Drop outbound FTP and keyserver** (Phase 6.9, first item, branch
        `firewall`): both firewalls allowed out `20/21` (FTP) and `11371`
        (GPG keyserver); nothing in the repository uses them (apt, Docker
        and Helm use 80/443; no `keyserver`, `recv-keys`, `hkp://` or
        `ftp://`).
        - `config/hearth/firewall.yaml`, `config/forge/firewall.yaml`: the
          two rules removed, a comment says why.
        Check: `10` dry run (only the two `hcloud_firewall` resources,
        updated in place, two rules fewer each; no server replaced); `10`;
        the rules in the Hetzner Console; `25` and `35` `check` (apt reads
        its lists, containers and node fine); a `23` or `33` dry run
        (images and charts over 443; also step 28's setup-terraform and
        setup-helm).
        - [x] `10` dry run and `10` (2027-01-01, `9212aaf`): `0 to add, 2
              to change, 0 to destroy`, both firewalls in place, the FTP
              and keyserver rules removed; applied. The Hetzner Console
              shows both without them.
        - [x] `25` and `35` `check`: apt reads its lists, 0 pending; six
              containers healthy on Hearth; Forge node Ready, pods ready,
              Storage Box shares mounted.
        - [x] `33` dry run: validate and build OK (the first try hit a
              ghcr.io `429` on the Immich chart, on the runner; the rerun
              passed).

31. [ ] **Snapshots on `haven-data`** (Phase 6.1, T2, decision 1, branch
        `backups`):
        - [x] In the Hetzner Console (you): on `haven-data`, an automatic
              plan, daily 06:00 UTC, keep 10; the snapshot directory (ZFS)
              left hidden. On `haven-backup`, keep 14 changed to 10 if the
              Console took 14. Both set 2027-01-02.
        - [x] Docs: `backup.md` "Storage Box snapshots" covers both boxes
              (keep 10, the 10-snapshot limit, the hidden directory,
              restoring photos or documents through the main account);
              the "Tier 2 kDrive sync" claims for `haven-data` corrected;
              `hetzner.md` step 7 for both boxes.
        Check: the first `haven-data` snapshot in the Console; `35`
        `check` (both shares mounted); no `.zfs` in
        `/mnt/haven-data-media` or `/mnt/haven-data-docs`; one photo read
        back from a snapshot with the main account.
32. [x] **Monthly `borg check --verify-data`** (Phase 6.1, T4, decision 6,
        branch `backups`):
        - [x] Healthchecks.io (you): two checks, simple schedule, period 30
              days, grace 7 days; their ping URLs in Infisical as
              `HEALTHCHECK_PING_BORG_CHECK_HEARTH` / `_FORGE` (2027-01-02).
        - [x] `templates/borg-check.sh.j2` on both servers: `borg check
              --verify-data --show-rc --lock-wait 600`, never `--repair`;
              `/start`, success or `/fail` to its own check; log
              `/var/log/haven-borg-check.log` / `-forge.log`. Root's cron:
              days 1–7 at 04:00 (Hearth) / 04:30 (Forge) Europe/Brussels,
              `--if-sunday` (cron ORs day-of-month with day-of-week).
              `22` / `32` pass `healthcheck_ping_url_borg_check` (masked);
              `prd.yaml` declares the two secrets.
        - [x] `check-repo` in `25` and `35`
              (`scripts/<server>/maintenance/check-repo.sh`, `check_report`
              and `check_run` in `scripts/lib/common.sh`): root's cron entry,
              the last check, the check now; refuses while a backup or a
              check runs. `backup-log` and `backup` add the last check's
              result.
        - [x] Tests: `check-repo` on both servers (runs, fails, refuses,
              not installed), the last check in `backup-log`;
              `test_borg_check_monthly_on_both_servers`.
        - [x] Docs: `backup.md` "Repository check (monthly)", Monitoring
              and Secrets tables; `workflows.md` `25` / `35`; `setup.md`.
        - [x] Check: `22` config (ok=47 changed=6 failed=0; the three
              check tasks changed; the Authentik blueprint also changed and
              restarted `authentik-worker`, not from this change) and `32`
              config (ok=45 changed=4 failed=0), 2027-01-02.
        - [x] Check: `25` `check-repo` (cron line `0 4 1-7 * *`, passed in
              13 s, rc 0) and `35` `check-repo` (`30 4 1-7 * *`, passed in
              81 s, rc 0); both checks in Healthchecks.io green. No ping URL
              or Storage Box name in the logs.
33. [x] **Quarterly restore test** (Phase 6.1, T5, decision 7, branch
        `backups`):
        - [x] `restore-test` in `24` and `34`
              (`scripts/<server>/restore/restore-test.sh`; `rt_*` in
              `common.sh`, `hearth_test_*` in `hearth.sh`,
              `forge_test_*` / `forge_rt_pod_spec` in `forge.sh`): the
              newest archive into throwaway copies, checked; nothing live
              stopped or changed; every container, pod and extracted file
              removed on exit, also after a failure. No `confirm`.
              - Hearth: config and key files in the archive; Vaultwarden
                `integrity_check`, users, items; Authentik's dump streamed
                into `haven-restore-test-authentik` (live image, no
                network, no volume): 2 ERROR lines, users.
              - Forge: per database a pod `restore-test-<db>` (the live
                Postgres pod template, new labels, `emptyDir` for the
                volume), the dump streamed in: 2 ERROR lines, tables, key
                rows; `state.db` `integrity_check`; every PVC tar through
                `tar t`.
              - Restored counts next to the live ones; a failed check
                fails the run.
        - [x] Schedule from `main`: `24` `0 6 2 1,4,7,10 *`, `34`
              `30 6 2 1,4,7,10 *` (after the backups and the 06:00 UTC
              snapshot; the 2nd, never a first-Sunday check's day 1);
              `scheduled_action: restore-test`; `ACTION` falls back to
              `restore-test` on a schedule.
        - [x] Tests: Hearth and Forge `restore-test` (passes; fails on a
              damaged copy, an unexpected load, a missing file or dump, a
              broken tar; cleans up; changes nothing live), the Forge pod
              copy (no PVC left, image and args kept); the schedule test
              allows `24` / `34` with `restore-test`. Stand-ins: `docker`
              `psql -tAc` (`FAKE_PSQL_COUNT`) and `FAKE_PSQL_IN`, `sqlite3`
              `integrity_check` (`FAKE_SQLITE_INTEGRITY`).
        - [x] Docs: `backup.md` "Restore Testing Schedule" (quarterly
              `restore-test`; the yearly full drill), `workflows.md` `24` /
              `34` and the branch guard.
        - [x] Check: `24` `restore-test` (2027-01-02, archive
              `hearth-2027-01-02T01:00`): files present; Vaultwarden
              integrity ok, 3 users, 354 items; Authentik 2 ERROR lines, 8
              users; all as live. Passed.
        - [x] Fix after the first `34` run: Firefly restored with 81
              tables and 0 transactions and failed; live Firefly is empty
              too (no import yet, step 20). Key rows may be 0 only when live
              is 0 ("empty, as live"); a FAILED line shows the live count.
        - [x] Check: `34` `restore-test` again (908aa9f, archive
              `forge-2027-01-02T01:30`): Immich 89 tables, 1808 assets;
              Nextcloud 147 tables, 5309 file-cache rows; Firefly 81
              tables, 0 transactions (live 0: empty, as live); state.db
              integrity ok, 2207 rows; 13 PVC tars ok; all as live.
              Passed, nothing live changed.
34. [ ] **Off-site provider and buckets** (Phase 6.1, T3, decisions 2, 3, 8,
        branch `backups`):
        - [x] Sizes (2027-01-02): `haven-backup` 6.64 GB, `haven-data`
              55.64 GB.
        - [x] Infomaniak's docs read (2027-01-02): Object Lock COMPLIANCE
              with default retention, no key limits, no documented
              non-current-version rule; decision 3 adapted (one project
              per server).
        - [x] Repo: `prd.yaml` declares `INFOMANIAK_S3_HEARTH_ACCESS_KEY` /
              `_SECRET_KEY`, `INFOMANIAK_S3_FORGE_ACCESS_KEY` /
              `_SECRET_KEY`, `RCLONE_CRYPT_PASSWORD` and `RCLONE_CRYPT_SALT`
              (both `generate`); `docs/services/infomaniak.md` "Object
              Storage (backups)": the setup, why, the bucket commands, the
              lock check.
        - [ ] You, in the Manager: Public Cloud projects `haven-hearth` and
              `haven-forge` (default quota); an S3 key per project into
              Infisical (and Bitwarden).
        - [ ] You: `strata values set --generate` for the crypt password
              and salt; both copied into Vaultwarden.
        - [ ] You, with the AWS CLI: the three buckets with Object Lock and
              the COMPLIANCE 30-day default (`infomaniak.md`, step 4); each
              shows COMPLIANCE, 30 days, versioning Enabled.
        - [ ] You: the Manager's per-bucket version setting, if any: 35
              days (otherwise step 35 cleans up).
        Check: the lock test in `infomaniak.md` (an overwritten version
        cannot be deleted: `AccessDenied`; its retention COMPLIANCE, 30
        days ahead).
35. [ ] **Borg repositories off-site** (Phase 6.1, T1/T3, decision 4): after
        `borg compact`, each server `rclone sync`s its repository folder
        (read from the Storage Box over SFTP, port 23, with its Borg key)
        to its bucket (`haven-hearth-borg`, `haven-forge-borg`; a
        `backup-offsite` part of the nightly script, its own
        Healthchecks.io ping, WARNING in the backup log on failure), then
        deletes versions older than 35 days unless the Manager does
        (decision 3).
        `25` / `35` `backup-log` show its last runs.
        Check: `25` and `35` `backup` (the sync runs, the bucket holds the
        repository); `borg list` of a copy fetched back from the bucket.
36. [ ] **`haven-data` off-site** (Phase 6.1, T2/T3, decisions 4, 5): Forge
        syncs both shares through an rclone `crypt` remote into
        `haven-forge-data`, nightly after
        its Borg run; the first upload as its own run with `--bwlimit`.
        Check: the first upload finished (sizes match); a night's sync
        small; one photo and one document fetched back and decrypted.
37. [ ] **Restore drill from off-site** (Phase 6.1, T3): on a scratch
        machine, with only Infisical and the provider: fetch the Hearth
        repository as of a given day, `borg list`, extract Vaultwarden's
        database and check it; fetch a folder of photos and decrypt it.
        Docs: `backup.md` Tier 2 rewritten (provider, Object Lock, the
        restore), the kDrive text removed; Option 3 (full disaster
        recovery) from off-site.
        Check: the drill's notes in `backup.md`.
38. [ ] **Firefly import you can run and check** (branch
        `firefly-import`; closes step 20's open item): the 04:00 CronJob
        `firefly-importer-auto-import` imported whatever was in
        `import/firefly`, with no way to run it by hand or to see that it
        ran, and read the same statements again every night.
        - The CronJob runs `files/auto-import.sh` (chart ConfigMap): the
          importer, then, when it exits 0, each imported statement and its
          `.json` moved to `import/firefly-done/<time>/` with the output
          as `import.log` (a second hostPath, beside the import folder);
          on a failure nothing moves and the output goes to
          `failed-<time>/`. `backoffLimit: 0`, `restartPolicy: Never`: a
          retry after a partial import only adds duplicates.
        - Healthchecks "Firefly import" (`HEALTHCHECK_PING_FIREFLY_IMPORT`,
          simple, period 1 day, grace 6 hours): `/start`, then the exit
          code, through `php` (no curl in the image). The URL in a Secret
          for the CronJob only.
        - `36` `firefly-import`: counts the statements with and without a
          `.json`, starts a job from the CronJob without the ping, waits
          up to 15 minutes, deletes it. Counts only in the summary (file
          names can hold account numbers, the output amounts; the logs
          are public); the full output to
          `/var/log/haven-firefly-import.log` on Forge (0600).
        - Tests: the operation (done, failed, not finished, no folder; no
          file name or importer line in the output; the job without the
          ping) and the wrapper (moves what it imported, nothing on a
          failure, pings, no ping without a URL).
        - Docs: `firefly.md` "Bank imports", `setup.md`, `workflows.md`,
          the chart's description (no more `latest`/`latest-cli`).
        Check: the Healthchecks check and the secret in Infisical; `33`
        deploy from the branch; `36` `firefly-import` on the empty folder
        (0 statements, exit 0, the job deleted); one bank's `.json` from the
        web UI and a statement: `36` `firefly-import` imports it and moves
        both to `firefly-done/`; a second run: nothing to import; the next
        04:00 run turns the check green.

---

## Phase 8 — kDrive in Nextcloud

**Blocked:** kDrive WebDAV is not in the current kSuite plan (`403` on every
path, 2026-09-30; plan unchanged 2027-01-01). Also wanted once it is: kDrive
as a third FileBrowser source (an `rclone mount` on Forge like the Storage
Box shares, one account, admins only, no indexing, not in Borg).

Goal: reach kDrive through `docs.huybrechts.xyz` when Infomaniak itself is
not reachable from the network you are on. Nextcloud gets a **kDrive**
folder (External Storage, WebDAV backend) next to Haven, Media and Books.
The browser only talks to Nextcloud; Forge talks to Infomaniak. No new
hostname, no Traefik or Authentik changes.

Decisions:

- **Per-user credentials** (`password::userprovided`). One mount for all,
  but each person enters their own Infomaniak address and an app password
  once, in Nextcloud → Personal settings → External storage, and sees only
  their own kDrive (private folders included). Not one shared login: that
  would show everyone what that account can see.
- **WebDAV URL in Infisical** as `KDRIVE_WEBDAV_URL`
  (`https://<kdrive-id>.connect.kdrive.infomaniak.com`), separate from
  `YUVOMI_WEBDAV_URL`: kDrive is not Yuvomi's.
- **Never scan it.** The mount gets `filesystem_check_changes = 0` and no
  `files:scan` may walk it: a scan of every user's kDrive (3 TB+) over
  WebDAV, every 15 minutes, is too heavy. Changes made in kDrive show when
  you open the folder.

Steps:

- [ ] **Confirm the WebDAV URL** with an app password (e.g. from Windows
      Explorer or `curl -u … -X PROPFIND`). Yuvomi lists it as still open
      (`config/environments/prd.yaml`, `docs/services/yuvomi.md`).
- [ ] **Secret.** Add `KDRIVE_WEBDAV_URL` to `config/environments/prd.yaml`
      (Infisical, no `generate:`), enter the value in Infisical.
- [ ] **Scans off kDrive first** (before the mount exists):
      - `nextcloud-scan-cron` (`services/forge/nextcloud-scan-cron/templates/cronjob.yaml`):
        replace `files:scan --all` with scans of the three local mounts only
        (`--path` on one user; local mounts share one storage, so one user's
        scan updates them for everyone).
      - `36 - Forge - Operations`, `nextcloud-files-scan`: the same change.
- [ ] **Mount.** In `deploy-forge-deploy.yml`, "Configure Nextcloud
      External Storage shortcuts" step, and in the post-installation hook in
      `config/forge/modules/nextcloud.yaml`: read `KDRIVE_WEBDAV_URL` with
      `strata values get`; if no `/kDrive` mount exists,
      `occ files_external:create kDrive dav password::userprovided -c host=<id>.connect.kdrive.infomaniak.com -c root=/ -c secure=true`,
      then `occ files_external:option <id> filesystem_check_changes 0` and
      `occ files_external:applicable <id> --add-group=…`. Existing mount:
      check `host` and correct it, like `datadir` for the local mounts.
- [ ] **Groups.** Decide which groups get the folder: `admins`, `parents`,
      `members`, or only the first two.
- [ ] **Deploy and test.** Enter your own credentials, browse, upload a file
      and see it in the kDrive app; delete it again. Check that the next
      scan cron run does not touch `/kDrive`.
- [ ] **Docs.** "kDrive" section in `docs/services/nextcloud.md`: what it is
      for, the one-time personal setup (create an Infomaniak app password),
      and the limits: no Office editing (Collabora is off), slower than
      kDrive directly, no help when Infomaniak itself is down.

---

## Keep it current

- Weekly: read Monday's `05 - Versions - Check` report (its summary page).
- Weekly: read Monday's scheduled `25` and `35` `check` (its summary page);
  run `upgrade-reboot` when a reboot is pending or security updates wait.
- Quarterly: refresh `config/versions-latest.yaml` (latest version and the
  upgrade notes per component), then pick the next steps from this file.
- Firefly removes old `version-x.y.z` tags after about 6 months: bump its pins
  at least that often.
