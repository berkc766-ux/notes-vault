data "azuread_service_principal" "msgraph" {
  client_id = "00000003-0000-0000-c000-000000000000"
}

# ---------------------------------------------------------------------------
# Authentication: one app registration for the SPA and the API it calls.
# The SPA asks for the scope api://<client-id>/access_as_user; the API checks
# the token's signature, issuer and audience.
# ---------------------------------------------------------------------------
resource "random_uuid" "scope_id" {}

resource "azuread_application" "notes" {
  display_name     = "Notes Vault"
  sign_in_audience = "AzureADMyOrg"
  owners           = [var.admin_object_id, azuread_service_principal.ci.object_id]

  single_page_application {
    redirect_uris = ["${local.web_origin}/", "${var.local_dev_origin}/"]
  }

  api {
    requested_access_token_version = 2

    oauth2_permission_scope {
      id                         = random_uuid.scope_id.result
      value                      = "access_as_user"
      type                       = "User"
      enabled                    = true
      admin_consent_display_name = "Access Notes Vault"
      admin_consent_description  = "Lets the app call the Notes Vault API as the signed-in user."
      user_consent_display_name  = "Access your notes"
      user_consent_description   = "Lets the app call the Notes Vault API as you."
    }
  }

  required_resource_access {
    resource_app_id = data.azuread_service_principal.msgraph.client_id
    resource_access {
      id   = data.azuread_service_principal.msgraph.oauth2_permission_scope_ids["User.Read"]
      type = "Scope"
    }
  }

  lifecycle {
    ignore_changes = [identifier_uris] # managed by azuread_application_identifier_uri below
  }
}

resource "azuread_application_identifier_uri" "notes" {
  application_id = azuread_application.notes.id
  identifier_uri = "api://${azuread_application.notes.client_id}"
}

resource "azuread_service_principal" "notes" {
  client_id = azuread_application.notes.client_id
  owners    = [var.admin_object_id]
}

# ---------------------------------------------------------------------------
# CI/CD identity: GitHub Actions signs in to Azure with OIDC (no client secret)
# ---------------------------------------------------------------------------
resource "azuread_application" "ci" {
  display_name = "notes-vault-github-actions"
  owners       = [var.admin_object_id]

  lifecycle {
    ignore_changes = [owners] # the CI principal is added as owner by azuread_application_owner below
  }
}

resource "azuread_service_principal" "ci" {
  client_id = azuread_application.ci.client_id
  owners    = [var.admin_object_id]
}

resource "azuread_application_owner" "ci_owns_itself" {
  application_id  = azuread_application.ci.id
  owner_object_id = azuread_service_principal.ci.object_id
}

resource "azuread_application_federated_identity_credential" "ci_main" {
  application_id = azuread_application.ci.id
  display_name   = "github-main"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "repo:${var.github_repo_subject}:ref:refs/heads/main"
}

resource "azuread_application_federated_identity_credential" "ci_pr" {
  application_id = azuread_application.ci.id
  display_name   = "github-pull-request"
  audiences      = ["api://AzureADTokenExchange"]
  issuer         = "https://token.actions.githubusercontent.com"
  subject        = "repo:${var.github_repo_subject}:pull_request"
}

# CI runs `terraform plan/apply`, so it must manage the app registrations too.
resource "azuread_app_role_assignment" "ci_graph" {
  app_role_id         = data.azuread_service_principal.msgraph.app_role_ids["Application.ReadWrite.All"]
  principal_object_id = azuread_service_principal.ci.object_id
  resource_object_id  = data.azuread_service_principal.msgraph.object_id
}

resource "azurerm_role_assignment" "ci_contributor" {
  scope                = "/subscriptions/${var.subscription_id}"
  role_definition_name = "Contributor"
  principal_id         = azuread_service_principal.ci.object_id
}
