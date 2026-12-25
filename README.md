# yiban-dispatch

GitHub Actions cloud runner for the Yiban daily tasks (no local watcher / home-broadband runner).

- `.github/workflows/yiban-daily.yml`: runs daily at `22:30 UTC` (北京时间 06:30) and on manual `workflow_dispatch`.
- `tools/yiban-cloud-run.sh`: scans public China-egress HTTP proxies, prechecks the `yiban_user_token`, and runs `tools/yiban-daily.ps1` through a working proxy.
- Token expiry (about 24 h): when `m.yiban.cn/api/v4/...` returns `106`, the runner automatically logs in with account/password (`tools/yiban-cloud-login.ps1`), solves the Shumei captcha with headless Chrome, saves fresh cookies for the runner, and resumes the daily quota.

## Repository secrets

- Required for automatic re-login: `YIBAN_ACCOUNT`, `YIBAN_PASSWORD`.
- Optional: `YIBAN_COOKIE_WEB`, `YIBAN_COOKIE_YMM`, `YIBAN_TOKEN_WEB` (initial/bootstrap cookies; can become expired).
- If login returns `717` (SMS second-factor), the run stops with `status.json.reason = login_717_sms_required`; the SMS cannot be automated in the runner.

## Result

`status.json` records `state` (`succeeded` / `partial`), `complete`, `reason`, `date`, `counts` (`signin`/`like`/`comment`/`post`), `attempts`, and `elapsedSec`.
`build/yiban_run_state.json` stores the per-day dedup counters.

This repository contains no credentials, cookies, or tokens in source form; secrets are injected only into the runner workspace at execution time.
