import yaml

from conftest import ROOT

REPO = "https://github.com/sn77mrk/gitops-platform.git"


def load(name):
    return yaml.safe_load((ROOT / "argocd" / name).read_text())


def test_all_argocd_resources_use_the_same_repository():
    assert REPO in load("project.yaml")["spec"]["sourceRepos"]
    assert load("applicationset.yaml")["spec"]["template"]["spec"]["source"]["repoURL"] == REPO
    assert load("root-app.yaml")["spec"]["source"]["repoURL"] == REPO


def test_prod_is_never_auto_synced():
    appset = load("applicationset.yaml")
    elements = {e["env"]: e["autoSync"] for e in appset["spec"]["generators"][0]["list"]["elements"]}
    assert elements == {"dev": "true", "prod": "false"}
    # the patch that adds `automated` is guarded by the autoSync flag
    assert 'eq .autoSync "true"' in appset["spec"]["templatePatch"]
    base_policy = appset["spec"]["template"]["spec"]["syncPolicy"]
    assert "automated" not in base_policy


def test_project_only_allows_the_two_namespaces():
    spec = load("project.yaml")["spec"]
    assert {d["namespace"] for d in spec["destinations"]} == {"orders-dev", "orders-prod"}


def test_overlay_paths_in_applicationset_exist():
    for env in ("dev", "prod"):
        assert (ROOT / "k8s" / "overlays" / env / "kustomization.yaml").exists()
