# Security policy

## Supported versions

This project is configuration plus scripts, so only the latest commit on the default branch (and the latest tagged release, if any) receives security fixes. Deployments pin images through `.env`; if you run an old checkout, upgrade before reporting an issue that may already be fixed.

## Reporting a vulnerability

Please do **not** open a public issue for security problems.

Report privately with GitHub's private vulnerability reporting on this repository:

- Open <https://github.com/jampuk/cpu-only-inference/security/advisories/new>, or go to the **Security** tab and click **Report a vulnerability**.

Include as much of the following as you can:

- a description of the issue and its impact (what an attacker could do);
- steps to reproduce, or a minimal proof of concept;
- affected files and, if you know it, the commit or version;
- your environment: exposure mode, Docker/Compose versions, host OS;
- any suggested fix.

You will usually get an acknowledgement within a week. This is a volunteer project, so fixes are best effort; we will keep you updated on the advisory while it is triaged.

## What is in scope

- Authentication or authorization bypasses in `Caddyfile` (Bearer, Basic, exemption paths).
- Secret leakage: keys printed in logs, committed `.env` files, insecure permissions, or secrets exposed through script output.
- Path routing or header-injection issues in the Caddy configuration.
- Unsafe handling of `.env` values, backups, or key rotation in `scripts/install.sh`, `scripts/update.sh`, and `scripts/lib/env.sh`.
- Anything that breaks the CPU-only contract or exposes a service that should stay on the internal network.

## Out of scope

- Vulnerabilities in the upstream images or apps (Caddy, Infinity, Magnitude) - report those to the upstream project.
- Misconfiguration the documentation already warns about, such as binding `MAGNITUDE_BIND_ADDRESS=0.0.0.0` without a firewall, publishing the Caddy admin port to untrusted networks, or using weak, user-chosen keys.
- Findings that require an attacker to already control the host, Docker, or the protected `.env` file.

## Handling secrets

If you think a key from a deployment was exposed, rotate it and update clients:

```bash
ROTATE_CADDY_INBOUND_KEY=1 bash scripts/install.sh
ROTATE_MAGNITUDE_NETWORK_KEY=1 bash scripts/install.sh
# or edit .env in place
bash scripts/update.sh --rotate all --apply
```

Never include real keys in a report, even in an advisory. Redact them as `<CADDY_INBOUND_KEY>` and describe how they leaked instead. See the [Security notes](README.md#security-notes) in the README for the full model of which files hold secrets.

## Safe harbor

Good-faith research on your own deployments is welcome. Please do not test against deployments you do not own, do not access other people's data, and do not run destructive or denial-of-service tests.
