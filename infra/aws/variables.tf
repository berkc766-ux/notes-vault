variable "project" {
  description = "Name prefix for all resources."
  type        = string
  default     = "notes-vault"
}

variable "region" {
  description = "AWS region. This account can only create resources in its home region."
  type        = string
  default     = "eu-north-1"
}

variable "github_repo" {
  description = "GitHub repository (owner/name) allowed to assume the CI/CD role through OIDC."
  type        = string
  default     = "berkc766-ux/notes-vault"
}

variable "allowed_origins" {
  description = "Browser origins allowed to upload/download through presigned URLs (S3 CORS)."
  type        = list(string)
  default     = ["*"]
}
