# Audit and autoscaling decisions go to Log Analytics:
# - kube-audit-admin: every write to the Kubernetes API, who and what;
# - node-auto-provisioning: Karpenter events (why a node was created, consolidated, evicted).
# The daily cap keeps a noisy cluster from running up the ingestion bill.

resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-${local.name}"
  location            = data.azurerm_resource_group.this.location
  resource_group_name = data.azurerm_resource_group.this.name
  tags                = local.tags

  sku               = "PerGB2018"
  retention_in_days = 30
  daily_quota_gb    = 0.5
}

resource "azurerm_monitor_diagnostic_setting" "cluster" {
  name                       = "to-log-analytics"
  target_resource_id         = local.cluster_id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log {
    category = "kube-audit-admin"
  }

  enabled_log {
    category = "node-auto-provisioning"
  }
}
