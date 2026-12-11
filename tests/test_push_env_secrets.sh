#!/usr/bin/env sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
cd "${ROOT}"
_tmp=$(mktemp -d)
trap 'rm -rf "${_tmp}"' EXIT

mkdir "${_tmp}/bin"
cat > "${_tmp}/bin/gh" <<'FAKEGH'
#!/usr/bin/env sh
set -eu
printf '%s\n' "$*" >> "${FAKE_GH_LOG}"
if [ "$1 $2" = "repo view" ]; then
  printf 'example/repository\n'
  exit 0
fi
if [ "$1" = "api" ]; then
  case "$*" in
    *--method\ PUT*) : > "${FAKE_GH_ENV_EXISTS}"; exit 0 ;;
    *)
      [ -f "${FAKE_GH_ENV_EXISTS}" ] && { printf '{"name":"test"}\n'; exit 0; }
      exit 1
      ;;
  esac
fi
if [ "$1 $2" = "secret set" ]; then
  shift 2
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --body) printf '%s' "$2" > "${FAKE_GH_BODY_FILE}"; shift 2 ;;
      *) shift ;;
    esac
  done
  exit 0
fi
exit 1
FAKEGH
chmod +x "${_tmp}/bin/gh"
export PATH="${_tmp}/bin:${PATH}"
export FAKE_GH_LOG="${_tmp}/gh.log"
export FAKE_GH_ENV_EXISTS="${_tmp}/environment-exists"
export FAKE_GH_BODY_FILE="${_tmp}"/uploaded-body
: > "${FAKE_GH_LOG}"

cat > "${_tmp}/feature.auto.tfvars" <<'EOF'
# Generated example
first_value = "s3cr3t-value"
second-value = "a=b"
EOF
scripts/push_env_secrets.sh --file "${_tmp}/feature.auto.tfvars" > "${_tmp}/feature.out"
grep -q 'Created GitHub environment:' "${_tmp}/feature.out"
grep -q 'Uploaded PING_EXPORT_TERRAFORM_AUTO_VARS' "${_tmp}/feature.out"
if grep -q 's3cr3t-value' "${_tmp}/feature.out"; then
  printf 'secret value leaked to script output\n' >&2
  exit 1
fi
expected=$(base64 < "${_tmp}/feature.auto.tfvars" | tr -d '\n')
test "$(cat "${FAKE_GH_BODY_FILE}")" = "${expected}"
grep -q -- "--env $(git rev-parse --abbrev-ref HEAD)" "${FAKE_GH_LOG}"

cat > "${_tmp}/qa.auto.tfvars" <<'EOF'
qa_value = "different-value"
EOF
scripts/push_env_secrets.sh -e qa -f "${_tmp}/qa.auto.tfvars" > "${_tmp}/qa.out"
expected=$(base64 < "${_tmp}/qa.auto.tfvars" | tr -d '\n')
test "$(cat "${FAKE_GH_BODY_FILE}")" = "${expected}"
grep -q -- "--env qa" "${FAKE_GH_LOG}"
scripts/push_env_secrets.sh -e prod -f "${_tmp}/qa.auto.tfvars" --dry-run | grep -q 'environment=prod'

expect_failure() {
  if "$@" > "${_tmp}/expected-failure.out" 2>&1; then
    printf 'expected failure: %s\n' "$*" >&2
    exit 1
  fi
}
expect_failure scripts/push_env_secrets.sh --env qa
expect_failure scripts/push_env_secrets.sh --env other --file "${_tmp}/qa.auto.tfvars"
expect_failure scripts/push_env_secrets.sh --file "${_tmp}/missing.tfvars"
printf 'not a tfvars assignment\n' > "${_tmp}/invalid.tfvars"
expect_failure scripts/push_env_secrets.sh --file "${_tmp}/invalid.tfvars"
printf 'duplicate = "one"\nduplicate = "two"\n' > "${_tmp}/duplicate.tfvars"
expect_failure scripts/push_env_secrets.sh --file "${_tmp}/duplicate.tfvars"
printf 'placeholder = "REPLACE_ME"\n' > "${_tmp}/placeholder.tfvars"
expect_failure scripts/push_env_secrets.sh --file "${_tmp}/placeholder.tfvars"

printf 'push_env_secrets tests passed\n'
