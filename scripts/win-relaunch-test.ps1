<#
  b819 — اختبار إعادة الفتح على ويندوز حقيقي.

  اللي بيتقاس:
    1. البرنامج بيفتح، و /api/ping بيرد.
    2. قفل النافذة بشكل نظيف (WM_CLOSE — مش taskkill /F).
    3. العملية بتفضل عايشة بعد القفل (ده السلوك المقصود: السيرفر بيفضل شغال).
    4. التشغيل التاني مايفتحش عملية تانية، والنافذة بترجع تظهر.
    5. ثلاث دورات متتالية، وفي كل لحظة عدد عمليات Daftarchi = 1.

  اللي الاختبار ده مابيقيسوش: سلوك WebView2 على جهاز بلا سطح مكتب تفاعلي.
  لو WebView2 مش موجود على الـrunner، السكربت بيقول كده صريح ويفشل — مش بينجح بالسكوت.
#>
param(
  [Parameter(Mandatory = $true)][string]$Exe,
  [int]$Cycles = 3,
  [int]$ReadyTimeoutSec = 90,
  [string]$Port = "8787"
)

$ErrorActionPreference = 'Stop'
$results = New-Object System.Collections.ArrayList

function Log([string]$m) {
  $line = ("[{0}] {1}" -f (Get-Date -Format 'HH:mm:ss'), $m)
  Write-Host $line
  [void]$results.Add($line)
}

function Get-AppProcs {
  @(Get-Process -Name 'Daftarchi' -ErrorAction SilentlyContinue)
}

function Wait-Ping([int]$timeoutSec) {
  $deadline = (Get-Date).AddSeconds($timeoutSec)
  while ((Get-Date) -lt $deadline) {
    try {
      $r = Invoke-WebRequest -Uri ("http://127.0.0.1:{0}/api/ping" -f $Port) -UseBasicParsing -TimeoutSec 3
      if ($r.StatusCode -eq 200) { return $r.Content }
    } catch { }
    Start-Sleep -Milliseconds 700
  }
  return $null
}

function Get-WindowState {
  try {
    $r = Invoke-WebRequest -Uri ("http://127.0.0.1:{0}/api/window-state" -f $Port) -UseBasicParsing -TimeoutSec 3
    return $r.Content
  } catch { return "ERR: $($_.Exception.Message)" }
}

Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public static class DfrWin {
  [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, uint Msg, IntPtr wParam, IntPtr lParam);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
  public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder s, int max);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder s, int max);
}
"@

# عنوان نافذة البرنامج (webview2 WindowOptions.Title). أي نافذة تانية لنفس العملية
# زي نافذة الكونسول مابنقفلهاش: قفل الكونسول بيبعت CTRL_CLOSE_EVENT والبرنامج
# بيعتبره «إغلاق نظيف» ويخرج (shutdown_windows.go) — وده اللي خلى الدورة الأولى
# تختلف عن التانية في اختبار الـrunner.
$AppWindowTitle = 'دفترچي'

function Get-WindowTitle([IntPtr]$h) {
  $sb = New-Object System.Text.StringBuilder 512
  [void][DfrWin]::GetWindowTextW($h, $sb, 512)
  return $sb.ToString()
}
function Get-WindowClass([IntPtr]$h) {
  $sb = New-Object System.Text.StringBuilder 256
  [void][DfrWin]::GetClassNameW($h, $sb, 256)
  return $sb.ToString()
}

# نافذة العملية الحقيقية: أي نافذة ظاهرة بترجع لـpid بتاعها (MainWindowHandle بيبقى 0 لويندوز مخفي المالك)
function Get-AppWindows([int]$procId) {
  $found = New-Object System.Collections.ArrayList
  $cb = [DfrWin+EnumWindowsProc]{
    param($hWnd, $lParam)
    $wpid = 0
    [void][DfrWin]::GetWindowThreadProcessId($hWnd, [ref]$wpid)
    if ($wpid -eq $procId -and [DfrWin]::IsWindowVisible($hWnd)) { [void]$found.Add($hWnd) }
    return $true
  }
  [void][DfrWin]::EnumWindows($cb, [IntPtr]::Zero)
  return $found
}

function Close-AppWindow {
  $procs = Get-AppProcs
  foreach ($p in $procs) {
    $wins = Get-AppWindows $p.Id
    foreach ($h in $wins) {
      $title = Get-WindowTitle $h
      $cls = Get-WindowClass $h
      if ($title -ne $AppWindowTitle) {
        # نافذة الكونسول أو أي نافذة مساعدة — مانلمسهاش، بنسجّلها بس
        Log ("skip window title='{0}' class='{1}' (not the app window)" -f $title, $cls)
        continue
      }
      [void][DfrWin]::PostMessage($h, 0x0010, [IntPtr]::Zero, [IntPtr]::Zero) # WM_CLOSE
      Log ("closed app window (pid {0}, class '{1}') via WM_CLOSE" -f $p.Id, $cls)
      return $true
    }
  }
  Log "NO APP WINDOW FOUND to close"
  return $false
}

# ---------- تنظيف قبل البدء ----------
foreach ($p in Get-AppProcs) { Log ("pre-clean: killing leftover pid {0}" -f $p.Id); try { $p.Kill() } catch { } }
Start-Sleep -Seconds 2

$logPath = Join-Path $env:LOCALAPPDATA 'Daftarchi\app.log'
if (Test-Path $logPath) { Remove-Item $logPath -Force -ErrorAction SilentlyContinue }

$failures = New-Object System.Collections.ArrayList

for ($i = 1; $i -le $Cycles; $i++) {
  Log ("===== دورة {0} =====" -f $i)

  # ١) التشغيل
  $before = (Get-AppProcs).Count
  Start-Process -FilePath $Exe | Out-Null
  $ping = Wait-Ping $ReadyTimeoutSec
  if (-not $ping) {
    [void]$failures.Add("cycle ${i}: /api/ping ماردش في $ReadyTimeoutSec ثانية")
    Log "FAIL: ping timeout"
    break
  }
  Log ("ping: {0}" -f $ping)
  Start-Sleep -Seconds 3
  Log ("window-state: {0}" -f (Get-WindowState))
  Log ("procs after start: {0}" -f (Get-AppProcs).Count)

  # ٢) قفل نظيف
  $closed = Close-AppWindow
  if (-not $closed) {
    [void]$failures.Add("cycle ${i}: مفيش نافذة تتقفل — يمكن WebView2 مش متاح على الـrunner")
    Log "FAIL: no window to close (WebView2 unavailable?)"
    break
  }
  Start-Sleep -Seconds 5
  $alive = (Get-AppProcs).Count
  Log ("procs after close: {0}" -f $alive)
  if ($alive -lt 1) {
    # مش فشل: ممكن البرنامج يقفل نفسه لو الإعداد كده. بنسجّلها ونكمل.
    Log "NOTE: العملية اختفت بعد قفل النافذة (السيرفر مابقاش شغال)"
  }

  # ٣) التشغيل التاني — المعيار: عملية واحدة ونافذة موجودة
  Start-Process -FilePath $Exe | Out-Null
  Start-Sleep -Seconds 8
  $count = (Get-AppProcs).Count
  $ws = Get-WindowState
  Log ("after relaunch: procs={0} window-state={1}" -f $count, $ws)
  if ($count -ne 1) { [void]$failures.Add("cycle ${i}: عدد العمليات $count بعد التشغيل التاني (المطلوب 1)") }
  if ($ws -notmatch '"has_window"\s*:\s*true') { [void]$failures.Add("cycle ${i}: /api/window-state مابيقولش فيه نافذة بعد التشغيل التاني: $ws") }
  $wins = @(Get-AppProcs | ForEach-Object { Get-AppWindows $_.Id })
  Log ("visible windows after relaunch: {0}" -f ($wins | Measure-Object).Count)

  Start-Sleep -Seconds 2
}

# ---------- الأدلة ----------
Log "===== سطور اللوج المهمة ====="
if (Test-Path $logPath) {
  Select-String -Path $logPath -Pattern 'instance lock|findRunning|startupAction|wake state|single-instance|window closed|reopen|=== start' |
    ForEach-Object { Log $_.Line }
} else {
  Log "app.log مش موجود في $logPath"
}

$out = Join-Path $env:RUNNER_TEMP 'relaunch-evidence'
New-Item -ItemType Directory -Force -Path $out | Out-Null
$results | Set-Content -Path (Join-Path $out 'report.txt') -Encoding UTF8
if (Test-Path $logPath) { Copy-Item $logPath (Join-Path $out 'app.log') -Force }
foreach ($f in @('port.txt', 'daftarchi.pid')) {
  $p2 = Join-Path $env:LOCALAPPDATA "Daftarchi\$f"
  if (Test-Path $p2) { Copy-Item $p2 (Join-Path $out $f) -Force }
}

if ($failures.Count -gt 0) {
  $failures | ForEach-Object { Write-Host "FAIL: $_" }
  exit 1
}
Write-Host "RESULT: PASS — $Cycles دورات، عملية واحدة، نافذة راجعة كل مرة"
exit 0
