# Workload Identity: the managed external-dns (app routing ClusterExternalDNS) writes the
# Gateway's hostname to the zone. It authenticates as a user-assigned identity through a
# federated credential bound to ONE Kubernetes service account. No secret exists anywhere.
#
# Kubernetes access for humans: Azure RBAC on the cluster, no local accounts.

resource "azurerm_user_assigned_identity" "external_dns" {
  name                = "id-${local.name}-external-dns"
  location            = data.azurerm_resource_group.this.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = local.tags
}

resource "azurerm_federated_identity_credential" "external_dns" {
  name                      = "k8s-dns-external-dns"
  user_assigned_identity_id = azurerm_user_assigned_identity.external_dns.id
  issuer                    = data.azurerm_kubernetes_cluster.this.oidc_issuer_url
  audience                  = ["api://AzureADTokenExchange"]
  subject                   = "system:serviceaccount:dns:external-dns"
}

resource "azurerm_role_assignment" "external_dns_zone" {
  scope                = data.azurerm_dns_zone.demo.id
  role_definition_name = "DNS Zone Contributor"
  principal_id         = azurerm_user_assigned_identity.external_dns.principal_id
}

resource "azurerm_role_assignment" "cluster_admin" {
  scope                = local.cluster_id
  role_definition_name = "Azure Kubernetes Service RBAC Cluster Admin"
  principal_id         = coalesce(var.cluster_admin_object_id, data.azurerm_client_config.current.object_id)
}
