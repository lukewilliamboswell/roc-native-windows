"""Regression tests against the host's actual capture schema."""

import sqlite3
import tempfile
import unittest
from pathlib import Path

import check_observatory as check


class Recordings(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        self.db.executescript((check.ROOT / "host/src/observe/schema.sql").read_text(encoding="utf8"))
        self.db.executemany(
            "INSERT INTO measurement_status (family,required_detail,status,reason) VALUES (?,'summary','complete','')",
            [(name,) for name in check.REQUIRED],
        )
        self.db.executescript("""
            INSERT INTO metadata VALUES ('clean_shutdown','1'),('final_state','complete');
            INSERT INTO threads VALUES (1,1,'ui',0,NULL);
        """)
        self.row("recorder_health")
        self.row("ticks", kind="poll")
        self.row("turns", kind="mount")
        self.row("syncs", is_mount=1)

    def row(self, table, **fields):
        columns = self.db.execute(f"PRAGMA table_info({table})")
        values = {"id": 1, "thread_id": 1, **fields}
        args = [values.get(column[1], 0) for column in columns]
        self.db.execute(f"INSERT INTO {table} VALUES ({','.join('?' * len(args))})", args)

    def test_slow_frame_is_diagnostic(self):
        self.row("findings", kind="slow")
        errors, findings, _ = check.inspect(self.db)
        self.assertEqual(errors, [])
        self.assertEqual(findings["slow"], 1)

    def test_catches_incomplete_evidence(self):
        for mutation in (
            "DELETE FROM measurement_status WHERE family='findings'",
            "DELETE FROM metadata WHERE key='clean_shutdown'",
            "UPDATE measurement_status SET status='partial'",
            "UPDATE recorder_health SET omitted_events=1",
            "DELETE FROM recorder_health",
            "DELETE FROM turns",
            "INSERT INTO gaps VALUES (1,1,'ticks',1,0,1)",
        ):
            with self.subTest(mutation=mutation):
                self.db.execute("SAVEPOINT healthy")
                self.db.execute(mutation)
                self.assertTrue(check.inspect(self.db)[0])
                self.db.execute("ROLLBACK TO healthy")

    def test_catches_major_findings(self):
        for kind in ("paint-in-sync", "per-node", "whole-redraw"):
            self.row("findings", kind=kind)
            self.assertIn(f"1 {kind} findings", check.inspect(self.db)[0])
            self.db.execute("DELETE FROM findings")
        self.row("worker_jobs", wait="none", released_by="owner", outcome="lost-memory")
        self.row("logs", level="crash")
        self.row("spec_steps", passed=0)
        self.assertEqual(len(check.inspect(self.db)[0]), 3)

    def test_only_current_log_can_supply_a_recording(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            app = root / "examples/counter"
            folder = app / "build/specs/add-123"
            folder.mkdir(parents=True)
            (folder / "observatory.db").touch()
            self.assertFalse(check.recordings(root, []))
            log = ["PASS tests/specs\\add.scm", f"  Artifacts in {folder}"]
            self.assertIn(("counter", "tests/specs/add.scm"), check.recordings(root, log))
            with self.assertRaises(ValueError):
                check.recordings(root, log + log)
