#!/usr/bin/env sh
# Validate that managed resources in a branch-named environment are restored and
# operational. Used as post-rollback/remediation evidence in the demo.
# Usage: scripts/demo/validate_resources.sh [--env <environment-name>]
#
# Checks mirror the IRCO baseline module (terraform/ping-export-module) plus the
# root-level protect/sample-app resources. Exits non-zero and prints FAILED
# lines when a managed resource is missing or not operational.

set -eu

_env=""
_failures=0

_usage() {
  printf '%s\n' "Usage: $0 [--env <environment-name>]"
  exit 2
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --env) [ "$#" -ge 2 ] || _usage; _env="$2"; shift 2 ;;
    -h|--help) _usage ;;
    *) _usage ;;
  esac
done

. "$(dirname -- "$0")/lib.sh"

[ -n "${_env}" ] || _env=$(git rev-parse --abbrev-ref HEAD)

_env_id=$(_demo_env_id "${_env}")
[ -n "${_env_id}" ] || { echo "environment '${_env}' not found in PingOne" >&2; exit 1; }
echo "validating ${_env} (${_env_id})..."

_ok() { printf '  OK     %s\n' "$1"; }
_fail() { printf '  FAILED %s\n' "$1"; _failures=$((_failures + 1)); }

# 1. Environment exists (API returns its properties).
_env_json=$(pingcli pingone api "environments/${_env_id}" -O json --log-level error 2>/dev/null)
[ "$(printf '%s' "${_env_json}" | jq -r '.data.id // empty')" = "${_env_id}" ] \
  && _ok "environment present" || _fail "environment not readable"

# 2. Baseline population exists with the managed name.
_pop=$(pingcli pingone api "environments/${_env_id}/populations" -O json --log-level error 2>/dev/null \
  | jq -r '[.data._embedded.populations[]? | select(.name == "Local Users")] | length')
[ "${_pop}" -ge 1 ] 2>/dev/null \
  && _ok "population 'Local Users' present" || _fail "population 'Local Users' missing or renamed"

# 3. Baseline worker applications exist and are enabled: the module-managed
#    flow worker ("Master Environment") and the root protect worker
#    ("Passwordless Solution Worker").
_apps=$(pingcli pingone api "environments/${_env_id}/applications" -O json --log-level error 2>/dev/null \
  | jq -r '[.data._embedded.applications[]? | select(.enabled == true and (.name == "Master Environment" or .name == "Passwordless Solution Worker"))] | length')
[ "${_apps}" -ge 2 ] 2>/dev/null \
  && _ok "worker applications 'Master Environment' + 'Passwordless Solution Worker' enabled" \
  || _fail "worker applications missing/disabled (${_apps:-0}/2)"

# 4. Baseline OIDC portal application exists and is enabled.
_app=$(pingcli pingone api "environments/${_env_id}/applications" -O json --log-level error 2>/dev/null \
  | jq -r '[.data._embedded.applications[]? | select(.name == "baseline-reference Customer Portal" and .enabled == true)] | length')
[ "${_app}" -ge 1 ] 2>/dev/null \
  && _ok "OIDC app 'baseline-reference Customer Portal' enabled" || _fail "portal OIDC app missing/disabled"

# 5. Terms of Service agreement exists.
_agr=$(pingcli pingone api "environments/${_env_id}/agreements" -O json --log-level error 2>/dev/null \
  | jq -r '[.data._embedded.agreements[]? | select(.name == "Terms of Service")] | length')
[ "${_agr}" -ge 1 ] 2>/dev/null \
  && _ok "agreement 'Terms of Service' present" || _fail "agreement 'Terms of Service' missing"

# 6. IRCO Starter Kit flow exists, deployed, and enabled.
_MAIN_FLOW="IRCO Starter Kit"
_flow=$(pingcli davinci flows list -e "${_env_id}" -O json --log-level error 2>/dev/null \
  | jq -r '[.data[]? | select(.name == "'"${_MAIN_FLOW}"'")] | length')
[ "${_flow}" -ge 1 ] 2>/dev/null \
  && _ok "main flow 'IRCO Starter Kit' present" || _fail "IRCO Starter Kit flow missing"

_flow_id=$(pingcli davinci flows list -e "${_env_id}" -O json --log-level error 2>/dev/null \
  | jq -r '.data[]? | select(.name == "'"${_MAIN_FLOW}"'") | .id' | head -1)
if [ -n "${_flow_id}" ]; then
  _flow_en=$(pingcli davinci flows get -e "${_env_id}" --flow-id "${_flow_id}" -O json --log-level error 2>/dev/null \
    | jq -r '.data.enabled // false')
  [ "${_flow_en}" = "true" ] \
    && _ok "IRCO flow enabled" || _fail "IRCO flow not enabled"
  _flow_ver=$(pingcli davinci flows list -e "${_env_id}" -O json --log-level error 2>/dev/null \
    | jq -r '.data[]? | select(.name == "'"${_MAIN_FLOW}"'") | .currentVersion // empty')
  [ -n "${_flow_ver}" ] \
    && _ok "IRCO flow deployed (version ${_flow_ver})" || _fail "IRCO flow not deployed"
else
  _fail "IRCO flow not deployed (no flow ID)"
fi

# 6b. Baseline connector instances present (spot-check: Teleport, Variables,
#     PingOne Authentication, PingOne Master).
_ci=$(pingcli davinci connector-instances list -e "${_env_id}" -O json --log-level error 2>/dev/null \
  | jq -r '[.data[]? | select(.name == "Teleport" or .name == "Variables" or .name == "PingOne Authentication" or .name == "PingOne Master")] | length')
[ "${_ci}" -ge 4 ] 2>/dev/null \
  && _ok "baseline connector instances present (Teleport/Variables/PingOne Authentication/PingOne Master)" \
  || _fail "baseline connector instances missing (${_ci:-0}/4)"

# 7. DaVinci application with API key enabled exists (serves the flow policy
#    that the portal app's authorize call resolves via acr_values).
_app=$(pingcli davinci applications list -e "${_env_id}" -O json --log-level error 2>/dev/null \
  | jq -r '[.data[]? | select(.name == "PingOne SSO Connection" and .apiKey.enabled == true)] | length')
[ "${_app}" -ge 1 ] 2>/dev/null \
  && _ok "DaVinci application 'PingOne SSO Connection' enabled" || _fail "DaVinci SSO Connection app missing/disabled"

# 8. Terraform reports no differences (reconciliation complete) when TF vars available.
if [ -n "${TF_VAR_pingone_license_id:-}" ] && [ -f terraform/.terraform.lock.hcl ]; then
  set +e
  export TF_VAR_pingone_environment_name="${_env}"
  terraform -chdir=terraform init -input=false -reconfigure \
    -backend-config="bucket=${TF_VAR_tf_state_bucket}" \
    -backend-config="region=${TF_VAR_tf_state_region}" \
    -backend-config="key=$(_demo_state_key "${_env}")" >/dev/null 2>&1
  terraform -chdir=terraform plan -input=false -detailed-exitcode -no-color >/dev/null 2>&1
  _code=$?
  set -e
  case "${_code}" in
    0) _ok "terraform plan: no differences (state matches Git)" ;;
    2) _fail "terraform plan: differences remain (state does not match Git)" ;;
    *) _fail "terraform plan failed (exit ${_code})" ;;
  esac
else
  echo "  SKIP   terraform reconciliation check (license vars not set)"
fi

echo "validation complete: ${_failures} failure(s)"
[ "${_failures}" -eq 0 ]
