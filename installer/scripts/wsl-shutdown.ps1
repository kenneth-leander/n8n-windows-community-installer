# Shuts WSL2 down, with everything that runs in it. The next command for WSL2 starts it again.
# Prints one line:
#   ok                   it has shut down
#   timeout              it has not answered in time
#   failed|<message>     WSL gave an error message, or Windows could not start wsl.exe
# -Force ends the virtual machine without waiting for Linux (from WSL version 2.6.1 on). -WslPath is for the tests.
param([switch]$Force, [int]$TimeoutSec = 15, [string]$WslPath = '')
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not $WslPath) { $WslPath = Join-Path $env:SystemRoot 'System32\wsl.exe' }
$arguments = '--shutdown'
if ($Force) { $arguments = '--shutdown --force' }
$run = Invoke-Limited $WslPath $arguments $TimeoutSec
if ($run.Problem) { "failed|wsl.exe could not be started: $($run.Problem)"; exit 0 }
if ($run.TimedOut) { 'timeout'; exit 0 }
if ($run.Code -eq 0) { 'ok'; exit 0 }
$said = (@(Read-WslBytes $run.Out) + @(Read-WslBytes $run.Err) | Where-Object { $_.Trim() }) -join ' '
if (-not $said) { $said = "wsl.exe ended with exit code $($run.Code)." }
"failed|$said"
