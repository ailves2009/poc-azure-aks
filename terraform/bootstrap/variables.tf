variable "subscription_id" {
  description = "Target subscription. Set it in terraform.tfvars (git-ignored); there is no default on purpose."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.subscription_id))
    error_message = "subscription_id must be a GUID."
  }
}

variable "location" {
  description = "Azure region."
  type        = string
  default     = "westeurope"
}

variable "prefix" {
  description = "Short name prefix for every resource."
  type        = string
  default     = "akspoc"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,9}$", var.prefix))
    error_message = "prefix: 3-10 lowercase letters/digits, starting with a letter."
  }
}

variable "owner" {
  description = "Owner tag: who to ask before deleting this."
  type        = string
  default     = "platform-team"
}

variable "github_repo" {
  description = "GitHub repository (owner/name) whose workflows may federate into the CI identities."
  type        = string
  default     = "ailves2009/poc-azure-aks"

  validation {
    condition     = can(regex("^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$", var.github_repo))
    error_message = "github_repo: owner/name, no wildcards."
  }
}

variable "dns_zone_name" {
  description = "Public DNS zone for the demo hostnames, e.g. aks.example.com. Delegate it from the parent zone."
  type        = string
}

variable "monthly_budget_usd" {
  description = "Monthly budget for the platform resource group, USD."
  type        = number
  default     = 50
}

variable "alert_email" {
  description = "Email for budget notifications. Empty = subscription Owners only."
  type        = string
  default     = ""
}
