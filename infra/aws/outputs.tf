output "region" {
  value = var.region
}

output "uploads_bucket" {
  value = aws_s3_bucket.uploads.bucket
}

output "notes_table" {
  value = aws_dynamodb_table.notes.name
}

output "process_upload_function" {
  value = aws_lambda_function.process_upload.function_name
}

output "github_actions_role_arn" {
  value = aws_iam_role.github_actions.arn
}

# Read by the Azure stack (terraform_remote_state) and written into Key Vault.
output "azure_api_access_key_id" {
  value     = aws_iam_access_key.azure_api.id
  sensitive = true
}

output "azure_api_secret_access_key" {
  value     = aws_iam_access_key.azure_api.secret
  sensitive = true
}
