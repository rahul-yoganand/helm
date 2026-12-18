"""Run from backend/: python -m unittest discover tests"""
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from fastapi import HTTPException

from app.api import routes
from app.core import features, gitinfo, registry
from app.core.config import settings

ENTRY = {"id": "a", "name": "A", "problem": "p", "status": "built"}


class FeaturesTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        old = settings.registry_path, settings.tested_path
        self.addCleanup(lambda: (setattr(settings, "registry_path", old[0]),
                                 setattr(settings, "tested_path", old[1])))
        settings.registry_path = self.root / "projects.json"
        settings.tested_path = self.root / "state" / "tested.json"
        self.projects = []

    def project(self, pid, text=None):
        repo = self.root / pid
        repo.mkdir()
        if text is not None:
            (repo / "features.json").write_text(text)
        self.projects.append({"id": pid, "path": str(repo)})
        registry.save({"projects": self.projects, "active": None})
        return repo

    def test_merges_projects_and_reports_unreadable_ones(self):
        self.project("good", json.dumps({"summary": "S", "features": [ENTRY]}))
        self.project("missing")
        self.project("broken", "{")
        self.project("badstatus", json.dumps({"features": [{**ENTRY, "status": "done"}]}))
        out = routes.get_features()
        self.assertEqual([(f["project"], f["id"]) for f in out["features"]], [("good", "a")])
        self.assertEqual(out["projects"], [{"id": "good", "summary": "S", "last_worked": None, "release": None}])
        self.assertEqual([e["project"] for e in out["errors"]], ["missing", "broken", "badstatus"])

    def test_tick_is_stored_outside_the_repo_and_can_be_cleared(self):
        text = json.dumps({"features": [ENTRY]})
        repo = self.project("good", text)
        tick = routes.put_tested("good", "a", routes.TestedBody(tested=True))["tested_on"]
        self.assertEqual(routes.get_features()["features"][0]["tested_on"], tick)
        self.assertEqual((repo / "features.json").read_text(), text)
        routes.put_tested("good", "a", routes.TestedBody(tested=False))
        self.assertIsNone(routes.get_features()["features"][0]["tested_on"])

    def test_tick_rejects_unknown_project_and_feature(self):
        self.project("good", json.dumps({"features": [ENTRY]}))
        for proj, fid in (("nope", "a"), ("good", "nope")):
            with self.assertRaises(HTTPException) as ctx:
                features.set_tested(proj, fid, True)
            self.assertEqual(ctx.exception.status_code, 404)

    def test_last_worked_skips_upkeep_commits(self):
        repo = self.project("r")

        def commit(name, date):
            (repo / name).parent.mkdir(exist_ok=True)
            (repo / name).write_text(date)
            for args in (["add", "."], ["-c", "user.name=t", "-c", "user.email=t@t", "commit",
                                        "-qm", "x"]):
                subprocess.run(["git", *args], cwd=repo, check=True,
                               env={"PATH": "/usr/bin:/bin:/opt/homebrew/bin",
                                    "GIT_COMMITTER_DATE": date, "HOME": str(self.root)})

        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        commit("app.py", "2026-01-01T10:00:00+00:00")
        for i, name in enumerate(("features.json", "CLAUDE.md", "tasks/T-1.md")):
            commit(name, f"2026-01-0{i + 2}T10:00:00+00:00")
        self.assertTrue(gitinfo.last_worked(repo).startswith("2026-01-01T10:00:00"))

    def test_project_without_a_board_is_listed_without_counts(self):
        self.project("noboard")
        self.assertIsNone(routes.projects()["projects"][0]["counts"])


if __name__ == "__main__":
    unittest.main()
