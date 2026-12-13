"""plan_facts decides deterministically; these tests pin the decisions."""

import plan_facts


def rc(address, rtype, actions, after=None):
    return {"address": address, "type": rtype, "change": {"actions": actions, "after": after or {}}}


def test_no_changes_need_no_approval():
    out = plan_facts.facts({"resource_changes": [rc("azurerm_resource_group.x", "azurerm_resource_group", ["no-op"])]})
    assert out["security"]["approval_required"] is False
    assert out["summary"] == {"create": 0, "update": 0, "replace": 0, "delete": 0}


def test_role_assignment_requires_approval_and_flags_broad_role():
    plan = {
        "resource_changes": [
            rc("azurerm_role_assignment.x", "azurerm_role_assignment", ["create"], {"role_definition_name": "Owner"}),
        ]
    }
    out = plan_facts.facts(plan)
    assert out["security"]["approval_required"] is True
    assert any("broad role 'Owner'" in w for w in out["warnings"])


def test_conditioned_delegation_is_not_a_warning():
    after = {"role_definition_name": "Role Based Access Control Administrator", "condition": "(...)"}
    out = plan_facts.facts(
        {
            "resource_changes": [
                rc("azurerm_role_assignment.ci_apply_rbac_admin", "azurerm_role_assignment", ["create"], after),
            ]
        }
    )
    assert out["warnings"] == []
    assert out["access"][0]["condition"] is True


def test_cluster_replace_is_stateful_loss():
    out = plan_facts.facts(
        {
            "resource_changes": [
                rc(
                    "azurerm_kubernetes_cluster.nap[0]",
                    "azurerm_kubernetes_cluster",
                    ["delete", "create"],
                    {
                        "local_account_disabled": True,
                        "api_server_access_profile": [{"authorized_ip_ranges": ["1.2.3.4/32"]}],
                        "default_node_pool": [{"vm_size": "Standard_D2s_v5", "node_count": 1}],
                        "sku_tier": "Free",
                    },
                ),
            ]
        }
    )
    assert out["summary"]["replace"] == 1
    assert any("stateful resource replaced" in w for w in out["warnings"])
    cost = out["cost_drivers"]["azurerm_kubernetes_cluster.nap[0]"]
    assert cost["control_plane_monthly_usd"] == 0.0
    assert cost["system_pool_monthly_usd"] == 84.0


def test_open_api_server_and_wildcard_subject_are_warnings():
    out = plan_facts.facts(
        {
            "resource_changes": [
                rc(
                    "azurerm_kubernetes_automatic_cluster.automatic[0]",
                    "azurerm_kubernetes_automatic_cluster",
                    ["create"],
                    {},
                ),
                rc(
                    "azurerm_federated_identity_credential.x",
                    "azurerm_federated_identity_credential",
                    ["create"],
                    {"subject": "repo:a/*"},
                ),
            ]
        }
    )
    assert any("reachable from any IP" in w for w in out["warnings"])
    assert any("wildcard federated subject" in w for w in out["warnings"])
    automatic = out["cost_drivers"]["azurerm_kubernetes_automatic_cluster.automatic[0]"]
    assert automatic["control_plane_monthly_usd"] == 116.8
