@echo off
setlocal
title n8n
rem Docker Compose reads compose.yml and .env from this folder. Use %CD% after the cd: Windows resolves dp0 again each time, which
rem fails if the script was started with a relative path.
cd /d "%~dp0"
rem Windows environment variables with these names would override the values in .env.
for %%V in (@@COMPOSE_NAMES@@) do set "%%V="
rem Windows shows 32-bit programs different System32 and Program Files folders. If one of them started this script, the 64-bit folders are
rem available as Sysnative and ProgramW6432.
set "N8N_SYSTEM=%SystemRoot%\System32"
if exist "%SystemRoot%\Sysnative\cmd.exe" set "N8N_SYSTEM=%SystemRoot%\Sysnative"
rem Docker Desktop can be installed for the current user only. In that case, its folder is not always in PATH.
set "N8N_DOCKER="
for %%D in (docker.exe) do set "N8N_DOCKER=%%~$PATH:D"
if not defined N8N_DOCKER for %%D in ("%ProgramW6432%\Docker\Docker" "%LOCALAPPDATA%\Programs\DockerDesktop") do if exist "%%~D\resources\bin\docker.exe" set "PATH=%PATH%;%%~D\resources\bin"
echo.
echo   Starting n8n in Docker...
rem Starts Docker Desktop if it is not running, and waits until Docker is ready.
"%N8N_SYSTEM%\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%CD%\support\docker-start.ps1"
if errorlevel 1 (
    echo.
    if not defined N8N_NO_PAUSE pause
    exit /b 1
)
rem n8n and its services are started first, then the n8n Assistant sandbox if it is enabled in .env.
set "N8N_FIRST="
set "N8N_SANDBOX="
for /f %%S in ('docker compose config --services 2^>nul') do call :sort %%S
if not defined N8N_SANDBOX set "N8N_FIRST="
rem Docker increases the delay before each restart of a failing container, up to one minute. Stopping it here resets the delay.
for /f %%C in ('docker compose ps -q --status restarting 2^>nul') do docker stop %%C >nul
docker compose up -d%N8N_FIRST%
if errorlevel 1 (
    echo.
    echo   n8n could not be started. See the error message above.
    echo   Settings file: "%CD%\.env"
    echo.
    if not defined N8N_NO_PAUSE pause
    exit /b 1
)
rem The sandbox is started directly after n8n, because this window is often closed when n8n is ready. Images that are not available locally
rem are downloaded later, when n8n is running.
if defined N8N_SANDBOX docker compose up -d --pull never%N8N_SANDBOX% >nul 2>nul
set "N8N_OPEN=-Open"
if defined N8N_NO_BROWSER set "N8N_OPEN="
"%N8N_SYSTEM%\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%CD%\support\wait-n8n.ps1" -Compose "%CD%\." -CheckUpdates "%CD%\." %N8N_OPEN%
set "N8N_RC=%errorlevel%"
rem 0, 2 and 4: n8n is running. 2: an update message is displayed. 4: the task runner container is not running.
set "N8N_RUNS="
for %%R in (0 2 4) do if "%N8N_RC%"=="%%R" set "N8N_RUNS=1"
if defined N8N_RUNS if defined N8N_SANDBOX call :sandbox
if "%N8N_RC%"=="0" exit /b 0
rem Keeps the window open, because it contains a message.
if not defined N8N_NO_PAUSE (
    echo.
    echo   Press any key to close this window.
    pause >nul
)
if defined N8N_RUNS exit /b 0
exit /b 1

rem Assigns a service of compose.yml to n8n or to the sandbox.
:sort
set "N8N_PART="
for %%P in (@@SANDBOX_SERVICES@@) do if "%1"=="%%P" set "N8N_PART=1"
if defined N8N_PART (set "N8N_SANDBOX=%N8N_SANDBOX% %1") else set "N8N_FIRST=%N8N_FIRST% %1"
exit /b

:sandbox
echo.
echo   Starting the n8n Assistant sandbox...
docker compose up -d%N8N_SANDBOX%
if errorlevel 1 (
    echo.
    echo   The n8n Assistant sandbox could not be started. n8n is not affected. See the error message above.
    set "N8N_RC=2"
    exit /b
)
"%N8N_SYSTEM%\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%CD%\support\wait-sandbox.ps1" -Compose "%CD%\."
if errorlevel 1 set "N8N_RC=2"
exit /b
