# Ortak analiz + HTTP isleyici kutuphanesi (hem ana surec hem runspace'ler kullanir)
. (Join-Path $PSScriptRoot 'analiz.ps1')

function Resolve-Tarih([string]$s) {
    if ([string]::IsNullOrWhiteSpace($s)) { return (Get-Date).ToString('dd/MM/yyyy', $script:CIV) }
    $t = $s.Trim()
    $low = $t.ToLowerInvariant()
    if ($low -eq 'bugun' -or $low -eq 'bugün') { return (Get-Date).ToString('dd/MM/yyyy', $script:CIV) }
    if ($low -eq 'dun' -or $low -eq 'dün') { return (Get-Date).AddDays(-1).ToString('dd/MM/yyyy', $script:CIV) }
    if ($low -eq 'yarin' -or $low -eq 'yarın') { return (Get-Date).AddDays(1).ToString('dd/MM/yyyy', $script:CIV) }
    $d = [datetime]::MinValue
    if ([datetime]::TryParseExact($t, 'yyyy-MM-dd', $script:CIV, 'None', [ref]$d)) { return $d.ToString('dd/MM/yyyy', $script:CIV) }
    if ([datetime]::TryParseExact($t, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)) { return $d.ToString('dd/MM/yyyy', $script:CIV) }
    if ([datetime]::TryParse($t, $script:CIV, 'None', [ref]$d)) { return $d.ToString('dd/MM/yyyy', $script:CIV) }
    return (Get-Date).ToString('dd/MM/yyyy', $script:CIV)
}

function To-JsonSafe($obj) { return (($obj | ConvertTo-Json -Depth 16 -Compress) -replace '</','<\/') }

# --- gun bazli payload onbellegi + TJK kapali isareti ---
function Get-PayloadCacheFile([string]$tarih, [string]$ek) {
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)) { return $null }
    $dir = Join-Path $script:Root 'veri'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if (-not $ek) { $ek = '' }
    return (Join-Path $dir ('gun-' + $d.ToString('yyyyMMdd', $script:CIV) + $ek + '.json'))
}
function Test-TjkDownMark {
    try {
        $f = Join-Path (Join-Path $script:Root 'veri') 'tjk-kapali.txt'
        if (Test-Path $f) { return (((Get-Date) - (Get-Item $f).LastWriteTime).TotalMinutes -lt 8) }
    } catch {}
    return $false
}
function Set-TjkDownMark([bool]$down) {
    try {
        $dir = Join-Path $script:Root 'veri'
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $f = Join-Path $dir 'tjk-kapali.txt'
        if ($down) { [System.IO.File]::WriteAllText($f, (Get-Date).ToString('s')) }
        elseif (Test-Path $f) { Remove-Item $f -Force -ErrorAction SilentlyContinue }
    } catch {}
}
function Get-LatestPayloadCache {
    try {
        $dir = Join-Path $script:Root 'veri'
        $all = @(Get-ChildItem $dir -Filter 'gun-*.json' -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^gun-\d{8}\.json$' })
        # Yalnız yurt dışı (-yd) dosyalar varsa onları yedek olarak verme:
        # kullanıcı iç yarış günü beklerken yurt dışı listesi gösterilmesin.
        $f = @($all | Where-Object { $_.Name -notmatch '-yd\.json$' }) | Sort-Object Name -Descending | Select-Object -First 1
        if ($f) {
            $c = [System.IO.File]::ReadAllText($f.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            if ($c) {
                $c | Add-Member -NotePropertyName Uyari -NotePropertyValue ("İstenen tarih için veri yok (TJK). Son önbellek gösteriliyor: {0}." -f $c.Tarih) -Force
                return $c
            }
        }
    } catch {}
    return $null
}

function Read-PayloadCache([string]$cf, [string]$msg) {
    if (-not $cf) { return $null }
    try {
        if (-not (Test-Path $cf)) { return $null }
        $c = [System.IO.File]::ReadAllText($cf, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($c) {
            if (-not $msg) { $msg = 'TJK şu an yanıt vermiyor; önbellekteki veri gösteriliyor.' }
            $c | Add-Member -NotePropertyName Bilgi -NotePropertyValue $msg -Force
        }
        return $c
    } catch { return $null }
}

# Bayat önbellek sunulurken tazelemeyi ayrik bir HTTP istegiyle arkadan baslatir.
# Kilit dosyasi 4 dk boyunca yeni denemeyi engeller (firtina olmaz). Yalniz canli
# sunucuda calisir ($script:Port Handle-Client tarafindan set edilir).
function Tetikle-ArkaTazeleme([string]$tarih, [string]$ek) {
    try {
        if (-not $script:Port) { return }
        $d = [datetime]::MinValue
        [void][datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)
        if ($d -eq [datetime]::MinValue) { return }
        $dir = Join-Path (Join-Path $script:Root 'veri') 'onbellek'
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $iso8 = $d.ToString('yyyyMMdd', $script:CIV)
        $lock = Join-Path $dir ('tazeleme-' + $iso8 + $ek + '.lock')
        if ((Test-Path $lock) -and (((Get-Date) - (Get-Item $lock).LastWriteTime).TotalMinutes -lt 4)) { return }
        [System.IO.File]::WriteAllText($lock, (Get-Date).ToString('o'))
        $url = "http://127.0.0.1:$script:Port/api/gun?tarih=" + $d.ToString('dd/MM/yyyy', $script:CIV) + "&hizli=1&tazele=1" + $(if ($ek) { '&yabanci=1' } else { '' })
        # Start-Process runspace icinden asabiliyor (28.12 teshisi): WMI Create aninda doner.
        $ic = ('powershell.exe -NoProfile -WindowStyle Hidden -Command "Start-Sleep -Milliseconds 800; try {{ Invoke-WebRequest -UseBasicParsing -TimeoutSec 300 ''{0}'' | Out-Null }} catch {{}}"' -f $url)
        try { [void](Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $ic }) } catch {}
    } catch {}
}

# ===== ebayi.org oran kaynagi (28.12) =====
# TJK HTML program sayfasi ganyan/AGF yayinlamiyor (odds hucreleri hep bos).
# Gunluk-Arastirma'nin guvenilir ucuncu-kaynak ucu ayni oranlari JSON veriyor ve
# TJK 429 kilidinden bagimsiz. Buradan gunluk cekilip at satirlarina islenir.
function Get-EbayiOddsMap([string]$tarih) {
    $inv = $script:CIV
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $inv, 'None', [ref]$d)) { return @{} }
    $iso = $d.ToString('yyyyMMdd', $inv)
    if (-not $script:EbOddsCache) { $script:EbOddsCache = @{} }
    $c0 = $script:EbOddsCache[$iso]
    if ($c0 -and (((Get-Date) - $c0.zaman).TotalMinutes -lt 5)) { return $c0.map }
    $map = @{}
    try {
        $UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124 Safari/537.36'
        $wc = New-Object Net.WebClient
        $wc.Headers.Add('User-Agent', $UA); $wc.Encoding = [Text.Encoding]::UTF8
        $taban = 'https://ebayi.org/s/d/program/' + $iso + '/'
        $yarislar = $null
        try { $yarislar = ($wc.DownloadString($taban + 'yarislar.json') | ConvertFrom-Json) } catch {}
        if (-not $yarislar) {
            $taban = 'https://ebayi.org/s/d/sonuclar/' + $iso + '/'
            try { $yarislar = ($wc.DownloadString($taban + 'yarislar.json') | ConvertFrom-Json) } catch {}
        }
        if ($yarislar) {
            $tr = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
            foreach ($y in @($yarislar)) {
                $yer = (([string]$y.YER) -replace '\s*\(.*$', '').Trim().ToUpper($tr)
                $j = $null
                try { $j = ($wc.DownloadString($taban + 'full/' + [string]$y.KEY + '.json') | ConvertFrom-Json) } catch {}
                if (-not $j -or -not $j.kosular) { continue }
                foreach ($k in @($j.kosular)) {
                    foreach ($h in @($k.atlar)) {
                        if ($null -eq $h) { continue }
                        $key = $yer + '|' + ([string]$k.NO).Trim() + '|' + ([string]$h.NO).Trim()
                        $gny = 0.0; [void][double]::TryParse(([string]$h.GANYAN).Replace(',', '.'), [Globalization.NumberStyles]::Any, $inv, [ref]$gny)
                        $agf = 0.0; [void][double]::TryParse(([string]$h.AGF1).Replace(',', '.'), [Globalization.NumberStyles]::Any, $inv, [ref]$agf)
                        if ($gny -gt 0 -or $agf -gt 0) { $map[$key] = @{ g = $gny; a = $agf } }
                    }
                }
                Start-Sleep -Milliseconds 250
            }
        }
    } catch {}
    $script:EbOddsCache[$iso] = @{ zaman = (Get-Date); map = $map }
    return $map
}
function Merge-EbayiOdds($g, [string]$tarih) {
    $map = Get-EbayiOddsMap $tarih
    if (-not $map -or $map.Count -eq 0) { return $false }
    $tr = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
    $dolgu = 0
    foreach ($c in @($g.Sehirler)) {
        $yer = (([string]$c.Ad) -replace '\s*\(.*$', '').Trim().ToUpper($tr)
        foreach ($r in @($c.Kosular)) {
            $oner = $yer + '|' + ([string]$r.KosuNo).Trim() + '|'
            foreach ($h in @($r.Atlar)) {
                $v = $map[$oner + ([string]$h.Sira).Trim()]
                if ($v) {
                    if ($v.a -gt 0) { $h.AgfPct = [math]::Round([double]$v.a, 2) }
                    if ($v.g -gt 0) { $h.Gny = ([string]$v.g).Replace(',', '.') }
                    $dolgu++
                }
            }
            $i = 0
            foreach ($h in @($r.Atlar | Sort-Object { if ($null -ne $_.AgfPct) { [double]$_.AgfPct } else { -1 } } -Descending)) {
                if ($null -ne $h.AgfPct -and [double]$h.AgfPct -gt 0) { $i++; $h.AgfRank = $i }
            }
        }
    }
    return ($dolgu -gt 0)
}

# ebayi gunluk program onbellegi (gun bazli, 5 dk) + disisa kapali filtre
$script:EbYabanci = 'Fransa|Ingiltere|İngiltere|Birleşik Krallık|Birlesik Krallik|ABD|Almanya|İtalya|Italya|Japonya|Avustralya|Kanada|Arjantin|Brezilya|Dubai|Katar|Suudi|Hong Kong|Singapur|Irlanda|İrlanda|Şili|Sili|Concepcion|Kempton|Wolverhampton|Lyon|Guney Afrika|Afrika|Kenilworth|Fairview|Palermo|Santiago|Philadelphia|Mahoning|Turf|Delta|Gavea|Pornichet|La Baul'
function Get-EbayiGun([string]$tarih) {
    $inv = $script:CIV
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $inv, 'None', [ref]$d)) { return $null }
    $iso = $d.ToString('yyyyMMdd', $inv)
    if (-not $script:EbGunCache) { $script:EbGunCache = @{} }
    $c0 = $script:EbGunCache[$iso]
    if ($c0 -and (((Get-Date) - $c0.zaman).TotalMinutes -lt 5)) { return $c0.data }
    $data = $null
    try {
        $UA = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 Chrome/124 Safari/537.36'
        $wc = New-Object Net.WebClient
        $wc.Headers.Add('User-Agent', $UA); $wc.Encoding = [Text.Encoding]::UTF8
        $taban = 'https://ebayi.org/s/d/program/' + $iso + '/'
        $y = $null
        try { $y = ($wc.DownloadString($taban + 'yarislar.json') | ConvertFrom-Json) } catch {}
        if (-not $y) { $taban = 'https://ebayi.org/s/d/sonuclar/' + $iso + '/'; try { $y = ($wc.DownloadString($taban + 'yarislar.json') | ConvertFrom-Json) } catch {} }
        if ($y) {
            $sehirler = @()
            foreach ($a in @($y)) {
                $yer = ([string]$a.YER).Trim()
                if ($yer -match $script:EbYabanci) { continue }
                # 30.12: Karma = gunun secili kosularinin birlesik bahis programi; ayni kosular
                # Adana/Antalya veya Istanbul/Sanliurfa altinda zaten var -> kopya eklenmez.
                if ($yer -match '^Karma') { continue }
                $f = $null
                try { $f = ($wc.DownloadString($taban + 'full/' + [string]$a.KEY + '.json') | ConvertFrom-Json) } catch {}
                if (-not $f -or -not $f.kosular) { continue }
                $sehirler += [pscustomobject]@{ Ad = $yer; Key = [string]$a.KEY; Kosular = @($f.kosular) }
                Start-Sleep -Milliseconds 250
            }
            $data = @{ iso = $iso; sehirler = $sehirler }
        }
    } catch {}
    $script:EbGunCache[$iso] = @{ zaman = (Get-Date); data = $data }
    return $data
}
function Get-TjkSehirId([string]$ad) {
    # ebayi'den gelen şehre TJK'nın GERÇEK SehirId'sini bul (jokey tablosu ve bağlantılar için).
    # Kaynak: arşivdeki gun-*.json şehir kayıtları (Antalya=10, Karma=17 vb.).
    if (-not $script:TjkSehirIdMap) {
        $m = @{}
        $tr = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
        try {
            $files = @(Get-ChildItem (Join-Path $script:Root 'veri') 'gun-*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 40)
            foreach ($f in $files) {
                try {
                    $j = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
                    foreach ($dd in @($j.Tarihler)) { foreach ($s in @($dd.Sehirler)) {
                        $k = (([string]$s.Ad) -replace '\s*\(.*$', '').Trim().ToUpper($tr)
                        if ($k -and $s.SehirId -and -not $m.ContainsKey($k)) { $m[$k] = [int]$s.SehirId }
                    } }
                } catch {}
                if ($m.Count -ge 30) { break }
            }
        } catch {}
        $script:TjkSehirIdMap = $m
    }
    $tr = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
    $k = (([string]$ad) -replace '\s*\(.*$', '').Trim().ToUpper($tr)
    if ($script:TjkSehirIdMap.ContainsKey($k)) { return $script:TjkSehirIdMap[$k] }
    return $null
}
function New-EbayiSehir($ebSehir) {
    $tr = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
    $sayi = { param($x) $v = 0.0; [void][double]::TryParse(([string]$x).Replace(',', '.'), [Globalization.NumberStyles]::Any, [Globalization.CultureInfo]::InvariantCulture, [ref]$v); $v }
    # Gerçek TJK şehir kimliğini kullan; yoksa negatif sentetik kimlik (çakışmaz).
    $sid = $null
    try { $sid = Get-TjkSehirId $ebSehir.Ad } catch {}
    $idNeg = 0
    if ($sid) { $idNeg = [int]$sid } else { $idNeg = -1 * (([Math]::Abs(([string]$ebSehir.Key).GetHashCode()) % 90000) + 1000) }
    $kosular = @()
    foreach ($k in @($ebSehir.Kosular)) {
        $atlar = @()
        foreach ($h in @($k.atlar)) {
            if ($null -eq $h) { continue }
            if ($h.KOSMAZ -eq $true) { continue }
            $no = $null; if (-not [int]::TryParse(([string]$h.NO).Trim(), [ref]$no)) { continue }
            $ab = (([string]$h.ANNEBABA) -replace '\+', ' ') -split '\s*[–\-]\s*'
            $yn = $null; $yasS = (([string]$h.YAS) -replace '\D.*$', ''); [void][int]::TryParse($yasS, [ref]$yn)
            $atlar += [pscustomobject]@{
                Sira = $no; AtId = [string]$h.KOD; At = ([string]$h.AD).Trim()
                Yas = $(if ($yn) { "$($yn)y" } else { ([string]$h.YAS) }); YasRakam = $yn
                Kilo = (& $sayi $h.KILO); KiloText = ([string]$h.KILO)
                Baba = $(if ($ab.Count -gt 0) { $ab[0].Trim() } else { '' }); Anne = $(if ($ab.Count -gt 1) { $ab[1].Trim() } else { '' }); KisrakBaba = ''
                JokeyId = [string]$h.JOKEYKODU; Jokey = ([string]$h.JOKEYADI).Trim(); JokeyTam = ([string]$h.JOKEYADI).Trim()
                St = ''; HP = (& $sayi $h.HANDIKAP)
                AgfRank = $null; AgfPct = $(if ((& $sayi $h.AGF1) -gt 0) { [math]::Round((& $sayi $h.AGF1), 2) } else { $null })
                Gny = $(if ((& $sayi $h.GANYAN) -gt 0) { (([string]$h.GANYAN).Replace(',', '.')) } else { '' })
                Form = (([string]$h.SON6) -replace '\s', ''); Derece = ''
            }
        }
        if ($atlar.Count -eq 0) { continue }
        $i = 0
        foreach ($h in @($atlar | Sort-Object { if ($null -ne $_.AgfPct) { $_.AgfPct } else { -1 } } -Descending)) {
            if ($null -ne $h.AgfPct -and $h.AgfPct -gt 0) { $i++; $h.AgfRank = $i }
        }
        $no2 = $null; [void][int]::TryParse(([string]$k.NO).Trim(), [ref]$no2)
        $kosular += [pscustomobject]@{
            KosuKodu = ('EBK' + $idNeg + 'K' + ([string]$k.NO).Trim())
            SehirId = $idNeg; Sehir = $ebSehir.Ad; Cinsiyet = ([string]$k.CINSIYET); CinsiyetId = $(if (([string]$k.CINSIYET) -match '(?i)dişi|disi') { '2' } else { '1' })
            KosuNo = $(if ($no2) { $no2 } else { ([string]$k.NO) }); Saat = (([string]$k.SAAT).Trim() -replace ':', '.')
            Tip = ([string]$k.CINSDETAY_TR).Trim(); Grup = ([string]$k.GRUP_TR).Trim()
            Mesafe = $(if ($k.MESAFE) { ([string]$k.MESAFE) } else { '' }); Pist = $(if ($k.PISTADI_TR) { ([string]$k.PISTADI_TR).Trim() } else { ([string]$k.PIST).Trim() })
            Atlar = $atlar
            JokeySira = @(); Yuzey = @(); IkiliGecme = $null; JokeyAt = @(); Idman = @(); Secim = $null; BabaKarnesi = @{}
            Form = ''; Konsensus = $null; Istatistik = $null; Yorum = ''; ProgramYorum = [pscustomobject]@{ Metin = 'Program ebayi beslemesinden tamamlandi; TJK acilinca tam analiz de eklenir.' }; GenisYorum = ''
        }
    }
    # Jokey başarısı: TJK hipodrom jokey tablosundan (Invoke-Tjk önbellekli; 429'da boş kalır,
    # tablo satırı bulunamayan jokey null alanlı satır olarak listelenir).
    $winsMap = @{}
    if ($sid -and $kosular.Count) {
        try { $winsMap = Get-JockeyWinsMap $kosular ([string]$idNeg) ((Get-Date).Year.ToString()) @{} } catch {}
        # Yalniz basari rakamlariyla doldur: tablo alinamadiysa bos birak ki
        # tarayici yarismayi acinca kendi yedek yukleyicisi tekrar denesin.
        if ($winsMap.Count) { foreach ($r in $kosular) { try { $r.JokeySira = @(Rank-FromMap $r.Atlar $winsMap) } catch {} } }
    }
    # Kategori istatistiği (favori kazanma / HP bantları) yerel arşivden; yoksa kuyruğa yaz.
    $stHat = @{}
    foreach ($r in $kosular) {
        $ck = ([string]$r.Tip) + '|' + ([string]$r.Grup)
        if (-not $stHat.ContainsKey($ck)) {
            $st = $null
            try {
                $sf = Get-StatsFile ([string]$r.Tip) ([string]$r.Grup) 50 '-1'
                $st = Get-StatsCache $sf
                if (-not $st) { Add-StatsQueue ([string]$r.Tip) 50 '-1' ([string]$r.Grup) }
            } catch {}
            $stHat[$ck] = $st
        }
        $st = $stHat[$ck]
        if ($st) {
            $r.Istatistik = $st
            try { $r.Yorum = Build-Verdict $r $st $null } catch {}
        }
    }
    $sehirJk = @()
    if ($sid -and $winsMap.Count) { try { $sehirJk = @(City-JockeyRank $kosular $winsMap) } catch {} }
    return [pscustomobject]@{ SehirId = $idNeg; Ad = $ebSehir.Ad; Yabanci = $false; JokeySira = $sehirJk; Kosular = $kosular }
}
function Merge-EbayiCities($p, [string]$tarih) {
    if (-not $p) { return $false }
    $inv = $script:CIV
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $inv, 'None', [ref]$d)) { return $false }
    $gun = Get-EbayiGun $tarih
    if (-not $gun -or -not $gun.sehirler -or $gun.sehirler.Count -eq 0) { return $false }
    $tr = [Globalization.CultureInfo]::GetCultureInfo('tr-TR')
    $norm = { param($s) (([string]$s) -replace '\s*\(.*$', '').Trim().ToUpper($tr) }
    $days = @($p.Tarihler)
    if (-not $days -or -not $days[0]) { return $false }
    $day = $days[0]
    $eksik = @()
    foreach ($eb in @($gun.sehirler)) {
        $pe = & $norm $eb.Ad
        $var = @($day.Sehirler | Where-Object { (& $norm $_.Ad) -eq $pe }).Count -gt 0
        if (-not $var) { $eksik += (New-EbayiSehir $eb) }
    }
    if ($eksik.Count) {
        $day.Sehirler = @(@($day.Sehirler) + $eksik)
        try { $p.Sehirler = @($day.Sehirler) } catch {}
    }
    return ($eksik.Count -gt 0)
}

function Inherit-TamPayload($p, [string]$tarih) {
    # Hizli paket, aynı günün TAM paketinden (veri\gun-YYYYMMDD.json) açıklama alanlarını devralır:
    # İstatistik/JokeySira/Yorum/GenisYorum hizli modda hiç üretilmiyor; tam paket bir kez üretildiğinde
    # artık her hizli sunumda açıklamalar da gelir (TJK'ya ek istek yok, salt dosya okuma).
    if (-not $p) { return $false }
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)) { return $false }
    $f = Join-Path (Join-Path $script:Root 'veri') ('gun-' + $d.ToString('yyyyMMdd', $script:CIV) + '.json')
    if (-not (Test-Path $f)) { return $false }
    $t = $null
    try { $t = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) | ConvertFrom-Json } catch { return $false }
    $idx = @{}
    foreach ($dd in @($t.Tarihler)) { foreach ($s in @($dd.Sehirler)) { foreach ($r in @($s.Kosular)) {
        if ($r.KosuKodu -and -not $idx.ContainsKey([string]$r.KosuKodu)) { $idx[[string]$r.KosuKodu] = $r }
    } } }
    $dolgu = 0
    $us = { param($v) if ($null -eq $v) { return $false }
        if ($v.PSObject -and ($v.PSObject.Properties.Name -contains 'Hata') -and $v.Hata) { return $false }
        return $true }
    foreach ($dd in @($p.Tarihler)) { foreach ($s in @($dd.Sehirler)) { foreach ($r in @($s.Kosular)) {
        if (-not $r.KosuKodu -or -not $idx.ContainsKey([string]$r.KosuKodu)) { continue }
        $eski = $idx[[string]$r.KosuKodu]
        foreach ($fld in 'Istatistik', 'GenisYorum', 'JokeySira', 'Yuzey', 'IkiliGecme', 'JokeyAt', 'Idman', 'Secim', 'BabaKarnesi', 'Konsensus') {
            $cur = $r.$fld
            $bos = ($null -eq $cur) -or (@($cur).Count -eq 0) -or (($cur -is [string]) -and [string]::IsNullOrWhiteSpace($cur)) -or ($fld -eq 'Istatistik' -and -not (& $us $cur))
            if ($bos -and (& $us $eski.$fld)) {
                try { $r.$fld = $eski.$fld; $dolgu++ } catch {}
            }
        }
        if ((-not $r.Yorum -or ([string]$r.Yorum.Baslik) -eq 'İstatistik yok') -and (& $us $eski.Yorum) -and (& $us $eski.Istatistik)) { try { $r.Yorum = $eski.Yorum; $dolgu++ } catch {} }
    } } }
    return ($dolgu -gt 0)
}

function Tazele-Yorum($p) {
    # Koşunun istatistiği yoksa/bozuksa yerel arşivden asıl dosyayı bağlar, sonra yorumu tazeler.
    # (16:23 gibi TJK yoğun saatlerde payload'a 'Veri alınamadı' objesi gömülebiliyordu.)
    if (-not $p) { return }
    foreach ($dd in @($p.Tarihler)) { foreach ($s in @($dd.Sehirler)) { foreach ($r in @($s.Kosular)) {
        $st = $r.Istatistik
        if (-not $st -or $st.Hata) {
            $st2 = $null
            try { $st2 = Get-StatsCache (Get-StatsFile ([string]$r.Tip) ([string]$r.Grup) 50 '-1') } catch {}
            if ($st2) { $st = $st2; try { $r.Istatistik = $st2 } catch {} }
        }
        if ($st -and -not $st.Hata -and ((-not $r.Yorum) -or (([string]$r.Yorum.Baslik) -eq 'İstatistik yok'))) {
            try { $r.Yorum = Build-Verdict $r $st $null } catch {}
        }
    } } }
}

function Save-AltiliSaatleri($p, [string]$tarih) {
    # 30.12: altili bloklarinin ilk/son kosu saatleri -> veri\altili-saatleri.json
    # Test-TjkZiyaret bunu okuyup altilinin ilk ayagina ~40 dk kala TEK net cekim penceresi acar.
    try {
        if (-not $p) { return }
        $d = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)) { return }
        if ($d.Date -ne [DateTime]::UtcNow.AddHours(3).Date) { return }   # yalniz bugun
        $bloklar = @()
        foreach ($day in @($p.Tarihler)) {
            if (-not $day) { continue }
            foreach ($c in @($day.Sehirler)) {
                if (-not $c -or ([string]$c.Ad) -match '^Karma') { continue }
                $ks = @($c.Kosular | Where-Object { $_ })
                if ($ks.Count -lt 6) { continue }
                $starts = @(1)
                if ($ks.Count -ge 8) { $starts += 3 } elseif ($ks.Count -eq 7) { $starts += 2 }
                foreach ($st in $starts) {
                    $arr = @()
                    foreach ($r in $ks) { $no = 0; [void][int]::TryParse([string]$r.KosuNo, [ref]$no); if ($no -ge $st -and $no -lt ($st + 6)) { $arr += $r } }
                    if ($arr.Count -ne 6) { continue }
                    $nums = @($arr | ForEach-Object { $n = 0; [void][int]::TryParse([string]$_.KosuNo, [ref]$n); $n } | Sort-Object)
                    $ok = $true; for ($i = 0; $i -lt 6; $i++) { if ($nums[$i] -ne ($st + $i)) { $ok = $false; break } }
                    if (-not $ok) { continue }
                    $ilkR = $arr | Where-Object { ([string]$_.KosuNo) -eq ([string]$st) } | Select-Object -First 1
                    $sonR = $arr | Where-Object { ([string]$_.KosuNo) -eq ([string]($st + 5)) } | Select-Object -First 1
                    $ilkS = ([string]$ilkR.Saat).Trim().Replace('.', ':')
                    $sonS = ([string]$sonR.Saat).Trim().Replace('.', ':')
                    $bloklar += [pscustomobject]@{ k = ([string]$c.SehirId + '|' + [string]$st); sehir = [string]$c.Ad; ilk = $ilkS; son = $sonS }
                }
            }
        }
        $f = Join-Path (Join-Path $script:Root 'veri') 'altili-saatleri.json'
        $obj = [pscustomobject]@{ tarih = $d.ToString('yyyy-MM-dd', $script:CIV); bloklar = @($bloklar) }
        $tmp = "$f.tmp"
        [IO.File]::WriteAllText($tmp, ($obj | ConvertTo-Json -Depth 5 -Compress), (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $tmp -Destination $f -Force -ErrorAction SilentlyContinue
    } catch {}
}
function Remove-KarmaCity($p) {
    # 30.12: Karma = birlestirilmis bahis programi; ayni kosular baska sehir altinda zaten var.
    # TJK yolu eliyordu ama onbellek/ebayi yollarindan sizabiliyordu -> her yolda burada elenir.
    if (-not $p) { return }
    try {
        foreach ($day in @($p.Tarihler)) {
            if ($day -and $day.Sehirler) { $day.Sehirler = @(@($day.Sehirler) | Where-Object { ([string]$_.Ad) -notmatch '^Karma' }) }
        }
        if ($p.Sehirler) { $p.Sehirler = @(@($p.Sehirler) | Where-Object { ([string]$_.Ad) -notmatch '^Karma' }) }
    } catch {}
}
function Build-Payload([string]$tarih, [bool]$hizli, [bool]$Zorla = $false) {
    $p = Build-PayloadIc $tarih $hizli $Zorla
    if ($p) { try { Merge-EbayiCities $p $tarih | Out-Null } catch {} ; try { Inherit-TamPayload $p $tarih | Out-Null } catch {} ; try { Tazele-Yorum $p } catch {} ; try { Remove-KarmaCity $p } catch {} ; try { Save-AltiliSaatleri $p $tarih } catch {} ; return $p }
    # TJK hic veri vermedi: günü tumuyle ebayi'den kur (yaris gunu ekran bos kalmasin).
    try {
        $gun = Get-EbayiGun $tarih
        if ($gun -and $gun.sehirler.Count) {
            $sehirler = @($gun.sehirler | ForEach-Object { New-EbayiSehir $_ }) | Where-Object { $_ }
            $sehirler = @($sehirler | Where-Object { @($_.Kosular).Count -gt 0 })
            if ($sehirler.Count) {
                $d = [datetime]::MinValue
                [void][datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)
                $day = [pscustomobject]@{ Tarih = $tarih; TarihISO = $d.ToString('yyyy-MM-dd', $script:CIV); Sehirler = $sehirler }
                $np = [pscustomobject]@{
                    __api__ = $false; Uretim = [DateTime]::UtcNow.AddHours(3).ToString('dd.MM.yyyy HH:mm')
                    Donem = (Get-Date).Year.ToString(); Tarihler = @($day); Tarih = $tarih
                    TarihISO = $d.ToString('yyyy-MM-dd', $script:CIV); Hava = ''; Hizli = [bool]$hizli; Sehirler = $sehirler
                }
                try { Tazele-Yorum $np } catch {}
                try { Remove-KarmaCity $np } catch {}
                try { Save-AltiliSaatleri $np $tarih } catch {}
                return $np
            }
        }
    } catch {}
    return $null
}
function Build-PayloadIc([string]$tarih, [bool]$hizli, [bool]$Zorla = $false) {
    $script:Hizli = [bool]$hizli
    # 30.12: Zorla (tazele=1 / Guncele) artik ziyaret tarifesini ATLAMAZ — TJK'yi taciz yok.
    # Pencereyi yalniz Onar dugmesi (/api/tamir) bilincli olarak acar; tarife 40 dk + altili oncesi tek cekim.
    $ek = if ($script:Yabanci) { '-yd' } else { '' }
    $cf = Get-PayloadCacheFile $tarih $ek
    $d = [datetime]::MinValue
    [void][datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)

    # Hizli mod onbellegi ayri klasorde: yayina kopyalanan gun-*.json dosyalarina
    # karismaz, ama her acilista TJK'dan yeniden cekmeyi de onler.
    $cfH = $null
    if ($d -ne [datetime]::MinValue) {
        $hDir = Join-Path (Join-Path $script:Root 'veri') 'onbellek'
        if (-not (Test-Path $hDir)) { New-Item -ItemType Directory -Path $hDir -Force | Out-Null }
        $cfH = Join-Path $hDir ('hizli-' + $d.ToString('yyyyMMdd', $script:CIV) + $ek + '.json')
    }

    # 15 dk taze mi? Dosya zamani tek basina yetmez (depodan gelen dosya "yeni"
    # gorunur); icerikteki Uretim damgasi da taze olmali.
    $tazeMi = {
        param($f)
        if (-not $f -or -not (Test-Path $f)) { return $false }
        $t = (((Get-Date) - (Get-Item $f).LastWriteTime).TotalMinutes -lt 15)
        if ($t) {
            try {
                $ham = [System.IO.File]::ReadAllText($f, [System.Text.Encoding]::UTF8)
                $um = [regex]::Match($ham, '"Uretim"\s*:\s*"(\d{2}\.\d{2}\.\d{4} \d{2}:\d{2})"')
                if ($um.Success) {
                    $ud = [datetime]::MinValue
                    if ([datetime]::TryParseExact($um.Groups[1].Value, 'dd.MM.yyyy HH:mm', $script:CIV, 'None', [ref]$ud)) {
                        $t = (((Get-Date) - $ud).TotalMinutes -lt 15)
                    }
                }
            } catch {}
        }
        return $t
    }

    $okumaDosya = if ($hizli) { $cfH } else { $cf }
    # 29.12: tazele=1 (Onar/Guncelle) taze onbellegi de YOK SAYAR — eksik/sehir
    # yarim uretilmis bir dosya 15 dk boyunca degistirilemiyordu.
    if (-not $Zorla -and $okumaDosya -and (& $tazeMi $okumaDosya)) {
        try {
            $c = Read-PayloadCache $okumaDosya 'Önbellekten gösteriliyor (son 15 dk).'
            if ($c) { return $c }
        } catch {}
    }
    # Gecmis gun: veri artik degismez (sonuclar yayinlandi). 15 dk tazelik
    # kosulu bugun/yarin icin anlamli; gecmiste her istekte TJK'ya gidip
    # 17-60 sn beklemek ve bos donus almak hataydi — onbellekten anindadir.
    if ($d -ne [datetime]::MinValue -and $d.Date -lt (Get-Date).Date) {
        foreach ($gd in @($cf, $cfH)) {
            if ($gd -and (Test-Path $gd)) {
                try {
                    $c = Read-PayloadCache $gd 'Geçmiş gün — kayıtlı sonuçlar.'
                    if ($c) { return $c }
                } catch {}
            }
        }
    }
    # Bayat da olsa kayit varsa kullanicuyu TJK taramasi bekletme (57-100 sn
    # beklemenin "sayfa açılmıyor" şikâyetinin kökü buydu): bayadi ANINDA dön,
    # tazelemeyi ayrik bir istekle arkadan baslat. Yalniz canli sunucuda;
    # tazele=1 (arka tazeleme istegi) ve yayin üreticisi bu kola girmez.
    if (-not $Zorla -and $script:Port -and $d -ne [datetime]::MinValue -and $d.Date -ge (Get-Date).Date) {
        foreach ($bd in @($okumaDosya, $cf)) {
            if ($bd -and (Test-Path $bd)) {
                $c = $null
                try { $c = Read-PayloadCache $bd 'Veri biraz eski — arka planda tazeleniyor; ~1 dk sonra kendiliğinden taze görünür.' } catch {}
                if ($c) {
                    try { $c | Add-Member -NotePropertyName Bayat -NotePropertyValue $true -Force } catch {}
                    Tetikle-ArkaTazeleme $tarih $ek
                    return $c
                }
            }
        }
    }
    # TJK kapali isaretli: agi hic denemeden onbellegi ver (aninda).
    # tazele=1 kullanici bilinctli istek -> isareti yok sayip bir kez dener (29.12).
    if (-not $Zorla -and (Test-TjkDownMark)) {
        $c = Read-PayloadCache $cf
        if ($c) { return $c }
    }
    # Aynı gün için eşzamanlı tam üretim (ısıtma runspace'i + kullanıcı isteği) TJK'yı
    # boğar ve 504 üretir. Adlandırılmış mutex: aynı günün üretimi tek elde çıkar,
    # bekleyen taraf kilidi alınca tazeliği yeniden kontrol eder.
    $mtxAd = 'Local\AtyarisiGun' + (([string]$tarih) -replace '\D', '') + $(if ($ek) { 'YD' } else { 'IC' })
    $mtx = $null; $mtxSahip = $false
    try { $mtx = New-Object System.Threading.Mutex($false, $mtxAd) } catch {}
    if ($mtx) { try { $mtxSahip = $mtx.WaitOne([timespan]::FromMinutes(15)) } catch { $mtxSahip = $false } }
    try {
        # Beklerken başka runspace üretmiş olabilir: tazeliği yeniden kontrol et.
        # (tazele=1'de bu da yok sayılır — 29.12)
        if (-not $Zorla -and $okumaDosya -and (& $tazeMi $okumaDosya)) {
            $c = Read-PayloadCache $okumaDosya 'Önbellekten gösteriliyor (son 15 dk).'
            if ($c) { return $c }
        }
        $g = Build-DayData $tarih $queryOptions $winsCache $histCache $statsCache
        if (-not $g) {
            Set-TjkDownMark $true
            $c = Read-PayloadCache $cf
            if ($c) { return $c }
            return $null
        }
        Set-TjkDownMark $false
        # Oranlar TJK sayfalarinda yok: ebayi.org'dan ayni gunun ganyan+AGF'si islenir (28.12).
        try { Merge-EbayiOdds $g $tarih | Out-Null } catch {}
        $d = [datetime]::MinValue
        try { [void][datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d) } catch {}
        $iso = if ($d -ne [datetime]::MinValue) { $d.ToString('yyyy-MM-dd', $script:CIV) } else { '' }
        $out = [pscustomobject]@{
            __api__  = $false
            Uretim   = [DateTime]::UtcNow.AddHours(3).ToString('dd.MM.yyyy HH:mm')
            Donem    = $Donem
            Tarihler = @($g)
            Tarih    = $g.Tarih
            TarihISO = $iso
            Hava     = $g.Hava
            Hizli    = [bool]$hizli
            Sehirler = $g.Sehirler
        }
        # Gercek veri geldiyse onbellege yaz. Hizli ve tam paket ayri dosyalara
        # gider; hizli paket eksik alanlarla tam onbellegi ezmez. Yazma atomiktir
        # (önce .tmp, sonra üzerine taşı): okuyan taraf yarım dosya göremez.
        $yazDosya = if ($hizli) { $cfH } else { $cf }
        if ($yazDosya -and @($g.Sehirler).Count -gt 0) {
            $govde = (($out | ConvertTo-Json -Depth 16 -Compress) -replace '</', '<\/')
            try {
                $tmp = "$yazDosya.tmp"
                [System.IO.File]::WriteAllText($tmp, $govde, (New-Object System.Text.UTF8Encoding($false)))
                try { Move-Item -LiteralPath $tmp -Destination $yazDosya -Force -ErrorAction Stop }
                catch { try { Remove-Item $tmp -Force -ErrorAction SilentlyContinue } catch {} }
            } catch {}
        }
        return $out
    } finally {
        if ($mtxSahip) { try { $mtx.ReleaseMutex() } catch {} }
        if ($mtx) { try { $mtx.Dispose() } catch {} }
    }
}

function isoFromTRlieu([string]$s) {
    $d = [datetime]::MinValue
    if ([datetime]::TryParseExact($s, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)) { return $d.ToString('yyyy-MM-dd', $script:CIV) }
    return $s
}

function Build-Shell([string]$tarih) {
    $tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
    $shell = [pscustomobject]@{
        __api__  = $true
        Uretim   = [DateTime]::UtcNow.AddHours(3).ToString('dd.MM.yyyy HH:mm')
        Donem    = $Donem
        Tarih    = $tarih
        TarihISO = (isoFromTRlieu $tarih)
        Tarihler = @()
        Sehirler = @()
    }
    return $tpl.Replace('__DATA__', (To-JsonSafe $shell))
}

function Build-Html([string]$tarih, [bool]$hizli) {
    $payload = Build-Payload $tarih $hizli
    if (-not $payload) {
        return "<!doctype html><meta charset='utf-8'><body style='font-family:system-ui;background:#0f1115;color:#e8ecf1;padding:24px'><h2>$tarih — veri alınamadı</h2><p>TJK şu an yanıt vermiyor olabilir. Birkaç dakika sonra tekrar deneyin.</p><a style='color:#4f8cff' href='/'>&larr; Geri</a></body>"
    }
    $tpl = [System.IO.File]::ReadAllText($tplPath, [System.Text.Encoding]::UTF8)
    return $tpl.Replace('__DATA__', (To-JsonSafe $payload))
}

# İstatistik anahtar normalizasyonu — tek otorite. Aynı kurallar yayin-uret.ps1
# içindeki JS shim'e ve yayin-worker.js'a gömüldü; üçü de aynı dosya adını üretmelidir.
#  - Türkçe harfler ASCII'ye çevrilir (İ→I, ı→i, ş→s ...) — PowerShell -replace'in
#    büyük/küçük harf duyarısızlığı yüzünden "İ" eskiden anahtara karışıyordu.
#  - sehir=-1 (Tüm Türkiye) "tr" koduna çevrilir — "-1" ile "1"in kafa karıştırdığı
#    eski düzende aynı dosya adına düşüyorlardı.
function Convert-TrAscii([string]$s) {
    $t = [string]$s
    foreach ($p in @(@('İ','I'), @('ı','i'), @('Ş','S'), @('ş','s'), @('Ğ','G'), @('ğ','g'), @('Ü','U'), @('ü','u'), @('Ö','O'), @('ö','o'), @('Ç','C'), @('ç','c'))) {
        $t = $t.Replace($p[0], $p[1])
    }
    return $t
}
function Normalize-StatsKeyPart([string]$s) {
    return ((Convert-TrAscii $s).ToLowerInvariant() -replace '[^a-z0-9]+', '_')
}
function Get-StatsKey([string]$tip, [string]$grup, [int]$n, [string]$sehir, [string]$mesafe = '', [string]$cins = '') {
    if (-not $sehir) { $sehir = '-1' }
    if ($sehir -notmatch '^-?\d+$') { $sehir = '-1' }
    $sehirKod = if ($sehir -eq '-1') { 'tr' } else { 's' + ($sehir -replace '-','m') }
    $key = (Normalize-StatsKeyPart $tip) + '_' + (Normalize-StatsKeyPart $grup) + '_' + $n + '_' + $sehirKod + '_' + (Normalize-StatsKeyPart $mesafe) + '_' + (Normalize-StatsKeyPart $cins)
    if ($key.Length -gt 120) { $key = $key.Substring(0, 120) }
    return $key
}
function Get-StatsFile([string]$tip, [string]$grup, [int]$n, [string]$sehir, [string]$mesafe = '', [string]$cins = '') {
    $key = Get-StatsKey (([string]$tip) -split '/')[0].Trim() $grup $n $sehir $mesafe $cins
    $f = Join-Path (Join-Path $script:Root 'veri') ('istatistik-' + $key + '.json')
    if (Test-Path $f) { return $f }
    # Geçiş dönemi geriye dönük uyumluluk: eski düzende üretilmiş dosya varsa onu kullan
    # (TTL dolunca yenisi yeni adla üretilir). Eski şema olduğu gibi korunur.
    $eskiKey = (((([string]$tip) -split '/')[0].Trim() + '|' + $grup + '|' + $n + '|' + $sehir + '|' + $mesafe + '|' + $cins) -replace '[^A-Za-z0-9]+', '_')
    if ($eskiKey.Length -gt 120) { $eskiKey = $eskiKey.Substring(0, 120) }
    $eski = Join-Path (Join-Path $script:Root 'veri') ('istatistik-' + $eskiKey + '.json')
    if ($eski -ne $f -and (Test-Path $eski)) { return $eski }
    return $f
}

function Get-StatsCache([string]$file) {
    if (-not (Test-Path $file)) { return $null }
    try {
        $c = ([System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8) | ConvertFrom-Json)
        if ($c -and -not $c.Hata -and ($c.PSObject.Properties.Name -contains 'KadroSayisi') -and [int]$c.KosuSayisi -gt 0) {
            # Kadro atlanarak üretilmiş eski dosyalar (sürpriz/HP boş kalır) geçersiz sayılır.
            $ozel = (([string]$c.MesafeBand) -ne '') -or (([string]$c.CinsiyetId) -ne '' -and ([string]$c.CinsiyetId) -ne '-1')
            if ($ozel -or [int]$c.KadroSayisi -gt 0) { return $c }
        }
    } catch {}
    return $null
}

function Get-StatsTtlHours([string]$grup = '', [string]$mesafe = '', [string]$cins = '') {
    # Temel tür istatistiği (son 50 koşu) günde birkaç kez değişir; 3 gün yeter.
    # Kategori/mesafe/cinsiyet kırılımları çok daha yavaş değişir: 1 hafta.
    if ($grup -or $mesafe -or $cins) { return 168 }
    return 72
}
function Test-StatsFresh([string]$file, [int]$ttlHours = 72) {
    if (-not (Test-Path $file)) { return $false }
    if (-not (Get-StatsCache $file)) { return $false }
    $age = ((Get-Date) - (Get-Item $file).LastWriteTime).TotalHours
    return ($age -lt $ttlHours)
}
# Olumsuz önbellek: TJK yanıt vermeyen isteği her tıklamada yeniden denemek
# yerine bir süre bekletir; böylece sayfa anında "şu saatte tekrar" der.
function Get-StatsFailFile([string]$statsFile) { return ($statsFile + '.hata') }
function Get-StatsFailUntil([string]$statsFile) {
    $f = Get-StatsFailFile $statsFile
    if (-not (Test-Path $f)) { return $null }
    try { return [datetime]::ParseExact(([IO.File]::ReadAllText($f)).Trim(), 's', $script:CIV) } catch { return $null }
}
function Set-StatsFail([string]$statsFile, [int]$minutes = 15) {
    try {
        $f = Get-StatsFailFile $statsFile
        [IO.File]::WriteAllText($f, (Get-Date).AddMinutes($minutes).ToString('s'))
    } catch {}
}
function Clear-StatsFail([string]$statsFile) {
    try { $f = Get-StatsFailFile $statsFile; if (Test-Path $f) { Remove-Item $f -Force -ErrorAction SilentlyContinue } } catch {}
}

# Istek aninda uzun TJK taramasini engellemek icin istenen istatistigi kuyruga yazar.
function Add-StatsQueue([string]$tip, [int]$n, [string]$sehir, [string]$grup = '', [string]$mesafe = '', [string]$cins = '') {
    try {
        $dir = Join-Path $script:Root 'veri'
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if (-not $sehir) { $sehir = '-1' }
        if ($sehir -notmatch '^-?\d+$') { $sehir = '-1' }
        $line = ('{0}|{1}|{2}|{3}|{4}|{5}' -f (([string]$tip) -split '/')[0].Trim(), $n, $sehir, $grup, $mesafe, $cins)
        $q = Join-Path $dir 'kuyruk.txt'
        if (Test-Path $q) { try { if (Select-String -Path $q -SimpleMatch -Pattern $line -Quiet) { return } } catch {} }
        Add-Content -Path $q -Value $line -Encoding utf8
        # Kuyrugu arka planda bosalt (2 dakikada bir en fazla bir kez)
        $lock = Join-Path $dir 'doldur.lock'
        $son = $false
        if (Test-Path $lock) { try { $son = (((Get-Date) - (Get-Item $lock).LastWriteTime).TotalSeconds -lt 120) } catch {} }
        if (-not $son) {
            try { [IO.File]::WriteAllText($lock, (Get-Date).ToString('s')) } catch {}
            # runspace-guvenli spawn (bkz. Tetikle-ArkaTazeleme notu, 28.12)
            $icD = ('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -Adet 6' -f (Join-Path $script:Root 'istatistik-doldur.ps1'))
            try { [void](Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $icD }) } catch {}
        }
    } catch {}
}

function Build-StatsData([string]$tip, [string]$grup, [int]$n, [string]$sehir = '', [string]$mesafe = '', [string]$cins = '', [bool]$hizliField = $false, [string]$hedefTarih = '', [string]$hedefKosu = '') {
    # "Şartlı 4/DHÖW" -> "Şartlı 4" (kutuphane anahtari tek olsun)
    $tip = (([string]$tip) -split '/')[0].Trim()
    # Anahtar: tip + kategori (yaş/ırk) + adet + hipodrom.
    # Kategori anahtara girmezse "Handikap 15" altında 3 yaşlı/4+ karışır.
    if (-not $grup) { $grup = '' }
    if (-not $sehir) { $sehir = '-1' }
    if ($sehir -notmatch '^-?\d+$') { $sehir = '-1' }
    $script:StatsKosu = $n
    # Gecmis bir gun icin hesaplaniyorsa sonuc kutuphaneye yazilmaz; tarihe
    # bagli veri ortak anahtari kirletmesin.
    $hedefGecmis = $false
    if ($hedefTarih) {
        $hd = [datetime]::MinValue
        if (-not [datetime]::TryParseExact($hedefTarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$hd)) { [void][datetime]::TryParse($hedefTarih, $script:CIV, 'None', [ref]$hd) }
        if ($hd -ne [datetime]::MinValue -and $hd.Date -lt (Get-Date).Date) { $hedefGecmis = $true }
    }
    $dir = Join-Path $script:Root 'veri'
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $key = Get-StatsKey $tip $grup $n $sehir $mesafe $cins
    $file = Join-Path $dir ('istatistik-' + $key + '.json')
    $cached = $null
    if (Test-Path $file) { try { $cached = ([System.IO.File]::ReadAllText($file, [System.Text.Encoding]::UTF8) | ConvertFrom-Json) } catch {} }
    $cachedValid = ($cached -and -not $cached.Hata -and ($cached.PSObject.Properties.Name -contains 'KadroSayisi') -and [int]$cached.KosuSayisi -gt 0)
    # 30.12: olumsuz onbellek (.hata) burada da uygulanir; yoksa arka plan iscisi her 3 dk'da
    # ayni isi yeniden deneyip .hata damgasini ileri yaziyor, toplama.log'u sisiriyordu.
    $failU = $null
    try { $failU = Get-StatsFailUntil $file } catch {}
    if ($failU -and $failU -gt (Get-Date)) {
        if ($cachedValid) { $cached | Add-Member -NotePropertyName Bayat -NotePropertyValue $true -Force; return $cached }
        return [pscustomobject]@{ Hata=('TJK yoğun; {0:HH:mm} sonrası yeniden denenecek.' -f $failU); Tip=$tip; Grup=$grup; KosuSayisi=0 }
    }
    # "2 Yaşlı"/"3 Yaşlı" gibi tek yaş kategorilerinde ortalama yaş kategoriden
    # sapıyorsa dosya eski/yanlış üretilmiştir; yalnız o dosya yenilenir.
    if ($cachedValid -and $grup -match '(\d+)\s*Ya[şs]l[ıi]') {
        $gy = [int]$Matches[1]
        $oy = if ($cached.PSObject.Properties.Name -contains 'OrtYas') { $cached.OrtYas } else { $null }
        if ($null -eq $oy -or [math]::Abs([double]$oy - $gy) -gt 0.6) { $cachedValid = $false }
    }
    # Mesafe/cinsiyet süzmesi olmayan bir istatistikte kadro 0 ise dosya eski
    # (kadro atlanarak üretilmiş) demektir; yeniden hesaplanmalı.
    if ($cachedValid -and [string]$mesafe -eq '' -and [string]$cins -eq '' -and [int]$cached.KadroSayisi -eq 0) { $cachedValid = $false }
    $fresh = $false
    if ($cachedValid -and (Test-Path $file)) {
        $age = ((Get-Date) - (Get-Item $file).LastWriteTime).TotalHours
        if ($age -lt (Get-StatsTtlHours $grup $mesafe $cins)) { $fresh = $true }
    }
    if ($fresh -and $cached) { return $cached }
    if (-not $queryOptions) { if ($cachedValid) { return $cached }; return [pscustomobject]@{ Hata='TJK sorgu seçenekleri alınamadı'; Tip=$tip; Grup=$grup; KosuSayisi=0 } }
    # Kadro (tam at listesi) yalnız mesafe/cinsiyet süzmesinde atlanır.
    # Kategori (grup) seçiliyken de kadro gerekir; yoksa favori/sürpriz/HP boş kalır.
    $race = [pscustomobject]@{ Tip=$tip; Grup=$grup; SehirId=-1; Sehir=''; Pist=''; Mesafe=0; MesafeBand=$mesafe; CinsiyetId=$cins; HizliField=[bool]($mesafe -or $cins) }
    try {
        $res = Build-RaceTypeStats $race $queryOptions $sehir $hedefTarih $hedefKosu
        if ($res -and -not $res.Hata -and [int]$res.KosuSayisi -gt 0) {
            if (-not $hedefGecmis) {
                try { [System.IO.File]::WriteAllText($file, ($res | ConvertTo-Json -Depth 12 -Compress), (New-Object System.Text.UTF8Encoding($false))) } catch {}
            }
            Clear-StatsFail $file
        } elseif ($res -and $res.Hata) {
            Set-StatsFail $file 20
        }
        if ($res.Hata -and $cachedValid) { $cached | Add-Member -NotePropertyName Bayat -NotePropertyValue $true -Force; return $cached }
        return $res
    } catch {
        Set-StatsFail $file 20
        if ($cachedValid) { $cached | Add-Member -NotePropertyName Bayat -NotePropertyValue $true -Force; return $cached }
        return [pscustomobject]@{ Hata=$_.Exception.Message; Tip=$tip; Grup=$grup; KosuSayisi=0 }
    }
}

function Build-StatsShell([string]$tip, [string]$grup, [int]$n, [string]$sehir, [string]$sadi) {
    if (-not $sehir) { $sehir = '-1' }
    if ($sehir -notmatch '^-?\d+$') { $sehir = '-1' }
    if (-not $sadi) { $sadi = '' }
    $tipH = [System.Net.WebUtility]::HtmlEncode($tip)
    $grupH = [System.Net.WebUtility]::HtmlEncode($grup)
    $sadiH = [System.Net.WebUtility]::HtmlEncode($sadi)
    $tipJ = ($tip -replace '\\','\\') -replace "'","\'"
    $grupJ = ($grup -replace '\\','\\') -replace "'","\'"
    $sadiJ = ($sadi -replace '\\','\\') -replace "'","\'"
    $h = @'
<!doctype html><html lang="tr"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><title>__TIPH__ istatistigi</title>
<style>
:root{--bg:#0f1115;--card:#171a21;--line:#2a3140;--ink:#e8ecf1;--mut:#98a2b3;--acc:#4f8cff}
*{box-sizing:border-box}body{margin:0;font-family:system-ui,Segoe UI,Arial;background:var(--bg);color:var(--ink);padding:18px}
.wrap{max-width:900px;margin:0 auto}a{color:var(--acc)}h1{font-size:20px;margin:0 0 4px}h3{font-size:13px;color:var(--mut);margin:18px 0 8px;text-transform:uppercase;letter-spacing:.04em}
.kpi{display:flex;flex-wrap:wrap;gap:16px;background:var(--card);border:1px solid var(--line);border-radius:12px;padding:14px}
.kpi div{font-size:13px;color:var(--mut)}.kpi b{display:block;font-size:20px;color:var(--ink)}
.bars{display:flex;flex-direction:column;gap:6px}.bar{display:grid;grid-template-columns:80px 1fr 60px;gap:8px;align-items:center;font-size:13px}
.track{height:10px;background:var(--card);border:1px solid var(--line);border-radius:6px;overflow:hidden}.fill{display:block;height:100%;background:var(--acc)}
.num{text-align:right}.mut{color:var(--mut);font-size:12px}
.sizebtn{display:inline-block;padding:6px 11px;border:1px solid var(--line);border-radius:8px;text-decoration:none;margin:0 6px 10px 0;font-size:12.5px;color:var(--ink)}
.sizebtn.sel{background:var(--acc);color:#fff;border-color:var(--acc)}
.tbl{width:100%;border-collapse:collapse;font-size:12px}.tbl th,.tbl td{padding:6px 7px;border-bottom:1px solid var(--line);text-align:left;white-space:nowrap}.tbl th{color:var(--mut);font-size:11px;text-transform:uppercase}
</style></head><body><div class="wrap">
<p><a href="/">&larr; Uygulamaya dön</a></p>
<h1>__TIPH__ __GRUPH__ — genel istatistik</h1>
<div id="citiesel" style="margin-bottom:6px"></div>
<div id="sizes"></div>
<div id="content"><p class="mut">Yükleniyor… TJK geçmiş sonuçları çekiliyor.</p></div>
</div>
<script>
var P = { tip: '__TIPJ__', grup: '__GRUPJ__', n: __N__, sehir: '__SEHIRJ__', sadi: '__SADIJ__' };
function esc(s){ return String(s==null?'':s).replace(/[&<>"]/g, function(c){ return {'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]; }); }
function citiesel(){
  var e=document.getElementById('citiesel'); if(!e) return;
  var h='<a class="sizebtn'+(P.sehir==='-1'?' sel':'')+'" href="#" onclick="yukle(null,\'-1\');return false">Tüm Türkiye</a>';
  if(P.sadi){ h+='<a class="sizebtn'+(P.sehir!=='-1'?' sel':'')+'" href="#" onclick="yukle(null,\''+P.sehir+'\');return false">'+esc(P.sadi)+'</a>'; }
  e.innerHTML=h;
}
function sizes(cur){ var e=document.getElementById('sizes'), h=''; [20,50,100,200].forEach(function(k){ h+='<a class="sizebtn'+(k===cur?' sel':'')+'" href="#" onclick="yukle('+k+');return false">son '+k+'</a>'; }); e.innerHTML=h; }
var S=null, F={y:'',i:''};
async function yukle(k, sehir){
  if(k) P.n=k;
  if(sehir) P.sehir=sehir;
  citiesel(); sizes(P.n);
  var c=document.getElementById('content');
  c.innerHTML='<p class="mut">Yükleniyor… TJK geçmiş sonuçları çekiliyor (birkaç saniye).</p>';
  try{
    var r=await fetch('/api/istatistik?tip='+encodeURIComponent(P.tip)+'&grup='+encodeURIComponent(P.grup)+'&n='+P.n+'&sehir='+encodeURIComponent(P.sehir));
    if(!r.ok) throw new Error('HTTP '+r.status);
    S=await r.json();
    if(S.Hazirlaniyor){ c.innerHTML='<p class="mut">İstatistik hazırlanıyor… TJK geçmişi taranıyor. Sayfa birkaç dakika içinde kendiliğinden dolacak.</p>'; setTimeout(function(){ yukle(); }, 15000); return; }
    if(S.Hata){ c.innerHTML='<p class="mut">'+esc(S.Hata)+'</p><p class="mut">TJK yoğun olabilir. <a href="#" onclick="yukle();return false">Tekrar dene</a></p>'; return; }
    var h='';
    h+='<div id="filters" style="margin:2px 0 12px"></div>';
    h+='<div class="kpi" id="kpis"></div><p class="mut" id="kadro"></p>';
    h+='<h3>Kazananların HP dağılımı (yüksekten düşüğe)</h3><div class="bars" id="bands"></div><p class="mut" id="sknote"></p>';
    h+='<h3 id="thead">Kazananlar</h3>';
    h+='<div style="overflow:auto"><table class="tbl"><thead><tr><th>Tarih</th><th>Şehir</th><th>Pist</th><th>Irk</th><th>Kazanan</th><th>Yaş</th><th>Kilo</th><th>AGF</th><th>AGF sıra</th><th>HP</th><th>HP sıra</th><th>Favori</th><th>Alan</th></tr></thead><tbody id="tbody"></tbody></table></div>';
    c.innerHTML=h;
    F={y:'',i:''}; render();
  }catch(e){ c.innerHTML='<p class="mut">Veri alınamadı ('+esc(e.message)+'). <a href="#" onclick="yukle('+k+');return false">Tekrar dene</a></p>'; }
}
function num(x){ if(typeof x==='number') return x; var v=parseFloat(String(x==null?'':x).replace(',','.')); return isNaN(v)?null:v; }
function pct(a,b){ return b?Math.round(1000*a/b)/10:null; }
function avg(arr){ var v=arr.filter(function(x){return x!=null;}); if(!v.length) return null; var t=0; v.forEach(function(x){t+=x;}); return Math.round(10*t/v.length)/10; }
function rowsFilt(){ var A=(S&&S.Kosular)||[]; return A.filter(function(r){
  var p=String(r.Pist||'').toLowerCase();
  if(F.y==='kum' && p.indexOf('kum')<0) return false;
  if(F.y==='cim' && !(p.indexOf('çim')>=0 || p.indexOf('cim')>=0)) return false;
  if(F.y==='sentetik' && p.indexOf('sentetik')<0) return false;
  if(F.i && String(r.Irk||'')!==F.i) return false;
  return true;
}); }
function fbtn(kind,val,label){ var sel=(F[kind]===val); return '<a class="sizebtn'+(sel?' sel':'')+'" href="#" onclick="setF(\''+kind+'\',\''+val+'\');return false">'+label+'</a>'; }
function setF(kind,val){ F[kind]=val; render(); }
function render(){
  var rows=rowsFilt();
  document.getElementById('filters').innerHTML=
    fbtn('y','','Tümü')+fbtn('y','kum','Kum')+fbtn('y','cim','Çim')+fbtn('y','sentetik','Sentetik')+' &nbsp;|&nbsp; '+
    fbtn('i','','Hepsi')+fbtn('i','Arap','Arap')+fbtn('i','İngiliz','İngiliz');
  var n=rows.length;
  var fav=rows.filter(function(r){return !!r.Favori;}).length;
  var yuk=rows.filter(function(r){return !!r.EnYuksekHP;}).length;
  var dus=rows.filter(function(r){return !!r.EnDusukHP;}).length;
  var kilos=rows.map(function(r){return num(r.Kilo);}).filter(function(x){return x!=null;});
  var yaslar=rows.map(function(r){ var m=String(r.Yas||'').match(/(\d{1,2})/); return m?parseInt(m[1],10):null; }).filter(function(x){return x!=null;});
  document.getElementById('kpis').innerHTML=
    '<div>Koşu sayısı <b>'+n+'</b></div>'
    +'<div>Favori kazanma <b>'+(n?('%'+pct(fav,n)):'—')+'</b></div>'
    +'<div>Sürpriz <b>'+(n?('%'+pct(n-fav,n)):'—')+'</b></div>'
    +'<div>En yüksek HP kazandı <b>'+(n?('%'+pct(yuk,n)):'—')+'</b></div>'
    +'<div>En düşük HP kazandı <b>'+(n?('%'+pct(dus,n)):'—')+'</b></div>'
    +'<div>Ort. sıklet <b>'+(kilos.length?(avg(kilos)+' kg'):'—')+'</b></div>'
    +'<div>Ort. yaş <b>'+(yaslar.length?avg(yaslar):'—')+'</b></div>';
  document.getElementById('kadro').textContent='Tam kadro verisi: '+(S.KadroSayisi||0)+'/'+(S.KosuSayisi||0)+' koşu · seçili kırılımda '+n+' koşu';
  var hps=rows.map(function(r){return num(r.HP);}).filter(function(x){return x!=null;});
  var hb='';
  if(hps.length){ var mn=Math.min.apply(null,hps), mx=Math.max.apply(null,hps); var step=Math.max(5,Math.ceil((mx-mn)/6)); var b=Math.floor(mn/step)*step;
    while(b<=mx){ var lo=b, hi=b+step-1; var cnt=hps.filter(function(v){return v>=lo&&v<=hi;}).length; var oran=Math.round(1000*cnt/hps.length)/10;
      hb+='<div class="bar"><span>'+lo+'-'+hi+'</span><span class="track"><span class="fill" style="width:'+Math.round(oran)+'%"></span></span><span class="num">%'+oran+'</span></div>'; b+=step; } }
  else { hb='<p class="mut">Bu kırılımda HP verisi yok.</p>'; }
  document.getElementById('bands').innerHTML=hb;
  document.getElementById('sknote').textContent=kilos.length?('Kazanan sıklet aralığı: '+Math.min.apply(null,kilos)+'-'+Math.max.apply(null,kilos)+' kg'):'';
  document.getElementById('thead').textContent='Kazananlar ('+n+' koşu)';
  var tb=rows.map(function(r){ return '<tr><td>'+esc(r.Tarih)+'</td><td>'+esc(r.Sehir)+'</td><td>'+esc(r.Pist)+'</td><td>'+esc(r.Irk)+'</td><td>'+esc(r.At)+'</td><td>'+esc(r.Yas)+'</td><td>'+esc(r.Kilo)+'</td><td>'+(r.Agf!=null?('%'+r.Agf):'—')+'</td><td>'+(r.AgfRank!=null?r.AgfRank:'—')+'</td><td>'+esc(r.HP)+'</td><td>'+(r.HpSira!=null?r.HpSira:'—')+'</td><td>'+(r.Favori?'✔':'')+'</td><td>'+esc(r.Alan)+'</td></tr>'; });
  document.getElementById('tbody').innerHTML=tb.join('')||'<tr><td colspan="13" class="mut">Bu kırılımda koşu yok.</td></tr>';
}
yukle(P.n);
</script></body></html>
'@
    return $h.Replace('__TIPH__', $tipH).Replace('__GRUPH__', $grupH).Replace('__TIPJ__', $tipJ).Replace('__GRUPJ__', $grupJ).Replace('__N__', [string]$n).Replace('__SEHIRJ__', $sehir).Replace('__SADIJ__', $sadiJ)
}

function Build-RaceAnalysis([string]$tarih, [string]$kosu, [string]$sehirId, [string]$ad, [switch]$AllowStatsBuild) {
    $esc = [uri]::EscapeDataString($tarih)
    $sid = 0; [void][int]::TryParse($sehirId, [ref]$sid)
    $progUrl = "$script:Base/TR/YarisSever/Info/Page/GunlukYarisProgrami?QueryParameter_Tarih=$esc"
    $prog = Invoke-Tjk $progUrl -TimeoutSec 10
    if (-not $prog) { return $null }
    $cities = Get-Cities $prog
    $city = @($cities | Where-Object { [int]$_.SehirId -eq $sid }) | Select-Object -First 1
    if (-not $city) { return $null }
    $cityUrl = $city.Url -replace '[&?]Era=[^&]*', ''
    $html = Invoke-Tjk $cityUrl -TimeoutSec 15
    if (-not $html) { return $null }
    $races = Get-Races $html $sid $city.Ad
    $race = @($races | Where-Object { $_.KosuKodu -eq $kosu }) | Select-Object -First 1
    if (-not $race) { return $null }
    if ($null -eq $winsCache) { $winsCache = @{} }
    if ($null -eq $histCache) { $histCache = @{} }
    $winsMap = Get-JockeyWinsMap @($race) $sid $Donem $winsCache
    $jr = Rank-FromMap $race.Atlar $winsMap
    $surf = Build-Surfaces $race $histCache
    $h2h = Build-HeadToHead $race $histCache
    $combo = Build-JockeyHorseCombo $race $histCache
    $idman = Build-Workouts $race
    $dist = Build-Distance $race $histCache
    $sireHints = @{}
    try { $sireHints = Build-SireHints $race $histCache (Get-SireStore) } catch {}
    $form = Build-FormScore $race
    $cons = Build-Consensus $race $surf $h2h $jr $form
    $stats = $null
    if ($queryOptions) {
        # Kosu paneli icin istatistik YALNIZCA onbellekten okunur. Yoksa burada
        # yillarca geriye TJK taramasi yapmak tek kosu acilisini dakikalarca
        # bekletiyordu; eksikse kuyruga atilir, arka planda hazirlanir.
        $sf = Get-StatsFile ([string]$race.Tip) ([string]$race.Grup) 50 '-1'
        if ($AllowStatsBuild) {
            # Yayin uretimi: dosya varsa oldugu gibi kullan (kadro 0 dahil);
            # yoksa hesapla. Boylece her kosu icin yillara geri TJK taramasi
            # yapilip Actions dakikalarca beklemez.
            if (Test-Path $sf) {
                try { $stats = [System.IO.File]::ReadAllText($sf, [System.Text.Encoding]::UTF8) | ConvertFrom-Json } catch { $stats = $null }
            }
            if (-not $stats) { $stats = Build-StatsData ([string]$race.Tip) ([string]$race.Grup) 50 '' '' '' $false $tarih ([string]$kosu) }
        } else {
            $stats = Get-StatsCache $sf
            if (-not $stats) { Add-StatsQueue ([string]$race.Tip) 50 '-1' ([string]$race.Grup) '' '' }
        }
    }
    $yorum = Build-Verdict $race $stats $cons
    $secim = Build-Selection $race $surf $dist $idman $stats $form $jr $combo $h2h $tarih
    $genis = Build-ExtendedVerdict $race $form $jr $surf $combo
    return [pscustomobject]@{
        KosuKodu  = $kosu
        JokeySira = $jr; Yuzey = $surf; IkiliGecme = $h2h; JokeyAt = $combo; Idman = $idman; Secim = $secim; BabaKarnesi = $sireHints
        Form      = $form; Konsensus = $cons; Istatistik = $stats; Yorum = $yorum; GenisYorum = $genis
    }
}

# ===== Model performansı (geriye dönük test) =====
# veri\gun-*.json dosyalarındaki Konsensüs + AGF + sonuç/ganyan verisinden modelin
# geçmiş isabetini, piyasa (AGF favorisi) ile karşılaştırmasını ve birim bahis
# getirisini hesaplar. Sonuç 30 dakika veri\performans.json önbelleğinde tutulur.
function Build-Performance {
    $dir = Join-Path $script:Root 'veri'
    $outFile = Join-Path $dir 'performans.json'
    if (Test-Path $outFile) {
        try {
            if (((Get-Date) - (Get-Item $outFile).LastWriteTime).TotalMinutes -lt 30) {
                return (([IO.File]::ReadAllText($outFile, [Text.Encoding]::UTF8)) | ConvertFrom-Json)
            }
        } catch {}
    }
    $files = @(Get-ChildItem $dir -Filter 'gun-*.json' -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '^gun-\d{8}\.json$' } | Sort-Object Name)
    $tKosu = 0; $tM = 0; $tM2 = 0; $tP = 0; $tS = 0; $tSKosu = 0; $tUyum = 0
    $tMr = 0.0; $nMg = 0; $tPr = 0.0; $nPg = 0
    $gunOut = @()
    foreach ($f in $files) {
        try { $g = ([IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)) | ConvertFrom-Json } catch { continue }
        $gKosu = 0; $gM = 0; $gM2 = 0; $gP = 0; $gS = 0; $gSKosu = 0; $gUyum = 0
        foreach ($c in @($g.Sehirler)) {
            foreach ($r in @($c.Kosular)) {
                $atl = @($r.Atlar)
                if (-not $atl.Count) { continue }
                $kaz = @($atl | Where-Object { $_.Sonuc -ne $null -and ([string]$_.Sonuc).Trim() -eq '1' })
                $biten = @($atl | Where-Object { $_.Sonuc -ne $null -and ([string]$_.Sonuc) -match '^\d+$' })
                # Sonucu tam yayınlanmış koşular: en az 3 biten at ve kazanan belli.
                if (-not $kaz.Count -or $biten.Count -lt 3) { continue }
                $kon = @($r.Konsensus)
                if (-not $kon.Count) { continue }
                $win = $kaz[0]
                $model1 = [string]$kon[0].At
                $model2 = if ($kon.Count -gt 1) { [string]$kon[1].At } else { '' }
                $gny = 0.0
                try { $gny = [double]((([string]$win.Gny).Trim() -replace '\s', '') -replace ',', '.') } catch { $gny = 0.0 }
                if ($gny -le 1) { $gny = 0.0 }
                $agfAt = @($atl | Where-Object { ([string]$_.AgfRank) -eq '1' })
                $agf1 = if ($agfAt.Count) { [string]$agfAt[0].At } else { '' }
                $secim1 = ''
                try {
                    $on = @($r.Secim.Onculer)
                    if ($r.Secim -and $on.Count) { $secim1 = [string]$on[0].At }
                } catch {}
                $gKosu++
                $mHit = ([string]$win.At -eq $model1)
                if ($mHit) { $gM++ }
                if ($mHit -or ([string]$win.At -eq $model2)) { $gM2++ }
                if ($agf1 -ne '' -and [string]$win.At -eq $agf1) { $gP++ }
                if ($secim1) { $gSKosu++; if ([string]$win.At -eq $secim1) { $gS++ } }
                if ($model1 -and $agf1) { if ($model1 -eq $agf1) { $gUyum++ } }
                # Birim bahis getirisi (yalnız ganyanı bilinen koşularda)
                if ($gny -gt 0) {
                    $nMg++
                    if ($mHit) { $tMr += ($gny - 1.0) } else { $tMr -= 1.0 }
                    if ($agf1) { $nPg++; if ($agf1 -eq [string]$win.At) { $tPr += ($gny - 1.0) } else { $tPr -= 1.0 } }
                }
            }
        }
        if ($gKosu -gt 0) {
            $tKosu += $gKosu; $tM += $gM; $tM2 += $gM2; $tP += $gP; $tS += $gS; $tSKosu += $gSKosu; $tUyum += $gUyum
            $gunOut += [pscustomobject]@{
                Tarih = [string]$g.Tarih; Kosu = $gKosu; ModelIsabet = $gM; Ilk2 = $gM2
                PiyasaIsabet = $gP; SecimIsabet = $gS; SecimKosu = $gSKosu; Uyum = $gUyum
            }
        }
    }
    $pct = { param($a, $b) if ($b -gt 0) { [math]::Round(100.0 * $a / $b, 1) } else { $null } }
    $out = [pscustomobject]@{
        SonGuncelleme = [DateTime]::UtcNow.AddHours(3).ToString('dd.MM.yyyy HH:mm')
        GunSayisi     = $files.Count
        KosuSayisi    = $tKosu
        SecimKosuSayisi = $tSKosu
        ModelIsabet   = & $pct $tM $tKosu
        ModelIlk2     = & $pct $tM2 $tKosu
        PiyasaIsabet  = & $pct $tP $tKosu
        SecimIsabet   = & $pct $tS $tSKosu
        Uyum          = & $pct $tUyum $tKosu
        ModelGanyanKosu = $nMg
        ModelGetiri   = & $pct $tMr $nMg
        PiyasaGetiri  = & $pct $tPr $nPg
        Gunler        = $gunOut
    }
    try { [IO.File]::WriteAllText($outFile, (To-JsonSafe $out), (New-Object Text.UTF8Encoding($false))) } catch {}
    return $out
}

function Send-File($stream, [string]$path, [string]$ctype, [int]$maxAge = 86400) {
    if (-not (Test-Path $path)) { Send-Response $stream 404 'text/plain' 'bulunamadi'; return }
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $cc = if ($maxAge -le 0) { 'no-cache' } else { "public, max-age=$maxAge" }
    $header = "HTTP/1.1 200 OK`r`nContent-Type: $ctype`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`nCache-Control: $cc`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
    $stream.Write($hb, 0, $hb.Length)
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()
}

function Send-Response($stream, [int]$code, [string]$ctype, [string]$body) {
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($body)
    $status = if ($code -eq 200) { 'OK' } elseif ($code -eq 204) { 'No Content' } elseif ($code -eq 404) { 'Not Found' } elseif ($code -eq 503) { 'Service Unavailable' } elseif ($code -eq 500) { 'Server Error' } else { 'OK' }
    $header = "HTTP/1.1 $code $status`r`nContent-Type: $ctype; charset=utf-8`r`nContent-Length: $($bytes.Length)`r`nConnection: close`r`nCache-Control: no-store`r`n`r`n"
    $hb = [System.Text.Encoding]::ASCII.GetBytes($header)
    $stream.Write($hb, 0, $hb.Length)
    if ($bytes.Length -gt 0) { $stream.Write($bytes, 0, $bytes.Length) }
    $stream.Flush()
}

function Handle-Client($client, $config) {
    $stream = $null
    try {
        $script:queryOptions = $config.QueryOptions
        $script:Donem = $config.Donem
        $script:StatsYil = $config.StatsYil
        $script:StatsKosu = $config.StatsKosu
        $script:Sehir = $config.Sehir
        $script:VarsayilanTarih = $config.VarsayilanTarih
        $script:tplPath = $config.TplPath
        $script:winsCache = @{}; $script:histCache = @{}; $script:statsCache = @{}
        $script:Hizli = $false; $script:MaxRace = 0; $script:UseCacheOnly = $false
        $script:Yabanci = $false
        # Bayat-sun + arkadan-tazele kolu yalniz canli sunucuda aktif olsun diye
        # portu not al (yayin ureticisi / isitma runspace'i bu kola girmez).
        try { $script:Port = [int]$client.Client.LocalEndPoint.Port } catch { $script:Port = $null }
        if (-not $script:Port) { try { $script:Port = [int]$client.Client.LocalPort } catch {} }
        if (-not $script:Port) {
            # Son cares: dinleyen atyarisi portunu bul (8770-8790)
            try {
                $lc = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
                      Where-Object { $_.LocalPort -ge 8770 -and $_.LocalPort -le 8790 } | Select-Object -First 1
                if ($lc) { $script:Port = [int]$lc.LocalPort }
            } catch {}
        }

        $stream = $client.GetStream()
        # Yarım kalan bağlantı runspace'i sonsuz bloklamasın (slowloris koruması).
        try { $client.ReceiveTimeout = 30000 } catch {}
        $reader = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::ASCII)
        $requestLine = $reader.ReadLine()
        if (-not $requestLine) { return }
        while ($true) { $ln = $reader.ReadLine(); if ($null -eq $ln -or $ln -eq '') { break } }

        $parts = $requestLine.Split(' ')
        $target = if ($parts.Count -ge 2) { $parts[1] } else { '/' }
        $path = $target; $qs = ''
        $qi = $target.IndexOf('?')
        if ($qi -ge 0) { $path = $target.Substring(0, $qi); $qs = $target.Substring($qi + 1) }

        $params = @{}
        if ($qs) {
            foreach ($kv in $qs.Split('&')) {
                if (-not $kv) { continue }
                $p = $kv.Split('=', 2)
                $k = [uri]::UnescapeDataString($p[0])
                $v = if ($p.Count -gt 1) { [uri]::UnescapeDataString($p[1]) } else { '' }
                $params[$k] = $v
            }
        }

        if ($path -eq '/favicon.ico') {
            Send-Response $stream 204 'text/plain' ''
        } elseif ($path -eq '/saglik') {
            Send-Response $stream 200 'text/plain' 'ok'
        } elseif ($path -eq '/manifest.webmanifest') {
            Send-File $stream (Join-Path $script:Root 'manifest.webmanifest') 'application/manifest+json' 0
        } elseif ($path -eq '/sw.js') {
            Send-File $stream (Join-Path $script:Root 'sw.js') 'application/javascript' 0
        } elseif ($path -eq '/soy-kanun.js') {
            Send-File $stream (Join-Path $script:Root 'soy-kanun.js') 'application/javascript' 0
        } elseif ($path -eq '/logo.png') {
            Send-File $stream (Join-Path $script:Root 'logo.png') 'image/png' 3600
        } elseif ($path -eq '/logo.webp') {
            Send-File $stream (Join-Path $script:Root 'logo.webp') 'image/webp' 3600
        } elseif ($path -eq '/logo-kucuk.webp') {
            Send-File $stream (Join-Path $script:Root 'logo-kucuk.webp') 'image/webp' 3600
        } elseif ($path -match '^/icons/icon-\d+\.png$') {
            Send-File $stream (Join-Path (Join-Path $script:Root 'icons') (Split-Path $path -Leaf)) 'image/png'
        } elseif ($path -eq '/' -or $path -eq '/index.html') {
            $tarih = if ($params['tarih']) { Resolve-Tarih $params['tarih'] } elseif ($VarsayilanTarih) { Resolve-Tarih $VarsayilanTarih } else { Resolve-Tarih '' }
            Send-Response $stream 200 'text/html' (Build-Shell $tarih)
        } elseif ($path -eq '/api/gun') {
            $tarih = Resolve-Tarih $params['tarih']
            $hizli = ($params['hizli'] -eq '1')
            $script:Yabanci = ($params['yabanci'] -eq '1')
            $payload = Build-Payload $tarih $hizli ($params['tazele'] -eq '1')
            if ($payload -and ($params['tazele'] -eq '1')) {
                # 30.12: taze veri uretildi -> GitHub yayinini tetikle (fire-and-forget; YAYIN-TETIK
                # 10 dk'da en fazla bir kez gonderir). Actions cron'u fiilen 7-8 saatte bir dustugu icin
                # site guncellemesi buna bagli. Runspace-guvenli: WMI Create, Start-Process degil.
                try {
                    $yt = Join-Path $script:Root 'YAYIN-TETIK.ps1'
                    if (Test-Path $yt) {
                        $icY = ('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}"' -f $yt)
                        [void](Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $icY })
                    }
                } catch {}
            }
            if (-not $payload) {
                $d = [datetime]::MinValue
                $isToday = $false
                if ([datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$d)) { $isToday = ($d.Date -eq (Get-Date).Date) }
                if ($isToday) {
                    $y = (Get-Date).AddDays(-1).ToString('dd/MM/yyyy', $script:CIV)
                    $alt = Build-Payload $y $hizli
                    if ($alt) { $alt | Add-Member -NotePropertyName Uyari -NotePropertyValue ("Bugünün verisi alınamadı (TJK). Dün ($y) gösteriliyor.") -Force; $payload = $alt }
                }
            }
            if (-not $payload) { $payload = Get-LatestPayloadCache }
            if (-not $payload) { Send-Response $stream 503 'application/json' '{"error":"veri alinamadi"}' }
            else { Send-Response $stream 200 'application/json' (To-JsonSafe $payload) }
        } elseif ($path -eq '/api/tamir') {
            # SAYFA USTU TAMIR DUGMESI: bayat engelleri temizle + bugun/yarin icin
            # ayrik gizli sureclerle nazik tazeleme tetikle (ayni mutex/soğuma korunur).
            $tLog = { param($m) try { [IO.File]::AppendAllText((Join-Path $script:Root 'veri\tamir-debug.log'), ((Get-Date).ToString('s') + ' ' + $m + "`n")) } catch {} }
            & $tLog 'DAL: giris'
            try { Set-TjkZiyaret $true } catch {}   # Onar: kullanici bilincli istegi -> tek ziyaret penceresi acilir
            $rapor = @()
            try {
                $vk = Join-Path $script:Root 'veri'
                $kp = Join-Path $vk 'tjk-kapali.txt'
                if (Test-Path $kp) { Remove-Item $kp -Force -ErrorAction SilentlyContinue; $rapor += 'tjk-kapali silindi' }
                foreach ($lk in @(Get-ChildItem (Join-Path $vk 'onbellek') -Filter '*.lock' -File -ErrorAction SilentlyContinue)) {
                    try { if (((Get-Date) - $lk.LastWriteTime).TotalMinutes -gt 4) { Remove-Item $lk.FullName -Force -ErrorAction SilentlyContinue; $rapor += 'kilit temizlendi' } } catch {}
                }
                $htAd = 0
                foreach ($ht in @(Get-ChildItem $vk -Filter '*.hata' -File -ErrorAction SilentlyContinue)) {
                    try { Remove-Item $ht.FullName -Force -ErrorAction SilentlyContinue; $htAd++ } catch {}
                }
                if ($htAd) { $rapor += ("{0} hata isareti silindi" -f $htAd) }
                $pNow = $script:Port
                $tBugun = (Get-Date).ToString('dd/MM/yyyy', $script:CIV)
                $tYarin = (Get-Date).AddDays(1).ToString('dd/MM/yyyy', $script:CIV)
                $uB = 'http://127.0.0.1:' + $pNow + '/api/gun?tarih=' + [uri]::EscapeDataString($tBugun) + '&hizli=1&tazele=1'
                $uY = 'http://127.0.0.1:' + $pNow + '/api/gun?tarih=' + [uri]::EscapeDataString($tYarin) + '&hizli=1&tazele=1'
                # TEK ayrik surec: Start-Process runspace icinden asiliyordu (28.12);
                # WMI Create dogru-durumlu ve aninda doner.
                $ic = ('powershell.exe -NoProfile -WindowStyle Hidden -Command "try {{ Invoke-WebRequest -UseBasicParsing -TimeoutSec 600 ''{0}'' | Out-Null }} catch {{}}; Start-Sleep -Seconds 3; try {{ Invoke-WebRequest -UseBasicParsing -TimeoutSec 600 ''{1}'' | Out-Null }} catch {{}}"' -f $uB, $uY)
                try { [void](Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $ic }) } catch { & $tLog ('WMI hata: ' + $_.Exception.Message) }
                & $tLog 'DAL: tazeleyici dogdu'
                $rapor += 'bugun+yarin tazeleniyor'
            } catch { $rapor += ('hata: ' + $_.Exception.Message) }
            & $tLog ('DAL: gonderiliyor rapor=' + ($rapor -join '|'))
            Send-Response $stream 200 'application/json' (([pscustomobject]@{ ok = $true; rapor = $rapor } | ConvertTo-Json -Compress))
            & $tLog 'DAL: gonderildi'
        } elseif ($path -eq '/api/analiz') {
            $tarih = Resolve-Tarih $params['tarih']
            # Kosu ayrintisi diskte onbelleklenir: gecmis kosular sabittir (7 gun),
            # bugunun kosusu 10 dk. Boylece ayni kosuya tekrar tiklamak beklemez.
            $akey = $tarih + '|' + $params['kosu'] + '|' + $params['sehir'] + '|' + $params['ad']
            $adir = Join-Path $script:Root 'cache'
            if (-not (Test-Path $adir)) { try { New-Item -ItemType Directory -Path $adir -Force | Out-Null } catch {} }
            $acf = Join-Path $adir ('analiz-' + (Sha1 $akey) + '.json')
            $attl = 168.0
            $ad = [datetime]::MinValue
            try { if ([datetime]::TryParseExact($tarih, 'dd/MM/yyyy', $script:CIV, 'None', [ref]$ad)) { if ($ad.Date -ge (Get-Date).Date) { $attl = 0.17 } } } catch {}
            $afresh = $false
            if (Test-Path $acf) { try { $afresh = (((Get-Date) - (Get-Item $acf).LastWriteTime).TotalHours -lt $attl) } catch {} }
            if ($afresh) {
                Send-Response $stream 200 'application/json' ([System.IO.File]::ReadAllText($acf, [System.Text.Encoding]::UTF8))
            } else {
                $res = Build-RaceAnalysis $tarih $params['kosu'] $params['sehir'] $params['ad']
                if ($res) {
                    $body = To-JsonSafe $res
                    try { [System.IO.File]::WriteAllText($acf, $body, (New-Object System.Text.UTF8Encoding($false))) } catch {}
                    Send-Response $stream 200 'application/json' $body
                } else { Send-Response $stream 404 'application/json' '{"error":"analiz yok"}' }
            }
        } elseif ($path -eq '/istatistik') {
            $tip = $params['tip']; $grup = $params['grup']; $n = 100
            if ($params['n']) { [void][int]::TryParse($params['n'], [ref]$n) }
            # sehir doğrulanmadan JS içine gömülüyordu (XSS): yalnız sayı kabul et.
            $sehirP = [string]$params['sehir']
            if ($sehirP -notmatch '^-?\d+$') { $sehirP = '-1' }
            Send-Response $stream 200 'text/html' (Build-StatsShell $tip $grup $n $sehirP $params['sadi'])
        } elseif ($path -eq '/api/jokeyler') {
            $sid = [string]$params['sehir']
            if ($sid -notmatch '^-?\d+$') { $sid = '-1' }   # çöp değer TJK URL'ine girmesin
            $yil = if ($params['yil']) { $params['yil'] } else { $Donem }
            if ($yil -eq '-1' -or $yil -notmatch '^\d{4}$') { $yil = $Donem }
            # 12 aylik pencere: eski yil dosyalari birikmesin (400 gunden eski jokey onbellegi silinir)
            try {
                $cd = Join-Path $script:Root 'cache'
                if (Test-Path $cd) {
                    Get-ChildItem $cd -Filter 'jokey-*' -File -ErrorAction SilentlyContinue |
                        Where-Object { ((Get-Date) - $_.LastWriteTime).TotalDays -gt 400 } |
                        Remove-Item -Force -ErrorAction SilentlyContinue
                }
            } catch {}
            $tab = @(Get-JockeyTable $sid $yil)
            $kullanilan = $yil
            if (-not $tab.Count -and $yil -ne '-1') { $tab = @(Get-JockeyTable $sid '-1'); $kullanilan = '-1' }
            # TJK canliya ulasilamazsa diskteki 12 saatlik matris onbellegini kullan.
            if (-not $tab.Count) {
                foreach ($cy in @($yil, '-1', $Donem)) {
                    $vf = Join-Path (Join-Path $script:Root 'veri') ("jokey-tablo-$cy-$sid.json")
                    if (-not (Test-Path $vf)) { continue }
                    try {
                        $co = Get-Content $vf -Raw -Encoding UTF8 | ConvertFrom-Json
                        $ct = @($co.Jokeyler)
                        if ($ct.Count) { $tab = $ct; $kullanilan = [string]$cy; break }
                    } catch {}
                }
            }
            Send-Response $stream 200 'application/json' (To-JsonSafe ([pscustomobject]@{ SehirId=$sid; Yil=$kullanilan; Jokeyler=$tab }))
        } elseif ($path -eq '/api/jokey-tablo') {
            # Jokey x hipodrom matrisi icin tek sehrin tablosu (diskte 12 saat saklanir).
            $sid = [string]$params['sehir']
            if ($sid -notmatch '^-?\d+$') { $sid = '-1' }
            $yil = [string]$params['yil']
            if ($yil -notmatch '^\d{4}$') { $yil = $Donem }
            $vdir = Join-Path $script:Root 'veri'
            if (-not (Test-Path $vdir)) { New-Item -ItemType Directory -Path $vdir -Force | Out-Null }
            $dosya = Join-Path $vdir ("jokey-tablo-$yil-$sid.json")
            $taze = $false
            $staleObj = $null
            if (Test-Path $dosya) {
                try {
                    $age = ((Get-Date) - (Get-Item $dosya).LastWriteTime).TotalHours
                    $taze = ($age -lt 12)
                    try { $staleObj = Get-Content $dosya -Raw -Encoding UTF8 | ConvertFrom-Json } catch {}
                } catch {}
            }
            if ($taze) {
                Send-Response $stream 200 'application/json' ([IO.File]::ReadAllText($dosya, [Text.Encoding]::UTF8))
            } else {
                $fail = Get-StatsFailUntil $dosya
                if ($fail -and $fail -gt (Get-Date) -and $staleObj) {
                    Send-Response $stream 200 'application/json' (To-JsonSafe $staleObj)
                } elseif ($fail -and $fail -gt (Get-Date)) {
                    $bekle = [pscustomobject]@{ SehirId=$sid; Yil=$yil; Jokeyler=@(); Hata=$true; Mesaj=("TJK şu an yanıt vermiyor; {0:HH:mm} sonrası tekrar denenecek." -f $fail) }
                    Send-Response $stream 200 'application/json' (To-JsonSafe $bekle)
                } else {
                    $tab = @(Get-JockeyTable $sid $yil)
                    if (-not $tab.Count) { $tab = @(Get-JockeyTable $sid '-1') }
                    if ($tab.Count) {
                        $body = To-JsonSafe ([pscustomobject]@{ SehirId=$sid; Yil=$yil; Jokeyler=$tab })
                        try { [IO.File]::WriteAllText($dosya, $body, (New-Object Text.UTF8Encoding($false))) } catch {}
                        Clear-StatsFail $dosya
                        Send-Response $stream 200 'application/json' $body
                    } elseif ($staleObj) {
                        Send-Response $stream 200 'application/json' (To-JsonSafe $staleObj)
                    } else {
                        Set-StatsFail $dosya 15
                        $bekle = [pscustomobject]@{ SehirId=$sid; Yil=$yil; Jokeyler=@(); Hata=$true; Mesaj='TJK yanıt vermedi; biraz sonra tekrar denenecek.' }
                        Send-Response $stream 200 'application/json' (To-JsonSafe $bekle)
                    }
                }
            }
        } elseif ($path -eq '/api/kategoriler') {
            # Istatistik panelindeki kategori (yas+irk) ve cinsiyet secenekleri
            $grup = @(); $cins = @()
            if ($script:queryOptions) {
                if ($script:queryOptions.PSObject.Properties.Name -contains 'Grup' -and $script:queryOptions.Grup) {
                    $grup = @($script:queryOptions.Grup | Where-Object { $_.Ad -and [string]$_.Id -ne '-1' } | ForEach-Object { [pscustomobject]@{ Id = [string]$_.Id; Ad = [string]$_.Ad } })
                }
                if ($script:queryOptions.PSObject.Properties.Name -contains 'Cinsiyet' -and $script:queryOptions.Cinsiyet) {
                    $cins = @($script:queryOptions.Cinsiyet | Where-Object { $_.Ad -and [string]$_.Id -ne '-1' } | ForEach-Object { [pscustomobject]@{ Id = [string]$_.Id; Ad = [string]$_.Ad } })
                }
            }
            Send-Response $stream 200 'application/json' (To-JsonSafe ([pscustomobject]@{ Grup = $grup; Cinsiyet = $cins }))
        } elseif ($path -eq '/api/istatistik') {
            $tip = $params['tip']; $grup = $params['grup']; $n = 100
            if ($params['n']) { [void][int]::TryParse($params['n'], [ref]$n) }
            if ($n -lt 1) { $n = 1 }; if ($n -gt 200) { $n = 200 }   # 0/negatif değer 5 yıllık tam taramayı tetiklemesin
            $uret = ($params['uret'] -eq '1')
            $mesafeB = [string]$params['mesafe']; $cinsB = [string]$params['cins']
            $hizliF = ($params['hizli'] -eq '1')
            $dosya = Get-StatsFile $tip $grup $n $params['sehir'] $mesafeB $cinsB
            $ttl = Get-StatsTtlHours $grup $mesafeB $cinsB
            $failUntil = Get-StatsFailUntil $dosya
            $failAktif = [bool]($failUntil -and $failUntil -gt (Get-Date))
            # mesafe/cinsiyet secildiyse kuyruga atma; istegi aninda hesapla (kucuk ornek, hizli)
            if (-not $uret -and -not $hizliF -and -not $mesafeB -and -not $cinsB -and -not (Test-StatsFresh $dosya $ttl)) {
                $bayat = Get-StatsCache $dosya
                if ($bayat) {
                    if (-not $failAktif) { Add-StatsQueue $tip $n $params['sehir'] $grup $mesafeB $cinsB }
                    $bayat | Add-Member -NotePropertyName Bayat -NotePropertyValue $true -Force
                    if ($failAktif) { $bayat | Add-Member -NotePropertyName Bilgi -NotePropertyValue ("TJK yanıt vermedi; önbellekteki son veri gösteriliyor. Yeni deneme: {0:HH:mm}" -f $failUntil) -Force }
                    Send-Response $stream 200 'application/json' (To-JsonSafe $bayat)
                } elseif ($failAktif) {
                    # TJK bu türü şu an vermiyor: her tıklamada yeniden denemeyi engelle
                    $bekle = [pscustomobject]@{
                        Hazirlaniyor = $true
                        Tip          = (([string]$tip) -split '/')[0].Trim()
                        Grup         = $grup
                        KosuSayisi   = 0
                        Mesaj        = ("TJK şu an yanıt vermiyor. {0:HH:mm} civarında otomatik yeniden denenecek; hazır olunca bu sayfa kendiliğinden dolacak." -f $failUntil)
                    }
                    Send-Response $stream 200 'application/json' (To-JsonSafe $bekle)
                } else {
                    Add-StatsQueue $tip $n $params['sehir'] $grup $mesafeB $cinsB
                    $bekle = [pscustomobject]@{
                        Hazirlaniyor = $true
                        Tip          = (([string]$tip) -split '/')[0].Trim()
                        Grup         = $grup
                        KosuSayisi   = 0
                        Mesaj        = 'İstatistik hazırlanıyor; birkaç dakika içinde otomatik gelecek.'
                    }
                    Send-Response $stream 200 'application/json' (To-JsonSafe $bekle)
                }
            } elseif ($failAktif -and $uret) {
                # Arka plan iscisi da ayni isi 3 dakikada bir TJK'ya sormasin
                $bekle = [pscustomobject]@{ Hazirlaniyor=$true; Tip=(([string]$tip) -split '/')[0].Trim(); Grup=$grup; KosuSayisi=0; Mesaj=("Bekleme: {0:HH:mm} sonrası yeniden denenecek." -f $failUntil) }
                Send-Response $stream 200 'application/json' (To-JsonSafe $bekle)
            } else {
                Send-Response $stream 200 'application/json' (To-JsonSafe (Build-StatsData $tip $grup $n $params['sehir'] $mesafeB $cinsB $hizliF))
            }
        } elseif ($path -eq '/api/turler') {
            $liste = @()
            if ($script:queryOptions -and $script:queryOptions.KosuCinsi) {
                $liste = @($script:queryOptions.KosuCinsi | Where-Object { $_.Ad -and [string]$_.Id -ne '-1' } | ForEach-Object {
                    [pscustomobject]@{
                        Ad    = [string]$_.Ad
                        Id    = [string]$_.Id
                        Hazir = (Test-StatsFresh (Get-StatsFile ([string]$_.Ad) '' 50 '-1'))
                    }
                })
            }
            Send-Response $stream 200 'application/json' (To-JsonSafe ([pscustomobject]@{ Turler = $liste }))
        } elseif ($path -eq '/api/sehirler') {
            $liste = @()
            if ($script:queryOptions -and ($script:queryOptions.PSObject.Properties.Name -contains 'Sehir') -and $script:queryOptions.Sehir) {
                $liste = @($script:queryOptions.Sehir | Where-Object { $_.Ad -and [string]$_.Id -ne '-1' } | ForEach-Object {
                    [pscustomobject]@{ Id = [string]$_.Id; Ad = [string]$_.Ad }
                })
            }
            Send-Response $stream 200 'application/json' (To-JsonSafe ([pscustomobject]@{ Sehirler = $liste }))
        } elseif ($path -eq '/api/performans') {
            # Modelin geçmiş performansı: konsensüs vs AGF favorisi, isabet ve getiri.
            $res = $null
            try { $res = Build-Performance } catch {}
            if ($res) { Send-Response $stream 200 'application/json' (To-JsonSafe $res) }
            else { Send-Response $stream 200 'application/json' '{"Hata":"performans hesaplanamadi"}' }
        } elseif ($path -eq '/performans' -or $path -eq '/performans.html') {
            Send-File $stream (Join-Path $script:Root 'performans.html') 'text/html; charset=utf-8' 0
        } elseif ($path -eq '/turler') {
            Send-File $stream (Join-Path $script:Root 'turler.html') 'text/html; charset=utf-8' 0
        } elseif ($path -eq '/jokeyler' -or $path -eq '/jokeyler.html') {
            Send-File $stream (Join-Path $script:Root 'jokeyler.html') 'text/html; charset=utf-8' 0
        } elseif ($path -eq '/jokey-matris' -or $path -eq '/jokey-matris.html') {
            Send-File $stream (Join-Path $script:Root 'jokey-matris.html') 'text/html; charset=utf-8' 0
        } elseif ($path -match '^/_test_[A-Za-z0-9_-]+\.html$') {
            # Gecici denetim rotasi: yalniz kokteki _test_*.html probe dosyalarini
            # sunar (dosyalar silindiginde kendiliginden 404'e duser).
            Send-File $stream (Join-Path $script:Root $path.Substring(1)) 'text/html; charset=utf-8' 0
        } elseif ($path -eq '/turler.html') {
            Send-File $stream (Join-Path $script:Root 'turler.html') 'text/html; charset=utf-8' 0
        } elseif ($path -eq '/tam') {
            $tarih = Resolve-Tarih $params['tarih']
            $hizli = ($params['hizli'] -eq '1')
            Send-Response $stream 200 'text/html' (Build-Html $tarih $hizli)
        } else {
            Send-Response $stream 404 'text/plain' 'bulunamadi'
        }
    } catch {
        try { if ($stream) { Send-Response $stream 500 'text/plain' 'sunucu hatasi' } } catch {}
    } finally {
        try { $client.Close() } catch {}
    }
}
