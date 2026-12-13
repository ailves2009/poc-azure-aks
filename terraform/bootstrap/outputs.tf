# Everything the platform stack and GitHub need. IDs, not secrets: CI uses OIDC.

output "backend_hcl" {
  description = "Content for terraform/platform/backend.hcl (git-ignored) and the BACKEND_HCL secret."
  value       = <<-EOT
    resource_group_name  = "${azurerm_resource_group.state.name}"
    storage_account_name = "${azurerm_storage_account.state.name}"
    container_name       = "${azurerm_storage_container.state.name}"
    key                  = "platform.tfstate"
    use_azuread_auth     = true
  EOT
}

output "platform_resource_group" {
  value = azurerm_resource_group.platform.name
}

output "dns_name_servers" {
  description = "Create an NS record for the zone in the parent zone with these values."
  value       = azurerm_dns_zone.demo.name_servers
}

output "github_settings" {
  description = "Repository variables for .github/workflows/ci.yml."
  value = {
    AZURE_TENANT_ID       = azurerm_user_assigned_identity.ci_plan.tenant_id
    AZURE_SUBSCRIPTION_ID = var.subscription_id
    AZURE_PLAN_CLIENT_ID  = azurerm_user_assigned_identity.ci_plan.client_id
    AZURE_APPLY_CLIENT_ID = azurerm_user_assigned_identity.ci_apply.client_id
  }
}
