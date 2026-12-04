# diploma-growpath-terraform

Infrastructure as code (Terraform) for the **GrowPath** diploma project, a platform for
hobby plant growing: a user buys a "pack", keeps a plant journal with photos, gets help from
an AI assistant (Amazon Bedrock), and on higher tiers can escalate to a live expert.

The repository covers the **Cloud**, **CI/CD pipeline** and **Containerization** criteria of the course.
The application code lives in separate repositories: the backend (4 FastAPI services) and the frontend (SPA).

> Status: the repository is at the design stage, the Terraform code is not written yet. The description
> below is the target architecture; details (in particular the authorization scheme at the entry point)
> are still being refined, see `CLAUDE.md`.

## Architecture in brief

- Multi-account AWS Organization, region `eu-north-1` (Stockholm).
- Accounts: `management`, `logging` (CloudTrail audit), `network`, `workload-prod`.
- Network: one VPC, private and public subnets in three AZs, a single NAT gateway
  (to save budget), private access through Tailscale.
- Platform: EKS + Karpenter, private API endpoint, images in ECR.
- Traffic entry: CloudFront → API Gateway (HTTP API) → VPC Link → internal ALB → EKS.
- Data: RDS PostgreSQL, S3, S3 Vectors (RAG), SNS+SQS, Cognito.
- AI: Amazon Bedrock (Guardrails, access through IAM only).
- Application deployment: GitOps (Argo CD).
- Observability: Grafana stack (Prometheus, Loki, Tempo) + CloudWatch for managed AWS services.
- One environment: `workload-prod`.

## Diagrams

The architecture diagrams are in a Draw.io file on Google Drive:
https://drive.google.com/file/d/1h2X2_9vnHIsQTeWAgH4zLdm0ft9QV_U8/view?usp=sharing

Open the file through https://app.diagrams.net to view it. The infrastructure part is on the
pages **Landing Zone**, **Workload Account** and **Network account**.

## Layer structure

```
infra/
  modules/              # local modules (tailscale-router, scp-policy)
  00-org/               # Organizations, OUs, accounts, SCPs, budgets
  01-identity/          # IAM Identity Center, OIDC provider and roles for GitHub Actions
  02-network/           # VPC, Tailscale, Route53, ACM, RAM
  03-workload-prod/     # EKS, RDS, S3, Cognito, API Gateway, CloudFront, Bedrock, etc.
.github/workflows/      # one workflow per layer
```

Ready-made `terraform-aws-modules` are used where possible; only what they lack is written locally.

## Order of the first apply

The layers have independent state, but on the first deployment they are applied strictly in order.

1. **Manually, before Terraform:** create the S3 bucket for remote state in the management account and
   enable IAM Identity Center (one click in the console).
2. `00-org`: organization, OUs, accounts, SCPs, budgets.
3. `01-identity`: permission sets and OIDC access for GitHub Actions (no long-lived keys).
4. `02-network`: VPC, Tailscale router, DNS, certificates, subnet sharing.
5. `03-workload-prod`: **in two passes** because of the private ALB:
   1. apply: EKS, VPC Link and the rest, without the API Gateway integration;
   2. GitOps deploys the applications and the Ingress, the AWS Load Balancer Controller creates the ALB;
   3. second apply: Terraform finds the ALB through a data source and creates the integration.

## What is created

| Layer | Main resources |
|---|---|
| `00-org` | Organization, OUs (Security, Infrastructure, Workloads), accounts, SCPs, AWS Budgets |
| `01-identity` | Identity Center (Administrator and ReadOnly roles), GitHub OIDC provider, CI roles |
| `02-network` | VPC, subnets, NAT, Tailscale subnet router, Route53, ACM, RAM |
| `03-workload-prod` | ECR, EKS + Karpenter, API Gateway + VPC Link, CloudFront, RDS, S3, S3 Vectors, SNS/SQS, Cognito, Bedrock Guardrails, Secrets Manager, GuardDuty, CloudWatch |

## CI

Each layer has its own GitHub Actions workflow that runs on changes in `infra/<layer>/**`:

- authentication to AWS through OIDC (`id-token: write`), no static keys;
- on a pull request: `terraform init` → `validate` → `plan`;
- on a push to `main`: `terraform apply`.

The private EKS endpoint is not reachable from public runners, so only Terraform runs from CI;
applications are delivered to the cluster through GitOps.

## Limits and security

- The AWS budget is limited (~$200 for 3 months), some layers may be brought up only for the demo.
- The repository contains no secrets or keys; domains and e-mails in examples are placeholders.
- Changes to IAM, networking and encryption need a separate review.

## Related repositories

- Backend: `diploma-growpath-backend`
- Frontend: `diploma-growpath-frontend`
