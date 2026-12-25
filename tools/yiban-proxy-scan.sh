#!/usr/bin/env bash
# yiban-proxy-scan.sh — 在 GitHub Actions runner 上扫描公开免费 HTTP 代理，
# 筛出「以中国大陆出口访问易班成功」的代理，写入 <outDir>/good.txt（每行 ip:port）。
#
# 判定：GET https://ymm.yiban.cn/mm/security/getToken 返回 200 且响应体含 csrfToken；
#      再验证 www.yiban.cn / ymm.yiban.cn / m.yiban.cn 三域均返回 200。
#
# 策略：先扫中国大陆专属列表（数量少、命中率高）；若可用不足 YIBAN_MIN_GOOD（默认 3）个，
#      再补扫全球列表（每源截断，控制时长）。
#
# 用法：bash tools/yiban-proxy-scan.sh [输出目录]
set -u

WORK="${1:-${YIBAN_PROXY_DIR:-build/proxy}}"
mkdir -p "$WORK"
cd "$WORK" || exit 1

UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7977.130 Safari/537.36'
TARGET='https://ymm.yiban.cn/mm/security/getToken'
MIN_GOOD="${YIBAN_MIN_GOOD:-3}"
PAR="${YIBAN_SCAN_PAR:-128}"

: > raw_cn.txt
: > raw_global.txt

# fetch_to <url> <outfile> [maxlines]
fetch_to() {
  local url="$1" out="$2" cap="${3:-0}" tmp
  tmp="$(mktemp)"
  if curl -fsSL -m 45 -A "$UA" "$url" -o "$tmp" 2>/dev/null && [ -s "$tmp" ]; then
    if [ "$cap" -gt 0 ]; then head -n "$cap" "$tmp" >> "$out" || true
    else cat "$tmp" >> "$out" || true; fi
    printf '\n' >> "$out"
  fi
  rm -f "$tmp"
}

# ---- 中国大陆专属源 ----
fetch_to 'https://raw.githubusercontent.com/proxifly/free-proxy-list/main/proxies/countries/CN/data.txt' raw_cn.txt
fetch_to 'https://www.proxy-list.download/api/v1/get?type=http&country=CN' raw_cn.txt
fetch_to 'https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=http&country=cn&proxy_format=ipport&format=text' raw_cn.txt
fetch_to 'https://proxycheck.app/api/v1/public-proxies/export?format=txt&country=CN' raw_cn.txt
fetch_to 'https://seomods.com/api/proxy-list.php?format=txt&cc=CN' raw_cn.txt
fetch_to 'https://raw.githubusercontent.com/litportnet/free-proxy-list/main/proxies/countries/cn/all.csv' raw_cn.txt
fetch_to 'https://raw.githubusercontent.com/xyzs996/free-proxy-health-list/main/proxies/countries/cn/data.txt' raw_cn.txt

# geonode CN（JSON，分页 5 页，每页 100）
for pg in 1 2 3 4 5; do
  tmp="$(mktemp)"
  curl -fsSL -m 30 -A "$UA" "https://proxylist.geonode.com/api/proxy-list?limit=100&page=${pg}&sort_by=lastChecked&sort_type=desc&country=CN" -o "$tmp" 2>/dev/null || true
  python3 - "$tmp" >> raw_cn.txt 2>/dev/null <<'PY' || true
import json, sys
try:
    j = json.load(open(sys.argv[1], encoding='utf-8'))
    for d in j.get('data') or []:
        ip = str(d.get('ip') or '').strip(); port = str(d.get('port') or '').strip()
        if ip and port:
            print('%s:%s' % (ip, port))
except Exception:
    pass
PY
  rm -f "$tmp"
done
printf '\n' >> raw_cn.txt

# litportnet all.csv：protocol,ip,port,...
if [ -s raw_cn.txt ]; then
  tmp="$(mktemp)"
  awk -F, 'tolower($1)=="http"||tolower($1)=="https" {if ($2 ~ /^[0-9.]+$/ && $3 ~ /^[0-9]+$/) print $2":"$3}' raw_cn.txt > "$tmp" 2>/dev/null || true
  cat "$tmp" >> raw_cn.txt 2>/dev/null || true
  rm -f "$tmp"
fi

# ---- 规范化（去 scheme、过滤 ip:port、去重）----
normalize() {
  sed -E 's#^[a-zA-Z0-9]+://##' "$1" 2>/dev/null | tr -d '\r' \
    | awk -F: 'NF==2 && $1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $2 ~ /^[0-9]+$/ && $2 >= 1 && $2 <= 65535 {print $1":"$2}' \
    | sort -u
}

# ---- 探测：200 且含 csrfToken ----
probe_list() {
  local list="$1" out="$2" par="${3:-$PAR}"
  : > "$out"
  [ -s "$list" ] || return 0
  cat "$list" | xargs -P "$par" -I{} bash -c '
    p="$1"; ua="$2"; target="$3"; out="$4"
    f="/tmp/ybpx_${BASHPID}_${RANDOM}"
    code=$(curl -sS -m 5 --connect-timeout 3 --proxy "http://$p" -A "$ua" -H "platform: yiban_web" -o "$f" -w "%{http_code}" "$target" 2>/dev/null) || code=000
    if [ "$code" = "200" ] && grep -q csrfToken "$f" 2>/dev/null; then
      echo "$p" >> "$out"
    fi
    rm -f "$f"
  ' _ {} "$UA" "$TARGET" "$out" 2>/dev/null || true
  sort -u -o "$out" "$out" 2>/dev/null || true
}

# ---- 复验：三域均 200 ----
verify_list() {
  local list="$1" out="$2" par="${3:-16}"
  : > "$out"
  [ -s "$list" ] || return 0
  cat "$list" | xargs -P "$par" -I{} bash -c '
    p="$1"; ua="$2"; out="$3"; t="$4"
    c1=$(curl -sS -m 8 --connect-timeout 4 --proxy "http://$p" -A "$ua" -o /dev/null -w "%{http_code}" "https://www.yiban.cn/" 2>/dev/null) || c1=000
    c2=$(curl -sS -m 8 --connect-timeout 4 --proxy "http://$p" -A "$ua" -H "platform: yiban_web" -o /dev/null -w "%{http_code}" "$t" 2>/dev/null) || c2=000
    c3=$(curl -sS -m 8 --connect-timeout 4 --proxy "http://$p" -A "$ua" -o /dev/null -w "%{http_code}" "https://m.yiban.cn/" 2>/dev/null) || c3=000
    if [ "$c1" = "200" ] && [ "$c2" = "200" ] && [ "$c3" = "200" ]; then
      echo "$p" >> "$out"
      echo "GOOD $p (www=$c1 ymm=$c2 m=$c3)"
    fi
  ' _ {} "$UA" "$out" "$TARGET" 2>/dev/null || true
  sort -u -o "$out" "$out" 2>/dev/null || true
}

echo "=== CN 列表扫描 $(date '+%F %T') ==="
normalize raw_cn.txt > cn.txt
echo "pool total=$(wc -l < cn.txt)"
probe_list cn.txt hits_cn.txt "$PAR"
echo "hits=$(wc -l < hits_cn.txt)"
verify_list hits_cn.txt good.txt 16
GOOD_N=$(wc -l < good.txt 2>/dev/null || echo 0)
echo "good=$GOOD_N"

if [ "$GOOD_N" -lt "$MIN_GOOD" ]; then
  echo "=== CN 可用不足（$GOOD_N < $MIN_GOOD），补扫全球列表 $(date '+%F %T') ==="
  fetch_to 'https://raw.githubusercontent.com/proxifly/free-proxy-list/main/proxies/all/data.txt' raw_global.txt 4000
  fetch_to 'https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/http.txt' raw_global.txt 2000
  fetch_to 'https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/http.txt' raw_global.txt 2000
  fetch_to 'https://raw.githubusercontent.com/roosterkid/openproxylist/main/HTTPS_RAW.txt' raw_global.txt
  fetch_to 'https://raw.githubusercontent.com/roosterkid/openproxylist/main/HTTP_RAW.txt' raw_global.txt
  fetch_to 'https://raw.githubusercontent.com/mmpx12/proxy-list/master/http.txt' raw_global.txt
  fetch_to 'https://raw.githubusercontent.com/ALIILAPRO/Proxy/main/http.txt' raw_global.txt
  normalize raw_global.txt > global.txt
  comm -23 global.txt cn.txt > global_only.txt
  echo "pool total=$(wc -l < global_only.txt) (global_only)"
  probe_list global_only.txt hits_global.txt "$PAR"
  echo "hits=$(wc -l < hits_global.txt) (global)"
  verify_list hits_global.txt good_global.txt 16
  cat good_global.txt >> good.txt 2>/dev/null || true
  sort -u -o good.txt good.txt 2>/dev/null || true
fi

echo "good=$(wc -l < good.txt 2>/dev/null || echo 0)"
cat good.txt 2>/dev/null || true
