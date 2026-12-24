@echo off
setlocal
rem "call" parses its line twice, which breaks folder names that contain a percent sign or a caret. No folder name is passed to it.
cd /d "%~dp0"
call .\n8n-env.cmd
rem Default port if the line was removed from n8n-env.cmd.
if not defined N8N_PORT set "N8N_PORT=@@PORT@@"
rem Link in the version notification of n8n, unless n8n-env.cmd specifies a different address.
if not defined N8N_VERSION_NOTIFICATIONS_INFO_URL set "N8N_VERSION_NOTIFICATIONS_INFO_URL=@@UPDATE_URL@@"
@@NODE_LINE@@title n8n
cd /d "%N8N_HOME%"

echo.
echo   Starting n8n...
echo   Address: http://localhost:%N8N_PORT%
echo   The web browser opens when n8n is ready. The first start can take a minute.
echo   Press Ctrl+C to stop n8n.
echo.
rem Opens the web browser when n8n is ready and checks for updates. It shares this window with n8n and must not be started
rem hidden, which would hide this window. Setup skips it when it verifies that n8n starts.
set "N8N_OPEN=-Open"
if defined N8N_NO_BROWSER set "N8N_OPEN="
if not defined N8N_NO_HELPER start "" /b "%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%N8N_HOME%\support\wait-n8n.ps1" -Url "http://localhost:%N8N_PORT%" -CheckUpdates "%N8N_HOME%" %N8N_OPEN%
@@RUN_LINE@@
echo.
echo   n8n has stopped.
if not defined N8N_NO_PAUSE pause
