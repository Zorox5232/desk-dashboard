@echo off
rem Restarts the dashboard pop-up and its helper.
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0stop-dashboard.ps1"
timeout /t 2 /nobreak >nul
wscript "%~dp0start-dashboard.vbs"
