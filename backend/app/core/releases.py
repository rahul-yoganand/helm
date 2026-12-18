"""Releases: which one is open, what is in it, what the owner has tested, what shipped.

Standard library only: the `helm` command and the dashboard backend both use it.

- releases.json (repo root, on the main branch): the open release, the owner's choices
  ("this feature goes into v1.2.0 / later") and the history of what each version changed.
- The release branch has the version's name. Publishing turns it into a tag of that name.
- What is in a release is never typed in: it is the difference between features.json on
  main and on the release branch.
- The owner's ticks live in ~/.helm/release-tests.json, outside the repo, so that no agent
  finds them among its files.
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import subprocess
import threading
import time
from datetime import date
from pathlib import Path

FILE = "releases.json"
LATER = "later"
VERSION_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
# What the owner would notice. A change to any of these makes a feature "changed".
VISIBLE = ("name", "problem", "status", "surfaces", "how_to_use", "gap")
# Board and agent files: differences here are not untested code.
UPKEEP = ("tasks", "releases.json", "CLAUDE.md", "AGENTS.md", ".helm-kit.json", ".claude")

_lock = threading.Lock()


class ReleaseError(Exception):
    """A refusal, worded for the owner."""


def git(repo: Path, *args: str, check: bool = True, timeout: int = 120) -> str:
    out = subprocess.run(["git", *args], cwd=repo, capture_output=True, text=True, timeout=timeout)
    if check and out.returncode:
        raise ReleaseError(f"git {args[0]} failed: {(out.stderr or out.stdout).strip()}")
    return out.stdout.strip() if out.returncode == 0 else ""


def ok(repo: Path, *args: str) -> bool:
    return subprocess.run(["git", *args], cwd=repo, capture_output=True).returncode == 0


def has_origin(repo: Path) -> bool:
    return ok(repo, "remote", "get-url", "origin")


def branch_ref(repo: Path, branch: str) -> str:
    """Full ref names: a branch and a tag may share the version's name for a moment."""
    return f"refs/remotes/origin/{branch}" if has_origin(repo) else f"refs/heads/{branch}"


def load(repo: Path) -> dict | None:
    """releases.json, or None for a project that doesn't use releases."""
    path = repo / FILE
    if not path.exists():
        return None
    try:
        doc = json.loads(path.read_text())
        return {"current": doc.get("current"), "main": doc["main"],
                "plan": dict(doc.get("plan") or {}), "released": list(doc.get("released") or [])}
    except (ValueError, KeyError, TypeError, AttributeError) as exc:
        raise ReleaseError(f"{FILE} is not valid: {exc!r}") from exc


def save(repo: Path, doc: dict) -> None:
    tmp = repo / f".{FILE}.tmp"
    tmp.write_text(json.dumps(doc, indent=2, ensure_ascii=False) + "\n")
    os.replace(tmp, repo / FILE)


def open_doc(repo: Path) -> dict:
    doc = load(repo)
    if not doc or not doc["current"]:
        raise ReleaseError("no release is open. Open one with: helm release open <repo> v1.0.0")
    return doc


@contextlib.contextmanager
def board_lock(repo: Path):
    """The same lock tasks/_lib.sh takes, so a claim can't commit in the middle."""
    lock = repo / ".git" / "board.lock"
    for _ in range(100):
        try:
            lock.mkdir()
            break
        except FileExistsError:
            time.sleep(0.1)
    else:
        raise ReleaseError(f"the board is busy. If nothing is running, remove {lock}")
    try:
        yield
    finally:
        lock.rmdir()


def next_version(version: str) -> str:
    major, minor, patch = VERSION_RE.match(version).groups()
    return f"v{major}.{minor}.{int(patch) + 1}"


# --- What is in the release ---------------------------------------------------------------

def entries_at(repo: Path, ref: str) -> dict[str, dict]:
    text = git(repo, "show", f"{ref}:features.json", check=False)
    if not text:
        return {}
    try:
        return {e["id"]: e for e in json.loads(text)["features"]}
    except (ValueError, KeyError, TypeError) as exc:
        raise ReleaseError(f"features.json on {ref} is not valid: {exc!r}") from exc


def _usable(entry: dict | None) -> bool:
    return bool(entry) and entry["status"] in ("built", "partial")


def fingerprint(entry: dict) -> str:
    """Changes when what the owner was asked to test changes; the tick then no longer counts."""
    return hashlib.sha256(json.dumps([entry.get(k) for k in VISIBLE]).encode()).hexdigest()[:16]


def changes(repo: Path, doc: dict) -> list[dict]:
    """Entries the open release adds, changes or removes, each with a `change` field."""
    ref = branch_ref(repo, doc["current"])
    if not ok(repo, "rev-parse", "--verify", "-q", ref):
        raise ReleaseError(f"branch {doc['current']} was not found")
    # Compared with where the branch last met main, so news on main doesn't look like a change.
    base = git(repo, "merge-base", f"refs/heads/{doc['main']}", ref)
    old, new = entries_at(repo, base), entries_at(repo, ref)
    out = []
    for eid, e in new.items():
        before = old.get(eid)
        if _usable(e) and not _usable(before):
            out.append({**e, "change": "new"})
        elif _usable(e) and fingerprint(e) != fingerprint(before):
            out.append({**e, "change": "changed"})
        elif _usable(before) and not _usable(e):
            out.append({**e, "change": "removed"})
    out += [{**e, "change": "removed"} for eid, e in old.items() if _usable(e) and eid not in new]
    return out


# --- The owner's ticks --------------------------------------------------------------------

def _load_ticks(path: Path) -> dict:
    return json.loads(path.read_text()) if path.exists() else {}


def _write(path: Path, data: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
    os.replace(tmp, path)


def checklist(repo: Path, pid: str, doc: dict, ticks_path: Path) -> list[dict]:
    """The release's changes with tested_on, and code_changed when code the feature names
    was touched after the tick: worth another look, but the owner decides."""
    ticks = _load_ticks(ticks_path).get(pid, {}).get(doc["current"], {})
    ref = branch_ref(repo, doc["current"])
    out = []
    for e in changes(repo, doc):
        tick = ticks.get(e["id"])
        valid = bool(tick) and tick["fingerprint"] == fingerprint(e)
        where = e.get("where") or []
        out.append({**e, "tested_on": tick["date"] if valid else None,
                    "code_changed": bool(valid and where
                                         and ok(repo, "cat-file", "-e", tick["commit"])
                                         and not ok(repo, "diff", "--quiet", tick["commit"], ref,
                                                    "--", *where))})
    return out


def untested(items: list[dict]) -> list[dict]:
    return [i for i in items if i["change"] != "removed" and not i["tested_on"]]


def set_tick(repo: Path, pid: str, feature_id: str, tested: bool, ticks_path: Path) -> None:
    doc = open_doc(repo)
    entry = next((e for e in changes(repo, doc) if e["id"] == feature_id), None)
    if not entry or entry["change"] == "removed":
        raise ReleaseError(f"'{feature_id}' is not on the test list of {doc['current']}")
    with _lock:
        data = _load_ticks(ticks_path)
        ticks = data.setdefault(pid, {}).setdefault(doc["current"], {})
        if tested:
            ticks[feature_id] = {"date": date.today().isoformat(),
                                 "fingerprint": fingerprint(entry),
                                 "commit": git(repo, "rev-parse", branch_ref(repo, doc["current"]))}
        else:
            ticks.pop(feature_id, None)
        _write(ticks_path, data)


def remember_tested(path: Path, pid: str, items: list[dict]) -> None:
    """A published feature the owner tested counts as tested in the project's list too."""
    data = _load_ticks(path)
    data.setdefault(pid, {}).update({i["id"]: i["tested_on"] for i in items if i.get("tested_on")})
    _write(path, data)


# --- Tasks --------------------------------------------------------------------------------

def _field(text: str, key: str) -> str:
    m = re.search(rf"^{key}:[ \t]*(.*)$", text, re.M)
    return m.group(1).split(" #")[0].strip() if m else ""


def _set_field(text: str, key: str, value: str) -> str:
    line = f"{key}: {value}"
    if re.search(rf"^{key}:", text, re.M):
        return re.sub(rf"^{key}:.*$", line, text, count=1, flags=re.M)
    return re.sub(r"^status:.*$", lambda m: f"{m[0]}\n{line}", text, count=1, flags=re.M)


def tasks(repo: Path) -> list[dict]:
    out = []
    for f in sorted((repo / "tasks").glob("phase-*/**/T-*.md")):
        text = f.read_text()
        feature = "" if f.parent.name.startswith("phase-") else f.parent.name
        out.append({"id": f.stem, "path": f, "text": text, "feature": feature,
                    **{k: _field(text, k) for k in ("title", "status", "release")}})
    return out


def building(repo: Path, doc: dict) -> list[dict]:
    """Features being worked on for the open release, one row per feature folder."""
    rows: dict[str, dict] = {}
    for t in tasks(repo):
        if t["release"] == doc["current"] and t["status"] in (
                "in-progress", "in-review", "changes-requested"):
            key = t["feature"] or t["id"]
            row = rows.setdefault(key, {"id": key, "title": t["title"].strip('"'), "tasks": [],
                                        "status": t["status"], "plan": doc["plan"].get(key)})
            row["tasks"].append(t["id"])
    return list(rows.values())


# --- Owner's choices ----------------------------------------------------------------------

def plan_options(doc: dict) -> list[str]:
    return [doc["current"], next_version(doc["current"]), LATER]


def set_plan(repo: Path, key: str, version: str | None) -> None:
    """Put a feature in a release or in Later (None: undecided, joins when work starts)."""
    doc = open_doc(repo)
    if version is not None and version not in plan_options(doc):
        raise ReleaseError(f"choose one of: {', '.join(plan_options(doc))}")
    known = {t["feature"] or t["id"] for t in tasks(repo)} | set(
        e["id"] for e in json.loads((repo / "features.json").read_text())["features"])
    if key not in known:
        raise ReleaseError(f"unknown feature '{key}'")
    with board_lock(repo):
        on_main(repo, doc["main"])
        doc = open_doc(repo)
        if version is None:
            doc["plan"].pop(key, None)
        else:
            doc["plan"][key] = version
        save(repo, doc)
        commit(repo, f"[board] {key} → {version or 'undecided'}", FILE)


def on_main(repo: Path, main: str) -> None:
    at = git(repo, "branch", "--show-current")
    if at != main:
        raise ReleaseError(f"the main checkout is on '{at or 'no branch'}', not '{main}'")


def commit(repo: Path, message: str, *paths: str) -> None:
    git(repo, "add", "--", *paths)
    if not ok(repo, "diff", "--cached", "--quiet", "--", *paths):
        git(repo, "commit", "-q", "-m", message, "--", *paths)


# --- Opening ------------------------------------------------------------------------------

def worktree_of(repo: Path, branch: str) -> Path | None:
    path = None
    for line in git(repo, "worktree", "list", "--porcelain").splitlines():
        if line.startswith("worktree "):
            path = Path(line[9:])
        elif line == f"branch refs/heads/{branch}":
            return path
    return None


def ensure_worktree(repo: Path, version: str) -> Path | None:
    """The folder the owner tests in. None when its place is taken by something else."""
    wt = worktree_of(repo, version)
    if wt:
        return wt
    wt = repo / ".worktrees" / "release"
    if wt.exists():
        return None
    if not ok(repo, "rev-parse", "--verify", "-q", f"refs/heads/{version}"):
        git(repo, "branch", "-q", "--track", version, branch_ref(repo, version))
    git(repo, "worktree", "add", "-q", str(wt), version)
    return wt


def fetch(repo: Path, *branches: str) -> None:
    if has_origin(repo):
        git(repo, "fetch", "-q", "origin",
            *(f"+refs/heads/{b}:refs/remotes/origin/{b}" for b in branches))


def remote_has(repo: Path, kind: str, name: str) -> bool:
    return has_origin(repo) and bool(git(repo, "ls-remote", "origin", f"refs/{kind}/{name}"))


def open_release(repo: Path, version: str) -> dict:
    """Start collecting features for `version`. Adopts a branch of that name if there is one."""
    if not VERSION_RE.match(version):
        raise ReleaseError("a version looks like v1.2.3")
    lib = repo / "tasks" / "_lib.sh"
    if not lib.exists() or "releases.json" not in lib.read_text():
        raise ReleaseError("this project's task board doesn't know releases yet: run helm update first")
    if not (repo / "features.json").exists():
        raise ReleaseError("no features.json: the test list is made from it")
    doc = load(repo)
    if doc and doc["current"]:
        raise ReleaseError(f"{doc['current']} is already open")
    main = doc["main"] if doc else git(repo, "branch", "--show-current")
    if not main or main == version:
        raise ReleaseError("switch the main checkout to the main branch first")
    if ok(repo, "rev-parse", "-q", "--verify", f"refs/tags/{version}") or remote_has(repo, "tags", version):
        raise ReleaseError(f"{version} was already released")
    with board_lock(repo):
        on_main(repo, main)
        adopted = remote_has(repo, "heads", version) or ok(
            repo, "rev-parse", "-q", "--verify", f"refs/heads/{version}")
        save(repo, {"main": main, "plan": {}, "released": [], **(doc or {}), "current": version})
        commit(repo, f"[board] open release {version}", FILE)
        try:
            if not adopted:
                git(repo, "branch", "-q", "--no-track", version, main)
            if has_origin(repo):
                if not remote_has(repo, "heads", version):
                    git(repo, "push", "-q", "origin", f"refs/heads/{version}:refs/heads/{version}")
                fetch(repo, version)
        except ReleaseError:
            git(repo, "revert", "--no-edit", "HEAD", check=False)
            raise
    return {"adopted": adopted, "worktree": ensure_worktree(repo, version)}


def add_tasks(repo: Path, ids: list[str]) -> list[str]:
    """Mark tasks as belonging to the open release: for work that went there before Helm
    knew about it. A task that is `done` becomes `in-release`."""
    with board_lock(repo):
        doc = open_doc(repo)
        on_main(repo, doc["main"])
        found = {t["id"]: t for t in tasks(repo)}
        missing = [i for i in ids if i not in found]
        if missing:
            raise ReleaseError(f"unknown task: {', '.join(missing)}")
        if backlog := [i for i in ids if found[i]["status"] == "backlog"]:
            raise ReleaseError(f"not started yet, so nothing to add: {', '.join(backlog)}")
        for i in ids:
            text = _set_field(found[i]["text"], "release", doc["current"])
            if found[i]["status"] == "done":
                text = _set_field(text, "status", "in-release")
            found[i]["path"].write_text(text)
        commit(repo, f"[board] {' '.join(ids)} → part of {doc['current']}",
               *(str(found[i]["path"].relative_to(repo)) for i in ids))
    return ids


# --- Publishing ---------------------------------------------------------------------------

def notes(version: str, items: list[dict]) -> str:
    """Release notes in the owner's words, from features.json."""
    out = [f"# {version}"]
    for kind, title in (("new", "New"), ("changed", "Changed"), ("removed", "Removed")):
        rows = [i for i in items if i["change"] == kind]
        if rows:
            out += ["", f"## {title}"] + [f"- **{r['name']}**: {r['problem']}" for r in rows]
    if len(out) == 1:
        out += ["", "Fixes and upkeep only."]
    return "\n".join(out) + "\n"


def blockers(repo: Path, pid: str, doc: dict, ticks_path: Path) -> list[str]:
    """Everything that must be settled before publishing, in the owner's words."""
    version, main = doc["current"], doc["main"]
    ref, out = branch_ref(repo, version), []
    main_ref = f"refs/heads/{main}"
    for i in untested(checklist(repo, pid, doc, ticks_path)):
        out.append(f"not tested: {i['name']}")
    for t in tasks(repo):
        if t["release"] == version and t["status"] == "in-review":
            out.append(f"waiting for your review: {t['id']} {t['title']}")
    base = git(repo, "merge-base", main_ref, ref)
    if not ok(repo, "diff", "--quiet", base, main_ref, "--", ".",
              *(f":(exclude){p}" for p in UPKEEP)):
        out.append(f"{main} has changes that are not in {version}, so you haven't tested them "
                   f"together: run tasks/sync-release.sh, then test again")
    wt = worktree_of(repo, version)
    if wt and git(wt, "status", "--porcelain", "-uno"):
        out.append(f"uncommitted changes in {wt}: what you tested is not what would be published")
    elif wt and git(wt, "rev-parse", "HEAD") != git(repo, "rev-parse", ref):
        out.append(f"{wt} is not the latest {version}: update it (git merge --ff-only {ref}) and test that")
    return out


def publish(repo: Path, pid: str, ticks_path: Path, confirm, following: str | None = None) -> dict:
    """Merge the open release into main, tag it, open the next one. All or nothing: until the
    push succeeds everything is undone on failure. `confirm(version, items)` must be the owner."""
    doc = open_doc(repo)
    version, main = doc["current"], doc["main"]
    following = following or next_version(version)
    m = VERSION_RE.match(following)
    if not m or tuple(map(int, m.groups())) <= tuple(map(int, VERSION_RE.match(version).groups())):
        raise ReleaseError(f"the next version must look like v1.2.3 and come after {version}")
    remote = has_origin(repo)
    for kind, name in (("tags", version), ("heads", following), ("tags", following)):
        if ok(repo, "rev-parse", "-q", "--verify", f"refs/{kind}/{name}") or remote_has(repo, kind, name):
            raise ReleaseError(f"{name} already exists")

    with board_lock(repo):
        on_main(repo, main)
        if git(repo, "status", "--porcelain", "-uno"):
            raise ReleaseError(f"{repo} has uncommitted changes: commit or undo them first")
        fetch(repo, main, version)
        if remote and not ok(repo, "merge", "-q", "--ff-only", f"refs/remotes/origin/{main}"):
            raise ReleaseError(f"{main} here and on GitHub have gone different ways: fix that first")
        doc = open_doc(repo)
        if problems := blockers(repo, pid, doc, ticks_path):
            raise ReleaseError(f"{version} is not ready:\n" + "\n".join(f"  - {p}" for p in problems))
        items = checklist(repo, pid, doc, ticks_path)
        ref = branch_ref(repo, version)
        tip = git(repo, "rev-parse", ref)
    confirm(version, items)  # outside the lock: the owner may take a while

    with board_lock(repo):
        on_main(repo, main)
        fetch(repo, main, version)
        if git(repo, "rev-parse", ref) != tip or blockers(repo, pid, open_doc(repo), ticks_path):
            raise ReleaseError("something changed while you were confirming: run it again")
        if git(repo, "status", "--porcelain", "-uno"):
            raise ReleaseError(f"{repo} has uncommitted changes: commit or undo them first")
        if remote and not ok(repo, "merge-base", "--is-ancestor", f"refs/remotes/origin/{main}", "HEAD"):
            raise ReleaseError("something changed while you were confirming: run it again")
        before = git(repo, "rev-parse", "HEAD")
        carried = []
        try:
            git(repo, "merge", "-q", "--no-ff", "--no-commit", ref)
            doc = open_doc(repo)
            for t in tasks(repo):
                if t["release"] != version:
                    continue
                if t["status"] == "in-release":
                    t["path"].write_text(_set_field(t["text"], "status", "done"))
                elif t["status"] != "done":
                    carried.append(t)
                    t["path"].write_text(_set_field(t["text"], "release", following))
            shipped = {i["id"] for i in items}
            doc["plan"] = {k: following if v == version else v
                           for k, v in doc["plan"].items() if k not in shipped}
            doc["released"].insert(0, {
                "version": version, "date": date.today().isoformat(),
                "changes": [{k: i[k] for k in ("id", "name", "problem", "change")} for i in items]})
            doc["current"] = following
            save(repo, doc)
            git(repo, "add", "--", FILE, "tasks")
            git(repo, "commit", "-q", "-m", f"Release {version}")
            git(repo, "tag", "-a", version, "-m", notes(version, items), "--cleanup=verbatim")
            git(repo, "branch", "-q", "--no-track", following, "HEAD")
            if remote:
                git(repo, "push", "-q", "--atomic", "origin", f"refs/heads/{main}",
                    f"refs/tags/{version}", f"refs/heads/{following}")
        except (ReleaseError, OSError, subprocess.TimeoutExpired) as exc:
            git(repo, "merge", "--abort", check=False)
            git(repo, "reset", "-q", "--hard", before)  # checked clean above, so nothing is lost
            git(repo, "tag", "-d", version, check=False)
            git(repo, "branch", "-q", "-D", following, check=False)
            raise ReleaseError(f"nothing was published, everything is as it was: {exc}") from exc

    warnings = _after_publish(repo, version, following, carried, remote)
    return {"version": version, "next": following, "items": items, "warnings": warnings,
            "notes": notes(version, items), "carried": [t["id"] for t in carried]}


def _after_publish(repo: Path, version: str, following: str, carried: list[dict], remote: bool) -> list[str]:
    """Tidy up. The release is out, so a failure here is only ever a warning."""
    warnings = []
    if remote:
        fetch(repo, following)
        # Deleting a branch closes the PRs that go into it, so move those first.
        for b in {f"feat/{t['feature']}" if t["feature"] else f"task/{t['id']}" for t in carried}:
            subprocess.run(["gh", "pr", "edit", b, "--base", following], cwd=repo, capture_output=True) \
                if _has_gh() else None
    wt = worktree_of(repo, version)
    if wt and not ok(wt, "switch", "-q", following):
        warnings.append(f"could not move {wt} to {following}: run git switch {following} there")
        return warnings
    git(repo, "branch", "-q", "-D", version, check=False)
    if remote and not ok(repo, "push", "-q", "origin", "--delete", f"refs/heads/{version}"):
        warnings.append(f"branch {version} is still on GitHub; its tag has replaced it")
    try:
        if ensure_worktree(repo, following) is None:
            warnings.append(f"no test folder for {following}: .worktrees/release is in use")
    except ReleaseError as exc:
        warnings.append(str(exc))
    return warnings


def _has_gh() -> bool:
    try:
        return subprocess.run(["gh", "--version"], capture_output=True).returncode == 0
    except FileNotFoundError:
        return False


def github_release(repo: Path, version: str, text: str) -> str | None:
    """Put the notes on GitHub. Returns a problem, or None."""
    if not has_origin(repo):
        return None
    if not _has_gh():
        return "release notes are not on GitHub: the gh command is missing"
    body = text.split("\n", 2)[2]  # GitHub shows the version as the title already
    out = subprocess.run(["gh", "release", "create", version, "--verify-tag", "--title", version,
                          "--notes-file", "-"], cwd=repo, input=body, capture_output=True, text=True)
    return None if out.returncode == 0 else f"release notes are not on GitHub: {out.stderr.strip()}"


# --- For the dashboard --------------------------------------------------------------------

def overview(repo: Path, pid: str, ticks_path: Path) -> dict | None:
    """Everything a project page shows about releases; None when the project has none."""
    doc = load(repo)
    if not doc:
        return None
    out = {"current": doc["current"], "plan": doc["plan"], "released": doc["released"],
           "options": [], "checklist": [], "building": [], "blockers": [], "folder": None, "error": None}
    if doc["current"]:
        out["options"] = plan_options(doc)
        out["building"] = building(repo, doc)
        try:
            out["checklist"] = checklist(repo, pid, doc, ticks_path)
            # The list itself shows what is untested; only the other reasons need words.
            out["blockers"] = [b for b in blockers(repo, pid, doc, ticks_path)
                               if not b.startswith("not tested: ")]
            wt = worktree_of(repo, doc["current"])
            out["folder"] = str(wt) if wt else None
        except ReleaseError as exc:
            out["error"] = str(exc)
    return out
