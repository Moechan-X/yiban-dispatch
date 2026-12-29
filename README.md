# yiban-dispatch

GitHub Actions cloud runner for the Yiban daily tasks (no local watcher / home-broadband runner).

- `.github/workflows/yiban-daily.yml`: triggered automatically once per day at 12:00 Beijing time by the Cloudflare Worker in `cloudflare/` (`0 4 * * *` UTC), or manually via `workflow_dispatch`. GitHub's built-in `schedule` triggers are intentionally disabled so delayed schedule runs cannot fire in the early morning.
- `tools/yiban-cloud-run.sh`: scans public China-egress HTTP proxies, prechecks the `yiban_user_token`, and runs `tools/yiban-daily.ps1` through a working proxy.
- Token expiry (about 24 h): when `m.yiban.cn/api/v4/...` returns `106`, the runner automatically logs in with account/password (`tools/yiban-cloud-login.ps1`), solves the Shumei captcha with headless Chrome, saves fresh cookies for the runner, and resumes the daily quota.

## Repository secrets

- Required for automatic re-login: `YIBAN_ACCOUNT`, `YIBAN_PASSWORD`.
- Optional: `YIBAN_COOKIE_WEB`, `YIBAN_COOKIE_YMM`, `YIBAN_TOKEN_WEB` (current session cookies/token; refreshed by the runner after a successful SMS-verify or QR login — see `YIBAN_PAT` below).
- `YIBAN_PAT`: classic PAT with `repo` scope. After a successful `yiban-sms-login` (mode=verify) or `yiban-qr-login` login, the workflow uses it (`gh secret set`) to write the fresh `YIBAN_TOKEN_WEB`, `YIBAN_COOKIE_WEB`, `YIBAN_COOKIE_YMM` back to repository Secrets. So the next runs reuse the fresh token and only ask for login again once token precheck (`m.yiban.cn`) returns `106` (expired). Without this secret the runner's fresh session is lost with the workspace and every run starts from the stale Secrets token (`106` -> login -> `717`).
- `tools/yiban-cloud-login.ps1` exit codes: `0` ok, `10` bad credentials (`0000`/`0001`, stop at once), `11` `717` SMS verification (stop at once), `12` captcha/network/other (retry with another proxy, 3 attempts total by default), `13` missing credentials.
- Headless Chrome solves the Shumei captcha directly (no proxy); set optional env `YIBAN_CAPTCHA_BROWSER_PROXY` only if Chrome should use a proxy too.
- If login returns `717` (SMS second-factor), the run stops with `status.json.reason = login_717_sms_required` (masked phone in `status.json.detail`). The workflow then sends a QQ notification and automatically dispatches `yiban-sms-login` with `mode=send` (default route: SMS code; via `GITHUB_TOKEN`, needs `actions: write`). If that dispatch fails, it falls back to dispatching `yiban-qr-login`. The `yiban-sms-login` send run itself also falls back to dispatching `yiban-qr-login` if the SMS send fails (`build/sms_result.json` `ok!=true`).
- Default route to pass `717` — SMS: the `yiban-sms-login` `mode=send` run (auto-dispatched by daily) calls `sendVcodeAjax` and sends the SMS to the masked phone; QQ pushes "验证码已发送…直接把 6 位验证码回复给 QQ 机器人". The send run then opens the QQ bot gateway WebSocket (`tools/yiban-qq-code-wait.ps1`, `intents=33554432`, timeout 420 s, sends its "listening ready" notice only after gateway READY) and waits for a C2C message (or group @ message) from the configured target containing a 4-8 digit number. On receipt it writes `YIBAN_SMS_CODE` via `YIBAN_PAT` (`gh secret set`) and dispatches `yiban-sms-login` `mode=verify` itself (`GITHUB_TOKEN`, needs `actions: write`). The verify run calls `checkVcodeAjax` + `doLoginAjax` with `is_trust=1`, writes fresh token/cookies back via `YIBAN_PAT`, deletes `YIBAN_SMS_CODE`, then runs the daily task. On timeout it sends a QQ notice. Manual alternative: store the code in repo secret `YIBAN_SMS_CODE` and dispatch `yiban-sms-login` with `mode=verify`.
- If `verify` returns `SMS_BAD_CREDENTIALS code=0001`, the verify step sleeps 120 s and retries the same code automatically (up to 2 waits); the code stays valid (no need to resend).
- Fallback route to pass `717` — QR: dispatch workflow `yiban-qr-login` (optionally with `wait_sec`, default `600`) — done automatically when the SMS route cannot send. It generates a Yiban web login QR, sends the QR image to QQ via the bot, polls `user/loginscan/check` every 2 s and resends a fresh QR whenever the old one expires (measured QR validity ~60 s), for up to `wait_sec` seconds. Once `confirmed`, cookies/token are saved, written back via `YIBAN_PAT`, and the daily task runs in the same job. On timeout it ends with `build/qr_result.json` `status=timeout` and a QQ message.
- Measured 2026-12-26: `is_trust=1` does NOT carry over to a fresh runner session — 10h after a successful SMS verification, a probe login from a new runner/session (no cookies) got `717` again. So expect one SMS round-trip after each token expiry (every ~24h) with the current password-login flow.

## QQ notifications (QQ 官方机器人)

- Secrets: `QQ_BOT_APPID`, `QQ_BOT_SECRET`, `QQ_USER_OPENID` (C2C `user_openid`; or `QQ_GROUP_OPENID` for a group, optional `QQ_TARGET_TYPE=user|group`). `QQ_API_BASE` optional; default is the sandbox API `https://sandbox.api.sgroup.qq.com` (no IP whitelist; the sandbox user/group must be listed in the QQ open-platform sandbox config). `https://api.sgroup.qq.com` requires the runner IP to be whitelisted (runners change IP every run).
- `tools/qq-bot-lib.ps1`: token via `POST https://bots.qq.com/app/getAppAccessToken` (expires_in 7200) → `POST /v2/users/{openid}/messages` (or `/v2/groups/{group_openid}/messages`) with `Authorization: QQBot <token>`, `msg_type:0` text; images upload via `POST /v2/users/{openid}/files` (base64 `file_data`, `file_type:1`) then `msg_type:7` with `media.file_info`. Message dedup uses `msg_seq`.
- `tools/qq-notify.ps1 -Kind daily|sms|qr`: reads `status.json` / `build/sms_result.json` / `build/qr_result.json` and sends the composed message (succeeded counts / 717 masked phone / bad credentials / attempts exhausted / sms sent / sms verify failed / qr timeout ...). Never prints tokens or secrets; notification failure does not fail the job.
- Login reminders are sent only when the run actually hits the login path: token precheck != `100` -> account login -> `717` (`login_717_sms_required`) etc. A run whose token precheck returns `100` completes the daily quota silently (only the final ✅ message).
- `yiban-daily.yml` and `yiban-sms-login.yml` run the notify step with `if: always()` at the end; `yiban-qr-login.yml` does the same with `-Kind qr`.

## Result

`status.json` records `state` (`succeeded` / `partial`), `complete`, `reason`, `detail`, `date`, `counts` (`signin`/`like`/`comment`/`post`), `attempts`, and `elapsedSec`.
`build/yiban_run_state.json` stores the per-day dedup counters. `build/sms_result.json` / `build/qr_result.json` hold the per-run SMS / QR login step results (used by the QQ notify step only).

This repository contains no credentials, cookies, or tokens in source form; secrets are injected only into the runner workspace at execution time.
