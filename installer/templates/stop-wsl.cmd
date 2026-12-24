@echo off
setlocal@@CODE_PAGE@@
title Stop n8n
rem Windows shows 32-bit programs a different System32 folder, which does not contain wsl.exe. If one of them started this script,
rem the 64-bit folder is available as Sysnative.
set "N8N_SYSTEM=%SystemRoot%\System32"
if exist "%SystemRoot%\Sysnative\cmd.exe" set "N8N_SYSTEM=%SystemRoot%\Sysnative"
echo.
echo   Stopping n8n in WSL2 (@@DISTRO_ECHO@@). Waiting up to @@STOP_SECONDS@@ seconds for running workflows...
rem Stops the n8n of this installation and waits for it. Other instances of n8n in the same distribution are not affected.
rem Exit codes: 0 = n8n was stopped, 3 = n8n was not running, 4 = n8n was terminated after the time limit.
"%N8N_SYSTEM%\wsl.exe" @@WSL_ARG@@ --exec sh -c "@@WSL_STOP@@"
set "N8N_RC=%errorlevel%"
echo.
if "%N8N_RC%"=="0" (
    echo   n8n was stopped.
    echo   Workflows and credentials are stored in @@KEPT_IN@@.
) else if "%N8N_RC%"=="3" (
    echo   n8n is not running.
) else if "%N8N_RC%"=="4" (
    echo   n8n did not stop within @@STOP_SECONDS@@ seconds and was terminated.
    echo   Workflows and credentials are stored in @@KEPT_IN@@.
) else (
    echo   The connection to @@DISTRO_ECHO@@ failed ^(exit code %N8N_RC%^).
    echo   If n8n is running, press Ctrl+C in the n8n window.
)
echo.
if not defined N8N_NO_PAUSE pause
exit /b 0
