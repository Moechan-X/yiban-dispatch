# yiban-dispatch

Public timer-only repository for the Yiban daily task.

- `.github/workflows/trigger.yml` runs every day at 22:30 UTC (06:30 Asia/Shanghai) and on manual `workflow_dispatch`.
- Each run writes `request.json` (`requestedAt`, `runId`, `attempt`, `event`).
- A local watcher on the home network polls `request.json`, runs the task with the home broadband egress, and writes the result to `status.json`.
- This repository contains no credentials, cookies, tokens or task logs.
