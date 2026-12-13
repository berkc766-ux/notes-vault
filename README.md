# Notes Vault — Multi-cloud Term Project

Students sign in with their Microsoft account (Entra ID), upload course notes (PDF, images, any file), and list, download or delete their own notes. Every upload triggers a serverless function that records the file's details in the database.

- **Demo video:** https://youtu.be/BTJMFGGokC0
- **Live app (during the demo):** https://purple-meadow-0cb6eef0f.3.azurestaticapps.net. All cloud resources were removed with `terraform destroy` after the recording to keep costs at zero, so this link no longer works; the video shows the app running.

## Architecture

```mermaid
flowchart LR
  user([Student's browser])

  subgraph MS[Microsoft Entra ID]
    entra[App registration<br/>Notes Vault]
  end

  subgraph AZ[Azure]
    swa[Static Web Apps<br/>front end]
    api[Container Apps<br/>Node.js API]
    kv[(Key Vault<br/>AWS credentials)]
    acr[(Container Registry)]
  end

  subgraph AWS[AWS · eu-north-1]
    s3[(S3 private bucket<br/>uploads/)]
    lambda[Lambda<br/>process-upload]
    ddb[(DynamoDB<br/>notes table)]
  end

  ga[Google Analytics 4]

  user -- 1. sign in --> entra
  user -- 2. HTML/JS --> swa
  user -- 3. API call + access token --> api
  api -- validates token --> entra
  api -- managed identity --> kv
  acr -- image --> api
  api -- 4. note record + presigned URL --> ddb
  api -- presigned URL --> s3
  user -- 5. PUT file with presigned URL --> s3
  s3 -- 6. ObjectCreated event --> lambda
  lambda -- 7. status = processed --> ddb
  user -- custom event upload_note --> ga
```

**Flow of an upload**

1. The browser signs the user in with MSAL.js against Entra ID and gets an access token for the scope `api://<client-id>/access_as_user`.
2. The front end calls `POST /api/notes` on the Azure API with the token.
3. The API checks the token's signature (Entra JWKS), issuer, audience and scope. It writes a `pending` note to DynamoDB and returns a 5-minute presigned S3 URL.
4. The browser uploads the file straight to the private S3 bucket with that URL. No file passes through Azure.
5. S3 raises an `ObjectCreated` event that triggers the Lambda. The Lambda reads the object's size and type and marks the note `processed` in DynamoDB.
6. The browser sends the GA4 custom event `upload_note` and refreshes the list.

## Which component runs where, and why

| Component | Cloud | Service | Why here |
|---|---|---|---|
| Web interface | Azure | Static Web Apps (Free) | Free static hosting with HTTPS and a global CDN |
| Backend API | Azure | Container Apps (Consumption, scales to 0) | Sits next to Entra ID and Key Vault, and its managed identity reads secrets without passwords |
| Secrets | Azure | Key Vault | Holds the AWS access key the API uses; the API reads it through a Key Vault reference with its managed identity |
| Container images | Azure | Container Registry (Basic) | Private registry; the app pulls with its managed identity (AcrPull) |
| Object storage | AWS | S3 (private, all public access blocked, SSE) | Presigned URLs let the browser upload and download directly and safely |
| Event function | AWS | Lambda (Python 3.13), triggered by S3 `ObjectCreated` | Event-driven processing next to the data, free tier |
| Database | AWS | DynamoDB (on-demand) | Serverless key-value store (`userId` + `noteId`), scales to zero |
| Authentication | Microsoft | Entra ID app registration | Required by the assignment; the API validates the token itself |
| Analytics | Google | GA4 with the custom event `upload_note` (also `login`, `download_note`) | Required by the assignment |
| IaC | both | Terraform, one stack per cloud, remote state in S3 | `infra/aws`, `infra/azure` |
| CI/CD | GitHub | GitHub Actions with OIDC to AWS and Azure | `.github/workflows/` |

**How the two clouds talk:** the Azure API calls DynamoDB and creates S3 presigned URLs with an AWS IAM user that may only touch this bucket's `uploads/` prefix and this one table. Its access key is created by the AWS stack, written into Azure Key Vault by the Azure stack (through `terraform_remote_state`), and given to the container as a Key Vault secret reference. It never appears in code, in the repository or in plain app settings.

## Repository layout

```
api/                  Node.js API (container), validates Entra tokens, talks to AWS
lambda/               Python Lambda triggered by S3 uploads
web/                  Static front end (MSAL.js, GA4); config.js is generated at deploy time
infra/aws/            Terraform: S3, DynamoDB, Lambda, IAM, GitHub OIDC role
infra/azure/          Terraform: Static Web App, Container Apps, ACR, Key Vault, Entra app registrations, GitHub OIDC identity
.github/workflows/    pr.yml (checks + terraform plan), deploy.yml (apply + deploy on merge to main)
```

## CI/CD

| Workflow | Trigger | What it does |
|---|---|---|
| `pr.yml` | pull request to `main` | `npm ci` + syntax checks for the API, Python compile check for the Lambda, `terraform fmt -check`, then `terraform validate` and `terraform plan` for both clouds |
| `deploy.yml` | push/merge to `main` | `terraform apply` for AWS, then Azure; builds the API image with `az acr build` and rolls it out to Container Apps; writes `web/config.js` from Terraform outputs and deploys the front end to Static Web Apps |

Cloud access uses **OIDC only**: GitHub's token is exchanged for an AWS role (`notes-vault-github-actions`) and for an Entra service principal (`notes-vault-github-actions`, with federated credentials for `main` and `pull_request`). The repository stores only non-secret IDs as Actions **variables**: `AWS_ROLE_ARN`, `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `GA_MEASUREMENT_ID`. The Static Web Apps deploy token is fetched during the run and masked; it is never stored.

## How to deploy from scratch

Prerequisites: Terraform ≥ 1.10, AWS CLI, Azure CLI, Node.js 22, an AWS account, an Azure subscription and a GA4 property.

```bash
# 0. Sign in
aws configure              # region eu-north-1
az login

# 1. Remote state bucket (one-off, by hand: see below)
aws s3api create-bucket --bucket notes-vault-tfstate-<account-id> --region eu-north-1 \
  --create-bucket-configuration LocationConstraint=eu-north-1
aws s3api put-bucket-versioning --bucket notes-vault-tfstate-<account-id> --versioning-configuration Status=Enabled

# 2. AWS stack
cd infra/aws && terraform init && terraform apply

# 3. Azure stack (reads the AWS outputs)
cd ../azure && terraform init && terraform apply

# 4. Set the GitHub Actions variables from the outputs, then push to main: deploy.yml builds and ships the API and the front end.
```

To remove everything: `terraform destroy` in `infra/azure`, then in `infra/aws`.

## Manually created resources (not in Terraform)

| Resource | Why by hand |
|---|---|
| S3 bucket `notes-vault-tfstate-387483252121` (eu-north-1, private, versioned) for Terraform remote state | It has to exist before Terraform can keep its state in it (bootstrap) |
| IAM user `terraform-admin` for local Terraform runs | Needed to run Terraform the very first time, before the OIDC role exists |
| GA4 property and web data stream | GA4 has no official Terraform provider |
| Budget alerts (USD 5) on AWS and Azure | Billing settings; also required before building anything |
| GitHub Actions variables | Values come from the first Terraform run |

## Problems hit and decisions

- **AWS region:** this new AWS account (free plan, "new AWS experience") only lets you create resources in its home region, **eu-north-1**; every other region returns `explicit deny in a service control policy`. The whole AWS stack runs there.
- **Azure region:** West Europe answered *"The selected region is currently not accepting new customers"*. The API, Key Vault and registry run in **Sweden Central** (next to AWS eu-north-1). Static Web Apps runs in **East US 2**, since it only offers a few regions; its content comes from a global CDN anyway.
- **Function App → Container Apps:** the first design used an Azure Function App, but the new pay-as-you-go subscription is *"not allowed to create or update the serverfarm"* (App Service plans). The API was therefore packaged as a small container and runs on Azure Container Apps (Consumption, scales to zero), which keeps the same serverless model.

## Cost

| Item | Expected monthly cost |
|---|---|
| Azure Static Web Apps (Free) | $0 |
| Azure Container Apps (Consumption, free monthly grant, scales to 0) | $0 |
| Azure Container Registry (Basic) | ~$0.17/day (~$5/month if left running; destroyed after the demo) |
| Azure Key Vault (a few hundred operations) | < $0.01 |
| AWS S3, DynamoDB on-demand, Lambda | $0 (free tier) |
| Entra ID, GA4, GitHub Actions | $0 |
| **Total for the project** | **well under $1** (limit: $30) |

**Actual cost** (checked on 2026-12-13, after the demo):

- AWS Cost Explorer, December 2026: **$0.00** (everything stayed in the free tier).
- Azure Cost Management, December 2026: **under $1** (Container Registry Basic for about one day; everything else free).

Budget alerts of $5 are set on both accounts. All resources were destroyed after the recording (`terraform destroy` on the Azure stack, then the AWS stack).

## Contributions

| Member | Contribution |
|---|---|
| Berkay Barış Çalışkan | Everything: architecture, Terraform for AWS and Azure, the API, the Lambda function, the front end, the GitHub Actions pipelines, the README and the demo video. |
