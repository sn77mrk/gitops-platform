#!/usr/bin/env bash
# Runs the checks locally; with --cluster also starts a kind cluster with Argo CD.
set -euo pipefail
cd "$(dirname "$0")/.."
export PYTHONFAULTHANDLER=1

PY=$(command -v python3.12 || command -v python3.13 || command -v python3.11 || command -v python3.10 || true)
[ -n "$PY" ] || { echo "Python 3.10+ not found"; exit 1; }
[ -d .venv ] || "$PY" -m venv .venv
# shellcheck disable=SC1091
. .venv/bin/activate
pip install -q -r requirements-dev.txt

for tool in kustomize kubeconform; do
  command -v "$tool" >/dev/null || { echo "Missing $tool: brew install $tool"; exit 1; }
done

ansible-galaxy collection install --no-deps -r ansible/requirements.yml
pytest -q
yamllint -c .yamllint .
(cd ansible && ansible-playbook --syntax-check site.yml && ansible-lint --offline site.yml)
sh scripts/validate_manifests.sh
mkdir -p results
{
  echo "# Local run"
  echo "- date: $(date -u +%FT%TZ)"
  echo "- pytest: $(pytest -q 2>&1 | tail -1)"
  echo "- kustomize + kubeconform: dev and prod valid"
} > results/REPORT.md
echo "Report: results/REPORT.md"

if [ "${1:-}" = "--cluster" ]; then
  for tool in kind kubectl docker; do command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }; done
  kind get clusters | grep -qx gitops || kind create cluster --name gitops
  kubectl create namespace argocd --dry-run=client -o yaml | kubectl apply -f -
  kubectl apply -n argocd --server-side -f https://raw.githubusercontent.com/argoproj/argo-cd/stable/manifests/install.yaml
  kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
  docker build -t ghcr.io/sn77mrk/orders-api:dev-0000000 .
  kind load docker-image ghcr.io/sn77mrk/orders-api:dev-0000000 --name gitops
  kubectl apply -f argocd/project.yaml -f argocd/applicationset.yaml
  echo "Argo CD is installed. It pulls k8s/overlays/* from GitHub, so push this repo to"
  echo "github.com/sn77mrk/gitops-platform first, then run: kubectl -n argocd get applications"
fi
