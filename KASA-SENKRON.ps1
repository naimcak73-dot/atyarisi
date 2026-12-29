# KASA-SENKRON: PC'deki veri kasasindaki EKSIK dosyalari GitHub ana depoya gonderir, robotu tetikler.
# Sadece main'de OLMAYAN dosyalari basar; mevcut dosyalara HIC dokunmaz (geri sarma olmaz).
# Cift tiklanan kullanim: KASA-SENKRON.cmd
$ErrorActionPreference='Stop'
$gh = (Get-Command gh.exe -ErrorAction SilentlyContinue).Source
if(-not $gh){ $gh='C:\Users\user\AppData\Local\Microsoft\WinGet\Packages\GitHub.cli_Microsoft.Winget.Source_8wekyb3d8bbwe\bin\gh.exe' }
if(-not (Test-Path $gh)){ Write-Host 'BULUNAMADI: gh.exe'; Read-Host 'Enter'; exit 1 }
$repo='naimcak73-dot/atyarisi'
$kasa=Join-Path $PSScriptRoot 'veri'

Write-Host 'Depo agaci okunuyor...'
& $gh api ("repos/$repo/git/trees/main?recursive=1") > "$env:TEMP\ks-agac.json" 2>$null
$agac=[System.IO.File]::ReadAllText("$env:TEMP\ks-agac.json",[Text.Encoding]::UTF8)
$mainAd=@([regex]::Matches($agac,'"path":"veri/([^"]+)"')|ForEach-Object{$_.Groups[1].Value}|Select-Object -Unique)

$eksik=@(Get-ChildItem $kasa -File -Filter '*.json' | Where-Object {$_.Length -gt 800 -and $mainAd -notcontains $_.Name})
Write-Host ('Gonderilecek eksik: '+$eksik.Count+' dosya')
if($eksik.Count -eq 0){ Write-Host 'Kasalar zaten ayni - gonderilecek sey yok.'; Read-Host 'Enter'; exit 0 }

$ok=0; $hata=0
foreach($f in $eksik){
  $b64=[Convert]::ToBase64String([System.IO.File]::ReadAllBytes($f.FullName))
  $body=@{message='PC kasa senkronu';content=$b64;branch='main'}
  $bf=Join-Path $env:TEMP 'ks-govde.json'
  [System.IO.File]::WriteAllText($bf,(ConvertTo-Json -InputObject $body -Compress),(New-Object System.Text.UTF8Encoding($false)))
  cmd /c "`"$gh`" api repos/$repo/contents/veri/$($f.Name) -X PUT --input - < `"$bf`" > NUL 2>&1" | Out-Null
  if($LASTEXITCODE -eq 0){$ok++}else{$hata++; Write-Host ('HATA: '+$f.Name)}
  Start-Sleep -Milliseconds 150
}
Write-Host ('Gonderildi: '+$ok+'  Hatali: '+$hata)

if($ok -gt 0){
  Write-Host 'Robot (yayin robotu) tetikleniyor...'
  & $gh api ("repos/$repo/actions/workflows/yayin2.yml/dispatches") -X POST -f ref=main 2>$null | Out-Null
  for($i=0;$i -lt 15;$i++){
    Start-Sleep -Seconds 20
    & $gh api ("repos/$repo/actions/runs?per_page=1") > "$env:TEMP\ks-robot.json" 2>$null
    $r=(Get-Content "$env:TEMP\ks-robot.json" -Raw | ConvertFrom-Json).workflow_runs[0]
    if($r.status -eq 'completed'){ Write-Host ('Robot bitti: '+$r.conclusion); break }
    else { Write-Host ('Robot calisiyor... ('+(($i+1)*20)+' sn)') }
  }
}
Write-Host 'Tamam. Telefonda sayfayi kapatip acmayi unutma.'
Read-Host 'Enter'
