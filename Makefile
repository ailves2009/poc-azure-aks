# poc-azure-aks: one command per step. PLATFORM=nap (default) or PLATFORM=automatic.
# Prerequisites: az (logged in), terraform >= 1.10, kubectl, kubelogin, helm, python >= 3.11.

SHELL := /bin/bash
.SHELLFLAGS := -euo pipefail -c
.DEFAULT_GOAL := help

PLATFORM ?= nap
CERT_MANAGER_VERSION := v1.21.3

BOOT     := terraform -chdir=terraform/bootstrap
TF       := terraform -chdir=terraform/platform
VENV     := .venv
PY       := $(VENV)/bin/python
ENVFILE  := .env.$(PLATFORM)
LOAD_ENV := set -a; source $(ENVFILE); set +a
export KUBECONFIG := $(CURDIR)/.kube/$(PLATFORM)

.PHONY: help
help: ## Show targets
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

$(VENV)/.ok: requirements-dev.txt
	python3 -m venv $(VENV)
	$(VENV)/bin/pip install -q -r requirements-dev.txt
	touch $@

.PHONY: check-login
check-login:
	@az account show --query '{subscription:name, user:user.name}' -o tsv

# --- one-time foundation (Owner) --------------------------------------------------

.PHONY: bootstrap
bootstrap: check-login ## One-time: state, CI identities, DNS zone, budget (local state)
	$(BOOT) init -input=false
	$(BOOT) plan -input=false -out=tfplan
	$(BOOT) apply -input=false tfplan
	rm -f terraform/bootstrap/tfplan
	$(BOOT) output -raw backend_hcl > terraform/platform/backend.hcl
	@echo "Next: delegate the zone (NS record in the parent zone):"
	$(BOOT) output dns_name_servers

# --- platform: plan, apply, deploy ------------------------------------------------

.PHONY: init
init: check-login
	$(TF) init -input=false -backend-config=backend.hcl >/dev/null
	$(TF) workspace select -or-create $(PLATFORM)

.PHONY: plan
plan: init ## terraform plan for PLATFORM (saved to terraform/platform/tfplan)
	$(TF) plan -input=false -out=tfplan

.PHONY: up
up: plan ## Create the cluster for PLATFORM (applies exactly the reviewed plan)
	$(TF) apply -input=false tfplan
	rm -f terraform/platform/tfplan
	$(MAKE) --no-print-directory env

.PHONY: env
env: ## Write .env.PLATFORM from terraform outputs (names and IDs, no secrets)
	$(TF) output -json app_env | python3 -c 'import json,sys; [print(f"{k}={v}") for k,v in json.load(sys.stdin).items()]' > $(ENVFILE)
	@cat $(ENVFILE)

.PHONY: image
image: ## Import nginx-unprivileged into the private registry, by digest
	$(LOAD_ENV); az acr import --name "$$ACR_NAME" --force \
	  --source "docker.io/nginxinc/nginx-unprivileged@$$NGINX_DIGEST" --image nginx-unprivileged:pinned

.PHONY: kubeconfig
kubeconfig:
	@mkdir -p .kube
	$(LOAD_ENV); az aks get-credentials -g "$$RESOURCE_GROUP" -n "$$CLUSTER_NAME" --file "$$KUBECONFIG" --overwrite-existing
	kubelogin convert-kubeconfig -l azurecli # Entra ID token, no local admin credentials

.PHONY: deploy
deploy: venv image kubeconfig ## cert-manager + the app, the same manifests on both platforms
	helm upgrade --install cert-manager oci://quay.io/jetstack/charts/cert-manager --version $(CERT_MANAGER_VERSION) \
	  --namespace cert-manager --create-namespace -f k8s/cert-manager-values.yaml --wait
	$(LOAD_ENV); kubectl kustomize k8s \
	  | $(PY) -c 'import os,string,sys; sys.stdout.write(string.Template(sys.stdin.read()).substitute(os.environ))' \
	  | kubectl apply -f -
	@echo "DNS and the certificate take a few minutes: kubectl -n web get gateway,certificate"

.PHONY: demo
demo: ## HTTPS check, autoscaling objects, which nodes NAP created (Spot or not)
	$(LOAD_ENV); curl -sSI "https://$$APP_HOSTNAME" | head -1; curl -sI "http://$$APP_HOSTNAME" | grep -iE '^(HTTP|location)'
	kubectl -n web get deploy,hpa,pdb,gateway,httproute,certificate
	kubectl get nodepools
	kubectl get nodes -L karpenter.sh/nodepool,karpenter.sh/capacity-type,node.kubernetes.io/instance-type

.PHONY: load
load: ## 2 minutes of HTTPS load; watch `kubectl get hpa,nodeclaims -A -w` in another terminal
	$(LOAD_ENV); timeout 120 bash -c 'seq 1 1000000 | xargs -P 64 -I{} curl -s -o /dev/null "https://$$APP_HOSTNAME/"' || true

.PHONY: venv
venv: $(VENV)/.ok

.PHONY: lint
lint: venv ## Everything CI runs, offline
	for d in bootstrap platform; do \
	  terraform -chdir=terraform/$$d fmt -check -recursive; \
	  terraform -chdir=terraform/$$d init -backend=false -input=false >/dev/null; \
	  terraform -chdir=terraform/$$d validate; \
	  (cd terraform/$$d && tflint --init >/dev/null && tflint --format compact); \
	done
	$(VENV)/bin/ruff check . && $(VENV)/bin/ruff format --check .
	$(PY) policy/guardrails.py
	$(VENV)/bin/pytest -q
	kubectl kustomize k8s > /dev/null
	@command -v checkov >/dev/null && checkov -d terraform --framework terraform --compact --quiet || echo "checkov not installed: skipped (runs in CI)"

.PHONY: down
down: init ## Destroy the cluster for PLATFORM (Gateway first, so DNS records and the LB go)
	-$(LOAD_ENV); kubectl delete namespace web --ignore-not-found --wait=true --timeout=180s
	$(TF) destroy -input=false
	rm -f $(ENVFILE) .kube/$(PLATFORM)
