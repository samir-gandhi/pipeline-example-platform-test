#!/usr/bin/env sh
# Create/select the branch GitHub environment and upload generated tfvars as
# base64 in PING_EXPORT_TERRAFORM_AUTO_VARS. Secret values are never printed.

set -eu

_secret_name="PING_EXPORT_TERRAFORM_AUTO_VARS"
_default_file="terraform/ping-export-terraform.auto.tfvars"
_tfvars_file="${_default_file}"
_target_environment=""
_file_explicit=false
_dry_run=false

_usage() {
  cat <<'EOF'
Usage:
  scripts/push_env_secrets.sh [--file PATH] [--dry-run]
  scripts/push_env_secrets.sh --env qa|prod --file PATH [--dry-run]

Without --env, use the current branch as the GitHub environment name and the
local terraform/ping-export-terraform.auto.tfvars file by default.
EOF
}

_fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    -e|--env)
      [ "$#" -ge 2 ] || { _usage; exit 2; }
      _target_environment="$2"
      shift 2
      ;;
    -f|--file)
      [ "$#" -ge 2 ] || { _usage; exit 2; }
      _tfvars_file="$2"
      _file_explicit=true
      shift 2
      ;;
    --dry-run)
      _dry_run=true
      shift
      ;;
    -h|--help)
      _usage
      exit 0
      ;;
    *)
      _usage
      exit 2
      ;;
  esac
done

if [ -n "${_target_environment}" ]; then
  case "${_target_environment}" in
    qa|prod) ;;
    *) _fail "--env accepts only qa or prod" ;;
  esac
  [ "${_file_explicit}" = true ] || _fail "--file is required when --env is passed"
else
  _target_environment=$(git rev-parse --abbrev-ref HEAD) || _fail "could not determine the current branch"
  case "${_target_environment}" in
    ''|HEAD|*[!A-Za-z0-9._/-]*) _fail "a valid named branch is required without --env" ;;
  esac
fi

[ -f "${_tfvars_file}" ] || _fail "tfvars file not found: ${_tfvars_file}"
[ -s "${_tfvars_file}" ] || _fail "tfvars file is empty: ${_tfvars_file}"

# The generated file is line-oriented key=value HCL. Reject Terraform blocks,
# duplicate assignments, and unfilled reviewer placeholders without echoing any
# values. Comments and blank lines are allowed.
if ! awk '
  /^[[:space:]]*(#|$)/ { next }
  /^[[:space:]]*[A-Za-z_][A-Za-z0-9_-]*[[:space:]]*=/ {
    key = $0
    sub(/^[[:space:]]*/, "", key)
    sub(/[[:space:]]*=.*/, "", key)
    if (seen[key]++) {
      printf "duplicate variable assignment: %s\n", key > "/dev/stderr"
      bad = 1
    }
    count++
    next
  }
  {
    printf "invalid key=value assignment at line %d\n", NR > "/dev/stderr"
    bad = 1
  }
  END {
    if (!count && !bad) print "no variable assignments found" > "/dev/stderr"
    exit bad || !count
  }
' "${_tfvars_file}"; then
  _fail "invalid Terraform variable file: ${_tfvars_file}"
fi

if grep -Eq '=[[:space:]]*"REPLACE_ME"[[:space:]]*(#.*)?$' "${_tfvars_file}"; then
  _fail "replace every REPLACE_ME placeholder before uploading"
fi

if [ "${_dry_run}" = true ]; then
  printf 'dry-run: environment=%s secret=%s file=%s bytes=%s\n' \
    "${_target_environment}" "${_secret_name}" "${_tfvars_file}" "$(wc -c < "${_tfvars_file}" | tr -d ' ')"
  exit 0
fi

command -v gh >/dev/null 2>&1 || _fail "GitHub CLI (gh) is required"
command -v jq >/dev/null 2>&1 || _fail "jq is required for environment-name encoding"
command -v base64 >/dev/null 2>&1 || _fail "base64 is required"

_repository=$(gh repo view --json nameWithOwner --jq '.nameWithOwner')
_encoded_environment=$(jq -rn --arg value "${_target_environment}" '$value | @uri')
_environment_path="repos/${_repository}/environments/${_encoded_environment}"

if gh api --silent "${_environment_path}" >/dev/null 2>&1; then
  printf 'GitHub environment exists: %s\n' "${_target_environment}"
else
  gh api --silent --method PUT "${_environment_path}" >/dev/null
  printf 'Created GitHub environment: %s\n' "${_target_environment}"
fi

_encoded_tfvars=$(base64 < "${_tfvars_file}" | tr -d '\n')
gh secret set "${_secret_name}" --app actions --repo "${_repository}" \
  --env "${_target_environment}" --body "${_encoded_tfvars}"
unset _encoded_tfvars
printf 'Uploaded %s to GitHub environment %s\n' "${_secret_name}" "${_target_environment}"
