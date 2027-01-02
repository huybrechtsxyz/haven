# Haven Backup Strategy

> Two-tier backup architecture for Haven's infrastructure and app data: on-premises BorgBackup + remote sync to Infomaniak kDrive.

[← Back to Guide](./index.md)

---

## Overview

Haven employs a **two-tier backup strategy** to protect infrastructure and app data against loss:

- **Tier 1 (Local):** Daily encrypted BorgBackup of Hearth VPS (Authentik, Vaultwarden, system config, and the kSuite email/calendar/contacts mirror) and Forge VPS (Postgres dumps, k3s datastore, app config PVCs) to the `haven-backup` Storage Box.
- **Tier 2 (Offsite):** Daily encrypted sync of both Storage Boxes to Infomaniak kDrive at ~03:00 UTC, providing geographic redundancy and offline copy for disaster recovery.

This strategy ensures:
- **Confidentiality:** Borg repositories encrypted at rest
- **Durability:** Three independent copies (Hearth/Forge SSD during the run, Storage Box, kDrive)
- **Recoverability:** Borg has full versioning; rclone maintains file-level history on kDrive (30-day version history)
- **Monitoring:** Dead-man's switch via Healthchecks.io confirms daily completion

> **kSuite (email/calendar/contacts) backup is implemented** — see [kSuite backup](#ksuite-backup-email--calendarcontacts) below. **kDrive file-level backup (photos/documents) is a separate, not-yet-decided item** — Storage Box capacity/cost for that is being looked at later.

---

## Tier 1 — Local Backups

### BorgBackup (Hearth + Forge)

**Scope:** Authentik DB (dump) + media, Vaultwarden DB (online copy) + attachments and keys, Hearth system config (`/opt/haven/etc`), plus k3s cluster config and datastore snapshot

**Schedule:** 
- Hearth backup: Daily at 02:00 Europe/Brussels (cron on Hearth; cron uses the server's time zone, not UTC)
- Forge backup: Daily at 02:30 Europe/Brussels (cron on Forge, staggered after Hearth)

**Retention:**
- Keep 7 daily archives
- Keep 4 weekly archives
- Keep 6 monthly archives

**Encryption:**
- Passphrase source of truth: **Infisical Cloud** (`BORG_PASSPHRASE_HEARTH`/`_FORGE`) — a human-readable copy is also kept in Vaultwarden for convenience, but Infisical is what a real restore actually reads from (see [Backup Recovery](#backup-recovery)'s note on why)
- Algorithm: `repokey-blake2` (Borg's default, requires passphrase for restore)
- SSH transport: ed25519 key, Borg RSH config in backup script

**Files backed up:**

| VPS    | Paths                                    | Notes                                                                                                                                                                                                                                |
| ------ | ---------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Hearth | `/opt/haven/var/backup/hearth/`          | `authentik-postgres.sql` (`pg_dumpall` of the Authentik database, via `docker exec`) and `vaultwarden-db.sqlite3` (online `sqlite3 .backup` of Vaultwarden's database) — consistent, unlike a raw copy of a live database. If a dump fails, the log says WARNING and that night's archive keeps the raw files instead |
| Hearth | `/opt/haven/var/data/authentik`          | Authentik media; **not** the raw `postgresql/` data directory (the dump above replaces it)                                                                                                                                         |
| Hearth | `/opt/haven/var/data/vaultwarden`        | Vaultwarden attachments, sends, RSA keys, `config.json`; **not** `db.sqlite3*` (the copy above replaces it)                                                                                                                         |
| Hearth | `/opt/haven/etc`                         | Caddyfile, docker-compose.yml, .env files                                                                                                                                                                                            |
| Forge  | `/etc/rancher/k3s/`                      | k3s cluster configuration                                                                                                                                                                                                            |
| Forge  | `/opt/haven/var/backup/forge/datastore/` | Online `sqlite3 .backup` of k3s's SQLite/kine datastore (`state.db`) plus the node `token` and `tls/` CA material. **Not** `k3s etcd-snapshot` — this cluster runs without `--cluster-init`, so it is SQLite-backed, not etcd-backed |
| Forge  | `/opt/haven/var/backup/forge/postgres/`  | `pg_dumpall` logical dumps of `immich-postgres` + `nextcloud-postgres` + `firefly-postgres`, taken via `kubectl exec` — safe/consistent, unlike a raw file copy of a live DB's data directory                                        |
| Forge  | `/opt/haven/var/backup/forge/pvc/`       | Tarred `local-path` PVC directories for every **non-database** app volume (Jellyfin config, Kavita config, Gatus history, ...) — discovered dynamically via `kubectl get pv`                                                         |

> The Hearth and Forge staging directories are recreated at 0700 on each run and deleted again once the borg archive is written, so plaintext database dumps and cluster CA material never persist on the node between runs.

> **Note:** Immich's photo library and Nextcloud/Kavita/Jellyfin's shared documents tree live on the `haven-data` Storage Box (SMB-mounted `hostPath`, not a `local-path` PV) — that box's history is its own [snapshots](#storage-box-snapshots-the-history-a-server-cannot-delete) (a copy outside Hetzner is not built yet: Tier 2), not this Borg archive. Only genuinely node-local state (databases, app config/settings) needs the PVC tar/dump step above.

**Status:** ✅ Implemented — runs daily, monitored via Healthchecks.io ping

**Restore procedure:** See [Backup Recovery](#backup-recovery) below.

### Storage Box snapshots (the history a server cannot delete)

Both boxes have an automatic snapshot plan: `haven-backup` (the Borg
repositories) and `haven-data` (the photos and documents Forge mounts
read-write, where an app, an intruder on Forge or a FileBrowser click can
delete or overwrite files).

Each server's Borg key has full access to its own repository: the nightly
script runs `borg prune` and `borg compact` itself, so whoever controls Hearth
or Forge can also delete that server's backup history. Borg's append-only mode
does not close this on its own: "append-only mode is not respected by tools
other than Borg. `rm` still works on the repository" (Borg 1.4 docs, *Append-only
mode*), and a key that reaches the Storage Box over SFTP can remove the files.

Storage Box snapshots are taken and deleted from the Hetzner Console (or its
API), outside the servers' reach. They cover the whole `haven-backup` box, so
every sub-account's folder with its Borg repository. On the box they are
read-only under `/home/.zfs/snapshot` (SSH, port 23): the main account and
sub-accounts can read them, but nothing there can be written or deleted.

A Borg key limited to append-only is not used: the Storage Box's port 23
service is a limited shell with a fixed set of commands, and Hetzner does not
document that it honours `command="borg serve --append-only"` in
`authorized_keys`. Borg's repository-level `append_only` setting lives in the
repository's own `config` file, which the same key can change over SFTP.

- **Plan, on each box:** Hetzner Console → Storage Boxes → the box →
  Snapshots → automatic snapshot plan: daily at 06:00 UTC (after Hearth's 01:00
  and Forge's 01:30 UTC runs), keep 10. A box holds at most 10 automatic
  snapshots (and 10 manual ones), so about a week and a half of history; the
  Borg archives keep the longer history of the servers' state. Snapshots count
  towards the box's space.
- **Keep `haven-data`'s snapshot directory hidden** (the box's "show snapshot
  directory" / ZFS setting off). Forge mounts each sub-account's folder; a
  visible `.zfs` in those mounts would show in FileBrowser and could be indexed
  by Immich or Nextcloud as extra copies of the library.
- **Restore photos or documents from a `haven-data` snapshot** (files deleted
  or overwritten):
  1. Pick the last snapshot from before the damage (Console → `haven-data` →
     Snapshots).
  2. Turn on SSH for the box's main account for the restore only, and copy the
     files or folder out of `/home/.zfs/snapshot/<snapshot>/<sub-account
     folder>/` back into the live folder (`sftp` or `rsync` over port 23).
     Turn SSH off again.
  3. Let the app see them: Immich rescans its library, Nextcloud
     `occ files:scan`, Kavita and Jellyfin scan on their schedule.
  Rolling back the whole box in the Console also throws away everything newer
  than the snapshot: only when the whole library is lost.
- **Restore a repository from a snapshot** (a server was compromised and its
  repository damaged or deleted):
  1. Stop the nightly cron on that server (or keep the server off) so it cannot
     write again.
  2. Pick the last snapshot from before the compromise. Prefer copying that
     repository folder out of `/home/.zfs/snapshot/<snapshot>/` (for example
     with `rsync` or `scp` over port 23, from the main account) over rolling
     back the whole box in the Console, which also rolls back the other
     server's repository.
  3. On the machine that will read the repository, clear Borg's cache for it
     (`borg delete --cache-only <repo>`) and remove
     `~/.config/borg/security/<repo id>/manifest-timestamp`: the cache and the
     manifest timestamp describe a newer state than the snapshot (Borg 1.4 docs,
     *After the rollback*).
  4. `borg check` the repository, then restore as in
     [Backup Recovery](#backup-recovery).
- **What snapshots do not cover:** the loss of the Storage Box or of the Hetzner
  account itself, or damage older than the last snapshot. That needs a second
  copy outside Hetzner (Tier 2, not implemented yet; Plan B steps 34–37).

### Repository check (monthly)

A repository can be damaged without any backup failing: a bad segment on the
Storage Box is only found when something reads it, which is normally a
restore. Once a month each server reads its whole repository back.

- **What:** `/opt/haven/scripts/borg-check.sh` (from
  `templates/borg-check.sh.j2`, installed by `22` / `32` config with
  `configure_borg`) runs `borg check --verify-data`: the repository's
  segments, every archive's metadata, and every data chunk fetched, decrypted
  and its hash checked. With the server's own passphrase file and repository,
  as the nightly backup. It waits up to 10 minutes for the repository lock
  (`--lock-wait 600`) if a backup still holds it.
- **When:** root's cron, on the first Sunday of the month: Hearth at 04:00,
  Forge at 04:30 Europe/Brussels (after the nightly backups, before the
  06:00 UTC box snapshot). The cron line runs on days 1–7
  (`borg-check.sh --if-sunday`) and the script does nothing unless it is
  Sunday: cron would run a line with both a day of the month and a day of
  the week on either. Log: `/var/log/haven-borg-check.log` (Hearth),
  `/var/log/haven-borg-check-forge.log` (Forge).
- **Now:** `25` / `35` `check-repo` shows root's cron entry and the last
  check, runs the script and fails when the check fails. It refuses while a
  backup or a check runs. `backup-log` and `backup` show the last check's
  result as a summary line.
- **Monitoring:** its own Healthchecks.io check per server
  (`HEALTHCHECK_PING_BORG_CHECK_HEARTH`, `HEALTHCHECK_PING_BORG_CHECK_FORGE`):
  `/start`, then success or `/fail`. Simple schedule, period 30 days, grace
  7 days (a first Sunday is 28 or 35 days after the last one).
- **A failed check:** never repaired automatically. Read the server's log,
  then:
  1. Run `check-repo` again: a network error while reading also fails it.
  2. If Borg names damaged segments or archives: the nightly backups keep
     writing new archives, but the history may be damaged. Copy the
     repository out of the last box snapshot before the damage (see above)
     and check that copy; `borg check --repair` only on a copy first, and
     only after reading Borg's docs on it (it can drop damaged archives).

---

## Tier 2 — Offsite Sync to kDrive

**Scope:** Both Storage Box directories (`haven-backup` + `haven-data`)

**Schedule:** Daily at 03:00 UTC (rclone cron on Hearth)

**Tools:** `rclone` with Infomaniak kDrive remote backend

**Retention:** kDrive's native 30-day version history applies to all synced files

**Encryption:** Files encrypted at rest on kDrive (Infomaniak's standard); rclone can optionally add a second layer via `--crypt` (not yet implemented)

**Configuration:**

```bash
rclone config show # verify kDrive remote is configured
rclone sync --verbose \
  /mnt/haven-backup \
  kdrive:haven-backup \
  --exclude-if-modified-before 2006-01-02

rclone sync --verbose \
  /mnt/haven-data \
  kdrive:haven-data \
  --exclude-if-modified-before 2006-01-02
```

**Monitoring:** Healthchecks.io dead-man's switch — must complete within 6 hours or alert fires

**Status:** ❌ Not implemented: the design above was never built (no rclone
job exists in the playbooks or scripts; see [Monitoring & Alerts](#monitoring--alerts)
and [Limits & Known Issues](#limits--known-issues)). Until it is, the only copy
is on Hetzner; Storage Box snapshots (on both boxes) protect it against a
compromised server or deleted files, not against losing the box or the account.

---

## Backup Recovery

### Option 1: Restore from Borg (Hearth/Forge system state)

**When to use:** Hearth VPS hardware failure, accidental config deletion, or rollback to a known-good state

**Prerequisites:** Borg passphrase (`BORG_PASSPHRASE_HEARTH` in **Infisical Cloud** — the copy in Vaultwarden is a human-readable convenience mirror, not the source of truth) + SSH key to Storage Box + Borg CLI

> **Why Infisical, not Vaultwarden:** Vaultwarden itself runs *on Hearth* — if Hearth is gone, so is Vaultwarden, and you'd need the passphrase to restore Vaultwarden in the first place (a circular dependency). Infisical Cloud is an independent SaaS with no such dependency, which is why it's the real source of truth for this value.

**Steps:**

1. **List available archives:**
   ```bash
   export BORG_REPO="uXXXXXX-sub1@uXXXXXX.your-storagebox.de:./hearth"
   export BORG_RSH="ssh -i ~/.ssh/haven_ed25519 -p 23"
   export BORG_PASSPHRASE="<strata values get haven_deploy_prd BORG_PASSPHRASE_HEARTH --format raw>"

   borg list $BORG_REPO
   ```

2. **Extract a specific archive:**
   ```bash
   borg extract $BORG_REPO::hearth-2026-09-01T02:00
   ```

3. **Restore to the VPS.** `24 - Hearth - Restore` does this on Hearth, one action per script in [`scripts/hearth/restore/`](../../scripts/hearth/restore/), each with confirm = the action name:
   - `restore-database` `authentik` or `vaultwarden`: only that database, with only its services stopped (a deleted Vaultwarden item no longer rolls back Authentik);
   - `restore-volume` `etc`, `authentik-media`, `vaultwarden-data` (keeps the live database) or `ksuite`;
   - `restore-all`: every folder, then both databases;
   - `restore-rollback` puts back what the newest restore replaced, kept under `/opt/haven/var/restore/<time>/before`; `restore-cleanup` deletes those copies once the restore is checked. `list-archives` shows the archives and the kept copies.

   By hand: stop the stack first, then copy extracted files back to `/opt/haven/etc`, `/opt/haven/var/data`, etc. Archives from 2026-12-28 on hold the databases as dumps in `opt/haven/var/backup/hearth/` instead of as live files:
   ```bash
   # Vaultwarden: put the online copy back as its database (Vaultwarden stopped)
   docker compose stop vaultwarden
   rm -f /opt/haven/var/data/vaultwarden/db.sqlite3-wal /opt/haven/var/data/vaultwarden/db.sqlite3-shm
   install -m 0600 opt/haven/var/backup/hearth/vaultwarden-db.sqlite3 /opt/haven/var/data/vaultwarden/db.sqlite3
   # (chown it to the owner of the other files in that folder)

   # Authentik: start an empty database, load the dump, then the rest
   docker compose up -d authentik-db
   docker exec -i haven-authentik-db-1 psql -U authentik -d postgres < opt/haven/var/backup/hearth/authentik-postgres.sql
   docker compose up -d
   ```
   The `pg_dumpall` output recreates the role and the `authentik` database; on a fresh container both already exist, so "already exists" errors for those two lines are expected. To load into an existing database instead, drop it first (`dropdb -U authentik authentik` while the server and worker are stopped). Older archives hold the raw `postgresql/` folder and `db.sqlite3`: copy them back with the containers stopped, then `docker compose up -d`.

**Restore testing:** Monthly restore to a temporary VM (see [Risk & Mitigation](../design.md#risk--mitigation))

### Option 1b: Restore Forge Postgres Databases / App Config (Immich, Nextcloud, Firefly III, Jellyfin, Kavita, Gatus)

**When to use:** Corrupted Postgres data, or accidental deletion of a `local-path` PVC (Jellyfin/Kavita config, Gatus history), on an *existing, still-running* Forge cluster.

> For a **totally destroyed** Forge (VPS gone, cluster gone), don't start here — go to [Option 3](#option-3-full-disaster-recovery-all-tiers). Restoring these dumps only makes sense once `strata deploy run haven_deploy_prd --stage applications_forge` has recreated the namespaces/pods/PVCs to restore *into*.

**Prerequisites:** Borg passphrase (`BORG_PASSPHRASE_FORGE` in **Infisical Cloud**) + SSH key to Storage Box + Borg CLI + `kubectl` access to the (running) cluster

**Steps:**

1. **Extract the Forge archive:**
   ```bash
   export BORG_REPO="uXXXXXX-sub2@uXXXXXX.your-storagebox.de:./forge"
   export BORG_RSH="ssh -i ~/.ssh/haven_ed25519 -p 23"
   export BORG_PASSPHRASE="<strata values get haven_deploy_prd BORG_PASSPHRASE_FORGE --format raw>"

   borg list $BORG_REPO
   borg extract $BORG_REPO::forge-2026-09-01T02:30
   ```

2. **Restore on Forge.** `34 - Forge - Restore` does this on Forge, one action per script in [`scripts/forge/restore/`](../../scripts/forge/restore/), each with confirm = the action name:
   - `restore-database` `immich`, `nextcloud` or `firefly`: the apps that use it are scaled down, its Postgres starts on an empty folder and the dump is loaded into it (streamed from Borg, never written to disk); photos, documents and app volumes stay;
   - `restore-volume` `<namespace>/<pvc>` (e.g. `system/gatus`, `media/jellyfin-config`): the workloads that mount it are scaled down and the archive's folder replaces the live one (not untarred over it);
   - `restore-all`: every volume whose PVC exists, then every database (after Option 3's redeploy);
   - `restore-rollback` puts back what the newest restore replaced, kept under `/opt/haven/var/restore/<time>/before`, and scales the same workloads down and up again; `restore-cleanup` deletes those copies once the restore is checked. `list-archives` shows the archives, the databases and volumes the latest holds, and the kept copies.

3. **By hand**, the same steps. A database: scale its apps and its Postgres to 0, move the Postgres PVC folder aside and create an empty one (same owner and mode), scale the Postgres to 1, wait for `PostgreSQL init process complete` in its log, then load the dump into the empty database (two `already exists` errors, for the role and the database, are expected):
   ```bash
   kubectl exec -i -n finance deploy/firefly-postgres -- \
     psql -U firefly -d postgres < opt/haven/var/backup/forge/postgres/firefly-postgres.sql
   ```
   (`immich`: namespace `immich`, `deploy/immich-postgres`, user `immich`; `nextcloud`: namespace `documents`, `deploy/nextcloud-postgres`, user `nextcloud`.) Loading into the running database instead mixes old and restored data. A volume: scale the workloads that mount it to 0, unpack the tar into a new folder, swap it with the PV's folder (`kubectl get pv -o json`, `.spec.hostPath.path` or `.spec.local.path`), scale up. Archives from 2026-12-27 on hold a plain `.tar` (Borg compresses and deduplicates it); older ones hold `<namespace>_<pvc>.tar.gz`.

> **The k3s datastore snapshot (`opt/haven/var/backup/forge/datastore/`) is NOT part of this procedure on purpose.** It's a fast, same-cluster-corruption recovery shortcut (restore etcd/SQLite in place on the *same* cluster identity), not a mechanism for rebuilding a *different* cluster after total loss — see [Option 3](#option-3-full-disaster-recovery-all-tiers) for why the git-committed Helm/module configs are the real recovery path in that case.

**Restore testing:** Included in the monthly restore drill above — restore each Postgres dump + one PVC tar to a temporary namespace and verify data integrity.

### Option 2: Restore kSuite Email/Calendar/Contacts

**When to use:** A family member accidentally deleted email/calendar events/contacts past kSuite's own trash retention, or the account itself needs restoring after a compromise

**Prerequisites:** Borg passphrase (`BORG_PASSPHRASE_HEARTH` in Infisical Cloud) + SSH key to Storage Box + Borg CLI

**Steps:**

1. **Extract the relevant Hearth archive** (same as Option 1 above) — the kSuite mirror is included at `opt/haven/var/backup/ksuite/`:
   ```bash
   borg extract $BORG_REPO::hearth-2026-09-01T02:00 opt/haven/var/backup/ksuite
   ```

2. **Email (Maildir restore)** — import the extracted Maildir back into the mailbox via `mbsync` in reverse (swap Master/Slave in a throwaway config) or via any mail client's "Import Maildir" feature:
   ```
   opt/haven/var/backup/ksuite/mail/<name>/  — one Maildir per mailbox
   ```

3. **Calendar/contacts (.ics/.vcf restore)** — import the individual files via Infomaniak webmail: Calendar/Contacts → Import → select the relevant `.ics`/`.vcf` file(s):
   ```
   opt/haven/var/backup/ksuite/calendars/<name>/  — one .ics file per event
   opt/haven/var/backup/ksuite/contacts/<name>/   — one .vcf file per contact
   ```

**Restore testing:** Included in the monthly restore drill above — restore a single mailbox/calendar/contact to a scratch location and verify content integrity.

### Option 3: Full Disaster Recovery (All Tiers)

**Scenario:** Total loss of both Hearth and Forge — worst case, both Storage Boxes destroyed too.

**Recovery window:** ~4 hours

**Why this is actually recoverable:** nothing required below lives *only* on the destroyed VPS. The Borg passphrases are in Infisical Cloud, the Storage Box account credentials are in Infisical Cloud, the SSH keypair used to reach the Storage Box is regenerated fresh by `hearth-init.yml`/`forge-init.yml` and re-authorized against the *existing* Storage Box account automatically, and every Helm/module config Forge needs is committed to this git repo. See design.md's *"Cloud-first bootstrap"* principle.

**Step-by-step:**

1. **Rebuild infrastructure.** Run `infra.yml` → `hearth-init.yml` → `forge-init.yml`. Both `*-init.yml` playbooks generate a fresh Borg SSH keypair and automatically re-authorize it against your existing Storage Box sub-account (using the Storage Box password from Infisical) — you do not need to recover an old private key.

2. **If the Storage Box itself was also destroyed** (not just the VPS): order a replacement box, then `rclone sync` the latest copy back down from kDrive (Tier 2) before continuing — kDrive's 30-day version history is what makes the Storage Box itself disposable.

3. **Restore Hearth** — after `21` init, `22` config and `23` deploy, run `24 - Hearth - Restore` `restore-all` (confirm `restore-all`, archive empty = the latest); by hand, [Option 1](#option-1-restore-from-borg-hearthforge-system-state) end to end. This alone restores Authentik, Vaultwarden, and the kSuite email/calendar/contacts mirror.

4. **Restore Forge — recreate first, then restore data, in that order:**
   ```bash
   strata deploy run haven_deploy_prd --stage applications_forge
   ```
   This recreates every namespace, Helm release, Postgres pod, and PVC **fresh from this repo's own committed config** — the actual source of truth for Forge's desired state, not the k3s datastore snapshot. Only *after* this succeeds, run `34 - Forge - Restore` `restore-all` (confirm `restore-all`, archive empty = the latest) to restore the Postgres dumps and PVC tars into the now-existing (but empty) resources; by hand, [Option 1b](#option-1b-restore-forge-postgres-databases--app-config-immich-nextcloud-firefly-iii-jellyfin-kavita-gatus).

5. **Immich's photos and the Nextcloud/Kavita/Jellyfin documents tree need no restore action at all** — that data was never inside a Borg archive. It lives directly on the `haven-data` Storage Box (SMB `hostPath` mount), independent of both VPS's lifecycle; Forge simply re-mounts the same paths once it's back up. (Files deleted on the box itself: [restore from a `haven-data` snapshot](#storage-box-snapshots-the-history-a-server-cannot-delete).)

6. **Test:** Verify Authentik login, Vaultwarden unlock, Immich photos visible, Jellyfin library scan, and (if applicable) that the kSuite mirror directory is present under `/opt/haven/var/backup/ksuite/`.

---

## Monitoring & Alerts

Each job below pings a **distinct** Healthchecks.io check (`HEALTHCHECK_PING_KSUITE`, `HEALTHCHECK_PING_HEARTH`, `HEALTHCHECK_PING_FORGE` — see [Secrets & Credentials](#secrets--credentials)). Configure each check in **Cron** schedule mode (not "Simple"), using the exact cron expression below with the check's time zone set to Europe/Brussels (the servers' time zone, which cron uses) — this lets Healthchecks.io flag a run that's late *relative to its own schedule*, rather than just "no ping in the last N hours" (which is a much weaker signal for jobs sequenced this tightly, 30 minutes apart).

| Job                    | Trigger     | Cron (local) | Suggested grace period | Why                                                                                                                                                                                                                                     |
| ---------------------- | ----------- | ------------ | ---------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| kSuite backup (Hearth) | On-VPS cron | `30 1 * * *` | 25 min                 | Must finish before Hearth's Borg run at 02:00 so Borg archives a complete mirror, not one mid-sync — a grace period longer than the 30-minute gap to the next job would defeat that ordering guarantee                              |
| Borg backup (Hearth)   | On-VPS cron | `0 2 * * *`  | 60 min                 | Small dataset (Authentik/Vaultwarden/config/kSuite mirror) — generous headroom for `borg compact` as the repo grows, while still catching a genuinely stuck run same-morning                                                            |
| Borg backup (Forge)    | On-VPS cron | `30 2 * * *` | 90 min                 | Does the most work of the three: SQLite datastore backup, three `pg_dumpall`s (Immich, Nextcloud, Firefly III), dynamic PVC discovery + tar, then `borg create`/`prune`/`compact` — budget more time, especially as Postgres data grows |
| Borg check (Hearth)    | On-VPS cron | `0 4 1-7 * *`, Sundays only | Simple schedule: period 30 days, grace 7 days | Monthly `borg check --verify-data` ([Repository check](#repository-check-monthly)); the cron line also runs on the other six days 1–7 and exits without pinging, so a Cron-mode check would alert on them |
| Borg check (Forge)     | On-VPS cron | `30 4 1-7 * *`, Sundays only | Simple schedule: period 30 days, grace 7 days | As Hearth's                                                                                                                                                                                                                   |

| Manual/periodic check | Tool          | Frequency | Alert             | Escalation                    |
| --------------------- | ------------- | --------- | ----------------- | ----------------------------- |
| Storage Box capacity  | Manual review | Monthly   | Alert at 80% full | Upgrade box tier (5/10/20 TB) |

> **Tier 2 (rclone → kDrive) has no Healthchecks.io check yet — because it has no cron job yet.** See [Limits & Known Issues](#limits--known-issues) below: this is documented as a design intent throughout this file but was never actually implemented. Don't configure a dead-man's switch for it until the job itself exists, or you'll just get permanent false alerts.
>
> **The GitHub Actions scheduled workflow that used to also run Hearth's Borg backup (`backup-haven.yml`) has been removed** — it duplicated the on-VPS cron above, running the identical script twice a day via two independent mechanisms. The on-VPS cron + its Healthchecks.io check is now the single source of truth for Hearth's backup.

---

## Restore Testing Schedule

- **Quarterly, automatic: `restore-test`** in `24` (Hearth) and `34` (Forge),
  scheduled from `main` at 06:00 / 06:30 UTC on the 2nd of January, April,
  July and October (and by hand from a branch at any time; no `confirm`). It
  restores the newest archive into throwaway copies and checks them; nothing
  live is stopped or changed, and everything it creates is removed when it
  ends, also after a failure:
  - Hearth: the configuration and key files are in the archive
    (`etc/docker-compose.yml`, `etc/.env`, Authentik's `media/`,
    Vaultwarden's `rsa_key`); Vaultwarden's database copy passes
    `PRAGMA integrity_check` and has users and items; Authentik's dump,
    streamed from Borg into a throwaway Postgres container
    (`haven-restore-test-authentik`: the live `authentik-db` image, no
    network, no volume), loads with the two expected `ERROR` lines and has
    users.
  - Forge: each database's dump (Immich, Nextcloud, Firefly, one after the
    other), streamed from Borg into a throwaway pod `restore-test-<database>`
    in its namespace (a copy of the live Postgres pod template: same image,
    arguments and credentials secret; new labels, so no Service selects it;
    an `emptyDir` instead of its volume), loads with the two expected
    `ERROR` lines and has tables and rows (assets, file-cache rows,
    transactions); the k3s `state.db` passes `PRAGMA integrity_check`; every
    PVC tar reads through `tar t` and is not empty.
  - The summary shows the restored counts next to the live ones (a day's
    difference is normal). A failed check fails the run, and GitHub emails
    whoever last changed the cron line.
- **Annually, by hand:** full disaster recovery drill (provision a scratch
  server with `10`, restore all tiers, verify all services): [Option 3](#option-3-full-disaster-recovery-all-tiers).

---

## kSuite backup (email + calendar/contacts)

**Status:** ✅ Implemented — a previous attempt was dropped for being unverified guesswork (invented CalDAV/CardDAV URLs, unverified `getmail` flags). This implementation uses two mature, purpose-built tools instead of hand-rolled protocol clients: **mbsync** (isync package) for email, **vdirsyncer** for calendar/contacts.

**What Infomaniak's own kSuite already covers:** infrastructure-level durability (Swiss datacenter redundancy, DPA/nFADP/GDPR obligations, kDrive's native 30-day trash + version history).

**What this backup is for (what kSuite's own coverage does NOT protect against):**
- Permanent deletion past kSuite's own retention/trash window
- Account compromise (attacker deletes mail/calendar/contacts via the same legitimate API a real user would use)
- Billing/ToS dispute or account lockout
- Future migration away from Infomaniak without a frantic last-minute IMAP scrape

**Scope:** every family mailbox's email (via IMAP), calendar, and contacts (via CalDAV/CardDAV)

**Schedule:** Daily at 01:30 Europe/Brussels (cron on Hearth) — 30 minutes before Hearth's own Borg run at 02:00

**Design — why mbsync + vdirsyncer, not a custom script:**

| Data              | Tool                     | Why                                                                                                                                                                                                                                                             |
| ----------------- | ------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Email             | `mbsync` (isync package) | Mature, decades-old tool, packaged in Debian. Mirrors IMAP → local Maildir **incrementally** (only new/changed messages after the first run) — this is what makes a *daily* cron affordable                                                                     |
| Calendar/Contacts | `vdirsyncer`             | Mature, purpose-built for exactly this (CalDAV/CardDAV → local vdir). Performs RFC 6764 auto-discovery (`.well-known/caldav`, `.well-known/carddav`) itself — delegates protocol correctness to a real library instead of hand-rolling PROPFIND/REPORT requests |

Both tools are configured as **one-way, read-only mirrors** — a local change or deletion never propagates back and deletes something in the real kSuite mailbox/calendar/address book.

**Where the actual backup history comes from:** mbsync/vdirsyncer only maintain a *current* mirror at `/opt/haven/var/backup/ksuite/` — they don't produce dated snapshots themselves. That directory is included in **Hearth's own daily Borg archive** (conditionally, when `configure_ksuite_backup` is enabled), so point-in-time history and offsite replication come from the *same* Tier 1/Tier 2 pipeline every other Hearth service already uses — not a parallel backup mechanism.

**Credentials:** One Infomaniak **app password** per family mailbox (Manager → Security → App Passwords — same pattern already used for Authentik's SMTP credential, see [infomaniak.md](../services/infomaniak.md)), stored in Infisical as `KSUITE_BACKUP_<NAME>`. Not the account login password.

> ⚠️ **Verify once before trusting the cron job:** run `vdirsyncer discover <pair_name>` manually after first deploy and confirm it actually finds calendar/address-book collections for each mailbox. If kSuite's CalDAV/CardDAV base URL differs from the configured default (`https://mail.infomaniak.com/`), override `ksuite_dav_url` in `vars/main.yml` with the exact URL from that mailbox's own Account Settings → CalDAV/CardDAV configuration page (Infomaniak's official FAQ *"Manually synchronize Contacts & Calendar (macOS apps) using CardDAV/CalDAV"* shows this per-account). The orchestrator script fails loudly (non-zero exit, Healthchecks.io `/fail` ping) if discovery doesn't resolve — it does not silently produce an empty mirror.

**Restore procedure:** See [Backup Recovery](#backup-recovery) below.

---

## Secrets & Credentials

Backup-related secrets stored in **Infisical Cloud:**

| Secret                    | Used by                             | Rotation                                               |
| ------------------------- | ----------------------------------- | ------------------------------------------------------ |
| `BORG_PASSPHRASE_HEARTH`  | Hearth backup                       | Annually                                               |
| `BORG_PASSPHRASE_FORGE`   | Forge backup                        | Annually                                               |
| `KSUITE_BACKUP_<MAILBOX>` | kSuite backup (mbsync + vdirsyncer) | Whenever the app password is regenerated in Infomaniak |
| `HEALTHCHECK_PING_KSUITE` | kSuite backup monitoring            | N/A (URL, not a secret rotation concern)               |
| `HEALTHCHECK_PING_BORG_CHECK_HEARTH`, `HEALTHCHECK_PING_BORG_CHECK_FORGE` | Monthly repository check monitoring | N/A (URL, not a secret rotation concern) |
| `KDRIVE_RCLONE_CONFIG`    | rclone sync                         | Quarterly or on Infomaniak password change             |

**Backup encryption key (Borg repokey):**
- Stored inside each Borg repository (repokey mode) and, as the off-site copy, in **Infisical Cloud** (both the Hearth and the Forge key, 2026-12-26)
- To export it again, run `borg key export <sub-account>@<storage box>:./<repo> /dev/stdout` on the server itself — never through a workflow, whose logs are public

---

## Limits & Known Issues

- **k3s datastore is SQLite, not etcd:** this cluster runs without `--cluster-init`, so the Forge backup uses an online `sqlite3 .backup` rather than `k3s etcd-snapshot`. Fine as-is for a single-node cluster — re-check this note if Forge is ever rebuilt with embedded etcd
- **kSuite CalDAV/CardDAV base URL is unverified for this specific tenant:** `vdirsyncer discover` must be run manually once per mailbox after first deploy to confirm the configured `ksuite_dav_url` actually resolves — see the [kSuite backup](#ksuite-backup-email--calendarcontacts) section above. The email side (IMAP via mbsync) has no such caveat — that hostname is already confirmed via Authentik's own SMTP config
- **kDrive file-level backup (photos/documents) not yet implemented:** deliberately deferred — Storage Box capacity/cost for this is being looked at later. Swiss Backup S3 (not kDrive WebDAV mounted as a live Borg repository — WebDAV's locking/metadata semantics aren't a good fit) is the right target if/when this is picked up
- **kDrive sync encrypted only in transit + at rest:** No additional application-level encryption. Mitigation: future `rclone --crypt` layer optional if needed
- **Backup data stored on same Storage Box as live data (currently):** If the box fails, both Tier 1 and live data are at risk. Mitigation: separate `haven-backup` and `haven-data` Storage Box products ensure this split at the product level
