#!/usr/bin/env bash
#
# Read-only consistency validator for the CPU-only inference stack.
#
# Confirms that the values in the rendered .env still agree with each other and
# with Caddyfile, docker-compose.yml, and .env.example. It never sources .env,
# never starts containers, and never prints secret values.
#
# Usage: bash scripts/validate.sh [options]
#
# Exit codes: 0 = consistent, 1 = errors (or warnings with --strict), 2 = usage.

set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="${REPO_ROOT:-$(cd -- "$SCRIPT_DIR/.." && pwd)}"
COMPOSE_FILE="${COMPOSE_FILE:-$REPO_ROOT/docker-compose.yml}"
INSTALL_SH="$SCRIPT_DIR/install.sh"
CADDYFILE="$REPO_ROOT/Caddyfile"
EXAMPLE_FILE="$REPO_ROOT/.env.example"

# Fixed container ports from docker-compose.yml; changes there require changing
# these constants (and this check), which is the point of the invariant.
CADDY_ADMIN_CONTAINER_PORT=2019
MAGNITUDE_CONTAINER_PORT=10100

# shellcheck source=lib/env.sh
source "$SCRIPT_DIR/lib/env.sh"

# ---- Options ---------------------------------------------------------------

ENV_FILE_ARG=""
EXAMPLE_MODE=0
DEEP=0
USE_DOCKER=0
STRICT=0
QUIET=0
COLOR=1

usage() {
  cat <<'EOF'
Usage: bash scripts/validate.sh [options]

Read-only check that the stack's environment values are internally consistent
and have not drifted from docker-compose.yml, Caddyfile, or .env.example.
Secret values are never printed.

Options:
  --env FILE       Validate FILE instead of <repo>/.env
  --example        Validate .env.example's structure and documentation parity
                   (skips live-value consistency checks)
  --deep           Also render scripts/install.sh with RENDER_ONLY=1 into a
                   temporary file and compare its defaults with .env.example
  --docker         Also run `docker compose config -q` and `caddy validate`
  --strict         Treat warnings as failures
  --quiet          Only print failures, warnings, and the summary
  --no-color       Disable ANSI color
  -h, --help       Show this help

Exit codes: 0 consistent, 1 errors (or warnings under --strict), 2 usage.
EOF
}

need_arg() {
  [[ $# -ge 2 && -n ${2-} ]] || {
    printf 'ERROR: %s requires a value\n' "$1" >&2
    exit 2
  }
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --env|--env-file)
      need_arg "$1" "${2-}"
      ENV_FILE_ARG=$2
      shift
      ;;
    --example) EXAMPLE_MODE=1 ;;
    --deep) DEEP=1 ;;
    --docker) USE_DOCKER=1 ;;
    --strict) STRICT=1 ;;
    --quiet|-q) QUIET=1 ;;
    --no-color) COLOR=0 ;;
    -h|--help) usage; exit 0 ;;
    *) printf 'ERROR: unknown option: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
  shift
done

if (( EXAMPLE_MODE )); then
  ENV_FILE=${ENV_FILE_ARG:-$EXAMPLE_FILE}
else
  ENV_FILE=${ENV_FILE_ARG:-$REPO_ROOT/.env}
fi

if [[ -t 1 ]] && (( COLOR )) && [[ -z ${NO_COLOR-} ]]; then
  TAG_OK=$'\033[32m[ok]\033[0m'
  TAG_WARN=$'\033[33m[warn]\033[0m'
  TAG_FAIL=$'\033[31m[fail]\033[0m'
  TAG_INFO=$'\033[2m[info]\033[0m'
  C_DIM=$'\033[2m'
  C_RST=$'\033[0m'
else
  TAG_OK='[ok]'
  TAG_WARN='[warn]'
  TAG_FAIL='[fail]'
  TAG_INFO='[info]'
  C_DIM=''
  C_RST=''
fi

# ---- Reporting -------------------------------------------------------------

CHECKS=0
ERRORS=0
WARNINGS=0

section() {
  (( QUIET )) && return 0
  printf '\n%s== %s ==%s\n' "$C_DIM" "$1" "$C_RST"
}

pass() {
  CHECKS=$((CHECKS + 1))
  (( QUIET )) && return 0
  printf '  %s   %s\n' "$TAG_OK" "$1"
}

fail() {
  ERRORS=$((ERRORS + 1))
  printf '  %s %s\n' "$TAG_FAIL" "$1"
}

warn() {
  WARNINGS=$((WARNINGS + 1))
  printf '  %s %s\n' "$TAG_WARN" "$1"
}

note() {
  (( QUIET )) && return 0
  printf '  %s %s\n' "$TAG_INFO" "$1"
}

hint() {
  (( QUIET )) && return 0
  printf '         %s%s%s\n' "$C_DIM" "$1" "$C_RST"
}

# Bind the shared validators' failure hook to the recorder.
env_error() { fail "$*"; }

# Run a shared validator and report success once if it recorded no error.
check() {
  local desc=$1
  shift
  local before=$ERRORS
  "$@"
  (( ERRORS > before )) || pass "$desc"
}

# ---- Small helpers ---------------------------------------------------------

val() { printf '%s' "${CFG[$1]-}"; }
trim() {
  local s=$1
  s=${s#"${s%%[![:space:]]*}"}
  s=${s%"${s##*[![:space:]]}"}
  printf '%s' "$s"
}
canon_file() {
  local f=$1
  [[ -e $f ]] || { printf '%s' "$f"; return; }
  ( cd -- "$(dirname -- "$f")" 2>/dev/null && printf '%s/%s' "$(pwd -P)" "$(basename -- "$f")" )
}

list_assignment_keys() {
  sed -n \
    -e 's/^[[:space:]]*export[[:space:]][[:space:]]*//' \
    -e 's/^[[:space:]]*\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' \
    "$1"
}

installer_output_keys() {
  [[ -f $INSTALL_SH ]] || return 0
  awk '
    /^OUTPUT_KEYS=\(/ { inblock = 1; next }
    inblock && /^\)/ { exit }
    inblock {
      line = $0
      sub(/#.*/, "", line)
      n = split(line, parts, /[[:space:]]+/)
      for (i = 1; i <= n; i++) {
        if (parts[i] ~ /^[A-Za-z_][A-Za-z0-9_]*$/) print parts[i]
      }
    }
  ' "$INSTALL_SH"
}

caddyfile_template_vars() {
  [[ -f $CADDYFILE ]] || return 0
  grep -oE '\{\$[A-Za-z_][A-Za-z0-9_]*\}' "$CADDYFILE" |
    sed -e 's/^{\$//' -e 's/}$//' | sort -u
}

caddyfile_runtime_vars() {
  [[ -f $CADDYFILE ]] || return 0
  grep -oE '\{env\.[A-Za-z_][A-Za-z0-9_]*\}' "$CADDYFILE" |
    sed -e 's/^{env\.//' -e 's/}$//' | sort -u
}

caddy_service_env_keys() {
  [[ -f $COMPOSE_FILE ]] || return 0
  awk '
    /^  caddy:[[:space:]]*$/ { in_caddy = 1; next }
    in_caddy && /^  [A-Za-z0-9_-]+:[[:space:]]*$/ { exit }
    in_caddy && /^    environment:[[:space:]]*$/ { in_env = 1; next }
    in_caddy && in_env && /^      [A-Za-z_][A-Za-z0-9_]*:/ {
      line = $0
      sub(/^[[:space:]]*/, "", line)
      sub(/:.*/, "", line)
      print line
    }
  ' "$COMPOSE_FILE"
}

compose_host_refs() {
  [[ -f $COMPOSE_FILE ]] || return 0
  grep -oE '\$\{[A-Za-z_][A-Za-z0-9_]*' "$COMPOSE_FILE" |
    sed 's/^\${//' | sort -u
}

declare -A CFG=()
declare -A RAW=()
UNKNOWN=()

if [[ ! -f $COMPOSE_FILE ]]; then
  printf 'ERROR: compose file not found: %s\n' "$COMPOSE_FILE" >&2
  exit 2
fi

# ---- A. Environment file hygiene ------------------------------------------

section "Environment file ($ENV_FILE)"

FILE_OK=0
if [[ -f $ENV_FILE ]]; then
  pass "file exists"
  FILE_OK=1
  ENV_FILE=$(canon_file "$ENV_FILE")
else
  fail "file not found: $ENV_FILE"
  hint "create it with: bash scripts/install.sh --render-only"
fi

if (( FILE_OK )); then
  if [[ $(uname -s 2>/dev/null) == Linux && $ENV_FILE != /mnt/* ]]; then
    mode=$(stat -c '%a' "$ENV_FILE" 2>/dev/null || echo '?')
    if [[ $mode == 600 ]]; then
      pass "permissions are 0600"
    else
      warn "permissions are $mode, expected 0600"
      hint "chmod 600 \"$ENV_FILE\""
    fi
  else
    note "permission check skipped on this platform"
  fi

  if grep -q $'\r' "$ENV_FILE"; then
    warn "file contains CRLF line endings"
    hint "convert to LF to avoid trailing carriage returns in values"
  fi

  dups=$(awk '
    /^[[:space:]]*#/ { next }
    /^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=/ {
      s = $0
      sub(/^[[:space:]]*/, "", s)
      sub(/^export[[:space:]]+/, "", s)
      sub(/=.*/, "", s)
      count[s]++
    }
    END { for (k in count) if (count[k] > 1) print k }
  ' "$ENV_FILE" | sort)
  if [[ -n $dups ]]; then
    fail "duplicate keys (last one silently wins): $(tr '\n' ' ' <<< "$dups")"
  else
    pass "no duplicate keys"
  fi

  if [[ -f $REPO_ROOT/.vscode/sftp.json ]]; then
    if tr -d '\r\n' < "$REPO_ROOT/.vscode/sftp.json" |
      grep -Eq '"ignore"[[:space:]]*:[[:space:]]*\[[^]]*"\.env"'; then
      pass ".env is excluded from .vscode/sftp.json"
    else
      warn ".env is not excluded in .vscode/sftp.json"
      hint "add \".env\" to the ignore list so secrets are not uploaded"
    fi
  fi

  if command -v git >/dev/null 2>&1 &&
    git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    case "$ENV_FILE" in
      "$REPO_ROOT"/*)
        if git -C "$REPO_ROOT" check-ignore -q -- "$ENV_FILE" 2>/dev/null; then
          pass "environment file is git-ignored"
        else
          warn "environment file is not git-ignored"
        fi
        ;;
      *) note "environment file is outside the repository; git check skipped" ;;
    esac
  else
    note "git repository not detected; ignore check skipped"
  fi

  # Quote hazards: unquoted values are truncated at " #" and interpolated at "$".
  for key in "${!RAW[@]}"; do
    raw=${RAW[$key]}
    [[ $raw == \'* || $raw == \"* ]] && continue
    if [[ $raw == *[[:space:]]#* ]]; then
      warn "$key is unquoted and contains ' #'; the value is truncated there"
    fi
    if [[ $raw == *'$'* ]]; then
      warn "$key is unquoted and contains '\$'; Compose may interpolate it"
    fi
  done

  malformed=0
  while IFS= read -r line; do
    [[ -z $line || $line =~ ^[[:space:]]*# ]] && continue
    [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*= ]] && continue
    malformed=$((malformed + 1))
  done < "$ENV_FILE"
  if (( malformed > 0 )); then
    warn "$malformed line(s) could not be parsed as KEY=VALUE assignments"
  fi
fi

# Load the live values (or example values in --example mode).
if (( FILE_OK )); then
  declare -A KNOWN=()
  if [[ -f $INSTALL_SH ]]; then
    while IFS= read -r key; do
      [[ -n $key ]] && KNOWN[$key]=1
    done < <(installer_output_keys)
  fi
  if (( ${#KNOWN[@]} == 0 )); then
    warn "could not read OUTPUT_KEYS from scripts/install.sh; unknown-key check limited"
    while IFS= read -r key; do
      [[ -n $key ]] && KNOWN[$key]=1
    done < <(list_assignment_keys "$EXAMPLE_FILE")
  fi
  env_file_parse "$ENV_FILE" CFG RAW UNKNOWN KNOWN

  # Unknown keys are preserved by the installer; surface them as drift.
  declare -A reported_unknown=()
  for line in "${UNKNOWN[@]}"; do
    if [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)= ]]; then
      key=${BASH_REMATCH[2]}
      [[ -n ${reported_unknown[$key]-} ]] && continue
      reported_unknown[$key]=1
      warn "unmanaged key in environment file: $key"
    fi
  done

  # The installer writes the full managed set; a gap means a hand-edited or
  # partially restored file. Compose defaults may still fill in, so warn only.
  if (( ${#KNOWN[@]} > 0 )); then
    missing_managed=()
    for key in "${!KNOWN[@]}"; do
      [[ -v CFG[$key] ]] || missing_managed+=("$key")
    done
    if (( ${#missing_managed[@]} > 0 )); then
      warn "managed key(s) missing from environment file: ${missing_managed[*]}"
      hint "Compose defaults may apply; re-run bash scripts/install.sh for the full set"
    fi
  fi
fi

# ---- B. Required values and formats ---------------------------------------

if (( ! EXAMPLE_MODE && FILE_OK )); then
  section "Required values"

  MODE=$(val EXPOSURE_MODE)
  MODE=${MODE:-public}
  case "$MODE" in
    public|openapi|internal) pass "EXPOSURE_MODE is $MODE" ;;
    *) fail "EXPOSURE_MODE must be public, openapi, or internal: ${MODE:-<empty>}" ;;
  esac

  REQUIRED=(
    EMBEDDING_MODEL
    CADDY_INBOUND_KEY
    MAGNITUDE_NETWORK_KEY
    CADDY_BASIC_AUTH_TOKEN
  )
  if [[ $MODE == internal ]]; then
    REQUIRED+=(MAGNITUDE_BIND_ADDRESS MAGNITUDE_HOST_PORT)
  else
    REQUIRED+=(PUBLIC_HOSTNAME ACME_EMAIL WILDCARD_REDIRECT_URL)
  fi
  for key in "${REQUIRED[@]}"; do
    if [[ -n $(val "$key") ]]; then
      pass "$key is set"
    else
      fail "$key is required but missing or empty"
      hint "re-run: bash scripts/install.sh"
    fi
  done

  section "Formats"

  if [[ -n $(val PUBLIC_HOSTNAME) ]]; then
    check "PUBLIC_HOSTNAME is a valid DNS hostname" \
      validate_hostname PUBLIC_HOSTNAME "$(val PUBLIC_HOSTNAME)"
  fi
  if [[ -n $(val ACME_EMAIL) ]]; then
    check "ACME_EMAIL looks like an email address" validate_email ACME_EMAIL "$(val ACME_EMAIL)"
  fi
  if [[ -n $(val WILDCARD_REDIRECT_URL) ]]; then
    check "WILDCARD_REDIRECT_URL is a valid http(s) URL" \
      validate_http_url WILDCARD_REDIRECT_URL "$(val WILDCARD_REDIRECT_URL)"
  fi
  if [[ -n $(val MAGNITUDE_BIND_ADDRESS) ]]; then
    check "MAGNITUDE_BIND_ADDRESS is valid" \
      validate_bind_address MAGNITUDE_BIND_ADDRESS "$(val MAGNITUDE_BIND_ADDRESS)"
  fi
  if [[ -n $(val MAGNITUDE_HOST_PORT) ]]; then
    check "MAGNITUDE_HOST_PORT is a valid port" \
      validate_port MAGNITUDE_HOST_PORT "$(val MAGNITUDE_HOST_PORT)"
  fi

  code=$(val WILDCARD_REDIRECT_CODE)
  case "$code" in
    temporary|permanent|301|302|303|307|308|401|html) pass "WILDCARD_REDIRECT_CODE is supported by Caddy" ;;
    *) fail "WILDCARD_REDIRECT_CODE is not supported by Caddy redir: ${code:-<empty>}" ;;
  esac

  if [[ -n $(val CADDY_INBOUND_KEY) ]]; then
    check "CADDY_INBOUND_KEY has no spaces or control characters" \
      validate_printable_nospace CADDY_INBOUND_KEY "$(val CADDY_INBOUND_KEY)"
  fi
  if [[ -n $(val MAGNITUDE_NETWORK_KEY) ]]; then
    check "MAGNITUDE_NETWORK_KEY has no spaces or control characters" \
      validate_printable_nospace MAGNITUDE_NETWORK_KEY "$(val MAGNITUDE_NETWORK_KEY)"
  fi
  if [[ -n $(val CADDY_BASIC_AUTH_TOKEN) ]]; then
    check "CADDY_BASIC_AUTH_TOKEN has no spaces or control characters" \
      validate_printable_nospace CADDY_BASIC_AUTH_TOKEN "$(val CADDY_BASIC_AUTH_TOKEN)"
  fi

  admin=$(val CADDY_ADMIN)
  if [[ -n $admin ]]; then
    if [[ $admin == off ]]; then
      pass "CADDY_ADMIN disables the admin endpoint"
    elif [[ $admin == *[[:space:]]* ]]; then
      fail "CADDY_ADMIN must not contain whitespace"
    else
      pass "CADDY_ADMIN is set"
    fi
  else
    fail "CADDY_ADMIN is empty"
  fi

  for key in CADDY_LOG_OUTPUT CADDY_LOG_FORMAT CADDY_LOG_LEVEL \
    CADDY_AUTH_HEADER CADDY_AUTH_SCHEME MAGNITUDE_AUTH_HEADER MAGNITUDE_AUTH_SCHEME; do
    [[ -n $(val "$key") ]] && pass "$key is set" || fail "$key must not be empty"
  done

  case "$(val CADDY_METRICS)" in
    ''|metrics) pass "CADDY_METRICS is empty or 'metrics'" ;;
    *) fail "CADDY_METRICS must be empty or 'metrics'" ;;
  esac
  case "$(val CADDY_LOG_CREDENTIALS)" in
    ''|log_credentials)
      pass "CADDY_LOG_CREDENTIALS is a supported value"
      ;;
    *) fail "CADDY_LOG_CREDENTIALS must be empty or 'log_credentials'" ;;
  esac
  if [[ $(val CADDY_LOG_CREDENTIALS) == log_credentials ]]; then
    warn "CADDY_LOG_CREDENTIALS=log_credentials writes request credentials to logs"
  fi

  for key in CADDY_BLOCKED_MESSAGE CADDY_AUTH_SCHEME MAGNITUDE_AUTH_SCHEME; do
    if [[ $(val "$key") == *\"* ]]; then
      fail "$key must not contain a double quote"
    fi
  done
  if [[ -n $(val CADDY_BLOCKED_STATUS) ]]; then
    check "CADDY_BLOCKED_STATUS is an HTTP status" \
      validate_integer CADDY_BLOCKED_STATUS "$(val CADDY_BLOCKED_STATUS)" 100
    status=$(val CADDY_BLOCKED_STATUS)
    if [[ $status =~ ^[0-9]+$ ]] && (( status >= 100 && status <= 599 )); then
      pass "CADDY_BLOCKED_STATUS is between 100 and 599"
    else
      fail "CADDY_BLOCKED_STATUS must be between 100 and 599"
    fi
  fi

  exempt=$(val CADDY_AUTH_EXEMPT_PATHS)
  if [[ -n $exempt ]]; then
    read -r -a EXEMPT_PATHS <<< "$exempt"
    for p in "${EXEMPT_PATHS[@]}"; do
      check "exempt path is absolute: $p" validate_absolute_path CADDY_AUTH_EXEMPT_PATHS "$p"
    done
  fi

  if [[ -n $(val EMBEDDINGS_PUBLIC_PATH) ]]; then
    check "EMBEDDINGS_PUBLIC_PATH is an absolute path" \
      validate_absolute_path EMBEDDINGS_PUBLIC_PATH "$(val EMBEDDINGS_PUBLIC_PATH)"
  fi
  if [[ -n $(val OPENAI_PUBLIC_PREFIX) ]]; then
    check "OPENAI_PUBLIC_PREFIX is a valid path prefix" \
      validate_openai_prefix OPENAI_PUBLIC_PREFIX "$(val OPENAI_PUBLIC_PREFIX)"
  fi
  if [[ -n $(val MAGNITUDE_API_PREFIX) ]]; then
    check "MAGNITUDE_API_PREFIX is a valid path prefix" \
      validate_openai_prefix MAGNITUDE_API_PREFIX "$(val MAGNITUDE_API_PREFIX)"
  fi
  if [[ -n $(val INFINITY_UPSTREAM) ]]; then
    check "INFINITY_UPSTREAM is a valid host:port" \
      validate_upstream INFINITY_UPSTREAM "$(val INFINITY_UPSTREAM)"
  fi
  if [[ -n $(val MAGNITUDE_UPSTREAM) ]]; then
    check "MAGNITUDE_UPSTREAM is a valid host:port" \
      validate_upstream MAGNITUDE_UPSTREAM "$(val MAGNITUDE_UPSTREAM)"
  fi
  if [[ -n $(val MAGNITUDE_ALLOWED_HOSTS) ]]; then
    check "MAGNITUDE_ALLOWED_HOSTS contains valid host entries" \
      validate_magnitude_allowed_hosts MAGNITUDE_ALLOWED_HOSTS "$(val MAGNITUDE_ALLOWED_HOSTS)"
  fi

  model=$(val EMBEDDING_MODEL)
  if [[ -n $model ]]; then
    if [[ $model == *[[:space:]]* ]]; then
      fail "EMBEDDING_MODEL must not contain whitespace"
    elif [[ $model == -* ]]; then
      fail "EMBEDDING_MODEL must not begin with '-'"
    else
      pass "EMBEDDING_MODEL is usable"
    fi
  fi
  check "COMPLETION_MODEL is usable if set" validate_completion_model_value "$(val COMPLETION_MODEL)"

  served=$(val INFINITY_SERVED_MODEL_NAME)
  if [[ -z $served ]]; then
    fail "INFINITY_SERVED_MODEL_NAME must not be empty"
  elif [[ $served == */* ]]; then
    warn "INFINITY_SERVED_MODEL_NAME is an API alias, not a model id: $served"
  else
    pass "INFINITY_SERVED_MODEL_NAME is a plain alias"
  fi

  for key in CADDY_HTTP_HOST_PORT CADDY_HTTPS_HOST_PORT CADDY_ADMIN_HOST_PORT INFINITY_PORT; do
    if [[ -n $(val "$key") ]]; then
      check "$key is a valid port" validate_port "$key" "$(val "$key")"
    fi
  done
  for key in INFINITY_BATCH_SIZE INFINITY_QUEUE_SIZE INFINITY_MAX_CLIENT_BATCH_SIZE; do
    if [[ -n $(val "$key") ]]; then
      check "$key is a positive integer" validate_integer "$key" "$(val "$key")" 1
    fi
  done

  BOOL_KEYS=(
    INFINITY_ANONYMOUS_USAGE_STATS DO_NOT_TRACK INFINITY_TRUST_REMOTE_CODE
    INFINITY_MODEL_WARMUP INFINITY_VECTOR_DISK_CACHE INFINITY_LENGTHS_VIA_TOKENIZE
    INFINITY_COMPILE INFINITY_BETTERTRANSFORMER INFINITY_PRELOAD_ONLY
    INFINITY_PERMISSIVE_CORS INFINITY_ONNX_DISABLE_OPTIMIZE
    INFINITY_ONNX_DO_NOT_PREFER_QUANTIZED
  )
  for key in "${BOOL_KEYS[@]}"; do
    check "$key is a boolean" validate_bool "$key" "$(val "$key")"
  done

  mem=$(val MAGNITUDE_MEM_LIMIT)
  if [[ $mem == 0 || $mem =~ ^[0-9]+[bkmgBKMG]$ ]]; then
    pass "MAGNITUDE_MEM_LIMIT is 0 or a byte-size limit"
  else
    fail "MAGNITUDE_MEM_LIMIT must be 0 or a size such as 8g: ${mem:-<empty>}"
  fi

  project=$(val COMPOSE_PROJECT_NAME)
  if [[ -n $project && ! $project =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
    warn "COMPOSE_PROJECT_NAME should be lowercase alphanumeric with - or _"
  fi
fi

# ---- C. Cross-field consistency -------------------------------------------

if (( ! EXAMPLE_MODE && FILE_OK )); then
  section "Cross-field consistency"

  inbound=$(val CADDY_INBOUND_KEY)
  network=$(val MAGNITUDE_NETWORK_KEY)
  token=$(val CADDY_BASIC_AUTH_TOKEN)

  if [[ -n $inbound && -n $network ]]; then
    if [[ $inbound == "$network" ]]; then
      fail "CADDY_INBOUND_KEY and MAGNITUDE_NETWORK_KEY must differ"
      hint "rotate one: bash scripts/install.sh --rotate-magnitude-key"
    else
      pass "CADDY_INBOUND_KEY and MAGNITUDE_NETWORK_KEY are independent"
    fi
  fi

  if [[ -n $network ]]; then
    if (( ${#network} >= 16 && ${#network} <= 512 )); then
      pass "MAGNITUDE_NETWORK_KEY length is within 16-512 characters"
    else
      fail "MAGNITUDE_NETWORK_KEY must be 16-512 characters (is ${#network})"
    fi
  fi

  if [[ -n $inbound && -n $token ]]; then
    if command -v base64 >/dev/null 2>&1 ||
      command -v openssl >/dev/null 2>&1 ||
      command -v python3 >/dev/null 2>&1; then
      expected=$(basic_auth_token "$inbound")
      if [[ -n $expected && $token == "$expected" ]]; then
        pass "CADDY_BASIC_AUTH_TOKEN is derived from CADDY_INBOUND_KEY"
      else
        fail "CADDY_BASIC_AUTH_TOKEN does not match base64(\"apikey:<CADDY_INBOUND_KEY>\")"
        hint "re-run: bash scripts/install.sh (the token is re-derived every run)"
      fi
    else
      warn "no base64/openssl/python3; cannot verify the derived Basic token"
    fi
  fi

  # Secrets must not be left at placeholder values.
  for key in CADDY_INBOUND_KEY MAGNITUDE_NETWORK_KEY CADDY_BASIC_AUTH_TOKEN; do
    v=$(val "$key")
    v_l=${v,,}
    if [[ $v_l == *replace-with* || $v_l == *changeme* || $v_l == *change-me* || $v_l == *generated-random* ]]; then
      fail "$key still contains an example placeholder"
    fi
  done
  if [[ -n $inbound ]] && (( ${#inbound} < 32 )); then
    warn "CADDY_INBOUND_KEY is shorter than 32 characters"
  fi

  hostname=$(val PUBLIC_HOSTNAME)
  hostname_l=${hostname,,}
  allowed=$(val MAGNITUDE_ALLOWED_HOSTS)
  MODE=$(val EXPOSURE_MODE)
  MODE=${MODE:-public}
  if [[ $MODE == internal ]]; then
    if [[ -z $allowed ]]; then
      fail "MAGNITUDE_ALLOWED_HOSTS must not be empty"
    else
      pass "MAGNITUDE_ALLOWED_HOSTS is set ($MODE mode)"
    fi
  elif [[ -n $hostname && -n $allowed ]]; then
    if [[ $allowed == *,* ]]; then
      found=0
      IFS=, read -r -a allowed_items <<< "$allowed"
      for item in "${allowed_items[@]}"; do
        item=$(trim "$item")
        [[ ${item,,} == "$hostname_l" ]] && found=1
      done
      if (( found )); then
        pass "MAGNITUDE_ALLOWED_HOSTS includes PUBLIC_HOSTNAME"
      else
        fail "MAGNITUDE_ALLOWED_HOSTS list does not include PUBLIC_HOSTNAME ($hostname)"
        hint "add $hostname to the list or re-run bash scripts/install.sh"
      fi
    elif [[ ${allowed,,} == "$hostname_l" ]]; then
      pass "MAGNITUDE_ALLOWED_HOSTS tracks PUBLIC_HOSTNAME"
    else
      fail "single-host MAGNITUDE_ALLOWED_HOSTS ($allowed) must equal PUBLIC_HOSTNAME ($hostname)"
      hint "re-run: bash scripts/install.sh (single-host values are re-derived)"
    fi
  elif [[ -z $allowed ]]; then
    fail "MAGNITUDE_ALLOWED_HOSTS must not be empty"
  fi

  inf_name=${CFG[INFINITY_CONTAINER_NAME]-}
  inf_name=${inf_name:-infinity}
  mag_name=${CFG[MAGNITUDE_CONTAINER_NAME]-}
  mag_name=${mag_name:-magnitude}
  inf_port=${CFG[INFINITY_PORT]-}
  inf_port=${inf_port:-8080}

  inf_up=$(val INFINITY_UPSTREAM)
  if [[ $inf_up == *:* ]]; then
    ok_up=1
    if [[ ${inf_up%:*} != "$inf_name" ]]; then
      fail "INFINITY_UPSTREAM host (${inf_up%:*}) must equal INFINITY_CONTAINER_NAME ($inf_name)"
      ok_up=0
    fi
    if [[ ${inf_up##*:} != "$inf_port" ]]; then
      fail "INFINITY_UPSTREAM port (${inf_up##*:}) must equal INFINITY_PORT ($inf_port)"
      ok_up=0
    fi
    (( ok_up )) && pass "INFINITY_UPSTREAM matches the infinity container and port"
  fi

  mag_up=$(val MAGNITUDE_UPSTREAM)
  if [[ $mag_up == *:* ]]; then
    ok_up=1
    if [[ ${mag_up%:*} != "$mag_name" ]]; then
      fail "MAGNITUDE_UPSTREAM host (${mag_up%:*}) must equal MAGNITUDE_CONTAINER_NAME ($mag_name)"
      ok_up=0
    fi
    if [[ ${mag_up##*:} != "$MAGNITUDE_CONTAINER_PORT" ]]; then
      fail "MAGNITUDE_UPSTREAM port (${mag_up##*:}) must equal the compose port ($MAGNITUDE_CONTAINER_PORT)"
      ok_up=0
    fi
    (( ok_up )) && pass "MAGNITUDE_UPSTREAM matches the magnitude container and port"
  fi

  admin=$(val CADDY_ADMIN)
  if [[ $admin == off ]]; then
    note "Caddy admin API is disabled (CADDY_ADMIN=off)"
  elif [[ $admin == *:* ]]; then
    if [[ ${admin##*:} == "$CADDY_ADMIN_CONTAINER_PORT" ]]; then
      pass "CADDY_ADMIN listens on the published container port ($CADDY_ADMIN_CONTAINER_PORT)"
    else
      fail "CADDY_ADMIN port (${admin##*:}) must be $CADDY_ADMIN_CONTAINER_PORT to match the compose port mapping"
    fi
  elif [[ -n $admin ]]; then
    fail "CADDY_ADMIN must be HOST:PORT or 'off'"
  fi
  if [[ $(val CADDY_ADMIN_BIND_ADDRESS) == 0.0.0.0 && $admin != off ]]; then
    note "Caddy admin is published on all interfaces; restrict CADDY_ADMIN_BIND_ADDRESS if untrusted"
  fi

  p1=$(val CADDY_HTTP_HOST_PORT)
  p2=$(val CADDY_HTTPS_HOST_PORT)
  p3=$(val CADDY_ADMIN_HOST_PORT)
  p4=$(val MAGNITUDE_HOST_PORT)
  ports_set=()
  for p in "$p1" "$p2" "$p3" "$p4"; do
    [[ -n $p ]] && ports_set+=("$p")
  done
  if (( ${#ports_set[@]} >= 2 )); then
    dup_port=0
    for ((i = 0; i < ${#ports_set[@]}; i++)); do
      for ((j = i + 1; j < ${#ports_set[@]}; j++)); do
        [[ ${ports_set[i]} == "${ports_set[j]}" ]] && dup_port=1
      done
    done
    if (( dup_port )); then
      fail "published host ports must be distinct (HTTP=$p1 HTTPS=$p2 ADMIN=$p3 MAGNITUDE=$p4)"
    else
      pass "published host ports are distinct"
    fi
  fi

  prefix=$(val OPENAI_PUBLIC_PREFIX)
  api_prefix=$(val MAGNITUDE_API_PREFIX)
  emb=$(val EMBEDDINGS_PUBLIC_PATH)

  if [[ -n $prefix && -n $api_prefix ]]; then
    if [[ $prefix == "$api_prefix" ]]; then
      fail "OPENAI_PUBLIC_PREFIX and MAGNITUDE_API_PREFIX must differ"
    else
      pass "OPENAI_PUBLIC_PREFIX and MAGNITUDE_API_PREFIX differ"
    fi
  fi
  if [[ -n $prefix && -n $emb ]]; then
    if [[ $emb == "$prefix" ]]; then
      fail "EMBEDDINGS_PUBLIC_PATH must not equal OPENAI_PUBLIC_PREFIX"
      hint "it would shadow every OpenAI-compatible route"
    elif [[ $emb == "$prefix"/* ]]; then
      pass "EMBEDDINGS_PUBLIC_PATH is under OPENAI_PUBLIC_PREFIX"
    else
      warn "EMBEDDINGS_PUBLIC_PATH is outside OPENAI_PUBLIC_PREFIX"
      hint "this works (the embeddings matcher runs first) but is easy to misroute"
    fi
  fi

  exempt=$(val CADDY_AUTH_EXEMPT_PATHS)
  if [[ -n $exempt ]]; then
    read -r -a EXEMPT_PATHS <<< "$exempt"

    missing=()
    for p in / /assets/* /favicon.svg /auth /auth/* /rpc /inference /inference/* /health; do
      found=0
      for e in "${EXEMPT_PATHS[@]}"; do [[ $e == "$p" ]] && found=1; done
      (( found )) || missing+=("$p")
    done
    if (( ${#missing[@]} > 0 )); then
      fail "CADDY_AUTH_EXEMPT_PATHS is missing browser-app path(s): ${missing[*]}"
      hint "the Magnitude browser app will receive 403 until these are added"
    else
      pass "CADDY_AUTH_EXEMPT_PATHS covers the browser-app paths"
    fi

    forbidden=()
    for p in "$prefix" "$prefix/*" "$emb" '/*' '*'; do
      [[ -z $p ]] && continue
      for e in "${EXEMPT_PATHS[@]}"; do
        [[ $e == "$p" ]] && forbidden+=("$p")
      done
    done
    if (( ${#forbidden[@]} > 0 )); then
      fail "public API paths are exempt from Bearer auth: ${forbidden[*]}"
      hint "remove them; inference must require CADDY_INBOUND_KEY"
    else
      pass "public API paths are not exempt from Bearer auth"
    fi

    dup_exempt=$(printf '%s\n' "${EXEMPT_PATHS[@]}" | sort | uniq -d | tr '\n' ' ')
    if [[ -n $dup_exempt ]]; then
      warn "CADDY_AUTH_EXEMPT_PATHS contains duplicates: $dup_exempt"
    fi
  fi

  caddy_path=$(val CADDYFILE_HOST_PATH)
  caddy_path=${caddy_path:-./Caddyfile}
  if [[ $caddy_path == /* ]]; then
    caddy_host=$caddy_path
  else
    caddy_host="$REPO_ROOT/${caddy_path#./}"
  fi
  if [[ -f $caddy_host ]]; then
    pass "CADDYFILE_HOST_PATH resolves to a file"
    if [[ -f $CADDYFILE ]]; then
      a=$(canon_file "$caddy_host")
      b=$(canon_file "$CADDYFILE")
      if [[ $a == "$b" ]]; then
        pass "the repository Caddyfile is the one mounted"
      else
        warn "CADDYFILE_HOST_PATH does not point at the repository Caddyfile"
        hint "edits to $CADDYFILE will not be applied"
      fi
    fi
  else
    fail "CADDYFILE_HOST_PATH does not resolve to a file: $caddy_host"
  fi

  localtime=$(val LOCALTIME_PATH)
  localtime=${localtime:-/etc/localtime}
  if [[ -e $localtime ]]; then
    pass "LOCALTIME_PATH exists on the host"
  else
    warn "LOCALTIME_PATH does not exist: $localtime"
    hint "Docker may create an empty directory and Caddy may fail to start"
  fi

  if [[ $(val INFINITY_DEVICE) == cpu ]]; then
    pass "INFINITY_DEVICE is cpu"
  else
    fail "INFINITY_DEVICE must be cpu for this CPU-only stack"
  fi
  if grep -vE '^[[:space:]]*#' "$COMPOSE_FILE" |
    grep -Eiq '(nvidia|gpus:|runtime:[[:space:]]*nvidia|capabilities:[[:space:]]*\[?gpu)'; then
    fail "docker-compose.yml contains GPU/NVIDIA configuration"
    hint "this repository is CPU-only; remove GPU reservations"
  else
    pass "docker-compose.yml has no GPU/NVIDIA configuration"
  fi

  for key in CADDY_IMAGE INFINITY_IMAGE MAGNITUDE_IMAGE; do
    image=$(val "$key")
    [[ -n $image ]] || continue
    tail_ref=${image##*/}
    if [[ $tail_ref != *:* ]]; then
      warn "$key is untagged; pin a release tag for reproducible deployments"
    elif [[ ${tail_ref##*:} == latest ]]; then
      warn "$key uses :latest; pin a release tag for reproducible deployments"
    fi
  done

  if [[ ${hostname_l} == inference.example.com || ${hostname_l} == example.com ]]; then
    warn "PUBLIC_HOSTNAME still looks like the example value: $hostname"
  fi
  if [[ $(val ACME_EMAIL) == *@example.com ]]; then
    warn "ACME_EMAIL still looks like the example value"
  fi
fi

# ---- D. Source-of-truth drift ---------------------------------------------

section "Source-of-truth drift"

if [[ ! -f $INSTALL_SH ]]; then
  fail "scripts/install.sh not found; cannot compare managed keys"
elif [[ ! -f $EXAMPLE_FILE ]]; then
  fail ".env.example not found; cannot compare documented keys"
elif [[ ! -f $CADDYFILE ]]; then
  fail "Caddyfile not found"
else
  declare -A INST_KEY=()
  while IFS= read -r key; do
    [[ -n $key ]] && INST_KEY[$key]=1
  done < <(installer_output_keys)
  if (( ${#INST_KEY[@]} == 0 )); then
    fail "could not read OUTPUT_KEYS from scripts/install.sh"
  fi

  declare -A EXAMPLE_KEY=()
  while IFS= read -r key; do
    [[ -n $key ]] && EXAMPLE_KEY[$key]=1
  done < <(list_assignment_keys "$EXAMPLE_FILE")

  missing=()
  for key in "${!INST_KEY[@]}"; do
    [[ -v EXAMPLE_KEY[$key] ]] || missing+=("$key")
  done
  if (( ${#missing[@]} > 0 )); then
    fail "installer writes key(s) missing from .env.example: ${missing[*]}"
  else
    pass "every installer-managed key is documented in .env.example"
  fi

  extra=()
  for key in "${!EXAMPLE_KEY[@]}"; do
    [[ -v INST_KEY[$key] ]] || extra+=("$key")
  done
  if (( ${#extra[@]} > 0 )); then
    warn ".env.example documents key(s) the installer does not write: ${extra[*]}"
  else
    pass ".env.example does not advertise unmanaged keys"
  fi

  declare -A CADDY_ENV=()
  while IFS= read -r key; do
    [[ -n $key ]] && CADDY_ENV[$key]=1
  done < <(caddy_service_env_keys)

  missing=()
  while IFS= read -r key; do
    [[ -z $key ]] && continue
    [[ -v CADDY_ENV[$key] ]] || missing+=("$key")
  done < <(caddyfile_template_vars; caddyfile_runtime_vars)
  if (( ${#missing[@]} > 0 )); then
    fail "Caddyfile uses variable(s) not passed to the caddy service: ${missing[*]}"
  else
    pass "every Caddyfile variable is passed to the caddy service"
  fi

  missing=()
  while IFS= read -r key; do
    [[ -z $key ]] && continue
    [[ -v EXAMPLE_KEY[$key] ]] || missing+=("$key")
  done < <(compose_host_refs)
  if (( ${#missing[@]} > 0 )); then
    fail "docker-compose.yml interpolates var(s) missing from .env.example: ${missing[*]}"
  else
    pass "every compose interpolation variable is documented"
  fi

  if grep -q '\${MAGNITUDE_BIND_ADDRESS' "$COMPOSE_FILE" &&
    grep -q '\${MAGNITUDE_HOST_PORT' "$COMPOSE_FILE"; then
    pass "docker-compose.yml publishes the Magnitude host port"
  else
    fail "docker-compose.yml does not publish MAGNITUDE_BIND_ADDRESS/MAGNITUDE_HOST_PORT"
    hint "internal exposure relies on the magnitude ports mapping"
  fi
fi

# ---- E. Optional deep parity with the installer ---------------------------

if (( DEEP )); then
  section "Deep parity (.env.example vs installer defaults)"

  if [[ ! -f $INSTALL_SH || ! -f $EXAMPLE_FILE ]]; then
    fail "--deep requires scripts/install.sh and .env.example"
  else
    tmp=$(mktemp -d "${TMPDIR:-/tmp}/validate-deep.XXXXXX")
    rendered="$tmp/rendered.env"

    if env -i \
      PATH="$PATH" \
      HOME="${HOME:-/tmp}" \
      PUBLIC_HOSTNAME=inference.example.com \
      ACME_EMAIL=ops@example.com \
      WILDCARD_REDIRECT_URL='https://example.com/' \
      EMBEDDING_MODEL=sentence-transformers/all-MiniLM-L6-v2 \
      COMPLETION_MODEL= \
      CADDY_INBOUND_KEY=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef \
      MAGNITUDE_NETWORK_KEY=fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210 \
      NON_INTERACTIVE=1 \
      RENDER_ONLY=1 \
      ENV_FILE="$rendered" \
      bash "$INSTALL_SH" --non-interactive >"$tmp/render.log" 2>&1; then

      declare -A D_CFG=() D_RAW=()
      declare -a D_UNKNOWN=()
      declare -A D_KNOWN=()
      while IFS= read -r key; do
        [[ -n $key ]] && D_KNOWN[$key]=1
      done < <(installer_output_keys)
      while IFS= read -r key; do
        [[ -n $key ]] && D_KNOWN[$key]=1
      done < <(list_assignment_keys "$EXAMPLE_FILE")
      env_file_parse "$rendered" D_CFG D_RAW D_UNKNOWN D_KNOWN

      declare -A E_CFG=() E_RAW=()
      declare -a E_UNKNOWN=()
      env_file_parse "$EXAMPLE_FILE" E_CFG E_RAW E_UNKNOWN D_KNOWN

      # These are supplied at render time or derived by the installer, so the
      # example file intentionally differs.
      SKIP_KEYS=' PUBLIC_HOSTNAME ACME_EMAIL WILDCARD_REDIRECT_URL EMBEDDING_MODEL CADDY_INBOUND_KEY MAGNITUDE_NETWORK_KEY CADDY_BASIC_AUTH_TOKEN MAGNITUDE_ALLOWED_HOSTS '

      drift=0
      for key in "${!D_CFG[@]}"; do
        [[ $SKIP_KEYS == *" $key "* ]] && continue
        if [[ ! -v E_CFG[$key] ]]; then
          fail "--deep: installer writes $key but .env.example does not define it"
          drift=1
        elif [[ ${D_CFG[$key]} != "${E_CFG[$key]}" ]]; then
          fail "--deep: default drift for $key (.env.example and installer disagree)"
          drift=1
        fi
      done
      if (( drift == 0 )); then
        pass "installer defaults match .env.example for every comparable key"
      fi
    else
      fail "--deep: installer render failed"
      hint "log: $tmp/render.log"
    fi
    rm -rf -- "$tmp"
  fi
fi

# ---- F. Optional container validation -------------------------------------

if (( USE_DOCKER )); then
  section "Docker / Caddy validation"

  if (( EXAMPLE_MODE )); then
    note "--docker skipped in --example mode"
  elif (( ! FILE_OK )); then
    note "--docker skipped; environment file is unavailable"
  elif ! command -v docker >/dev/null 2>&1; then
    warn "docker not found; --docker checks skipped"
  elif ! docker compose version >/dev/null 2>&1; then
    warn "docker compose v2 not available; --docker checks skipped"
  else
    if docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" config -q; then
      pass "docker compose config -q"
    else
      fail "docker compose config -q failed"
    fi
    MODE=$(val EXPOSURE_MODE)
    MODE=${MODE:-public}
    if [[ $MODE == internal ]]; then
      note "--docker: caddy validate skipped; internal mode does not run Caddy"
    elif docker compose --env-file "$ENV_FILE" -f "$COMPOSE_FILE" \
      run --rm --no-deps caddy caddy validate --config /etc/caddy/Caddyfile; then
      pass "caddy validate"
    else
      fail "caddy validate failed"
    fi
  fi
fi

# ---- Summary ---------------------------------------------------------------

printf '\n%sSummary: %d passed, %d warning(s), %d error(s)%s\n' \
  "$C_DIM" "$CHECKS" "$WARNINGS" "$ERRORS" "$C_RST"

if (( ERRORS > 0 )); then
  printf 'Result: FAIL — fix the errors above (most are resolved by re-running bash scripts/install.sh).\n'
  exit 1
fi
if (( STRICT && WARNINGS > 0 )); then
  printf 'Result: FAIL (--strict) — %d warning(s) treated as errors.\n' "$WARNINGS"
  exit 1
fi
printf 'Result: OK — environment values are consistent.\n'
exit 0
