#!/usr/bin/env bash
#
# Fixture tests for scripts/update.sh.
#
# Run from anywhere: bash tests/update/run.sh
# Requires bash, base64 (or openssl/python3), and the repo scripts. No Docker.

set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
UPDATE="$REPO_ROOT/scripts/update.sh"
INSTALL="$REPO_ROOT/scripts/install.sh"
VALIDATE="$REPO_ROOT/scripts/validate.sh"

KEY_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
KEY_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
KEY_C=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
KEY_D=dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd

WORK=""
cleanup() { [[ -n $WORK ]] && rm -rf -- "$WORK"; }
trap cleanup EXIT
WORK=$(mktemp -d "${TMPDIR:-/tmp}/update-tests.XXXXXX")

TESTS=0
FAILED=0
OUT=""
RC=0

say_ok() { TESTS=$((TESTS + 1)); printf 'ok   - %s\n' "$1"; }
say_bad() {
  TESTS=$((TESTS + 1))
  FAILED=$((FAILED + 1))
  printf 'FAIL - %s\n' "$1"
  [[ -n ${2-} ]] && printf '%s\n' "$2" | sed 's/^/       /'
}

run_update() {
  OUT=$(bash "$UPDATE" "$@" 2>&1)
  RC=$?
}

render_fixture() {
  local mode=$1 out=$2
  local -a envs=(
    PATH="$PATH"
    HOME="${HOME:-/tmp}"
    EXPOSURE_MODE="$mode"
    EMBEDDING_MODEL=BAAI/bge-base-en-v1.5
    COMPLETION_MODEL=
    CADDY_INBOUND_KEY="$KEY_A"
    MAGNITUDE_NETWORK_KEY="$KEY_B"
    NON_INTERACTIVE=1
    RENDER_ONLY=1
    ENV_FILE="$out"
  )
  if [[ $mode != internal ]]; then
    envs+=(
      PUBLIC_HOSTNAME=inference.acme.test
      ACME_EMAIL=ops@acme.test
      WILDCARD_REDIRECT_URL='https://acme.test/'
    )
  fi
  env -i "${envs[@]}" bash "$INSTALL" --non-interactive >"$WORK/install-$mode.log" 2>&1
}

new_case() {
  local name=$1 source=${2:-$CLEAN}
  local file="$WORK/$name.env"
  cp -- "$source" "$file"
  printf '%s' "$file"
}

env_value() {
  local file=$1 key=$2 raw
  raw=$(grep -m1 "^${key}=" "$file" | cut -d= -f2-)
  raw=${raw%$'\r'}
  if [[ $raw == \'*\' && ${#raw} -ge 2 ]]; then raw=${raw:1:${#raw}-2}; fi
  if [[ $raw == \"*\" && ${#raw} -ge 2 ]]; then raw=${raw:1:${#raw}-2}; fi
  printf '%s' "$raw"
}

file_hash() { sha256sum "$1" | cut -d' ' -f1; }
backup_count() {
  local file=$1
  local -a found=("$file".bak.*)
  if [[ -e ${found[0]} ]]; then printf '%s' "${#found[@]}"; else printf '0'; fi
}
latest_backup() {
  local file=$1
  local -a found=("$file".bak.*)
  [[ -e ${found[0]} ]] || return 1
  ls -1t -- "${found[@]}" | head -n 1
}
mode_of() { stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"; }
derive_token() { printf 'apikey:%s' "$1" | base64 | tr -d '[:space:]'; }

check_rc() {
  local name=$1 expected=$2
  if [[ $RC -eq $expected ]]; then say_ok "$name"; else say_bad "$name (exit $RC, expected $expected)" "$OUT"; fi
}
check_contains() {
  local name=$1 needle=$2
  if [[ $OUT == *"$needle"* ]]; then say_ok "$name"; else say_bad "$name (missing: $needle)" "$OUT"; fi
}
check_not_contains() {
  local name=$1 needle=$2
  if [[ $OUT != *"$needle"* ]]; then say_ok "$name"; else say_bad "$name (leaked: $needle)"; fi
}
check_file_contains() {
  local name=$1 file=$2 needle=$3
  if grep -Fq -- "$needle" "$file"; then say_ok "$name"; else say_bad "$name (missing: $needle)" "$(cat "$file")"; fi
}
check_file_lacks() {
  local name=$1 file=$2 needle=$3
  if ! grep -Fq -- "$needle" "$file"; then say_ok "$name"; else say_bad "$name (unexpected: $needle)" "$(cat "$file")"; fi
}
check_eq() {
  local name=$1 expected=$2 actual=$3
  if [[ $expected == "$actual" ]]; then say_ok "$name"; else say_bad "$name (expected '$expected', got '$actual')"; fi
}
check_ne() {
  local name=$1 left=$2 right=$3
  if [[ $left != "$right" ]]; then say_ok "$name"; else say_bad "$name (both '$left')"; fi
}
check_unchanged() {
  local name=$1 file=$2 before=$3
  if [[ $(file_hash "$file") == "$before" ]]; then say_ok "$name"; else say_bad "$name (file changed)"; fi
}

# ---- Fixtures --------------------------------------------------------------

CLEAN="$WORK/fixture-public.env"
INTERNAL="$WORK/fixture-internal.env"

if ! render_fixture public "$CLEAN"; then
  printf 'FATAL: could not render a public fixture with scripts/install.sh\n'
  cat "$WORK/install-public.log" 2>/dev/null
  exit 2
fi
if ! render_fixture internal "$INTERNAL"; then
  printf 'FATAL: could not render an internal fixture with scripts/install.sh\n'
  cat "$WORK/install-internal.log" 2>/dev/null
  exit 2
fi

# ---- Show mode -------------------------------------------------------------

run_update --env "$CLEAN" --show
check_rc 'show exits 0' 0
check_contains 'show masks the endpoint key' 'CADDY_INBOUND_KEY=<set; 64 chars>'
check_not_contains 'show never prints the endpoint key' "$KEY_A"
check_not_contains 'show never prints the network key' "$KEY_B"
check_contains 'show reports a matching derived token' 'matches CADDY_INBOUND_KEY'

run_update --env "$CLEAN" --show-all
check_rc 'show-all exits 0' 0
check_contains 'show-all includes non-curated keys' 'INFINITY_BATCH_SIZE=32'
check_not_contains 'show-all never prints the endpoint key' "$KEY_A"
check_not_contains 'show-all never prints the Basic token' "$(derive_token "$KEY_A")"

run_update --env "$CLEAN" --show --set EMBEDDING_MODEL=BAAI/bge-m3
check_rc 'show cannot be combined with updates' 2

# ---- Updating values -------------------------------------------------------

FILE=$(new_case update)
printf 'UNKNOWN_SETTING=keep-me\n# hand-written comment\n' >>"$FILE"
before=$(file_hash "$FILE")
run_update --env "$FILE" --set EMBEDDING_MODEL=BAAI/bge-m3 --no-apply --no-print-secrets
check_rc 'set updates a value' 0
check_contains 'set reports the plan' "EMBEDDING_MODEL: BAAI/bge-base-en-v1.5 -> BAAI/bge-m3"
check_file_contains 'set writes the new value' "$FILE" "EMBEDDING_MODEL='BAAI/bge-m3'"
check_file_contains 'set preserves unknown keys' "$FILE" 'UNKNOWN_SETTING=keep-me'
check_file_contains 'set preserves comments' "$FILE" '# hand-written comment'
check_eq 'updated file stays mode 0600' 600 "$(mode_of "$FILE")"
check_eq 'set creates one backup' 1 "$(backup_count "$FILE")"
check_eq 'backup keeps the previous content' "$before" "$(file_hash "$(latest_backup "$FILE")")"
check_eq 'backup stays mode 0600' 600 "$(mode_of "$(latest_backup "$FILE")")"

run_update --env "$FILE" --set EMBEDDING_MODEL=BAAI/bge-m3 --no-apply --no-print-secrets
check_rc 'identical value exits 0' 0
check_contains 'identical value reports no changes' 'No changes for'
check_eq 'identical value creates no backup' 1 "$(backup_count "$FILE")"

FILE=$(new_case append)
grep -v '^INFINITY_DTYPE=' "$CLEAN" >"$FILE"
run_update --env "$FILE" --set INFINITY_DTYPE=float32 --no-apply --no-print-secrets
check_rc 'set can append an absent key' 0
check_file_contains 'absent key is appended' "$FILE" "INFINITY_DTYPE='float32'"

FILE=$(new_case quoted)
run_update --env "$FILE" --set WILDCARD_REDIRECT_URL='https://example.com/?a=1&b=2' --no-apply --no-print-secrets
check_rc 'set accepts a URL with ampersands' 0
check_file_contains 'ampersands are quoted' "$FILE" "WILDCARD_REDIRECT_URL='https://example.com/?a=1&b=2'"

# ---- Dry run ---------------------------------------------------------------

FILE=$(new_case dryrun)
before=$(file_hash "$FILE")
run_update --env "$FILE" --set EMBEDDING_MODEL=BAAI/bge-m3 --dry-run --no-print-secrets
check_rc 'dry-run exits 0' 0
check_contains 'dry-run says the file was not changed' 'DRY RUN:'
check_unchanged 'dry-run leaves the file unchanged' "$FILE" "$before"
check_eq 'dry-run creates no backup' 0 "$(backup_count "$FILE")"

# ---- Secret rotation and replacement --------------------------------------

FILE=$(new_case rotate-endpoint)
old_endpoint=$(env_value "$FILE" CADDY_INBOUND_KEY)
old_network=$(env_value "$FILE" MAGNITUDE_NETWORK_KEY)
old_token=$(env_value "$FILE" CADDY_BASIC_AUTH_TOKEN)
run_update --env "$FILE" --rotate endpoint --no-apply --no-print-secrets
check_rc 'rotate endpoint exits 0' 0
new_endpoint=$(env_value "$FILE" CADDY_INBOUND_KEY)
new_token=$(env_value "$FILE" CADDY_BASIC_AUTH_TOKEN)
check_ne 'rotate endpoint replaces the key' "$old_endpoint" "$new_endpoint"
check_eq 'rotate endpoint keeps the network key' "$old_network" "$(env_value "$FILE" MAGNITUDE_NETWORK_KEY)"
check_eq 'rotate endpoint re-derives the Basic token' "$(derive_token "$new_endpoint")" "$new_token"
check_ne 'rotate endpoint changes the Basic token' "$old_token" "$new_token"
check_not_contains 'rotate endpoint does not print the key' "$new_endpoint"

FILE=$(new_case rotate-all)
old_endpoint=$(env_value "$FILE" CADDY_INBOUND_KEY)
old_network=$(env_value "$FILE" MAGNITUDE_NETWORK_KEY)
run_update --env "$FILE" --rotate all --no-apply --no-print-secrets
check_rc 'rotate all exits 0' 0
new_endpoint=$(env_value "$FILE" CADDY_INBOUND_KEY)
new_network=$(env_value "$FILE" MAGNITUDE_NETWORK_KEY)
check_ne 'rotate all replaces the endpoint key' "$old_endpoint" "$new_endpoint"
check_ne 'rotate all replaces the network key' "$old_network" "$new_network"
check_ne 'rotated keys are independent' "$new_endpoint" "$new_network"
check_eq 'rotate all re-derives the Basic token' "$(derive_token "$new_endpoint")" "$(env_value "$FILE" CADDY_BASIC_AUTH_TOKEN)"

FILE=$(new_case keyfile)
printf '%s' "$KEY_C" >"$WORK/endpoint.key" # deliberately no trailing newline
run_update --env "$FILE" --endpoint-key-file "$WORK/endpoint.key" --no-apply --no-print-secrets
check_rc 'endpoint key file without newline exits 0' 0
check_eq 'endpoint key file value is used' "$KEY_C" "$(env_value "$FILE" CADDY_INBOUND_KEY)"
check_eq 'endpoint key file re-derives the token' "$(derive_token "$KEY_C")" "$(env_value "$FILE" CADDY_BASIC_AUTH_TOKEN)"

FILE=$(new_case stdin)
OUT=$(printf '%s\n' "$KEY_D" | bash "$UPDATE" --env "$FILE" --endpoint-key-file - --no-apply --no-print-secrets 2>&1)
RC=$?
check_rc 'endpoint key from stdin exits 0' 0
check_eq 'endpoint key from stdin is used' "$KEY_D" "$(env_value "$FILE" CADDY_INBOUND_KEY)"

FILE=$(new_case stale-token)
sed -i "s|^CADDY_BASIC_AUTH_TOKEN=.*|CADDY_BASIC_AUTH_TOKEN='stale'|" "$FILE"
run_update --env "$FILE" --set WILDCARD_REDIRECT_CODE=permanent --no-apply --no-print-secrets
check_rc 'unrelated update repairs a stale token' 0
check_eq 'stale token is repaired' "$(derive_token "$KEY_A")" "$(env_value "$FILE" CADDY_BASIC_AUTH_TOKEN)"

# ---- Rejected input --------------------------------------------------------

FILE=$(new_case rejected)
before=$(file_hash "$FILE")

run_update --env "$FILE" --set ACME_EMAIL=not-an-email --no-apply --no-print-secrets
check_rc 'invalid email is rejected' 1
check_contains 'invalid email explains the problem' 'must look like an email address'
check_unchanged 'invalid email leaves the file unchanged' "$FILE" "$before"

run_update --env "$FILE" --set NOT_A_REAL_KEY=value --no-apply --no-print-secrets
check_rc 'unknown key is rejected' 1
check_contains 'unknown key is explained' 'unsupported key: NOT_A_REAL_KEY'
check_unchanged 'unknown key leaves the file unchanged' "$FILE" "$before"

run_update --env "$FILE" --set CADDY_INBOUND_KEY="$KEY_C" --no-apply --no-print-secrets
check_rc 'secret via --set is rejected' 1
check_contains 'secret via --set points at rotation flags' 'refusing secret via --set'
check_unchanged 'rejected secret leaves the file unchanged' "$FILE" "$before"

run_update --env "$FILE" --set CADDY_BASIC_AUTH_TOKEN=abc --no-apply --no-print-secrets
check_rc 'derived token via --set is rejected' 1
check_contains 'derived token explains it is derived' 'CADDY_BASIC_AUTH_TOKEN is derived'
check_unchanged 'rejected token leaves the file unchanged' "$FILE" "$before"

run_update --env "$FILE" --set CADDYFILE_HOST_PATH=/definitely/missing/Caddyfile --no-apply --no-print-secrets
check_rc 'candidate validation failure is fatal' 1
check_contains 'candidate validation failure is explained' 'candidate .env failed validation'
check_unchanged 'failed validation leaves the file unchanged' "$FILE" "$before"

FILE=$(new_case no-validate)
run_update --env "$FILE" --set CADDYFILE_HOST_PATH=/definitely/missing/Caddyfile --no-validate --no-apply --no-print-secrets
check_rc '--no-validate allows the write' 0
check_contains '--no-validate warns' 'full validation disabled'

run_update --env "$WORK/missing.env" --set EMBEDDING_MODEL=BAAI/bge-m3 --no-apply
check_rc 'missing env file is rejected' 1
check_contains 'missing env file is explained' 'environment file not found'

run_update --env "$FILE" --set EMBEDDING_MODEL=BAAI/bge-m3 --set EMBEDDING_MODEL=BAAI/bge-m3
check_rc 'duplicate assignment is a usage error' 2

run_update --env "$FILE" --pull --no-apply
check_rc '--pull with --no-apply is a usage error' 2

run_update --env "$FILE" --bogus-option
check_rc 'unknown option is a usage error' 2

run_update --env "$FILE" --non-interactive
check_rc 'no updates outside a terminal is a usage error' 2

# ---- Allowlist tracking ----------------------------------------------------

FILE=$(new_case allowlist-sync)
run_update --env "$FILE" --set PUBLIC_HOSTNAME=new.example.com --no-apply --no-print-secrets
check_rc 'hostname update exits 0' 0
check_file_contains 'hostname is updated' "$FILE" "PUBLIC_HOSTNAME='new.example.com'"
check_file_contains 'single-host allowlist follows the hostname' "$FILE" "MAGNITUDE_ALLOWED_HOSTS='new.example.com'"

FILE=$(new_case allowlist-explicit)
run_update --env "$FILE" --set PUBLIC_HOSTNAME=new.example.com \
  --set MAGNITUDE_ALLOWED_HOSTS=new.example.com,alias.example.com --no-apply --no-print-secrets
check_rc 'explicit allowlist including the host is accepted' 0
check_file_contains 'explicit allowlist is preserved' "$FILE" "MAGNITUDE_ALLOWED_HOSTS='new.example.com,alias.example.com'"

FILE=$(new_case allowlist-mismatch)
before=$(file_hash "$FILE")
run_update --env "$FILE" --set PUBLIC_HOSTNAME=new.example.com \
  --set MAGNITUDE_ALLOWED_HOSTS=old.example.com,alias.example.com --no-apply --no-print-secrets
check_rc 'explicit allowlist missing the new host is rejected' 1
check_unchanged 'allowlist mismatch leaves the file unchanged' "$FILE" "$before"

FILE=$(new_case allowlist-single-mismatch)
before=$(file_hash "$FILE")
run_update --env "$FILE" --set MAGNITUDE_ALLOWED_HOSTS=alias.example.com --no-apply --no-print-secrets
check_rc 'single-host allowlist not matching the host is rejected' 1
check_contains 'single-host mismatch is explained' 'must equal PUBLIC_HOSTNAME'
check_unchanged 'single-host mismatch leaves the file unchanged' "$FILE" "$before"

FILE=$(new_case internal "$INTERNAL")
run_update --env "$FILE" --set MAGNITUDE_HOST_PORT=10101 --no-apply --no-print-secrets
check_rc 'internal update exits 0' 0
check_file_contains 'internal allowlist is derived' "$FILE" "MAGNITUDE_ALLOWED_HOSTS='localhost,127.0.0.1'"

FILE=$(new_case internal-explicit "$INTERNAL")
run_update --env "$FILE" --set MAGNITUDE_ALLOWED_HOSTS=lan.example,other.example --no-apply --no-print-secrets
check_rc 'internal explicit allowlist is accepted' 0
check_file_contains 'internal explicit allowlist is preserved' "$FILE" "MAGNITUDE_ALLOWED_HOSTS='lan.example,other.example'"

# ---- Summary ---------------------------------------------------------------

printf '\n%d test(s), %d failure(s)\n' "$TESTS" "$FAILED"
[[ $FAILED -eq 0 ]]
