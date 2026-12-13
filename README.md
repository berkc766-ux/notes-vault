# Notes Vault — Multi-cloud Term Project

Users sign in with Microsoft Entra ID, upload course notes (PDF, images), and list / download their own files.

## Architecture
_(diagram coming)_

| Component | Cloud | Service |
|---|---|---|
| Web interface | Azure | Static Web Apps (Free) |
| Backend API | Azure | Function App (HTTP) |
| Secrets | Azure | Key Vault |
| Object storage | AWS | S3 (private) |
| Event function | AWS | Lambda (S3 upload trigger) |
| Database | AWS | DynamoDB |
| Authentication | Microsoft | Entra ID |
| Analytics | Google | GA4 (`upload_note` event) |

## Manually created resources
- S3 bucket `notes-vault-tfstate-387483252121` (eu-north-1, private, versioned) for Terraform remote state: it must exist before Terraform can store state in it
- Note: this AWS account only allows resources in its home region **eu-north-1**, so the AWS stack runs there
- GA4 property
- Budget alerts (USD 5) on AWS and Azure

## Deploy
_(coming)_

## Cost
_(coming)_

## Contributions
_(coming)_
