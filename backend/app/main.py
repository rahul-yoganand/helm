"""Helm dashboard backend.

Reads any registered repo's markdown task board (files in git are the source of
truth — no database), streams change events over WebSocket, and runs board
actions by shelling out to that repo's own tasks/*.sh scripts.

Run: uvicorn app.main:app --port 8642 --reload
"""
from __future__ import annotations

from pathlib import Path

from fastapi import FastAPI
from fastapi.staticfiles import StaticFiles

from .api.routes import router

app = FastAPI(title="Helm", version="0.1.0")
app.include_router(router)

# The dashboard as a web page, for machines without Xcode (`flutter build web`).
# Same origin as the API, so no CORS is opened. Mounted last: it catches every other path.
_web = Path(__file__).resolve().parents[2] / "frontend" / "build" / "web"
if _web.is_dir():
    app.mount("/", StaticFiles(directory=_web, html=True), name="web")
