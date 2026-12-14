#!/usr/bin/env bash
#
# Server-side installer/deployer for the CPU-only inference stack.
#
# Run on the target Ubuntu host, in a checkout of this repository:
#   bash scripts/install.sh
#
# Configuration comes from already-set environment variables, an existing .env,
# or safe defaults. Secrets are read from the environment / protected .env and
# generated when absent. In an interactive run, a generated CADDY_INBOUND_KEY is
# shown once in the final summary. Unknown .env keys are retained.

set -Eeuo pipefail
umask 077

export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd -- "$SCRIPT_DIR/.." && pwd)}"
ENV_FILE="${ENV_FILE:-$REPO_ROOT/.env}"
COMPOSE_FILE="${COMPOSE_FILE:-$REPO_ROOT/docker-compose.yml}"

# Shared dotenv parsing, format validators, and the derived Basic auth token.
# scripts/validate.sh sources the same helpers so the two scripts cannot drift.
# shellcheck source=lib/env.sh
source "$SCRIPT_DIR/lib/env.sh"

RENDER_ONLY="${RENDER_ONLY:-0}"
SKIP_PULL="${SKIP_PULL:-0}"
SKIP_UP="${SKIP_UP:-0}"
ROTATE_KEYS="${ROTATE_KEYS:-0}"
ROTATE_CADDY_INBOUND_KEY="${ROTATE_CADDY_INBOUND_KEY:-0}"
ROTATE_MAGNITUDE_NETWORK_KEY="${ROTATE_MAGNITUDE_NETWORK_KEY:-0}"
PULL_MODEL="${PULL_MODEL:-0}"
NON_INTERACTIVE="${NON_INTERACTIVE:-0}"

KEYS=(
  # Exposure
  EXPOSURE_MODE
  MAGNITUDE_BIND_ADDRESS
  MAGNITUDE_HOST_PORT

  # Public routing / Caddy
  PUBLIC_HOSTNAME
  ACME_EMAIL
  CADDY_INBOUND_KEY
  MAGNITUDE_NETWORK_KEY
  WILDCARD_REDIRECT_URL
  WILDCARD_REDIRECT_CODE
  CADDY_ADMIN
  CADDY_LOG_OUTPUT
  CADDY_LOG_FORMAT
  CADDY_LOG_LEVEL
  CADDY_METRICS
  CADDY_LOG_CREDENTIALS
  CADDY_BLOCKED_MESSAGE
  CADDY_BLOCKED_STATUS
  CADDY_AUTH_HEADER
  CADDY_AUTH_SCHEME
  CADDY_AUTH_EXEMPT_PATHS
  CADDY_BASIC_AUTH_TOKEN
  EMBEDDINGS_PUBLIC_PATH
  INFINITY_UPSTREAM
  OPENAI_PUBLIC_PREFIX
  MAGNITUDE_API_PREFIX
  MAGNITUDE_UPSTREAM
  MAGNITUDE_AUTH_HEADER
  MAGNITUDE_AUTH_SCHEME
  MAGNITUDE_ALLOWED_HOSTS
  COMPLETION_MODEL
  CADDY_IMAGE
  CADDY_CONTAINER_NAME
  CADDY_RESTART_POLICY
  CADDY_HTTP_BIND_ADDRESS
  CADDY_HTTP_HOST_PORT
  CADDY_HTTPS_BIND_ADDRESS
  CADDY_HTTPS_HOST_PORT
  CADDY_ADMIN_BIND_ADDRESS
  CADDY_ADMIN_HOST_PORT
  CADDYFILE_HOST_PATH
  CADDY_DATA_VOLUME
  CADDY_CONFIG_VOLUME
  LOCALTIME_PATH

  # Docker Compose
  COMPOSE_PROJECT_NAME
  COMPOSE_PROFILES
  DOCKER_NETWORK_NAME
  DOCKER_NETWORK_DRIVER

  # Infinity
  INFINITY_IMAGE
  INFINITY_CONTAINER_NAME
  INFINITY_RESTART_POLICY
  EMBEDDING_MODEL
  INFINITY_SERVED_MODEL_NAME
  INFINITY_REVISION
  INFINITY_DTYPE
  INFINITY_ANONYMOUS_USAGE_STATS
  DO_NOT_TRACK
  INFINITY_LOG_LEVEL
  INFINITY_BATCH_SIZE
  INFINITY_TRUST_REMOTE_CODE
  INFINITY_MODEL_WARMUP
  INFINITY_VECTOR_DISK_CACHE
  INFINITY_ENGINE
  INFINITY_DEVICE
  INFINITY_DEVICE_ID
  INFINITY_LENGTHS_VIA_TOKENIZE
  INFINITY_EMBEDDING_DTYPE
  INFINITY_POOLING_METHOD
  INFINITY_COMPILE
  INFINITY_BETTERTRANSFORMER
  INFINITY_PRELOAD_ONLY
  INFINITY_HOST
  INFINITY_PORT
  INFINITY_URL_PREFIX
  INFINITY_REDIRECT_SLASH
  INFINITY_PERMISSIVE_CORS
  INFINITY_PROXY_ROOT_PATH
  INFINITY_QUEUE_SIZE
  INFINITY_MAX_CLIENT_BATCH_SIZE
  INFINITY_ONNX_DISABLE_OPTIMIZE
  INFINITY_ONNX_DO_NOT_PREFER_QUANTIZED

  # Magnitude
  MAGNITUDE_IMAGE
  MAGNITUDE_CONTAINER_NAME
  MAGNITUDE_RESTART_POLICY
  MAGNITUDE_DATA_VOLUME
  MAGNITUDE_MEM_LIMIT

  # Script modes (normally passed in the process environment, not written by render)
  RENDER_ONLY
  SKIP_PULL
  SKIP_UP
  ROTATE_KEYS
  ROTATE_CADDY_INBOUND_KEY
  ROTATE_MAGNITUDE_NETWORK_KEY
  PULL_MODEL
  ENV_FILE
  COMPOSE_FILE
  REPO_ROOT
)

# Keys written to .env. Script-only controls remain in the process environment
# unless already present in an existing .env; unknown keys are preserved.
OUTPUT_KEYS=(
  EXPOSURE_MODE
  MAGNITUDE_BIND_ADDRESS
  MAGNITUDE_HOST_PORT
  PUBLIC_HOSTNAME
  ACME_EMAIL
  CADDY_INBOUND_KEY
  MAGNITUDE_NETWORK_KEY
  WILDCARD_REDIRECT_URL
  WILDCARD_REDIRECT_CODE
  CADDY_ADMIN
  CADDY_LOG_OUTPUT
  CADDY_LOG_FORMAT
  CADDY_LOG_LEVEL
  CADDY_METRICS
  CADDY_LOG_CREDENTIALS
  CADDY_BLOCKED_MESSAGE
  CADDY_BLOCKED_STATUS
  CADDY_AUTH_HEADER
  CADDY_AUTH_SCHEME
  CADDY_AUTH_EXEMPT_PATHS
  CADDY_BASIC_AUTH_TOKEN
  EMBEDDINGS_PUBLIC_PATH
  INFINITY_UPSTREAM
  OPENAI_PUBLIC_PREFIX
  MAGNITUDE_API_PREFIX
  MAGNITUDE_UPSTREAM
  MAGNITUDE_AUTH_HEADER
  MAGNITUDE_AUTH_SCHEME
  MAGNITUDE_ALLOWED_HOSTS
  COMPLETION_MODEL
  CADDY_IMAGE
  CADDY_CONTAINER_NAME
  CADDY_RESTART_POLICY
  CADDY_HTTP_BIND_ADDRESS
  CADDY_HTTP_HOST_PORT
  CADDY_HTTPS_BIND_ADDRESS
  CADDY_HTTPS_HOST_PORT
  CADDY_ADMIN_BIND_ADDRESS
  CADDY_ADMIN_HOST_PORT
  CADDYFILE_HOST_PATH
  CADDY_DATA_VOLUME
  CADDY_CONFIG_VOLUME
  LOCALTIME_PATH
  COMPOSE_PROJECT_NAME
  COMPOSE_PROFILES
  DOCKER_NETWORK_NAME
  DOCKER_NETWORK_DRIVER
  INFINITY_IMAGE
  INFINITY_CONTAINER_NAME
  INFINITY_RESTART_POLICY
  EMBEDDING_MODEL
  INFINITY_SERVED_MODEL_NAME
  INFINITY_REVISION
  INFINITY_DTYPE
  INFINITY_ANONYMOUS_USAGE_STATS
  DO_NOT_TRACK
  INFINITY_LOG_LEVEL
  INFINITY_BATCH_SIZE
  INFINITY_TRUST_REMOTE_CODE
  INFINITY_MODEL_WARMUP
  INFINITY_VECTOR_DISK_CACHE
  INFINITY_ENGINE
  INFINITY_DEVICE
  INFINITY_DEVICE_ID
  INFINITY_LENGTHS_VIA_TOKENIZE
  INFINITY_EMBEDDING_DTYPE
  INFINITY_POOLING_METHOD
  INFINITY_COMPILE
  INFINITY_BETTERTRANSFORMER
  INFINITY_PRELOAD_ONLY
  INFINITY_HOST
  INFINITY_PORT
  INFINITY_URL_PREFIX
  INFINITY_REDIRECT_SLASH
  INFINITY_PERMISSIVE_CORS
  INFINITY_PROXY_ROOT_PATH
  INFINITY_QUEUE_SIZE
  INFINITY_MAX_CLIENT_BATCH_SIZE
  INFINITY_ONNX_DISABLE_OPTIMIZE
  INFINITY_ONNX_DO_NOT_PREFER_QUANTIZED
  MAGNITUDE_IMAGE
  MAGNITUDE_CONTAINER_NAME
  MAGNITUDE_RESTART_POLICY
  MAGNITUDE_DATA_VOLUME
  MAGNITUDE_MEM_LIMIT
)

declare -A KNOWN=()
declare -A EXISTING=()
declare -A ENV_RAW=()
declare -A CONFIG=()
UNKNOWN_LINES=()

for key in "${KEYS[@]}"; do
  KNOWN[$key]=1
done

TMP_FILE=""
trap 'if [[ -n ${TMP_FILE-} ]]; then rm -f -- "$TMP_FILE"; fi' EXIT

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

# Bind the shared library's failure hook to install.sh's fail-fast behavior.
env_error() { die "$@"; }

is_true() {
  case "${1,,}" in
    1|true|yes|y|on) return 0 ;;
    *) return 1 ;;
  esac
}

usage() {
  cat <<'EOF'
Usage: bash scripts/install.sh [options]

Run on the target server. Configuration can also be supplied through environment
variables or an existing ENV_FILE. See .env.example for every supported key.

Options:
  --render-only       Validate and write .env, but do not run Docker Compose
  --skip-pull         Do not run `docker compose pull`
  --skip-up           Do not run `docker compose up -d`
  --rotate-keys       Generate new CADDY_INBOUND_KEY and MAGNITUDE_NETWORK_KEY
                      (unless matching keys were explicitly supplied in env)
  --rotate-caddy-key
                      Generate a new CADDY_INBOUND_KEY
  --rotate-magnitude-key
                      Generate a new MAGNITUDE_NETWORK_KEY

  Configuration shortcuts (equivalent environment variables in parentheses):
  --expose MODE       public  = Caddy + TLS on PUBLIC_HOSTNAME; browser app and
                                inference API are on the public domain
                      openapi = Caddy + TLS on PUBLIC_HOSTNAME; only the
                                inference API is public (browser app stays on
                                the host port)
                      internal = Magnitude only on a host port; no domain/TLS
                                (EXPOSURE_MODE; default public)
  --magnitude-bind ADDR
                      Host bind address for direct Magnitude access
                      (MAGNITUDE_BIND_ADDRESS; default 127.0.0.1)
  --magnitude-port PORT
                      Host port for direct Magnitude access
                      (MAGNITUDE_HOST_PORT; default 10100)
  --public-hostname NAME
                      Public hostname (PUBLIC_HOSTNAME)
  --acme-email EMAIL  ACME contact email (ACME_EMAIL)
  --wildcard-redirect-url URL
                      Wildcard redirect target (WILDCARD_REDIRECT_URL)
  --wildcard-redirect-code CODE
                      Wildcard redirect code (WILDCARD_REDIRECT_CODE)
  --embedding-model ID
                      Required embedding model id (EMBEDDING_MODEL)
  --completion-model ID
                      Completion model id/repo (COMPLETION_MODEL)
  --pull-model ID     Alias for --completion-model ID plus PULL_MODEL=1;
                      run `magnitude models pull ID` after startup

  --non-interactive   Never prompt; required values must come from env/CLI
  --yes               Alias for --non-interactive
  --help              Show this help

Interactive setup:
  When stdin is a terminal and --non-interactive was not given, the exposure
  mode is prompted first (default public). In public and openapi modes
  PUBLIC_HOSTNAME, ACME_EMAIL, and WILDCARD_REDIRECT_URL are required and have
  no defaults; in internal mode those domain values are not required.
  EMBEDDING_MODEL is required: pick from the printed supported-model list by
  number or short name, or type a Hugging Face model id. On first install (or
  explicit rotation),
  Endpoint API Key is prompted for CADDY_INBOUND_KEY; leave it empty to generate
  one, which is shown once at the end (only when stdout is a terminal). An
  interactive run with no completion model selected offers recommended models
  (live from Magnitude when available, otherwise a short built-in fallback);
  pick a number, short name, model id, HF repo, or link, or choose skip.

Useful environment controls:
  RENDER_ONLY=1 SKIP_PULL=1 SKIP_UP=1
  ROTATE_KEYS=1 ROTATE_CADDY_INBOUND_KEY=1 ROTATE_MAGNITUDE_NETWORK_KEY=1
  EXPOSURE_MODE=public|openapi|internal MAGNITUDE_BIND_ADDRESS=127.0.0.1
  MAGNITUDE_HOST_PORT=10100
  ENV_FILE=/path/to/.env COMPOSE_FILE=/path/to/docker-compose.yml
  COMPOSE_PROJECT_NAME=name COMPOSE_PROFILES=profile
  PULL_MODEL=1 COMPLETION_MODEL=...
  NON_INTERACTIVE=1

Secrets are read from CADDY_INBOUND_KEY, MAGNITUDE_NETWORK_KEY, existing
protected .env, or generated randomly. Do not pass secrets in shell command-line
arguments, and do not enable shell xtrace while using this script. The
Endpoint API Key is shown once at the end only when generated interactively.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --render-only) RENDER_ONLY=1 ;;
    --skip-pull) SKIP_PULL=1 ;;
    --skip-up) SKIP_UP=1 ;;
    --rotate-keys) ROTATE_KEYS=1 ;;
    --rotate-caddy-key) ROTATE_CADDY_INBOUND_KEY=1 ;;
    --rotate-magnitude-key) ROTATE_MAGNITUDE_NETWORK_KEY=1 ;;
    --pull-model)
      PULL_MODEL=1
      [[ $# -ge 2 ]] || die '--pull-model requires a model id'
      COMPLETION_MODEL=$2
      shift
      ;;
    --completion-model)
      [[ $# -ge 2 ]] || die '--completion-model requires a model id'
      COMPLETION_MODEL=$2
      shift
      ;;
    --embedding-model)
      [[ $# -ge 2 ]] || die '--embedding-model requires a model id'
      EMBEDDING_MODEL=$2
      shift
      ;;
    --expose)
      [[ $# -ge 2 ]] || die '--expose requires public, openapi, or internal'
      EXPOSURE_MODE=$2
      shift
      ;;
    --magnitude-bind)
      [[ $# -ge 2 ]] || die '--magnitude-bind requires an address'
      MAGNITUDE_BIND_ADDRESS=$2
      shift
      ;;
    --magnitude-port)
      [[ $# -ge 2 ]] || die '--magnitude-port requires a port'
      MAGNITUDE_HOST_PORT=$2
      shift
      ;;
    --public-hostname)
      [[ $# -ge 2 ]] || die '--public-hostname requires a hostname'
      PUBLIC_HOSTNAME=$2
      shift
      ;;
    --acme-email)
      [[ $# -ge 2 ]] || die '--acme-email requires an email address'
      ACME_EMAIL=$2
      shift
      ;;
    --wildcard-redirect-url)
      [[ $# -ge 2 ]] || die '--wildcard-redirect-url requires a URL'
      WILDCARD_REDIRECT_URL=$2
      shift
      ;;
    --wildcard-redirect-code)
      [[ $# -ge 2 ]] || die '--wildcard-redirect-code requires a code'
      WILDCARD_REDIRECT_CODE=$2
      shift
      ;;
    --non-interactive) NON_INTERACTIVE=1 ;;
    --yes|-y) NON_INTERACTIVE=1 ;;
    --help|-h) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
  shift
done

if is_true "$RENDER_ONLY"; then RENDER_ONLY=1; else RENDER_ONLY=0; fi
if is_true "$SKIP_PULL"; then SKIP_PULL=1; else SKIP_PULL=0; fi
if is_true "$SKIP_UP"; then SKIP_UP=1; else SKIP_UP=0; fi
if is_true "$ROTATE_KEYS"; then ROTATE_KEYS=1; else ROTATE_KEYS=0; fi
if is_true "$ROTATE_CADDY_INBOUND_KEY"; then ROTATE_CADDY_INBOUND_KEY=1; else ROTATE_CADDY_INBOUND_KEY=0; fi
if is_true "$ROTATE_MAGNITUDE_NETWORK_KEY"; then ROTATE_MAGNITUDE_NETWORK_KEY=1; else ROTATE_MAGNITUDE_NETWORK_KEY=0; fi
if is_true "$PULL_MODEL"; then PULL_MODEL=1; else PULL_MODEL=0; fi
if is_true "$NON_INTERACTIVE"; then NON_INTERACTIVE=1; else NON_INTERACTIVE=0; fi
if [[ -v EXPOSURE_MODE ]]; then
  case "${EXPOSURE_MODE,,}" in
    ''|public|p) EXPOSURE_MODE=public ;;
    openapi|open-api|api) EXPOSURE_MODE=openapi ;;
    internal|private|i) EXPOSURE_MODE=internal ;;
    *) die 'EXPOSURE_MODE must be public, openapi, or internal' ;;
  esac
fi

INTERACTIVE=0
if ! (( NON_INTERACTIVE )) && [[ -t 0 ]]; then INTERACTIVE=1; fi

COMPLETION_MODEL_PENDING=0
MODEL_IDS=()
MODEL_LABELS=()

read_existing_env() {
  env_file_parse "$ENV_FILE" EXISTING ENV_RAW UNKNOWN_LINES KNOWN
}

pick() {
  local key=$1
  local default=${2-}

  if [[ -v $key ]]; then
    printf '%s' "${!key}"
    return
  fi
  if [[ -v EXISTING[$key] ]]; then
    printf '%s' "${EXISTING[$key]}"
    return
  fi
  printf '%s' "$default"
}

pick_nonempty() {
  local key=$1
  local default=${2-}
  local value
  value=$(pick "$key" "$default")
  if [[ -n $value ]]; then printf '%s' "$value"; else printf '%s' "$default"; fi
}

# ---- Interactive setup + completion-model selection -------------------------

prompt_required() {
  local key=$1
  local label=$2
  local default=${3-}
  local answer=

  if [[ -v $key ]]; then return 0; fi
  if ! (( INTERACTIVE )); then return 0; fi

  while :; do
    printf '\n%s\n  [%s]: ' "$label" "${default:-required}" >&2
    IFS= read -r answer || die 'input closed while reading a required value'
    [[ -n $answer ]] || answer=$default
    if [[ -n $answer ]]; then break; fi
    printf '  A value is required.\n' >&2
  done
  printf -v "$key" '%s' "$answer"
}

prompt_secret_value() {
  local key=$1
  local label=$2
  local answer=

  if [[ -v $key ]]; then return 0; fi
  if ! (( INTERACTIVE )); then return 0; fi

  printf '\n%s\n  [leave empty to generate]: ' "$label" >&2
  IFS= read -rs answer || answer=
  printf '\n' >&2
  if [[ -n $answer ]]; then
    printf -v "$key" '%s' "$answer"
  fi
}

prompt_exposure_mode() {
  local current=${EXISTING[EXPOSURE_MODE]:-public}
  local answer=

  [[ -v EXPOSURE_MODE ]] && return 0
  (( INTERACTIVE )) || return 0

  while :; do
    printf '\nExposure mode\n' >&2
    printf '  public   - web app + inference API on PUBLIC_HOSTNAME via Caddy + TLS\n' >&2
    printf '  openapi  - inference API only on PUBLIC_HOSTNAME via Caddy + TLS\n' >&2
    printf '  internal - Magnitude only on a host port; no domain, no TLS\n' >&2
    printf 'Choice [%s]: ' "$current" >&2
    IFS= read -r answer || answer=
    [[ -n $answer ]] || answer=$current
    case "${answer,,}" in
      public|p) EXPOSURE_MODE=public; return 0 ;;
      openapi|open-api|api) EXPOSURE_MODE=openapi; return 0 ;;
      internal|private|i) EXPOSURE_MODE=internal; return 0 ;;
    esac
    printf '  Enter public, openapi, or internal.\n' >&2
  done
}

json_model_rows() {
  command -v python3 >/dev/null 2>&1 || return 1
  python3 -c '
import json,sys
try:
    doc=json.load(sys.stdin)
except Exception:
    sys.exit(1)
if isinstance(doc,dict) and doc.get("error"):
    sys.exit(1)
def find_list(d):
    if isinstance(d,list): return d
    if isinstance(d,dict):
        for k in ("results","models","recommendations","recommend","recommended","data","items","output"):
            v=d.get(k)
            if isinstance(v,list): return v
        for v in d.values():
            r=find_list(v)
            if r: return r
    return []
def txt(v):
    if isinstance(v,str): return v.strip()
    if isinstance(v,(int,float)): return str(v)
    return ""
def first_id(m):
    for k in ("id","modelId","model_id","model-id","name","model","repo","repoId","repo_id","repository","reference","ref","hfRepo","hf_repo","source","value"):
        v=m.get(k)
        if isinstance(v,str) and v.strip(): return v.strip()
        if isinstance(v,dict):
            for kk in ("id","name","repo","repoId","repo_id","reference","ref","value"):
                x=txt(v.get(kk))
                if x: return x
    return ""
def label_of(m,idv):
    label=""
    for k in ("displayName","display_name","label","title","shortName","short_name","modelName","model_name","name","repo","repository","id"):
        x=txt(m.get(k))
        if x: label=x; break
    if not label: label=idv
    extra=""
    rec=m.get("recommended")
    if isinstance(rec,dict):
        for k in ("label","name","quant","quantization","id","variant"):
            x=txt(rec.get(k))
            if x: extra=x; break
    if not extra:
        for k in ("quant","quantization","size","format"):
            x=txt(m.get(k))
            if x: extra=x; break
    if extra and extra not in label: label=label + " — " + extra
    return label.replace("\t"," ").replace("\n"," ")
for m in find_list(doc):
    if not isinstance(m,dict): continue
    idv=first_id(m)
    if not idv: continue
    idv=idv.replace("\t"," ").replace("\n"," ")
    print(idv + "\t" + label_of(m,idv))
'
}

populate_model_rows() {
  local rows=$1 id= label=
  MODEL_IDS=()
  MODEL_LABELS=()
  while IFS=$'\t' read -r id label || [[ -n ${id-} ]]; do
    [[ -n ${id-} ]] || continue
    MODEL_IDS+=("$id")
    MODEL_LABELS+=("${label:-$id}")
  done <<< "$rows"
  (( ${#MODEL_IDS[@]} )) || return 1
}

load_fallback_models() {
  MODEL_IDS=(
    'LiquidAI/LFM2.5-1.2B-Instruct-GGUF'
    'LiquidAI/LFM2.5-1.2B-Instruct-GGUF:Q4_0'
    'LiquidAI/LFM2.5-1.2B-Instruct-GGUF:Q8_0'
  )
  MODEL_LABELS=(
    'LFM2.5 1.2B Instruct — recommended quant'
    'LFM2.5 1.2B Instruct — Q4_0'
    'LFM2.5 1.2B Instruct — Q8_0'
  )
}

fetch_recommended_models() {
  local json rows
  json=$("${COMPOSE[@]}" exec -T magnitude magnitude models recommend --limit 15 --json 2>/dev/null) || return 1
  [[ -n ${json//[[:space:]]/} ]] || return 1
  rows=$(json_model_rows <<<"$json") || return 1
  [[ -n $rows ]] || return 1
  populate_model_rows "$rows"
}

fetch_searched_models() {
  local query=$1 json rows
  json=$("${COMPOSE[@]}" exec -T magnitude magnitude models search "$query" --limit 10 --json 2>/dev/null) || return 1
  [[ -n ${json//[[:space:]]/} ]] || return 1
  rows=$(json_model_rows <<<"$json") || return 1
  [[ -n $rows ]] || return 1
  populate_model_rows "$rows"
}

show_model_list() {
  local i
  for i in "${!MODEL_IDS[@]}"; do
    printf '  %2d) %s  [%s]\n' "$((i + 1))" "${MODEL_LABELS[$i]:-${MODEL_IDS[$i]}}" "${MODEL_IDS[$i]}" >&2
  done
}

resolve_model_choice() {
  local choice=$1
  local choice_l=${1,,}
  local i id label id_l label_l n
  local -a matches=()
  local -a match_labels=()

  [[ -n $choice ]] || return 1

  if [[ $choice =~ ^[0-9]+$ ]]; then
    n=$((10#$choice))
    if (( n >= 1 && n <= ${#MODEL_IDS[@]} )); then
      printf '%s' "${MODEL_IDS[n - 1]}"
      return 0
    fi
    return 1
  fi

  for i in "${!MODEL_IDS[@]}"; do
    id=${MODEL_IDS[$i]}
    label=${MODEL_LABELS[$i]:-}
    id_l=${id,,}
    label_l=${label,,}
    if [[ $id_l == "$choice_l" || $label_l == "$choice_l" ]]; then
      printf '%s' "$id"
      return 0
    fi
  done

  for i in "${!MODEL_IDS[@]}"; do
    id=${MODEL_IDS[$i]}
    label=${MODEL_LABELS[$i]:-}
    id_l=${id,,}
    label_l=${label,,}
    if [[ $id_l == *"$choice_l"* || $label_l == *"$choice_l"* ]]; then
      matches+=("$id")
      match_labels+=("${label:-$id}")
    fi
  done

  if (( ${#matches[@]} == 1 )); then
    printf '%s' "${matches[0]}"
    return 0
  fi

  if (( ${#matches[@]} > 1 )); then
    local match_answer= match_answer_l=
    printf 'Multiple matching models; choose a number from these matches:\n' >&2
    for i in "${!matches[@]}"; do
      printf '  %2d) %s  [%s]\n' "$((i + 1))" "${match_labels[$i]:-${matches[$i]}}" "${matches[$i]}" >&2
    done
    printf 'Selection [number, id, or short name; s=skip]: ' >&2
    IFS= read -r match_answer || match_answer=
    [[ -n $match_answer ]] || return 1
    case "${match_answer,,}" in s|skip|none|q|quit) return 1 ;; esac

    if [[ $match_answer =~ ^[0-9]+$ ]]; then
      n=$((10#$match_answer))
      if (( n >= 1 && n <= ${#matches[@]} )); then
        printf '%s' "${matches[n - 1]}"
        return 0
      fi
    fi

    match_answer_l=${match_answer,,}
    for i in "${!matches[@]}"; do
      id_l=${matches[$i],,}
      label_l=${match_labels[$i]:-}
      label_l=${label_l,,}
      if [[ $id_l == "$match_answer_l" || $label_l == "$match_answer_l" || $id_l == *"$match_answer_l"* || $label_l == *"$match_answer_l"* ]]; then
        printf '%s' "${matches[$i]}"
        return 0
      fi
    done
    return 1
  fi

  return 1
}

load_embedding_models() {
  MODEL_IDS=(
    'sentence-transformers/all-MiniLM-L6-v2'
    'BAAI/bge-base-en-v1.5'
    'intfloat/multilingual-e5-small'
    'WhereIsAI/UAE-Large-V1'
    'mixedbread-ai/mxbai-embed-large-v1'
    'Alibaba-NLP/gte-large-en-v1.5'
    'intfloat/multilingual-e5-large-instruct'
    'jinaai/jina-embeddings-v2-base-code'
    'jinaai/jina-embeddings-v3'
    'BAAI/bge-m3'
    'Alibaba-NLP/gte-Qwen2-1.5B-instruct'
    'Salesforce/SFR-Embedding-2_R'
    'Alibaba-NLP/gte-Qwen2-7B-instruct'
  )
  MODEL_LABELS=(
    'MiniLM L6 v2 — small, fast (384-dim)'
    'BGE base en v1.5 (768-dim)'
    'multilingual E5 small'
    'UAE Large V1'
    'mxbai embed large v1'
    'GTE large en v1.5'
    'multilingual E5 large instruct'
    'Jina embeddings v2 base code'
    'Jina embeddings v3'
    'BGE-M3 — dense embeddings only'
    'GTE Qwen2 1.5B instruct — larger/slower'
    'SFR Embedding 2 R — larger/slower'
    'GTE Qwen2 7B instruct — largest/slowest'
  )
}

prompt_embedding_model() {
  local current=${EXISTING[EMBEDDING_MODEL]:-}
  local answer= chosen=

  [[ -v EMBEDDING_MODEL ]] && return 0
  (( INTERACTIVE )) || return 0

  MODEL_IDS=()
  MODEL_LABELS=()

  printf '\nEmbedding model\n' >&2
  printf 'Supported examples (upstream Infinity-validated; not exhaustive):\n' >&2
  load_embedding_models
  show_model_list
  if [[ -n $current ]]; then printf 'Current: %s\n' "$current" >&2; fi
  printf 'Accepted: number, short name, or Hugging Face model id (owner/repo).\n' >&2

  while :; do
    printf 'Selection%s: ' "${current:+, Enter=keep current}" >&2
    IFS= read -r answer || die 'input closed while reading an embedding model'
    if [[ -z $answer ]]; then
      if [[ -n $current ]]; then
        printf -v EMBEDDING_MODEL '%s' "$current"
        return 0
      fi
      printf '  A selection is required.\n' >&2
      continue
    fi
    if chosen=$(resolve_model_choice "$answer"); then
      printf -v EMBEDDING_MODEL '%s' "$chosen"
      return 0
    fi
    # Accept any Hugging Face-style id verbatim; Infinity validates it at load.
    if [[ $answer != *[[:space:]]* && $answer != -* && $answer == */* ]]; then
      printf -v EMBEDDING_MODEL '%s' "$answer"
      return 0
    fi
    printf 'No matching model; choose a number, short name, or Hugging Face id (owner/repo).\n' >&2
  done
}

prompt_completion_model() {
  local current=${CONFIG[COMPLETION_MODEL]-}
  local answer= chosen= search_answer=
  local can_query=0
  local skip_lower

  MODEL_IDS=()
  MODEL_LABELS=()

  printf '\nCompletion model to download\n' >&2

  if ! (( RENDER_ONLY )) && ! (( SKIP_UP )) && command -v docker >/dev/null 2>&1; then
    can_query=1
  fi

  if (( can_query )) && fetch_recommended_models; then
    printf 'Recommended models for this machine:\n' >&2
  else
    load_fallback_models
    printf 'Built-in starting points (live recommendations unavailable):\n' >&2
    printf 'You can still type any Magnitude model id, Hugging Face owner/repo[:QUANT], or link.\n' >&2
  fi
  show_model_list

  if [[ -n $current ]]; then printf 'Current: %s\n' "$current" >&2; fi
  printf 'Accepted: number, short name, model id, HF repo, link.\n' >&2
  printf 'Selection [s=skip%s]: ' "${current:+, Enter=keep current}" >&2
  IFS= read -r answer || answer=

  if [[ -z $answer ]]; then return 0; fi
  skip_lower=${answer,,}
  case "$skip_lower" in s|skip|none|q|quit) return 0 ;; esac

  if chosen=$(resolve_model_choice "$answer"); then
    CONFIG[COMPLETION_MODEL]=$chosen
    if ! (( SKIP_UP )); then PULL_MODEL=1; fi
    return 0
  fi

  # A bare short name can search Hugging Face; numbered/id selections first check
  # the recommended list shown above.
  if (( can_query )) \
     && [[ $answer != */* && $answer != *:* && $answer != -* ]] \
     && [[ ! $answer =~ [[:space:]] ]]; then
    if fetch_searched_models "$answer"; then
      printf 'Search results:\n' >&2
      show_model_list
      printf 'Selection [number or id; s=skip]: ' >&2
      IFS= read -r search_answer || search_answer=
      case "${search_answer,,}" in ''|s|skip|none|q|quit) return 0 ;; esac
      if chosen=$(resolve_model_choice "$search_answer"); then
        CONFIG[COMPLETION_MODEL]=$chosen
        if ! (( SKIP_UP )); then PULL_MODEL=1; fi
        return 0
      fi
    fi
  fi

  # Otherwise accept a Magnitude id, HF owner/repo[:QUANT], HF URL, or link
  # verbatim; Magnitude performs model-level validation at pull time.
  if [[ $answer != *[[:space:]]* && $answer != -* ]]; then
    if [[ $answer == */* || $answer == *:* || $answer == *.* || ${answer,,} == http* ]]; then
      CONFIG[COMPLETION_MODEL]=$answer
      if ! (( SKIP_UP )); then PULL_MODEL=1; fi
      return 0
    fi
  fi

  printf 'No matching model found; no completion model selected.\n' >&2
  return 0
}

random_hex() {
  local bytes=${1:-32}
  local generated

  if command -v openssl >/dev/null 2>&1; then
    generated=$(openssl rand -hex "$bytes")
  elif [[ -r /dev/urandom ]]; then
    generated=$(od -An -N"$bytes" -tx1 /dev/urandom | tr -d ' \n')
  else
    die 'openssl or /dev/urandom is required to generate secrets'
  fi

  [[ $generated =~ ^[0-9a-fA-F]+$ ]] || die 'failed to generate random hex'
  printf '%s' "$generated"
}

render_env() {
  local key
  local env_dir
  env_dir=$(dirname -- "$ENV_FILE")
  mkdir -p -- "$env_dir"

  TMP_FILE=$(mktemp "$env_dir/.env.tmp.XXXXXX")
  chmod 600 "$TMP_FILE"

  {
    printf '# Generated/updated by scripts/install.sh. Protect this file; never commit it.\n'
    printf '# Re-runs preserve existing values and secrets unless explicitly overridden or rotated.\n\n'

    for key in "${OUTPUT_KEYS[@]}"; do
      printf '%s=%s\n' "$key" "$(dotenv_quote "${CONFIG[$key]-}")"
    done

    if [[ ${#UNKNOWN_LINES[@]} -gt 0 ]]; then
      printf '\n# Preserved keys/comments not managed by scripts/install.sh\n'
      printf '%s\n' "${UNKNOWN_LINES[@]}"
    fi
  } > "$TMP_FILE"

  chmod 600 "$TMP_FILE"
  mv -f -- "$TMP_FILE" "$ENV_FILE"
  chmod 600 "$ENV_FILE"
  TMP_FILE=""
}

# ---- Load current state and apply overrides -------------------------------

read_existing_env

# One-shot upgrade of the previous defaults: only `/` was exempt from the Caddy
# key, and request credentials were logged. When both saved values are the old
# defaults, treat them as derived so a re-run applies the browser-app exemption
# and the safer logging default. Any other combination is preserved, so an
# operator can deliberately choose either value later without it flipping back.
if [[ ${EXISTING[CADDY_AUTH_EXEMPT_PATHS]-} == / \
  && ${EXISTING[CADDY_LOG_CREDENTIALS]-} == log_credentials ]]; then
  unset 'EXISTING[CADDY_AUTH_EXEMPT_PATHS]' 'EXISTING[CADDY_LOG_CREDENTIALS]'
  printf 'NOTICE: upgrading old CADDY_AUTH_EXEMPT_PATHS and CADDY_LOG_CREDENTIALS defaults.\n' >&2
fi

# Guided setup. Any value already supplied by CLI/env wins and suppresses the
# matching prompt. Non-interactive runs never read from the terminal.
if (( INTERACTIVE )); then
  prompt_exposure_mode
  if [[ ${EXPOSURE_MODE:-public} != internal ]]; then
    prompt_required PUBLIC_HOSTNAME 'Public hostname' "${EXISTING[PUBLIC_HOSTNAME]:-}"
    prompt_required ACME_EMAIL 'ACME contact email' "${EXISTING[ACME_EMAIL]:-}"
    prompt_required WILDCARD_REDIRECT_URL 'Wildcard redirect URL' "${EXISTING[WILDCARD_REDIRECT_URL]:-}"
  fi
  prompt_embedding_model

  # Ask for the public endpoint key on first install or explicit rotation. On a
  # plain re-run, an existing key is preserved without prompting.
  if [[ ! -v CADDY_INBOUND_KEY ]]; then
    if (( ROTATE_KEYS || ROTATE_CADDY_INBOUND_KEY )) || [[ -z ${EXISTING[CADDY_INBOUND_KEY]-} ]]; then
      prompt_secret_value CADDY_INBOUND_KEY 'Endpoint API Key'
    fi
  fi
fi

CONFIG[EXPOSURE_MODE]=$(pick_nonempty EXPOSURE_MODE public)
CONFIG[EXPOSURE_MODE]=${CONFIG[EXPOSURE_MODE],,}
case "${CONFIG[EXPOSURE_MODE]}" in
  public|openapi|internal) ;;
  *) die 'EXPOSURE_MODE must be public, openapi, or internal' ;;
esac

CONFIG[PUBLIC_HOSTNAME]=$(pick PUBLIC_HOSTNAME '')
CONFIG[PUBLIC_HOSTNAME]=${CONFIG[PUBLIC_HOSTNAME],,}
CONFIG[ACME_EMAIL]=$(pick ACME_EMAIL '')

# Caddy
CONFIG[CADDY_ADMIN]=$(pick_nonempty CADDY_ADMIN '0.0.0.0:2019')
CONFIG[CADDY_LOG_OUTPUT]=$(pick_nonempty CADDY_LOG_OUTPUT stderr)
CONFIG[CADDY_LOG_FORMAT]=$(pick_nonempty CADDY_LOG_FORMAT console)
CONFIG[CADDY_LOG_LEVEL]=$(pick_nonempty CADDY_LOG_LEVEL FATAL)
CONFIG[CADDY_METRICS]=$(pick CADDY_METRICS metrics)
CONFIG[CADDY_LOG_CREDENTIALS]=$(pick CADDY_LOG_CREDENTIALS '')
CONFIG[CADDY_BLOCKED_MESSAGE]=$(pick_nonempty CADDY_BLOCKED_MESSAGE 'Valid API Key Required')
CONFIG[CADDY_BLOCKED_STATUS]=$(pick_nonempty CADDY_BLOCKED_STATUS 403)
CONFIG[CADDY_AUTH_HEADER]=$(pick_nonempty CADDY_AUTH_HEADER Authorization)
CONFIG[CADDY_AUTH_SCHEME]=$(pick_nonempty CADDY_AUTH_SCHEME Bearer)
CONFIG[CADDY_AUTH_EXEMPT_PATHS]=$(pick_nonempty CADDY_AUTH_EXEMPT_PATHS '/ /assets/* /favicon.svg /auth /auth/* /rpc /inference /inference/* /health')
CONFIG[EMBEDDINGS_PUBLIC_PATH]=$(pick_nonempty EMBEDDINGS_PUBLIC_PATH /v1/embeddings)
CONFIG[INFINITY_UPSTREAM]=$(pick_nonempty INFINITY_UPSTREAM infinity:8080)
CONFIG[OPENAI_PUBLIC_PREFIX]=$(pick_nonempty OPENAI_PUBLIC_PREFIX /v1)
CONFIG[MAGNITUDE_API_PREFIX]=$(pick_nonempty MAGNITUDE_API_PREFIX /inference/v1)
CONFIG[MAGNITUDE_UPSTREAM]=$(pick_nonempty MAGNITUDE_UPSTREAM magnitude:10100)
CONFIG[MAGNITUDE_AUTH_HEADER]=$(pick_nonempty MAGNITUDE_AUTH_HEADER Authorization)
CONFIG[MAGNITUDE_AUTH_SCHEME]=$(pick_nonempty MAGNITUDE_AUTH_SCHEME Bearer)

CONFIG[WILDCARD_REDIRECT_URL]=$(pick WILDCARD_REDIRECT_URL '')
CONFIG[WILDCARD_REDIRECT_CODE]=$(pick_nonempty WILDCARD_REDIRECT_CODE temporary)

CONFIG[CADDY_IMAGE]=$(pick_nonempty CADDY_IMAGE caddy:2-alpine)
CONFIG[CADDY_CONTAINER_NAME]=$(pick_nonempty CADDY_CONTAINER_NAME caddy)
CONFIG[CADDY_RESTART_POLICY]=$(pick_nonempty CADDY_RESTART_POLICY always)
CONFIG[CADDY_HTTP_BIND_ADDRESS]=$(pick_nonempty CADDY_HTTP_BIND_ADDRESS 0.0.0.0)
CONFIG[CADDY_HTTP_HOST_PORT]=$(pick_nonempty CADDY_HTTP_HOST_PORT 80)
CONFIG[CADDY_HTTPS_BIND_ADDRESS]=$(pick_nonempty CADDY_HTTPS_BIND_ADDRESS 0.0.0.0)
CONFIG[CADDY_HTTPS_HOST_PORT]=$(pick_nonempty CADDY_HTTPS_HOST_PORT 443)
CONFIG[CADDY_ADMIN_BIND_ADDRESS]=$(pick_nonempty CADDY_ADMIN_BIND_ADDRESS 0.0.0.0)
CONFIG[CADDY_ADMIN_HOST_PORT]=$(pick_nonempty CADDY_ADMIN_HOST_PORT 2019)
CONFIG[CADDYFILE_HOST_PATH]=$(pick_nonempty CADDYFILE_HOST_PATH ./Caddyfile)
CONFIG[CADDY_DATA_VOLUME]=$(pick_nonempty CADDY_DATA_VOLUME caddy_data)
CONFIG[CADDY_CONFIG_VOLUME]=$(pick_nonempty CADDY_CONFIG_VOLUME caddy_config)
CONFIG[LOCALTIME_PATH]=$(pick_nonempty LOCALTIME_PATH /etc/localtime)

CONFIG[COMPOSE_PROJECT_NAME]=$(pick COMPOSE_PROJECT_NAME '')
CONFIG[COMPOSE_PROFILES]=$(pick COMPOSE_PROFILES '')
CONFIG[DOCKER_NETWORK_NAME]=$(pick_nonempty DOCKER_NETWORK_NAME reverse-proxy)
CONFIG[DOCKER_NETWORK_DRIVER]=$(pick_nonempty DOCKER_NETWORK_DRIVER bridge)

# Infinity
CONFIG[INFINITY_IMAGE]=$(pick_nonempty INFINITY_IMAGE michaelf34/infinity:latest)
CONFIG[INFINITY_CONTAINER_NAME]=$(pick_nonempty INFINITY_CONTAINER_NAME infinity)
CONFIG[INFINITY_RESTART_POLICY]=$(pick_nonempty INFINITY_RESTART_POLICY always)
CONFIG[EMBEDDING_MODEL]=$(pick EMBEDDING_MODEL '')
CONFIG[INFINITY_SERVED_MODEL_NAME]=$(pick_nonempty INFINITY_SERVED_MODEL_NAME text-embedding-3-small)
CONFIG[INFINITY_REVISION]=$(pick INFINITY_REVISION '')
CONFIG[INFINITY_DTYPE]=$(pick_nonempty INFINITY_DTYPE bfloat16)
CONFIG[INFINITY_ANONYMOUS_USAGE_STATS]=$(pick_nonempty INFINITY_ANONYMOUS_USAGE_STATS 0)
CONFIG[DO_NOT_TRACK]=$(pick_nonempty DO_NOT_TRACK 1)
CONFIG[INFINITY_LOG_LEVEL]=$(pick_nonempty INFINITY_LOG_LEVEL debug)
CONFIG[INFINITY_BATCH_SIZE]=$(pick_nonempty INFINITY_BATCH_SIZE 32)
CONFIG[INFINITY_TRUST_REMOTE_CODE]=$(pick_nonempty INFINITY_TRUST_REMOTE_CODE true)
CONFIG[INFINITY_MODEL_WARMUP]=$(pick_nonempty INFINITY_MODEL_WARMUP true)
CONFIG[INFINITY_VECTOR_DISK_CACHE]=$(pick_nonempty INFINITY_VECTOR_DISK_CACHE false)
CONFIG[INFINITY_ENGINE]=$(pick_nonempty INFINITY_ENGINE torch)
CONFIG[INFINITY_DEVICE]=$(pick_nonempty INFINITY_DEVICE cpu)
CONFIG[INFINITY_DEVICE_ID]=$(pick INFINITY_DEVICE_ID '')
CONFIG[INFINITY_LENGTHS_VIA_TOKENIZE]=$(pick_nonempty INFINITY_LENGTHS_VIA_TOKENIZE false)
CONFIG[INFINITY_EMBEDDING_DTYPE]=$(pick_nonempty INFINITY_EMBEDDING_DTYPE float32)
CONFIG[INFINITY_POOLING_METHOD]=$(pick_nonempty INFINITY_POOLING_METHOD auto)
CONFIG[INFINITY_COMPILE]=$(pick_nonempty INFINITY_COMPILE false)
CONFIG[INFINITY_BETTERTRANSFORMER]=$(pick_nonempty INFINITY_BETTERTRANSFORMER false)
CONFIG[INFINITY_PRELOAD_ONLY]=$(pick_nonempty INFINITY_PRELOAD_ONLY false)
CONFIG[INFINITY_HOST]=$(pick_nonempty INFINITY_HOST 0.0.0.0)
CONFIG[INFINITY_PORT]=$(pick_nonempty INFINITY_PORT 8080)
CONFIG[INFINITY_URL_PREFIX]=$(pick_nonempty INFINITY_URL_PREFIX /v1)
CONFIG[INFINITY_REDIRECT_SLASH]=$(pick INFINITY_REDIRECT_SLASH /docs)
CONFIG[INFINITY_PERMISSIVE_CORS]=$(pick_nonempty INFINITY_PERMISSIVE_CORS false)
CONFIG[INFINITY_PROXY_ROOT_PATH]=$(pick INFINITY_PROXY_ROOT_PATH '')
CONFIG[INFINITY_QUEUE_SIZE]=$(pick_nonempty INFINITY_QUEUE_SIZE 32000)
CONFIG[INFINITY_MAX_CLIENT_BATCH_SIZE]=$(pick_nonempty INFINITY_MAX_CLIENT_BATCH_SIZE 2048)
CONFIG[INFINITY_ONNX_DISABLE_OPTIMIZE]=$(pick_nonempty INFINITY_ONNX_DISABLE_OPTIMIZE false)
CONFIG[INFINITY_ONNX_DO_NOT_PREFER_QUANTIZED]=$(pick_nonempty INFINITY_ONNX_DO_NOT_PREFER_QUANTIZED false)

# Magnitude
CONFIG[MAGNITUDE_IMAGE]=$(pick_nonempty MAGNITUDE_IMAGE magnitudedev/magnitude)
CONFIG[MAGNITUDE_CONTAINER_NAME]=$(pick_nonempty MAGNITUDE_CONTAINER_NAME magnitude)
CONFIG[MAGNITUDE_RESTART_POLICY]=$(pick_nonempty MAGNITUDE_RESTART_POLICY unless-stopped)
CONFIG[MAGNITUDE_DATA_VOLUME]=$(pick_nonempty MAGNITUDE_DATA_VOLUME magnitude_data)
CONFIG[MAGNITUDE_MEM_LIMIT]=$(pick_nonempty MAGNITUDE_MEM_LIMIT 0)
CONFIG[MAGNITUDE_BIND_ADDRESS]=$(pick_nonempty MAGNITUDE_BIND_ADDRESS 127.0.0.1)
# Docker port mappings require IPv6 literals in brackets: [::1]:10100:10100.
if [[ ${CONFIG[MAGNITUDE_BIND_ADDRESS]} == *:* \
  && ${CONFIG[MAGNITUDE_BIND_ADDRESS]} != \[*\] ]]; then
  CONFIG[MAGNITUDE_BIND_ADDRESS]="[${CONFIG[MAGNITUDE_BIND_ADDRESS]}]"
fi
CONFIG[MAGNITUDE_HOST_PORT]=$(pick_nonempty MAGNITUDE_HOST_PORT 10100)

# Secrets. Explicit environment wins; existing secrets are retained; only missing
# secrets are generated. Rotation is explicit. An interactively generated
# endpoint key is shown once at the end of the run.
CADDY_INBOUND_KEY_GENERATED=0
MAGNITUDE_NETWORK_KEY_GENERATED=0
rotate_caddy=0
rotate_magnitude=0
if (( ROTATE_KEYS || ROTATE_CADDY_INBOUND_KEY )); then rotate_caddy=1; fi
if (( ROTATE_KEYS || ROTATE_MAGNITUDE_NETWORK_KEY )); then rotate_magnitude=1; fi

if [[ -n ${CADDY_INBOUND_KEY-} ]]; then
  CONFIG[CADDY_INBOUND_KEY]=$CADDY_INBOUND_KEY
elif (( rotate_caddy )); then
  CONFIG[CADDY_INBOUND_KEY]=$(random_hex 32)
  CADDY_INBOUND_KEY_GENERATED=1
elif [[ -n ${EXISTING[CADDY_INBOUND_KEY]-} ]]; then
  CONFIG[CADDY_INBOUND_KEY]=${EXISTING[CADDY_INBOUND_KEY]}
else
  CONFIG[CADDY_INBOUND_KEY]=$(random_hex 32)
  CADDY_INBOUND_KEY_GENERATED=1
fi

# Browser-app HTTP Basic token. Always derived from the resolved endpoint key
# (any saved or process-environment CADDY_BASIC_AUTH_TOKEN is ignored), so
# generating, rotating, or manually changing CADDY_INBOUND_KEY and re-running
# this installer keeps the Basic password in sync with the Endpoint API Key.
CONFIG[CADDY_BASIC_AUTH_TOKEN]=$(basic_auth_token "${CONFIG[CADDY_INBOUND_KEY]}")

if [[ -n ${MAGNITUDE_NETWORK_KEY-} ]]; then
  CONFIG[MAGNITUDE_NETWORK_KEY]=$MAGNITUDE_NETWORK_KEY
elif (( rotate_magnitude )); then
  CONFIG[MAGNITUDE_NETWORK_KEY]=$(random_hex 32)
  MAGNITUDE_NETWORK_KEY_GENERATED=1
elif [[ -n ${EXISTING[MAGNITUDE_NETWORK_KEY]-} ]]; then
  CONFIG[MAGNITUDE_NETWORK_KEY]=${EXISTING[MAGNITUDE_NETWORK_KEY]}
else
  CONFIG[MAGNITUDE_NETWORK_KEY]=$(random_hex 32)
  MAGNITUDE_NETWORK_KEY_GENERATED=1
fi

# Keep Magnitude's Host-header allowlist synchronized with PUBLIC_HOSTNAME.
# An explicit process-environment value always wins. A comma-separated .env value
# is treated as an operator-managed allowlist and preserved. Any other .env value
# (normally the previously derived single hostname) is re-derived from the
# resolved PUBLIC_HOSTNAME, so editing PUBLIC_HOSTNAME in .env re-syncs it.
if [[ -v MAGNITUDE_ALLOWED_HOSTS ]]; then
  CONFIG[MAGNITUDE_ALLOWED_HOSTS]=$MAGNITUDE_ALLOWED_HOSTS
elif [[ ${EXISTING[MAGNITUDE_ALLOWED_HOSTS]-} == *,* ]]; then
  CONFIG[MAGNITUDE_ALLOWED_HOSTS]=${EXISTING[MAGNITUDE_ALLOWED_HOSTS]}
elif [[ ${CONFIG[EXPOSURE_MODE]} == internal ]]; then
  # Direct access uses an IP/localhost Host header, which Magnitude accepts;
  # list both so the browser app also works via SSH-tunneled loopback.
  CONFIG[MAGNITUDE_ALLOWED_HOSTS]='localhost,127.0.0.1'
else
  CONFIG[MAGNITUDE_ALLOWED_HOSTS]=${CONFIG[PUBLIC_HOSTNAME]}
fi

CONFIG[COMPLETION_MODEL]=$(pick COMPLETION_MODEL '')

# Completion-model selection in interactive runs. A value supplied by CLI/env,
# or already saved in .env, is shown as the current choice; only an explicitly
# passed CLI/env value suppresses the prompt. Normal interactive installs ask
# after Magnitude has started so live hardware recommendations can be shown.
if (( INTERACTIVE )) && ! [[ -v COMPLETION_MODEL ]]; then
  if (( RENDER_ONLY || SKIP_UP )); then
    prompt_completion_model
  else
    COMPLETION_MODEL_PENDING=1
  fi
fi

# Propagate script-level compose project selection from existing .env if unset.
if [[ -z ${CONFIG[COMPOSE_PROJECT_NAME]-} && -n ${EXISTING[COMPOSE_PROJECT_NAME]-} ]]; then
  CONFIG[COMPOSE_PROJECT_NAME]=${EXISTING[COMPOSE_PROJECT_NAME]}
fi

# ---- Validation ------------------------------------------------------------

for key in "${OUTPUT_KEYS[@]}"; do
  reject_newlines "$key" "${CONFIG[$key]-}"
done

validate_exposure_mode EXPOSURE_MODE "${CONFIG[EXPOSURE_MODE]}"
if [[ ${CONFIG[EXPOSURE_MODE]} != internal ]]; then
  [[ -n ${CONFIG[PUBLIC_HOSTNAME]} ]] || die 'PUBLIC_HOSTNAME is required in public/openapi mode (no default); pass --public-hostname or set PUBLIC_HOSTNAME'
  [[ -n ${CONFIG[ACME_EMAIL]} ]] || die 'ACME_EMAIL is required in public/openapi mode (no default); pass --acme-email or set ACME_EMAIL'
  [[ -n ${CONFIG[WILDCARD_REDIRECT_URL]} ]] || die 'WILDCARD_REDIRECT_URL is required in public/openapi mode (no default); pass --wildcard-redirect-url or set WILDCARD_REDIRECT_URL'
fi
if [[ -n ${CONFIG[PUBLIC_HOSTNAME]} ]]; then
  validate_hostname PUBLIC_HOSTNAME "${CONFIG[PUBLIC_HOSTNAME]}"
fi
if [[ -n ${CONFIG[ACME_EMAIL]} ]]; then
  validate_email ACME_EMAIL "${CONFIG[ACME_EMAIL]}"
fi
if [[ -n ${CONFIG[WILDCARD_REDIRECT_URL]} ]]; then
  validate_http_url WILDCARD_REDIRECT_URL "${CONFIG[WILDCARD_REDIRECT_URL]}"
  reject_newlines WILDCARD_REDIRECT_URL "${CONFIG[WILDCARD_REDIRECT_URL]}"
fi
validate_bind_address MAGNITUDE_BIND_ADDRESS "${CONFIG[MAGNITUDE_BIND_ADDRESS]}"
validate_port MAGNITUDE_HOST_PORT "${CONFIG[MAGNITUDE_HOST_PORT]}"
if [[ ${CONFIG[MAGNITUDE_BIND_ADDRESS]} == 0.0.0.0 ]]; then
  printf 'WARNING: MAGNITUDE_BIND_ADDRESS=0.0.0.0 publishes the app on every interface over plain HTTP.\n' >&2
  printf '         Restrict port %s with a firewall, or keep 127.0.0.1 and use an SSH tunnel.\n' "${CONFIG[MAGNITUDE_HOST_PORT]}" >&2
fi

case "${CONFIG[WILDCARD_REDIRECT_CODE]}" in
  temporary|permanent|301|302|303|307|308|401|html) ;;
  *) die 'WILDCARD_REDIRECT_CODE is not supported by Caddy redir' ;;
esac

validate_printable_nospace CADDY_INBOUND_KEY "${CONFIG[CADDY_INBOUND_KEY]}"
validate_printable_nospace CADDY_BASIC_AUTH_TOKEN "${CONFIG[CADDY_BASIC_AUTH_TOKEN]}"
[[ ${CONFIG[CADDY_BASIC_AUTH_TOKEN]} == "$(basic_auth_token "${CONFIG[CADDY_INBOUND_KEY]}")" ]] || die 'CADDY_BASIC_AUTH_TOKEN does not match CADDY_INBOUND_KEY'
validate_printable_nospace MAGNITUDE_NETWORK_KEY "${CONFIG[MAGNITUDE_NETWORK_KEY]}"
if (( ${#CONFIG[MAGNITUDE_NETWORK_KEY]} < 16 || ${#CONFIG[MAGNITUDE_NETWORK_KEY]} > 512 )); then
  die 'MAGNITUDE_NETWORK_KEY must contain 16 to 512 printable characters'
fi
if [[ ${CONFIG[CADDY_INBOUND_KEY]} == "${CONFIG[MAGNITUDE_NETWORK_KEY]}" ]]; then
  die 'CADDY_INBOUND_KEY and MAGNITUDE_NETWORK_KEY must be different'
fi

[[ -n ${CONFIG[CADDY_ADMIN]} ]] || die 'CADDY_ADMIN must not be empty'
if [[ ${CONFIG[CADDY_ADMIN]} == off ]]; then
  :
else
  reject_newlines CADDY_ADMIN "${CONFIG[CADDY_ADMIN]}"
  [[ ! ${CONFIG[CADDY_ADMIN]} =~ [[:space:]] ]] || die 'CADDY_ADMIN must not contain whitespace'
fi
[[ -n ${CONFIG[CADDY_LOG_OUTPUT]} ]] || die 'CADDY_LOG_OUTPUT must not be empty'
[[ -n ${CONFIG[CADDY_LOG_FORMAT]} ]] || die 'CADDY_LOG_FORMAT must not be empty'
[[ -n ${CONFIG[CADDY_LOG_LEVEL]} ]] || die 'CADDY_LOG_LEVEL must not be empty'
case "${CONFIG[CADDY_METRICS]}" in ''|metrics) ;; *) die 'CADDY_METRICS must be empty or `metrics`' ;; esac
case "${CONFIG[CADDY_LOG_CREDENTIALS]}" in ''|log_credentials) ;; *) die 'CADDY_LOG_CREDENTIALS must be empty or `log_credentials`' ;; esac
[[ -n ${CONFIG[CADDY_AUTH_HEADER]} ]] || die 'CADDY_AUTH_HEADER must not be empty'
[[ -n ${CONFIG[CADDY_AUTH_SCHEME]} ]] || die 'CADDY_AUTH_SCHEME must not be empty'
[[ -n ${CONFIG[MAGNITUDE_AUTH_HEADER]} ]] || die 'MAGNITUDE_AUTH_HEADER must not be empty'
[[ -n ${CONFIG[MAGNITUDE_AUTH_SCHEME]} ]] || die 'MAGNITUDE_AUTH_SCHEME must not be empty'
[[ ${CONFIG[CADDY_BLOCKED_MESSAGE]} != *\"* ]] || die 'CADDY_BLOCKED_MESSAGE must not contain a double quote'
[[ ${CONFIG[CADDY_AUTH_SCHEME]} != *\"* ]] || die 'CADDY_AUTH_SCHEME must not contain a double quote'
[[ ${CONFIG[MAGNITUDE_AUTH_SCHEME]} != *\"* ]] || die 'MAGNITUDE_AUTH_SCHEME must not contain a double quote'
validate_integer CADDY_BLOCKED_STATUS "${CONFIG[CADDY_BLOCKED_STATUS]}" 100
(( CONFIG[CADDY_BLOCKED_STATUS] <= 599 )) || die 'CADDY_BLOCKED_STATUS must be at most 599'

# Auth matcher paths are whitespace-separated; each must be a Caddy path pattern.
for exemption in ${CONFIG[CADDY_AUTH_EXEMPT_PATHS]}; do
  validate_absolute_path CADDY_AUTH_EXEMPT_PATHS "$exemption"
done

validate_absolute_path EMBEDDINGS_PUBLIC_PATH "${CONFIG[EMBEDDINGS_PUBLIC_PATH]}"
validate_openai_prefix OPENAI_PUBLIC_PREFIX "${CONFIG[OPENAI_PUBLIC_PREFIX]}"
validate_openai_prefix MAGNITUDE_API_PREFIX "${CONFIG[MAGNITUDE_API_PREFIX]}"
validate_upstream INFINITY_UPSTREAM "${CONFIG[INFINITY_UPSTREAM]}"
validate_upstream MAGNITUDE_UPSTREAM "${CONFIG[MAGNITUDE_UPSTREAM]}"
validate_magnitude_allowed_hosts MAGNITUDE_ALLOWED_HOSTS "${CONFIG[MAGNITUDE_ALLOWED_HOSTS]}"
validate_completion_model_value "${CONFIG[COMPLETION_MODEL]-}"

[[ -n ${CONFIG[EMBEDDING_MODEL]} ]] || die 'EMBEDDING_MODEL is required; pass --embedding-model ID or set EMBEDDING_MODEL=ID (see README for supported examples)'
[[ ${CONFIG[EMBEDDING_MODEL]} != *[[:space:]]* ]] || die 'EMBEDDING_MODEL must not contain whitespace'
[[ ${CONFIG[EMBEDDING_MODEL]} != -* ]] || die 'EMBEDDING_MODEL must not begin with `-`'

validate_port CADDY_HTTP_HOST_PORT "${CONFIG[CADDY_HTTP_HOST_PORT]}"
validate_port CADDY_HTTPS_HOST_PORT "${CONFIG[CADDY_HTTPS_HOST_PORT]}"
validate_port CADDY_ADMIN_HOST_PORT "${CONFIG[CADDY_ADMIN_HOST_PORT]}"
validate_port INFINITY_PORT "${CONFIG[INFINITY_PORT]}"
validate_integer INFINITY_BATCH_SIZE "${CONFIG[INFINITY_BATCH_SIZE]}" 1
validate_integer INFINITY_QUEUE_SIZE "${CONFIG[INFINITY_QUEUE_SIZE]}" 1
validate_integer INFINITY_MAX_CLIENT_BATCH_SIZE "${CONFIG[INFINITY_MAX_CLIENT_BATCH_SIZE]}" 1

for bool_key in \
  INFINITY_ANONYMOUS_USAGE_STATS DO_NOT_TRACK INFINITY_TRUST_REMOTE_CODE \
  INFINITY_MODEL_WARMUP INFINITY_VECTOR_DISK_CACHE INFINITY_LENGTHS_VIA_TOKENIZE \
  INFINITY_COMPILE INFINITY_BETTERTRANSFORMER INFINITY_PRELOAD_ONLY \
  INFINITY_PERMISSIVE_CORS INFINITY_ONNX_DISABLE_OPTIMIZE INFINITY_ONNX_DO_NOT_PREFER_QUANTIZED; do
  validate_bool "$bool_key" "${CONFIG[$bool_key]}"
done

# ---- Write protected .env atomically ---------------------------------------

print_generated_secret() {
  (( INTERACTIVE )) || return 0
  # Avoid leaking a key when output is redirected or logged.
  [[ -t 1 ]] || return 0
  if [[ ${CONFIG[EXPOSURE_MODE]} == internal ]]; then
    (( MAGNITUDE_NETWORK_KEY_GENERATED )) || return 0
    printf '\nMagnitude network key (generated): %s\n' "${CONFIG[MAGNITUDE_NETWORK_KEY]}"
    printf 'Store it now; it signs in to the browser app and API and is recorded in %s.\n' "$ENV_FILE"
  else
    (( CADDY_INBOUND_KEY_GENERATED )) || return 0
    printf '\nEndpoint API Key (generated): %s\n' "${CONFIG[CADDY_INBOUND_KEY]}"
    printf 'Store it now and update your clients; it is also recorded in %s.\n' "$ENV_FILE"
  fi
}

render_env

printf 'Wrote protected environment file: %s\n' "$ENV_FILE"
printf 'Secrets are stored there as CADDY_INBOUND_KEY, MAGNITUDE_NETWORK_KEY, and the derived CADDY_BASIC_AUTH_TOKEN.\n'

if (( PULL_MODEL )) && [[ -z ${CONFIG[COMPLETION_MODEL]-} ]] && ! (( COMPLETION_MODEL_PENDING )); then
  die 'PULL_MODEL=1 requires COMPLETION_MODEL or `--pull-model ID`; no model is downloaded automatically'
fi

if (( RENDER_ONLY )); then
  printf 'RENDER_ONLY=1: skipped Docker Compose validation and deployment.\n'
  printf 'Validate consistency: bash scripts/validate.sh --env %s\n' "$ENV_FILE"
  print_generated_secret
  exit 0
fi

[[ -f $COMPOSE_FILE ]] || die "Compose file not found: $COMPOSE_FILE"

if [[ ${CONFIG[EXPOSURE_MODE]} != internal ]]; then
  if [[ ${CONFIG[CADDYFILE_HOST_PATH]} == /* ]]; then
    CADDYFILE_HOST="${CONFIG[CADDYFILE_HOST_PATH]}"
  else
    CADDYFILE_HOST="$REPO_ROOT/${CONFIG[CADDYFILE_HOST_PATH]#./}"
  fi
  [[ -f $CADDYFILE_HOST ]] || die "Caddyfile not found: $CADDYFILE_HOST"
fi

command -v docker >/dev/null 2>&1 || die 'docker is required; install Docker Engine first'
docker compose version >/dev/null 2>&1 || die 'docker compose v2 is required'
docker info >/dev/null 2>&1 || die 'Docker daemon is not reachable; check permissions/service and retry'

COMPOSE=(
  docker compose
  --env-file "$ENV_FILE"
  -f "$COMPOSE_FILE"
)
if [[ -n ${CONFIG[COMPOSE_PROJECT_NAME]-} ]]; then
  COMPOSE+=(-p "${CONFIG[COMPOSE_PROJECT_NAME]}")
fi

# Keep Compose interpolation variables in the process environment as well as in
# --env-file. We do NOT source .env; values are read only by Docker Compose.
# Explicit process env already takes precedence over --env-file in Compose.
export PUBLIC_HOSTNAME="${CONFIG[PUBLIC_HOSTNAME]}"
export ACME_EMAIL="${CONFIG[ACME_EMAIL]}"
export EXPOSURE_MODE="${CONFIG[EXPOSURE_MODE]}"
export MAGNITUDE_ALLOWED_HOSTS="${CONFIG[MAGNITUDE_ALLOWED_HOSTS]}"
export MAGNITUDE_BIND_ADDRESS="${CONFIG[MAGNITUDE_BIND_ADDRESS]}"
export MAGNITUDE_HOST_PORT="${CONFIG[MAGNITUDE_HOST_PORT]}"

printf 'Validating Docker Compose configuration...\n'
"${COMPOSE[@]}" config -q

if (( ! SKIP_PULL )); then
  printf 'Pulling images...\n'
  if [[ ${CONFIG[EXPOSURE_MODE]} == internal ]]; then
    "${COMPOSE[@]}" pull infinity magnitude
  else
    "${COMPOSE[@]}" pull
  fi
fi

if [[ ${CONFIG[EXPOSURE_MODE]} != internal ]]; then
  # Validate the actual Caddyfile in a disposable container. Do not print
  # adapted configuration; secrets remain runtime placeholders, but deployment
  # details need not be emitted either.
  printf 'Validating Caddy configuration...\n'
  "${COMPOSE[@]}" run --rm --no-deps caddy caddy validate --config /etc/caddy/Caddyfile
fi

if (( ! SKIP_UP )); then
  if [[ ${CONFIG[EXPOSURE_MODE]} == internal ]]; then
    printf 'Starting internal-only stack (Magnitude + Infinity)...\n'
    "${COMPOSE[@]}" up -d infinity magnitude
    # A previous public deployment may still have Caddy running; stop it so the
    # web app is only reachable through the internal host port.
    "${COMPOSE[@]}" stop caddy >/dev/null 2>&1 || true
    "${COMPOSE[@]}" rm -f caddy >/dev/null 2>&1 || true
  else
    printf 'Starting / updating stack...\n'
    "${COMPOSE[@]}" up -d
  fi

  if (( COMPLETION_MODEL_PENDING )); then
    prompt_completion_model
    validate_completion_model_value "${CONFIG[COMPLETION_MODEL]-}"
    render_env
  fi

  if (( PULL_MODEL )); then
    [[ -n ${CONFIG[COMPLETION_MODEL]-} ]] || die 'PULL_MODEL requires a completion model id'
    printf 'Pulling Magnitude model...\n'
    "${COMPOSE[@]}" exec -T magnitude magnitude models pull "${CONFIG[COMPLETION_MODEL]}"
  fi

  if [[ ${CONFIG[EXPOSURE_MODE]} == internal ]]; then
    printf 'Deployment complete. Internal app URL: http://%s:%s/\n' \
      "${CONFIG[MAGNITUDE_BIND_ADDRESS]}" "${CONFIG[MAGNITUDE_HOST_PORT]}"
    if [[ ${CONFIG[MAGNITUDE_BIND_ADDRESS]} == 127.0.0.1 ]]; then
      printf 'Reach it from your machine with: ssh -N -L %s:127.0.0.1:%s user@this-host\n' \
        "${CONFIG[MAGNITUDE_HOST_PORT]}" "${CONFIG[MAGNITUDE_HOST_PORT]}"
      printf 'Then open http://127.0.0.1:%s/ and sign in with MAGNITUDE_NETWORK_KEY from %s.\n' \
        "${CONFIG[MAGNITUDE_HOST_PORT]}" "$ENV_FILE"
    else
      printf 'Sign in with MAGNITUDE_NETWORK_KEY from protected %s.\n' "$ENV_FILE"
      printf 'Plain HTTP: use only on a trusted network; restrict port %s with a firewall.\n' \
        "${CONFIG[MAGNITUDE_HOST_PORT]}"
    fi
    printf 'Public domain/TLS is not exposed in internal mode; Caddy is stopped.\n'
    printf 'Check status: docker compose --env-file %s -f %s ps\n' "$ENV_FILE" "$COMPOSE_FILE"
    printf 'Check logs:   docker compose --env-file %s -f %s logs -f magnitude infinity\n' "$ENV_FILE" "$COMPOSE_FILE"
  elif [[ ${CONFIG[EXPOSURE_MODE]} == openapi ]]; then
    printf 'Deployment complete. Public inference base URL: https://%s%s\n' \
      "${CONFIG[PUBLIC_HOSTNAME]}" "${CONFIG[OPENAI_PUBLIC_PREFIX]}"
    printf 'Public API key: CADDY_INBOUND_KEY (Endpoint API Key) in protected %s.\n' "$ENV_FILE"
    printf 'Only the inference API is public; the browser app is not served on the domain.\n'
    case "${CONFIG[MAGNITUDE_BIND_ADDRESS]}" in
      127.0.0.1|\[::1\])
        printf 'Browser app (loopback only): http://%s:%s/ (sign in with MAGNITUDE_NETWORK_KEY)\n' \
          "${CONFIG[MAGNITUDE_BIND_ADDRESS]}" "${CONFIG[MAGNITUDE_HOST_PORT]}"
        ;;
      *)
        printf 'Browser app: http://%s:%s/ (sign in with MAGNITUDE_NETWORK_KEY; plain HTTP)\n' \
          "${CONFIG[MAGNITUDE_BIND_ADDRESS]}" "${CONFIG[MAGNITUDE_HOST_PORT]}"
        ;;
    esac
    printf 'Check status: docker compose --env-file %s -f %s ps\n' "$ENV_FILE" "$COMPOSE_FILE"
    printf 'Check logs:   docker compose --env-file %s -f %s logs -f caddy magnitude\n' "$ENV_FILE" "$COMPOSE_FILE"
  else
    printf 'Deployment complete. Public base URL: https://%s%s\n' \
      "${CONFIG[PUBLIC_HOSTNAME]}" "${CONFIG[OPENAI_PUBLIC_PREFIX]}"
    printf 'Inbound key: stored as CADDY_INBOUND_KEY in protected %s.\n' "$ENV_FILE"
    printf 'Browser app: HTTP Basic username "apikey", password = Endpoint API Key (CADDY_INBOUND_KEY).\n'
    case "${CONFIG[MAGNITUDE_BIND_ADDRESS]}" in
      127.0.0.1|\[::1\])
        printf 'Direct app (loopback only): http://%s:%s/ (sign in with MAGNITUDE_NETWORK_KEY)\n' \
          "${CONFIG[MAGNITUDE_BIND_ADDRESS]}" "${CONFIG[MAGNITUDE_HOST_PORT]}"
        ;;
      *)
        printf 'Direct app: http://%s:%s/ (sign in with MAGNITUDE_NETWORK_KEY; plain HTTP)\n' \
          "${CONFIG[MAGNITUDE_BIND_ADDRESS]}" "${CONFIG[MAGNITUDE_HOST_PORT]}"
        ;;
    esac
    printf 'Check status: docker compose --env-file %s -f %s ps\n' "$ENV_FILE" "$COMPOSE_FILE"
    printf 'Check logs:   docker compose --env-file %s -f %s logs -f caddy magnitude\n' "$ENV_FILE" "$COMPOSE_FILE"
  fi
  printf 'Validate consistency: bash scripts/validate.sh --env %s\n' "$ENV_FILE"
elif (( PULL_MODEL )); then
  die '--pull-model cannot run when SKIP_UP=1'
fi

print_generated_secret
