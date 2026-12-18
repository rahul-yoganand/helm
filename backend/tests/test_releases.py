"""End to end in throwaway repos: the real board scripts, git and `helm` command, a bare
"GitHub", and a stand-in `gh` that knows PR bases. Run from backend/:
python -m unittest discover tests"""
import json
import os
import pty
import subprocess
import tempfile
import unittest
from pathlib import Path

from fastapi import HTTPException

from app.api import routes
from app.core import registry, releases
from app.core.config import settings

HELM = Path(__file__).resolve().parents[2]

# PRs are JSON files; `merge` squashes into the PR's base on the remote like GitHub does.
FAKE_GH = r'''#!/usr/bin/env python3
import json, os, subprocess, sys, tempfile
from pathlib import Path
store = Path(os.environ["FAKE_GH"]); a = sys.argv[1:]
def arg(n): return a[a.index(n) + 1] if n in a else None
def f(b): return store / (b.replace("/", "_") + ".json")
open(store / "log", "a").write(" ".join(x for x in a if "\n" not in x) + "\n")
if a[0] == "--version": sys.exit(0)
if a[:2] == ["release", "create"]:
    (store / "notes").write_text(sys.stdin.read()); sys.exit(0)
b = arg("--head") or a[2]
if a[1] == "create":
    f(b).write_text(json.dumps({"url": "pr/" + b, "state": "OPEN", "baseRefName": arg("--base")})); print("pr/" + b)
elif not f(b).exists(): sys.exit(1)
else:
    pr = json.loads(f(b).read_text())
    if a[1] == "edit":
        pr["baseRefName"] = arg("--base") or pr["baseRefName"]; f(b).write_text(json.dumps(pr))
    elif a[1] == "view":
        ks = arg("--json").split(","); print(" ".join(pr[k] for k in ks))
    elif a[1] == "merge":
        url = subprocess.check_output(["git", "remote", "get-url", "origin"], text=True).strip()
        with tempfile.TemporaryDirectory() as t:
            g = lambda *c: subprocess.run(["git", *c], cwd=t, check=True, capture_output=True)
            g("clone", "-q", url, "."); g("checkout", "-q", pr["baseRefName"])
            g("merge", "--squash", "origin/" + b); g("commit", "-qm", "squash " + b)
            g("push", "-q", "origin", "HEAD:refs/heads/" + pr["baseRefName"])
        pr["state"] = "MERGED"; f(b).write_text(json.dumps(pr))
'''


def entry(eid, status="built", **kw):
    return {"id": eid, "group": "G", "name": eid.title(), "problem": f"solves {eid}", "status": status,
            "surfaces": ["cli"], "how_to_use": f"run {eid}", "where": ["app.txt"], "gap": "x", "tasks": [], **kw}


class ReleaseFlow(unittest.TestCase):
    remote = True

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.home, self.repo = self.root / "home", self.root / "demo"
        (self.home / ".helm").mkdir(parents=True)
        bin_, self.gh = self.root / "bin", self.root / "gh"
        bin_.mkdir(); self.gh.mkdir()
        (bin_ / "gh").write_text(FAKE_GH); (bin_ / "gh").chmod(0o755)
        (self.home / ".gitconfig").write_text(
            "[user]\nname=t\nemail=t@example.com\n[init]\ndefaultBranch=main\n[commit]\ngpgsign=false\n")
        env = {"HOME": str(self.home), "PATH": f"{bin_}:{os.environ['PATH']}", "FAKE_GH": str(self.gh),
               "GIT_CONFIG_GLOBAL": str(self.home / ".gitconfig"), "GIT_CONFIG_NOSYSTEM": "1"}
        old = dict(os.environ)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(old)))
        os.environ.update(env); os.environ.pop("CLAUDECODE", None)
        for key, name in (("registry_path", "projects.json"), ("tested_path", "tested.json"),
                          ("release_tests_path", "release-tests.json")):
            self.addCleanup(setattr, settings, key, getattr(settings, key))
            setattr(settings, key, self.home / ".helm" / name)
        self.ticks = settings.release_tests_path

        self.repo.mkdir()
        self.git("init", "-q")
        self.write("app.txt", "base\n")
        self.features(entry("old"))
        self.sh(str(HELM / "helm"), "init", ".")
        self.write(".gitignore", ".worktrees/\n")
        for tid, slug in (("T-001", "alpha"), ("T-002", "beta"), ("T-003", "gamma"), ("T-004", "hotfix")):
            self.task(tid, slug)
        self.git("add", "-A"); self.git("commit", "-qm", "start")
        if self.remote:
            self.git("init", "-q", "--bare", str(self.root / "origin.git"))
            self.git("remote", "add", "origin", str(self.root / "origin.git"))
            self.git("push", "-q", "-u", "origin", "main")

    # --- helpers
    def sh(self, *cmd, cwd=None, fail=False):
        r = subprocess.run(cmd, cwd=cwd or self.repo, capture_output=True, text=True)
        self.assertEqual(r.returncode != 0, fail, f"{cmd}\n{r.stdout}\n{r.stderr}")
        return r.stdout + r.stderr

    def git(self, *a, cwd=None):
        return self.sh("git", *a, cwd=cwd).strip()

    def t(self, script, *a, fail=False):
        return self.sh(str(self.repo / "tasks" / script), *a, fail=fail)

    def helm(self, *a, fail=False):
        return self.sh(str(HELM / "helm"), "release", *a, fail=fail)

    def write(self, rel, text, root=None):
        p = (root or self.repo) / rel
        p.parent.mkdir(parents=True, exist_ok=True); p.write_text(text)

    def features(self, *entries, root=None):
        self.write("features.json", json.dumps({"summary": "s", "features": list(entries)}, indent=1), root)

    def task(self, tid, slug, deps=""):
        self.write(f"tasks/phase-0/{slug}/{tid}.md",
                   f"---\nid: {tid}\ntitle: do {slug}\narea: core\nstatus: backlog\nowner:\n"
                   f"depends_on: [{deps}]\nclaimed_at:\ncompleted_at:\napproved_at:\n---\n")

    def field(self, tid, key):
        f = next((self.repo / "tasks").glob(f"phase-*/**/{tid}.md"))
        return releases._field(f.read_text(), key)

    def build(self, tid, slug, *entries, claim=(), approve=True):
        """One feature through the whole board."""
        self.t("claim.sh", tid, "dev", *claim)
        wt = self.repo / ".worktrees" / f"feat-{slug}"
        self.write(f"{slug}.txt", slug, wt)
        have = json.loads((wt / "features.json").read_text())["features"]
        new = {e["id"]: e for e in have} | {e["id"]: e for e in entries}
        self.features(*new.values(), root=wt)
        if not entries:
            self.git("commit", "-q", "--allow-empty", "-m", "x\n\nFeatures: none (test)", cwd=wt)
        out = self.t("submit.sh", tid)
        if approve:
            if self.remote:
                self.git("push", "-q", "origin", "main")  # approve.sh fast-forwards main
                self.sh("gh", "pr", "merge", f"feat/{slug}")
            self.t("approve.sh", tid)
        return out

    def tick(self, *ids):
        for i in ids:
            releases.set_tick(self.repo, "demo", i, True, self.ticks)

    def publish(self, typed=None, **kw):
        def confirm(version, _items):
            if typed not in (None, version):
                raise releases.ReleaseError("not published")
        return releases.publish(self.repo, "demo", self.ticks, confirm, **kw)

    def on_main(self, path):
        return releases.ok(self.repo, "cat-file", "-e", f"main:{path}")

    def in_release(self, path, v="v1.0.0"):
        return releases.ok(self.repo, "cat-file", "-e", f"{releases.branch_ref(self.repo, v)}:{path}")

    # --- tests
    def test_whole_release(self):
        self.assertNotIn("release", self.t("board.sh").lower())
        self.helm("open", ".", "v1.0.0")
        folder = self.repo / ".worktrees" / "release"
        self.build("T-001", "alpha", entry("alpha"))
        self.assertEqual((self.field("T-001", "status"), self.field("T-001", "release")), ("in-release", "v1.0.0"))
        self.assertTrue(self.in_release("alpha.txt")); self.assertFalse(self.on_main("alpha.txt"))
        self.assertTrue((folder / "alpha.txt").exists(), "the owner's test folder is up to date")
        self.assertEqual(self.git("branch", "--show-current"), "main")

        # an old feature changed, and one still being built
        self.build("T-002", "beta", entry("old", how_to_use="run old --new"))
        self.t("claim.sh", "T-003", "dev")
        items = {i["id"]: i["change"] for i in releases.changes(self.repo, releases.load(self.repo))}
        self.assertEqual(items, {"alpha": "new", "old": "changed"})
        self.tick("alpha")
        with self.assertRaisesRegex(releases.ReleaseError, "not tested: Old"):
            self.publish()
        self.assertIn("[to test] Old", self.helm("status", "."))
        self.tick("old")
        with self.assertRaisesRegex(releases.ReleaseError, "not published"):
            self.publish("wrong")
        self.assertFalse(self.on_main("alpha.txt"))

        (folder / "private.db").write_text("the owner's test data")
        out = self.publish()
        self.assertEqual((out["next"], out["carried"], out["warnings"]), ("v1.0.1", ["T-003"], []))
        self.assertTrue(self.on_main("alpha.txt"))
        self.assertEqual(self.field("T-001", "status"), "done")
        self.assertEqual((self.field("T-003", "status"), self.field("T-003", "release")), ("in-progress", "v1.0.1"))
        self.assertEqual(self.git("rev-parse", "v1.0.0^{commit}"), self.git("rev-parse", "main"))
        self.assertEqual(self.git("status", "--porcelain"), "")
        self.assertEqual(self.git("branch", "--show-current", cwd=folder), "v1.0.1")
        self.assertTrue((folder / "private.db").exists())
        doc = releases.load(self.repo)
        self.assertEqual([c["id"] for c in doc["released"][0]["changes"]], ["old", "alpha"])
        if self.remote:
            refs = self.git("ls-remote", "origin")
            self.assertIn("refs/tags/v1.0.0", refs); self.assertIn("refs/heads/v1.0.1", refs)
            self.assertNotIn("refs/heads/v1.0.0", refs)
        # the carried feature finishes in the next release
        wt = self.repo / ".worktrees" / "feat-gamma"
        self.write("gamma.txt", "g", wt)
        self.features(entry("old", how_to_use="run old --new"), entry("alpha"), entry("gamma"), root=wt)
        self.t("submit.sh", "T-003")
        if self.remote:
            self.assertIn('"baseRefName": "v1.0.1"', (self.gh / "feat_gamma.json").read_text())
            self.sh("gh", "pr", "merge", "feat/gamma")
        self.t("approve.sh", "T-003")
        self.assertEqual([i["id"] for i in releases.changes(self.repo, releases.load(self.repo))], ["gamma"])

    def test_urgent_fix_goes_to_main_and_into_the_release(self):
        self.helm("open", ".", "v1.0.0")
        self.build("T-001", "alpha", entry("alpha"))
        self.tick("alpha")
        self.build("T-004", "hotfix", claim=["--urgent"])
        self.assertEqual(self.field("T-004", "status"), "done")
        self.assertTrue(self.on_main("hotfix.txt")); self.assertFalse(self.on_main("alpha.txt"))
        self.assertTrue(self.in_release("hotfix.txt"))
        self.publish()

    def test_main_code_the_owner_did_not_test_blocks_publishing(self):
        self.helm("open", ".", "v1.0.0")
        self.write("direct.txt", "x"); self.git("add", "direct.txt"); self.git("commit", "-qm", "direct")
        if self.remote:
            self.git("push", "-q", "origin", "main")
        with self.assertRaisesRegex(releases.ReleaseError, "sync-release"):
            self.publish()
        self.t("sync-release.sh")
        self.publish()

    def test_later_holds_work_until_the_owner_moves_it(self):
        self.helm("open", ".", "v1.0.0")
        releases.set_plan(self.repo, "alpha", "later")
        self.assertIn("ON HOLD", self.t("claim.sh", "T-001", "dev", fail=True))
        self.assertNotIn("T-001", self.t("next.sh")); self.assertIn("[LATER]", self.t("board.sh"))
        releases.set_plan(self.repo, "alpha", None)
        self.t("claim.sh", "T-001", "dev")
        wt = self.repo / ".worktrees" / "feat-alpha"
        self.features(entry("old"), entry("alpha"), root=wt)
        releases.set_plan(self.repo, "alpha", "v1.0.1")
        self.assertIn("ON HOLD", self.t("submit.sh", "T-001", fail=True))
        self.publish()  # alpha is not in it, and is free to continue in v1.0.1
        self.t("submit.sh", "T-001")
        with self.assertRaisesRegex(releases.ReleaseError, "choose one of"):
            releases.set_plan(self.repo, "alpha", "v9.0.0")

    def test_dependencies_unblock_inside_the_release_only(self):
        self.task("T-005", "delta", deps="T-001"); self.task("T-006", "eps", deps="T-001")
        self.git("add", "-A"); self.git("commit", "-qm", "[board] more")
        self.helm("open", ".", "v1.0.0")
        self.assertIn("BLOCKED", self.t("claim.sh", "T-005", "dev", fail=True))
        self.build("T-001", "alpha", entry("alpha"))
        self.assertIn("BLOCKED", self.t("claim.sh", "T-006", "dev", "--urgent", fail=True))
        registry.save({"projects": [{"id": "demo", "path": str(self.repo)}], "active": None})
        blocked = {t["id"]: t["blocked"] for t in routes.get_board("demo")["tasks"]}
        self.assertFalse(blocked["T-005"])
        self.t("claim.sh", "T-005", "dev")

    def test_a_changed_feature_needs_testing_again(self):
        self.helm("open", ".", "v1.0.0")
        self.build("T-001", "alpha", entry("alpha")); self.tick("alpha")
        self.build("T-002", "beta", entry("alpha", how_to_use="run alpha differently"))
        with self.assertRaisesRegex(releases.ReleaseError, "not tested: Alpha"):
            self.publish()

    def test_work_waiting_for_review_blocks_publishing(self):
        self.helm("open", ".", "v1.0.0")
        self.build("T-001", "alpha", entry("alpha"), approve=False)
        with self.assertRaisesRegex(releases.ReleaseError, "waiting for your review: T-001"):
            self.publish()

    def test_agents_cannot_publish(self):
        self.helm("open", ".", "v1.0.0")
        self.assertIn("only the owner", self.helm("publish", ".", fail=True))
        self.assertFalse(self.git("tag"))

    def test_owner_publishes_in_a_terminal(self):
        self.helm("open", ".", "v1.0.0")
        self.build("T-001", "alpha", entry("alpha")); self.tick("alpha")
        master, slave = pty.openpty()
        p = subprocess.Popen([str(HELM / "helm"), "release", "publish", ".", "--next", "v1.1.0"], cwd=self.repo,
                             stdin=slave, stdout=slave, stderr=slave)
        os.write(master, b"v1.0.0\n"); os.close(slave)
        out = b""
        while True:
            try:
                chunk = os.read(master, 4096)
            except OSError:
                break
            if not chunk:
                break
            out += chunk
        self.assertEqual(p.wait(), 0, out.decode()); os.close(master)
        self.assertIn("v1.0.0 is published. v1.1.0 is open.", out.decode())
        self.assertTrue(json.loads(settings.tested_path.read_text())["demo"]["alpha"])
        if self.remote:
            self.assertIn("**Alpha**: solves alpha", (self.gh / "notes").read_text())

    def test_dashboard_api(self):
        registry.save({"projects": [{"id": "demo", "path": str(self.repo)}], "active": None})
        self.assertIsNone(routes.get_release("demo")["release"])
        self.assertNotIn("in-release", routes.get_board("demo")["statuses"])
        self.helm("open", "demo", "v1.0.0")
        self.build("T-001", "alpha", entry("alpha"))
        self.t("claim.sh", "T-002", "dev")
        card = routes.get_features()["projects"][0]["release"]
        self.assertEqual((card["current"], card["to_test"], card["latest"]), ("v1.0.0", 1, None))
        r = routes.put_release_tested("demo", "alpha", routes.TestedBody(tested=True))["release"]
        self.assertTrue(r["checklist"][0]["tested_on"]); self.assertEqual(r["building"][0]["id"], "beta")
        r = routes.put_plan("demo", "beta", routes.PlanBody(version="later"))["release"]
        self.assertEqual(r["plan"], {"beta": "later"})
        with self.assertRaises(HTTPException):
            routes.put_release_tested("demo", "nope", routes.TestedBody(tested=True))
        self.assertEqual(self.git("status", "--porcelain"), "")


class ReleaseFlowWithoutRemote(ReleaseFlow):
    remote = False


class RemoteOnly(ReleaseFlow):
    """Cases that need a GitHub; the shared ones are not repeated."""

    def test_failed_push_publishes_nothing(self):
        self.helm("open", ".", "v1.0.0")
        self.build("T-001", "alpha", entry("alpha")); self.tick("alpha")
        hook = self.root / "origin.git" / "hooks" / "pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n"); hook.chmod(0o755)
        before = self.git("rev-parse", "main")
        with self.assertRaisesRegex(releases.ReleaseError, "nothing was published"):
            self.publish()
        self.assertEqual(self.git("rev-parse", "main"), before)
        self.assertEqual((self.git("tag"), self.git("status", "--porcelain")), ("", ""))
        self.assertEqual(self.field("T-001", "status"), "in-release")
        hook.unlink()
        self.publish()

    def test_pr_merged_into_the_wrong_branch_is_not_approved(self):
        self.helm("open", ".", "v1.0.0")
        self.build("T-001", "alpha", entry("alpha"), approve=False)
        self.sh("gh", "pr", "edit", "feat/alpha", "--base", "main")
        self.sh("gh", "pr", "merge", "feat/alpha")
        self.assertIn("another branch", self.t("approve.sh", "T-001", fail=True))
        self.assertEqual(self.field("T-001", "status"), "in-review")

    def test_adopts_a_release_branch_that_already_exists(self):
        self.git("branch", "v2.0.1"); self.git("push", "-q", "origin", "v2.0.1"); self.git("branch", "-D", "v2.0.1")
        f = self.repo / "tasks/phase-0/alpha/T-001.md"
        f.write_text(f.read_text().replace("status: backlog", "status: done"))
        self.git("commit", "-qam", "[board] x")
        self.assertIn("already there", self.helm("open", ".", "v2.0.1"))
        self.helm("add", ".", "T-001")
        self.assertEqual((self.field("T-001", "status"), self.field("T-001", "release")), ("in-release", "v2.0.1"))

    def test_next_id_looks_at_every_branch(self):
        self.git("checkout", "-qb", "other"); self.task("T-047", "x")
        self.git("add", "-A"); self.git("commit", "-qm", "x"); self.git("push", "-q", "origin", "other")
        self.git("checkout", "-q", "main"); self.git("branch", "-qD", "other")
        self.assertEqual(self.t("next-id.sh").strip(), "T-048")


# The shared tests already run in ReleaseFlow.
for _name in [n for n in dir(ReleaseFlow) if n.startswith("test_")]:
    setattr(RemoteOnly, _name, None)

if __name__ == "__main__":
    unittest.main()
