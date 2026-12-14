# Contributing

Thanks for helping improve the CPU-only inference stack. This project is a Docker Compose deployment (Caddy, Infinity, Magnitude) plus Bash installer/validator scripts, so most contributions fall into one of three buckets: configuration, scripts, or documentation.

## Before you start

- Search existing issues and pull requests before opening a new one.
- For bugs, include your exposure mode, host OS, Docker/Compose versions, and the output of `bash scripts/validate.sh` (it never prints secrets).
- For questions about the upstream projects, see their repositories: [Caddy](https://github.com/caddyserver/caddy), [Infinity](https://github.com/michaelfeil/infinity), [Magnitude](https://github.com/magnitudedev/magnitude).
- Never paste real keys, `.env` contents, or certificates into an issue or PR. Redact `CADDY_INBOUND_KEY`, `MAGNITUDE_NETWORK_KEY`, and `CADDY_BASIC_AUTH_TOKEN` before sharing logs.

## Repository layout

| Path                   | What it is                                                                 |
| ---------------------- | -------------------------------------------------------------------------- |
| `Caddyfile`            | Site block, routing, TLS, Bearer/Basic auth                                |
| `docker-compose.yml`   | Services, volumes, network, CPU-only constraints                           |
| `scripts/install.sh`   | Installer/deployer (onboarding, secrets, validation, `docker compose up`) |
| `scripts/update.sh`    | In-place `.env` editor and key rotation                                     |
| `scripts/validate.sh`  | Read-only consistency checks for `.env`, `Caddyfile`, Compose, and scripts |
| `scripts/lib/env.sh`   | Shared dotenv parsing and format validators                                 |
| `tests/update/run.sh`  | Fixture tests for the update script (no Docker)                             |
| `tests/validate/run.sh` | Fixture tests for the validator (no Docker)                                |
| `.env.example`         | Every installer-supported variable, with placeholders                      |

## Development setup

Requirements:

- Git and Bash 4+ (Linux, macOS, WSL, or Git Bash on Windows).
- Docker Engine with Compose v2 for anything that starts the stack (`scripts/install.sh` targets an Ubuntu host).
- Optional: `shellcheck` for Bash linting.

There is no build step. Clone and run the scripts from the repository root:

```bash
git clone https://github.com/jampuk/cpu-only-inference.git
cd cpu-only-inference
```

## Tests

The fixture tests need no Docker and no real `.env`:

```bash
bash tests/validate/run.sh
bash tests/update/run.sh
```

After rendering a `.env` (for example with `RENDER_ONLY=1 bash scripts/install.sh`), run the consistency checks:

```bash
bash scripts/validate.sh            # check .env
bash scripts/validate.sh --strict   # treat warnings as failures
bash scripts/validate.sh --deep     # also compare installer defaults with .env.example
bash scripts/validate.sh --docker   # also run compose config and caddy validate
```

Syntax-check shell changes:

```bash
bash -n scripts/*.sh scripts/lib/*.sh tests/*/run.sh
```

If you touch `Caddyfile`, validate it with a running stack:

```bash
docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile
```

## Style

- Follow `.editorconfig`: UTF-8, LF, two-space indentation, final newline.
- Markdown and JSON formatting follows `.prettierrc` (`printWidth` 100, `proseWrap: never`).
- Bash: keep `set -Eeuo pipefail`, quote expansions, prefer `local`, and source shared helpers from `scripts/lib/env.sh` instead of duplicating parsing logic.
- Keep secrets out of code, examples, logs, and tests. Use placeholders such as `<CADDY_INBOUND_KEY>`.
- Update `README.md` and `.env.example` when you add or change a user-visible variable or behavior.

## Keeping configuration in sync

`Caddyfile`, `docker-compose.yml`, `scripts/install.sh`, `scripts/lib/env.sh`, and `.env.example` describe the same contract. When you change one, check the others and run:

```bash
bash scripts/validate.sh --deep
```

The validator cross-checks routing prefixes, upstreams and ports, the Caddy admin port, the derived Basic token, the browser-app exemption set, and the CPU-only contract.

## Pull requests

- Keep each PR focused on one change; split unrelated refactors.
- Use an imperative, descriptive commit message, for example `validate: reject duplicate host ports`.
- Describe what changed, why, and how you tested it (paste command names and results, not secrets).
- Link the related issue when there is one.
- Make sure `bash tests/validate/run.sh` and `bash tests/update/run.sh` pass before requesting review.

## License

By contributing you agree that your contributions are licensed under the [MIT License](LICENSE).
