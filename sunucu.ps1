param(
    [int]$Port = 8770,
    [switch]$NoOpen,
    [switch]$Lan,
    [string]$Donem = (Get-Date).Year.ToString(),
    [int]$StatsYil = 5,
    [int]$StatsKosu = 100,
    [string]$Sehir = '',
    [string]$VarsayilanTarih = '',
    [switch]$Pencere
)

$ErrorActionPreference = 'Continue'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8; $OutputEncoding = [System.Text.Encoding]::UTF8 } catch {}

# Konsol penceresini acilista gizle: kisa yol/.cmd/Zamanlayici uzerinden acilissa bile ekranda
# dev PowerShell penceresi kalmasin. Gunlukler zaten veri\toplama.log'a dusuyor.
# Izi sürmek isteyen -Pencere ile acsin.
if (-not $Pencere) {
    try {
        if (-not ('Win.KnPencere' -as [type])) {
            Add-Type -Name KnPencere -Namespace Win -MemberDefinition @'
[DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
[DllImport("user32.dll")]   public static extern bool ShowWindow(IntPtr h, int n);
'@
        }
        $hwn = [Win.KnPencere]::GetConsoleWindow()
        if ($hwn -ne [IntPtr]::Zero) { [void][Win.KnPencere]::ShowWindow($hwn, 0) }
    } catch {}
}

# Kutuphaneyi yukle (analiz + HTTP isleyici). lib.ps1, analiz.ps1'i dot-source eder.
$srvNoOpen = $NoOpen; $srvSehir = $Sehir; $srvDonem = $Donem; $srvStatsYil = $StatsYil; $srvStatsKosu = $StatsKosu; $srvVarsayilan = $VarsayilanTarih; $srvLan = $Lan
. (Join-Path $PSScriptRoot 'lib.ps1')
$NoOpen = $srvNoOpen; $Sehir = $srvSehir; $Donem = $srvDonem; $StatsYil = $srvStatsYil; $StatsKosu = $srvStatsKosu; $VarsayilanTarih = $srvVarsayilan; $Lan = $srvLan
$Hizli = $false; $MaxRace = 0; $UseCacheOnly = $false

Write-Host "=== TJK Analiz Sunucusu (paralel) ===" -ForegroundColor Cyan

# Ayni anda ikinci bir sunucu acilmasin: dinleyen portu aninda bul, varsa onu kullan
$conn = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
        Where-Object { $_.LocalPort -ge 8770 -and $_.LocalPort -le 8790 -and $_.LocalPort -ne 8765 } |
        Select-Object -First 1
if ($conn) {
    $pr = Get-CimInstance Win32_Process -Filter "ProcessId=$($conn.OwningProcess)" -ErrorAction SilentlyContinue
    if ($pr -and $pr.CommandLine -match 'atyarisi') {
        Write-Host ("Zaten calisiyor: http://127.0.0.1:{0}/  (yeni sunucu acilmadi)" -f $conn.LocalPort) -ForegroundColor Green
        if (-not $NoOpen) { Start-Process ("http://127.0.0.1:{0}/" -f $conn.LocalPort) }
        return
    }
}

# Kosu sorgu seceneklerini bir kez al (istatistik sayfasi icin)
$queryOptions = $null
$qHtml = Invoke-Tjk "$script:Base/TR/YarisSever/Query/Page/KosuSorgulama" -TimeoutSec 8 -Retries 1
if ($qHtml) {
    $queryOptions = [pscustomobject]@{
        KosuCinsi = Get-SelectOptions $qHtml 'QueryParameter_KosuCinsiId'
        Grup      = Get-SelectOptions $qHtml 'QueryParameter_GrupId'
        Irk       = Get-SelectOptions $qHtml 'QueryParameter_IrkId'
        Cinsiyet  = Get-SelectOptions $qHtml 'QueryParameter_Cinsiyet'
        Sehir     = Get-SelectOptions $qHtml 'QueryParameter_SehirId'
    }
}

$config = [pscustomobject]@{
    Donem           = $Donem
    StatsYil        = $StatsYil
    StatsKosu       = $StatsKosu
    Sehir           = $Sehir
    VarsayilanTarih = $VarsayilanTarih
    TplPath         = (Join-Path $PSScriptRoot 'sablon.html')
    QueryOptions    = $queryOptions
}

# Port sec (doluysa sonrakine gec)
$listener = $null
$bindIp = if ($Lan) { [System.Net.IPAddress]::Any } else { [System.Net.IPAddress]::Loopback }
$tryPorts = @(@($Port) + @(8770..8790) | Where-Object { [int]$_ -ne 8765 } | Select-Object -Unique)
foreach ($pp in $tryPorts) {
    try {
        $listener = [System.Net.Sockets.TcpListener]::new($bindIp, [int]$pp)
        try { $listener.ExclusiveAddressUse = $true } catch {}
        $listener.Start()
        $Port = [int]$pp
        break
    } catch { $listener = $null; continue }
}
if (-not $listener) { Write-Host "Bos port bulunamadi (8765-8790)." -ForegroundColor Red; return }
$url = "http://127.0.0.1:$Port/"
Write-Host "Sunucu calisiyor: $url" -ForegroundColor Green
if ($Lan) {
    $ips = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' } | Select-Object -ExpandProperty IPAddress -Unique)
    foreach ($ip in $ips) { Write-Host "Telefon/diger cihaz (ayni Wi-Fi): http://$ip`:$Port/" -ForegroundColor Yellow }
    Write-Host "NOT: Ilk baglantida Windows Firewall izin isteyebilir; izin ver." -ForegroundColor DarkGray
}
Write-Host "Durdurmak icin bu pencerede Ctrl+C." -ForegroundColor DarkGray
if (-not $NoOpen) { Start-Process $url }

# Runspace havuzu: her istek ayri runspace'te, biri yavaslarsa digerleri beklemez
$rsPool = [runspacefactory]::CreateRunspacePool(2, 8)
$rsPool.Open()
# Arka plan onbellek iscisi: uygulama acikken istatistik kutuphanesi kendiliginden dolar,
# boylece kosu turu/kategori secince dakikalarca bekleme olmaz. Sunucu kapaninca biter.
try {
    $isciPs = [powershell]::Create()
    $isciPs.RunspacePool = $rsPool
    [void]$isciPs.AddScript('& (Join-Path $args[0] ''onbellek-isci.ps1'') -IntervalMin 1440').AddArgument($PSScriptRoot)
    [void]$isciPs.BeginInvoke()
} catch {}
$libPath = Join-Path $PSScriptRoot 'lib.ps1'
# Acilista bugunun hizli gun verisini arka planda isit: ilk sayfa acilisi
# 30+ saniye beklemesin, hizli onbellek hazir olsun.
try {
    $isitPs = [powershell]::Create()
    $isitPs.RunspacePool = $rsPool
    [void]$isitPs.AddScript(@'
param($LibPath, $Config)
. $LibPath
$script:queryOptions = $Config.QueryOptions
$script:Donem = $Config.Donem
$script:StatsYil = $Config.StatsYil
$script:StatsKosu = $Config.StatsKosu
$script:winsCache = @{}; $script:histCache = @{}; $script:statsCache = @{}
try { $null = Build-Payload (Resolve-Tarih '') $true } catch {}
'@).AddArgument($libPath).AddArgument($config)
    [void]$isitPs.BeginInvoke()
} catch {}
$handler = @'
param($Client, $LibPath, $Config)
. $LibPath
Handle-Client $Client $Config
'@

$jobs = New-Object System.Collections.ArrayList
while ($true) {
    try { $client = $listener.AcceptTcpClient() } catch { break }

    # tamamlanan istekleri temizle
    $done = @($jobs | Where-Object { $_.Handle.IsCompleted })
    foreach ($d in $done) {
        try { [void]$d.PS.EndInvoke($d.Handle) } catch {}
        try { $d.PS.Dispose() } catch {}
        [void]$jobs.Remove($d)
    }

    $ps = [powershell]::Create()
    $ps.RunspacePool = $rsPool
    [void]$ps.AddScript($handler).AddArgument($client).AddArgument($libPath).AddArgument($config)
    try {
        $async = $ps.BeginInvoke()
        [void]$jobs.Add([pscustomobject]@{ PS = $ps; Handle = $async })
    } catch {
        try { $ps.Dispose() } catch {}
        try { $client.Close() } catch {}
    }
}
