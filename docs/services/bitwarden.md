# Bitwarden and Vaultwarden for Haven

## Overview

Bitwarden is a popular open-source password manager. Vaultwarden is a lightweight, self-hosted implementation of the Bitwarden API, written in Rust. It offers similar features and compatibility with Bitwarden clients while being more resource-efficient and easier to deploy on personal servers.

## Bitwarden Setup

1. Sign up for a Bitwarden account at <https://bitwarden.com> (free tier is sufficient).
2. Enable MFA on your Bitwarden account:
   - Install **Bitwarden Authenticator** (free, iOS + Android) — this is the recommended TOTP app for all Haven accounts
   - In Bitwarden cloud: Settings → Security → Two-step login → Authenticator App
   - Scan the QR code with Bitwarden Authenticator
   - Store the recovery code **offline** (printed paper or USB) — this is the one credential that cannot be stored in the vault itself
3. Create a folder named **Haven** to store all infrastructure credentials and secrets.
4. Store the critical credentials in Bitwarden cloud (see the Secrets Inventory section in the guide for details on what to store).

## Vaultwarden Steps

Set up Vaultwarden on the haven platform to provide password management for the family. It will be accessible at `vault.{domain}` and supports all standard Bitwarden clients (mobile apps, browser extensions, desktop apps) using the same API.

Its settings come from [`config/hearth/modules/vaultwarden.yaml`](../../config/hearth/modules/vaultwarden.yaml), deployed by `23 - Hearth - Deploy`: change them there, not in the admin panel. Every `23` deploy deletes Vaultwarden's `config.json`, where the admin panel saves its settings, so a setting saved there is gone after the next deploy.

| Setting | In `vaultwarden.yaml` |
| --- | --- |
| Signups | `SIGNUPS_ALLOWED: "false"`; `INVITATIONS_ALLOWED: "true"` (an invited person can still register) |
| Email (SMTP) | `SMTP_*`, the host and credentials from Infisical (`INFOMANIAK_EMAIL__*`) |
| SSO with Authentik | `SSO_ENABLED`, `SSO_AUTHORITY` (`https://auth.{domain}/application/o/vaultwarden/`), `SSO_CLIENT_ID` (`vaultwarden`), `SSO_CLIENT_SECRET` (Infisical) |
| Admin panel token | `ADMIN_TOKEN`: the Argon2 hash `VAULTWARDEN_ADMIN_ARGON`; you type the plain `VAULTWARDEN_ADMIN_TOKEN` |

> **`/admin` is closed by default.** Caddy answers `https://vault.{domain}/admin` with 404 (Phase 6.4). It is for one-off actions only: deleting or disabling a user, removing two-factor for someone who is locked out, sending a test email, reading the diagnostics. To use it, run `23 - Hearth - Deploy` with `enabled_vaultwarden_admin` ticked and sign in with the plain `VAULTWARDEN_ADMIN_TOKEN`; run `23` again without it as soon as you are done.

1. Invite each family member: web vault → your organisation → Members → Invite (or the admin panel's Users → Invite). They register from the link in the email.
2. Test login at `https://vault.{domain}/#/login`, with a password and with SSO (Authentik).
3. Test the password reset flow (it needs the email settings above).
4. Point **Bitwarden Authenticator** app at `vault.{domain}` on family devices so TOTP seeds sync to Vaultwarden




---

## Vaultwarden vs Bitwarden

**Two-vault strategy** — family credentials and admin credentials are kept in separate vaults intentionally:

| Vault                               | Users          | Contents                                                                                         | Access when Hearth is down? |
| ----------------------------------- | -------------- | ------------------------------------------------------------------------------------------------ | --------------------------- |
| **Vaultwarden** (self-hosted)       | Family members | Day-to-day passwords, shared logins, TOTP codes                                                  | ❌ No                        |
| **Bitwarden cloud** (bitwarden.com) | Admin only     | Infrastructure accounts (INWX, GitHub, Hetzner, Infomaniak, Terraform), break-the-glass recovery | ✅ Yes                       |

**Why separate?** If Hearth fails, the admin needs to access provider accounts (Hetzner, INWX, GitHub) to diagnose and recover the platform. Those credentials must be reachable independent of Hearth. Keeping them in Bitwarden cloud ensures the admin can always act, even in a total Hearth outage.

**Bitwarden Authenticator** serves both vaults from a single app — TOTP codes for admin accounts sync to Bitwarden cloud; TOTP codes for family accounts sync to Vaultwarden.

**Vaultwarden admin token** is stored in Bitwarden cloud (not Vaultwarden itself) so it remains accessible for emergency administration if family members are locked out.
