terraform {
  required_version = ">= 1.10"

  # Bootstrap keeps local state: it creates the remote state everything else uses.
  # Run it once with an Owner account (`make bootstrap`); keep terraform.tfstate safe.

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.16"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
  }
}

provider "azurerm" {
  features {}

  # Wrong-subscription guard (the Azure counterpart of allowed_account_ids):
  # the target is explicit, never "whatever `az` is logged in to".
  subscription_id = var.subscription_id

  # The state account has shared keys disabled, so data-plane calls use Entra ID too.
  storage_use_azuread = true
}
