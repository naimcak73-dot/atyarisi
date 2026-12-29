# TAMIR.ps1 — At Yarisi Analizi kendi kendini onarma botu
# Amac: uygulamayi her zaman her PC'de calisir halde tutmak.
#   1) Bu klasorden dogmus butun sunucu/kolenci süreçlerini durdurur (tek tıklama çoklu sunucu = 429 fırtınası)
#   2) .ps1 dosyalarinda BOM kontrolu yapar (PS 5.1 + Türkçe karakter kuralı)
#   3) Eksik klasörleri acar; bayat kilit/.hata/tjk-kapali izlerini temizler
#   4) TJK'yi TEK istekle yoklar; 429 ise saygiyla bekler (asla kovalamaca yapmaz)
#   5) Bugun + yarin gun verisini uretir, sunucuyu ayaga kaldirir, sayfayi acar
# Kullanim: TAMIR.cmd (veya -PencereYok ile sunucusuz onarim)
param([switch]$PencereYok)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}
$kok = $PSScriptRoot
function Yaz($m, $r = 'White') { Write-Host ("  " + $m) -ForegroundColor $r }
Write-Host ''
Write-Host '=== AT YARISI ANALIZI — TAMIR ===' -ForegroundColor Cyan
Write-Host ("Klasor: $kok") -ForegroundColor DarkGray

# --- 1) Bu klasoren ait yetim surecleri durdur ---
$kalan = 0
try {
    $ac = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
        $_.ProcessId -ne $PID -and $_.CommandLine -and $_.CommandLine -like ('*' + $kok + '*') -and
        $_.CommandLine -match 'sunucu\.ps1|istatistik-doldur|calistir\.bat|TAMIR' })
    foreach ($p in $ac) {
        if ($p.ProcessId -eq $PID) { continue }
        try { Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop; $kalan++ } catch {}
    }
} catch {}
Yaz ("kapatici surec: {0} sonlandırildi" -f $kalan) $(if ($kalan) { 'Yellow' } else { 'Green' })
Start-Sleep -Milliseconds 500

# --- 2) BOM denetimi (PS 5.1 Türkçe kurali) ---
$bomDuzelt = 0
foreach ($f in @(Get-ChildItem $kok -Filter '*.ps1' -File)) {
    try {
        $b = [System.IO.File]::ReadAllBytes($f.FullName)
        if ($b.Length -lt 3 -or $b[0] -ne 0xEF -or $b[1] -ne 0xBB -or $b[2] -ne 0xBF) {
            $metin = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8)
            [System.IO.File]::WriteAllText($f.FullName, $metin, (New-Object System.Text.UTF8Encoding($true)))
            $bomDuzelt++
        }
    } catch {}
}
Yaz ("BOM: {0} dosya düzeltildi" -f $bomDuzelt) $(if ($bomDuzelt) { 'Yellow' } else { 'Green' })

# --- 3) Klasörler + bayat izler ---
foreach ($d in @('cache', 'veri', (Join-Path 'veri' 'onbellek'), 'rapor')) {
    $p = Join-Path $kok $d
    if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
}
$temiz = 0
try {
    $kapali = Join-Path $kok 'veri\tjk-kapali.txt'
    if (Test-Path $kapali) { Remove-Item $kapali -Force -ErrorAction Stop; $temiz++ }
} catch {}
foreach ($h in @(Get-ChildItem (Join-Path $kok 'veri') -Filter '*.hata' -File -ErrorAction SilentlyContinue)) {
    try { Remove-Item $h.FullName -Force -ErrorAction Stop; $temiz++ } catch {}
}
foreach ($lk in @(Get-ChildItem (Join-Path $kok 'veri\onbellek') -Filter '*.lock' -File -ErrorAction SilentlyContinue)) {
    try { if (((Get-Date) - $lk.LastWriteTime).TotalMinutes -gt 10) { Remove-Item $lk.FullName -Force -ErrorAction Stop; $temiz++ } } catch {}
}
Yaz ("bayat iz temizlendi: {0}" -f $temiz) 'Green'

# --- 4) TJK nezaket yoklamasi ---
$H = @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'; 'Accept' = 'text/html,application/xhtml+xml'; 'Accept-Language' = 'tr-TR,tr;q=0.9' }
try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
$acikMi = $false
for ($r = 1; $r -le 3; $r++) {
    try {
        $yarin = (Get-Date).AddDays(1).ToString('dd/MM/yyyy', [Globalization.CultureInfo]::InvariantCulture).Replace('/','%2F')
        $u = ('https://www.tjk.org/TR/YarisSever/Info/Page/GunlukYarisProgrami?QueryParameter_Tarih={0}' -f $yarin)
        $resp = Invoke-WebRequest -UseBasicParsing -Uri $u -Headers $H -TimeoutSec 20
        if ($resp.StatusCode -eq 200) { $acikMi = $true; break }
    } catch {
        $kod = $null; try { $kod = [int]$_.Exception.Response.StatusCode } catch {}
        if ($kod -eq 429) { Yaz ("TJK bizi yavaslatiyor (429) — {0}. deneme, 90 sn bekleniyor" -f $r) 'Yellow'; Start-Sleep -Seconds 90 }
        else { Yaz ("TJK erisim hatasi: {0}" -f $_.Exception.Message) 'Yellow'; Start-Sleep -Seconds 20 }
    }
}
if (-not $acikMi) {
    Yaz 'TJK henuz yanit vermiyor. Veri bugün üretilmedi ama uygulama önbellekle acilir.' 'Red'
    Yaz 'Biraz sonra TAMIR.cmd ile tekrar dene (TJK genelde 1 saatte sakinken acilir).' 'Cyan'
}

# --- 5) Sunucuyu ayaga kaldir + bugun/yarin verisini uret ---
$psi = Start-Process powershell -WindowStyle Hidden -PassThru -ArgumentList @(
    '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $kok 'sunucu.ps1'), '-NoOpen')
$port = 0
for ($i = 0; $i -lt 30; $i++) {
    Start-Sleep -Seconds 1
    $c = @(Get-NetTCPConnection -State Listen -OwningProcess $psi.Id -ErrorAction SilentlyContinue)
    if ($c.Count) { $port = [int]$c[0].LocalPort; break }
}
if (-not $port) { Yaz 'Sunucu ayaga kalkamadi — port bulunamadi.' 'Red'; exit 1 }
Yaz ("sunucu ayakta: http://127.0.0.1:{0}" -f $port) 'Green'

if ($acikMi) {
    foreach ($günOffset in @(0, 1)) {
        $t = (Get-Date).AddDays($günOffset).ToString('dd/MM/yyyy', [Globalization.CultureInfo]::InvariantCulture).Replace('/','%2F')
        $etiket = if ($günOffset -eq 0) { 'bugun' } else { 'yarin' }
        try {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $r = Invoke-WebRequest -UseBasicParsing -TimeoutSec 300 ("http://127.0.0.1:{0}/api/gun?tarih={1}&hizli=1&tazele=1" -f $port, $t)
            $j = $r.Content | ConvertFrom-Json
            $adet = 0; foreach ($d0 in @($j.Tarihler)) { foreach ($s0 in @($d0.Sehirler)) { foreach ($k0 in @($s0.Kosular)) { $adet++ } } }
            Yaz ("{0}: {1} kosu ({2} sn)" -f $etiket, $adet, [int]$sw.Elapsed.TotalSeconds) 'Green'
        } catch { Yaz ("{0}: üretilemedi — {1}" -f $etiket, $_.Exception.Message) 'Yellow' }
        Start-Sleep -Seconds 5
    }
}

if (-not $PencereYok) { Start-Process ("http://127.0.0.1:{0}/" -f $port) }
Write-Host ''
Yaz 'TAMIR bitti. Sayfa acildiysa F5 yeterli; sunucu arka planda calisiyor.' 'Cyan'
Write-Host ''
