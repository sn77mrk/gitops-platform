# gitops-platform

[![ci](https://github.com/sn77mrk/gitops-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/sn77mrk/gitops-platform/actions/workflows/ci.yml)
[![cluster-e2e](https://github.com/sn77mrk/gitops-platform/actions/workflows/cluster-e2e.yml/badge.svg)](https://github.com/sn77mrk/gitops-platform/actions/workflows/cluster-e2e.yml)

A small GitOps setup that shows how one service moves from a commit to a Kubernetes cluster, and how the nodes under it are prepared.

| Part | What it does |
| --- | --- |
| `app/`, `Dockerfile` | FastAPI service (`/healthz`, `/orders/{id}`, `/metrics`), non-root image |
| `k8s/base`, `k8s/overlays/{dev,prod}` | Kustomize manifests: probes, resource limits, read-only root filesystem, dropped capabilities, PodDisruptionBudget, NetworkPolicy; dev = 1 replica, prod = 3 |
| `argocd/` | AppProject, an ApplicationSet that creates `orders-api-dev` (automated sync, prune, self-heal) and `orders-api-prod` (manual sync), and an app-of-apps root; Prometheus from its Helm chart with two alert rules |
| `scripts/cluster_e2e.sh` | the whole flow on a throwaway kind cluster, run by GitHub Actions on every push |
| `ansible/` | RHEL 9 roles: `baseline` (security updates, chrony, sshd hardening, firewalld, SELinux enforcing, auditd) and `k8s_node_prereqs` (swap off, kernel modules, sysctl) |
| `.gitlab-ci.yml`, `.github/workflows/ci.yml` | yamllint, ansible-lint, pytest, kustomize + kubeconform, image build (kaniko), and a job that only bumps the **dev** image tag in Git |

## How the flow works

1. A merge to `main` runs lint, tests and manifest validation, then builds `orders-api:dev-<sha>`.
2. The `bump-dev-tag` job commits the new tag to `k8s/overlays/dev`; CI never deploys directly.
3. Argo CD sees the commit and syncs `orders-dev` automatically.
4. Production changes only through a reviewed pull request that edits `k8s/overlays/prod`; Argo CD shows the diff and a person presses Sync.

## What the cluster test checks

`scripts/cluster_e2e.sh` starts a two-node kind cluster, installs Argo CD and lets it deploy this repository. A small Git server (Gitea) runs next to the cluster, so the test can make real commits; only the repository address in the manifests is changed.

| Step | Expected | Seen in the last run |
| --- | --- | --- |
| Argo CD reads the repository | dev is deployed, prod is not | dev Healthy, prod OutOfSync and empty |
| Somebody scales dev to 4 pods by hand | Argo CD undoes it | back to 1 pod in 2 s |
| Somebody deletes the dev Service | it comes back | in 2 s |
| Argo CD installs Prometheus | it scrapes the API | target up |
| A commit changes the dev image tag | the new version goes live | 14 s after the push |
| A commit points to an image that does not exist | the old pod keeps serving, an alert fires | alert after 32 s |
| `git revert` of that commit | dev is healthy, the alert clears | 4 s after the push |
| A client calls the API during all three commits | no request fails | 735 requests, 0 failed |
| A person syncs prod | 3 replicas of the pinned version | v0.1.0, 3 of 3 |

The full table of every run is in the job summary of the `cluster-e2e` workflow. Times come from one small GitHub runner and from Argo CD looking at Git every 10 seconds (the default is minutes), so they show that the flow works, not how fast a real cluster is.

### What running it changed

- The ApplicationSet used a `templatePatch` without `goTemplate: true`. All schema checks passed, but on a real cluster Argo CD created neither the dev nor the prod application. The same test fails with the old file and passes with the new one.
- Pods now wait 5 seconds before they stop (`preStop`), so the Service has time to send traffic elsewhere during a rollout.

## Run it

```bash
bash scripts/run_all_mac.sh            # tests, lint, kustomize + kubeconform
bash scripts/run_all_mac.sh --cluster  # also the cluster test
```

Needs `kustomize` and `kubeconform` (`brew install kustomize kubeconform`); `--cluster` also needs `kind`, `kubectl`, `jq` and Docker. `KEEP=1` leaves the cluster running.

## What is verified, and what is not

Verified in CI: the cluster test above; the rendered manifests are valid for Kubernetes 1.31 and the Argo CD CRDs (kubeconform, strict); every container is locked down; prod is never auto-synced; CI never touches the prod overlay; the Ansible playbook passes `--syntax-check` and `ansible-lint` (production profile); the sshd template disables root login and passwords. 24 tests.

Not done: nothing here has run on a production or cloud cluster. The Ansible roles were never run against a real RHEL host, and `.gitlab-ci.yml` was never run on a GitLab runner (GitHub Actions runs the same checks). The image is built during the test and is not published to a registry. Alerts are visible in Prometheus only, there is no Alertmanager. No autoscaling is configured.
