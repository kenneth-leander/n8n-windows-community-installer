@echo off
rem ---------------------------------------------------------------------------
rem  n8n settings for this installation. Start n8n again after changing this
rem  file. It is used by Start n8n and by the n8n command.
rem  Created by the n8n Windows Community Installer (unofficial).
rem ---------------------------------------------------------------------------
set "N8N_HOME=%~dp0"
if "%N8N_HOME:~-1%"=="\" set "N8N_HOME=%N8N_HOME:~0,-1%"

rem Data location. n8n creates the folder .n8n in this folder and stores workflows,
rem credentials and settings in it: %N8N_USER_FOLDER%\.n8n
set "N8N_USER_FOLDER=@@USER_FOLDER@@"

rem Listen address. 127.0.0.1: this computer only. 0.0.0.0: accessible from other devices on the network.
set "N8N_PORT=@@PORT@@"
set "N8N_LISTEN_ADDRESS=@@LISTEN@@"
set "N8N_HOST=localhost"
set "N8N_PROTOCOL=http"
rem Secure cookie. Must be false if other devices access n8n over HTTP, because web browsers reject secure cookies over HTTP.
set "N8N_SECURE_COOKIE=@@SECURE_COOKIE@@"
rem Port for the task runner: the port of n8n plus 1.
set "N8N_RUNNERS_BROKER_PORT=@@BROKER_PORT@@"

set "N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS=false"

rem Unverified community nodes. true: installation allowed. false: installation not allowed.
set "N8N_UNVERIFIED_PACKAGES_ENABLED=@@UNVERIFIED@@"

rem Time zone for scheduled workflows. A time zone set in the workflow settings takes precedence.
set "GENERIC_TIMEZONE=@@TZ@@"

rem Update check when n8n starts, at most once a day. 1: on. 0: off.
set "N8N_CHECK_UPDATES=@@CHECK_UPDATES@@"

rem Optional settings. To enable a setting, remove "rem" at the start of the line.
rem set "EXECUTIONS_DATA_PRUNE=true"
rem set "EXECUTIONS_DATA_MAX_AGE=168"
rem set "N8N_WEBHOOK_URL=https://n8n.example.com/"
@@PATH_LINE@@
