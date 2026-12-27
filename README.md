# gitops-platform

[![ci](https://github.com/sn77mrk/gitops-platform/actions/workflows/ci.yml/badge.svg)](https://github.com/sn77mrk/gitops-platform/actions/workflows/ci.yml)

A small GitOps setup that shows how one service moves from a commit to a Kubernetes cluster, and how the nodes under it are prepared.

| Part | What it does |
| --- | --- |
| `app/`, `Dockerfile` | FastAPI service (`/healthz`, `/orders/{id}`), non-root image |
| `k8s/base`, `k8s/overlays/{dev,prod}` | Kustomize manifests: probes, resource limits, read-only root filesystem, dropped capabilities, PodDisruptionBudget, NetworkPolicy; dev = 1 replica, prod = 3 |
| `argocd/` | AppProject, an ApplicationSet that creates `orders-api-dev` (automated sync, prune, self-heal) and `orders-api-prod` (manual sync), and an app-of-apps root |
| `ansible/` | RHEL 9 roles: `baseline` (security updates, chrony, sshd hardening, firewalld, SELinux enforcing, auditd) and `k8s_node_prereqs` (swap off, kernel modules, sysctl) |
| `.gitlab-ci.yml`, `.github/workflows/ci.yml` | yamllint, ansible-lint, pytest, kustomize + kubeconform, image build (kaniko), and a job that only bumps the **dev** image tag in Git |

## How the flow works

1. A merge to `main` runs lint, tests and manifest validation, then builds `orders-api:dev-<sha>`.
2. The `bump-dev-tag` job commits the new tag to `k8s/overlays/dev`; CI never deploys directly.
3. Argo CD sees the commit and syncs `orders-dev` automatically.
4. Production changes only through a reviewed pull request that edits `k8s/overlays/prod`; Argo CD shows the diff and a person presses Sync.

## Run it

```bash
bash scripts/run_all_mac.sh            # tests, lint, kustomize + kubeconform
bash scripts/run_all_mac.sh --cluster  # also kind + Argo CD (push the repo to GitHub first)
```

Needs `kustomize` and `kubeconform` (`brew install kustomize kubeconform`); `--cluster` also needs `kind`, `kubectl`, Docker.

## What is verified, and what is not

Verified in CI and by the tests: the rendered manifests are valid for Kubernetes 1.31 and the Argo CD CRDs (kubeconform, strict), every container is locked down, prod is never auto-synced, CI never touches the prod overlay, the Ansible playbook passes `--syntax-check` and `ansible-lint` (production profile), and the sshd template disables root login and passwords. 20 tests.

Not done: the Ansible roles were never run against a real RHEL host, `.gitlab-ci.yml` was never run on a GitLab runner (the GitHub Actions workflow runs the same checks), and the Argo CD part has not been run on a cluster until you run `--cluster`. The image registry path `ghcr.io/sn77mrk/orders-api` is a placeholder. No autoscaling is configured.
