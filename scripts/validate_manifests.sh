#!/bin/sh
# Render every overlay and validate it (and the Argo CD resources) against Kubernetes / CRD schemas.
set -eu
cd "$(dirname "$0")/.."
CRDS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
for env in dev prod; do
  kustomize build "k8s/overlays/$env" | kubeconform -strict -summary -kubernetes-version 1.31.0 -
done
kubeconform -strict -summary -kubernetes-version 1.31.0 \
  -schema-location default -schema-location "$CRDS" argocd/
