# Variant 2: AKS Automatic. Azure runs node provisioning (NAP), the system node pool,
# upgrades, Deployment Safeguards (enforce), Azure RBAC, workload identity and ingress.
# What is left to decide here fits in a few lines; that is the point of this variant.

resource "azurerm_kubernetes_automatic_cluster" "automatic" {
  count = local.is_nap ? 0 : 1

  name                = "aks-${local.name}"
  location            = data.azurerm_resource_group.this.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = local.tags

  identity {
    type = "SystemAssigned"
  }

  dynamic "api_server_access" {
    for_each = length(var.api_allowed_cidrs) == 0 ? [] : [1]
    content {
      authorized_ip_ranges = var.api_allowed_cidrs
    }
  }

  # App routing with the Gateway API (Istio) implementation; the default from AKS 1.36.
  web_app_routing_ingress {
    istio_enabled = true
  }
}
