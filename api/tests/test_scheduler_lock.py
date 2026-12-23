"""Only one scheduler may run ticks. PostgreSQL advisory lock; SQLite has a single process anyway."""
import threading

import pytest
from django.core.management import call_command
from django.core.management.base import CommandError
from django.db import connection, connections

from apps.core.management.commands.run_scheduler import holds_scheduler_lock


@pytest.mark.django_db
def test_sqlite_always_holds_the_lock():
    if connection.vendor == "postgresql":
        pytest.skip("SQLite behaviour")
    assert holds_scheduler_lock() is True


@pytest.mark.django_db(transaction=True)
@pytest.mark.skipif(connection.vendor != "postgresql", reason="advisory locks need PostgreSQL")
def test_second_scheduler_cannot_take_the_lock():
    held, release = threading.Event(), threading.Event()
    first = {}

    def running_scheduler():
        """Another container: holds the lock on its own database connection."""
        try:
            first["holds"] = holds_scheduler_lock()
            first["still_holds"] = holds_scheduler_lock()  # re-entrant, so checking every tick is safe
            held.set()
            release.wait(timeout=30)
        finally:
            held.set()
            connections.close_all()  # ending the session releases the lock

    thread = threading.Thread(target=running_scheduler)
    thread.start()
    try:
        assert held.wait(timeout=30) and first == {"holds": True, "still_holds": True}
        # The command installs signal handlers, so it has to run in the main thread.
        with pytest.raises(CommandError, match="Another scheduler"):
            call_command("run_scheduler", "--once")
    finally:
        release.set()
        thread.join()
    try:
        assert holds_scheduler_lock() is True  # free again once the first scheduler is gone
    finally:
        with connection.cursor() as cursor:
            cursor.execute("SELECT pg_advisory_unlock_all()")
