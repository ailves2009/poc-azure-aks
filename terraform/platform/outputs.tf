# Everything `make deploy` substitutes into k8s/. IDs and names only, no secrets:
# workloads authenticate with Workload Identity, humans with Entra ID.

output "app_env" {
  value = {
    PLATFORM                = local.platform
    RESOURCE_GROUP          = data.azurerm_resource_group.this.name
    CLUSTER_NAME            = data.azurerm_kubernetes_cluster.this.name
    APP_HOSTNAME            = local.hostname
    ACR_NAME                = azurerm_container_registry.this.name
    NGINX_DIGEST            = var.nginx_digest
    NGINX_IMAGE             = "${azurerm_container_registry.this.login_server}/nginx-unprivileged@${var.nginx_digest}"
    DNS_ZONE_ID             = data.azurerm_dns_zone.demo.id
    EXTERNAL_DNS_CLIENT_ID  = azurerm_user_assigned_identity.external_dns.client_id
    ACME_EMAIL              = var.acme_email
    LOG_ANALYTICS_WORKSPACE = azurerm_log_analytics_workspace.this.name
  }
}
