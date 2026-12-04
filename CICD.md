# CI/CD of the GrowPath infrastructure (Terraform)

How the AWS infrastructure code in this repository is validated and applied. Infrastructure as code is the only thing this repository delivers.

Markers: **[fact]** confirmed by the files of this repository as of 2026-12-04; **[verify]** the value lives in GitHub or AWS settings and cannot be seen from the files; **[gap]** a requirement of the criterion that is not met yet (section 9).

## 1. Scope and tools

- Tool: **GitHub Actions**. One reusable workflow `.github/workflows/terraform.yml` and one thin workflow per layer: `00-org.yml`, `01-identity.yml`, `02-network.yml`, `03-prod.yml`. Helper: `.github/scripts/prepare.sh`.
- Infrastructure is split into layers with their own state in S3 (state locking): `00-org` (organization, accounts, SCPs, budgets), `01-identity` (Identity Center, GitHub OIDC provider and roles), `02-network` (VPC, Tailscale router, Route 53, ACM), `03-prod` (EKS and Karpenter prerequisites, ECR, API Gateway, CloudFront, RDS, S3, SNS/SQS, Cognito, Pod Identity roles, CI roles of other repositories). Layers are applied in order the first time and independently afterwards.
- Modules come from `terraform-aws-modules` where possible; only missing pieces are local (`infra/modules`).

## 2. Pipeline diagram

```mermaid
flowchart LR
  A["pull request touching infra/layer"] --> B["prepare.sh: backend.hcl, tfvars from secrets"]
  B --> C["OIDC sign-in, read-only role"]
  C --> D["terraform fmt -check"] --> E["init"] --> F["validate"] --> G["plan"]
  H["push to main"] --> I["prepare.sh"] --> J["OIDC sign-in, apply role, environment-gated"]
  J --> K["init"] --> L["validate"] --> M["apply"]
```

Text version:

```
pull request: prepare.sh -> OIDC (read-only role) -> fmt -check -> init -> validate -> plan
push to main: prepare.sh -> OIDC (apply role, only from a GitHub environment) -> init -> validate -> apply
```

## 3. Pipeline [fact]

A layer workflow starts only when `infra/<layer>/**` or the workflow files change (`pull_request` and `push` to `main`). It calls `terraform.yml` with the layer name, the secret prefix and the environment.

| Event | Job | Steps |
|---|---|---|
| `pull_request` | `plan` | `prepare.sh`; sign-in by OIDC into the **read-only** plan role (`ReadOnlyAccess` plus a lock on the state file); `terraform fmt -check -recursive`; `init`; `validate`; `plan -lock-timeout=5m` |
| `push` to `main` | `apply` | `prepare.sh`; sign-in into the apply role, assumable only by a job of the GitHub environment of the layer (`management`, `network`, `prod`); `init`; `validate`; `apply -auto-approve` |

- `concurrency`: one `apply` per layer at a time (never cancelled, so a state lock is not abandoned); a `plan` is cancelled by a newer run of the same ref.
- The Terraform version is pinned (1.11.4, `terraform_wrapper: false`); actions are pinned by commit SHA.
- `prepare.sh` writes `backend.hcl` and `terraform.tfvars.json` from GitHub Secrets and masks the values in the logs (`::add-mask::`); nothing sensitive is committed.
- `apply` is serialised and gated by a GitHub environment; there is no separate manual approval step in the workflow.
- Layer `03-prod` is applied in two phases because the internal load balancer is created later by the Load Balancer Controller from Kubernetes Ingresses: the API Gateway integration is created on the second apply, when a data source finds the load balancer by tag (variable `enable_api_routes`). The procedure is in `README.md`.

## 4. Roles created for other pipelines [fact]

Layer `03-prod` creates the least-privilege roles that the backend and frontend repositories use:

| Role | Trusted by | May do |
|---|---|---|
| `GitHubActionsBackendPush` | jobs of the `prod` environment of the backend repository | push and read image layers in the service ECR repositories |
| `GitHubActionsFrontendDeploy` | jobs of the `prod` environment of the frontend repository | list, read, write and delete objects in the site bucket; create CloudFront invalidations for one distribution |

Layer `01-identity` creates the GitHub OIDC provider and the plan and apply roles of this repository (the apply role is bound to the environment, the plan role to the `pull_request` subject).

## 5. Environments [fact]

| Environment | What it is |
|---|---|
| Plan (dry run) | `terraform plan` on every pull request against the real state, with a read-only role |
| Production | The AWS accounts created by `00-org`: management, network and workload-prod. There is one workload environment (prod) because the AWS budget is limited |

There is no separate Dev or Staging account.

## 6. Artifacts

| Artifact | Created by | Stored in |
|---|---|---|
| Terraform state of each layer | `apply` | S3 bucket in the management account (locking enabled) |
| The infrastructure itself | `apply` | AWS |
| The code, versioned | pull requests (squash-merge) | Git history of this repository |

## 7. Security [fact]

- No long-lived AWS keys: **OIDC** only (`aws-actions/configure-aws-credentials`). The `plan` role is read-only and trusts pull requests; the `apply` role has administrator rights but trusts only a job of the named GitHub environment on this repository.
- Secrets (state bucket, account e-mails, domain, role ARNs, repository subjects) are GitHub Secrets, masked in logs and written to local files only inside the runner.
- `permissions: contents: read` by default; `id-token: write` only on the layer jobs.
- Actions pinned by commit SHA; Terraform version pinned.
- Guardrails in code: service control policies and `prevent_destroy` on the organization resources (`00-org`).
- There is no static analysis of the Terraform code or its security (`tflint`, `checkov`, `tfsec` or similar) and no Dependabot configuration: [gap].

## 8. Mapping to the criterion

| Requirement | Where it is implemented | How to check |
|---|---|---|
| Pipeline diagram | section 2 | this file |
| Tool description | section 1 | |
| What is automated and why | section 3 | |
| List of artifacts | section 6 | state bucket, AWS console |
| Environments | section 5 | |
| CI: code checks (lint, formatting) | `terraform fmt -check -recursive`, `terraform validate` | Actions > a layer workflow > `plan` |
| CI: build | `terraform init` and `plan` (the equivalent of a build for infrastructure) | job `plan` |
| CI: tests | `validate` and the `plan` against the real state; there are no unit tests of Terraform code [gap] | job `plan` |
| CD (at least one type) | cloud: `terraform apply` into AWS on a push to `main` | job `apply` |
| Automatic triggers | `pull_request` and `push` with path filters | Actions tab |
| Dependency cache | none (provider downloads are not cached) [gap] | |
| Artifacts | state in S3; plan output in the job log | |
| Fails on errors | `fmt`, `validate`, `plan` and `apply` stop the job on a non-zero exit | a PR with unformatted code |
| Logs and reports | `plan` output (resources to add, change, destroy) in the log | a `plan` job |
| Deployment cancelled when checks fail | `apply` runs only on `push` to `main`, which is reached only through a merged pull request whose `plan` was run [verify the branch rule] | |
| Secrets outside the code | section 7 | Settings > Secrets |
| Static security analysis | **[gap]** | section 9 |
| No manual artifact upload | infrastructure changes only through the pipeline | |
| Pipeline documentation | this file, `README.md`, `CLAUDE.md` | |

Directions of the maximum covered by this repository: **Infrastructure as Code** (Terraform with CI: `plan` on a pull request, `apply` on `main`, four layers with separate state, versioned in Git, automatic creation of the environment).

## 9. Known gaps [gap]

1. **Static security analysis** (required by the minimum): no `tflint`, `checkov`, `tfsec`, CodeQL or similar. No Dependabot for the actions or the providers.
2. **No tests** beyond `fmt`, `validate` and `plan`.
3. **Branch protection and required `plan` check** on `main` [verify] in Settings > Branches; `apply` runs without a manual approval step.
4. No dependency cache and no notifications about pipeline status.
5. No separate Dev or Staging environment.

## 10. Evidence for the reviewer

| What to show | Where to find it |
|---|---|
| A `plan` on a pull request | Actions > `03-prod` (or another layer) > a run on a PR |
| A failed run | a PR with a deliberate formatting error, or an earlier red run |
| An `apply` on `main` | Actions > a layer workflow > a run on `main` > job `apply` |
| The roles it creates | `infra/03-prod/ci_roles.tf`, `infra/01-identity/github_oidc.tf` |
| Pipeline files and history | `.github/` and the commit history |
