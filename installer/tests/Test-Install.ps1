# Checks one install option from start to finish, on a real Windows computer:
#   install -> start n8n -> it answers -> stop -> install again over it (data and settings kept)
#   -> install again while n8n runs -> move the folder and install again in the new place -> uninstall (data kept)
#   -> install again -> uninstall and delete the data
#
# It runs the real installer silently, so it needs nothing but PowerShell. GitHub Actions runs it for
# the "folder" and "global" methods; you can run it on your own computer too:
#
#   powershell -File installer\tests\Test-Install.ps1 -Installer .\n8n-Windows-Community-Installer.exe -Method folder -Dir C:\n8n-test
#
# Methods: folder, global (installs Node.js v24 when it is not there: run this as administrator then), docker (needs Docker
#          Desktop in Linux mode), wsl (needs a WSL2 distribution, give its name in -WslDistro).
# With -UpdateFrom <an older n8n-Windows-Community-Installer.exe> the first install is made with that one, so step 4 is an update from its version.
# A test install uses port 5688 by default, so it does not disturb an n8n on the usual port 5678.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Installer,
    [Parameter(Mandatory = $true)][ValidateSet('folder', 'global', 'docker', 'wsl')][string]$Method,
    [Parameter(Mandatory = $true)][string]$Dir,
    [int]$Port = 5688,
    [int]$StartTimeoutSec = 300,
    [int]$PageTimeoutSec = 120,
    [int]$SetupTimeoutSec = 1500,
    [string]$WslDistro = '',
    [string]$UpdateFrom = ''
)

$ErrorActionPreference = 'Stop'
$Installer = (Resolve-Path -Path $Installer).Path
$firstInstaller = if ($UpdateFrom) { (Resolve-Path -Path $UpdateFrom).Path } else { $Installer }
$work = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }
$logDir = Join-Path $env:LOCALAPPDATA 'n8n-installer\logs'
$script:problems = @()

function Say([string]$text) { Write-Host ''; Write-Host "=== $text" }

function Check([bool]$ok, [string]$what) {
    if ($ok) { Write-Host "  ok    $what" }
    else { Write-Host "  FAIL  $what"; $script:problems += $what }
}

function Show-Logs {
    Write-Host ''
    Write-Host '--- installer logs ---'
    if (Test-Path $logDir) {
        Get-ChildItem $logDir -Filter *.log | Sort-Object LastWriteTime | Select-Object -Last 3 | ForEach-Object {
            Write-Host "----- $($_.FullName)"
            Get-Content $_.FullName -Tail 80
        }
    }
    Get-ChildItem $work -Filter 'setup-*.log' -ErrorAction SilentlyContinue | ForEach-Object {
        Write-Host "----- $($_.FullName)"
        Get-Content $_.FullName -Tail 60
    }
}

function Stop-Here([string]$why) {
    Write-Host "::error::$why"
    Show-Logs
    exit 1
}

# What a program is busy with: the programs it started (with the processor time they used so far, so a busy one can
# be told from one that is stuck) and the last line of the installer's own log.
function Show-Activity([int]$rootId, [double]$elapsedSec) {
    $all = @(Get-CimInstance Win32_Process)
    $family = New-Object 'System.Collections.Generic.HashSet[int]'
    [void]$family.Add($rootId)
    do {
        $grew = $false
        foreach ($proc in $all) {
            if ($family.Contains([int]$proc.ParentProcessId) -and $family.Add([int]$proc.ProcessId)) { $grew = $true }
        }
    } while ($grew)
    Write-Host ("  [{0:n0} min] still running; programs it started:" -f ($elapsedSec / 60))
    foreach ($proc in $all) {
        if ($proc.ProcessId -eq $rootId -or -not $family.Contains([int]$proc.ProcessId)) { continue }
        $cpu = ''
        try { $cpu = '{0:n1}s' -f (Get-Process -Id $proc.ProcessId -ErrorAction Stop).CPU } catch { }
        $line = "$($proc.CommandLine)"
        if ($line.Length -gt 150) { $line = $line.Substring(0, 150) + '...' }
        Write-Host ('    {0,6} (from {1,6})  cpu {2,8}  {3}' -f $proc.ProcessId, $proc.ParentProcessId, $cpu, $line)
    }
    $latest = $null
    if (Test-Path $logDir) {
        $latest = Get-ChildItem $logDir -Filter 'install-*.log' | Sort-Object LastWriteTime | Select-Object -Last 1
    }
    if ($latest) {
        $tail = @(Get-Content -Path $latest.FullName -Tail 2 -ErrorAction SilentlyContinue) -join ' | '
        Write-Host "    last lines of $($latest.Name): $tail"
    }
}

# Starts a program and waits for it, but not for ever: a program that hangs is stopped, so the logs get printed
# instead of the whole run timing out without a word. Every minute it says what the program is busy with.
# Returns its exit code (124 when it had to be stopped).
function Invoke-Timed([string]$file, [string[]]$arguments, [int]$seconds) {
    $p = Start-Process -FilePath $file -ArgumentList $arguments -PassThru
    $clock = [Diagnostics.Stopwatch]::StartNew()
    $nextReport = 60
    while (-not $p.WaitForExit(5000)) {
        if ($clock.Elapsed.TotalSeconds -ge $seconds) {
            Write-Host "::error::$(Split-Path -Leaf $file) did not finish within $seconds seconds. It is stopped now."
            Show-Activity $p.Id $clock.Elapsed.TotalSeconds
            & taskkill.exe /PID $p.Id /T /F | Out-Null
            return 124
        }
        if ($clock.Elapsed.TotalSeconds -ge $nextReport) {
            Show-Activity $p.Id $clock.Elapsed.TotalSeconds
            $nextReport += 60
        }
    }
    Write-Host ("  {0} finished after {1:n0} seconds" -f (Split-Path -Leaf $file), $clock.Elapsed.TotalSeconds)
    return $p.ExitCode
}

function Invoke-Setup([string]$name, [string[]]$extra, [string]$file = $Installer) {
    $log = Join-Path $work "setup-$name.log"
    $setupArgs = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', "/LOG=`"$log`"",
        "/METHOD=$Method", "/DIR=`"$Dir`"", "/PORT=$Port", '/DESKTOP=0') + $extra
    if ($WslDistro) { $setupArgs += "/WSLDISTRO=$WslDistro" }
    if ($Method -eq 'folder') { $setupArgs += '/ADDPATH=1' }
    Write-Host "Running: $file $($setupArgs -join ' ')"
    $code = Invoke-Timed $file $setupArgs $SetupTimeoutSec
    Write-Host "Setup exit code: $code"
    return $code
}

function Invoke-Uninstall([string[]]$extra) {
    return Invoke-Timed "$Dir\unins000.exe" (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') + $extra) 600
}

# Runs a program and returns what it printed. Its exit code is left in $script:nativeExit. Programs that write
# to the error stream do not stop the script (Windows PowerShell 5.1 would otherwise treat that as an error).
function Invoke-Native([scriptblock]$command) {
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { $out = & $command 2>&1 } finally { $ErrorActionPreference = $saved }
    $script:nativeExit = $LASTEXITCODE
    return $out
}

# The entry of the install in a folder in Windows Settings, Apps (the uninstaller registers it for the current user).
function Get-UninstallEntry([string]$folder = $Dir) {
    $root = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    if (-not (Test-Path $root)) { return $null }
    foreach ($key in Get-ChildItem $root) {
        $item = Get-ItemProperty -Path $key.PSPath
        if ($item.InstallLocation -and ($item.InstallLocation.TrimEnd('\') -ieq $folder.TrimEnd('\'))) { return $item }
    }
    return $null
}

function Test-Health {
    try {
        $r = Invoke-WebRequest -Uri "http://localhost:$Port/healthz" -UseBasicParsing -TimeoutSec 5
        return ($r.StatusCode -eq 200)
    }
    catch { return $false }
}

function Wait-Health([int]$seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-Health) { return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}

function Wait-Gone([int]$seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-Health)) { return $true }
        Start-Sleep -Seconds 2
    }
    return $false
}

# Where n8n keeps its data for this method (folder and global installs; Docker and WSL keep it elsewhere).
$dataDir = $null
if ($Method -eq 'folder') { $dataDir = Join-Path $Dir '.n8n' }
if ($Method -eq 'global') { $dataDir = Join-Path $env:USERPROFILE '.n8n' }

# Every file in a folder, with the hash of what is in it.
function Get-Hashes([string]$folder) {
    $all = @{}
    foreach ($file in @(Get-ChildItem -Path $folder -Recurse -Force -File)) {
        $all[$file.FullName.Substring($folder.Length)] = (Get-FileHash $file.FullName -Algorithm SHA256).Hash
    }
    return $all
}

# The complete backups in the install folder.
function Get-Backups {
    return @(Get-ChildItem -Path "$Dir\backups" -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path "$($_.FullName)\backup.ini" })
}

$leaf = Split-Path -Leaf $Dir
$startMenu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\$leaf"
$env:N8N_NO_BROWSER = '1'
$env:N8N_NO_PAUSE = '1'

function Start-N8n {
    if ($Method -eq 'docker') {
        $null = Start-Process -FilePath $env:ComSpec -ArgumentList '/c', "`"$Dir\start-n8n.cmd`"" -Wait -WindowStyle Hidden
        return $null
    }
    return Start-Process -FilePath $env:ComSpec -ArgumentList '/c', "`"$Dir\start-n8n.cmd`"" -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput (Join-Path $work 'n8n-out.log') -RedirectStandardError (Join-Path $work 'n8n-err.log')
}

function Stop-N8n($proc) {
    # Docker and Linux (WSL2) keep n8n running outside the window that started it, so they have a stop script.
    if ($Method -eq 'docker' -or $Method -eq 'wsl') {
        $null = Start-Process -FilePath $env:ComSpec -ArgumentList '/c', "`"$Dir\stop-n8n.cmd`"" -Wait -WindowStyle Hidden
    }
    if ($proc -and -not $proc.HasExited) {
        & taskkill.exe /PID $proc.Id /T /F | Out-Null
    }
    $null = Wait-Gone 40
}

# ---------------------------------------------------------------------------
if ($Method -eq 'global') {
    $prefixText = (Invoke-Native { & npm.cmd prefix -g } | Out-String).Trim()
    Write-Host "npm puts global packages in: $prefixText (its download cache: $((Invoke-Native { & npm.cmd config get cache } | Out-String).Trim()))"
}
Say "1. Install ($Method) into $Dir"
if ((Invoke-Setup 'install1' @() $firstInstaller) -ne 0) { Stop-Here 'The installer did not finish (see the logs above).' }
Check (Test-Path "$Dir\start-n8n.cmd") 'start-n8n.cmd was written'
Check (Test-Path "$Dir\README.txt") 'README.txt was written'
Check (Test-Path "$Dir\n8n-installer.ini") 'the install record was written'
Check (Test-Path "$Dir\unins000.exe") 'the uninstaller is there'
Check (Test-Path "$startMenu\Start n8n.lnk") 'the Start menu entry exists'
$entry = Get-UninstallEntry
Check ($null -ne $entry) 'Apps & features lists this install'
if ($entry) { Write-Host "  listed as: $($entry.DisplayName)  (version $($entry.DisplayVersion))" }
$record = if (Test-Path "$Dir\n8n-installer.ini") { Get-Content "$Dir\n8n-installer.ini" -Raw } else { '' }
Check ($record -match "method=$Method") "the record says method=$Method"
if ($Method -eq 'folder') {
    Check (Test-Path "$Dir\node\node.exe") 'Node.js is in the folder'
    Check (Test-Path "$Dir\node_modules\n8n\package.json") 'n8n is in the folder'
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    Check ($userPath -like "*$Dir\bin*") 'the n8n command folder was added to the PATH of the user'
}

Say '2. Start n8n and wait for it to answer'
$proc = Start-N8n
if (-not (Wait-Health $StartTimeoutSec)) {
    Get-Content (Join-Path $work 'n8n-out.log') -Tail 40 -ErrorAction SilentlyContinue
    Get-Content (Join-Path $work 'n8n-err.log') -Tail 40 -ErrorAction SilentlyContinue
    Stop-N8n $proc
    Stop-Here "n8n did not answer on port $Port within $StartTimeoutSec seconds."
}
Check $true "n8n answers on http://localhost:$Port/healthz"
# n8n answers /healthz a little before its web pages are ready (the page is a 404 for a few seconds), so wait for it.
$pageError = 'no answer yet'
$deadline = (Get-Date).AddSeconds($PageTimeoutSec)
$pageOk = $false
while (-not $pageOk -and (Get-Date) -lt $deadline) {
    try {
        $page = Invoke-WebRequest -Uri "http://localhost:$Port/" -UseBasicParsing -TimeoutSec 20
        if ($page.StatusCode -eq 200 -and $page.Content -match 'n8n') { $pageOk = $true }
        else { $pageError = "status $($page.StatusCode), and no n8n in the page" }
    }
    catch { $pageError = $_.Exception.Message }
    if (-not $pageOk) { Start-Sleep -Seconds 3 }
}
if ($pageOk) { Check $true 'the n8n web page loads' }
else { Check $false "the n8n web page loads (last answer: $pageError)" }

# The helper that the Start n8n shortcut uses to open the browser.
if (Test-Path "$Dir\support\wait-n8n.ps1") {
    $null = Invoke-Native { & "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "$Dir\support\wait-n8n.ps1" -Url "http://localhost:$Port" -TimeoutSec 20 }
    Check ($script:nativeExit -eq 0) 'wait-n8n.ps1 sees n8n running'
}

if ($dataDir) {
    $deadline = (Get-Date).AddSeconds(60)
    while (-not (Test-Path "$dataDir\config") -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 2 }
    Check (Test-Path "$dataDir\config") "n8n made its data folder ($dataDir)"
}

Say '3. Stop n8n'
Stop-N8n $proc
Check (-not (Test-Health)) 'n8n no longer answers'

if ($Method -eq 'folder') {
    Say '3b. The n8n command'
    if (Test-Path "$Dir\bin\n8n.cmd") {
        $v = (Invoke-Native { & $env:ComSpec /c "`"$Dir\bin\n8n.cmd`" --version" } | Out-String).Trim()
        Write-Host "  n8n --version printed: $v"
        Check ($v -match '\d+\.\d+\.\d+') 'the n8n command runs'
    }
    else { Write-Host '  (no n8n command was added in this run)' }
}

$marker = $null
if ($dataDir -and (Test-Path "$dataDir\config")) {
    $marker = (Get-FileHash "$dataDir\config" -Algorithm SHA256).Hash
}

# Its settings file is there to be changed by hand, and an update keeps it as it is. Up to version 0.3.1 an n8n inside Linux had
# its settings at the top of its start script, and an update from there moves them to the settings file.
$settings = "$Dir\n8n-env.cmd"
$byHand = 'rem Written by hand'
$settingsHash = $null
if ($Method -ne 'docker') {
    if (Test-Path $settings) {
        Add-Content -Path $settings -Value $byHand
        $settingsHash = (Get-FileHash $settings -Algorithm SHA256).Hash
    }
    else {
        $start = "$Dir\start-n8n.cmd"
        (Get-Content $start) -replace '^set "N8N_EXTRA="$', "`$0`r`n$byHand" | Set-Content $start
    }
}

$dataBefore = if ($dataDir) { Get-Hashes $dataDir } else { $null }

Say '4. Install again over the first install (an update); the data and the settings must stay'
if ((Invoke-Setup 'install2' @()) -ne 0) { Stop-Here 'The second install (update) did not finish.' }
$backups = @(Get-Backups)
Check ($backups.Count -eq 1) "there is a backup from before the update$(if ($backups.Count -eq 1) { ': ' + $backups[0].Name })"
if ($backups.Count -eq 1) {
    $unpacked = Join-Path $work 'unpacked'
    if (Test-Path $unpacked) { Remove-Item $unpacked -Recurse -Force }                  # from an earlier run on this computer
    New-Item -ItemType Directory -Path $unpacked | Out-Null
    $said = (Invoke-Native { & "$env:SystemRoot\System32\tar.exe" -xf "$($backups[0].FullName)\data.tar" -C $unpacked } | Out-String).Trim()
    Check ($script:nativeExit -eq 0) "tar.exe can unpack it$(if ($said) { " (it said: $said)" })"
    Check (Test-Path "$unpacked\.n8n\database.sqlite") 'the database of n8n is in it'
    if ($dataBefore) {
        $inBackup = Get-Hashes "$unpacked\.n8n"
        $different = @(@($dataBefore.Keys) + @($inBackup.Keys) | Sort-Object -Unique | Where-Object { $dataBefore[$_] -ne $inBackup[$_] })
        Check ($different.Count -eq 0) "its $($inBackup.Count) files are the same as those of the data$(if ($different.Count) { ' (not the same: ' + ($different -join ', ') + ')' })"
    }
}
if ($marker) {
    Check ((Get-FileHash "$dataDir\config" -Algorithm SHA256).Hash -eq $marker) 'the data (encryption key) is unchanged'
}
if ($settingsHash) {
    Check ((Get-FileHash $settings -Algorithm SHA256).Hash -eq $settingsHash) 'the settings file is unchanged'
}
elseif ($Method -ne 'docker') {
    Check ((Test-Path $settings) -and (Get-Content $settings) -contains $byHand) 'the settings were moved to the settings file'
}
if ($Method -eq 'folder') {
    $v = (Invoke-Native { & "$Dir\node\node.exe" --version } | Out-String).Trim()
    Write-Host "  Node.js in the folder: $v"
    Check ($v -match '^v24\.') 'the folder has Node.js 24'
    # An update from a version with another Node.js sets the old Node.js and n8n aside under these names.
    $old = @(Get-ChildItem -Path $Dir -Filter '*.old' -Force | ForEach-Object { $_.Name })
    Check ($old.Count -eq 0) "the previous Node.js and n8n are gone$(if ($old.Count) { ' (still there: ' + ($old -join ', ') + ')' })"
}
$proc = Start-N8n
Check (Wait-Health $StartTimeoutSec) 'n8n answers again after the update'

if ($Method -ne 'docker') {
    Say '4b. Install once more while n8n runs in its window'
    if ((Invoke-Setup 'install-running' @()) -ne 0) { Stop-Here 'The install over a running n8n did not finish.' }
    $log = Get-Content (Get-ChildItem $logDir -Filter 'install-*.log' | Sort-Object LastWriteTime | Select-Object -Last 1).FullName -Raw
    Check ($log -match 'n8n was stopped\.') 'the installer stopped n8n'
    Check ($log -notmatch 'Ending the process') 'n8n stopped by itself, so nothing had to end it'
    Check ($log -match '(?s)n8n was stopped\..*== Verifying the backup' -and @(Get-Backups).Count -eq 2) 'the data was backed up after that'
    Check ($proc.HasExited) 'the window of Start n8n is closed'
}
Stop-N8n $proc

Say '4c. Move the installation folder, then install again in the new place'
$from = $Dir
$startMenuBefore = $startMenu
$Dir = "$Dir-moved"
$startMenu = "$startMenu-moved"
Move-Item -Path $from -Destination $Dir
if ($Method -eq 'folder') { $dataDir = Join-Path $Dir '.n8n' }
if ((Invoke-Setup 'moved' @()) -ne 0) { Stop-Here 'The install in the new place did not finish.' }
Check ($null -ne (Get-UninstallEntry)) 'Apps & features lists the new folder'
Check ($null -eq (Get-UninstallEntry $from)) 'Apps & features no longer lists the previous folder'
Check (Test-Path "$startMenu\Start n8n.lnk") 'the Start menu entry exists'
Check (-not (Test-Path $startMenuBefore)) 'the previous Start menu folder is gone'
$uninstallers = @(Get-ChildItem -Path $Dir -Filter 'unins*.exe' | ForEach-Object { $_.Name })
Check (($uninstallers -join ' ') -eq 'unins000.exe') "there is one uninstaller ($($uninstallers -join ', '))"
Check (-not (Test-Path $from)) 'nothing is left in the previous place'
if ($marker) {
    Check ((Get-FileHash "$dataDir\config" -Algorithm SHA256).Hash -eq $marker) 'the data (encryption key) is unchanged'
}
if ($Method -eq 'folder') {
    $places = @([Environment]::GetEnvironmentVariable('Path', 'User') -split ';')
    Check ($places -contains "$Dir\bin") 'the PATH of the user has the new folder'
    Check ($places -notcontains "$from\bin") 'the PATH of the user no longer has the previous folder'
}
$proc = Start-N8n
Check (Wait-Health $StartTimeoutSec) 'n8n answers in the new place'
Stop-N8n $proc

Say '5. Uninstall and keep the data'
$code = Invoke-Uninstall @()
Check ($code -eq 0) "the uninstaller finished (exit code $code)"
Start-Sleep -Seconds 3
Check (-not (Test-Path "$startMenu\Start n8n.lnk")) 'the Start menu entry is gone'
Check ($null -eq (Get-UninstallEntry)) 'Apps & features no longer lists it'
Check (-not (Test-Path "$Dir\start-n8n.cmd")) 'start-n8n.cmd is gone'
if ($Method -eq 'folder') {
    Check (-not (Test-Path "$Dir\node")) 'Node.js is gone from the folder'
    Check (-not (Test-Path "$Dir\node_modules")) 'n8n is gone from the folder'
    $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
    Check (-not ($userPath -like "*$Dir\bin*")) 'the PATH of the user is clean again'
}
if ($Method -eq 'global') {
    $null = Invoke-Native { & npm.cmd ls -g n8n --depth=0 }
    Check ($script:nativeExit -ne 0) 'n8n is no longer installed in npm'
}
if ($dataDir) { Check (Test-Path "$dataDir\config") 'the data was kept' }
if ($Method -eq 'folder') {
    # Installing again into this folder must be possible without a question, so nothing but the data, its backups and the settings
    # may be left in it.
    $left = @(Get-ChildItem -Path $Dir -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
    Write-Host "  left in the folder: $($left -join ', ')"
    $others = @($left | Where-Object { @('.n8n', 'backups', 'n8n-env.cmd') -notcontains $_ })
    Check ($others.Count -eq 0) "nothing but the data, its backups and the settings is left in the folder$(if ($others.Count) { ' (also there: ' + ($others -join ', ') + ')' })"
}

Say '6. Install once more, then uninstall and delete the data'
if ((Invoke-Setup 'install3' @()) -ne 0) { Stop-Here 'The third install did not finish.' }
$code = Invoke-Uninstall @('/DELETEDATA=1')
Check ($code -eq 0) "the uninstaller finished (exit code $code)"
Start-Sleep -Seconds 3
if ($dataDir) { Check (-not (Test-Path $dataDir)) 'the data was deleted' }
$left = @(Get-ChildItem -Path $Dir -Force -ErrorAction SilentlyContinue | ForEach-Object { $_.Name })
Check (-not (Test-Path $Dir)) "the install folder is gone$(if ($left.Count) { ' (still in it: ' + ($left -join ', ') + ')' })"

Say 'Result'
if ($script:problems.Count -gt 0) {
    $script:problems | ForEach-Object { Write-Host "  FAILED: $_" }
    Show-Logs
    exit 1
}
Write-Host "All checks passed for the $Method install."
exit 0
