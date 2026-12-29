# yiban-daily-scheduler

Cloudflare Worker that reliably dispatches the `yiban-daily.yml` workflow every day.

GitHub Actions' built-in `schedule` trigger is best-effort: runs can be delayed by hours
or dropped entirely. This Worker acts as an external cron trigger instead.

## Behavior

Cron trigger (UTC → Beijing time, UTC+8):

| UTC cron | Beijing time |
| --- | --- |
| `0 4 * * *` | 12:00 |

This is the only automatic trigger. GitHub's built-in `schedule` triggers were removed
from `yiban-daily.yml`, because GitHub can delay them by hours and make them fire at night.

On every trigger the Worker:

1. Lists today's (Beijing date) runs of `yiban-daily.yml` via the GitHub API.
2. If any run is queued/running, it does nothing.
3. If a run completed with `success`, it reads `status.json` from `main`; it does nothing only when `status.json` says today's date is already `complete=true`. A partial run (for example, login failed) does not block the noon dispatch.
4. Otherwise it calls `workflow_dispatch` on `main` to start the daily task.

Because there is only one trigger per day, a failed run is not retried automatically;
manual `workflow_dispatch` remains available if needed.

## Secret

| Name | Description |
| --- | --- |
| `GITHUB_PAT` | Fine-grained PAT scoped to `Moechan-X/yiban-dispatch`, repository permissions **Actions: Read and write** and **Contents: Read** (to read `status.json`; Metadata: Read-only is automatic). |

Never commit the token or put it in `wrangler.toml`; store it with
`wrangler secret put GITHUB_PAT`.

## Deploy

Run from this directory with Wrangler 4:

```powershell
wrangler secret put GITHUB_PAT   # paste the fine-grained PAT when prompted
wrangler deploy
```

To update the schedule or code later, run `wrangler deploy` again.

Worker logs are enabled (`[observability]` in `wrangler.toml`). Each trigger logs a JSON
line with `event: "skip"` or `event: "dispatched"`; view them under Workers & Pages →
`yiban-daily-scheduler` → Logs, or with `wrangler tail`.

## Local test

```powershell
wrangler dev --test-scheduled
# then, in another terminal:
curl "http://localhost:8787/__scheduled?cron=0+4+*+*+*"
```

For local tests create an untracked `.dev.vars` file containing `GITHUB_PAT=...`.
