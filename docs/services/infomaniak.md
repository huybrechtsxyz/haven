# Infomaniak and KSuite

## Overview

Infomaniak is a Swiss hosting provider offering email hosting and other services. KSuite is their email hosting product, which we will use for our email needs.

kSuite is the family collaboration platform for haven. It replaces Google Workspace for email, calendar, contacts, and cloud storage. It runs entirely on Infomaniak infrastructure. No self-hosted components are involved.

**Authentication:** kSuite uses Infomaniak's own identity system. External SSO (Authentik) is not supported. Each family member gets their own Infomaniak account and manages MFA natively.

**Automation:** kSuite has no Terraform/Ansible provider. Configuration is done manually via the Infomaniak Manager.

**SMTP:** kSuite provides an SMTP server for sending emails. We will configure Authentik to use this SMTP server for password resets and notifications.

## Initial Setup

1. Sign up for an Infomaniak account at <https://manager.infomaniak.com>.
2. Enable MFA immediately after account creation:
   - Manager → avatar → Security → Two-factor authentication
   - Scan QR code with **Bitwarden Authenticator**
   - Store the TOTP seed and recovery code in **Bitwarden cloud** (not Vaultwarden)
3. Store the Infomaniak account credentials in **Bitwarden cloud**.
4. Purchase a kSuite plan with Mail, Files, and Drive services.














---

---------------------------------------------------------------------------------------

---

## Service Setup

### Purchase kSuite

1. Log in to [manager.infomaniak.com](https://manager.infomaniak.com)
2. Navigate to **kSuite** → **Order**
3. Select plan: **5 users, kDrive 3 TB+** (or higher if needed)
4. Complete purchase and payment

### Enable MFA on the admin account

> ⚠️ Do this before creating any users or touching DNS.

1. Manager → top-right avatar → **Security**
2. Enable **Two-factor authentication** (TOTP)
3. Scan QR code with **Bitwarden Authenticator**
4. Store the TOTP seed and recovery code in **Bitwarden cloud** (not Vaultwarden)

### Add and verify domains

Add each domain to kSuite. Infomaniak will provide a TXT record for ownership verification.

| Domain           |
| ---------------- |
| `huybrechts.xyz` |
| `huybrechts.dev` |
| `alderwyn.xyz`   |

**Steps (repeat per domain):**

1. Manager → kSuite → **Domains** → Add domain
2. Enter domain name → confirm
3. Copy the TXT verification record shown by kSuite
4. Add the TXT record at INWX (DNS → nameserver record)
5. Click **Verify** in kSuite — propagation can take up to 15 min
6. Mark as verified above once complete

**Set primary domain:**

Set `huybrechts.xyz` as the primary domain for mailboxes. The other two are alias domains —
they can receive mail but mailboxes live on the primary.

### DKIM configuration

DKIM must be enabled per domain before the DNS cutover. kSuite generates the keys; you add
the TXT record at INWX.

**Steps (repeat per domain):**

1. Manager → kSuite → **Mail** → DKIM → select domain → Generate key
2. Copy the DKIM selector and full TXT record value
3. Add to INWX as a TXT record: `<selector>._domainkey.<domain>`

| Domain           | Selector | TXT record value (add at INWX) | Added |
| ---------------- | -------- | ------------------------------ | ----- |
| `huybrechts.xyz` |          |                                | [ ]   |
| `huybrechts.dev` |          |                                | [ ]   |
| `alderwyn.xyz`   |          |                                | [ ]   |

> ⚠️ Do not proceed to DNS cutover until DKIM TXT records are live and verified.  
> Test with: `Resolve-DnsName -Name "<selector>._domainkey.<domain>" -Type TXT`

### Create mailboxes

| Mailbox                  | Display name | Family member | Mailbox active | Notes |
| ------------------------ | ------------ | ------------- | -------------- | ----- |
| `vincent@huybrechts.xyz` | Vincent      |               | [ ]            |       |
| `spouse@huybrechts.xyz`  | Spouse       |               | [ ]            |       |
| `child1@huybrechts.xyz`  | Child1       |               | [ ]            |       |
| `child2@huybrechts.xyz`  | Child2       |               | [ ]            |       |
| `child3@huybrechts.xyz`  | Child3       |               | [ ]            |       |

Create one mailbox per family member on `huybrechts.xyz`.

1. Manager → kSuite → **Users** → Add user
2. Set email, display name, and initial password (or send invite)
3. Assign the appropriate kSuite licence

> **Special case — spouse:** She keeps her free Gmail account and does not want a kSuite mailbox
> initially. Create her kSuite user account **without assigning a mailbox licence** — she gets kDrive, kCalendar, and kContacts immediately.
>
> Options for later:
>
> - **Deferred mailbox:** Assign the mailbox licence when she's ready. Existing kDrive/calendar
>   data stays in place — nothing to migrate.
> - **Soft transition (recommended):** Create the kSuite mailbox now and configure it to
>   **forward all inbound mail to her Gmail** automatically. She keeps her current Gmail workflow unchanged.
>   When she's ready to fully switch, remove the forward rule.
>   Configure: Manager → kSuite → select user → Filters / Forwarding → add forward to Gmail address.

### Configure child mail forwarding

Children's inbound mail should be automatically forwarded to both parents until they are old enough to manage their own mailboxes. Set up forwarding rules for each child mailbox to forward all mail to both parents.

Per child user: Manager → kSuite → select user → **Filters / Forwarding** → add forward rule

| Child mailbox           | Forward to      | Configured |
| ----------------------- | --------------- | ---------- |
| `child1@huybrechts.xyz` | Vincent, Spouse | [ ]        |
| `child2@huybrechts.xyz` | Vincent, Spouse | [ ]        |
| `child3@huybrechts.xyz` | Vincent, Spouse | [ ]        |

### Configure Extra Mailboxes

Create additional mailboxes for shared addresses. These can be used for shared communication and can be accessed by multiple family members.

| Extra mailbox               | Access for | Configured |
| --------------------------- | ---------- | ---------- |
| `admin@huybrechts.xyz`      | Vincent    | [ ]        |
| `postmaster@huybrechts.xyz` | Vincent    | [ ]        |

### Configure Aliases

Add aliases per user so mail sent to any domain reaches the right mailbox.

> Example: `vincent@huybrechts.dev` and `vincent@alderwyn.xyz` both alias to `vincent@huybrechts.xyz`.

Per user: Manager → kSuite → select user → **Aliases** → Add alias

### Configure Redirections

Redirections allow you to automatically forward emails from one address to another within your domain.

| Extra mailbox                | Redirects to    | Configured |
| ---------------------------- | --------------- | ---------- |
| `family@huybrechts.xyz`      | Vincent, Spouse | [ ]        |
| `boekhouding@huybrechts.xyz` | Vincent, Spouse | [ ]        |
| `webmaster@huybrechts.xyz`   | Vincent         | [ ]        |

### MFA for family users

kSuite does not support enforced MFA from the admin panel at the individual account level on all plans. Recommended approach:

1. Instruct each family member to enable TOTP when they first log in:
   Manager → avatar → Security → Two-factor authentication
2. Recommend **Bitwarden Authenticator** — it syncs TOTP seeds to Vaultwarden once deployed
3. Verify with each member that MFA is active before the DNS cutover
4. Store backup codes in **Vaultwarden** per user (family users → Vaultwarden, not Bitwarden cloud)

| User                     | MFA enabled | Backup codes stored |
| ------------------------ | ----------- | ------------------- |
| `vincent@huybrechts.xyz` | [ ]         | [ ]                 |
| `spouse@huybrechts.xyz`  | [ ]         | [ ]                 |
| `child1@huybrechts.xyz`  | [ ]         | [ ]                 |
| `child2@huybrechts.xyz`  | [ ]         | [ ]                 |
| `child3@huybrechts.xyz`  | [ ]         | [ ]                 |

### DNS cutover (MX switch)

> **Prerequisite:** All items in sections 3–6 must be complete. Warn the family 24h in advance.
> Lower DNS TTL to 300s at INWX at least 48h before the cutover window.

Replace the existing Google MX records with Infomaniak's values for all 3 domains.

**Infomaniak MX records** (verify exact values from Manager → kSuite → Domains → DNS):

```data
MX priority / host:  ___________  (from kSuite panel — fill before cutover)
```

Replace the existing SPF TXT record on all 3 domains:

```dns
v=spf1 include:spf.infomaniak.ch ~all
```

> Remove the old Google SPF include (`include:_spf.google.com`) at the same time.

Add a DMARC record (start with `p=none` — tighten after soak, see section 9):

```dns
v=DMARC1; p=none; rua=mailto:dmarc@huybrechts.xyz
```

**Cutover checklist:**

Execute in order during a low-traffic window (evening or weekend):

| #   | Task                                           | Time / Notes        | Done |
| --- | ---------------------------------------------- | ------------------- | ---- |
| 1   | Switch MX for `huybrechts.xyz`                 |                     | [ ]  |
| 2   | Switch MX for `huybrechts.dev`                 |                     | [ ]  |
| 3   | Switch MX for `alderwyn.xyz`                   |                     | [ ]  |
| 4   | Update SPF for all 3 domains                   |                     | [ ]  |
| 5   | Add/verify DKIM records for all 3 domains      |                     | [ ]  |
| 6   | Add DMARC records for all 3 domains            |                     | [ ]  |
| 7   | Send test email (external → each mailbox)      | All 5 delivered?    | [ ]  |
| 8   | Send test email FROM each kSuite mailbox       | Delivered outbound? | [ ]  |
| 9   | Check headers: DKIM=pass, SPF=pass, DMARC=pass |                     | [ ]  |
| 10  | Test child → parent forwarding                 |                     | [ ]  |
| 11  | Test `family@huybrechts.xyz` group             | All 5 received?     | [ ]  |
| 12  | Monitor kSuite logs for 24h                    |                     | [ ]  |

## Infomaniak Mail Server for Services

Required for password resets and notification emails. The mail server is provided by Infomaniak as part of the domain registration. You need to create an email account (e.g. `admin@huybrechts.xyz`).

The SMTP configuration is already prepared in the module definition of Strata. You just need to create the email account and generate an app password in Infomaniak, then add those credentials as GitHub Secrets for the deployment workflow to use.

Create an app password in Infomaniak:

> Manager → kSuite Mail → mailbox → Security → Application passwords → generate one for "Authentik SMTP"

- Add the configuration values to the Strata module definition (`config/hearth/modules/authentik.yaml`)
- Add the secrets to GitHub Environment Secrets (production)

To enable Authentik to send password reset and notification emails via kSuite SMTP:

1. **Generate an App Password:**
   - Log in to [manager.infomaniak.com](https://manager.infomaniak.com)
   - Navigate to your account → **Security** → **App Passwords**
   - Create a new app password for "Authentik SMTP"
   - Copy the generated password immediately (only shown once)
   - Store it in Bitwarden and as GitHub Secret `AUTHENTIK_EMAIL__PASSWORD`

2. **Determine SMTP username:**
   - This is your **primary kSuite email address** (e.g., `parent1@huybrechts.xyz`)
   - Store it as GitHub Secret `AUTHENTIK_EMAIL__USERNAME`

3. **SMTP Server Details:**

| Setting  | Value                      | Notes                          |
| -------- | -------------------------- | ------------------------------ |
| Host     | `mail.infomaniak.com`      | SMTP server endpoint           |
| Port     | `587`                      | STARTTLS (not TLS/SSL)         |
| Username | Primary kSuite email       | e.g., `parent1@huybrechts.xyz` |
| Password | App password (from step 1) | Stored as GitHub Secret        |
| From     | Primary kSuite email       | e.g., `parent1@huybrechts.xyz` |
| Use TLS  | Yes (STARTTLS)             | Required by Infomaniak         |

## Object Storage (backups)

The off-site copy of the backups (Plan B steps 34–37, `_update.md` 6.1):
Infomaniak Public Cloud Object Storage, S3-compatible, in the same Infomaniak
account as kSuite (MFA on), outside Hetzner.

| | |
|---|---|
| Endpoint | `https://s3.gva2.infomaniak.cloud`, region `gva2` (Geneva) |
| Projects | `haven-hearth`, `haven-forge` (one per server) |
| Buckets | `haven-hearth-borg` (project `haven-hearth`); `haven-forge-borg`, `haven-forge-data` (project `haven-forge`) |
| Protection | Versioning, Object Lock COMPLIANCE, default retention 30 days |
| Keys | One S3 (EC2) key per project, in Infisical (`prod`): `INFOMANIAK_S3_HEARTH_ACCESS_KEY` / `_SECRET_KEY`, `INFOMANIAK_S3_FORGE_ACCESS_KEY` / `_SECRET_KEY` |
| Encryption | Borg repositories: already encrypted by Borg. `haven-forge-data`: rclone `crypt` (`RCLONE_CRYPT_PASSWORD`, `RCLONE_CRYPT_SALT` in Infisical and Vaultwarden) |
| Cost | Per GB stored per hour (about CHF 11.70 per TB per month); no request fees; 10 TB egress per month included; no minimum; credit card |

### Why it is set up this way

- **A key cannot be limited.** Every S3 key of a project has full rights on
  every bucket of that project: Infomaniak does not expose per-user or
  per-key policies, and bucket policies cannot restrict users of the same
  project ([ACLs](https://docs.infomaniak.cloud/s3aas/acls/)). So a server's
  key can overwrite and delete objects and change bucket settings.
- **Object Lock is the protection.** In COMPLIANCE mode nobody can delete a
  locked version before its retention date, not even the account owner,
  and retention can only be extended
  ([Object Lock](https://docs.infomaniak.cloud/s3aas/object_lock/)). With a
  default retention of 30 days every upload is locked: a compromised server
  can add versions and delete markers, but every version younger than 30
  days stays. GOVERNANCE mode is not offered.
- **One project per server.** A project is its own tenant: Hearth's key
  cannot reach Forge's buckets, and the other way round.
- **The project quota caps the damage** a stolen key can do by uploading
  (and locking) data: 1 TB per project by default
  ([Quotas](https://docs.infomaniak.cloud/quotas)). Keep the default.
- **Old versions:** a lifecycle rule for non-current versions
  (`NoncurrentVersionExpiration`) is not documented
  ([Features](https://docs.infomaniak.cloud/s3aas/features/)). If the
  Manager has a per-bucket setting for how long versions are kept, set it to
  35 days; otherwise the nightly job removes versions older than 35 days
  (Plan B step 35; locked ones are refused anyway).
- **What this does not cover:** the Infomaniak account itself. It holds
  kSuite and this copy; losing it loses both (the kSuite mirror is also in
  Borg on Hetzner). Keep MFA on the admin account.

### Create the projects, keys and buckets (once, by hand)

1. [Infomaniak Manager](https://manager.infomaniak.com) → Public Cloud: create
   the projects `haven-hearth` and `haven-forge` (quota: default).
2. In each project, create S3 (EC2) credentials and store them in Infisical
   (`prod`) under the names in the table above (and in Bitwarden with the
   Infomaniak entry). Never paste them anywhere else.
3. Generate the rclone crypt password and salt into Infisical, then copy both
   into Vaultwarden next to the Borg keys:

   ```bash
   strata values set haven_deploy_prd --key RCLONE_CRYPT_PASSWORD --generate
   strata values set haven_deploy_prd --key RCLONE_CRYPT_SALT --generate
   ```

4. On your own machine, with the AWS CLI and one profile per project
   (`aws configure --profile haven-hearth`, then `haven-forge`; region `gva2`;
   the keys from step 2), create the buckets with Object Lock and set the
   default retention:

   ```bash
   EP=https://s3.gva2.infomaniak.cloud
   for pb in haven-hearth:haven-hearth-borg haven-forge:haven-forge-borg haven-forge:haven-forge-data; do
     p=${pb%%:*} b=${pb#*:}
     aws --profile "$p" --endpoint-url "$EP" s3api create-bucket --bucket "$b" --object-lock-enabled-for-bucket
     aws --profile "$p" --endpoint-url "$EP" s3api put-object-lock-configuration --bucket "$b" \
       --object-lock-configuration '{"ObjectLockEnabled":"Enabled","Rule":{"DefaultRetention":{"Mode":"COMPLIANCE","Days":30}}}'
     aws --profile "$p" --endpoint-url "$EP" s3api get-object-lock-configuration --bucket "$b"
     aws --profile "$p" --endpoint-url "$EP" s3api get-bucket-versioning --bucket "$b"
   done
   ```

   Each bucket must show `"Mode": "COMPLIANCE"`, `"Days": 30` and
   `"Status": "Enabled"`.
5. In the Manager, open a bucket and look for a setting for how many versions
   to keep, or for how long. If there is one: 35 days on all three buckets.

### Check that a version cannot be deleted

With the `haven-forge` profile, in `haven-forge-borg` (the test object stays
30 days; a few bytes):

```bash
EP=https://s3.gva2.infomaniak.cloud
echo one > lock-test.txt && aws --profile haven-forge --endpoint-url "$EP" s3 cp lock-test.txt s3://haven-forge-borg/lock-test.txt
echo two > lock-test.txt && aws --profile haven-forge --endpoint-url "$EP" s3 cp lock-test.txt s3://haven-forge-borg/lock-test.txt
aws --profile haven-forge --endpoint-url "$EP" s3api list-object-versions --bucket haven-forge-borg --prefix lock-test.txt
# The older VersionId from the list: this must fail with AccessDenied.
aws --profile haven-forge --endpoint-url "$EP" s3api delete-object --bucket haven-forge-borg --key lock-test.txt --version-id <older VersionId>
aws --profile haven-forge --endpoint-url "$EP" s3api get-object-retention --bucket haven-forge-borg --key lock-test.txt --version-id <older VersionId>
```

The retention must show `COMPLIANCE` and a date 30 days ahead. A plain
`aws s3 rm` (no version) only adds a delete marker: the versions stay.
