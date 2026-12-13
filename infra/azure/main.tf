data "azurerm_client_config" "current" {}

# Outputs of the AWS stack: bucket, table and the access key the API uses.
data "terraform_remote_state" "aws" {
  backend = "s3"
  config = {
    bucket = "notes-vault-tfstate-387483252121"
    key    = "aws/terraform.tfstate"
    region = "eu-north-1"
  }
}

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

locals {
  aws        = data.terraform_remote_state.aws.outputs
  tenant_id  = data.azurerm_client_config.current.tenant_id
  web_origin = "https://${azurerm_static_web_app.web.default_host_name}"
  tags       = { Project = var.project, ManagedBy = "terraform" }
}

resource "azurerm_resource_group" "main" {
  name     = "rg-${var.project}"
  location = var.location
  tags     = local.tags
}

# ---------------------------------------------------------------------------
# Web interface: Static Web Apps, Free tier
# ---------------------------------------------------------------------------
resource "azurerm_static_web_app" "web" {
  name                = "swa-${var.project}"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.swa_location
  sku_tier            = "Free"
  sku_size            = "Free"
  tags                = local.tags

  lifecycle {
    # Filled in by the GitHub deploy action; not managed here.
    ignore_changes = [repository_url, repository_branch]
  }
}

# ---------------------------------------------------------------------------
# Secrets: Key Vault (access policies, so new permissions apply immediately)
# ---------------------------------------------------------------------------
resource "azurerm_key_vault" "main" {
  name                       = "kv-notes-${random_string.suffix.result}"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  tenant_id                  = local.tenant_id
  sku_name                   = "standard"
  soft_delete_retention_days = 7
  purge_protection_enabled   = false
  tags                       = local.tags
}

# The project owner (local Terraform runs) and the CI identity manage the secrets.
resource "azurerm_key_vault_access_policy" "deployer" {
  key_vault_id       = azurerm_key_vault.main.id
  tenant_id          = local.tenant_id
  object_id          = var.admin_object_id
  secret_permissions = ["Get", "List", "Set", "Delete", "Purge", "Recover"]
}

resource "azurerm_key_vault_access_policy" "ci" {
  key_vault_id       = azurerm_key_vault.main.id
  tenant_id          = local.tenant_id
  object_id          = azuread_service_principal.ci.object_id
  secret_permissions = ["Get", "List", "Set", "Delete", "Purge", "Recover"]
}

resource "azurerm_key_vault_access_policy" "api" {
  key_vault_id       = azurerm_key_vault.main.id
  tenant_id          = local.tenant_id
  object_id          = azurerm_user_assigned_identity.api.principal_id
  secret_permissions = ["Get"]
}

resource "azurerm_key_vault_secret" "aws_access_key_id" {
  name         = "aws-access-key-id"
  value        = local.aws.azure_api_access_key_id
  key_vault_id = azurerm_key_vault.main.id
  depends_on   = [azurerm_key_vault_access_policy.deployer, azurerm_key_vault_access_policy.ci]
}

resource "azurerm_key_vault_secret" "aws_secret_access_key" {
  name         = "aws-secret-access-key"
  value        = local.aws.azure_api_secret_access_key
  key_vault_id = azurerm_key_vault.main.id
  depends_on   = [azurerm_key_vault_access_policy.deployer, azurerm_key_vault_access_policy.ci]
}

# ---------------------------------------------------------------------------
# Backend API: Azure Container Apps, Consumption (scales to zero).
# (A Function App was the first choice, but this new subscription is not
#  allowed to create App Service plans: see README.)
# ---------------------------------------------------------------------------
resource "azurerm_user_assigned_identity" "api" {
  name                = "id-${var.project}-api"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = local.tags
}

# Private image registry. The app pulls with its managed identity (no registry password).
resource "azurerm_container_registry" "main" {
  name                = "crnotes${random_string.suffix.result}"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  sku                 = "Basic"
  admin_enabled       = false
  tags                = local.tags
}

resource "azurerm_role_assignment" "api_acr_pull" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.api.principal_id
}

# CI builds images with `az acr build`, which needs push rights.
resource "azurerm_role_assignment" "ci_acr_push" {
  scope                = azurerm_container_registry.main.id
  role_definition_name = "AcrPush"
  principal_id         = azuread_service_principal.ci.object_id
}

# Created first by hand as a quick availability test, then imported (a subscription
# may only have one Container Apps environment per region).
resource "azurerm_container_app_environment" "main" {
  name                = "cae-probe"
  resource_group_name = azurerm_resource_group.main.name
  location            = azurerm_resource_group.main.location
  tags                = local.tags

  lifecycle {
    ignore_changes = [workload_profile] # Consumption profile added by Azure
  }
}

resource "azurerm_container_app" "api" {
  name                         = "ca-${var.project}-api"
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.api.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.api.id
  }

  # Secrets are references to Key Vault, read with the app's managed identity.
  secret {
    name                = "aws-access-key-id"
    key_vault_secret_id = azurerm_key_vault_secret.aws_access_key_id.versionless_id
    identity            = azurerm_user_assigned_identity.api.id
  }

  secret {
    name                = "aws-secret-access-key"
    key_vault_secret_id = azurerm_key_vault_secret.aws_secret_access_key.versionless_id
    identity            = azurerm_user_assigned_identity.api.id
  }

  ingress {
    external_enabled = true
    target_port      = 8080
    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 0
    max_replicas = 1

    container {
      name   = "api"
      image  = "${azurerm_container_registry.main.login_server}/notes-vault-api:${var.api_image_tag}"
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name  = "PORT"
        value = "8080"
      }
      env {
        name  = "ENTRA_TENANT_ID"
        value = local.tenant_id
      }
      env {
        name  = "ENTRA_CLIENT_ID"
        value = azuread_application.notes.client_id
      }
      env {
        name  = "NOTES_BUCKET"
        value = local.aws.uploads_bucket
      }
      env {
        name  = "NOTES_TABLE"
        value = local.aws.notes_table
      }
      env {
        name  = "AWS_REGION"
        value = local.aws.region
      }
      env {
        name  = "ALLOWED_ORIGINS"
        value = "${local.web_origin},${var.local_dev_origin}"
      }
      env {
        name        = "AWS_ACCESS_KEY_ID"
        secret_name = "aws-access-key-id"
      }
      env {
        name        = "AWS_SECRET_ACCESS_KEY"
        secret_name = "aws-secret-access-key"
      }
    }
  }

  lifecycle {
    # The CI pipeline rolls out new images; Terraform only sets the first one.
    ignore_changes = [template[0].container[0].image]
  }

  depends_on = [azurerm_key_vault_access_policy.api, azurerm_role_assignment.api_acr_pull]
}
