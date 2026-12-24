@echo off
setlocal
title Stop n8n
rem Docker Compose reads compose.yml and .env from this folder.
cd /d "%~dp0"
rem Windows environment variables with these names would override the values in .env.
for %%V in (@@COMPOSE_NAMES@@) do set "%%V="
rem Docker Desktop can be installed for the current user only. In that case, its folder is not always in PATH.
rem ProgramW6432 is the 64-bit Program Files folder, also if a 32-bit program started this script.
set "N8N_DOCKER="
for %%D in (docker.exe) do set "N8N_DOCKER=%%~$PATH:D"
if not defined N8N_DOCKER for %%D in ("%ProgramW6432%\Docker\Docker" "%LOCALAPPDATA%\Programs\DockerDesktop") do if exist "%%~D\resources\bin\docker.exe" set "PATH=%PATH%;%%~D\resources\bin"
echo.
echo   Stopping n8n. Waiting up to @@STOP_SECONDS@@ seconds for running workflows...
docker compose stop
if errorlevel 1 (
    echo.
    echo   n8n could not be stopped. See the error message above.
    echo.
    if not defined N8N_NO_PAUSE pause
    exit /b 1
)
echo.
echo   n8n was stopped.@@KEPT_IN@@
if not defined N8N_NO_PAUSE pause
