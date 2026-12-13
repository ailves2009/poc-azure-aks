> Series "Golden pipeline" - Each POC represents my vision of a modern enterprise platform, exploring a different platform engineering decision: what to standardise, what to automate, what to delegate to managed services, and where teams should retain control.

# POC: AKS with Node Auto-Provisioning vs AKS Automatic, with Terraform

A public NGINX service over HTTPS, with pod and node autoscaling on Spot, built twice on Azure
Kubernetes Service:
- **AKS Standard + Node Auto-Provisioning**, which is managed Karpenter;
- **AKS Automatic**.

Both run the same manifests. Switching between them changes one variable. The change path is
the same for both: **Entra ID only** (no keys anywhere), **policy as code**, an **AI plan
reviewer** and a **security approval gate**.

> **Status:** validated offline (`terraform validate`, tflint, Checkov, guardrails, tests).
> Not yet deployed: nothing below is claimed as tested end to end.

The question behind this POC: **how much of the Kubernetes platform do you operate yourself?**
The series asks it along one axis:

1. [poc-aws-eks-karpenter](https://github.com/ailves2009/poc-aws-eks-karpenter): EKS where you install and run Karpenter and the controllers.
2. [poc-aws-eks-auto](https://github.com/ailves2009/poc-aws-eks-auto): EKS Auto Mode, where AWS runs them.
3. [poc-fargate](https://github.com/ailves2009/poc-fargate): no Kubernetes at all.
4. [poc-azure-event-hub](https://github.com/ailves2009/poc-azure-event-hub): the same question for the data plane, on Azure.
5. **poc-azure-aks (this POC)**: steps 1 and 2 on a second cloud. Azure took the open-source Karpenter provider and offers it two ways: as a managed add-on, or hidden inside a fully managed cluster.

## The decision in one page

| Concern | **AKS Standard + NAP** (`PLATFORM=nap`) | **AKS Automatic** (`PLATFORM=automatic`) | Azure Container Apps (not built) |
| --- | --- | --- | --- |
| AWS counterpart | EKS + Karpenter (#01), but Karpenter is managed | EKS Auto Mode (#02) | ECS Fargate (#03) |
| Node provisioning | NAP (managed Karpenter): `NodePool` / `AKSNodeClass` are yours | NAP, preconfigured | No nodes |
| System nodes | **Your pool**: size, count, upgrades | Managed by Azure, not billed | None |
| Upgrades | You choose the channels (here: `stable` + `NodeImage`) | Automatic, stable channel | Platform |
| Guardrails in the cluster | Whatever you install | Deployment Safeguards **enforced**: probes, requests, no `:latest` | Platform |
| Ingress | App routing Gateway API: you enable it | App routing Gateway API, default from 1.36 | Built in |
| Identity | You turn on Entra ID, Azure RBAC and workload identity | All on, local accounts off, not optional | Managed identity |
| Spot | `karpenter.sh/capacity-type: spot` (documented) | Same `NodePool`, **not yet documented for Automatic**: verified by `make demo` | Not for apps |
| Control plane | **Free tier: $0** (Standard: $0.10/h with SLA) | **$0.16/h** + a per-vCPU-hour node fee | Per vCPU-second |

| Point of view | On one hand | On the other hand |
| --- | --- | --- |
| **Business** | Automatic gives a team a production-grade cluster on day one, with no platform team | You give up the choices Automatic makes for you (system pool, upgrade timing, safeguards) |
| **Operations** | NAP removes node-group sizing in both variants. Automatic also removes the system pool and upgrades | With NAP you still own the upgrade calendar, the system pool and the add-ons. Most incidents come from those |
| **Security** | Automatic has secure defaults that cannot be switched off: local accounts off, Azure RBAC, workload identity, safeguards | In Standard the same posture exists only if your code and policies demand it. Here, `guardrails.py` does that |
| **Cost** | NAP on Free tier: $0 control plane, Spot nodes about 80% cheaper | Automatic: about $117/month floor per cluster before any node. Paid back if it replaces platform-team hours |
| **Reliability** | Automatic includes the Standard tier SLA (99.95% with zones) and managed upgrades | Free tier has no SLA. Either way, change is the main risk, so the pipeline is the reliability tool |

**Rule of thumb:**
- Choose AKS Automatic when a team needs Kubernetes but not a platform team, and when the defaults it enforces match your standards.
- Choose AKS Standard + NAP when you need control over the system pool, upgrade timing, network or add-ons, or when the control plane fee matters at the scale of many small clusters.
- Choose Container Apps when you do not need the Kubernetes API at all.

## What gets deployed

```mermaid
flowchart LR
  user([Client]) -->|HTTPS| dns[Azure DNS<br/>platform.zone]
  dns --> gw
  subgraph rg[Platform resource group: budget, tags]
    subgraph aks[AKS: NAP or Automatic<br/>Entra ID only, Azure RBAC, workload identity]
      gw[Gateway API<br/>app routing, Istio-based<br/>HTTP redirects to HTTPS]
      gw --> web[nginx-unprivileged by digest<br/>PSS restricted, HPA 2..10]
      np[NodePool apps-spot<br/>Spot first, 16 vCPU cap]
      cm[cert-manager<br/>Let's Encrypt]
      xdns[managed external-dns<br/>workload identity]
      web -. scheduled on .-> np
    end
    acr[(ACR, by digest<br/>no admin user)]
    law[Log Analytics<br/>audit + NAP events, capped]
  end
  acr -- AcrPull, kubelet identity --> aks
  xdns -- DNS Zone Contributor --> dns
  aks -. logs .-> law
```

| Path | What it does |
| --- | --- |
| [terraform/bootstrap/](terraform/bootstrap/) | One time, run by a human: Entra-only state storage, the platform resource group, the DNS zone, a budget, and **two CI identities with federated credentials** |
| [terraform/platform/](terraform/platform/) | The cluster: `aks_nap.tf` or `aks_automatic.tf`, chosen by the workspace. Shared parts: registry, workload identity, logs |
| [k8s/](k8s/) | One set of manifests for both platforms: NodePool, hardened Deployment, HPA, PDB, Gateway, DNS, TLS |
| [policy/guardrails.py](policy/guardrails.py) | Policy as code over the Terraform and the manifests, with [tests](tests/test_policy.py) proving that every rule fires |
| [ci/plan_facts.py](ci/plan_facts.py) | Deterministic plan facts and the **security approval decision** |
| [.github/workflows/ci.yml](.github/workflows/ci.yml) | The pipeline |

## The pipeline

```mermaid
flowchart LR
  pr([Pull request]) --> static[fmt, validate, tflint<br/>Checkov<br/>guardrails + tests]
  static --> plan[plan: nap and automatic<br/>OIDC, read-only identity]
  plan --> facts[plan_facts.py<br/>deterministic]
  facts --> ai[Claude Code review<br/>Read only, no Azure]
  ai --> comment[PR comment per platform]
  facts --> gate{security approval<br/>needed?}
  gate -->|yes| sec[security reviewer<br/>label, not the author]
  gate -->|no| merge([merge])
  sec --> merge
  merge --> apply[plan, then environment production<br/>required reviewers<br/>apply that exact plan]
```

What makes it a platform rather than a script:

- **No secrets anywhere.**
  - GitHub Actions federates into Entra ID.
  - Pods federate through workload identity.
  - Humans use Entra ID with Azure RBAC.
  - There is no client secret, storage key, registry password or local kubeconfig.
- **Two identities, each limited to what it does.**
  - `ci-plan` is read-only, also on master.
  - `ci-apply` trusts exactly one subject: the GitHub environment `production`, which has required reviewers.
- **Delegated RBAC with a condition.** The apply identity can create role assignments, but an
  ABAC condition limits it to three roles: AcrPull, DNS Zone Contributor and AKS RBAC Cluster
  Admin. A compromised pipeline cannot make anyone Owner.
- **Review findings become policy.** [guardrails.py](policy/guardrails.py) blocks the same
  mistakes in Terraform and in Kubernetes YAML:
  - keys, local accounts, broad or unconditioned roles, wildcard federated subjects;
  - images without a digest, containers that are not `restricted`;
  - plain-HTTP routes that serve content, NodePools without a CPU cap.
- **The approval decision is code.** `plan_facts.py` requires a security reviewer for changes
  to identity, RBAC, cluster, DNS, registry or storage, and for any warning. The model cannot
  change that decision.

## AI in this project

**The rule of the series: deterministic tools decide, the model explains.**

On every PR, Claude Code (`claude -p`, `Read` tool only) reads `facts.json` and the plan, and
writes one comment per platform:
- the approval decision with its reasons, verbatim;
- every warning, verbatim;
- who gets which role and which subject can obtain which identity;
- API exposure;
- monthly cost drivers;
- what a replacement would break.

| Risk | Control |
| --- | --- |
| The agent changes infrastructure | The AI job has no Azure credentials, `contents: read`, and `Read` as its only tool |
| Prompt injection through resource names, tags or subjects | The prompt treats all input as data. The output is a comment, and no decision depends on it |
| The model "approves" a risky change | `plan_facts.py` decides and `security-gate` enforces. The model can only recommend *more* review |
| Supply chain | The Claude Code CLI version and every GitHub Action (by SHA) are pinned |

[CLAUDE.md](CLAUDE.md) gives any agent working in this repo the same rules.

**Roadmap (not in this POC):**
- **NodePool advisor:** reads `karpenter-events` and costs from Log Analytics, then opens a PR that tunes Spot or SKU requirements, with the cost delta.
- **Upgrade readiness agent:** checks deprecated APIs and add-on compatibility before the AKS auto-upgrade window, and files an issue.
- **Golden path skill:** `new-service` produces manifests that already pass `guardrails.py`.

## Security

### ✅ Implemented

- **Identity:**
  - Entra ID only and Azure RBAC for Kubernetes, with local accounts disabled.
  - Workload identity for external-dns, bound to one service account.
  - OIDC for CI.
- **Least privilege:**
  - CI is scoped to one resource group, and the apply role can grant only three roles.
  - Each workload role is scoped to one zone or one registry.
- **Wrong-subscription guard:** `subscription_id` is explicit in the provider, and the real value lives only in git-ignored tfvars.
- **State:** Entra-only storage account (no shared keys), versioning, soft delete, lease locking.
- **Workload:** image by digest from a private registry, non-root, read-only root filesystem, all capabilities dropped, seccomp `RuntimeDefault`, Pod Security `restricted` on the namespace.
- **Edge:** HTTP only redirects, HTTPS with a Let's Encrypt certificate, Istio gateway with TLS 1.2 minimum, an optional IP allowlist for the Kubernetes API.
- **Audit:** `kube-audit-admin` and NAP events in Log Analytics.

### ⚠️ Not done in this POC: required in production

| Area | What production needs |
| --- | --- |
| Network | Private cluster or API server VNet integration with authorized ranges; private endpoints for ACR and state; a hub-and-spoke VNet, egress through a firewall |
| Detection | Defender for Containers, Azure Policy for Kubernetes on the Standard variant, image scanning in ACR |
| Data | Customer-managed keys for disks, etcd and state; host encryption |
| Reliability | Standard tier SLA for NAP; availability zones review; SLO alerts on gateway 5xx and latency (Managed Prometheus) |
| Delivery | GitOps for the manifests (Argo CD, as in #01); today `make deploy` applies them |
| Out of scope by design | Multi-region, service mesh, Container Apps as a stack |

## Cost

List prices, West Europe, December 2026, from the Azure Retail Prices API. Approximate: check
the [pricing calculator](https://azure.microsoft.com/pricing/calculator/) before relying on them.

| Item | NAP (Free tier) | Automatic |
| --- | --- | --- |
| Control plane | $0 | $0.16/h ≈ **$117/month** |
| System nodes | 1 × D2s_v5, $0.115/h ≈ $84/month | Managed, not billed |
| App nodes, 2 × D2s_v5 Spot | $0.021/h each ≈ $31/month | Same + ~$0.011/vCPU-hour fee ≈ $33/month |
| Load balancer, IP, DNS, ACR Basic, logs (capped) | ≈ $30/month | ≈ $30/month |
| **Running 24/7** | **≈ $145/month** | **≈ $210/month** |
| **An afternoon** | **≈ $1** | **≈ $2** |

Guardrails: a $50 monthly budget with actual and forecast alerts, a 16 vCPU cap per NodePool, a
system node limited to 2-4 vCPU sizes, a Log Analytics daily cap, and `make down`.

## Deploy

Prerequisites: an Azure subscription with Owner, a domain whose zone you can delegate, and
`az`, `terraform` >= 1.10, `kubectl`, `kubelogin`, `helm`, `python3`.

```bash
az login
cp terraform/bootstrap/terraform.tfvars.example terraform/bootstrap/terraform.tfvars   # subscription, zone
cp terraform/platform/terraform.tfvars.example  terraform/platform/terraform.tfvars    # same + ACME email
make bootstrap                  # once: state, CI identities, DNS zone, budget; prints name servers
# delegate the zone: NS record in the parent zone with those name servers

make up PLATFORM=nap            # plan, review, apply exactly that plan
make deploy PLATFORM=nap        # image by digest, cert-manager, manifests
make up PLATFORM=automatic && make deploy PLATFORM=automatic   # the other side, in parallel
```

For the pipeline, copy `terraform -chdir=terraform/bootstrap output github_settings` into the
repository variables. Add the `TFVARS`, `BACKEND_HCL` and `ANTHROPIC_API_KEY` secrets, and an
environment `production` with required reviewers.

## Verify

```bash
make demo PLATFORM=nap      # HTTPS 200, HTTP 301, HPA/PDB/Gateway, nodes by NodePool and capacity type
make load PLATFORM=nap      # meanwhile: kubectl get hpa,nodeclaims -A -w
```

Expected: the HPA scales from 2 to 10 pods, and NAP adds nodes from `apps-spot` with
`karpenter.sh/capacity-type=spot`. On `automatic`, the same command shows whether the custom
Spot NodePool is honoured, the one point the documentation does not settle.

## Destroy

```bash
make down PLATFORM=nap
make down PLATFORM=automatic
```

The bootstrap (state, zone, identities, budget) stays. It costs cents per month.
`terraform -chdir=terraform/bootstrap destroy` removes it.

## Trade-offs

- **The manifests are applied with `make deploy`, not by the pipeline.** Terraform owns Azure
  and the pipeline guards it. GitOps for workloads is the next step and is already shown in #01.
- **The NAP variant runs on the Free tier.** This makes the cost comparison honest. In
  production, the SLA usually justifies Standard.
- **One system node in the NAP variant** keeps the POC cheap. NAP's `system-surge` pool covers
  overflow of critical add-ons. In production you run at least two, across zones.
- **Public Kubernetes API with Entra ID.** Set `api_allowed_cidrs` to your IP. A private
  cluster is the production answer.

---

License: MIT (see [LICENSE](LICENSE)). Authors: see [CONTRIBUTORS.md](CONTRIBUTORS.md).
