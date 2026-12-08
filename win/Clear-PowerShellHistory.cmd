@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Clear-PowerShellHistory.ps1" %*
