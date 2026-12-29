# Atyarisi gunluk nobetci (Gorev Zamanlayici 07:30'da calistirir).
# Gorev: sunucu ayakta degilse kaldir, bugun+yarin verisini taze, eksikse ZORLA uret.
# TJK yogunsa sunucunun kendi 429 sogumasina birakir; asla firtina atmayiz.
# Gunluklerin en eskileri 60 gunde bir budanir.

# Konsol penceresini aninda gizle (gorev zamanlayici konsolla baslatir).
try {
    if (-not ('Win.NobetPencere' -as [type])) {
        Add-Type -Name NobetPencere -Namespace Win -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")]   public static extern bool ShowWindow(IntPtr h, int n);
'@
    }
    $hw = [Win.NobetPencere]::GetConsoleWindow()
    if ($hw -ne [IntPtr]::Zero) { [void][Win.NobetPencere]::ShowWindow($hw, 0) }
} catch {}

$dir = $PSScriptRoot
$log = Join-Path $dir 'veri\nobet.log'
function L([string]$m) {
    try { "$(Get-Date -Format 'dd.MM.yyyy HH:mm') $m" | Add-Content -Path $log -Encoding UTF8 } catch {}
}
try {
    if ((Test-Path $log) -and (@(Get-Content $log -EA SilentlyContinue).Count -gt 400)) {
        Get-Content $log -Tail 300 | Set-Content $log -Encoding UTF8
    }
} catch {}

function Find-Port {
    foreach ($p in 8770..8790) {
        try {
            $r = Invoke-WebRequest ("http://127.0.0.1:{0}/saglik" -f $p) -UseBasicParsing -TimeoutSec 4
            if ($r.Content -match 'ok') { return $p }
        } catch {}
    }
    return 0
}

$port = Find-Port
if (-not $port) {
    L 'sunucu yok - kaldiriliyor'
    $sun = Join-Path $dir 'sunucu.ps1'
    $null = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = ('powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" -NoOpen' -f $sun) }
    for ($i = 0; $i -lt 30; $i++) {
        Start-Sleep 2
        $port = Find-Port
        if ($port) { break }
    }
}
if (-not $port) { L 'HATA: sunucu acilamadi'; exit 1 }
L ("sunucu ayakta port {0}" -f $port)

$inv = [Globalization.CultureInfo]::InvariantCulture
for ($d = 0; $d -le 1; $d++) {
    $iso = (Get-Date).AddDays($d).ToString('yyyy-MM-dd', $inv)
    $etiket = $(if ($d -eq 0) { 'bugun' } else { 'yarin' })
    try {
        $j = ((Invoke-WebRequest ("http://127.0.0.1:{0}/api/gun?tarih={1}&hizli=1" -f $port, $iso) -UseBasicParsing -TimeoutSec 240).Content | ConvertFrom-Json)
        $taze = $false
        if ($j -and $j.Uretim) {
            $uretim = [datetime]::MinValue
            if ([datetime]::TryParseExact([string]$j.Uretim, 'dd.MM.yyyy HH:mm', $inv, 'None', [ref]$uretim)) {
                $taze = ((Get-Date) - $uretim).TotalHours -lt 8
            }
        }
        $sehir = 0; $kosu = 0
        if ($j -and $j.Sehirler) { $sehir = @($j.Sehirler).Count; $kosu = @($j.Sehirler | ForEach-Object { @($_.Kosular) }).Count }
        if ($taze -and $kosu -gt 0) {
            L ("{0}: taze ({1} sehir/{2} kosu)" -f $etiket, $sehir, $kosu)
            continue
        }
        L ("{0}: bayat/eksik ({1} sehir/{2} kosu) - ZORLA uretiliyor" -f $etiket, $sehir, $kosu)
        $null = (Invoke-WebRequest ("http://127.0.0.1:{0}/api/gun?tarih={1}&hizli=1&tazele=1" -f $port, $iso) -UseBasicParsing -TimeoutSec 600).Content
        $j2 = ((Invoke-WebRequest ("http://127.0.0.1:{0}/api/gun?tarih={1}&hizli=1" -f $port, $iso) -UseBasicParsing -TimeoutSec 120).Content | ConvertFrom-Json)
        $sehir2 = 0; $kosu2 = 0
        if ($j2 -and $j2.Sehirler) { $sehir2 = @($j2.Sehirler).Count; $kosu2 = @($j2.Sehirler | ForEach-Object { @($_.Kosular) }).Count }
        L ("{0}: uretim po [Uretim={1}] {2} sehir/{3} kosu" -f $etiket, [string]$j2.Uretim, $sehir2, $kosu2)
    } catch {
        L ("{0}: HATA {1}" -f $etiket, $_.Exception.Message)
    }
}
# 30.12: eski TJK sayfa onbellegini buda (14 gun) + log kirp + yayini tetikle
try {
    $ck = Join-Path $dir 'cache'
    if (Test-Path $ck) {
        $eskiC = @(Get-ChildItem $ck -File -Filter '*.html' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-14) })
        if ($eskiC.Count) { $eskiC | Remove-Item -Force -ErrorAction SilentlyContinue; L ("cache: {0} eski sayfa silindi" -f $eskiC.Count) }
    }
} catch {}
try {
    $tl = Join-Path $dir 'veri\toplama.log'
    if ((Test-Path $tl) -and ((Get-Item $tl).Length -gt 1048576)) {
        $ls = @(Get-Content $tl -Encoding UTF8 -ErrorAction SilentlyContinue)
        if ($ls.Count -gt 3000) { Set-Content -Path $tl -Value $ls[($ls.Count-3000)..($ls.Count-1)] -Encoding utf8; L 'toplama.log kirpildi' }
    }
} catch {}
try { & (Join-Path $dir 'YAYIN-TETIK.ps1') } catch { L ("yayin tetik HATA: " + $_.Exception.Message) }
L 'nobet bitti'
