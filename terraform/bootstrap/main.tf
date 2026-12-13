# One-time foundation, applied by a human with Owner rights:
# - remote state: Entra-only storage, versioned, soft delete;
# - the platform resource group: the only scope CI may change;
# - the public DNS zone for the demo hostnames (delegated once from the parent zone);
# - a monthly budget on the platform resource group;
# - the CI identities (ci.tf).

resource "random_string" "suffix" {
  length  = 6
  upper   = false
  special = false
}

locals {
  tags = {
    project     = "poc-azure-aks"
    environment = "poc"
    owner       = var.owner
    managed_by  = "terraform"
  }
}

resource "azurerm_resource_group" "state" {
  name     = "rg-${var.prefix}-tfstate"
  location = var.location
  tags     = local.tags
}

resource "azurerm_storage_account" "state" {
  #checkov:skip=CKV_AZURE_33:No queues in this account
  #checkov:skip=CKV_AZURE_206:LRS on purpose: versioning and soft delete protect state; GRS doubles the price of a POC
  #checkov:skip=CKV_AZURE_59:CI runners and laptops reach the state over the public endpoint; Entra-only, no keys. Production: private endpoint
  #checkov:skip=CKV2_AZURE_33:Private endpoint is listed under "Not done" in the README
  #checkov:skip=CKV2_AZURE_1:Platform-managed keys; CMK is a compliance decision, listed under "Not done"
  #checkov:skip=CKV2_AZURE_40:Shared key access is disabled (shared_access_key_enabled = false); the check misreads it
  #checkov:skip=CKV2_AZURE_41:No SAS can be issued: shared keys are disabled
  name                = "st${var.prefix}tf${random_string.suffix.result}"
  location            = azurerm_resource_group.state.location
  resource_group_name = azurerm_resource_group.state.name
  tags                = local.tags

  account_tier             = "Standard"
  account_replication_type = "LRS"

  shared_access_key_enabled       = false # Entra ID only: no account key can leak
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  min_tls_version                 = "TLS1_2"
  https_traffic_only_enabled      = true

  blob_properties {
    versioning_enabled = true # every state write is a recoverable version
    delete_retention_policy {
      days = 30
    }
    container_delete_retention_policy {
      days = 30
    }
  }
}

resource "azurerm_storage_container" "state" {
  #checkov:skip=CKV2_AZURE_21:State reads and writes are audited by the CI run logs; blob logging is in "Not done"
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.state.id
  container_access_type = "private"
}

resource "azurerm_resource_group" "platform" {
  name     = "rg-${var.prefix}"
  location = var.location
  tags     = local.tags
}

# Public zone for <platform>.<zone> hostnames. Delegate it once from the parent zone:
# NS record "<label>" in the parent, values = output dns_name_servers.
resource "azurerm_dns_zone" "demo" {
  name                = var.dns_zone_name
  resource_group_name = azurerm_resource_group.platform.name
  tags                = local.tags
}
