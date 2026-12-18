from __future__ import annotations

from fastapi import APIRouter, HTTPException, WebSocket, WebSocketDisconnect
from pydantic import BaseModel

from ..core import actions, board, features, gitinfo, registry, releases
from ..core.config import settings
from ..core.watcher import watcher

router = APIRouter(prefix="/api/v1")


@router.get("/health")
def health() -> dict:
    return {"status": "ok"}


@router.get("/projects")
def projects() -> dict:
    reg = registry.load()
    for p in reg["projects"]:
        try:
            # resolve() rejects a repo without a board, which lands in the except below
            tasks = board.scan(registry.resolve(p["id"]))
            p["counts"] = {st: sum(1 for t in tasks if t.get("status") == st)
                           for st in board.STATUSES}
        except Exception:
            p["counts"] = None  # missing/uninitialized repo still shows in the list
    return reg


@router.post("/projects/{proj}/activate")
def activate(proj: str) -> dict:
    return registry.set_active(proj)


@router.get("/features")
def get_features() -> dict:
    return features.scan_all()


class TestedBody(BaseModel):
    tested: bool


@router.put("/projects/{proj}/features/{feature_id}/tested")
def put_tested(proj: str, feature_id: str, body: TestedBody) -> dict:
    return features.set_tested(proj, feature_id, body.tested)


def _release(proj: str, change=None) -> dict:
    """Apply a change, if any, and return the project's releases as the page shows them."""
    repo = registry.path_of(proj)
    try:
        if change:
            change(repo)
        return {"release": releases.overview(repo, proj, settings.release_tests_path)}
    except releases.ReleaseError as exc:
        raise HTTPException(409, str(exc)) from exc


@router.get("/projects/{proj}/release")
def get_release(proj: str) -> dict:
    return _release(proj)


@router.put("/projects/{proj}/release/tested/{feature_id}")
def put_release_tested(proj: str, feature_id: str, body: TestedBody) -> dict:
    return _release(proj, lambda repo: releases.set_tick(
        repo, proj, feature_id, body.tested, settings.release_tests_path))


class PlanBody(BaseModel):
    version: str | None = None


@router.put("/projects/{proj}/plan/{feature_id}")
def put_plan(proj: str, feature_id: str, body: PlanBody) -> dict:
    return _release(proj, lambda repo: releases.set_plan(repo, feature_id, body.version))


@router.get("/projects/{proj}/board")
def get_board(proj: str) -> dict:
    repo = registry.resolve(proj)
    tasks = board.scan(repo)
    # A project that doesn't use releases shouldn't get an empty column for them.
    uses = (repo / releases.FILE).exists() or any(t.get("status") == "in-release" for t in tasks)
    return {"tasks": tasks, "statuses": [s for s in board.STATUSES if uses or s != "in-release"]}


@router.get("/projects/{proj}/tasks/{task_id}")
def get_task(proj: str, task_id: str) -> dict:
    repo = registry.resolve(proj)
    t = board.detail(repo, task_id)
    # Feature tasks share worktree .worktrees/feat-<slug> + branch feat/<slug>.
    feat = t.get("feature") or ""
    wt_key = f"feat-{feat}" if feat else task_id
    branch = f"feat/{feat}" if feat else f"task/{task_id}"
    wts = {w["task_id"]: w for w in gitinfo.worktrees(repo)}
    t["worktree"] = wts.get(wt_key)
    # PR lookup only here (never in the board list): gh is slow.
    t["pr"] = gitinfo.pr_status(repo, task_id, settings.pr_cache_ttl, branch=branch) \
        if t.get("status") in ("in-review", "changes-requested") else None
    return t


@router.get("/projects/{proj}/agents")
def get_agents(proj: str) -> dict:
    repo = registry.resolve(proj)
    owned = {t["id"]: t for t in board.scan(repo) if t.get("owner")}
    wts = gitinfo.worktrees(repo)
    for w in wts:
        t = owned.get(w["task_id"], {})
        w["owner"] = t.get("owner")
        w["status"] = t.get("status")
        w["title"] = t.get("title")
    return {"worktrees": wts, "gh_authenticated": gitinfo.gh_ok(repo)}


@router.get("/projects/{proj}/activity")
def get_activity(proj: str) -> dict:
    return {"events": gitinfo.activity(registry.resolve(proj))}


class ClaimBody(BaseModel):
    agent: str


class ApproveBody(BaseModel):
    local: bool = False


class RejectBody(BaseModel):
    reason: str


class UnclaimBody(BaseModel):
    force: bool = False


@router.post("/projects/{proj}/tasks/{task_id}/claim")
async def claim(proj: str, task_id: str, body: ClaimBody) -> dict:
    return await actions.run_script(registry.resolve(proj), "claim.sh", [task_id, body.agent])


@router.post("/projects/{proj}/tasks/{task_id}/approve")
async def approve(proj: str, task_id: str, body: ApproveBody) -> dict:
    args = [task_id] + (["--local"] if body.local else [])
    return await actions.run_script(registry.resolve(proj), "approve.sh", args)


@router.post("/projects/{proj}/tasks/{task_id}/reject")
async def reject(proj: str, task_id: str, body: RejectBody) -> dict:
    return await actions.run_script(registry.resolve(proj), "reject.sh", [task_id, body.reason])


@router.post("/projects/{proj}/tasks/{task_id}/unclaim")
async def unclaim(proj: str, task_id: str, body: UnclaimBody) -> dict:
    args = [task_id] + (["--force"] if body.force else [])
    return await actions.run_script(registry.resolve(proj), "unclaim.sh", args)


@router.websocket("/projects/{proj}/ws")
async def ws_endpoint(ws: WebSocket, proj: str) -> None:
    repo = registry.resolve(proj)
    await ws.accept()
    await watcher.subscribe(proj, repo, ws)
    try:
        while True:  # inbound messages are ignored; the socket is push-only
            await ws.receive_text()
    except WebSocketDisconnect:
        pass
    finally:
        await watcher.unsubscribe(proj, ws)
