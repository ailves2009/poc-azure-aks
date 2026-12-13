# CI identities: GitHub Actions authenticates with OIDC (federated credentials).
# No client secrets exist, so there is nothing to store, rotate or leak.
#
#   ci-plan   pull requests and master plans. Read-only on the platform, read-only on state.
#   ci-apply  only from the GitHub environment "production" (required reviewers).
#             Contributor on the platform resource group, and it may grant ONLY three
#             roles (AcrPull, DNS Zone Contributor, AKS RBAC Cluster Admin): it cannot make
#             itself or anyone else Owner.

locals {
  github_issuer = "https://token.actions.githubusercontent.com"
  audience      = "api://AzureADTokenExchange"

  plan_subjects = {
    pull-request = "repo:${var.github_repo}:pull_request"
    master       = "repo:${var.github_repo}:ref:refs/heads/master"
  }

  # Roles the apply identity may assign, by role definition GUID (built-in roles).
  assignable_roles = {
    acr_pull             = "7f951dda-4ed3-4680-a7ca-43fe172d538d" # AcrPull
    dns_zone_contributor = "befefa01-2a29-4197-83a8-272ff33ce314" # DNS Zone Contributor
    aks_rbac_admin       = "b1ff04bb-8a4e-4dc4-8eb5-8693973ce19b" # Azure Kubernetes Service RBAC Cluster Admin
  }
  assignable_guids = join(", ", values(local.assignable_roles))
}

resource "azurerm_user_assigned_identity" "ci_plan" {
  name                = "id-${var.prefix}-ci-plan"
  location            = azurerm_resource_group.state.location
  resource_group_name = azurerm_resource_group.state.name
  tags                = local.tags
}

resource "azurerm_user_assigned_identity" "ci_apply" {
  name                = "id-${var.prefix}-ci-apply"
  location            = azurerm_resource_group.state.location
  resource_group_name = azurerm_resource_group.state.name
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "ci_plan" {
  for_each = local.plan_subjects

  name                      = "github-${each.key}"
  user_assigned_identity_id = azurerm_user_assigned_identity.ci_plan.id
  issuer                    = local.github_issuer
  audience                  = [local.audience]
  subject                   = each.value
}

resource "azurerm_federated_identity_credential" "ci_apply" {
  name                      = "github-production"
  user_assigned_identity_id = azurerm_user_assigned_identity.ci_apply.id
  issuer                    = local.github_issuer
  audience                  = [local.audience]
  subject                   = "repo:${var.github_repo}:environment:production"
}

# --- plan: read-only ---------------------------------------------------------

resource "azurerm_role_assignment" "ci_plan_reader" {
  scope                = azurerm_resource_group.platform.id
  role_definition_name = "Reader"
  principal_id         = azurerm_user_assigned_identity.ci_plan.principal_id
}

# Refreshing an AKS resource lists its (token-less) user kubeconfig; Reader alone cannot.
resource "azurerm_role_assignment" "ci_plan_aks_user" {
  scope                = azurerm_resource_group.platform.id
  role_definition_name = "Azure Kubernetes Service Cluster User Role"
  principal_id         = azurerm_user_assigned_identity.ci_plan.principal_id
}

# PR plans run with -lock=false, so reading state is enough.
resource "azurerm_role_assignment" "ci_plan_state" {
  scope                = azurerm_storage_container.state.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_user_assigned_identity.ci_plan.principal_id
}

# --- apply: scoped to one resource group, delegated RBAC with a condition ----

resource "azurerm_role_assignment" "ci_apply_contributor" {
  scope                = azurerm_resource_group.platform.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_user_assigned_identity.ci_apply.principal_id
}

resource "azurerm_role_assignment" "ci_apply_rbac_admin" {
  scope                = azurerm_resource_group.platform.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = azurerm_user_assigned_identity.ci_apply.principal_id
  description          = "May assign and remove only AcrPull, DNS Zone Contributor and AKS RBAC Cluster Admin"

  condition_version = "2.0"
  condition         = <<-EOT
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})
     )
     OR
     (
      @Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_guids}}
     )
    )
    AND
    (
     (
      !(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})
     )
     OR
     (
      @Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {${local.assignable_guids}}
     )
    )
  EOT
}

resource "azurerm_role_assignment" "ci_apply_state" {
  scope                = azurerm_storage_container.state.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.ci_apply.principal_id
}
