#!/usr/bin/env bash
# Runs the whole GitOps flow on a throwaway kind cluster and checks every step.
#
# The manifests are the ones in this repository. Only the repository address is
# changed: they are pushed to a small Git server (Gitea) next to the cluster, so
# the test can make real commits (a release, a bad release, a revert).
#
# Needs docker, kind, kubectl, git, curl, jq. Leaves the cluster running if KEEP=1.
set -euo pipefail
cd "$(dirname "$0")/.."

ARGOCD_VERSION=${ARGOCD_VERSION:-v3.6.7}
GITEA_VERSION=${GITEA_VERSION:-1.27.3}
CLUSTER=gitops-e2e
IMAGE=ghcr.io/sn77mrk/orders-api
OLD_TAG=dev-0000000
NEW_TAG=dev-1111111
PROD_TAG=v0.1.0
GIT_USER=e2e
GIT_PASS=throwaway-$RANDOM$RANDOM
WORK=$(mktemp -d)
RESULTS=${RESULTS:-results}
mkdir -p "$RESULTS"
REPORT=$RESULTS/CLUSTER_E2E.md
STARTED=$SECONDS

say() { printf '\n=== %s\n' "$*"; }
pass() { printf 'PASS %s\n' "$*"; echo "| $1 | $2 |" >> "$REPORT"; }
fail() { printf 'FAIL %s\n' "$*"; echo "| $1 | **FAILED** |" >> "$REPORT"; exit 1; }

cleanup() {
  code=$?
  if [ "$code" -ne 0 ]; then
    say "state at failure"
    kubectl -n argocd get applications,applicationsets -o wide || true
    kubectl get pods -A || true
    kubectl -n argocd get applications -o json | jq -r '.items[] | .metadata.name, (.status.conditions // []), (.status.operationState.message // "")' || true
  fi
  if [ "${KEEP:-0}" != 1 ]; then
    docker rm -f gitea-e2e >/dev/null 2>&1 || true
    kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true
  fi
  rm -rf "$WORK"
  exit "$code"
}
trap cleanup EXIT

# until_ok <seconds> <command...>: retry every 2 s until the command succeeds
until_ok() {
  local limit=$1; shift
  local end=$((SECONDS + limit))
  until "$@" >/dev/null 2>&1; do
    [ "$SECONDS" -lt "$end" ] || return 1
    sleep 2
  done
}
app() { kubectl -n argocd get application "$1" -o json; }
app_is() { [ "$(app "$1" | jq -r '.status.sync.status + "/" + .status.health.status')" = "$2" ]; }
revision_is() { [ "$(app "$1" | jq -r .status.sync.revision)" = "$2" ]; }
running_version() {
  kubectl -n "orders-$1" get --raw "/api/v1/namespaces/orders-$1/services/orders-api:80/proxy/healthz" | jq -r .version
}
version_is() { [ "$(running_version "$1")" = "$2" ]; }
replicas_are() { [ "$(kubectl -n "orders-$1" get deploy orders-api -o jsonpath='{.spec.replicas}/{.status.availableReplicas}')" = "$2/$2" ]; }
prom() { kubectl get --raw "/api/v1/namespaces/monitoring/services/prometheus-server:80/proxy/api/v1/$1"; }
alert_is_firing() { prom alerts | jq -e --arg a "$1" '.data.alerts[] | select(.labels.alertname == $a and .state == "firing")'; }
alert_is_gone() { ! alert_is_firing "$1"; }
target_is_up() { prom 'query?query=up%7Bnamespace%3D%22orders-dev%22%7D' | jq -e '.data.result | length > 0 and all(.value[1] == "1")'; }
bad_pod_exists() {
  kubectl -n orders-dev get pods -o json |
    jq -e '.items[].status.containerStatuses[]? | select(.state.waiting.reason | IN("ErrImagePull", "ImagePullBackOff"))'
}
# edit <sed expression> <file>: "sed -i" is different on Linux and macOS
edit() { sed "$1" "$2" > "$WORK/edited" && cat "$WORK/edited" > "$2"; }
set_dev_tag() { edit "s/newTag: .*/newTag: $1/" "$WORK/repo/k8s/overlays/dev/kustomization.yaml"; }
push() { git -C "$WORK/repo" push -q origin HEAD:main; git -C "$WORK/repo" rev-parse HEAD; }

{
  echo "# Cluster run"
  echo
  echo "kind $(kind version | awk '{print $2}'), Argo CD $ARGOCD_VERSION, $(date -u +%FT%TZ)"
  echo
  echo "| Check | Result |"
  echo "| --- | --- |"
} > "$REPORT"

say "cluster and images"
kind create cluster --name "$CLUSTER" --config scripts/kind.yaml --wait 120s
for tag in $OLD_TAG $NEW_TAG $PROD_TAG; do
  docker build -q --build-arg "APP_VERSION=$tag" -t "$IMAGE:$tag" .
done
kind load docker-image --name "$CLUSTER" "$IMAGE:$OLD_TAG" "$IMAGE:$NEW_TAG" "$IMAGE:$PROD_TAG"

say "Git server"
docker run -d --name gitea-e2e --network kind -p 127.0.0.1:3000:3000 \
  -e GITEA__security__INSTALL_LOCK=true -e GITEA__server__ROOT_URL=http://gitea-e2e:3000/ \
  "gitea/gitea:$GITEA_VERSION" >/dev/null
until_ok 90 curl -fsS http://127.0.0.1:3000/api/healthz
docker exec -u git gitea-e2e gitea admin user create --username "$GIT_USER" --password "$GIT_PASS" \
  --email e2e@example.invalid --must-change-password=false
curl -fsS -o /dev/null -u "$GIT_USER:$GIT_PASS" -H 'Content-Type: application/json' \
  -d '{"name":"gitops-platform"}' http://127.0.0.1:3000/api/v1/user/repos
git init -q -b main "$WORK/repo"
git ls-files -z | tar --null -T - -cf - | tar -xf - -C "$WORK/repo"
git -C "$WORK/repo" config user.name e2e
git -C "$WORK/repo" config user.email e2e@example.invalid
git -C "$WORK/repo" remote add origin "http://$GIT_USER:$GIT_PASS@127.0.0.1:3000/$GIT_USER/gitops-platform.git"
for f in "$WORK"/repo/argocd/*.yaml; do
  edit "s#https://github.com/sn77mrk/gitops-platform.git#http://gitea-e2e:3000/$GIT_USER/gitops-platform.git#" "$f"
done
git -C "$WORK/repo" add -A
git -C "$WORK/repo" commit -qm "Manifests under test"
push

say "Argo CD"
kubectl create namespace argocd
kubectl apply -n argocd --server-side --force-conflicts \
  -f "https://raw.githubusercontent.com/argoproj/argo-cd/$ARGOCD_VERSION/manifests/install.yaml" >/dev/null
# look at Git every 10 s instead of every few minutes, to keep the test short
kubectl -n argocd patch configmap argocd-cm --type merge \
  -p '{"data":{"timeout.reconciliation":"10s","timeout.reconciliation.jitter":"0s"}}'
kubectl -n argocd rollout restart deploy/argocd-repo-server statefulset/argocd-application-controller
kubectl -n argocd rollout status deploy/argocd-repo-server --timeout=300s
kubectl -n argocd rollout status statefulset/argocd-application-controller --timeout=300s
kubectl -n argocd rollout status deploy/argocd-applicationset-controller --timeout=300s
kubectl apply -f "$WORK/repo/argocd/root-app.yaml"

say "1. dev is deployed from Git, prod waits"
until_ok 240 app_is orders-api-dev Synced/Healthy || fail "dev is deployed automatically"
until_ok 30 version_is dev $OLD_TAG || fail "dev is deployed automatically"
pass "dev is deployed automatically from Git" "version $(running_version dev), Synced / Healthy"
[ "$(app orders-api-prod | jq -r .status.sync.status)" = OutOfSync ] || fail "prod waits for a person"
if kubectl get namespace orders-prod >/dev/null 2>&1; then fail "prod waits for a person"; fi
pass "prod is not deployed until a person syncs it" "OutOfSync, no namespace yet"

say "2. manual changes in dev are undone"
kubectl -n orders-dev scale deploy/orders-api --replicas=4
t=$SECONDS
until_ok 90 replicas_are dev 1 || fail "a manual scale is undone"
pass "a manual scale to 4 replicas is undone" "back to 1 in $((SECONDS - t)) s"
kubectl -n orders-dev delete service orders-api
t=$SECONDS
until_ok 90 version_is dev $OLD_TAG || fail "a deleted Service comes back"
pass "a deleted Service comes back" "in $((SECONDS - t)) s"

say "3. Prometheus (Helm chart, also installed by Argo CD) sees the service"
until_ok 300 app_is prometheus Synced/Healthy || fail "Prometheus is healthy"
until_ok 90 target_is_up || fail "Prometheus scrapes orders-api"
pass "Prometheus is installed by Argo CD and scrapes the service" "target up"

say "4. release, bad release and revert, with traffic all the time"
kubectl run probe --image="$IMAGE:$PROD_TAG" --restart=Never --command -- python -u -c '
import json, signal, sys, time, urllib.request
ok = bad = 0
last = None
versions = []
def stop(*_):
    print(json.dumps({"ok": ok, "failed": bad, "versions": versions, "last": last}))
    sys.exit(0)
signal.signal(signal.SIGTERM, stop)
while True:
    try:
        with urllib.request.urlopen("http://orders-api.orders-dev/healthz", timeout=2) as r:
            v = json.load(r)["version"]
        ok += 1
        last = v
        if v not in versions:  # both versions answer for a moment during a rolling update
            versions.append(v)
    except Exception as e:
        bad += 1
        print("request failed:", e, file=sys.stderr)
    time.sleep(0.1)
'
kubectl wait --for=condition=Ready pod/probe --timeout=60s

set_dev_tag $NEW_TAG
git -C "$WORK/repo" commit -qam "ci: dev image tag $NEW_TAG"
rev=$(push); t=$SECONDS
until_ok 120 version_is dev $NEW_TAG || fail "a commit is released to dev"
until_ok 60 revision_is orders-api-dev "$rev" || fail "a commit is released to dev"
pass "a commit with a new tag is released to dev" "live $((SECONDS - t)) s after the push"
until_ok 60 app_is orders-api-dev Synced/Healthy || fail "the release becomes healthy"

set_dev_tag dev-does-not-exist
git -C "$WORK/repo" commit -qam "ci: dev image tag that was never built"
push
until_ok 120 bad_pod_exists || fail "the bad release is attempted"
version_is dev $NEW_TAG || fail "the old version keeps serving"
pass "a release with a missing image does not replace the running one" "still serving $(running_version dev)"
t=$SECONDS
until_ok 180 alert_is_firing OrdersImageCannotBePulled || fail "an alert fires"
pass "Prometheus alert OrdersImageCannotBePulled fires" "$((SECONDS - t)) s after the pod got stuck"

git -C "$WORK/repo" revert --no-edit HEAD >/dev/null
rev=$(push); t=$SECONDS
until_ok 60 revision_is orders-api-dev "$rev" || fail "git revert repairs dev"
until_ok 120 app_is orders-api-dev Synced/Healthy || fail "git revert repairs dev"
version_is dev $NEW_TAG || fail "git revert repairs dev"
pass "git revert repairs dev" "Healthy $((SECONDS - t)) s after the push"
until_ok 180 alert_is_gone OrdersImageCannotBePulled || fail "the alert clears"
pass "the alert clears by itself" "yes"

kubectl exec probe -- python -c 'import os, signal; os.kill(1, signal.SIGTERM)' || true
kubectl wait --for=jsonpath='{.status.phase}'=Succeeded pod/probe --timeout=60s
kubectl logs probe | tee "$RESULTS/probe.log"
summary=$(kubectl logs probe | grep '^{' | tail -1)
[ "$(jq -r .failed <<<"$summary")" = 0 ] || fail "no request fails during the releases"
[ "$(jq -r '.versions | join(",")' <<<"$summary")" = "$OLD_TAG,$NEW_TAG" ] || fail "only the two good versions are served"
[ "$(jq -r .last <<<"$summary")" = "$NEW_TAG" ] || fail "only the two good versions are served"
pass "no request fails during release, bad release and revert" "$(jq -r .ok <<<"$summary") requests, 0 failed"

say "5. a person syncs prod"
kubectl -n argocd patch application orders-api-prod --type merge \
  -p '{"operation":{"initiatedBy":{"username":"release-manager"},"sync":{}}}'
until_ok 180 app_is orders-api-prod Synced/Healthy || fail "prod is deployed by a manual sync"
replicas_are prod 3 || fail "prod is deployed by a manual sync"
version_is prod $PROD_TAG || fail "prod is deployed by a manual sync"
pass "prod is deployed by a manual sync" "version $(running_version prod), 3 replicas"

printf '\nTotal: %s s\n' "$((SECONDS - STARTED))" >> "$REPORT"
cat "$REPORT"
