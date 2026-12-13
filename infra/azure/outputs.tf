output "tenant_id" {
  value = local.tenant_id
}

output "subscription_id" {
  value = var.subscription_id
}

output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "entra_client_id" {
  description = "App registration used by the SPA and validated by the API."
  value       = azuread_application.notes.client_id
}

output "ci_client_id" {
  description = "Client ID GitHub Actions uses with azure/login (OIDC)."
  value       = azuread_application.ci.client_id
}

output "web_url" {
  value = local.web_origin
}

output "static_web_app_name" {
  value = azurerm_static_web_app.web.name
}

output "container_app_name" {
  value = azurerm_container_app.api.name
}

output "api_base_url" {
  value = "https://${azurerm_container_app.api.ingress[0].fqdn}/api"
}

output "key_vault_name" {
  value = azurerm_key_vault.main.name
}

output "container_registry" {
  value = azurerm_container_registry.main.name
}
