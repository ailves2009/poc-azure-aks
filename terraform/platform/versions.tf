terraform {
  required_version = ">= 1.10"

  # Remote state from terraform/bootstrap: Entra ID auth, versioned blobs, lease locking.
  # Settings come from backend.hcl (git-ignored) or the BACKEND_HCL secret in CI.
  # One workspace per platform: `nap` and `automatic` (see main.tf).
  backend "azurerm" {}

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.8"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

provider "azurerm" {
  features {}

  # Wrong-subscription guard: the target is explicit, never the `az` default.
  subscription_id = var.subscription_id
}

provider "azapi" {
  subscription_id = var.subscription_id
}
