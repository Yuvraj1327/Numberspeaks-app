"""
Supabase keep-alive heartbeat.

Supabase pauses free-tier projects that see no activity for a week. This
script is run once a day by a SEPARATE Railway Cron service (see
README_HEARTBEAT.md) and does exactly one harmless thing: a read-only query
against the real database.

    python -m app.jobs.heartbeat

Guarantees
  * Read-only: one `SELECT id FROM users LIMIT 1`. No insert/update/delete,
    and it never returns or prints any row data.
  * Secrets: SUPABASE_URL / SUPABASE_KEY come from environment variables only
    and are never logged. Failures log the exception *class name* only (not
    its message, which could echo request details).
  * Output: one line, `<UTC timestamp> heartbeat SUCCESS|FAILURE`.
  * Exit: connections are closed in a `finally`, and the process exits with
    code 0 on success / 1 on failure, so Railway shows a failed run and the
    cron container never lingers.
  * Isolated: it builds its own client; it does not import or touch the
    FastAPI app, so the API server and the Flutter app are unaffected.
"""

import sys
from datetime import datetime, timezone
from typing import Callable, Optional

from supabase import Client, ClientOptions, create_client

from app.core.config import get_settings

# Table used for the read. `users` is the same table /health/db already reads.
HEARTBEAT_TABLE = "users"
# Hard cap so a hung network call cannot keep the cron container running.
REQUEST_TIMEOUT_SECONDS = 20


def _log(outcome: str, error: Optional[BaseException] = None) -> None:
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    line = f"{stamp} heartbeat {outcome}"
    if error is not None:
        line += f" ({type(error).__name__})"
    print(line, flush=True)


def _close(client: Client) -> None:
    """Close every HTTP session the client opened; never raises."""
    for closer in (client.postgrest.session.close, client.auth.close):
        try:
            closer()
        except Exception:  # noqa: BLE001 - best effort, process is exiting
            pass


def _default_client_factory(url: str, key: str) -> Client:
    return create_client(
        url,
        key,
        options=ClientOptions(
            postgrest_client_timeout=REQUEST_TIMEOUT_SECONDS,
            auto_refresh_token=False,
            persist_session=False,
        ),
    )


def run_heartbeat(client_factory: Callable[[str, str], Client] = _default_client_factory) -> int:
    """Run one read-only query. Returns the process exit code (0 ok, 1 failed)."""
    client: Optional[Client] = None
    try:
        settings = get_settings()
        if not settings.has_supabase_config:
            _log("FAILURE", RuntimeError("not configured"))
            return 1

        client = client_factory(settings.SUPABASE_URL, settings.SUPABASE_KEY)
        # Read-only: one column, one row. The result is deliberately discarded.
        client.table(HEARTBEAT_TABLE).select("id").limit(1).execute()
        _log("SUCCESS")
        return 0
    except Exception as exc:  # noqa: BLE001 - any failure must become exit code 1
        _log("FAILURE", exc)
        return 1
    finally:
        if client is not None:
            _close(client)


if __name__ == "__main__":
    sys.exit(run_heartbeat())
