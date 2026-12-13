# The one variable of this POC is the Terraform workspace: who runs the nodes and controllers.
#
#   nap        AKS Standard (Free tier control plane) + Node Auto-Provisioning: managed Karpenter,
#              but the system node pool, upgrades channel and add-ons are your decisions.
#   automatic  AKS Automatic: nodes, system pool, upgrades, safeguards and ingress run by Azure.
#
# Everything else (registry, DNS, identity, logs, the Kubernetes manifests) is identical.

data "azurerm_client_config" "current" {}

# Created by terraform/bootstrap; it is the only scope the CI apply identity may change.
data "azurerm_resource_group" "this" {
  name = var.resource_group_name

  lifecycle {
    postcondition {
      condition     = contains(["nap", "automatic"], terraform.workspace)
      error_message = "Select a workspace: `make plan PLATFORM=nap` or `make plan PLATFORM=automatic`."
    }
  }
}

data "azurerm_dns_zone" "demo" {
  name                = var.dns_zone_name
  resource_group_name = data.azurerm_resource_group.this.name
}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  platform = terraform.workspace
  is_nap   = local.platform == "nap"
  name     = "${var.prefix}-${local.platform}"
  hostname = "${local.platform}.${var.dns_zone_name}"

  tags = {
    project     = "poc-azure-aks"
    platform    = local.platform
    environment = "poc"
    owner       = var.owner
    managed_by  = "terraform"
  }

  cluster_id = local.is_nap ? azurerm_kubernetes_cluster.nap[0].id : azurerm_kubernetes_automatic_cluster.automatic[0].id
}

# Read the cluster back through the common ARM type (managedClusters): it exposes the
# kubelet identity and OIDC issuer for both variants in the same shape.
data "azurerm_kubernetes_cluster" "this" {
  name                = split("/", local.cluster_id)[8]
  resource_group_name = data.azurerm_resource_group.this.name
}
