@echo off
rem PC veri kasasini GitHub'a senkronla (csik dosyalar gonderilir, robot tetiklenir)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0KASA-SENKRON.ps1"
