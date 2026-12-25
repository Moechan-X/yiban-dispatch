#!/usr/bin/env bash
# yiban-cloud-run.sh — 在 GitHub Actions runner 上完成易班每日任务（不依赖本机 / 家宽）
#
# 流程：
#   1. 扫描公开免费 HTTP 代理，筛出能让易班返回 200 的中国大陆出口（tools/yiban-proxy-scan.sh）
#   2. 通过 YIBAN_PROXY（PSDefaultParameterValues 注入 Invoke-WebRequest -Proxy）
#      让 tools/yiban-daily.ps1 的全部请求走该代理
#   3. 代理中途失活（状态文件 240 秒无进展）→ 终止子进程、换下一个代理，
#      由 build/yiban_run_state.json 的当日计数断点续跑，补齐剩余配额
#
# 环境：TZ=Asia/Shanghai（workflow 顶层设置）
set -u

cd "$(dirname "$0")/.." || exit 1
ROOT="$(pwd)"
STATE="$ROOT/build/yiban_run_state.json"
PXY="$ROOT/build/proxy"
POOL="$PXY/good.txt"
LOG="$ROOT/build/cloud"
mkdir -p "$LOG" "$PXY"

MAX_ATTEMPTS="${YIBAN_MAX_ATTEMPTS:-40}"
STALL_SEC="${YIBAN_STALL_SEC:-240}"
SCAN_MAX="${YIBAN_SCAN_MAX:-6}"
START_EPOCH=$(date +%s)
DEADLINE=$(( START_EPOCH + 330 * 60 ))

state_line() {
  python3 - "$STATE" <<'PY'
import json, sys, datetime
p = sys.argv[1]
today = datetime.date.today().isoformat()
try:
    with open(p, 'r', encoding='utf-8') as f:
        st = json.load(f)
except Exception:
    st = {}
if st.get('date') != today:
    st = {'date': today}
print(st.get('date', ''), int(st.get('signin') or 0), int(st.get('like') or 0),
      int(st.get('comment') or 0), int(st.get('post') or 0))
PY
}

is_complete() {
  read -r _d si li co po <<<"$(state_line)"
  [ "${si:-0}" -ge 1 ] && [ "${li:-0}" -ge 30 ] && [ "${co:-0}" -ge 30 ] && [ "${po:-0}" -ge 20 ]
}

sum_state() {
  read -r _d si li co po <<<"$(state_line)"
  echo $(( ${si:-0} + ${li:-0} + ${co:-0} + ${po:-0} ))
}

scan_proxies() {
  echo "=== 代理扫描 $(date '+%F %T') ==="
  bash "$ROOT/tools/yiban-proxy-scan.sh" "$PXY" > "$LOG/scan-$(date +%s).log" 2>&1 || true
  local lastlog
  lastlog="$(ls -1t "$LOG"/scan-*.log | head -1)"
  echo "scan summary: $(grep -E '^(pool total|hits|good)=' "$lastlog" | tr '\n' ' ')"
  grep '^GOOD ' "$lastlog" | head -30 || true
}

precheck_proxy() {
  local p="$1" code
  code="$(curl -sS -m 8 --proxy "http://$p" -A 'Mozilla/5.0' -H 'platform: yiban_web' \
    -o /dev/null -w '%{http_code}' 'https://ymm.yiban.cn/mm/security/getToken' 2>/dev/null)" || code=000
  [ "$code" = "200" ]
}

attempt=0
scans=0
while [ "$attempt" -lt "$MAX_ATTEMPTS" ] && [ "$(date +%s)" -lt "$DEADLINE" ]; do
  if is_complete; then echo "=== 全部配额已完成 ==="; break; fi

  if [ ! -s "$POOL" ]; then
    if [ "$scans" -ge "$SCAN_MAX" ]; then echo "扫描次数达到上限，停止"; break; fi
    scans=$((scans + 1))
    scan_proxies
    if [ ! -s "$POOL" ]; then echo "本轮扫描没有可用代理，等待 20 秒后重试"; sleep 20; continue; fi
  fi

  proxy="$(head -n 1 "$POOL")"
  sed -i '1d' "$POOL"

  if ! precheck_proxy "$proxy"; then
    echo "proxy $proxy 预检失败，跳过"
    continue
  fi

  attempt=$((attempt + 1))
  echo "=== 第 $attempt 次尝试 代理 $proxy $(date '+%F %T') 状态: $(state_line) ==="
  export YIBAN_PROXY="http://$proxy"
  export HTTPS_PROXY="http://$proxy" HTTP_PROXY="http://$proxy" https_proxy="http://$proxy" http_proxy="http://$proxy"

  logf="$LOG/run-$(date +%Y%m%d-%H%M%S)-a$attempt.log"
  setsid pwsh -NoProfile -File "$ROOT/tools/yiban-daily.ps1" \
      -LikeCount 30 -LikeGapSec 4 -CommentCount 30 -CommentGapSec 65 -PostCount 20 -PostGapSec 65 \
      > "$logf" 2>&1 &
  pid=$!

  t0=$(date +%s)
  last_sum="$(sum_state)"
  last_change=$t0
  killed=0
  while kill -0 "$pid" 2>/dev/null; do
    sleep 10
    cur_sum="$(sum_state)"
    if [ "$cur_sum" != "$last_sum" ]; then last_sum="$cur_sum"; last_change=$(date +%s); fi
    if [ $(( $(date +%s) - last_change )) -ge "$STALL_SEC" ] && ! is_complete; then
      echo "!!! ${STALL_SEC}s 无进展 → 终止并更换代理"
      kill -TERM -- "-$pid" 2>/dev/null || true
      sleep 3
      kill -KILL -- "-$pid" 2>/dev/null || true
      killed=1
      break
    fi
  done
  wait "$pid" 2>/dev/null
  rc=$?
  echo "--- 第 $attempt 次结束 rc=$rc killed=$killed 用时 $(( $(date +%s) - t0 ))s 状态: $(state_line)"
  grep -E '退出码|今日任务全部完成|ERROR|110|106|失败|成功' "$logf" | grep -vE '登录态|当前网薪' | tail -n 20 || true
done

echo "=== 收尾 $(date '+%F %T') 状态: $(state_line) ==="
result="partial"
is_complete && result="succeeded"
python3 - "$STATE" "$ROOT/status.json" "$result" "$attempt" "$(( $(date +%s) - START_EPOCH ))" <<'PY'
import json, os, sys, datetime
state_path, out, result, attempt, elapsed = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4]), int(sys.argv[5])
try:
    with open(state_path, 'r', encoding='utf-8') as f:
        st = json.load(f)
except Exception:
    st = {}
counts = {k: int(st.get(k) or 0) for k in ('signin', 'like', 'comment', 'post')}
data = {
    'updatedAt': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
    'mode': 'github-actions-cloud-proxy',
    'runId': os.environ.get('GITHUB_RUN_ID', ''),
    'state': result,
    'complete': result == 'succeeded',
    'date': st.get('date', ''),
    'counts': counts,
    'attempts': attempt,
    'elapsedSec': elapsed,
}
with open(out, 'w', encoding='utf-8') as f:
    json.dump(data, f, ensure_ascii=False, indent=2)
    f.write('\n')
print('status.json:', json.dumps(data, ensure_ascii=False))
PY
echo "RESULT=$result"
