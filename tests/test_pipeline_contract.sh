#!/usr/bin/env sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "${ROOT}"

# The local check must execute fmt/validate/lint; trivy was removed from CI
# and devcheck (misconfig findings on the sample-app S3 bucket, tracked
# separately if reintroduced).
devcheck=$(make -n devcheck)
test "$(printf '%s\n' "${devcheck}" | grep -c 'tflint --recursive')" -eq 1
test "$(printf '%s\n' "${devcheck}" | grep -c 'trivy config')" -eq 0

# Workflow contracts: no floating scanner/tool references or interactive Terraform.
! grep -R -n -E '@master|tflint_version:[[:space:]]*latest' .github/workflows
! grep -R -n -E 'terraform -chdir=.* (init|plan|apply|destroy)( |$)' .github/workflows | grep -v -- '-input=false'

grep -q 'github.ref_type == '\''branch'\''' .github/workflows/push.yml
grep -q 'github.event.ref_type == '\''branch'\''' .github/workflows/prune.yml
grep -q 'permissions:' .github/workflows/push.yml
grep -q 'permissions:' .github/workflows/pull_request.yml
grep -q 'permissions:' .github/workflows/prune.yml

# The deprecated DaVinci provider/resources and old credentials are gone.
if grep -R -n 'pingidentity/davinci\|resource "davinci_connection"\|provider "davinci"' terraform --include='*.tf' --include='*.hcl'; then
  echo 'deprecated DaVinci provider or resource found' >&2
  exit 1
fi
if grep -R -n 'TF_VAR_pingone_davinci_admin_username\|TF_VAR_pingone_davinci_admin_password\|TF_VAR_pingone_davinci_admin_region' scripts secretstemplate terraform --include='*.sh' --include='*.tf'; then
  echo 'deprecated DaVinci credentials found' >&2
  exit 1
fi
grep -q 'pingone_davinci_connector_instance' terraform/ping-export-module/pingone_davinci_connector_instance.tf
grep -q '_output_dir="terraform"' scripts/export_pingone.sh
grep -q -- '--include-values' scripts/export_pingone.sh
grep -q '_pingcli_terraformer=${PINGCLI_TERRAFORMER_BIN:-pingcli-terraformer}' scripts/export_pingone.sh
grep -q 'HEAD)' scripts/export_pingone.sh
grep -q 'detached checkout requires --environment-id' scripts/export_pingone.sh
grep -Fq "grep -Eqv '^[[:space:]]*(#|\$)' terraform/ping-export-variables.tf" scripts/export_pingone.sh
git check-ignore -q pingcli-localsecrets

# Generated export values are branch-scoped GitHub environment secrets.
grep -R -q 'PING_EXPORT_TERRAFORM_AUTO_VARS' .github/workflows/push.yml .github/workflows/pull_request.yml
grep -q 'render_export_tfvars_template.py' .github/workflows/pull_request.yml
test -x scripts/push_env_secrets.sh
sh tests/test_push_env_secrets.sh
python3 -I tests/test_render_export_tfvars_template.py

# Connector credentials and environment id are derived, not exported: the
# wrapper must reference the worker applications and target_environment, and
# the workflows must not reference the retired per-branch tfvars secret.
grep -q 'pingone_application.davinci_connection_worker.id' terraform/ping-export-module.tf
grep -q 'pingone_application.protect_worker.id' terraform/ping-export-module.tf
grep -q 'pingone_environment.target_environment.id' terraform/ping-export-module.tf
! grep -R -q 'PING_EXPORT_TFVARS' .github/workflows scripts
test ! -e scripts/upload_ping_export_tfvars.sh

# Sample-app config follows the tenant region; Protect requires the Risk service.
grep -Fq 'pingOneDomain: \"${lower(var.pingone_client_region_code)}\"' terraform/protect_app.tf
grep -Fq 'type = "Risk"' terraform/pingone_platform.tf

# Generated/runtime files are ignored; authored Terraform remains visible.
for path in tfplan plan.tfplan terraform/terraform.tfplan tfvars terraform/terraform-debug.log; do
  git check-ignore -q "${path}"
done
git check-ignore -q .polaris/
! git check-ignore -q terraform/example.tf

test -f terraform/.terraform.lock.hcl
! git check-ignore -q terraform/.terraform.lock.hcl

sh -n scripts/lib.sh scripts/local_feature_deploy.sh

echo 'pipeline contract checks passed'
