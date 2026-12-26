# yiban-dispatch

GitHub Actions cloud runner for the Yiban daily tasks (no local watcher / home-broadband runner).

- `.github/workflows/yiban-daily.yml`: runs daily at `22:30 UTC` (北京时间 06:30) and on manual `workflow_dispatch`.
- `tools/yiban-cloud-run.sh`: scans public China-egress HTTP proxies, prechecks the `yiban_user_token`, and runs `tools/yiban-daily.ps1` through a working proxy.
- Token expiry (about 24 h): when `m.yiban.cn/api/v4/...` returns `106`, the runner automatically logs in with account/password (`tools/yiban-cloud-login.ps1`), solves the Shumei captcha with headless Chrome, saves fresh cookies for the runner, and resumes the daily quota.

## Repository secrets

- Required for automatic re-login: `YIBAN_ACCOUNT`, `YIBAN_PASSWORD`.
- Optional: `YIBAN_COOKIE_WEB`, `YIBAN_COOKIE_YMM`, `YIBAN_TOKEN_WEB` (initial/bootstrap cookies; can become expired).
- `tools/yiban-cloud-login.ps1` exit codes: `0` ok, `10` bad credentials (`0000`/`0001`, stop at once), `11` `717` SMS verification (stop at once), `12` captcha/network/other (retry with another proxy, 3 attempts total by default), `13` missing credentials.
- Headless Chrome solves the Shumei captcha directly (no proxy); set optional env `YIBAN_CAPTCHA_BROWSER_PROXY` only if Chrome should use a proxy too.
- If login returns `717` (SMS second-factor), the run stops with `status.json.reason = login_717_sms_required`.
- To pass `717`: dispatch workflow `yiban-sms-login` with `mode=send` (calls `sendVcodeAjax`, sends SMS to the masked phone), store the received code in repo secret `YIBAN_SMS_CODE`, then dispatch the same workflow with `mode=verify` (calls `checkVcodeAjax` + `doLoginAjax` with `is_trust=1`, then runs the daily task). Delete the `YIBAN_SMS_CODE` secret afterwards. If the first `verify` returns `SMS_BAD_CREDENTIALS code=0001`, wait ~2 minutes and re-run `verify` with the same code (the code stays valid; no need to resend).
- Measured 2026-12-26: `is_trust=1` does NOT carry over to a fresh runner session — 10h after a successful SMS verification, a probe login from a new runner/session (no cookies) got `717` again. So expect one SMS round-trip after each token expiry (every ~24h) with the current password-login flow.

## Result

`status.json` records `state` (`succeeded` / `partial`), `complete`, `reason`, `date`, `counts` (`signin`/`like`/`comment`/`post`), `attempts`, and `elapsedSec`.
`build/yiban_run_state.json` stores the per-day dedup counters.

This repository contains no credentials, cookies, or tokens in source form; secrets are injected only into the runner workspace at execution time.
