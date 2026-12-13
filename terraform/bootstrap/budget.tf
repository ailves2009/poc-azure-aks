# FinOps guardrail on the platform resource group (both clusters live there).
# A budget does not stop spending; it tells a human early. The real control is
# `make down` and the cost bounds enforced by policy/guardrails.py.

resource "azurerm_consumption_budget_resource_group" "platform" {
  name              = "budget-${var.prefix}"
  resource_group_id = azurerm_resource_group.platform.id
  amount            = var.monthly_budget_usd
  time_grain        = "Monthly"

  time_period {
    start_date = formatdate("YYYY-MM-01'T'00:00:00Z", plantimestamp())
  }

  notification {
    enabled        = true
    operator       = "GreaterThan"
    threshold      = 50
    threshold_type = "Actual"
    contact_emails = var.alert_email == "" ? [] : [var.alert_email]
    contact_roles  = ["Owner"]
  }

  notification {
    enabled        = true
    operator       = "GreaterThan"
    threshold      = 100
    threshold_type = "Forecasted"
    contact_emails = var.alert_email == "" ? [] : [var.alert_email]
    contact_roles  = ["Owner"]
  }

  lifecycle {
    ignore_changes = [time_period] # plantimestamp() changes on every plan
  }
}
