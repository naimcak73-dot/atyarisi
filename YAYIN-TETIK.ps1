param([switch]$Zorla)
# YAYIN-TETIK — GitHub Actions "Yayin" isini elle tetikler (gh workflow dispatch).
# Neden: workflow'un saatlik cron'u GitHub tarafinda fiilen 7-8 saatte bir dusuyor.
# Cagiranlar: NOBET-GUNDELIK (07:30) ve sunucu (/api/gun?tazele=1 -> fire-and-forget).
# 10 dakikada en fazla bir tetik (veri\yayin-tetik.txt). Hata sessiz; log: veri\yayin-tetik.log
try {
    if (-not ('Win.YayinPencere' -as [type])) {
        Add-Type -Name YayinPencere -Namespace Win -MemberDefinition @"
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
"@
    }
    $hw = [Win.YayinPencere]::GetConsoleWindow()
    if ($hw -ne [IntPtr]::Zero) { [void][Win.YayinPencere]::ShowWindow($hw, 0) }
} catch {}
$kok = $PSScriptRoot
$veri = Join-Path $kok 'veri'
$log = Join-Path $veri 'yayin-tetik.log'
function YLog([string]$m) { try { Add-Content -Path $log -Value ((Get-Date).ToString('yyyy-MM-dd HH:mm:ss') + ' ' + $m) -Encoding utf8 } catch {} }
$zaman = Join-Path $veri 'yayin-tetik.txt'
if (-not $Zorla -and (Test-Path $zaman)) {
    try { if (((Get-Date) - (Get-Item $zaman).LastWriteTime).TotalMinutes -lt 10) { exit 0 } } catch {}
}
$gh = $null
try { $gh = (Get-Command gh.exe -ErrorAction SilentlyContinue | Select-Object -First 1).Source } catch {}
if (-not $gh) { try { $gh = (Get-ChildItem (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Packages') -Recurse -Filter gh.exe -ErrorAction SilentlyContinue | Select-Object -First 1).FullName } catch {} }
if (-not $gh -or -not (Test-Path $gh)) { exit 0 }
try { [IO.File]::WriteAllText($zaman, (Get-Date).ToString('s')) } catch {}
$env:GH_PROMPT_DISABLED = '1'
try {
    $cikti = & $gh api repos/naimcak73-dot/atyarisi/actions/workflows/yayin2.yml/dispatches -X POST -f ref=main 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0) { YLog 'tetiklendi (yayin2)' } else { YLog ('hata: ' + ($cikti.Trim() -replace '\s+',' ')) }
} catch { YLog ('hata: ' + $_.Exception.Message) }