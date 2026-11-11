@echo off
setlocal
title Hermes - Create instance
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\create-instance.ps1" %*
set "hermes_exit=%errorlevel%"
if "%~1"=="" pause
exit /b %hermes_exit%
