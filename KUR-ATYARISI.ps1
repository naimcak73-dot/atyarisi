param([switch]$Sessiz)
$ErrorActionPreference = 'Stop'
$kok = Split-Path -Parent $MyInvocation.MyCommand.Path
$bat = Join-Path $kok 'calistir.bat'
if(-not (Test-Path $bat)){ if(-not $Sessiz){ Write-Host 'calistir.bat bulunamadi.' -ForegroundColor Red; Read-Host 'Enter' }; exit 1 }
try{
  $ws = New-Object -ComObject WScript.Shell
  $masa = [Environment]::GetFolderPath('Desktop')
  $lnk = $ws.CreateShortcut((Join-Path $masa 'At Yarisi Analizi.lnk'))
  $lnk.TargetPath = $bat
  $lnk.WorkingDirectory = $kok
  $lnk.Description = 'At Yarisi Analizi (TJK) - yerel sunucu'
  $lnk.Save()
  if(-not $Sessiz){ Write-Host ('Masaustu kisayolu hazir: ' + (Join-Path $masa 'At Yarisi Analizi.lnk')) -ForegroundColor Green }
}catch{
  if(-not $Sessiz){ Write-Host ('Kisayol olusturulamadi: ' + $_.Exception.Message) -ForegroundColor Yellow }
}
# 30.12: gunluk 07:30 nobet gorevi (ACILISA OGE EKLEMEZ; yalniz 07:30). PC kapaliysa StartWhenAvailable ile telafi.
try{
  $no = Join-Path $kok 'NOBET-GUNDELIK.ps1'
  if(Test-Path $no){
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument ('-NoProfile -ExecutionPolicy Bypass -File "' + $no + '"')
    $trg = New-ScheduledTaskTrigger -Daily -At '07:30'
    $set = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 2) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName 'Atyarisi-Gundelik-Nobet' -Action $act -Trigger $trg -Settings $set -Force | Out-Null
    if(-not $Sessiz){ Write-Host 'Gunluk 07:30 nobet gorevi kuruldu (acilis ogesi degil).' -ForegroundColor Green }
  }
}catch{
  if(-not $Sessiz){ Write-Host ('Nobet gorevi kurulamadi (yonetici gerekebilir): ' + $_.Exception.Message) -ForegroundColor Yellow }
}
if(-not $Sessiz){
  Write-Host ''
  Write-Host 'Kullanim: masaustundeki "At Yarisi Analizi" kisayoluna cift tikla.' -ForegroundColor Cyan
  Write-Host 'Sunucu kapanirsa pencereyi kapat, kisayola yeniden tikla.' -ForegroundColor Cyan
  Read-Host 'Kapatmak icin Enter'
}
