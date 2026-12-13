variable "project" {
  type    = string
  default = "notes-vault"
}

variable "subscription_id" {
  description = "Azure subscription that hosts the resources (an ID, not a secret)."
  type        = string
  default     = "7c3e86cb-657a-4ef2-9b5e-1ea65c898c35"
}

variable "location" {
  description = "Region for the API, Key Vault and storage (Sweden Central sits next to the AWS region eu-north-1)."
  type        = string
  default     = "swedencentral"
}

variable "swa_location" {
  description = "Static Web Apps only offers a few regions; content is served from a global CDN anyway."
  type        = string
  default     = "eastus2"
}

variable "github_repo" {
  type    = string
  default = "berkc766-ux/notes-vault"
}

variable "local_dev_origin" {
  description = "Origin used when running the front end locally."
  type        = string
  default     = "http://localhost:5173"
}

variable "admin_object_id" {
  description = "Entra object ID of the human admin (project owner). Fixed so local runs and CI runs produce the same plan."
  type        = string
  default     = "549bcb79-a338-4d3b-9a5c-9c630c3d0b2c"
}

variable "api_image_tag" {
  description = "Tag of the first API image. Later images are rolled out by CI."
  type        = string
  default     = "initial"
}

variable "github_repo_subject" {
  description = "Repository part of GitHub's OIDC subject claim. GitHub now puts immutable IDs in it: owner@ownerId/repo@repoId."
  type        = string
  default     = "berkc766-ux@234829191/notes-vault@1495134490"
}
