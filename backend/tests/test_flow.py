"""The board flow end to end: claim, submit, approve and auto-merge, in a throwaway repo with a
bare git remote and a stand-in for the gh CLI. Nothing here touches the network or real projects."""
import json
import os
import re
import subprocess
import sys
import time
from pathlib import Path

import pytest

HELM = Path(__file__).resolve().parents[2] / "helm"

FAKE_GH = r'''#!%s
import json, os, subprocess, sys, tempfile
a, S = sys.argv[1:], os.environ["FAKE_GH"]
remote = os.environ["FAKE_REMOTE"]
st = json.load(open(S)) if os.path.exists(S) else {}
git = lambda *c, cwd=None: subprocess.run(["git", *c], cwd=cwd, check=True, capture_output=True, text=True).stdout.strip()
opt = lambda n: a[a.index(n) + 1]
head = lambda b: git("-C", remote, "rev-parse", b)
if a[:2] == ["pr", "create"]:
    st[opt("--head")] = {"state": "OPEN", "body": opt("--body"), "baseRefName": opt("--base")}; print("https://example.test/pr/1")
elif a[:2] == ["pr", "edit"]:
    st[a[2]]["body"] = opt("--body")
    if "--base" in a: st[a[2]]["baseRefName"] = opt("--base")
elif a[:2] == ["pr", "view"]:
    if a[2] not in st: sys.exit(1)
    f, pr = opt("--json"), st[a[2]]
    print({"url": "https://example.test/pr/1", "state": pr["state"], "baseRefName": pr["baseRefName"],
           "state,baseRefName": pr["state"] + " " + pr["baseRefName"], "statusCheckRollup": os.environ.get("FAKE_CI", "0"),
           "headRefOid": head(a[2]) if f == "headRefOid" else ""}[f])
elif a[:2] == ["pr", "merge"]:
    b = a[2]
    if head(b) != opt("--match-head-commit"): sys.exit("head changed")
    with tempfile.TemporaryDirectory() as t:
        git("clone", "-q", "-b", st[b]["baseRefName"], remote, t); git("merge", "--squash", "origin/" + b, cwd=t)
        git("commit", "-qm", "squash " + b, cwd=t); git("push", "-q", "origin", st[b]["baseRefName"], cwd=t)
    st[b]["state"] = "MERGED"
json.dump(st, open(S, "w"))
''' % sys.executable


class Board:
    def __init__(self, tmp: Path):
        self.repo, self.remote, self.state = tmp / "repo", tmp / "remote.git", tmp / "gh.json"
        (tmp / "bin").mkdir()
        gh = tmp / "bin" / "gh"
        gh.write_text(FAKE_GH)
        gh.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if k != "CLAUDECODE" and not k.startswith("GIT_")} | {
            "HOME": str(tmp), "PATH": f"{tmp / 'bin'}:{os.environ['PATH']}",
            "FAKE_GH": str(self.state), "FAKE_REMOTE": str(self.remote),
            "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.test",
            "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.test"}
        self.git("init", "-q", "--bare", "-b", "main", str(self.remote), cwd=tmp)
        self.git("init", "-q", "-b", "main", str(self.repo), cwd=tmp)
        assert self.sh(sys.executable, HELM, "init", self.repo).returncode == 0
        (self.repo / ".gitignore").write_text(".worktrees/\n")
        self.add_task("T-001", "greet")
        self.commit_push("setup")

    def sh(self, *cmd, cwd=None, claude=False, stdin=None, **env):
        e = self.env | env | ({"CLAUDECODE": "1", "CLAUDE_PROJECT_DIR": str(self.repo)} if claude else {})
        return subprocess.run([str(c) for c in cmd], cwd=cwd or self.repo, env=e, input=stdin, capture_output=True, text=True)

    def git(self, *a, cwd=None):
        r = self.sh("git", *a, cwd=cwd)
        assert r.returncode == 0, r.stderr
        return r.stdout.strip()

    def commit_push(self, msg):
        self.git("add", "-A")
        self.git("commit", "-qm", msg)
        self.git("remote", "add", "origin", str(self.remote)) if not self.git("remote") else None
        self.git("push", "-q", "origin", "main")

    def add_task(self, tid, feature):
        d = self.repo / "tasks/phase-0" / feature
        d.mkdir(parents=True)
        t = (self.repo / "tasks/_TEMPLATE.md").read_text().replace("T-XXX", tid)
        (d / f"{tid}.md").write_text(t.replace("## Agent log", "Ran it, saw hello.\n\n## Agent log"))

    def script(self, name, *a, **k):
        return self.sh(self.repo / "tasks" / name, *a, **k)

    def status(self, tid="T-001"):
        return re.search(r"^status: *(\S+)", next(self.repo.glob(f"tasks/phase-*/*/{tid}.md")).read_text(), re.M)[1]

    def build(self, tid="T-001", feature="greet", path="hello.txt", text="hello\n"):
        r = self.script("claim.sh", tid, "dev")
        assert r.returncode == 0, r.stderr
        wt = self.repo / ".worktrees" / f"feat-{feature}"
        (wt / path).parent.mkdir(parents=True, exist_ok=True)
        (wt / path).write_text(text)
        self.git("add", "-A", cwd=wt)
        self.git("commit", "-qm", "work\n\nFeatures: none (test)", cwd=wt)
        r = self.script("submit.sh", tid)
        assert r.returncode == 0, r.stdout + r.stderr
        return wt

    def say(self, text):
        return self.sh("bash", self.repo / ".claude/hooks/record-approval.sh", claude=True, stdin=json.dumps({"prompt": text})).stdout

    def auto(self, enabled=True, check="#!/bin/sh\ngrep -q hello hello.txt\n"):
        p = self.repo / ".helm-kit.json"
        m = json.loads(p.read_text())
        m["preset"]["auto_merge"]["enabled"] = enabled
        p.write_text(json.dumps(m))
        if check:
            run = self.repo / ".claude/skills/verify/run"
            run.write_text(check)
            run.chmod(0o755)
        self.commit_push("auto-merge settings")

    def release(self, version="v1.0.0", push=True):
        (self.repo / "features.json").write_text(json.dumps({"project": "demo", "features": []}))
        self.git("add", "-A")
        self.git("commit", "-qm", "idea index")
        r = self.sh(sys.executable, HELM, "release", "open", self.repo, version)
        assert r.returncode == 0, r.stdout + r.stderr
        if push:
            self.git("push", "-q", "origin", "main")

    def on(self, ref, path):
        return self.sh("git", "cat-file", "-e", f"{ref}:{path}").returncode == 0


@pytest.fixture
def board(tmp_path):
    return Board(tmp_path)


def test_captain_approval_merges_and_finishes(board):
    wt = board.build()
    assert "Ran it, saw hello." in json.loads(board.state.read_text())["feat/greet"]["body"]
    assert "approved: T-001" in board.say("approve T-001")
    # main has unpushed board commits by now, which used to break this step
    r = board.script("approve.sh", "T-001", "--merge", claude=True)
    assert r.returncode == 0, r.stdout + r.stderr
    assert board.status() == "done" and (board.repo / "hello.txt").exists() and not wt.exists()
    assert not (board.repo / ".git/helm-approvals/T-001").exists()


def test_real_conflict_stops_without_changing_anything_then_resumes(board):
    board.build()
    (board.repo / "hello.txt").write_text("mine\n")
    board.git("add", "hello.txt")
    board.git("commit", "-qm", "local only")
    before = board.git("rev-parse", "HEAD")
    r = board.script("approve.sh", "T-001", "--merge")
    assert r.returncode != 0 and "hello.txt" in r.stderr and board.status() == "in-review"
    assert board.git("rev-parse", "HEAD") == before and not board.git("status", "--porcelain")
    board.sh("git", "merge", "-q", "-X", "ours", "origin/main")
    assert board.script("approve.sh", "T-001", "--merge").returncode == 0 and board.status() == "done"


@pytest.mark.parametrize("text", ["should I approve T-001?", "don't approve T-001", "approve", "approve T-001 after the tests pass", "approve T-999"])
def test_anything_else_is_not_an_approval(board, text):
    board.build()
    board.say(text)
    for mode in ("--merge", "--local"):
        r = board.script("approve.sh", "T-001", mode, claude=True)
        assert r.returncode != 0 and "no approval" in r.stderr
    assert board.status() == "in-review"


def test_changes_after_approval_need_a_new_one(board):
    wt = board.build()
    board.say("approve T-001")
    (wt / "hello.txt").write_text("something else\n")
    board.git("commit", "-qam", "sneak", cwd=wt)
    board.git("push", "-q", cwd=wt)
    r = board.script("approve.sh", "T-001", "--merge", claude=True)
    assert r.returncode != 0 and "changed after" in r.stderr and board.status() == "in-review"


def test_old_approval_expires(board):
    board.build()
    board.say("approve T-001")
    p = board.repo / ".git/helm-approvals/T-001"
    p.write_text(f"{p.read_text().split()[0]} {int(time.time()) - 4000}\n")
    r = board.script("approve.sh", "T-001", "--merge", claude=True)
    assert r.returncode != 0 and "hour old" in r.stderr


def test_a_person_in_a_terminal_needs_no_pass(board):
    board.build()
    assert board.script("approve.sh", "T-001", "--merge").returncode == 0 and board.status() == "done"


def test_findings_go_back_and_update_the_same_pr(board):
    wt = board.build()
    assert board.script("reject.sh", "T-001", "say it louder").returncode == 0 and board.status() == "changes-requested"
    (wt / "hello.txt").write_text("HELLO hello\n")
    r = board.script("submit.sh", "T-001")
    assert r.returncode == 0 and "PR updated" in r.stdout and board.status() == "in-review"


def test_auto_merge_when_the_check_passes(board):
    board.auto()
    board.build()
    r = board.script("auto-approve.sh", "T-001", "low", claude=True)
    assert r.returncode == 0, r.stdout + r.stderr
    assert board.status() == "done" and (board.repo / "tasks/auto-merge.log").exists()


@pytest.mark.parametrize("setup,build,risk,env,why", [
    (dict(enabled=False), {}, "low", {}, "disabled"),
    ({}, {}, "medium", {}, "not 'low'"),
    (dict(check=None), {}, "low", {}, "no automatic check"),
    ({}, dict(text="goodbye\n"), "low", {}, "check failed"),
    (dict(check="#!/bin/sh\necho x > extra.txt\n"), {}, "low", {}, "changed files"),
    ({}, dict(path=".claude/skills/verify/run", text="#!/bin/sh\nexit 0\n"), "low", {}, "protected paths"),
    ({}, {}, "low", {"FAKE_CI": "1"}, "GitHub checks"),
])
def test_auto_merge_declines(board, setup, build, risk, env, why):
    board.auto(**setup)
    board.build(**build)
    r = board.script("auto-approve.sh", "T-001", risk, claude=True, **env)
    assert r.returncode == 2 and why in r.stderr, r.stdout + r.stderr
    assert board.status() == "in-review"


def test_auto_merge_checks_the_combined_result(board):
    """Fine alone, broken together with what reached main meanwhile."""
    board.auto(check="#!/bin/sh\n[ ! -f clash.txt ]\n")
    board.build()
    (board.repo / "clash.txt").write_text("x")
    board.commit_push("main moved")
    r = board.script("auto-approve.sh", "T-001", "low", claude=True)
    assert r.returncode == 2 and "check failed" in r.stderr


def test_update_adds_new_hooks_and_keeps_own_settings(board):
    p = board.repo / ".claude/settings.json"
    s = json.loads(p.read_text())
    del s["hooks"]["UserPromptSubmit"]
    s["permissions"] = {"allow": ["Bash(ls)"]}
    p.write_text(json.dumps(s))
    for _ in range(2):
        assert board.sh(sys.executable, HELM, "update", board.repo).returncode == 0
    s = json.loads(p.read_text())
    assert len(s["hooks"]["UserPromptSubmit"]) == len(s["hooks"]["PostToolUse"]) == 1 and s["permissions"]


def test_chore_runs_claude_once_and_stops_when_reviews_pile_up(board, tmp_path):
    fake = tmp_path / "bin/claude"
    fake.write_text('#!/bin/sh\necho "$@"\n')
    fake.chmod(0o755)
    r = board.sh(sys.executable, HELM, "chore", board.repo, "docs")
    assert r.returncode == 0, r.stderr
    assert "/chores docs --permission-mode auto" in next((tmp_path / ".helm/chores").glob("*.log")).read_text()
    for i in (2, 3, 4):
        board.add_task(f"T-00{i}", f"f{i}")
        f = board.repo / f"tasks/phase-0/f{i}/T-00{i}.md"
        f.write_text(f.read_text().replace("status: backlog", "status: in-review"))
    assert "skipped: 3" in board.sh(sys.executable, HELM, "chore", board.repo, "docs").stdout


def test_with_a_release_open_an_approval_goes_into_it_and_not_main(board):
    board.release()
    board.build()
    r = board.script("approve.sh", "T-001", "--merge", claude=True)
    assert r.returncode != 0 and "no approval" in r.stderr
    board.say("approve T-001")
    r = board.script("approve.sh", "T-001", "--merge", claude=True)
    assert r.returncode == 0, r.stdout + r.stderr
    assert board.status() == "in-release" and not (board.repo / ".git/helm-approvals/T-001").exists()
    assert board.on("refs/remotes/origin/v1.0.0", "hello.txt") and not board.on("refs/remotes/origin/main", "hello.txt")


def test_a_pr_aimed_at_the_wrong_branch_is_not_merged(board):
    board.auto()
    board.release()
    board.build()
    st = json.loads(board.state.read_text())
    st["feat/greet"]["baseRefName"] = "main"
    board.state.write_text(json.dumps(st))
    board.say("approve T-001")
    r = board.script("approve.sh", "T-001", "--merge", claude=True)
    assert r.returncode != 0 and "goes into 'main'" in r.stderr
    r = board.script("auto-approve.sh", "T-001", "low", claude=True)
    assert r.returncode == 2 and "goes into 'main'" in r.stderr
    assert json.loads(board.state.read_text())["feat/greet"]["state"] == "OPEN" and board.status() == "in-review"


def test_auto_merge_checks_the_work_together_with_the_release(board):
    board.auto(check="#!/bin/sh\n[ ! -f clash.txt ]\n")
    board.release()
    board.add_task("T-002", "clash")
    board.commit_push("second task")
    board.build()
    board.build("T-002", "clash", "clash.txt")
    assert board.script("approve.sh", "T-002", "--merge").returncode == 0
    r = board.script("auto-approve.sh", "T-001", "low", claude=True)
    assert r.returncode == 2 and "check failed" in r.stderr and board.status() == "in-review"


def test_auto_merge_goes_into_the_release(board):
    board.auto()
    board.release()
    board.build()
    r = board.script("auto-approve.sh", "T-001", "low", claude=True)
    assert r.returncode == 0, r.stdout + r.stderr
    assert board.status() == "in-release" and not board.on("refs/remotes/origin/main", "hello.txt")


def test_local_merge_into_a_release_needs_the_captain_too(board):
    board.git("remote", "remove", "origin")
    board.release(push=False)
    board.build()
    r = board.script("approve.sh", "T-001", "--local", claude=True)
    assert r.returncode != 0 and "no approval" in r.stderr and not board.on("refs/heads/v1.0.0", "hello.txt")
    board.say("approve T-001")
    r = board.script("approve.sh", "T-001", "--local", claude=True)
    assert r.returncode == 0, r.stdout + r.stderr
    assert board.on("refs/heads/v1.0.0", "hello.txt") and board.status() == "in-release"
