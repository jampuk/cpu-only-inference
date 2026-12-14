# CPU-only inference stack

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Docker Compose](https://img.shields.io/badge/Docker-Compose%20v2-2496ED?logo=docker&logoColor=white)](docker-compose.yml)
[![CPU only](https://img.shields.io/badge/inference-CPU--only-success)](#cpu-only-behavior)
[![OpenAI-compatible](https://img.shields.io/badge/API-OpenAI--compatible-412991)](#client-usage)

Self-hosted inference on a single Docker Compose host - **no GPU required**. It serves two OpenAI-compatible APIs behind one public HTTPS hostname, with TLS and authentication handled by Caddy:

- **infinity** - embeddings (`/v1/embeddings`)
- **magnitude** - chat, responses, models, and the Magnitude browser app (CPU only)
- **caddy** - TLS termination, authentication, and path-based routing

No CUDA, no Vulkan, no device mappings: just Docker on an ordinary server.

In the default **public** exposure mode everything is reachable through the configured **`PUBLIC_HOSTNAME`**. There is no separate Magnitude hostname and no GPU requirement anywhere in the stack.

An **openapi** exposure mode keeps Caddy + TLS on `PUBLIC_HOSTNAME` but serves only the OpenAI-compatible inference API; the browser app stays on the direct host port (loopback by default). An **internal** exposure mode skips the domain/TLS/Caddy path entirely and publishes the Magnitude browser app + API on a host port instead (loopback by default, so it is reachable over SSH or from an internal network). See [Exposure modes](#exposure-modes).

```
                         ┌──────────────────────────────┐
  clients ──────────────▶│  caddy :443                  │
  https://<hostname>      │  TLS · auth · routing        │
                         └───────┬──────────────┬───────┘
                                 │              │
                    /v1/embeddings         everything else
                                 │              │
                                 ▼              ▼
                        ┌──────────────┐  ┌────────────────────┐
                        │ infinity     │  │ magnitude          │
                        │ :8080        │  │ :10100 (CPU only)  │
                        │ embeddings   │  │ /data volume       │
                        └──────────────┘  └────────────────────┘
```

## Quick start

You need a Linux host (the installer targets Ubuntu) with Docker and Compose v2, a domain pointing at the host, and ports 80/443 reachable for ACME. `EMBEDDING_MODEL` is the only required model choice.

```bash
git clone https://github.com/jampuk/cpu-only-inference.git
cd cpu-only-inference
bash scripts/install.sh
```

The interactive installer asks for the public hostname, ACME email, redirect URL, embedding model, and optional completion model. It generates both API keys, writes `.env` with mode `0600`, validates the configuration, and starts the stack. The **Endpoint API Key** (`CADDY_INBOUND_KEY`) is printed once at the end - save it.

Then point any OpenAI-compatible client at:

```text
OpenAI base URL: https://${PUBLIC_HOSTNAME}/v1
API key:         <CADDY_INBOUND_KEY>
```

No domain? Use `bash scripts/install.sh --expose internal` and reach the app on the host port. Full options live in [Exposure modes](#exposure-modes) and [Configuration](#configuration).

## Contents

- [Services](#services)
- [Exposure modes](#exposure-modes)
- [Routing](#routing)
- [Authentication](#authentication)
- [Configuration](#configuration)
- [Update configuration](#update-configuration)
- [Start](#start)
- [Choose and download a model](#choose-and-download-a-model)
- [Client usage](#client-usage)
- [CPU-only behavior](#cpu-only-behavior)
- [Verification](#verification)
- [Upgrades and persistence](#upgrades-and-persistence)
- [Troubleshooting](#troubleshooting)
- [Security notes](#security-notes)
- [Known gaps](#known-gaps)
- [Contributing](#contributing)
- [License](#license)

## Services

| Service     | Image                      | Internal address         | Purpose                                          |
| ----------- | -------------------------- | ------------------------ | ------------------------------------------------ |
| `caddy`     | `caddy:2-alpine`           | publishes `80`, `443`, `2019` | Reverse proxy, TLS, auth, routing, admin API |
| `infinity`  | `michaelf34/infinity:latest` | `infinity:8080`        | Embeddings (configurable `EMBEDDING_MODEL`)      |
| `magnitude` | `magnitudedev/magnitude`   | `magnitude:10100`        | CPU inference API + browser app, state in `/data` |

The Magnitude service also publishes `${MAGNITUDE_BIND_ADDRESS:-127.0.0.1}:${MAGNITUDE_HOST_PORT:-10100}` (loopback by default) so the browser app can be reached directly. Only Caddy publishes a public interface in `public` and `openapi` modes; `infinity` remains reachable solely over the internal `reverse-proxy` Docker network.

## Exposure modes

`EXPOSURE_MODE` decides what the public domain serves.

| Mode | Command | Public surface (`https://PUBLIC_HOSTNAME/`) | Direct host port | Domain + TLS |
| --- | --- | --- | --- | --- |
| `public` (default) | `bash scripts/install.sh` | Browser app + inference API | `http://MAGNITUDE_BIND_ADDRESS:MAGNITUDE_HOST_PORT/` | required |
| `openapi` | `bash scripts/install.sh --expose openapi` | Inference API only (`/v1`, `/v1/embeddings`) | `http://MAGNITUDE_BIND_ADDRESS:MAGNITUDE_HOST_PORT/` | required |
| `internal` | `bash scripts/install.sh --expose internal` | none | `http://MAGNITUDE_BIND_ADDRESS:MAGNITUDE_HOST_PORT/` | not required |

In `public` mode the domain serves the browser app and the inference API, and the direct port is an additional (loopback-by-default) path to both.

In `openapi` mode Caddy still terminates TLS on `PUBLIC_HOSTNAME` and enforces the Endpoint API Key, but only the OpenAI-compatible API is routed there: `/v1/*` to Magnitude's chat/responses/models routes and `/v1/embeddings` to Infinity. The browser app is not served on the public domain; unmatched paths return `404` (and non-API paths still need the key, so they return `403` without it). The direct host port still serves the browser app and API, so sign in there with `MAGNITUDE_NETWORK_KEY`.

In `internal` mode the installer starts only `magnitude` and `infinity`, skips ACME/Caddy validation, and stops a Caddy container left over from a public/openapi deployment. `PUBLIC_HOSTNAME`, `ACME_EMAIL`, and `WILDCARD_REDIRECT_URL` are not required. The Caddy/HTTPS surface is not published, so the public API and embeddings are not externally reachable; Magnitude's own API is available on the internal host port.

The direct port is published in all modes and bound to `127.0.0.1` by default. Set `MAGNITUDE_BIND_ADDRESS` to an internal/LAN address to reach it from the internal network:

```bash
bash scripts/install.sh --expose internal \
  --magnitude-bind 192.168.1.20 --magnitude-port 10100
```

Magnitude's `MAGNITUDE_NETWORK_KEY` authorizes both inference and browser-app sign-in. The direct connection is plain HTTP: keep the loopback default and use an SSH tunnel, or restrict the port with a firewall. The container treats requests through the published port as coming from another device, so even an SSH-tunneled session must sign in with `MAGNITUDE_NETWORK_KEY`. `MAGNITUDE_ALLOWED_HOSTS` is only needed for additional DNS names; IP addresses and `localhost` are accepted automatically. With the loopback bind:

```bash
ssh -N -L 10100:127.0.0.1:10100 user@server
# then open http://127.0.0.1:10100/ and sign in with MAGNITUDE_NETWORK_KEY
```

## Routing

All routing lives in `Caddyfile` under the `PUBLIC_HOSTNAME` site block. The `EXPOSURE_MODE` selects one of the `(public)`, `(openapi)`, or `(internal)` snippets at parse time, so the same file covers every mode.

| Request path                 | Upstream    | Notes                                                       |
| ---------------------------- | ----------- | ----------------------------------------------------------- |
| `/v1/embeddings`             | `infinity`  | Passed through unchanged, existing embeddings behavior      |
| `/v1`, `/v1/*` (other)       | `magnitude` | `/v1` prefix rewritten to `/inference/v1`                   |
| `/inference`, `/inference/*` | `magnitude` | Browser app inference calls (same-origin, network key)      |
| `/rpc`, `/auth`, `/auth/*`, `/health` | `magnitude` | Browser app control, sign-in/sign-out, readiness   |
| Any other path               | `magnitude` | Browser app pages, `/assets/*`, `/favicon.svg`              |

Magnitude's OpenAI-compatible API lives under `/inference/v1`, so Caddy rewrites the public prefix:

```text
/v1/chat/completions  →  /inference/v1/chat/completions
/v1/responses         →  /inference/v1/responses
/v1/models            →  /inference/v1/models
```

The rewrite is a prefix match (`uri path_regexp ^/v1 /inference/v1`), not a substring replacement, so paths that merely contain `v1` are unaffected.

## Authentication

Two different keys are involved:

1. **Public client key** - `CADDY_INBOUND_KEY` (the Endpoint API Key), the Bearer token accepted by Caddy. Every request except paths in `CADDY_AUTH_EXEMPT_PATHS` must present it. The default exemption list keeps the Magnitude browser app working:

   ```dotenv
   CADDY_AUTH_EXEMPT_PATHS='/ /assets/* /favicon.svg /auth /auth/* /rpc /inference /inference/* /health'
   ```

   Those browser-app paths are exempt from the Bearer check but instead require HTTP Basic auth at Caddy: username `apikey` (hardcoded), password = `CADDY_INBOUND_KEY`. Browsers prompt for these credentials on first visit and cache them for the origin. The installer derives `CADDY_BASIC_AUTH_TOKEN`=`base64("apikey:<CADDY_INBOUND_KEY>")` from the endpoint key on every run, so rotating the endpoint key also changes the Basic password. After the Basic prompt, Magnitude's own session/network-key sign-in still applies inside the app. Requests already carrying the Magnitude network key as a Bearer token or `x-api-key` (the app's own inference calls) pass through the Basic check and are validated by Magnitude itself. The public API (`/v1/*`) and embeddings route keep using the Caddy key:

   ```http
   Authorization: Bearer <CADDY_INBOUND_KEY>
   ```

   `CADDY_AUTH_HEADER` defaults to `Authorization`, and `CADDY_AUTH_SCHEME` defaults to `Bearer`. The key is read from protected `.env`, passed to Caddy, and is not stored in `Caddyfile`. Treat it as a secret and rotate it if it has ever been shared.

2. **Backend network key** - `MAGNITUDE_NETWORK_KEY`. This is the key Magnitude expects. It is set via `.env`, passed to both the `magnitude` and `caddy` containers, and injected by Caddy on `OPENAI_PUBLIC_PREFIX` requests (default `/v1` and `/v1/*`; the separate embeddings route receives the inbound request's `Authorization` header unless separately configured):

   ```text
   Authorization: Bearer {env.MAGNITUDE_NETWORK_KEY}
   ```

   `MAGNITUDE_AUTH_HEADER` defaults to `Authorization`, and `MAGNITUDE_AUTH_SCHEME` defaults to `Bearer`. Caddy also removes any client-supplied `X-Api-Key` header on `OPENAI_PUBLIC_PREFIX` requests so clients cannot override the backend credential.

In short: public clients use `CADDY_INBOUND_KEY`, Magnitude itself validates the network key, and clients never need to know `MAGNITUDE_NETWORK_KEY`.

In `openapi` mode there is no browser-app surface on the public domain, so the Basic-auth flow does not apply. Every routed public path is the API: `/v1/*` requires the `CADDY_INBOUND_KEY` Bearer token, `/v1/embeddings` is proxied to Infinity, and all other paths return `404`. Paths in `CADDY_AUTH_EXEMPT_PATHS` still bypass the Bearer check in that mode, but they are not routed to Magnitude, so they cannot be used to reach the browser app through the domain.

> Note: the default `CADDY_AUTH_EXEMPT_PATHS` covers the browser app's assets, sign-in/sign-out, RPC, and inference paths, gated by the Basic auth above. If a future app version uses an additional same-origin path, it will be rejected until you add that Caddy path pattern to the list. Caddy matchers for `@embeddings` are ordered before `@openai_v1`, so `EMBEDDINGS_PUBLIC_PATH` should normally remain under `OPENAI_PUBLIC_PREFIX`.

## Configuration

On the target Ubuntu server, run the server-side Bash installer/deployer from this repository:

```bash
bash scripts/install.sh
```

The script reads process environment variables, merges an existing protected `.env`, applies documented defaults, validates values, generates missing `CADDY_INBOUND_KEY` and `MAGNITUDE_NETWORK_KEY`, writes `.env` atomically with mode `0600`, runs `docker compose config -q`, `caddy validate`, image pulls, and `docker compose up -d`. `EMBEDDING_MODEL` is always required. In `public` and `openapi` modes `PUBLIC_HOSTNAME`, `ACME_EMAIL`, and `WILDCARD_REDIRECT_URL` are also required and have no defaults; `internal` mode does not require them. Generated secrets are stored only in `.env`; in an interactive run with terminal output, a generated `CADDY_INBOUND_KEY` is shown once at the end as the **Endpoint API Key**. Unknown `.env` keys are retained. Re-runs preserve existing values and secrets; explicitly set environment variables override matching `.env` values. The one derived value, `MAGNITUDE_ALLOWED_HOSTS`, follows `PUBLIC_HOSTNAME` as described below.

Per-deployment values include:

```dotenv
EXPOSURE_MODE=public
MAGNITUDE_BIND_ADDRESS=127.0.0.1
MAGNITUDE_HOST_PORT=10100
PUBLIC_HOSTNAME=inference.example.com
ACME_EMAIL=ops@example.com
EMBEDDING_MODEL=<embedding-model-id>
COMPLETION_MODEL=
CADDY_INBOUND_KEY=<generated-random-value>
MAGNITUDE_NETWORK_KEY=<generated-random-value, 16-512 printable chars, no spaces>
MAGNITUDE_ALLOWED_HOSTS=inference.example.com
WILDCARD_REDIRECT_URL='https://example.com/?utm_source=website&utm_medium=redirection&utm_campaign=caddy'
WILDCARD_REDIRECT_CODE=temporary
```

In `public` mode, `MAGNITUDE_ALLOWED_HOSTS` tracks the resolved `PUBLIC_HOSTNAME` automatically:

- Unset - it is set to `PUBLIC_HOSTNAME`.
- Single hostname in `.env` - treated as derived. Change `PUBLIC_HOSTNAME` in `.env` and re-run the installer; the allowlist is re-derived, so the two keys cannot drift.
- Comma-separated list, or any value in the process environment - treated as an explicit allowlist and preserved across runs.

In `internal` mode the derived value is `localhost,127.0.0.1`; Magnitude accepts its IP addresses and `localhost` without an allowlist entry.

To pin extra hosts, pass a list explicitly:

```bash
MAGNITUDE_ALLOWED_HOSTS='inference.example.com,alias.example.com' bash scripts/install.sh
```

A single custom hostname that is not `PUBLIC_HOSTNAME` is still treated as derived, so use a list or an environment override if you need one pinned. `PUBLIC_HOSTNAME` must not include `https://`, a port, or a path. `CADDY_INBOUND_KEY` and `MAGNITUDE_NETWORK_KEY` are independent; neither should be shared between deployments. `.env.example` lists **all installer-supported variables**, including routing, Caddy, Compose, Infinity, Magnitude, image, port, volume, and rendering controls.

Example non-secret overrides:

```bash
PUBLIC_HOSTNAME=inference.example.com \
ACME_EMAIL=ops@example.com \
EMBEDDING_MODEL='<embedding-model-id>' \
WILDCARD_REDIRECT_URL='https://example.com/?utm_source=website&utm_medium=redirection&utm_campaign=caddy' \
bash scripts/install.sh
```

Do **not** put secrets on the command line. Supply `CADDY_INBOUND_KEY` or `MAGNITUDE_NETWORK_KEY`, if required, through a protected process environment or existing `.env`, not shell history. The script itself can generate secure random values without external key-generation commands.

Useful controls:

```bash
RENDER_ONLY=1 bash scripts/install.sh       # write/validate .env only
SKIP_PULL=1 bash scripts/install.sh         # do not pull images
SKIP_UP=1 bash scripts/install.sh           # validate but do not start
ROTATE_KEYS=1 bash scripts/install.sh       # rotate both generated secrets
ROTATE_CADDY_INBOUND_KEY=1 bash scripts/install.sh
ROTATE_MAGNITUDE_NETWORK_KEY=1 bash scripts/install.sh
EXPOSURE_MODE=public bash scripts/install.sh       # browser app + API on the domain
EXPOSURE_MODE=openapi bash scripts/install.sh      # inference API only on the domain
EXPOSURE_MODE=internal bash scripts/install.sh     # no domain/TLS; host port only
bash scripts/install.sh --pull-model <model-id-or-repo>
```

Rotation applies only to values not explicitly supplied in the process environment. Existing unknown `.env` keys are preserved. Review Docker Compose `.env` quoting for values containing punctuation; `WILDCARD_REDIRECT_URL`, which often contains `&`, should be quoted. `.gitignore`, `.env`, and `.vscode` upload exclusions must keep runtime secrets out of version control and SFTP sync. Recover the inbound client key by reading `CADDY_INBOUND_KEY` from protected `.env`, not by printing it in logs. `.env.example` uses placeholders, not real keys.

## Update configuration

`scripts/update.sh` edits an existing protected `.env` in place. Use it to change a few values, rotate a key, or repair the derived Basic token without re-running full onboarding:

```bash
bash scripts/update.sh --show          # common values; secrets are masked
bash scripts/update.sh --show-all      # every documented key; secrets are masked
bash scripts/update.sh                 # interactive menu (terminal only)
```

Update any documented configuration key directly:

```bash
bash scripts/update.sh \
  --set PUBLIC_HOSTNAME=inference.example.com \
  --set ACME_EMAIL=ops@example.com
bash scripts/update.sh --set EMBEDDING_MODEL=BAAI/bge-base-en-v1.5 --dry-run
```

Rotate or replace the two secrets without putting them in shell history:

```bash
bash scripts/update.sh --rotate endpoint      # Endpoint API Key
bash scripts/update.sh --rotate network       # Magnitude network key
bash scripts/update.sh --rotate all --apply
printf '%s\n' "$NEW_ENDPOINT_KEY" | \
  bash scripts/update.sh --endpoint-key-file - --apply
```

`CADDY_INBOUND_KEY` and `MAGNITUDE_NETWORK_KEY` cannot be changed with `--set`; use `--rotate-*` or `--endpoint-key-file` / `--network-key-file` (a file path, or `-` for one line on stdin). `CADDY_BASIC_AUTH_TOKEN` is never accepted as input: the script always re-derives it from `CADDY_INBOUND_KEY`.

The script mirrors the installer's validation behavior:

- only keys documented in `.env.example` are accepted; comments, ordering, and unknown `.env` keys are preserved;
- changed values are format-checked, `MAGNITUDE_ALLOWED_HOSTS` follows `PUBLIC_HOSTNAME` as described above, and the candidate `.env` is validated with `scripts/validate.sh` before the real file is touched;
- a timestamped backup (`<env>.bak.<UTC timestamp>`) is written with mode `0600`, and `.env` is replaced atomically with mode `0600`. Backups contain the same secrets as `.env`; protect or remove them like the original;
- nothing is deployed unless `--apply` (or `--yes`) is given, or deployment is confirmed in the interactive menu. Use `--no-apply`, `--dry-run`, `--non-interactive`, and `--no-print-secrets` for automation; `--pull` also pulls images.

Changed environment values reach containers only after recreation:

```bash
docker compose up -d              # not `docker compose restart`
```

Use `--env FILE` to operate on a different environment file. The update script's fixture tests need no Docker:

```bash
bash tests/update/run.sh
```

## Start

```bash
bash scripts/install.sh
```

Equivalently, after `scripts/install.sh --render-only` has produced a protected `.env`, you can run:

```bash
docker compose pull
docker compose up -d
```

Check status and logs:

```bash
docker compose ps
docker compose logs -f caddy magnitude
```

Caddy reads `${CADDYFILE_HOST_PATH:-./Caddyfile}` (mounted as `/etc/caddy/Caddyfile`) and its TLS state from the `caddy_data` volume. After editing only `Caddyfile`, apply it with:

```bash
docker compose exec caddy caddy reload --config /etc/caddy/Caddyfile
```

or `docker compose restart caddy`. If any environment value changed, use `docker compose up -d`; `restart` / `caddy reload` cannot inject changed environment variables into an already-running container.

## Choose and download a model

Two descriptive model variables control what gets loaded:

- **`EMBEDDING_MODEL`** - embeddings (Infinity / Hugging Face embedding model id). **Required; no default is set.** The installer passes this to Infinity as its model id. `INFINITY_SERVED_MODEL_NAME` (default `text-embedding-3-small`) is only the API-facing alias; it does not choose the underlying embedding model.
- **`COMPLETION_MODEL`** - completion/chat (Magnitude; model id, Hugging Face `owner/repo[:QUANT]`, or HF/link). The installer remembers it in `.env`, but Magnitude itself reads its downloaded-model registry from `magnitude_data`, not from a `COMPLETION_MODEL` container environment variable. Nothing is downloaded for Magnitude by default. `PULL_MODEL=1` (requires `COMPLETION_MODEL`), `--pull-model ID` (shorthand that sets both), and an interactive selection pull the chosen model; `COMPLETION_MODEL` alone only records the choice.

### Supported embedding models

`EMBEDDING_MODEL` accepts a Hugging Face model id. Infinity does not enforce a fixed allowlist, and this stack deliberately sets no default. Choose a checkpoint that matches your Infinity image, backend, and hardware. The interactive installer prints the list below and accepts a number, a short name, or a custom `owner/repo` id. The following are upstream Infinity-validated text-embedding examples - **not an exhaustive list, and not a recommendation of any single model**:

- `mixedbread-ai/mxbai-embed-large-v1`
- `WhereIsAI/UAE-Large-V1`
- `BAAI/bge-base-en-v1.5`
- `Alibaba-NLP/gte-large-en-v1.5`
- `jinaai/jina-embeddings-v2-base-code`
- `sentence-transformers/all-MiniLM-L6-v2`
- `intfloat/multilingual-e5-large-instruct`
- `intfloat/multilingual-e5-small`
- `jinaai/jina-embeddings-v3`
- `BAAI/bge-m3` (dense embeddings only)

Larger decoder-based checkpoints also work on CPU, but need substantially more RAM and time:

- `Alibaba-NLP/gte-Qwen2-1.5B-instruct`
- `Salesforce/SFR-Embedding-2_R`
- `Alibaba-NLP/gte-Qwen2-7B-instruct`

Beyond these examples, most Sentence Transformers models are supported. ONNX checkpoints (for example `Xenova/*`) generally need `INFINITY_ENGINE=optimum`, and some BERT checkpoints work with `INFINITY_ENGINE=ctranslate2`; `torch` is the default. Treat MTEB and the Infinity supported-models docs as candidate sources, not proof that a checkpoint runs on this CPU-only image.

Before choosing, check the model card and the documentation matching your `INFINITY_IMAGE` version:

- <https://github.com/michaelfeil/infinity/blob/main/libs/infinity_emb/README.md>
- <https://michaelfeil.eu/infinity/main/v3/docs/supported-models/>

Checkpoint-specific details matter:

- **Query/document prefixes or instructions** - e5, BGE, and instruct models often expect `query:` / `passage:` prefixes or instruction text. Apply them in the client; the served alias does not do it for you.
- **Backend, dtype, pooling, and revision** - some checkpoints require `INFINITY_TRUST_REMOTE_CODE=true`, a specific `INFINITY_REVISION`, pooling method, or dtype. Wrong settings can silently change embedding quality.
- **Memory and speed** - CPU throughput and RAM use vary by orders of magnitude. Decoder-based checkpoints are much slower than small BERT-family models.
- **Output dimensions and reindexing** - dimensions and similarity behavior differ between models. Changing `EMBEDDING_MODEL` invalidates existing vectors; re-embed and reindex any vector store built with the previous model.
- **Local checkpoints** - mount a model directory into the container and pass its in-container path if you do not want Infinity to download from Hugging Face.

The model choice depends on host CPU and RAM. **Interactive setup is the default when stdin is a terminal**, unless `--non-interactive` / `NON_INTERACTIVE=1`. The installer asks for `PUBLIC_HOSTNAME`, `ACME_EMAIL`, and `WILDCARD_REDIRECT_URL` (all required, with no defaults), prints the supported embedding-model list and asks for a choice, then asks which completion model to use. Values supplied by CLI or environment skip the matching prompt. `.env` values are shown as current choices but do not suppress interactive confirmation.

For `EMBEDDING_MODEL`, the interactive list is the validated examples above. Accepted selections:

- number from the printed list;
- short name or exact Hugging Face model id from the list;
- any other Hugging Face id (`owner/repo`), which is accepted verbatim;
- Enter keeps the current `.env` value when one exists.

For completion model selection in an interactive run, Magnitude is started first, then the installer offers recommendations for this machine from `magnitude models recommend` (live; verified shape is requested at runtime, not guaranteed here) or a short built-in fallback. Accepted selections:

- number from the printed list;
- short name (substring match, or `magnitude models search <query>` results);
- exact Magnitude model id;
- Hugging Face `owner/repo[:QUANT]`, or HF/link;
- `s` / `skip`, or Enter to keep current / not download.

Choose model selections directly. `--completion-model` records only; add `PULL_MODEL=1`, or use `--pull-model`, to download it:

```bash
# Record choices without pulling Magnitude
bash scripts/install.sh \
  --public-hostname inference.example.com \
  --acme-email ops@example.com \
  --wildcard-redirect-url 'https://example.com/' \
  --embedding-model <embedding-model-id> \
  --completion-model LiquidAI/LFM2.5-1.2B-Instruct-GGUF:Q8_0

# Choose embedding + pull completion in one run
bash scripts/install.sh \
  --public-hostname inference.example.com \
  --acme-email ops@example.com \
  --wildcard-redirect-url 'https://example.com/' \
  --embedding-model <embedding-model-id> \
  --pull-model LiquidAI/LFM2.5-1.2B-Instruct-GGUF:Q8_0
```

The `--pull-model ID` alias sets `COMPLETION_MODEL=ID` and `PULL_MODEL=1`. Cleaner automation form:

```bash
PUBLIC_HOSTNAME='inference.example.com' \
ACME_EMAIL='ops@example.com' \
WILDCARD_REDIRECT_URL='https://example.com/' \
COMPLETION_MODEL='LiquidAI/LFM2.5-1.2B-Instruct-GGUF:Q8_0' \
PULL_MODEL=1 EMBEDDING_MODEL='<embedding-model-id>' \
NON_INTERACTIVE=1 bash scripts/install.sh --non-interactive
```

A plain `bash scripts/install.sh` run in a terminal asks interactively. It also prompts for `PUBLIC_HOSTNAME`, `ACME_EMAIL`, `WILDCARD_REDIRECT_URL`, and `EMBEDDING_MODEL`, plus **Endpoint API Key** (`CADDY_INBOUND_KEY`) on first install or explicit rotation - leave it empty to auto-generate, and the generated value is shown once at the end when stdout is a terminal. Values already passed on the CLI/environment are not re-asked. Use `--public-hostname`, `--acme-email`, `--wildcard-redirect-url`, `--wildcard-redirect-code`, `--embedding-model`, `--completion-model`, or `--pull-model`, or the equivalent environment keys, to pre-answer them.

The downloaded model is stored in the `magnitude_data` volume, so it survives container restarts and recreations. Confirm it is registered:

```bash
docker compose exec magnitude magnitude models list
curl https://${PUBLIC_HOSTNAME}/v1/models \
  -H "Authorization: Bearer <CADDY_INBOUND_KEY>"
```

Skip `docker compose down -v` unless you intend to delete downloaded models and all Magnitude state.

## Client usage

```text
OpenAI base URL: https://${PUBLIC_HOSTNAME}/v1
API key:         <CADDY_INBOUND_KEY>
```

OpenAI SDK (Python):

```python
from openai import OpenAI

client = OpenAI(
    base_url="https://${PUBLIC_HOSTNAME}/v1",
    api_key="<CADDY_INBOUND_KEY>",
)

# Embeddings → infinity
emb = client.embeddings.create(
    model="text-embedding-3-small",
    input="hello world",
)
```

Chat, responses, and model listing go to Magnitude. Use the exact model id returned by `/v1/models`:

```python
chat = client.chat.completions.create(
    model="<model-id-from-/v1/models>",
    messages=[{"role": "user", "content": "Say hi in one sentence."}],
)
```

Equivalent `curl` calls:

```bash
curl https://${PUBLIC_HOSTNAME}/v1/embeddings \
  -H "Authorization: Bearer <CADDY_INBOUND_KEY>" \
  -H "Content-Type: application/json" \
  -d '{"model":"text-embedding-3-small","input":"hello"}'

curl https://${PUBLIC_HOSTNAME}/v1/chat/completions \
  -H "Authorization: Bearer <CADDY_INBOUND_KEY>" \
  -H "Content-Type: application/json" \
  -d '{"model":"<model-id>","messages":[{"role":"user","content":"hello"}]}'
```

### Browser app

Open `https://${PUBLIC_HOSTNAME}/` in a browser. The app is served by the same Magnitude instance. Access is two steps:

1. **HTTP Basic prompt (Caddy):** username `apikey`, password = `CADDY_INBOUND_KEY` (the Endpoint API Key). The browser caches these for the origin, so the app's assets and same-origin calls reuse them.
2. **Magnitude sign-in (in the app):** `MAGNITUDE_NETWORK_KEY` (not the Endpoint API Key).

Equivalently from a shell: `curl -u "apikey:<CADDY_INBOUND_KEY>" https://${PUBLIC_HOSTNAME}/`. The default `CADDY_AUTH_EXEMPT_PATHS` exempts the app's assets, `/auth` and `/auth/*`, `/rpc`, and `/inference` and `/inference/*` from the Bearer check; those paths require the Basic credentials above, and Magnitude still enforces its own session and network-key auth on them. Basic auth is only safe over HTTPS, which is how the site is served.

### Service-to-service access

Inside the `reverse-proxy` network, other containers can call Magnitude directly:

```text
OpenAI-compatible: http://magnitude:10100/inference/v1
Anthropic-style:   http://magnitude:10100/inference/anthropic
```

Requests must include `Authorization: Bearer $MAGNITUDE_NETWORK_KEY`.

## CPU-only behavior

The `magnitude` service intentionally has:

- no `deploy.resources.reservations.devices` / NVIDIA configuration
- no GPU device mappings or driver capabilities
- no Vulkan or CUDA mounts

CPU inference is the only supported mode for this stack. Memory is unconstrained by default; `MAGNITUDE_MEM_LIMIT=0` preserves that, and a value such as `8g` can be set only after checking the selected model's requirements. Infinity retains its existing `cap_add: SYS_ADMIN` setting; this task does not remove or reclassify it.

## Verification

Quick checks after startup:

```bash
# Models served by Magnitude (requires auth)
curl -sS https://${PUBLIC_HOSTNAME}/v1/models \
  -H "Authorization: Bearer <CADDY_INBOUND_KEY>"

# Auth must be enforced
curl -sS -o /dev/null -w '%{http_code}\n' https://${PUBLIC_HOSTNAME}/v1/models
# expect 403

# Embeddings must still be served by infinity
curl -sS https://${PUBLIC_HOSTNAME}/v1/embeddings \
  -H "Authorization: Bearer <CADDY_INBOUND_KEY>" \
  -H "Content-Type: application/json" \
  -d '{"model":"text-embedding-3-small","input":"routing check"}'
```

Validate the Caddyfile without running the stack:

```bash
docker compose exec caddy caddy validate --config /etc/caddy/Caddyfile
```

### Validate environment consistency

Run this after editing `.env` by hand, rotating keys, changing the hostname, or upgrading images. It is read-only, does not source `.env`, and never prints secret values:

```bash
bash scripts/validate.sh            # check .env
bash scripts/validate.sh --strict   # treat warnings as failures
bash scripts/validate.sh --deep     # also compare installer defaults with .env.example
bash scripts/validate.sh --docker   # also run compose config and caddy validate
```

It verifies the derived Basic token (`base64("apikey:<CADDY_INBOUND_KEY>")`), independent secrets, `MAGNITUDE_ALLOWED_HOSTS` tracking `PUBLIC_HOSTNAME`, upstreams matching their containers and ports, the Caddy admin port, published port collisions, routing-prefix shadowing, the browser-app exemption set (and that the public API is **not** exempt), the CPU-only contract, and drift between `Caddyfile`, `docker-compose.yml`, `scripts/install.sh`, and `.env.example`. Exit status is `0` when consistent, `1` on errors (or on warnings with `--strict`), and `2` on usage errors.

The validator's own fixture tests need no Docker:

```bash
bash tests/validate/run.sh
```

## Upgrades and persistence

- Pin the Magnitude image to a release tag for reproducible deployments:

  ```dotenv
  MAGNITUDE_IMAGE=magnitudedev/magnitude:<tag>
  ```

  `CADDY_IMAGE`, `INFINITY_IMAGE`, `MAGNITUDE_IMAGE`, restart policies, and image-related settings can be changed through `.env`; re-run `bash scripts/install.sh`.
- Upgrade with `docker compose pull && docker compose up -d`.
- Re-running `bash scripts/install.sh` upgrades an unmodified older `.env` that still has both `CADDY_AUTH_EXEMPT_PATHS='/'` and `CADDY_LOG_CREDENTIALS=log_credentials`: it replaces them with the browser-app path defaults and no credential logging. Change either value yourself and it is preserved as-is on later runs.
- Re-running `bash scripts/install.sh` re-derives `CADDY_BASIC_AUTH_TOKEN` from the current `CADDY_INBOUND_KEY`, so rotating the endpoint key also changes the browser-app Basic password (`apikey` / Endpoint API Key). Manually editing `CADDY_INBOUND_KEY` in `.env` without re-running the installer leaves the token stale - browser-app paths then return `401` until you re-run it or `bash scripts/update.sh`. `bash scripts/update.sh --show` flags a stale token.
- Magnitude keeps models and state in `magnitude_data:/data`. Back up that volume before upgrading across versions, in case the schema changes.
- `caddy_data` holds certificates; deleting it triggers fresh certificate issuance.

## Troubleshooting

| Symptom                                    | Likely cause                                                        |
| ------------------------------------------ | ------------------------------------------------------------------- |
| `403 Valid API Key Required`               | Missing or wrong `Authorization: Bearer` header                     |
| `502` on `/v1/*`                           | `magnitude` not running; check `docker compose logs magnitude`      |
| Chat works, embeddings fail                | infinity unhealthy or its model still loading                       |
| `404` on chat after a valid `/v1/models`   | No model downloaded yet; run `magnitude models pull`                |
| Browser app `404` on the public domain       | `EXPOSURE_MODE=openapi` serves only `/v1/*`; use the direct host port for the app |
| Browser app loads but API calls fail       | `MAGNITUDE_NETWORK_KEY` missing from the `magnitude`/`caddy` env    |
| Browser app JS/CSS return `403`            | App path missing from `CADDY_AUTH_EXEMPT_PATHS`                     |
| Browser app repeatedly prompts / `401` at `/` | Wrong Basic credentials (username `apikey`, password = Endpoint API Key), or stale `CADDY_BASIC_AUTH_TOKEN` after manually editing `CADDY_INBOUND_KEY` - re-run `bash scripts/install.sh` |
| `421 Invalid Host header`                  | Direct access used a custom hostname not listed in `MAGNITUDE_ALLOWED_HOSTS` |
| Port `10100` already in use                | Another Magnitude instance owns the port; set `MAGNITUDE_HOST_PORT` (e.g. `--magnitude-port 10101`) |
| Internal URL unreachable                   | `EXPOSURE_MODE=internal` with `MAGNITUDE_BIND_ADDRESS=127.0.0.1` is only reachable on the host or via SSH tunnel |
| TLS errors                                 | Caddy can't reach Let's Encrypt; check ports 80/443 and DNS          |

## Security notes

Found a vulnerability? Report it privately via [SECURITY.md](SECURITY.md), not in a public issue.

- `Caddyfile` contains no secret. `.env` contains `CADDY_INBOUND_KEY`, `MAGNITUDE_NETWORK_KEY`, `CADDY_BASIC_AUTH_TOKEN` (base64 of `apikey:<CADDY_INBOUND_KEY>` - secret-equivalent, since it decodes to the endpoint key), and any secrets supplied for other configured tools; keep it out of version control and SFTP sync, restrict file permissions to `0600`, and restrict repository/remote permissions.
- `.gitignore` excludes runtime `.env`, temporary files, backups, and logs while retaining `.env.example`. The checked-in `.vscode/sftp.json` exclusions should not upload `.env` or rendered secrets.
- Any key that was ever stored in plaintext in `Caddyfile`, uploaded, logged, backed up, or shared must be treated as exposed. Replace it, run `ROTATE_CADDY_INBOUND_KEY=1 bash scripts/install.sh`, update all clients, and verify the old key receives `CADDY_BLOCKED_MESSAGE` with `CADDY_BLOCKED_STATUS`. Do not print old key values or paste either key into logs, tickets, or chat; the interactive installer prints only the newly generated key once in its terminal summary. Remove old secret material from Caddy `caddy_config` autosave, backups, and logs after verifying reload; preserve `caddy_data` certificates unless intentionally resetting them. `CADDY_LOG_CREDENTIALS` is empty by default, so request credentials are not logged; setting it to `log_credentials` restores credential logging. Review existing logs for credentials. Caddy `admin` and host port `2019`, when published, must not be exposed to untrusted networks.
- `infinity` is never exposed on a host port. In `public` and `openapi` modes only Caddy is reachable from outside Docker; `openapi` restricts even that to the inference API. The `magnitude` browser app is published on `MAGNITUDE_BIND_ADDRESS:MAGNITUDE_HOST_PORT` (loopback by default) in every mode; binding it to `0.0.0.0` exposes the app and API over plain HTTP and must be firewalled. `CADDY_ADMIN_BIND_ADDRESS`, `CADDY_HTTP_BIND_ADDRESS`, and `CADDY_HTTPS_BIND_ADDRESS` can restrict Caddy listeners.
- Shell commands shown here avoid printing `.env`; do not run `docker compose config` without `-q`, `caddy adapt`, `set -x`, or `docker logs` in contexts where secrets must not appear. Rotate `MAGNITUDE_NETWORK_KEY` separately with `ROTATE_MAGNITUDE_NETWORK_KEY=1`; it is not exposed to public clients.

## Known gaps

- Original configuration checks included Compose YAML parsing, `caddy validate`, and routing tests with stub upstreams. The installer changes in this checkout have been checked with `bash -n`, `RENDER_ONLY`, idempotence, permissions, rendering, and `scripts/validate.sh` fixture tests only; Docker, Caddy, container startup, image pulls, live Caddyfile adaptation, Magnitude model inference, TLS issuance, and end-to-end routing still require testing on the target server.
- The Magnitude image is configurable (`MAGNITUDE_IMAGE`) but currently unpinned; pin a tag before relying on it in production. Similarly, consider pinning `CADDY_IMAGE` and `INFINITY_IMAGE`.

## Contributing

Contributions are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) for the repository layout, test commands, and style. Please report security issues privately per [SECURITY.md](SECURITY.md), not in a public issue.

## License

[MIT](LICENSE) © jampuk
