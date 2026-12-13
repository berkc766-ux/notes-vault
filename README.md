# Notes Vault — Multi-cloud Term Project

**Notes Vault** is a small web app where students sign in with their Microsoft account and keep their course notes in one place. A signed-in student can upload a file (PDF, image, any type), see the list of their own notes, download a note and delete it. Every upload fires an event-driven serverless function that inspects the file and records its details in the database.

The app is split across **two clouds that talk to each other on every request**: the website, the API and the secrets live on **Azure**; the files, the database and the event-driven function live on **AWS**. Sign-in uses **Microsoft Entra ID**, analytics uses **Google Analytics 4**, every cloud resource is created with **Terraform** and the whole thing is deployed by **GitHub Actions** using **OIDC** (no cloud keys in GitHub).

| | |
|---|---|
| **Demo video** | https://youtu.be/BTJMFGGokC0 |
| **Live app (during the demo)** | https://purple-meadow-0cb6eef0f.3.azurestaticapps.net (taken down after the recording; see [Teardown](#teardown)) |
| **Clouds** | Azure (Sweden Central + East US 2) and AWS (eu-north-1, Stockholm) |
| **Author** | Berkay Barış Çalışkan |

## Contents

1. [Requirements checklist](#requirements-checklist)
2. [Architecture](#architecture)
3. [Which component runs where, and why](#which-component-runs-where-and-why)
4. [How the two clouds talk to each other](#how-the-two-clouds-talk-to-each-other)
5. [Security](#security)
6. [API reference](#api-reference)
7. [Data model](#data-model)
8. [Infrastructure as code](#infrastructure-as-code)
9. [CI/CD](#cicd)
10. [How to deploy from scratch](#how-to-deploy-from-scratch)
11. [Manually created resources](#manually-created-resources-not-in-terraform)
12. [Problems hit and decisions](#problems-hit-and-decisions)
13. [Testing and verification](#testing-and-verification)
14. [Cost](#cost)
15. [Teardown](#teardown)
16. [Limitations and future improvements](#limitations-and-future-improvements)
17. [Contributions](#contributions)

---

## Requirements checklist

| Requirement | How it is met | Where |
|---|---|---|
| **Multi-cloud** (≥ 2 providers, each hosting a real component, talking to each other) | Azure hosts the front end, the API, Key Vault and the container registry. AWS hosts S3, DynamoDB and Lambda. The Azure API reads and writes DynamoDB and issues S3 presigned URLs on every request. | `infra/azure`, `infra/aws` |
| **Web interface** | Static HTML/CSS/JS site on Azure Static Web Apps | `web/` |
| **Backend API** | Node.js 22 HTTP API in a container on Azure Container Apps | `api/` |
| **Database** | Amazon DynamoDB table `notes-vault-notes` (on-demand) | `infra/aws/main.tf` |
| **Serverless function triggered by an event** | AWS Lambda `notes-vault-process-upload`, triggered by S3 `ObjectCreated` events on the `uploads/` prefix (not HTTP) | `lambda/process_upload.py`, `infra/aws/main.tf` |
| **Private object storage** | S3 bucket with all public access blocked, owner-enforced object ownership and server-side encryption; files are reached only through 5-minute presigned URLs | `infra/aws/main.tf` |
| **Secrets in a vault** | The only runtime secret (the AWS key the Azure API uses) lives in Azure Key Vault and reaches the container as a Key Vault reference through a managed identity | `infra/azure/main.tf` |
| **Microsoft Entra ID sign-in, token validated by the backend** | MSAL.js sign-in in the browser; the API verifies signature (JWKS), issuer, audience, expiry and scope of every access token | `web/app.js`, `api/src/auth.js`, `infra/azure/entra.tf` |
| **GA4 with a custom event** | gtag on the front end, custom event `upload_note` (with `file_type` and `file_size_kb`), plus `login` and `download_note` | `web/app.js` |
| **Terraform for everything, remote state** | One stack per cloud, both with state in S3 (with lock file). The few manual items are listed with reasons below. | `infra/` |
| **GitHub Actions: checks + plan on PRs, deploy on merge, OIDC** | `pr.yml` and `deploy.yml`; AWS and Azure logins through OIDC only | `.github/workflows/` |
| **Budget < $30, budget alert, destroy after the demo** | Actual cost ≈ $0; $5 budget alerts on both accounts; everything destroyed after the recording | [Cost](#cost), [Teardown](#teardown) |

---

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

### Flow of an upload, step by step

1. **Sign-in.** The browser signs the user in with MSAL.js (redirect flow) against the Entra ID tenant and gets an access token for the scope `api://<client-id>/access_as_user`. GA4 receives a `login` event.
2. **Create the note.** The front end calls `POST /api/notes` on the Azure API with `{ title, fileName, contentType }` and the token in the `Authorization: Bearer` header.
3. **Validate and record.** The API validates the token, takes the user's object ID (`oid`) as the user ID, writes a note with `status = "pending"` to DynamoDB and returns a presigned S3 `PUT` URL that is valid for 5 minutes.
4. **Upload straight to S3.** The browser uploads the file directly to the private S3 bucket with that URL. The file never passes through Azure, so the API stays small and cheap.
5. **Event-driven processing.** S3 raises an `ObjectCreated` event for the key `uploads/<userId>/<noteId>/<fileName>`, which triggers the Lambda. The Lambda reads the object's metadata (size, content type) and updates the note to `status = "processed"` with `sizeBytes` and `processedAt`.
6. **Analytics and refresh.** The browser sends the GA4 custom event `upload_note` and refreshes the list. While any note is still `pending`, the list polls every 3 seconds until the Lambda has marked it `processed`.

**Download:** `GET /api/notes/{id}/download` returns a 5-minute presigned `GET` URL (served as an attachment); GA4 receives `download_note`.
**Delete:** `DELETE /api/notes/{id}` removes the S3 object and the DynamoDB item.

---

## Which component runs where, and why

| Component | Cloud | Service | Why here |
|---|---|---|---|
| Web interface | Azure | Static Web Apps (Free) | Free static hosting with HTTPS and a global CDN; no build step needed |
| Backend API | Azure | Container Apps (Consumption, 0–1 replicas, 0.25 vCPU / 0.5 GiB) | Sits next to Entra ID and Key Vault; its managed identity reads secrets and pulls images without passwords; scales to zero when idle |
| Container images | Azure | Container Registry (Basic, admin user disabled) | Private registry; the app pulls with its managed identity (`AcrPull`), CI pushes with its service principal (`AcrPush`) |
| Secrets | Azure | Key Vault (access policies) | Holds the AWS access key the API uses; the API identity has `Get` only |
| Object storage | AWS | S3 (private, public access blocked, SSE-S3) | Presigned URLs let the browser upload and download directly and safely; the S3 event drives the Lambda |
| Event function | AWS | Lambda (Python 3.13, 128 MB, 10 s timeout) | Event-driven processing right next to the data; free tier |
| Database | AWS | DynamoDB (on-demand) | Serverless key-value store keyed by `userId` + `noteId`, scales to zero, free tier |
| Authentication | Microsoft | Entra ID app registration (single tenant, v2 tokens) | Required by the assignment; the API validates the token itself |
| Analytics | Google | GA4 | Required by the assignment |
| Infrastructure as code | both | Terraform, one stack per cloud, remote state in S3 | `infra/aws`, `infra/azure` |
| CI/CD | GitHub | GitHub Actions with OIDC to AWS and Azure | `.github/workflows/` |

**Why this split?** Identity, the user-facing API and secret handling sit on Azure because Entra ID, Key Vault and managed identities fit together without any passwords. Storage and event processing sit on AWS because S3 events trigger Lambda natively, and S3, Lambda and DynamoDB all stay inside the AWS free tier. Each cloud therefore does what it is best at, and every request crosses between them.

---

## How the two clouds talk to each other

The Azure API calls DynamoDB and signs S3 URLs with a dedicated **AWS IAM user, `notes-vault-azure-api`**, which follows least privilege:

- `s3:PutObject`, `s3:GetObject`, `s3:DeleteObject` only on `notes-vault-uploads-<account>/uploads/*`
- `dynamodb:PutItem`, `GetItem`, `Query`, `DeleteItem` only on the `notes-vault-notes` table

How its key travels, without ever being written down by a person:

1. The **AWS stack** creates the IAM user and its access key and exposes them as *sensitive* Terraform outputs.
2. The **Azure stack** reads those outputs with `terraform_remote_state` and stores them as two **Key Vault secrets**: `aws-access-key-id` and `aws-secret-access-key`.
3. The **Container App** declares both as **Key Vault secret references**, resolved with its user-assigned managed identity (`id-notes-vault-api`), and maps them to the `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` environment variables.

The key never appears in code, in the repository, in GitHub or in plain app settings.

---

## Security

**Authentication (Entra ID)**
- The front end uses MSAL.js with the redirect flow and keeps tokens in `sessionStorage`.
- The app registration is single tenant (`AzureADMyOrg`), issues v2 access tokens and exposes one delegated scope, `access_as_user`, under `api://<client-id>`.
- The API (`api/src/auth.js`) validates every token with `jose`:
  - **signature** against the tenant's JWKS (`https://login.microsoftonline.com/<tenant>/discovery/v2.0/keys`)
  - **issuer** `https://login.microsoftonline.com/<tenant>/v2.0`
  - **audience** = the app's client ID
  - **expiry**
  - **scope** contains `access_as_user`
- Any failure returns `401`. The user ID is the token's `oid` claim, never a value the client sends.

**Authorisation**
- Every DynamoDB access uses the caller's `userId` as the partition key, so a user can only list, download or delete their own notes; another user's note ID simply returns `404`.

**Storage**
- S3 Block Public Access is fully on, object ownership is `BucketOwnerEnforced` (ACLs disabled), objects are encrypted with AES-256.
- Presigned URLs expire after **5 minutes**. Opening an object's plain URL returns `AccessDenied` (shown in the demo).
- File names are sanitised and titles are length-limited before anything is stored.

**Secrets**
- The only runtime secret is in Key Vault (see above). Nothing secret is committed: `.gitignore` excludes state files, `*.tfvars`, `.env*`, keys and the generated `web/config.js`.
- The CI deploy token for Static Web Apps is fetched during the run and masked; it is never stored.

**CI/CD access**
- GitHub Actions has **no stored cloud credentials**. It exchanges its OIDC token for an AWS role and an Entra service principal whose trust is restricted to this repository's `main` branch and its pull requests.

---

## API reference

Base URL: `https://<container-app>.azurecontainerapps.io/api`. Every endpoint except `/health` needs `Authorization: Bearer <access token>`.

| Method | Path | Body | Response |
|---|---|---|---|
| `GET` | `/api/health` | — | `200 {"ok": true}` |
| `GET` | `/api/notes` | — | `200 [ { noteId, title, fileName, contentType, status, sizeBytes, createdAt, processedAt } ]`, newest first |
| `POST` | `/api/notes` | `{ "title", "fileName", "contentType" }` | `201 { noteId, uploadUrl }` (presigned `PUT`, 5 min); `400` if the title is empty |
| `GET` | `/api/notes/{id}/download` | — | `200 { url }` (presigned `GET`, 5 min, attachment) |
| `DELETE` | `/api/notes/{id}` | — | `204`; deletes the S3 object and the item |

Errors: `401 unauthorized` (missing or invalid token), `404 not_found`, `405 method_not_allowed`, `500 internal_error`. CORS allows the Static Web Apps origin and `http://localhost:5173` for local development.

---

## Data model

**DynamoDB table `notes-vault-notes`** (on-demand)

| Attribute | Type | Set by | Notes |
|---|---|---|---|
| `userId` | String (partition key) | API | Entra `oid` of the owner |
| `noteId` | String (sort key) | API | Random UUID |
| `title` | String | API | From the user |
| `fileName` | String | API, Lambda | Sanitised file name |
| `contentType` | String | API, Lambda | MIME type |
| `s3Key` | String | API | `uploads/<userId>/<noteId>/<fileName>`; never returned to the browser |
| `status` | String | API → Lambda | `pending` → `processed` |
| `sizeBytes` | Number | Lambda | From the S3 object |
| `createdAt` | String (ISO 8601) | API | |
| `processedAt` | String (ISO 8601) | Lambda | |

**S3 bucket `notes-vault-uploads-<account>`**: objects under `uploads/<userId>/<noteId>/<fileName>`. Only this prefix triggers the Lambda.

---

## Infrastructure as code

Two independent Terraform stacks, one per cloud, both keeping their state in the S3 bucket `notes-vault-tfstate-<account>` (eu-north-1, versioned) with S3-native locking (`use_lockfile = true`):

| Stack | State key | Providers |
|---|---|---|
| `infra/aws` | `aws/terraform.tfstate` | `hashicorp/aws ~> 6.0`, `archive` |
| `infra/azure` | `azure/terraform.tfstate` | `azurerm ~> 4.0`, `azuread ~> 3.0`, `random` |

**What each stack creates**

| `infra/aws` (18 resources) | `infra/azure` |
|---|---|
| S3 bucket + public access block, ownership controls, encryption, CORS | Resource group `rg-notes-vault` |
| DynamoDB table `notes-vault-notes` | Static Web App `swa-notes-vault` (Free) |
| Lambda `notes-vault-process-upload` (zipped from `lambda/` with `archive_file`), its log group (7-day retention), the S3 → Lambda permission and bucket notification | User-assigned identity `id-notes-vault-api` |
| IAM role for the Lambda (logs, `s3:GetObject` on `uploads/*`, `dynamodb:UpdateItem`) | Key Vault with access policies, and the two AWS secrets |
| IAM user `notes-vault-azure-api` + access key (least privilege, see above) | Container Registry (Basic) with `AcrPull` / `AcrPush` role assignments |
| GitHub OIDC identity provider and role `notes-vault-github-actions` | Container Apps environment and the Container App `ca-notes-vault-api` |
| | Entra app registration *Notes Vault* (SPA redirect URIs, API scope), its service principal |
| | Entra app *notes-vault-github-actions* with federated credentials for `main` and `pull_request`, Contributor on the subscription |

**Cross-stack wiring:** the Azure stack reads the AWS outputs (bucket, table, region, the API's key) with `terraform_remote_state`, so the two stacks are applied in order: AWS first, then Azure.

**Drift handling:** a few fields that Azure manages on its own (the Static Web App's repository link, the Container Apps workload profile, the CI app's owners, the running image tag that CI updates) are listed in `lifecycle.ignore_changes`, so `terraform plan` on a pull request reports **"No changes"** when nothing real changed.

---

## CI/CD

| Workflow | Trigger | Jobs and steps |
|---|---|---|
| `pr.yml` | pull request to `main` | **checks:** `npm ci` + syntax check of the API, `python -m py_compile` of the Lambda, `terraform fmt -check -recursive`. **plan:** OIDC login to AWS and Azure, `terraform init`, `validate` and `plan` for both stacks. |
| `deploy.yml` | push / merge to `main` (and manual run) | OIDC login → `terraform apply` AWS → `terraform apply` Azure → `az acr build` the API image tagged with the commit SHA → `az containerapp update` to roll it out → generate `web/config.js` from Terraform outputs → fetch the Static Web Apps token (masked) → deploy the front end. Runs one at a time (`concurrency: deploy`). |

**OIDC only.** GitHub's OIDC token is exchanged for:
- the AWS role `notes-vault-github-actions` (trust: audience `sts.amazonaws.com`, subject limited to this repository), and
- the Entra service principal `notes-vault-github-actions` (federated credentials for `ref:refs/heads/main` and `pull_request`).

The repository stores only non-secret IDs as Actions **variables**: `AWS_ROLE_ARN`, `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, `GA_MEASUREMENT_ID`. The Actions **secrets** list is empty.

In the demo video, pull request #1 shows the green **checks** and **plan** jobs, is merged on camera, and the merge starts the **Deploy** workflow.

---

## How to deploy from scratch

**Prerequisites:** Terraform ≥ 1.10, AWS CLI v2, Azure CLI, Node.js 22, an AWS account, an Azure subscription, a GA4 property and a GitHub repository.

```bash
# 0. Sign in
aws configure                      # region: eu-north-1
az login --tenant <tenant-id>

# 1. Remote state bucket (one-off, by hand; see "Manually created resources")
aws s3api create-bucket --bucket notes-vault-tfstate-<account-id> --region eu-north-1 \
  --create-bucket-configuration LocationConstraint=eu-north-1
aws s3api put-bucket-versioning --bucket notes-vault-tfstate-<account-id> \
  --versioning-configuration Status=Enabled

# 2. AWS stack
cd infra/aws
terraform init
terraform apply

# 3. Azure stack (reads the AWS outputs)
cd ../azure
terraform init
terraform apply -var "subscription_id=<subscription-id>"

# 4. GitHub Actions variables, from the Terraform outputs
gh variable set AWS_ROLE_ARN          --body "$(terraform -chdir=../aws output -raw github_actions_role_arn)"
gh variable set AZURE_CLIENT_ID       --body "$(terraform output -raw ci_client_id)"
gh variable set AZURE_TENANT_ID       --body "$(terraform output -raw tenant_id)"
gh variable set AZURE_SUBSCRIPTION_ID --body "<subscription-id>"
gh variable set GA_MEASUREMENT_ID     --body "G-XXXXXXXXXX"

# 5. Push to main: deploy.yml builds the API image, rolls it out and publishes the front end.
```

**Run the front end locally:** copy `web/config.example.js` to `web/config.js`, fill in the tenant ID, client ID, API base URL and GA4 ID, then serve `web/` on port 5173 (for example `npx serve web -l 5173`). `http://localhost:5173` is already a registered redirect URI and an allowed CORS origin.

---

## Manually created resources (not in Terraform)

| Resource | Why by hand |
|---|---|
| S3 bucket `notes-vault-tfstate-387483252121` for Terraform remote state | It must exist before Terraform can store state in it (bootstrap problem) |
| IAM user `terraform-admin` for the first local Terraform runs | Needed to run Terraform once, before the GitHub OIDC role exists |
| GA4 property and web data stream | There is no official Terraform provider for GA4 |
| Budget alerts ($5) on AWS and Azure | Account billing settings, set up before building anything |
| GitHub Actions variables | Their values come from the first Terraform run |

---

## Problems hit and decisions

- **AWS region locked to eu-north-1.** This new AWS account (free plan, "new AWS experience") may only create resources in its home region. Every other region answered `explicit deny in a service control policy`, so the whole AWS stack, including the state bucket, runs in **eu-north-1 (Stockholm)**.
- **Azure West Europe closed.** West Europe answered *"The selected region is currently not accepting new customers"*. The API, Key Vault and registry therefore run in **Sweden Central**, next to AWS Stockholm for low latency. Static Web Apps runs in **East US 2** because it is offered in only a few regions; its content is served from a global CDN anyway.
- **Function App → Container Apps.** The first design ran the API as an Azure Function App, but the new pay-as-you-go subscription was *"not allowed to create or update the serverfarm"* (App Service plans). The API was rewritten as a small dependency-light Node.js server, packaged as a container and moved to **Azure Container Apps** (Consumption, scales to zero), which keeps the same serverless cost model.
- **One Container Apps environment per region.** The subscription allows only one environment per region, and a test environment already existed, so it was **imported into Terraform** (`terraform import`) instead of creating a second one.
- **GitHub's new OIDC subject format.** The first deploy failed with `Not authorized to perform sts:AssumeRoleWithWebIdentity`. CloudTrail showed that GitHub now sends an ID-based subject (`repo:<owner>@<id>/<repo>@<id>:ref:...`). Both the AWS trust policy and the Entra federated credentials accept this format now.
- **Clean plans on pull requests.** Fields that Azure changes on its own showed up as drift in `terraform plan`; they were added to `ignore_changes` so a PR plan shows "No changes".

---

## Testing and verification

| Check | Result |
|---|---|
| `GET /api/health` | `200 {"ok": true}` |
| `GET /api/notes` without a token | `401` |
| CORS preflight from the Static Web Apps origin | `204` with the right headers |
| Upload to `uploads/<user>/<note>/<file>` from the CLI | Lambda ran and set `status = processed` in about 6 seconds |
| End-to-end in the browser (sign-in → upload → processed → download → delete) | Works; shown in the demo video |
| Plain S3 object URL in a private window | `AccessDenied` |
| GA4 real-time report | `upload_note`, `login`, `download_note` visible |
| `pr.yml` on pull request #1 | checks ✅, plan ✅ ("No changes" on both clouds) |
| `deploy.yml` after merging #1 | all steps ✅ |

---

## Cost

**Estimate**

| Item | Expected cost |
|---|---|
| Azure Static Web Apps (Free) | $0 |
| Azure Container Apps (Consumption; free monthly grant; scales to 0) | $0 |
| Azure Container Registry (Basic) | ~$0.17 per day (~$5/month if left running; destroyed after the demo) |
| Azure Key Vault (a few hundred operations) | < $0.01 |
| AWS S3, DynamoDB on-demand, Lambda, CloudWatch Logs | $0 (free tier) |
| Entra ID, GA4, GitHub Actions (public repo) | $0 |
| **Total for the project** | **well under $1** (limit: $30) |

**Actual cost** (checked on 2026-12-13, after the demo)

- AWS Cost Explorer, December 2026: **$0.00**. Everything stayed in the free tier.
- Azure Cost Management, December 2026: **under $1**, mostly Container Registry Basic for about a day.

$5 budget alerts are set on both accounts.

---

## Teardown

After the demo recording, everything was removed to keep the cost at zero:

```bash
cd infra/azure && terraform destroy -var "subscription_id=<subscription-id>"   # Azure first: it reads AWS outputs
cd ../aws      && terraform destroy
```

The manually created state bucket was deleted afterwards. That is why the live link above no longer works; the demo video shows the running app.

---

## Limitations and future improvements

- **Remove the long-lived AWS key.** Replace the IAM user with workload identity federation: the Container App's managed identity would get an Entra token and exchange it for a short-lived AWS role session (`AssumeRoleWithWebIdentity`), so there would be no stored key at all.
- **Automated tests.** Add unit tests for the token validation and the routes, and an end-to-end test in the PR pipeline.
- **File checks in the Lambda.** Scan uploads for malware, limit file size and type, and generate thumbnails for images.
- **Custom domain** with a managed certificate on Static Web Apps.
- **Least privilege for CI.** Narrow the CI roles (currently `AdministratorAccess` on AWS and Contributor on the subscription) to only the services this project uses.
- **Monitoring.** Alarms on Lambda errors and API 5xx responses.

---

## Contributions

| Member | Contribution |
|---|---|
| Berkay Barış Çalışkan | Everything: architecture, Terraform for AWS and Azure, the API, the Lambda function, the front end, the GitHub Actions pipelines, the README and the demo video |
