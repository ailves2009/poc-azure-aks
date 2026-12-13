"""Deterministic facts from `terraform show -json tfplan` for the AI reviewer and the security gate.

The model explains these facts; it does not produce them. In particular, whether a change
needs a security reviewer is decided HERE, by rules, never by the model: a model can be
talked into anything by a resource name or a tag in the change under review.

Usage: python ci/plan_facts.py plan.json > facts.json   (always exits 0: it describes, it does not block)
"""

from __future__ import annotations

import json
import sys

# List prices, West Europe, USD per month (730 h), checked 2026-12-05 in the Azure Retail Prices API.
# Indicative only: the point is the order of magnitude in the review, not the invoice.
CONTROL_PLANE_MONTHLY = {"Free": 0.0, "Standard": 73.0, "Premium": 438.0, "Automatic": 116.8}
VM_MONTHLY = {"Standard_D2s_v5": 84.0, "Standard_D2as_v5": 76.0, "Standard_D4s_v5": 168.0, "Standard_D4as_v5": 152.0}

SECURITY_TYPES = (
    "azurerm_role_assignment",
    "azurerm_federated_identity_credential",
    "azurerm_user_assigned_identity",
    "azurerm_kubernetes_cluster",
    "azurerm_kubernetes_automatic_cluster",
    "azapi_update_resource",
    "azurerm_dns_",
    "azurerm_storage_",
    "azurerm_container_registry",
)
STATEFUL_TYPES = (
    "azurerm_kubernetes_cluster",
    "azurerm_kubernetes_automatic_cluster",
    "azurerm_container_registry",
    "azurerm_storage_account",
    "azurerm_storage_container",
    "azurerm_dns_zone",
    "azurerm_log_analytics_workspace",
)
BROAD_ROLES = {"Owner", "User Access Administrator", "Contributor", "Role Based Access Control Administrator"}


def _after(rc: dict) -> dict:
    return rc["change"].get("after") or {}


def _first(value) -> dict:
    if isinstance(value, list):
        return value[0] if value else {}
    return value or {}


def facts(plan: dict) -> dict:
    summary = {"create": 0, "update": 0, "replace": 0, "delete": 0}
    replaces, deletes, access, federation, exposure, cost, warnings, sec_changes = [], [], [], [], {}, {}, [], []

    for rc in plan.get("resource_changes", []):
        actions = rc["change"]["actions"]
        if actions in (["no-op"], ["read"]):
            continue
        addr, rtype, after = rc["address"], rc["type"], _after(rc)

        if "delete" in actions and "create" in actions:
            summary["replace"] += 1
            replaces.append(addr)
            action = "replace"
        elif actions == ["delete"]:
            summary["delete"] += 1
            deletes.append(addr)
            action = "delete"
        elif actions == ["create"]:
            summary["create"] += 1
            action = "create"
        else:
            summary["update"] += 1
            action = "update"

        if rtype.startswith(SECURITY_TYPES):
            sec_changes.append(f"{action} {addr}")
        if action == "delete":
            continue

        if rtype == "azurerm_role_assignment":
            role = after.get("role_definition_name")
            access.append({"address": addr, "role": role, "condition": bool(after.get("condition"))})
            if role in BROAD_ROLES and not after.get("condition"):
                warnings.append(f"{addr}: broad role '{role}' without a condition")

        if rtype == "azurerm_federated_identity_credential":
            subject = after.get("subject")
            federation.append({"address": addr, "subject": subject})
            if subject and "*" in subject:
                warnings.append(f"{addr}: wildcard federated subject {subject}")

        if rtype == "azurerm_kubernetes_cluster":
            ranges = _first(after.get("api_server_access_profile")).get("authorized_ip_ranges") or []
            pool = _first(after.get("default_node_pool"))
            tier = after.get("sku_tier") or "Free"
            exposure[addr] = {
                "api_server_authorized_ip_ranges": ranges,
                "local_account_disabled": after.get("local_account_disabled"),
                "workload_identity_enabled": after.get("workload_identity_enabled"),
            }
            vm, count = pool.get("vm_size"), pool.get("node_count") or 0
            cost[addr] = {
                "platform": "AKS Standard + NAP",
                "control_plane_tier": tier,
                "control_plane_monthly_usd": CONTROL_PLANE_MONTHLY.get(tier),
                "system_pool": f"{count} x {vm}",
                "system_pool_monthly_usd": VM_MONTHLY.get(vm, 0) * count if vm in VM_MONTHLY else None,
            }
            if after.get("local_account_disabled") is not True:
                warnings.append(f"{addr}: local admin accounts enabled")
            if not ranges:
                warnings.append(f"{addr}: Kubernetes API reachable from any IP (Entra ID still required)")

        if rtype == "azurerm_kubernetes_automatic_cluster":
            ranges = _first(after.get("api_server_access")).get("authorized_ip_ranges") or []
            exposure[addr] = {"api_server_authorized_ip_ranges": ranges, "local_account_disabled": True}
            cost[addr] = {
                "platform": "AKS Automatic",
                "control_plane_monthly_usd": CONTROL_PLANE_MONTHLY["Automatic"],
                "system_pool": "managed by Azure, not billed",
                "note": "plus a per-vCPU-hour management fee on application nodes",
            }
            if not ranges:
                warnings.append(f"{addr}: Kubernetes API reachable from any IP (Entra ID still required)")

        if rtype == "azurerm_container_registry":
            cost[addr] = {"sku": after.get("sku")}
            if after.get("admin_enabled"):
                warnings.append(f"{addr}: registry admin user enabled")
            if after.get("anonymous_pull_enabled"):
                warnings.append(f"{addr}: anonymous pull enabled")

        if rtype == "azurerm_log_analytics_workspace":
            cost[addr] = {"daily_quota_gb": after.get("daily_quota_gb")}

    stateful_loss = [a for a in replaces + deletes if a.split("[")[0].split(".")[-2].startswith(STATEFUL_TYPES)]
    for a in stateful_loss:
        warnings.append(f"{a}: stateful resource replaced or deleted (cluster, images, state, DNS or logs)")

    reasons = []
    if sec_changes:
        reasons.append(f"{len(sec_changes)} change(s) to identity, RBAC, cluster, DNS, registry or storage")
    if warnings:
        reasons.append(f"{len(warnings)} warning(s)")

    return {
        "summary": summary,
        "replaces": replaces,
        "deletes": deletes,
        "access": access,
        "federation": federation,
        "exposure": exposure,
        "cost_drivers": cost,
        "warnings": warnings,
        "security": {"approval_required": bool(reasons), "reasons": reasons, "changes": sec_changes},
    }


if __name__ == "__main__":
    with open(sys.argv[1]) as fh:
        json.dump(facts(json.load(fh)), sys.stdout, indent=2)
    print()
