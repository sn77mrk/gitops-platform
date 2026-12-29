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


def test_go_templates_are_enabled_for_the_patch():
    # Without goTemplate Argo CD ignores templatePatch, and dev is never synced by itself.
    spec = load("applicationset.yaml")["spec"]
    assert "templatePatch" in spec and spec["goTemplate"] is True
    assert spec["template"]["metadata"]["name"] == "orders-api-{{ .env }}"


def test_monitoring_is_pinned_and_limited_to_its_namespace():
    project, app = yaml.safe_load_all((ROOT / "argocd" / "monitoring.yaml").read_text())
    assert [d["namespace"] for d in project["spec"]["destinations"]] == ["monitoring"]
    source = app["spec"]["source"]
    assert source["repoURL"] in project["spec"]["sourceRepos"]
    assert source["targetRevision"].count(".") == 2, "pin an exact chart version"
    groups = source["helm"]["valuesObject"]["serverFiles"]["alerting_rules.yml"]["groups"]
    alerts = {r["alert"] for g in groups for r in g["rules"]}
    assert alerts == {"OrdersImageCannotBePulled", "OrdersApiDown"}


def test_root_app_includes_every_other_argocd_file():
    include = load("root-app.yaml")["spec"]["source"]["directory"]["include"].strip("{}").split(",")
    names = {n.removesuffix(".yaml") for n in include[:-1]} | {include[-1].split("}")[0]}
    assert names == {f.stem for f in (ROOT / "argocd").glob("*.yaml")} - {"root-app"}


def test_project_only_allows_the_two_namespaces():
    spec = load("project.yaml")["spec"]
    assert {d["namespace"] for d in spec["destinations"]} == {"orders-dev", "orders-prod"}


def test_overlay_paths_in_applicationset_exist():
    for env in ("dev", "prod"):
        assert (ROOT / "k8s" / "overlays" / env / "kustomization.yaml").exists()
