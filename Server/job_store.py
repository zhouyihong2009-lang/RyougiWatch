"""SQLite persistence for V23.1 asynchronous chat jobs."""

from __future__ import annotations

import os
import sqlite3
import time
import uuid
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Callable, Dict, Optional, Tuple


DIRECT_HISTORY_PAIRS = 8
DIRECT_HISTORY_BYTES = 32 * 1024
PHASE_ORDER = ("queued", "dispatching", "delivered", "thinking", "replying")


class QueueFullError(RuntimeError):
    pass


class JobStore:
    def __init__(self, data_dir: Path, maximum_active_jobs: int = 100) -> None:
        self.data_dir = data_dir
        self.maximum_active_jobs = maximum_active_jobs
        self.data_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            os.chmod(self.data_dir, 0o700)
        except OSError:
            pass
        self.database_path = self.data_dir / "jobs.sqlite3"
        self._initialize()
        try:
            os.chmod(self.database_path, 0o600)
        except OSError:
            pass

    def _connect(self) -> sqlite3.Connection:
        connection = sqlite3.connect(self.database_path, timeout=10.0)
        connection.row_factory = sqlite3.Row
        connection.execute("PRAGMA foreign_keys = ON")
        connection.execute("PRAGMA busy_timeout = 10000")
        return connection

    @contextmanager
    def _connection(self):
        connection = self._connect()
        try:
            with connection:
                yield connection
        finally:
            connection.close()

    def _initialize(self) -> None:
        with self._connection() as connection:
            connection.executescript(
                """
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = NORMAL;

                CREATE TABLE IF NOT EXISTS jobs (
                    job_id TEXT PRIMARY KEY,
                    request_id TEXT NOT NULL UNIQUE,
                    conversation_id TEXT NOT NULL,
                    session_id TEXT NOT NULL,
                    status TEXT NOT NULL CHECK(status IN ('queued', 'running', 'completed', 'failed')),
                    request_text TEXT NOT NULL,
                    thinking_level TEXT NOT NULL DEFAULT 'off',
                    result_text TEXT,
                    error_code TEXT,
                    created_at REAL NOT NULL,
                    started_at REAL,
                    completed_at REAL
                );

                CREATE INDEX IF NOT EXISTS idx_jobs_request_id ON jobs(request_id);
                CREATE INDEX IF NOT EXISTS idx_jobs_status_created ON jobs(status, created_at);
                CREATE INDEX IF NOT EXISTS idx_jobs_completed_at ON jobs(completed_at);

                DROP TABLE IF EXISTS devices;
                """
            )
            connection.execute("BEGIN IMMEDIATE")
            columns = {column["name"] for column in connection.execute("PRAGMA table_info(jobs)")}
            if "thinking_level" not in columns:
                connection.execute("ALTER TABLE jobs ADD COLUMN thinking_level TEXT NOT NULL DEFAULT 'off'")
            for name, definition in (
                ("model", "TEXT"),
                ("show_thinking", "INTEGER NOT NULL DEFAULT 0"),
                ("phase", "TEXT"),
                ("thinking_preview", "TEXT"),
                ("photo", "TEXT"),
            ):
                if name not in columns:
                    connection.execute(f"ALTER TABLE jobs ADD COLUMN {name} {definition}")
            connection.execute(
                "CREATE INDEX IF NOT EXISTS idx_jobs_direct_conversation "
                "ON jobs(conversation_id, status, completed_at) WHERE model IS NOT NULL"
            )
            # A process killed during a request leaves no trustworthy
            # completion record. Requeue it so restart persistence is useful.
            connection.execute(
                "UPDATE jobs SET status='queued', phase='queued', started_at=NULL, "
                "result_text=NULL, thinking_preview=NULL "
                "WHERE status='running'"
            )
            connection.execute("UPDATE jobs SET phase='queued' WHERE status='queued' AND phase IS NULL")

    @staticmethod
    def _row(row: Optional[sqlite3.Row]) -> Optional[Dict[str, Any]]:
        return dict(row) if row is not None else None

    def create_or_get_job(
        self,
        *,
        request_id: str,
        conversation_id: str,
        session_id: str,
        request_text: str,
        retry_failed: bool = True,
        thinking_level: str = "off",
        model: Optional[str] = None,
        show_thinking: bool = False,
        photo: Optional[str] = None,
        validate_new: Optional[Callable[[], object]] = None,
    ) -> Tuple[Dict[str, Any], bool]:
        connection = self._connect()
        try:
            connection.execute("BEGIN IMMEDIATE")
            existing = connection.execute(
                "SELECT * FROM jobs WHERE request_id=?", (request_id,)
            ).fetchone()
            if existing is not None:
                if existing["status"] == "failed" and retry_failed:
                    connection.execute(
                        """
                        UPDATE jobs
                        SET status='queued', phase='queued', started_at=NULL, completed_at=NULL,
                            result_text=NULL, error_code=NULL, thinking_preview=NULL
                        WHERE job_id=?
                        """,
                        (existing["job_id"],),
                    )
                    existing = connection.execute(
                        "SELECT * FROM jobs WHERE job_id=?", (existing["job_id"],)
                    ).fetchone()
                connection.commit()
                return dict(existing), False

            if validate_new is not None:
                validate_new()
            active = connection.execute(
                "SELECT COUNT(*) FROM jobs WHERE status IN ('queued', 'running')"
            ).fetchone()[0]
            if active >= self.maximum_active_jobs:
                connection.rollback()
                raise QueueFullError("async job queue is full")

            job_id = str(uuid.uuid4())
            connection.execute(
                """
                INSERT INTO jobs (
                    job_id, request_id, conversation_id, session_id,
                    status, phase, request_text, created_at, thinking_level, model, show_thinking, photo
                ) VALUES (?, ?, ?, ?, 'queued', 'queued', ?, ?, ?, ?, ?, ?)
                """,
                (job_id, request_id, conversation_id, session_id, request_text,
                 time.time(), thinking_level, model, show_thinking, photo),
            )
            row = connection.execute("SELECT * FROM jobs WHERE job_id=?", (job_id,)).fetchone()
            connection.commit()
            return dict(row), True
        finally:
            connection.close()

    def get_job(self, job_id: str) -> Optional[Dict[str, Any]]:
        with self._connection() as connection:
            return self._row(connection.execute("SELECT * FROM jobs WHERE job_id=?", (job_id,)).fetchone())

    def claim_next_job(self) -> Optional[Dict[str, Any]]:
        connection = self._connect()
        try:
            connection.execute("BEGIN IMMEDIATE")
            row = connection.execute(
                """
                SELECT queued.* FROM jobs AS queued
                WHERE queued.status='queued' AND (queued.model IS NULL OR NOT EXISTS (
                    SELECT 1 FROM jobs AS active
                    WHERE active.status='running' AND active.model IS NOT NULL
                    AND active.conversation_id=queued.conversation_id
                ))
                ORDER BY queued.created_at, queued.rowid LIMIT 1
                """
            ).fetchone()
            if row is None:
                connection.commit()
                return None
            now = time.time()
            updated = connection.execute(
                "UPDATE jobs SET status='running', started_at=? "
                "WHERE job_id=? AND status='queued'",
                (now, row["job_id"]),
            ).rowcount
            if updated != 1:
                connection.rollback()
                return None
            claimed = connection.execute(
                "SELECT * FROM jobs WHERE job_id=?", (row["job_id"],)
            ).fetchone()
            connection.commit()
            return dict(claimed)
        finally:
            connection.close()

    def update_partial_result(self, job_id: str, text: str) -> None:
        with self._connection() as connection:
            connection.execute(
                "UPDATE jobs SET result_text=?, phase='replying' WHERE job_id=? AND status='running'",
                (text, job_id),
            )

    def update_phase(self, job_id: str, phase: str, preview: Optional[str] = None) -> None:
        allowed = PHASE_ORDER[:PHASE_ORDER.index(phase) + 1]
        placeholders = ",".join("?" for _ in allowed)
        with self._connection() as connection:
            connection.execute(
                f"""
                UPDATE jobs SET phase=CASE WHEN phase IN ({placeholders}) THEN ? ELSE phase END,
                    thinking_preview=CASE WHEN show_thinking AND ? IS NOT NULL
                        THEN ? ELSE thinking_preview END
                WHERE job_id=? AND status='running'
                """,
                (*allowed, phase, preview, preview, job_id),
            )

    def direct_history(self, conversation_id: str) -> list[tuple[str, str]]:
        with self._connection() as connection:
            rows = connection.execute(
                """
                SELECT request_text, result_text FROM jobs
                WHERE conversation_id=? AND model IS NOT NULL AND status='completed'
                ORDER BY completed_at DESC, rowid DESC LIMIT ?
                """,
                (conversation_id, DIRECT_HISTORY_PAIRS),
            ).fetchall()
        history = []
        remaining = DIRECT_HISTORY_BYTES
        for user, assistant in rows:
            size = len(user.encode("utf-8")) + len(assistant.encode("utf-8"))
            if size > remaining:
                # Preserve a contiguous suffix of whole exchanges.
                break
            history.append((user, assistant))
            remaining -= size
        history.reverse()
        return history

    def complete_job(self, job_id: str, result_text: str) -> None:
        with self._connection() as connection:
            connection.execute(
                """
                UPDATE jobs
                SET status='completed', phase='replying', result_text=?, error_code=NULL, completed_at=?
                WHERE job_id=? AND status='running'
                """,
                (result_text, time.time(), job_id),
            )

    def fail_job(self, job_id: str, error_code: str) -> None:
        with self._connection() as connection:
            connection.execute(
                """
                UPDATE jobs
                SET status='failed', result_text=NULL, thinking_preview=NULL, error_code=?, completed_at=?
                WHERE job_id=? AND status='running'
                """,
                (error_code, time.time(), job_id),
            )

    def cleanup_expired(self, ttl_seconds: int) -> int:
        cutoff = time.time() - ttl_seconds
        with self._connection() as connection:
            return connection.execute(
                "DELETE FROM jobs WHERE status IN ('completed', 'failed') "
                "AND completed_at IS NOT NULL AND completed_at < ?",
                (cutoff,),
            ).rowcount

    def counts(self) -> Dict[str, int]:
        result = {"queued": 0, "running": 0, "completed": 0, "failed": 0}
        with self._connection() as connection:
            for row in connection.execute("SELECT status, COUNT(*) AS count FROM jobs GROUP BY status"):
                result[row["status"]] = row["count"]
        return result
