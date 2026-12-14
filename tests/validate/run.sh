#!/usr/bin/env bash
#
# Fixture tests for scripts/validate.sh.
#
# Run from anywhere: bash tests/validate/run.sh
# Requires bash, base64 (or openssl/python3), and the repo scripts. No Docker.

set -uo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../.." && pwd)"
VALIDATE="$REPO_ROOT/scripts/validate.sh"
INSTALL="$REPO_ROOT/scripts/install.sh"

KEY_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
KEY_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb

WORK=""
cleanup() { [[ -n $WORK ]] && rm -rf -- "$WORK"; }
trap cleanup EXIT
WORK=$(mktemp -d "${TMPDIR:-/tmp}/validate-tests.XXXXXX")

TESTS=0
FAILED=0
CLEAN="$WORK/clean.env"

say_ok() { TESTS=$((TESTS + 1)); printf 'ok   - %s\n' "$1"; }
say_bad() {
  TESTS=$((TESTS + 1))
  FAILED=$((FAILED + 1))
  printf 'FAIL - %s\n' "$1"
  [[ -n ${2-} ]] && printf '%s\n' "$2" | sed 's/^/       /'
}

render_fixture() {
  local out=$1
  env -i \
    PATH="$PATH" \
    HOME="${HOME:-/tmp}" \
    PUBLIC_HOSTNAME=inference.acme.test \
    ACME_EMAIL=ops@acme.test \
    WILDCARD_REDIRECT_URL='https://acme.test/' \
    EMBEDDING_MODEL=BAAI/bge-base-en-v1.5 \
    COMPLETION_MODEL= \
    CADDY_INBOUND_KEY="$KEY_A" \
    MAGNITUDE_NETWORK_KEY="$KEY_B" \
    CADDY_IMAGE=caddy:2.10-alpine \
    INFINITY_IMAGE=michaelf34/infinity:0.0.76 \
    MAGNITUDE_IMAGE=magnitudedev/magnitude:1.0.0 \
    NON_INTERACTIVE=1 \
    RENDER_ONLY=1 \
    ENV_FILE="$out" \
    bash "$INSTALL" --non-interactive >"$WORK/render.log" 2>&1
}

render_internal_fixture() {
  local out=$1
  env -i \
    PATH="$PATH" \
    HOME="${HOME:-/tmp}" \
    EXPOSURE_MODE=internal \
    EMBEDDING_MODEL=BAAI/bge-base-en-v1.5 \
    COMPLETION_MODEL= \
    CADDY_INBOUND_KEY="$KEY_A" \
    MAGNITUDE_NETWORK_KEY="$KEY_B" \
    CADDY_IMAGE=caddy:2.10-alpine \
    INFINITY_IMAGE=michaelf34/infinity:0.0.76 \
    MAGNITUDE_IMAGE=magnitudedev/magnitude:1.0.0 \
    NON_INTERACTIVE=1 \
    RENDER_ONLY=1 \
    ENV_FILE="$out" \
    bash "$INSTALL" --non-interactive >"$WORK/render-internal.log" 2>&1
}

render_openapi_fixture() {
  local out=$1
  env -i \
    PATH="$PATH" \
    HOME="${HOME:-/tmp}" \
    EXPOSURE_MODE=openapi \
    PUBLIC_HOSTNAME=api.acme.test \
    ACME_EMAIL=ops@acme.test \
    WILDCARD_REDIRECT_URL='https://acme.test/' \
    EMBEDDING_MODEL=BAAI/bge-base-en-v1.5 \
    COMPLETION_MODEL= \
    CADDY_INBOUND_KEY="$KEY_A" \
    MAGNITUDE_NETWORK_KEY="$KEY_B" \
    CADDY_IMAGE=caddy:2.10-alpine \
    INFINITY_IMAGE=michaelf34/infinity:0.0.76 \
    MAGNITUDE_IMAGE=magnitudedev/magnitude:1.0.0 \
    NON_INTERACTIVE=1 \
    RENDER_ONLY=1 \
    ENV_FILE="$out" \
    bash "$INSTALL" --non-interactive >"$WORK/render-openapi.log" 2>&1
}

new_case() {
  local name=$1
  local file="$WORK/$name.env"
  cp -- "$CLEAN" "$file"
  printf '%s' "$file"
}

new_internal_case() {
  local name=$1
  local file="$WORK/$name.env"
  cp -- "$INTERNAL" "$file"
  printf '%s' "$file"
}

set_key() {
  local file=$1 key=$2 value=$3
  sed -i "s|^${key}=.*|${key}='${value}'|" "$file"
}

run_case() {
  local name=$1 file=$2 expected=$3
  local pattern=${4-}
  if [[ $# -ge 4 ]]; then shift 4; else shift 3; fi
  local out rc
  out=$(bash "$VALIDATE" --env "$file" "$@" 2>&1)
  rc=$?
  if [[ $rc -ne $expected ]]; then
    say_bad "$name (exit $rc, expected $expected)" "$out"
    return
  fi
  if [[ -n $pattern && $out != *"$pattern"* ]]; then
    say_bad "$name (missing message: $pattern)" "$out"
    return
  fi
  say_ok "$name"
}

# ---- Fixture ---------------------------------------------------------------

if ! render_fixture "$CLEAN"; then
  printf 'FATAL: could not render a fixture with scripts/install.sh\n'
  cat "$WORK/render.log" 2>/dev/null
  exit 2
fi

INTERNAL="$WORK/internal.env"
if ! render_internal_fixture "$INTERNAL"; then
  printf 'FATAL: could not render an internal fixture with scripts/install.sh\n'
  cat "$WORK/render-internal.log" 2>/dev/null
  exit 2
fi

OPENAPI="$WORK/openapi.env"
if ! render_openapi_fixture "$OPENAPI"; then
  printf 'FATAL: could not render an openapi fixture with scripts/install.sh\n'
  cat "$WORK/render-openapi.log" 2>/dev/null
  exit 2
fi

# ---- Positive cases --------------------------------------------------------

run_case "clean rendered env passes" "$CLEAN" 0
run_case "clean rendered env passes --strict" "$CLEAN" 0 "" --strict
run_case "quiet mode still passes" "$CLEAN" 0 "" --quiet
run_case "internal rendered env passes" "$INTERNAL" 0
run_case "internal rendered env passes --strict" "$INTERNAL" 0 "" --strict
run_case "openapi rendered env passes" "$OPENAPI" 0
run_case "openapi rendered env passes --strict" "$OPENAPI" 0 "" --strict

# ---- Secret/derived drift --------------------------------------------------

f=$(new_case stale-token)
set_key "$f" CADDY_BASIC_AUTH_TOKEN AAAA
run_case "stale Basic token is rejected" "$f" 1 "does not match"

f=$(new_case same-secrets)
set_key "$f" MAGNITUDE_NETWORK_KEY "$KEY_A"
run_case "identical secrets are rejected" "$f" 1 "must differ"

# ---- Host / upstream / port drift -----------------------------------------

f=$(new_case host-drift)
set_key "$f" PUBLIC_HOSTNAME drifted.acme.test
run_case "hostname/allowlist drift is rejected" "$f" 1 "MAGNITUDE_ALLOWED_HOSTS"

f=$(new_case allowlist-drift)
set_key "$f" MAGNITUDE_ALLOWED_HOSTS 'other.acme.test'
run_case "single-host allowlist drift is rejected" "$f" 1 "must equal PUBLIC_HOSTNAME"

f=$(new_case infinity-port)
set_key "$f" INFINITY_PORT 9090
run_case "INFINITY_PORT/upstream drift is rejected" "$f" 1 "INFINITY_UPSTREAM port"

f=$(new_case infinity-host)
set_key "$f" INFINITY_UPSTREAM 'other-infinity:8080'
run_case "INFINITY_UPSTREAM host drift is rejected" "$f" 1 "INFINITY_CONTAINER_NAME"

f=$(new_case magnitude-host)
set_key "$f" MAGNITUDE_UPSTREAM 'other-magnitude:10100'
run_case "MAGNITUDE_UPSTREAM host drift is rejected" "$f" 1 "MAGNITUDE_CONTAINER_NAME"

f=$(new_case admin-port)
set_key "$f" CADDY_ADMIN '0.0.0.0:2020'
run_case "CADDY_ADMIN port drift is rejected" "$f" 1 "CADDY_ADMIN port"

f=$(new_case port-collision)
set_key "$f" CADDY_HTTPS_HOST_PORT 80
run_case "published-port collision is rejected" "$f" 1 "must be distinct"

f=$(new_case magnitude-port-collision)
set_key "$f" MAGNITUDE_HOST_PORT 443
run_case "magnitude/HTTPS port collision is rejected" "$f" 1 "must be distinct"

f=$(new_internal_case internal-bad-mode)
set_key "$f" EXPOSURE_MODE bogus
run_case "invalid exposure mode is rejected" "$f" 1 "EXPOSURE_MODE"

f=$(new_internal_case internal-bad-port)
set_key "$f" MAGNITUDE_HOST_PORT 99999
run_case "invalid magnitude host port is rejected" "$f" 1 "MAGNITUDE_HOST_PORT"

f=$(new_case openapi-missing-host)
sed -i '/^PUBLIC_HOSTNAME=/d' "$f"
set_key "$f" EXPOSURE_MODE openapi
run_case "openapi mode requires PUBLIC_HOSTNAME" "$f" 1 "PUBLIC_HOSTNAME is required"

f=$(new_case openapi-loopback-allowlist)
set_key "$f" EXPOSURE_MODE openapi
set_key "$f" MAGNITUDE_ALLOWED_HOSTS 'localhost,127.0.0.1'
run_case "openapi allowlist must include PUBLIC_HOSTNAME" "$f" 1 "does not include PUBLIC_HOSTNAME"

f=$(new_case unbracketed-ipv6-bind)
set_key "$f" MAGNITUDE_BIND_ADDRESS '::1'
run_case "unbracketed IPv6 bind is rejected" "$f" 1 "bracketed"

# ---- Routing / auth drift --------------------------------------------------

f=$(new_case prefix-collision)
set_key "$f" OPENAI_PUBLIC_PREFIX /inference/v1
run_case "prefix collision is rejected" "$f" 1 "must differ"

f=$(new_case exempt-api)
set_key "$f" CADDY_AUTH_EXEMPT_PATHS '/ /assets/* /favicon.svg /auth /auth/* /rpc /inference /inference/* /health /v1'
run_case "exempting the public API is rejected" "$f" 1 "exempt from Bearer auth"

f=$(new_case exempt-missing-rpc)
set_key "$f" CADDY_AUTH_EXEMPT_PATHS '/ /assets/* /favicon.svg /auth /auth/* /inference /inference/* /health'
run_case "missing browser-app exemption is rejected" "$f" 1 "missing browser-app path"

f=$(new_case embeddings-shadow)
set_key "$f" EMBEDDINGS_PUBLIC_PATH /v1
run_case "embeddings path shadowing the prefix is rejected" "$f" 1 "must not equal OPENAI_PUBLIC_PREFIX"

# ---- File hygiene ----------------------------------------------------------

f=$(new_case duplicate-key)
printf "PUBLIC_HOSTNAME='drifted.acme.test'\n" >>"$f"
run_case "duplicate key is rejected" "$f" 1 "duplicate keys"

f=$(new_case placeholder)
set_key "$f" CADDY_INBOUND_KEY 'replace-with-a-generated-random-value'
run_case "placeholder secret is rejected" "$f" 1 "placeholder"

run_case "missing env file is rejected" "$WORK/does-not-exist.env" 1 "file not found"

f=$(new_case missing-managed)
sed -i '/^COMPOSE_PROFILES=/d' "$f"
run_case "missing managed key warns" "$f" 0 "managed key(s) missing"

f=$(new_case unknown-key)
printf 'CUSTOM_EXTRA=1\n' >>"$f"
run_case "unknown key warns" "$f" 0 "unmanaged key"

# ---- Strict mode -----------------------------------------------------------

f=$(new_case strict-warning)
set_key "$f" INFINITY_IMAGE 'michaelf34/infinity:latest'
run_case "warning passes without --strict" "$f" 0
run_case "warning fails with --strict" "$f" 1 "treated as errors" --strict

# ---- Modes ----------------------------------------------------------------

out=$(bash "$VALIDATE" --example 2>&1)
if [[ $? -eq 0 ]]; then say_ok "--example passes"; else say_bad "--example passes" "$out"; fi

out=$(bash "$VALIDATE" --env "$CLEAN" --deep 2>&1)
if [[ $? -eq 0 ]]; then say_ok "--deep parity passes"; else say_bad "--deep parity passes" "$out"; fi

# ---- Secret non-disclosure -------------------------------------------------

out=$(bash "$VALIDATE" --env "$CLEAN" 2>&1)
token=$(printf 'apikey:%s' "$KEY_A" | base64 | tr -d '[:space:]')
leaked=0
for secret in "$KEY_A" "$KEY_B" "$token"; do
  if [[ $out == *"$secret"* ]]; then
    leaked=1
  fi
done
if (( leaked )); then
  say_bad "output does not contain secret values" "$out"
else
  say_ok "output does not contain secret values"
fi

# ---- Summary ---------------------------------------------------------------

printf '\n%d test(s), %d failure(s)\n' "$TESTS" "$FAILED"
(( FAILED == 0 ))
