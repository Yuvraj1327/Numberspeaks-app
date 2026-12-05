# Supabase keep-alive heartbeat

Supabase pauses free-tier projects after about a week without activity. A tiny
job runs **once a day** and performs one read-only query so the project stays
awake.

| | |
|---|---|
| Script | [`app/jobs/heartbeat.py`](app/jobs/heartbeat.py) |
| Command | `python -m app.jobs.heartbeat` (run from the `backend/` folder) |
| Query | `SELECT id FROM users LIMIT 1` — read-only, result discarded |
| Schedule | `0 2 * * *` = 02:00 UTC = **07:30 AM IST**, daily |
| Config file | [`railway.heartbeat.json`](railway.heartbeat.json) |
| Env vars needed | `SUPABASE_URL`, `SUPABASE_KEY` (nothing else) |
| Tests | `python -m pytest tests/test_heartbeat.py` |

## What it does and does not do

- Never inserts, updates or deletes. Never prints row data.
- Logs one line only: `2026-12-05T02:00:01Z heartbeat SUCCESS`, or
  `... heartbeat FAILURE (ConnectError)` (exception *class* only — never the
  message, URL or key).
- Closes its HTTP sessions in a `finally`, has a 20 s request timeout, and exits
  with code `0` (ok) or `1` (failed) so Railway marks a failed run and the
  container never lingers.
- Builds its own Supabase client and does not import the FastAPI app, so the API
  server and the Flutter app are untouched. Secrets come only from environment
  variables.

## Deploy as a separate Railway Cron service

Keep your existing API service exactly as it is. Add a **second** service:

1. Railway project → **+ New** → **GitHub Repo** → pick this same repo.
2. Open the new service → **Settings** and set:
   - **Service name:** `supabase-heartbeat` (anything you like).
   - **Root Directory:** `backend` (same as the API service).
   - **Config as Code → Config file path:** `/backend/railway.heartbeat.json`
     (this supplies the start command, the cron schedule and "never restart").
     If you prefer the dashboard instead, set these by hand:
     - **Custom Start Command:** `python -m app.jobs.heartbeat`
     - **Cron Schedule:** `0 2 * * *`
     - **Restart Policy:** Never
3. **Variables** tab — add the two variables. To avoid copying the secret, use
   reference variables pointing at the API service (replace `api` with your API
   service's name):
   ```
   SUPABASE_URL = ${{api.SUPABASE_URL}}
   SUPABASE_KEY = ${{api.SUPABASE_KEY}}
   ```
   (or paste the same values). Do **not** add a `PORT`, and do not expose a
   public domain for this service — it serves nothing.
4. **Deploy.** A cron service does not stay running: it builds, then runs at the
   next scheduled time, executes once and stops.
5. Check it right away: service → **Deployments** → the cron deployment's
   **Run now** (or "Trigger run") button, then open **Logs**. Expect exactly one
   line ending in `heartbeat SUCCESS`.

> Railway cron runs in **UTC**. `0 2 * * *` fires at 02:00 UTC every day
> (07:30 IST). Railway skips a run if the previous one is still active, which is
> why the script has a timeout and always exits.

## Run it by hand (local check)

```bash
cd backend
source venv/bin/activate        # uses the SUPABASE_* values from backend/.env
python -m app.jobs.heartbeat    # -> 2026-12-05T17:03:10Z heartbeat SUCCESS
echo $?                         # 0 = ok, 1 = failed
```

## Troubleshooting

| Log line | Meaning / fix |
|---|---|
| `FAILURE (RuntimeError)` | `SUPABASE_URL` / `SUPABASE_KEY` not set on the cron service. |
| `FAILURE (ConnectError)` / `ConnectTimeout` | Wrong URL, or Supabase unreachable / project paused. Un-pause in the Supabase dashboard; the next run will succeed. |
| `FAILURE (APIError)` | Key rejected (wrong key / not the service-role key) or the `users` table is missing. |
| No log at all | The service has no Cron Schedule set, or the config file path is wrong. |
