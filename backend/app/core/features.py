"""Idea index: every registered repo's features.json, merged into one list.

features.json is written by the agents working in each repo. Whether the owner has
TESTED a feature is kept apart, in ~/.helm/tested.json: only the owner ticks it, and
a tick must not leave a repo dirty (approve.sh fast-forwards the main checkout).
"""
from __future__ import annotations

import json
import os
import threading
from datetime import date
from pathlib import Path

from fastapi import HTTPException

from . import gitinfo, registry, releases
from .config import settings

FILE_NAME = "features.json"
STATUSES = ["built", "partial", "unmerged", "planned"]

_lock = threading.Lock()  # sync endpoints run in a threadpool; ticks are read-modify-write


def read(repo: Path) -> tuple[str, list[dict]]:
    """One repo's summary line and entries. Raises ValueError with a readable reason when malformed."""
    path = repo / FILE_NAME
    if not path.exists():
        raise ValueError(f"no {FILE_NAME}")
    try:
        doc = json.loads(path.read_text())
        entries = doc["features"]
        for e in entries:
            if not (isinstance(e["id"], str) and isinstance(e["name"], str)
                    and e["status"] in STATUSES):
                raise ValueError(f"bad entry {e.get('id')!r}")
    except (KeyError, TypeError, AttributeError, ValueError) as exc:
        raise ValueError(f"{FILE_NAME} is not valid: {exc}") from exc
    return str(doc.get("summary") or ""), entries


def load_tested() -> dict:
    if not settings.tested_path.exists():
        return {}
    return json.loads(settings.tested_path.read_text())


def release_line(pid: str, repo: Path) -> dict | None:
    """The project card's version info."""
    try:
        doc = releases.load(repo)
        if not doc:
            return None
        to_test = releases.untested(releases.checklist(
            repo, pid, doc, settings.release_tests_path)) if doc["current"] else []
        return {"current": doc["current"], "to_test": len(to_test),
                "latest": doc["released"][0]["version"] if doc["released"] else None}
    except releases.ReleaseError:
        return None  # the project page shows the reason; the features are still readable


def scan_all() -> dict:
    """Entries from all projects, plus the projects that could not be read — a broken
    file must show up as an error, not as ideas that silently don't exist."""
    tested = load_tested()
    projects, features, errors = [], [], []
    for p in registry.load()["projects"]:
        try:
            repo = Path(p["path"])
            summary, entries = read(repo)
            projects.append({"id": p["id"], "summary": summary,
                             "last_worked": gitinfo.last_worked(repo),
                             "release": release_line(p["id"], repo)})
            for e in entries:
                tick = tested.get(p["id"], {}).get(e["id"])
                features.append({**e, "project": p["id"], "tested_on": tick})
        except (OSError, ValueError) as exc:
            errors.append({"project": p["id"], "error": str(exc)})
    return {"projects": projects, "features": features, "errors": errors, "statuses": STATUSES}


def set_tested(proj: str, feature_id: str, tested: bool) -> dict:
    try:
        known = {e["id"] for e in read(registry.path_of(proj))[1]}
    except (OSError, ValueError) as exc:
        raise HTTPException(409, str(exc))
    if feature_id not in known:
        raise HTTPException(404, f"unknown feature '{feature_id}' in '{proj}'")
    with _lock:
        data = load_tested()
        ticks = data.setdefault(proj, {})
        if tested:
            ticks[feature_id] = date.today().isoformat()
        else:
            ticks.pop(feature_id, None)
        settings.tested_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = settings.tested_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, indent=2, sort_keys=True) + "\n")
        os.replace(tmp, settings.tested_path)
        return {"tested_on": ticks.get(feature_id)}
