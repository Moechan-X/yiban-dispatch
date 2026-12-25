#!/usr/bin/env bash
# yiban-proxy-scan.sh
#
# 在 GitHub Actions runner 上扫描公开免费 HTTP 代理，筛出「以中国大陆出口访问易班成功」的代理。
# 判定：GET https://ymm.yiban.cn/mm/security/getToken 返回 200 且响应体含 csrfToken；
#      再验证 www.yiban.cn 与 m.yiban.cn 也返回 200。
# 输出：$YIBAN_PROXY_DIR/good.txt（每行一个 ip:port，已去重）
#
# 用法：bash tools/yiban-proxy-scan.sh [输出目录]
set -u

WORK="${1:-${YIBAN_PROXY_DIR:-build/proxy}}"
mkdir -p "$WORK"
cd "$WORK" || exit 1

UA='Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7977.130 Safari/537.36'
TARGET='https://ymm.yiban.cn/mm/security/getToken'

: > raw.txt
fetch() { { curl -fsSL -m 25 -A "$UA" "$1" || true; echo; } >> raw.txt; }
# 大列表只取前面一部分，控制总时长
fetch_cap() { { curl -fsSL -m 40 -A "$UA" "$1" 2>/dev/null | head -n "$2" || true; echo; } >> raw.txt; }

# --- 中国大陆专列（命中率最高，放最前）---
fetch "https://raw.githubusercontent.com/proxifly/free-proxy-list/main/proxies/countries/CN/data.txt"
fetch "https://www.proxy-list.download/api/v1/get?type=http&country=CN"
fetch "https://api.proxyscrape.com/v4/free-proxy-list/get?request=display_proxies&protocol=http&country=cn&proxy_format=ipport&format=text"
# --- 全球列表（取一部分）---
fetch "https://raw.githubusercontent.com/monosans/proxy-list/main/proxies/http.txt"
fetch "https://raw.githubusercontent.com/TheSpeedX/PROXY-List/master/http.txt"
fetch "https://raw.githubusercontent.com/roosterkid/openproxylist/main/HTTPS_RAW.txt"
fetch "https://raw.githubusercontent.com/mmpx12/proxy-list/master/http.txt"
fetch "https://raw.githubusercontent.com/ALIILAPRO/Proxy/main/http.txt"
fetch_cap "https://raw.githubusercontent.com/proxifly/free-proxy-list/main/proxies/all/data.txt" 3000

sed -E 's#^[a-zA-Z0-9]+://##' raw.txt | tr -d '\r' \
  | awk -F: 'NF==2 && $1 ~ /^[0-9.]+$/ && $2 ~ /^[0-9]+$/ {print $1":"$2}' \
  | sort -u > all.txt
echo "pool total=$(wc -l < all.txt)"

probe_px() {
  p="$1"
  f="/tmp/ybpx_${BASHPID}"
  out=$(curl -sS -m 5 --proxy "http://$p" -A "$UA" -H 'platform: yiban_web' -o "$f" -w '%{http_code} %{time_total}' "$TARGET" 2>/dev/null) || out="000 0"
  code="${out%% *}"
  if [ "$code" = "200" ] && grep -q 'csrfToken' "$f" 2>/dev/null; then
    echo "$p $out"
  fi
  rm -f "$f"
}
export -f probe_px
export UA TARGET

cat all.txt | xargs -P 96 -I{} bash -c 'probe_px "$@"' _ {} > hits.txt 2>/dev/null || true
echo "hits=$(wc -l < hits.txt)"
sort -k3 -n hits.txt -o hits.txt || true

: > good.txt
while read -r p rest; do
  [ -z "$p" ] && continue
  c1=$(curl -sS -m 8 --proxy "http://$p" -A "$UA" -o /dev/null -w '%{http_code}' 'https://www.yiban.cn/' 2>/dev/null) || c1=000
  c2=$(curl -sS -m 8 --proxy "http://$p" -A "$UA" -H 'platform: yiban_web' -o /dev/null -w '%{http_code}' "$TARGET" 2>/dev/null) || c2=000
  c3=$(curl -sS -m 8 --proxy "http://$p" -A "$UA" -o /dev/null -w '%{http_code}' 'https://m.yiban.cn/' 2>/dev/null) || c3=000
  if [ "$c1" = "200" ] && [ "$c2" = "200" ] && [ "$c3" = "200" ]; then
    echo "$p" >> good.txt
    echo "GOOD $p (www=$c1 ymm=$c2 m=$c3) $rest"
  fi
done < hits.txt

echo "good=$(wc -l < good.txt)"
cat good.txt
