"""Policy as code for this repository: Terraform (terraform/*/*.tf) and Kubernetes (k8s/*.yaml).

Each rule is a review finding turned into code, so the mistake cannot come back in a pull
request. A rule returns human-readable violations; CI fails on any of them.

Run: python policy/guardrails.py   (exit 1 on any violation)
"""

from __future__ import annotations

import sys
from collections.abc import Callable, Iterator
from pathlib import Path

import hcl2
import yaml

ROOT = Path(__file__).resolve().parent.parent
TF_DIRS = [ROOT / "terraform" / "bootstrap", ROOT / "terraform" / "platform"]
K8S_DIR = ROOT / "k8s"

Resource = tuple[str, str, dict]  # (type, name, attributes)

FORBIDDEN_ROLES = {"Owner", "User Access Administrator"}
ALLOWED_AKS_TIERS = {"Free", "Standard"}  # Premium = LTS at $0.60/hour per cluster
GITHUB_SUBJECT_SUFFIXES = (":pull_request", ":ref:refs/heads/master", ":environment:production")
VALIDATED_IMAGE_VARS = {"${NGINX_IMAGE}"}  # digest enforced by the nginx_digest variable validation


# --- loading -------------------------------------------------------------------------


def _unquote(value):
    if isinstance(value, str) and len(value) >= 2 and value[0] == value[-1] == '"':
        return value[1:-1]
    return value


def _block(attrs: dict, name: str) -> dict:
    """First instance of a nested block, or {} (python-hcl2 returns blocks as lists of dicts)."""
    value = attrs.get(name)
    if isinstance(value, list):
        value = value[0] if value else {}
    return value if isinstance(value, dict) else {}


def load_resources(tf_dirs: list[Path]) -> list[Resource]:
    resources: list[Resource] = []
    for tf_dir in tf_dirs:
        for path in sorted(tf_dir.glob("*.tf")):
            resources += parse_hcl(path.read_text())
    return resources


def parse_hcl(text: str) -> list[Resource]:
    out: list[Resource] = []
    for block in hcl2.loads(text).get("resource", []):
        for rtype, named in block.items():
            for rname, attrs in named.items():
                out.append((_unquote(rtype), _unquote(rname), attrs))
    return out


def load_manifests(k8s_dir: Path) -> list[dict]:
    docs: list[dict] = []
    for path in sorted(k8s_dir.glob("*.yaml")):
        if path.name in {"kustomization.yaml", "cert-manager-values.yaml"}:
            continue
        docs += parse_yaml(path.read_text())
    return docs


def parse_yaml(text: str) -> list[dict]:
    return [d for d in yaml.safe_load_all(text) if isinstance(d, dict)]


def _of_type(resources: list[Resource], *rtypes: str) -> Iterator[tuple[str, str, dict]]:
    for t, name, attrs in resources:
        if t in rtypes:
            yield f"{t}.{name}", name, attrs


def _kind(docs: list[dict], kind: str) -> Iterator[tuple[str, dict]]:
    for d in docs:
        if d.get("kind") == kind:
            meta = d.get("metadata", {})
            yield f"{kind}/{meta.get('namespace', '-')}/{meta.get('name')}", d


# --- Terraform rules -----------------------------------------------------------------


def no_static_credentials(resources: list[Resource]) -> list[str]:
    """Nothing that can leak: no keys, passwords, SAS or local admin accounts."""
    out = []
    for t, n, _ in resources:
        if t.endswith("_authorization_rule") or t.endswith("_sas") or t == "azuread_application_password":
            out.append(f"{t}.{n}: static credentials are not allowed, use Entra ID and workload identity")
    for addr, _, a in _of_type(resources, "azurerm_storage_account"):
        if a.get("shared_access_key_enabled") is not False:
            out.append(f"{addr}: shared_access_key_enabled must be false")
    for addr, _, a in _of_type(resources, "azurerm_container_registry"):
        if a.get("admin_enabled") is not False:
            out.append(f"{addr}: admin_enabled must be false (pull with the kubelet identity)")
    for addr, _, a in _of_type(resources, "azurerm_kubernetes_cluster"):
        if a.get("local_account_disabled") is not True:
            out.append(f"{addr}: local_account_disabled must be true (Entra ID only)")
    return out


def aks_identity_baseline(resources: list[Resource]) -> list[str]:
    """Azure RBAC for Kubernetes, workload identity, a network policy engine."""
    out = []
    for addr, _, a in _of_type(resources, "azurerm_kubernetes_cluster"):
        if a.get("oidc_issuer_enabled") is not True or a.get("workload_identity_enabled") is not True:
            out.append(f"{addr}: oidc_issuer_enabled and workload_identity_enabled must be true")
        if _block(a, "azure_active_directory_role_based_access_control").get("azure_rbac_enabled") is not True:
            out.append(f"{addr}: azure_rbac_enabled must be true")
        if not _unquote(_block(a, "network_profile").get("network_policy")):
            out.append(f"{addr}: network_profile.network_policy must be set")
    return out


def aks_cost_bounded(resources: list[Resource]) -> list[str]:
    out = []
    for addr, _, a in _of_type(resources, "azurerm_kubernetes_cluster"):
        if _unquote(a.get("sku_tier", "Free")) not in ALLOWED_AKS_TIERS:
            out.append(f"{addr}: sku_tier must be one of {sorted(ALLOWED_AKS_TIERS)}")
        count = _block(a, "default_node_pool").get("node_count")
        if not isinstance(count, int) or count > 2:
            out.append(f"{addr}: default_node_pool.node_count must be a literal <= 2 (NAP adds the rest)")
    for addr, _, a in _of_type(resources, "azurerm_container_registry"):
        if _unquote(a.get("sku")) == "Premium":
            out.append(f"{addr}: Premium registry is out of scope for this POC")
    for addr, _, a in _of_type(resources, "azurerm_log_analytics_workspace"):
        if "daily_quota_gb" not in a:
            out.append(f"{addr}: daily_quota_gb must be set (ingestion cost cap)")
    return out


def least_privilege_roles(resources: list[Resource]) -> list[str]:
    """No Owner / UAA; Contributor only for the CI apply identity; delegated RBAC only with a condition."""
    out = []
    for addr, name, a in _of_type(resources, "azurerm_role_assignment"):
        role = _unquote(a.get("role_definition_name"))
        if role in FORBIDDEN_ROLES:
            out.append(f"{addr}: role '{role}' is not allowed")
        if role == "Contributor" and not name.startswith("ci_apply"):
            out.append(f"{addr}: Contributor is reserved for the CI apply identity")
        if role == "Role Based Access Control Administrator" and not a.get("condition"):
            out.append(f"{addr}: delegated role assignment needs a condition limiting assignable roles")
        if "subscriptions/" in str(a.get("scope", "")) and "resourceGroups" not in str(a.get("scope", "")):
            out.append(f"{addr}: subscription-wide scope is not allowed")
    return out


def federated_subjects_pinned(resources: list[Resource]) -> list[str]:
    """Each federated credential trusts one exact subject; apply only from the protected environment."""
    out = []
    for addr, name, a in _of_type(resources, "azurerm_federated_identity_credential"):
        subject = str(_unquote(a.get("subject", "")))
        if "*" in subject:
            out.append(f"{addr}: wildcard subject")
        if subject.startswith("repo:") and not subject.endswith(GITHUB_SUBJECT_SUFFIXES):
            out.append(f"{addr}: GitHub subject must be a PR, master or the production environment")
        if "apply" in name and not subject.endswith(":environment:production"):
            out.append(f"{addr}: the apply identity may only be used from environment 'production'")
    return out


def storage_hardened(resources: list[Resource]) -> list[str]:
    out = []
    for addr, _, a in _of_type(resources, "azurerm_storage_account"):
        if _unquote(a.get("min_tls_version")) != "TLS1_2":
            out.append(f"{addr}: min_tls_version must be TLS1_2")
        if a.get("allow_nested_items_to_be_public") is not False:
            out.append(f"{addr}: allow_nested_items_to_be_public must be false")
        if _block(a, "blob_properties").get("versioning_enabled") is not True:
            out.append(f"{addr}: blob versioning must be on (recoverable state)")
    return out


def everything_tagged(resources: list[Resource]) -> list[str]:
    taggable = {
        "azurerm_resource_group",
        "azurerm_storage_account",
        "azurerm_kubernetes_cluster",
        "azurerm_kubernetes_automatic_cluster",
        "azurerm_container_registry",
        "azurerm_log_analytics_workspace",
        "azurerm_user_assigned_identity",
        "azurerm_dns_zone",
    }
    return [f"{t}.{n}: missing tags (cost attribution)" for t, n, a in resources if t in taggable and "tags" not in a]


TF_RULES: list[Callable[[list[Resource]], list[str]]] = [
    no_static_credentials,
    aks_identity_baseline,
    aks_cost_bounded,
    least_privilege_roles,
    federated_subjects_pinned,
    storage_hardened,
    everything_tagged,
]


# --- Kubernetes rules ----------------------------------------------------------------


def _pod_specs(docs: list[dict]) -> Iterator[tuple[str, dict]]:
    for kind in ("Deployment", "StatefulSet", "DaemonSet", "Job"):
        for addr, d in _kind(docs, kind):
            yield addr, d.get("spec", {}).get("template", {}).get("spec", {})


def images_pinned(docs: list[dict]) -> list[str]:
    out = []
    for addr, spec in _pod_specs(docs):
        for c in spec.get("containers", []) + spec.get("initContainers", []):
            image = c.get("image", "")
            if "@sha256:" not in image and image not in VALIDATED_IMAGE_VARS:
                out.append(f"{addr}/{c.get('name')}: image {image} is not pinned by digest")
    return out


def containers_hardened(docs: list[dict]) -> list[str]:
    out = []
    for addr, spec in _pod_specs(docs):
        pod_sc = spec.get("securityContext", {})
        for c in spec.get("containers", []):
            sc, where = c.get("securityContext", {}), f"{addr}/{c.get('name')}"
            if not (sc.get("runAsNonRoot") or pod_sc.get("runAsNonRoot")):
                out.append(f"{where}: runAsNonRoot must be true")
            if sc.get("readOnlyRootFilesystem") is not True:
                out.append(f"{where}: readOnlyRootFilesystem must be true")
            if sc.get("allowPrivilegeEscalation") is not False:
                out.append(f"{where}: allowPrivilegeEscalation must be false")
            if "ALL" not in sc.get("capabilities", {}).get("drop", []):
                out.append(f"{where}: capabilities must drop ALL")
            res = c.get("resources", {})
            if not res.get("requests") or not res.get("limits"):
                out.append(f"{where}: resource requests and limits are required")
            if not c.get("readinessProbe") or not c.get("livenessProbe"):
                out.append(f"{where}: readiness and liveness probes are required")
    return out


def namespaces_restricted(docs: list[dict]) -> list[str]:
    """Every namespace that runs workloads enforces Pod Security `restricted`."""
    levels = {
        d["metadata"]["name"]: d["metadata"].get("labels", {}).get("pod-security.kubernetes.io/enforce")
        for _, d in _kind(docs, "Namespace")
    }
    out = []
    for addr, _ in _pod_specs(docs):
        ns = addr.split("/")[1]
        if levels.get(ns) != "restricted":
            out.append(f"{addr}: namespace '{ns}' must enforce Pod Security 'restricted'")
    return out


def gateway_https_only(docs: list[dict]) -> list[str]:
    """Listeners: HTTP:80 only to redirect, HTTPS:443 with a certificate. Nothing else is exposed."""
    out, http_sections = [], set()
    for addr, d in _kind(docs, "Gateway"):
        name = d["metadata"]["name"]
        for lst in d.get("spec", {}).get("listeners", []):
            proto, port = lst.get("protocol"), lst.get("port")
            if (proto, port) == ("HTTP", 80):
                http_sections.add((name, lst.get("name")))
            elif (proto, port) == ("HTTPS", 443):
                if not lst.get("tls", {}).get("certificateRefs"):
                    out.append(f"{addr}/{lst.get('name')}: HTTPS listener without a certificate")
            else:
                out.append(f"{addr}/{lst.get('name')}: only HTTP:80 (redirect) and HTTPS:443 are allowed")
    for addr, d in _kind(docs, "HTTPRoute"):
        for ref in d.get("spec", {}).get("parentRefs", []):
            if (ref.get("name"), ref.get("sectionName")) in http_sections or (
                ref.get("sectionName") is None and any(g == ref.get("name") for g, _ in http_sections)
            ):
                for rule in d["spec"].get("rules", []):
                    redirect = [f for f in rule.get("filters", []) if f.get("type") == "RequestRedirect"]
                    to_https = bool(redirect) and redirect[0]["requestRedirect"].get("scheme") == "https"
                    if rule.get("backendRefs") or not to_https:
                        out.append(f"{addr}: routes on plain HTTP may only redirect to https")
    return out


def nodepools_bounded(docs: list[dict]) -> list[str]:
    return [
        f"{addr}: spec.limits.cpu is required (cost guard)"
        for addr, d in _kind(docs, "NodePool")
        if not d.get("spec", {}).get("limits", {}).get("cpu")
    ]


def disruption_ready(docs: list[dict]) -> list[str]:
    """Spot nodes are reclaimed with ~30 s notice: every Deployment keeps >= 2 replicas and has a PDB."""
    pdb_selectors = [
        (d["metadata"].get("namespace"), d.get("spec", {}).get("selector", {}).get("matchLabels", {}))
        for _, d in _kind(docs, "PodDisruptionBudget")
    ]
    hpa_min = {
        (d["metadata"].get("namespace"), d["spec"]["scaleTargetRef"]["name"]): d["spec"].get("minReplicas", 1)
        for _, d in _kind(docs, "HorizontalPodAutoscaler")
    }
    out = []
    for addr, d in _kind(docs, "Deployment"):
        ns, name = d["metadata"].get("namespace"), d["metadata"]["name"]
        labels = d.get("spec", {}).get("template", {}).get("metadata", {}).get("labels", {})
        if hpa_min.get((ns, name), d.get("spec", {}).get("replicas", 1)) < 2:
            out.append(f"{addr}: at least 2 replicas (or HPA minReplicas >= 2) to survive a Spot eviction")
        if not any(pns == ns and sel and sel.items() <= labels.items() for pns, sel in pdb_selectors):
            out.append(f"{addr}: no PodDisruptionBudget selects these pods")
    return out


K8S_RULES: list[Callable[[list[dict]], list[str]]] = [
    disruption_ready,
    images_pinned,
    containers_hardened,
    namespaces_restricted,
    gateway_https_only,
    nodepools_bounded,
]


def check(tf_dirs: list[Path] = TF_DIRS, k8s_dir: Path = K8S_DIR) -> list[str]:
    resources, docs = load_resources(tf_dirs), load_manifests(k8s_dir)
    return [v for rule in TF_RULES for v in rule(resources)] + [v for rule in K8S_RULES for v in rule(docs)]


if __name__ == "__main__":
    violations = check()
    for v in violations:
        print(f"DENY {v}")
    print(f"{len(TF_RULES) + len(K8S_RULES)} rules, {len(violations)} violations")
    sys.exit(1 if violations else 0)
