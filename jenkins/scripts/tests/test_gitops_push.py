"""Paths of the GitOps push that a normal release never takes.

Each test builds a bare origin repository with a production branch, clones it
the way the release job checks it out, and runs publish-gitops.sh against a fake kubectl
(fake_kubectl.py) that answers like Argo CD and the Rollout for whatever the branch holds.
"""

import json
import os
import shutil
import subprocess
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
VALUES = "gitops/charts/weather-app/values-production.yaml"
PREVIOUS = "production-v5.0.1"
NEW = "production-v5.0.2"


def git(*args, cwd):
    return subprocess.run(
        ["git", *args], cwd=cwd, check=True, capture_output=True, text=True
    ).stdout.strip()


def values_text(tag):
    return f'# Jenkins changes only this release-state file on the production branch.\nimage:\n  tag: "{tag}"\n'


def commit_values(work, tag, message):
    Path(work, VALUES).write_text(values_text(tag), encoding="utf-8")
    git("add", VALUES, cwd=work)
    git("commit", "--quiet", "-m", message, cwd=work)
    git("push", "--quiet", "origin", "HEAD:production", cwd=work)


@pytest.fixture(name="release")
def fixture_release(tmp_path):
    """A bare origin with production at PREVIOUS, and a Jenkins-style workspace cloned from it."""
    origin = tmp_path / "origin.git"
    seed = tmp_path / "seed"
    workspace = tmp_path / "workspace"
    bin_dir = tmp_path / "bin"
    git("init", "--quiet", "--bare", "--initial-branch=production", str(origin), cwd=tmp_path)

    git("init", "--quiet", "--initial-branch=production", str(seed), cwd=tmp_path)
    for name in ("publish-gitops.sh", "update-release.py", "wait-for-argocd.sh"):
        target = seed / "jenkins/scripts" / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(SCRIPTS / name, target)
    (seed / VALUES).parent.mkdir(parents=True)
    (seed / VALUES).write_text(values_text(PREVIOUS), encoding="utf-8")
    git("add", ".", cwd=seed)
    git("-c", "user.name=Seed", "-c", "user.email=seed@example.org",
        "commit", "--quiet", "-m", "Seed", cwd=seed)
    git("remote", "add", "origin", str(origin), cwd=seed)
    git("push", "--quiet", "origin", "production", cwd=seed)

    # Jenkins checks out the pushed commit detached; the branch comes from the environment.
    git("clone", "--quiet", "--branch", "production", str(origin), str(workspace), cwd=tmp_path)
    git("checkout", "--quiet", "--detach", cwd=workspace)

    bin_dir.mkdir()
    (bin_dir / "kubectl").symlink_to(Path(__file__).with_name("fake_kubectl.py"))
    scenario_file = tmp_path / "scenario.json"

    def run(tag=NEW, environment="production", **scenario):
        scenario_file.write_text(json.dumps({"origin": str(origin), **scenario}), encoding="utf-8")
        env = {
            **os.environ,
            "PATH": f"{bin_dir}:{os.environ['PATH']}",
            "FAKE_KUBECTL_SCENARIO": str(scenario_file),
            "RELEASE_BRANCH": "production",
            "GITLAB_USERNAME": "oauth2",
            "GITLAB_TOKEN": "not-used-with-a-local-origin",
            "ARGOCD_WAIT_ATTEMPTS": "3",
            "ARGOCD_WAIT_SECONDS": "0",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_NOSYSTEM": "1",
        }
        return subprocess.run(
            [str(workspace / "jenkins/scripts/publish-gitops.sh"), environment, tag],
            cwd=workspace, env=env, capture_output=True, text=True, check=False,
        )

    class Release:
        def __init__(self):
            self.origin, self.seed, self.workspace, self.run = origin, seed, workspace, run
            self.bin_dir = bin_dir

        def production_tag(self):
            return git("show", f"production:{VALUES}", cwd=origin).split('"')[1]

        def production_subjects(self):
            return git("log", "--format=%s", "production", cwd=origin).splitlines()

        def other_change(self, tag=None):
            """Land a commit on production after Jenkins checked out (another merge or release)."""
            git("-c", "user.name=Other", "-c", "user.email=other@example.org", "pull", "--quiet",
                "origin", "production", cwd=seed)
            if tag:
                commit_values(seed, tag, f"Deploy {tag} from another build")
            else:
                (seed / "README.txt").write_text("unrelated\n", encoding="utf-8")
                git("add", "README.txt", cwd=seed)
                git("-c", "user.name=Other", "-c", "user.email=other@example.org",
                    "commit", "--quiet", "-m", "Unrelated change", cwd=seed)
                git("push", "--quiet", "origin", "HEAD:production", cwd=seed)

    git("config", "user.name", "Seed", cwd=seed)
    git("config", "user.email", "seed@example.org", cwd=seed)
    return Release()


def test_plain_release(release):
    result = release.run()
    assert result.returncode == 0, result.stderr
    assert release.production_tag() == NEW
    assert release.production_subjects()[0] == f"Deploy {NEW} to production, replacing {PREVIOUS}"
    assert "Promotion to production completed through Argo CD" in result.stdout


def land_before_push(release, tag=None):
    """Make the next push lose a race: a pre-push hook lands another commit on production first."""
    hook = release.workspace / ".git/hooks/pre-push"
    flag = release.workspace.parent / "landed"
    change = (f'printf \'%s\' {repr(values_text(tag))} > {VALUES} && git add {VALUES} && '
              f'git commit -q -m "Deploy {tag} from another build"' if tag else
              'echo unrelated > README.txt && git add README.txt && git commit -q -m "Unrelated change"')
    hook.write_text(f"""#!/bin/sh
[ -e {flag} ] && exit 0
touch {flag}
# Hooks run with GIT_DIR and friends set for the pushing repository.
unset $(git rev-parse --local-env-vars)
cd {release.seed} && git pull -q origin production && {change} && git push -q origin HEAD:production
""", encoding="utf-8")
    hook.chmod(0o755)


def test_production_moved_without_conflict_rebases_and_pushes(release):
    land_before_push(release)
    result = release.run()
    assert result.returncode == 0, result.stderr
    assert "rebasing onto the current production" in result.stderr
    assert release.production_subjects()[:2] == [f"Deploy {NEW} to production, replacing {PREVIOUS}", "Unrelated change"]


def test_change_that_landed_before_the_fetch_is_kept(release):
    release.other_change()
    result = release.run()
    assert result.returncode == 0, result.stderr
    assert release.production_subjects()[:2] == [f"Deploy {NEW} to production, replacing {PREVIOUS}", "Unrelated change"]


def test_rebase_conflict_stops_and_leaves_production_alone(release):
    land_before_push(release, tag="production-v5.0.9")
    result = release.run()
    assert result.returncode == 1
    assert "rebase onto production conflicts" in result.stderr
    assert f"{NEW} was not published; production is unchanged" in result.stderr
    # Production holds the other build's release, not ours, and no rebase is left behind.
    assert release.production_tag() == "production-v5.0.9"
    assert not list(release.workspace.parent.glob("**/rebase-merge"))


def test_newer_release_is_never_replaced_by_an_older_one(release):
    release.other_change(tag="production-v5.0.9")
    before = git("rev-parse", "production", cwd=release.origin)
    result = release.run()
    assert result.returncode == 1
    assert "production-v5.0.9 is newer than production-v5.0.2" in result.stderr
    assert git("rev-parse", "production", cwd=release.origin) == before


def test_newer_synced_commit_that_contains_ours_counts(release):
    result = release.run(land_on_first_call=True)
    assert result.returncode == 0, result.stderr
    synced = git("rev-parse", "production", cwd=release.origin)
    ours = git("rev-parse", "production~1", cwd=release.origin)
    assert f"Argo CD deployed revision {synced} (contains {ours})" in result.stdout


def test_synced_commit_without_ours_is_not_accepted(release):
    stale = git("rev-parse", "production", cwd=release.origin)
    result = release.run(stale_revision=stale)
    # The stale commit runs the previous release: never reported as ours. The rollback then waits
    # for its own commit, which the stale picture does not contain either.
    assert result.returncode == 1
    assert "Argo CD did not complete revision" in result.stderr
    assert "Argo CD deployed revision" not in result.stdout


def test_failed_rollout_pushes_a_rollback(release):
    result = release.run(bad_tags=[NEW])
    assert result.returncode == 1
    assert "Rollout weather-app is Degraded" in result.stderr
    assert "publishing a GitOps rollback" in result.stderr
    assert f"{NEW} failed and Argo CD rolled back" in result.stderr
    assert release.production_tag() == PREVIOUS
    assert release.production_subjects()[:2] == [
        f"Rollback failed deployment of {NEW} to production",
        f"Deploy {NEW} to production, replacing {PREVIOUS}",
    ]


def test_failed_sync_pushes_a_rollback(release):
    result = release.run(sync_failed=[NEW])
    assert result.returncode == 1
    assert "Argo CD sync failed for revision" in result.stderr
    assert release.production_tag() == PREVIOUS


def test_rollback_rebases_when_production_moved_meanwhile(release):
    # Another change lands while Argo CD runs the failing release; the rollback must still go out.
    result = release.run(bad_tags=[NEW], land_on_first_call=True)
    assert result.returncode == 1
    assert "rebasing onto the current production" in result.stderr
    assert f"{NEW} failed and Argo CD rolled back" in result.stderr
    assert release.production_tag() == PREVIOUS
    assert release.production_subjects()[0] == f"Rollback failed deployment of {NEW} to production"
    assert "Another change on production" in release.production_subjects()


def test_only_production_may_publish(release):
    result = release.run()
    assert result.returncode == 0
    env_result = subprocess.run(
        [str(release.workspace / "jenkins/scripts/publish-gitops.sh"), "production", NEW],
        cwd=release.workspace, capture_output=True, text=True, check=False,
        env={**os.environ, "PATH": f"{release.bin_dir}:{os.environ['PATH']}",
             "RELEASE_BRANCH": "development", "GITLAB_USERNAME": "x", "GITLAB_TOKEN": "x"},
    )
    assert env_result.returncode == 1
    assert "only allowed from the production branch" in env_result.stderr


@pytest.mark.parametrize("tag", ["production-v5", "tested-v5.0.2", "production-v5.0.2;rm"])
def test_update_release_refuses_bad_tags(tmp_path, tag):
    values = tmp_path / "values.yaml"
    values.write_text(values_text(PREVIOUS), encoding="utf-8")
    result = subprocess.run(
        ["python3", str(SCRIPTS / "update-release.py"), "production", str(values), tag],
        capture_output=True, text=True, check=False,
    )
    assert result.returncode != 0
    assert values.read_text(encoding="utf-8") == values_text(PREVIOUS)


def test_odd_replica_count_from_the_hpa_is_accepted(release):
    result = release.run(replicas=5, pods=["node-a", "node-a", "node-a", "node-b", "node-b"])
    assert result.returncode == 0, result.stderr


def test_pods_all_on_one_node_are_not_a_finished_release(release):
    result = release.run(pods=["node-a", "node-a", "node-a", "node-b"])
    assert result.returncode == 1
    assert "expected 4 over two nodes, at least 2 each" in result.stderr
