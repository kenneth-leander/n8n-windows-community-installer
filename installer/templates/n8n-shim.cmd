@echo off
rem The n8n command for terminals. Runs the n8n of this installation with its settings.
goto start
rem If the command is typed with quotation marks, the folder of this script can only be determined in a subroutine.
:find_dp0
set "dp0=%~dp0"
exit /b
:start
setlocal
call :find_dp0
rem "call" parses its line twice, which breaks folder names that contain a percent sign or a caret. No folder name is passed to it.
pushd "%dp0%.."
call .\n8n-env.cmd
popd
if not defined N8N_VERSION_NOTIFICATIONS_INFO_URL set "N8N_VERSION_NOTIFICATIONS_INFO_URL=@@UPDATE_URL@@"
@@SHIM_RUN_LINE@@
