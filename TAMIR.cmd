@echo off
chcp 65001 >nul
title At Yarisi Analizi - TAMIR
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0TAMIR.ps1" %*
echo.
pause