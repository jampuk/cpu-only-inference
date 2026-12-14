#!/usr/bin/env bash
#
# Focused updater for an existing protected .env.
#
# Unlike scripts/install.sh (which performs full onboarding and deployment),
# this script edits individual values in place:
#
#   - rotates or replaces CADDY_INBOUND_KEY and MAGNITUDE_NETWORK_KEY
#   - always re-derives CADDY_BASIC_AUTH_TOKEN from CADDY_INBOUND_KEY
#   - updates any key documented in .env.example, with format validation
#   - keeps comments, ordering, quoting of untouched values, and unknown keys
#   - validates the candidate file with scripts/validate.sh before replacing it
#   - writes a timestamped 0600 backup and replaces .env atomically
#   - optionally recreates containers with `docker compose up -d`
#
# Secrets are never accepted through --set. Use --rotate-*-key or a key file
# (optionally `-` for stdin) so keys do not land in shell history or logs.

set -Eeuo pipefail
umask 077

export LC_ALL=C

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd -- "$SCRIPT_DIR/.." && pwd)}"
ENV_FILE="${ENV_FILE:-$REPO_ROOT/.env}"
COMPOSE_FILE="${COMPOSE_FILE:-$REPO_ROOT/docker-compose.yml}"
EXAMPLE_FILE="${EXAMPLE_FILE:-$REPO_ROOT/.env.example}"
VALIDATE_SH="${VALIDATE_SH:-$SCRIPT_DIR/validate.sh}"

# Shared dotenv parsing, format validators, and the derived Basic auth token.
# shellcheck source=lib/env.sh
source "$SCRIPT_DIR/lib/env.sh"

# ---- Options ---------------------------------------------------------------

APPLY_MODE=prompt # prompt | yes | no
DRY_RUN=0
RUN_VALIDATE=1
SHOW=0
SHOW_ALL=0
PRINT_SECRETS=1
ASSUME_YES=0
NO_PROMPT=0
PULL=0
ROTATE_ENDPOINT=0
ROTATE_NETWORK=0
ENDPOINT_KEY_FILE=""
NETWORK_KEY_FILE=""
EXPLICIT_ALLOWED=0
CANDIDATE=""
BACKUP_FILE=""
LAST_ERROR=""
INTERACTIVE=0

declare -a SET_KEYS=()
declare -A SET_VALUES=()
declare -A HAS_SET=()

cleanup() {
  if [[ -n ${CANDIDATE:-} ]]; then
    rm -f -- "$CANDIDATE"
  fi
}
trap cleanup EXIT

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

usage_error() {
  printf 'ERROR: %s\n\n' "$*" >&2
  usage >&2
  exit 2
}

# Bind the shared library's failure hook to this script's fail-fast behavior.
env_error() { die "$@"; }

need_arg() {
  [[ $# -ge 2 && -n ${2-} ]] || usage_error "$1 requires a value"
}

usage() {
  cat <<'EOF'
Usage: bash scripts/update.sh [options] [KEY=VALUE ...]

Update values in an existing protected .env without re-running full onboarding.
With a terminal and no KEY=VALUE/rotation options, an interactive menu is shown.
Only keys documented in .env.example are accepted. Unknown keys are preserved.

API keys:
  --rotate endpoint        Generate a new CADDY_INBOUND_KEY (Endpoint API Key)
  --rotate network         Generate a new MAGNITUDE_NETWORK_KEY
  --rotate all             Generate both
  --rotate-endpoint-key    Alias for --rotate endpoint
  --rotate-network-key     Alias for --rotate network
  --rotate-keys            Alias for --rotate all
  --endpoint-key-file FILE
                           Read a replacement CADDY_INBOUND_KEY from FILE
                           (use `-` to read one line from stdin)
  --network-key-file FILE  Read a replacement MAGNITUDE_NETWORK_KEY from FILE
                           (`-` for stdin)

  CADDY_BASIC_AUTH_TOKEN is never accepted from input: it is always re-derived
  from CADDY_INBOUND_KEY. Secret keys are refused through --set; use the
  dedicated flags above so keys do not appear in shell history.

Configuration:
  --set KEY=VALUE          Set any supported key (repeatable)
  KEY=VALUE                Same as --set KEY=VALUE
  --show                   Show common current values; secrets are masked
  --show-all               Show every key documented in .env.example (masked)

Applying:
  --apply                  After a successful write, run docker compose up -d
  --no-apply               Never prompt and never run Compose
  --pull                   Pull images before recreating (implies --apply)
  --yes                    Do not prompt; apply unless --no-apply was given
  --dry-run                Validate and print the planned changes; do not write
  --non-interactive        Never prompt (automation)
  --no-validate            Skip scripts/validate.sh on the candidate file
  --no-print-secrets       Never print changed keys to the terminal

Other:
  --env FILE               Operate on FILE instead of <repo>/.env
  -h, --help               Show this help

Behaviour:
  - A timestamped backup (<env>.bak.<UTC timestamp>) is written with mode 0600.
  - .env is replaced atomically; comments, ordering, and unknown keys survive.
  - MAGNITUDE_ALLOWED_HOSTS follows PUBLIC_HOSTNAME when it is a derived
    single-host value (or the internal localhost default). Explicit lists are
    preserved but must include PUBLIC_HOSTNAME.
  - Changed values only take effect after containers are recreated. Re-running
    `docker compose restart` does not inject new environment variables.
  - Changed secrets are printed once only when stdout is a terminal, matching
    the installer's one-time summary. Use --no-print-secrets to suppress.

Examples:
  bash scripts/update.sh --show
  bash scripts/update.sh --set PUBLIC_HOSTNAME=inference.example.com \
    --set ACME_EMAIL=ops@example.com
  bash scripts/update.sh --rotate-endpoint-key --apply
  bash scripts/update.sh --rotate network
  printf '%s\n' "$NEW_KEY" | \
    bash scripts/update.sh --endpoint-key-file - --apply
  bash scripts/update.sh --set EMBEDDING_MODEL=BAAI/bge-base-en-v1.5 --dry-run

Exit codes: 0 success, 1 error, 2 usage error.
EOF
}

# ---- Argument parsing ------------------------------------------------------

add_set_arg() {
  local arg=$1 key value
  [[ $arg == *=* ]] || usage_error "expected KEY=VALUE, got: $arg"
  key=${arg%%=*}
  value=${arg#*=}
  [[ $key =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || usage_error "invalid key name: $key"
  if [[ ${HAS_SET[$key]-0} == 1 ]]; then
    usage_error "duplicate assignment for $key"
  fi
  HAS_SET[$key]=1
  SET_KEYS+=("$key")
  SET_VALUES[$key]=$value
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env)
      need_arg "$@"
      ENV_FILE=$2
      shift
      ;;
    --env=*)
      ENV_FILE=${1#*=}
      [[ -n $ENV_FILE ]] || usage_error '--env requires a value'
      ;;
    --show) SHOW=1 ;;
    --show-all)
      SHOW=1
      SHOW_ALL=1
      ;;
    --set)
      need_arg "$@"
      add_set_arg "$2"
      shift
      ;;
    --set=*)
      add_set_arg "${1#*=}"
      ;;
    --rotate)
      need_arg "$@"
      case "${2,,}" in
        endpoint|caddy|inbound|caddy-inbound) ROTATE_ENDPOINT=1 ;;
        network|magnitude|magnitude-network) ROTATE_NETWORK=1 ;;
        all|both|keys|all-keys) ROTATE_ENDPOINT=1; ROTATE_NETWORK=1 ;;
        *) usage_error '--rotate expects endpoint, network, or all' ;;
      esac
      shift
      ;;
    --rotate=*)
      rotate_value=${1#*=}
      case "${rotate_value,,}" in
        endpoint|caddy|inbound|caddy-inbound) ROTATE_ENDPOINT=1 ;;
        network|magnitude|magnitude-network) ROTATE_NETWORK=1 ;;
        all|both|keys|all-keys) ROTATE_ENDPOINT=1; ROTATE_NETWORK=1 ;;
        *) usage_error '--rotate expects endpoint, network, or all' ;;
      esac
      ;;
    --rotate-endpoint-key|--rotate-caddy-key) ROTATE_ENDPOINT=1 ;;
    --rotate-network-key|--rotate-magnitude-key) ROTATE_NETWORK=1 ;;
    --rotate-keys|--rotate-all-keys)
      ROTATE_ENDPOINT=1
      ROTATE_NETWORK=1
      ;;
    --endpoint-key-file|--caddy-key-file)
      need_arg "$@"
      ENDPOINT_KEY_FILE=$2
      shift
      ;;
    --endpoint-key-file=*|--caddy-key-file=*)
      ENDPOINT_KEY_FILE=${1#*=}
      [[ -n $ENDPOINT_KEY_FILE ]] || usage_error '--endpoint-key-file requires a value'
      ;;
    --network-key-file|--magnitude-key-file)
      need_arg "$@"
      NETWORK_KEY_FILE=$2
      shift
      ;;
    --network-key-file=*|--magnitude-key-file=*)
      NETWORK_KEY_FILE=${1#*=}
      [[ -n $NETWORK_KEY_FILE ]] || usage_error '--network-key-file requires a value'
      ;;
    --apply) APPLY_MODE=yes ;;
    --no-apply) APPLY_MODE=no ;;
    --pull)
      PULL=1
      APPLY_MODE=yes
      ;;
    --yes|-y) ASSUME_YES=1 ;;
    --non-interactive) NO_PROMPT=1 ;;
    --dry-run) DRY_RUN=1 ;;
    --no-validate) RUN_VALIDATE=0 ;;
    --no-print-secrets) PRINT_SECRETS=0 ;;
    --help|-h)
      usage
      exit 0
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        add_set_arg "$1"
        shift
      done
      break
      ;;
    -*) usage_error "unknown option: $1" ;;
    *) add_set_arg "$1" ;;
  esac
  shift
done

if (( ROTATE_ENDPOINT )) && [[ -n $ENDPOINT_KEY_FILE ]]; then
  usage_error '--endpoint-key-file cannot be combined with endpoint key rotation'
fi
if (( ROTATE_NETWORK )) && [[ -n $NETWORK_KEY_FILE ]]; then
  usage_error '--network-key-file cannot be combined with network key rotation'
fi
if [[ $ENDPOINT_KEY_FILE == - && $NETWORK_KEY_FILE == - ]]; then
  usage_error 'only one key file can read from stdin (-)'
fi
if (( DRY_RUN )) && { [[ $APPLY_MODE == yes ]] || (( PULL )); }; then
  usage_error '--dry-run cannot be combined with --apply or --pull'
fi
if (( PULL )) && [[ $APPLY_MODE == no ]]; then
  usage_error '--pull cannot be combined with --no-apply'
fi
if (( SHOW )); then
  if (( ${#SET_KEYS[@]} > 0 )) || (( ROTATE_ENDPOINT || ROTATE_NETWORK )) \
    || [[ -n $ENDPOINT_KEY_FILE || -n $NETWORK_KEY_FILE ]]; then
    usage_error '--show cannot be combined with updates'
  fi
fi

HAS_UPDATES=0
if (( ${#SET_KEYS[@]} > 0 )); then HAS_UPDATES=1; fi
if (( ROTATE_ENDPOINT || ROTATE_NETWORK )); then HAS_UPDATES=1; fi
if [[ -n $ENDPOINT_KEY_FILE || -n $NETWORK_KEY_FILE ]]; then HAS_UPDATES=1; fi

if [[ -t 0 && -t 1 ]] && (( NO_PROMPT == 0 )); then
  INTERACTIVE=1
fi

if (( SHOW == 0 && HAS_UPDATES == 0 && INTERACTIVE == 0 )); then
  usage_error 'no updates specified; pass KEY=VALUE, --set, or --rotate (see --help)'
fi

# ---- Supported keys --------------------------------------------------------

[[ -f $EXAMPLE_FILE ]] || die "key reference not found: $EXAMPLE_FILE"

declare -A KNOWN=()
declare -A SUPPORTED=()
declare -a ALL_KEYS=()

while IFS= read -r line || [[ -n $line ]]; do
  line=${line%$'\r'}
  [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)= ]] || continue
  key=${BASH_REMATCH[2]}
  if [[ ${KNOWN[$key]-0} == 1 ]]; then continue; fi
  KNOWN[$key]=1
  ALL_KEYS+=("$key")
  # CADDY_BASIC_AUTH_TOKEN is managed but derived, never directly settable.
  if [[ $key == CADDY_BASIC_AUTH_TOKEN ]]; then continue; fi
  SUPPORTED[$key]=1
done < "$EXAMPLE_FILE"

if (( ${#ALL_KEYS[@]} == 0 )); then
  die "no KEY=VALUE entries found in $EXAMPLE_FILE"
fi

is_supported() {
  [[ ${SUPPORTED[$1]-0} == 1 ]]
}

# ---- Load current state ----------------------------------------------------

if [[ ! -f $ENV_FILE ]]; then
  die "environment file not found: $ENV_FILE (run bash scripts/install.sh first)"
fi
if [[ -L $ENV_FILE ]]; then
  die "refusing to update a symbolic link: $ENV_FILE"
fi
[[ -r $ENV_FILE ]] || die "environment file is not readable: $ENV_FILE"

declare -A EXISTING=()
declare -A ENV_RAW=()
declare -A CONFIG=()
declare -A CHANGED=()
declare -a UNKNOWN_LINES=()

env_file_parse "$ENV_FILE" EXISTING ENV_RAW UNKNOWN_LINES KNOWN

for key in "${ALL_KEYS[@]}"; do
  CONFIG[$key]=${EXISTING[$key]-}
done

# ---- Value normalization and validation ------------------------------------

normalize_value() {
  local key=$1 value=$2

  case "$key" in
    EXPOSURE_MODE)
      case "${value,,}" in
        public|p) value=public ;;
        openapi|open-api|api) value=openapi ;;
        internal|private|i) value=internal ;;
      esac
      ;;
    PUBLIC_HOSTNAME) value=${value,,} ;;
    MAGNITUDE_BIND_ADDRESS|CADDY_HTTP_BIND_ADDRESS|CADDY_HTTPS_BIND_ADDRESS|CADDY_ADMIN_BIND_ADDRESS)
      # Docker port mappings require IPv6 literals in brackets: [::1]:10100:10100.
      if [[ $value == *:* && $value != \[*\] ]]; then
        value="[$value]"
      fi
      ;;
  esac

  printf '%s' "$value"
}

validate_value() {
  local key=$1 value=$2
  local path

  reject_newlines "$key" "$value"

  case "$key" in
    EXPOSURE_MODE)
      validate_exposure_mode "$key" "$value"
      ;;
    PUBLIC_HOSTNAME)
      validate_hostname "$key" "$value"
      ;;
    ACME_EMAIL)
      validate_email "$key" "$value"
      ;;
    WILDCARD_REDIRECT_URL)
      validate_http_url "$key" "$value"
      ;;
    WILDCARD_REDIRECT_CODE)
      case "$value" in
        temporary|permanent|301|302|303|307|308|401|html) ;;
        *) env_error "$key is not supported by Caddy redir" ;;
      esac
      ;;
    MAGNITUDE_BIND_ADDRESS|CADDY_HTTP_BIND_ADDRESS|CADDY_HTTPS_BIND_ADDRESS|CADDY_ADMIN_BIND_ADDRESS)
      validate_bind_address "$key" "$value"
      ;;
    MAGNITUDE_HOST_PORT|CADDY_HTTP_HOST_PORT|CADDY_HTTPS_HOST_PORT|CADDY_ADMIN_HOST_PORT|INFINITY_PORT)
      validate_port "$key" "$value"
      ;;
    CADDY_INBOUND_KEY)
      validate_printable_nospace "$key" "$value"
      ;;
    MAGNITUDE_NETWORK_KEY)
      validate_printable_nospace "$key" "$value"
      if (( ${#value} < 16 || ${#value} > 512 )); then
        env_error "$key must contain 16 to 512 printable characters"
      fi
      ;;
    EMBEDDING_MODEL)
      [[ -n $value ]] || env_error "$key is required; set an embedding model id"
      [[ $value != *[[:space:]]* ]] || env_error "$key must not contain whitespace"
      [[ $value != -* ]] || env_error "$key must not begin with '-'"
      ;;
    COMPLETION_MODEL)
      validate_completion_model_value "$value"
      ;;
    CADDY_AUTH_EXEMPT_PATHS)
      [[ -n $value ]] || env_error "$key must not be empty"
      for path in $value; do
        validate_absolute_path "$key" "$path"
      done
      ;;
    EMBEDDINGS_PUBLIC_PATH|INFINITY_URL_PREFIX)
      validate_absolute_path "$key" "$value"
      ;;
    INFINITY_REDIRECT_SLASH)
      [[ -z $value ]] || validate_absolute_path "$key" "$value"
      ;;
    OPENAI_PUBLIC_PREFIX|MAGNITUDE_API_PREFIX)
      validate_openai_prefix "$key" "$value"
      ;;
    INFINITY_UPSTREAM|MAGNITUDE_UPSTREAM)
      validate_upstream "$key" "$value"
      ;;
    MAGNITUDE_ALLOWED_HOSTS)
      validate_magnitude_allowed_hosts "$key" "$value"
      ;;
    CADDY_ADMIN)
      [[ -n $value ]] || env_error "$key must not be empty"
      if [[ $value != off ]]; then
        [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
      fi
      ;;
    CADDY_METRICS)
      case "$value" in
        ''|metrics) ;;
        *) env_error "$key must be empty or 'metrics'" ;;
      esac
      ;;
    CADDY_LOG_CREDENTIALS)
      case "$value" in
        ''|log_credentials) ;;
        *) env_error "$key must be empty or 'log_credentials'" ;;
      esac
      ;;
    CADDY_BLOCKED_STATUS)
      validate_integer "$key" "$value" 100
      (( value <= 599 )) || env_error "$key must be at most 599"
      ;;
    CADDY_BLOCKED_MESSAGE|CADDY_AUTH_SCHEME|MAGNITUDE_AUTH_SCHEME)
      [[ -n $value ]] || env_error "$key must not be empty"
      [[ $value != *\"* ]] || env_error "$key must not contain a double quote"
      ;;
    CADDY_AUTH_HEADER|CADDY_LOG_OUTPUT|CADDY_LOG_FORMAT|CADDY_LOG_LEVEL| \
      MAGNITUDE_AUTH_HEADER|INFINITY_SERVED_MODEL_NAME|INFINITY_DTYPE| \
      INFINITY_LOG_LEVEL|INFINITY_ENGINE|INFINITY_EMBEDDING_DTYPE|INFINITY_POOLING_METHOD| \
      DOCKER_NETWORK_NAME|DOCKER_NETWORK_DRIVER)
      [[ -n $value ]] || env_error "$key must not be empty"
      [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
      ;;
    CADDY_IMAGE|CADDY_CONTAINER_NAME|CADDY_RESTART_POLICY|CADDY_DATA_VOLUME|CADDY_CONFIG_VOLUME| \
      INFINITY_IMAGE|INFINITY_CONTAINER_NAME|INFINITY_RESTART_POLICY| \
      MAGNITUDE_IMAGE|MAGNITUDE_CONTAINER_NAME|MAGNITUDE_RESTART_POLICY|MAGNITUDE_DATA_VOLUME)
      [[ -n $value ]] || env_error "$key must not be empty"
      [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
      ;;
    INFINITY_HOST)
      [[ -n $value ]] || env_error "$key must not be empty"
      [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
      ;;
    INFINITY_REVISION|INFINITY_DEVICE_ID)
      [[ -z $value || ! $value =~ [[:space:]] ]] \
        || env_error "$key must be empty or contain no whitespace"
      ;;
    INFINITY_DEVICE)
      [[ $value == cpu ]] || env_error "$key must be cpu (this stack is CPU-only)"
      ;;
    INFINITY_PROXY_ROOT_PATH)
      [[ -z $value ]] || validate_absolute_path "$key" "$value"
      ;;
    MAGNITUDE_MEM_LIMIT)
      [[ $value == 0 || $value =~ ^[0-9]+[bkmgBKMG]$ ]] \
        || env_error "$key must be 0 or a byte-size limit such as 8g"
      ;;
    COMPOSE_PROJECT_NAME)
      [[ -z $value || $value =~ ^[a-z0-9][a-z0-9_-]*$ ]] \
        || env_error "$key must be lowercase alphanumeric with - or _"
      ;;
    COMPOSE_PROFILES)
      [[ -z $value || ! $value =~ [[:space:]] ]] \
        || env_error "$key must be empty or contain no whitespace"
      ;;
    INFINITY_BATCH_SIZE|INFINITY_QUEUE_SIZE|INFINITY_MAX_CLIENT_BATCH_SIZE)
      validate_integer "$key" "$value" 1
      ;;
    INFINITY_ANONYMOUS_USAGE_STATS|DO_NOT_TRACK|INFINITY_TRUST_REMOTE_CODE| \
      INFINITY_MODEL_WARMUP|INFINITY_VECTOR_DISK_CACHE|INFINITY_LENGTHS_VIA_TOKENIZE| \
      INFINITY_COMPILE|INFINITY_BETTERTRANSFORMER|INFINITY_PRELOAD_ONLY| \
      INFINITY_PERMISSIVE_CORS|INFINITY_ONNX_DISABLE_OPTIMIZE|INFINITY_ONNX_DO_NOT_PREFER_QUANTIZED)
      validate_bool "$key" "$value"
      ;;
    CADDYFILE_HOST_PATH|LOCALTIME_PATH)
      [[ -n $value ]] || env_error "$key must not be empty"
      ;;
    *) ;;
  esac
}

# Run validate_value without letting its env_error hook terminate the process.
# Prints the error message on failure.
validate_value_result() {
  local err
  if err=$( (
    env_error() {
      printf '%s' "$*"
      exit 1
    }
    validate_value "$@"
  ) 2>&1 ); then
    return 0
  fi
  printf '%s' "$err"
  return 1
}

try_apply_set() {
  local key=$1 value=$2 err

  LAST_ERROR=""
  case "$key" in
    CADDY_BASIC_AUTH_TOKEN)
      LAST_ERROR='CADDY_BASIC_AUTH_TOKEN is derived; update CADDY_INBOUND_KEY instead'
      return 1
      ;;
    CADDY_INBOUND_KEY)
      LAST_ERROR='refusing secret via --set; use --rotate-endpoint-key or --endpoint-key-file FILE'
      return 1
      ;;
    MAGNITUDE_NETWORK_KEY)
      LAST_ERROR='refusing secret via --set; use --rotate-network-key or --network-key-file FILE'
      return 1
      ;;
  esac
  if ! is_supported "$key"; then
    LAST_ERROR="unsupported key: $key (see --show-all or .env.example)"
    return 1
  fi

  value=$(normalize_value "$key" "$value")
  if ! err=$(validate_value_result "$key" "$value"); then
    LAST_ERROR=$err
    return 1
  fi

  CONFIG[$key]=$value
  if [[ $key == MAGNITUDE_ALLOWED_HOSTS ]]; then
    EXPLICIT_ALLOWED=1
  fi
  return 0
}

# ---- Display ---------------------------------------------------------------

display_value() {
  local value=$1
  if [[ -z $value ]]; then
    printf '<unset>'
  elif (( ${#value} > 160 )); then
    printf '%s... (%d chars)' "${value:0:157}" "${#value}"
  else
    printf '%s' "$value"
  fi
}

show_config() {
  local key value derived token_status line
  local -a curated=(
    EXPOSURE_MODE
    PUBLIC_HOSTNAME
    ACME_EMAIL
    WILDCARD_REDIRECT_URL
    WILDCARD_REDIRECT_CODE
    MAGNITUDE_BIND_ADDRESS
    MAGNITUDE_HOST_PORT
    MAGNITUDE_ALLOWED_HOSTS
    EMBEDDING_MODEL
    INFINITY_SERVED_MODEL_NAME
    COMPLETION_MODEL
    CADDY_INBOUND_KEY
    MAGNITUDE_NETWORK_KEY
    CADDY_BASIC_AUTH_TOKEN
    CADDY_IMAGE
    INFINITY_IMAGE
    MAGNITUDE_IMAGE
  )
  local -a keys=()
  local -a unknown_keys=()
  local -A reported=()

  printf 'Configuration: %s\n' "$ENV_FILE"

  if (( SHOW_ALL )); then
    keys=("${ALL_KEYS[@]}")
  else
    keys=("${curated[@]}")
  fi

  if [[ -n ${CONFIG[CADDY_INBOUND_KEY]-} ]]; then
    if derived=$(basic_auth_token "${CONFIG[CADDY_INBOUND_KEY]}" 2>/dev/null); then
      if [[ ${CONFIG[CADDY_BASIC_AUTH_TOKEN]-} == "$derived" ]]; then
        token_status='<set; matches CADDY_INBOUND_KEY>'
      else
        token_status='<set; STALE - repaired by the next update>'
      fi
    else
      token_status='<set; unable to derive>'
    fi
  else
    token_status='<unset>'
  fi

  for key in "${keys[@]}"; do
    if ! is_supported "$key" && [[ $key != CADDY_BASIC_AUTH_TOKEN ]]; then
      continue
    fi
    value=${CONFIG[$key]-}
    case "$key" in
      CADDY_INBOUND_KEY|MAGNITUDE_NETWORK_KEY)
        if [[ -z $value ]]; then
          printf '  %s=<unset>\n' "$key"
        else
          printf '  %s=<set; %d chars>\n' "$key" "${#value}"
        fi
        ;;
      CADDY_BASIC_AUTH_TOKEN)
        printf '  %s=%s\n' "$key" "$token_status"
        ;;
      *)
        if [[ -z $value ]]; then
          printf '  %s=<empty>\n' "$key"
        else
          printf '  %s=%s\n' "$key" "$(display_value "$value")"
        fi
        ;;
    esac
  done

  for line in "${UNKNOWN_LINES[@]}"; do
    if [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)= ]]; then
      key=${BASH_REMATCH[2]}
      [[ ${reported[$key]-0} == 1 ]] && continue
      reported[$key]=1
      unknown_keys+=("$key")
    fi
  done

  if (( ${#unknown_keys[@]} > 0 )); then
    printf 'Preserved unknown keys (values hidden): %s\n' "${unknown_keys[*]}"
  fi

  printf '\nUpdate:  bash scripts/update.sh --set KEY=VALUE\n'
  printf 'Keys:    bash scripts/update.sh --show-all\n'
  printf 'Rotate:  bash scripts/update.sh --rotate all\n'
}

if (( SHOW )); then
  show_config
  exit 0
fi

# ---- Secret input and generation -------------------------------------------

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

read_secret_stream() {
  local value extra
  IFS= read -r value || true
  value=${value%$'\r'}
  if IFS= read -r extra; then
    die 'secret input must contain exactly one line'
  fi
  [[ -n $value ]] || die 'secret input is empty'
  printf '%s' "$value"
}

read_secret_file() {
  local file=$1
  if [[ $file == - ]]; then
    read_secret_stream
  else
    [[ -f $file ]] || die "secret file not found: $file"
    [[ -r $file ]] || die "secret file is not readable: $file"
    read_secret_stream < "$file"
  fi
}

# ---- Interactive menu ------------------------------------------------------

prompt_line() {
  local label=$1 default=$2 answer
  printf '%s [%s]: ' "$label" "$default" >&2
  IFS= read -r answer || return 1
  printf '%s' "$answer"
}

prompt_secret_line() {
  local label=$1 answer
  printf '%s (hidden; empty cancels): ' "$label" >&2
  IFS= read -rs answer || {
    printf '\n' >&2
    return 1
  }
  printf '\n' >&2
  printf '%s' "$answer"
}

interactive_set_line() {
  local key=$1 label=$2 current answer err

  current=${CONFIG[$key]-}
  answer=$(prompt_line "$label" "${current:-empty}") || return 1
  [[ -n $answer ]] || return 0

  answer=$(normalize_value "$key" "$answer")
  if ! err=$(validate_value_result "$key" "$answer"); then
    printf '  Invalid %s: %s\n' "$key" "$err" >&2
    return 0
  fi
  CONFIG[$key]=$answer
  if [[ $key == MAGNITUDE_ALLOWED_HOSTS ]]; then EXPLICIT_ALLOWED=1; fi
  return 0
}

interactive_set_secret() {
  local key=$1 label=$2 answer err
  answer=$(prompt_secret_line "$label") || return 1
  [[ -n $answer ]] || return 0

  if ! err=$(validate_value_result "$key" "$answer"); then
    printf '  Invalid %s: %s\n' "$key" "$err" >&2
    return 0
  fi
  CONFIG[$key]=$answer
  return 0
}

confirm_rotation() {
  local what=$1 answer
  printf 'Rotating %s invalidates existing clients. Continue? [y/N]: ' "$what" >&2
  IFS= read -r answer || return 1
  case "${answer,,}" in y|yes) return 0 ;; *) return 1 ;; esac
}

menu_keys() {
  local choice
  while :; do
    printf '\nAPI keys\n' >&2
    printf '  1) Rotate Endpoint API Key (CADDY_INBOUND_KEY)\n' >&2
    printf '  2) Rotate Magnitude network key\n' >&2
    printf '  3) Rotate both keys\n' >&2
    printf '  4) Replace Endpoint API Key (hidden input)\n' >&2
    printf '  5) Replace network key (hidden input)\n' >&2
    printf '  0) Back\n' >&2
    printf 'Choice [0]: ' >&2
    IFS= read -r choice || return 1
    [[ -n $choice ]] || return 0
    case "$choice" in
      1)
        if confirm_rotation 'the Endpoint API Key'; then
          CONFIG[CADDY_INBOUND_KEY]=$(random_hex 32)
          printf '  New endpoint key generated; it will be shown once after writing.\n' >&2
        fi
        ;;
      2)
        if confirm_rotation 'the Magnitude network key'; then
          CONFIG[MAGNITUDE_NETWORK_KEY]=$(random_hex 32)
          printf '  New network key generated; it will be shown once after writing.\n' >&2
        fi
        ;;
      3)
        if confirm_rotation 'both keys'; then
          CONFIG[CADDY_INBOUND_KEY]=$(random_hex 32)
          CONFIG[MAGNITUDE_NETWORK_KEY]=$(random_hex 32)
          printf '  New keys generated; they will be shown once after writing.\n' >&2
        fi
        ;;
      4) interactive_set_secret CADDY_INBOUND_KEY 'New Endpoint API Key' ;;
      5) interactive_set_secret MAGNITUDE_NETWORK_KEY 'New Magnitude network key' ;;
      0) return 0 ;;
      *) printf '  Enter 0-5.\n' >&2 ;;
    esac
  done
}

menu_domain() {
  interactive_set_line PUBLIC_HOSTNAME 'Public hostname (PUBLIC_HOSTNAME)' || return 1
  interactive_set_line ACME_EMAIL 'ACME contact email' || return 1
  interactive_set_line WILDCARD_REDIRECT_URL 'Wildcard redirect URL' || return 1
  interactive_set_line WILDCARD_REDIRECT_CODE 'Wildcard redirect code' || return 1
}

menu_models() {
  interactive_set_line EMBEDDING_MODEL 'Embedding model id (owner/repo)' || return 1
  interactive_set_line INFINITY_SERVED_MODEL_NAME 'Embeddings API model alias' || return 1
  interactive_set_line COMPLETION_MODEL 'Completion model id/repo (empty allowed)' || return 1
}

menu_exposure() {
  interactive_set_line EXPOSURE_MODE 'Exposure mode (public, openapi, internal)' || return 1
  interactive_set_line MAGNITUDE_BIND_ADDRESS 'Magnitude bind address' || return 1
  interactive_set_line MAGNITUDE_HOST_PORT 'Magnitude host port' || return 1
}

menu_images() {
  interactive_set_line CADDY_IMAGE 'Caddy image' || return 1
  interactive_set_line INFINITY_IMAGE 'Infinity image' || return 1
  interactive_set_line MAGNITUDE_IMAGE 'Magnitude image' || return 1
}

menu_advanced() {
  local answer key value
  while :; do
    printf '\nEnter KEY=VALUE (empty to go back): ' >&2
    IFS= read -r answer || return 1
    [[ -n $answer ]] || return 0
    if [[ $answer != *=* ]]; then
      printf '  Expected KEY=VALUE.\n' >&2
      continue
    fi
    key=${answer%%=*}
    value=${answer#*=}
    if [[ ! $key =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
      printf '  Invalid key name: %s\n' "$key" >&2
      continue
    fi
    if ! try_apply_set "$key" "$value"; then
      printf '  %s\n' "$LAST_ERROR" >&2
      continue
    fi
    printf '  Set %s.\n' "$key" >&2
  done
}

interactive_menu() {
  local choice
  show_config
  while :; do
    printf '\nUpdate %s\n' "$ENV_FILE" >&2
    printf '  1) API keys\n' >&2
    printf '  2) Domain, TLS, and redirect settings\n' >&2
    printf '  3) Models\n' >&2
    printf '  4) Exposure mode and direct access\n' >&2
    printf '  5) Container images\n' >&2
    printf '  6) Advanced: set any supported key\n' >&2
    printf '  0) Review and apply\n' >&2
    printf 'Choice [0]: ' >&2
    IFS= read -r choice || return 1
    [[ -n $choice ]] || break
    case "$choice" in
      1) menu_keys || return 1 ;;
      2) menu_domain || return 1 ;;
      3) menu_models || return 1 ;;
      4) menu_exposure || return 1 ;;
      5) menu_images || return 1 ;;
      6) menu_advanced || return 1 ;;
      0) break ;;
      *) printf '  Enter 0-6.\n' >&2 ;;
    esac
  done
  return 0
}

# ---- Apply requested edits -------------------------------------------------

for key in "${SET_KEYS[@]}"; do
  if ! try_apply_set "$key" "${SET_VALUES[$key]}"; then
    die "$LAST_ERROR"
  fi
done

if [[ -n $ENDPOINT_KEY_FILE ]]; then
  ENDPOINT_VALUE=$(read_secret_file "$ENDPOINT_KEY_FILE")
  if ! err=$(validate_value_result CADDY_INBOUND_KEY "$ENDPOINT_VALUE"); then
    die "$err"
  fi
  CONFIG[CADDY_INBOUND_KEY]=$ENDPOINT_VALUE
fi

if [[ -n $NETWORK_KEY_FILE ]]; then
  NETWORK_VALUE=$(read_secret_file "$NETWORK_KEY_FILE")
  if ! err=$(validate_value_result MAGNITUDE_NETWORK_KEY "$NETWORK_VALUE"); then
    die "$err"
  fi
  CONFIG[MAGNITUDE_NETWORK_KEY]=$NETWORK_VALUE
fi

if (( ROTATE_ENDPOINT )); then
  CONFIG[CADDY_INBOUND_KEY]=$(random_hex 32)
fi
if (( ROTATE_NETWORK )); then
  CONFIG[MAGNITUDE_NETWORK_KEY]=$(random_hex 32)
fi

if (( ROTATE_ENDPOINT || ROTATE_NETWORK )); then
  while [[ -n ${CONFIG[CADDY_INBOUND_KEY]-} \
    && ${CONFIG[CADDY_INBOUND_KEY]-} == "${CONFIG[MAGNITUDE_NETWORK_KEY]-}" ]]; do
    if (( ROTATE_ENDPOINT )); then CONFIG[CADDY_INBOUND_KEY]=$(random_hex 32); fi
    if (( ROTATE_NETWORK )); then CONFIG[MAGNITUDE_NETWORK_KEY]=$(random_hex 32); fi
  done
fi

if (( HAS_UPDATES == 0 && INTERACTIVE )); then
  interactive_menu
fi

# Re-check secret equality after CLI or interactive edits.
if [[ -n ${CONFIG[CADDY_INBOUND_KEY]-} && -n ${CONFIG[MAGNITUDE_NETWORK_KEY]-} \
  && ${CONFIG[CADDY_INBOUND_KEY]} == "${CONFIG[MAGNITUDE_NETWORK_KEY]}" ]]; then
  die 'CADDY_INBOUND_KEY and MAGNITUDE_NETWORK_KEY must be different'
fi

# ---- Keep the derived Browser Basic token and host allowlist in sync -------

if [[ -n ${CONFIG[CADDY_INBOUND_KEY]-} ]]; then
  DERIVED_TOKEN=$(basic_auth_token "${CONFIG[CADDY_INBOUND_KEY]}")
  CONFIG[CADDY_BASIC_AUTH_TOKEN]=$DERIVED_TOKEN
fi

list_contains_host() {
  local list=$1 host=$2 item
  local -a items=()
  IFS=, read -r -a items <<< "$list"
  for item in "${items[@]}"; do
    item=${item#"${item%%[![:space:]]*}"}
    item=${item%"${item##*[![:space:]]}"}
    if [[ ${item,,} == "${host,,}" ]]; then return 0; fi
  done
  return 1
}

is_internal_default_allowlist() {
  local value=${1,,}
  [[ $value == 'localhost,127.0.0.1' || $value == '127.0.0.1,localhost' ]]
}

sync_allowed_hosts() {
  local mode=${CONFIG[EXPOSURE_MODE]:-public}
  local host=${CONFIG[PUBLIC_HOSTNAME]-}
  local allowed=${CONFIG[MAGNITUDE_ALLOWED_HOSTS]-}

  if [[ $mode == internal ]]; then
    if (( EXPLICIT_ALLOWED == 0 )) \
      && { [[ -z $allowed || $allowed != *,* ]] || is_internal_default_allowlist "$allowed"; }; then
      CONFIG[MAGNITUDE_ALLOWED_HOSTS]='localhost,127.0.0.1'
    fi
    return 0
  fi

  [[ -n $host ]] || return 0

  if (( EXPLICIT_ALLOWED )); then
    # An allowlist supplied in this run is authoritative, but it still has to
    # agree with PUBLIC_HOSTNAME or the resulting .env is inconsistent.
    if [[ $allowed == *,* ]]; then
      list_contains_host "$allowed" "$host" \
        || die "MAGNITUDE_ALLOWED_HOSTS is an explicit list that does not include PUBLIC_HOSTNAME ($host); update both in the same run"
    elif [[ ${allowed,,} != "${host,,}" ]]; then
      die "single-host MAGNITUDE_ALLOWED_HOSTS ($allowed) must equal PUBLIC_HOSTNAME ($host); update both in the same run"
    fi
    return 0
  fi

  if [[ -z $allowed ]] || is_internal_default_allowlist "$allowed"; then
    CONFIG[MAGNITUDE_ALLOWED_HOSTS]=$host
    return 0
  fi

  if [[ $allowed != *,* ]]; then
    # Single-host values are treated as derived, matching install.sh.
    CONFIG[MAGNITUDE_ALLOWED_HOSTS]=$host
    return 0
  fi

  if ! list_contains_host "$allowed" "$host"; then
    die "MAGNITUDE_ALLOWED_HOSTS is an explicit list that does not include PUBLIC_HOSTNAME ($host); update both in the same run"
  fi
}

sync_allowed_hosts

# ---- Detect changes --------------------------------------------------------

for key in "${ALL_KEYS[@]}"; do
  if [[ ${CONFIG[$key]-} != ${EXISTING[$key]-} ]]; then
    CHANGED[$key]=1
  fi
done

CHANGED_COUNT=0
for key in "${ALL_KEYS[@]}"; do
  if [[ ${CHANGED[$key]-0} == 1 ]]; then
    CHANGED_COUNT=$((CHANGED_COUNT + 1))
  fi
done

if (( CHANGED_COUNT == 0 )); then
  printf 'No changes for %s\n' "$ENV_FILE"
  exit 0
fi

# ---- Required cross-field state --------------------------------------------

check_required_state() {
  local mode=${CONFIG[EXPOSURE_MODE]:-public}
  local key

  validate_exposure_mode EXPOSURE_MODE "$mode"

  if [[ $mode == internal ]]; then
    [[ -n ${CONFIG[MAGNITUDE_BIND_ADDRESS]-} ]] \
      || env_error 'MAGNITUDE_BIND_ADDRESS is required in internal mode'
    validate_value MAGNITUDE_BIND_ADDRESS "${CONFIG[MAGNITUDE_BIND_ADDRESS]}"
    [[ -n ${CONFIG[MAGNITUDE_HOST_PORT]-} ]] \
      || env_error 'MAGNITUDE_HOST_PORT is required in internal mode'
    validate_value MAGNITUDE_HOST_PORT "${CONFIG[MAGNITUDE_HOST_PORT]}"
  else
    for key in PUBLIC_HOSTNAME ACME_EMAIL WILDCARD_REDIRECT_URL; do
      [[ -n ${CONFIG[$key]-} ]] \
        || env_error "$key is required in $mode mode (no default)"
    done
    validate_value PUBLIC_HOSTNAME "${CONFIG[PUBLIC_HOSTNAME]}"
    validate_value ACME_EMAIL "${CONFIG[ACME_EMAIL]}"
    validate_value WILDCARD_REDIRECT_URL "${CONFIG[WILDCARD_REDIRECT_URL]}"
  fi

  [[ -n ${CONFIG[EMBEDDING_MODEL]-} ]] \
    || env_error 'EMBEDDING_MODEL is required; set an embedding model id (see README)'
  validate_value EMBEDDING_MODEL "${CONFIG[EMBEDDING_MODEL]}"

  [[ -n ${CONFIG[CADDY_INBOUND_KEY]-} ]] \
    || env_error 'CADDY_INBOUND_KEY is required; use --rotate-endpoint-key or --endpoint-key-file'
  validate_value CADDY_INBOUND_KEY "${CONFIG[CADDY_INBOUND_KEY]}"

  [[ -n ${CONFIG[MAGNITUDE_NETWORK_KEY]-} ]] \
    || env_error 'MAGNITUDE_NETWORK_KEY is required; use --rotate-network-key or --network-key-file'
  validate_value MAGNITUDE_NETWORK_KEY "${CONFIG[MAGNITUDE_NETWORK_KEY]}"

  if [[ ${CONFIG[CADDY_INBOUND_KEY]} == "${CONFIG[MAGNITUDE_NETWORK_KEY]}" ]]; then
    env_error 'CADDY_INBOUND_KEY and MAGNITUDE_NETWORK_KEY must be different'
  fi

  [[ -n ${CONFIG[CADDY_BASIC_AUTH_TOKEN]-} ]] \
    || env_error 'CADDY_BASIC_AUTH_TOKEN is required; it is derived from CADDY_INBOUND_KEY'
  validate_value CADDY_BASIC_AUTH_TOKEN "${CONFIG[CADDY_BASIC_AUTH_TOKEN]}"

  [[ -n ${CONFIG[MAGNITUDE_ALLOWED_HOSTS]-} ]] \
    || env_error 'MAGNITUDE_ALLOWED_HOSTS must not be empty'
  validate_value MAGNITUDE_ALLOWED_HOSTS "${CONFIG[MAGNITUDE_ALLOWED_HOSTS]}"
}

check_required_state

# ---- Candidate rendering ---------------------------------------------------

render_candidate() {
  local env_dir line key prefix
  local -A seen=()

  env_dir=$(dirname -- "$ENV_FILE")
  CANDIDATE=$(mktemp "$env_dir/.env.update.XXXXXX")
  chmod 600 "$CANDIDATE"

  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    if [[ $line =~ ^([[:space:]]*(export[[:space:]]+)?)([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      prefix=${BASH_REMATCH[1]}
      key=${BASH_REMATCH[3]}
      if [[ ${CHANGED[$key]-0} == 1 ]]; then
        if [[ ${seen[$key]-0} == 0 ]]; then
          printf '%s%s=%s\n' "$prefix" "$key" "$(dotenv_quote "${CONFIG[$key]-}")" >> "$CANDIDATE"
          seen[$key]=1
        fi
        continue
      fi
    fi
    printf '%s\n' "$line" >> "$CANDIDATE"
  done < "$ENV_FILE"

  for key in "${ALL_KEYS[@]}"; do
    if [[ ${CHANGED[$key]-0} == 1 && ${seen[$key]-0} == 0 ]]; then
      printf '%s=%s\n' "$key" "$(dotenv_quote "${CONFIG[$key]-}")" >> "$CANDIDATE"
      seen[$key]=1
    fi
  done

  chmod 600 "$CANDIDATE"
}

validate_candidate() {
  local out
  if (( RUN_VALIDATE == 0 )); then
    printf 'WARNING: full validation disabled (--no-validate); only changed keys were checked.\n' >&2
    return 0
  fi
  if [[ ! -f $VALIDATE_SH ]]; then
    printf 'WARNING: %s not found; skipping full validation.\n' "$VALIDATE_SH" >&2
    return 0
  fi

  if ! out=$(COMPOSE_FILE="$COMPOSE_FILE" REPO_ROOT="$REPO_ROOT" \
    bash "$VALIDATE_SH" --env "$CANDIDATE" --no-color --quiet 2>&1); then
    printf 'ERROR: candidate .env failed validation; original file left unchanged.\n' >&2
    printf '%s\n' "$out" >&2
    printf 'Fix the reported values (or re-run scripts/install.sh) and try again.\n' >&2
    exit 1
  fi
}

show_diff() {
  local key old new label
  printf 'Planned changes for %s:\n' "$ENV_FILE"
  for key in "${ALL_KEYS[@]}"; do
    [[ ${CHANGED[$key]-0} == 1 ]] || continue
    old=${EXISTING[$key]-}
    new=${CONFIG[$key]-}
    case "$key" in
      CADDY_INBOUND_KEY|MAGNITUDE_NETWORK_KEY)
        if [[ -z $old ]]; then
          label='(set)'
        elif [[ -z $new ]]; then
          label='(cleared)'
        else
          label='(rotated or replaced)'
        fi
        printf '  %s: %s\n' "$key" "$label"
        ;;
      CADDY_BASIC_AUTH_TOKEN)
        if [[ ${CHANGED[CADDY_INBOUND_KEY]-0} == 1 ]]; then
          printf '  %s: (re-derived from the new CADDY_INBOUND_KEY)\n' "$key"
        else
          printf '  %s: (repaired to match CADDY_INBOUND_KEY)\n' "$key"
        fi
        ;;
      *)
        printf '  %s: %s -> %s\n' "$key" "$(display_value "$old")" "$(display_value "$new")"
        ;;
    esac
  done
}

render_candidate
validate_candidate
show_diff

# ---- Decide whether to apply ----------------------------------------------

APPLY_NOW=0
if (( DRY_RUN )); then
  APPLY_NOW=0
elif [[ $APPLY_MODE == yes ]]; then
  APPLY_NOW=1
elif [[ $APPLY_MODE == no ]]; then
  APPLY_NOW=0
elif (( ASSUME_YES )); then
  APPLY_NOW=1
elif (( INTERACTIVE )); then
  printf '\nApply now with docker compose up -d? [y/N]: ' >&2
  if IFS= read -r answer; then
    case "${answer,,}" in y|yes) APPLY_NOW=1 ;; esac
  fi
fi

if (( DRY_RUN )); then
  printf 'DRY RUN: %s was not changed.\n' "$ENV_FILE"
  exit 0
fi

# ---- Backup and atomic replacement ----------------------------------------

write_env() {
  local backup n stamp
  stamp=$(date -u +%Y%m%dT%H%M%SZ)
  backup="$ENV_FILE.bak.$stamp"
  n=1
  while [[ -e $backup ]]; do
    backup="$ENV_FILE.bak.$stamp.$n"
    n=$((n + 1))
  done

  cp -- "$ENV_FILE" "$backup"
  chmod 600 "$backup"

  mv -f -- "$CANDIDATE" "$ENV_FILE"
  CANDIDATE=""
  chmod 600 "$ENV_FILE"
  BACKUP_FILE=$backup
}

write_env

printf 'Updated %d value(s) in %s\n' "$CHANGED_COUNT" "$ENV_FILE"
printf 'Backup: %s\n' "$BACKUP_FILE"
if (( RUN_VALIDATE )); then
  printf 'Validation: passed\n'
else
  printf 'Validation: skipped (--no-validate)\n'
fi

# ---- Optional deployment ---------------------------------------------------

apply_changes() {
  local mode=${CONFIG[EXPOSURE_MODE]:-public}
  local project=${CONFIG[COMPOSE_PROJECT_NAME]-}
  local caddy_host
  local -a compose=()

  command -v docker >/dev/null 2>&1 || die 'docker is required to apply changes'
  docker compose version >/dev/null 2>&1 || die 'docker compose v2 is required'
  docker info >/dev/null 2>&1 || die 'Docker daemon is not reachable; check permissions/service and retry'

  [[ -f $COMPOSE_FILE ]] || die "compose file not found: $COMPOSE_FILE"
  if [[ $mode != internal ]]; then
    caddy_host=${CONFIG[CADDYFILE_HOST_PATH]:-./Caddyfile}
    if [[ $caddy_host != /* ]]; then
      caddy_host="$REPO_ROOT/${caddy_host#./}"
    fi
    [[ -f $caddy_host ]] || die "Caddyfile not found: $caddy_host"
  fi

  compose=(docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE")
  if [[ -n $project ]]; then
    compose+=(-p "$project")
  fi

  export PUBLIC_HOSTNAME="${CONFIG[PUBLIC_HOSTNAME]-}"
  export ACME_EMAIL="${CONFIG[ACME_EMAIL]-}"
  export EXPOSURE_MODE="$mode"
  export MAGNITUDE_ALLOWED_HOSTS="${CONFIG[MAGNITUDE_ALLOWED_HOSTS]-}"
  export MAGNITUDE_BIND_ADDRESS="${CONFIG[MAGNITUDE_BIND_ADDRESS]-127.0.0.1}"
  export MAGNITUDE_HOST_PORT="${CONFIG[MAGNITUDE_HOST_PORT]-10100}"

  printf 'Validating Docker Compose configuration...\n'
  "${compose[@]}" config -q

  if (( PULL )); then
    printf 'Pulling images...\n'
    if [[ $mode == internal ]]; then
      "${compose[@]}" pull infinity magnitude
    else
      "${compose[@]}" pull
    fi
  fi

  if [[ $mode == internal ]]; then
    printf 'Starting internal-only stack (Magnitude + Infinity)...\n'
    "${compose[@]}" up -d infinity magnitude
    "${compose[@]}" stop caddy >/dev/null 2>&1 || true
    "${compose[@]}" rm -f caddy >/dev/null 2>&1 || true
  else
    printf 'Recreating changed containers...\n'
    "${compose[@]}" up -d
  fi
}

if (( APPLY_NOW )); then
  apply_changes
  printf 'Stack updated. Check status and logs with:\n'
  printf '  docker compose --env-file %q -f %q ps\n' "$ENV_FILE" "$COMPOSE_FILE"
  printf '  docker compose --env-file %q -f %q logs -f caddy magnitude\n' "$ENV_FILE" "$COMPOSE_FILE"
else
  printf 'Not applied. Recreate containers to load the new values with:\n'
  if [[ ${CONFIG[EXPOSURE_MODE]:-public} == internal ]]; then
    printf '  docker compose --env-file %q -f %q up -d infinity magnitude\n' "$ENV_FILE" "$COMPOSE_FILE"
  else
    printf '  docker compose --env-file %q -f %q up -d\n' "$ENV_FILE" "$COMPOSE_FILE"
  fi
  printf 'A restart alone does not inject changed environment variables.\n'
fi

if (( PRINT_SECRETS )) && [[ -t 1 ]]; then
  if [[ ${CHANGED[CADDY_INBOUND_KEY]-0} == 1 && -n ${CONFIG[CADDY_INBOUND_KEY]-} ]]; then
    printf '\nNew Endpoint API Key (CADDY_INBOUND_KEY): %s\n' "${CONFIG[CADDY_INBOUND_KEY]}"
    printf 'Update all public API clients and browser Basic auth (apikey / this key).\n'
  fi
  if [[ ${CHANGED[MAGNITUDE_NETWORK_KEY]-0} == 1 && -n ${CONFIG[MAGNITUDE_NETWORK_KEY]-} ]]; then
    printf '\nNew Magnitude network key (MAGNITUDE_NETWORK_KEY): %s\n' "${CONFIG[MAGNITUDE_NETWORK_KEY]}"
    printf 'Use it to sign in to the browser app/API and update service-to-service callers.\n'
  fi
fi

if [[ $BACKUP_FILE != "" ]]; then
  printf '\nIf the stack does not come up, restore the previous file with:\n'
  printf '  cp %q %q && chmod 600 %q\n' "$BACKUP_FILE" "$ENV_FILE" "$ENV_FILE"
fi
