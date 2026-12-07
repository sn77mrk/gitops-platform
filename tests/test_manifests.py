import shutil
import subprocess

import pytest
import yaml

from conftest import ROOT

needs_kustomize = pytest.mark.skipif(shutil.which("kustomize") is None, reason="kustomize not installed")


def render(env):
    out = subprocess.run(
        ["kustomize", "build", str(ROOT / "k8s" / "overlays" / env)],
        check=True, capture_output=True, text=True,
    ).stdout
    return [d for d in yaml.safe_load_all(out) if d]


@needs_kustomize
@pytest.mark.parametrize("env,replicas", [("dev", 1), ("prod", 3)])
def test_overlay_replicas_and_namespace(env, replicas):
    docs = render(env)
    dep = next(d for d in docs if d["kind"] == "Deployment")
    assert dep["spec"]["replicas"] == replicas
    assert dep["metadata"]["namespace"] == f"orders-{env}"
    env_vars = dep["spec"]["template"]["spec"]["containers"][0]["env"]
    assert {"name": "APP_ENV", "value": env} in env_vars


@needs_kustomize
@pytest.mark.parametrize("env", ["dev", "prod"])
def test_every_container_is_locked_down(env):
    for d in render(env):
        if d["kind"] != "Deployment":
            continue
        pod = d["spec"]["template"]["spec"]
        assert pod["securityContext"]["runAsNonRoot"] is True
        for c in pod["containers"]:
            sc = c["securityContext"]
            assert sc["allowPrivilegeEscalation"] is False
            assert sc["readOnlyRootFilesystem"] is True
            assert sc["capabilities"]["drop"] == ["ALL"]
            assert "readinessProbe" in c and "livenessProbe" in c
            assert "memory" in c["resources"]["limits"]


@needs_kustomize
def test_images_are_pinned_to_a_tag_not_latest():
    for env in ("dev", "prod"):
        for d in render(env):
            if d["kind"] == "Deployment":
                image = d["spec"]["template"]["spec"]["containers"][0]["image"]
                assert not image.endswith(":latest"), image


@needs_kustomize
def test_pdb_and_network_policy_follow_the_namespace():
    kinds = {d["kind"] for d in render("prod")}
    assert {"PodDisruptionBudget", "NetworkPolicy", "Service", "Namespace"} <= kinds


@pytest.mark.skipif(shutil.which("kubeconform") is None or shutil.which("kustomize") is None,
                    reason="kubeconform/kustomize not installed")
def test_kubeconform_accepts_rendered_manifests():
    for env in ("dev", "prod"):
        rendered = subprocess.run(["kustomize", "build", str(ROOT / "k8s" / "overlays" / env)],
                                  check=True, capture_output=True, text=True).stdout
        r = subprocess.run(["kubeconform", "-strict", "-kubernetes-version", "1.31.0", "-"],
                           input=rendered, capture_output=True, text=True)
        assert r.returncode == 0, r.stdout + r.stderr
