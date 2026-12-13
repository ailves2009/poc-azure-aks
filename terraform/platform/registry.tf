# Private registry. Images are imported once (`make image`) and deployed by digest,
# so what runs is exactly what was reviewed. Nodes pull with the kubelet identity:
# no admin user, no pull secrets in the cluster.

resource "azurerm_container_registry" "this" {
  #checkov:skip=CKV_AZURE_139:Public endpoint with Entra-only pulls; private endpoint (Premium) is in "Not done"
  #checkov:skip=CKV_AZURE_165:Geo-replication needs Premium; out of scope for a POC
  #checkov:skip=CKV_AZURE_166:Quarantine needs Premium
  #checkov:skip=CKV_AZURE_164:Content trust is retired in ACR; images are pinned by digest instead
  #checkov:skip=CKV_AZURE_167:Retention policy needs Premium; two images in this registry
  #checkov:skip=CKV_AZURE_163:Defender for Containers scanning is in "Not done"
  #checkov:skip=CKV_AZURE_233:Zone redundancy needs Premium
  #checkov:skip=CKV_AZURE_237:Dedicated data endpoints need Premium
  name                = "acr${var.prefix}${local.platform}${random_string.suffix.result}"
  location            = data.azurerm_resource_group.this.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = local.tags

  sku                    = "Basic"
  admin_enabled          = false # no shared registry password
  anonymous_pull_enabled = false
}

resource "azurerm_role_assignment" "kubelet_acr_pull" {
  scope                = azurerm_container_registry.this.id
  role_definition_name = "AcrPull"
  principal_id         = data.azurerm_kubernetes_cluster.this.kubelet_identity[0].object_id
}
