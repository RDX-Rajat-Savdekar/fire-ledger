"""Database address and schema."""
import os
from pathlib import Path

import psycopg

URL = os.environ.get("DATABASE_URL", "postgresql://fireledger:local-only@127.0.0.1:5433/fireledger")

# UTC in every session, so a time never depends on how the database server is set up.
OPTIONS = {"autocommit": True, "options": "-c timezone=UTC"}


def connect(url: str = URL) -> psycopg.Connection:
    """Autocommit, so every `with conn.transaction()` block is one real transaction."""
    return psycopg.connect(url, **OPTIONS)


def create_schema(conn: psycopg.Connection) -> None:
    with conn.transaction():
        conn.execute("SELECT pg_advisory_xact_lock(7010)")  # two starters at once would collide
        conn.execute((Path(__file__).parent / "schema.sql").read_text())
