"""The guardrails pass on the real code and fire on the mistakes they exist to stop."""

import pytest

import guardrails

BAD_TF = """
resource "azurerm_kubernetes_cluster" "bad" {
  sku_tier                  = "Premium"
  local_account_disabled    = false
  oidc_issuer_enabled       = false
  workload_identity_enabled = false
  network_profile {
    network_plugin = "kubenet"
  }
  default_node_pool {
    name       = "system"
    node_count = 5
  }
}

resource "azurerm_container_registry" "bad" {
  sku           = "Premium"
  admin_enabled = true
  tags          = {}
}

resource "azurerm_storage_account" "bad" {
  shared_access_key_enabled       = true
  allow_nested_items_to_be_public = true
  min_tls_version                 = "TLS1_0"
}

resource "azurerm_log_analytics_workspace" "bad" {
  tags = {}
}

resource "azurerm_eventhub_namespace_authorization_rule" "bad" {
  name = "root"
}

resource "azurerm_role_assignment" "owner" {
  scope                = "/subscriptions/00000000-0000-0000-0000-000000000000"
  role_definition_name = "Owner"
  principal_id         = "x"
}

resource "azurerm_role_assignment" "app_contributor" {
  scope                = azurerm_resource_group.this.id
  role_definition_name = "Contributor"
  principal_id         = "x"
}

resource "azurerm_role_assignment" "ci_apply_rbac_admin" {
  scope                = azurerm_resource_group.this.id
  role_definition_name = "Role Based Access Control Administrator"
  principal_id         = "x"
}

resource "azurerm_federated_identity_credential" "ci_apply" {
  subject = "repo:someone/repo:ref:refs/heads/feature"
}

resource "azurerm_federated_identity_credential" "wild" {
  subject = "repo:someone/*"
}
"""

BAD_K8S = """
apiVersion: v1
kind: Namespace
metadata:
  name: web
  labels:
    pod-security.kubernetes.io/enforce: baseline
---
apiVersion: apps/v1
kind: Deployment
metadata:
  name: web
  namespace: web
spec:
  template:
    spec:
      containers:
        - name: nginx
          image: nginx:latest
---
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: web
  namespace: web
spec:
  listeners:
    - name: http
      port: 80
      protocol: HTTP
    - name: https
      port: 443
      protocol: HTTPS
      tls:
        mode: Terminate
    - name: admin
      port: 8443
      protocol: HTTPS
---
apiVersion: gateway.networking.k8s.io/v1
kind: HTTPRoute
metadata:
  name: plain
  namespace: web
spec:
  parentRefs:
    - name: web
      sectionName: http
  rules:
    - backendRefs:
        - name: web
          port: 80
---
apiVersion: karpenter.sh/v1
kind: NodePool
metadata:
  name: unbounded
spec: {}
"""


@pytest.fixture(scope="module")
def bad_tf():
    return guardrails.parse_hcl(BAD_TF)


@pytest.fixture(scope="module")
def bad_k8s():
    return guardrails.parse_yaml(BAD_K8S)


def test_repository_is_compliant():
    assert guardrails.check() == []


@pytest.mark.parametrize(
    ("rule", "expected"),
    [
        (guardrails.no_static_credentials, "static credentials"),
        (guardrails.no_static_credentials, "shared_access_key_enabled"),
        (guardrails.no_static_credentials, "admin_enabled"),
        (guardrails.no_static_credentials, "local_account_disabled"),
        (guardrails.aks_identity_baseline, "workload_identity_enabled"),
        (guardrails.aks_identity_baseline, "azure_rbac_enabled"),
        (guardrails.aks_identity_baseline, "network_policy"),
        (guardrails.aks_cost_bounded, "sku_tier"),
        (guardrails.aks_cost_bounded, "node_count"),
        (guardrails.aks_cost_bounded, "Premium registry"),
        (guardrails.aks_cost_bounded, "daily_quota_gb"),
        (guardrails.least_privilege_roles, "'Owner'"),
        (guardrails.least_privilege_roles, "reserved for the CI apply"),
        (guardrails.least_privilege_roles, "needs a condition"),
        (guardrails.least_privilege_roles, "subscription-wide"),
        (guardrails.federated_subjects_pinned, "wildcard"),
        (guardrails.federated_subjects_pinned, "environment 'production'"),
        (guardrails.storage_hardened, "TLS1_2"),
        (guardrails.storage_hardened, "versioning"),
        (guardrails.everything_tagged, "missing tags"),
    ],
)
def test_terraform_rule_fires(bad_tf, rule, expected):
    assert any(expected in v for v in rule(bad_tf)), rule(bad_tf)


@pytest.mark.parametrize(
    ("rule", "expected"),
    [
        (guardrails.images_pinned, "not pinned by digest"),
        (guardrails.containers_hardened, "runAsNonRoot"),
        (guardrails.containers_hardened, "readOnlyRootFilesystem"),
        (guardrails.containers_hardened, "drop ALL"),
        (guardrails.containers_hardened, "probes"),
        (guardrails.containers_hardened, "requests and limits"),
        (guardrails.namespaces_restricted, "restricted"),
        (guardrails.gateway_https_only, "without a certificate"),
        (guardrails.gateway_https_only, "only HTTP:80"),
        (guardrails.gateway_https_only, "may only redirect"),
        (guardrails.nodepools_bounded, "limits.cpu"),
        (guardrails.disruption_ready, "at least 2 replicas"),
        (guardrails.disruption_ready, "no PodDisruptionBudget"),
    ],
)
def test_kubernetes_rule_fires(bad_k8s, rule, expected):
    assert any(expected in v for v in rule(bad_k8s)), rule(bad_k8s)
