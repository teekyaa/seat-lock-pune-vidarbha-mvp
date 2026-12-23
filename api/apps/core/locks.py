"""One-process-at-a-time locks for long-running commands."""
from django.db import connection


def try_process_lock(key):
    """True if this process holds the lock (PostgreSQL), or on SQLite where there is one process.

    pg_try_advisory_lock is re-entrant within a session, so checking before every pass is safe. The
    lock is tied to the database session: if the connection drops, the lock goes with it, and this
    returns False when another process has taken over.
    """
    if connection.vendor != "postgresql":
        return True
    with connection.cursor() as cursor:
        cursor.execute("SELECT pg_try_advisory_lock(%s)", [key])
        return bool(cursor.fetchone()[0])
