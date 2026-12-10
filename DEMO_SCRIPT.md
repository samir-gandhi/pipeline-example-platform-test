# GitOps Resilience Demo Script

Exact commands for the six use-case demo. Repo: `pipeline-example-platform-test`.
Estimated total: 25–35 minutes including pipeline waits.

Baseline under test: the **IRCO Starter Kit** sign-on flow (module
`terraform/ping-export-module`) — form-based sign-on/registration with a
Terms-of-Service agreement. Key resource names:

- Flow: **IRCO Starter Kit** (flow policy: **PingOne - Sign On and Registration**)
- DaVinci app: **PingOne SSO Connection** · OIDC app: **baseline-reference Customer Portal**
- Population: **Local Users** · Agreement: **Terms of Service**
- Worker apps: **Master Environment** (module) + **Passwordless Solution Worker** (root)
- prod sample app is pipeline-hosted at **https://demo.pingdevops.com**; feature
  envs run it locally on **https://127.0.0.1:8080/index.html**

## Conventions

- All shell commands run from the repo root (`pipeline-example-platform-test/`).
- Pipeline waits: watch https://github.com/samir-gandhi/pipeline-example-platform-test/actions
- `localsecrets` holds Terraform/PingOne worker + AWS creds; `pingcli-localsecrets`
  holds Terraformer creds. Neither is committed. Regen AWS/PingOne creds with
  `sh scripts/regen_localsecrets.sh` when STS tokens expire.
- Feature branch name = PingOne environment name = state key.
- Drift helpers refuse prod/qa unless `--allow-protected` (the drift demo
  targets prod by design; every operation is reversible by the pipeline).

---

## Phase 0 — Prep (before audience)

### 0.1 Logins

```sh
# GitHub CLI (once per machine):
gh auth switch -h github.com -u samir-gandhi        # repo owner account

# PingCLI (human device-code login; expires ~1 day):
pingcli pingone auth login                          # follow browser prompt
pingcli pingone auth status                         # expect: Authenticated
```

### 0.2 Source credentials

```sh
source localsecrets
source pingcli-localsecrets
export PINGCLI_PINGONE_ROOT_DOMAIN=pingone.com
```

### 0.3 Release state (one-time, before the demo)

Promote the release branch through qa (repo convention: PRs feature → qa → prod):

```sh
gh pr create --base qa --head 51-new-feature-bbb \
  --title "Release: IRCO baseline + demo tooling" --fill
gh pr merge 51-new-feature-bbb --merge              # wait for qa deploy green
gh pr create --base prod --head qa --title "Promote qa to prod" --fill
gh pr merge qa --merge                              # wait for prod deploy green
git checkout prod && git pull
git tag baseline-v0.3.0 && git push origin baseline-v0.3.0
git checkout 51-new-feature-bbb
```

### 0.4 Sanity check

```sh
make devcheck                                       # fmt/lint/validate
sh scripts/demo/validate_resources.sh --env prod    # all OK

_env_id=$(pingcli pingone api "environments?size=100" -O json --log-level error \
  --query 'data._embedded.environments[].{n:name,i:id}' | jq -r '.[] | select(.n=="prod") | .i')
pingcli davinci flows list -e "${_env_id}" -O json --log-level error | jq -r '.data[]?.name'
```

---

## Phase 1 — Break prod (UC 5 setup)

Change the flow title in the **prod** environment via DaVinci (UI or API). The
scripted way:

```sh
sh scripts/demo/inject_drift.sh --env prod --allow-protected --type flow-rename
#   drift injected: flow renamed to 'IRCO Starter Kit DRIFT'
```

UI way: PingOne admin → DaVinci Administrators → **prod** environment →
Flows → *IRCO Starter Kit* → rename title to `IRCO Starter Kit DRIFT`.

Show the drift: the flow title is wrong in the DaVinci console. The end-user
journey still works (a rename is cosmetic) — the drift is in configuration,
and Terraform catches it:

```sh
open https://demo.pingdevops.com                    # prod app, pipeline-hosted
```

---

## Phase 2 — Drift detection + automated remediation (UC 4)

```sh
# Trigger the drift workflow against prod (no remediation first):
gh workflow run "Drift Detection and Remediation" -R samir-gandhi/pipeline-example-platform-test --ref prod -f remediate=false
# Watch it fail with the drift summary (terraform plan diff in the run summary)

# Now remediate through the pipeline:
gh workflow run "Drift Detection and Remediation" -R samir-gandhi/pipeline-example-platform-test --ref prod -f remediate=true
```

Watch the second run apply. Verify title corrected:

```sh
sh scripts/demo/validate_resources.sh --env prod    # all OK = title fixed, plan exit 0
pingcli davinci flows list -e "<prod env id>" -O json --log-level error | jq -r '.data[]?.name'
```

---

## Phase 3 — Revert prod from QA (UC 1 + 2)

Simulate a bad release reaching prod (in real life: a bad merge). Force a
known-bad state into prod, then revert to the approved release:

```sh
# Make a bad change on prod (deliberate):
git checkout prod && git pull
sed -i '' 's/= "Terms of Service"/= "Terms of Service BROKEN"/' terraform/ping-export-module/pingone_agreement.tf
git commit -am "BAD: break agreement title" && git push origin prod
# wait for Feature Deploy Push green, show agreement renamed in PingOne

# Roll back to the approved release:
git revert HEAD --no-edit && git push origin prod
# wait for Feature Deploy Push -> apply log shows the agreement title restored
```

Point out in the UI: git history shows `BAD` commit then `Revert`; the pipeline
restored the state; the `baseline-v0.3.0` tag marks the approved release.

Restore-from-Git variant (UC 2): delete the **Local Users** population in the
PingOne UI, then re-run the **Deploy** job of the last successful `prod` run —
resource returns.

```sh
sh scripts/demo/validate_resources.sh --env prod    # green again
```

---

## Phase 4 — Working application (UC 5)

```sh
sh scripts/demo/validate_resources.sh --env prod    # ~12 OK lines incl. flow deployed
open https://demo.pingdevops.com                    # prod app, pipeline-hosted

# Feature-branch envs have no DNS — run the app locally instead:
sh scripts/demo/serve_app.sh &                      # https://127.0.0.1:8080/index.html
```

Browser: register a new user (e.g. `demouser1@mailinator.com` / `2FederateM0re!`)
→ accept the **Terms of Service** agreement → verify email → dashboard shows
the signed-in address. End-user journey works — flow, forms, agreement,
connectors, notifications all restored from Git.

---

## Phase 5 — New feature + export (UC 3 + export capability)

```sh
# 1. Create the feature branch (GitHub Issue -> Create a branch, or locally):
git checkout prod && git pull && git checkout -b rename-email-username && git push -u origin rename-email-username
# -> push.yml provisions a sandbox PingOne environment named after the branch (~3 min)

# 2. Build the change in the sandbox's DaVinci console: edit the sign-on form's
#    email label (Email -> Username). Save + publish. No Terraform here.

# 3. Export the console work as code:
source localsecrets
_env_id=$(pingcli pingone api "environments?size=100" -O json --log-level error \
  --query 'data._embedded.environments[].{n:name,i:id}' \
  | jq -r '.[] | select(.n=="rename-email-username") | .i')
sh scripts/export_pingone.sh --environment-id "${_env_id}"   # writes terraform/ping-export-module
git status                                                   # generated files changed

# Plan the sandbox against its own state: the exported console work differs
# from the last-deployed code (exit 2 = drift captured by the export).
export TF_VAR_pingone_environment_name=rename-email-username
terraform -chdir=terraform init -input=false -reconfigure \
  -backend-config="bucket=${TF_VAR_tf_state_bucket}" \
  -backend-config="region=${TF_VAR_tf_state_region}" \
  -backend-config="key=${TF_VAR_tf_state_key_prefix}/dev/rename-email-username/terraform.tfstate"
terraform -chdir=terraform plan -input=false -detailed-exitcode

# 4. Commit, push, open PR to qa: the plan job shows the diff as review artifact.
terraform fmt -recursive terraform/
git add terraform/ && git commit -m "Rename email label to Username" && git push origin rename-email-username
gh pr create --base qa --head rename-email-username --title "Feature: rename email label to Username" --fill
# merge PR -> qa deploy; then PR qa -> prod for promotion
```

Reconciliation proof (UC 3): after the promotion apply, `terraform plan` says
`No changes` — deployed resources now match code exactly.

---

## Phase 6 — Audit trail (UC 6)

```sh
sh scripts/demo/audit_report.sh --branch prod \
  --since "$(date -u -v-1H '+%Y-%m-%dT%H:%M:%SZ')" > demo-audit.md   # macOS date; ISO8601
```

Then narrate in GitHub UI:
1. **Actions** — every deploy, drift run, revert run with plan summaries.
2. **Commits/PRs** — the BAD commit, its revert, the export PR review.
3. **Tags** — `baseline-v0.3.0` marks the approved release.
4. **Artifacts** — plan output attached in run summaries.

---

## Troubleshooting quick ref

| Symptom | Fix |
|---|---|
| `pingcli not authenticated` | `pingcli pingone auth login` |
| AWS `ExpiredToken` (STS) on plan/apply | regenerate creds: `sh scripts/regen_localsecrets.sh` |
| CI: `base64: invalid input` | re-upload the secret: `gh secret set --app actions TERRAFORM_ENV_BASE64 --body "$(base64 -i localsecrets \| tr -d '\n')"` |
| Flow delete blocked (`CONSTRAINT_VIOLATION`) | pipeline pre-applies the flow-policy chain first (push.yml, local_feature_deploy.sh). Local fallback: `terraform apply -target=module.baseline.pingone_davinci_flow.irco_starter_kit -target=module.baseline.pingone_davinci_flow_deploy.irco_starter_kit -target=module.baseline.pingone_davinci_flow_enable.irco_starter_kit -target=module.baseline.pingone_davinci_application_flow_policy.pingone___sign_on_and_registration`, then full apply |
| Agreement won't delete | disable via PUT first, then DELETE (inject_drift.sh does this) |
| Export clobbers the module wrapper with var-based creds | post-export hooks restore the derived-credential wrapper; rerun `sh scripts/export_pingone.sh` |
| Promote fails `UNIQUENESS_VIOLATION` | leftover env holds the branch name: delete the orphan env + clear its state key, rerun failed jobs |
| SSH push fails (wrong account) | push over HTTPS: `git push https://github.com/samir-gandhi/pipeline-example-platform-test.git <branch>` with `gh` authed as `samir-gandhi` |
