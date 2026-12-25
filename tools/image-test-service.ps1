# 易班图像测试题（110）自动处理服务核心库
#
# 适配服务端 110 响应：data.vendor = shumei，data.mode = spatial_select。
# 流程：
#   1. New-YibanCaptchaChallenge      直接调用数美 /ca/v1/register 生成一道验证题（返回结构化题目）。
#   2. Invoke-YibanCaptchaVerify      用无头 Edge/Chrome 加载数美官方 SDK，把题目注入 SDK，
#                                     自动识别图中最小的彩色几何体并点击，等待 /ca/v2/fverify 通过，
#                                     产出可放入请求头 ybticket 的凭据 JSON。
#   3. Invoke-YibanCaptchaAutoSolve   生成 + 校验 一步完成，返回完整结果。
#
# 依赖：Windows PowerShell 5.1、Microsoft Edge 或 Google Chrome（无其它第三方依赖）。
# 本文件只定义函数，不产生管道输出；需要命令行入口请用 tools\yiban-captcha.ps1。

$script:CaptchaShumei = @{
    Organization = 'IY3HadrRSlgwwKWo63gi'
    AppId        = 'Yiban_Web'
    PublicKey    = 'MIGfMA0GCSqGSIb3DQEBAQUAA4GNADCBiQKBgQDJ7mRaU7N3VDstwAxCMy2QZFcL/yiEv9+Mr6n2YkX+dWa1O8jvWEi0/+4QGCqIfzry9LdyUnawEDCEcK7tR20GqBYl7hczOE7mv6t9C7tiGuqG++VEOwjjgfNqgrkzp+SuseOI8waN3kUT3Ok1irCcTbJXVwTB4jIK++5gtnZZjwIDAQAB'
    StaticHost   = 'static.portal101.cn'
    SdkJs        = 'https://castatic.fengkongcloud.cn/pr/v1.0.4/smcp.min.js'
    FpJs         = 'https://static.portal101.cn/dist/web/v3.0.0/fp.min.js'
    ImageHost    = 'https://castatic.fengkongcloud.cn'
    RegisterUrl  = 'https://captcha1.fengkongcloud.cn/ca/v1/register'
    UserAgent    = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/152.0.7977.130 Safari/537.36'
    Referer      = 'https://ymm.yiban.cn/'
}

function Find-YibanCaptchaBrowser {
    param([string]$BrowserPath = '')
    if ($BrowserPath -ne '') {
        if (Test-Path -LiteralPath $BrowserPath) { return (Resolve-Path -LiteralPath $BrowserPath).Path }
        throw ("指定的浏览器不存在: " + $BrowserPath)
    }
    if ($env:YIBAN_CAPTCHA_BROWSER -and (Test-Path -LiteralPath $env:YIBAN_CAPTCHA_BROWSER)) {
        return (Resolve-Path -LiteralPath $env:YIBAN_CAPTCHA_BROWSER).Path
    }
    if ($env:OS -ne 'Windows_NT') {
        $linuxCands = @('/usr/bin/google-chrome', '/usr/bin/google-chrome-stable', '/usr/bin/chromium', '/usr/bin/chromium-browser', '/usr/bin/microsoft-edge', '/usr/bin/microsoft-edge-stable', '/snap/bin/chromium')
        foreach ($p in $linuxCands) {
            if (Test-Path -LiteralPath $p) { return $p }
        }
        foreach ($n in @('google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser', 'microsoft-edge')) {
            $cmd = Get-Command $n -ErrorAction SilentlyContinue
            if ($cmd -and $cmd.Source) { return $cmd.Source }
        }
    }
    $candidates = @()
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Microsoft\Edge\Application\msedge.exe') }
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Microsoft\Edge\Application\msedge.exe') }
    if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Microsoft\Edge\Application\msedge.exe') }
    if ($env:ProgramFiles) { $candidates += (Join-Path $env:ProgramFiles 'Google\Chrome\Application\chrome.exe') }
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Google\Chrome\Application\chrome.exe') }
    if ($env:LOCALAPPDATA) { $candidates += (Join-Path $env:LOCALAPPDATA 'Google\Chrome\Application\chrome.exe') }
    foreach ($p in $candidates) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    throw '未找到 Microsoft Edge 或 Google Chrome；请安装其一，或用 -BrowserPath / 环境变量 YIBAN_CAPTCHA_BROWSER 指定浏览器路径'
}

function ConvertFrom-ShumeiJsonp {
    param([string]$Text)
    if ($null -eq $Text) { throw 'JSONP 响应为空' }
    $m = [regex]::Match($Text, '^\s*[^(]*\((.*)\)\s*;?\s*$', 'Singleline')
    if (-not $m.Success) { throw ('无法解析 JSONP 响应: ' + $Text.Substring(0, [Math]::Min(160, $Text.Length))) }
    return ($m.Groups[1].Value | ConvertFrom-Json)
}

function New-YibanCaptchaChallenge {
    <#
    .SYNOPSIS
        生成一道数美 spatial_select 图像测试题（调用官方 register 接口）。
    .OUTPUTS
        PSCustomObject: ok, vendor, mode, captchaUuid, rid, bg, bgUrl, bgWidth, bgHeight, order, k, l, domains, generatedAt
    #>
    param(
        [string]$Mode = 'spatial_select',
        [int]$TimeoutSec = 20
    )
    if ($Mode -ne 'spatial_select') { throw ('暂不支持的图像测试题模式: ' + $Mode) }
    $cfg = $script:CaptchaShumei
    $now = [DateTimeOffset]::UtcNow
    $ts = $now.ToUnixTimeMilliseconds()
    $captchaUuid = (Get-Date).ToString('yyyyMMddHHmmss') + [guid]::NewGuid().ToString('N').Substring(0, 16)
    $callback = 'sm_' + $ts
    # 注意：数组元素里的字符串拼接必须加括号，否则 PowerShell 会把 + 解析成多余元素。
    $query = @(
        ('organization=' + [Uri]::EscapeDataString($cfg.Organization)),
        ('appId=' + [Uri]::EscapeDataString($cfg.AppId)),
        ('captchaUuid=' + [Uri]::EscapeDataString($captchaUuid)),
        ('callback=' + [Uri]::EscapeDataString($callback)),
        'channel=default',
        ('model=' + [Uri]::EscapeDataString($Mode)),
        'lang=zh-cn',
        'data=%7B%7D',
        'rversion=1.0.4',
        'sdkver=1.1.3'
    ) -join '&'
    $url = $cfg.RegisterUrl + '?' + $query
    $headers = @{ 'User-Agent' = $cfg.UserAgent; 'Referer' = $cfg.Referer; 'Accept' = '*/*' }
    $resp = Invoke-WebRequest -Uri $url -Headers $headers -UseBasicParsing -TimeoutSec $TimeoutSec
    $j = ConvertFrom-ShumeiJsonp -Text $resp.Content
    if ("$($j.code)" -ne '1100' -or $null -eq $j.detail) {
        throw ('生成验证题失败: code=' + $j.code + ' message=' + $j.message)
    }
    $d = $j.detail
    if (-not $d.bg -or -not $d.rid -or -not $d.order) {
        throw '生成验证题失败: register 响应缺少 bg / rid / order 字段'
    }
    return [pscustomobject]@{
        ok          = $true
        vendor      = 'shumei'
        mode        = $Mode
        captchaUuid = $captchaUuid
        rid         = [string]$d.rid
        bg          = [string]$d.bg
        bgUrl       = $cfg.ImageHost + [string]$d.bg
        bgWidth     = [int]$d.bg_width
        bgHeight    = [int]$d.bg_height
        order       = @($d.order)
        k           = [string]$d.k
        l           = $d.l
        domains     = @($d.domains)
        generatedAt = $now.ToString('o')
    }
}

$script:CaptchaPageTemplate = @'
<!doctype html>
<html><head><meta charset="utf-8"><title>shumei-auto</title></head>
<body><div id="root"></div><pre id="status"></pre><pre id="info"></pre><pre id="result"></pre>
<script>
window._smConf = {
  organization: "__ORGANIZATION__",
  appId: "__APP_ID__",
  publicKey: "__PUBLIC_KEY__",
  staticHost: "__STATIC_HOST__"
};
window._smReadyFuncs = [];
window.SMSdk = { onBoxDataReady: function(){}, ready: function(fn){ if (fn) window._smReadyFuncs.push(fn); } };
</script>
<script>
var mode = __MODE_JSON__;
var manualAnswer = __MANUAL_JSON__;
var maxAttempts = __MAX_ATTEMPTS__;
if (manualAnswer) { maxAttempts = 1; }
(function(){
  var injectedChallenge = __CHALLENGE_JSON__;
  var injectedUsed = false;
  var origAppendChild = Node.prototype.appendChild;
  Node.prototype.appendChild = function(node){
    try {
      if (!injectedUsed && injectedChallenge && node && node.tagName === 'SCRIPT' && node.src && node.src.indexOf('/ca/v1/register?') >= 0) {
        var u = new URL(node.src);
        var cb = u.searchParams.get('callback');
        if (cb) {
          injectedUsed = true;
          setTimeout(function(){
            window[cb]({ code: 1100, message: 'success', requestId: 'local-inject', riskLevel: 'PASS', score: 0, detail: injectedChallenge });
          }, 80);
          return node;
        }
      }
    } catch (e) {}
    return origAppendChild.apply(this, arguments);
  };
})();
</script>
<script src="__SDK_JS__"></script>
<script src="__FP_JS__"></script>
<script>
(function(){
  var statusEl = document.getElementById('status');
  var infoEl = document.getElementById('info');
  var resultEl = document.getElementById('result');
  var COLOR_NAMES = { 1: 'red', 2: 'yellow', 3: 'green', 4: 'blue' };
  var attempt = 0;
  var solving = false;
  function log(m){ statusEl.textContent += m + '\n'; }
  function sleep(ms){ return new Promise(function(r){ setTimeout(r, ms); }); }

  function loadImage(url){
    return new Promise(function(resolve, reject){
      var im = new Image();
      im.crossOrigin = 'anonymous';
      im.onload = function(){ resolve(im); };
      im.onerror = function(){ reject(new Error('image load failed')); };
      im.src = url;
    });
  }

  // 按 HSV 色相把像素分成红/黄/绿/蓝四类，8 邻域连通域，返回面积最小的彩色物体。
  function analyze(img){
    var W = img.naturalWidth, H = img.naturalHeight;
    var cv = document.createElement('canvas'); cv.width = W; cv.height = H;
    var ctx = cv.getContext('2d', { willReadFrequently: true });
    ctx.drawImage(img, 0, 0, W, H);
    var px = ctx.getImageData(0, 0, W, H).data;
    var lab = new Uint8Array(W * H);
    for (var y = 0; y < H; y++) {
      for (var x = 0; x < W; x++) {
        var i = y * W + x, p = i * 4, R = px[p], G = px[p+1], B = px[p+2];
        var mx = Math.max(R, Math.max(G, B)), mn = Math.min(R, Math.min(G, B)), d = mx - mn;
        var c = 0;
        if (mx >= 35 && d / mx >= 0.22) {
          var h;
          if (mx === R) h = ((G - B) / d) % 6; else if (mx === G) h = (B - R) / d + 2; else h = (R - G) / d + 4;
          h *= 60; if (h < 0) h += 360;
          if (h < 20 || h >= 342) c = 1;
          else if (h >= 22 && h < 72) c = 2;
          else if (h >= 100 && h < 175) c = 3;
          else if (h >= 190 && h < 250) c = 4;
        }
        lab[i] = c;
      }
    }
    var seen = new Uint8Array(W * H);
    var queue = new Int32Array(W * H);
    var comps = [];
    var dx = [-1, 0, 1, -1, 1, -1, 0, 1], dy = [-1, -1, -1, 0, 0, 1, 1, 1];
    for (var yy = 0; yy < H; yy++) for (var xx = 0; xx < W; xx++) {
      var idx0 = yy * W + xx;
      if (seen[idx0] || !lab[idx0]) continue;
      var c0 = lab[idx0], head = 0, tail = 0;
      queue[tail++] = idx0; seen[idx0] = 1;
      var area = 0, sx = 0, sy = 0;
      while (head < tail) {
        var v = queue[head++]; var cy = Math.floor(v / W), cx = v - cy * W;
        area++; sx += cx; sy += cy;
        for (var k = 0; k < 8; k++) {
          var nx = cx + dx[k], ny = cy + dy[k];
          if (nx < 0 || ny < 0 || nx >= W || ny >= H) continue;
          var ni = ny * W + nx;
          if (seen[ni] || lab[ni] !== c0) continue;
          seen[ni] = 1; queue[tail++] = ni;
        }
      }
      if (area >= 200) comps.push({ area: area, x: sx / area, y: sy / area, c: c0 });
    }
    comps.sort(function(a, b){ return a.area - b.area; });
    return { w: W, h: H, comps: comps, target: comps.length ? comps[0] : null };
  }

  async function solveAndClick(){
    if (solving) return;
    if (attempt >= maxAttempts) { log('max attempts reached'); return; }
    solving = true;
    attempt++;
    try {
      log('solve attempt ' + attempt);
      // 等设备指纹就绪：ybticket 里的 yt 字段必须来自 SMSdk.getDeviceId()
      var dev = '';
      for (var di = 0; di < 100; di++) {
        try { if (window.SMSdk && window.SMSdk.getDeviceId) dev = window.SMSdk.getDeviceId(); } catch (devErr) {}
        if (dev) break;
        await sleep(100);
      }
      if (dev) { window.__deviceId = dev; log('device ready'); } else { log('device id missing'); }
      var imgEl = null;
      for (var i = 0; i < 100; i++) {
        imgEl = document.querySelector('img[class*=loaded_img_bg]');
        if (imgEl && imgEl.src && imgEl.src.indexOf('/crb/') >= 0) break;
        await sleep(100);
      }
      if (!imgEl) { log('no challenge img'); return; }
      await sleep(250);
      var tipEl = document.querySelector('.shumei_captcha_slide_tips');
      var tip = tipEl ? tipEl.textContent : '';
      var target = null, naturalW = 600, naturalH = 300, compsText = '';
      if (manualAnswer) {
        target = { x: Number(manualAnswer.x), y: Number(manualAnswer.y), area: 0, c: 0 };
        var im = await loadImage(imgEl.src);
        naturalW = im.naturalWidth; naturalH = im.naturalHeight;
      } else {
        var im2 = await loadImage(imgEl.src);
        var a = analyze(im2);
        naturalW = a.w; naturalH = a.h;
        compsText = a.comps.map(function(c){ return c.c + ':' + Math.round(c.area) + '@' + Math.round(c.x) + ',' + Math.round(c.y); }).join(' ');
        log('comps ' + compsText);
        target = a.target;
      }
      if (!target) { log('no target'); return; }
      log('tip ' + tip + ' target=' + target.c + ' area=' + target.area + ' at ' + Math.round(target.x) + ',' + Math.round(target.y));
      var p = document.querySelector('[class*=popup_wrapper]');
      if (p) {
        p.classList.remove('shumei_hide');
        p.style.display = 'block'; p.style.visibility = 'visible'; p.style.position = 'fixed';
        p.style.top = '50px'; p.style.left = '50%'; p.style.zIndex = '99999'; p.style.opacity = '1';
      }
      var m = document.querySelector('[class*=captcha_mask]'); if (m) m.style.display = 'none';
      await sleep(200);
      var targetImg = document.querySelector('img[class*=loaded_img_bg]');
      var r = targetImg.getBoundingClientRect();
      if (!r.width || !r.height) { log('image rect is empty'); return; }
      var x = r.x + target.x * r.width / naturalW;
      var y = r.y + target.y * r.height / naturalH;
      var info = {
        attempt: attempt, tip: tip, manual: !!manualAnswer,
        target: { x: Math.round(target.x), y: Math.round(target.y), area: target.area, color: COLOR_NAMES[target.c] || '' },
        comps: compsText, natural: { w: naturalW, h: naturalH },
        rect: { x: r.x, y: r.y, w: r.width, h: r.height },
        click: { x: Math.round(x), y: Math.round(y) }
      };
      infoEl.textContent = JSON.stringify(info);
      log('click ' + Math.round(x) + ',' + Math.round(y));
      ['mousedown', 'mouseup', 'click'].forEach(function(type){
        targetImg.dispatchEvent(new MouseEvent(type, { bubbles: true, cancelable: true, view: window, clientX: x, clientY: y, button: 0 }));
      });
      log('dispatched');
    } catch (e) {
      log('solve error ' + (e && e.message ? e.message : e));
    } finally {
      solving = false;
    }
  }

  function start(){
    var u = { organization: window._smConf.organization, appId: window._smConf.appId, product: 'popup', width: 300 };
    try {
      initSMCaptcha({ mode: mode, ...u }, function(w){
        window.__w = w;
        w.onReady(function(C, E){
          log('onReady ' + JSON.stringify(E));
          if (E && (E.type === 'init' || E.type === 'afterFail')) {
            solveAndClick();
          }
        });
        w.onSuccess(function(C){
          log('onSuccess ' + JSON.stringify(C));
          var yt = '';
          try { if (window.SMSdk && window.SMSdk.getDeviceId) yt = window.SMSdk.getDeviceId(); } catch (ytErr) {}
          if (!yt && window.__deviceId) { yt = window.__deviceId; }
          var t = { ...C, yt: yt, mode: mode };
          if (C && C.pass === true) {
            resultEl.textContent = JSON.stringify(t);
            document.title = 'DONE';
          }
        });
        w.onError(function(C, E){ log('onError ' + JSON.stringify([C, E])); });
        w.onClose(function(){ log('onClose'); });
        w.verify();
      });
    } catch (e) { log('init error ' + (e && e.message ? e.message : e)); }
  }
  if (document.readyState === 'complete') start(); else window.addEventListener('load', start);
})();
</script>
</body></html>
'@

function Read-YibanSharedText {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    try {
        $fs = [IO.File]::Open($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
        try {
            $sr = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
            return $sr.ReadToEnd()
        } finally { $fs.Dispose() }
    } catch { return '' }
}

function Invoke-YibanCaptchaVerify {
    <#
    .SYNOPSIS
        对一道已生成的题目执行真实验证：无头浏览器加载官方 SDK，自动（或按指定坐标）点击，
        等待数美 fverify 返回 pass=true，返回 ybticket 凭据。
    #>
    param(
        [Parameter(Mandatory = $true)] $Challenge,
        [int]$AnswerX = -1,
        [int]$AnswerY = -1,
        [int]$MaxAttempts = 3,
        [int]$TimeoutSec = 45,
        [int]$VirtualTimeBudgetMs = 20000,
        [string]$BrowserPath = ''
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $result = [ordered]@{
        ok = $false; vendor = 'shumei'; mode = 'spatial_select'; pass = $false
        rid = ''; ticket = $null; ticketJson = ''; answer = $null; attempts = 0
        elapsedMs = 0; error = ''; log = @()
    }
    $runDir = $null
    try {
        if ($null -eq $Challenge) { throw 'Challenge 为空' }
        if (-not $Challenge.bg -or -not $Challenge.rid -or -not $Challenge.order) { throw 'Challenge 缺少 bg / rid / order 字段' }
        $mode = 'spatial_select'
        if ($Challenge.mode) { $mode = [string]$Challenge.mode }
        if ($mode -ne 'spatial_select') { throw ('暂不支持的图像测试题模式: ' + $mode) }
        $hasX = $AnswerX -ge 0; $hasY = $AnswerY -ge 0
        if ($hasX -xor $hasY) { throw 'AnswerX 与 AnswerY 必须同时提供' }
        $manual = $null
        if ($hasX -and $hasY) { $manual = [pscustomobject]@{ x = $AnswerX; y = $AnswerY } }
        if ($MaxAttempts -lt 1) { $MaxAttempts = 1 }
        $browser = Find-YibanCaptchaBrowser -BrowserPath $BrowserPath

        $cfg = $script:CaptchaShumei
        $detail = [ordered]@{
            bg = [string]$Challenge.bg; bg_height = [int]$Challenge.bgHeight; bg_width = [int]$Challenge.bgWidth
            domains = @($Challenge.domains); k = [string]$Challenge.k; l = $Challenge.l
            order = @($Challenge.order); rid = [string]$Challenge.rid
        }
        $challengeJson = ($detail | ConvertTo-Json -Compress -Depth 8) -replace '</', '<\/'
        $manualJson = if ($null -ne $manual) { ($manual | ConvertTo-Json -Compress) } else { 'null' }
        $html = $script:CaptchaPageTemplate
        $html = $html.Replace('__ORGANIZATION__', $cfg.Organization).Replace('__APP_ID__', $cfg.AppId).Replace('__PUBLIC_KEY__', $cfg.PublicKey).Replace('__STATIC_HOST__', $cfg.StaticHost)
        $html = $html.Replace('__SDK_JS__', $cfg.SdkJs).Replace('__FP_JS__', $cfg.FpJs)
        $html = $html.Replace('__CHALLENGE_JSON__', $challengeJson).Replace('__MANUAL_JSON__', $manualJson)
        $html = $html.Replace('__MAX_ATTEMPTS__', [string]$MaxAttempts).Replace('__MODE_JSON__', ('"' + $mode + '"'))

        $tmpRoot = Join-Path $PSScriptRoot '../build/image-test/tmp'
        if (-not (Test-Path -LiteralPath $tmpRoot)) { New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null }
        $runDir = Join-Path $tmpRoot ('run-' + [guid]::NewGuid().ToString('N').Substring(0, 12))
        New-Item -ItemType Directory -Path $runDir -Force | Out-Null
        $htmlFile = Join-Path $runDir 'captcha.html'
        $profileDir = Join-Path $runDir 'profile'
        $outFile = Join-Path $runDir 'dom.txt'
        $errFile = Join-Path $runDir 'browser.err.txt'
        [IO.File]::WriteAllText($htmlFile, $html, (New-Object System.Text.UTF8Encoding($false)))

        $isWin = ($env:OS -eq 'Windows_NT')
        # 无头浏览器只访问数美（SDK / fverify），不访问易班。实测 Chrome 经公共代理会一直挂起
        # （45 秒无 DOM），而浏览器直连 + PowerShell 走代理已验证 fverify 通过；因此默认直连。
        # 注意：cloud-run 会 export HTTP_PROXY/HTTPS_PROXY（含小写），Linux 版 Chrome 会继承这些
        # 环境变量自动走代理 → 同样 45 秒超时。所以默认必须加 --no-proxy-server 强制直连，
        # 只有显式设置 YIBAN_CAPTCHA_BROWSER_PROXY 时才让 Chrome 走指定代理。
        $proxyArg = '--no-proxy-server'
        $stripProxyEnv = $true
        if ($env:YIBAN_CAPTCHA_BROWSER_PROXY) {
            $proxyArg = '--proxy-server=' + $env:YIBAN_CAPTCHA_BROWSER_PROXY
            $stripProxyEnv = $false
        }
        $htmlPathFwd = ($htmlFile -replace '\\', '/')
        if ($isWin) { $fileUrl = 'file:///' + $htmlPathFwd } else { $fileUrl = 'file://' + $htmlPathFwd }
        if ($isWin) {
            $argList = @(
                '--headless=new', '--disable-gpu', '--no-first-run', '--no-default-browser-check',
                '--disable-extensions', '--disable-sync', '--disable-background-networking',
                '--allow-file-access-from-files',
                ('"--user-data-dir=' + $profileDir + '"'),
                ('--virtual-time-budget=' + $VirtualTimeBudgetMs),
                '--dump-dom', ('"' + $fileUrl + '"')
            )
            if ($proxyArg) { $argList += $proxyArg }
            $p = Start-Process -FilePath $browser -ArgumentList $argList -NoNewWindow -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        } else {
            $sq = { param($s) "'" + ([string]$s -replace "'", "'\''") + "'" }
            $rawArgs = @(
                '--headless=new', '--disable-gpu', '--no-sandbox', '--disable-dev-shm-usage', '--no-first-run', '--no-default-browser-check',
                '--disable-extensions', '--disable-sync', '--disable-background-networking',
                '--allow-file-access-from-files',
                ('--user-data-dir=' + $profileDir),
                ('--virtual-time-budget=' + $VirtualTimeBudgetMs),
                '--dump-dom', $fileUrl
            )
            if ($proxyArg) { $rawArgs += $proxyArg }
            if ($stripProxyEnv) {
                $cmd = 'exec env -u HTTP_PROXY -u HTTPS_PROXY -u http_proxy -u https_proxy -u ALL_PROXY -u all_proxy ' + (& $sq $browser)
            } else {
                $cmd = 'exec ' + (& $sq $browser)
            }
            foreach ($a in $rawArgs) { $cmd += ' ' + (& $sq $a) }
            $cmd += ' > ' + (& $sq $outFile) + ' 2> ' + (& $sq $errFile)
            $psiL = New-Object System.Diagnostics.ProcessStartInfo
            $psiL.FileName = '/bin/sh'
            $psiL.ArgumentList.Add('-c')
            $psiL.ArgumentList.Add($cmd)
            $psiL.UseShellExecute = $false
            $psiL.CreateNoWindow = $true
            $p = [System.Diagnostics.Process]::Start($psiL)
        }
        # Edge/Chrome 的启动进程可能先退出而后台渲染进程仍在写 stdout，因此轮询输出文件直到出现完整 </html>。
        $deadline = (Get-Date).AddSeconds([Math]::Max(5, $TimeoutSec))
        $dom = ''
        while ((Get-Date) -lt $deadline) {
            $dom = Read-YibanSharedText -Path $outFile
            if ($dom -and $dom.IndexOf('</html>') -ge 0) { break }
            Start-Sleep -Milliseconds 250
        }
        if (-not ($dom -and $dom.IndexOf('</html>') -ge 0)) {
            try {
                if (-not $p.HasExited) {
                    if ($isWin) {
                        & taskkill.exe /PID $p.Id /T /F 2>$null | Out-Null
                    } else {
                        & pkill -TERM -P $p.Id 2>$null | Out-Null
                        Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue
                        Start-Sleep -Milliseconds 300
                        & pkill -KILL -f ('--user-data-dir=' + $profileDir) 2>$null | Out-Null
                    }
                }
            } catch { }
            $errText = (Read-YibanSharedText -Path $errFile).Trim()
            throw ('浏览器执行超时或未返回完整 DOM（' + $TimeoutSec + ' 秒）' + $(if ($errText) { ': ' + $errText.Substring(0, [Math]::Min(200, $errText.Length)) } else { '' }))
        }
        try { if (-not $p.HasExited) { [void]$p.WaitForExit(3000) } } catch { }
        Start-Sleep -Milliseconds 250
        $statusMatch = [regex]::Match($dom, '<pre id="status">([\s\S]*?)</pre>')
        if ($statusMatch.Success) {
            $statusText = [System.Net.WebUtility]::HtmlDecode($statusMatch.Groups[1].Value).Trim()
            if ($statusText -ne '') { $result.log = @($statusText -split "`r?`n") }
        }
        $infoMatch = [regex]::Match($dom, '<pre id="info">([\s\S]*?)</pre>')
        if ($infoMatch.Success) {
            $infoText = [System.Net.WebUtility]::HtmlDecode($infoMatch.Groups[1].Value).Trim()
            if ($infoText -ne '') { try { $result.answer = $infoText | ConvertFrom-Json } catch { } }
        }
        $resultMatch = [regex]::Match($dom, '<pre id="result">([\s\S]*?)</pre>')
        if ($resultMatch.Success) {
            $resultText = [System.Net.WebUtility]::HtmlDecode($resultMatch.Groups[1].Value).Trim()
            if ($resultText -ne '') {
                $ticketObj = $resultText | ConvertFrom-Json
                if ($ticketObj.pass -eq $true) {
                    if (-not $ticketObj.yt -or ([string]$ticketObj.yt).Trim() -eq '') {
                        $result.error = 'fverify 已通过但缺少设备指纹 yt，凭据不完整'
                    } else {
                        $result.ok = $true
                        $result.pass = $true
                        $result.rid = [string]$ticketObj.rid
                        $result.ticket = $ticketObj
                        $result.ticketJson = $resultText
                    }
                } else {
                    $result.error = 'fverify 未通过（pass != true）'
                }
            }
        }
        if (-not $result.ok -and $result.error -eq '') {
            if ($result.log.Count -gt 0) { $result.error = '验证未通过: ' + $result.log[$result.log.Count - 1] } else { $result.error = '验证未通过（页面未返回结果）' }
        }
        if ($result.answer -and $result.answer.attempt) { $result.attempts = [int]$result.answer.attempt }
    } catch {
        $result.error = $_.Exception.Message
    } finally {
        if ($runDir -and (Test-Path -LiteralPath $runDir)) {
            Start-Sleep -Milliseconds 200
            Remove-Item -LiteralPath $runDir -Recurse -Force -ErrorAction SilentlyContinue
        }
        $sw.Stop()
        $result.elapsedMs = [int]$sw.ElapsedMilliseconds
    }
    return [pscustomobject]$result
}

function Invoke-YibanCaptchaAutoSolve {
    <#
    .SYNOPSIS
        生成一道验证题并自动求解，返回完整结果（challenge / answer / ticket / ticketJson）。
    #>
    param(
        [string]$Mode = 'spatial_select',
        [int]$MaxAttempts = 3,
        [int]$TimeoutSec = 45,
        [string]$BrowserPath = ''
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $out = [ordered]@{
        ok = $false; vendor = 'shumei'; mode = $Mode; challenge = $null; answer = $null
        verify = $null; ticket = $null; ticketJson = ''; elapsedMs = 0; error = ''
    }
    try {
        $challenge = New-YibanCaptchaChallenge -Mode $Mode
        $out.challenge = $challenge
        $verify = Invoke-YibanCaptchaVerify -Challenge $challenge -MaxAttempts $MaxAttempts -TimeoutSec $TimeoutSec -BrowserPath $BrowserPath
        $out.verify = $verify
        $out.answer = $verify.answer
        if ($verify.ok -and $verify.pass -and $verify.ticketJson -ne '') {
            $out.ok = $true
            $out.ticket = $verify.ticket
            $out.ticketJson = [string]$verify.ticketJson
        } else {
            $out.error = if ($verify.error) { [string]$verify.error } else { '图像测试题校验未通过' }
        }
    } catch {
        $out.error = $_.Exception.Message
    }
    $sw.Stop()
    $out.elapsedMs = [int]$sw.ElapsedMilliseconds
    return [pscustomobject]$out
}
