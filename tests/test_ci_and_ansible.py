import shutil
import subprocess

import pytest
import yaml

from conftest import ROOT


def test_gitlab_ci_jobs_use_declared_stages_and_known_needs():
    ci = yaml.safe_load((ROOT / ".gitlab-ci.yml").read_text())
    stages = ci["stages"]
    jobs = {k: v for k, v in ci.items() if isinstance(v, dict) and "stage" in v}
    assert jobs, "no jobs found"
    for name, job in jobs.items():
        assert job["stage"] in stages, name
        for need in job.get("needs", []):
            assert need in jobs, f"{name} needs unknown job {need}"
            assert stages.index(jobs[need]["stage"]) < stages.index(job["stage"]), name


def test_ci_never_touches_the_prod_overlay():
    ci = yaml.safe_load((ROOT / ".gitlab-ci.yml").read_text())
    scripts = [line for job in ci.values() if isinstance(job, dict) for line in job.get("script", [])]
    assert scripts and not any("overlays/prod" in line for line in scripts)


def test_deploy_jobs_only_run_on_default_branch():
    ci = yaml.safe_load((ROOT / ".gitlab-ci.yml").read_text())
    for name in ("build-image", "bump-dev-tag"):
        assert "CI_DEFAULT_BRANCH" in str(ci[name]["rules"])


@pytest.mark.skipif(shutil.which("ansible-playbook") is None, reason="ansible not installed")
def test_playbook_syntax():
    r = subprocess.run(["ansible-playbook", "--syntax-check", "site.yml"], cwd=ROOT / "ansible",
                       capture_output=True, text=True)
    assert r.returncode == 0, r.stdout + r.stderr


def test_sshd_hardening_template_disables_root_and_passwords():
    from jinja2 import Template

    tpl = (ROOT / "ansible/roles/baseline/templates/50-hardening.conf.j2").read_text()
    out = Template(tpl).render(baseline_ssh_allow_users=["ansible", "ops"])
    assert "PermitRootLogin no" in out
    assert "PasswordAuthentication no" in out
    assert "AllowUsers ansible ops" in out


def test_swap_regex_comments_only_active_swap_lines():
    import re

    tasks = yaml.safe_load((ROOT / "ansible/roles/k8s_node_prereqs/tasks/main.yml").read_text())
    rule = next(t for t in tasks if t["name"].startswith("Remove swap"))["ansible.builtin.replace"]
    fstab = "/dev/mapper/rhel-root / xfs defaults 0 0\n/dev/mapper/rhel-swap none swap defaults 0 0\n# /dev/old swap swap defaults 0 0\n"
    new = re.sub(rule["regexp"], rule["replace"].replace("\\1", "\\1"), fstab, flags=re.M)
    assert "# /dev/mapper/rhel-swap none swap defaults 0 0" in new
    assert "/dev/mapper/rhel-root / xfs defaults 0 0" in new
    assert "## /dev/old" not in new
