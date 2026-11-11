@echo off
setlocal
title Hermes - Prepare WSL machine
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\setup-machine.ps1" %*
set "hermes_exit=%errorlevel%"
if "%~1"=="" pause
exit /b %hermes_exit%
