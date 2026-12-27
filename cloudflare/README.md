# yiban-daily-scheduler

Cloudflare Worker that reliably dispatches the `yiban-daily.yml` workflow every day.

GitHub Actions' built-in `schedule` trigger is best-effort: runs can be delayed by hours
or dropped entirely. This Worker acts as an external cron trigger instead.

## Behavior

Cron triggers (UTC → Beijing time, UTC+8):

| UTC cron | Beijing time |
| --- | --- |
| `2 4 * * *` | 12:02 |
| `32 4 * * *` | 12:32 |
| `2 5 * * *` | 13:02 |
| `2 6 * * *` | 14:02 |

On every trigger the Worker:

1. Lists today's (Beijing date) runs of `yiban-daily.yml` via the GitHub API.
2. If any run is queued/running, or already completed with `success`, it does nothing.
3. Otherwise it calls `workflow_dispatch` on `main` to start the daily task.

The workflow itself is idempotent, so the later GitHub `schedule` fallback slots
(12:17 / 14:47 / 17:17 Beijing) exit quickly when the daily quota is already complete.

## Secret

| Name | Description |
| --- | --- |
| `GITHUB_PAT` | Fine-grained PAT scoped to `Moechan-X/yiban-dispatch`, repository permission **Actions: Read and write** (Metadata: Read-only is automatic). |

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
curl "http://localhost:8787/__scheduled?cron=2+4+*+*+*"
```

For local tests create an untracked `.dev.vars` file containing `GITHUB_PAT=...`.
