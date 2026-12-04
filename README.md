# diploma-growpath-terraform

Infrastructure as code (Terraform) for the **GrowPath** diploma project, a platform for
hobby plant growing: a user buys a "pack", keeps a plant journal with photos, gets help from
an AI assistant (Amazon Bedrock), and on higher tiers can escalate to a live expert.

The repository covers the **Cloud**, **CI/CD pipeline** and **Containerization** criteria of the course.
The application code lives in separate repositories: the backend (4 FastAPI services), the frontend (SPA)
and the GitOps repository (Argo CD, Helm values).

## Status

All layers below are applied. The part of the platform that is billed by the hour (EKS with its nodes,
Karpenter, the NAT gateway and the databases) is **switched off** by default (`enable_platform = false` in
`infra/03-prod`) and is brought up only for work sessions and the demo. S3, ECR, CloudFront, API Gateway,
Cognito, Secrets Manager, SNS/SQS and the Bedrock knowledge base stay in place because they cost almost nothing at rest.

## Architecture in brief

- Multi-account AWS Organization, region `eu-north-1` (Stockholm). A service control policy denies every other
  region except `us-east-1` and `us-west-2` for global services.
- Accounts: `management`, `logging` (Security OU), `network` (Infrastructure OU), `prod` (Workloads OU).
- Network: the prod VPC (`10.0.0.0/16`) has private and public subnets and a NAT gateway only while the platform
  is on. The network account has a small VPC (`10.255.0.0/24`) with a Tailscale subnet router and the public Route 53
  zone; the two VPCs are peered. Private resources are reached through Tailscale.
- Platform: EKS with Pod Identity (no IRSA) and Karpenter, private API endpoint, images in ECR.
- Traffic entry: CloudFront → API Gateway (REST API with a Cognito authorizer that maps the user groups to a
  header) → VPC Link → internal ALB created by the AWS Load Balancer Controller → EKS.
- Data: RDS PostgreSQL (one database per service), S3 (site, media, photos, knowledge base documents),
  S3 Vectors, SNS+SQS (one topic per publisher, one queue with a DLQ per subscriber), Cognito, Secrets Manager.
- AI: Amazon Bedrock. Chat and diagnosis use Amazon Nova 2 Lite through the EU inference profile; retrieval uses a
  Bedrock knowledge base on S3 Vectors with Titan Text Embeddings v2. Access is through IAM only.
- Application deployment: GitOps with Argo CD (separate repository).
- One environment: `prod`.

Not created yet: GuardDuty, Bedrock Guardrails and the monitoring stack.

## Diagrams

The architecture diagrams are in a Draw.io file on Google Drive:
https://drive.google.com/file/d/1h2X2_9vnHIsQTeWAgH4zLdm0ft9QV_U8/view?usp=sharing

Open the file through https://app.diagrams.net to view it. The infrastructure part is on the
pages **Landing Zone**, **Workload Account** and **Network account**.

## Layer structure

```
infra/
  modules/github-ci-access/  # CI roles of this repository for member accounts
  00-org/                    # Organizations, OUs, accounts, SCPs, budgets, RAM
  01-identity/               # IAM Identity Center, experts group, GitHub OIDC provider and roles
  01b-member-access/         # CI roles in the network and prod accounts, state bucket access
  02-network/                # VPC, Tailscale router, Route 53, network reader and DNS writer roles
  03-prod/                   # prod VPC, EKS, RDS, S3, ECR, Cognito, API Gateway, CloudFront, Bedrock knowledge base
.github/workflows/           # one workflow per layer plus the reusable terraform.yml
```

Ready-made `terraform-aws-modules` are used where possible; only what they lack is written locally.

## Order of the first apply

The layers have independent state, but on the first deployment they are applied in order.

1. **Manually, before Terraform:** create the S3 bucket for remote state in the management account and
   enable IAM Identity Center (one click in the console).
2. `00-org`: organization, OUs, accounts, SCPs, budgets.
3. `01-identity`: permission sets and OIDC access for GitHub Actions (no long-lived keys).
4. `01b-member-access`: CI roles in the member accounts. It has no workflow and is applied by hand.
5. `02-network`: VPC, Tailscale router, DNS zone, cross-account roles.
6. `03-prod`, in two passes because of the private ALB:
   1. apply with `enable_platform = true` and `enable_api_routes = false`;
   2. GitOps deploys the applications and the Ingress, the AWS Load Balancer Controller creates the ALB;
   3. second apply with `enable_api_routes = true`: Terraform finds the ALB through a data source and creates the
      API Gateway integration.

## Switching the platform

`enable_platform` in `infra/03-prod` controls EKS, Karpenter, the NAT gateway, the database and the API routes.

- **Off:** the API Gateway answers with a mock, the site and media stay available, and nothing is billed by the hour.
  Destroying the database deletes its data, so take a snapshot first if the data matters.
- **On again:** set `enable_platform = true`, increase `database_generation` (a new value is what writes the new
  passwords and address to the secrets) and keep `enable_api_routes = false` until the ALB exists. Then bootstrap
  Argo CD from the GitOps repository and load the seed data and the knowledge base.
- The Tailscale router in the network account is not part of the switch; start it before working with the cluster.

## CI

Each layer except `01b-member-access` has its own GitHub Actions workflow that runs on changes in `infra/<layer>/**`:

- authentication to AWS through OIDC, no static keys;
- on a pull request: `fmt -check`, `init`, `validate`, `plan` with a read-only role;
- on a push to `main`: `apply` with a role that only a job of the layer's GitHub environment can assume.

The private EKS endpoint is not reachable from public runners, so only Terraform runs from CI;
applications are delivered to the cluster through GitOps. Details are in [CICD.md](CICD.md).

## Limits and security

- The AWS budget is limited (about $200 for 3 months), which is why the platform can be switched off.
- The repository contains no secrets or keys; domains and e-mails in examples are placeholders.
- Changes to IAM, networking and encryption need a separate review.

## Related repositories

- Backend: `diploma-growpath-backend`
- Frontend: `diploma-growpath-frontend`
- GitOps: `diploma-growpath-argocd`
