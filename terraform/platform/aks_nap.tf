# Variant 1: AKS Standard + Node Auto-Provisioning (managed Karpenter).
# You choose and own: the tier, the system node pool, the network, the upgrade channels,
# the add-ons. NAP provisions the application nodes from the NodePool in k8s/.

resource "azurerm_kubernetes_cluster" "nap" {
  #checkov:skip=CKV_AZURE_115:Private cluster is listed under "Not done"; the API server takes an IP allowlist and Entra ID only
  #checkov:skip=CKV_AZURE_117:Platform-managed disk encryption; disk encryption set (CMK) is in "Not done"
  #checkov:skip=CKV_AZURE_226:Ephemeral OS disks need a larger VM size than the 2-vCPU system node of this POC
  #checkov:skip=CKV_AZURE_227:Host encryption needs a subscription feature registration; listed under "Not done"
  #checkov:skip=CKV_AZURE_232:only_critical_addons_enabled = true; the check misses it
  #checkov:skip=CKV_AZURE_170:Free tier on purpose: the comparison is $0 vs the Automatic control plane fee; SLA is a production decision
  #checkov:skip=CKV_AZURE_4:Control plane logs go to Log Analytics via a diagnostic setting (observability.tf); Container Insights is in "Not done"
  #checkov:skip=CKV_AZURE_141:Local accounts are disabled (local_account_disabled = true)
  #checkov:skip=CKV_AZURE_172:No Secrets Store CSI secrets: workloads use workload identity, nothing to rotate
  #checkov:skip=CKV_AZURE_116:Azure Policy add-on is listed under "Not done"; guardrails.py enforces the workload rules in CI
  #checkov:skip=CKV_AZURE_6:Authorized IP ranges come from var.api_allowed_cidrs (empty by default so CI-less demos work); README says to set it
  #checkov:skip=CKV_AZURE_168:Azure CNI Overlay defaults to 250 pods per node
  count = local.is_nap ? 1 : 0

  name                = "aks-${local.name}"
  location            = data.azurerm_resource_group.this.location
  resource_group_name = data.azurerm_resource_group.this.name
  dns_prefix          = local.name
  tags                = local.tags

  sku_tier                  = "Free" # control plane $0; Standard adds the uptime SLA for $0.10/hour
  automatic_upgrade_channel = "stable"
  node_os_upgrade_channel   = "NodeImage"

  # Identity: Entra ID only. No local admin kubeconfig, Kubernetes RBAC through Azure RBAC.
  local_account_disabled            = true
  role_based_access_control_enabled = true
  azure_active_directory_role_based_access_control {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    azure_rbac_enabled = true
  }
  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  identity {
    type = "SystemAssigned"
  }

  api_server_access_profile {
    authorized_ip_ranges = var.api_allowed_cidrs
  }

  # NAP requires Azure CNI; overlay + Cilium is the recommended combination.
  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    load_balancer_sku   = "standard"
  }

  node_provisioning_profile {
    mode               = "Auto"
    default_node_pools = "Auto"
  }

  # The part you still own in this variant: one small system node for cluster add-ons.
  default_node_pool {
    name                         = "system"
    vm_size                      = var.system_vm_size
    node_count                   = 1
    only_critical_addons_enabled = true
    os_sku                       = "AzureLinux"

    upgrade_settings {
      max_surge = "10%"
    }
  }

  # Application routing without the retired managed NGINX; Gateway API is enabled below.
  web_app_routing {
    dns_zone_ids             = []
    default_nginx_controller = "None"
  }

  image_cleaner_enabled        = true
  image_cleaner_interval_hours = 48

  lifecycle {
    ignore_changes = [kubernetes_version] # follows the auto-upgrade channel
  }
}

# App routing Gateway API (Istio-based, GA since AKS 2026-04-28). Not yet an azurerm argument.
resource "azapi_update_resource" "nap_gateway_api" {
  count = local.is_nap ? 1 : 0

  type        = "Microsoft.ContainerService/managedClusters@2026-03-01"
  resource_id = azurerm_kubernetes_cluster.nap[0].id

  body = {
    properties = {
      ingressProfile = {
        gatewayAPI = {
          installation = "Standard"
        }
        webAppRouting = {
          gatewayAPIImplementations = {
            appRoutingIstio = {
              mode = "Enabled"
            }
          }
        }
      }
    }
  }
}
