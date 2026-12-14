#!/usr/bin/env bash
#
# Shared environment helpers for scripts/install.sh and scripts/validate.sh.
#
# This file defines pure parsing/validation helpers only; it is meant to be
# sourced. Callers provide a failure hook named `env_error`:
#
#   install.sh   -> env_error() { die "$@"; }        (fail fast)
#   validate.sh  -> env_error() { fail "$*"; }       (record and continue)
#
# Keeping dotenv parsing, format validation, and the derived Basic token in one
# place stops the installer and the validator from drifting apart.

# Default failure hook. Callers normally override this immediately after
# defining their own error handling. It exits so a forgotten override cannot
# silently continue past an invalid value.
env_error() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

decode_dotenv_value() {
  local raw=$1
  local value inner

  raw=${raw%$'\r'}
  if [[ ${raw:0:1} == "'" && ${raw: -1} == "'" && ${#raw} -ge 2 ]]; then
    printf '%s' "${raw:1:${#raw}-2}"
    return
  fi

  if [[ ${raw:0:1} == '"' && ${raw: -1} == '"' && ${#raw} -ge 2 ]]; then
    inner=${raw:1:${#raw}-2}
    inner=${inner//\\\"/\"}
    inner=${inner//\\\\/\\}
    printf '%s' "$inner"
    return
  fi

  value=$raw
  # Remove an unquoted trailing comment only when whitespace precedes it.
  value=${value%%[[:space:]]#*}
  printf '%s' "$value"
}

# env_file_parse FILE EXISTING_NAME RAW_NAME UNKNOWN_NAME KNOWN_NAME
#
# Parses a dotenv file. Named associative arrays receive decoded values
# (EXISTING_NAME) and raw right-hand sides (RAW_NAME). Named indexed arrays
# receive comments, unknown keys, and malformed lines (UNKNOWN_NAME). KNOWN_NAME
# is an associative array/name set used to decide whether a key is managed.
#
# Requires bash 4.3+ for namerefs; install.sh already requires bash 4+.
env_file_parse() {
  local file=$1 existing_name=$2 raw_name=$3 unknown_name=$4 known_name=$5
  local line key raw key_is_known
  local -n existing_ref=$existing_name
  local -n raw_ref=$raw_name
  local -n unknown_ref=$unknown_name
  local -n known_ref=$known_name

  [[ -f $file ]] || return 0

  while IFS= read -r line || [[ -n $line ]]; do
    line=${line%$'\r'}
    if [[ -z $line || $line =~ ^[[:space:]]*# ]]; then
      case "$line" in
        '# Generated/updated by scripts/install.sh. Protect this file; never commit it.'|\
        '# Re-runs preserve existing values and secrets unless explicitly overridden or rotated.'|\
        '# Preserved keys/comments not managed by scripts/install.sh'|\
        '') ;;
        *) unknown_ref+=("$line") ;;
      esac
      continue
    fi

    if [[ $line =~ ^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$ ]]; then
      key=${BASH_REMATCH[2]}
      raw=${BASH_REMATCH[3]}
      key_is_known=${known_ref[$key]-0}
      if [[ $key_is_known == 1 ]]; then
        raw_ref[$key]=$raw
        existing_ref[$key]=$(decode_dotenv_value "$raw")
      else
        unknown_ref+=("$line")
      fi
    else
      unknown_ref+=("$line")
    fi
  done < "$file"
}

# HTTP Basic token for the browser app: base64("apikey:<endpoint key>").
# The username `apikey` is hardcoded; the password is CADDY_INBOUND_KEY.
basic_auth_token() {
  local key=$1
  local encoded

  if command -v base64 >/dev/null 2>&1; then
    encoded=$(printf 'apikey:%s' "$key" | base64 | tr -d '[:space:]')
  elif command -v openssl >/dev/null 2>&1; then
    encoded=$(printf 'apikey:%s' "$key" | openssl enc -base64 -A)
  elif command -v python3 >/dev/null 2>&1; then
    encoded=$(printf 'apikey:%s' "$key" | python3 -c 'import base64,sys; sys.stdout.write(base64.b64encode(sys.stdin.buffer.read()).decode())')
  else
    env_error 'base64, openssl, or python3 is required to derive the browser Basic auth token'
    return 1
  fi

  [[ $encoded =~ ^[A-Za-z0-9+/]+={0,2}$ ]] || { env_error 'failed to derive browser Basic auth token'; return 1; }
  printf '%s' "$encoded"
}

dotenv_quote() {
  local value=$1
  local escaped

  if [[ -z $value ]]; then
    printf "''"
    return
  fi

  if [[ $value != *"'"* ]]; then
    printf "'%s'" "$value"
    return
  fi

  escaped=${value//\\/\\\\}
  escaped=${escaped//\"/\\\"}
  escaped=${escaped//\$/\\\$}
  printf '"%s"' "$escaped"
}

reject_newlines() {
  local key=$1 value=$2
  if [[ $value == *$'\n'* || $value == *$'\r'* ]]; then
    env_error "$key must not contain newlines"
  fi
}

validate_printable_nospace() {
  local key=$1 value=$2
  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"
  if [[ ! $value =~ ^[!-~]+$ ]]; then
    env_error "$key must contain printable ASCII characters and no spaces"
  fi
}

validate_bool() {
  local key=$1 value=${2,,}
  case "$value" in
    1|0|true|false|yes|no|y|n|on|off|t|f) ;;
    *) env_error "$key must be a boolean" ;;
  esac
}

validate_integer() {
  local key=$1 value=$2 minimum=${3:-0}
  [[ $value =~ ^[0-9]+$ ]] || env_error "$key must be a non-negative integer"
  (( value >= minimum )) || env_error "$key must be at least $minimum"
}

validate_port() {
  local key=$1 value=$2
  validate_integer "$key" "$value" 1
  (( value <= 65535 )) || env_error "$key must be at most 65535"
}

validate_exposure_mode() {
  local key=$1 value=${2,,}
  case "$value" in
    public|openapi|internal) ;;
    *) env_error "$key must be public, openapi, or internal" ;;
  esac
}

validate_bind_address() {
  local key=$1 value=$2 stripped
  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"
  [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
  stripped=${value//[\[\]]/}
  [[ $stripped =~ ^[A-Za-z0-9_.:-]+$ ]] ||
    env_error "$key contains invalid characters"
  # Docker port mappings parse IPv6 literals only when they are bracketed.
  if [[ $stripped == *:* && $value != \[*\] ]]; then
    env_error "$key: IPv6 addresses must be bracketed (e.g. [::1])"
  fi
}

validate_hostname() {
  local key=$1 value=${2,,}
  local label
  local -a labels

  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"
  [[ ${#value} -le 253 ]] || env_error "$key is too long"
  [[ $value != *. ]] || env_error "$key must not end with a dot"
  [[ $value != *..* ]] || env_error "$key contains an empty DNS label"
  [[ $value != *[!a-z0-9.-]* ]] || env_error "$key contains invalid hostname characters"

  IFS=. read -r -a labels <<< "$value"
  for label in "${labels[@]}"; do
    [[ -n $label ]] || env_error "$key contains an empty DNS label"
    [[ ${#label} -le 63 ]] || env_error "$key contains a label longer than 63 characters"
    [[ ${label:0:1} != - && ${label: -1} != - ]] || env_error "$key contains a label starting or ending with '-'"
  done

  # Accept a single-label hostname, but normal public deployments need DNS.
  [[ $value =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*$ ]] ||
    env_error "$key is not a valid DNS hostname"
}

validate_email() {
  local key=$1 value=$2
  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"
  [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
  [[ $value == *@*.* ]] || env_error "$key must look like an email address"
  [[ $value != *@*@* ]] || env_error "$key contains more than one @"
}

validate_http_url() {
  local key=$1 value=$2
  local rest authority
  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"
  [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
  if [[ $value != http://* && $value != https://* ]]; then
    env_error "$key must start with http:// or https://"
  fi

  if [[ $value == http://* ]]; then rest=${value#http://}; else rest=${value#https://}; fi
  [[ -n $rest ]] || env_error "$key has no authority"
  [[ $rest != /* ]] || env_error "$key has no authority"
  authority=${rest%%/*}
  authority=${authority%%\?*}
  authority=${authority%%#*}
  [[ -n $authority ]] || env_error "$key has no authority"
  [[ $authority != *@* ]] || env_error "$key must not contain userinfo"
}

validate_absolute_path() {
  local key=$1 value=$2
  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"
  [[ ${value:0:1} == / ]] || env_error "$key must start with /"
}

validate_openai_prefix() {
  local key=$1 value=$2
  validate_absolute_path "$key" "$value"
  [[ $value != */ ]] || env_error "$key must not end with /"
  [[ $value != / ]] || env_error "$key must not be /"
  [[ $value != *[!A-Za-z0-9_/-]* ]] || env_error "$key contains invalid path characters"
  [[ $value != *//* ]] || env_error "$key contains an empty path segment"
}

validate_upstream() {
  local key=$1 value=$2
  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"
  [[ ! $value =~ [[:space:]] ]] || env_error "$key must not contain whitespace"
  [[ $value != *[!A-Za-z0-9_.:-]* ]] || env_error "$key contains invalid upstream characters"
}

validate_magnitude_allowed_hosts() {
  local key=$1 value=$2
  local -a hosts=()
  local host trimmed
  [[ -n $value ]] || env_error "$key must not be empty"
  reject_newlines "$key" "$value"

  IFS=, read -r -a hosts <<< "$value"
  for host in "${hosts[@]}"; do
    trimmed=${host#"${host%%[![:space:]]*}"}
    trimmed=${trimmed%"${trimmed##*[![:space:]]}"}
    [[ -n $trimmed ]] || env_error "$key contains an empty hostname"
    # Magnitude also accepts IP literals; avoid rejecting valid operator input.
    if [[ $trimmed != *[!a-zA-Z0-9.:-]* ]]; then
      continue
    fi
    env_error "$key contains invalid hostname characters"
  done
}

validate_completion_model_value() {
  local value=$1
  [[ -n $value ]] || return 0
  reject_newlines COMPLETION_MODEL "$value"
  [[ $value != *[[:space:]]* ]] || env_error 'COMPLETION_MODEL must not contain whitespace'
  [[ $value != -* ]] || env_error 'COMPLETION_MODEL must not begin with `-`'
}
