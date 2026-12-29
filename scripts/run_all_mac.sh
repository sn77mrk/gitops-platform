#!/usr/bin/env bash
# Runs the checks locally; with --cluster also runs the GitOps flow on a kind cluster.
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
  for tool in kind kubectl docker jq; do command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }; done
  bash scripts/cluster_e2e.sh
fi
