@echo off
rem ---------------------------------------------------------------------------
rem  Starts n8n in WSL2 (Linux distribution "@@DISTRO_QUOTED@@").
rem  The settings are stored in n8n-env.cmd in this folder.
rem  Created by the n8n Windows Community Installer (unofficial).
rem ---------------------------------------------------------------------------
setlocal
chcp 65001 >nul 2>&1
title n8n (WSL2: @@DISTRO_ECHO@@)

rem Windows shows 32-bit programs a different System32 folder, which does not contain wsl.exe. If one of them started this script,
rem the 64-bit folder is available as Sysnative.
set "N8N_SYSTEM=%SystemRoot%\System32"
if exist "%SystemRoot%\Sysnative\cmd.exe" set "N8N_SYSTEM=%SystemRoot%\Sysnative"

rem "call" parses its line twice, which breaks folder names that contain a percent sign or a caret. No folder name is passed to it.
rem The lines below use the current folder: after "cd", the script path is not reliable if the script was started with quotation marks.
cd /d "%~dp0"
call .\n8n-env.cmd
rem Default port if the line was removed from n8n-env.cmd.
if not defined N8N_PORT set "N8N_PORT=@@PORT@@"
set /a N8N_BROKER_PORT=%N8N_PORT%+1
if defined GENERIC_TIMEZONE set "N8N_EXTRA=export GENERIC_TIMEZONE=%GENERIC_TIMEZONE%; %N8N_EXTRA%"
if not defined N8N_UNVERIFIED_PACKAGES_ENABLED set "N8N_UNVERIFIED_PACKAGES_ENABLED=true"

echo.
echo   Starting n8n in WSL2 (@@DISTRO_ECHO@@)...
echo   Address: http://localhost:%N8N_PORT%
echo   The web browser opens when n8n is ready. The first start can take a minute.
echo   To stop n8n, press Ctrl+C or select Stop n8n in the Start menu.
echo.
rem Opens the web browser when n8n is ready and checks for updates. It shares this window with n8n and must not be started
rem hidden, which would hide this window. Setup skips it when it verifies that n8n starts.
set "N8N_OPEN=-Open"
if defined N8N_NO_BROWSER set "N8N_OPEN="
if not defined N8N_NO_HELPER start "" /b "%N8N_SYSTEM%\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%CD%\support\wait-n8n.ps1" -Url "http://localhost:%N8N_PORT%" -CheckUpdates "%CD%\." %N8N_OPEN%

rem N8N_USER_FOLDER is the home folder. n8n creates the folder .n8n in it.
rem N8N_EXTRA comes last, so that its settings take precedence.
"%N8N_SYSTEM%\wsl.exe" @@WSL_ARG@@ --exec sh -c "PATH=@@WSL_PATH@@; export PATH; cd @@WSL_HOME@@; export N8N_USER_FOLDER=@@WSL_HOME@@; export N8N_PORT=%N8N_PORT%; export N8N_RUNNERS_BROKER_PORT=%N8N_BROKER_PORT%; export N8N_PROTOCOL=http; export N8N_HOST=localhost; export N8N_LISTEN_ADDRESS=%N8N_LISTEN%; export N8N_UNVERIFIED_PACKAGES_ENABLED=%N8N_UNVERIFIED_PACKAGES_ENABLED%; export N8N_VERSION_NOTIFICATIONS_INFO_URL=@@UPDATE_URL@@; @@WSL_COOKIE@@ %N8N_EXTRA% exec n8n start"
set "N8N_RC=%errorlevel%"

rem Exit codes: 0 = normal exit, 130 = stopped with Ctrl+C, 143 = stopped with "Stop n8n" (128 plus the signal number).
set "N8N_WAS_STOPPED="
if "%N8N_RC%"=="0" set "N8N_WAS_STOPPED=1"
if "%N8N_RC%"=="130" set "N8N_WAS_STOPPED=1"
if "%N8N_RC%"=="143" set "N8N_WAS_STOPPED=1"

rem After an error: checks whether the distribution is installed. Windows lists the WSL distributions in the registry.
set "N8N_FOUND="
if not defined N8N_WAS_STOPPED @@WSL_FIND@@

echo.
if defined N8N_WAS_STOPPED (
    echo   n8n has stopped.
) else if not exist "%N8N_SYSTEM%\wsl.exe" (
    echo   n8n could not be started. WSL2 is not installed.
    echo   To install n8n again, run the installer.
    echo   Error: "%N8N_SYSTEM%\wsl.exe" was not found.
) else if not defined N8N_FOUND (
    echo   n8n could not be started. The Linux distribution "@@DISTRO_QUOTED@@" is not installed in WSL2.
    echo   To install n8n again, run the installer.
) else (
    echo   n8n has stopped.
    echo   Exit code: %N8N_RC%. If this was unexpected, see the messages above.
)
echo.
if not defined N8N_NO_PAUSE pause
exit /b %N8N_RC%
