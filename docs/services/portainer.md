# Portainer

> Portainer — container management UI for Hearth's Docker Compose stack.

## Overview

Portainer is a container management tool for Docker (and Kubernetes). It gives you a web dashboard for everything you'd otherwise do with the Docker CLI — start/stop/restart containers, inspect logs and stats in real time, browse and prune images/volumes/networks, and edit or redeploy Compose stacks — without needing shell access to the host. It's an operations/troubleshooting tool, not something end users interact with.

On Haven, Portainer runs as part of the Hearth Docker Compose stack, giving a visual view into the other Hearth services (Authentik, Vaultwarden, WUD, etc.).

Reachable at `https://portainer.huybrechts.xyz`, reverse-proxied by Caddy (`services/hearth/caddy/Caddyfile`) to the container's HTTPS port (`9443`). The container runs with `--http-disabled`, so it only ever serves over its own self-signed TLS cert — Caddy's `reverse_proxy` upstream therefore uses `tls_insecure_skip_verify` (trust is anchored at the public edge, where Caddy terminates the real cert for `portainer.huybrechts.xyz`; the hop from Caddy to the `portainer` container is over the internal Docker network).

## Initial Setup

Portainer bootstraps its own local admin account on first launch. That account stays the break-glass login after SSO is turned on (see [Authentication](#authentication)).

### Initial Admin Account Setup

1. Browse to `https://portainer.huybrechts.xyz` within 5 minutes of the container's first start (Portainer locks the setup wizard after that window. If missed, the data volume must be wiped and the container restarted to try again)
2. Create the initial admin username and a strong password
3. Enable MFA (TOTP):
   - Log in → user menu (top-right) → **My account**
   - Enable **Two-factor authentication**
   - Scan the QR code with **Bitwarden Authenticator**
   - Confirm with a generated code
4. Store the admin username, password, and TOTP seed/recovery code in **Bitwarden cloud** (not Vaultwarden)

> **Keep this account.** It is the break-glass login once SSO is on: Portainer always accepts the initial admin's own password, so you can still get in when Authentik is down.

### Service Setup

1. Connect to the local Docker environment (auto-detected via the mounted `/var/run/docker.sock`) — no additional environment needs to be added
2. Review the **Home** dashboard — it should list the Hearth stack's containers (`caddy`, `authentik-server`, `authentik-worker`, `authentik-db`, `authentik-redis`, `vaultwarden`, `portainer`, `wud`, …)
3. Under **Stacks**, confirm the Compose stack is visible (read-only view unless Portainer itself manages the deploy — Haven deploys via the pipeline/Ansible, not through Portainer's stack editor)
4. Optional: create additional restricted users/teams if more than one admin needs access, each with their own TOTP MFA

## Authentication

Since 2026-12-24 Portainer signs in through **Authentik SSO** (Portainer CE's "Custom" OAuth provider), limited to the Authentik `admins` group. Earlier it stayed on local login so it would remain usable if Authentik was down; that is still covered, see Break-glass below.

**Authentik side** (declarative): the `Portainer` OAuth2 provider + `portainer` application in [authentik-blueprint.yaml.j2](../../deploy/ansible-hearth/templates/authentik-blueprint.yaml.j2), client secret `PORTAINER_SSO_CLIENT_SECRET` in Infisical, applied by `22 - Hearth - Config`.

**Portainer side** (once, by hand: Portainer stores it in its own database, so redeploys don't change it and the Portainer backup includes it):

1. Generate the secret: `strata values set haven_deploy_prd --key PORTAINER_SSO_CLIENT_SECRET --generate`, then run `22 - Hearth - Config` so Authentik gets the provider.
2. Create your own Portainer user first (**Users → Add user**), named exactly as your Authentik **email**, and make it an administrator. Portainer CE cannot map Authentik groups to admin rights.
3. **Settings → Authentication → OAuth → Custom**:

   | Field | Value |
   | --- | --- |
   | Use SSO | on |
   | Automatic user provisioning | **off** (only users you created can sign in) |
   | Client ID | `portainer` |
   | Client secret | `PORTAINER_SSO_CLIENT_SECRET` from Infisical |
   | Authorization URL | `https://auth.huybrechts.xyz/application/o/authorize/` |
   | Access token URL | `https://auth.huybrechts.xyz/application/o/token/` |
   | Resource URL | `https://auth.huybrechts.xyz/application/o/userinfo/` |
   | Redirect URL | `https://portainer.huybrechts.xyz` |
   | Logout URL | `https://auth.huybrechts.xyz/application/o/portainer/end-session/` |
   | User identifier | `email` |
   | Scopes | `openid email profile` |

4. Sign out, then **Login with OAuth**: Authentik, then back into Portainer as your email user with admin rights.

**Break-glass (Authentik down):** on the login page choose **Use internal authentication** and sign in as the **initial admin account** with its password and TOTP. Portainer (2.45.6, `api/http/handler/auth/authenticate.go`) always accepts the initial admin's password with OAuth on; every other user is refused without OAuth. Keep that account and its credentials in Bitwarden cloud. To go back to local login for everyone, sign in that way and switch **Settings → Authentication** to **Internal**.

The Forge Edge Agent is not affected: it authenticates with its own Edge key, not a browser login.

### Verification checklist

- [ ] `https://portainer.huybrechts.xyz` loads and presents the login page (not the first-run setup wizard)
- [ ] Admin login works with MFA prompt
- [ ] Home dashboard lists all running Hearth containers
- [ ] Credentials + TOTP recovery code stored in Bitwarden cloud
- [ ] **Login with OAuth** signs in through Authentik as your email user, with admin rights
- [ ] **Use internal authentication** still signs in the initial admin (break-glass)
