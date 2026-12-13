variable "subscription_id" {
  description = "Target subscription. Set it in terraform.tfvars (git-ignored); there is no default on purpose."
  type        = string

  validation {
    condition     = can(regex("^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$", var.subscription_id))
    error_message = "subscription_id must be a GUID."
  }
}

variable "resource_group_name" {
  description = "Platform resource group created by terraform/bootstrap."
  type        = string
  default     = "rg-akspoc"
}

variable "dns_zone_name" {
  description = "Public DNS zone created by terraform/bootstrap; the app is served at <platform>.<zone>."
  type        = string
}

variable "prefix" {
  description = "Short name prefix."
  type        = string
  default     = "akspoc"

  validation {
    condition     = can(regex("^[a-z][a-z0-9]{2,9}$", var.prefix))
    error_message = "prefix: 3-10 lowercase letters/digits, starting with a letter."
  }
}

variable "owner" {
  description = "Owner tag."
  type        = string
  default     = "platform-team"
}

variable "api_allowed_cidrs" {
  description = "IP ranges allowed to reach the Kubernetes API, e.g. [\"203.0.113.10/32\"]. Empty = any IP (Entra ID still required)."
  type        = list(string)
  default     = []

  validation {
    condition     = alltrue([for c in var.api_allowed_cidrs : can(cidrhost(c, 0))])
    error_message = "api_allowed_cidrs: every entry must be a CIDR."
  }
}

variable "system_vm_size" {
  description = "System node size in the nap variant (one node, cluster add-ons only)."
  type        = string
  default     = "Standard_D2s_v5"

  validation {
    # Cost guard: a POC system node does not need more than 4 vCPU.
    condition     = contains(["Standard_D2s_v5", "Standard_D2as_v5", "Standard_D4s_v5", "Standard_D4as_v5"], var.system_vm_size)
    error_message = "system_vm_size: one of the 2-4 vCPU D-series sizes. Raise the limit consciously."
  }
}

variable "nginx_digest" {
  description = "Digest of nginxinc/nginx-unprivileged imported into the registry. Tags are mutable; digests are not."
  type        = string
  default     = "sha256:f5116ed4606f3eb015dd4a8e28cb9b351476dc0ad4bc6e9f93b19cec130cdf03" # 1.30-alpine, 2026-12-05

  validation {
    condition     = can(regex("^sha256:[0-9a-f]{64}$", var.nginx_digest))
    error_message = "nginx_digest must be sha256:<64 hex>."
  }
}

variable "cluster_admin_object_id" {
  description = "Entra object ID that gets AKS RBAC Cluster Admin. Null = the identity running Terraform (set it in CI)."
  type        = string
  default     = null
}

variable "acme_email" {
  description = "Contact email for Let's Encrypt (expiry notices)."
  type        = string
}
