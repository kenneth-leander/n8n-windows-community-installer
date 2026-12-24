@echo off
rem ---------------------------------------------------------------------------
rem  n8n settings for this installation in WSL2 (@@DISTRO_QUOTED@@).
rem  Start n8n again after changing this file.
rem  Created by the n8n Windows Community Installer (unofficial).
rem ---------------------------------------------------------------------------

rem Port of n8n. The next port (port plus 1) is used for the task runner.
set "N8N_PORT=@@PORT@@"

@@WSL_REACH@@
rem To change the network access, run the installer again (see "Network access" in README.txt).
set "N8N_LISTEN=@@WSL_LISTEN@@"

rem Time zone for scheduled workflows. A time zone set in the workflow settings takes precedence.
set "GENERIC_TIMEZONE=@@TZ@@"

rem Unverified community nodes. true: installation allowed. false: installation not allowed.
set "N8N_UNVERIFIED_PACKAGES_ENABLED=@@UNVERIFIED@@"

rem Update check when n8n starts, at most once a day. 1: on. 0: off.
set "N8N_CHECK_UPDATES=@@CHECK_UPDATES@@"

rem Optional settings. To enable a setting, remove "rem" at the start of the line.
rem Each setting must end with a semicolon and must not contain double quotation marks.
set "N8N_EXTRA="
rem set "N8N_EXTRA=%N8N_EXTRA%export EXECUTIONS_DATA_PRUNE=true; "
rem set "N8N_EXTRA=%N8N_EXTRA%export EXECUTIONS_DATA_MAX_AGE=168; "
rem set "N8N_EXTRA=%N8N_EXTRA%export N8N_WEBHOOK_URL=https://n8n.example.com/; "
