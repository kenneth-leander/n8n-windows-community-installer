# Walks the installer through every install option in test mode (/DRYRUN) and checks what it would have done.
#
# In test mode nothing is downloaded or installed: the installer only writes down which programs it would start.
# This is how the Docker and Linux (WSL2) installs are covered on GitHub's computers, which cannot run them for real.
# The uninstaller understands /DRYRUN too, so it is tried as well.
#
#   powershell -File installer\tests\Test-DryRun.ps1 -Installer .\n8n-Windows-Community-Installer.exe
# -Only runs the cases whose name matches a regular expression, for example -Only "^docker".
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Installer,
    [string]$Only = ''
)

$ErrorActionPreference = 'Stop'
$Installer = (Resolve-Path -Path $Installer).Path
$base = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }
$work = Join-Path $base ('n8n-dry-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$logDir = Join-Path $env:LOCALAPPDATA 'n8n-installer\logs'
$script:problems = @()
New-Item -ItemType Directory -Path $work -Force | Out-Null

function Check([bool]$ok, [string]$what) {
    if ($ok) { Write-Host "  ok    $what" }
    else { Write-Host "  FAIL  $what"; $script:problems += $what }
}

# Runs a block with an environment variable set (programs it starts get it too) and puts the old value back afterwards.
function Invoke-WithEnv([string]$name, [string]$value, [scriptblock]$block) {
    $saved = [Environment]::GetEnvironmentVariable($name, 'Process')
    [Environment]::SetEnvironmentVariable($name, $value, 'Process')
    try { & $block } finally { [Environment]::SetEnvironmentVariable($name, $saved, 'Process') }
}

# Writes the record that every install keeps about itself in its folder (n8n-installer.ini).
function Write-Record([string]$dir, [hashtable]$values) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $lines = @('[install]') + @($values.Keys | ForEach-Object { "$_=$($values[$_])" })
    Set-Content -Path (Join-Path $dir 'n8n-installer.ini') -Value $lines -Encoding ascii
}

# Runs a block while there are other installs of this installer on the computer, as far as Setup can tell: for each one its
# entry in Windows Settings, Apps (Title, Date), and the record in its folder (Record). Without a Record there is no folder,
# unless it has to be there without one (NoRecord). Dir puts the install in another place.
function Invoke-WithInstalls([object[]]$installs, [scriptblock]$block) {
    $keys = @()
    try {
        foreach ($install in $installs) {
            $n = if ($keys.Count) { "-$($keys.Count + 1)" } else { '' }
            $dir = if ($install.Dir) { $install.Dir } else { Join-Path $work "other-install$n" }
            $key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{3E8EFF73-81C1-46E7-B2C0-1D0164C986A5}-other$($n)_is1"
            $keys += $key
            if ($install.Record) { Write-Record $dir $install.Record }
            elseif ($install.NoRecord) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
            New-Item -Path $key -Force | Out-Null
            Set-ItemProperty -Path $key -Name 'InstallLocation' -Value "$dir\"
            if ($install.Title) {
                Set-ItemProperty -Path $key -Name 'DisplayName' -Value $install.Title
                Set-ItemProperty -Path $key -Name 'InstallDate' -Value $install.Date
            }
        }
        & $block
    }
    finally {
        foreach ($key in $keys) {
            Remove-Item -Path $key -Force -ErrorAction SilentlyContinue
        }
        Remove-Item -Path (Join-Path $work 'other-install*') -Recurse -Force
    }
}
function Invoke-WithOtherInstall([hashtable]$record, [scriptblock]$block) { Invoke-WithInstalls @(@{ Record = $record }) $block }

# The entry of an install folder in Windows Settings, Apps.
function Get-UninstallEntry([string]$dir) {
    $root = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'
    if (-not (Test-Path $root)) { return $null }
    foreach ($key in Get-ChildItem $root) {
        $item = Get-ItemProperty -Path $key.PSPath
        if ($item.InstallLocation -and ($item.InstallLocation.TrimEnd('\') -ieq $dir.TrimEnd('\'))) { return $item }
    }
    return $null
}

# Runs a program, waits for it, and returns its exit code and what it wrote in its own log (empty if none).
# $waitFor, when given, is a script block that says when the program has really finished (the uninstaller hands over
# to a second process, so waiting for the first one is not always enough).
function Invoke-Logged([string]$exe, [string[]]$arguments, [string]$logPrefix, [scriptblock]$waitFor = $null) {
    $known = @()
    if (Test-Path $logDir) { $known = @(Get-ChildItem $logDir -Filter '*.log' | ForEach-Object { $_.Name }) }
    $p = Start-Process -FilePath $exe -ArgumentList $arguments -Wait -PassThru
    if ($waitFor) {
        $deadline = (Get-Date).AddSeconds(60)
        while (-not (& $waitFor) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
    }
    $text = ''
    if (Test-Path $logDir) {
        $file = Get-ChildItem $logDir -Filter "$logPrefix-*.log" | Where-Object { $known -notcontains $_.Name } |
            Sort-Object LastWriteTime | Select-Object -Last 1
        if ($file) { $text = Get-Content -Path $file.FullName -Raw }
    }
    Start-Sleep -Seconds 1      # the next log gets a file name of its own (the names count seconds)
    return [pscustomobject]@{ ExitCode = $p.ExitCode; Log = $text }
}

# The text of a file that the installer would write, as /SHOWFILES puts it in the log. '' when it would not write the file.
function Get-ShownFile([string]$log, [string]$name) {
    if ($log -match "(?s)--- $([regex]::Escape($name)) would contain:\r?\n(.*?)\r?\n--- end of ") { return $Matches[1] }
    return ''
}

# What is still in the folder after an uninstall. (The uninstaller deletes itself last, a moment after it has ended. New-Uninstaller makes the other ones.)
function Get-Left([string]$dir) {
    return @(Get-ChildItem -Path $dir -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike 'unins0??.*' } | ForEach-Object { $_.Name } | Sort-Object)
}

# The uninstaller of another entry in Windows Settings, as a folder has it that was moved or copied. In unins000.dat a text of 64 bytes comes first,
# and then the ID of the installation: the name of that entry without _is1.
function New-Uninstaller([string]$dir, [string]$id, [string]$name = 'unins000') {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $bytes = New-Object byte[] 448
    [Text.Encoding]::ASCII.GetBytes('Inno Setup Uninstall Log (b)').CopyTo($bytes, 0)
    [Text.Encoding]::ASCII.GetBytes("{3E8EFF73-81C1-46E7-B2C0-1D0164C986A5}-$id").CopyTo($bytes, 64)
    [IO.File]::WriteAllBytes((Join-Path $dir "$name.dat"), $bytes)
    Set-Content -Path (Join-Path $dir "$name.exe") -Value 'test'
}

function Test-Left([string]$dir, [string[]]$names) {
    $there = (Get-Left $dir) -join ', '
    Check ($there -eq (($names | Sort-Object) -join ', ')) "only this is left in the folder: $($names -join ', ') (there is: $there)"
}

# One try: install in test mode, check the exit code and the log, then uninstall in test mode and check that too.
#   -InstallArgs      the switches that choose the install option and its settings
#   -ExpectExit       the exit code Setup has to end with (non-zero means it has to refuse or fail, so no uninstall follows)
#   -ExpectInLog      pieces of text (regular expressions) the install log has to contain
#   -ExpectNotInLog   pieces of text it must not contain
#   -UninstallArgs    extra switches for the uninstaller, like /DELETEDATA=1
#   -UninstallIn      pieces of text the uninstall log has to contain (-UninstallNotIn: must not contain)
#   -PreCreate        files to put in the install folder first (paths inside it), like a folder that is not empty
#   -N8nThere         the version that the package.json of the n8n in the folder says, like 2.46.6
#   -InUse            a file in the install folder that is open in another program. The uninstaller cannot delete it, so it has
#                     to say so, end with an error code and stay in the list of installed apps. It then runs once more.
#   -Record           what the install record in the folder says first, like a folder that has an install
#   -Leftovers        what an earlier run could not delete: the lines of the part [leftovers] of that record
#   -First            the switches of an install into the same folder that comes first, also in test mode. It gives the folder its
#                     record and its entry in Windows Settings, so that Setup finds an n8n there. When Setup has to refuse the
#                     second one, the first one has to be whole after it, and is uninstalled
#   -MovedFrom        the folder was in another place before. It has the uninstaller from there, and this is the ID in it: 'other' for the
#                     first one of Invoke-WithInstalls. Test mode leaves that uninstaller alone, so the new one gets the next number
#   -Settings         the text of the settings file (n8n-env.cmd) in the folder, as a person may have changed it
#   -StartScript      the text of start-n8n.cmd in the folder: up to version 0.3.1 the settings for WSL2 were in there
#   -DotEnv           the text of .env in the folder: the settings of an n8n in Docker, as a person may have changed them
#   -Names            what Docker says about the names: for 'container n8n', 'volume n8n_data', 'project' and so on the answer
#                     of docker-names.ps1. A name that is not in there is free
#   -Made             what docker-settings.ps1 says about a container that Docker Compose did not make (see New-Made)
#   -StopShortcut     the Start menu has an entry "Stop n8n" (-NoFilesShortcut: it has none for "n8n files")
#   -NoDir            leave out /DIR=, so that Setup suggests a folder (only for a case that Setup has to refuse) or finds the
#                     one of the n8n that it updates
#   -GoesTo           the folder next to it that n8n goes into, because Setup has suggested it in place of the one of the case
#   -ExpectFile       files that the installer would write, with their whole text. '' means that it must leave the file alone
#   -KeepInFolder     files (paths inside the folder) that must still be there after the install, as test mode changes nothing
#   -Left             what must still be in the folder after the uninstall, and nothing else. Without it the folder has to be gone,
#                     except for the settings file of -Settings, as that stays with the data
#   -AfterUninstall   a script block that runs when the uninstaller is done, in place of that check; it gets the install folder
function Test-Case {
    param(
        [string]$Name,
        [string[]]$InstallArgs,
        [int]$ExpectExit = 0,
        [string[]]$ExpectInLog = @(),
        [string[]]$ExpectNotInLog = @(),
        [string[]]$UninstallArgs = @(),
        [string[]]$UninstallIn = @(),
        [string[]]$UninstallNotIn = @(),
        [string[]]$BlockedArgs = @(),
        [string[]]$BlockedIn = @(),
        [string[]]$BlockedNotIn = @(),
        [string[]]$PreCreate = @(),
        [string]$N8nThere = '',
        [string]$InUse = '',
        [hashtable]$Record = @{},
        [string[]]$Leftovers = @(),
        [string[]]$First = @(),
        [string]$MovedFrom = '',
        [string]$Settings = '',
        [string]$StartScript = '',
        [string]$DotEnv = '',
        [hashtable]$Names = @{},
        [hashtable]$Made = @{},
        [hashtable]$ExpectFile = @{},
        [string[]]$KeepInFolder = @(),
        [string[]]$Left = @(),
        [scriptblock]$AfterUninstall = $null,
        [scriptblock]$CheckLog = $null,
        [switch]$StopShortcut,
        [switch]$NoFilesShortcut,
        [switch]$NoDir,
        [string]$GoesTo = '',
        [string]$DryRunSwitch = '/DRYRUN'
    )
    if ($Only -and $Name -notmatch $Only) { return }
    Write-Host ''
    Write-Host "=== $Name"
    $problemsBefore = $script:problems.Count
    $dir = Join-Path $work $Name
    $silent = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-')
    if ($MovedFrom) { New-Uninstaller $dir $MovedFrom }
    if ($First) {
        $r = Invoke-Logged $Installer ($silent + @('/DRYRUN', "/DIR=`"$dir`"") + $First) 'install'
        Check ($r.ExitCode -eq 0) "the first install ended with exit code 0 (it was $($r.ExitCode))"
    }
    foreach ($relative in $PreCreate) {
        $path = Join-Path $dir $relative
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        Set-Content -Path $path -Value 'test'
    }
    if ($N8nThere) { Set-Content -Path (Join-Path $dir 'node_modules\n8n\package.json') -Value "{ ""name"": ""n8n"", ""version"": ""$N8nThere"" }" -Encoding ascii }
    if ($Record.Count -gt 0) { Write-Record $dir $Record }
    if ($Leftovers) { Add-Content -Path (Join-Path $dir 'n8n-installer.ini') -Encoding ascii -Value (@('[leftovers]') + @(1..$Leftovers.Count | ForEach-Object { "$_=$($Leftovers[$_ - 1])" })) }
    if ($Settings) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir 'n8n-env.cmd'), $Settings)
    }
    if ($StartScript) { [IO.File]::WriteAllText((Join-Path $dir 'start-n8n.cmd'), $StartScript) }
    if ($DotEnv) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $dir '.env'), $DotEnv)
    }
    if ($Names.Count) {
        $file = Join-Path $work "$Name-names.ini"
        $lines = foreach ($part in $Names.Keys) { "[$part]"; foreach ($k in $Names[$part].Keys) { "$k=$($Names[$part][$k])" } }
        Set-Content -Path $file -Value $lines -Encoding ascii
        $InstallArgs += "/FAKENAMES=$file"
    }
    if ($Made.Count) {
        $file = Join-Path $work "$Name-made.ini"
        $lines = foreach ($part in $Made.Keys) { "[$part]"; foreach ($k in $Made[$part].Keys) { "$k=$($Made[$part][$k])" } }
        Set-Content -Path $file -Value $lines -Encoding ascii
        $InstallArgs += "/FAKEMADE=$file"
    }
    $setupArgs = $silent + @($DryRunSwitch, '/SHOWFILES') + $InstallArgs
    if (-not $NoDir) { $setupArgs += "/DIR=`"$dir`"" }
    $r = Invoke-Logged $Installer $setupArgs 'install'
    if ($GoesTo) { $dir = Join-Path $work $GoesTo }
    Check ($r.ExitCode -eq $ExpectExit) "the installer ended with exit code $ExpectExit (it was $($r.ExitCode))"
    foreach ($pattern in $ExpectInLog) { Check ($r.Log -match $pattern) "the log says: $pattern" }
    foreach ($pattern in $ExpectNotInLog) { Check ($r.Log -notmatch $pattern) "the log does not say: $pattern" }
    if ($CheckLog) { & $CheckLog $r.Log }
    foreach ($file in $ExpectFile.Keys) {
        if ($ExpectFile[$file] -eq '') { Check ($r.Log -notmatch "would write [^\r\n]*\\$([regex]::Escape($file))\s") "it leaves $file alone"; continue }
        $same = (Get-ShownFile $r.Log $file) -ceq $ExpectFile[$file]
        Check $same "$file gets the right text"
        if (-not $same) { Write-Host "--- $file should contain ---"; Write-Host $ExpectFile[$file] }
    }
    # The files the installer would write (start script, readme, ...) have every @@MARKER@@ of their template filled in.
    Check ($r.Log -notmatch '@@[A-Z0-9_]+@@') 'no @@MARKER@@ is left in the files it would write'
    if ($ExpectExit -eq 0) {
        $start = Get-ShownFile $r.Log 'start-n8n.cmd'
        Check ($start -ne '') 'the start script is written'
        foreach ($shown in [regex]::Matches($r.Log, '(?s)--- (\S+\.cmd) would contain:(.*?)--- end of \1')) {
            $file = $shown.Groups[1].Value
            # "call" reads its line twice. That spoils the name of a folder with a % or a ^ in it.
            Check ($shown.Groups[2].Value -notmatch '(?mi)^\s*call\s+"') "$file hands no path to call"
            # In "My n8n\start-n8n.cmd", typed with the quotes, Windows works %~dp0 out anew each time, from the current folder.
            Check ($shown.Groups[2].Value -notmatch '(?mis)^\s*(cd|pushd) [^\r\n]*%~dp0[^\r\n]*\r?$.*%~dp0') "$file does not ask for its folder again after going there"
            # Windows shows a 32-bit program, and every script that it starts, another System32 without wsl.exe and another %ProgramFiles%.
            if ($r.Log -match '(?m)^Method: (docker|wsl) ') {
                Check ($shown.Groups[2].Value -notmatch '(?i)"%SystemRoot%\\System32\\|%ProgramFiles%') "$file finds the 64-bit programs, also when a 32-bit program starts it"
            }
        }
        # (A backslash before the closing quote would make the quote part of the folder.)
        if ($r.Log -match '(?m)^Method: docker ') {
            # The settings are in .env, and Docker Compose reads that itself, in the folder of compose.yml. A variable of Windows
            # with the name of one of its lines would win, so the scripts take those away first. Then they look for docker.exe.
            $goesThere = '(?ms)^cd /d "%~dp0"\r?$.*^for %%V in \((?=[^)]*\bCOMPOSE_FILE\b)(?=[^)]*\bHOST_PORT\b)[A-Z0-9_ ]+\) do set "%%V="\r?$.*^' +
                'if not defined N8N_DOCKER for %%D in \("%ProgramW6432%\\Docker\\Docker" "%LOCALAPPDATA%\\Programs\\DockerDesktop"\) do [^\r\n]+\r?$.*^'
            Check ($start -match ($goesThere + 'docker compose up -d%N8N_FIRST%\r?$')) 'the start script has Docker Compose start n8n with the settings in .env'
            Check ((Get-ShownFile $r.Log 'stop-n8n.cmd') -match ($goesThere + 'docker compose stop\r?$')) 'the stop script has Docker Compose stop n8n'
            Check ($start -match '(?m)^[^\r\n]*(?<!N8N_NO_BROWSER start.*)wait-n8n\.ps1" -Compose "%CD%\\\." -CheckUpdates "%CD%\\\." %N8N_OPEN%\r?$') `
                'the start script waits for n8n and looks for newer versions, also when it opens no browser'
            # Nobody keeps this window open once n8n is there, so the sandbox of its Assistant starts before that. A download for it waits.
            Check ($start -match ('(?ms)^docker compose up -d%N8N_FIRST%\r?$.*^if defined N8N_SANDBOX docker compose up -d --pull never%N8N_SANDBOX% >nul 2>nul\r?$.*' +
                    'wait-n8n\.ps1" .*^docker compose up -d%N8N_SANDBOX%\r?$.*wait-sandbox\.ps1" -Compose "%CD%\\\."\r?$')) `
                'the start script starts the sandbox after n8n, and downloads it only when n8n runs'
            Check ($start -match '(?m)^for %%P in \(sandbox-certs sandbox-api sandbox-runner-1 sandbox-searxng\) do ') 'the start script knows the parts of the sandbox'
            Check ($r.Log -notmatch 'docker run -d|would write [^\r\n]*\\n8n-env\.cmd') 'nothing is left of the old way to start the container'
        }
        else {
            Check ($start -match '(?m)^cd /d "%~dp0"\r?\ncall \.\\n8n-env\.cmd\r?$') 'the start script reads the settings file'
            if ($r.Log -match '(?m)^Method: (?!docker)\S+\s+Port: (\d+)') {
                Check ($start -match "(?m)^call \.\\n8n-env\.cmd\r?\nrem [^\r\n]*\r?\nif not defined N8N_PORT set ""N8N_PORT=$($Matches[1])""\r?$") 'the start script knows the port when the settings file has no line for it'
            }
            Check ($start -match '(?m)^[^\r\n]*(?<!N8N_NO_BROWSER start.*)wait-n8n\.ps1" -Url "[^"]+" -CheckUpdates "[^"]*[^"\\]" %N8N_OPEN%\r?$') `
                'the start script looks for newer versions, also when it opens no browser'
        }
        # n8n takes a closed window for a crash.
        Check ($r.Log -notmatch '(?i)(?<!Press any key to )clos(e|ing) (this|that|the) window') 'no text tells people to close the window to stop n8n'
    }
    foreach ($relative in $KeepInFolder) { Check (Test-Path (Join-Path $dir $relative)) "still in the folder: $relative" }
    if ($script:problems.Count -gt $problemsBefore -and $r.Log) {
        Write-Host '--- install log ---'
        Write-Host $r.Log
    }
    if (($ExpectExit -ne 0 -and -not $First) -or ($ExpectExit -eq 0 -and $r.ExitCode -ne 0)) { return }

    $uninstaller = (Get-ChildItem -Path $dir -Filter 'unins0*.exe' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1).Name
    Check ([bool]$uninstaller) 'the uninstaller is there'
    Check ($null -ne (Get-UninstallEntry $dir)) 'Apps & features lists it'
    $menu = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\$(Split-Path -Leaf $dir)"
    foreach ($item in 'Start n8n.lnk', 'Open n8n.url', 'n8n settings.lnk', 'Update n8n.lnk', 'Read me.lnk', 'Uninstall n8n.lnk') {
        Check (Test-Path (Join-Path $menu $item)) "the Start menu has: $item"
    }
    # (In the file of a shortcut a text can start at an odd place.)
    $link = Join-Path $menu 'Update n8n.lnk'
    $bytes = if (Test-Path $link) { [IO.File]::ReadAllBytes($link) } else { [byte[]](0, 0) }
    $text = [Text.Encoding]::Unicode.GetString($bytes) + [Text.Encoding]::Unicode.GetString($bytes, 1, $bytes.Length - 1)
    Check ($text -match 'n8n-Windows-Community-Installer\.exe' -and $text -match "/UPDATE=`"[^`"]+\\$([regex]::Escape((Split-Path -Leaf $dir)))`"") `
        'Update n8n starts Setup for this installation'
    if ($ExpectExit -eq 0) {
        Check ($r.Log -match '\(dry run\) would copy [^\r\n]+\.exe to [^\r\n]+\\n8n-installer\\n8n-Windows-Community-Installer\.exe\r?\n') 'a copy of Setup is kept'
    }
    Check ((Test-Path (Join-Path $menu 'Stop n8n.lnk')) -eq [bool]$StopShortcut) "the Start menu has a Stop n8n entry: $([bool]$StopShortcut)"
    Check ((Test-Path (Join-Path $menu 'n8n files.lnk')) -ne [bool]$NoFilesShortcut) "the Start menu has an n8n files entry: $(-not $NoFilesShortcut)"
    # Start n8n writes down when it last looked for newer versions.
    Set-Content -Path "$dir\support\last-update-check.txt" -Value '2026-12-22T05:00:00Z'
    $uninstallArgs = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/DRYRUN') + $UninstallArgs
    if ($InUse) {
        $path = Join-Path $dir $InUse
        New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
        $open = [IO.File]::Open($path, 'Create', 'ReadWrite', 'None')
        try { $u = Invoke-Logged "$dir\$uninstaller" $uninstallArgs 'uninstall' } finally { $open.Close() }
        Check ($u.ExitCode -ne 0) "with a file in use the uninstaller ends with an error code (it was $($u.ExitCode))"
        Check ($u.Log -match ('Warning: Could not be removed: ' + [regex]::Escape($path))) "the uninstall log says that it could not remove: $InUse"
        Check ($null -ne (Get-UninstallEntry $dir)) 'Apps & features still lists it'
    }
    if ($BlockedArgs) {
        $u = Invoke-Logged "$dir\$uninstaller" ($BlockedArgs + $uninstallArgs) 'uninstall'
        Check ($u.ExitCode -ne 0) "the uninstaller that cannot do its work ends with an error code (it was $($u.ExitCode))"
        foreach ($pattern in $BlockedIn) { Check ($u.Log -match $pattern) "that uninstall log says: $pattern" }
        foreach ($pattern in $BlockedNotIn) { Check ($u.Log -notmatch $pattern) "that uninstall log does not say: $pattern" }
        Check ($null -ne (Get-UninstallEntry $dir)) 'Apps & features still lists it'
    }
    $u = Invoke-Logged "$dir\$uninstaller" $uninstallArgs 'uninstall' { $null -eq (Get-UninstallEntry $dir) }
    Check ($u.ExitCode -eq 0) "the uninstaller ended with exit code 0 (it was $($u.ExitCode))"
    foreach ($pattern in $UninstallIn) { Check ($u.Log -match $pattern) "the uninstall log says: $pattern" }
    foreach ($pattern in $UninstallNotIn) { Check ($u.Log -notmatch $pattern) "the uninstall log does not say: $pattern" }
    Check ($null -eq (Get-UninstallEntry $dir)) 'Apps & features no longer lists it'
    Check (-not (Test-Path "$dir\n8n-installer.ini")) 'the install record is gone'
    Check (-not (Test-Path $menu)) 'the Start menu entries are gone'
    if (-not $Left -and $Settings -and $UninstallArgs -notcontains '/DELETEDATA=1') { $Left = @('n8n-env.cmd') }
    if ($AfterUninstall) { & $AfterUninstall $dir }
    elseif ($Left) { Test-Left $dir $Left }
    else { Check (-not (Test-Path $dir)) "the install folder is gone (there is: $((Get-Left $dir) -join ', '))" }
    if ($script:problems.Count -gt $problemsBefore -and $u.Log) {
        Write-Host '--- uninstall log ---'
        Write-Host $u.Log
    }
}

# The settings file of every install option can switch the check for newer versions off, and /CHECKUPDATES=0 does it from the start.
$settingsWith = '(?s)--- n8n-env\.cmd would contain:(?:(?!--- end of ).)*'
$checkOn = $settingsWith + 'set "N8N_CHECK_UPDATES=1"'
$checkOff = $settingsWith + 'set "N8N_CHECK_UPDATES=0"'
# Without this n8n takes the times of scheduled workflows for New York times.
$timeZone = $settingsWith + 'set "GENERIC_TIMEZONE=[A-Za-z_/-]+"'
# The Read me says how to update, where the backups are and how to go back to one, how to copy the data, and what an n8n without
# Docker does not have.
$readme = '(?s)--- README\.txt would contain:(?:(?!--- end of ).)*'
$further = '(?:(?!--- end of ).)*'
$howToUpdateDocker = $readme + '\n   [^\r\n]*\\backups\r?\n' + $further + 'select "Restore a backup"\.' + $further + 'Manual backup: stop n8n, then copy the complete data location\.' + $further + '1\. Select "Update n8n" in the Start menu\.' + $further + '\\\.env\r?\n +N8N_CHECK_UPDATES=0\r?\n'
$howToUpdate = $howToUpdateDocker.Replace('\\\.env', '\\n8n-env\.cmd').Replace(' +N8N_CHECK_UPDATES=0', ' +set "N8N_CHECK_UPDATES=0"')
$limits = $readme + '\nKNOWN LIMITATIONS\r?\n(?:(?!--- end of ).)*uses\s+n8n\s+v2,\s+because\s+n8n\s+v3\s+is\s+available\s+for\s+Docker\s+only(?:(?!--- end of ).)*until\s+at\s+least\s+December\s+1,\s+2027(?:(?!--- end of ).)*Python'
$limits += $further + 'select\s+"Move to Docker"\.' + $further + '\nUPDATES\r?\n' + $further + 'To install it, run the installer and select\r?\n"Move to Docker"\.\r?\n'
# And what the entries "n8n settings" and "n8n files" of the Start menu open.
$itsSettings = $readme + '"n8n settings" in the Start menu opens [^\r\n]*:\r?\n\r?\n   [^\r\n]*\\n8n-env\.cmd\r?\n'
$opensFiles = $readme + '\("n8n files" in the Start\r?\nmenu\):\r?\n\r?\n   {0}\r?\n'
$filesHere = $opensFiles -f '[A-Z]:\\[^\r\n]*\\\.n8n-files'
# In Docker: what Code nodes can run, the name of this computer, and the command that copies the data.
$codeInDocker = $readme + 'Code nodes support JavaScript and Python and run in a separate container\.' + $further + 'host\.docker\.internal'
$copyDocker = $readme + '\n   docker cp {0}:{1} "%USERPROFILE%\\n8n-copy"\r?\n\r?\nUse a new folder name for each copy\.\r?\n'
$upTo3 = $readme + 'To install n8n v3, select\r?\n"Upgrade to n8n v3"\.'
$zoneInReadme = $readme + 'Line for\r?\nthe time zone of this computer:\r?\n\r?\n +set "GENERIC_TIMEZONE=[A-Za-z_/-]+"\r?\n'
# n8n's own message about a new version leads to the README of this installer. An address that the person set stays.
$ownLink = '(?m)^if not defined N8N_VERSION_NOTIFICATIONS_INFO_URL set "N8N_VERSION_NOTIFICATIONS_INFO_URL=https://github\.com/kenneth-leander/n8n-windows-community-installer#update-n8n"\r?$'

# The message at the end of an install that failed or was canceled.
$logPlace = '\r?\n\r?\nLog file:\r?\n.:\\.*\\install-[^\r\n]*\.log\r?\n'
function Get-LastMessage([string]$title, [string]$text) { return "(?s)\r?\nThe last message: $title\r?\n$text$logPlace" }

# The tooltip of an option, of a box and of a reason is on a line of its own below it.
$tip = '\r?\n      Tooltip: '
# The page "Additional Options" is in the log too: [x] is ticked, [ ] is not, and [-] is greyed out, with the reason.
$nodesBox = ' Allow unverified community nodes: Unverified nodes are not reviewed by n8n and have full access to the system that runs n8n\.\s*$'
$boxOn = '(?m)^  \[x\]' + $nodesBox
$boxOff = '(?m)^  \[ \]' + $nodesBox
$nodesOn = $settingsWith + 'set "N8N_UNVERIFIED_PACKAGES_ENABLED=true"'
$nodesOff = $settingsWith + 'set "N8N_UNVERIFIED_PACKAGES_ENABLED=false"'
$commandBox = '(?m)^  \[{0}\] Add n8n to PATH{1}\s*$'

# The settings of n8n in Docker are in .env. This gives a pattern for each of these lines of it.
function Get-EnvLines([string[]]$lines) {
    foreach ($line in $lines) { '(?s)--- \.env would contain:(?:(?!--- end of ).)*?\n' + [regex]::Escape($line) + '\r?\n' }
}

# --- the first page ----------------------------------------------------------
# A silent install shows no page, so the log says what stands on it: (o) is chosen, ( ) can be chosen, (-) is greyed out.
# /FAKEUPDATES= is a file with the pretend answer of check-updates.ps1; its sections 1, 2 and so on belong to the installs
# in the order of the list. /PORT=1 is refused right after the page, so nothing is installed.
$docker2 = @{ Title = 'n8n Windows Community Installer (Docker, port 5678, folder n8n-docker)'; Date = '20261220'
    Record = @{ method = 'docker'; port = '5678'; n8n_version = '2.46.6'; docker_name = 'n8n'; docker_volume = 'n8n_data' } }
$ownFolder = @{ Title = 'n8n (Windows, in its own folder, port 5690, folder flows)'; Date = '20261221'
    Record = @{ method = 'folder'; port = '5690'; n8n_version = '2.46.6'; node_version = 'v24.11.0' } }
$userAccount = @{ Title = 'n8n (npm global install, port 5678, folder n8n-global)'; Date = '20261220'
    Record = @{ method = 'global'; port = '5678'; n8n_version = '2.46.6' } }
$linux = @{ Title = 'n8n (WSL2 (Linux inside Windows), port 5678, folder n8n-wsl)'; Date = '20261220'
    Record = @{ method = 'wsl'; port = '5678'; n8n_version = '2.46.6'; wsl_distro = 'Ubuntu'; wsl_binpath = '/usr/bin' } }
$allReady = @('/FAKEDOCKER=ready', '/FAKENODE=24.11.0', '/FAKEWSL=Ubuntu|2|Running')
$ownNewest = @{ state = 'same'; newest = '0.3.2' }
$update = @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }

# Writes a pretend answer (the part about the installer, then one for each install) and returns the switch that hands it over.
function Set-Answer([string]$name, [object[]]$answer, [hashtable]$download = @{}, [hashtable]$n8n = @{}) {
    $file = Join-Path $work "$name.ini"
    $lines = @(for ($i = 0; $i -lt $answer.Count; $i++) {
        "[$(if ($i) { $i } else { 'installer' })]"
        foreach ($k in $answer[$i].Keys) { "$k=$($answer[$i][$k])" }
    })
    if ($download.Count) { $lines += @('[download]') + @(foreach ($k in $download.Keys) { "$k=$($download[$k])" }) }
    if ($n8n.Count) { $lines += @('[n8n]') + @(foreach ($k in $n8n.Keys) { "$k=$($n8n[$k])" }) }
    Set-Content -Path $file -Value $lines -Encoding ascii
    return "/FAKEUPDATES=$file"
}

$foundVersions = @{ npm = '2.50.17'; docker2 = '2.50.18'; docker3 = '3.6.8' }
function Test-Page([string]$Name, [object[]]$Installs, [object[]]$Answer, [string[]]$Says, [string[]]$SaysNot = @(), [string[]]$With = $allReady, [hashtable]$n8n = @{}) {
    if ($Only -and $Name -notmatch $Only) { return }
    Invoke-WithInstalls $Installs {
        # A page that has no room for everything says so in the log.
        Test-Case -Name $Name -InstallArgs (@('/PORT=1', (Set-Answer $Name $Answer -n8n $n8n)) + $With) -ExpectExit 1 -ExpectInLog $Says -ExpectNotInLog ($SaysNot + 'Insufficient space on the page')
    }
}
$page = '(?m)^The first page: '
$newPage = "$($page)Select Installation Type\r?\n  Express install uses the default settings\.\r?\n"
$dockerTip = $tip + 'Runs n8n and its task runner with Docker Compose\. Code nodes support JavaScript and Python\.'
$dockerRuns = ' Detected: Docker version 29\.1\.0\.\s*$'
$withDocker = ' Express install: Docker \(recommended\): Installs n8n v3\.'
$plainPage = "$newPage(?:.*\r?\n)*?  \(o\)$withDocker$dockerTip$dockerRuns"
$withoutDocker = ' Express install: npm folder install: Installs n8n v2\. n8n v2 is supported until at least December 1, 2027\.' + $tip +
    'Includes Node\.js v24\. No prerequisites\. Does not affect other Node\.js installations\. Can be migrated to Docker later\.\s*$'
$customFirst = '(?m)^  \( \) Custom install: Select the install option, folder, port and other settings\.' + $tip + 'Install options: Docker, npm folder install, npm global install, WSL2\.\s*$'
$n8nIsThere = "$($page)n8n Is Already Installed\r?\n  Select an operation\. Existing data is backed up first\.\s*$"
$stays = 'settings, workflows and credentials are preserved\.\s*$'
$isUpdate = '(?m)^  \(o\) Update n8n \(recommended\): Update available: n8n version 2\.50\.17 \(installed version: 2\.46\.6\) Settings and data are preserved\.' + $tip + 'The install option, folder, port '
$custom = '(?m)^  \( \) Custom install: Installs an additional instance of n8n\.' + $tip + 'The existing installation is not changed\. The install option, folder, port and other settings can be selected\.\s*$'
$greyedOut = '(?m)^  \(-\) Update n8n: '
# The names of the first two are those of version 0.3.1. The page has them with the names that the install options have now. The third is the name of today,
# with the name of this installer. On the page it is only n8n.
$ownFolderNow = 'n8n \(npm folder install, port 5690, folder flows\)'
$linuxNow = 'n8n \(WSL2, port 5678, folder n8n-wsl\)'
$docker2Now = 'n8n \(Docker, port 5678, folder n8n-docker\)'

Test-Page 'page-nothing-installed' @() @($ownNewest) -Says @($plainPage, ('(?m)^  \( \)' + $withoutDocker), $customFirst) `
    -SaysNot @('Update n8n', 'Restore a backup', 'Installer update available', 'check for installer updates')
# When Docker cannot be used the first choice is greyed out and says why, and the second one is chosen. (Setup installs a Docker Desktop that
# is missing: see page-no-docker.)
$noDocker = '(?m)^  \(-\)' + $withDocker + ' '
$goesWithout = @($newPage, ('(?m)^  \(o\)' + $withoutDocker), $customFirst)
Test-Page 'page-no-docker-compose' @() @($ownNewest) -With @('/FAKEDOCKER=nocompose', '/FAKESYSTEM=build=19044') `
    -Says ($goesWithout + ($noDocker + 'Docker Compose is not installed\. The latest version of Docker Desktop requires Windows 10 version 22H2 or Windows 11 version 23H2 or later\. ' +
        'Install the latest Windows updates, then run Setup again\.' + $dockerTip + '\s*$'))
# Setup starts Docker Desktop itself (see page-starts-docker). It cannot do that for a docker.exe without Docker Desktop: /FAKEDESKTOP=none.
$notRunning = 'Docker Desktop is not running\. Start Docker Desktop, then click Check again\.'
Test-Page 'page-docker-not-ready' @() @($ownNewest) -With @('/FAKEDOCKER=stopped', '/FAKEDOCKERMSG="the pipe docker_engine was not found"', '/FAKEDESKTOP=none') `
    -Says ($goesWithout + ($noDocker + $notRunning + $dockerTip + $tip + 'Error: the pipe docker_engine was not found\.\s*$'))
Test-Page 'page-docker-no-answer' @() @($ownNewest) -With @('/FAKEDOCKER=timeout', '/FAKEDOCKERMSG="No response within 15 seconds."', '/FAKEDESKTOP=none') `
    -Says ($goesWithout + ($noDocker + 'Docker Desktop is not responding\. Wait until Docker Desktop is running, or restart it, then click Check again\.' + $dockerTip + $tip + 'No response within 15 seconds\.\s*$'))
Test-Page 'page-docker-for-windows' @() @($ownNewest) -With @('/FAKEDOCKER=windows', '/FAKEDESKTOP=none') `
    -Says ($goesWithout + ($noDocker + 'Docker Desktop is using Windows containers\. Switch to Linux containers, then click Check again\.' + $dockerTip + $tip + 'n8n requires Linux containers\.\s*$'))
# An error that is no state with a name stays on the page in Docker's own words. A long one is cut there, and the tooltip has all of it.
Test-Page 'page-docker-error' @() @($ownNewest) -With @('/FAKEDOCKER=failed', '/FAKEDOCKERMSG="Error response from daemon: Docker Desktop is unable to start"') `
    -Says ($goesWithout + ($noDocker + 'Docker returned an error\. Error response from daemon: Docker Desktop is unable to start\. Resolve the error, then click Check again\.' + $dockerTip + '\s*$'))
$longError = "Error response from daemon: $('a long reason ' * 14)and the cause"
Test-Page 'page-docker-long-error' @() @($ownNewest) -With @('/FAKEDOCKER=failed', "/FAKEDOCKERMSG=`"$longError`"") `
    -Says ($goesWithout + ($noDocker + 'Docker returned an error\. Error: \.\.\.(?:a )?(?:long )?reason [a-z ]+ and the cause\. Resolve the error, then click Check again\.' + $dockerTip + $tip + "$longError\.\s*$"))
Test-Page 'page-docker-not-checked' @() @($ownNewest) -With @('/FAKEDOCKER=error', '/FAKEDOCKERMSG="The check returned no result (exit code 1)."') `
    -Says ($goesWithout + ($noDocker + 'The Docker status could not be determined\. Error: The check returned no result \(exit code 1\)\. Click Check again\.' + $dockerTip + '\s*$'))
Test-Page 'page-docker-without-exe' @() @($ownNewest) -With @('/FAKEDOCKER=missing', '/FAKEDOCKERMSG=installed') `
    -Says ($goesWithout + ($noDocker + 'docker\.exe was not found\. Reinstall Docker Desktop, then click Check again\.' +
        $dockerTip + $tip + 'Docker Desktop is installed, but its command-line tool is missing\.\s*$'))
$newerSetup = '(?m)^  Installer update available: version 99\.0\.0 \(current version: [\d.]+(?:-\w+)?\) Setup closes when the download starts\. \[Download\]\s*$'
Test-Page 'page-newer-installer' @() @(@{ state = 'newer'; newest = '99.0.0' }) -Says @($plainPage, $newerSetup)
# Setup downloads it when GitHub gives a checksum. /FAKECLICK is the click on the button. Then this Setup closes, and the new one starts with the same
# switches.
$newSetup = @{ state = 'newer'; newest = '99.0.0'; address = 'https://github.com/kenneth-leander/n8n-windows-community-installer/releases/download/v99.0.0/n8n-Windows-Community-Installer.exe'
    sha256 = 'ab' * 32; size = '3426121' }
$canUpdate = '(?m)^  Installer update available: version 99\.0\.0 \(current version: [\d.]+(?:-\w+)?\) Setup restarts after the update\. \[Update installer\]\s*$'
$getsSetup = '== Downloading the latest installer\.\.\.\r?\nDownloading https://github\.com/kenneth-leander/n8n-windows-community-installer/releases/download/v99\.0\.0/n8n-Windows-Community-Installer\.exe\r?\n'
$startsSetup = '\(dry run\) would copy [^\r\n]*\\n8n-Windows-Community-Installer-99\.0\.0\.exe to [^\r\n]*\\n8n-installer\\n8n-Windows-Community-Installer-99\.0\.0\.exe\r?\n(?s).*\(dry run\) would start [^\r\n]*\\n8n-installer\\n8n-Windows-Community-Installer-99\.0\.0\.exe '
Test-Page 'page-update-installer' @() @($newSetup) -With ($allReady + '/FAKECLICK="Update installer"') -Says @($canUpdate, "(?s)$getsSetup.*$startsSetup(?-s).*`"/PORT=1`" .*/WAITFOREXIT\r?\n") `
    -SaysNot @('/SL5=.*/WAITFOREXIT')
Test-Page 'page-update-installer-failed' @() @($newSetup) -With ($allReady + @('/FAKECLICK="Update installer"', '/FAKEDOWNLOAD="File hash is not correct.|File hash is not correct.|File hash is not correct."')) `
    -Says @('(?m)^  The installer could not be updated\. Click Update installer to try again, or download it from https://github\.com/kenneth-leander/n8n-windows-community-installer/releases/latest\. \[Update installer\]\r?\n      Tooltip: Error: File hash is not correct\.\s*$') `
    -SaysNot @('would start ')
$setupCheckFailed = '(?m)^  The check for installer updates failed\. Setup can continue\.' + $tip + 'Error: api\.github\.com: The remote name could not be resolved\.\s*$'
Test-Page 'page-installer-check-failed' @() @(@{ state = 'error'; problem = 'api.github.com: The remote name could not be resolved.' }) -Says @($plainPage, $setupCheckFailed)

Test-Page 'page-update-docker' @($docker2) @($ownNewest, $update) -Says @($n8nIsThere, ($isUpdate + '\(5678\), ' + $stays), $custom) `
    -SaysNot @('Express install', 'Installer update available', '  List: ')
Test-Page 'page-update-folder' @($ownFolder) @($ownNewest, $update) -Says @($isUpdate + '\(5690\), ' + $stays)
# "Update n8n" in the Start menu starts Setup with /UPDATE. That n8n is selected, and not the last one that was installed. A newer Setup comes first, without a
# click, but not again when it has just been downloaded.
$first = Join-Path $work 'other-install'
Test-Page 'start-menu-update' @($docker2, $ownFolder) @($ownNewest, @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }, $update) -With ($allReady + "/UPDATE=$first") `
    -Says @(('(?m)^  List: ' + $ownFolderNow + ' \[' + $docker2Now + '\]\s*$'), ($isUpdate + '\(5678\), ' + $stays))
Test-Page 'start-menu-newer-installer' @($docker2, $ownFolder) @($newSetup, $update, $update) -With ($allReady + "/UPDATE=$first") `
    -Says @($canUpdate, "(?s)$getsSetup.*$startsSetup(?-s).*`"/UPDATE=[^`"\r\n]+\\other-install`" .*/WAITFOREXIT\r?\n")
Test-Page 'start-menu-just-updated' @($ownFolder) @($newSetup, $update) -With ($allReady + @("/UPDATE=$first", '/WAITFOREXIT')) -Says @($canUpdate, $isUpdate) -SaysNot @('would start ')
Test-Page 'start-menu-gone' @() @($newSetup) -With ($allReady + '/UPDATE=C:\t\gone') -Says @('There is no installation in C:\\t\\gone\.', $plainPage) -SaysNot @('would start ')
Test-Page 'page-update-global' @($userAccount) @($ownNewest, $update) -Says @($isUpdate + '\(5678\), ' + $stays)
Test-Page 'page-update-wsl' @($linux) @(@{ state = 'newer'; newest = '99.0.0' }, $update) `
    -Says @($n8nIsThere, $newerSetup, ($isUpdate + '\(5678\), ' + $stays), $custom)

$repair = 'Reinstalls n8n\. Settings and data are preserved\.' + $tip + 'Reinstalls n8n, the start scripts and the uninstaller\. Settings, workflows and credentials are preserved\.\s*$'
Test-Page 'page-repair' @($docker2) @($ownNewest, @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }) `
    -Says @($n8nIsThere, ('(?m)^  \(o\) Repair n8n: n8n version 2\.50\.17 is the latest version of n8n v2\. ' + $repair), $custom) -SaysNot @('Update n8n')
Test-Page 'page-nothing-newer-can-run' @($ownFolder) @($ownNewest, @{ have = '2.35.7'; state = 'none' }) `
    -Says @('(?m)^  \(o\) Repair n8n: n8n version 2\.35\.7 is the latest version for this install option\. ' + $repair)
Test-Page 'page-newer-than-stable' @($docker2) @($ownNewest, @{ have = '2.51.0'; state = 'ahead'; newest = '2.50.17' }) `
    -Says @($n8nIsThere, ($greyedOut + 'n8n version 2\.51\.0 is newer than version 2\.50\.17, the latest stable version of n8n v2\. No update is available\.\s*$'), $custom)
Test-Page 'page-nightly' @($docker2) @($ownNewest, @{ have = '3.8.0-nightly'; state = 'special' }) `
    -Says @($greyedOut + 'The installed version "3\.8\.0-nightly" is not a stable release\. To change the version, select Custom install\.\s*$')
# n8n v1 goes on to n8n v2, and to n8n v3 after that. Its own Migration Report for n8n v2 is there from 1.121.0 on.
function Get-To2([string]$Have, [string]$Report = '', [string]$InTip = '') {
    return '(?m)^  \(o\) Update n8n \(recommended\): Update available: n8n version 2\.50\.17 \(installed version: ' + [regex]::Escape($Have) + '\) Updates n8n from version ' + [regex]::Escape($Have) + ' to version 2\.50\.17\.' +
        $Report + $tip + $InTip + 'Settings and data are preserved\.\s*$'
}
$has1 = Get-To2 '1.123.4' ' Check Settings > Migration Report in n8n first\.' 'The Migration Report lists the workflows that must be changed for n8n v2\. '
$from1 = @{ have = '1.123.4'; state = 'update'; newest = '2.50.17' }
Test-Page 'page-n8n-1' @($docker2) @($ownNewest, $from1) `
    -Says @($n8nIsThere, $has1, ('(?m)^  \(-\) Upgrade to n8n v3: n8n version 2\.50\.17 is required\. Select Update n8n first\.' + $tip), $custom)
Test-Page 'page-n8n-1-folder' @($ownFolder) @($ownNewest, $from1) -Says @($n8nIsThere, $has1) -SaysNot 'Upgrade to n8n v3'
Test-Page 'page-n8n-1-report-is-new' @($docker2) @($ownNewest, @{ have = '1.121.0'; state = 'update'; newest = '2.50.17' }) `
    -Says (Get-To2 '1.121.0' ' Check Settings > Migration Report in n8n first\.' 'The Migration Report lists the workflows that must be changed for n8n v2\. ')
Test-Page 'page-n8n-1-no-report' @($docker2) @($ownNewest, @{ have = '1.120.2'; state = 'update'; newest = '2.50.17' }) -Says (Get-To2 '1.120.2')
Test-Page 'page-n8n-0' @($docker2) @($ownNewest, @{ have = '0.236.3'; state = 'other' }) `
    -Says @($greyedOut + 'n8n version 0\.236\.3 is not supported\. Updates are available for n8n v2 and n8n v3 only\. To change the version, select Custom install\.\s*$') -SaysNot 'Upgrade to n8n v3'

# Without internet the reason stands at Update n8n, and GitHub's own line, which would say the same, is left out.
$offline = @{ state = 'error'; problem = 'api.github.com: The remote name could not be resolved.' }
Test-Page 'page-offline' @($ownFolder) @($offline, @{ have = '2.46.6'; state = 'error'; problem = 'registry.npmjs.org: The remote name could not be resolved.' }) `
    -Says @($n8nIsThere, ($greyedOut + 'The update check failed\. Error: registry\.npmjs\.org: The remote name could not be resolved\. Check the internet connection, then click Check again\.\s*$'), $custom) `
    -SaysNot @('The check for installer updates failed')
Test-Page 'page-only-github-silent' @($ownFolder) @($offline, $update) -Says @($isUpdate, $setupCheckFailed)

# What n8n needs has to be there. The reasons are the ones of the page "Select Install Option".
Test-Page 'page-docker-stopped' @($docker2) @($ownNewest, $update) -With @('/FAKEDOCKER=stopped', '/FAKEDOCKERMSG="the pipe docker_engine was not found"', '/FAKEDESKTOP=none') `
    -Says @($greyedOut + $notRunning + $tip + 'Error: the pipe docker_engine was not found\.\s*$')
Test-Page 'page-docker-no-compose' @($docker2) @($ownNewest, $update) -With @('/FAKEDOCKER=nocompose', '/FAKEDESKTOP=none') `
    -Says @($greyedOut + 'Docker Compose is not installed\. Update Docker Desktop, then click Check again\.\s*$')
# The n8n of a user account runs with the Node.js of this computer. When that does not fit, Setup installs one that does, and the page says so.
# (/FAKENODE= is the one on the PATH, /FAKENODEMSI= the one that Node.js' own installer has put there, and /FAKENVM= the ones of nvm for Windows.)
$withNode = '(?m)^  \(o\) Update n8n \(recommended\): Update available: n8n version {0} \(installed version: {1}\) Settings and data are preserved\. {2}' + $tip +
    'The install option, folder, port \(5678\), settings, workflows and credentials are preserved\. {3}\s*$'
$isReplacedBy24 = 'Node\.js version {0} will be replaced with Node\.js v24\.'
$getsNewest24 = 'Node\.js version {0} will be replaced with the latest Node\.js v24 release\.'
$gets24 = 'Node\.js v24 will be installed\.'
$gets24FromNvm = 'Node\.js v24 will be installed with nvm for Windows\.'
$forEverybody = 'Requires administrator rights\. The change affects all programs that use this Node\.js installation\.'
$forAllUsers = 'Requires administrator rights\. Node\.js is installed for all users\.'
$othersStay = 'Other Node\.js versions are not changed\.'
Test-Page 'page-needs-node' @($userAccount) @($ownNewest, @{ have = '2.50.17'; node = '24.0.0'; state = 'update'; newest = '2.60.0'; needs = '24.5.0' }) -With '/FAKENODE=24.0.0' `
    -Says @($withNode -f '2\.60\.0', '2\.50\.17', ($getsNewest24 -f '24\.0\.0'), $forEverybody)
Test-Page 'page-needs-node-has-it' @($userAccount) @($ownNewest, @{ have = '2.50.17'; node = '24.5.0'; state = 'update'; newest = '2.60.0'; needs = '24.5.0' }) -With '/FAKENODE=24.5.0' `
    -Says @('(?m)^  \(o\) Update n8n \(recommended\): Update available: n8n version 2\.60\.0 \(installed version: 2\.50\.17\) Settings and data are preserved\.\s*$')
Test-Page 'page-node-missing' @($userAccount) @($ownNewest, $update) -With @('/FAKENODE=') -Says @($withNode -f '2\.50\.17', '2\.46\.6', $gets24, $forAllUsers)
Test-Page 'page-node-22' @($userAccount) @($ownNewest, @{ have = '2.35.7'; state = 'update'; newest = '2.50.17'; needs = '24.0.0' }) -With @('/FAKENODE=22.24.0') `
    -Says @($withNode -f '2\.50\.17', '2\.35\.7', ($isReplacedBy24 -f '22\.24\.0'), $forEverybody)
Test-Page 'page-node-22-nvm' @($userAccount) @($ownNewest, $update) -With @('/FAKENODE=22.24.0', '/FAKENVM="C:\nvm|22.24.0"') -Says @($withNode -f '2\.50\.17', '2\.46\.6', $gets24FromNvm, $othersStay)
Test-Page 'page-node-22-repair' @($userAccount) @($ownNewest, @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }) -With @('/FAKENODE=22.24.0') `
    -Says @('(?m)^  \(o\) Repair n8n: n8n version 2\.50\.17 is the latest version for this install option\. Reinstalls n8n\. Settings and data are preserved\. ' + ($isReplacedBy24 -f '22\.24\.0') + $tip +
        'Reinstalls n8n, the start scripts and the uninstaller\. Settings, workflows and credentials are preserved\. ' + $forEverybody + '\s*$')
# A silent install cannot show the prompt of Windows for administrator rights. So it needs them from the start.
Test-Page 'page-node-22-no-rights' @($userAccount) @($ownNewest, $update) -With @('/FAKENODE=22.24.0', '/FAKESILENT=user') `
    -Says @($greyedOut + 'Node\.js version 22\.24\.0 is not supported\. Node\.js v24 is required\. Run Setup as administrator to install Node\.js v24\.\s*$')
Test-Page 'page-linux-gone' @($linux) @($ownNewest, $update) -With @('/FAKEWSL=Debian|2|Running') `
    -Says @($greyedOut + 'The Linux distribution "Ubuntu" is not installed in WSL2\. To install n8n in another distribution, select Custom install\.' + $tip + 'This installation and its data are stored in that distribution\.\s*$')
Test-Page 'page-no-wsl' @($linux) @($ownNewest, $update) -With @('/FAKEWSLEXE=missing') `
    -Says @($greyedOut + 'The Linux distribution "Ubuntu" is not installed in WSL2\. To install n8n in another distribution, select Custom install\.')      # its n8n was in there
$getsWsl = 'Installs n8n v2, WSL2 and Ubuntu\. A restart is required\.'

# With more than one n8n there is a list, in which the last one installed comes first and is chosen.
Test-Page 'page-two-installs' @($docker2, $ownFolder) @($ownNewest, $update, @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }) `
    -Says @($n8nIsThere, ('(?m)^  List: \[' + $ownFolderNow + '\] ' + $docker2Now + '\s*$'), ($isUpdate + '\(5690\), '))
# An n8n that is not where it was installed, for example on a drive that is not plugged in, is named above the choices with
# the reason, and with a button to select its new place. It is not in the list, and nobody has to do anything about it.
$again = 'then click Check again\. '
$without = 'Setup can continue without it\.'
$noDrive = 'Drive Q: is not available\. Connect or unlock the drive, ' + $again + 'If the drive letter has changed, select the new location\. '
$gone = 'The folder .*\\other-install does not exist\. If it was moved, select its new location\. '
$button = ' \[Browse\.\.\.\] \[Check again\]\s*$'
$dockerGone = @{ Title = $docker2.Title; Date = '20261222' }
$thisDocker = '(?m)^  Installation not found: ' + $docker2Now + '\. '
Test-Page 'page-install-without-folder' @($dockerGone, $ownFolder) @($ownNewest, $update) `
    -Says @(($thisDocker + $gone + $without + $button), $n8nIsThere, ($isUpdate + '\(5690\), ')) -SaysNot @('  List: ')
Test-Page 'page-only-install-without-folder' @($dockerGone) @($ownNewest) -Says @(($thisDocker + $gone + $without + $button), $plainPage)
Test-Page 'page-install-without-drive' @(@{ Title = $docker2.Title; Date = '20261222'; Dir = 'Q:\n8n-docker' }) @($ownNewest) -Says @(($thisDocker + $noDrive + $without + $button), $plainPage)
Test-Page 'page-install-without-record' @(@{ Title = $docker2.Title; Date = '20261222'; NoRecord = $true }) @($ownNewest) `
    -Says @(($thisDocker + 'The file .*\\other-install\\n8n-installer\.ini does not exist\. If the folder was moved, select its new location\. ' + $without + $button), $plainPage)
# The page starts a new line between two words only. So a folder that is longer than a line gets a line break, after a \.
$longFolder = 'C:\' + (@('the-workflows-of-our-department', 'automation-server', 'kept-here-since-last-year') * 3 -join '\') + '\n8n-docker'
$inPieces = [regex]::Escape($longFolder).Replace('\\', '\\(?:\r?\n)?')
Test-Page 'page-install-without-long-folder' @(@{ Title = $docker2.Title; Date = '20261222'; Dir = $longFolder }) @($ownNewest) `
    -Says @(($thisDocker + 'The folder ' + $inPieces + ' does not exist\. If it was moved, select its new location\. ' + $without + $button), $plainPage) -SaysNot @([regex]::Escape($longFolder))
# They are named in the order of the registry, where the first one here is the last. Each reason is said once.
Test-Page 'page-installs-without-drive' @($dockerGone, @{ Title = $ownFolder.Title; Date = '20261221'; Dir = 'Q:\flows' }, @{ Title = $linux.Title; Date = '20261220'; Dir = 'Q:\n8n-wsl' }) @($ownNewest) `
    -Says @(('(?m)^  Installations not found: ' + (@($ownFolderNow, $linuxNow, $docker2Now) -join ', ') + '\. ' + $noDrive + $gone + 'Setup can continue without them\.' + $button), $plainPage)
Test-Page 'page-installs-all-there' @($docker2) @($ownNewest, $update) -Says @($n8nIsThere) -SaysNot @('not found')

# --- the page "Select Install Option" -----------------------------------------
# The log has it in the same form. n8n v3 is there for Docker only, and the page says so.
$until = 'n8n v2 is supported until at least December 1, 2027\. Can be migrated to Docker later\.'
$runsInDocker = ' Docker \(recommended\): Installs n8n v3 with Docker Compose\.'
$runsInFolder = ' npm folder install: Installs n8n v2 and Node\.js v24 in one folder\.' + $tip + 'No prerequisites\. Does not affect other Node\.js installations\. ' + $until + '\s*$'
$runsForAccount = ' npm global install: Installs n8n v2 as a global npm package\. Requires Node\.js v24\.'
$accountTip = $tip + 'The n8n command is available in every terminal\. '
$runsInLinux = ' WSL2: Installs n8n v2 in an existing Linux distribution\.'
$linuxTip = $tip + 'n8n and its data are stored in the Linux file system, which is faster for WSL2 than Windows folders\. '
$whyTwo = '(?m)^The page "Select Install Option": n8n v3 requires Docker\. The other install options install n8n v2\.\r?\n'
Test-Page 'page-options-all-ready' @() @($ownNewest) `
    -Says @(($whyTwo + '  \(o\)' + $runsInDocker + $dockerTip + $dockerRuns), ('(?m)^  \( \)' + $runsInFolder), ('(?m)^  \( \)' + $runsForAccount + $accountTip + 'Detected: Node\.js version 24\.11\.0\. ' + $until + '\s*$'),
        ('(?m)^  \( \)' + $runsInLinux + $linuxTip + 'Detected: Ubuntu\. ' + $until + '\s*$'))
# The check for updates has found the numbers, so both pages name the versions that are going to be installed.
$with2, $withNumber = 'Installs n8n v2', 'Installs n8n version 2\.50\.17'
Test-Page 'page-options-numbers' @() @($ownNewest) -n8n $foundVersions `
    -Says (@($withDocker, $runsInDocker).ForEach({ '(?m)^  \(o\)' + $_.Replace('n8n v3', 'n8n version 3\.6\.8') + $dockerTip }) +
        @($withoutDocker, $runsInFolder, $runsForAccount, $runsInLinux).ForEach({ '(?m)^  \( \)' + $_.Replace($with2, $withNumber) }))
$dockerIsMissing = ' Docker Desktop is not installed\. Setup installs it\. It is free for personal use and small businesses\.\s*$'
$bothAreMissing = ' Docker Desktop and WSL2 are not installed\. Setup installs them\. Docker Desktop is free for personal use and small businesses\.\s*$'
Test-Page 'page-options-none-ready' @() @($ownNewest) -With @('/FAKEDOCKER=missing', '/FAKENODE=', '/FAKEWSLEXE=missing') `
    -Says @(($whyTwo + '  \(o\)' + $runsInDocker.Replace('Compose\.', 'Compose, Docker Desktop and WSL2\. A restart is required\.') + $dockerTip + $bothAreMissing),
        ('(?m)^  \( \)' + $runsInFolder), ('(?m)^  \( \)' + $runsForAccount + " $gets24$accountTip$until$tip$forAllUsers\s*$"),
        ('(?m)^  \( \) WSL2: ' + $getsWsl + $linuxTip + $until + '\s*$'))
# Setup installs Node.js v24 for the npm global install when it is not there. A line of its own says what happens to the Node.js of this computer.
$canChooseAccount = '(?m)^  \( \)' + $runsForAccount + ' {0}' + $accountTip + '{1}' + $until + $tip + '{2}\s*$'
$accountTipOwn = $accountTip.Replace('every terminal\.', 'every terminal that uses Node\.js v24\.')
Test-Page 'page-options-node-22' @() @($ownNewest) -With @('/FAKENODE=22.22.2') -Says @($canChooseAccount -f ($isReplacedBy24 -f '22\.22\.2'), '', $forEverybody) `
    -SaysNot @('nodejs\.org', 'not supported', 'Detected: Node\.js')
Test-Page 'page-options-node-26' @() @($ownNewest) -With @('/FAKENODE=26.15.1') -Says @($canChooseAccount -f ($isReplacedBy24 -f '26\.15\.1'), '', "$forEverybody Windows prompts for permission twice: to remove Node\.js version 26\.15\.1 and to install Node\.js v24\.")
# One that did not come with Node.js' own installer, like a folder that somebody has unpacked, is left alone.
Test-Page 'page-options-node-unpacked' @() @($ownNewest) -With @('/FAKENODE=22.11.0', '/FAKENODEMSI=') `
    -Says @($canChooseAccount.Replace($accountTip, $accountTipOwn) -f $gets24, '', "$forAllUsers The existing Node\.js version 22\.11\.0 is not changed\.")
# The version is the one of the installation that is replaced, also when the PATH has another Node.js in front of it.
Test-Page 'page-options-node-two' @() @($ownNewest) -With @('/FAKENODE=20.11.1', '/FAKENODEMSI=22.22.2') `
    -Says @($canChooseAccount.Replace($accountTip, $accountTipOwn) -f ($isReplacedBy24 -f '22\.22\.2'), '', $forEverybody)
Test-Page 'page-options-node-broken' @() @($ownNewest) -With @('/FAKENODEMSG="node --version failed with exit code 1: Access is denied."') `
    -Says @($canChooseAccount.Replace($accountTip, $accountTipOwn) -f $gets24, '', "$forAllUsers The version of the existing Node\.js could not be determined\. Error: node --version failed with exit code 1: Access is denied\.")
Test-Page 'page-options-node-24-broken' @() @($ownNewest) -With @('/FAKENODE=', '/FAKENODEMSI=24.11.0!') -Says @($canChooseAccount -f ($getsNewest24 -f '24\.11\.0'), '', $forEverybody)
# A Node.js v24 that is there is used, also when the PATH has another one in front of it. Then the n8n command only works where that is on the PATH.
$usesIt = '(?m)^  \( \)' + $runsForAccount + $tip + 'The n8n command is available in every terminal that uses Node\.js v24\. Detected: Node\.js version {0}\. ' + $until + '\s*$'
Test-Page 'page-options-node-second' @() @($ownNewest) -With @('/FAKENODE=22.11.0', '/FAKENODEMSI=24.10.0') -Says @($usesIt -f '24\.10\.0') -SaysNot @('will be')
# With nvm for Windows every version of Node.js has a folder of its own, and the other versions stay.
Test-Page 'page-options-nvm' @() @($ownNewest) -With @('/FAKENODE=22.22.2', '/FAKENVM="C:\nvm|22.22.2;20.11.1"') `
    -Says @($canChooseAccount.Replace($accountTip, $accountTipOwn) -f $gets24FromNvm, '', $othersStay)
Test-Page 'page-options-nvm-has-24' @() @($ownNewest) -With @('/FAKENODE=22.22.2', '/FAKENVM="C:\nvm|24.9.0;22.22.2;24.10.0"') -Says @($usesIt -f '24\.10\.0') -SaysNot @('will be')
# The one on the PATH comes first, also when there is a newer one. n8n gets its folder, as nvm can put another one on the PATH later.
Test-Page 'page-options-nvm-uses-24' @() @($ownNewest) -With @('/FAKENODE=24.9.0', '/FAKENVM="C:\nvm|24.9.0;22.22.2;24.10.0"') -Says @($usesIt -f '24\.9\.0') -SaysNot @('will be')
Test-Page 'page-options-no-rights' @() @($ownNewest) -With @('/FAKENODE=22.22.2', '/FAKESILENT=user') `
    -Says @('(?m)^  \(-\)' + $runsForAccount + ' Node\.js version 22\.22\.2 is not supported\. Node\.js v24 is required\. Run Setup as administrator to install Node\.js v24\.' + $accountTip + $until + '\s*$')
Test-Page 'page-options-nvm-no-rights' @() @($ownNewest) -With @('/FAKENODE=22.22.2', '/FAKENVM="C:\nvm|22.22.2"', '/FAKESILENT=user') `
    -Says @($canChooseAccount.Replace($accountTip, $accountTipOwn) -f $gets24FromNvm, '', $othersStay)
# What keeps WSL2 from being used has a name of its own too, and what WSL says is in the tooltip, or on the page when it has no name.
$noLinux = '(?m)^  \(-\)' + $runsInLinux + ' '
$itsTip = $linuxTip + $until
Test-Page 'page-wsl-no-linux' @() @($ownNewest) -With @('/FAKEDOCKER=ready', '/FAKEWSL=', '/FAKEWSLMSG="none|Windows Subsystem for Linux has no installed distributions."') `
    -Says @('(?m)^  \( \) WSL2: Installs n8n v2 and Ubuntu in WSL2\.' + $itsTip + '\s*$')
Test-Page 'page-wsl-no-answer' @() @($ownNewest) -With @('/FAKEDOCKER=ready', '/FAKEWSL=', '/FAKEWSLMSG="timeout|No response within 15 seconds."') `
    -Says @('(?m)^  \( \)' + $runsInLinux + ' WSL2 is not responding\.' + $linuxTip + 'WSL2 is not responding\. Setup waits until it responds\. ' + $until + '\s*$')
Test-Page 'page-wsl-error' @() @($ownNewest) -With @('/FAKEDOCKER=ready', '/FAKEWSL=', '/FAKEWSLMSG="failed|The virtual machine could not be started because a required feature is not installed."') `
    -Says @($noLinux + 'WSL2 returned an error\. Error: The virtual machine could not be started because a required feature is not installed\. Resolve the error, then click Check again\.' + $itsTip + '\s*$')
Test-Page 'page-wsl-not-checked' @() @($ownNewest) -With @('/FAKEDOCKER=ready', '/FAKEWSL=', '/FAKEWSLMSG="error|The check returned no result (exit code 1)."') `
    -Says @($noLinux + 'The WSL2 status could not be determined\. Error: The check returned no result \(exit code 1\)\. Click Check again\.' + $itsTip + '\s*$')
# The pages have room for all of it on a computer where nothing is ready, also when Docker, Node.js and WSL have a lot to say.
$dockerSaysMore = @('/FAKEDOCKER=stopped', '/FAKEDESKTOP=none', '/FAKEDOCKERMSG="failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine; check if the path is correct and if the daemon is running: open //./pipe/dockerDesktopLinuxEngine: The system cannot find the file specified."')
$nodeSaysMore = @('/FAKENODEMSG="node --version failed with exit code 1: This version of C:\Program Files\nodejs\node.exe is not compatible with the version of Windows you are running. Check your computer''s system information and then contact the software publisher."')
$wslSaysMore = @('/FAKEWSL=', '/FAKEWSLMSG="failed|Windows Subsystem for Linux must be updated to the latest version to proceed. You can update by running wsl.exe --update. For more information please visit https://aka.ms/wslinstall. Error code: Wsl/WSL_E_WSL_OPTIONAL_COMPONENT_REQUIRED"')
$newerInstaller = @{ state = 'newer'; newest = '99.0.0' }
$notOnDrive = @{ Title = $ownFolder.Title; Date = '20261221'; Dir = 'Q:\flows' }
$allOfIt = $tip + 'Error: failed to connect to the docker API at npipe:////\./pipe/dockerDesktopLinuxEngine; check if the path is correct and if the daemon is running: open //\./pipe/dockerDesktopLinuxEngine: The system cannot find the file specified\.\s*$'
Test-Page 'page-full-nothing-ready' @() @($ownNewest) -With ($dockerSaysMore + @('/FAKENODE=22.24.0', '/FAKEWSL=')) `
    -Says @(($noDocker + $notRunning + $dockerTip + $allOfIt), ('(?m)^  \( \)' + $runsForAccount + ' ' + ($isReplacedBy24 -f '22\.24\.0')), $whyTwo)
Test-Page 'page-full-long-reasons' @($dockerGone, $notOnDrive) @($newerInstaller) -With ($dockerSaysMore + $nodeSaysMore + $wslSaysMore) `
    -Says @($newerSetup, ($noDocker + $notRunning + $dockerTip + $allOfIt),
        ('(?m)^  \( \)' + $runsForAccount + " $gets24$accountTipOwn$until$tip$forAllUsers" + ' The version of the existing Node\.js could not be determined\. Error: node --version failed with exit code 1: This version of .* and then contact the software publisher\.\s*$'),
        ($noLinux + 'WSL2 returned an error\. Error: Windows Subsystem for Linux must .*\.\.\. Resolve the error, then click Check again\.' + $itsTip +
            $tip + 'Error: Windows Subsystem for Linux must .* Error code: Wsl/WSL_E_WSL_OPTIONAL_COMPONENT_REQUIRED\.\s*$'), $whyTwo)
Test-Page 'page-full-with-installs' @(@{ Title = $docker2.Title; Date = '20261222'; Record = $docker2.Record }, $ownFolder, @{ Title = $linux.Title; Date = '20261220'; Dir = 'Q:\n8n-wsl' }) `
    @($newerInstaller, $update, $update) -With ($dockerSaysMore + $nodeSaysMore + $wslSaysMore) `
    -Says @($newerSetup, ('(?m)^  Installation not found: ' + $linuxNow + '\. '), '  List: ', ($greyedOut + $notRunning + $allOfIt))
Test-Page 'page-options-asked-for' @() @($ownNewest) -With ($allReady + '/METHOD=global') -Says @(('(?m)^  \( \)' + $runsInDocker), ('(?m)^  \(o\)' + $runsForAccount))

# Docker Desktop is not running or does not respond. Setup starts it or waits for it, so Docker can be selected and is recommended, and the
# line says what Setup does. Update n8n and the others say it in the tooltip.
$dockerIsDown = ' Docker Desktop is not running\. Setup starts it\.\s*$'
$dockerIsSilent = ' Docker Desktop is not responding\. Setup waits until it responds\.\s*$'
$isStopped = @('/FAKEDOCKER=stopped', '/FAKEDOCKERMSG="the pipe docker_engine was not found"') + $allReady
$isSilent = @('/FAKEDOCKER=timeout', '/FAKEDOCKERMSG="No response within 15 seconds."') + $allReady
$startsDocker = @(("$newPage(?:.*\r?\n)*?  \(o\)" + $withDocker.Replace('\)\.', '\) and starts Docker Desktop\.') + $dockerTip + $dockerIsDown), ('(?m)^  \( \)' + $withoutDocker), $customFirst,
    ($whyTwo + '  \(o\)' + $runsInDocker.Replace('Compose\.', 'Compose and starts Docker Desktop\.') + $dockerTip + $dockerIsDown), ('(?m)^  \( \)' + $runsInFolder))
Test-Page 'page-starts-docker' @() @($ownNewest) -With $isStopped -Says $startsDocker -SaysNot @('Error: the pipe docker_engine was not found', 'click Check again')
Test-Page 'page-starts-docker-first-time' @() @($ownNewest) -With ($isStopped + '/FAKEDESKTOP=new') -Says $startsDocker
Test-Page 'page-waits-for-docker' @() @($ownNewest) -With $isSilent -SaysNot @('Tooltip: No response', 'click Check again') `
    -Says @(("$newPage(?:.*\r?\n)*?  \(o\)" + $withDocker + ' Docker Desktop is not responding\.' + $dockerTip + $dockerIsSilent),
        ($whyTwo + '  \(o\)' + $runsInDocker + ' Docker Desktop is not responding\.' + $dockerTip + $dockerIsSilent))
$isKept = 'settings, workflows and credentials are preserved\.'
Test-Page 'page-starts-docker-update' @($docker2) @($ownNewest, $update) -With $isStopped -Says @($n8nIsThere, ($isUpdate + '\(5678\), ' + $isKept + $dockerIsDown), $custom)
Test-Page 'page-waits-for-docker-update' @($docker2) @($ownNewest, $update) -With $isSilent -Says @($isUpdate + '\(5678\), ' + $isKept + $dockerIsSilent)
Test-Page 'page-starts-docker-repair' @($docker2) @($ownNewest, @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }) -With $isStopped `
    -Says @('(?m)^  \(o\) Repair n8n: n8n version 2\.50\.17 is the latest version of n8n v2\. ' + $repair.Replace('\s*$', '') + $dockerIsDown)
# An n8n that is not in Docker is updated without Docker. "Move to Docker" starts it.
$moves = '(?m)^  \( \) Move to Docker: Migrates this installation to Docker{0}' + $tip + 'Workflows, credentials and settings are migrated\. Docker is required for n8n v3 and for Python in Code nodes\.'
Test-Page 'page-starts-docker-move' @($ownFolder) @($ownNewest, $update) -With $isStopped -Says @(($isUpdate + '\(5690\), ' + $stays), (($moves -f ' and starts Docker Desktop\.') + $dockerIsDown))
Test-Page 'page-waits-for-docker-move' @($ownFolder) @($ownNewest, $update) -With $isSilent -Says @(($moves -f '\. Docker Desktop is not responding\.') + $dockerIsSilent)

# Docker Desktop is not installed. Setup installs it, and WSL2 with it when that is missing too. Then Windows has to be restarted.
$noDesktop = @('/FAKEDOCKER=missing') + $allReady
$noDesktopNoWsl = @('/FAKEDOCKER=missing', '/FAKENODE=24.11.0', '/FAKEWSLEXE=missing')
function Get-WithDocker([string]$mark, [string]$ending, [string]$note) {
    $folder = if ($mark -eq 'o') { ' ' } else { 'o' }
    @(("$newPage(?:.*\r?\n)*?  \($mark\)" + $withDocker.Replace('v3\.', "v3$ending") + $dockerTip + $note), ("(?m)^  \($folder\)" + $withoutDocker), $customFirst,
        ($whyTwo + "  \($mark\)" + $runsInDocker.Replace('Compose\.', "Compose$ending") + $dockerTip + $note), ("(?m)^  \($folder\)" + $runsInFolder))
}
$getsDesktop = Get-WithDocker 'o' ' and Docker Desktop\.' $dockerIsMissing
$nobodySentAway = @('from docker\.com', 'click Check again')
Test-Page 'page-no-docker' @() @($ownNewest) -With $noDesktop -Says $getsDesktop -SaysNot $nobodySentAway
Test-Page 'page-no-docker-no-wsl' @() @($ownNewest) -With $noDesktopNoWsl -SaysNot @('from docker\.com') -Says (Get-WithDocker 'o' ', Docker Desktop and WSL2\. A restart is required\.' $bothAreMissing)
# WSL is there, but Windows does not have the feature that WSL2 needs.
Test-Page 'page-no-docker-no-platform' @() @($ownNewest) -With (@('/FAKESYSTEM=platform=no') + $noDesktop) -Says (Get-WithDocker 'o' ', Docker Desktop and WSL2\. A restart is required\.' $bothAreMissing)
# A WSL2 that is too old is updated, without a restart. That is on the page "Required Components".
Test-Page 'page-no-docker-old-wsl' @() @($ownNewest) -With (@('/FAKESYSTEM=wsl=2.0.9') + $noDesktop) -Says $getsDesktop
Test-Page 'page-no-docker-update' @($docker2) @($ownNewest, $update) -With $noDesktop -Says @($n8nIsThere, ($isUpdate + '\(5678\), ' + $isKept + $dockerIsMissing), $custom)
Test-Page 'page-no-docker-repair' @($docker2) @($ownNewest, @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }) -With $noDesktop `
    -Says @('(?m)^  \(o\) Repair n8n: n8n version 2\.50\.17 is the latest version of n8n v2\. ' + $repair.Replace('\s*$', '') + $dockerIsMissing)

# Docker is greyed out only when this computer cannot have Docker Desktop, with the reason. /FAKESYSTEM= says what the computer is like.
$needsNewerWindows = 'Docker Desktop requires Windows 10 version 22H2 or Windows 11 version 23H2 or later\. Install the latest Windows updates, then run Setup again\.'
$isServer = 'Docker Desktop does not support Windows Server\.'
$isDisabled = 'Virtualization is disabled\. Enable virtualization in the BIOS/UEFI settings, then run Setup again\.'
$howToEnable = $tip + 'Docker Desktop and WSL2 require virtualization\. Instructions: support\.microsoft\.com, "Enable virtualization on Windows"\.\s*$'
$notInDocker = '(?m)^  \(-\)' + $runsInDocker + ' '
function Get-WithoutDocker([string]$why, [string]$more = '\s*$') { $goesWithout + ($noDocker + $why + $dockerTip + $more) + ($notInDocker + $why + $dockerTip + $more) + ('(?m)^  \(o\)' + $runsInFolder) }
foreach ($build in 19044, 22000, 22621) {
    Test-Page "docker-old-windows-$build" @() @($ownNewest) -With (@("/FAKESYSTEM=build=$build") + $noDesktop) -Says (Get-WithoutDocker $needsNewerWindows)
}
foreach ($build in 19045, 22631, 26200) { Test-Page "docker-windows-$build" @() @($ownNewest) -With (@("/FAKESYSTEM=build=$build") + $noDesktop) -Says $getsDesktop }
Test-Page 'docker-server' @() @($ownNewest) -With (@('/FAKESYSTEM="server=yes;build=20348"') + $noDesktop) -Says (Get-WithoutDocker $isServer) -SaysNot @('Windows updates')
Test-Page 'docker-no-virtualization' @() @($ownNewest) -With (@('/FAKESYSTEM="virtualization=no;slat=no"') + $noDesktop) -Says (Get-WithoutDocker $isDisabled $howToEnable)
Test-Page 'docker-no-slat' @() @($ownNewest) -With (@('/FAKESYSTEM=slat=no') + $noDesktop) `
    -Says (Get-WithoutDocker 'The processor does not support Docker Desktop\.' ($tip + 'Second Level Address Translation \(SLAT\) is required\.\s*$'))
Test-Page 'docker-old-windows-update' @($docker2) @($ownNewest, $update) -With (@('/FAKESYSTEM=build=19044') + $noDesktop) -Says @($greyedOut + $needsNewerWindows)
# An answer that Windows does not give is no reason.
Test-Page 'docker-unknown-system' @() @($ownNewest) -With (@('/FAKESYSTEM="wsl=;platform=;virtualization=;slat=;memory=0"') + $noDesktop) -Says $getsDesktop
# With less memory than Docker asks for, Docker can be selected, but is not suggested.
$littleMemory = ' Docker Desktop requires 8 GB of memory \(installed: 4 GB\)\.'
Test-Page 'docker-little-memory' @() @($ownNewest) -With (@('/FAKESYSTEM=memory=4') + $noDesktop) -Says (Get-WithDocker ' ' (' and Docker Desktop\.' + $littleMemory) $dockerIsMissing)
Test-Page 'docker-little-memory-move' @($ownFolder) @($ownNewest, $update) -With (@('/FAKESYSTEM=memory=4') + $noDesktop) -Says @(($moves -f (' and installs Docker Desktop\.' + $littleMemory)) + $dockerIsMissing)
Test-Page 'docker-little-memory-ready' @() @($ownNewest) -With (@('/FAKESYSTEM=memory=4') + $allReady) -Says @($plainPage) -SaysNot @('8 GB of memory')
# WSL2 has limits of its own. A distribution that is there shows that it works.
Test-Page 'wsl-old-windows' @() @($ownNewest) -With (@('/FAKESYSTEM=build=19040') + $noDesktopNoWsl) `
    -Says @($noLinux + 'WSL2 requires Windows 10 version 2004 or later\. Install the latest Windows updates, then run Setup again\.' + $itsTip + '\s*$')
Test-Page 'wsl-no-virtualization' @() @($ownNewest) -With (@('/FAKESYSTEM=virtualization=no', '/FAKEDOCKER=ready') + $noDesktopNoWsl) -Says @($noLinux + $isDisabled + $itsTip + $howToEnable)
Test-Page 'wsl-no-virtualization-no-linux' @() @($ownNewest) -With @('/FAKESYSTEM=virtualization=no', '/FAKEDOCKER=ready', '/FAKEWSL=', '/FAKEWSLMSG="none|Windows Subsystem for Linux has no installed distributions."') `
    -Says @($noLinux + $isDisabled + $itsTip + $howToEnable)
Test-Page 'wsl-no-virtualization-is-there' @() @($ownNewest) -With @('/FAKESYSTEM=virtualization=no', '/FAKEDOCKER=ready', '/FAKEWSL=Ubuntu|1|Running') -Says @('(?m)^  \( \)' + $runsInLinux) -SaysNot @('Virtualization is disabled')

# In test mode no website is asked, and the log says so. The check needs the 64-bit PowerShell, as the 32-bit one cannot see
# wsl.exe. Setup is a 32-bit program, and reaches the 64-bit system folder under the name Sysnative.
Invoke-WithInstalls @($docker2) {
    Test-Case -Name 'page-test-mode' -InstallArgs (@('/PORT=1') + $allReady) -ExpectExit 1 `
        -ExpectInLog @('\(dry run\) would check for updates with .:\\Windows\\Sysnative\\WindowsPowerShell\\v1\.0\\powershell\.exe ', ($greyedOut + 'The update check failed\. Error: This is a test run, so no website was asked\. ')) `
        -ExpectNotInLog @('-SizeOf', 'Virtual Machine Platform')
}
# Without Docker Desktop the same check asks how large its download is, and Setup looks at what this computer can have.
Test-Case -Name 'page-test-mode-no-docker' -InstallArgs (@('/PORT=1') + $noDesktop) -ExpectExit 1 `
    -ExpectInLog @('\(dry run\) would check for updates with [^\r\n]* -SizeOf "https://desktop\.docker\.com/win/main/amd64/Docker%20Desktop%20Installer\.exe"',
        '(?m)^  Windows build 22631, 16 GB of memory, WSL: 2\.6\.3\. Virtual Machine Platform: yes\. Virtualization: yes\. SLAT: yes\.\s*$')

# --- Express install, with Docker and without --------------------------------
# /FAKECHOICE=express-without-docker stands for a person who chooses the second one, although Docker is ready.
Test-Case -Name 'express-with-docker' -InstallArgs @('/FAKEDOCKER=ready', '/FAKEHUB=2.50.18;3.6.8') -StopShortcut `
    -ExpectInLog (@('Method: docker\s+Port: 5678\s+All devices: 0') + (Get-EnvLines @('N8N_VERSION=3.6.8', 'N8N_UNVERIFIED_PACKAGES_ENABLED=false')))
Test-Case -Name 'express-without-docker' -InstallArgs ($allReady + '/FAKECHOICE=express-without-docker') -ExpectInLog @('Method: folder\s+Port: 5678\s+All devices: 0', $nodesOn)

# --- Custom install next to an n8n that is there -----------------------------
# /FAKECHOICE=custom stands for a person who chooses Custom install on the first page. The next free port and names are
# filled in then. The install options without Docker also use the port after their own.
$another = @('/FAKECHOICE=custom') + $allReady
$docker3 = @{ Title = 'n8n (Docker, port 5679, folder n8n-docker-2)'; Date = '20261221'
    Record = @{ method = 'docker'; port = '5679'; n8n_version = '2.46.6'; docker_name = 'n8n-2'; docker_volume = 'n8n_data_2' } }
$ownFolder2 = @{ Title = 'n8n (Windows, in its own folder, port 5678, folder n8n)'; Date = '20261221'
    Record = @{ method = 'folder'; port = '5678'; n8n_version = '2.46.6' } }
Invoke-WithInstalls @($docker2) {
    Test-Case -Name 'another-docker' -InstallArgs (@('/METHOD=docker') + $another) -StopShortcut `
        -ExpectInLog (@('Method: docker\s+Port: 5679') + (Get-EnvLines @('CONTAINER_NAME=n8n-2', 'DATA_VOLUME=n8n_data_2', 'HOST_IP=127.0.0.1', 'HOST_PORT=5679')))
    # The folder of an n8n that is there: its own port and names, as a new volume would hide its workflows.
    Test-Case -Name 'another-chose-its-folder' -InstallArgs (@('/METHOD=docker', '/FAKEHUB=2.50.18') + $another) -StopShortcut `
        -Record @{ method = 'docker'; port = '5685'; lan = '1'; docker_name = 'flows'; docker_volume = 'flows_data' } `
        -ExpectInLog (@('Method: docker\s+Port: 5685\s+All devices: 1') + (Get-EnvLines @('CONTAINER_NAME=flows', 'DATA_VOLUME=flows_data')))
    Test-Case -Name 'another-with-switches' -InstallArgs (@('/METHOD=docker', '/PORT=5700', '/DOCKERNAME=mine', '/DOCKERVOLUME=mine_data') + $another) -StopShortcut `
        -ExpectInLog (@('Method: docker\s+Port: 5700') + (Get-EnvLines @('CONTAINER_NAME=mine', 'DATA_VOLUME=mine_data')))
    # A silent install says itself what it wants, so it keeps the usual port. But two n8n never get the same container or data.
    Test-Case -Name 'another-silent' -InstallArgs (@('/METHOD=docker') + $allReady) -StopShortcut `
        -Names @{ 'container n8n' = @{ state = 'other'; next = 'n8n-2' }; 'volume n8n_data' = @{ state = 'used'; by = 'n8n'; next = 'n8n_data_2' }; project = @{ name = 'n8n-2' } } `
        -ExpectInLog (@('Method: docker\s+Port: 5678', 'docker-names\.ps1" [^\r\n]*-Installs "n8n=n8n_data"') + (Get-EnvLines @('COMPOSE_PROJECT_NAME=n8n-2', 'CONTAINER_NAME=n8n-2', 'DATA_VOLUME=n8n_data_2')))
    # Without /METHOD= it is an Express install, also when nothing can be chosen on the first page (here no website answered).
    Test-Case -Name 'another-silent-express' -InstallArgs @('/FAKEDOCKER=missing', '/FAKESILENT=user') -ExpectInLog @('Method: folder\s+Port: 5678')
}
Invoke-WithInstalls @($docker2, $docker3) {
    Test-Case -Name 'another-docker-third' -InstallArgs (@('/METHOD=docker', '/FAKECONTAINERS=n8n;n8n-2;n8n-3') + $another) -StopShortcut `
        -ExpectInLog (@('Method: docker\s+Port: 5680') + (Get-EnvLines @('CONTAINER_NAME=n8n-4', 'DATA_VOLUME=n8n_data_4')))
}
Invoke-WithInstalls @($ownFolder2) {
    Test-Case -Name 'another-folder' -InstallArgs (@('/METHOD=folder') + $another) -ExpectInLog @('Method: folder\s+Port: 5680')
    Test-Case -Name 'another-folder-then-docker' -InstallArgs (@('/METHOD=docker') + $another) -StopShortcut `
        -ExpectInLog (@('Method: docker\s+Port: 5680') + (Get-EnvLines @('CONTAINER_NAME=n8n', 'DATA_VOLUME=n8n_data')))
}

# The folder that Setup suggests: the next one that has no n8n. /PORT=1 is refused after that. This case needs the usual
# folder to itself, so it leaves a computer that has something there alone.
$usual = Join-Path $env:LOCALAPPDATA 'Programs\n8n'
if ((Test-Path $usual) -or (Test-Path "$usual-2")) { Write-Host ''; Write-Host "another-folder-name was left out: there is already something in $usual" }
else {
    Write-Record $usual @{ method = 'folder'; port = '5678' }
    try {
        Invoke-WithInstalls @($ownFolder2) {
            Test-Case -Name 'another-folder-name' -InstallArgs (@('/METHOD=folder', '/PORT=1') + $another) -NoDir -ExpectExit 1 `
                -ExpectInLog @('(?m)^Suggested: .:\\.*\\Programs\\n8n-2, ')
        }
    }
    finally { Remove-Item -Path $usual -Recurse -Force }
}
# In Docker it is the next one without another project too, and nobody is asked, because nobody has chosen that folder.
$usualDocker = Join-Path $env:LOCALAPPDATA 'Programs\n8n-docker'
if ((Test-Path $usualDocker) -or (Test-Path "$usualDocker-2")) { Write-Host ''; Write-Host "docker-foreign-suggested was left out: there is already something in $usualDocker" }
else {
    New-Item -ItemType Directory -Path $usualDocker -Force | Out-Null
    Set-Content -Path (Join-Path $usualDocker 'compose.yaml') -Value 'services: {}' -Encoding ascii
    $suggested = @('/METHOD=docker', '/PORT=1', '/FAKEDOCKER=ready', '/FAKEHUB=2.50.18;3.6.8')
    $saysNext = @('(?m)^The folder .:\\.*\\Programs\\n8n-docker contains the file compose\.yaml of another Docker project\. Using .:\\.*\\Programs\\n8n-docker-2\.\s*$', '(?m)^Suggested: .:\\.*\\Programs\\n8n-docker-2, ')
    try {
        Test-Case -Name 'docker-foreign-suggested' -InstallArgs $suggested -NoDir -ExpectExit 1 -ExpectInLog $saysNext -ExpectNotInLog @('(?m)^\? ')
        Test-Case -Name 'docker-foreign-suggested-express' -InstallArgs ($suggested[1..3] + '/FAKECHOICE=express') -NoDir -ExpectExit 1 -ExpectInLog $saysNext -ExpectNotInLog @('(?m)^\? ')
    }
    finally { Remove-Item -Path $usualDocker -Recurse -Force }
}
# A user account has room for one n8n, so the folder of the one that is there is suggested.
Invoke-WithInstalls @($userAccount) {
    Test-Case -Name 'another-global' -InstallArgs (@('/METHOD=global', '/PORT=1') + $another) -NoDir -ExpectExit 1 `
        -ExpectInLog @('(?m)^Suggested: .:\\.*\\other-install, ')
}

# --- a folder of its own ----------------------------------------------------
$room = '(?m)^Free space on [A-Z]: \d+ MB\r?$'
Test-Case -Name 'folder' -InstallArgs @('/METHOD=folder', '/PORT=5690') `
    -ExpectInLog @('Method: folder\s+Port: 5690', ('(?s)' + $room + '.*npm\.cmd" install n8n@2 .*' + $room), 'latest-v24\.x/SHASUMS256\.txt', 'npm\.cmd" install n8n@2 ', 'would write .*\\\.npmrc', 'would write .*\\start-n8n\.cmd', $checkOn, $ownLink, $timeZone, $zoneInReadme, $howToUpdate, $limits, $itsSettings, $filesHere, $boxOn, $nodesOn, ($commandBox -f ' ', '')) `
    -ExpectNotInLog @('\.old', 'n8n-update', 'would delete', 'without its window')
# The pages show the number of the n8n that is going to be installed, as the check for updates has found it.
$versionIs = '(?m)^n8n version: {0}\r?$'
Test-Case -Name 'folder-number' -InstallArgs @('/METHOD=folder', (Set-Answer 'folder-number' @($ownNewest) -n8n $foundVersions)) `
    -ExpectInLog @('(?m)^n8n version: 2\.50\.17\r?\nNode\.js version: v24 \(downloaded to the installation folder\)\r?$')
# The n8n command has its settings from the same file. It is found on the PATH, and for a command that is typed with quotes,
# "n8n", Windows only gives a subroutine the folder that the command is in. (npm's own commands do it like this too.)
Test-Case -Name 'folder-command' -InstallArgs @('/METHOD=folder', '/ADDPATH=1', '/CHECKUPDATES=0', '/TZ=Europe/Berlin') `
    -ExpectInLog @($checkOff, ($commandBox -f 'x', ''), ($settingsWith + 'set "GENERIC_TIMEZONE=Europe/Berlin"'), ('(?s)--- n8n\.cmd would contain:.*:find_dp0\r?\nset "dp0=%~dp0"\r?\nexit /b\r?\n.*call :find_dp0\r?\n.*pushd "%dp0%\.\."\r?\ncall \.\\n8n-env\.cmd\r?\npopd\r?\n' + $ownLink))
# Windows has names of its own for the time zones. For one that Setup does not know, n8n goes by UTC, and the log says so.
Test-Case -Name 'folder-time-zone' -InstallArgs @('/METHOD=folder', '/FAKEZONE="Greenland Standard Time"') `
    -ExpectInLog @(($settingsWith + 'set "GENERIC_TIMEZONE=America/Nuuk"'), ($readme + 'of this computer:\r?\n\r?\n +set "GENERIC_TIMEZONE=America/Nuuk"'))
Test-Case -Name 'folder-unknown-zone' -InstallArgs @('/METHOD=folder', '/FAKEZONE="Nowhere Standard Time"') `
    -ExpectInLog @(($settingsWith + 'set "GENERIC_TIMEZONE=UTC"'), 'Unknown Windows time zone: Nowhere Standard Time\. Using UTC\.')

# A folder that only holds what an earlier install left (the data an uninstall keeps, and the cache n8n makes next to it)
# is fine to install into; a folder with anything else in it needs a yes from the person (a silent install answers no
# and stops). The uninstaller keeps the data and removes the cache.
Test-Case -Name 'folder-with-kept-data' -InstallArgs @('/METHOD=folder') -PreCreate @('.n8n\database.sqlite', '.cache\n8n\cache.json') `
    -ExpectNotInLog @('is not empty\. It contains other files') `
    -AfterUninstall {
        param($dir)
        Check (Test-Path "$dir\.n8n\database.sqlite") 'the data is kept'
        Check (-not (Test-Path "$dir\.cache")) 'the cache of n8n is gone'
    }
Test-Case -Name 'folder-file-in-use' -InstallArgs @('/METHOD=folder') -InUse 'node_modules\n8n\in use.txt'
Test-Case -Name 'folder-with-other-files' -InstallArgs @('/METHOD=folder') -PreCreate @('my notes.txt', '.n8n\database.sqlite') -ExpectExit 1 `
    -ExpectInLog @('is not empty\. It contains other files, for example "my notes\.txt"')

# Installing again into the same folder is an update. npm puts the new n8n into the folder n8n-update, and the old one can go on
# meanwhile. Then n8n is stopped and backed up, and the new one takes its place: the old files get .old behind their names until the
# new n8n has started, and when it cannot start they get their names back. Parts of n8n are built for one line of Node.js, so when
# the line has changed (up to version 0.3.1 it was Node.js v22), npm runs with a new Node.js, and that one takes its place too.
# /FAKEFOLDERNODE is the version of the Node.js that the folder pretends to have.
$n8nFiles = @('node\node.exe', 'node_modules\n8n\bin\n8n', 'node_modules\n8n\package.json', 'package.json', 'package-lock.json', '.npmrc', '.n8n\database.sqlite')
$oldFiles = @('node.old\node.exe', 'node_modules.old\n8n\bin\n8n', 'package-lock.json.old', 'package.json.old', '.npmrc.old')
function Get-Rename([string]$from, [string]$to) { return "would rename [^\r\n]*\\$from to [^\r\n]*\\$to\r?\n" }
function Get-Deleted([string[]]$names) { return ($names | ForEach-Object { "would delete [^\r\n]*\\$_\r?\n" }) -join '.*' }
$newNode = 'node-v24\.x-win-x64'
$runsNpm = 'would write [^\r\n]*\\n8n-update\\\.npmrc\r?\n.*\\{0}\\npm\.cmd" install n8n@2 '
$stopsHere = 'would stop an n8n that runs from '
$nodeAside = Get-Rename 'node' 'node\.old'
$n8nParts = 'node_modules', 'package-lock\.json', 'package\.json', '\.npmrc'
$n8nOld = $n8nParts | ForEach-Object { "$_\.old" }
$n8nAside = ($n8nParts | ForEach-Object { Get-Rename $_ "$_\.old" }) -join '.*'
$nodeIn = Get-Rename $newNode 'node'
$n8nIn = ($n8nParts | ForEach-Object { Get-Rename "n8n-update\\$_" $_ }) -join '.*'
$hasStarted = 'would start [^\r\n]*\\start-n8n\.cmd without its window\r?\n.*wait-n8n\.ps1" -Url "http://localhost:\d+" -ProcessId .*would stop it again\r?\n'
$isDone = 'n8n-installer\.ini: the change is complete'
# With a new Node.js: that and n8n are there before n8n is stopped, and the old ones go after the new ones have started.
$setAside = "(?s)latest-v24\.x/SHASUMS256\.txt.*$($runsNpm -f $newNode).*$stopsHere.*$nodeAside.*$n8nAside.*$nodeIn.*$n8nIn"
$oldRemoved = "(?s)$hasStarted.*$isDone.*$(Get-Deleted (@('node\.old') + $n8nOld))"
$stillThere = 'The existing n8n installation was not changed\.'
# Setup asks that n8n whether it starts, before it says so.
$asksIt = '(?m)^\(dry run\) would ask: "[^\r\n]*\\node\\node\.exe" "[^"\r\n]*\\node_modules\\n8n\\bin\\n8n" --version'
# (The settings file stays with the data. $Settings is that of the case.)
$onlyDataLeft = {
    param($dir)
    Test-Left $dir $(if ($Settings) { '.n8n', 'n8n-env.cmd' } else { '.n8n' })
}
Test-Case -Name 'folder-update-from-node-22' -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=22.24.0') `
    -Record @{ method = 'folder'; installer_version = '0.3.1' } -PreCreate $n8nFiles -KeepInFolder $n8nFiles `
    -ExpectInLog @('n8n v2 requires Node\.js v24 \(installed version: 22\.24\.0\)\. Node\.js and n8n are reinstalled\. Workflows and settings are preserved\.', $setAside, $oldRemoved) `
    -ExpectNotInLog @('is already installed in this folder', 'was interrupted\.', '\.old to ') -AfterUninstall $onlyDataLeft
Test-Case -Name 'folder-update-same-node' -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=24.11.0') `
    -Record @{ method = 'folder'; node_version = 'v24.11.0' } -PreCreate $n8nFiles -KeepInFolder $n8nFiles `
    -ExpectInLog @('Node\.js version 24\.11\.0 is already installed in this folder\.', "(?s)$($runsNpm -f 'node').*$stopsHere.*$n8nAside.*$n8nIn.*$hasStarted.*$isDone.*$(Get-Deleted $n8nOld)") `
    -ExpectNotInLog @('SHASUMS256', $nodeAside, 'would delete [^\r\n]*\\node\.old', 'reinstalled') -AfterUninstall $onlyDataLeft
# npm does not get it done. The old n8n was not even stopped then, and only what npm has made so far is deleted.
Test-Case -Name 'folder-update-fails' -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=22.24.0') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -Record @{ method = 'folder'; installer_version = '0.3.1' } -PreCreate ($n8nFiles + 'n8n-update\package.json') -KeepInFolder $n8nFiles `
    -ExpectInLog @("(?s)FAILED: n8n could not be installed\..*$(Get-Deleted 'n8n-update').*$stillThere", $asksIt) -ExpectNotInLog @($stopsHere, 'would rename', '== Creating a backup', '\.old', 'n8n-installer\.ini: ')
Test-Case -Name 'folder-update-same-node-fails' -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=24.11.0') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -Record @{ method = 'folder'; node_version = 'v24.11.0' } -PreCreate $n8nFiles -KeepInFolder $n8nFiles `
    -ExpectInLog @("(?s)FAILED: n8n could not be installed\..*$(Get-Deleted 'n8n-update').*$stillThere") -ExpectNotInLog @($stopsHere, 'would rename', 'would delete [^\r\n]*\\node')
# What an update that was cut off has left goes first: an n8n-update that nobody needs, and the .old files of an update that was done.
Test-Case -Name 'folder-old-copies-left' -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=24.24.0') `
    -Record @{ method = 'folder'; node_version = 'v24.24.0' } -PreCreate ($n8nFiles + $oldFiles + @('n8n-update\package.json', 'node-v24.24.0-win-x64\node.exe')) -KeepInFolder ($n8nFiles + $oldFiles) `
    -ExpectInLog @('Node\.js version 24\.24\.0 is already installed in this folder\.', "(?s)== Removing temporary files of a previous update\.\.\..*$(Get-Deleted (@('n8n-update', 'node\.old') + $n8nOld + 'node-v24\.24\.0-win-x64')).*$($runsNpm -f 'node')") `
    -ExpectNotInLog @('SHASUMS256', $nodeAside, 'would delete [^\r\n]*\\node\r?\n', 'would delete [^\r\n]*\\node_modules\r?\n') -AfterUninstall $onlyDataLeft
# What an update that was cut off left behind is not "other files", also when the rest was uninstalled meanwhile.
Test-Case -Name 'folder-only-old-copies' -InstallArgs @('/METHOD=folder') -PreCreate ($oldFiles + @('.n8n\database.sqlite')) `
    -ExpectNotInLog @('is not empty\. It contains other files') -AfterUninstall $onlyDataLeft
# A folder of the old batch installer has n8n, but no Node.js of its own, and no file with settings for npm.
$batAside = ($n8nParts -ne '\.npmrc' | ForEach-Object { Get-Rename $_ "$_\.old" }) -join '.*'
$batFiles = @('node_modules\n8n\package.json', 'package.json', 'package-lock.json', 'start_n8n.bat', '.n8n\database.sqlite')
Test-Case -Name 'folder-of-the-old-bat' -InstallArgs @('/METHOD=folder') -PreCreate $batFiles -KeepInFolder $batFiles `
    -ExpectInLog @("(?s)latest-v24\.x/SHASUMS256\.txt.*$($runsNpm -f $newNode).*$stopsHere.*$batAside.*$nodeIn.*$n8nIn.*$(Get-Deleted ($n8nOld -ne '\.npmrc\.old'))") `
    -ExpectNotInLog @('\\node\.old', 'without its window', 'n8n-installer\.ini: ') `
    -AfterUninstall {
        param($dir)
        Check ((Test-Path "$dir\.n8n\database.sqlite") -and (Test-Path "$dir\start_n8n.bat")) 'the data and the start file of the old batch installer are kept'
        Check (-not (Test-Path "$dir\node_modules")) 'the files of n8n are gone'
    }

# Windows gives Setup its PATH once, when it starts. What was installed since then is only on the one in the registry, so Setup reads that too.
# The folders that it was started with and that are not in there come after it.
Test-Case -Name 'path-read-again' -InstallArgs @('/METHOD=folder', '/FAKEPATH="C:\Windows\;C:\only here"') `
    -ExpectInLog @('(?im)^  PATH: (?:[^\r\n]+;)?C:\\Windows\\system32;(?:[^\r\n]+;)?C:\\only here\r?$') -ExpectNotInLog @('(?m)^  PATH: [^\r\n]*%', '(?im)^  PATH: [^\r\n]*;C:\\Windows\\?;(?:[^\r\n]+;)?C:\\Windows\\?;')

# When the look at the ports does not work, nobody is told that a port is free: the log says it was not looked at.
Test-Case -Name 'folder-port-check-fails' -InstallArgs @('/METHOD=folder', '/FAKEPORTSMSG="Access is denied."') `
    -ExpectInLog @('Warning: The port availability could not be checked\. Error: Access is denied\.', '  Address: http://localhost:5678 The port availability could not be checked\. Error: Access is denied\.') `
    -ExpectNotInLog @('\(port available\)')

# --- a port that is in use ---------------------------------------------------
# /FAKEUSEDPORTS=5678;5690 are ports that programs have. /FAKEUSER="Skype|C:\Skype\Skype.exe|window" is the program: its name in Windows, its file and
# its kind. /FAKEPORTUSER=web is what port-user.ps1 finds out: the name of the container or of the Linux distribution, or (/FAKEPORTUSERMSG) why it did not.
# The page "Network Settings" is in the log. n8n uses the next port too, except in Docker.
$skype = '/FAKEUSER="Skype|C:\Skype\Skype.exe|window"'
$dockerHasIt = '/FAKEUSER="|C:\Docker\com.docker.backend.exe|background"'
$linuxHasIt = '/FAKEUSER="|C:\WSL\wslrelay.exe|console"'
function Get-NetPage([string]$line) { return '(?m)^The page "Network Settings":\r?\n(?:  [^\r\n]*\r?\n)*?  ' + $line + '\s*$' }
function Get-PortLine([string]$by, [string]$next = 'Next available port: 5679') { return Get-NetPage "Port 5678 is already in use$by\. $next" }
# Next asks, and offers the next free port. /FAKEBUTTONS says which button is clicked. Without it the port stays as it is.
function Get-PortQuestion([string]$by, [string]$answer = 'Keep port 5678', [int]$next = 5679) { return "\? Port 5678 is already in use$by\.\s+n8n can use port $next instead\.\s+-> $answer" }
$portOf = $settingsWith + 'set "N8N_PORT={0}"'
$offersTwo = '\? Port 5679 is already in use by Skype \(Skype\.exe\)\. n8n requires ports 5678 and 5679\.\s+n8n can use ports 5680 and 5681 instead\.\s+-> {0}'
Test-Case -Name 'port-program' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $skype) `
    -ExpectInLog @((Get-PortLine ' by Skype \(Skype\.exe\)' ('Next available port: 5679' + $tip + 'Process ID \d+: C:\\Skype\\Skype\.exe')), (Get-PortQuestion ' by Skype \(Skype\.exe\)'), ($portOf -f 5678))
Test-Case -Name 'port-free' -InstallArgs @('/METHOD=folder', $skype) -ExpectInLog @(Get-NetPage 'Address: http://localhost:5678 \(port available\)') -ExpectNotInLog @('is already in use')
Test-Case -Name 'port-second' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5679', $skype) `
    -ExpectInLog @((Get-NetPage 'Port 5679 is already in use by Skype \(Skype\.exe\)\. n8n requires ports 5678 and 5679\. Next available port: 5680[^\r\n]*\r?\n[^\r\n]*'),
        ($offersTwo -f 'Keep port 5678'))
Test-Case -Name 'port-docker-one' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=ready', '/FAKEUSEDPORTS=5679', $skype) -StopShortcut `
    -ExpectInLog @(Get-NetPage 'Address: http://localhost:5678 \(port available\)') -ExpectNotInLog @('is already in use')
# Windows gives a program without a description the name of its file.
Test-Case -Name 'port-name-is-the-file' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', '/FAKEUSER="node.exe|C:\tools\node.exe|console"') `
    -ExpectInLog @((Get-PortLine ' by node\.exe' ('Next available port: 5679' + $tip + 'Process ID \d+: C:\\tools\\node\.exe')), (Get-PortQuestion ' by node\.exe'))
Test-Case -Name 'port-two-programs' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', '/FAKEUSER="Skype|C:\Skype\Skype.exe|window;Python|C:\Python\python.exe|console"') `
    -ExpectInLog @((Get-PortQuestion ' by Skype \(Skype\.exe\) and Python \(python\.exe\)'))
Test-Case -Name 'port-service' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', '/FAKEUSER="World Wide Web Publishing Service|C:\Windows\System32\svchost.exe|service"') `
    -ExpectInLog @((Get-PortQuestion ' by World Wide Web Publishing Service \(Windows service\)'))
Test-Case -Name 'port-windows-itself' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', '/FAKEUSER="||system"') -ExpectInLog @((Get-PortQuestion ' by Windows \(System\)'))
Test-Case -Name 'port-forwarding' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', '/FAKEUSER="IP Helper|C:\Windows\System32\svchost.exe|service"', '/FAKENETSH="0.0.0.0 5678 172.20.1.2 5679"') `
    -ExpectInLog @((Get-PortQuestion ' by port forwarding to 172\.20\.1\.2:5679'))
Test-Case -Name 'port-nobody-known' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678') -ExpectInLog @((Get-PortLine ''), (Get-PortQuestion ''))
# Docker Desktop and WSL2 have one program for all ports. Which container or distribution it is comes a moment later, and the page does not wait for it.
Test-Case -Name 'port-container' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $dockerHasIt, '/FAKEPORTUSER=web') `
    -ExpectInLog @('port-user\.ps1"? -Port 5678 -Of docker', '(?s)The page "Network Settings":.*  Port 5678 is already in use by Docker Desktop \(com\.docker\.backend\.exe\)\..*  Port 5678 is already in use by web \(Docker container\)\. Next available port: 5679',
        (Get-PortQuestion ' by web \(Docker container\)'))
Test-Case -Name 'port-container-unknown' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $dockerHasIt, '/FAKEPORTUSERMSG="No response within 15 seconds."') `
    -ExpectInLog @((Get-PortQuestion ' by Docker Desktop \(com\.docker\.backend\.exe\)'), 'The container that uses port 5678 could not be determined\. Error: No response within 15 seconds\.')
Test-Case -Name 'port-distribution' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $linuxHasIt, '/FAKEPORTUSER=Ubuntu') -ExpectInLog @('port-user\.ps1"? -Port 5678 -Of wsl', (Get-PortQuestion ' by Ubuntu \(WSL2\)'))
Test-Case -Name 'port-distribution-unknown' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $linuxHasIt) -ExpectInLog @((Get-PortQuestion ' by WSL2 \(wslrelay\.exe\)'))
# The n8n that is in the folder has its ports itself, and the one that is taken over too. That is no other program.
$itsOwn = Get-NetPage 'Address: http://localhost:5678 \(used by the current installation\)'
$inFolderAlready = @{ Record = @{ method = 'folder'; port = '5678'; node_version = 'v24.11.0' }; PreCreate = $n8nFiles; KeepInFolder = $n8nFiles }
Test-Case -Name 'port-own-folder' -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=24.11.0', '/FAKEUSEDPORTS=5678;5679', "/FAKEUSER=`"n8n|$work\port-own-folder\node\node.exe|console`"") @inFolderAlready `
    -ExpectInLog @($itsOwn) -ExpectNotInLog @('is already in use') -AfterUninstall $onlyDataLeft
Test-Case -Name 'port-own-folder-other-program' -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=24.11.0', '/FAKEUSEDPORTS=5678', $skype) @inFolderAlready `
    -ExpectInLog @((Get-PortQuestion ' by Skype \(Skype\.exe\)')) -ExpectNotInLog @($itsOwn) -AfterUninstall $onlyDataLeft
$inDockerAlready = @{ Record = @{ method = 'docker'; port = '5678'; docker_name = 'n8n'; docker_volume = 'n8n_data' } }
Test-Case -Name 'port-own-docker' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=ready', '/FAKEHUB=2.50.18;3.6.8', '/FAKEUSEDPORTS=5678', $dockerHasIt, '/FAKEPORTUSER=n8n') @inDockerAlready -StopShortcut `
    -ExpectInLog @($itsOwn) -ExpectNotInLog @('is already in use')
# (Until Docker has said which container it is, the record of the installation counts.)
Test-Case -Name 'port-own-docker-other' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=ready', '/FAKEHUB=2.50.18;3.6.8', '/FAKEUSEDPORTS=5678', $dockerHasIt, '/FAKEPORTUSER=web') @inDockerAlready -StopShortcut `
    -ExpectInLog @((Get-PortQuestion ' by web \(Docker container\)'), 'The page "Network Settings":\r?\n  Address: [^\r\n]* \(used by the current installation\)\r?\n  Port 5678 is already in use by web \(Docker container\)\.')
# Another n8n of this installer
Invoke-WithOtherInstall @{ method = 'folder'; port = '5678' } {
    Test-Case -Name 'port-other-n8n' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', "/FAKEUSER=`"node.exe|$work\other-install\node\node.exe|console`"") `
        -ExpectInLog @((Get-PortQuestion ' by n8n \([^\r\n]*\\other-install\)' -next 5680))
}
Invoke-WithOtherInstall @{ method = 'docker'; port = '5678'; docker_name = 'n8n-2'; docker_volume = 'n8n_data_2' } {
    Test-Case -Name 'port-other-n8n-docker' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $dockerHasIt, '/FAKEPORTUSER=n8n-2') -ExpectInLog @((Get-PortQuestion ' by n8n \([^\r\n]*\\other-install\)'))
}
$bySkype = ' by Skype \(Skype\.exe\)'
Test-Case -Name 'port-use-next' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $skype, '/FAKEBUTTONS="Use port 5679"') `
    -ExpectInLog @((Get-PortQuestion $bySkype 'Use port 5679'), ($portOf -f 5679)) -ExpectNotInLog @(($portOf -f 5678))
Test-Case -Name 'port-keep' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $skype, '/FAKEBUTTONS="Keep port 5678"') -ExpectInLog @((Get-PortQuestion $bySkype), ($portOf -f 5678))
Test-Case -Name 'port-cancel' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $skype, '/FAKEBUTTONS=Cancel') -ExpectExit 1 -ExpectInLog @(Get-PortQuestion $bySkype 'Cancel') `
    -ExpectNotInLog @('would write')
Test-Case -Name 'port-second-use-next' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5679', $skype, '/FAKEBUTTONS="Use port 5680"') -ExpectInLog @(($offersTwo -f 'Use port 5680'), ($portOf -f 5680))
# A silent install asks nobody and goes on. (/FAKESILENT makes it one.)
Test-Case -Name 'port-silent' -InstallArgs @('/METHOD=folder', '/FAKEUSEDPORTS=5678', $skype, '/FAKESILENT=user') `
    -ExpectInLog @('(?m)^Port 5678 is already in use by Skype \(Skype\.exe\)\. Continuing\.\s*$', ($portOf -f 5678)) -ExpectNotInLog @('\? Port 5678')
# Every second port up to 5720 is taken, so no two of them in a row are free.
$noneFree = '/FAKEUSEDPORTS=' + ((0..21 | ForEach-Object { 5678 + 2 * $_ }) -join ';')
$anyway = '\? Port 5678 is already in use by Skype \(Skype\.exe\)\.\s+Do you want to continue anyway\?\s+-> {0}'
Test-Case -Name 'port-none-free' -InstallArgs @('/METHOD=folder', $noneFree, $skype, '/FAKEANSWER=yes') -ExpectInLog @((Get-PortLine ' by Skype \(Skype\.exe\)' 'Enter a different port\.[^\r\n]*\r?\n[^\r\n]*'), ($anyway -f 1), ($portOf -f 5678))
Test-Case -Name 'port-none-free-no' -InstallArgs @('/METHOD=folder', $noneFree, $skype, '/FAKEANSWER=no') -ExpectExit 1 -ExpectInLog @($anyway -f 0) -ExpectNotInLog @('would write')

# --- the user account, with a Node.js that fits and one that does not -------
Test-Case -Name 'global' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') `
    -ExpectInLog @('npm install -g n8n@2 --allow-scripts=sqlite3', $checkOn, $ownLink, $timeZone, $zoneInReadme, $howToUpdate, $limits, $itsSettings, $filesHere, $boxOn, $nodesOn,
        ($commandBox -f '-', ': Already included in npm global install\.'))

Test-Case -Name 'global-update-fails' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -Record @{ method = 'global'; port = '5678' } `
    -ExpectInLog @('(?s)npm install -g n8n@2 .*\(dry run\) would ask: "[^\r\n]*\\cmd\.exe" /S /C "node "[^"\r\n]*\\n8n\\bin\\n8n" --version"\s.*FAILED: n8n could not be installed\.')
Test-Case -Name 'global-try-again' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', '/FAKEBUTTONS="Try again"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @('(?s)npm install -g n8n@2 .*\? n8n could not be installed\. npm failed with exit code 1\.\s+Resolve the error, then click Try again\..*-> Try again.*npm install -g n8n@2 .*-> Cancel.*FAILED: n8n could not be installed\.')

# Setup installs Node.js v24 when it is not there, with Node.js' own installer. Windows asks the person for administrator rights then.
# /FAKEMSI= says how that installer ends each time: its exit code, and behind a : which version is there after it ('' for none, ! for one
# that does not start). A dry run is like the wizard, and with /FAKESILENT=admin or user like a silent install with or without these rights.
$getsList = 'would download https://nodejs\.org/dist/latest-v24\.x/SHASUMS256\.txt'
$getsMsi = "$getsList\r?\n.*would download https://nodejs\.org/dist/latest-v24\.x/node-v24\.24\.0-x64\.msi"
$installsNode = '== Installing Node\.js v24\.\.\.\r?\n'
$itsOptions = '{0} /norestart MSIRESTARTMANAGERCONTROL=DisableShutdown /l\*v "[^"\r\n]*\\node-[^"\r\n]*\.log"'
$runsMsi = 'would run: [A-Z]:\\[^"\r\n]*\\msiexec\.exe {0} "[^"\r\n]*\\node-v24\.24\.0-x64\.msi" ' + $itsOptions.Replace('{0}', '{1}') + '\r?\n'
$isReady = 'Node\.js version 24\.24\.0 is ready\.\r?\n'
$npmGets2 = 'npm install -g n8n@2 --allow-scripts=sqlite3'
$putsNode = $installsNode + '.*' + ($runsMsi -f '/i', '/passive') + '.*' + $isReady
$aloneNode = @('msiexec', 'nodejs\.org', 'nvm\.exe')
$bringsNode = @{ ExpectInLog = @("(?s)$getsMsi.*$putsNode.*$npmGets2"); ExpectNotInLog = @('nvm\.exe', ' /x ') }
$nodeInSummary = '(?s)\nThe summary:(?:(?!\nShortcuts: ).)*\r?\nNode\.js version: {0}\r?\n\r?\nInstallation folder:'
Test-Case -Name 'global-old-node' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0') @bringsNode
Test-Case -Name 'global-old-node-summary' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0') -ExpectInLog @($nodeInSummary -f 'v24 \(replaces version 22\.20\.0\)')
Test-Case -Name 'global-no-node' -InstallArgs @('/METHOD=global', '/FAKENODE=') @bringsNode
Test-Case -Name 'global-no-node-summary' -InstallArgs @('/METHOD=global', '/FAKENODE=') -ExpectInLog @($nodeInSummary -f '24 \(installed for all users\)')
Test-Case -Name 'global-node-unpacked' -InstallArgs @('/METHOD=global', '/FAKENODE=22.11.0', '/FAKENODEMSI=') @bringsNode
Test-Case -Name 'global-node-fails' -InstallArgs @('/METHOD=global', '/FAKENODEMSG="node --version failed with exit code 3: the application failed to start"') @bringsNode
Test-Case -Name 'global-node-there' -InstallArgs @('/METHOD=global', '/FAKENODE=24.0.0') -ExpectInLog @($npmGets2, ($nodeInSummary -f '24\.0\.0 \(already installed\)')) -ExpectNotInLog $aloneNode
# Node.js' own installer does not replace a later version. So that one is removed first.
$removesNode = '== Removing Node\.js version 26\.15\.1\.\.\.\r?\n.*would run: [A-Z]:\\[^"\r\n]*\\msiexec\.exe /x \{{[0-9A-F-]{{36}}\}} ' + $itsOptions + '\r?\n'
Test-Case -Name 'global-newer-node' -InstallArgs @('/METHOD=global', '/FAKENODE=26.15.1') `
    -ExpectInLog @("(?s)$getsMsi.*$($removesNode -f '/passive').*$putsNode.*$npmGets2", ($nodeInSummary -f 'v24 \(replaces version 26\.15\.1\)'))
Test-Case -Name 'global-newer-node-admin' -InstallArgs @('/METHOD=global', '/FAKENODE=26.15.1', '/FAKESILENT=admin') `
    -ExpectInLog @("(?s)$getsMsi.*$($removesNode -f '/qn').*$installsNode.*$($runsMsi -f '/i', '/qn').*$isReady.*$npmGets2")
Test-Case -Name 'global-old-node-admin' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKESILENT=admin') `
    -ExpectInLog @("(?s)$getsMsi.*$installsNode.*$($runsMsi -f '/i', '/qn').*$isReady.*$npmGets2")
# The same version is there, but it does not run. Then its files are installed again. When npm was left out, everything is.
Test-Case -Name 'global-node-repair' -InstallArgs @('/METHOD=global', '/FAKENODE=', '/FAKENODEMSI=24.24.0!') -ExpectInLog @("(?s)$getsMsi.*$installsNode.*$($runsMsi -f '/fa', '/passive').*$isReady.*$npmGets2")
Test-Case -Name 'global-node-no-npm' -InstallArgs @('/METHOD=global', '/FAKENODE=24.24.0', '/FAKENPM=') `
    -ExpectInLog @("(?s)$getsMsi.*$installsNode.*$($runsMsi -f '/i', '/passive ADDLOCAL=ALL').*$isReady.*$npmGets2")

# The Node.js of the start script. It is the one on the PATH, except when that is another one.
$startsWithNode = '(?s)--- start-n8n\.cmd would contain:(?:(?!--- end of ).)*\r?\nset "PATH={0};%PATH%"\r?\ntitle n8n\r?\n'
$startsWithPath = '(?s)--- start-n8n\.cmd would contain:(?:(?!--- end of ).)*#update-n8n"\r?\ntitle n8n\r?\n'
Test-Case -Name 'global-node-on-path' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0') -ExpectInLog @($startsWithPath)
Test-Case -Name 'global-node-second' -InstallArgs @('/METHOD=global', '/FAKENODE=22.11.0', '/FAKENODEMSI=24.10.0') -ExpectInLog @(($startsWithNode -f 'C:\\Program Files\\nodejs'), $npmGets2) -ExpectNotInLog $aloneNode
Test-Case -Name 'global-node-second-new' -InstallArgs @('/METHOD=global', '/FAKENODE=22.11.0', '/FAKENODEMSI=') -ExpectInLog @(($startsWithNode -f 'C:\\Program Files\\nodejs'), "(?s)$putsNode.*$npmGets2")

# nvm for Windows installs it next to the other versions, without administrator rights. Every version has its own global npm folder.
$oneNvm = '/FAKENVM="C:\t\nvm|22.22.2"'
$usesNvm = '== Installing Node\.js v24 with nvm for Windows\.\.\.\r?\n.*would run: C:\\t\\nvm\\nvm\.exe install 24\r?\n.*' + $isReady
Test-Case -Name 'global-nvm' -InstallArgs @('/METHOD=global', '/FAKENODE=22.22.2', $oneNvm) `
    -ExpectInLog @("(?s)$usesNvm.*$npmGets2.*n8n is installed in C:\\t\\nvm\\v24\.24\.0\\node_modules\r?\n", ($startsWithNode -f 'C:\\t\\nvm\\v24\.24\.0'), '(?m)^call n8n start\r?$',
        ($nodeInSummary -f '24 \(installed with nvm for Windows\)')) `
    -ExpectNotInLog @('msiexec', 'nodejs\.org', 'nvm\.exe use') -UninstallIn @('would delete C:\\t\\nvm\\v24\.24\.0\\node_modules\\n8n', 'npm uninstall -g n8n --prefix "C:\\t\\nvm\\v24\.24\.0"')
Test-Case -Name 'global-nvm-no-rights' -InstallArgs @('/METHOD=global', '/FAKENODE=22.22.2', $oneNvm, '/FAKESILENT=user') -ExpectInLog @("(?s)$usesNvm.*$npmGets2")
Test-Case -Name 'global-nvm-has-24' -InstallArgs @('/METHOD=global', '/FAKENODE=22.22.2', '/FAKENVM="C:\t\nvm|24.9.0;22.22.2;24.10.0"') `
    -ExpectInLog @(($startsWithNode -f 'C:\\t\\nvm\\v24\.10\.0'), $npmGets2) -ExpectNotInLog $aloneNode
$nvmFailed = 'nvm for Windows could not install Node\.js v24\.'
Test-Case -Name 'global-nvm-fails' -InstallArgs @('/METHOD=global', '/FAKENODE=22.22.2', $oneNvm, '/FAKEFAIL="install 24"', '/FAKETOOLSAID="Could not retrieve https://nodejs.org/dist/index.json."') `
    -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectNotInLog @($npmGets2, 'msiexec') `
    -ExpectInLog @("(?s)\? $nvmFailed\r?\n\r?\nRun ""nvm install 24"" in a terminal, then click Try again\.\r?\n\r?\nError: Could not retrieve [^\r\n]+  -> Cancel\r?\n",
        (Get-LastMessage 'Installation failed' "$nvmFailed\r?\n\r?\nNo changes were made\. Run ""nvm install 24"" in a terminal, then run Setup again\.\r?\n\r?\nError: Could not retrieve https://nodejs\.org/dist/index\.json\."))

# The prompt of Windows is declined, or the person cancels the installation of Node.js. Then Setup asks, and nothing has changed.
$declined = 'Node\.js v24 was not installed\. The installation was canceled or administrator rights were not granted\.'
$nothingDone = 'No changes were made\.'
$askAgain = '\? {0}\r?\n\r?\n{1}  -> {2}\r?\n'
$confirm = 'Click Try again, then click Yes when Windows prompts for permission\.'
Test-Case -Name 'global-node-declined' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI="1602;0"', '/FAKEBUTTONS="Try again"') `
    -ExpectInLog @("(?s)$($runsMsi -f '/i', '/passive').*$($askAgain -f $declined, $confirm, 'Try again').*$($runsMsi -f '/i', '/passive').*$isReady.*$npmGets2")
Test-Case -Name 'global-node-canceled' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI=1602', '/FAKEBUTTONS=Cancel') -ExpectExit 3 -ExpectNotInLog @($npmGets2) `
    -ExpectInLog @(("(?s)" + ($askAgain -f $declined, $confirm, 'Cancel')), (Get-LastMessage 'Installation canceled' "$declined\r?\n\r?\n$nothingDone"))
Test-Case -Name 'global-newer-node-declined' -InstallArgs @('/METHOD=global', '/FAKENODE=26.15.1', '/FAKEMSI=1602', '/FAKEBUTTONS=Cancel') -ExpectExit 3 -ExpectNotInLog @($installsNode, $npmGets2) `
    -ExpectInLog @(Get-LastMessage 'Installation canceled' "$declined\r?\n\r?\n$nothingDone")
# The later version is gone already when the second prompt is declined.
$wasRemoved = 'Node\.js version {0} was removed\. n8n requires Node\.js v24\. Run Setup again to install it\.'
Test-Case -Name 'global-newer-node-declined-second' -InstallArgs @('/METHOD=global', '/FAKENODE=26.15.1', '/FAKEMSI="0;1602"', '/FAKEBUTTONS=Cancel') -ExpectExit 3 -ExpectNotInLog @($npmGets2, $nothingDone) `
    -ExpectInLog @(Get-LastMessage 'Installation canceled' "$declined\r?\n\r?\n$($wasRemoved -f '26\.15\.1')")
Test-Case -Name 'global-newer-node-second-again' -InstallArgs @('/METHOD=global', '/FAKENODE=26.15.1', '/FAKEMSI="0;1602;0"', '/FAKEBUTTONS="Try again"') `
    -ExpectInLog @("(?s) /x .*$($runsMsi -f '/i', '/passive').*-> Try again(?:(?! /x ).)*$($runsMsi -f '/i', '/passive').*$isReady.*$npmGets2")
# Windows installs one program at a time.
$isBusy = 'Node\.js v24 could not be installed because another installation is in progress\.'
Test-Case -Name 'global-node-busy' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI="1618;0"', '/FAKEBUTTONS="Try again"') `
    -ExpectInLog @("(?s)$($askAgain -f $isBusy, 'Wait until the other installation is complete, then click Try again\.', 'Try again').*$isReady.*$npmGets2")
$notInstalled = 'Node\.js v24 could not be installed\.'
$itsError = 'Error: msiexec\.exe failed with exit code {0}: [^\r\n]+'
$itsLog = 'Windows Installer log: [^\r\n]*\\node-[^\r\n]*\.log\r?\n'
Test-Case -Name 'global-node-error' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI=1603', '/FAKEBUTTONS=Cancel') -ExpectExit 3 -ExpectNotInLog @($npmGets2) `
    -ExpectInLog @(("(?s)$itsLog.*" + ($askAgain -f $notInstalled, ('Resolve the error, then click Try again\.\r?\n\r?\n' + ($itsError -f 1603)), 'Cancel')),
        (Get-LastMessage 'Installation failed' ("$notInstalled\r?\n\r?\n$nothingDone Resolve the error, then run Setup again\.\r?\n\r?\n" + ($itsError -f 1603))))
Test-Case -Name 'global-node-error-silent' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI=1603', '/FAKESILENT=admin') -ExpectExit 3 -ExpectNotInLog @($npmGets2) `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("$notInstalled\r?\n\r?\n$nothingDone Resolve the error, then run Setup again\.\r?\n\r?\n" + ($itsError -f 1603)))
Test-Case -Name 'global-newer-node-not-removed' -InstallArgs @('/METHOD=global', '/FAKENODE=26.15.1', '/FAKEMSI=1612', '/FAKEBUTTONS=Cancel') -ExpectExit 3 -ExpectNotInLog @($installsNode, $npmGets2) `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("Node\.js version 26\.15\.1 could not be removed\.\r?\n\r?\n$nothingDone Resolve the error, then run Setup again\.\r?\n\r?\n" + ($itsError -f 1612)))
# Its log says what went wrong. Windows itself has the same words for all of that. (Windows Installer writes it in UTF-16.)
$msiLog = Join-Path $work 'node-msi.log'
[IO.File]::WriteAllText($msiLog, (@('=== Verbose logging started: 12/24/2026  01:02:03 ===', 'MSI (c) (1C:88) [01:02:03:123]: Client-side and UI is none or basic: Running entire install on the server.',
    'MSI (s) (74:10) [01:02:04:333]: Product: Node.js -- Error 1925. You do not have sufficient privileges to complete this installation for all users of the machine.  Log on as administrator and then retry this installation.', '',
    'Error 1925. You do not have sufficient privileges to complete this installation for all users of the machine.  Log on as administrator and then retry this installation.',
    'MSI (s) (74:10) [01:02:05:333]: Product: Node.js -- Installation failed.') -join "`r`n"), [Text.Encoding]::Unicode)
Test-Case -Name 'global-node-error-log' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI=1603', "/FAKEMSILOG=`"$msiLog`"", '/FAKESILENT=admin') -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("$notInstalled\r?\n\r?\n$nothingDone Resolve the error, then run Setup again\.\r?\n\r?\n" +
        'Error: msiexec\.exe failed with exit code 1603: Error 1925\. You do not have sufficient privileges to complete this installation for all users of the machine\. Log on as administrator and then retry this installation\.'))
# The old Node.js goes before the new one is installed. When that does not work in between, there is none.
$isRemoved = $wasRemoved -f '22\.20\.0'
Test-Case -Name 'global-node-gone' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI="1603:"', '/FAKEBUTTONS=Cancel') -ExpectExit 3 -ExpectNotInLog @($npmGets2, $nothingDone) `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("$notInstalled\r?\n\r?\n$isRemoved\r?\n\r?\n" + ($itsError -f 1603)))
Test-Case -Name 'global-node-gone-again' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI="1603:;0"', '/FAKEBUTTONS="Try again"') `
    -ExpectInLog @("(?s)$($runsMsi -f '/i', '/passive').*-> Try again.*$($runsMsi -f '/i', '/passive').*$isReady.*$npmGets2")
# Windows has to be restarted before all of it is in its place. When Node.js runs already, n8n is installed, and the last page says it.
Test-Case -Name 'global-node-restart' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI=3010') `
    -ExpectInLog @("(?s)$isReady.*$npmGets2", '(?s)\nThe last page: .*Restart Windows to complete the installation of Node\.js v24\.')
$doesNotStart = 'Node\.js v24 was installed but does not start\.'
Test-Case -Name 'global-node-no-start' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEMSI="3010:24.24.0!"') -ExpectExit 3 -ExpectNotInLog @($npmGets2, $nothingDone) `
    -ExpectInLog @(Get-LastMessage 'Installation failed' "$doesNotStart\r?\n\r?\nRestart Windows, then run Setup again\.\r?\n\r?\nError: [^\r\n]+")

# Files of the old Node.js that a program has open cannot be replaced. So Setup names these programs, asks, and closes them as it does with every other program.
$server = "/FAKEPROCESSES=`"200|1|node.exe|'C:\Program Files\nodejs\node.exe' C:\work\server.js;300|1|node.exe|'C:\other\node.exe' app.js`""
$inUse = 'Node\.js version 22\.20\.0 is in use by other programs and cannot be replaced:\r?\nnode\.exe \(process 200\): C:\\work\\server\.js'
$asksNode = "\? $inUse\r?\n\r?\nUnsaved changes may be lost\.\r?\n\r?\n{0}Do you want to close node\.exe\?\s+-> {1}"
$nodeBox = $askAgain -f $inUse, 'Close these programs, then click Try again\.', '{0}'
Test-Case -Name 'global-node-in-use' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', $server, '/FAKEANSWER=yes') `
    -ExpectInLog @("(?s)$($asksNode -f '', 1).*== Closing node\.exe\.\.\.\r?\n.*would send Ctrl\+C to process 200 .*node\.exe \(process 200\) was closed\..*$($runsMsi -f '/i', '/passive').*$isReady.*$npmGets2") -ExpectNotInLog @('process 300 ')
Test-Case -Name 'global-node-in-use-stays' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', $server, '/FAKEANSWER=yes', '/FAKECLOSE="no|"', '/FAKEBUTTONS="End task"') `
    -ExpectInLog @("(?s)\? node\.exe is still running\.\s+Save your changes and close node\.exe, then click Try again\. End task closes node\.exe without saving changes\.\s+-> End task.*would end process 200 .*$($runsMsi -f '/i', '/passive').*$npmGets2")
Test-Case -Name 'global-node-in-use-cancel' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', $server, '/FAKEANSWER=no', '/FAKEBUTTONS="Try again;Cancel"') -ExpectExit 3 `
    -ExpectNotInLog @('would send Ctrl', 'would end process', 'msiexec', $npmGets2) `
    -ExpectInLog @("(?s)$($asksNode -f '', 0).*$($nodeBox -f 'Try again').*$($asksNode -f '', 0).*$($nodeBox -f 'Cancel')", (Get-LastMessage 'Installation canceled' "$inUse\r?\n\r?\n$nothingDone Close these programs, then run Setup again\."))
Test-Case -Name 'global-node-in-use-silent' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', $server, '/FAKESILENT=admin') -ExpectExit 3 `
    -ExpectNotInLog @('Do you want to close', 'would send Ctrl', 'would end process', 'msiexec', $npmGets2) -ExpectInLog @(Get-LastMessage 'Installation failed' "$inUse\r?\n\r?\n$nothingDone Close these programs, then run Setup again\.")
Test-Case -Name 'global-node-in-use-admin' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', $server.Replace('200|', '!200|'), '/FAKEADMIN=', '/FAKEANSWER=yes') `
    -ExpectInLog @("(?s)$($asksNode -f 'Closing node\.exe requires administrator rights\.\r?\n\r?\n', 1).*as administrator: \(powershell [^\r\n]*foreach \(\`$id in 200\) [^\r\n]*\|\| taskkill /F /PID 200\)\r?\n.*node\.exe \(process 200\) was closed\..*$($runsMsi -f '/i', '/passive').*$npmGets2")
Test-Case -Name 'global-nvm-in-use' -InstallArgs @('/METHOD=global', '/FAKENODE=22.22.2', $oneNvm, $server) -ExpectInLog @("(?s)$usesNvm.*$npmGets2") -ExpectNotInLog @('in use by other programs')

# A silent install cannot show the prompt of Windows. So without administrator rights it says why it cannot go on, in the words of what was
# actually found: the Node.js that is there, or what Node.js said when it did not run. Nothing is skipped quietly.
$noRights = 'Run Setup as administrator to install Node\.js v24\. Alternatively, use /METHOD=folder, which includes Node\.js v24\.'
Test-Case -Name 'global-old-node-no-rights' -InstallArgs @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('The install option "global" is not available\. Node\.js version 22\.20\.0 is not supported\. Node\.js v24 is required\. ' + $noRights)
Test-Case -Name 'global-newer-node-no-rights' -InstallArgs @('/METHOD=global', '/FAKENODE=26.15.1', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('The install option "global" is not available\. Node\.js version 26\.15\.1 is not supported\. Node\.js v24 is required\. ' + $noRights)
Test-Case -Name 'global-no-node-no-rights' -InstallArgs @('/METHOD=global', '/FAKENODE=', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('The install option "global" is not available\. Node\.js is not installed\. ' + $noRights)
Test-Case -Name 'global-node-fails-no-rights' -InstallArgs @('/METHOD=global', '/FAKENODEMSG="node --version failed with exit code 3: the application failed to start"', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('The Node\.js version could not be determined\. Error: node --version failed with exit code 3: the application failed to start\. ' + $noRights)

# For the updates below: an nvm that has a Node.js v24 already, with the folder of that one on this computer.
$itsNvm = Join-Path $work 'nvm'
$thatNode = "$itsNvm\v24.10.0"
$inThatNode = '[^"\r\n]*\\nvm\\v24\.10\.0'
$nvmFrom22 = @('/METHOD=global', '/FAKENODE=22.22.2', $oneNvm, '/FAKEDATASIZE=480', '/FAKENUMBER=2.50.17')
$inNewNode = 'C:\\t\\nvm\\v24\.24\.0'
$nvmHas24 = @('/METHOD=global', '/FAKENODE=22.22.2', "/FAKENVM=`"$itsNvm|22.22.2;24.10.0`"", '/FAKEDATASIZE=480', '/FAKENUMBER=2.50.17')

# Where npm keeps its global programs decides how the start script runs n8n: from the usual folder inside the user
# profile it runs the program by its address in %APPDATA%; from anywhere else it relies on the n8n command.
Invoke-WithEnv 'npm_config_prefix' (Join-Path $env:APPDATA 'npm') {
    Test-Case -Name 'global-usual-folder' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') `
        -ExpectInLog @('call node "%APPDATA%\\npm\\node_modules\\n8n\\bin\\n8n" start')
}
Invoke-WithEnv 'npm_config_prefix' (Join-Path $work 'npm-elsewhere') {
    Test-Case -Name 'global-other-folder' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') `
        -ExpectInLog @('call n8n start', '(?m)^n8n is installed in [^\r\n]*\\npm-elsewhere\\node_modules\r?$') -ExpectNotInLog @('call node "%APPDATA%')
}

# All installs of this kind share one n8n, so uninstalling one leaves it alone while there is another one.
Test-Case -Name 'global-uninstall' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') `
    -UninstallIn @('npm uninstall -g n8n', 'would delete [^\r\n]*\\n8n-installer\\n8n-Windows-Community-Installer\.exe')
Invoke-WithOtherInstall @{ method = 'global' } {
    Test-Case -Name 'global-uninstall-shared' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') `
        -UninstallIn @('The npm package n8n and the data were not removed because the installation in .*\\other-install also uses them') `
        -UninstallNotIn @('npm uninstall', '\\n8n-installer\\n8n-Windows-Community-Installer\.exe')
}
# With nvm for Windows the other one can have an n8n in another place. Most often it still has the same data.
$itsData = 'would delete [^\r\n]*\\\.n8n\r?\n'
Invoke-WithOtherInstall @{ method = 'global'; npm_root = "$thatNode\node_modules" } {
    Test-Case -Name 'global-uninstall-other-place' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -UninstallArgs '/DELETEDATA=1' -UninstallNotIn @($itsData) `
        -UninstallIn @('npm uninstall -g n8n', 'The data was not removed because the installation in [^\r\n]*\\other-install also uses it\.')
    Set-Content -Path "$work\other-install\n8n-env.cmd" -Value 'set "N8N_USER_FOLDER=%USERPROFILE%\other"' -Encoding ascii
    Test-Case -Name 'global-uninstall-other-data' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -UninstallArgs '/DELETEDATA=1' -UninstallNotIn @('was not removed because') `
        -UninstallIn @('npm uninstall -g n8n', $itsData)
}

# --- what stays as it is when there is an n8n in the folder ------------------
# The settings file belongs to the person. Setup reads the port and who can connect from it, and changes nothing else in it.
# This is the file of version 0.3.1, a little shorter. New-Settings replaces whole lines of it, or of another file.
$oldSettings = @(
    '@echo off'
    'rem  n8n settings for this install. Edit this file to change them, then start'
    'set "N8N_HOME=%~dp0"'
    'if "%N8N_HOME:~-1%"=="\" set "N8N_HOME=%N8N_HOME:~0,-1%"'
    'set "N8N_USER_FOLDER=%N8N_HOME%"'
    'set "N8N_PORT=5678"'
    'set "N8N_LISTEN_ADDRESS=127.0.0.1"'
    'set "N8N_HOST=localhost"'
    'rem n8n answers on this computer only (see N8N_LISTEN_ADDRESS above).'
    'rem n8n also uses the next port up, for its task runner.'
    'set "N8N_RUNNERS_BROKER_PORT=5679"'
    'rem set "EXECUTIONS_DATA_PRUNE=true"'
    'set "WEBHOOK_URL=https://n8n.example.com/"'
    'set "PATH=%N8N_HOME%\node;%PATH%"'
)
function New-Settings([hashtable]$changed = @{}, [string[]]$added = @(), [string[]]$from = $oldSettings) {
    $lines = foreach ($line in $from) { if ($changed.ContainsKey($line)) { $changed[$line] } else { $line } }
    return (@($lines) + $added + '') -join "`r`n"
}
$inFolder = @{ method = 'folder'; port = '5678'; lan = '0'; node_version = 'v24.11.0'; path_added = '0' }
$again = @('/METHOD=folder', '/FAKEFOLDERNODE=24.11.0')
$untouched = @{ 'n8n-env.cmd' = '' }

Test-Case -Name 'keep-port' -InstallArgs $again -Record $inFolder -PreCreate $n8nFiles -ExpectFile $untouched `
    -Settings (New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"' }) `
    -ExpectInLog @('Method: folder\s+Port: 5691\s+All devices: 0', 'Settings preserved\. n8n-env\.cmd was not changed', '(?s)--- README\.txt would contain:.*http://localhost:5691') `
    -AfterUninstall $onlyDataLeft
# A port below 1024 is not offered, but someone may have chosen one in the file.
Test-Case -Name 'keep-port-80' -InstallArgs $again -Record $inFolder -PreCreate $n8nFiles -ExpectFile $untouched `
    -Settings (New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=80"' }) -ExpectInLog @('Method: folder\s+Port: 80\s') -AfterUninstall $onlyDataLeft
# People write in it by hand, so the last line that counts for Windows counts here too, however it is written. (The byte
# order mark, which some editors put in front of a file, makes Windows skip the first line.)
Test-Case -Name 'keep-odd-file' -InstallArgs @('/FAKEDOCKER=missing', '/FAKESILENT=user', '/FAKEFOLDERNODE=24.11.0') -Record $inFolder -PreCreate $n8nFiles -ExpectFile $untouched `
    -Settings ([string][char]0xFEFF + (New-Settings @{ '@echo off' = 'set "N8N_PORT=5600"' } @(
        "  SET`tn8n_port=5692 & rem for my phone", 'rem set "N8N_PORT=5693"', ':: set "N8N_PORT=5694"', 'if "%COMPUTERNAME%"=="LAPTOP" set "N8N_PORT=5695"', 'set N8N_PORT',
        '@set "N8N_LISTEN_ADDRESS=0.0.0.0" & rem "all"', 'set N8N_CHECK_UPDATES=0', 'set n8n_check_updates = 1'))) `
    -ExpectInLog @('Method: folder\s+Port: 5692\s+All devices: 1', 'check for updates 0') -AfterUninstall $onlyDataLeft
# A value that Setup cannot read is no reason to stop, and it is not replaced: the port in the record counts, and the log says so.
Test-Case -Name 'keep-port-from-elsewhere' -InstallArgs $again -Record (@{ method = 'folder'; port = '5696'; node_version = 'v24.11.0' }) -PreCreate $n8nFiles -ExpectFile $untouched `
    -Settings (New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=%MY_PORT%"' }) `
    -ExpectInLog @('Method: folder\s+Port: 5696\s', 'Warning: Invalid value of N8N_PORT in [^\r\n]*\\n8n-env\.cmd: "%MY_PORT%"\. Using 5696\.') -AfterUninstall $onlyDataLeft
# The same when Setup finds no line that it can read: n8n can still get its port from one, like a line inside an if.
$noPortLine = @{ 'set "N8N_PORT=5678"' = 'rem set "N8N_PORT=5678"' }
$goesOn = 'Warning: N8N_PORT was not found in [^\r\n]*\\n8n-env\.cmd\. Using 5696\.'
Test-Case -Name 'keep-no-port-line' -InstallArgs $again -Record (@{ method = 'folder'; port = '5696'; node_version = 'v24.11.0' }) -PreCreate $n8nFiles -ExpectFile $untouched `
    -Settings (New-Settings $noPortLine) -ExpectInLog @('Method: folder\s+Port: 5696\s', $goesOn) -AfterUninstall $onlyDataLeft
Test-Case -Name 'keep-port-inside-an-if' -InstallArgs $again -Record (@{ method = 'folder'; port = '5696'; node_version = 'v24.11.0' }) -PreCreate $n8nFiles -ExpectFile $untouched `
    -Settings (New-Settings @{ 'set "N8N_PORT=5678"' = 'if "%COMPUTERNAME%"=="LAPTOP" (set "N8N_PORT=5691") else set "N8N_PORT=5692"' }) `
    -ExpectInLog @('Method: folder\s+Port: 5696\s', $goesOn) -AfterUninstall $onlyDataLeft
# Without the line for the address, n8n answers to other devices too.
Test-Case -Name 'keep-no-address' -InstallArgs $again -Record $inFolder -PreCreate $n8nFiles -ExpectFile $untouched `
    -Settings (New-Settings @{ 'set "N8N_LISTEN_ADDRESS=127.0.0.1"' = 'rem set "N8N_LISTEN_ADDRESS=127.0.0.1"' }) -ExpectInLog @('Port: 5678\s+All devices: 1') -AfterUninstall $onlyDataLeft

# Custom install in the same folder, with the same install option, changes the lines for what is chosen differently, and nothing else.
$cookie = 'rem Secure cookie. Must be false if other devices access n8n over HTTP, because web browsers reject secure cookies over HTTP.'
Test-Case -Name 'change-lines' -InstallArgs ($again + @('/PORT=5700', '/LAN=1', '/CHECKUPDATES=0')) -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings) `
    -ExpectInLog @('Method: folder\s+Port: 5700\s+All devices: 1') -AfterUninstall $onlyDataLeft `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{
        'set "N8N_PORT=5678"' = 'set "N8N_PORT=5700"'; 'set "N8N_RUNNERS_BROKER_PORT=5679"' = 'set "N8N_RUNNERS_BROKER_PORT=5701"'
        'set "N8N_LISTEN_ADDRESS=127.0.0.1"' = 'set "N8N_LISTEN_ADDRESS=0.0.0.0"'
        'rem n8n answers on this computer only (see N8N_LISTEN_ADDRESS above).' = @($cookie, 'set "N8N_SECURE_COOKIE=false"') } @('set "N8N_CHECK_UPDATES=0"')) }
# Someone who asks for a port gets a line for it, also when it is the one that Setup would have gone on with.
Test-Case -Name 'change-port-no-line' -InstallArgs ($again + '/PORT=5678') -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings $noPortLine) -AfterUninstall $onlyDataLeft `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings $noPortLine @('set "N8N_PORT=5678"')) }
Test-Case -Name 'change-zone' -InstallArgs ($again + '/TZ=Europe/Berlin') -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings) -AfterUninstall $onlyDataLeft `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{} @('set "GENERIC_TIMEZONE=Europe/Berlin"')) }
Test-Case -Name 'change-lan-off' -InstallArgs ($again + '/LAN=0') -Record $inFolder -PreCreate $n8nFiles -AfterUninstall $onlyDataLeft `
    -Settings (New-Settings @{ 'set "N8N_LISTEN_ADDRESS=127.0.0.1"' = 'set N8N_LISTEN_ADDRESS=0.0.0.0'
        'rem n8n answers on this computer only (see N8N_LISTEN_ADDRESS above).' = @('rem Other devices open n8n over plain http, so the login cookie cannot be marked secure.', 'set "N8N_SECURE_COOKIE=false"') }) `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{ 'rem n8n answers on this computer only (see N8N_LISTEN_ADDRESS above).' = @($cookie, 'set "N8N_SECURE_COOKIE=true"') }) }
# Another install option in the same folder needs a file of its own. It keeps the port and who can connect.
$setAsideSettings = 'would rename [^\r\n]*\\n8n-env\.cmd to [^\r\n]*\\n8n-env\.cmd\.old'
$saysSetAside = '(?m)^The last page: (?:.*\r?\n)*.*The settings of the previous installation were saved as {0}\.'
# The new n8n does not have the workflows of the old one, so Setup asks first. (Up to version 0.3.1 it said that they are kept.)
$hasOption = 'This folder already contains n8n \(install option: {0}\)\.\s+'
$startsEmpty = 'Its data is not transferred to the new installation, which uses a different data location and starts without data\.\s+The current data is not changed: {1}\s+'
$asksOption = '\? ' + $hasOption + $startsEmpty + 'Do you want to continue\?\s+-> {2}'
$saysOption = '(?s)\nThe summary:(?:(?!\nShortcuts: ).)*' + $hasOption + $startsEmpty + 'The current installation is removed after the new installation has started\.\s+If n8n is running, it is stopped first\.'
Test-Case -Name 'change-option' -InstallArgs @('/METHOD=folder', '/FAKEANSWER=yes') -Record @{ method = 'global'; port = '5678'; lan = '0' } `
    -Settings (New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"'; 'set "N8N_LISTEN_ADDRESS=127.0.0.1"' = 'set "N8N_LISTEN_ADDRESS=0.0.0.0"' }) `
    -ExpectNotInLog @('settings are preserved\.', 'Settings preserved\.') `
    -ExpectInLog @(($asksOption -f 'npm global install', '[^\r\n]*\\\.n8n', 1), ($saysOption -f 'npm global install', '[^\r\n]*\\\.n8n'), $setAsideSettings, ($saysSetAside -f 'n8n-env\.cmd\.old'), 'Method: folder\s+Port: 5691\s+All devices: 1', ($settingsWith + 'set "N8N_PORT=5691"'), ($settingsWith + 'set "PATH=%N8N_HOME%\\node;%PATH%"'))

# The PATH choice stays, also when a silent install does not mention it: without it the uninstaller would leave the n8n
# command of a folder that is gone on the PATH. /ADDPATH=0 takes it off.
$onPath = @{ method = 'folder'; port = '5678'; node_version = 'v24.11.0'; path_added = '1' }
$command = '--- n8n\.cmd would contain:'
$offPath = '\(dry run\) would take [^\r\n]*\\bin off the PATH'
Test-Case -Name 'keep-on-path' -InstallArgs $again -Record $onPath -PreCreate ($n8nFiles + 'bin\n8n.cmd') `
    -ExpectInLog @($command, '\(dry run\) would put [^\r\n]*\\bin on the PATH') -UninstallIn @($offPath) -AfterUninstall $onlyDataLeft
Test-Case -Name 'change-off-path' -InstallArgs ($again + '/ADDPATH=0') -Record $onPath -PreCreate ($n8nFiles + 'bin\n8n.cmd') `
    -ExpectInLog @($offPath, '\(dry run\) would delete [^\r\n]*\\bin\\n8n\.cmd') -ExpectNotInLog @($command) -AfterUninstall $onlyDataLeft

# --- Update n8n and Repair n8n on the first page ------------------------------
# /FAKECHOICE=update stands for a person who goes on with what is chosen there. Setup knows the folder and the rest itself.
$updating = @('/FAKECHOICE=update', '/FAKEFOLDERNODE=24.11.0') + $allReady
$summary = '(?m)^The summary:\r?\n'
$closed = '\r?\nIf n8n is running, it is stopped first\.\r?$'
$updates = $summary + 'Update n8n from version 2\.46\.6 to version 2\.50\.17' + $closed
$asBefore = 'To start n8n, select Start n8n in the Start menu\.\r?$'
$isUpdated = '(?m)^The last page: Update Complete\r?\nn8n version 2\.50\.17 has been installed\. Workflows, credentials and settings were preserved\.\s+' + $asBefore
$otherDevices = New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"'; 'set "N8N_LISTEN_ADDRESS=127.0.0.1"' = 'set "N8N_LISTEN_ADDRESS=0.0.0.0"' }
Test-Case -Name 'update-folder' -NoDir -First @('/METHOD=folder', '/PORT=5690') -Record $inFolder -PreCreate $n8nFiles -N8nThere '2.50.17' -Settings $otherDevices -ExpectFile $untouched `
    -InstallArgs ($updating + '/FAKENUMBER=2.50.17' + (Set-Answer 'update-folder' @($ownNewest, $update))) -AfterUninstall $onlyDataLeft `
    -ExpectInLog @('(?m)^Folder: [^\r\n]*\\update-folder\r?$', '(?m)^Existing settings: port 5691, all devices 1, check for updates 1, n8n on the PATH 0, desktop shortcut 0\r?$',
        'Method: folder\s+Port: 5691\s+All devices: 1', 'Node\.js version 24\.11\.0 is already installed in this folder\.', 'npm\.cmd" install n8n@2 ',
        $updates, '(?m)^Node\.js version: 24\.11\.0 \(already in the installation folder\)\r?$', '(?m)^Please wait while Setup updates n8n on your computer\.\r?$', $isUpdated) `
    -ExpectNotInLog @('reinstalled', $command, 'An older version may not', 'downloaded to the installation folder', 'This folder already contains n8n')
Test-Case -Name 'update-folder-1' -NoDir -First @('/METHOD=folder', '/PORT=5690') -Record $inFolder -PreCreate $n8nFiles -N8nThere '2.50.17' -Settings $otherDevices -ExpectFile $untouched `
    -InstallArgs ($updating + '/FAKENUMBER=2.50.17' + (Set-Answer 'update-folder-1' @($ownNewest, @{ have = '1.123.4'; state = 'update'; newest = '2.50.17' }))) -AfterUninstall $onlyDataLeft `
    -ExpectInLog @('npm\.cmd" install n8n@2 ', ($summary + 'Update n8n from version 1\.123\.4 to version 2\.50\.17' + $closed), $isUpdated) -ExpectNotInLog 'Migration Report in n8n first\. Then'
Test-Case -Name 'update-global' -NoDir -First @('/METHOD=global', '/FAKENODE=24.11.0') -Settings $otherDevices -ExpectFile $untouched `
    -InstallArgs ($updating + (Set-Answer 'update-global' @($ownNewest, $update))) `
    -ExpectInLog @('(?m)^Folder: [^\r\n]*\\update-global\r?$', 'Method: global\s+Port: 5691\s+All devices: 1', 'npm install -g n8n@2 ', $updates, '(?m)^The last page: Update Complete\r?$')
Test-Case -Name 'update-on-path' -NoDir -First @('/METHOD=folder') -Record $onPath -PreCreate $n8nFiles `
    -InstallArgs ($updating + (Set-Answer 'update-on-path' @($ownNewest, $update))) -ExpectInLog @('n8n on the PATH 1', $command) -AfterUninstall $onlyDataLeft
# npm leaves files alone when the version stays the same, also when they are damaged. So a repair starts from the beginning.
$youChoseRepair = 'Repair selected\. Node\.js and n8n are reinstalled\. Workflows and settings are preserved\.'
Test-Case -Name 'repair-folder' -NoDir -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles -N8nThere '2.50.17' -Settings $otherDevices -ExpectFile $untouched `
    -InstallArgs ($updating + (Set-Answer 'repair-folder' @($ownNewest, @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' })) + '/FAKENUMBER=2.50.17') `
    -ExpectInLog @($youChoseRepair, 'latest-v24\.x/SHASUMS256\.txt', $setAside, $oldRemoved, ($summary + 'Repair n8n version 2\.50\.17' + $closed), 'Node\.js version: v24 \(downloaded to the installation folder\)',
        '(?m)^Please wait while Setup repairs n8n on your computer\.\r?$',
        ('(?m)^The last page: Repair Complete\r?\nn8n version 2\.50\.17 has been reinstalled\. Workflows, credentials and settings were preserved\.\s+' + $asBefore)) `
    -ExpectNotInLog @('is already installed in this folder') -AfterUninstall $onlyDataLeft
# The same goes for any install in a folder whose n8n is not complete.
Test-Case -Name 'damaged-folder' -InstallArgs $again -Record $inFolder -PreCreate ($n8nFiles -ne 'node_modules\n8n\bin\n8n') -Settings $otherDevices -ExpectFile $untouched `
    -ExpectInLog @('The n8n installation is damaged\. Node\.js and n8n are reinstalled\. Workflows and settings are preserved\.', $setAside, $oldRemoved) `
    -AfterUninstall $onlyDataLeft
# A later n8n may need a newer Node.js of the same line than the one in the folder. npm would install an older n8n then.
$renews = @{ have = '2.50.17'; node = '24.0.0'; state = 'update'; newest = '2.60.0'; needs = '24.5.0' }
$renewed = 'n8n version 2\.60\.0 requires Node\.js version 24\.5\.0 or later \(installed version: 24\.0\.0\)\. Node\.js and n8n are reinstalled\. Workflows and settings are preserved\.'
Test-Case -Name 'update-renews-node' -NoDir -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles `
    -InstallArgs (@('/FAKECHOICE=update', '/FAKEFOLDERNODE=24.0.0') + $allReady + (Set-Answer 'update-renews-node' @($ownNewest, $renews))) `
    -ExpectInLog @($renewed, 'latest-v24\.x/SHASUMS256\.txt', $setAside, $oldRemoved) -AfterUninstall $onlyDataLeft
Test-Case -Name 'silent-renews-node' -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles `
    -InstallArgs @('/METHOD=folder', '/FAKEFOLDERNODE=24.0.0', (Set-Answer 'silent-renews-node' @($ownNewest, $renews))) `
    -ExpectInLog @($renewed, $setAside, $oldRemoved) -AfterUninstall $onlyDataLeft
# The check for newer versions could not find out which Node.js is in the folder, so it says what n8n needs. Setup knows that this one will do.
Test-Case -Name 'update-keeps-node' -NoDir -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles `
    -InstallArgs ($updating + (Set-Answer 'update-keeps-node' @($ownNewest, ($update + @{ needs = '24.0.0' })))) `
    -ExpectInLog @('Node\.js version 24\.11\.0 is already installed in this folder\.', '(?m)^Node\.js version: 24\.11\.0 \(already in the installation folder\)\r?$') -ExpectNotInLog @('reinstalled', 'SHASUMS256') -AfterUninstall $onlyDataLeft

# npm brings the newest stable n8n v2. When the one that is there is newer, because the person put it in themselves, an older
# one may not be able to open its workflows. So Setup asks first, and a silent run, which cannot be asked, changes nothing.
$ahead = Set-Answer 'older' @($ownNewest, @{ have = '2.51.0'; node = '24.11.0'; state = 'ahead'; newest = '2.50.17' })
$older = '\? n8n version 2\.51\.0 is newer than version 2\.50\.17, the latest stable version of n8n v2\.\s+An older version may not be able to read the existing data\. Do you want to install n8n version 2\.50\.17 anyway\?  -> '
Test-Case -Name 'older-folder' -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles -ExpectExit 1 `
    -InstallArgs ($again + $ahead) -ExpectInLog @($older + '0') -ExpectNotInLog @('Method: folder') -AfterUninstall $onlyDataLeft
Test-Case -Name 'older-folder-yes' -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles `
    -InstallArgs ($again + $ahead + '/FAKEANSWER=yes') -ExpectInLog @(($older + '1'), 'npm\.cmd" install n8n@2 ') -AfterUninstall $onlyDataLeft
Test-Case -Name 'older-global' -First @('/METHOD=global', '/FAKENODE=24.11.0') -ExpectExit 1 `
    -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', $ahead) -ExpectInLog @($older + '0') -ExpectNotInLog @('Method: global')
# Without an answer about the newest n8n there is nothing to compare, so there is no question either.
Test-Case -Name 'older-not-known' -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles `
    -InstallArgs ($again + (Set-Answer 'older-not-known' @($ownNewest, @{ have = '2.51.0'; node = '24.11.0'; state = 'error'; problem = 'registry.npmjs.org: The remote name could not be resolved.' }))) `
    -ExpectInLog @('npm\.cmd" install n8n@2 ') -ExpectNotInLog @('newer than the latest', 'An older version may not') -AfterUninstall $onlyDataLeft
# A user account has room for one n8n, so it is the same one when its start script goes into another folder.
Invoke-WithInstalls @($userAccount) {
    Test-Case -Name 'older-global-elsewhere' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', $ahead) -ExpectExit 1 `
        -ExpectInLog @($older + '0') -ExpectNotInLog @('Method: global')
}
# The version is read again just before the install, as the person can have put in another n8n since the first page.
Test-Case -Name 'older-since-then' -NoDir -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles -N8nThere '2.51.0' -ExpectExit 1 `
    -InstallArgs ($updating + (Set-Answer 'older-since-then' @($ownNewest, $update))) -AfterUninstall $onlyDataLeft `
    -ExpectInLog @('(?m)^Message: n8n version 2\.51\.0 is newer than version 2\.50\.17, the latest stable version of n8n v2\. No update is available\.\r?$') -ExpectNotInLog @('Method: folder')

# The desktop shortcut is made again when there is one for this n8n. There is only one Start n8n on a desktop, so it can also
# belong to another n8n, and stays that way.
$onDesktop = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Start n8n.lnk'
if (Test-Path $onDesktop) { Write-Host ''; Write-Host "The cases about the desktop shortcut were left out: there is already a $onDesktop" }
else {
    Test-Case -Name 'update-desktop' -NoDir -First @('/METHOD=folder', '/DESKTOP=1') -Record $inFolder -PreCreate $n8nFiles `
        -InstallArgs ($updating + (Set-Answer 'update-desktop' @($ownNewest, $update))) -ExpectInLog @('desktop shortcut 1') -AfterUninstall $onlyDataLeft
    Check (-not (Test-Path $onDesktop)) 'the desktop shortcut is gone after that'
    if (-not $Only -or 'update-desktop-of-another' -match $Only) {
        $another = Join-Path $work 'has-the-shortcut'
        Invoke-Logged $Installer @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', '/DRYRUN', '/METHOD=folder', '/DESKTOP=1', "/DIR=`"$another`"") 'install' | Out-Null
        Test-Case -Name 'update-desktop-of-another' -First @('/METHOD=folder') -Record $inFolder -PreCreate $n8nFiles `
            -InstallArgs @('/FAKEDOCKER=missing', '/FAKESILENT=user', '/FAKEFOLDERNODE=24.11.0', '/FAKECHOICE=express') -ExpectInLog @('desktop shortcut 0') -AfterUninstall $onlyDataLeft
        Check (Test-Path $onDesktop) 'the desktop shortcut of the other n8n is still there'
        Invoke-Logged "$another\unins000.exe" @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/DRYRUN') 'uninstall' { $null -eq (Get-UninstallEntry $another) } | Out-Null
    }
}

# --- stopping an n8n that runs in its window -----------------------------------
# /FAKEPROCESSES="number|number of the program that started it|name|command line;..." are the programs that pretend to run, with '
# for the quotes in a command line. Windows does not let Setup stop one that has a ! in front of its number.
# Ctrl+C reaches every program in a window, so it is sent once, for the program that started the others. What is still
# there after the wait is ended, and so is the window of the start script, which would ask "Terminate batch job (Y/N)?".
$cmd = 'C:\Windows\system32\cmd.exe'
$powershell = "'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe'"
$others = "200|190|node.exe|C:\other\node.exe C:\other\app.js;300|1|cmd.exe|$cmd"
$window = "90|80|cmd.exe|$cmd /c ''{app}\start-n8n.cmd' ';" +
    "95|90|powershell.exe|$powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File '{app}\support\wait-n8n.ps1' -Url 'http://localhost:5678' -CheckUpdates '{app}' -Open;"
$taskRunner = '--disallow-code-generation-from-strings --disable-proto=delete'
$runs = '/FAKEPROCESSES="' + $window + "100|90|node.exe|'{app}\node\node.exe'  '{app}\node_modules\n8n\bin\n8n' start;" +
    "101|100|node.exe|{app}\node\node.exe $taskRunner {app}\node_modules\n8n\node_modules\@n8n\task-runner\dist\start.js;$others`""
$stops = '(?s)Of this n8n: 2\s.*Stopping n8n\. Waiting up to 40 seconds for running workflows\.\.\..*would send Ctrl\+C to process 100 .*would end process 90 .*'
$notOthers = @('Ctrl\+C to process (?!100 )', 'end process (?:200|300) ', 'Stop-Process')
# One that was started as administrator: Windows says where its program is, but not its command line, and nobody else may stop it.
$asAdmin = "/FAKEPROCESSES=`"!90|80|cmd.exe|$cmd;!95|90|powershell.exe|$powershell;!100|90|node.exe|{app}\node\node.exe;!101|100|node.exe|{app}\node\node.exe;$others`""
$notAllowed = 'n8n could not be stopped\.\s+Press Ctrl\+C in the n8n window to stop n8n, then '
$nothingStops = @('Stopping n8n\. ', '(?m)^n8n was stopped', 'Ctrl\+C to process', 'end process')
Test-Case -Name 'stop-folder' -InstallArgs ($again + $runs) -Record $inFolder -PreCreate $n8nFiles `
    -ExpectInLog @(('(?s)npm\.cmd" install n8n@2 .*' + $stops + 'would rename '), 'would end process 95 ') -ExpectNotInLog $notOthers `
    -BlockedArgs $asAdmin -BlockedIn @(('Warning: Could not be removed: [^\r\n]*stop-folder\s+' + $notAllowed + 'uninstall n8n again\.')) -BlockedNotIn ($nothingStops + 'would delete') `
    -UninstallArgs $runs -UninstallIn @('would send Ctrl\+C to process 100 ', 'would end process 90 ', 'would end process 95 ') -UninstallNotIn $notOthers -AfterUninstall $onlyDataLeft
# (Setup looks at that before the download. Nobody has to wait for it in vain.)
Test-Case -Name 'stop-not-allowed' -InstallArgs ($again + $asAdmin) -Record $inFolder -PreCreate $n8nFiles -KeepInFolder $n8nFiles -ExpectExit 3 `
    -ExpectInLog @(('FAILED: ' + $notAllowed + 'run Setup again\.')) -ExpectNotInLog ($nothingStops + 'npm\.cmd" install')
Test-Case -Name 'stop-nothing-runs' -InstallArgs ($again + "/FAKEPROCESSES=`"$others`"") -Record $inFolder -PreCreate $n8nFiles `
    -ExpectInLog @('Of this n8n: 0\s') -ExpectNotInLog $nothingStops -AfterUninstall $onlyDataLeft
# Programs that only work with a file of this n8n are not n8n.
Test-Case -Name 'stop-only-n8n' -Record $inFolder -PreCreate $n8nFiles -InstallArgs ($again + ("/FAKEPROCESSES=`"400|1|node.exe|C:\tools\node.exe C:\tools\backup.js --from {app}\node_modules\n8n\package.json;" +
        "401|1|cmd.exe|$cmd /k type {app}\start-n8n.cmd;402|1|powershell.exe|$powershell -Command Get-Content {app}\support\wait-n8n.ps1`"")) `
    -ExpectInLog @('Of this n8n: 0\s') -ExpectNotInLog $nothingStops -AfterUninstall $onlyDataLeft
# The n8n of the user account was started by its start script, and then once more by typing n8n in a terminal, which gives
# its path a double backslash. The terminal is the person's own, so it stays open.
$runs = '/FAKEPROCESSES="' + $window + "100|90|node.exe|node  '{userappdata}\npm\node_modules\n8n\bin\n8n' start;" +
    "310|1|cmd.exe|'$cmd' ;110|310|node.exe|'node'   '{userappdata}\npm\\node_modules\n8n\bin\n8n' start;" +
    "111|110|node.exe|'C:\Program Files\nodejs\node.exe' $taskRunner {userappdata}\npm\node_modules\n8n\node_modules\@n8n\task-runner\dist\start.js;$others`""
Invoke-WithEnv 'npm_config_prefix' (Join-Path $env:APPDATA 'npm') {
    Test-Case -Name 'stop-global' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', $runs) -Record @{ method = 'global'; port = '5678' } `
        -ExpectInLog @(($stops.Replace('n8n: 2', 'n8n: 3') + 'npm install -g n8n@2 '), 'would send Ctrl\+C to process 110 ') -ExpectNotInLog @('process (?:111|200|300|310) ', 'Stop-Process') `
        -UninstallArgs $runs -UninstallIn @('would send Ctrl\+C to process 100 ', 'would send Ctrl\+C to process 110 ', 'would end process 90 ') -UninstallNotIn @('process (?:111|200|300|310) ', 'Stop-Process')
    # Started as administrator, with the Node.js that every program can use: nothing tells whether it is n8n, so npm finds it out.
    Test-Case -Name 'stop-global-not-seen' -Record @{ method = 'global'; port = '5678' } `
        -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', "/FAKEPROCESSES=`"!120|1|node.exe|'C:\Program Files\nodejs\node.exe';!300|1|cmd.exe|$cmd;200|1|node.exe|C:\other\node.exe`"") `
        -ExpectInLog @('(?s)Warning: The command line of node\.exe \(process 120\) could not be read: [^\r\n]+ If this process is n8n, stop it manually\.\s.*npm install -g n8n@2 ') `
        -ExpectNotInLog ($nothingStops + 'process (?:200|300)')
}

# One that was started as administrator, when Setup can get these rights. It is stopped in the same way, with one command for all of its programs: that sends the
# Ctrl+C, waits, and closes the window of Start n8n (process 90), whose command line Windows shows only to administrators. Then Setup looks again.
# /FAKEADMIN="no|5|" is how the prompts of Windows end (see port-close-admin). The programs with a ! have ended when a command has worked. /FAKECLOSE="no||yes"
# says it for one look after the other: no, they are still there, or yes, somebody has ended them. One with a + in front of its number is there only after that.
$saysAdmin = '(?m)^n8n runs as administrator\. Stopping it requires administrator rights\.\r?$'
function Get-AdminStop([string]$told = '100', [string]$all = '100,101', [string]$starter = '90') {
    return 'Stopping n8n \(administrator rights required\)\. Waiting up to 40 seconds for running workflows\.\.\..*as administrator: \(powershell -NoProfile -NonInteractive -Command "' +
        "[^`"\r\n]*\`$n8n = @\($all\); [^`"\r\n]*foreach \(\`$id in $told\) [^`"\r\n]*Wait-Process -Id \`$n8n -Timeout 40 [^`"\r\n]*foreach \(\`$id in $starter\) [^`"\r\n]*start-n8n\.cmd[^`"\r\n]*`"" +
        " \|\| taskkill /F /PID $($all.Replace(',', ' /PID '))\)\r?\n"
}
$n8nEnded = '\nn8n was stopped\.\r?\n'
$byItself = @('Ctrl\+C to process', 'would end process')
$stopDeclined = 'n8n was not stopped because administrator rights were not granted\.'
$stopFailed = 'n8n could not be stopped\.(?! See the error message above)'      # (what Stop n8n says is not meant)
$stopIt = 'Press Ctrl\+C in the n8n window to stop n8n, then {0}\.\r?\n\r?\nError: {1}'
$anAdmin = '[^\r\n]+ n8n may have been started as administrator\.'
# What PowerShell gets: it reads that without an error, and the compiler reads the C# in it. cmd.exe takes a double quote for the end of it, and a % for a
# variable. Nothing in it comes from the user, only the numbers of the programs. (The documentation of Process.Start says that a command line of more than
# 2,080 characters can fail. What Setup puts around this one has 330. The highest number of a program in Windows has ten digits.)
$readsCommand = {
    param($log)
    $line = [regex]::Match($log, 'as administrator: \((powershell -NoProfile -NonInteractive -Command "([^\r\n]*)" \|\| [^\r\n]*)\)\r?\n')
    $given = $line.Groups[2].Value
    $tokens = $wrong = $null
    $tree = [Management.Automation.Language.Parser]::ParseInput($given, [ref]$tokens, [ref]$wrong)
    Check ($given -and -not $wrong) "PowerShell reads the command without an error: $wrong"
    $adds = $tree.Find({ param($part) $part -is [Management.Automation.Language.CommandAst] -and $part.GetCommandName() -eq 'Add-Type' }, $true)
    $types = try { @(Add-Type -PassThru -Namespace N8nTest -Name Keys -MemberDefinition (& ([scriptblock]::Create($adds.CommandElements[-1].Extent.Text)))) } catch { Write-Host $_; @() }
    Check ($types.Count -eq 1) 'the C# in the command compiles'
    Check ($given -notmatch '["%]') 'the command has no double quote and no percent sign'
    Check ($given -and $given -notmatch '[A-Za-z]:\\') 'the command has no folder in it, only names of Windows'
    $numbers = [regex]::Matches($given, '(?<![\w.])\d{2,}\b') | ForEach-Object Value | Sort-Object -Unique
    Check (($numbers -join ' ') -eq '100 101 34 40 90') "the numbers in it are those of the programs, the 40 seconds and the character 34: $numbers"
    $longest = $line.Groups[1].Value -replace '(?<![\w.])(90|100|101)\b', [uint32]::MaxValue
    Check ($longest.Length -gt 1000 -and $longest.Length -lt 2080 - 330) "the command is short enough for Windows: $($longest.Length) characters"
}
$ofAdmin = @{ Record = $inFolder; PreCreate = $n8nFiles }
Test-Case -Name 'stop-admin' @ofAdmin -InstallArgs ($again + @($asAdmin, '/FAKEADMIN=')) -AfterUninstall $onlyDataLeft -ExpectNotInLog ($byItself + $stopFailed) -CheckLog $readsCommand `
    -ExpectInLog @($saysAdmin, "(?s)npm\.cmd`" install n8n@2 .*Of this n8n: 2\s.*$(Get-AdminStop).*Of this n8n: 0\s.*$n8nEnded.*would rename ")
# One that runs without these rights too: it is stopped after that, and not at all when the answer to the prompt is no.
$both = $asAdmin.TrimEnd('"') + ";310|1|cmd.exe|'$cmd' ;110|310|node.exe|'node' '{app}\node_modules\n8n\bin\n8n' start`""
Test-Case -Name 'stop-admin-both' @ofAdmin -InstallArgs ($again + @($both, '/FAKEADMIN=')) -AfterUninstall $onlyDataLeft -ExpectNotInLog @($stopFailed, 'process (?!110 )\d+ \(') `
    -ExpectInLog @("(?s)Of this n8n: 3\s.*$(Get-AdminStop).*Of this n8n: 1\s.*would send Ctrl\+C to process 110 .*would rename ")
Test-Case -Name 'stop-admin-no' @ofAdmin -InstallArgs ($again + @($both, '/FAKEADMIN="no|"')) -KeepInFolder $n8nFiles -ExpectExit 3 -ExpectNotInLog ($byItself + @('would rename', $n8nEnded)) `
    -ExpectInLog @(("(?s)npm\.cmd`" install n8n@2 .*$(Get-AdminStop).*" + ($askAgain -f $stopDeclined, $confirm, 'Cancel')),
        (Get-LastMessage 'Installation canceled' "$stopFailed\r?\n\r?\n$($stopIt -f 'run Setup again', $anAdmin)"))
Test-Case -Name 'stop-admin-no-then-yes' @ofAdmin -InstallArgs ($again + @($asAdmin, '/FAKEADMIN="no|"', '/FAKEBUTTONS="Try again"')) -AfterUninstall $onlyDataLeft -ExpectNotInLog ($byItself + $stopFailed) `
    -ExpectInLog @("(?s)$(Get-AdminStop).*" + ($askAgain -f $stopDeclined, $confirm, 'Try again') + ".*$(Get-AdminStop).*$n8nEnded.*would rename ")
# The command does not do it. When somebody presses Ctrl+C in that window then, as the message says, there is no second prompt.
$refused = '/FAKEADMINMSG="The process with PID 100 could not be terminated."'
$adminFails = "(?s)$(Get-AdminStop).*" + ($askAgain -f $stopFailed, ($stopIt -f 'click Try again', 'The process with PID 100 could not be terminated\.'), '{0}')
Test-Case -Name 'stop-admin-fails' @ofAdmin -InstallArgs ($again + @($asAdmin, '/FAKEADMIN="5|"', $refused)) -KeepInFolder $n8nFiles -ExpectExit 3 -ExpectNotInLog ($byItself + @('would rename', $n8nEnded)) `
    -ExpectInLog @(($adminFails.Replace('{0}', 'Cancel')), (Get-LastMessage 'Installation failed' "$stopFailed\r?\n\r?\n$($stopIt -f 'run Setup again', 'The process with PID 100 could not be terminated\.')"))
Test-Case -Name 'stop-admin-by-hand' @ofAdmin -InstallArgs ($again + @($asAdmin, '/FAKEADMIN="5|"', $refused, '/FAKECLOSE="|yes"', '/FAKEBUTTONS="Try again"')) -AfterUninstall $onlyDataLeft `
    -ExpectInLog @($adminFails.Replace('{0}', 'Try again') + '.*Of this n8n: 0\s.*would rename ') -ExpectNotInLog ($byItself + '(?s)\(dry run\) as administrator: .*\(dry run\) as administrator: ')
# It says that it has done it, and n8n runs: the same one, or another one that a task or a service of Windows has started.
Test-Case -Name 'stop-admin-stays' @ofAdmin -InstallArgs ($again + @($asAdmin, '/FAKEADMIN=', '/FAKECLOSE="no|"', '/FAKEBUTTONS="Try again"')) -AfterUninstall $onlyDataLeft -ExpectNotInLog $byItself `
    -ExpectInLog @("(?s)$(Get-AdminStop).*" + ($askAgain -f $stopFailed, ($stopIt -f 'click Try again', 'n8n \(process 100\) is still running\.'), 'Try again') + ".*$(Get-AdminStop).*$n8nEnded.*would rename ")
Test-Case -Name 'stop-admin-starts-again' @ofAdmin -KeepInFolder $n8nFiles -ExpectExit 3 -ExpectNotInLog ($byItself + @('would rename', $n8nEnded)) `
    -InstallArgs ($again + @(($asAdmin.TrimEnd('"') + ";+130|1|node.exe|{app}\node\node.exe {app}\node_modules\n8n\bin\n8n start`""), '/FAKEADMIN=')) `
    -ExpectInLog @((Get-LastMessage 'Installation failed' "$stopFailed\r?\n\r?\n$($stopIt -f 'run Setup again', 'n8n was started again \(process 130\)\.')"))
# A silent install that was started as administrator does it without a question.
Test-Case -Name 'stop-admin-silent' @ofAdmin -InstallArgs ($again + @($asAdmin, '/FAKESILENT=admin', '/FAKEADMIN=')) -AfterUninstall $onlyDataLeft -ExpectNotInLog ($byItself + '(?m)^\? ') `
    -ExpectInLog @("(?s)$(Get-AdminStop).*$n8nEnded.*would rename ")
Test-Case -Name 'stop-admin-silent-fails' @ofAdmin -InstallArgs ($again + @($asAdmin, '/FAKESILENT=admin', '/FAKEADMIN="5|"', $refused)) -KeepInFolder $n8nFiles -ExpectExit 3 `
    -ExpectNotInLog ($byItself + @('would rename', $n8nEnded)) -ExpectInLog @('FAILED: ' + "$stopFailed\s+$($stopIt -f 'run Setup again', 'The process with PID 100 could not be terminated\.')")
Test-Case -Name 'uninstall-stop-admin' @ofAdmin -InstallArgs $again -AfterUninstall $onlyDataLeft -UninstallArgs @($asAdmin, '/FAKEADMIN=') -UninstallNotIn ($byItself + 'Could not be removed') `
    -UninstallIn @("(?s)$(Get-AdminStop).*$n8nEnded.*\n== Deleting files\.\.\.")
Test-Case -Name 'uninstall-stop-admin-no' @ofAdmin -InstallArgs $again -AfterUninstall $onlyDataLeft -BlockedArgs @($asAdmin, '/FAKEADMIN="no|"') -BlockedNotIn ($byItself + '== Deleting files') `
    -BlockedIn @(("(?s)$(Get-AdminStop).*" + ($askAgain -f $stopDeclined, $confirm, 'Cancel')), ('Warning: Could not be removed: [^\r\n]*uninstall-stop-admin-no\s+' + $notAllowed + 'uninstall n8n again\.'))
# With npm global install, Windows says about such a program only that it is Node.js. The one that has the port of n8n is n8n, with the one that it has started. Another
# one is left alone, and so is the Command Prompt (process 310) in which somebody has typed n8n: the command closes only a window with the start script in it.
$node = "'C:\Program Files\nodejs\node.exe'"
$adminNodes = "/FAKEPROCESSES=`"!310|1|cmd.exe|$cmd;!120|310|node.exe|$node;!121|120|node.exe|$node;!122|1|node.exe|$node;200|1|node.exe|C:\other\node.exe`""
$otherNode = 'Warning: The command line of node\.exe \(process {0}\) could not be read: [^\r\n]+ If this process is n8n, stop it manually\.'
$ofGlobal = @{ Record = @{ method = 'global'; port = '5678' } }
Invoke-WithEnv 'npm_config_prefix' (Join-Path $env:APPDATA 'npm') {
    Test-Case -Name 'stop-admin-global' @ofGlobal -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', $adminNodes, '/FAKEUSEDPORTS=5678:120', '/FAKEADMIN=') `
        -ExpectInLog @($saysAdmin, ($otherNode -f 122), "(?s)Of this n8n: 2\s.*$(Get-AdminStop '120' '120,121' '310').*Of this n8n: 0\s.*$n8nEnded.*npm install -g n8n@2 ") `
        -ExpectNotInLog ($byItself + @(($otherNode -f '12[01]'), '(?s)\(dry run\) as administrator: .*\(dry run\) as administrator: ')) `
        -UninstallArgs @($adminNodes, '/FAKEUSEDPORTS=5678:120', '/FAKEADMIN=') -UninstallIn @("(?s)$(Get-AdminStop '120' '120,121' '310').*$n8nEnded") -UninstallNotIn $byItself
    Test-Case -Name 'stop-admin-global-other' @ofGlobal -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', $adminNodes, '/FAKEUSEDPORTS=5678:4', '/FAKEADMIN=') `
        -ExpectInLog @(($otherNode -f 120), ($otherNode -f 122), '(?s)Of this n8n: 0\s.*npm install -g n8n@2 ') -ExpectNotInLog ($nothingStops + 'as administrator: ')
    # Nobody has to wait for a new Node.js when n8n cannot be stopped after that.
    Test-Case -Name 'stop-admin-global-silent' @ofGlobal -InstallArgs @('/METHOD=global', '/FAKENODE=22.22.2', $oneNvm, $adminNodes, '/FAKEUSEDPORTS=5678:120', '/FAKESILENT=user') -ExpectExit 3 `
        -ExpectInLog @(('FAILED: ' + $notAllowed + 'run Setup again\.')) -ExpectNotInLog ($nothingStops + @('nvm\.exe install', 'npm install -g', 'as administrator: '))
}

# --- Docker -----------------------------------------------------------------
# n8n runs with Docker Compose: compose.yml says which containers there are, and .env has the settings. /FAKEHUB= gives the
# newest n8n v2 and n8n v3 that Docker Hub pretends to have, and /FAKEHUBMSG= why it gave none. The container for Code nodes stops them
# after 60 seconds by itself, also with n8n v2, which gives them 300. So n8n v2 gets a line for that.
$docker = @('/METHOD=docker', '/FAKEDOCKER=ready', '/FAKEHUB=2.50.18;3.6.8')
$codeTime = 'N8N_RUNNERS_TASK_TIMEOUT=300'
$noPython = 'Python is not available in Code nodes because n8n does not provide a task runner image for this version\.'
Test-Case -Name 'docker' -InstallArgs $docker -StopShortcut `
    -ExpectInLog (@(('(?s)== Checking Docker\.\.\..*\n  Docker version 29\.1\.0, Docker Compose version 5\.8\.1\r?\n.*== Determining the n8n version to install\.\.\..*\n  n8n version 3\.6\.8\r?\n' +
        '.*== Downloading the Docker image of n8n version 3\.6\.8\.\.\..*docker-pull\.ps1" -Version 3\.6\.8 -Answer ' +
        '.*docker run --rm -i --network none --entrypoint node ghcr\.io/n8n-io/runners:3\.6\.8 - < "[^"]*\\runners-config\.js" > "[^"]*"' +
        '.*would write [^\r\n]*\\compose\.yml.*would write [^\r\n]*\\n8n-task-runners\.json.*would write [^\r\n]*\\\.env' +
        '.*docker volume create n8n_data".*== Starting n8n version 3\.6\.8.*docker compose up -d".*== Waiting for n8n to start\.\.\..*wait-n8n\.ps1" -Compose "[^"]*[^"\\]" -Answer .*would write [^\r\n]*\\start-n8n\.cmd'),
        '(?s)--- compose\.yml would contain:(?:(?!--- end of ).)*\n  runners:\r?\n', '(?s)--- \.env would contain:(?:(?!--- end of ).)*\nGENERIC_TIMEZONE=[A-Za-z_/-]+\r?\nTZ=[A-Za-z_/-]+\r?\n') + (Get-EnvLines @('N8N_UNVERIFIED_PACKAGES_ENABLED=false',
        'N8N_CHECK_UPDATES=1', '# Time limit for Code nodes in seconds (n8n v3 default: 60):', 'COMPOSE_PROJECT_NAME=n8n', 'CONTAINER_NAME=n8n', 'DATA_VOLUME=n8n_data',
        'N8N_VERSION=3.6.8', 'HOST_IP=127.0.0.1', 'HOST_PORT=5678')) + $howToUpdateDocker + $codeInDocker + ($copyDocker -f 'n8n', '/home/node/\.n8n') + $boxOff + ($commandBox -f '-', ': Not available with Docker\.')) `
    -ExpectNotInLog @('KNOWN LIMITATIONS', $upTo3, 'names are greyed out', '\nN8N_SECURE_COOKIE', '\nN8N_WEBHOOK_URL', '\nWEBHOOK_URL', $noPython, 'did not say', 'docker rm -f', '(?s)In Docker: container .*In Docker: container ') `
    -UninstallIn @('docker rm -f -v n8n"', 'docker rmi docker\.io/n8nio/n8n:3\.6\.8') -UninstallNotIn @('docker volume rm')
# Docker Hub is not asked again when the check for updates has found the number.
Test-Case -Name 'docker-number' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=ready', (Set-Answer 'docker-number' @($ownNewest) -n8n $foundVersions)) -StopShortcut `
    -ExpectInLog @(($versionIs -f '3\.6\.8'), 'docker-pull\.ps1" -Version 3\.6\.8 ', '(?m)^  n8n versions: 3\.6\.8 \(recommended\), 2\.50\.18 \(v2, supported until at least December 1, 2027\)\r?$') `
    -ExpectNotInLog @('Checking Docker Hub for the latest version of n8n')
Test-Case -Name 'docker-own-names' -StopShortcut `
    -InstallArgs ($docker + @('/PORT=5690', '/DOCKERNAME=My.n8n', '/DOCKERVOLUME=my_data', '/TZ=Europe/Berlin', '/CHECKUPDATES=0')) -Names @{ project = @{ name = 'my-n8n' } } `
    -ExpectInLog (@('docker volume create my_data"') + (Get-EnvLines @('GENERIC_TIMEZONE=Europe/Berlin', 'TZ=Europe/Berlin', 'N8N_CHECK_UPDATES=0', 'N8N_WEBHOOK_URL=http://localhost:5690/',
        'COMPOSE_PROJECT_NAME=my-n8n', 'CONTAINER_NAME=My.n8n', 'DATA_VOLUME=my_data', 'HOST_IP=127.0.0.1', 'HOST_PORT=5690'))) `
    -UninstallArgs @('/DELETEDATA=1') -UninstallIn @('== Removing container\.\.\. My\.n8n', 'docker rm -f -v My\.n8n"', '== Removing volume\.\.\. my_data', 'docker volume rm my_data')
Test-Case -Name 'docker-network' -InstallArgs ($docker + '/LAN=1') -StopShortcut -ExpectInLog (Get-EnvLines @('HOST_IP=', 'HOST_PORT=5678', 'N8N_SECURE_COOKIE=false'))

# Docker Desktop is installed for the current user unless somebody chooses otherwise: in a folder of that user, which is not always on the
# PATH. Setup, the uninstaller and the scripts find it there too. This case needs that folder to itself, so it leaves a computer alone that has
# something there, or another docker.exe on its PATH.
$desktop = Join-Path $env:LOCALAPPDATA 'Programs\DockerDesktop'
if ((Test-Path $desktop) -or (Get-Command docker.exe -ErrorAction SilentlyContinue)) { Write-Host ''; Write-Host "docker-of-the-user was left out: this computer has a Docker of its own" }
else {
    New-Item -ItemType Directory -Path "$desktop\resources\bin" -Force | Out-Null
    Set-Content -Path "$desktop\Docker Desktop.exe" -Value 'test'
    Set-Content -Path "$desktop\resources\bin\docker.exe" -Value 'test'
    $itsFolder = '(?m)^  docker\.exe: [A-Z]:\\[^\r\n]*\\Programs\\DockerDesktop\\resources\\bin\\docker\.exe\r?$'
    $noAnswer = @('/FAKEDOCKER=failed', '/FAKEDOCKERMSG="docker does not answer"')
    try {
        Test-Case -Name 'docker-of-the-user' -InstallArgs $docker -StopShortcut -ExpectInLog @($itsFolder) `
            -BlockedArgs $noAnswer -BlockedIn @($itsFolder, 'The connection to Docker failed\.', 'docker does not answer') -BlockedNotIn @('Docker is not installed', 'Starting Docker Desktop')
    }
    finally { Remove-Item -Path $desktop -Recurse -Force }
}

# Which n8n: the newest n8n v3, the newest n8n v2, or a typed one. A tag can be a word, and what it stands for is known after the
# download (/FAKENUMBER=). /FAKEPULL=norunner is an n8n without a container for its Code nodes.
Test-Case -Name 'docker-2' -InstallArgs ($docker + '/DOCKERVERSION=2') -StopShortcut `
    -ExpectInLog (@('docker-pull\.ps1" -Version 2\.50\.18 ', $boxOn, $upTo3) + (Get-EnvLines @('N8N_VERSION=2.50.18', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true', "# Time limit for Code nodes in seconds:`r`n$codeTime")))
Test-Case -Name 'docker-3' -InstallArgs ($docker + '/DOCKERVERSION=3') -StopShortcut -ExpectInLog (Get-EnvLines @("# Time limit for Code nodes in seconds (n8n v3 default: 60):`r`n#$codeTime", 'N8N_VERSION=3.6.8'))
Test-Case -Name 'docker-tag' -InstallArgs ($docker + @('/DOCKERTAG=2.20.0', '/PORT=5690')) -StopShortcut `
    -ExpectInLog (@('docker-pull\.ps1" -Version 2\.20\.0 ', $boxOn) + (Get-EnvLines @('N8N_VERSION=2.20.0', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true', 'WEBHOOK_URL=http://localhost:5690/'))) -ExpectNotInLog @('Checking Docker Hub')
Test-Case -Name 'docker-tag-word' -InstallArgs ($docker + @('/DOCKERTAG=next', '/FAKENUMBER=3.7.4')) -StopShortcut `
    -ExpectInLog (@('docker-pull\.ps1" -Version next ', '(?m)^  n8n version 3\.7\.4\r?$', '(?s)README\.txt would contain:.*n8n version +3\.7\.4\s', $boxOff) +
        (Get-EnvLines @('N8N_VERSION=next', 'N8N_UNVERIFIED_PACKAGES_ENABLED=false', '# Time limit for Code nodes in seconds (n8n v3 default: 60):')))
$onlyN8n = '(?s)--- compose\.yml would contain:(?:(?!\n  runners:|N8N_RUNNERS_MODE).)*--- end of compose\.yml'
Test-Case -Name 'docker-no-python' -InstallArgs ($docker + @('/DOCKERTAG=2.50.17', '/FAKEPULL=norunner')) -StopShortcut `
    -ExpectInLog @($onlyN8n, ('(?m)^The last page: (?:.*\r?\n)*.*' + $noPython)) -ExpectNotInLog @('runners-config\.js', '\\n8n-task-runners\.json')
# (n8n v1 runs Python itself.)
Test-Case -Name 'docker-1' -InstallArgs ($docker + @('/DOCKERTAG=1.123.111', '/FAKEPULL=norunner')) -StopShortcut -ExpectInLog @($onlyN8n) -ExpectNotInLog @($noPython)

# A first install can go on without Docker Hub, with the version that is built in.
$hubSilent = @('/METHOD=docker', '/FAKEDOCKER=ready', '/FAKEHUBMSG="hub.docker.com: The remote name could not be resolved."')
$builtIn = 'Warning: The latest version of n8n v{0} could not be determined\. n8n version {0}\.\d+\.\d+ is installed instead\. Error: hub\.docker\.com: The remote name could not be resolved\.'
Test-Case -Name 'docker-hub-silent' -InstallArgs $hubSilent -StopShortcut -ExpectInLog @(($builtIn -f 3), 'docker-pull\.ps1" -Version 3\.\d+\.\d+ ')
Test-Case -Name 'docker-hub-silent-2' -InstallArgs ($hubSilent + '/DOCKERVERSION=2') -StopShortcut -ExpectInLog @(($builtIn -f 2), 'docker-pull\.ps1" -Version 2\.\d+\.\d+ ', ($versionIs -f '2\.\d+\.\d+'))

# --- Docker: the names, and old data -----------------------------------------
# Docker says which names are in use, and by what (docker-names.ps1). A name that Setup suggested makes room for the next free
# one; for one that somebody typed, Setup says what is in the way and stops.
$nameTaken = @{ 'container n8n' = @{ state = 'other'; image = 'nginx'; next = 'n8n-2' }; project = @{ name = 'n8n-2' } }
Test-Case -Name 'docker-name-taken' -InstallArgs $docker -StopShortcut -Names $nameTaken `
    -ExpectInLog (Get-EnvLines @('COMPOSE_PROJECT_NAME=n8n-2', 'CONTAINER_NAME=n8n-2', 'DATA_VOLUME=n8n_data'))
Test-Case -Name 'docker-name-taken-express' -InstallArgs $docker[1..2] -StopShortcut -Names $nameTaken `
    -ExpectInLog (Get-EnvLines @('COMPOSE_PROJECT_NAME=n8n-2', 'CONTAINER_NAME=n8n-2', 'DATA_VOLUME=n8n_data'))
Test-Case -Name 'docker-volume-used' -InstallArgs $docker -StopShortcut -Names @{ 'volume n8n_data' = @{ state = 'used'; by = 'flows'; next = 'n8n_data_2' } } `
    -ExpectInLog (@('docker volume create n8n_data_2"') + (Get-EnvLines @('CONTAINER_NAME=n8n', 'DATA_VOLUME=n8n_data_2')))
Test-Case -Name 'docker-volume-empty' -InstallArgs $docker -StopShortcut -Names @{ 'volume n8n_data' = @{ state = 'empty'; next = 'n8n_data_2' } } `
    -ExpectInLog (Get-EnvLines @('DATA_VOLUME=n8n_data', 'N8N_VERSION=3.6.8')) -ExpectNotInLog @('Existing n8n data')
Test-Case -Name 'docker-typed-name-taken' -InstallArgs ($docker + '/DOCKERNAME=web') -Names @{ 'container web' = @{ state = 'other'; image = 'nginx'; next = 'web-2' } } -ExpectExit 1 `
    -ExpectInLog @('The container name web is already in use\. Use a different name\.')
Test-Case -Name 'docker-typed-volume-used' -InstallArgs ($docker + '/DOCKERVOLUME=mine') -Names @{ 'volume mine' = @{ state = 'used'; by = 'flows, flows-2'; next = 'mine_2' } } -ExpectExit 1 `
    -ExpectInLog @('The Docker volume mine is already used by the container flows, flows-2\. Two instances of n8n cannot share the same data\. Use a different name\.')
Test-Case -Name 'docker-names-unknown' -InstallArgs $docker -Names @{ names = @{ state = 'error'; problem = 'error during connect: the pipe docker_engine was not found' } } -ExpectExit 1 `
    -ExpectInLog @('The existing Docker containers and volumes could not be read\.\s+Error during connect: the pipe docker_engine was not found')
# An n8n that this installer did not make is only taken over after a yes.
$byHand = @{ 'container n8n' = @{ state = 'n8n'; image = 'docker.n8n.io/n8nio/n8n'; next = 'n8n-2' }; 'volume n8n_data' = @{ state = 'used'; by = 'n8n'; next = 'n8n_data_2' }; project = @{ name = 'n8n-2' } }
Test-Case -Name 'docker-by-hand-left-alone' -InstallArgs $docker -Names $byHand -StopShortcut `
    -ExpectInLog (@(('(?s)\? An n8n container named n8n already exists\. It was not created by this installer\.\r?\n\r?\nSetup can migrate it to Docker Compose\. Workflows, credentials and settings ' +
        'are preserved\. A backup is created first\.\r?\n\r?\nDo you want to migrate the existing container\?\s+-> 0')) + (Get-EnvLines @('CONTAINER_NAME=n8n-2', 'DATA_VOLUME=n8n_data_2')))
Test-Case -Name 'docker-by-hand-typed' -InstallArgs ($docker + '/DOCKERNAME=n8n') -Names $byHand -ExpectExit 1 -ExpectInLog @('The container name n8n is already in use\. Use a different name\.')

# Data of an earlier n8n without a container. n8n goes on with it unless the person says no, and the data decides the version: n8n cannot
# go back, and going from n8n v2 to 3 is a step of its own. /FAKEDATA= is what data-version.js finds in there.
$oldData = @{ 'volume n8n_data' = @{ state = 'data'; next = 'n8n_data_2' } }
$asksForData = '(?s)\? Existing n8n data was found in the Docker volume n8n_data\.\s+Yes: Use the existing workflows and credentials\.\s+'
$versionNote = '(?m)^The last page: (?:.*\r?\n)*.*n8n version {0} was installed because the existing data was created with n8n v{1}\. To upgrade to n8n v3, check Settings > Migration Report in n8n first\. ' +
    'Then click Update n8n in the Start menu and select Upgrade to n8n v3\.'
$reads = 'docker run --rm -i --network none -v "n8n_data:/home/node/\.n8n:ro" --entrypoint node docker\.io/n8nio/n8n:{0} - "/home/node/\.n8n/database\.sqlite" < "[^"]*\\data-version\.js"'
Test-Case -Name 'docker-data-2' -InstallArgs ($docker + '/FAKEDATA=2.50.17') -Names $oldData -StopShortcut `
    -ExpectInLog (@(($asksForData + 'If the data was created with n8n v2, n8n version 2\.\d+\.\d+ is installed\. It can be upgraded later\.\s+No: Create a new volume\. The existing data is not changed\.\s+Do you want to use the existing data\?\s+-> 1'),
        ('(?s)docker-pull\.ps1" -Version 2\.50\.18 .*' + ($reads -f '2\.50\.18') + '.*The existing data was created with n8n version 2\.50\.17\.'), ($versionNote -f '2\.50\.18', '2')) +
        (Get-EnvLines @('DATA_VOLUME=n8n_data', 'N8N_VERSION=2.50.18', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true'))) -ExpectNotInLog @('-Version 3', 'docker rmi')
Test-Case -Name 'docker-data-2-newer' -InstallArgs ($docker + '/FAKEDATA=2.51.0') -Names $oldData -StopShortcut `
    -ExpectInLog (@('(?s)-Version 2\.50\.18 .*-Version 2\.51\.0 ', ($versionNote -f '2\.51\.0', '2')) + (Get-EnvLines 'N8N_VERSION=2.51.0'))
Test-Case -Name 'docker-data-2-old' -InstallArgs ($docker + '/FAKEDATA=2') -Names $oldData -StopShortcut -ExpectInLog (@($versionNote -f '2\.50\.18', '2') + (Get-EnvLines 'N8N_VERSION=2.50.18'))
Test-Case -Name 'docker-data-1' -InstallArgs ($docker + '/FAKEDATA=1') -Names $oldData -StopShortcut -ExpectInLog (@($versionNote -f '2\.50\.18', '1') + (Get-EnvLines 'N8N_VERSION=2.50.18'))
Test-Case -Name 'docker-data-3' -InstallArgs ($docker + '/FAKEDATA=3.6.7') -Names $oldData -StopShortcut `
    -ExpectInLog (@('(?s)-Version 2\.50\.18 .*data-version\.js.*-Version 3\.6\.8 .*docker rmi docker\.io/n8nio/n8n:2\.50\.18 ghcr\.io/n8n-io/runners:2\.50\.18') + (Get-EnvLines @('N8N_VERSION=3.6.8', 'N8N_UNVERIFIED_PACKAGES_ENABLED=false'))) `
    -ExpectNotInLog @('because the existing data was created with')
Test-Case -Name 'docker-data-3-newer' -InstallArgs ($docker + '/FAKEDATA=3.7.4') -Names $oldData -StopShortcut `
    -ExpectInLog (@($versionIs -f '2\.50\.18, or 3\.6\.8 if the data was created with n8n v3') + (Get-EnvLines 'N8N_VERSION=3.7.4'))
# (Somebody who asked for n8n v2 gets n8n v3 all the same: n8n v2 cannot open that data.)
Test-Case -Name 'docker-data-3-asked-2' -InstallArgs ($docker + @('/DOCKERVERSION=2', '/FAKEDATA=3.6.7')) -Names $oldData -StopShortcut `
    -ExpectInLog (@('(?m)^The last page: (?:.*\r?\n)*.*n8n version 3\.6\.8 was installed because the existing data was created with n8n v3\.') + (Get-EnvLines 'N8N_VERSION=3.6.8'))
Test-Case -Name 'docker-data-none' -InstallArgs ($docker + '/FAKEDATA=none') -Names $oldData -StopShortcut -ExpectInLog (Get-EnvLines @('DATA_VOLUME=n8n_data', 'N8N_VERSION=3.6.8')) `
    -ExpectNotInLog @('because the existing data was created with')
Test-Case -Name 'docker-data-not-wanted' -InstallArgs ($docker + '/FAKEANSWER=no') -Names $oldData -StopShortcut `
    -ExpectInLog (@(($asksForData + '.*-> 0')) + (Get-EnvLines @('DATA_VOLUME=n8n_data_2', 'N8N_VERSION=3.6.8'))) -ExpectNotInLog @('data-version\.js')
Test-Case -Name 'docker-data-unreadable' -InstallArgs ($docker + '/FAKEDATA="error: SQLITE_CORRUPT: database disk image is malformed"') -Names $oldData -ExpectExit 3 `
    -ExpectInLog @('FAILED: The n8n version of the data in the Docker volume n8n_data could not be determined\.\s+Error: SQLITE_CORRUPT: database disk image is malformed') -ExpectNotInLog @('docker compose up')
# A typed version counts, after the same questions as before an update. A silent install answers no to them.
$typedOld = 'An older version may not be able to open the existing workflows\.\s+Do you want to install n8n version 2\.50\.17 anyway\?\s+-> 0'
$stopped = 'FAILED: The installation was canceled\. No changes were made\.'
Test-Case -Name 'docker-data-typed' -InstallArgs ($docker + @('/DOCKERTAG=2.50.17', '/FAKEDATA=2.46.6')) -Names $oldData -StopShortcut `
    -ExpectInLog (@(($asksForData + 'No: '), ($reads -f '2\.50\.17'), ($versionIs -f '2\.50\.17')) + (Get-EnvLines 'N8N_VERSION=2.50.17')) -ExpectNotInLog @('because the existing data was created with')
Test-Case -Name 'docker-data-typed-lower' -InstallArgs ($docker + @('/DOCKERTAG=2.50.17', '/FAKEDATA=3.6.8')) -Names $oldData -ExpectExit 3 `
    -ExpectInLog @(('\? n8n version 2\.50\.17 is older than n8n version 3\.6\.8, which created the data in the Docker volume n8n_data\. ' + $typedOld), $stopped, (Get-LastMessage 'Installation canceled' 'The installation was canceled\. No changes were made\.')) -ExpectNotInLog @('docker compose up')
Test-Case -Name 'docker-data-typed-lower-unknown' -InstallArgs ($docker + @('/DOCKERTAG=2.5.0', '/FAKEDATA=2')) -Names $oldData -ExpectExit 3 `
    -ExpectInLog @(('\? The data in the Docker volume n8n_data was created with n8n v2\. The exact version could not be determined\. n8n version 2\.5\.0 may be older and may not be able to open the existing workflows\.\s+Do you want to install n8n version 2\.5\.0 anyway\?\s+-> 0'), $stopped)
Test-Case -Name 'docker-data-typed-3' -InstallArgs ($docker + @('/DOCKERTAG=3.6.8', '/FAKEDATA=2.50.17')) -Names $oldData -ExpectExit 3 `
    -ExpectInLog @('(?s)\? n8n version 2\.50\.17 will be upgraded to version 3\.6\.8\. Some nodes work differently in n8n v3\..*Do you want to continue\?\s+-> 0', $stopped)
Test-Case -Name 'docker-data-typed-1-to-3' -InstallArgs ($docker + @('/DOCKERTAG=3.6.8', '/FAKEDATA=1', '/FAKESILENT=user')) -Names $oldData -ExpectExit 3 `
    -ExpectInLog @('FAILED: A direct upgrade from n8n v1 to n8n v3 is not supported\. The data in the Docker volume n8n_data was created with n8n v1\.\s+No changes were made\. Install n8n v2 first and start it once\. Then upgrade to n8n v3\.')

# --- Docker: the settings that are there --------------------------------------
# .env belongs to the person. This is one that somebody has changed: it has lines of its own, another time zone and another port.
$dotEnv = @(
    '# My n8n'
    'GENERIC_TIMEZONE = Asia/Tokyo'
    'TZ=Asia/Tokyo'
    'N8N_CHECK_UPDATES=0'
    'N8N_ENCRYPTION_KEY=''a $key # of my own'''
    '#N8N_WEBHOOK_URL=https://n8n.example.com/'
    'COMPOSE_PROJECT_NAME=flows'
    'CONTAINER_NAME=flows'
    'DATA_VOLUME=flows_data'
    'N8N_VERSION=2.46.6'
    'HOST_IP=127.0.0.1'
    'HOST_PORT="5685"'
    'N8N_RUNNERS_AUTH_TOKEN=5ec2e7'
)
$inDocker = @{ method = 'docker'; port = '5678'; lan = '0'; docker_name = 'flows'; docker_volume = 'flows_data'; docker_project = 'flows'; n8n_version = '2.46.6'; compose_sha256 = 'x'; runners_sha256 = 'x' }
$onlyDotEnv = { param($dir) Test-Left $dir '.env' }
# What the last window of the uninstaller says. A silent uninstall shows none, so it stands in the log only.
$keptIn = '(?s)The last window: Workflows, credentials and settings were kept:\s+'
$carryOn = 'To use them again, install n8n with the same options\. If they are no longer required, delete them manually\.'
$newer = New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' } -from $dotEnv
Test-Case -Name 'docker-update' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $newer } `
    -ExpectInLog @('Method: docker\s+Port: 5685\s+All devices: 0', 'Checking Docker Hub for the latest version of n8n v2\.', '(?s)-Version 2\.50\.18 .*docker compose up -d', 'Settings preserved\. Only the n8n version was changed in \.env\.') `
    -ExpectNotInLog @('docker rm -f', 'Existing n8n data', 'because the existing data was created with')
Test-Case -Name 'docker-update-express' -InstallArgs $docker[1..2] -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $newer } `
    -ExpectInLog @('(?m)^Existing settings: port 5685, all devices 0, check for updates 0, ')
Test-Case -Name 'docker-update-chosen' -NoDir -First ($docker + '/DOCKERVERSION=2') -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $newer } `
    -InstallArgs (@('/FAKECHOICE=update', $docker[2]) + $allReady + (Set-Answer 'docker-update-chosen' @($ownNewest, $update))) -ExpectInLog @('Method: docker\s+Port: 5685\s+All devices: 0')
Test-Case -Name 'docker-repair' -InstallArgs ($docker[0..1] + '/FAKEHUB=2.46.6') -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = '' } `
    -ExpectInLog @('Settings preserved\. \.env was not changed\.')
Test-Case -Name 'docker-change-lines' -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv `
    -InstallArgs ($docker + @('/PORT=5700', '/LAN=1', '/CHECKUPDATES=1', '/TZ=Europe/Berlin', '/DOCKERNAME=other', '/DOCKERVOLUME=other_data')) `
    -ExpectInLog @('(?s)The page "Docker settings":.*The container and volume names are greyed out\. The names of an existing installation cannot be changed\.\r?\n      Tooltip: With another volume, n8n would start without the existing workflows and credentials\.',
        'Using the existing container flows and volume flows_data\.', 'Settings preserved\. Changed options were updated in \.env\.') `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18'; 'GENERIC_TIMEZONE = Asia/Tokyo' = 'GENERIC_TIMEZONE = Europe/Berlin'; 'TZ=Asia/Tokyo' = 'TZ=Europe/Berlin'
        'N8N_CHECK_UPDATES=0' = 'N8N_CHECK_UPDATES=1'; 'HOST_IP=127.0.0.1' = 'HOST_IP='; 'HOST_PORT="5685"' = 'HOST_PORT="5700"'
        '#N8N_WEBHOOK_URL=https://n8n.example.com/' = 'N8N_WEBHOOK_URL=http://localhost:5700/' } @('N8N_SECURE_COOKIE=false') $dotEnv) }
# The address that Setup wrote itself goes with the port. One that the person wrote stays.
$ownAddress = 'N8N_WEBHOOK_URL=http://localhost:5685/'
Test-Case -Name 'docker-change-port-back' -InstallArgs ($docker + '/PORT=5678') -Record $inDocker -DotEnv (New-Settings -added $ownAddress -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18'; 'HOST_PORT="5685"' = 'HOST_PORT="5678"' } @('N8N_WEBHOOK_URL=http://localhost:5678/') $dotEnv) }
Test-Case -Name 'docker-change-port-own-address' -InstallArgs ($docker + '/PORT=5700') -Record $inDocker -DotEnv (New-Settings -added 'WEBHOOK_URL=https://n8n.example.com/' -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18'; 'HOST_PORT="5685"' = 'HOST_PORT="5700"' } @('WEBHOOK_URL=https://n8n.example.com/') $dotEnv) }
# n8n has a new name for that setting since 2.30.0. The line of an older n8n gets it, when Setup wrote it.
Test-Case -Name 'docker-update-own-address' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -added 'WEBHOOK_URL=http://localhost:5685/' -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog @('WEBHOOK_URL was renamed to N8N_WEBHOOK_URL in \.env, as in n8n\.') `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' } @('N8N_WEBHOOK_URL=http://localhost:5685/') $dotEnv) }
# A compose.yml that somebody has changed stays, and the new one goes next to it. (The record has the SHA-256 of what Setup wrote.)
Test-Case -Name 'docker-changed-file' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -PreCreate @('compose.yml', 'n8n-task-runners.json') -KeepInFolder @('compose.yml') -StopShortcut `
    -Left @('.env', 'compose.yml', 'n8n-task-runners.json') `
    -ExpectFile @{ 'compose.yml' = ''; 'n8n-task-runners.json' = '' } `
    -UninstallIn @($keptIn + 'Docker volume "flows_data"\s+[^\r\n]*\\\.env\s+[^\r\n]*\\compose\.yml\s+[^\r\n]*\\n8n-task-runners\.json\s+To use them again, install n8n') `
    -ExpectInLog @('would write [^\r\n]*\\compose\.new\.yml', 'would write [^\r\n]*\\n8n-task-runners\.new\.json',
        '(?m)^The last page: (?:.*\r?\n)*.*compose\.yml was modified and was not replaced\. The new version was saved as compose\.new\.yml')

# An uninstall that keeps the data leaves .env behind, and a new install in that folder goes on with it. Its volume decides
# whether the version in it counts.
$keptData = @{ 'volume flows_data' = @{ state = 'data'; next = 'flows_data_2' }; project = @{ name = 'flows' } }
Test-Case -Name 'docker-kept-env' -InstallArgs $docker -DotEnv (New-Settings -from $dotEnv) -Names $keptData -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $newer } `
    -ExpectInLog @('Method: docker\s+Port: 5685\s+All devices: 0', 'Checking Docker Hub for the latest version of n8n v2\.', ($versionNote -f '2\.50\.18', '2')) `
    -ExpectNotInLog @('Existing n8n data', 'data-version\.js', 'Checking Docker Hub for the latest version of n8n v3\.')
Test-Case -Name 'docker-kept-env-express' -InstallArgs $docker[1..2] -DotEnv (New-Settings -from $dotEnv) -Names $keptData -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $newer }
$new3 = New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=3.6.8' } -from $dotEnv
Test-Case -Name 'docker-kept-env-volume-gone' -InstallArgs $docker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $new3 } `
    -Names @{ 'volume flows_data' = @{ state = 'none' }; project = @{ name = 'flows' } } -ExpectInLog @('docker volume create flows_data"')
Test-Case -Name 'docker-kept-env-volume-empty' -InstallArgs $docker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $new3 } `
    -Names @{ 'volume flows_data' = @{ state = 'empty'; next = 'flows_data_2' }; project = @{ name = 'flows' } }
Test-Case -Name 'docker-kept-env-volume-used' -InstallArgs $docker -DotEnv (New-Settings -from $dotEnv) -ExpectExit 1 `
    -Names @{ 'volume flows_data' = @{ state = 'used'; by = 'mine'; next = 'flows_data_2' } } `
    -ExpectInLog @('The Docker volume flows_data is already used by the container mine\. Two instances of n8n cannot share the same data\. Use a different name\.')
Test-Case -Name 'docker-kept-env-name-taken' -InstallArgs $docker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv `
    -Names @{ 'container flows' = @{ state = 'other'; image = 'nginx'; next = 'flows-2' }; 'volume flows_data' = @{ state = 'data'; next = 'flows_data_2' }; project = @{ name = 'flows-2' } } `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18'; 'COMPOSE_PROJECT_NAME=flows' = 'COMPOSE_PROJECT_NAME=flows-2'; 'CONTAINER_NAME=flows' = 'CONTAINER_NAME=flows-2' } -from $dotEnv) }
# A folder with a Docker project of somebody else is not for n8n: Docker Compose would take the wrong file, or write into theirs. A silent
# install has said itself which folder it wants, so there it is an error.
$otherProject = 'Docker project\. Use a different folder\.'
Test-Case -Name 'docker-foreign-project' -InstallArgs ($docker + '/FAKESILENT=user') -PreCreate @('compose.yaml') -ExpectExit 1 -ExpectInLog @('The folder contains the file compose\.yaml of another ' + $otherProject)
Test-Case -Name 'docker-foreign-env' -InstallArgs ($docker + '/FAKESILENT=user') -DotEnv "HOST_PORT=80`r`n" -ExpectExit 1 -ExpectInLog @('The folder contains the file \.env of another ' + $otherProject)
Test-Case -Name 'docker-foreign-override' -InstallArgs ($docker + '/FAKESILENT=user') -PreCreate @('compose.override.yml') -ExpectExit 1 -ExpectInLog @('The folder contains the file compose\.override\.yml of another ' + $otherProject)
# With somebody in front of it, Setup suggests a free folder next to that one.
$freeFolder = '\? The folder contains the file {0} of another Docker project\.\s+Setup can install n8n in this folder instead:\r?\n[^\r\n]*\\{1}\s+Do you want to use this folder\?  -> {2}'
Test-Case -Name 'docker-foreign-yes' -InstallArgs ($docker + '/FAKEANSWER=yes') -PreCreate @('compose.yaml') -GoesTo 'n8n-docker' -StopShortcut `
    -ExpectInLog @(($freeFolder -f 'compose\.yaml', 'n8n-docker', 1), '(?m)^Folder: [^\r\n]*\\n8n-docker\s*$') -ExpectNotInLog @('would [^\r\n]*\\docker-foreign-yes')
Test-Case -Name 'docker-foreign-no' -InstallArgs ($docker + '/FAKEANSWER=no') -PreCreate @('.env') -ExpectExit 1 -ExpectInLog @($freeFolder -f '\.env', 'n8n-docker', 0) -ExpectNotInLog @('Message: ', 'would write')
Test-Case -Name 'docker-foreign-express' -InstallArgs ($docker[1..2] + @('/FAKECHOICE=express', '/FAKEANSWER=yes')) -PreCreate @('docker-compose.yml') -GoesTo 'n8n-docker' -StopShortcut `
    -ExpectInLog @($freeFolder -f 'docker-compose\.yml', 'n8n-docker', 1)
# A folder that has an n8n or another project is not free.
try {
    New-Item -ItemType Directory -Path (Join-Path $work 'n8n-docker') -Force | Out-Null
    Set-Content -Path (Join-Path $work 'n8n-docker\compose.yml') -Value 'services: {}' -Encoding ascii
    Write-Record (Join-Path $work 'n8n-docker-2') @{ method = 'folder'; port = '5678' }
    Test-Case -Name 'docker-foreign-more' -InstallArgs ($docker + '/FAKEANSWER=yes') -PreCreate @('compose.yaml') -GoesTo 'n8n-docker-3' -StopShortcut -ExpectInLog @($freeFolder -f 'compose\.yaml', 'n8n-docker-3', 1)
}
finally { Remove-Item -Path (Join-Path $work 'n8n-docker*') -Recurse -Force }

# --- Docker: the version of the n8n that is there -----------------------------
# n8n cannot go back, so an older one never goes over a newer one without a yes. From n8n v2 to 3 it asks, and from 1 to 3 not at all.
function Get-InFolder([string]$version) {
    $record = $inDocker.Clone(); $record.n8n_version = $version
    return @{ Record = $record; DotEnv = (New-Settings @{ 'N8N_VERSION=2.46.6' = "N8N_VERSION=$version" } -from $dotEnv) }
}
$has3 = Get-InFolder '3.6.8'; $has2 = Get-InFolder '2.50.17'; $has1 = Get-InFolder '1.123.4'; $hasNewer = Get-InFolder '2.51.0'
Test-Case -Name 'docker-stays-3' -InstallArgs ($docker[0..1] + '/FAKEHUB=2.50.18;3.6.9') @has3 -StopShortcut -AfterUninstall $onlyDotEnv -ExpectInLog (@('Checking Docker Hub for the latest version of n8n v3\.') + (Get-EnvLines 'N8N_VERSION=3.6.9')) `
    -ExpectNotInLog @("\n$codeTime")
Test-Case -Name 'docker-stays-3-express' -InstallArgs @('/FAKEDOCKER=ready', '/FAKEHUB=2.50.18;3.6.9') @has3 -StopShortcut -AfterUninstall $onlyDotEnv -ExpectInLog (Get-EnvLines 'N8N_VERSION=3.6.9')
$olderInDocker = '\? n8n version {1} is older than the installed version {0}\. An older version may not be able to open the existing workflows\.\s+Do you want to install n8n version {1} anyway\?\s+-> {2}'
Test-Case -Name 'docker-lower' -InstallArgs ($docker + '/DOCKERTAG=2.50.17') @has3 -ExpectExit 1 -ExpectInLog @($olderInDocker -f '3\.6\.8', '2\.50\.17', 0) -ExpectNotInLog @('docker-pull')
Test-Case -Name 'docker-lower-yes' -InstallArgs ($docker + @('/DOCKERTAG=2.50.17', '/FAKEANSWER=yes')) @has3 -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog (@(($olderInDocker -f '3\.6\.8', '2\.50\.17', 1), $boxOff) + (Get-EnvLines @('N8N_VERSION=2.50.17', 'N8N_UNVERIFIED_PACKAGES_ENABLED=false')))
Test-Case -Name 'docker-newer-than-stable' -InstallArgs $docker @hasNewer -ExpectExit 1 -ExpectInLog @($olderInDocker -f '2\.51\.0', '2\.50\.18', 0)
$twoToThree = '\? n8n version 2\.50\.17 will be upgraded to version 3\.6\.8\. Some nodes work differently in n8n v3\.\s+Check Settings > Migration Report in n8n first\. It lists the workflows that must be changed\.\s+' +
    'The data is backed up first\. To return to n8n version 2\.50\.17, select Restore a backup\. Changes made after the upgrade are not included in the backup\.\s+Do you want to continue\?\s+-> {0}'
Test-Case -Name 'docker-2-to-3' -InstallArgs ($docker + '/DOCKERVERSION=3') @has2 -ExpectExit 1 -ExpectInLog @($twoToThree -f 0)
Test-Case -Name 'docker-2-to-3-yes' -InstallArgs ($docker + @('/DOCKERVERSION=3', '/FAKEANSWER=yes')) @has2 -StopShortcut -AfterUninstall $onlyDotEnv -ExpectInLog (@(($twoToThree -f 1), $boxOn) + (Get-EnvLines @('N8N_VERSION=3.6.8', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true', $codeTime)))
Test-Case -Name 'docker-1-to-3' -InstallArgs ($docker + @('/DOCKERVERSION=3', '/FAKESILENT=user')) @has1 -ExpectExit 1 `
    -ExpectInLog @('(?m)^Message: A direct upgrade from n8n v1 to n8n v3 is not supported\. n8n version 1\.123\.4 is installed\.\s+No changes were made\. Install n8n v2 first and start it once\. Then upgrade to n8n v3\.')
# With somebody in front of it, Setup suggests the newest n8n v2 for now.
$has1There = 'n8n version 1\.123\.4 is installed\.'
$takesN8n2 = '\? A direct upgrade from n8n v1 to n8n v3 is not supported\. {0}\s+Setup can install n8n version 2\.50\.18 now\. The upgrade to n8n v3 is available after that\.\s+Do you want to install n8n version 2\.50\.18\?  -> {1}'
$has2Now = @($versionNote -f '2\.50\.18', '1') + (Get-EnvLines 'N8N_VERSION=2.50.18')
Test-Case -Name 'docker-1-to-3-yes' -InstallArgs ($docker + @('/DOCKERVERSION=3', '/FAKEANSWER=yes')) @has1 -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog ($has2Now + ($takesN8n2 -f $has1There, 1)) -ExpectNotInLog @('-Version 3', 'docker rmi [^\r\n]*:3\.')
Test-Case -Name 'docker-1-to-3-typed-yes' -InstallArgs ($docker + @('/DOCKERTAG=3.6.8', '/FAKEANSWER=yes')) @has1 -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog ($has2Now + ($takesN8n2 -f $has1There, 1)) -ExpectNotInLog @('-Version 3', 'docker rmi [^\r\n]*:3\.')
Test-Case -Name 'docker-1-to-3-no' -InstallArgs ($docker + @('/DOCKERVERSION=3', '/FAKEANSWER=no')) @has1 -ExpectExit 1 -ExpectInLog @($takesN8n2 -f $has1There, 0) -ExpectNotInLog @('Message: ', 'docker-pull')
Test-Case -Name 'docker-1-to-3-no-number' -InstallArgs ($hubSilent + @('/DOCKERTAG=3.6.8', '/FAKEANSWER=yes')) @has1 -ExpectExit 1 `
    -ExpectInLog @('(?m)^Message: The latest version of n8n v2 could not be determined\.\s+No changes were made\. Check the internet connection, then try again\.\s+Error: hub\.docker\.com: ') -ExpectNotInLog @('docker-pull')
# The version of data in a volume, and the one that a word stands for, are known after the download.
$getsBoth = '(?s)-Version {0} .*' + ($takesN8n2 -f '{1}', 1) + '.*-Version 2\.50\.18 .*docker rmi docker\.io/n8nio/n8n:{0} ghcr\.io/n8n-io/runners:{0}"'
$has1InVolume = 'The data in the Docker volume n8n_data was created with n8n version 1\.123\.4\.'
Test-Case -Name 'docker-1-to-3-volume-yes' -InstallArgs ($docker + @('/DOCKERTAG=3.6.8', '/FAKEDATA=1.123.4', '/FAKEANSWER=yes')) -Names $oldData -StopShortcut `
    -ExpectInLog ($has2Now + ($getsBoth -f '3\.6\.8', $has1InVolume))
Test-Case -Name 'docker-1-to-next-yes' -InstallArgs ($docker + @('/DOCKERTAG=next', '/FAKENUMBER=3.6.8', '/FAKEANSWER=yes')) @has1 -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog ($has2Now + ($getsBoth -f 'next', $has1There))
Test-Case -Name 'docker-1-to-next-no' -InstallArgs ($docker + @('/DOCKERTAG=next', '/FAKENUMBER=3.6.8', '/FAKEANSWER=no')) @has1 -ExpectExit 3 `
    -ExpectInLog @(($takesN8n2 -f $has1There, 0), 'FAILED: The operation was canceled\. No changes were made\. n8n version 1\.123\.4 is still installed\.') -ExpectNotInLog @('-Version 2', 'docker compose up')
Test-Case -Name 'docker-1-to-next' -InstallArgs ($docker + @('/DOCKERTAG=next', '/FAKENUMBER=3.6.8', '/FAKESILENT=user')) @has1 -ExpectExit 3 `
    -ExpectInLog @('FAILED: A direct upgrade from n8n v1 to n8n v3 is not supported\. n8n version 1\.123\.4 is installed\.\s+No changes were made\. Install n8n v2 first and start it once\. Then upgrade to n8n v3\.')
Test-Case -Name 'docker-1-to-2' -InstallArgs ($docker + '/DOCKERVERSION=2') @has1 -StopShortcut -AfterUninstall $onlyDotEnv -ExpectInLog (Get-EnvLines 'N8N_VERSION=2.50.18')
# "Update n8n" on the first page does it for n8n v1, and the last page says how to go on to n8n v3.
Test-Case -Name 'docker-1-update-chosen' -NoDir -First ($docker + '/DOCKERVERSION=2') @has1 -StopShortcut -AfterUninstall $onlyDotEnv `
    -InstallArgs (@('/FAKECHOICE=update', $docker[2]) + $allReady + (Set-Answer 'docker-1-update-chosen' @($ownNewest, @{ have = '1.123.4'; state = 'update'; newest = '2.50.18' }))) `
    -ExpectInLog ($has2Now + ($summary + 'Update n8n from version 1\.123\.4 to version 2\.50\.18' + $closed)) -ExpectNotInLog 'A direct upgrade'
Test-Case -Name 'docker-update-hub-silent' -InstallArgs $hubSilent @has2 -ExpectExit 1 `
    -ExpectInLog @('The latest version of n8n v2 could not be determined\.\s+No changes were made\. Check the internet connection, then try again\.\s+Error: hub\.docker\.com: The remote name could not be resolved\.')
# What a word stands for is known after the download, so the question comes then.
Test-Case -Name 'docker-word-2-to-3' -InstallArgs ($docker + @('/DOCKERTAG=next', '/FAKENUMBER=3.6.8')) @has2 -ExpectExit 3 `
    -ExpectInLog @(('(?s)-Version next .*' + ($twoToThree -f 0)), 'FAILED: The operation was canceled\. No changes were made\. n8n version 2\.50\.17 is still installed\.') -ExpectNotInLog @('docker compose up')
# Up to version 0.3.1 there was one container without Docker Compose. It has no .env, and the record has its version.
$older031 = @{ method = 'docker'; port = '5678'; lan = '0'; docker_name = 'n8n'; docker_volume = 'n8n_data'; n8n_version = '3.6.7' }
Test-Case -Name 'docker-first-update' -InstallArgs $docker -Record $older031 -StopShortcut `
    -ExpectInLog (@('Checking Docker Hub for the latest version of n8n v3\.', '(?s)docker rename n8n n8n-before-update".*docker compose up -d.*docker rm n8n-before-update"') + (Get-EnvLines @('CONTAINER_NAME=n8n', 'DATA_VOLUME=n8n_data', 'N8N_VERSION=3.6.8')))

# --- Docker: when something fails ---------------------------------------------
Test-Case -Name 'docker-download-fails' -InstallArgs ($docker + '/FAKETOOLSAID="no space left on device"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @('FAILED: The Docker image of n8n version 3\.6\.8 could not be downloaded\.\s+Error: no space left on device\.')
$imageAsks = '\? The Docker image of n8n version 3\.6\.8 could not be downloaded\.\s+Resolve the error, then click Try again\.\s+Error: no space left on device\.\s+-> {0}\r?\n'
Test-Case -Name 'docker-download-try-again' -InstallArgs ($docker + @('/FAKETOOLSAID="no space left on device"', '/FAKEBUTTONS="Try again"')) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)docker-pull\.ps1`" -Version 3\.6\.8 .*$($imageAsks -f 'Try again').*docker-pull\.ps1`" -Version 3\.6\.8 .*$($imageAsks -f 'Cancel').*FAILED: The Docker image of n8n version 3\.6\.8 could not be downloaded\.")
# /FAKESTART= is what Setup sees after the start: the container for Code nodes does not start (runners), n8n itself does not (failed),
# or n8n runs and has not answered in time (late).
$logAt = '\s+Log file:\s+.:\\.*\\install-[^\r\n]*\.log'
Test-Case -Name 'docker-code-nodes-fail' -InstallArgs ($docker + @('/FAKESTART=runners', '/FAKESTARTMSG="no such file or directory"')) -StopShortcut `
    -ExpectInLog @(('(?s)\nThe last page: .*The task runner of n8n version 3\.6\.8 did not start\. Code nodes do not work\. Error: no such file or directory\.' + $logAt))
Test-Case -Name 'docker-start-fails' -InstallArgs ($docker + @('/FAKESTART=failed', '/FAKESTARTMSG="Mismatching encryption keys."')) -ExpectExit 3 `
    -ExpectInLog @('FAILED: n8n version 3\.6\.8 did not start\.\r?\n\r?\nError: Mismatching encryption keys\.', '(?s)FAILED: .*docker compose down.*docker volume rm n8n_data')
Test-Case -Name 'docker-start-fails-old-data' -InstallArgs ($docker + @('/FAKESTART=failed', '/FAKEDATA=2.50.17')) -Names $oldData -ExpectExit 3 `
    -ExpectInLog @('(?s)FAILED: .*docker compose down') -ExpectNotInLog @('docker volume rm')
Test-Case -Name 'docker-start-late' -InstallArgs ($docker + '/FAKESTART=late') -StopShortcut -ExpectInLog @('Warning: n8n version 3\.6\.8 is running but has not responded for 4 minutes\.')

# When Docker cannot be used, the install stops and says why. "said:" is what Docker itself answered (the probe script
# passes it on), the other messages are what Setup worked out: nothing is left to guess.
# Setup installs a Docker Desktop that is missing (see "Required Components"), but not in a silent install: nobody would see its license agreement.
$isUnavailable = 'The install option "docker" is not available\. '
Test-Case -Name 'docker-missing' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=missing', '/FAKESILENT=user') -ExpectExit 1 -ExpectNotInLog @('Required Components') `
    -ExpectInLog @($isUnavailable + 'Docker Desktop is not installed\. Install and start Docker Desktop from docker\.com, then run Setup again\.')
Test-Case -Name 'docker-missing-server' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=missing', '/FAKESILENT=user', '/FAKESYSTEM=server=yes') -ExpectExit 1 -ExpectNotInLog @('from docker\.com') `
    -ExpectInLog @($isUnavailable + $isServer)
Test-Case -Name 'docker-installed-not-found' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=missing', '/FAKEDOCKERMSG=installed') -ExpectExit 1 `
    -ExpectInLog @('docker\.exe was not found\. Reinstall Docker Desktop, then run Setup again\.')
# A Docker Desktop that is not running is started (see "Required Components"). So these are for a docker.exe without Docker Desktop, and for
# a silent install: /FAKESILENT=user is one that nobody watches.
Test-Case -Name 'docker-stopped' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=stopped', '/FAKEDESKTOP=none') -ExpectExit 1 `
    -ExpectInLog @('Docker Desktop is not running\. Start Docker Desktop, then run Setup again\.')
Test-Case -Name 'docker-stopped-said' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=stopped', '/FAKEDESKTOP=none', '/FAKEDOCKERMSG="error during connect: the pipe docker_engine was not found"') -ExpectExit 1 `
    -ExpectInLog @('Docker Desktop is not running\. Start Docker Desktop, then run Setup again\. Error during connect: the pipe docker_engine was not found\.',
        '(?m)^\s+error during connect: the pipe docker_engine was not found\s*$')
Test-Case -Name 'docker-never-started' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=stopped', '/FAKEDESKTOP=new', '/FAKESILENT=user') -ExpectExit 1 -ExpectNotInLog @('Required Components') `
    -ExpectInLog @('The install option "docker" is not available\. Docker Desktop has not been started yet\. Start Docker Desktop and accept its license agreement, then run Setup again\.')
Test-Case -Name 'docker-stopped-no-answer' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=timeout', '/FAKESILENT=user', '/FAKEDOCKERMSG="No response within 15 seconds."') -ExpectExit 1 `
    -ExpectInLog @('Docker Desktop is not responding\. Wait until Docker Desktop is running, or restart it, then run Setup again\. No response within 15 seconds\.') -ExpectNotInLog @('Error: No response')
Test-Case -Name 'docker-check-failed' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=error', '/FAKEDOCKERMSG="The check returned no result (exit code 1)."') -ExpectExit 1 `
    -ExpectInLog @('The Docker status could not be determined\. Error: The check returned no result \(exit code 1\)\. Run Setup again\.')
Test-Case -Name 'docker-no-compose' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=nocompose', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('The install option "docker" is not available\. Docker Compose is not installed\.', 'Update Docker Desktop, then run Setup again')
Test-Case -Name 'docker-windows-containers' -InstallArgs @('/METHOD=docker', '/FAKEDOCKER=windows', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('Docker Desktop is using Windows containers\.', 'Switch to Linux containers')

# --- the uninstaller: what goes, and what stays ------------------------------
# Everything of an n8n in Docker goes one by one, by its name. Docker says what there is. In test mode it is what Docker
# Compose makes for an n8n of this installer, and /FAKEPARTS= is a file that says something else.
$oldParts = '(?s)docker rm -f -v flows".*docker rm -f -v flows-runners-1".*docker network rm flows_default".*docker rmi docker\.io/n8nio/n8n:2\.46\.6".*docker rmi ghcr\.io/n8n-io/runners:2\.46\.6"'
$folderFiles = @('compose.new.yml', 'n8n-task-runners.new.json', 'compose.override.yml', 'backups\n8n-2.46.6-2026-12-22_06-40\data.tar')
$yours = 'The following user files were not deleted:\s+[^\r\n]*\\local-files\s'
Test-Case -Name 'docker-uninstall-keep' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -PreCreate ($folderFiles + 'local-files\report.csv') -StopShortcut `
    -UninstallIn @($oldParts.Replace('(?s)', '(?s)docker stop -t 40 flows".*'), ($keptIn + 'Docker volume "flows_data"\s+[^\r\n]*\\\.env\s+[^\r\n]*\\compose\.override\.yml\s+' +
        '[^\r\n]*\\backups\s+' + $carryOn + '\s+' + $yours)) -UninstallNotIn @('docker volume rm') -Left @('.env', 'compose.override.yml', 'backups', 'local-files')
Test-Case -Name 'docker-uninstall-delete' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -PreCreate ($folderFiles + 'compose.yml') -StopShortcut `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @(($oldParts + '.*docker volume rm flows_data"'), '\\support\\docker-data\.ps1" -Container "flows" -Volume "flows_data"\r?\n') -UninstallNotIn @('docker stop', 'The last window: ')
Test-Case -Name 'docker-uninstall-delete-files-stay' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -PreCreate @('local-files\report.csv') -StopShortcut `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @('The last window: ' + $yours) -Left 'local-files'
# Up to version 0.3.1 it was one container without Docker Compose. It gets the time that n8n needs to close, too.
Test-Case -Name 'docker-uninstall-first' -InstallArgs $docker -StopShortcut -Record @{ method = 'docker'; port = '5678'; docker_name = 'flows'; docker_volume = 'flows_data'; docker_image = 'docker.n8n.io/n8nio/n8n:2.46.6' } `
    -UninstallIn @('(?s)docker stop -t 40 flows".*docker rm -f -v flows".*docker rmi docker\.n8n\.io/n8nio/n8n:2\.46\.6"', ($keptIn + 'Docker volume "flows_data"\s+' + $carryOn)) `
    -UninstallNotIn @('docker network rm', 'runners', 'docker volume rm')
# What the person added in compose.override.yml: the container goes, but nobody else can say whether its data is needed.
$unnamed = '0123456789abcdef' * 4
$addedParts = Join-Path $work 'added-parts.ini'
Set-Content -Path $addedParts -Encoding ascii -Value @('[parts]',
    "container=flows-db-1|db||postgres:17|flows_db,$unnamed,/host_mnt/c/db;flows-runners-1|runners||ghcr.io/n8n-io/runners:2.46.6|;flows|n8n||docker.io/n8nio/n8n:2.46.6|flows_data,flows_cache,/host_mnt/c/files",
    'network=flows_default;flows_back', 'volume=flows_db;flows_cache;flows_data')
$notOurs = 'The following Docker volumes were not created by Setup and were not deleted:\s+flows_db\s+flows_cache\s+' + $unnamed + '\s'
Test-Case -Name 'docker-uninstall-added-parts' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -UninstallArgs @('/DELETEDATA=1', "/FAKEPARTS=`"$addedParts`"") `
    -UninstallIn @('(?s)docker rm -f -v flows".*docker rm -f -v flows-runners-1".*docker stop flows-db-1".*docker rm -f flows-db-1".*docker network rm flows_default".*docker network rm flows_back".*docker volume rm flows_data"', $notOurs) `
    -UninstallNotIn @('docker rmi postgres', 'docker volume rm flows_(db|cache)', 'docker stop -t')
Test-Case -Name 'docker-uninstall-added-parts-keep' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -UninstallArgs "/FAKEPARTS=`"$addedParts`"" `
    -UninstallIn @('(?s)docker stop -t 40 flows".*docker rm -f -v flows".*docker stop flows-db-1"', $notOurs) -UninstallNotIn @('docker volume rm') -Left '.env'
# "Restore a backup" leaves the volume with the data from before. Setup created that one too, so it is named once, as data.
$beforeRestore = Join-Path $work 'before-restore-parts.ini'
Set-Content -Path $beforeRestore -Encoding ascii -Value @('[parts]', 'container=flows|n8n||docker.io/n8nio/n8n:2.46.6|flows_data', 'network=flows_default', 'volume=flows_data;flows_data_2;flows_data_3')
$twoRestores = $inDocker + @{ moved_volume = 'flows_data_2;flows_data_3' }
Test-Case -Name 'docker-uninstall-restored-keep' -InstallArgs $docker -Record $twoRestores -DotEnv (New-Settings -from $dotEnv) -StopShortcut -UninstallArgs "/FAKEPARTS=`"$beforeRestore`"" `
    -UninstallIn @($keptIn + 'Docker volume "flows_data"\s+Docker volume "flows_data_2"\s+Docker volume "flows_data_3"\s+[^\r\n]*\\\.env\s+' + $carryOn) `
    -UninstallNotIn @('docker volume rm', 'not created by Setup') -Left '.env'
Test-Case -Name 'docker-uninstall-restored-delete' -InstallArgs $docker -Record $twoRestores -DotEnv (New-Settings -from $dotEnv) -StopShortcut -UninstallArgs @('/DELETEDATA=1', "/FAKEPARTS=`"$beforeRestore`"") `
    -UninstallIn @('docker volume rm flows_data"', 'The last window: The following user files were not deleted:\s+Docker volume "flows_data_2"\s+Docker volume "flows_data_3"\s') `
    -UninstallNotIn @('docker volume rm flows_data_', 'not created by Setup')
# A container with the same Compose project name that belongs to another folder.
$otherFolder = Join-Path $work 'other-folder-parts.ini'
Set-Content -Path $otherFolder -Encoding ascii -Value @('[parts]', 'container=flows|n8n|D:\elsewhere|docker.io/n8nio/n8n:2.46.6|flows_data', 'network=flows_default')
Test-Case -Name 'docker-uninstall-other-folder' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -UninstallArgs "/FAKEPARTS=`"$otherFolder`"" `
    -UninstallIn @('The container flows was not removed because it belongs to the folder D:\\elsewhere\.') -UninstallNotIn @('docker stop', 'docker rm ') -Left '.env'

# The other install options: the settings file can hold the key that opens the saved passwords, so it stays with the data.
$forAccount = @{ 'set "N8N_USER_FOLDER=%N8N_HOME%"' = 'set "N8N_USER_FOLDER=%USERPROFILE%"'; 'set "PATH=%N8N_HOME%\node;%PATH%"' = ''; 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"' }
$deleteAll = @('.n8n\database.sqlite', 'backups\n8n-2.46.6-2026-12-22_06-40\data.tar')
$filesFolder = 'would remove [^\r\n]*\\\.n8n-files if it is empty'
Test-Case -Name 'folder-uninstall-keep' -InstallArgs $again -Record $inFolder -PreCreate ($n8nFiles + $deleteAll) -Settings (New-Settings) `
    -UninstallIn @(($keptIn + '[^\r\n]*\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+[^\r\n]*\\backups\s+' + $carryOn), $filesFolder) -Left @('.n8n', 'n8n-env.cmd', 'backups')
Test-Case -Name 'folder-uninstall-delete' -InstallArgs $again -Record $inFolder -PreCreate ($n8nFiles + $deleteAll) -Settings (New-Settings) -UninstallArgs '/DELETEDATA=1' `
    -UninstallIn $filesFolder -UninstallNotIn 'The last window: '
Test-Case -Name 'global-uninstall-delete' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -Record @{ method = 'global'; port = '5678' } -PreCreate $deleteAll[1] -Settings (New-Settings $forAccount) `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn $filesFolder -UninstallNotIn 'The last window: '
# The home folder can have the data of an n8n (on a PC) or not (in the emulator).
$dataAtHome = 'credentials and settings were kept:\s+[^\r\n]*\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn
$noneAtHome = 'settings were kept:\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn
$stillUses = '\s+The npm package n8n was not removed because the installation in [^\r\n]*\\other-install also uses it'
Invoke-WithOtherInstall @{ method = 'global' } {
    Test-Case -Name 'global-uninstall-shared-settings' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -Record @{ method = 'global'; port = '5678' } -Settings (New-Settings $forAccount) `
        -UninstallIn @('(?s)The last window: (?:' + $dataAtHome + $stillUses + ' and this data|' + $noneAtHome + $stillUses + ')\.') -UninstallNotIn $filesFolder
}

# The next install in that folder, with the same install option, goes on with those settings.
$goesOn = 'Using the existing settings in [^\r\n]*\\n8n-env\.cmd'
$keptPort = @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"' }
Test-Case -Name 'folder-kept-settings' -InstallArgs $again[0] -PreCreate '.n8n\database.sqlite' -Settings (New-Settings $keptPort) -ExpectFile $untouched `
    -ExpectInLog @('Method: folder\s+Port: 5691\s', 'Settings preserved\. n8n-env\.cmd was not changed') -Left @('.n8n', 'n8n-env.cmd')
Test-Case -Name 'folder-kept-settings-express' -InstallArgs @('/FAKEDOCKER=missing', '/FAKESILENT=user') -PreCreate '.n8n\database.sqlite' -Settings (New-Settings $keptPort) -ExpectFile $untouched `
    -ExpectInLog @($goesOn, 'Method: folder\s+Port: 5691\s') -Left @('.n8n', 'n8n-env.cmd')
# A first install that was cut short leaves a record without an install option. There is no n8n there yet, only those settings.
Test-Case -Name 'folder-kept-settings-cut-off' -InstallArgs $again[0] -Record @{ n8n_version = '2.46.6' } -PreCreate '.n8n\database.sqlite' -Settings (New-Settings $keptPort) -ExpectFile $untouched `
    -ExpectInLog @('Method: folder\s+Port: 5691\s', 'Settings preserved\. n8n-env\.cmd was not changed') -ExpectNotInLog 'The existing installation in this folder' -Left @('.n8n', 'n8n-env.cmd')
Test-Case -Name 'global-kept-settings' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -Settings (New-Settings $forAccount) -ExpectFile $untouched -ExpectInLog 'Method: global\s+Port: 5691\s'
# (For Linux inside Windows see below.) With another install option they get another name, and stay.
Test-Case -Name 'folder-settings-of-another' -InstallArgs '/METHOD=folder' -Settings (New-Settings $forAccount) `
    -ExpectInLog @('Method: folder\s+Port: 5678\s', $setAsideSettings, ($saysSetAside -f 'n8n-env\.cmd\.old'), ($settingsWith + 'set "N8N_PORT=5678"'))
Test-Case -Name 'docker-settings-of-another' -InstallArgs ($docker + '/FAKEANSWER=yes') -Record $inFolder -DotEnv (New-Settings -from $dotEnv) -StopShortcut `
    -ExpectInLog @('(?s)n8n-installer\.ini: change_env=\.env\.old\r?\n.*would rename [^\r\n]*\\\.env to [^\r\n]*\\\.env\.old\r?\n', 'The settings are now stored in \.env\. The previous settings were saved as \.env\.old\.') -Left '.env'
# The settings that an uninstall left there are not other files, under their new name neither.
$olderNames = @('n8n-env.cmd.old', '.env', '.env.old', 'compose.override.yaml', 'docker-compose.override.yml', 'compose.override.yml.old2')
Test-Case -Name 'folder-old-settings-stay' -InstallArgs '/METHOD=folder' -PreCreate $olderNames -ExpectNotInLog 'is not empty\. It contains other files' -UninstallArgs '/DELETEDATA=1' -Left $olderNames `
    -UninstallIn ($olderNames.ForEach({ "(?s)The last window: The following user files were not deleted:\r?\n.*\\$([regex]::Escape($_))\r?\n" }))

# --- when a program fails, the install stops with a message and an error code ---
Test-Case -Name 'failing-program' -InstallArgs @('/METHOD=folder') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(('(?s)FAILED: n8n could not be installed\..*' + $room)) -ExpectNotInLog @('The last page: ')

# --- when a download fails ---------------------------------------------------
# Setup repeats it twice, like npm, and then asks. /FAKEDOWNLOAD="<error>|<error>|" is what happens to one try after the other: the empty one
# and all that follow succeed. In a silent install, the answer to the question is Cancel.
$offline = 'Error sending data: (12007) The server name or address could not be resolved'
$offlineSaid = 'Error sending data: \(12007\) The server name or address could not be resolved\.'
$itRepeats = 'The download failed\. Retrying in {0} seconds\.\.\. ' + $offlineSaid
$itAsks = '\? The download failed: https://nodejs\.org/dist/latest-v24\.x/SHASUMS256\.txt\s+Check the internet connection, then click Try again\.\s+{0}\s+-> {1}\r?\n'
$itStops = 'FAILED: The download failed: https://nodejs\.org/dist/latest-v24\.x/SHASUMS256\.txt\s+Check the internet connection, then run Setup again\.\s+'
Test-Case -Name 'download-second-try' -InstallArgs @('/METHOD=folder', "/FAKEDOWNLOAD=`"$offline|`"") `
    -ExpectInLog @("(?s)$($itRepeats -f 10).*npm\.cmd`" install n8n@2 .*\nDone\.") -ExpectNotInLog @(($itRepeats -f 60), '\? The download failed')
Test-Case -Name 'download-try-again' -InstallArgs @('/METHOD=folder', "/FAKEDOWNLOAD=`"$offline|$offline|$offline|`"", '/FAKEBUTTONS="Try again"') `
    -ExpectInLog @("(?s)$($itRepeats -f 10).*$($itRepeats -f 60).*$($itAsks -f $offlineSaid, 'Try again').*npm\.cmd`" install n8n@2 .*\nDone\.")
Test-Case -Name 'download-silent' -InstallArgs @('/METHOD=folder', "/FAKEDOWNLOAD=`"$offline|$offline|$offline|`"") -ExpectExit 3 `
    -ExpectInLog @("(?s)$($itRepeats -f 10).*$($itRepeats -f 60).*$($itAsks -f $offlineSaid, 'Cancel').*$itStops$offlineSaid") -ExpectNotInLog @('npm\.cmd" install')
# The answer of a server counts, but for the ones that npm repeats too.
Test-Case -Name 'download-404' -InstallArgs @('/METHOD=folder', '/FAKEDOWNLOAD="Download failed: 404 Not Found"') -ExpectExit 3 `
    -ExpectInLog @("(?s)$($itAsks -f 'Error: 404 Not Found\.', 'Cancel').*${itStops}Error: 404 Not Found\.") -ExpectNotInLog @('Retrying in')
Test-Case -Name 'download-503' -InstallArgs @('/METHOD=folder', '/FAKEDOWNLOAD="Download failed: 503 Service Unavailable|"') `
    -ExpectInLog @('(?s)The download failed\. Retrying in 10 seconds\.\.\. Error: 503 Service Unavailable\..*\nDone\.')
# npm and Docker repeat a download themselves. When it did not work, the same question comes, before anything is rolled back.
$npmAsks = '\? n8n could not be installed{0}\. npm failed with exit code 1\.\s+Resolve the error, then click Try again\.\s+Error: \(dry run\) pretend error output\.\s+-> {1}\r?\n'
Test-Case -Name 'npm-try-again' -InstallArgs @('/METHOD=folder', '/FAKEBUTTONS="Try again"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)npm\.cmd`" install n8n@2 .*$($npmAsks -f '', 'Try again').*npm\.cmd`" install n8n@2 .*$($npmAsks -f '', 'Cancel').*FAILED: n8n could not be installed\. npm failed with exit code 1\.")

# --- Linux inside Windows (WSL2) ---------------------------------------------
# GitHub's computers have no Linux distribution to install into. Setup is told which distributions exist
# (/FAKEWSL=name|version|state;...) and what its look inside Linux would have found (/FAKEWSLUSER, /FAKEWSLNODE,
# /FAKEWSLNVM, /FAKEWSLPREFIX, /FAKEWSLN8N, /FAKEWSLOS and others; they are listed at the top of installer\code\wsl.iss).
# What it would hand to wsl.exe is checked in the log.
$fakeWsl = '/FAKEWSL=Ubuntu|2|Running;Debian|1|Stopped'
# What looks for the n8n of an install inside Linux: E is its command, and PATH= is what its start script gives it first.
# Then it says how many of them run (N8NRUNS), or stops them.
function Get-LinuxSearch([string]$distro, [string]$bin, [string]$then) {
    $bin = [regex]::Escape($bin)
    return "-d $distro --exec sh -c ""[^""]*E=$bin/n8n; [^""]*PATH=${bin}:[^""]*$then"
}
$looksInUbuntu = Get-LinuxSearch 'Ubuntu' '/usr/bin' 'echo N8NRUNS='
$stopsInUbuntu = Get-LinuxSearch 'Ubuntu' '/usr/bin' 'kill -9 '
$asksForIt = '\nset "N8N_FOUND="\r?\nif not defined N8N_WAS_STOPPED {0}\r?\n'
Test-Case -Name 'wsl' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', (Set-Answer 'wsl' @($ownNewest) -n8n $foundVersions)) -StopShortcut `
    -ExpectInLog @('Linux user: ken, home folder: /home/ken',
        'wsl\.exe -d Ubuntu -u root --exec sh -c "[^"]*npm install -g n8n@2 --allow-scripts=sqlite3',
        ($settingsWith + 'set "N8N_LISTEN=0\.0\.0\.0"'), $checkOn, $boxOn, $nodesOn, ($commandBox -f '-', ': Not available with WSL2\.'),
        $timeZone, '(?m)^if defined GENERIC_TIMEZONE set "N8N_EXTRA=export GENERIC_TIMEZONE=%GENERIC_TIMEZONE%; %N8N_EXTRA%"\r?$',
        'export N8N_VERSION_NOTIFICATIONS_INFO_URL=https://github\.com/kenneth-leander/n8n-windows-community-installer#update-n8n; [^"\r\n]*%N8N_EXTRA% exec n8n start',
        ($asksForIt -f 'for /f "tokens=2\*" %%A in \(''%N8N_SYSTEM%\\reg\.exe query "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Lxss" /s /v DistributionName 2\^>nul''\) do if /i "%%B"=="Ubuntu" set "N8N_FOUND=1"'),
        '\n    echo   n8n could not be started\. WSL2 is not installed\.\r?\n    echo   To install n8n again, run the installer\.\r?\n    echo   Error: "%N8N_SYSTEM%\\wsl\.exe" was not found\.\r?\n',
        ('(?s)--- stop-n8n\.cmd would contain:(?:(?!--- end of ).)*up to 40 seconds(?:(?!--- end of ).)*' + $stopsInUbuntu),
        ('(?m)^Linux distribution:\r?\n      Ubuntu\r?\n\r?\nSoftware to download and install in Ubuntu:\r?\n' +
            '      Node\.js v24, if required \(other Node\.js versions are not changed\)\r?\n' +
            '      n8n version 2\.50\.17 \(an existing n8n is replaced; workflows and settings are preserved\)\r?\n\r?\n'),
        'wsl -d Ubuntu --exec pkill -f "n8n start"', $zoneInReadme, $howToUpdate, $limits, $itsSettings, ($opensFiles -f '\\\\wsl\$\\Ubuntu\\home\\ken\\\.n8n-files'), ($readme + '"Stop n8n" also works\s+if the window is closed\.'),
        '\\\\wsl\$\\Ubuntu\\home\\ken\\\.n8n') `
    -ExpectNotInLog @('nodesource', 'sudo [a-z-]', 'Stopping n8n\.') `
    -UninstallIn @($looksInUbuntu,
        'wsl\.exe -d Ubuntu -u root --exec sh -c "[^"]*find /usr/lib/node_modules/n8n -mindepth 1 ! -path /usr/lib/node_modules/n8n/package\.json -print -delete',
        'for X in /usr/lib/node_modules/n8n/\* /usr/lib/node_modules/n8n/\.\[!\.\]\*; do \[ \$X = /usr/lib/node_modules/n8n/package\.json \] \|\| rm -rfv \$X; done',
        'wsl\.exe -d Ubuntu -u root --exec sh -c "[^"]*npm uninstall -g n8n') `
    -UninstallNotIn @('(?m)^> [^\r\n]*/home/ken/\.n8n(?!-files)')
Test-Case -Name 'wsl-own-port' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/PORT=5690', '/CHECKUPDATES=0') -StopShortcut `
    -ExpectInLog @('Method: wsl\s+Port: 5690',
        ($settingsWith + 'set "N8N_PORT=5690"'), $checkOff,
        'http://localhost:5690')
Test-Case -Name 'wsl-adds-node' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=none') -StopShortcut `
    -ExpectInLog @('Node\.js is not installed in Ubuntu',
        'wsl\.exe -d Ubuntu -u root --exec sh -c "[^"]*apt-get install -y -qq nodejs',
        'curl -fsSL https://deb\.nodesource\.com/setup_24\.x -o /tmp/n8n-nodesource\.sh',
        'Node\.js version 24\.24\.0')
Test-Case -Name 'wsl-old-node' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=22.11.0') -StopShortcut `
    -ExpectInLog @('Node\.js version 22\.11\.0 in Ubuntu is not supported\. Node\.js v24 is required\.', 'setup_24\.x')
Test-Case -Name 'wsl-fedora-adds-node' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=none', '/FAKEWSLOS=fedora') -StopShortcut `
    -ExpectInLog @('rpm\.nodesource\.com/setup_24\.x', 'dnf install -y -q nodejs [^&]*&& dnf upgrade -y -q nodejs"')
# Arch has a package for every line of Node.js. The one for 22, which this installer added up to version 0.3.1, has to make
# way for the one for 24. pacman does not do that without being asked (--ask 4), and it is only asked for that package.
Test-Case -Name 'wsl-arch-adds-node' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=none', '/FAKEWSLOS=arch') -StopShortcut `
    -ExpectInLog @('pacman -Sy --noconfirm \$\(pacman -Qq nodejs-lts-jod >/dev/null 2>&1 && echo --ask 4\) nodejs-lts-krypton npm ')
Test-Case -Name 'wsl-opensuse-adds-node' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=none', '/FAKEWSLOS=opensuse-leap') -StopShortcut `
    -ExpectInLog @('zypper --non-interactive install nodejs24 npm24 ') -ExpectNotInLog @('nodejs\.org/dist')
# --- a Node.js that only n8n uses ---
# Where the packages of Linux or nvm cannot bring Node.js v24, Setup unpacks the one from nodejs.org into a folder in /opt/n8n-installer. Windows
# downloads it. (/FAKEWSLMACHINE= is the processor and /FAKEWSLLIBC=musl the C library, which Alpine has by itself.)
$own = '/opt/n8n-installer/node-v24\.24\.0-linux-x64'
$getsOwn = "== Downloading Node\.js v24\.\.\.\r?\n.*would download https://nodejs\.org/dist/latest-v24\.x/SHASUMS256\.txt\r?\n.*would download https://nodejs\.org/dist/latest-v24\.x/node-v24\.24\.0-linux-x64{0}\.tar\.gz\r?\n"
$putsOwn = '== Installing Node\.js v24 in {0}\.\.\.\r?\n.*{1} -u root --exec sh -c "[^"]*mkdir [^"]*echo NODEDIR=[^"]*".*{1} -u root --exec tar -xzf - -C {2} --no-same-owner --strip-components 1 <"[^"\r\n]*\\node-v24\.24\.0-linux-x64[^"\r\n]*\.tar\.gz".*'
$checksOwn = '== Verifying Node\.js in {0}\.\.\.\r?\n.*{1} --exec sh -c "[^"]*{2}/bin/node --version".*Node\.js v24 is installed in /opt/n8n-installer in {0} and is used by n8n only\..*'
$npmInOwn = '{0} -u root --exec sh -c "[^"]*PATH={1}/bin:[^"]*npm_config_prefix={1}; [^"]*npm install -g n8n@2 .*'
$ownInUbuntu = ($putsOwn -f 'Ubuntu', '-d Ubuntu', $own) + ($checksOwn -f 'Ubuntu', '-d Ubuntu', $own) + ($npmInOwn -f '-d Ubuntu', $own)
Test-Case -Name 'wslnode-alpine' -InstallArgs @('/METHOD=wsl', '/FAKEWSL=Alpine|2|Running', '/FAKEWSLOS=alpine', '/FAKEWSLNODE=none') -StopShortcut `
    -ExpectInLog @(('(?s)' + ($getsOwn -f '-musl') + '.*' + ($putsOwn -f 'Alpine', '-d Alpine', "$own-musl") + '-d Alpine -u root --exec sh -c "[^"]*apk add --no-cache libstdc\+\+".*' +
            ($checksOwn -f 'Alpine', '-d Alpine', "$own-musl") + ($npmInOwn -f '-d Alpine', "$own-musl") + "n8n version [0-9.]+ was installed in Alpine \($own-musl/bin/n8n\)"),
        "--exec sh -c ""PATH=$own-musl/bin:[^""]*; export PATH; cd /home/ken; export N8N_USER_FOLDER=/home/ken;",
        '(?m)^      Node\.js v24, if required \(other Node\.js versions are not changed\)\r?$', "(?m)^   Node\.js              $own-musl\r?\n                        \(used by n8n only\)\r?$",
        "wsl -d Alpine -u root --exec rm -rf $own-musl\r?\n", 'n8n-installer\.ini: change_place=', $isDone) `
    -ExpectNotInLog @('nodesource', 'npm uninstall', 'ln -s') `
    -UninstallIn @(("(?s)find $own-musl -print -delete .*rmdir /opt/n8n-installer .*(?m)^The Linux distribution Alpine was not changed\.")) -UninstallNotIn @('npm uninstall', 'Node\.js and the Linux')
# The packages come first, in the Linux systems that have them. /FAKETOOLSAID= is what the failing program printed. (Some write in colour, and the
# codes for that are left out.)
$inRed = [char]27 + '[1;31mE: Unable to locate package nodejs' + [char]27 + '[0m'
Test-Case -Name 'wslnode-packages-fail' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=22.11.0', '/FAKEFAIL=setup_24', "/FAKETOOLSAID=`"$inRed`"") `
    -DryRunSwitch '/DRYRUN=fail' -StopShortcut `
    -ExpectInLog @(('(?s)setup_24\.x.*E: Unable to locate package nodejs\r?\n.*Node\.js v24 could not be installed with the DEB packages \(exit code 1\)\. Setup downloads it from nodejs\.org instead\.\r?\n.*' +
            ($getsOwn -f '') + '.*' + $ownInUbuntu), '(?m)^      Node\.js v24 \(for all users, replaces version 22\.11\.0\)\r?$')
Test-Case -Name 'wslnode-nvm-fails' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNVM', '/FAKEWSLNODE=22.11.0', '/FAKEFAIL="nvm install"') -DryRunSwitch '/DRYRUN=fail' -StopShortcut `
    -ExpectInLog @(('(?s)nvm install 24.*Node\.js v24 could not be installed with nvm \(exit code 1\)\. Setup downloads it from nodejs\.org instead\.\r?\n.*' + ($getsOwn -f '') + '.*' + $ownInUbuntu))
# (Setup leaves the version that nvm starts alone, so the next time Node.js v24 is there and Setup does not see it before it asks nvm.)
Test-Case -Name 'wsl-nvm-user' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNVM', '/FAKEWSLNODE=22.11.0') -StopShortcut `
    -ExpectInLog @('wsl\.exe -d Ubuntu --exec bash -c "[^"]*nvm install 24',
        'Installing Node\.js v24 in Ubuntu with nvm \(this may take several minutes\)\.\.\.',
        'nvm installs the latest version of Node\.js v24 for ken\. Other Node\.js versions are not changed\.',
        'n8n is installed for ken only',
        'wsl\.exe -d Ubuntu --exec sh -c "[^"]*npm install -g n8n@2 --allow-scripts=sqlite3') `
    -ExpectNotInLog @('-u root', 'npm uninstall -g n8n --no-fund') `
    -UninstallNotIn @('-u root')

# When nvm has a Node.js v24 already, it is used as it is, so Linux does not have to reach nodejs.org.
Test-Case -Name 'wsl-nvm-has-node' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNVM', '/FAKEWSLNODE=24.11.0') -StopShortcut `
    -ExpectInLog @('n8n is installed for ken only',
        'wsl\.exe -d Ubuntu --exec sh -c "[^"]*PATH=/home/ken/\.nvm/versions/node/v24\.11\.0/bin:[^"]*npm install -g n8n@2 --allow-scripts=sqlite3') `
    -ExpectNotInLog @('nvm install', 'https://nodejs\.org', '-u root') `
    -UninstallNotIn @('-u root')

# nvm gives every version of Node.js a folder of its own, so after a change of version the n8n that this install used until
# now would stay behind in the folder of the old one. It is removed when the new one works and the start script uses it,
# unless another install on this computer uses it too. With a system-wide Node.js the new n8n takes the place of the old one.
$nvm22 = '/home/ken/.nvm/versions/node/v22.11.0/bin'
$nvmRecord = @{ method = 'wsl'; wsl_distro = 'Ubuntu'; wsl_user = 'ken'; wsl_home = '/home/ken'; wsl_binpath = $nvm22; wsl_n8n = "$nvm22/n8n"; wsl_root = '0'; wsl_node = '22.11.0' }
$nvmUpdate = @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNVM', '/FAKEWSLNODE=22.11.0', "/FAKEWSLRUNS=$nvm22/n8n")
$stopsNvm22 = Get-LinuxSearch 'Ubuntu' $nvm22 'kill -9 '
Test-Case -Name 'wsl-nvm-update' -InstallArgs $nvmUpdate -Record $nvmRecord -StopShortcut `
    -ExpectInLog @(("(?s)$stopsNvm22.*nvm install 24.*" + 'PATH=/home/ken/\.nvm/versions/node/v24\.24\.0/bin:[^"]*npm install -g n8n@2 .*start-n8n\.cmd would contain.*' +
        '-d Ubuntu --exec sh -c "[^"]*PATH=/home/ken/\.nvm/versions/node/v22\.11\.0/bin:[^"]*npm uninstall -g n8n --no-fund')) `
    -ExpectNotInLog @('-u root')
# (The n8n that both use is stopped all the same, as they also share their workflows.)
Invoke-WithOtherInstall $nvmRecord {
    Test-Case -Name 'wsl-nvm-update-shared' -InstallArgs $nvmUpdate -Record $nvmRecord -StopShortcut `
        -ExpectInLog @("(?s)$stopsNvm22.*nvm install 24", '/home/ken/\.nvm/versions/node/v22\.11\.0/bin/n8n in Ubuntu was not removed because the installation in .*\\other-install also uses it') `
        -ExpectNotInLog @('npm uninstall -g n8n --no-fund')
}
Test-Case -Name 'wsl-update' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=22.11.0') -StopShortcut `
    -Record @{ method = 'wsl'; wsl_distro = 'Ubuntu'; wsl_user = 'ken'; wsl_home = '/home/ken'; wsl_binpath = '/usr/bin'; wsl_n8n = '/usr/bin/n8n'; wsl_root = '1'; wsl_node = '22.11.0' } `
    -ExpectInLog @('setup_24\.x', 'npm install -g n8n@2 ') -ExpectNotInLog @('npm uninstall -g n8n --no-fund')
Test-Case -Name 'wsl-own-npm-folder' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLPREFIX=/home/ken/.npm-global') -StopShortcut `
    -ExpectInLog @('PATH=/usr/bin:/home/ken/\.npm-global/bin:/usr/local/bin:/usr/bin:/bin:\$PATH', 'wsl\.exe -d Ubuntu --exec sh -c "[^"]*npm install -g n8n@2 --allow-scripts=sqlite3')
Test-Case -Name 'wsl-root-user' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLUSER=root') -StopShortcut `
    -ExpectInLog @('Linux user: root, home folder: /root', 'cd /root; export N8N_USER_FOLDER=/root') `
    -UninstallArgs @('/DELETEDATA=1') `
    -UninstallIn @('find /root/\.n8n -print -delete', 'rm -rfv /root/\.n8n \|')
Test-Case -Name 'wsl-wsl1' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Debian') -StopShortcut `
    -ExpectInLog @('(?m)^Warning: Debian uses WSL1, which is slow and unreliable with n8n\.\r?$',
        ($settingsWith + 'set "N8N_LISTEN=127\.0\.0\.1"'), 'Check N8N_LISTEN in n8n-env\.cmd\. Value of this installation:\s+set "N8N_LISTEN=127\.0\.0\.1"',
        'Check whether port \d+ is available:\r?\n\s+netstat -ano \| findstr :\d+\r?\n') `
    -ExpectNotInLog @('set "N8N_LISTEN=0\.0\.0\.0"')
Test-Case -Name 'wsl-delete-data' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu') -StopShortcut `
    -UninstallArgs @('/DELETEDATA=1') `
    -UninstallIn @('wsl\.exe -d Ubuntu --exec sh -c "[^"]*find /home/ken/\.n8n -print -delete', 'rm -rfv /home/ken/\.n8n \|')
Test-Case -Name 'wsl-existing-n8n' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLN8N=2.40.0') -ExpectExit 1 `
    -ExpectInLog @('n8n version 2\.40\.0 \(/usr/bin/n8n\) is already installed in Ubuntu')
Test-Case -Name 'wsl-unknown-distro' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Nope') -ExpectExit 1 `
    -ExpectInLog @('"Nope" is not installed in WSL2')
# Without a Linux distribution the install stops and says why: that WSL is not there at all, that it listed none (with
# what it said, when it said something), or that the check did not work.
# (Setup installs one, but not when WSL is too old for that and nobody is there to see the prompt for administrator rights.)
$oldWsl = @('/METHOD=wsl', '/FAKEWSL=', '/FAKESILENT=user', '/FAKESYSTEM="wsl=2.3.26"')
$noDistroYet = 'No Linux distribution is installed in WSL2\. Installing one requires WSL version 2\.4\.4 or later\. Run "wsl --update" as administrator, then run Setup again\.'
Test-Case -Name 'wsl-no-distro' -InstallArgs $oldWsl -ExpectExit 1 -ExpectInLog @('The install option "wsl" is not available\. ' + $noDistroYet)
Test-Case -Name 'wsl-said' -InstallArgs ($oldWsl + '/FAKEWSLMSG="none|The Windows Subsystem for Linux has no installed distributions."') -ExpectExit 1 `
    -ExpectInLog @($noDistroYet + ' The Windows Subsystem for Linux has no installed distributions\.')
Test-Case -Name 'wsl-exe-missing' -InstallArgs @('/METHOD=wsl', '/FAKEWSLEXE=missing', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('WSL2 is not installed\. Run "wsl --install -d Ubuntu" as administrator, restart Windows, then run Setup again\.', '(?m)^\s+missing\r?$')
# --- a Linux distribution that is missing ---
# Setup installs Ubuntu when there is none. /FAKEWSLINSTALL has a result for each try: the first download comes from the Microsoft Store, the second one from
# the web. Here it is there as WSL1 then, as if that was the default of this computer. The first start of Ubuntu would ask for a name and a password, so
# Setup creates the user, with the name that Ubuntu would suggest.
$newUser = '== Creating the Linux user\.\.\.\r?\n.*wsl\.exe -d {0} -u root --exec sh -c "exec </dev/null; cd /; [^"]* u={1}; [^"]*; echo user=\$u"\r?\n.*' +
    'The Linux user "{1}" was created without a password\.\r?\n.*wsl\.exe --terminate {0}\r?\n.*wsl\.exe -d {0} --exec sh -c "[^"]*id -un"\r?\n.*'
Test-Case -Name 'distro-none-installs-ubuntu' -StopShortcut `
    -InstallArgs @('/METHOD=wsl', '/FAKEWSL=', '/FAKEUSERNAME="Ken Doe"', '/FAKEWSLINSTALL="failed:The server could not be reached. Error code: Wsl/WININET_E_TIMEOUT|ok1"', '/FAKEWSLNODE=none') `
    -ExpectInLog @(('(?s)  Ubuntu \(WSL2\): Not installed\r?\n.*  Ubuntu \(WSL2\): Installing\r?\n.*== Installing Ubuntu in WSL2 \(this may take several minutes\)\.\.\.\r?\n.*' +
            '\\wsl\.exe --install Ubuntu --no-launch\r?\n.*\\wsl\.exe --install Ubuntu --no-launch --web-download\r?\n.*\\wsl\.exe --set-version Ubuntu 2\r?\n.*' + ($newUser -f 'Ubuntu', 'ken_doe') +
            '  Ubuntu \(WSL2\): Installed\r?\n.*Linux user: ken_doe, home folder: /home/ken_doe,.*npm install -g n8n@2 .*n8n version 2\.50\.18 was installed in Ubuntu'),
        ($readme + 'Set the password of ken_doe \(required for sudo\):\r?\n   wsl -d Ubuntu -u root passwd ken_doe\r?\n'))
Test-Case -Name 'distro-silent-not-offered' -InstallArgs @('/METHOD=wsl', '/FAKEWSL=', '/WSLDISTRO=Foo', '/FAKEWSLINSTALL=notfound', '/FAKESILENT=user') -ExpectExit 1 `
    -ExpectInLog @('Message: The Linux distribution "Foo" \(/WSLDISTRO\) is not available for download\.\r?\n')
Test-Case -Name 'wsl-failing-program' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @('FAILED: n8n could not be installed in Ubuntu\. npm failed with exit code 1\.') -ExpectNotInLog @('The existing n8n installation was not changed', 'is still installed', 'Rolled back')
Test-Case -Name 'wsl-try-again' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEBUTTONS="Try again"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)npm install -g n8n@2 .*$($npmAsks -f ' in Ubuntu', 'Try again').*npm install -g n8n@2 .*$($npmAsks -f ' in Ubuntu', 'Cancel').*FAILED: n8n could not be installed in Ubuntu\.")
# --- a Linux without a connection to the internet ---
# When a step that needs one fails, Setup asks Linux and Windows whether they have it. (/FAKEWSLNET= has the answers of Linux, and /FAKENET= the one of
# Windows.) A restart of WSL2 can bring it back, and the user decides about that. (/FAKEWSLSHUTDOWN= says how each shutdown ends.)
$tests = '== Testing the internet connection in Ubuntu\.\.\.\r?\n.*would ask: [^\r\n]*{0}.*'
$pings = $tests -f 'npm ping --fetch-retries=0 --fetch-timeout=15000 2>&1; echo NETCODE='
$asksRestart = 'Restarting WSL2 may resolve this\. All running Linux programs{0}\s+Error: [^\r\n]+\s+-> {1}\r?\n'
$restartsWsl = '\r?\n== Restarting WSL2\.\.\.\r?\n.*would run: [^\r\n]*wsl\.exe --shutdown\r?\n'
$npmHasFailed = 'n8n could not be installed in Ubuntu\. npm failed with exit code 1\.\s+'
$noNet = @('/METHOD=wsl', '/WSLDISTRO=Ubuntu', '/FAKEFAIL="install -g n8n@2"')
Test-Case -Name 'wslnet-npm-restart' -InstallArgs ($noNet + @('/FAKEWSL=Ubuntu|2|Running;docker|running', '/FAKEWSLNET="none|ok"', '/FAKEBUTTONS="Restart WSL2;Cancel"')) `
    -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)npm install -g n8n@2 .*$pings\? ${npmHasFailed}WSL2 has no internet connection\. $($asksRestart -f ' and Docker containers are stopped\.', 'Restart WSL2')$restartsWsl" +
        ".*npm install -g n8n@2 .*$pings$($npmAsks -f ' in Ubuntu', 'Cancel').*FAILED: ${npmHasFailed}Error: ")
Test-Case -Name 'wslnet-both-none' -InstallArgs ($noNet + @($fakeWsl, '/FAKEWSLNET=none', '/FAKENET=none', '/FAKEBUTTONS="Cancel"')) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)$pings\? ${npmHasFailed}Check the internet connection, then click Try again\.\s+Error: [^\r\n]+\s+-> Cancel\r?\n") -ExpectNotInLog @('--shutdown')
Test-Case -Name 'wslnet-silent' -InstallArgs ($noNet + @($fakeWsl, '/FAKEWSLNET=none', '/FAKESILENT=user')) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("FAILED: ${npmHasFailed}WSL2 has no internet connection\. Run ""wsl --shutdown"", then run Setup again\.\s+Error: ") -ExpectNotInLog @('would run: [^\r\n]*--shutdown')
# The packages: without npm another program asks. WSL2 does not shut down, and the user does not want to force it.
Test-Case -Name 'wslnet-force-no' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLNODE=none', '/FAKEFAIL=setup_24', '/FAKEWSLNET=none', '/FAKEWSLSHUTDOWN=stuck',
        '/FAKEBUTTONS="Restart WSL2;Cancel"', '/FAKEANSWER=no') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(("(?s)setup_24\.x.*$($tests -f 'curl -sS -o /dev/null --max-time 15 [^\r\n]*getent hosts nodejs\.org')\? Node\.js v24 could not be installed in Ubuntu\.\s+WSL2 has no internet connection\. " +
            ($asksRestart -f ' are closed\.', 'Restart WSL2') + "$restartsWsl\? WSL2 could not be shut down\.\s+A forced shutdown can cause data loss in running Linux programs\.\s+" +
            'Do you want to force the shutdown\?\s+-> 0\r?\n.*' + ($asksRestart -f ' are closed\.', 'Cancel') + '.*FAILED: Node\.js v24 could not be installed in Ubuntu\.\s+Error: ')) `
    -ExpectNotInLog @('--shutdown --force', 'instead\.')
Test-Case -Name 'wsl-update-fails' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEWSLN8N=2.40.0') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -Record @{ method = 'wsl'; wsl_distro = 'Ubuntu'; wsl_user = 'ken'; wsl_home = '/home/ken'; wsl_binpath = '/usr/bin'; wsl_n8n = '/usr/bin/n8n'; wsl_root = '1' } `
    -ExpectInLog @('(?s)FAILED: n8n could not be installed in Ubuntu\..*Rolled back to n8n version 2\.40\.0\. Settings and data are unchanged\.')
# --- what stays as it is when there is an n8n inside Linux -------------------
# Up to version 0.3.1 the settings for WSL2 were at the top of start-n8n.cmd, which every update writes again. They move to a
# settings file of their own the first time, with everything that a person has added there. New-OldStart gives the start script
# of 0.3.1 with these settings in it; the rest of it is a lot shorter here.
$oldPart = @(
    ''
    'rem The port n8n answers on. n8n also uses the next port up, for its task runner.'
    'set "N8N_PORT=5678"'
    ''
    'set "N8N_EXTRA="'
    'rem set "N8N_EXTRA=%N8N_EXTRA%export EXECUTIONS_DATA_PRUNE=true; "'
    'rem set "N8N_EXTRA=%N8N_EXTRA%export WEBHOOK_URL=https://n8n.example.com/; "'
    'set "N8N_LISTEN=0.0.0.0"'
    ''
)
function New-OldStart([string[]]$part) {
    return (@('@echo off', 'rem  Edit the settings below with Notepad, save, and start n8n again.', 'setlocal', 'chcp 65001 >nul 2>&1', 'title n8n (Linux: Ubuntu)') + $part +
        @('set /a N8N_BROKER_PORT=%N8N_PORT%+1', '"%SystemRoot%\System32\wsl.exe" -d Ubuntu --exec sh -c "export N8N_PORT=%N8N_PORT%; %N8N_EXTRA% exec n8n start"', 'set "N8N_RC=%errorlevel%"', '')) -join "`r`n"
}
$wslSettings = @(
    '@echo off'
    'rem  n8n settings for this install, inside the Linux distribution "Ubuntu".'
    'set "N8N_PORT=5691"'
    'set "N8N_LISTEN=0.0.0.0"'
    'set "GENERIC_TIMEZONE=Asia/Tokyo"'
    'set "N8N_CHECK_UPDATES=1"'
    'set "N8N_EXTRA="'
    'set "N8N_EXTRA=%N8N_EXTRA%export N8N_METRICS=true; "'
)
$inUbuntu = @{ method = 'wsl'; port = '5678'; lan = '0'; wsl_distro = 'Ubuntu'; wsl_user = 'ken'; wsl_home = '/home/ken'; wsl_binpath = '/usr/bin'; wsl_n8n = '/usr/bin/n8n'; wsl_root = '1' }
$inDebian = $inUbuntu.Clone(); $inDebian.wsl_distro = 'Debian'
# The distribution of this n8n is not the first one in the list, and no switch names it.
$againInLinux = @('/METHOD=wsl', '/FAKEWSL=Debian|1|Stopped;Ubuntu|2|Running')

$changedPart = @(
    ''
    'rem The port n8n answers on. n8n also uses the next port up, for its task runner.'
    'set "N8N_PORT=5691"'
    ''
    'set "MY_HOST=n8n.example.com"'
    'if exist "%USERPROFILE%\at-home.txt" ('
    '    set "MY_HOST=home.example.com"'
    ')'
    'set "N8N_EXTRA="'
    'rem set "N8N_EXTRA=%N8N_EXTRA%export EXECUTIONS_DATA_PRUNE=true; "'
    'set "N8N_EXTRA=%N8N_EXTRA%export WEBHOOK_URL=https://%MY_HOST%/; "'
    'SET N8N_EXTRA=%N8N_EXTRA%export N8N_METRICS=true;'
    'set "N8N_LISTEN=127.0.0.1"'
    ''
)
$movedPart = $settingsWith + '\r?\n' + (($changedPart | ForEach-Object { [regex]::Escape($_) }) -join '\r?\n')
# n8n in WSL2 had no time zone up to then, so its workflows ran by the time of New York. They go on like that until the person
# switches the time zone on.
$zoneIsOff = $settingsWith + '\nrem Disabled, because this installation used the n8n default \(America/New_York\) until now\. To enable it, remove "rem"\.\r?\nrem set "GENERIC_TIMEZONE=[A-Za-z_/-]+"\r?\n'
Test-Case -Name 'wsl-first-update' -InstallArgs $againInLinux -Record $inUbuntu -StopShortcut -StartScript (New-OldStart $changedPart) `
    -ExpectInLog @('Method: wsl\s+Port: 5691', '(?m)^Linux distribution: Ubuntu\r?$', $movedPart, $zoneIsOff, $checkOn,
        'The settings in start-n8n\.cmd were moved to n8n-env\.cmd\.', '(?s)--- README\.txt would contain:.*Listen address\s+127\.0\.0\.1, port 5691 .*http://localhost:5691') `
    -ExpectNotInLog @(($settingsWith + '\nset "GENERIC_TIMEZONE='), ($settingsWith + '\nset "N8N_EXTRA="(?:(?!--- end of ).)*\nset "N8N_EXTRA="'), ($settingsWith + 'N8N_BROKER_PORT'))
# A time zone that the person has set there counts. The settings file that is there belongs to the n8n that was in this folder before
# that one: its start script did not use it.
Test-Case -Name 'wsl-first-update-own-zone' -InstallArgs $againInLinux -Record $inUbuntu -StopShortcut -Settings (New-Settings) `
    -StartScript (New-OldStart ((New-Settings @{ 'rem set "N8N_EXTRA=%N8N_EXTRA%export WEBHOOK_URL=https://n8n.example.com/; "' = 'set "N8N_EXTRA=%N8N_EXTRA%export GENERIC_TIMEZONE=Asia/Tokyo; "'
        'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"' } @() $oldPart) -split "`r`n")) `
    -ExpectInLog @('Method: wsl\s+Port: 5691', ($settingsWith + '\nset "N8N_EXTRA=%N8N_EXTRA%export GENERIC_TIMEZONE=Asia/Tokyo; "\r?\n'), $checkOn) `
    -ExpectNotInLog @(($settingsWith + 'Disabled'), ($settingsWith + 'set "GENERIC_TIMEZONE='), ($settingsWith + 'set "WEBHOOK_URL='))
$over = 'The existing installation in this folder is updated\. Workflows and settings are preserved\.\r?\nIf n8n is running, it is stopped first\.\r?\n'
Test-Case -Name 'wsl-keep' -InstallArgs $againInLinux -Record $inUbuntu -StopShortcut -Settings (New-Settings -from $wslSettings) -ExpectFile $untouched `
    -ExpectInLog @($over, 'Method: wsl\s+Port: 5691', '(?m)^Linux distribution: Ubuntu\r?$', 'Settings preserved\. n8n-env\.cmd was not changed') -ExpectNotInLog @('in start-n8n\.cmd')
# (The settings stay with the data, and the next install inside Linux goes on with them.)
Test-Case -Name 'wsl-uninstall-keep' -InstallArgs $againInLinux -Record $inUbuntu -StopShortcut -Settings (New-Settings -from $wslSettings) `
    -UninstallIn @(($keptIn + '[^\r\n]*Ubuntu[^\r\n]*\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn), 'rmdir [^\r\n]*/\.n8n-files')
Test-Case -Name 'wsl-kept-settings' -InstallArgs ($againInLinux + '/WSLDISTRO=Ubuntu') -StopShortcut -Settings (New-Settings -from $wslSettings) -ExpectFile $untouched -ExpectInLog 'Method: wsl\s+Port: 5691\s'
Test-Case -Name 'wsl-change-lines' -InstallArgs ($againInLinux + @('/PORT=5700', '/CHECKUPDATES=0', '/TZ=Europe/Berlin')) -Record $inUbuntu -StopShortcut -Settings (New-Settings -from $wslSettings) `
    -ExpectInLog @('Method: wsl\s+Port: 5700') `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{ 'set "N8N_PORT=5691"' = 'set "N8N_PORT=5700"'; 'set "N8N_CHECK_UPDATES=1"' = 'set "N8N_CHECK_UPDATES=0"'
        'set "GENERIC_TIMEZONE=Asia/Tokyo"' = 'set "GENERIC_TIMEZONE=Europe/Berlin"' } @() $wslSettings) }
$insideIfs = @{ 'set "N8N_PORT=5691"' = 'if "%COMPUTERNAME%"=="LAPTOP" set "N8N_PORT=5691"'; 'set "N8N_LISTEN=0.0.0.0"' = 'if "%COMPUTERNAME%"=="LAPTOP" set "N8N_LISTEN=127.0.0.1"' }
Test-Case -Name 'wsl-keep-inside-ifs' -InstallArgs $againInLinux -Record $inUbuntu -StopShortcut -Settings (New-Settings $insideIfs @() $wslSettings) -ExpectFile $untouched `
    -ExpectInLog @('Method: wsl\s+Port: 5678', 'Warning: N8N_PORT was not found in [^\r\n]*\\n8n-env\.cmd\. Using 5678\.',
        'Warning: N8N_LISTEN was not found in [^\r\n]*\\n8n-env\.cmd\. Using 0\.0\.0\.0\.')
# WSL1 shares the network of Windows, where 0.0.0.0 would let other devices in. So that line changes with the distribution.
Test-Case -Name 'wsl-to-wsl1' -InstallArgs ($againInLinux + @('/WSLDISTRO=Debian', '/FAKEWSLRUNS=/usr/bin/n8n')) -Record $inUbuntu -StopShortcut -Settings (New-Settings -from $wslSettings) `
    -ExpectInLog @('(?m)^Linux distribution: Debian\r?$', 'Note: The previous installation in this folder used Ubuntu\.', "(?s)$stopsInUbuntu.*npm install -g n8n@2 ") `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{ 'set "N8N_LISTEN=0.0.0.0"' = 'set "N8N_LISTEN=127.0.0.1"' } @() $wslSettings) }
Test-Case -Name 'wsl-to-wsl2' -InstallArgs ($againInLinux + @('/WSLDISTRO=Ubuntu', '/TZ=Europe/Berlin')) -Record $inDebian -StopShortcut `
    -StartScript (New-OldStart ((New-Settings @{ 'set "N8N_LISTEN=0.0.0.0"' = 'set "N8N_LISTEN=127.0.0.1"' } @() $oldPart) -split "`r`n")) `
    -ExpectInLog @('(?m)^Linux distribution: Ubuntu\r?$', 'Note: The previous installation in this folder used Debian\.', ($settingsWith + 'set "N8N_LISTEN=0\.0\.0\.0"\r?\n'), ($settingsWith + '\nset "GENERIC_TIMEZONE=Europe/Berlin"\r?\n'))
# A test run does not ask Linux which n8n it has after the update, so the number on the last page is a stand-in.
Test-Case -Name 'update-wsl' -NoDir -StopShortcut -First ($againInLinux + '/WSLDISTRO=Ubuntu') -Settings (New-Settings -from $wslSettings) -ExpectFile $untouched `
    -InstallArgs (@('/FAKECHOICE=update', '/FAKEDOCKER=ready', '/FAKENODE=24.11.0', $againInLinux[1]) + (Set-Answer 'update-wsl' @($ownNewest, $update))) `
    -ExpectInLog @('(?m)^Existing settings: port 5691, .*, Linux distribution Ubuntu\r?$', 'Method: wsl\s+Port: 5691', '(?m)^Linux distribution: Ubuntu\r?$', 'npm install -g n8n@2 ', $updates,
        ('(?m)^The last page: Update Complete\r?\nn8n version [\d.]+ has been installed\. Workflows, credentials and settings were preserved\.\s+' + $asBefore))

Test-Case -Name 'older-wsl' -StopShortcut -First ($againInLinux + '/WSLDISTRO=Ubuntu') -ExpectExit 1 `
    -InstallArgs ($againInLinux + @('/FAKEWSLN8N=2.51.0', (Set-Answer 'older-wsl' @($ownNewest, $update)))) -ExpectInLog @($older + '0') -ExpectNotInLog @('Method: wsl')

# The same goes for a Linux distribution, but not for another one.
Invoke-WithInstalls @($linux) {
    Test-Case -Name 'older-wsl-elsewhere' -InstallArgs ($againInLinux + @('/WSLDISTRO=Ubuntu', $ahead)) -ExpectExit 1 -ExpectInLog @($older + '0') -ExpectNotInLog @('Method: wsl')
    Test-Case -Name 'older-wsl-another' -InstallArgs ($againInLinux + @('/WSLDISTRO=Debian', $ahead)) -StopShortcut -ExpectNotInLog @('An older version may not')
}

# n8n is stopped before anything inside Linux changes, Node.js included. /FAKEWSLRUNS=<its command> says that it runs. The
# window of Start n8n is closed, also when n8n has stopped before and the window only waits for a key.
$ubuntuRuns = @('/FAKEWSLRUNS=/usr/bin/n8n', "/FAKEPROCESSES=`"$window$others`"")
$windowCloses = '.*would end process 90 .*would end process 95 .*'
Test-Case -Name 'wsl-stop' -InstallArgs ($againInLinux + '/FAKEWSLNODE=22.11.0' + $ubuntuRuns) -Record $inUbuntu -StopShortcut `
    -ExpectInLog @("(?s)Stopping n8n\. Waiting up to 40 seconds for running workflows\.\.\..*$stopsInUbuntu.*\nn8n was stopped\.${windowCloses}setup_24\.x.*npm install -g n8n@2 ") `
    -ExpectNotInLog @('end process (?:200|300) ') `
    -UninstallArgs $ubuntuRuns -UninstallIn @("(?s)$stopsInUbuntu.*npm uninstall -g n8n$windowCloses") -UninstallNotIn @('end process (?:200|300) ', 'exec sleep')
Test-Case -Name 'wsl-stop-nothing-runs' -InstallArgs ($againInLinux + $ubuntuRuns[1]) -Record $inUbuntu -StopShortcut `
    -ExpectInLog @("(?s)$looksInUbuntu${windowCloses}npm install -g n8n@2 ") -ExpectNotInLog @('== Stopping n8n\.', '(?m)^n8n was stopped\.')
# An n8n that this installer did not install is replaced after a yes, so it is stopped too.
Test-Case -Name 'wsl-stop-found-n8n' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/FAKEWSLN8N=2.40.0', '/FAKEANSWER=yes', '/FAKEWSLRUNS=/usr/bin/n8n') -StopShortcut `
    -ExpectInLog @("(?s)Stopping n8n\..*$stopsInUbuntu.*npm install -g n8n@2 ")
# /DRYRUN=fail with /FAKEFAIL=<text> lets only the programs fail that have this text in their command line. An n8n that could not
# be stopped is neither replaced nor removed.
$stopFails = @('/FAKEFAIL="kill -9"', '/FAKETOOLSAID="Catastrophic failure"')
$cannotStop = 'n8n in Ubuntu could not be stopped\.\s+Press Ctrl\+C in the n8n window to stop n8n, then '
Test-Case -Name 'wsl-stop-fails' -InstallArgs ($againInLinux + $ubuntuRuns + $stopFails) -DryRunSwitch '/DRYRUN=fail' -Record $inUbuntu -ExpectExit 3 `
    -ExpectInLog @(('FAILED: ' + $cannotStop + 'run Setup again\.\s+Error: Catastrophic failure\.')) -ExpectNotInLog @('(?m)^n8n was stopped', 'npm install')
Test-Case -Name 'wsl-uninstall-stop-fails' -InstallArgs $againInLinux -Record $inUbuntu -StopShortcut `
    -BlockedArgs ($ubuntuRuns + $stopFails + '/DRYRUN=fail') -BlockedIn @(('Warning: Could not be removed: n8n in Ubuntu\s+' + $cannotStop + 'uninstall n8n again\.\s+Error: Catastrophic failure\.')) `
    -BlockedNotIn @('(?m)^n8n was stopped', 'npm uninstall')
# What cannot work is said before n8n is stopped.
Test-Case -Name 'wsl-stop-not-for-nothing' -InstallArgs ($againInLinux + @('/FAKEWSLNODE=none', '/FAKEWSLOS=void', '/FAKEWSLMACHINE=riscv64', '/FAKEWSLRUNS=/usr/bin/n8n')) -Record $inUbuntu -ExpectExit 3 `
    -ExpectInLog @('FAILED: Node\.js v24 is not available for this processor \(riscv64\)\.\s+Select a different install option\.') -ExpectNotInLog @('Stopping n8n\.', 'would download')
# Linux does not answer the first question. n8n runs, so it is stopped properly before the restart, and it starts again when Setup gives up.
Test-Case -Name 'wslnet-commands-fail' -InstallArgs ($againInLinux + $ubuntuRuns + @('/FAKEWSLUSER=none', '/FAKEBUTTONS="Restart WSL2;Cancel"')) -Record $inUbuntu -PreCreate @('start-n8n.cmd') -ExpectExit 3 `
    -ExpectInLog @(("(?s)\? Commands could not be run in Ubuntu\.\s+Restarting WSL2 may resolve this\. All running Linux programs are closed\.\s+-> Restart WSL2\r?\n.*$stopsInUbuntu.*$restartsWsl" +
            '.*\? Commands could not be run in Ubuntu\.\s+Resolve the error, then click Try again\.\s+-> Cancel\r?\n.*FAILED: Commands could not be run in Ubuntu\..*== Restarting n8n\.\.\.'),
        'The last message: [^\r\n]*failed\r?\nCommands could not be run in Ubuntu\.\s+n8n was restarted\.')

# --- the backup --------------------------------------------------------------
# n8n's data is copied before anything is changed. /FAKEDATASIZE= says how many MB there are. Without it Setup counts the files in
# the folder, and there are none in Docker and in Linux. /FAKEBACKUP= is why the copy fails, and /FAKESETTINGS= has the settings
# that an n8n in Docker or in Linux has.
$goesTo = 'Backup:\r?\n +[^\r\n]*\\backups\r?\n\r?\n'
$notInIt = 'Not included in the backup:\r?\n'
function Get-Backup([string]$version, [string]$copy, [string]$amount = '480 of 480 MB') {
    return "== Creating a backup\.\.\.\r?\n[^\r\n]*\\backups\\n8n-$version\d{4}-\d\d-\d\d_\d\d-\d\d\\data\.tar\r?\n" +
        ".*\(dry run\) would run: $copy >`"[^`"]*\\data\.tar`"\r?\n  $amount\r?\n\r?\n== Verifying the backup\.\.\.\r?\n  1 file\r?\n"
}
function Get-BackupAtTheEnd([string]$before, [string]$version, [string]$made = '\d{4}-\d\d-\d\d_\d\d-\d\d') {
    return "(?s)\r?\nThe last page: .*Backup created before the ${before}: [^\r\n]*\\backups\\n8n-$version$made\r?\nIt includes credentials and the encryption key\. Do not share it\."
}
$backsUp = @{ Record = $inFolder; PreCreate = $n8nFiles; N8nThere = '2.46.6'; AfterUninstall = $onlyDataLeft }
$windowsTar = '"%SystemRoot%\\System32\\tar\.exe" -cHf - \.n8n'
# The state comes first, then what happens next, and what Windows or Linux said comes last.
$noBackup = 'The backup could not be created\.\s+No changes were made\.'
$asksWithout = "(?m)^\? $noBackup Do you want to continue without a backup\?\s+Error: "
$whyNot = 'Windows could not copy the data\.'
$copyFails = '/FAKEBACKUP="Windows could not copy the data"'

Test-Case -Name 'backup-folder' -InstallArgs $again @backsUp `
    -ExpectInLog @("(?s)$summary.*Workflows and settings are preserved\.$($closed.TrimEnd('$'))\s+$($goesTo)Data location:\r?\n +[^\r\n]*\\backup-folder\\\.n8n\r?\n",
        "(?s)npm\.cmd`" install n8n@2 .*would stop an n8n that runs from.*$(Get-Backup '2\.46\.6-' $windowsTar '1 of 1 MB').*== Replacing the n8n files\.\.\.", (Get-BackupAtTheEnd 'installation' '2\.46\.6-'))
Test-Case -Name 'backup-folder-nothing-there' -InstallArgs $again -ExpectNotInLog @($goesTo, '== Creating a backup', 'Backup created before')
$before = @{ NoDir = $true; First = @('/METHOD=folder', '/PORT=5690'); Record = $inFolder; PreCreate = $n8nFiles; N8nThere = '2.46.6'; AfterUninstall = $onlyDataLeft }
Test-Case -Name 'backup-update' @before -InstallArgs ($updating + (Set-Answer 'backup-update' @($ownNewest, $update))) `
    -ExpectInLog @(($updates.TrimEnd('$') + '\s+' + $goesTo + 'Install option:'), (Get-BackupAtTheEnd 'update' '2\.46\.6-'))
Test-Case -Name 'backup-repair' @before -InstallArgs ($updating + (Set-Answer 'backup-repair' @($ownNewest, @{ have = '2.46.6'; state = 'newest'; newest = '2.46.6' }))) `
    -ExpectInLog @((Get-BackupAtTheEnd 'repair' '2\.46\.6-'))

# It fails. Without a yes nothing is changed, and an n8n that ran is started again.
Test-Case -Name 'backup-fails' -InstallArgs ($again + $copyFails) -Record $inFolder -PreCreate $n8nFiles -N8nThere '2.46.6' -ExpectExit 3 `
    -ExpectInLog @("$asksWithout$whyNot\s+-> 0", "(?s)FAILED: $noBackup\s+Error: $whyNot\r?\n.*would delete [^\r\n]*\\n8n-update\r?\n") -ExpectNotInLog @('would rename', '== Restarting n8n')
$itRuns = "/FAKEPROCESSES=`"$window" + "100|90|node.exe|'{app}\node\node.exe' '{app}\node_modules\n8n\bin\n8n' start;$others`""
Test-Case -Name 'backup-fails-n8n-ran' -InstallArgs ($again + $copyFails + $itRuns) -Record $inFolder -PreCreate ($n8nFiles + 'start-n8n.cmd') -N8nThere '2.46.6' -ExpectExit 3 `
    -ExpectInLog @("(?s)would send Ctrl\+C to process 100 .*== Restarting n8n\.\.\..*FAILED: $noBackup n8n was restarted\.\s+Error: $whyNot") -ExpectNotInLog @('would rename')
Test-Case -Name 'backup-fails-yes' -InstallArgs ($again + $copyFails + '/FAKEANSWER=yes') @backsUp `
    -ExpectInLog @("(?s)npm\.cmd`" install n8n@2 .*$($asksWithout.Replace('(?m)^', ''))$whyNot\s+-> 1.*== Replacing the n8n files\.\.\.") -ExpectNotInLog @('Backup created before', '== Verifying the backup')
Test-Case -Name 'backup-off' -InstallArgs ($again + '/BACKUP=0' + $copyFails) @backsUp `
    -ExpectInLog @("(?s)$summary.*Backup:\r?\n +None \(/BACKUP=0\)\r?\n", '(?m)^Backup skipped\.\r?$') -ExpectNotInLog @($goesTo, '== Creating a backup', 'Backup created before')
Test-Case -Name 'backup-no-room' -InstallArgs ($again + '/FAKEDATASIZE=99000000') -Record $inFolder -ExpectExit 1 `
    -ExpectInLog @('\? Setup requires about 99004000 MB of free disk space, but only \d+ MB are available on this drive\.\s+Do you want to continue anyway\?\s+-> 0')

# n8n's data is not where the settings say.
Test-Case -Name 'backup-no-database' -InstallArgs $again -Record $inFolder -PreCreate @('.n8n\config') -ExpectExit 1 `
    -ExpectInLog @("${asksWithout}The n8n database database\.sqlite was not found in [^\r\n]*\\backup-no-database\\\.n8n\.\s+-> 0")

# What is not in it.
Test-Case -Name 'backup-outside' -InstallArgs $again @backsUp -Settings (New-Settings -added @('set "N8N_STORAGE_PATH=D:\storage"', 'set "N8N_CUSTOM_EXTENSIONS=D:\nodes;%N8N_HOME%\.n8n\mine"')) `
    -ExpectInLog @(($goesTo + $notInIt + ' +D:\\nodes\r?\n +D:\\storage\r?\n\r?\n'))
$ownDatabase = New-Settings -added @('set "DB_TYPE=postgresdb"')
$asksFirst = '\? The PostgreSQL database is not included in the backup\.\s+Back up the database separately before you continue\.\s+Do you want to continue\?\s+-> '
Test-Case -Name 'backup-postgres' -InstallArgs $again -Record $inFolder -PreCreate $n8nFiles -Settings $ownDatabase -ExpectExit 1 -ExpectInLog @($asksFirst + '0')
Test-Case -Name 'backup-postgres-yes' -InstallArgs ($again + '/FAKEANSWER=yes') @backsUp -Settings $ownDatabase `
    -ExpectInLog @(($asksFirst + '1'), ($goesTo + $notInIt + ' +PostgreSQL database\r?\n'), "(?s)$(Get-Backup '2\.46\.6-' $windowsTar '1 of 1 MB')")
Test-Case -Name 'backup-postgres-off' -InstallArgs ($again + '/BACKUP=0') @backsUp -Settings $ownDatabase -ExpectNotInLog @($asksFirst)
$inFile = New-Settings -added @('set "DB_TYPE_FILE=D:\type.txt"')
$cannotFind = 'The database type is set in a separate file \(DB_TYPE_FILE\) and could not be determined'
Test-Case -Name 'backup-not-possible' -InstallArgs $again -Record $inFolder -PreCreate $n8nFiles -Settings $inFile -ExpectExit 1 `
    -ExpectInLog @("$asksWithout$cannotFind\.\s+-> 0")
Test-Case -Name 'backup-not-possible-yes' -InstallArgs ($again + '/FAKEANSWER=yes') @backsUp -Settings $inFile `
    -ExpectInLog @("(?s)$summary.*Backup:\r?\n +Not available\. $cannotFind\.\r?\n", '(?m)^Backup skipped\.\r?$') -ExpectNotInLog @($goesTo, '== Creating a backup')

# For the user account the data is in the home folder. An n8n that somebody installed with npm is stopped and backed up too.
$account = @('/METHOD=global', '/FAKENODE=24.11.0', '/FAKEDATASIZE=480')
Test-Case -Name 'backup-global' -InstallArgs $account -ExpectInLog @($goesTo, "(?s)$(Get-Backup '' $windowsTar).*npm install -g n8n@2 ", (Get-BackupAtTheEnd 'installation' '')) -ExpectNotInLog @('would stop an n8n')
$npmFolder = Join-Path $work 'npm'                                            # npm takes its folder for all programs from npm_config_prefix
New-Item -ItemType Directory -Path "$npmFolder\node_modules\n8n" -Force | Out-Null
Set-Content -Path "$npmFolder\node_modules\n8n\package.json" -Value '{ "name": "n8n", "version": "2.46.6" }' -Encoding ascii
Invoke-WithEnv 'npm_config_prefix' $npmFolder {
    Test-Case -Name 'backup-global-by-hand' -InstallArgs $account `
        -ExpectInLog @(('n8n version 2\.46\.6 is already installed for this user account and is updated\. Workflows and settings are preserved\.' + $closed.TrimEnd('$') + '\s+' + $goesTo),
            "(?s)would stop an n8n that runs from.*$(Get-Backup '2\.46\.6-' $windowsTar).*npm install -g n8n@2 ", (Get-BackupAtTheEnd 'installation' '2\.46\.6-'))
}
# A first install that fails deletes its folder again, and the backup in it stays.
Test-Case -Name 'backup-then-fails' -InstallArgs $account -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @('(?s)FAILED: n8n could not be installed\..*Backup: [^\r\n]*\\backup-then-fails\\backups\\n8n-\d{4}-\d\d-\d\d_\d\d-\d\d\r?\n')

# In Linux: n8n has stopped, and Node.js is not changed yet.
$linuxData = @('/FAKEDATASIZE=480', '/FAKESETTINGS=N8N_USER_FOLDER=/data|N8N_STORAGE_PATH=/srv/storage')
Test-Case -Name 'backup-wsl' -InstallArgs ($againInLinux + @('/FAKEWSLNODE=22.11.0', '/FAKEWSLN8N=2.46.6') + $ubuntuRuns + $linuxData) -Record $inUbuntu -StopShortcut `
    -ExpectInLog @(($goesTo + $notInIt + ' +/srv/storage\r?\n'), 'Data location:\r?\n[^\r\n]*\(Ubuntu: /data/\.n8n\)',
        "(?s)\nn8n was stopped\..*$(Get-Backup '2\.46\.6-' '"%SystemRoot%\\System32\\wsl\.exe" -d Ubuntu --exec sh -c "cd ''/data'' && exec tar -cf - \.n8n"').*setup_24\.x")
Test-Case -Name 'backup-wsl-fails' -InstallArgs ($againInLinux + $ubuntuRuns + $linuxData + $copyFails) -Record $inUbuntu -PreCreate @('start-n8n.cmd') -ExpectExit 3 `
    -ExpectInLog @("(?s)== Restarting n8n\.\.\..*FAILED: $noBackup n8n was restarted\.\s+Error: $whyNot") -ExpectNotInLog @('npm install')
# The n8n of nvm is not on the PATH, so Setup takes its version from the record. The record says nothing about an n8n in another Linux.
$knows246 = $inUbuntu + @{ n8n_version = '2.46.6' }
Test-Case -Name 'backup-wsl-nvm' -InstallArgs ($againInLinux + @('/FAKEWSLNVM', '/FAKEDATASIZE=480')) -Record $knows246 -StopShortcut `
    -ExpectInLog @((Get-BackupAtTheEnd 'installation' '2\.46\.6-'))
Test-Case -Name 'backup-wsl-another' -InstallArgs ($againInLinux + @('/WSLDISTRO=Debian', '/FAKEDATASIZE=480')) -Record $knows246 -StopShortcut `
    -ExpectInLog @((Get-BackupAtTheEnd 'installation' ''))
# Some Linux systems come without tar, like openSUSE Leap (/FAKEWSLNOTAR). It is added before n8n is stopped.
$noTar = $againInLinux + @('/FAKEWSLNOTAR', '/FAKEDATASIZE=480') + $ubuntuRuns
$addsTar = '== Installing tar in Ubuntu \(required for the backup\)\.\.\.\r?\n'
$noTarThere = 'tar could not be installed in Ubuntu \(exit code 1\): Unable to find a match: tar\.'
Test-Case -Name 'backup-wsl-no-tar' -InstallArgs ($noTar + '/FAKEWSLOS=opensuse-leap') -Record $inUbuntu -StopShortcut `
    -ExpectInLog @("(?s)$addsTar.*zypper --non-interactive install tar;.*\nn8n was stopped\..*== Creating a backup")
Test-Case -Name 'backup-wsl-no-tar-fails' -InstallArgs ($noTar + @('/FAKEWSLOS=fedora', '/FAKEFAIL="install -y -q tar"', '/FAKETOOLSAID="Error: Unable to find a match: tar"')) `
    -DryRunSwitch '/DRYRUN=fail' -Record $inUbuntu -ExpectExit 3 `
    -ExpectInLog @("$asksWithout$noTarThere\s+-> 0", "FAILED: $noBackup Install tar in Ubuntu manually, then run Setup again\.\s+Error: $noTarThere") `
    -ExpectNotInLog @('Stopping n8n\.', '== Creating a backup')
Test-Case -Name 'backup-wsl-no-tar-yes' -InstallArgs ($noTar + @('/FAKEWSLOS=void', '/FAKEANSWER=yes', '/FAKEFAIL=NO_PACKAGE_TOOL', '/FAKETOOLSAID=NO_PACKAGE_TOOL')) `
    -DryRunSwitch '/DRYRUN=fail' -Record $inUbuntu -StopShortcut `
    -ExpectInLog @("(?s)$addsTar.*$($asksWithout.Replace('(?m)^', ''))tar is not installed, and Setup cannot install it on this Linux distribution \(ID: void\)\.\s+-> 1.*n8n was stopped\.") `
    -ExpectNotInLog @('== Creating a backup', 'Backup created before')
Test-Case -Name 'backup-wsl-no-tar-no-data' -InstallArgs ($againInLinux + @('/FAKEWSLNOTAR', '/FAKEWSLOS=fedora')) -Record $inUbuntu -StopShortcut `
    -ExpectNotInLog @('Installing tar', '== Creating a backup')

# In Docker: the new version is there already, so n8n stands still only for as long as the copy takes.
$dockerData = $docker + '/FAKEDATASIZE=480'
$copiesFrom = 'docker cp "{0}:/home/node/\.n8n" -'
$has246 = Get-InFolder '2.46.6'
Test-Case -Name 'backup-docker' -InstallArgs $dockerData @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @(($goesTo + 'Data location:\r?\n +Docker volume "flows_data"'), (Get-BackupAtTheEnd 'installation' '2\.46\.6-'),
        "(?s)docker-pull\.ps1.*Stopping n8n\. Waiting up to 40 seconds for running workflows\.\.\..*docker compose stop.*n8n was stopped\..*$(Get-Backup '2\.46\.6-' ($copiesFrom -f 'flows')).*would write [^\r\n]*\\compose\.yml.*docker compose up -d")
Test-Case -Name 'backup-docker-fails' -InstallArgs ($dockerData + $copyFails) @has246 -ExpectExit 3 `
    -ExpectInLog @("(?s)docker compose stop.*== Restarting n8n.*docker compose start.*FAILED: $noBackup n8n was restarted\.\s+Error: $whyNot") -ExpectNotInLog @('would write', 'docker compose up -d')
$from031 = @{ method = 'docker'; installer_version = '0.3.1'; port = '5678'; lan = '0'; docker_name = 'flows'; docker_volume = 'flows_data'; n8n_version = '2.46.6' }
Test-Case -Name 'backup-docker-031' -InstallArgs $dockerData -Record $from031 -StopShortcut `
    -ExpectInLog @("(?s)docker stop -t 40 flows.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f 'flows')).*docker compose up -d")
Test-Case -Name 'backup-docker-take-over' -InstallArgs ($dockerData + @('/DOCKERNAME=mine', '/FAKEANSWER=yes', '/FAKEDATA=2.46.6')) -Names @{ 'container mine' = @{ state = 'n8n'; image = 'n8nio/n8n:2.46.6'; next = 'mine-2' } } -StopShortcut `
    -ExpectInLog @("(?s)docker stop -t 40 mine.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f 'mine')).*docker compose up -d")
# The volume of an n8n that is gone. A container that never runs hands out its files. Docker says how much it is.
$oldVolume = @{ 'volume n8n_data' = @{ state = 'data'; next = 'n8n_data_2'; size = '503316480' } }
Test-Case -Name 'backup-docker-old-data' -InstallArgs ($docker + '/FAKEDATA=2.46.6') -Names $oldVolume -StopShortcut `
    -ExpectInLog @($goesTo, '\(dry run\) would run: docker create --network none [^\r\n]*-v "n8n_data:/home/node/\.n8n" docker\.io/n8nio/n8n:2\.50\.18\r?\n',
        "(?s)docker-pull\.ps1.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f '[^"]+')).*docker compose up -d") `
    -ExpectNotInLog @('(?m)^> .*docker compose stop', '(?m)^> .*docker stop')
Test-Case -Name 'backup-docker-2-to-3-off' -InstallArgs ($docker + @('/DOCKERVERSION=3', '/BACKUP=0')) @has2 -ExpectExit 1 `
    -ExpectInLog @('that must be changed\.\s+The data is not backed up\. The upgrade cannot be undone\.\s+Do you want to continue\?\s+-> 0') -ExpectNotInLog @('Backup:')

# --- where the data is --------------------------------------------------------
# People can move n8n's data, with N8N_USER_FOLDER or with the settings for its database and its files. The Read me names every
# place of it, and so does the last window of the uninstaller. A folder that somebody chose is never deleted.
$onlyYours = '(?s)The last window: The following user files were not deleted:\s+'
$maybeMore = 'n8n may have stored data in other locations\. Error: '
# (They are in the table at the top of the Read me, and once more where it says what to back up.)
function Get-ReadmePlaces([string[]]$places) {
    return $readme + '\n   Data location         ' + ($places -join '\r?\n {25}') + '\r?\n   Installed on (?:(?!--- end of ).)* are stored in:\r?\n\r?\n   ' +
        ($places -join '\r?\n   ') + '\r?\n\r?\nThe encryption key is created when n8n starts for the first time '
}
# A folder next to the install folder. What was in the install folder before is still there.
$movedAway = New-Settings @{ 'set "N8N_USER_FOLDER=%N8N_HOME%"' = 'set "N8N_USER_FOLDER=%N8N_HOME%-data"' }
function Test-Moved([string]$dir, [string[]]$names) {
    if ($names) { Test-Left $dir $names } else { Check (-not (Test-Path $dir)) 'the install folder is gone' }
    Check (Test-Path "$dir-data\.n8n\database.sqlite") 'the data in the chosen folder is still there'
}
Test-Case -Name 'data-folder-usual' -InstallArgs $again @backsUp -ExpectInLog @(Get-ReadmePlaces '[^\r\n]*\\data-folder-usual\\\.n8n')
# Nobody has started this one yet, so there is nothing to keep but its settings.
Test-Case -Name 'data-folder-none' -InstallArgs $again -Record $inFolder -Settings (New-Settings) -Left 'n8n-env.cmd' `
    -UninstallIn @('(?s)The last window: Settings were kept:\s+[^\r\n]*\\data-folder-none\\n8n-env\.cmd\s+' + $carryOn)
Test-Case -Name 'data-folder-keep' -InstallArgs $again -Record $inFolder -PreCreate ($n8nFiles + '..\data-folder-keep-data\.n8n\database.sqlite') -Settings $movedAway `
    -ExpectInLog @(Get-ReadmePlaces '[^\r\n]*\\data-folder-keep-data\\\.n8n') `
    -UninstallIn @($keptIn + '[^\r\n]*\\data-folder-keep-data\\\.n8n\s+[^\r\n]*\\data-folder-keep\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn) `
    -AfterUninstall { param($dir) Test-Moved $dir @('.n8n', 'n8n-env.cmd') }
Test-Case -Name 'data-folder-delete' -InstallArgs $again -Record $inFolder -PreCreate ($n8nFiles + '..\data-folder-delete-data\.n8n\database.sqlite') -Settings $movedAway `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @($onlyYours + '[^\r\n]*\\data-folder-delete-data\\\.n8n\s') -AfterUninstall { param($dir) Test-Moved $dir }
# One inside the install folder is chosen too, and it is named once.
Test-Case -Name 'data-folder-inside' -InstallArgs $again -Record $inFolder -PreCreate ($n8nFiles + 'data\.n8n\database.sqlite') -Settings $movedAway.Replace('%N8N_HOME%-data', '%N8N_HOME%\data') `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @($onlyYours + '[^\r\n]*\\data-folder-inside\\data\\\.n8n\r?\n(?![^\r\n]*\\data\r?\n)') -Left 'data'
# But not this one: n8n makes a second .n8n in the first, and with that it is deleted.
Test-Case -Name 'data-folder-twice' -InstallArgs $again -Record $inFolder -PreCreate ($n8nFiles + '.n8n\.n8n\database.sqlite') -Settings $movedAway.Replace('%N8N_HOME%-data', '%N8N_HOME%\.n8n') `
    -UninstallArgs '/DELETEDATA=1' -UninstallNotIn 'The last window: '

# The settings file says it, also when the record of the install is gone.
Test-Case -Name 'data-folder-no-record' -InstallArgs $again[0] -Record @{ port = '5678' } -PreCreate @('.n8n\database.sqlite', '..\data-folder-no-record-data\.n8n\database.sqlite') -Settings $movedAway `
    -UninstallIn @($keptIn + '[^\r\n]*\\data-folder-no-record-data\\\.n8n\s+[^\r\n]*\\data-folder-no-record\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn) `
    -AfterUninstall { param($dir) Test-Moved $dir @('.n8n', 'n8n-env.cmd') }

# What n8n has outside that folder. The uninstaller names only what there is, and what is on a drive that is not connected.
$elsewhere = New-Settings -added @('set "DB_TYPE=postgresdb"', 'set "N8N_STORAGE_PATH=%N8N_HOME%-data\storage"', 'set "N8N_CUSTOM_EXTENSIONS=%N8N_HOME%-data\nodes;Q:\nodes"')
$otherPlaces = 'Q:\\nodes \(drive Q: is not connected\)\s+[^\r\n]*-data\\storage\s+PostgreSQL database\s'
$goOn = $again + '/FAKEANSWER=yes'
Test-Case -Name 'data-other-places' -InstallArgs $goOn -Record $inFolder -PreCreate ($n8nFiles + '..\data-other-places-data\storage\1.bin') -Settings $elsewhere `
    -ExpectInLog @(Get-ReadmePlaces @('[^\r\n]*\\data-other-places\\\.n8n', '[^\r\n]*-data\\nodes', 'Q:\\nodes', '[^\r\n]*-data\\storage', 'PostgreSQL database')) `
    -UninstallIn @($keptIn + '[^\r\n]*\\data-other-places\\\.n8n\s+' + $otherPlaces + '\s*[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn) -AfterUninstall $onlyDataLeft
Test-Case -Name 'data-other-places-delete' -InstallArgs $goOn -Record $inFolder -PreCreate ($n8nFiles + '..\data-other-places-delete-data\storage\1.bin') -Settings $elsewhere `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @($onlyYours + $otherPlaces)
$ownFile = New-Settings -added 'set "DB_SQLITE_DATABASE=%N8N_HOME%-data\flows.db"'
Test-Case -Name 'data-own-file' -InstallArgs $goOn -Record $inFolder -PreCreate ($n8nFiles + '..\data-own-file-data\flows.db') -Settings $ownFile `
    -ExpectInLog @(Get-ReadmePlaces @('[^\r\n]*\\data-own-file\\\.n8n', '[^\r\n]*-data\\flows\.db')) `
    -UninstallIn @($keptIn + '[^\r\n]*\\data-own-file\\\.n8n\s+[^\r\n]*-data\\flows\.db\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn) -AfterUninstall $onlyDataLeft
Test-Case -Name 'data-type-in-file' -InstallArgs $goOn -Record $inFolder -PreCreate $n8nFiles -Settings $inFile `
    -ExpectInLog @(Get-ReadmePlaces @('[^\r\n]*\\data-type-in-file\\\.n8n', 'Database configured in DB_TYPE_FILE')) `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @($onlyYours + 'Database configured in DB_TYPE_FILE\s')
# n8n reads the file .env in the folder that it starts in too, as UTF-8. The uninstaller only names this folder when it has found it.
$ownPictures = "..\data-dot-env-b$([char]0xF8)lge"
Test-Case -Name 'data-dot-env' -InstallArgs $goOn -Record $inFolder -PreCreate ($n8nFiles + "$ownPictures\1.bin") -Settings (New-Settings) -DotEnv "N8N_STORAGE_PATH=$ownPictures`r`n" `
    -ExpectInLog @(Get-ReadmePlaces @('[^\r\n]*\\data-dot-env\\\.n8n', '[^\r\n]*\\data-dot-env-b[^\r\n]lge')) `
    -UninstallIn @($keptIn + '[^\r\n]*\\data-dot-env\\\.n8n\s+[^\r\n]*\\data-dot-env-b[^\r\n]lge\s+[^\r\n]*\\n8n-env\.cmd\s') -AfterUninstall { param($dir) Test-Left $dir @('.env', '.n8n', 'n8n-env.cmd') }
# Windows cannot run this settings file, so nobody knows where the data is.
$cannotRun = 'The settings file could not be read: [^\r\n]*\\n8n-env\.cmd\.'
Test-Case -Name 'data-folder-unknown' -InstallArgs $goOn -Record $inFolder -PreCreate $n8nFiles -Settings ("exit`r`n" + (New-Settings)) `
    -ExpectInLog @(Get-ReadmePlaces '[^\r\n]*\\data-folder-unknown\\\.n8n') `
    -UninstallIn @($keptIn + '[^\r\n]*\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn + '\s+' + $maybeMore + $cannotRun) -AfterUninstall $onlyDataLeft

# The n8n of a user account has its data in the home folder. Another n8n can have it there too, so that folder is only deleted
# when the settings say that it is the one of this n8n.
$onAccount = @{ InstallArgs = @('/METHOD=global', '/FAKENODE=24.11.0', '/FAKEANSWER=yes'); Record = @{ method = 'global'; port = '5678' } }
$accountMoved = (New-Settings $forAccount).Replace('N8N_USER_FOLDER=%USERPROFILE%', 'N8N_USER_FOLDER=%N8N_HOME%-data')
$onlyProgram = '\(dry run\) would delete [^\r\n]*\\node_modules\\n8n *\r?\n'
Test-Case -Name 'data-global-keep' @onAccount -PreCreate '..\data-global-keep-data\.n8n\database.sqlite' -Settings $accountMoved `
    -ExpectInLog @(Get-ReadmePlaces '[^\r\n]*\\data-global-keep-data\\\.n8n') `
    -UninstallIn @($onlyProgram, ($keptIn + '[^\r\n]*\\data-global-keep-data\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn))
Test-Case -Name 'data-global-delete' @onAccount -PreCreate '..\data-global-delete-data\.n8n\database.sqlite' -Settings $accountMoved `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @($onlyProgram, ($onlyYours + '[^\r\n]*\\data-global-delete-data\\\.n8n\s')) -AfterUninstall { param($dir) Test-Moved $dir }
Test-Case -Name 'data-global-unknown' @onAccount -Settings ("exit`r`n" + (New-Settings $forAccount)) `
    -BlockedArgs '/DELETEDATA=1' -BlockedIn @($onlyProgram, ('Warning: Could not be removed: [^\r\n]*\\\.n8n\r?\nNot deleted because the data location could not be determined\. Error: ' + $cannotRun)) `
    -UninstallIn @("(?s)The last window: (?:$dataAtHome|$noneAtHome)\s+$maybeMore$cannotRun")
# Somebody can have set that folder in Windows, with the variable N8N_USER_FOLDER. The n8n that they installed with npm uses it, so a new install goes on
# with it. The uninstaller leaves it alone.
Invoke-WithEnv 'N8N_USER_FOLDER' "$work\data-global-variable-data" {
    Test-Case -Name 'data-global-variable' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -PreCreate '..\data-global-variable-data\.n8n\database.sqlite' `
        -ExpectInLog @('(?m)^set "N8N_USER_FOLDER=[^\r\n]*\\data-global-variable-data"\r?$', (Get-ReadmePlaces '[^\r\n]*\\data-global-variable-data\\\.n8n')) `
        -UninstallArgs '/DELETEDATA=1' -UninstallNotIn '[^\r\n]*would delete [^\r\n]*-data\\\.n8n'
}
# Two installs share the program, but not always the data.
Invoke-WithOtherInstall @{ method = 'global' } {
    Test-Case -Name 'data-global-other-data' @onAccount -PreCreate '..\data-global-other-data-data\.n8n\database.sqlite' -Settings $accountMoved `
        -UninstallIn @('(?m)^The npm package n8n was not removed because the installation in [^\r\n]*\\other-install also uses it\.\r?\nThe last window: ', ($keptIn + '[^\r\n]*-data\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn +
            $stillUses + '\.')) `
        -UninstallNotIn @('npm uninstall', 'and this data')
    Set-Content -Path (Join-Path $work 'other-install\n8n-env.cmd') -Value $accountMoved.Replace('%N8N_HOME%-data', '%N8N_HOME%\..\data-global-same-data-data') -Encoding ascii
    Test-Case -Name 'data-global-same-data' @onAccount -PreCreate '..\data-global-same-data-data\.n8n\database.sqlite' -Settings $accountMoved `
        -UninstallIn @('(?m)^The npm package n8n and the data were not removed because the installation in [^\r\n]*\\other-install also uses them\.\r?\nThe last window: ', ($keptIn + '[^\r\n]*-data\\\.n8n\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn +
            $stillUses + ' and this data\.')) `
        -UninstallNotIn 'npm uninstall'
}

# In Linux it is the same. The Read me has the folder in its commands too.
$linuxUsual = '\\\\wsl\$\\Ubuntu\\home\\ken\\\.n8n \(Ubuntu: /home/ken/\.n8n\)'
$linuxMoved = '\\\\wsl\$\\Ubuntu\\data\\\.n8n \(Ubuntu: /data/\.n8n\)'
$linuxFiles = '\\\\wsl\$\\Ubuntu\\srv\\storage \(Ubuntu: /srv/storage\)'
$toData = '/FAKESETTINGS=N8N_USER_FOLDER=/data|N8N_STORAGE_PATH=/srv/storage'
$dataInLinux = @{ Record = $inUbuntu; Settings = (New-Settings -from $wslSettings); StopShortcut = $true }
$stopScript = '(?s)--- stop-n8n\.cmd would contain:(?:(?!--- end of ).)*n8n was stopped\.'
$deletesData = '(?:find|rm -rfv) [^\r\n ]*/\.n8n(?!-files)'
Test-Case -Name 'data-linux-usual' -InstallArgs $againInLinux @dataInLinux `
    -ExpectInLog @((Get-ReadmePlaces $linuxUsual), ($readme + 'N8N_USER_FOLDER is set to /home/ken\. '), ($stopScript + '\r?\n +echo   Workflows and credentials are stored in Ubuntu \^\(/home/ken/\.n8n\^\)\.\r?\n'))
Test-Case -Name 'data-linux-keep' -InstallArgs ($againInLinux + $toData) @dataInLinux -UninstallArgs $toData `
    -ExpectInLog @((Get-ReadmePlaces @($linuxMoved, $linuxFiles)), ($readme + 'are stored in this folder in Ubuntu:\r?\n\r?\n   /data/\.n8n\r?\n'), ($readme + '\n   \\\\wsl\$\\Ubuntu\\data\\\.n8n\r?\n'),
        ($readme + 'N8N_USER_FOLDER is set to /data\. '), ($readme + '--exec cat "/data/\.n8n/config"\r?\n'), ($readme + 'robocopy "\\\\wsl\$\\Ubuntu\\data\\\.n8n" '),
        ($readme + "; export N8N_USER_FOLDER='/data'; "), ($readme + "\n   export N8N_USER_FOLDER='/data'\r?\n"), ($readme + 'Workflows, credentials and settings remain in /data/\.n8n until '),
        ($readme + '--exec ls -la "/data/\.n8n"\r?\n'), ($stopScript + '\r?\n +echo   Workflows and credentials are stored in Ubuntu \^\(/data/\.n8n\^\)\.\r?\n')) `
    -ExpectNotInLog @($readme + '/home/ken') `
    -UninstallIn @($keptIn + $linuxMoved + '\s+' + $linuxFiles + '\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn) -UninstallNotIn @($deletesData)
Test-Case -Name 'data-linux-delete' -InstallArgs ($againInLinux + $toData) @dataInLinux -UninstallArgs @($toData, '/DELETEDATA=1') `
    -UninstallIn @($onlyYours + $linuxMoved + '\s+' + $linuxUsual + '\s+' + $linuxFiles + '\s') -UninstallNotIn @($deletesData)
Test-Case -Name 'data-linux-blank' -InstallArgs ($againInLinux + '/FAKESETTINGS="N8N_USER_FOLDER=/data/my n8n"') @dataInLinux `
    -ExpectInLog @(($readme + '--exec cat "/data/my n8n/\.n8n/config"\r?\n'), ($readme + "\n   export N8N_USER_FOLDER='/data/my n8n'\r?\n"), ($stopScript + '\r?\n +echo   Workflows and credentials are stored in Ubuntu \^\(/data/my n8n/\.n8n\^\)\.\r?\n'))
Test-Case -Name 'data-linux-unknown' -InstallArgs $againInLinux @dataInLinux -BlockedArgs @('/DELETEDATA=1', '/FAKEPROBLEM="No response within 60 seconds"') `
    -BlockedIn @('Warning: Could not be removed: ' + $linuxUsual + '\r?\nNot deleted because the data location could not be determined\. Error: No response within 60 seconds\.') -BlockedNotIn @($deletesData) `
    -UninstallArgs '/FAKEPROBLEM="No response within 60 seconds"' -UninstallIn @($keptIn + $linuxUsual + '\s+[^\r\n]*\\n8n-env\.cmd\s+' + $carryOn + '\s+' + $maybeMore + 'No response within 60 seconds\.')

# In Docker it is a volume, or a folder of this computer that somebody put in its place. /FAKEMOUNT= is what Docker says about
# them: volume or bind (a folder), the name in the container, and which one it is. Without any of them the data is only inside
# the container, and goes when that is removed.
$dataInCompose = @{ Record = $inDocker; DotEnv = (New-Settings -from $dotEnv); StopShortcut = $true }
$ownVolume = 'Docker volume "flows_data"'
$unusual = '(?s)--- stop-n8n\.cmd would contain:(?:(?!--- end of ).)*n8n was stopped\.\r?\n'
Test-Case -Name 'data-docker-usual' -InstallArgs $docker @dataInCompose -AfterUninstall $onlyDotEnv -KeepInFolder 'support\docker-data.ps1' `
    -ExpectInLog @((Get-ReadmePlaces $ownVolume), ($readme + '\n   Data location   ' + $ownVolume + '\r?\n'), ($stopScript + ' Workflows and credentials are stored in the ' + $ownVolume + '\.\r?\n')) `
    -UninstallIn @('\\support\\docker-data\.ps1" -Container "flows" -Volume "flows_data"\r?\n')
$atData = "/FAKEMOUNT=`"bind|/home/node/.n8n|$(Join-Path $work 'data-docker-folder-data')`""
Test-Case -Name 'data-docker-folder' -InstallArgs ($docker + $atData) @dataInCompose -PreCreate '..\data-docker-folder-data\database.sqlite' -UninstallArgs $atData `
    -ExpectInLog @((Get-ReadmePlaces '[^\r\n]*\\data-docker-folder-data'), ($readme + '\n   Data location   [^\r\n]*\\data-docker-folder-data\r?\n'), $unusual) `
    -ExpectNotInLog @('docker cp [^\r\n]*"%USERPROFILE%') `
    -UninstallIn @('docker rm -f -v flows"', ($keptIn + '[^\r\n]*\\data-docker-folder-data\s+' + $ownVolume + '\s+[^\r\n]*\\\.env\s+' + $carryOn)) -UninstallNotIn 'docker volume rm' -Left '.env'
$onDrive = '/FAKEMOUNT="bind|/home/node/.n8n|Q:\n8n data"'
Test-Case -Name 'data-docker-folder-delete' -InstallArgs ($docker + $onDrive) @dataInCompose -UninstallArgs @($onDrive, '/DELETEDATA=1') `
    -UninstallIn @('docker volume rm flows_data"', ($onlyYours + 'Q:\\n8n data \(drive Q: is not connected\)\s'))
$ofPerson = '/FAKEMOUNT="volume|/home/node/.n8n|mine"'
Test-Case -Name 'data-docker-volume' -InstallArgs ($docker + $ofPerson) @dataInCompose -UninstallArgs $ofPerson `
    -UninstallIn @($keptIn + 'Docker volume "mine"\s+' + $ownVolume + '\s+[^\r\n]*\\\.env\s+' + $carryOn) -UninstallNotIn 'docker volume rm' -Left '.env'
Test-Case -Name 'data-docker-volume-delete' -InstallArgs ($docker + $ofPerson) @dataInCompose -UninstallArgs @($ofPerson, '/DELETEDATA=1') `
    -UninstallIn @('docker volume rm flows_data"', 'The last window: The following Docker volumes were not created by Setup and were not deleted:\s+mine\s') -UninstallNotIn 'docker volume rm mine'
# A volume without a name goes with its container, unless Docker is told not to.
$noName = "/FAKEMOUNT=`"volume|/home/node/.n8n|$unnamed`""
Test-Case -Name 'data-docker-unnamed' -InstallArgs ($docker + $noName) @dataInCompose -UninstallArgs $noName `
    -UninstallIn @('docker rm -f flows"', ($keptIn + 'Docker volume "' + $unnamed + '"\s')) -UninstallNotIn 'docker rm -f -v flows"' -Left '.env'
Test-Case -Name 'data-docker-unnamed-delete' -InstallArgs ($docker + $noName) @dataInCompose -UninstallArgs @($noName, '/DELETEDATA=1') -UninstallIn 'docker rm -f -v flows"' -UninstallNotIn 'The last window: '
$notMounted = '/FAKEMOUNT='
Test-Case -Name 'data-docker-inside' -InstallArgs $docker @dataInCompose -UninstallArgs $notMounted `
    -UninstallIn @('(?s)docker stop -t 40 flows".*The container flows was not removed because it contains n8n data\..*docker rm -f -v flows-runners-1"', ($keptIn + 'Docker container "flows"\s+' + $ownVolume + '\s')) `
    -UninstallNotIn @('docker rm -f (?:-v )?flows"', 'docker volume rm') -Left '.env'
Test-Case -Name 'data-docker-inside-delete' -InstallArgs $docker @dataInCompose -UninstallArgs @($notMounted, '/DELETEDATA=1') -UninstallIn 'docker rm -f -v flows"' -UninstallNotIn 'The last window: '
# That goes for a database file in another place too, and for the folder with the files of the workflows.
$onlyDatabase = '/FAKESETTINGS=DB_SQLITE_DATABASE=/files/flows.db'
Test-Case -Name 'data-docker-inside-file' -InstallArgs $docker @dataInCompose -UninstallArgs $onlyDatabase `
    -UninstallIn @($keptIn + $ownVolume + '\s+Docker container "flows"\s') -UninstallNotIn @('docker rm -f (?:-v )?flows"') -Left '.env'
$bigFiles = @('/FAKEMOUNT="volume|/home/node/.n8n|flows_data;bind|/big|Q:\big files"', '/FAKESETTINGS=N8N_STORAGE_PATH=/big/storage')
Test-Case -Name 'data-docker-files' -InstallArgs ($docker + $bigFiles) @dataInCompose -UninstallArgs $bigFiles -ExpectInLog @(Get-ReadmePlaces @($ownVolume, 'Q:\\big files\\storage')) `
    -UninstallIn @('docker rm -f -v flows"', ($keptIn + $ownVolume + '\s+Q:\\big files\\storage \(drive Q: is not connected\)\s')) -Left '.env'
# When Docker does not say where it is, it can be inside the container. So with "keep" nothing is removed.
$notSaid = '/FAKEPROBLEM="No response within 60 seconds"'
Test-Case -Name 'data-docker-unknown' -InstallArgs $docker @dataInCompose -BlockedArgs $notSaid -BlockedIn @('(?s)Warning: Could not be removed: Docker container flows\r?\n.*\nThe data location could not be determined\. The data may be stored inside the container and would be deleted with it\.\r?\nError: No response within 60 seconds\.') `
    -BlockedNotIn @('docker (?:stop|rm|rmi|network rm|volume rm) ') -Left '.env'
Test-Case -Name 'data-docker-unknown-delete' -InstallArgs $docker @dataInCompose -UninstallArgs @($notSaid, '/DELETEDATA=1') `
    -UninstallIn @('docker rm -f -v flows"', 'docker volume rm flows_data"', ('The last window: ' + $maybeMore + 'No response within 60 seconds\.'))

# --- another install option for a folder that has an n8n ----------------------
# A silent install gets no answer, so it stops there. Each install option keeps its data in another place, and the question
# names the one of the n8n that is there.
$isFolder = 'Method: folder\s'
Test-Case -Name 'option-docker-to-folder' -InstallArgs @('/METHOD=folder') -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -ExpectExit 1 `
    -ExpectInLog @($asksOption -f 'Docker', 'Docker volume "flows_data"', 0) -ExpectNotInLog @($isFolder)
Test-Case -Name 'option-folder-to-global' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -Record $inFolder -PreCreate $n8nFiles -ExpectExit 1 `
    -ExpectInLog @($asksOption -f 'npm folder install', '[^\r\n]*\\option-folder-to-global\\\.n8n', 0) -ExpectNotInLog @('Method: global\s')
Test-Case -Name 'option-linux-to-folder' -InstallArgs @('/METHOD=folder') -Record $inUbuntu -ExpectExit 1 `
    -ExpectInLog @($asksOption -f 'WSL2', $linuxUsual, 0) -ExpectNotInLog @($isFolder)
# When somebody has moved the data, it names the place where it is now.
Test-Case -Name 'option-moved-data' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0') -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings -added 'set "N8N_USER_FOLDER=D:\my n8n"') -ExpectExit 1 `
    -ExpectInLog @($asksOption -f 'npm folder install', 'D:\\my n8n\\\.n8n', 0)
Test-Case -Name 'option-moved-data-in-linux' -InstallArgs @('/METHOD=folder', $fakeWsl, '/WSLDISTRO=Debian', '/FAKESETTINGS=N8N_USER_FOLDER=/data') -Record $inUbuntu -ExpectExit 1 `
    -ExpectInLog @($asksOption -f 'WSL2', $linuxMoved, 0)
Test-Case -Name 'option-own-database' -InstallArgs @('/METHOD=folder', '/FAKESETTINGS=DB_TYPE=postgresdb') -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -ExpectExit 1 `
    -ExpectInLog @($asksOption -f 'Docker', 'Docker volume "flows_data", PostgreSQL database', 0)
# The new place can have data too, for example of an n8n that was in this folder before.
Test-Case -Name 'option-with-data' -InstallArgs @('/METHOD=folder', '/FAKEANSWER=yes') -Record @{ method = 'global'; port = '5678'; lan = '0' } -PreCreate @('.n8n\database.sqlite') `
    -ExpectInLog @('\? This folder already contains n8n \(install option: npm global install\)\.\s+Its data is not transferred to the new installation, which uses the existing data in the folder [^\r\n]*\\option-with-data\\\.n8n\.\s+The current data is not changed: [^\r\n]*\\\.n8n\s+Do you want to continue\?\s+-> 1') `
    -ExpectNotInLog @('starts without data') -AfterUninstall $onlyDataLeft
# What a Linux distribution has is known when it has been chosen, so there the summary says it.
Test-Case -Name 'option-with-data-in-linux' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKEDATASIZE=480', '/FAKEANSWER=yes') -Record @{ method = 'global'; port = '5678'; lan = '0' } -StopShortcut `
    -ExpectInLog @('(?s)\nThe summary:(?:(?!\nShortcuts: ).)*' + ($hasOption -f 'npm global install') +
        'Its data is not transferred to the new installation, which uses the existing data in the folder /home/ken/\.n8n in Ubuntu\.\s+The current data is not changed: [^\r\n]*\\\.n8n\s')

# --- community nodes that n8n has not checked ---------------------------------
# n8n v2 lets people install them by itself, and n8n v3 does not. The box goes along with the version until somebody has chosen,
# and an n8n that is there keeps what it has.
$nodes = '/UNVERIFIEDNODES='
$nodesFalse = 'N8N_UNVERIFIED_PACKAGES_ENABLED=false'
$cmdFalse = 'set "' + $nodesFalse + '"'
Test-Case -Name 'nodes-docker-on' -InstallArgs ($docker + "${nodes}1") -StopShortcut -ExpectInLog (@($boxOn) + (Get-EnvLines @('N8N_VERSION=3.6.8', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true')))
Test-Case -Name 'nodes-docker-2-off' -InstallArgs ($docker + @('/DOCKERVERSION=2', "${nodes}0")) -StopShortcut -ExpectInLog (@($boxOff) + (Get-EnvLines @('N8N_VERSION=2.50.18', $nodesFalse)))
# What a word stands for is known after the download, and then the right line is written.
Test-Case -Name 'nodes-word-2' -InstallArgs ($docker + @('/DOCKERTAG=next', '/FAKENUMBER=2.51.0')) -StopShortcut -ExpectInLog (Get-EnvLines @('N8N_VERSION=next', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true'))
Test-Case -Name 'nodes-folder-off' -InstallArgs @('/METHOD=folder', "${nodes}0") -ExpectInLog @($boxOff, $nodesOff)
Test-Case -Name 'nodes-global-off' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', "${nodes}0") -ExpectInLog @($boxOff, $nodesOff)
# The start script hands it to Linux. A settings file from before has no line for it, and there it was always on.
$handsOver = '(?s)--- start-n8n\.cmd would contain:(?:(?!--- end of ).)*\nif not defined N8N_UNVERIFIED_PACKAGES_ENABLED set "N8N_UNVERIFIED_PACKAGES_ENABLED=true"\r?\n' +
    '(?:(?!--- end of ).)*wsl\.exe" [^\r\n]* export N8N_UNVERIFIED_PACKAGES_ENABLED=%N8N_UNVERIFIED_PACKAGES_ENABLED%; [^\r\n]*exec n8n start"'
Test-Case -Name 'nodes-linux-off' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', "${nodes}0") -StopShortcut -ExpectInLog @($boxOff, $nodesOff, $handsOver)

# An n8n that is there: its line stays, and one is only added when somebody chose something else than it has.
Test-Case -Name 'nodes-keep-off' -InstallArgs $again -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings -added $cmdFalse) -ExpectFile $untouched `
    -ExpectInLog @($boxOff) -AfterUninstall $onlyDataLeft
Test-Case -Name 'nodes-keep-no-line' -InstallArgs $again -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings) -ExpectFile $untouched `
    -ExpectInLog @($boxOn) -AfterUninstall $onlyDataLeft
Test-Case -Name 'nodes-switch-off' -InstallArgs ($again + "${nodes}0") -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings) -ExpectInLog @($boxOff) `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings -added $cmdFalse) } -AfterUninstall $onlyDataLeft
Test-Case -Name 'nodes-switch-same' -InstallArgs ($again + "${nodes}1") -Record $inFolder -PreCreate $n8nFiles -Settings (New-Settings) -ExpectFile $untouched `
    -ExpectInLog @($boxOn) -AfterUninstall $onlyDataLeft
Test-Case -Name 'nodes-kept-settings' -InstallArgs $again[0] -PreCreate @('.n8n\database.sqlite') -Settings (New-Settings -added $cmdFalse) -ExpectFile $untouched `
    -ExpectInLog @($boxOff) -Left @('.n8n', 'n8n-env.cmd')
Test-Case -Name 'nodes-linux-switch' -InstallArgs ($againInLinux + "${nodes}0") -Record $inUbuntu -StopShortcut -Settings (New-Settings -from $wslSettings) -ExpectInLog @($boxOff) `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings -added $cmdFalse -from $wslSettings) }
Test-Case -Name 'nodes-docker-keep-off' -InstallArgs $docker -Record $inDocker -DotEnv (New-Settings -added $nodesFalse -from $dotEnv) -StopShortcut -ExpectInLog @($boxOff) `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' } $nodesFalse $dotEnv) } -AfterUninstall $onlyDotEnv
Test-Case -Name 'nodes-docker-switch' -InstallArgs ($docker + "${nodes}0") -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -ExpectInLog @($boxOff) `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' } $nodesFalse $dotEnv) } -AfterUninstall $onlyDotEnv
# n8n v3 does not let people install them by itself, so there is nothing to write about them.
Test-Case -Name 'nodes-2-to-3-off' -InstallArgs ($docker + @('/DOCKERVERSION=3', '/FAKEANSWER=yes', "${nodes}0")) @has2 -StopShortcut -ExpectInLog @($boxOff) `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=3.6.8' } $codeTime $dotEnv) } -AfterUninstall $onlyDotEnv
# Old data from n8n v2 that goes on with n8n v3 can have such nodes in it.
Test-Case -Name 'nodes-data-2-to-3' -InstallArgs ($docker + @('/DOCKERTAG=3.6.8', '/FAKEDATA=2.50.17', '/FAKEANSWER=yes')) -Names $oldData -StopShortcut `
    -ExpectInLog (Get-EnvLines @('N8N_VERSION=3.6.8', 'N8N_UNVERIFIED_PACKAGES_ENABLED=true', $codeTime))
# --- when the new n8n does not start -----------------------------------------
# An n8n that was there comes back, with its data as it was. Each start takes the next word of /FAKESTART=failed;ready, and when
# the list has ended, n8n starts. /FAKEBUTTONS="Try again;Continue waiting" are the buttons that a person presses, one after the other.
# /FAKEPORTTAKEN=2: another program uses the port the first two times that Setup looks. /FAKENUMBER= is the version of the new n8n.
$cannotStart = @('/FAKESTART=failed', '/FAKESTARTMSG="The database is damaged."')
$dataIsBack = 'Settings and data are unchanged\.'
$didNotStart = "n8n version {0} did not start\.\r?\n\r?\nRolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\nError: The database is damaged\."
$didNotStartAnd = "n8n version {0} did not start\.\r?\n\r?\nRolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\n{1}\r?\n\r?\nError: The database is damaged\."
$npmFailed = 'n8n could not be installed\. npm failed with exit code 1\.'
$pretended = 'Error: \(dry run\) pretend error output\.'
# What n8n-installer.ini says while n8n is changed, so that the next run knows it when this one is cut off.
function Get-Mark([string]$kind, [string]$from = '2\.46\.6', [string]$backup = 'n8n-[^\r\n]*') {
    $lines = "change=$kind", 'change_method=\w+', "change_from=$from", 'change_to=[^\r\n]+', "change_backup=$backup"
    return (($lines | ForEach-Object { "n8n-installer\.ini: $_\r?\n" }) -join '').Replace('=\w+\r?\n', '=\w+\r?\n(?:n8n-installer\.ini: change_distro=Ubuntu\r?\n)?')
}
# For the user account and in Linux, npm looks up the newest version itself. So the new one is not known when the change begins.
function Get-NpmMark([string]$from = '2\.46\.6', [string]$backup = 'n8n-[^\r\n]*') {
    return (Get-Mark 'install' $from $backup).Replace('n8n-installer\.ini: change_to=[^\r\n]+\r?\n', '')
}
$fromBackup = '<"[^"]*\\backups\\n8n-2\.46\.6-{0}\\data\.tar"'
$anyTime = '\d\d\d\d-\d\d-\d\d_\d\d-\d\d'

# In Docker: the new version is downloaded and n8n is stopped and backed up, as always. Then it does not start.
$ofTest = '837ccb607e312b170fac7383d7ccfd61fa5072793f19a25e75fbacb56539b86b'              # the SHA-256 of a file that -PreCreate makes
$ownFiles = @('compose.yml', 'n8n-task-runners.json')
$inCompose = Get-InFolder '2.46.6'
$inCompose.Record.compose_sha256 = $ofTest; $inCompose.Record.runners_sha256 = $ofTest
$inCompose.PreCreate = $ownFiles; $inCompose.KeepInFolder = $ownFiles
$emptied = "docker\.exe run --rm --network none --user 0 --volumes-from {0} --entrypoint sh [^\r\n]* -c `"find '/home/node/\.n8n' -mindepth 1 -delete`""
$filled = "docker\.exe cp - `"{0}:/home/node`" $($fromBackup -f $anyTime)"
$asksAgain = 'docker-data\.ps1" -{0}'                                 # the container that has the data can be another one now
$dataGoesBack = "n8n-installer\.ini: change_data=n8n-2\.46\.6-$anyTime"      # so that the next run knows it when only a part of it is there
$n8nSaid = 'docker\.exe compose --project-directory "[^"]*" logs --no-color --tail 200'
$composeStarts = 'docker compose up -d.*wait-n8n\.ps1'
$takenAway = 'docker compose rm --stop --force n8n runners'         # not down: that also removes what somebody has added
$wentBack = "(?s)== Rolling back to n8n version 2\.46\.6\.\.\..*$takenAway.*would put back [^\r\n]*\\\.env.*would put back [^\r\n]*\\compose\.yml"
Test-Case -Name 'back-docker' -InstallArgs ($dockerData + $cannotStart) @inCompose -ExpectExit 3 `
    -ExpectInLog @("(?s)docker compose stop.*== Creating a backup.*$(Get-Mark 'install').*would write [^\r\n]*\\compose\.yml.*would write [^\r\n]*\\\.env.*$composeStarts",
        "(?s)FAILED: n8n version 2\.50\.18 did not start\.\s+Error: The database is damaged\..*== Rolling back to n8n version 2\.46\.6.*$n8nSaid.*$takenAway.*docker compose create.*$($asksAgain -f 'Dir').*$dataGoesBack.*$($emptied -f 'flows').*$($filled -f 'flows').*docker compose up -d.*wait-n8n\.ps1.*would put back [^\r\n]*\\n8n-installer\.ini",
        $wentBack, (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.18'))) `
    -ExpectNotInLog @('docker compose down', 'docker volume rm', 'docker rmi', 'The last page: ', 'could not be installed')
# A person can mount folders and files inside the data folder. Docker cannot put files into the ones that are read-only, and not in the place
# of a single file. So the data goes back while these are not there. Then what lies under the read-only ones is deleted, and a single
# file gets the text that it has in the backup.
$inData = '/FAKEMOUNT="volume|/home/node/.n8n|flows_data;bind|/home/node/.n8n/custom|Q:\my nodes|readonly;bind|/home/node/.n8n/more|Q:\more;bind|/home/node/.n8n/one.json|Q:\one.json|file"'
$withoutThese = '-v "flows_data:/home/node/\.n8n" -v "Q:\\more:/home/node/\.n8n/more" '
Test-Case -Name 'back-docker-mounts' -InstallArgs ($dockerData + $cannotStart + $inData) @inCompose -ExpectExit 3 `
    -ExpectInLog @(("(?s)== Rolling back to n8n version 2\.46\.6.*docker compose create.*docker\.exe run --rm --network none --user 0 ${withoutThese}--entrypoint sh [^\r\n]* -c `"find '/home/node/\.n8n' -mindepth 1 -delete`"" +
            ".*docker create --network none [^\r\n]*${withoutThese}docker\.io.*docker\.exe cp - `"the-new-container:/home/node`" $($fromBackup -f $anyTime)" +
            ".*docker\.exe run [^\r\n]*${withoutThese}--entrypoint sh [^\r\n]* -c `"\[ ! -d '/home/node/\.n8n/custom' \] \|\| find '/home/node/\.n8n/custom' -mindepth 1 -delete`"" +
            ".*docker\.exe run [^\r\n]*${withoutThese}-v `"Q:\\one\.json:/n8n-file`" --entrypoint sh [^\r\n]* -c `"\[ ! -f '/home/node/\.n8n/one\.json' \] \|\| cat '/home/node/\.n8n/one\.json' >/n8n-file`"" +
            '.*docker compose up -d'), (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.18'))) `
    -ExpectNotInLog @('"Q:\\my nodes:[^\r\n]* -delete', ($emptied -f 'flows'), 'The last page: ')
# Up to version 0.3.1 it was a container without Docker Compose. It gets another name, and that one back.
$aside = 'docker rename {0} {0}-before-update'
$back = 'docker rename {0}-before-update {0}'
Test-Case -Name 'back-docker-031' -InstallArgs ($dockerData + $cannotStart) -Record $from031 -ExpectExit 3 `
    -ExpectInLog @(("(?s)docker stop -t 40 flows.*== Creating a backup.*$(Get-Mark 'install').*$($aside -f 'flows').*would write [^\r\n]*\\\.env.*$composeStarts" +
            ".*== Rolling back to n8n version 2\.46\.6.*docker compose down.*would delete [^\r\n]*\\\.env.*$($back -f 'flows').*$($asksAgain -f 'Container').*$($emptied -f 'flows').*$($filled -f 'flows').*docker start flows.*wait-n8n\.ps1`" -ContainerName flows"),
        (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.18'))) -ExpectNotInLog @('docker rm -f', 'docker compose create')
$mine = @{ 'container mine' = @{ state = 'n8n'; image = 'n8nio/n8n:2.46.6'; next = 'mine-2' } }
$takesOver = $dockerData + @('/DOCKERNAME=mine', '/FAKEANSWER=yes', '/FAKEDATA=2.46.6')
Test-Case -Name 'back-docker-take-over' -InstallArgs ($takesOver + $cannotStart) -Names $mine -ExpectExit 3 `
    -ExpectInLog @("(?s)$($aside -f 'mine').*docker compose up -d.*docker compose down.*$($back -f 'mine').*docker start mine") -ExpectNotInLog @('docker rm -f', 'docker volume rm')
# It works. The old container and the images of the version before are not needed any more.
$oldImages = '(?s)docker rmi docker\.io/n8nio/n8n:2\.46\.6".*docker rmi ghcr\.io/n8n-io/runners:2\.46\.6"'
Test-Case -Name 'back-docker-not-needed' -InstallArgs $dockerData @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @("(?s)$(Get-Mark 'install').*$composeStarts.*$isDone.*$($oldImages.Substring(4))") -ExpectNotInLog @('Rolling back')
Test-Case -Name 'back-docker-031-not-needed' -InstallArgs $dockerData -Record $from031 -StopShortcut `
    -ExpectInLog @("(?s)$($aside -f 'flows').*$composeStarts.*$isDone.*docker rm flows-before-update.*docker rmi docker\.io/n8nio/n8n:2\.46\.6")
Test-Case -Name 'back-docker-take-over-not-needed' -InstallArgs $takesOver -Names $mine -StopShortcut `
    -ExpectInLog @("(?s)docker compose up -d.*docker rm mine-before-update") -ExpectNotInLog @('(?m)^> [^\r\n]*docker rmi')
# n8n runs, but the container for its Code nodes does not. Before the update it did (/FAKERUNNERS=0: it did not either).
$codeNodes = @('/FAKESTART=runners', '/FAKESTARTMSG="no such file or directory"')
Test-Case -Name 'back-docker-code-nodes' -InstallArgs ($dockerData + $codeNodes) @inCompose -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ('The task runner of n8n version 2\.50\.18 did not start\. Code nodes do not work\.\r?\n\r?\nRolled back to n8n version 2\.46\.6\. ' +
        $dataIsBack + '\r?\n\r?\nError: no such file or directory\.'))
Test-Case -Name 'back-docker-code-nodes-before' -InstallArgs ($dockerData + $codeNodes + '/FAKERUNNERS=0') @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @('(?s)\nThe last page: .*\nThe task runner of n8n version 2\.50\.18 did not start\. Code nodes do not work\. Error: no such file or directory\.') -ExpectNotInLog @('Rolling back')
# The old one does not start either. The data is in the backup, and n8n-installer.ini still says that this is not finished.
$inTheBackup = "All data is included in the backup:\r?\n[^\r\n]*\\backups\\n8n-2\.46\.6-$anyTime"
Test-Case -Name 'back-docker-neither' -InstallArgs ($dockerData + @('/FAKESTART=failed;failed', $cannotStart[1])) @inCompose -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("n8n version 2\.50\.18 did not start\.\r?\n\r?\nThe rollback to n8n version 2\.46\.6 failed\.\r?\n\r?\n$inTheBackup\r?\n\r?\nn8n did not start after the rollback\.\r?\n\r?\nError: The database is damaged\.")) `
    -ExpectNotInLog @($isDone, 'would put back [^\r\n]*\\n8n-installer\.ini')
# Something else fails after n8n was stopped, and it fails on the way back too.
Test-Case -Name 'back-docker-up-fails' -InstallArgs ($dockerData + @('/FAKEFAIL="compose up -d"', '/FAKETOOLSAID="Error response from daemon: no space left on device"')) @inCompose -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("n8n version 2\.50\.18 could not be started in Docker\.\r?\n\r?\nThe rollback to n8n version 2\.46\.6 failed\.\r?\n\r?\n$inTheBackup\r?\n\r?\nError: The previous containers could not be started: Error response from daemon: no space left on device\."))
# Without a backup there is no way back for data that the new n8n has had.
Test-Case -Name 'back-docker-no-backup' -InstallArgs ($dockerData + $cannotStart + '/BACKUP=0') @inCompose -ExpectExit 3 `
    -ExpectInLog @((Get-LastMessage 'Installation failed' ('n8n version 2\.50\.18 did not start\.\r?\n\r?\nA rollback to n8n version 2\.46\.6 is not possible because there is no backup of the data\.\r?\n\r?\nError: The database is damaged\.')),
        '(?s)FAILED: .*docker compose stop') -ExpectNotInLog @($takenAway, 'cp - "', $isDone)
# A first install that goes on with old data: what it made goes, and the data is as it was.
Test-Case -Name 'back-docker-old-data' -InstallArgs ($docker + $cannotStart + '/FAKEDATA=2.46.6') -Names $oldVolume -ExpectExit 3 `
    -ExpectInLog @(("(?s)FAILED: .*docker compose down.*docker\.exe run --rm --network none --user 0 -v `"n8n_data:/home/node/\.n8n`" --entrypoint sh [^\r\n]* -c `"find '/home/node/\.n8n' -mindepth 1 -delete`"" +
            ".*docker create --network none .*docker\.exe cp - `"[^`"]+:/home/node`" $($fromBackup -f $anyTime)"),
        (Get-LastMessage 'Installation failed' "n8n version 2\.50\.18 did not start\.\r?\n\r?\nThe data is unchanged\.\r?\n\r?\nError: The database is damaged\.")) -ExpectNotInLog @('docker volume rm')

# n8n runs, but it does not answer. A person decides, and a silent install keeps the new version.
$notYet = '\? n8n version 2\.50\.18 is running but has not responded for {0} minutes\.\s+The first start after an update migrates the database and can take longer\.\s+Last log entry: Starting migration\s+-> {1}'
$migrates = '/FAKESTARTMSG="Starting migration"'
Test-Case -Name 'start-docker-late' -InstallArgs ($dockerData + @('/FAKESTART=late', $migrates)) @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @(($notYet -f 4, 'Keep n8n version 2\.50\.18'), '(?s)\nThe last page: .*n8n version 2\.50\.18 has not responded yet\. The first start after an update migrates the database and can take longer\.') -ExpectNotInLog @('Rolling back')
Test-Case -Name 'start-docker-late-wait' -InstallArgs ($dockerData + @('/FAKESTART=late;late;ready', $migrates, '/FAKEBUTTONS="Continue waiting;Continue waiting"')) @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @(("(?s)$($notYet -f 4, 'Continue waiting').*wait-n8n\.ps1.*$($notYet -f 8, 'Continue waiting').*wait-n8n\.ps1.*$isDone")) -ExpectNotInLog @('Rolling back', 'has not responded yet')
Test-Case -Name 'start-docker-late-back' -InstallArgs ($dockerData + @('/FAKESTART=late', $migrates, '/FAKEBUTTONS="Roll back to n8n version 2.46.6"')) @inCompose -ExpectExit 3 `
    -ExpectInLog @(($notYet -f 4, 'Roll back to n8n version 2\.46\.6'), $wentBack, (Get-LastMessage 'Installation failed' "Rolled back to n8n version 2\.46\.6\. $dataIsBack"))
# Another program uses the port. The new n8n was never started then, so there is nothing to take away and the data has not changed.
$portTaken = '\? Port 5685 is already in use\. n8n cannot start\.\s+Close the program that uses the port, then click Try again\.\s+-> {0}'
Test-Case -Name 'start-docker-port' -InstallArgs ($dockerData + @('/FAKEPORTTAKEN=2', '/FAKEBUTTONS="Try again;Try again"')) @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @("(?s)$($portTaken -f 'Try again').*$($portTaken -f 'Try again').*docker compose up -d") -ExpectNotInLog @('Rolling back')
Test-Case -Name 'start-docker-port-back' -InstallArgs ($dockerData + '/FAKEPORTTAKEN=9') @inCompose -ExpectExit 3 `
    -ExpectInLog @(($portTaken -f 'Roll back to n8n version 2\.46\.6'), '(?s)== Rolling back to n8n version 2\.46\.6.*would put back [^\r\n]*\\n8n-installer\.ini',
        (Get-LastMessage 'Installation failed' "Port 5685 is already in use\. n8n cannot start\.\r?\n\r?\nRolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\nClose the program that uses the port, then start n8n\.")) -ExpectNotInLog @('docker compose up -d', $takenAway, 'cp - "', $isDone)
# Docker Compose reads the files of the person before anything is changed.
Test-Case -Name 'start-docker-mistake' -InstallArgs ($dockerData + @('/FAKEFAIL="config --quiet"', '/FAKETOOLSAID="services.n8n.environment must be a mapping"')) @inCompose -DryRunSwitch '/DRYRUN=fail' -ExpectExit 1 `
    -ExpectInLog @('Docker Compose could not read the configuration\.\s+No changes were made\. Check the configuration files in this folder:\r?\n[^\r\n]*\\start-docker-mistake\s+Error: services\.n8n\.environment must be a mapping\.') -ExpectNotInLog @('docker-pull', 'docker compose stop')

# The data.tar of a backup, with one small file in it: a header of 512 bytes, the file filled up to 512, and 1024 zeros at the end.
function New-DataTar([string]$path) {
    $tar = New-Object byte[] 2048
    foreach ($part in @(0, '.n8n/database.sqlite'), @(100, '0000600'), @(124, '00000000006'), @(156, '0'), @(257, 'ustar'), @(263, '00'), @(512, 'before')) {
        $text = [Text.Encoding]::ASCII.GetBytes($part[1])
        [Array]::Copy($text, 0, $tar, $part[0], $text.Length)
    }
    [IO.File]::WriteAllBytes($path, $tar)
}

# An update was cut off. The next run does it again, and when it has to go back, it goes back to the n8n from before the first try.
# A backup is made here from its lines in backup.ini that are not the usual ones.
function New-Backup([string]$case, [string]$name, [hashtable]$lines = @{}) {
    $dir = Join-Path $work "$case\backups\$name"
    New-Item -ItemType Directory -Path "$dir\settings" -Force | Out-Null
    $ini = @{ made = '2026-12-21 06:40:12'; before = 'update'; to = '2.50.18'; version = '2.46.6'; files = '1'; bytes = '503316480' }
    foreach ($key in $lines.Keys) { $ini[$key] = $lines[$key] }
    Set-Content -Path "$dir\backup.ini" -Encoding ascii -Value (@('[backup]') + @($ini.Keys | ForEach-Object { "$_=$($ini[$_])" }))
    New-DataTar (Join-Path $dir 'data.tar')
    foreach ($file in 'settings\.env', 'settings\compose.yml', 'settings\n8n-installer.ini', 'settings\start-n8n.cmd') { Set-Content -Path "$dir\$file" -Value 'before' }
}
$firstTry = 'n8n-2.46.6-2026-12-21_06-40'
$cutMark = @{ change = 'update'; change_from = '2.46.6'; change_to = '2.50.18'; change_backup = $firstTry }
$doesItAgain = 'The last update was interrupted\. Setup completes it now\.'
$firstIsNamed = "(?s)\r?\nThe last page: .*Backup created before the installation: [^\r\n]*\\backups\\$($firstTry.Replace('.', '\.'))\r?\nIt includes credentials and the encryption key\."
$sinceThen = "The data was restored from the backup of December 21, 2026, 06:40\. Later changes are included in this backup:\r?\n[^\r\n]*\\backups\\n8n-{0}$anyTime"
$cutInDocker = Get-InFolder '2.50.18'
$cutInDocker.Record.n8n_version = '2.46.6'; $cutInDocker.Record += $cutMark; $cutInDocker.PreCreate = $ownFiles
$cutInDocker.Record.compose_sha256 = $ofTest; $cutInDocker.Record.runners_sha256 = $ofTest
if (-not $Only -or 'cut-docker' -match $Only) { New-Backup 'cut-docker' $firstTry }
Test-Case -Name 'cut-docker' -InstallArgs $dockerData @cutInDocker -StopShortcut -Left @('.env', 'backups') `
    -ExpectInLog @("(?s)$doesItAgain.*docker compose stop.*\\backups\\n8n-2\.50\.18-$anyTime\\data\.tar.*$(Get-Mark 'install' '2\.46\.6' $firstTry).*docker compose up -d.*$isDone", $firstIsNamed) -ExpectNotInLog @('Rolling back')
if (-not $Only -or 'cut-docker-back' -match $Only) { New-Backup 'cut-docker-back' $firstTry }
Test-Case -Name 'cut-docker-back' -InstallArgs ($dockerData + $cannotStart) @cutInDocker -ExpectExit 3 `
    -ExpectInLog @("(?s)$takenAway.*would put back [^\r\n]*\\\.env.*docker\.exe cp - `"flows:/home/node`" $($fromBackup -f '2026-12-21_06-40').*would put back [^\r\n]*\\n8n-installer\.ini",
        '(?s)would put back [^\r\n]*\\compose\.yml.*would put back [^\r\n]*\\start-n8n\.cmd',
        (Get-LastMessage 'Installation failed' ('n8n version 2\.50\.18 did not start\.\r?\n\r?\nRolled back to n8n version 2\.46\.6\. ' + ($sinceThen -f '2\.50\.18-') + '\r?\n\r?\nError: The database is damaged\.')))
# It was cut off on the way back, while the data was put back. Only a part of it is there then, so that is done first.
$cutInDocker.Record.change_data = $firstTry
if (-not $Only -or 'cut-docker-data' -match $Only) { New-Backup 'cut-docker-data' $firstTry }
Test-Case -Name 'cut-docker-data' -InstallArgs $dockerData @cutInDocker -StopShortcut -Left @('.env', 'backups') `
    -ExpectInLog @(("(?s)docker compose stop.*\\backups\\n8n-2\.50\.18-$anyTime\\data\.tar.*== Restoring data.*$($emptied -f 'flows').*docker\.exe cp - `"flows:/home/node`" $($fromBackup -f '2026-12-21_06-40')" +
            ".*$(Get-Mark 'install' '2\.46\.6' $firstTry).*docker compose up -d.*$isDone"),
        '(?s)\nThe last page: .*The interrupted restore was completed first\. The data is from the backup of December 21, 2026, 06:40\.')
# n8n's database is not in the volume yet. So nobody has used n8n since then: no backup is made of the part that is there, and nobody is asked.
$onlyPart = '(?m)^Backup skipped\. The data in [^\r\n]*\.n8n is incomplete because the last run was interrupted\.\r?$'
$asksNothing = @('Do you want to continue without a backup', 'Backup:\r?\n +[^\r\n]*\\backups', '== Creating a backup')
if (-not $Only -or 'cut-docker-data-part' -match $Only) { New-Backup 'cut-docker-data-part' $firstTry }
Test-Case -Name 'cut-docker-data-part' -InstallArgs ($dockerData + '/FAKENODATABASE') @cutInDocker -StopShortcut -Left @('.env', 'backups') `
    -ExpectInLog @($onlyPart, "(?s)== Restoring data.*$($emptied -f 'flows').*$(Get-Mark 'install' '2\.46\.6' $firstTry).*$isDone",
        '(?s)\nThe last page: .*The interrupted restore was completed first\. The data is from the backup of December 21, 2026, 06:40\.') -ExpectNotInLog $asksNothing
Test-Case -Name 'cut-docker-data-gone' -InstallArgs $dockerData @cutInDocker -StopShortcut -Left @('.env') `
    -ExpectInLog @(('(?s)\nThe last page: .*The last restore was interrupted, and its backup no longer exists: [^\r\n]*\\backups\\' + $firstTry + '\r?\nData may be missing\.')) -ExpectNotInLog @('== Restoring data')

# --- Docker: a container that Docker Compose did not make ----------------------
# Up to version 0.3.1 Setup made one container with "docker run", and people make their own. docker-settings.ps1 reads what it was
# made with, and writes .env and compose.override.yml from that. This is its answer in test mode, with what is different in $changed
# and the things that a new container does not have in $others.
function New-Made([hashtable]$changed = @{}, [string[]]$others = @(), [string]$own = 'networks ports') {
    $container = @{ version = '2.46.6'; image = 'docker.n8n.io/n8nio/n8n:2.46.6'; restart = 'unless-stopped'; ip = '127.0.0.1'; port = '5690'; timezone = 'America/New_York' }
    foreach ($key in $changed.Keys) { $container[$key] = $changed[$key] }
    $other = @{}
    for ($i = 0; $i -lt $others.Count; $i++) { $other["other$($i + 1)"] = $others[$i] }
    return @{ container = $container; other = $other; files = @{ names = 'GENERIC_TIMEZONE N8N_ENCRYPTION_KEY TZ'; own = $own } }
}
$readsIt = 'docker-settings\.ps1" -Container {0} -Answer "[^"]*"'
$writes = $readsIt + ' -EnvFile "[^"]*\\{1}\\\.env" -OverrideFile "[^"]*\\{1}\\compose\.override\.yml" -Data "/home/node/\.n8n"'
$goesIn = 'would copy [^\r\n]*\\after\\{0} to [^\r\n]*\\{0}\r?\n'
$bothGoIn = ($goesIn -f '\.env') + '.*' + ($goesIn -f 'compose\.override\.yml')
# Everything that can go wrong with the settings is found out before anything is changed. They are read again when it is known
# whether the new version has a container for Code nodes, and still before n8n is stopped.
Test-Case -Name 'old-docker' -InstallArgs $dockerData -Record $from031 -Made (New-Made) -StopShortcut `
    -ExpectInLog (@(("(?s)$($writes -f 'flows', 'before') -Files\r?\n.*docker compose config --quiet.*docker-pull\.ps1.*$($writes -f 'flows', 'after')\r?\n.*docker stop -t 40 flows.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f 'flows'))" +
            ".*$($aside -f 'flows').*$bothGoIn.*would write [^\r\n]*\\compose\.yml.*docker compose up -d"),
        'The settings of the container flows were saved in \.env: GENERIC_TIMEZONE, N8N_ENCRYPTION_KEY, TZ\r?\n',
        'Additional container options were saved in compose\.override\.yml: networks, ports\r?\n') + (Get-EnvLines @('HOST_PORT=5690', 'HOST_IP=127.0.0.1', 'GENERIC_TIMEZONE=America/New_York', 'TZ=America/New_York', 'N8N_VERSION=2.50.18'))) `
    -ExpectNotInLog @('docker update')
Test-Case -Name 'old-docker-nothing-else' -InstallArgs $dockerData -Record $from031 -Made (New-Made @{ ip = '' } -own '') -StopShortcut `
    -ExpectInLog (@($goesIn -f '\.env') + (Get-EnvLines @('HOST_IP=', 'N8N_SECURE_COOKIE=false'))) -ExpectNotInLog @(($goesIn -f 'compose\.override\.yml'), 'Additional container options were saved')
Test-Case -Name 'old-docker-switches' -InstallArgs ($dockerData + @('/PORT=5700', '/TZ=Europe/Paris', '/LAN=1')) -Record $from031 -Made (New-Made) -StopShortcut `
    -ExpectInLog (Get-EnvLines @('HOST_PORT=5700', 'GENERIC_TIMEZONE=Europe/Paris', 'HOST_IP='))
# The version in the container counts, not the one that the install record has: somebody can have made it again with a newer one.
Test-Case -Name 'old-docker-is-3' -InstallArgs $dockerData -Record $from031 -Made (New-Made @{ version = '3.6.7' }) -StopShortcut `
    -ExpectInLog (@("(?s)$(Get-Backup '3\.6\.7-' ($copiesFrom -f 'flows'))") + (Get-EnvLines 'N8N_VERSION=3.6.8'))

# Somebody has deleted the container, and its volume is still there. So there is nothing to read, to stop or to set aside.
# Its image is not needed any more.
Test-Case -Name 'old-docker-gone' -InstallArgs $dockerData -Record ($from031 + @{ docker_image = 'docker.n8n.io/n8nio/n8n:2.46.6' }) -Made @{ container = @{ state = 'none' } } -StopShortcut `
    -ExpectInLog (@("(?s)$(Get-Backup '2\.46\.6-' ($copiesFrom -f '[^"]+')).*docker compose up -d.*docker rmi docker\.n8n\.io/n8nio/n8n:2\.46\.6`"", 'docker create --network none [^\r\n]*-v "flows_data:/home/node/\.n8n" ') +
        (Get-EnvLines @('CONTAINER_NAME=flows', 'DATA_VOLUME=flows_data', 'HOST_PORT=5678', 'HOST_IP=127.0.0.1', 'N8N_VERSION=2.50.18'))) `
    -ExpectNotInLog @('docker-settings\.ps1', 'would run: [^\r\n]*docker (compose )?stop', 'docker rename', 'docker rm flows', 'n8n-installer\.ini: change_container')

# What cannot come along is named, and nothing is changed without a yes.
$hasOthers = New-Made -others @('--link db', 'the folder /home/ken/files', 'files inside the container (/data, /etc/passwd)')
$asksOthers = '\? The container has options that Setup does not support: --link db, the folder /home/ken/files, files inside the container \(/data, /etc/passwd\)\.\s+' +
    'The update creates a new container without them\. Workflows, credentials and settings are preserved\.\s+Do you want to continue\?\s+-> {0}'
Test-Case -Name 'old-docker-others' -InstallArgs $dockerData -Record $from031 -Made $hasOthers -ExpectExit 1 -ExpectInLog @($asksOthers -f 0) -ExpectNotInLog @('docker-pull', 'docker stop')
Test-Case -Name 'old-docker-others-yes' -InstallArgs ($dockerData + '/FAKEANSWER=yes') -Record $from031 -Made $hasOthers -StopShortcut `
    -ExpectInLog @("(?s)$($asksOthers -f 1).*docker-pull\.ps1.*docker stop -t 40 flows.*docker compose up -d")
$cannotMove = 'The container {0} cannot be migrated to Docker Compose\.\s+No changes were made\.\s+Error: '
Test-Case -Name 'old-docker-unreadable' -InstallArgs $dockerData -Record $from031 -ExpectExit 1 `
    -Made (New-Made @{ state = 'error'; problem = 'The image of this container no longer exists in Docker. Run "docker pull docker.n8n.io/n8nio/n8n:2.46.6" to download it.' }) `
    -ExpectInLog @((($cannotMove -f 'flows') + 'The image of this container no longer exists in Docker\. Run "docker pull docker\.n8n\.io/n8nio/n8n:2\.46\.6" to download it\.\r?\n')) -ExpectNotInLog @('docker-pull', 'docker stop')
Test-Case -Name 'old-docker-compose-fails' -InstallArgs ($dockerData + @('/FAKEFAIL="config --quiet"', '/FAKETOOLSAID="services.n8n.sysctls must be a mapping"')) -Record $from031 -Made (New-Made) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 1 `
    -ExpectInLog @(($cannotMove -f 'flows') + 'The container configuration could not be converted\. services\.n8n\.sysctls must be a mapping\.\r?\n') -ExpectNotInLog @('docker-pull', 'docker stop')

# Data that is in no volume and in no folder of this computer is gone with the container. So it is copied into a new volume. The old container
# keeps its own until n8n works, so nothing has to be put back into it.
$intoVolume = 'n8n-installer\.ini: change_volume={1}\r?\n.*docker\.exe volume create --label com\.docker\.compose\.project={0} --label "com\.docker\.compose\.project\.working_dir=[^"\r\n]*" {1}\r?\n' +
    '.*docker\.exe run --rm -i --user root --network none -v {1}:/x/\.n8n --entrypoint sh docker\.io/n8nio/n8n:[\d.]+ -c "tar -xf - -C /x" <"[^"\r\n]*\\data\.tar"'
$isCopied = '\nData location:\r?\n +Docker volume "{0}" \(copied from the container\)\r?\n'
Test-Case -Name 'old-docker-no-volume' -InstallArgs ($dockerData + '/FAKEMOUNT=') -Record $from031 -Made (New-Made) -StopShortcut `
    -ExpectInLog @(($isCopied -f 'flows_data'),
        ("(?s)$($writes -f 'flows', 'before') -Copied -Files\r?\n.*docker-pull\.ps1.*$($writes -f 'flows', 'after') -Copied\r?\n.*docker stop -t 40 flows.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f 'flows'))" +
            ".*n8n-installer\.ini: change=install.*$($intoVolume -f 'flows', 'flows_data').*$($aside -f 'flows').*$bothGoIn.*n8n-installer\.ini: change_copied=1\r?\n.*docker compose up -d.*docker rm flows-before-update")) `
    -ExpectNotInLog @('docker volume create flows_data', 'docker pause', 'docker volume rm', 'The previous data was not changed')
Test-Case -Name 'old-docker-no-volume-back' -InstallArgs ($dockerData + $cannotStart + '/FAKEMOUNT=') -Record $from031 -Made (New-Made) -ExpectExit 3 `
    -ExpectInLog @("(?s)docker compose up -d.*docker compose down.*docker volume rm flows_data.*$($back -f 'flows').*docker start flows",
        (Get-LastMessage 'Installation failed' 'n8n version 2\.50\.18 did not start\.\r?\n\r?\nRolled back to n8n version 2\.46\.6\. Settings and data are unchanged\.\r?\n\r?\nError: The database is damaged\.')) `
    -ExpectNotInLog @('docker\.exe cp - ', '== Restoring data')
# The database can be the only thing that is not in the volume. Both go into the new one, and the backup is made of that.
Test-Case -Name 'old-docker-database-inside' -InstallArgs ($dockerData + '/FAKESETTINGS="DB_SQLITE_DATABASE=/data/n8n.sqlite"') -Record $from031 -Made (New-Made) -Names @{ 'volume flows_data' = @{ state = 'used'; next = 'flows_data_2' } } -StopShortcut `
    -ExpectInLog (@(($isCopied -f 'flows_data_2'), '(?s)\nThe last page: .*The previous data was not changed: Docker volume "flows_data"\r?\n',
        ("(?s)$($writes -f 'flows', 'before') -Copied -DatabaseFile `"/data/n8n\.sqlite`" -Files\r?\n.*docker stop -t 40 flows.*n8n-installer\.ini: change_volume=flows_data_2.*$($copiesFrom -f 'flows').*tar -xf - -C /x" +
            ".*docker cp `"flows:/data/n8n\.sqlite`" -.*docker cp `"flows:/data/n8n\.sqlite-wal`" -.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f '[^"]+')).*n8n-installer\.ini: change=install.*docker compose up -d")) + (Get-EnvLines 'DATA_VOLUME=flows_data_2'))
# The files of Docker Compose are the person's own to change. When there is no volume in them, Setup does not repair that.
$onlyInside = 'The workflows are stored inside the container and not in a Docker volume\. An update would delete them\.\s+No changes were made\. Copy {0} from the container to a Docker volume, then add the volume to compose\.override\.yml\.'
Test-Case -Name 'compose-no-volume' -InstallArgs ($dockerData + '/FAKESETTINGS="N8N_USER_FOLDER=/data"' + '/FAKEMOUNT="volume|/home/node/.n8n|flows_data"') @has246 -ExpectExit 1 `
    -ExpectInLog @($onlyInside -f '/data/\.n8n') -ExpectNotInLog @('docker-pull', 'docker compose stop')
# With a PostgreSQL database there can be no volume at all. Then the key for the saved passwords is only in the container, unless it is
# one of the settings.
$ownServer = $dockerData + @('/FAKEMOUNT=', '/FAKEANSWER=yes')
Test-Case -Name 'old-docker-key-inside' -InstallArgs ($ownServer + '/FAKESETTINGS=DB_TYPE=postgresdb') -Record $from031 -Made (New-Made) -StopShortcut `
    -ExpectInLog @("(?s)docker stop -t 40 flows.*$($intoVolume -f 'flows', 'flows_data').*docker compose up -d")
Test-Case -Name 'old-docker-own-key' -InstallArgs ($ownServer + '/FAKESETTINGS="DB_TYPE=postgresdb|N8N_ENCRYPTION_KEY=secret"') -Record $from031 -Made (New-Made) -StopShortcut `
    -ExpectInLog @('(?s)docker stop -t 40 flows.*docker compose up -d')
Test-Case -Name 'compose-own-key' -InstallArgs ($ownServer + '/FAKESETTINGS="DB_TYPE=postgresdb|N8N_ENCRYPTION_KEY_FILE=/run/secrets/key"') @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @('(?s)docker compose stop.*docker compose up -d')
# The data can be in a folder of Windows. No volume is made then, and .env has a name for it all the same, as compose.yml needs one.
$inWindows = '/FAKEMOUNT="bind|/home/node/.n8n|D:\n8n"'
Test-Case -Name 'old-docker-folder' -InstallArgs ($dockerData + $inWindows) -Record $from031 -Made (New-Made) -StopShortcut `
    -ExpectInLog (@("(?s)$(Get-Backup '2\.46\.6-' ($copiesFrom -f 'flows')).*docker compose up -d", '\r?\n +D:\\n8n\r?\n') + (Get-EnvLines 'DATA_VOLUME=flows_data')) -ExpectNotInLog @('docker volume create')

# Files that workflows wrote for people are only in the old container. They go into the folder that the Start menu opens.
Test-Case -Name 'old-docker-files' -InstallArgs $dockerData -Record $from031 -Made (New-Made @{ innerfiles = '1' }) -StopShortcut `
    -ExpectInLog @("(?s)$($aside -f 'flows').*docker cp flows-before-update:/home/node/\.n8n-files/\. `"[^`"]*\\local-files`".*docker compose up -d")
Test-Case -Name 'old-docker-files-back' -InstallArgs ($dockerData + $cannotStart) -Record $from031 -Made (New-Made @{ innerfiles = '1' }) -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.46\.6.*would delete [^\r\n]*\\local-files")

# The container can have a volume at that place. Windows cannot open a volume, so the Start menu has no entry for it.
Test-Case -Name 'old-docker-files-volume' -InstallArgs ($dockerData + '/FAKEMOUNT="volume|/home/node/.n8n|flows_data;volume|/home/node/.n8n-files|flows_files"') -Record $from031 -Made (New-Made) -StopShortcut -NoFilesShortcut `
    -ExpectInLog @($readme + '\nWorkflows can read and write files in the Docker volume "flows_files"\.\r?\nPath in n8n: /home/node/\.n8n-files\r?\nTo view the files, open Docker Desktop and select Volumes\.\r?\n') `
    -ExpectNotInLog @('docker cp [^\r\n]*\.n8n-files', 'files in the folder "n8n files" \(Start menu\)')

# Docker starts some containers by itself, also ones that were stopped. While the old one is set aside, that must not happen.
$always = New-Made @{ restart = 'always' }
$keepsStill = 'n8n-installer\.ini: change_restart=always\r?\n.*docker rename flows flows-before-update.*docker update --restart=no flows-before-update'
Test-Case -Name 'old-docker-always' -InstallArgs $dockerData -Record $from031 -Made $always -StopShortcut -ExpectInLog @("(?s)$keepsStill.*docker compose up -d.*docker rm flows-before-update")
Test-Case -Name 'old-docker-always-back' -InstallArgs ($dockerData + $cannotStart) -Record $from031 -Made $always -ExpectExit 3 `
    -ExpectInLog @("(?s)$keepsStill.*== Rolling back.*$($back -f 'flows').*docker update --restart=always flows\b.*docker start flows")

# Settings that allow extra modules only work when n8n runs Code nodes itself. Then there is no container for them, now and later.
$pythonInside = 'Python is not available in Code nodes because the task runner is set to internal mode \(N8N_RUNNERS_MODE=internal in \.env\)\.'
Test-Case -Name 'old-docker-code-inside' -InstallArgs $dockerData -Record $from031 -Made (New-Made @{ codenodes = 'inside' }) -StopShortcut `
    -ExpectInLog @('docker-pull\.ps1" -Version 2\.50\.18 [^\r\n]* -NoRunner', (($writes -f 'flows', 'after') + ' -NoRunner'), "(?s)\nThe last page: .*$pythonInside") `
    -ExpectNotInLog @('(?s)--- compose\.yml would contain:(?:(?!--- end of ).)*?\n  runners:', 'does not provide a task runner image')
$inside = Get-InFolder '2.46.6'
$inside.DotEnv += "N8N_RUNNERS_MODE=internal`r`n"
Test-Case -Name 'compose-code-inside' -InstallArgs $dockerData @inside -StopShortcut -Left @('.env') `
    -ExpectInLog @('docker-pull\.ps1" -Version 2\.50\.18 [^\r\n]* -NoRunner', "(?s)\nThe last page: .*$pythonInside", ($readme + 'Python\s+is\s+not\s+available,\s+because\s+N8N_RUNNERS_MODE\s+is\s+set\s+to\s+internal\s+in\s+the\s+settings\s+file\.')) -ExpectNotInLog @($codeInDocker, '(?s)--- compose\.yml would contain:(?:(?!--- end of ).)*?\n  runners:')
# n8n v1 has no container for them, so the files that the backup gets do not have one either.
Test-Case -Name 'old-docker-1' -InstallArgs $dockerData -Record $from031 -Made (New-Made @{ version = '1.123.4' }) -StopShortcut `
    -ExpectInLog (@("(?s)$($writes -f 'flows', 'before') -NoRunner -Files\r?\n.*$($writes -f 'flows', 'after')\r?\n") + (Get-EnvLines 'N8N_VERSION=2.50.18'))

# When n8n ran them in a container of their own until now, that one goes.
Test-Case -Name 'compose-code-moves-inside' -InstallArgs $dockerData @inside -StopShortcut -Left @('.env') -ExpectInLog @('(?s)docker compose stop.*docker rm -f -v flows-runners-1".*would write [^\r\n]*\\compose\.yml')

# A container that a person made is taken over with its volume, port and time zone, whatever is on the pages.
$ofMine = New-Made @{ port = '80'; ip = ''; version = '3.6.7' }
$mineIn = '/FAKEMOUNT="volume|/home/node/.n8n|mine_data"'
$asksForMine = '\? An n8n container named mine already exists\. It was not created by this installer\.'
$takeMine = $docker + @('/FAKEDATASIZE=480', '/DOCKERNAME=mine', '/FAKEANSWER=yes', $mineIn)
Test-Case -Name 'take-over' -InstallArgs $takeMine -Names $mine -Made $ofMine -StopShortcut `
    -ExpectInLog (@("(?s)$asksForMine.*$($readsIt -f 'mine')\r?\n.*Using the existing Docker volume mine_data\.\r?\n",
        '\r?\nThe existing container mine is migrated to Docker Compose\.\r?\nWorkflows, credentials and settings are preserved\.\r?\nIf n8n is running, it is stopped first\.\r?\n\r?\nBackup:',
        "(?s)docker stop -t 40 mine.*$(Get-Backup '3\.6\.7-' ($copiesFrom -f 'mine')).*$($aside -f 'mine').*$bothGoIn.*docker compose up -d.*docker rm mine-before-update") +
        (Get-EnvLines @('CONTAINER_NAME=mine', 'DATA_VOLUME=mine_data', 'HOST_PORT=80', 'HOST_IP=', 'GENERIC_TIMEZONE=America/New_York', 'N8N_VERSION=3.6.8'))) `
    -ExpectNotInLog @('DATA_VOLUME=n8n_data', 'docker volume rm')
# When it is cut off, the folder has to look as if Setup had installed that container, so that the next run goes on with it.
Test-Case -Name 'take-over-mark' -InstallArgs $takeMine -Names $mine -Made $ofMine -StopShortcut `
    -ExpectInLog @(("(?s)n8n-installer\.ini: method=docker\r?\n[^\r\n]*docker_name=mine\r?\n[^\r\n]*docker_volume=mine_data\r?\n[^\r\n]*port=80\r?\n[^\r\n]*lan=1\r?\n[^\r\n]*n8n_version=3\.6\.7\r?\n" + (Get-Mark 'install' '3\.6\.7')))
Test-Case -Name 'take-over-no' -InstallArgs ($docker + '/DOCKERNAME=mine') -Names $mine -Made $ofMine -ExpectExit 1 -ExpectInLog @("(?s)$asksForMine.*-> 0") -ExpectNotInLog @('docker-settings')
Test-Case -Name 'take-over-no-volume' -InstallArgs ($takeMine[0..5] + '/FAKEMOUNT=') -Names $mine -Made $ofMine -StopShortcut `
    -ExpectInLog (@(($isCopied -f 'n8n_data'), "(?s)docker stop -t 40 mine.*$($intoVolume -f 'mine', 'n8n_data').*docker compose up -d.*docker rm mine-before-update") + (Get-EnvLines @('CONTAINER_NAME=mine', 'DATA_VOLUME=n8n_data')))
Test-Case -Name 'take-over-unreadable' -InstallArgs $takeMine -Names $mine -Made (New-Made @{ state = 'error'; problem = 'The data folder /home/ken/files is in the Linux file system and cannot be used by Setup.' }) -ExpectExit 1 `
    -ExpectInLog @(($cannotMove -f 'mine') + 'The data folder /home/ken/files is in the Linux file system and cannot be used by Setup\.\r?\n') -ExpectNotInLog @('docker-pull')
# Its data can be in a folder of Windows. The name for the volume is one that nobody uses then.
Test-Case -Name 'take-over-folder' -InstallArgs ($takeMine[0..5] + $inWindows) -Names ($mine + @{ 'volume n8n_data' = @{ state = 'data'; next = 'n8n_data_2' } }) -Made $ofMine -StopShortcut `
    -ExpectInLog (@('Using the existing data folder D:\\n8n\.\r?\n') + (Get-EnvLines 'DATA_VOLUME=n8n_data_2')) -ExpectNotInLog @('docker volume create')
# In Express nobody has typed a port. The one that Setup suggested, because the usual one is in use, makes room for the container's.
Test-Case -Name 'take-over-express' -InstallArgs ($docker[1..2] + @('/FAKEDATASIZE=480', '/FAKECHOICE=express', '/FAKEUSEDPORTS=5678', '/FAKEANSWER=yes')) -Names @{ 'container n8n' = @{ state = 'n8n'; next = 'n8n-2' } } `
    -Made (New-Made @{ port = '5678' }) -StopShortcut -ExpectInLog (@('\? An n8n container named n8n already exists\.') + (Get-EnvLines @('CONTAINER_NAME=n8n', 'HOST_PORT=5678')))
# Settings that an uninstall left in the folder belong to another n8n.
Test-Case -Name 'take-over-kept-settings' -InstallArgs $takeMine -Names $mine -Made $ofMine -DotEnv (New-Settings -from $dotEnv) -PreCreate @('compose.override.yml') -StopShortcut -Left @('.env', 'compose.override.yml') `
    -ExpectInLog @("(?s)$($aside -f 'mine').*would rename [^\r\n]*\\\.env to [^\r\n]*\\\.env\.old\r?\n.*would rename [^\r\n]*\\compose\.override\.yml to [^\r\n]*\\compose\.override\.yml\.old\r?\n.*$bothGoIn",
        '(?s)\nThe last page: .*The settings of the previous installation were saved as \.env\.old and compose\.override\.yml\.old\.')
# Somebody's own compose.yml has made it. That file does not count any more.
Test-Case -Name 'take-over-compose' -InstallArgs $takeMine -Names $mine -Made (New-Made @{ folder = 'C:\n8n-docker' }) -StopShortcut `
    -ExpectInLog @('(?s)\nThe last page: .*n8n was previously started with the Docker Compose file in C:\\n8n-docker\. It now uses the Docker Compose file in [^\r\n]*\\take-over-compose\. Do not use the previous file to start n8n\.')

# "docker run --rm", as n8n's own guide has it: Docker deletes the container as soon as it stops. So nothing of it can come back, and
# what it alone has is taken out before.
$once = New-Made @{ temporary = '1'; restart = 'no'; innerfiles = '1' }
$ofOnce = "docker cp mine:/home/node/\.n8n-files/\. `"[^`"]*\\local-files`".*docker stop -t 40 mine.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f '[^"]+'))"
Test-Case -Name 'take-over-rm' -InstallArgs $takeMine -Names $mine -Made $once -StopShortcut `
    -ExpectInLog @("(?s)$ofOnce.*$bothGoIn.*docker compose up -d", 'docker create --network none [^\r\n]*-v "mine_data:/home/node/\.n8n" ') `
    -ExpectNotInLog @('docker rename', 'docker update', 'docker rm mine', 'n8n-installer\.ini: change=')
Test-Case -Name 'take-over-rm-back' -InstallArgs ($takeMine + $cannotStart) -Names $mine -Made $once -ExpectExit 3 `
    -ExpectInLog @("(?s)$ofOnce.*docker compose up -d.*FAILED: n8n version 2\.50\.18 did not start\.\s+Error: The database is damaged\..*docker compose down.*docker\.exe cp - ",
        ('Docker deleted the previous container when it was stopped because it was created with --rm\. The data is unchanged\. To start n8n, run the previous docker command again\. ' +
            'The workflow files inside the container were copied to [^\r\n]*\\take-over-rm-back\\local-files\.\r?\n')) `
    -ExpectNotInLog @('docker start mine', 'docker volume rm', 'would delete [^\r\n]*\\local-files')
Test-Case -Name 'take-over-rm-backup-fails' -InstallArgs (($takeMine -ne '/FAKEANSWER=yes') + @('/FAKEANSWER=yes;no', $copyFails)) -Names $mine -Made $once -ExpectExit 3 -ExpectInLog @("FAILED: $noBackup n8n was stopped\. Start it manually\.\s+Error: $whyNot") -ExpectNotInLog @('docker start mine')
# Docker deletes a volume without a name together with it. So the container is paused while its data is copied, and it goes on when that does
# not work. One that the person has paused stays so.
$takeNoName = $takeMine[0..5] + ('/FAKEMOUNT="volume|/home/node/.n8n|' + ('0123456789abcdef' * 4) + '"')
$pausesIt = 'n8n-installer\.ini: change_paused=id-of-mine\r?\n.*docker pause mine'
$onceStops = "n8n-installer\.ini: change_copied=1\r?\n.*docker stop -t 40 mine.*docker compose up -d"
Test-Case -Name 'take-over-rm-no-name' -InstallArgs $takeNoName -Names $mine -Made $once -StopShortcut `
    -ExpectInLog @(($isCopied -f 'n8n_data'), "(?s)$pausesIt.*$(Get-Backup '2\.46\.6-' ($copiesFrom -f 'mine')).*$($intoVolume -f 'mine', 'n8n_data').*$bothGoIn.*$onceStops") `
    -ExpectNotInLog @('docker unpause', 'docker rename', 'docker rm mine', 'docker volume rm', 'n8n-installer\.ini: change=')
$copyIsFull = @('/FAKEFAIL="tar -xf"', '/FAKETOOLSAID="No space left on device"')
$notCopied = Get-LastMessage 'Installation failed' 'The data could not be copied to Docker\.\r?\n\r?\nNo changes were made\.\r?\n\r?\nBackup: [^\r\n]*\r?\n\r?\nError: No space left on device\.'
Test-Case -Name 'take-over-rm-copy-fails' -InstallArgs ($takeNoName + $copyIsFull) -DryRunSwitch '/DRYRUN=fail' -Names $mine -Made $once -ExpectExit 3 `
    -ExpectInLog @("(?s)$pausesIt.*tar -xf.*FAILED: .*docker unpause id-of-mine.*docker volume rm n8n_data", $notCopied) -ExpectNotInLog @('docker stop')
$isPaused = New-Made @{ temporary = '1'; restart = 'no'; paused = '1' }
Test-Case -Name 'take-over-rm-paused-by-user' -InstallArgs ($takeNoName + $copyIsFull) -DryRunSwitch '/DRYRUN=fail' -Names $mine -Made $isPaused -ExpectExit 3 `
    -ExpectInLog @("(?s)tar -xf.*FAILED: .*docker volume rm n8n_data", $notCopied) -ExpectNotInLog @('docker pause', 'docker unpause', 'change_paused')
Test-Case -Name 'take-over-rm-no-name-back' -InstallArgs ($takeNoName + $cannotStart) -Names $mine -Made $isPaused -ExpectExit 3 `
    -ExpectInLog @("(?s)$onceStops.*docker compose down.*docker\.exe cp - ",
        'Docker deleted the previous container when it was stopped because it was created with --rm\. Its data is in the Docker volume "n8n_data"\. To use it, run Setup again\.\r?\n') `
    -ExpectNotInLog @('docker volume rm', 'The data is unchanged')
# Setup was cut off while it copied. So the container is still paused, and the volume has only a part of the data.
Test-Case -Name 'take-over-rm-cut-off' -InstallArgs $takeNoName -Record @{ change_paused = 'id-of-mine'; change_volume = 'n8n_data' } -Names ($mine + @{ 'volume n8n_data' = @{ state = 'data'; next = 'n8n_data_2' } }) -Made $isPaused -StopShortcut `
    -ExpectInLog @('\n  The last installation was interrupted\. The container mine is paused\.\r?\n', "(?s)docker volume rm n8n_data.*$($intoVolume -f 'mine', 'n8n_data').*$onceStops") `
    -ExpectNotInLog @('docker pause', 'docker unpause', 'Existing n8n data was found')
# It does not start with Docker Desktop, before and after, so nothing says that it does.
$inContainer = $readme + '\nn8n runs in the Docker container "{0}"\.\r?\n{1}\r?\n'
Test-Case -Name 'take-over-rm-restart' -InstallArgs $takeMine -Names $mine -Made $once -StopShortcut -ExpectInLog @($inContainer -f 'mine', 'The container does not start automatically with Docker Desktop\.') `
    -ExpectNotInLog @('starts automatically with Docker Desktop', 'starts\s+automatically\s+with\s+Docker\s+Desktop')
Test-Case -Name 'old-docker-restart' -InstallArgs $dockerData -Record $from031 -Made (New-Made) -StopShortcut -ExpectInLog @($inContainer -f 'flows', 'The container starts automatically with Docker Desktop\.')

# An update of an old container was cut off. What it was made with is read from the container that was set aside, or, when that one is
# gone, comes from the backup. When Setup has to go back, the files of Docker Compose go.
$cutOld = @{ Record = ($from031 + $cutMark + @{ change_method = 'docker'; change_container = 'flows-before-update'; change_restart = 'always' }); DotEnv = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' } -from $dotEnv)
    PreCreate = $ownFiles + 'compose.override.yml' }
$cutOld.Record.compose_sha256 = $ofTest; $cutOld.Record.runners_sha256 = $ofTest
if (-not $Only -or 'cut-old-docker' -match $Only) { New-Backup 'cut-old-docker' $firstTry }
Test-Case -Name 'cut-old-docker' -InstallArgs $dockerData @cutOld -Made (New-Made) -StopShortcut -Left @('.env', 'backups', 'compose.override.yml') `
    -ExpectInLog @(("(?s)$($writes -f 'flows-before-update', 'before') -Files -RestartRule always\r?\n.*$doesItAgain.*$($writes -f 'flows-before-update', 'after') -RestartRule always\r?\n.*docker compose stop.*$(Get-Mark 'install' '2\.46\.6' $firstTry)" +
            ".*n8n-installer\.ini: change_container=flows-before-update.*n8n-installer\.ini: change_restart=always.*$bothGoIn.*docker compose up -d.*docker rm flows-before-update")) `
    -ExpectNotInLog @('docker rename', 'docker update')
if (-not $Only -or 'cut-old-docker-back' -match $Only) { New-Backup 'cut-old-docker-back' $firstTry }
Test-Case -Name 'cut-old-docker-back' -InstallArgs ($dockerData + $cannotStart) @cutOld -Made (New-Made) -ExpectExit 3 `
    -ExpectInLog @("(?s)docker compose down.*would delete [^\r\n]*\\\.env\r?\n.*$($back -f 'flows').*docker update --restart=always flows\b.*docker start flows",
        'would delete [^\r\n]*\\compose\.yml\r?\n', 'would delete [^\r\n]*\\compose\.override\.yml\r?\n') -ExpectNotInLog @('would put back [^\r\n]*\\(\.env|compose\.yml)\r?\n')
# It was cut off before the files were there, and since then somebody has deleted the container. The backup has its settings.
$cutBefore = @{ Record = ($from031 + $cutMark + @{ change_method = 'docker'; change_container = 'flows-before-update' }) }
if (-not $Only -or 'cut-old-docker-gone' -match $Only) { New-Backup 'cut-old-docker-gone' $firstTry; Set-Content -Path (Join-Path $work "cut-old-docker-gone\backups\$firstTry\settings\compose.override.yml") -Value 'before' }
Test-Case -Name 'cut-old-docker-gone' -InstallArgs $dockerData @cutBefore -Made @{ container = @{ state = 'none' } } -StopShortcut -Left @('backups') `
    -ExpectInLog @(("(?s)$doesItAgain.*docker-pull\.ps1.*would copy [^\r\n]*\\backups\\$firstTry\\settings\\\.env to [^\r\n]*\\cut-old-docker-gone\\\.env\r?\n" +
            ".*would copy [^\r\n]*\\backups\\$firstTry\\settings\\compose\.override\.yml to [^\r\n]*\\cut-old-docker-gone\\compose\.override\.yml\r?\n.*docker compose up -d")) `
    -ExpectNotInLog @('docker-settings\.ps1', 'would run: [^\r\n]*docker (compose )?stop', 'docker rename')

# In a folder of its own the new n8n is started without its window, and stopped again. /FAKENUMBER= is its version here too.
$folderUpdate = $again + '/FAKENUMBER=2.50.17'
$withStart = $n8nFiles + 'start-n8n.cmd'
$ofOwnFolder = @{ Record = $inFolder; PreCreate = $withStart; N8nThere = '2.46.6'; KeepInFolder = $withStart }
$checksStart = "== Verifying n8n version 2\.50\.17\.\.\.\r?\n.*$hasStarted"
$oldStarts = "== Starting n8n version 2\.46\.6\.\.\.\r?\n.*$hasStarted"
$n8nBack = ('\.npmrc', 'package\.json', 'package-lock\.json', 'node_modules' | ForEach-Object { Get-Rename "$_\.old" $_ }) -join '.*'
$unpacked = "== Restoring data\.\.\.\r?\n +[^\r\n]*\\\.n8n\r?\n.*would move everything in [^\r\n]*\\\.n8n to [^\r\n]*\\\.n8n\.old\r?\n.*\\tar\.exe`"? -xf - --strip-components 1 $($fromBackup -f $anyTime)"
$changedGone = Get-Deleted '\.n8n\.old'
Test-Case -Name 'back-folder' -InstallArgs ($folderUpdate + $cannotStart) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)$stopsHere.*== Creating a backup\.\.\..*$(Get-Mark 'install').*$n8nAside.*$n8nIn.*would write [^\r\n]*\\start-n8n\.cmd.*$checksStart.*FAILED: n8n version 2\.50\.17 did not start\.\s+Error: The database is damaged\.",
        "(?s)== Rolling back to n8n version 2\.46\.6.*$n8nBack.*$dataGoesBack.*$unpacked.*$oldStarts.*$changedGone.*would put back [^\r\n]*\\n8n-installer\.ini",
        (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17'))) `
    -ExpectNotInLog @($isDone, '(?s)== Rolling back.*npm\.cmd" install', '== Restarting n8n', 'would delete [^\r\n]*\\node_modules\.old', $nodeAside)
Test-Case -Name 'back-folder-new-node' -InstallArgs (@('/METHOD=folder', '/FAKEFOLDERNODE=22.24.0', '/FAKENUMBER=2.50.17') + $cannotStart) -Record @{ method = 'folder'; installer_version = '0.3.1'; port = '5678' } `
    -PreCreate $withStart -N8nThere '2.46.6' -KeepInFolder $withStart -ExpectExit 3 `
    -ExpectInLog @("(?s)$nodeAside.*$n8nAside.*$nodeIn.*$n8nIn.*$checksStart.*== Rolling back to n8n version 2\.46\.6.*$n8nBack.*$(Get-Rename 'node\.old' 'node').*$unpacked.*$oldStarts",
        (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17')))
# Another program holds on to a file, so the new files and the old ones cannot change places. The old n8n starts first. Then what this run has
# brought is deleted, as that takes a while, and what cannot be deleted is named.
$ofNode22 = @{ Record = @{ method = 'folder'; installer_version = '0.3.1'; port = '5678' }; PreCreate = $withStart; N8nThere = '2.46.6'; KeepInFolder = $withStart }
$node22Update = @('/METHOD=folder', '/FAKEFOLDERNODE=22.24.0', '/FAKENUMBER=2.50.17')
$isHeld = '[^\r\n]*\\{0}\r?\n[^\r\n]+'
$notReplaced = 'The existing n8n files could not be replaced\.\r?\n\r?\nRolled back to n8n version {0}\. ' + $dataIsBack +
    '\r?\n\r?\nClose any program that is using the folder, then run Setup again\.\r?\n\r?\nError:\r?\n' + ($isHeld -f 'node_modules')
Test-Case -Name 'back-folder-held' -InstallArgs ($node22Update + '/FAKEHELD=node_modules') @ofNode22 -ExpectExit 3 `
    -ExpectInLog @("(?s)$nodeAside.*Checking which program is using the files\.\.\.\r?\n.*\? The existing n8n files could not be replaced\.\s+Close any program that is using the folder, then click Try again\.\s+Error:\r?\n$($isHeld -f 'node_modules')  -> Cancel\r?\n.*== Rolling back to n8n version 2\.46\.6.*$(Get-Rename 'node\.old' 'node').*$oldStarts.*$(Get-Deleted $newNode, 'n8n-update')",
        (Get-LastMessage 'Installation failed' ($notReplaced -f '2\.46\.6'))) -ExpectNotInLog @('would delete [^\r\n]*\\(node|node_modules|package\.json|\.n8n)\r?\n')
Test-Case -Name 'back-folder-new-held' -InstallArgs ($node22Update + '/FAKEHELD=node-v24.x-win-x64') @ofNode22 -ExpectExit 3 `
    -ExpectInLog @("(?s)$nodeAside.*$n8nAside.*== Rolling back to n8n version 2\.46\.6.*$n8nBack.*$(Get-Rename 'node\.old' 'node').*$oldStarts.*$(Get-Deleted 'n8n-update')",
        (Get-LastMessage 'Installation failed' ("The new n8n files could not be moved to the installation folder\.\s+Rolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\n" +
            'Close any program that is using the folder, then run Setup again\.\r?\n\r?\nThe installed files were removed, except:\r?\n' + ($isHeld -f $newNode) + '\r?\n\r?\nError:\r?\n' + ($isHeld -f $newNode))))
# The new n8n works, but a file of the old one is held. That is said, and nothing goes back.
Test-Case -Name 'folder-update-old-held' -InstallArgs ($node22Update + '/FAKEHELD=node_modules.old') -Record $ofNode22.Record -PreCreate $withStart -N8nThere '2.46.6' `
    -ExpectInLog @("(?s)$isDone.*== Removing the previous version\.\.\.\r?\n.*Warning: Some files of the previous version could not be deleted:\r?\n\r?\n$($isHeld -f 'node_modules\.old')\r?\n.*\r?\nDone\.") -ExpectNotInLog @('Rolling back') -AfterUninstall $onlyDataLeft
# Parts of the old n8n were missing, and the new n8n has brought them. They were not there before, so they go again too.
$incomplete = $withStart -ne 'node\node.exe' -ne '.npmrc'
Test-Case -Name 'back-folder-incomplete' -InstallArgs (@('/METHOD=folder', '/FAKENUMBER=2.50.17') + $cannotStart) -Record $inFolder -PreCreate $incomplete -N8nThere '2.46.6' -KeepInFolder $incomplete -ExpectExit 3 `
    -ExpectInLog @("(?s)$nodeIn.*== Rolling back to n8n version 2\.46\.6.*$(Get-Deleted '\.npmrc').*$(Get-Rename 'node_modules\.old' 'node_modules').*$(Get-Deleted 'node').*$oldStarts")
# n8n ran before the update, so it is started again, with its window.
Test-Case -Name 'back-folder-n8n-ran' -InstallArgs ($folderUpdate + $cannotStart + $itRuns) -Record $inFolder -PreCreate $withStart -N8nThere '2.46.6' -ExpectExit 3 `
    -ExpectInLog @("(?s)would send Ctrl\+C to process 100 .*$oldStarts.*$changedGone.*== Restarting n8n\.\.\.",
        (Get-LastMessage 'Installation failed' (($didNotStart -f '2\.50\.17').Replace('to n8n version 2\.46\.6\.', 'to n8n version 2\.46\.6\. n8n was restarted\.'))))
Test-Case -Name 'back-folder-neither' -InstallArgs ($folderUpdate + @('/FAKESTART=failed;failed', $cannotStart[1])) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("n8n version 2\.50\.17 did not start\.\s+The rollback to n8n version 2\.46\.6 failed\.\s+$inTheBackup\r?\n\r?\nn8n did not start after the rollback\.\r?\n\r?\nError: The database is damaged\.")) `
    -ExpectNotInLog @($isDone, 'would put back [^\r\n]*\\n8n-installer\.ini', $changedGone)
Test-Case -Name 'back-folder-no-backup' -InstallArgs ($folderUpdate + $cannotStart + '/BACKUP=0') @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ('n8n version 2\.50\.17 did not start\.\r?\n\r?\nA rollback to n8n version 2\.46\.6 is not possible because there is no backup of the data\.\r?\n\r?\nError: The database is damaged\.')) `
    -ExpectNotInLog @($isDone, '== Restoring data', $n8nBack)
# There was no data before, so what the new n8n has made goes again.
Test-Case -Name 'back-folder-no-data' -InstallArgs ($folderUpdate + $cannotStart) -Record $inFolder -PreCreate ($withStart -ne '.n8n\database.sqlite') -N8nThere '2.46.6' -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.46\.6.*$n8nBack.*$oldStarts", (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17'))) -ExpectNotInLog @('\\tar\.exe', '== Creating a backup')
# What this run did to the PATH is undone too: the n8n command is put on it, or taken off it.
$putOnPath = '\(dry run\) would put [^\r\n]*\\bin on the PATH'
Test-Case -Name 'back-folder-on-path' -InstallArgs ($folderUpdate + $cannotStart + '/ADDPATH=1') @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)$putOnPath.*== Rolling back to n8n version 2\.46\.6.*would delete [^\r\n]*\\bin\\n8n\.cmd\r?\n.*$offPath")
$ofOneOnPath = $ofOwnFolder.Clone(); $ofOneOnPath.Record = $onPath; $ofOneOnPath.PreCreate = $withStart + 'bin\n8n.cmd'; $ofOneOnPath.KeepInFolder = $ofOneOnPath.PreCreate
Test-Case -Name 'back-folder-off-path' -InstallArgs ($folderUpdate + $cannotStart + '/ADDPATH=0') @ofOneOnPath -ExpectExit 3 `
    -ExpectInLog @("(?s)$offPath.*== Rolling back to n8n version 2\.46\.6.*would put back [^\r\n]*\\bin\\n8n\.cmd\r?\n.*$putOnPath")
# It works, so the old one goes, and the record gets the new Node.js.
Test-Case -Name 'back-folder-not-needed' -InstallArgs $folderUpdate @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$(Get-Mark 'install').*$n8nIn.*$checksStart.*== Creating the Read me file\.\.\..*$isDone.*$(Get-Deleted $n8nOld)") -ExpectNotInLog @('Rolling back')
# The backup does not work, so the old n8n stays, and what npm has made goes again.
Test-Case -Name 'back-folder-backup-fails' -InstallArgs ($folderUpdate + $copyFails) -Record $inFolder -PreCreate ($n8nFiles + 'n8n-update\package.json') -N8nThere '2.46.6' -ExpectExit 3 `
    -ExpectInLog @("(?s)FAILED: $noBackup\s+Error: $whyNot.*$(Get-Deleted 'n8n-update')") -ExpectNotInLog @('would rename', 'without its window', $stillThere)

# It runs, but it does not answer. When the person keeps it, it is stopped, because nobody can see that it runs.
$notYetHere = $notYet.Replace('2\.50\.18', '2\.50\.17')
Test-Case -Name 'start-folder-late' -InstallArgs ($folderUpdate + @('/FAKESTART=late', $migrates)) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @(("(?s)without its window.*$($notYetHere -f 4, 'Keep n8n version 2\.50\.17').*would stop it again.*$isDone"),
        '(?s)\nThe last page: .*n8n version 2\.50\.17 has not responded yet\. The first start after an update migrates the database and can take longer\.') -ExpectNotInLog @('Rolling back')
Test-Case -Name 'start-folder-late-back' -InstallArgs ($folderUpdate + @('/FAKESTART=late', $migrates, '/FAKEBUTTONS="Roll back to n8n version 2.46.6"')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)$($notYetHere -f 4, 'Roll back to n8n version 2\.46\.6').*would stop it again.*$n8nBack.*$unpacked.*$oldStarts", (Get-LastMessage 'Installation failed' "Rolled back to n8n version 2\.46\.6\. $dataIsBack"))
# Another program uses the port of n8n, or the next one, which n8n needs for its Code nodes.
$portHere = '\? Port 5678 is already in use\. n8n cannot start\.\s+Close the program that uses the port, then click Try again\.\s+-> {0}'
Test-Case -Name 'start-folder-port' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', '/FAKEBUTTONS="Try again"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$n8nIn.*$($portHere -f 'Try again').*$hasStarted.*$isDone") -ExpectNotInLog @('Rolling back')
Test-Case -Name 'start-folder-port-silent' -InstallArgs ($folderUpdate + '/FAKEPORTTAKEN=9') @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($portHere -f 'Continue without checking').*$isDone") -ExpectNotInLog @('Rolling back', 'without its window')
Test-Case -Name 'start-folder-port-back' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=9', '/FAKEBUTTONS="Roll back to n8n version 2.46.6"')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)$($portHere -f 'Roll back to n8n version 2\.46\.6').*$n8nBack.*would put back [^\r\n]*\\n8n-installer\.ini",
        (Get-LastMessage 'Installation failed' "Port 5678 is already in use\. n8n cannot start\.\s+Rolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\nClose the program that uses the port, then start n8n\.")) `
    -ExpectNotInLog @('without its window', '== Restoring data')

# --- closing the program that has the port of n8n ---------------------------
# /FAKEUSER= is the program (see port-program), and |admin behind its kind means that it runs as administrator. /FAKECLOSE="no|no|" is whether it has ended,
# each time that Setup has waited for it. The empty one and all that follow: it has.
$startBlocked = 'Port 5678 is already in use by Skype \(Skype\.exe\)\. n8n cannot start\.\s+'
$mayBeLost = 'Unsaved changes may be lost\.\s+'
$asks = '\? Port 5678 is already in use by {0}\. n8n cannot start\.\s+{1}Do you want to {2}\?\s+-> {3}'
$asksSkype = $asks -f 'Skype \(Skype\.exe\)', $mayBeLost, 'close Skype', 1
$tellsSkype = '== Closing Skype\.\.\.\r?\n.*would run: [^\r\n]*taskkill\.exe /PID \d+\r?\n'
$skypeGone = 'Skype \(Skype\.exe, process \d+\) was closed\.'
$stillRuns = '\? Skype \(Skype\.exe\) is still running\.\s+Save your changes and close Skype, then click Try again\. End task closes Skype without saving changes\.\s+-> {0}'
$box = '\? Port 5678 is already in use by {0}\. n8n cannot start\.\s+{1}, then click Try again\.\s+-> {2}'
$rollBack = '/FAKEBUTTONS="Roll back to n8n version 2.46.6"'
function Get-PortMessage([string]$by, [string]$closeIt) {
    return Get-LastMessage 'Installation failed' "Port 5678 is already in use by $by\. n8n cannot start\.\s+Rolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\n$closeIt, then start n8n\."
}
Test-Case -Name 'port-close-yes' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $skype, '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$asksSkype.*$tellsSkype.*$skypeGone.*$hasStarted.*$isDone") -ExpectNotInLog @('-> Try again', 'Rolling back', 'would end')
Test-Case -Name 'port-close-no' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=9', $skype, '/FAKEANSWER=no', $rollBack)) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)$($asks -f 'Skype \(Skype\.exe\)', $mayBeLost, 'close Skype', 0).*$($box -f 'Skype \(Skype\.exe\)', 'Close Skype', 'Roll back to n8n version 2\.46\.6').*$n8nBack", (Get-PortMessage 'Skype \(Skype\.exe\)' 'Close Skype')) `
    -ExpectNotInLog @('taskkill', 'without its window')
# Nobody is asked in a silent install, and nothing is closed.
Test-Case -Name 'port-close-silent' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=9', $skype, '/FAKESILENT=user')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($box -f 'Skype \(Skype\.exe\)', 'Close Skype', 'Continue without checking').*$isDone") -ExpectNotInLog @('Do you want to close', 'taskkill', 'Rolling back')
# The ones without a window: Ctrl+C first. Without a console, Windows ends the program, and the user has said Yes to that.
Test-Case -Name 'port-close-console' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', '/FAKEUSER="Python|C:\Python\python.exe|console"', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)Do you want to close Python\?\s+-> 1.*== Closing Python\.\.\.\r?\n.*would send Ctrl\+C to process \d+ \(C:\\Python\\python\.exe\)\r?\n.*Python \(python\.exe, process \d+\) was closed\..*$hasStarted") -ExpectNotInLog @('taskkill', 'would end')
Test-Case -Name 'port-close-background' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', '/FAKEUSER="|C:\tools\server.exe|background"', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)Do you want to close server\.exe\?\s+-> 1.*== Closing server\.exe\.\.\.\r?\n.*would end process \d+ \(C:\\tools\\server\.exe\)\r?\n.*server\.exe \(process \d+\) was closed\..*$hasStarted") -ExpectNotInLog @('taskkill', 'would send Ctrl\+C')
# A container, and another n8n
Test-Case -Name 'port-close-container' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $dockerHasIt, '/FAKEPORTUSER=web', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($asks -f 'web \(Docker container\)', '', 'stop the container web', 1).*== Stopping the container web\.\.\.\r?\n.*would run: [^\r\n]*docker stop web[^\r\n]*\r?\n.*The container web was stopped\..*$hasStarted") -ExpectNotInLog @('Rolling back', 'would end')
Test-Case -Name 'port-close-container-no' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=9', $dockerHasIt, '/FAKEPORTUSER=web', '/FAKEANSWER=no', $rollBack)) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @(($box -f 'web \(Docker container\)', 'Stop the container web', 'Roll back to n8n version 2\.46\.6'), (Get-PortMessage 'web \(Docker container\)' 'Stop the container web')) -ExpectNotInLog @('docker stop')
Test-Case -Name 'port-close-container-fails' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $dockerHasIt, '/FAKEPORTUSER=web', '/FAKEANSWER=yes', '/FAKEFAIL="stop web"', '/FAKETOOLSAID="Error response from daemon: cannot stop container"', '/FAKEBUTTONS="Cancel;Roll back to n8n version 2.46.6"')) `
    -DryRunSwitch '/DRYRUN=fail' @ofOwnFolder -ExpectExit 3 -ExpectInLog @('\? The container web could not be stopped\.\s+Stop the container web, then click Try again\.\s+Error response from daemon: cannot stop container\.\s+-> Cancel')
Invoke-WithOtherInstall @{ method = 'folder'; port = '5678' } {
    $itIs = "/FAKEUSER=`"node.exe|$work\other-install\node\node.exe|console`""
    Test-Case -Name 'port-close-n8n' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $itIs, '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
        -ExpectInLog @("(?s)\? Port 5678 is already in use by n8n \([^\r\n]*\\other-install\)\. n8n cannot start\.\s+Do you want to stop n8n in [^\r\n]*\\other-install\?\s+-> 1.*== Stopping n8n in [^\r\n]*\\other-install\.\.\.\r?\n.*would send Ctrl\+C to process \d+ [^\r\n]*\r?\n.*n8n in [^\r\n]*\\other-install was stopped\..*$hasStarted") `
        -ExpectNotInLog @('Unsaved changes')
}
Invoke-WithOtherInstall @{ method = 'docker'; port = '5678'; docker_name = 'n8n-2'; docker_volume = 'n8n_data_2' } {
    Test-Case -Name 'port-close-n8n-docker' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $dockerHasIt, '/FAKEPORTUSER=n8n-2', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
        -ExpectInLog @("(?s)Do you want to stop n8n in [^\r\n]*\\other-install\?\s+-> 1.*would run: [^\r\n]*docker stop -t 40 n8n-2[^\r\n]*\r?\n.*n8n in [^\r\n]*\\other-install was stopped\..*$hasStarted")
}
# What Setup does not close: a service, which Windows would start again, the programs of Docker and WSL2, and Windows itself. No question then.
function Get-NotClosed([string]$by, [string]$closeIt, [string[]]$fakes) {
    return $ofOwnFolder + @{
        InstallArgs = $folderUpdate + $fakes + @('/FAKEPORTTAKEN=9', '/FAKEANSWER=yes', $rollBack); ExpectExit = 3
        ExpectInLog = ($box -f $by, $closeIt, 'Roll back to n8n version 2\.46\.6'), (Get-PortMessage $by $closeIt)
        ExpectNotInLog = 'Do you want to', 'taskkill', 'docker stop', 'would send Ctrl\+C', 'would end'
    }
}
$aService = 'World Wide Web Publishing Service|C:\Windows\System32\svchost.exe|service'
$case = Get-NotClosed 'World Wide Web Publishing Service \(Windows service\)' 'Stop the service World Wide Web Publishing Service' @("/FAKEUSER=`"$aService`"")
Test-Case -Name 'port-close-service' @case
$case = Get-NotClosed 'Docker Desktop \(com\.docker\.backend\.exe\)' 'Stop the container that uses the port' @($dockerHasIt, '/FAKEPORTUSERMSG="No response within 15 seconds."')
Test-Case -Name 'port-close-docker-itself' @case
$case = Get-NotClosed 'Ubuntu \(WSL2\)' 'Stop the program in Ubuntu that uses the port' @($linuxHasIt, '/FAKEPORTUSER=Ubuntu')
Test-Case -Name 'port-close-wsl' @case
$case = Get-NotClosed 'WSL2 \(wslrelay\.exe\)' 'Stop the program in WSL2 that uses the port' @($linuxHasIt)
Test-Case -Name 'port-close-wsl-unknown' @case
$case = Get-NotClosed 'Windows Explorer \(explorer\.exe\)' 'Close all File Explorer windows' @('/FAKEUSER="Windows Explorer|C:\Windows\explorer.exe|explorer"')
Test-Case -Name 'port-close-explorer' @case
$case = Get-NotClosed 'port forwarding to 172\.20\.1\.2:5679' 'Remove the port forwarding' @('/FAKEUSER="IP Helper|C:\Windows\System32\svchost.exe|service"', '/FAKENETSH="0.0.0.0 5678 172.20.1.2 5679"')
Test-Case -Name 'port-close-forwarding' @case
$case = Get-NotClosed 'Windows \(System\)' 'Close the program that uses the port' @('/FAKEUSER="||system"')
Test-Case -Name 'port-close-windows' @case
$case = Get-NotClosed 'Skype \(Skype\.exe\) and World Wide Web Publishing Service \(Windows service\)' 'Close Skype and stop the service World Wide Web Publishing Service' @("/FAKEUSER=`"Skype|C:\Skype\Skype.exe|window;$aService`"")
Test-Case -Name 'port-close-one-not' @case
# It asks about its unsaved changes itself, and the user is not done with that after 30 seconds.
Test-Case -Name 'port-close-stays' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $skype, '/FAKEANSWER=yes', '/FAKECLOSE="no|no|"', '/FAKEBUTTONS="Try again;End task"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$tellsSkype.*$($stillRuns -f 'Try again').*$tellsSkype.*$($stillRuns -f 'End task').*would end process \d+ \(C:\\Skype\\Skype\.exe\)\r?\n.*$skypeGone.*$hasStarted")
Test-Case -Name 'port-close-stays-cancel' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=9', $skype, '/FAKEANSWER=yes', '/FAKECLOSE="no|"', '/FAKEBUTTONS="Cancel;Roll back to n8n version 2.46.6"')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)$($stillRuns -f 'Cancel').*$($box -f 'Skype \(Skype\.exe\)', 'Close Skype', 'Roll back to n8n version 2\.46\.6')") -ExpectNotInLog @('would end', $skypeGone)
# It runs as administrator, so Windows prompts for that.
$skypeAdmin = '/FAKEUSER="Skype|C:\Skype\Skype.exe|window|admin"'
$needsAdmin = 'Closing Skype requires administrator rights\.\s+'
$closeDeclined = '\? Skype was not closed because administrator rights were not granted\.\s+Click Try again, then click Yes when Windows prompts for permission\.\s+-> {0}'
Test-Case -Name 'port-close-admin' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $skypeAdmin, '/FAKEADMIN=', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)\? $startBlocked$mayBeLost$needsAdmin`Do you want to close Skype\?\s+-> 1.*as administrator: \(taskkill /PID \d+\)\r?\n.*$skypeGone.*$hasStarted")
Test-Case -Name 'port-close-admin-no' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $skypeAdmin, '/FAKEADMIN="no|"', '/FAKEANSWER=yes', '/FAKEBUTTONS="Try again"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)as administrator: \(taskkill /PID \d+\)\r?\n.*$($closeDeclined -f 'Try again').*as administrator: \(taskkill /PID \d+\)\r?\n.*$skypeGone.*$hasStarted")
Test-Case -Name 'port-close-admin-stays' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', $skypeAdmin, '/FAKEADMIN=', '/FAKEANSWER=yes', '/FAKECLOSE="no|"', '/FAKEBUTTONS="End task"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)as administrator: \(taskkill /PID \d+\)\r?\n.*$($stillRuns -f 'End task').*as administrator: \(taskkill /F /PID \d+\)\r?\n.*$skypeGone.*$hasStarted")
# In a silent install nobody would see that prompt.
Test-Case -Name 'port-close-admin-silent' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=9', $skypeAdmin, '/FAKEANSWER=yes', '/FAKESILENT=user')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @(($box -f 'Skype \(Skype\.exe\)', 'Close Skype', 'Continue without checking')) -ExpectNotInLog @('as administrator: ', 'Do you want to close')
# A program in a window of the command line gets a Ctrl+C, also with administrator rights. PowerShell sends it, and when that is not possible, the program is ended.
Test-Case -Name 'port-close-admin-console' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', '/FAKEUSER="Python|C:\Python\python.exe|console|admin"', '/FAKEADMIN=', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @('(?m)as administrator: \(powershell -NoProfile -NonInteractive -Command "[^"\r\n]*foreach \(\$id in 1234\)[^"\r\n]*GenerateConsoleCtrlEvent[^"\r\n]*" \|\| taskkill /F /PID 1234\)\s*$', 'Python \(python\.exe, process 1234\) was closed\.')
Test-Case -Name 'port-close-two' -InstallArgs ($folderUpdate + @('/FAKEPORTTAKEN=1', '/FAKEUSER="Skype|C:\Skype\Skype.exe|window;Python|C:\Python\python.exe|console"', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($asks -f 'Skype \(Skype\.exe\) and Python \(python\.exe\)', $mayBeLost, 'close Skype and Python', 1).*== Closing Skype and Python\.\.\.\r?\n.*$skypeGone\r?\n.*Python \(python\.exe, process \d+\) was closed\..*$hasStarted")
# In Docker the new n8n has not been started either.
Test-Case -Name 'port-close-docker-yes' -InstallArgs ($dockerData + @('/FAKEPORTTAKEN=1', $skype, '/FAKEANSWER=yes')) @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @("(?s)\? Port 5685 is already in use by Skype \(Skype\.exe\)\. n8n cannot start\.\s+$mayBeLost`Do you want to close Skype\?\s+-> 1.*$skypeGone.*docker compose up -d") -ExpectNotInLog @('Rolling back')

# An update was cut off. The n8n that worked has .old behind its names, when it had got that far. What the unfinished one has made goes.
$again24 = 'A previous installation in this folder was interrupted\. Node\.js and n8n are reinstalled\. Workflows and settings are preserved\.'
$cutInFolder = @{ Record = $inFolder + $cutMark; PreCreate = $withStart + $oldFiles; N8nThere = '2.50.17' }
if (-not $Only -or 'cut-folder' -match $Only) { New-Backup 'cut-folder' $firstTry }
Test-Case -Name 'cut-folder' -InstallArgs $folderUpdate @cutInFolder `
    -ExpectInLog @("(?s)$doesItAgain.*$again24.*$($runsNpm -f $newNode).*$stopsHere.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-Mark 'install' '2\.46\.6' $firstTry).*$(Get-Deleted (@('node') + $n8nParts)).*$nodeIn.*$n8nIn.*$checksStart.*$isDone.*$(Get-Deleted (@('node\.old') + $n8nOld))", $firstIsNamed) `
    -ExpectNotInLog @('Rolling back', $nodeAside, $n8nAside, "(?s)$(Get-Deleted 'node\.old').*SHASUMS256") `
    -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'backups' }
if (-not $Only -or 'cut-folder-early' -match $Only) { New-Backup 'cut-folder-early' $firstTry }
Test-Case -Name 'cut-folder-early' -InstallArgs $folderUpdate -Record $cutInFolder.Record -PreCreate $n8nFiles -N8nThere '2.46.6' `
    -ExpectInLog @("(?s)$again24.*$($runsNpm -f $newNode).*$stopsHere.*$nodeAside.*$n8nAside.*$nodeIn.*$n8nIn.*$isDone") -ExpectNotInLog @('Rolling back') -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'backups' }
if (-not $Only -or 'cut-folder-back' -match $Only) { New-Backup 'cut-folder-back' $firstTry }
Test-Case -Name 'cut-folder-back' -InstallArgs ($folderUpdate + $cannotStart) @cutInFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.46\.6.*would put back [^\r\n]*\\start-n8n\.cmd.*$n8nBack.*$(Get-Rename 'node\.old' 'node').*\\tar\.exe`"? -xf - --strip-components 1 $($fromBackup -f '2026-12-21_06-40').*$oldStarts.*would put back [^\r\n]*\\n8n-installer\.ini",
        (Get-LastMessage 'Installation failed' ('n8n version 2\.50\.17 did not start\.\s+Rolled back to n8n version 2\.46\.6\. ' + ($sinceThen -f '2\.50\.17-') + '\r?\n\r?\nError: The database is damaged\.')))
# npm fails this time. The n8n of the last try has all its parts and may have run, and going back to the one before would take the
# data back to that day too. So nothing is touched, and the next run can finish it.
if (-not $Only -or 'cut-folder-npm-fails' -match $Only) { New-Backup 'cut-folder-npm-fails' $firstTry }
Test-Case -Name 'cut-folder-npm-fails' -InstallArgs $folderUpdate @cutInFolder -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)npm\.cmd`" install.*FAILED: n8n could not be installed", (Get-LastMessage 'Installation failed' "$npmFailed\r?\n\r?\nThe last update is still incomplete\. Run Setup again to complete it\.\r?\n\r?\n$pretended")) `
    -ExpectNotInLog @($stopsHere, $stillThere, 'would rename', $isDone)
# The computer went off while the names changed: the new n8n has never run. So when npm fails, the old one gets its names back.
# What somebody has added to n8n in package.json comes from the one with .old then.
if (-not $Only -or 'cut-folder-between' -match $Only) { New-Backup 'cut-folder-between' $firstTry }
Test-Case -Name 'cut-folder-between' -InstallArgs $folderUpdate -Record $cutInFolder.Record -PreCreate (@('node\node.exe', '.n8n\database.sqlite') + $oldFiles) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)would copy [^\r\n]*\\package\.json\.old to [^\r\n]*\\n8n-update\\package\.json\r?\n.*FAILED: n8n could not be installed\..*$n8nBack.*$(Get-Deleted 'node').*$(Get-Rename 'node\.old' 'node').*$isDone", (Get-LastMessage 'Installation failed' "$npmFailed\r?\n\r?\n$stillThere\r?\n\r?\n$pretended")) `
    -ExpectNotInLog @($stopsHere, 'is still incomplete')
$cutInFolder.Record.change_data = $firstTry
if (-not $Only -or 'cut-folder-data' -match $Only) { New-Backup 'cut-folder-data' $firstTry }
Test-Case -Name 'cut-folder-data' -InstallArgs $folderUpdate @cutInFolder `
    -ExpectInLog @(("(?s)$stopsHere.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*== Restoring data.*\\tar\.exe`"? -xf - --strip-components 1 $($fromBackup -f '2026-12-21_06-40').*$changedGone" +
            ".*$(Get-Mark 'install' '2\.46\.6' $firstTry).*$checksStart.*$isDone"),
        '(?s)\nThe last page: .*The interrupted restore was completed first\. The data is from the backup of December 21, 2026, 06:40\.') `
    -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'backups' }

# For the user account npm puts the new n8n in the place of the old one, so npm brings the old one back too.
$accountUpdate = $account + '/FAKENUMBER=2.50.17'
$ofAccount = @{ Record = @{ method = 'global'; port = '5678'; n8n_version = '2.46.6' }; PreCreate = @('start-n8n.cmd'); KeepInFolder = @('start-n8n.cmd') }
# Only when npm has brought the new n8n is its version in the record too.
$cutInNpm = $cutMark.Clone(); $cutInNpm.Remove('change_to')
$cutForAccount = @{ Record = $ofAccount.Record + $cutInNpm; PreCreate = $ofAccount.PreCreate }
$npmGets = 'npm install -g n8n@2 --allow-scripts=sqlite3 --no-fund'
$npmBrings = 'npm install -g n8n@2\.46\.6 --allow-scripts=sqlite3 --prefer-offline --no-fund'
$npmFails = @('/FAKEFAIL="install -g n8n@2 "', '/FAKETOOLSAID="npm error code ENOTFOUND"')
$asksOldOne = 'would ask: "[^\r\n]*\\cmd\.exe" /S /C "node "[^"\r\n]*\\n8n\\bin\\n8n" --version"'
# When a program fails that one of n8n's parts has started, npm repeats everything that it printed. Which part it was stands in the first lines,
# and why its download failed somewhere in the middle. So the message has these lines too, and not only the last ones.
$partFails = @('npm error code 1', 'npm error path C:\n8n\node_modules\@confluentinc\kafka-javascript', 'npm error command failed',
    'npm error command C:\Windows\system32\cmd.exe /d /s /c node-pre-gyp install --fallback-to-build', 'npm error [info] it worked if it ends with ok',
    'npm error [error] install request to https://github.example.com/715507877/file.tar.gz?sp=r&sig=a%2Fb failed, reason: socket hang up') +
    (1..20).ForEach({ "npm error [log] line $_" }) + 'npm error A complete log of this run can be found in: C:\npm\debug-0.log'
$downloadFails = 'npm error [error] install request to https://github.example.com/715507877/file.tar.gz?... failed, reason: socket hang up'
function Get-Lines([string[]]$lines) { return ($lines.ForEach({ [regex]::Escape($_) }) -join '\r?\n') }
$whyItFails = Get-Lines ($partFails[0..3] + $downloadFails + '...' + $partFails[-10..-1])
$partSaid = "/FAKETOOLSAID=`"$($partFails -join '|')`""
Test-Case -Name 'folder-npm-reason' -InstallArgs @('/METHOD=folder', $partSaid) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' "$npmFailed\r?\n\r?\nError:\r?\n$whyItFails")
Test-Case -Name 'global-npm-reason' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', $partSaid) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' "$npmFailed\r?\n\r?\nError:\r?\n$whyItFails")
Test-Case -Name 'wsl-npm-reason' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', $partSaid) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' "n8n could not be installed in Ubuntu\. npm failed with exit code 1\.\r?\n\r?\nError:\r?\n$whyItFails")
# Of a shorter one, no line is left out and none is there twice.
$twelve = (1..12).ForEach({ "npm error line $_" })
Test-Case -Name 'folder-npm-twelve-lines' -InstallArgs @('/METHOD=folder', "/FAKETOOLSAID=`"added 3 packages|$($twelve -join '|')`"") -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' "$npmFailed\r?\n\r?\nError:\r?\n$(Get-Lines $twelve)")
$goesBack = '== Rolling back to n8n version 2\.46\.6\.\.\.\r?\n'
$recordBack = 'would put back [^\r\n]*\\n8n-installer\.ini'
$npmHas = 'n8n-installer\.ini: change_to=2\.50\.17\r?\n'
$notFinished = 'The last update is still incomplete\. Run Setup again to complete it\.'
Invoke-WithEnv 'npm_config_prefix' $npmFolder {
    Test-Case -Name 'back-global' -InstallArgs ($accountUpdate + $cannotStart) @ofAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)$stopsHere.*== Creating a backup\.\.\..*$(Get-NpmMark).*$npmGets.*would write [^\r\n]*\\start-n8n\.cmd.*$checksStart.*FAILED: n8n version 2\.50\.17 did not start\.\s+Error: The database is damaged\.",
            "(?s)$goesBack.*would put back [^\r\n]*\\start-n8n\.cmd.*$npmBrings.*$dataGoesBack.*$unpacked.*$oldStarts.*$changedGone.*$recordBack",
            (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17'))) `
        -ExpectNotInLog @($isDone, '== Restarting n8n', $asksOldOne)
    Test-Case -Name 'back-global-not-needed' -InstallArgs $accountUpdate @ofAccount `
        -ExpectInLog @("(?s)$(Get-NpmMark).*$npmGets.*$npmHas.*$checksStart.*== Creating the Read me file\.\.\..*$isDone") -ExpectNotInLog @('Rolling back')
    # n8n ran before the update, so it runs again.
    $npmRuns = "/FAKEPROCESSES=`"100|90|node.exe|'node' '$npmFolder\node_modules\n8n\bin\n8n' start`""
    Test-Case -Name 'back-global-n8n-ran' -InstallArgs ($accountUpdate + $cannotStart + $npmRuns) @ofAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)would send Ctrl\+C to process 100 .*$oldStarts.*$changedGone.*== Restarting n8n\.\.\.",
            (Get-LastMessage 'Installation failed' (($didNotStart -f '2\.50\.17').Replace('to n8n version 2\.46\.6\.', 'to n8n version 2\.46\.6\. n8n was restarted\.'))))
    # npm did not get that far. The old n8n is still there, and it starts, so its data was never touched.
    $noDownload = 'n8n could not be installed\. npm failed with exit code 1\.\s+Rolled back to n8n version 2\.46\.6\. ' + $dataIsBack
    Test-Case -Name 'back-global-npm-fails' -InstallArgs ($accountUpdate + $npmFails) @ofAccount -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
        -ExpectInLog @("(?s)$npmGets.*FAILED: n8n could not be installed\..*$goesBack.*$asksOldOne.*$oldStarts.*$recordBack", (Get-LastMessage 'Installation failed' "$noDownload\r?\n\r?\nError: npm error code ENOTFOUND\.")) `
        -ExpectNotInLog @($npmBrings, '== Restoring data')
    # It tells its version, but npm has left only half of it, so it does not start. Then npm brings it back whole.
    Test-Case -Name 'back-global-half' -InstallArgs ($accountUpdate + $npmFails + '/FAKESTART=failed;ready') @ofAccount -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
        -ExpectInLog @("(?s)$goesBack.*$asksOldOne.*$hasStarted.*$npmBrings.*$hasStarted.*$recordBack", (Get-LastMessage 'Installation failed' "$noDownload\r?\n\r?\nError: npm error code ENOTFOUND\."))
    Test-Case -Name 'back-global-neither' -InstallArgs ($accountUpdate + $cannotStart + @('/FAKEFAIL="install -g n8n@2.46.6 "', '/FAKETOOLSAID="npm error code ENOTFOUND"')) @ofAccount -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
        -ExpectInLog @(Get-LastMessage 'Installation failed' ("n8n version 2\.50\.17 did not start\.\s+The rollback to n8n version 2\.46\.6 failed\.\s+$inTheBackup\r?\n\r?\n" +
            'Error: npm could not reinstall n8n version 2\.46\.6: npm error code ENOTFOUND\.')) -ExpectNotInLog @($isDone, $recordBack)
    # The message has only one line of it then: why the download failed, or else the first one, with npm's code.
    $neither = "n8n version 2\.50\.17 did not start\.\s+The rollback to n8n version 2\.46\.6 failed\.\s+$inTheBackup\r?\n\r?\nError: npm could not reinstall n8n version 2\.46\.6: LINE\."
    Test-Case -Name 'back-global-neither-reason' -InstallArgs ($accountUpdate + $cannotStart + @('/FAKEFAIL="install -g n8n@2.46.6 "', $partSaid)) @ofAccount `
        -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectInLog @(Get-LastMessage 'Installation failed' $neither.Replace('LINE', [regex]::Escape($downloadFails)))
    Test-Case -Name 'back-global-neither-code' -InstallArgs ($accountUpdate + $cannotStart + @('/FAKEFAIL="install -g n8n@2.46.6 "', "/FAKETOOLSAID=`"$($twelve -join '|')`"")) @ofAccount `
        -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectInLog @(Get-LastMessage 'Installation failed' $neither.Replace('LINE', [regex]::Escape($twelve[0])))
    # npm renames the n8n that it replaces, and leaves it there when another program holds on to a file in it.
    $npmLeft = "$npmFolder\node_modules\.n8n-AbCd1234"
    $itsRest = '[^\r\n]*\\node_modules\\\.n8n-AbCd1234\r?\n'
    New-Item -ItemType Directory -Path $npmLeft -Force | Out-Null
    Test-Case -Name 'global-npm-leaves' -InstallArgs $accountUpdate @ofAccount `
        -ExpectInLog @("(?s)$checksStart.*$isDone.*== Removing the previous version\.\.\.\r?\n\(dry run\) would delete $itsRest.*\r?\nDone\.") -ExpectNotInLog @('could not be deleted')
    Test-Case -Name 'global-npm-leaves-held' -InstallArgs ($accountUpdate + '/FAKEHELD=.n8n-AbCd1234') @ofAccount `
        -ExpectInLog @("(?s)$isDone.*Warning: Some files of the previous version could not be deleted:\r?\n\r?\n$itsRest[^\r\n]+\r?\n.*\r?\nDone\.")
    Test-Case -Name 'back-global-npm-leaves' -InstallArgs ($accountUpdate + $cannotStart) @ofAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)$npmBrings.*$oldStarts.*== Removing the new n8n files\.\.\.\r?\n\(dry run\) would delete $itsRest", (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17')))
    Test-Case -Name 'back-global-npm-leaves-held' -InstallArgs ($accountUpdate + $cannotStart + '/FAKEHELD=.n8n-AbCd1234') @ofAccount -ExpectExit 3 `
        -ExpectInLog @(Get-LastMessage 'Installation failed' ($didNotStartAnd -f '2\.50\.17', "The installed files were removed, except:\r?\n$itsRest[^\r\n]+"))
    Test-Case -Name 'global-npm-leaves-uninstall' -InstallArgs $account @ofAccount -UninstallIn @("would delete $itsRest", 'npm uninstall -g n8n')
    Remove-Item -Path $npmLeft -Recurse -Force
    # A repair can bring the same version. Then only the files and the data have to go back.
    Test-Case -Name 'back-global-same' -InstallArgs ($account + '/FAKENUMBER=2.46.6' + $cannotStart) @ofAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)== Rolling back to the previous version\.\.\.\r?\n.*would put back [^\r\n]*\\start-n8n\.cmd.*$dataGoesBack.*$unpacked.*== Starting the previous version\.\.\.\r?\n.*$hasStarted.*$recordBack",
            (Get-LastMessage 'Installation failed' "n8n version 2\.46\.6 did not start\.\s+Rolled back to the previous version\. $dataIsBack\r?\n\r?\nError: The database is damaged\.")) -ExpectNotInLog @('npm install -g n8n@2\.46\.6')
    # Somebody has installed this n8n with npm. How it is started is not known, so its version has to do. The new folder goes, except for the backup.
    Test-Case -Name 'back-global-by-hand' -InstallArgs ($accountUpdate + $cannotStart) -ExpectExit 3 `
        -ExpectInLog @("(?s)$(Get-NpmMark).*$checksStart.*$goesBack.*$npmBrings.*$asksOldOne.*$unpacked.*$changedGone",
            (Get-LastMessage 'Installation failed' ($didNotStartAnd -f '2\.50\.17', "Backup: [^\r\n]*\\back-global-by-hand\\backups\\n8n-2\.46\.6-$anyTime"))) `
        -ExpectNotInLog @('== Starting n8n version 2\.46\.6')
    Test-Case -Name 'start-global-late-back' -InstallArgs ($accountUpdate + @('/FAKESTART=late', $migrates, '/FAKEBUTTONS="Roll back to n8n version 2.46.6"')) @ofAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)$($notYetHere -f 4, 'Roll back to n8n version 2\.46\.6').*would stop it again.*$npmBrings.*$unpacked.*$oldStarts", (Get-LastMessage 'Installation failed' "Rolled back to n8n version 2\.46\.6\. $dataIsBack"))
    Test-Case -Name 'start-global-port' -InstallArgs ($accountUpdate + '/FAKEPORTTAKEN=9') @ofAccount `
        -ExpectInLog @("(?s)$npmGets.*$($portHere -f 'Continue without checking').*$isDone") -ExpectNotInLog @('Rolling back', 'without its window')
    # Node.js v22 is replaced before anything of n8n is changed, but after it has stopped, as it runs with that Node.js.
    $from22 = @('/METHOD=global', '/FAKENODE=22.20.0', '/FAKEDATASIZE=480', '/FAKENUMBER=2.50.17')
    Test-Case -Name 'update-node' -InstallArgs $from22 @ofAccount `
        -ExpectInLog @("(?s)$getsMsi.*$stopsHere.*$putsNode.*== Creating a backup\.\.\..*$(Get-NpmMark).*$npmGets.*$npmHas.*$checksStart.*$isDone") -ExpectNotInLog @('Rolling back', 'change_place=')
    Test-Case -Name 'update-node-canceled' -InstallArgs ($from22 + @('/FAKEMSI=1602', '/FAKEBUTTONS=Cancel', $npmRuns)) @ofAccount -ExpectExit 3 `
        -ExpectNotInLog @('== Creating a backup', $npmGets2, 'Rolling back', 'n8n-installer\.ini: change=') `
        -ExpectInLog @('(?s)would send Ctrl\+C to process 100 .*-> Cancel.*== Restarting n8n\.\.\.', (Get-LastMessage 'Installation canceled' "$declined\r?\n\r?\n$nothingDone n8n was restarted\."))
    Test-Case -Name 'update-node-gone' -InstallArgs ($from22 + @('/FAKEMSI="1603:"', '/FAKEBUTTONS=Cancel', $npmRuns)) @ofAccount -ExpectExit 3 `
        -ExpectNotInLog @('== Creating a backup', $npmGets2, 'Rolling back', '== Restarting n8n', $nothingDone) `
        -ExpectInLog @(Get-LastMessage 'Installation failed' ("$notInstalled\r?\n\r?\n$isRemoved\r?\n\r?\n" + ($itsError -f 1603)))
    # When n8n goes back, Node.js v24 stays, as an older n8n runs with it too. The message says so.
    $newNodeStays = 'Node\.js version 24\.24\.0 remains installed\.'
    Test-Case -Name 'back-global-node' -InstallArgs ($from22 + $cannotStart) @ofAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)$putsNode.*$goesBack.*$npmBrings.*$unpacked.*$oldStarts.*$recordBack", (Get-LastMessage 'Installation failed' ($didNotStartAnd -f '2\.50\.17', $newNodeStays)))
    Test-Case -Name 'back-global-node-backup-fails' -InstallArgs ($from22 + $copyFails) @ofAccount -ExpectExit 3 -ExpectNotInLog @($npmGets2) `
        -ExpectInLog @("(?s)$putsNode.*FAILED: $noBackup", "(?s)\nThe last message: Installation failed\r?\n.*\r?\n\r?\n$newNodeStays\r?\n\r?\nError: $whyNot")
    # The check for updates says that the newest n8n needs a later Node.js v24.
    $laterNode = Set-Answer 'update-node-needs' @($ownNewest, @{ have = '2.46.6'; node = '24.0.0'; state = 'update'; newest = '2.60.0'; needs = '24.5.0' })
    Test-Case -Name 'update-node-needs' -NoDir -First @('/METHOD=global', '/FAKENODE=24.0.0') -InstallArgs @('/FAKECHOICE=update', '/FAKENODE=24.0.0', '/FAKENUMBER=2.60.0', $laterNode) `
        -ExpectInLog @("(?s)$getsMsi.*$stopsHere.*$putsNode.*$npmGets2")
    Test-Case -Name 'update-node-has-it' -NoDir -First @('/METHOD=global', '/FAKENODE=24.5.0') -InstallArgs @('/FAKECHOICE=update', '/FAKENODE=24.5.0', '/FAKENUMBER=2.60.0', $laterNode) `
        -ExpectInLog @($npmGets2) -ExpectNotInLog $aloneNode

    # With nvm for Windows the new n8n gets another place, in the folder of its Node.js. The old one stays where it is until the new one works.
    $newPlaceInMark = "n8n-installer\.ini: change_place=$inNewNode\\node_modules\r?\n"
    $oldGoes = 'npm uninstall -g n8n --prefix "[^"\r\n]*\\npm"'
    $newGoes = "npm uninstall -g n8n --prefix ""$inNewNode"""
    Test-Case -Name 'update-nvm' -InstallArgs $nvmFrom22 @ofAccount -ExpectNotInLog @('Rolling back', 'change_other=', $newGoes) `
        -ExpectInLog @("(?s)$usesNvm.*$stopsHere.*$(Get-NpmMark).*$newPlaceInMark.*$npmGets.*n8n version 2\.50\.17 is installed in $inNewNode\\node_modules.*$checksStart.*$isDone.*== Removing the previous version\.\.\.\r?\n.*$oldGoes")
    Test-Case -Name 'back-nvm' -InstallArgs ($nvmFrom22 + $cannotStart) @ofAccount -ExpectExit 3 -ExpectNotInLog @($npmBrings, $oldGoes, $isDone) `
        -ExpectInLog @("(?s)$goesBack.*$newGoes.*$dataGoesBack.*$unpacked.*$oldStarts.*$recordBack", (Get-LastMessage 'Installation failed' ($didNotStartAnd -f '2\.50\.17', $newNodeStays)))
    Test-Case -Name 'back-nvm-npm-fails' -InstallArgs ($nvmFrom22 + $npmFails) @ofAccount -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectNotInLog @($npmBrings, $oldGoes, '== Restoring data') `
        -ExpectInLog @("(?s)FAILED: n8n could not be installed\..*$goesBack.*$newGoes.*$asksOldOne.*$oldStarts.*$recordBack", (Get-LastMessage 'Installation failed' "$noDownload\r?\n\r?\n$newNodeStays\r?\n\r?\nError: npm error code ENOTFOUND\."))
    # Somebody has installed the old one with npm, so it stays there. (Its data is the data of the new one too.)
    Test-Case -Name 'update-nvm-by-hand' -InstallArgs $nvmFrom22 -ExpectInLog @("(?s)$(Get-NpmMark).*$newPlaceInMark.*$npmGets.*$isDone") -ExpectNotInLog @($oldGoes)
    Invoke-WithOtherInstall @{ method = 'global' } {
        Test-Case -Name 'update-nvm-shared' -InstallArgs $nvmFrom22 @ofAccount -ExpectInLog @("(?s)$newPlaceInMark.*$npmGets.*$isDone") -ExpectNotInLog @($oldGoes)
    }
    # Somebody has an n8n of their own in the new place, which npm replaces. It comes back when Setup goes back.
    New-Item -ItemType Directory -Path "$thatNode\node_modules\n8n" -Force | Out-Null
    Set-Content -Path "$thatNode\node_modules\n8n\package.json" -Value '{ "name": "n8n", "version": "2.49.0" }' -Encoding ascii
    Test-Case -Name 'back-nvm-other' -InstallArgs ($nvmHas24 + $cannotStart) @ofAccount -ExpectExit 3 `
        -ExpectNotInLog @($npmBrings, $oldGoes, 'npm uninstall', $newNodeStays) `
        -ExpectInLog @("(?s)change_place=$inThatNode\\node_modules\r?\nn8n-installer\.ini: change_other=2\.49\.0\r?\n.*$goesBack.*npm install -g n8n@2\.49\.0 --allow-scripts=sqlite3 --prefer-offline.*$oldStarts.*$recordBack",
            (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17')))
    # An update into the new place was cut off. The one in there is the new one of the first try, and nobody's own.
    $cutForNvm = @{ Record = $ofAccount.Record + $cutInNpm + @{ change_place = "$thatNode\node_modules" }; PreCreate = $ofAccount.PreCreate }
    if (-not $Only -or 'cut-nvm' -match $Only) { New-Backup 'cut-nvm' $firstTry }
    Test-Case -Name 'cut-nvm' -InstallArgs $nvmHas24 @cutForNvm -Left @('backups') -ExpectNotInLog @('Rolling back', 'change_other=') `
        -ExpectInLog @("(?s)$doesItAgain.*$(Get-NpmMark '2\.46\.6' $firstTry).*change_place=$inThatNode\\node_modules.*$npmGets.*$isDone.*$oldGoes")
    if (-not $Only -or 'cut-nvm-back' -match $Only) { New-Backup 'cut-nvm-back' $firstTry }
    Test-Case -Name 'cut-nvm-back' -InstallArgs ($nvmHas24 + $cannotStart) @cutForNvm -ExpectExit 3 -ExpectNotInLog @($npmBrings, $oldGoes) `
        -ExpectInLog @("(?s)$goesBack.*npm uninstall -g n8n --prefix ""$inThatNode"".*$oldStarts.*$recordBack")
    # The person removes n8n instead of updating it again. Then both go, but not somebody's own one that was in the new place before.
    if (-not $Only -or 'global-uninstall-cut-off-nvm' -match $Only) { New-Backup 'global-uninstall-cut-off-nvm' $firstTry }
    Test-Case -Name 'global-uninstall-cut-off-nvm' -InstallArgs $accountUpdate @cutForNvm -Left @('backups') `
        -UninstallIn @('would delete [^\r\n]*\\npm\\node_modules\\n8n', "would delete $inThatNode\\node_modules\\n8n")
    $cutForNvm.Record.change_other = '2.49.0'
    if (-not $Only -or 'global-uninstall-cut-off-other' -match $Only) { New-Backup 'global-uninstall-cut-off-other' $firstTry }
    Test-Case -Name 'global-uninstall-cut-off-other' -InstallArgs $accountUpdate @cutForNvm -Left @('backups') `
        -UninstallIn @('would delete [^\r\n]*\\npm\\node_modules\\n8n') -UninstallNotIn @("would delete $inThatNode")
    # An update was cut off. What npm has in its folder then can be any version.
    if (-not $Only -or 'cut-global' -match $Only) { New-Backup 'cut-global' $firstTry }
    Test-Case -Name 'cut-global' -InstallArgs $accountUpdate @cutForAccount -Left @('backups') `
        -ExpectInLog @("(?s)$doesItAgain.*$stopsHere.*\\backups\\n8n-2\.46\.6-$anyTime\\data\.tar.*$(Get-NpmMark '2\.46\.6' $firstTry).*$npmGets.*$checksStart.*$isDone", $firstIsNamed) -ExpectNotInLog @('Rolling back')
    if (-not $Only -or 'cut-global-back' -match $Only) { New-Backup 'cut-global-back' $firstTry }
    $cutForAccount.Record.change_to = '2.50.18'
    Test-Case -Name 'cut-global-back' -InstallArgs ($accountUpdate + $cannotStart) @cutForAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)$goesBack.*$npmBrings.*\\tar\.exe`"? -xf - --strip-components 1 $($fromBackup -f '2026-12-21_06-40').*$oldStarts.*$recordBack",
            (Get-LastMessage 'Installation failed' ('n8n version 2\.50\.17 did not start\.\s+Rolled back to n8n version 2\.46\.6\. ' + ($sinceThen -f '2\.50\.18-') + '\r?\n\r?\nError: The database is damaged\.')))
    $cutForAccount.Record.Remove('change_to')
    # npm has no internet this time. What the last run left behind still works, and going back would take the data back too, so it stays.
    if (-not $Only -or 'cut-global-npm-fails' -match $Only) { New-Backup 'cut-global-npm-fails' $firstTry }
    Test-Case -Name 'cut-global-npm-fails' -InstallArgs ($accountUpdate + $npmFails + $npmRuns) @cutForAccount -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
        -ExpectInLog @("(?s)$(Get-NpmMark '2\.46\.6' $firstTry).*$npmGets.*FAILED: n8n could not be installed\..*$asksOldOne.*== Restarting n8n\.\.\.",
            (Get-LastMessage 'Installation failed' "n8n could not be installed\. npm failed with exit code 1\.\s+The existing n8n installation was not changed\. n8n was restarted\. $notFinished\r?\n\r?\nError: npm error code ENOTFOUND\.")) `
        -ExpectNotInLog @('Rolling back', 'without its window', '== Restoring data', $isDone, $recordBack)
}
# Somebody has switched nvm to another Node.js since. n8n is still in the folder of the one that it was installed with.
Invoke-WithEnv 'npm_config_prefix' (Join-Path $work 'npm-empty') {
    New-Item -ItemType Directory -Path "$thatNode\node_modules\n8n" -Force | Out-Null
    Set-Content -Path "$thatNode\node_modules\n8n\package.json" -Value '{ "name": "n8n", "version": "2.46.6" }' -Encoding ascii
    Test-Case -Name 'update-nvm-switched' -InstallArgs $nvmHas24 @ofAccount -ExpectNotInLog @('change_place=', 'npm uninstall') `
        -ExpectInLog @("(?s)$(Get-NpmMark).*$npmGets.*n8n version 2\.50\.17 is installed in $inThatNode\\node_modules.*$isDone", ($startsWithNode -f $inThatNode))
    # The record knows both the Node.js and the place of n8n. The Node.js is used as long as it runs, also when there is a newer one.
    $ofNvm = @{ Record = $ofAccount.Record + @{ node_dir = $thatNode; npm_root = "$thatNode\node_modules" }; PreCreate = $ofAccount.PreCreate }
    $nvmHasTwo = $nvmHas24.Replace('22.22.2;24.10.0', '24.24.0;22.22.2;24.10.0')
    Test-Case -Name 'update-nvm-known' -InstallArgs $nvmHasTwo @ofNvm -ExpectNotInLog @('change_place=', 'v24\.24\.0\\node_modules', 'PATH=[^\r\n]*v24\.24\.0') `
        -ExpectInLog @("(?s)$(Get-NpmMark).*$npmGets.*n8n version 2\.50\.17 is installed in $inThatNode\\node_modules.*$isDone") `
        -UninstallIn @("would delete $inThatNode\\node_modules\\n8n", "npm uninstall -g n8n --prefix ""$inThatNode""")
    # nvm has deleted that version of Node.js, with the n8n in it.
    $ofNvm.Record.node_dir = "$itsNvm\v24.9.0"; $ofNvm.Record.npm_root = "$itsNvm\v24.9.0\node_modules"
    Test-Case -Name 'update-nvm-gone' -InstallArgs $nvmFrom22 @ofNvm -ExpectInLog @("(?s)$usesNvm.*$npmGets.*n8n version 2\.50\.17 is installed in $inNewNode\\node_modules") -ExpectNotInLog @('npm uninstall')
}
# The computer went off while npm changed the files: there is no n8n that could tell its version.
Invoke-WithEnv 'npm_config_prefix' (Join-Path $work 'npm-empty') {
    if (-not $Only -or 'cut-global-gone' -match $Only) { New-Backup 'cut-global-gone' $firstTry }
    Test-Case -Name 'cut-global-gone' -InstallArgs ($accountUpdate + $cannotStart) @cutForAccount -ExpectExit 3 `
        -ExpectInLog @("(?s)$(Get-NpmMark '2\.46\.6' $firstTry).*$npmGets.*$goesBack.*$npmBrings.*$oldStarts.*$recordBack")
    # And now npm cannot download the new one. The old one is in the files that npm keeps, so there is an n8n again.
    if (-not $Only -or 'cut-global-gone-npm-fails' -match $Only) { New-Backup 'cut-global-gone-npm-fails' $firstTry }
    Test-Case -Name 'cut-global-gone-npm-fails' -InstallArgs ($accountUpdate + $npmFails) @cutForAccount -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
        -ExpectInLog @("(?s)FAILED: n8n could not be installed\..*$asksOldOne.*$goesBack.*$npmBrings.*\\tar\.exe.*$oldStarts.*$recordBack",
            (Get-LastMessage 'Installation failed' ('n8n could not be installed\. npm failed with exit code 1\.\s+Rolled back to n8n version 2\.46\.6\. ' + ($sinceThen -f '') + '\r?\n\r?\nError: npm error code ENOTFOUND\.')))
}

# In Linux it is the same, with the data on the disk of Linux.
$linuxUpdate = $againInLinux + @('/FAKENUMBER=2.50.17', '/FAKEDATASIZE=480')
$has246There = '/FAKEWSLN8N=2.46.6'
$ofLinux = @{ Record = $knows246; PreCreate = @('start-n8n.cmd'); KeepInFolder = @('start-n8n.cmd') }
$inLinux = 'wsl\.exe"? -d Ubuntu --exec sh -c "'
$linuxGets = 'wsl\.exe -d Ubuntu -u root --exec sh -c "[^"]*npm install -g n8n@2 --allow-scripts=sqlite3 --no-fund'
$linuxBrings = 'wsl\.exe -d Ubuntu -u root --exec sh -c "[^"]*PATH=/usr/bin:[^"]*npm install -g n8n@2\.46\.6 --allow-scripts=sqlite3 --prefer-offline'
$linuxAsks = "would ask: [^\r\n]*$inLinux[^`"]*echo N8NVER="
$linuxUnpacked = "== Restoring data\.\.\.\r?\n +/home/ken/\.n8n \(Ubuntu\)\r?\n.*${inLinux}mkdir -p '/home/ken/\.n8n' '/home/ken/\.n8n\.old' && cd '/home/ken/\.n8n' && [^`"]* mv \./[^`"]* '/home/ken/\.n8n\.old/'" +
    ".*${inLinux}cd '/home/ken/\.n8n' && umask 0 && exec tar -xf - --strip-components=1`" $($fromBackup -f $anyTime)"
$linuxChangedGone = "== Removing temporary data\.\.\.\r?\n.*${inLinux}chmod -R u\+rwX '/home/ken/\.n8n\.old' 2>/dev/null; rm -rf '/home/ken/\.n8n\.old'`""
Test-Case -Name 'back-wsl' -InstallArgs ($linuxUpdate + $cannotStart + $has246There) @ofLinux -ExpectExit 3 `
    -ExpectInLog @("(?s)$looksInUbuntu.*== Creating a backup\.\.\..*$(Get-NpmMark).*$linuxGets.*would write [^\r\n]*\\start-n8n\.cmd.*$checksStart.*FAILED: n8n version 2\.50\.17 did not start\.\s+Error: The database is damaged\.",
        "(?s)$goesBack.*would put back [^\r\n]*\\start-n8n\.cmd.*$linuxBrings.*$dataGoesBack.*$linuxUnpacked.*$oldStarts.*$linuxChangedGone.*$recordBack",
        (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17'))) -ExpectNotInLog @($isDone, '== Restarting n8n')
Test-Case -Name 'back-wsl-not-needed' -InstallArgs ($linuxUpdate + $has246There) @ofLinux -StopShortcut `
    -ExpectInLog @("(?s)$(Get-NpmMark).*$linuxGets.*$npmHas.*$checksStart.*== Creating the Read me file\.\.\..*$isDone") -ExpectNotInLog @('Rolling back', 'change_place=')
Test-Case -Name 'back-wsl-n8n-ran' -InstallArgs ($linuxUpdate + $cannotStart + $has246There + $ubuntuRuns) @ofLinux -ExpectExit 3 `
    -ExpectInLog @("(?s)$stopsInUbuntu.*$oldStarts.*$linuxChangedGone.*== Restarting n8n\.\.\.",
        (Get-LastMessage 'Installation failed' (($didNotStart -f '2\.50\.17').Replace('to n8n version 2\.46\.6\.', 'to n8n version 2\.46\.6\. n8n was restarted\.'))))
Test-Case -Name 'back-wsl-npm-fails' -InstallArgs ($linuxUpdate + $has246There + $npmFails) @ofLinux -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)FAILED: n8n could not be installed in Ubuntu.*$goesBack.*$linuxAsks.*$oldStarts.*$recordBack",
        (Get-LastMessage 'Installation failed' "n8n could not be installed in Ubuntu\. npm failed with exit code 1\.\s+Rolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\nError: npm error code ENOTFOUND\.")) `
    -ExpectNotInLog @($linuxBrings, '== Restoring data')
# Node.js cannot be added after n8n was stopped. The n8n that is there still works with the old one, and the folder of the new Node.js goes again.
$removesOwn = "-d Ubuntu -u root --exec sh -c ""[^""]*rm -rf {0} [^""]*rmdir /opt/n8n-installer [^""]*"""
Test-Case -Name 'back-wsl-node-fails' -InstallArgs ($linuxUpdate + $has246There + $ubuntuRuns + @('/FAKEWSLNODE=22.24.0', '/FAKEWSLOS=void', '/FAKEFAIL="tar -xzf"', '/FAKETOOLSAID="tar: Cannot write: No space left on device"')) @ofLinux `
    -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(('(?s)' + ($getsOwn -f '') + ".*$stopsInUbuntu.*$(Get-NpmMark).*n8n-installer\.ini: change_place=$own/bin/n8n\r?\n.*FAILED: .*$goesBack.*$($removesOwn -f $own).*$linuxAsks.*$oldStarts.*$recordBack.*== Restarting n8n\.\.\."),
        (Get-LastMessage 'Installation failed' ("Node\.js v24 could not be installed in Ubuntu\.\r?\n\r?\nRolled back to n8n version 2\.46\.6\. n8n was restarted\. $dataIsBack\r?\n\r?\n" +
            'Error: tar: Cannot write: No space left on device\.'))) -ExpectNotInLog @('npm install -g')
# n8n runs with a Node.js that Setup has installed for it, and a later n8n needs a later one. That gets a folder of its own. The old one goes when the new n8n works.
$own0 = '/opt/n8n-installer/node-v24.0.0-linux-x64'
$inOwn = @{ method = 'wsl'; port = '5678'; lan = '0'; n8n_version = '2.46.6'; wsl_distro = 'Ubuntu'; wsl_user = 'ken'; wsl_home = '/home/ken'; wsl_binpath = "$own0/bin"; wsl_n8n = "$own0/bin/n8n"; wsl_root = '1'
    wsl_node_dir = $own0 }
$own0Pattern = [regex]::Escape($own0)
$ownNeeds = @{ have = '2.46.6'; node = '24.0.0'; state = 'update'; newest = '2.60.0'; needs = '24.5.0' }
Test-Case -Name 'wslnode-renews' -First @('/METHOD=wsl', $fakeWsl) -Record $inOwn -PreCreate @('start-n8n.cmd') -StopShortcut `
    -InstallArgs @('/METHOD=wsl', $fakeWsl, '/FAKENUMBER=2.60.0', '/FAKEWSLNODE=24.0.0', "/FAKEWSLRUNS=$own0/bin/n8n", (Set-Answer 'wslnode-renews' @($ownNewest, $ownNeeds))) `
    -ExpectInLog @(('(?s)' + ($getsOwn -f '') + ".*$(Get-LinuxSearch 'Ubuntu' "$own0/bin" 'kill -9 ').*" + $ownInUbuntu + ".*$isDone.*"), ("(?s)would start [^\r\n]*\\start-n8n\.cmd.*== Removing the previous version from Ubuntu\.\.\..*" + ($removesOwn -f $own0Pattern))) `
    -ExpectNotInLog @('npm uninstall', 'nodesource')
# The uninstaller deletes no other folder than one of these, whatever the record says.
$strange = $inOwn.Clone(); $strange.wsl_node_dir = '/opt/other'; $strange.wsl_binpath = '/opt/other/bin'; $strange.wsl_n8n = '/opt/other/bin/n8n'
Test-Case -Name 'wslnode-uninstall-strange-folder' -InstallArgs $againInLinux -Record $strange -StopShortcut `
    -UninstallIn @('npm uninstall -g n8n') -UninstallNotIn @('find /opt/other -print', 'rm -rfv? /opt/other[ "]', 'rmdir /opt/')
# nvm keeps an n8n for each version of Node.js. The old one was never touched, and the new one goes again.
$knowsNvm = $nvmRecord + @{ n8n_version = '2.35.7'; port = '5678'; lan = '0' }
$nvm24 = 'PATH=/home/ken/\.nvm/versions/node/v24\.24\.0/bin:[^"]*'
$nvm22Packages = '/home/ken/\.nvm/versions/node/v22\.11\.0/lib/node_modules'
$nvmAsks = "would ask: [^\r\n]*${inLinux}[^`"]*PATH=/home/ken/\.nvm/versions/node/v22\.11\.0/bin:[^`"]*echo N8NVER="
Test-Case -Name 'back-wsl-nvm' -InstallArgs ($nvmUpdate + $cannotStart + @('/FAKENUMBER=2.50.17', '/FAKEDATASIZE=480')) -Record $knowsNvm -PreCreate @('start-n8n.cmd') -ExpectExit 3 `
    -ExpectInLog @(("(?s)$stopsNvm22.*${nvm24}npm install -g n8n@2 .*$checksStart.*== Rolling back to n8n version 2\.35\.7.*${nvm24}npm uninstall -g n8n --no-fund.*$nvmAsks" +
            ".*cd '/home/ken/\.n8n' && umask 0 && exec tar -xf - --strip-components=1.*== Starting n8n version 2\.35\.7\.\.\.\r?\n.*$hasStarted.*== Restarting n8n\.\.\."),
        'n8n version 2\.50\.17 did not start\.\s+Rolled back to n8n version 2\.35\.7\. n8n was restarted\. Settings and data are unchanged\.') `
    -ExpectNotInLog @('npm install -g n8n@2\.35\.7', 'v22\.11\.0/bin:[^"]*npm uninstall')
# The new one had taken the place of an n8n that somebody installed for themselves. That one comes back too, and the message says when it could not.
Test-Case -Name 'back-wsl-other-one' -InstallArgs ($linuxUpdate + $cannotStart + @('/FAKEWSLN8N=2.40.0', '/FAKEFAIL="install -g n8n@2.40.0 "', '/FAKETOOLSAID="npm error code ENOTFOUND"')) `
    -Record $knowsNvm -PreCreate @('start-n8n.cmd') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @('n8n-installer\.ini: change_place=/usr/bin/n8n\r?\nn8n-installer\.ini: change_other=2\.40\.0\r?\n',
        "(?s)== Rolling back to n8n version 2\.35\.7\.\.\.\r?\n.*npm install -g n8n@2\.40\.0 --allow-scripts=sqlite3 --prefer-offline",
        '(?s)The last message: Installation failed\r?\n.*\r?\n\r?\nn8n version 2\.40\.0 could not be reinstalled in /usr/bin/n8n \(Ubuntu\): npm error code ENOTFOUND\.\r?\n')
Test-Case -Name 'back-wsl-by-hand' -InstallArgs ($linuxUpdate + $cannotStart + @($has246There, '/FAKEANSWER=yes', '/WSLDISTRO=Ubuntu')) -ExpectExit 3 `
    -ExpectInLog @("(?s)$(Get-NpmMark).*$checksStart.*$goesBack.*$linuxBrings.*$linuxAsks.*$linuxUnpacked.*$linuxChangedGone",
        (Get-LastMessage 'Installation failed' ($didNotStartAnd -f '2\.50\.17', "Backup: [^\r\n]*\\back-wsl-by-hand\\backups\\n8n-2\.46\.6-$anyTime"))) `
    -ExpectNotInLog @('== Starting n8n version 2\.46\.6')
Test-Case -Name 'start-wsl-port' -InstallArgs ($linuxUpdate + @($has246There, '/FAKEPORTTAKEN=9', '/FAKEBUTTONS="Roll back to n8n version 2.46.6"')) @ofLinux -ExpectExit 3 `
    -ExpectInLog @("(?s)$linuxGets.*$($portHere -f 'Roll back to n8n version 2\.46\.6').*$linuxBrings.*$recordBack",
        (Get-LastMessage 'Installation failed' "Port 5678 is already in use\. n8n cannot start\.\s+Rolled back to n8n version 2\.46\.6\. $dataIsBack\r?\n\r?\nClose the program that uses the port, then start n8n\.")) `
    -ExpectNotInLog @('without its window', '== Restoring data')
$cutInLinux = @{ Record = $knows246 + $cutInNpm; PreCreate = @('start-n8n.cmd') }
$cutInLinux.Record.change_to = '2.50.17'
if (-not $Only -or 'cut-wsl-back' -match $Only) { New-Backup 'cut-wsl-back' $firstTry }
Test-Case -Name 'cut-wsl-back' -InstallArgs ($linuxUpdate + $cannotStart + '/FAKEWSLN8N=2.50.17') @cutInLinux -ExpectExit 3 `
    -ExpectInLog @("(?s)$doesItAgain.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-Mark 'install' '2\.46\.6' $firstTry).*$goesBack.*$linuxBrings.*exec tar -xf - --strip-components=1`" $($fromBackup -f '2026-12-21_06-40').*$oldStarts.*$recordBack",
        (Get-LastMessage 'Installation failed' ('n8n version 2\.50\.17 did not start\.\s+Rolled back to n8n version 2\.46\.6\. ' + ($sinceThen -f '2\.50\.17-') + '\r?\n\r?\nError: The database is damaged\.')))
if (-not $Only -or 'cut-wsl-npm-fails' -match $Only) { New-Backup 'cut-wsl-npm-fails' $firstTry }
Test-Case -Name 'cut-wsl-npm-fails' -InstallArgs ($linuxUpdate + $npmFails + '/FAKEWSLN8N=2.50.17') @cutInLinux -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @("(?s)FAILED: n8n could not be installed in Ubuntu.*$linuxAsks",
        (Get-LastMessage 'Installation failed' "n8n could not be installed in Ubuntu\. npm failed with exit code 1\.\s+The existing n8n installation was not changed\. $notFinished\r?\n\r?\nError: npm error code ENOTFOUND\.")) `
    -ExpectNotInLog @('Rolling back', 'without its window', '== Restoring data', $isDone, $recordBack)
# With nvm the old one is still in its own place, and Linux finds that one. But the new one was there too, so it can have changed the data,
# and a backup of that is one of the new version.
$newPlace = '/home/ken/.nvm/versions/node/v24.24.0/bin/n8n'
function New-CutWithNvm([string]$name, [string]$place, [string]$other) {
    if (-not $Only -or $name -match $Only) { New-Backup $name $firstTry }
    $mark = $cutMark.Clone(); $mark.change_from = '2.35.7'; $mark.change_to = '2.50.17'; $mark.change_place = $place; $mark.change_other = $other
    return @{ Record = $knowsNvm + $mark; PreCreate = @('start-n8n.cmd') }
}
$cutWithNvm = New-CutWithNvm 'cut-wsl-nvm' $newPlace ''
Test-Case -Name 'cut-wsl-nvm' -InstallArgs ($nvmUpdate + @('/FAKENUMBER=2.50.17', '/FAKEDATASIZE=480')) @cutWithNvm -StopShortcut -Left @('backups') `
    -ExpectInLog @(("(?s)$doesItAgain.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-Mark 'install' '2\.35\.7' $firstTry).*n8n-installer\.ini: change_place=$([regex]::Escape($newPlace))\r?\n" +
            ".*$npmHas.*$checksStart.*$isDone")) -ExpectNotInLog @('Rolling back', 'change_other=')
# What is in the new place is the new n8n of the first try, and it goes. Somebody's own n8n that was there before comes back.
$cutWithNvm = New-CutWithNvm 'cut-wsl-nvm-back' '/usr/bin/n8n' ''
Test-Case -Name 'cut-wsl-nvm-back' -InstallArgs ($linuxUpdate + $cannotStart + '/FAKEWSLN8N=2.50.17') @cutWithNvm -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.35\.7\.\.\.\r?\n.*PATH=/usr/bin:[^\r\n]*npm uninstall -g n8n --no-fund.*$nvmAsks.*== Starting n8n version 2\.35\.7\.\.\.\r?\n.*$recordBack") `
    -ExpectNotInLog @('npm install -g n8n@2\.50\.17')
$cutWithNvm = New-CutWithNvm 'cut-wsl-other-one' '/usr/bin/n8n' '2.40.0'
Test-Case -Name 'cut-wsl-other-one' -InstallArgs ($linuxUpdate + $cannotStart + '/FAKEWSLN8N=2.50.17') @cutWithNvm -ExpectExit 3 `
    -ExpectInLog @("(?s)n8n-installer\.ini: change_place=/usr/bin/n8n\r?\nn8n-installer\.ini: change_other=2\.40\.0\r?\n.*== Rolling back to n8n version 2\.35\.7\.\.\.\r?\n.*PATH=/usr/bin:[^\r\n]*npm install -g n8n@2\.40\.0 --allow-scripts=sqlite3 --prefer-offline") `
    -ExpectNotInLog @('npm install -g n8n@2\.50\.17', 'npm uninstall -g')
$cutInLinux.Record.change_data = $firstTry; $cutInLinux.Record.change_aside = '/home/ken/.n8n.old'
if (-not $Only -or 'cut-wsl-data' -match $Only) { New-Backup 'cut-wsl-data' $firstTry }
Test-Case -Name 'cut-wsl-data' -InstallArgs ($linuxUpdate + '/FAKEWSLN8N=2.50.17') @cutInLinux -StopShortcut -Left @('backups') `
    -ExpectInLog @(("(?s)\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$linuxChangedGone.*== Restoring data.*exec tar -xf - --strip-components=1`" $($fromBackup -f '2026-12-21_06-40').*$linuxChangedGone" +
            ".*$(Get-NpmMark '2\.46\.6' $firstTry).*$checksStart.*$isDone"),
        '(?s)\nThe last page: .*The interrupted restore was completed first\. The data is from the backup of December 21, 2026, 06:40\.')
# The person removes n8n instead. When the data goes, the changed data that was set aside goes too.
$puttingBack = @{ change_data = $firstTry }
foreach ($where in 'folder', 'global', 'wsl') { if (-not $Only -or "$where-uninstall-cut-off" -match $Only) { New-Backup "$where-uninstall-cut-off" $firstTry } }
$changedFolder = Join-Path $work 'folder-uninstall-cut-off\.n8n.old'
Test-Case -Name 'folder-uninstall-cut-off' -InstallArgs $folderUpdate -Record ($inFolder + $cutMark + $puttingBack + @{ change_aside = $changedFolder }) -N8nThere '2.50.17' `
    -PreCreate ($n8nFiles + '.n8n.old\database.sqlite') -UninstallArgs '/DELETEDATA=1'
Test-Case -Name 'global-uninstall-cut-off' -InstallArgs $accountUpdate -Record ($ofAccount.Record + $cutMark + $puttingBack + @{ change_aside = 'D:\flows\.n8n.old' }) -PreCreate $ofAccount.PreCreate `
    -UninstallArgs '/DELETEDATA=1' -UninstallIn @('would delete [^\r\n]*\\n8n [^\r\n]*\\\.n8n D:\\flows\\\.n8n\.old\r?\n')
Test-Case -Name 'wsl-uninstall-cut-off' -InstallArgs ($linuxUpdate + '/FAKEWSLN8N=2.50.17') @cutInLinux -StopShortcut -UninstallArgs '/DELETEDATA=1' `
    -UninstallIn @("(?s)find /home/ken/\.n8n -print -delete.*find '/home/ken/\.n8n\.old' -print -delete", "rm -rfv '/home/ken/\.n8n\.old' \|")
# When the person keeps the data, it stays and is named. After a restore without a backup, it is the data from before that restore.
$keptAt = 'The last window: Workflows, credentials and settings were kept:\r?\n\r?\n(?:[^\r\n]+\r?\n)*{0}\r?\n'
foreach ($where in 'folder', 'global', 'wsl') { if (-not $Only -or "$where-uninstall-cut-off-kept" -match $Only) { New-Backup "$where-uninstall-cut-off-kept" $firstTry } }
Test-Case -Name 'folder-uninstall-cut-off-kept' -InstallArgs $folderUpdate -Record ($inFolder + $cutMark + $puttingBack + @{ change_aside = (Join-Path $work 'folder-uninstall-cut-off-kept\.n8n.old') }) `
    -N8nThere '2.50.17' -PreCreate ($n8nFiles + '.n8n.old\database.sqlite') -Left @('.n8n', '.n8n.old', 'backups') -UninstallIn ($keptAt -f '[^\r\n]*\\\.n8n\.old') -UninstallNotIn 'The following user files were not deleted'
Test-Case -Name 'global-uninstall-cut-off-kept' -InstallArgs $accountUpdate -Record ($ofAccount.Record + $cutMark + $puttingBack + @{ change_aside = 'D:\flows\.n8n.old' }) -PreCreate $ofAccount.PreCreate `
    -Left @('backups') -UninstallIn ($keptAt -f 'D:\\flows\\\.n8n\.old \(drive D: is not connected\)')
Test-Case -Name 'wsl-uninstall-cut-off-kept' -InstallArgs ($linuxUpdate + '/FAKEWSLN8N=2.50.17') @cutInLinux -StopShortcut -Left @('backups') -UninstallIn ($keptAt -f '\\\\wsl\$\\Ubuntu\\home\\ken\\\.n8n\.old \(Ubuntu: /home/ken/\.n8n\.old\)')
# With nvm there is an n8n in each of the two places. Somebody's own one, whose place the new one had taken, stays there.
$cutWithNvm = New-CutWithNvm 'wsl-uninstall-cut-off-nvm' '/usr/bin/n8n' ''
Test-Case -Name 'wsl-uninstall-cut-off-nvm' -InstallArgs ($linuxUpdate + '/FAKEWSLN8N=2.50.17') @cutWithNvm -StopShortcut -Left @('backups') `
    -UninstallIn @("(?s)find $nvm22Packages/n8n -mindepth 1 .*-u root --exec sh -c [^\r\n]*find /usr/lib/node_modules/n8n -print -delete.*-u root --exec sh -c `"rm -f /usr/bin/n8n`"")
$cutWithNvm = New-CutWithNvm 'wsl-uninstall-cut-off-other' '/usr/bin/n8n' '2.40.0'
Test-Case -Name 'wsl-uninstall-cut-off-other' -InstallArgs ($linuxUpdate + '/FAKEWSLN8N=2.50.17') @cutWithNvm -StopShortcut -Left @('backups') `
    -UninstallIn @("(?s)find $nvm22Packages/n8n -mindepth 1 ") -UninstallNotIn @('/usr/lib/node_modules/n8n', '/usr/bin/n8n')

# The first page says that the last update did not finish, and what can be done. The version is the one from before, whatever is there now.
function Test-CutOffPage([string]$Name, [hashtable]$Mark, [hashtable]$Answer, [string[]]$Says, [string[]]$SaysNot = @(), [switch]$NoBackup, [string[]]$With = $allReady) {
    if ($Only -and $Name -notmatch $Only) { return }
    if (-not $NoBackup) { New-Backup 'other-install' $firstTry }
    Test-Page $Name @(@{ Title = $ownFolder.Title; Date = $ownFolder.Date; Record = $ownFolder.Record + $cutMark + $Mark }) @($ownNewest, $Answer) -Says $Says -SaysNot $SaysNot -With $With
}
$unfinished = '(?m)^  The last {0} was interrupted\.{1}\s*$'
$ofFolder = @{ change_method = 'folder' }
$newIsThere = @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }
$orRestore = ', or Restore a backup to roll back\.'
Test-CutOffPage 'page-cut-off' $ofFolder $newIsThere -Says @($n8nIsThere, ($unfinished -f 'update', " Select Update n8n to complete it$orRestore"), ($isUpdate + '\(5690\), ' + $stays), $custom)
Test-CutOffPage 'page-cut-off-early' $ofFolder $update -Says @(($unfinished -f 'update', " Select Update n8n to complete it$orRestore"), ($isUpdate + '\(5690\), ' + $stays))
Test-CutOffPage 'page-cut-off-no-backup' $ofFolder $newIsThere -NoBackup -Says @(($unfinished -f 'update', ' Select Update n8n to complete it\.'), $isUpdate)
$cutRepair = $ofFolder + @{}; $repairMark = $cutMark.Clone(); $repairMark.change = 'repair'; $repairMark.change_from = '2.50.17'
$updateMark = $cutMark; $cutMark = $repairMark
Test-CutOffPage 'page-cut-off-repair' $cutRepair $newIsThere -Says @(($unfinished -f 'repair', " Select Repair n8n to complete it$orRestore"), ('(?m)^  \(o\) Repair n8n: n8n version 2\.50\.17 is the latest version for this install option\. ' + $repair))
$cutMark = $updateMark
$cannotLook = @{ have = '2.46.6'; state = 'error'; problem = 'registry.npmjs.org: The remote name could not be resolved.' }
Test-CutOffPage 'page-cut-off-offline' $ofFolder $cannotLook -Says @(($unfinished -f 'update', ' Select Restore a backup to roll back\.'), $greyedOut)
Test-CutOffPage 'page-cut-off-offline-no-backup' $ofFolder $cannotLook -NoBackup -Says @(($unfinished -f 'update', ''), $greyedOut)
# Custom install over it, with a version or an install option that Update n8n does not take.
$cutMark.change = 'install'
$fromHere = '(?m)^  The last installation was interrupted\. Select Custom install to complete it' + $orRestore + '\s*$'
Test-CutOffPage 'page-cut-off-special' $ofFolder @{ have = '2.51.0'; state = 'ahead'; newest = '2.50.17' } -Says @($fromHere, ($greyedOut + 'n8n version 2\.51\.0 is newer than version 2\.50\.17, the latest stable version of n8n v2\.'))
Test-CutOffPage 'page-cut-off-other-option' @{ change_method = 'global' } $update -Says @(($unfinished -f 'installation', ' Select Custom install to complete it\.'),
    ($greyedOut + 'The change to npm global install was interrupted\. To complete it, select Custom install and the same folder\.\s*$'))
$cutMark.change = 'update'
# It is about the n8n that is chosen in the list, which is the newest one at first.
Test-Page 'page-cut-off-the-other-one' @($ownFolder, @{ Title = $docker2.Title; Date = $docker2.Date; Record = $docker2.Record + $cutMark + @{ change_method = 'docker' } }) @($ownNewest, $update, $update) `
    -Says @(($isUpdate + '\(5690\), '), '    Interrupted: update from n8n version 2\.46\.6') -SaysNot @('was interrupted')

# What is there now, and the backup, belong to one install option, and in Linux to one distribution. So that has to be finished first.
$finishFirst = '(?m)^Message: The last update in this folder was interrupted and must be completed first\. Select the install option "{0}"{1}, or select a different folder\.\s*$'
Test-Case -Name 'cut-folder-other-option' -InstallArgs $accountUpdate -Record ($inFolder + $cutMark + $ofFolder) -PreCreate ($n8nFiles + $oldFiles) -N8nThere '2.50.17' -ExpectExit 1 `
    -ExpectInLog @($finishFirst -f 'npm folder install', '') -ExpectNotInLog @('^== ', 'This folder already contains n8n \(install option')
Test-Case -Name 'cut-wsl-other-linux' -InstallArgs @('/METHOD=wsl', '/FAKEWSL=Ubuntu|2|Running;Debian|2|Running', '/WSLDISTRO=Debian') -Record ($knows246 + $cutMark + @{ change_method = 'wsl'; change_distro = 'Ubuntu' }) `
    -PreCreate 'start-n8n.cmd' -ExpectExit 1 -ExpectInLog @($finishFirst -f 'WSL2', ' and the Linux distribution "Ubuntu"') -ExpectNotInLog '^== '
Test-Case -Name 'cut-wsl-same-linux' -InstallArgs ($linuxUpdate + '/FAKEWSLN8N=2.50.17') -Record ($knows246 + $cutMark + @{ change_method = 'wsl'; change_distro = 'Ubuntu' }) -PreCreate 'start-n8n.cmd' -StopShortcut `
    -ExpectInLog @($doesItAgain, $isDone) -ExpectNotInLog 'must be completed first'

# --- Upgrade to n8n v3 ---------------------------------------------------------
# Only an n8n v2 in Docker can go on to n8n v3. n8n's own order is: the newest n8n v2, its Migration Report, then n8n v3.
$newest2 = @{ have = '2.50.18'; state = 'newest'; newest = '2.50.18'; newest3 = '3.6.8' }
$isRepair = '(?m)^  \(o\) Repair n8n: '
$canUpgrade = '(?m)^  \( \) Upgrade to n8n v3: Upgrades n8n from version 2\.\d+\.\d+ to version 3\.6\.8\. Check Settings > Migration Report in n8n first\.\s*$'
$noUpgrade = '(?m)^  \(-\) Upgrade to n8n v3: '
$hubFails = 'hub.docker.com: The remote name could not be resolved.'
Test-Page 'page-upgrade' @($docker2) @($ownNewest, $newest2) `
    -Says @($n8nIsThere, $canUpgrade, '(?s)\n  \(o\) Repair n8n: [^\n]*\n(?:      [^\n]*\n)*  \( \) Upgrade to n8n v3: [^\n]*\n(?:      [^\n]*\n)*  \(-\) Restore a backup: [^\n]*\n(?:      [^\n]*\n)*  \( \) Custom install: ')
Test-Page 'page-upgrade-newest-2-first' @($docker2) @($ownNewest, ($update + @{ newest3 = '3.6.8' })) `
    -Says @($isUpdate, ($noUpgrade + 'n8n version 2\.50\.17 is required\. Select Update n8n first\.\s*$'))
Test-Page 'page-upgrade-newer-2' @($docker2) @($ownNewest, @{ have = '2.51.0'; state = 'ahead'; newest = '2.50.18'; newest3 = '3.6.8' }) -Says @($greyedOut, $canUpgrade)
# What is wrong with Docker, or with the check, stands at Update n8n already, with what to do about it.
Test-Page 'page-upgrade-docker-stopped' @($docker2) @($ownNewest, $newest2) -With @('/FAKEDOCKER=stopped', '/FAKEDOCKERMSG="the pipe docker_engine was not found"', '/FAKEDESKTOP=none') `
    -Says @(($greyedOut + 'Docker Desktop is not running\. Start Docker Desktop, then click Check again\.\r?\n      Tooltip: Error: '), ($noUpgrade + 'Docker Desktop is not running\.\s*$'))
Test-Page 'page-upgrade-starts-docker' @($docker2) @($ownNewest, $newest2) -With $isStopped `
    -Says @(($isRepair + '[^\r\n]*' + $tip + '[^\r\n]*' + $dockerIsDown), ($canUpgrade.Replace('\s*$', '') + $tip + 'The Migration Report lists the workflows that must be changed for n8n v3\.' + $dockerIsDown))
Test-Page 'page-upgrade-offline' @($docker2) @($offline, @{ have = '2.50.18'; state = 'error'; problem = $hubFails; problem3 = $hubFails }) `
    -Says @(($greyedOut + 'The update check failed\. Error: hub\.docker\.com: '), ($noUpgrade + 'The update check failed\.\s*$'))
Test-Page 'page-upgrade-3-not-known' @($docker2) @($ownNewest, @{ have = '2.50.18'; state = 'newest'; newest = '2.50.18'; problem3 = $hubFails }) `
    -Says @($isRepair, ($noUpgrade + 'The update check for n8n v3 failed\. Error: hub\.docker\.com: The remote name could not be resolved\. Check the internet connection, then click Check again\.\s*$'))
$neverUpgrades = @('Upgrade to n8n v3')
Test-Page 'page-upgrade-not-3' @($docker2) @($ownNewest, @{ have = '3.6.8'; state = 'newest'; newest = '3.6.8' }) `
    -Says @($isRepair + 'n8n version 3\.6\.8 is up to date\. ') -SaysNot $neverUpgrades
Test-Page 'page-upgrade-not-0' @($docker2) @($ownNewest, @{ have = '0.236.3'; state = 'other' }) -Says @($greyedOut) -SaysNot $neverUpgrades
Test-Page 'page-upgrade-not-nightly' @($docker2) @($ownNewest, @{ have = '2.51.0-nightly'; state = 'special' }) -Says @($greyedOut) -SaysNot $neverUpgrades
Test-Page 'page-upgrade-not-folder' @($ownFolder) @($ownNewest, $newest2) -Says @($isRepair + 'n8n version 2\.50\.18 is the latest version for this install option\. ') -SaysNot $neverUpgrades
Test-Page 'page-upgrade-not-account' @($userAccount) @($ownNewest, $newest2) -Says @($isRepair) -SaysNot $neverUpgrades
Test-Page 'page-upgrade-not-linux' @($linux) @($ownNewest, $newest2) -Says @($isRepair) -SaysNot $neverUpgrades
# It was cut off. As long as the n8n v2 is there, choosing it again finishes it. When the n8n v3 is there already, that one is installed again.
$cutUpgrade = @{ change = 'upgrade'; change_method = 'docker'; change_from = '2.50.18'; change_to = '3.6.8'; change_backup = $firstTry }
$unfinishedOne = @{ Title = $docker2.Title; Date = $docker2.Date; Record = $docker2.Record + $cutUpgrade }
foreach ($page in 'page-upgrade-cut-off', 'page-upgrade-cut-off-3-is-there', 'page-upgrade-cut-off-newer-2') { if (-not $Only -or $page -match $Only) { New-Backup 'other-install' $firstTry } }
Test-Page 'page-upgrade-cut-off' @($unfinishedOne) @($ownNewest, $newest2) `
    -Says @(($unfinished -f 'upgrade', " Select Upgrade to n8n v3 to complete it$orRestore"), $isRepair, $canUpgrade)
Test-Page 'page-upgrade-cut-off-3-is-there' @($unfinishedOne) @($ownNewest, @{ have = '3.6.8'; state = 'newest'; newest = '3.6.8' }) `
    -Says @(($unfinished -f 'upgrade', " Select Repair n8n to complete it$orRestore"), ($isRepair + 'n8n version 3\.6\.8 is up to date\. ')) -SaysNot '\) Upgrade to n8n v3'
Test-Page 'page-upgrade-cut-off-newer-2' @($unfinishedOne) @($ownNewest, @{ have = '2.50.18'; state = 'update'; newest = '2.50.19'; newest3 = '3.6.8' }) `
    -Says @(($unfinished -f 'upgrade', ' Select Restore a backup to roll back\.'), ($noUpgrade + 'n8n version 2\.50\.19 is required\. Select Update n8n first\.\r?\n      Tooltip: '))
# It was being changed to another install option, so that has to be finished first.
Test-Page 'page-upgrade-other-option' @(@{ Title = $docker2.Title; Date = $docker2.Date; Record = $docker2.Record + @{ change = 'install'; change_method = 'folder'; change_from = '2.50.18' } }) @($ownNewest, $newest2) `
    -Says @($greyedOut, ($noUpgrade + 'The change to npm folder install was interrupted\.\s*$'))

# The upgrade itself. The n8n version 2.50.18 of a first install is found, and the person chooses Upgrade to n8n v3.
function Get-Upgrade([string]$name) { return @('/FAKECHOICE=upgrade', $docker[2], '/FAKEDATASIZE=480') + $allReady + (Set-Answer $name @($ownNewest, $newest2)) }
$first2 = $docker + '/DOCKERVERSION=2'
$goesTo3 = $twoToThree.Replace('2\.50\.17', '2\.50\.18')
$env2 = New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' } -from $dotEnv
$nodesTrue = 'N8N_UNVERIFIED_PACKAGES_ENABLED=true'
$env3 = New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=3.6.8' } @($nodesTrue, $codeTime) $dotEnv
$staysAsItWas = ' To keep the current behavior, {0} was added to \.env\.'
$nodesStay = 'n8n v2 allows unverified community nodes by default, n8n v3 does not\.' + ($staysAsItWas -f $nodesTrue)
$timeStays = 'The default timeout of Code nodes is 300 seconds in n8n v2 and 60 seconds in n8n v3\.' + ($staysAsItWas -f $codeTime)
Test-Case -Name 'upgrade-no' -NoDir -First $first2 -DotEnv $env2 -InstallArgs (Get-Upgrade 'upgrade-no') -ExpectExit 1 -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog @($goesTo3 -f 0) -ExpectNotInLog @('docker-pull', 'docker compose stop')
Test-Case -Name 'upgrade-yes' -NoDir -First $first2 -DotEnv $env2 -InstallArgs ((Get-Upgrade 'upgrade-yes') + '/FAKEANSWER=yes') -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog @(($summary + 'Upgrade n8n from version 2\.50\.18 to version 3\.6\.8' + $closed), ($versionIs -f '3\.6\.8'), ($goesTo3 -f 1), '(?m)^Please wait while Setup upgrades n8n on your computer\.\r?$',
        "(?s)docker-pull\.ps1`" -Version 3\.6\.8 .*docker compose stop.*== Creating a backup\.\.\..*$(Get-Mark 'upgrade' '2\.50\.18').*$composeStarts.*$isDone", $nodesStay, $timeStays,
        ('(?m)^The last page: Upgrade Complete\r?\nn8n version 3\.6\.8 has been installed\. Workflows, credentials and settings were preserved\.\s+' + $asBefore), (Get-BackupAtTheEnd 'upgrade' '2\.50\.18-')) `
    -ExpectFile @{ '.env' = $env3 }
# Lines that are there stay, and the one that Setup has put into every .env with a # in front is used.
$ownLines = @('N8N_RUNNERS_TASK_TIMEOUT=900', $nodesFalse)
Test-Case -Name 'upgrade-own-lines' -NoDir -First $first2 -DotEnv (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' } $ownLines $dotEnv) `
    -InstallArgs ((Get-Upgrade 'upgrade-own-lines') + '/FAKEANSWER=yes') -StopShortcut -AfterUninstall $onlyDotEnv -ExpectInLog @('Settings preserved\. Only the n8n version was changed in \.env\.') `
    -ExpectNotInLog @($nodesStay, $timeStays) -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=3.6.8' } $ownLines $dotEnv) }
Test-Case -Name 'upgrade-line-with-hash' -NoDir -First $first2 -DotEnv (New-Settings @{ 'N8N_VERSION=2.46.6' = "N8N_VERSION=2.50.18`r`n#$codeTime" } $nodesTrue $dotEnv) `
    -InstallArgs ((Get-Upgrade 'upgrade-line-with-hash') + '/FAKEANSWER=yes') -StopShortcut -AfterUninstall $onlyDotEnv -ExpectInLog @($timeStays) `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = "N8N_VERSION=3.6.8`r`n$codeTime" } $nodesTrue $dotEnv) }
# What was chosen on the page counts, whatever the command line says about the version.
Test-Case -Name 'upgrade-switches' -NoDir -First $first2 -DotEnv $env2 -InstallArgs ((Get-Upgrade 'upgrade-switches') + @('/FAKEANSWER=yes', '/DOCKERVERSION=2', '/DOCKERTAG=2.50.17')) `
    -StopShortcut -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $env3 }
# Up to version 0.3.1 it was a container without Docker Compose, and there is no .env yet.
Test-Case -Name 'upgrade-031' -NoDir -First $first2 -Record $from031 -InstallArgs ((Get-Upgrade 'upgrade-031') + '/FAKEANSWER=yes') -StopShortcut `
    -ExpectInLog (@(($goesTo3 -f 1), "(?s)$(Get-Mark 'upgrade' '2\.50\.18').*$($aside -f 'flows').*$composeStarts.*docker rm flows-before-update") +
        (Get-EnvLines @($nodesTrue, '# Time limit for Code nodes in seconds (n8n v3 default: 60):', 'N8N_VERSION=3.6.8')) + (Get-EnvLines @($codeTime)))
Test-Case -Name 'upgrade-does-not-start' -NoDir -First $first2 -DotEnv $env2 -InstallArgs ((Get-Upgrade 'upgrade-does-not-start') + '/FAKEANSWER=yes' + $cannotStart) -ExpectExit 3 `
    -StopShortcut -AfterUninstall $onlyDotEnv `
    -ExpectInLog @("(?s)$(Get-Mark 'upgrade' '2\.50\.18').*== Rolling back to n8n version 2\.50\.18.*would put back [^\r\n]*\\\.env.*would put back [^\r\n]*\\n8n-installer\.ini",
        (Get-LastMessage 'Upgrade failed' "n8n version 3\.6\.8 did not start\.\s+Rolled back to n8n version 2\.50\.18\. $dataIsBack\r?\n\r?\nError: The database is damaged\."))
foreach ($case in 'upgrade-again', 'upgrade-again-3-is-there') { if (-not $Only -or $case -match $Only) { New-Backup $case $firstTry } }
Test-Case -Name 'upgrade-again' -NoDir -First $first2 -Record ($inDocker + $cutUpgrade) -DotEnv $env2 -InstallArgs ((Get-Upgrade 'upgrade-again') + '/FAKEANSWER=yes') -StopShortcut -Left @('.env', 'backups') `
    -ExpectInLog @("(?s)The last upgrade was interrupted\. Setup completes it now\..*docker compose stop.*$(Get-Mark 'upgrade' '2\.50\.18' $firstTry).*$isDone", '(?m)^The last page: Upgrade Complete') `
    -ExpectFile @{ '.env' = $env3 }
# The n8n v3 had taken its place, and it does not start. So Setup goes back to the n8n v2, with the data and the settings from before.
Test-Case -Name 'upgrade-again-3-is-there' -NoDir -First $first2 -Record ($inDocker + $cutUpgrade) -DotEnv $env3 -InstallArgs (@('/FAKECHOICE=update', $docker[2], '/FAKEDATASIZE=480', '/FAKEDATA=3.6.8') + $allReady + $cannotStart +
        (Set-Answer 'upgrade-again-3-is-there' @($ownNewest, @{ have = '3.6.8'; state = 'newest'; newest = '3.6.8' }))) -ExpectExit 3 -StopShortcut -Left @('.env', 'backups') `
    -ExpectInLog @("(?s)$(Get-Mark 'repair' '2\.50\.18' $firstTry).*== Rolling back to n8n version 2\.50\.18.*would put back [^\r\n]*\\\.env.*$($fromBackup -f '2026-12-21_06-40')",
        (Get-LastMessage 'Repair failed' ('n8n version 3\.6\.8 did not start\.\s+Rolled back to n8n version 2\.50\.18\. ' + ($sinceThen -f '3\.6\.8-') + '\r?\n\r?\nError: The database is damaged\.')))

# --- Restore a backup ---------------------------------------------------------
# The first page offers it when there is a complete backup. Each one here has only what differs from the usual lines of New-Backup.
$backupOf22 = @{ name = 'n8n-2.46.6-2026-12-22_06-40'; made = '2026-12-22 06:40:12'; to = '2.50.17' }
$backupOf21 = @{ name = $firstTry }
$backupOf9 = @{ name = 'n8n-2.35.7-2026-12-09_19-12'; made = '2026-12-09 19:12:00'; to = '2.46.6'; version = '2.35.7'; bytes = '1234' }
function Test-Restore([string]$Name, [hashtable[]]$Backups, [object[]]$Installs, [object[]]$Answer, [string[]]$Says, [string[]]$SaysNot = @(), [string[]]$With = $allReady) {
    if ($Only -and $Name -notmatch $Only) { return }
    foreach ($backup in $Backups) { New-Backup 'other-install' $backup.name $backup }
    Test-Page $Name $Installs $Answer -Says $Says -SaysNot $SaysNot -With $With
}
$canRestore = '(?m)^  \( \) Restore a backup: {0}\.\s*$'
$noRestore = '(?m)^  \(-\) Restore a backup: '
$noBackupYet = $noRestore + 'No backup available\.\r?\n      Tooltip: A backup is created before every update\.\s*$'
$threeBackups = @($backupOf21, $backupOf9, $backupOf22)
$the3 = $canRestore -f '3 backups available\. Latest: December 22, 2026, 06:40'
Test-Restore 'page-restore' $threeBackups @($ownFolder) @($ownNewest, $update) `
    -Says @($the3, '(?s)\n  \(o\) Update n8n [^\n]*\n(?:      [^\n]*\n)*  \( \) Move to Docker: [^\n]*\n(?:      [^\n]*\n)*  \( \) Restore a backup: [^\n]*\n(?:      [^\n]*\n)*  \( \) Custom install: ')
Test-Restore 'page-restore-one' @($backupOf9) @($ownFolder) @($ownNewest, $update) -Says @($canRestore -f '1 backup available\. Created: December 9, 2026, 19:12')
Test-Restore 'page-restore-none' @() @($ownFolder) @($ownNewest, $update) -Says @($isUpdate, $noBackupYet)
if (-not $Only -or 'page-restore-not-complete' -match $Only) {
    foreach ($backup in $backupOf21, $backupOf22) { New-Backup 'other-install' $backup.name $backup }
    Remove-Item -Path (Join-Path $work "other-install\backups\$firstTry\backup.ini")
    Set-Content -Path (Join-Path $work "other-install\backups\$($backupOf22.name)\not complete.txt") -Value 'This backup is not complete.'
}
Test-Restore 'page-restore-not-complete' @() @($ownFolder) @($ownNewest, $update) -Says @($noBackupYet)
Test-Restore 'page-restore-next-to-upgrade' $threeBackups @($docker2) @($ownNewest, $newest2) `
    -Says @($the3, '(?s)\n  \(o\) Repair n8n: [^\n]*\n(?:      [^\n]*\n)*  \( \) Upgrade to n8n v3: [^\n]*\n(?:      [^\n]*\n)*  \( \) Restore a backup: [^\n]*\n(?:      [^\n]*\n)*  \( \) Custom install: ')
# It needs no internet to look at, and an older n8n may do with the Node.js that is there.
Test-Restore 'page-restore-offline' $threeBackups @($ownFolder) @($offline, @{ have = '2.46.6'; state = 'error'; problem = 'registry.npmjs.org: The remote name could not be resolved.' }) -Says @($greyedOut, $the3)
Test-Restore 'page-restore-old-node' $threeBackups @($linux) @($ownNewest, $needsNode) -Says @($greyedOut, $the3)
Test-Restore 'page-restore-nightly' $threeBackups @($docker2) @($ownNewest, @{ have = '3.8.0-nightly'; state = 'special' }) -Says @($greyedOut, $the3)
# The n8n of today is stopped and backed up first, so what runs it has to be there. What to do about that stands at Update n8n.
Test-Restore 'page-restore-docker-stopped' $threeBackups @($docker2) @($ownNewest, $update) -With @('/FAKEDOCKER=stopped', '/FAKEDOCKERMSG="the pipe docker_engine was not found"', '/FAKEDESKTOP=none') `
    -Says @($noRestore + 'Docker Desktop is not running\.\s*$')
Test-Restore 'page-restore-starts-docker' $threeBackups @($docker2) @($ownNewest, $update) -With $isStopped `
    -Says @($the3.Replace('\s*$', '') + $tip + 'Restores n8n, its settings and data\. The current installation is backed up first\.' + $dockerIsDown)
Test-Restore 'page-restore-node-22' $threeBackups @($userAccount) @($ownNewest, $update) -With @('/FAKENODE=22.24.0') -Says @($the3)
Test-Restore 'page-restore-node-22-no-rights' $threeBackups @($userAccount) @($ownNewest, $update) -With @('/FAKENODE=22.24.0', '/FAKESILENT=user') `
    -Says @($noRestore + 'Node\.js version 22\.24\.0 is not supported\. Node\.js v24 is required\.\s*$')
# When the distribution is gone its data is gone too. A backup brings both back.
Test-Restore 'page-restore-linux-gone' $threeBackups @($linux) @($ownNewest, $update) -With @('/FAKEWSL=Debian|2|Running') `
    -Says @(($the3.Replace('\s*$', '') + $tip + 'Restores n8n, its settings and data\. Ubuntu is installed in WSL2 first\.\s*$'),
        ($greyedOut + 'The Linux distribution "Ubuntu" is not installed in WSL2\. To restore a backup, select Restore a backup\. To install n8n in another distribution, select Custom install\.'))
Test-Restore 'page-restore-none-docker-stopped' @() @($docker2) @($ownNewest, $update) -With @('/FAKEDOCKER=stopped') -Says @($noBackupYet)
# It is about the n8n that is chosen in the list, which is the newest one at first.
Test-Restore 'page-restore-the-other-one' $threeBackups @($docker2, $ownFolder) @($ownNewest, $update, $update) -Says @(($isUpdate + '\(5690\), '), $noBackupYet)
# After an update that was cut off, it is only named when it can be chosen.
$cutInFolder2 = @{ Title = $ownFolder.Title; Date = $ownFolder.Date; Record = $ownFolder.Record + $cutMark + $ofFolder }
$cutInDocker2 = @{ Title = $docker2.Title; Date = $docker2.Date; Record = $docker2.Record + $cutMark + @{ change_method = 'docker' } }
Test-Restore 'page-restore-after-cut-off' $threeBackups @($cutInFolder2) @($ownNewest, $newIsThere) -Says @(($unfinished -f 'update', " Select Update n8n to complete it$orRestore"), $the3)
Test-Restore 'page-restore-cut-off-docker-stopped' $threeBackups @($cutInDocker2) @($ownNewest, $update) -With @('/FAKEDOCKER=stopped', '/FAKEDESKTOP=none') `
    -Says @(($unfinished -f 'update', ''), $greyedOut, ($noRestore + 'Docker Desktop is not running\.\s*$'))
Test-Restore 'page-restore-other-option' $threeBackups @(@{ Title = $docker2.Title; Date = $docker2.Date; Record = $docker2.Record + @{ change = 'install'; change_method = 'folder'; change_from = '2.50.18' } }) @($ownNewest, $newest2) `
    -Says @(($unfinished -f 'installation', ' Select Custom install to complete it\.'), ($noRestore + 'The change to npm folder install was interrupted\.\s*$'))
# When it was the restoring that was cut off, that is what the person wanted, so it is chosen.
$cutRestore = @{ change = 'restore'; change_method = 'folder'; change_from = '2.50.17'; change_to = '2.46.6'; change_backup = $backupOf22.name; change_restore = $firstTry }
$cutInRestore = @{ Title = $ownFolder.Title; Date = $ownFolder.Date; Record = $ownFolder.Record + $cutRestore }
Test-Restore 'page-restore-cut-off' $threeBackups @($cutInRestore) @($ownNewest, $newIsThere) `
    -Says @(($unfinished -f 'restore', ' Select Restore a backup to complete it or to roll back\.'), '(?m)^  \(o\) Restore a backup: ', '(?m)^  \( \) Repair n8n: ')
Test-Restore 'page-restore-cut-off-older-is-there' $threeBackups @($cutInRestore) @($ownNewest, $update) `
    -Says @(($unfinished -f 'restore', ' Select Restore a backup to complete it or to roll back\.'), '(?m)^  \(o\) Restore a backup: ', '(?m)^  \( \) Update n8n \(recommended\): Update available: n8n version 2\.50\.17 \(installed version: 2\.46\.6\)')
Test-Restore 'page-restore-cut-off-no-backup' @() @($cutInRestore) @($ownNewest, $newIsThere) -Says @(($unfinished -f 'restore', ' Select Repair n8n to reinstall n8n\.'), $isRepair, $noBackupYet)

# The page with the backups. /FAKEROW= is the one that a person would choose in the list. Without it that is the newest.
function Test-RestorePage([string]$Name, [hashtable[]]$Backups, [string[]]$Says, [string[]]$SaysNot = @(), [object[]]$Installs = @($ownFolder), [string[]]$With = @(), [string[]]$Has = $allReady, [hashtable]$Found = $update) {
    Test-Restore $Name $Backups $Installs @($ownNewest, $Found) -Says $Says -SaysNot $SaysNot -With ($Has + '/FAKECHOICE=restore' + $With)
}
$restorePage = '(?m)^The page "Select Backup": n8n, its settings and data are restored from the selected backup\.\r?\n  Date \| n8n version \| Size \| Created before\r?\n'
$row22 = 'December 22, 2026, 06:40 \| 2\.46\.6 \| 480 MB \| Update to version 2\.50\.17\r?\n'
$row21 = 'December 21, 2026, 06:40 \| 2\.46\.6 \| 480 MB \| Update to version 2\.50\.18\r?\n'
$row9 = 'December 9, 2026, 19:12 \| 2\.35\.7 \| 1 MB \| Update to version 2\.46\.6\r?\n'
$isReplaced = '(?m)^  Installs n8n version {0}\. Workflows, credentials, executions and settings are replaced\.'
$notInIt = ' Changes made after {0} are not included\.\s*$'
$todayFirst = '(?m)^\s*  The current installation is backed up first\.\s*$'
# Without the highlighted reason the backup can be restored, and then the port of the test is refused.
$goesOn = '(?m)^Message: Enter a port number from 1024 to 65534\.'
Test-RestorePage 'restore-page' $threeBackups `
    -Says @("$restorePage  \(o\) $row22  \( \) $row21  \( \) $row9", (($isReplaced -f '2\.46\.6') + ($notInIt -f 'December 22, 2026, 06:40')), $todayFirst, $goesOn)
Test-RestorePage 'restore-page-second' $threeBackups -With '/FAKEROW=3' `
    -Says @("$restorePage  \( \) $row22  \( \) $row21  \(o\) $row9", (($isReplaced -f '2\.35\.7') + ($notInIt -f 'December 9, 2026, 19:12')), $goesOn)
# What each one was made before. A backup.ini from another computer can say anything.
$n = 30
$kinds = foreach ($kind in @('update', '2.50.17'), @('upgrade', '3.6.8'), @('repair', '2.46.6'), @('install', '2.50.17'), @('move', '3.6.8'), @('restore', '2.35.7'), @('update', ''), @('cleaning', '2.50.17'), @('', '')) {
    @{ name = "n8n-2.46.6-2026-11-$($n)_06-40"; made = "2026-11-$n 06:40:12"; before = $kind[0]; to = $kind[1] }; $n--
}
$saysBefore = '(?m)^  \([o ]\) November {0}, 2026, 06:40 \| 2\.46\.6 \| 480 MB \| {1}\s*$'
Test-RestorePage 'restore-page-kinds' $kinds -Says @(($saysBefore -f 30, 'Update to version 2\.50\.17'), ($saysBefore -f 29, 'Upgrade to version 3\.6\.8'), ($saysBefore -f 28, 'Repair'), ($saysBefore -f 27, 'Installation of version 2\.50\.17'),
    ($saysBefore -f 26, 'Migration to Docker'), ($saysBefore -f 25, 'Restore of version 2\.35\.7'), ($saysBefore -f 24, 'Update'), ($saysBefore -f 23, 'Cleaning'), ($saysBefore -f 22, 'Unknown'))
# Setup did not know the version when it made the backup. An older n8n can fail on the data of a newer one, so n8n stays what it is.
$noVersion = @{ name = 'n8n-2026-12-21_06-40'; version = '' }
Test-RestorePage 'restore-page-no-version' @($noVersion) `
    -Says @("$restorePage  \(o\) December 21, 2026, 06:40 \| Unknown \| 480 MB \| ", (($isReplaced -f '2\.46\.6') + ' The backup does not specify the n8n version, so the installed version is used\.' + ($notInIt -f 'December 21, 2026, 06:40')), $goesOn)
$nobodyKnows = @{ Title = $ownFolder.Title; Date = $ownFolder.Date; Record = @{ method = 'folder'; port = '5690' } }
Test-RestorePage 'restore-page-no-version-at-all' @($noVersion) -Installs @($nobodyKnows) -Found @{ state = 'none'; newest = '2.50.17' } `
    -Says @('(?m)^  The n8n version of this backup is unknown, and the installed version could not be determined\. Enter the version in the line "version=" in [^\r\n]*\\other-install\\backups\\n8n-2026-12-21_06-40\\backup\.ini\.\s*$') `
    -SaysNot @(($isReplaced -f '[\d.]+'), $todayFirst, $goesOn)
Test-RestorePage 'restore-page-odd-version' @(@{ name = $firstTry; version = '2.46.6&calc' }) -SaysNot @(($isReplaced -f '[\d.]+'), $goesOn) `
    -Says @('(?m)^  The backup contains an invalid n8n version: "2\.46\.6&calc"\. Correct the line "version=" in [^\r\n]*\\backup\.ini\.\s*$')
# A backup of another install option brings that one back, so what it needs has to be there. (/FAKEDOCKER=missing and so on.)
$ofDocker = @{ name = $firstTry; method = 'docker' }
$goBack = 'then go back and click Check again\.'
Test-RestorePage 'restore-page-needs-docker' @($ofDocker) -Has (@('/FAKESYSTEM=build=19044') + $noDesktop) -SaysNot @(($isReplaced -f '[\d.]+'), $todayFirst, $goesOn) `
    -Says @('(?m)^  This backup uses the install option "Docker"\. ' + $needsNewerWindows + '\s*$')
Test-RestorePage 'restore-page-docker-stopped' @($ofDocker) -Has @('/FAKEDOCKER=stopped', '/FAKEDOCKERMSG="the pipe docker_engine was not found"', '/FAKEDESKTOP=none') -SaysNot @(($isReplaced -f '[\d.]+'), $goesOn) `
    -Says @("(?m)^  This backup uses the install option ""Docker""\. Docker Desktop is not running\. Start Docker Desktop, $goBack\r?\n      Tooltip: Error: the pipe docker_engine was not found\.\s*$")
$isReplacedInDocker = '(?m)^  Installs n8n version 2\.46\.6 with the install option "Docker"\. Workflows, credentials, executions and settings are replaced\. Changes made after December 21, 2026, 06:40 are not included\.' + $tip
Test-RestorePage 'restore-page-starts-docker' @($ofDocker) -Has $isStopped -Says @(($isReplacedInDocker + $dockerIsDown.Trim()), $goesOn)
Test-RestorePage 'restore-page-installs-docker' @($ofDocker) -Has $noDesktop -Says @(($isReplacedInDocker + $dockerIsMissing.Trim()), $goesOn)
$ofAccountOnly = @{ name = $firstTry; method = 'global' }
$isReplacedInAccount = '(?m)^  Installs n8n version 2\.46\.6 with the install option "npm global install"\. Workflows, credentials, executions and settings are replaced\. Changes made after December 21, 2026, 06:40 are not included\. '
Test-RestorePage 'restore-page-needs-node' @($ofAccountOnly) -Has @('/FAKENODE=') -Says @(($isReplacedInAccount + "$gets24$tip$forAllUsers\s*$"), $goesOn)
Test-RestorePage 'restore-page-node-22' @($ofAccountOnly) -Has @('/FAKENODE=22.24.0') -Says @(($isReplacedInAccount + ($isReplacedBy24 -f '22\.24\.0') + "$tip$forEverybody\s*$"), $goesOn)
Test-RestorePage 'restore-page-node-24' @($ofAccountOnly) -Has @('/FAKENODE=24.11.0') -Says @(($isReplacedInAccount.TrimEnd() + '\s*$'), $goesOn)
Test-RestorePage 'restore-page-node-22-no-rights' @($ofAccountOnly) -Has @('/FAKENODE=22.24.0', '/FAKESILENT=user') -SaysNot @(($isReplaced -f '[\d.]+'), $goesOn) `
    -Says @('(?m)^  This backup uses the install option "npm global install"\. Node\.js version 22\.24\.0 is not supported\. Node\.js v24 is required\. Run Setup as administrator to install Node\.js v24\.\s*$')
$ofLinux = @{ name = $firstTry; method = 'wsl' }
Test-RestorePage 'restore-page-needs-linux' @($ofLinux) -Has @('/FAKEWSLEXE=missing', '/FAKESILENT=user') -SaysNot @(($isReplaced -f '[\d.]+'), $goesOn) `
    -Says @('(?m)^  This backup uses the install option "WSL2"\. WSL2 is not installed\. Run "wsl --install -d Ubuntu" as administrator, restart Windows, then run Setup again\.\s*$')
if (-not $Only -or 'restore-page-other-linux' -match $Only) {
    New-Backup 'other-install' $firstTry $ofLinux
    Write-Record (Join-Path $work "other-install\backups\$firstTry\settings") $linux.Record
}
Test-RestorePage 'restore-page-other-linux' @() -Has @('/FAKEWSL=Debian|2|Running') `
    -Says @(($isReplacedInDocker.Replace('"Docker"', '"WSL2"').Replace($tip, '') + ' Ubuntu is installed in WSL2 first\.\s*$'), $goesOn)
# It kept its data in another database, and that is for the person to put back.
Test-RestorePage 'restore-page-database' @(@{ name = $firstTry; database = 'PostgreSQL' }) -SaysNot @(($isReplaced -f '[\d.]+'), 'Changes made after') `
    -Says @('(?m)^\s*  The backup does not include the PostgreSQL database\. Stop n8n and restore the database separately first\.\s*$',
        '(?m)^\s*  Installs n8n version 2\.46\.6\. Settings and the encryption key are replaced\.\s*$', $goesOn)
# It can have been copied from another computer, and not all of it.
$noData = 'Select a different backup\.\s*$'
if (-not $Only -or 'restore-page-no-data' -match $Only) {
    New-Backup 'other-install' $firstTry
    Remove-Item -Path (Join-Path $work "other-install\backups\$firstTry\data.tar")
}
Test-RestorePage 'restore-page-no-data' @() -Says @("(?m)^  The backup is incomplete: data\.tar is missing\. $noData") -SaysNot @(($isReplaced -f '[\d.]+'), $todayFirst, $goesOn)
if (-not $Only -or 'restore-page-half-of-it' -match $Only) {
    New-Backup 'other-install' $firstTry
    $tar = Join-Path $work "other-install\backups\$firstTry\data.tar"
    [IO.File]::WriteAllBytes($tar, [IO.File]::ReadAllBytes($tar)[0..699])
}
Test-RestorePage 'restore-page-half-of-it' @() -Says @(($isReplaced -f '2\.46\.6'), '(?m)^Message: The backup cannot be restored\. No changes were made\.\s+Select a different backup\.\s+Error: data\.tar is incomplete\.\s*$') -SaysNot $goesOn
Test-RestorePage 'restore-page-no-backup-of-today' @($backupOf21) -With '/BACKUP=0' -SaysNot $todayFirst `
    -Says @(($isReplaced -f '2\.46\.6'), '(?m)^  The current installation is not backed up \(/BACKUP=0\)\.\s*$', $goesOn)
# The backup that was being restored when it was cut off is the one that is chosen.
Test-RestorePage 'restore-page-cut-off' $threeBackups -Installs @($cutInRestore) -Found $newIsThere -Says @("$restorePage  \( \) $row22  \(o\) $row21  \( \) $row9", $goesOn)

# The restoring itself. /FAKECHOICE=restore goes on with the backup that is chosen in the list. The n8n of today is 2.50.17 here, and the
# one in the backup 2.46.6. Its data is put back last, and until n8n has started, n8n-installer.ini says where it all comes from.
$ofToday = @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }
function Get-Restore([string]$name, [hashtable]$found = $ofToday, [string]$number = '2.46.6') {
    return @('/FAKECHOICE=restore', "/FAKENUMBER=$number") + $allReady + (Set-Answer $name @($ownNewest, $found))
}
# Puts files in the folder "settings" of a backup: the record of the install, and other ones with their text.
function Set-InBackup([string]$case, [string]$name, [hashtable]$record, [hashtable]$files = @{}) {
    $dir = Join-Path $work "$case\backups\$name\settings"
    Write-Record $dir $record
    foreach ($file in $files.Keys) { [IO.File]::WriteAllText((Join-Path $dir $file), $files[$file]) }
}
$goesTo246 = $summary + 'Restore the backup of December 21, 2026, 06:40 \(n8n version 2\.46\.6\)' + $closed
$ofCurrent = '(?m)^Backup of the current installation:\r?\n +{0}\r?$'
$whileRestoring = '(?m)^Please wait while Setup restores n8n on your computer\.\r?$'
function Get-RestoreMark([string]$from = '2\.50\.17', [string]$backup = 'n8n-2\.50\.17-[^\r\n]*', [string]$dataOf = '2\.50\.17') {
    return (Get-Mark 'restore' $from $backup) + "n8n-installer\.ini: change_restore=$firstTry\r?\nn8n-installer\.ini: change_data_version=$dataOf\r?\n"
}
$dataFollows = "n8n-installer\.ini: change_data=$firstTry\r?\n"
$dataIsOld = 'n8n-installer\.ini: change_data_version=2\.46\.6\r?\n'
$isBack = '(?m)^The last page: Restore Complete\r?\nn8n version 2\.46\.6 has been restored\. Workflows, credentials, executions and settings are from the backup of December 21, 2026, 06:40\.\r?\n\r?\nTo start n8n, select Start n8n in the Start menu\.'
$noRestoring = 'Restore failed'
# What the last page says when Setup has completed an interrupted restore, or could not.
$wasCutOff = 'The interrupted restore was completed first|The last restore was interrupted(, and its backup|\. The incomplete data)'

# In a folder of its own. The port, and who can connect, belong to this computer, so they stay. All other settings are those of the backup.
$itsLines = @('set "MY_KEY=from the backup"', 'set "N8N_CHECK_UPDATES=0"', 'set "GENERIC_TIMEZONE=Asia/Tokyo"')
$itsSettings = New-Settings @{} $itsLines
$itsSettingsHere = New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"'; 'set "N8N_RUNNERS_BROKER_PORT=5679"' = 'set "N8N_RUNNERS_BROKER_PORT=5692"'
    'set "N8N_LISTEN_ADDRESS=127.0.0.1"' = 'set "N8N_LISTEN_ADDRESS=0.0.0.0"'
    'rem n8n answers on this computer only (see N8N_LISTEN_ADDRESS above).' = @($cookie, 'set "N8N_SECURE_COOKIE=false"') } $itsLines
$folderToday = @{ NoDir = $true; First = @('/METHOD=folder', '/PORT=5690'); Record = $inFolder; PreCreate = $withStart; N8nThere = '2.50.17'; Settings = $otherDevices }
$backupsStay = { param($dir) Test-Left $dir '.n8n', 'backups', 'n8n-env.cmd' }
function New-NpmBackup([string]$case, [hashtable]$record, [string]$settings, [string]$name = $firstTry, [hashtable]$lines = @{}) {
    if ($Only -and $case -notmatch $Only) { return }
    New-Backup $case $name $lines
    foreach ($file in '.env', 'compose.yml') { Remove-Item -Path (Join-Path $work "$case\backups\$name\settings\$file") -Force }
    Set-InBackup $case $name $record @{ 'n8n-env.cmd' = $settings }
}
function New-FolderBackup([string]$case, [string]$name = $firstTry, [hashtable]$lines = @{}) { New-NpmBackup $case $inFolder $itsSettings $name $lines }
$hasNode24 = '/FAKEFOLDERNODE=24.11.0'
$itsData = "== Restoring data\.\.\.\r?\n +[^\r\n]*\\\.n8n\r?\n.*would move everything in [^\r\n]*\\\.n8n to [^\r\n]*\\\.n8n\.old\r?\n" +
    ".*\\tar\.exe`"? -xf - --strip-components 1 $($fromBackup -f '2026-12-21_06-40').*$dataIsOld"
$oldOneStarts = "== Verifying n8n version 2\.46\.6\.\.\.\r?\n.*$hasStarted"
New-FolderBackup 'restore-folder'
Test-Case -Name 'restore-folder' @folderToday -InstallArgs ((Get-Restore 'restore-folder') + $hasNode24) -ExpectFile @{ 'n8n-env.cmd' = $itsSettingsHere } -AfterUninstall $backupsStay `
    -ExpectInLog @($goesTo246, ($ofCurrent -f '[^\r\n]*\\restore-folder\\backups'), 'Method: folder\s+Port: 5691\s+All devices: 1', $whileRestoring,
        '(?m)^Restore location of the data:\r?\n {6}[^\r\n]*\\restore-folder\\\.n8n\r?$',
        ("(?s)npm\.cmd`" install n8n@2\.46\.6 .*$stopsHere.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark).*$n8nAside.*$n8nIn.*$dataFollows.*would write [^\r\n]*\\n8n-env\.cmd" +
            ".*$itsData.*$changedGone.*$oldOneStarts.*$isDone.*$(Get-Deleted $n8nOld)"),
        $isBack, (Get-BackupAtTheEnd 'restore' '2\.50\.17-')) `
    -ExpectNotInLog @('Rolling back', 'reinstalled', 'n8n@2 ', 'would delete [^\r\n]*\\backups\\', '(?m)^Data location:')
# The backup holds the data only, as somebody has copied no more than that. So the settings stay what they are, and the last page says so.
New-FolderBackup 'restore-folder-no-settings'
if (-not $Only -or 'restore-folder-no-settings' -match $Only) { Remove-Item -Path (Join-Path $work "restore-folder-no-settings\backups\$firstTry\settings") -Recurse -Force }
Test-Case -Name 'restore-folder-no-settings' @folderToday -InstallArgs ((Get-Restore 'restore-folder-no-settings') + $hasNode24) -ExpectFile $untouched -AfterUninstall $backupsStay `
    -ExpectInLog @("(?s)$dataFollows.*$itsData", $isBack, '(?s)\nThe last page: .*The backup does not include n8n-env\.cmd\. The existing file was kept\.')
# The version of the restored n8n cannot be read.
New-FolderBackup 'restore-folder-version-unknown'
Test-Case -Name 'restore-folder-version-unknown' @folderToday -InstallArgs ((Get-Restore 'restore-folder-version-unknown' $ofToday '') + $hasNode24) -ExpectFile @{ 'n8n-env.cmd' = $itsSettingsHere } -AfterUninstall $backupsStay `
    -ExpectInLog @('(?m)^n8n is installed\.\r?$', $isBack.Replace('n8n version 2\.46\.6', 'n8n')) -ExpectNotInLog @('n8n  ')
# The backup does not say which n8n it is from, so n8n stays what it is.
New-FolderBackup 'restore-folder-no-version' $firstTry @{ version = '' }
Test-Case -Name 'restore-folder-no-version' @folderToday -InstallArgs ((Get-Restore 'restore-folder-no-version' $ofToday '2.50.17') + $hasNode24) -AfterUninstall $backupsStay `
    -ExpectInLog @(($summary + 'Restore the backup of December 21, 2026, 06:40 \(n8n version 2\.50\.17\)' + $closed), 'npm\.cmd" install n8n@2\.50\.17 ', '(?m)^The last page: Restore Complete\r?$')
# It is from a newer n8n than the one of today, and that can need a newer Node.js.
$node24There = 'n8n version 2\.50\.17 is later than the installed version and may require a later version of Node\.js\. Node\.js and n8n are reinstalled\.\r?\n'
New-FolderBackup 'restore-folder-newer' $firstTry @{ version = '2.50.17' }
Test-Case -Name 'restore-folder-newer' -NoDir -First @('/METHOD=folder') -Record $inFolder -PreCreate $withStart -N8nThere '2.46.6' -Settings $otherDevices -AfterUninstall $backupsStay `
    -InstallArgs ((Get-Restore 'restore-folder-newer' $update '2.50.17') + $hasNode24) `
    -ExpectInLog @(('(?m)^' + $node24There), "(?s)$($runsNpm.Replace('n8n@2 ', 'n8n@2\.50\.17 ') -f $newNode).*$nodeAside.*$n8nAside.*$nodeIn.*$n8nIn", '(?m)^The last page: Restore Complete\r?$') `
    -ExpectNotInLog @('Workflows and settings are preserved\.')
# What n8n needs to run is another question for the newest n8n than for an older one.
New-FolderBackup 'restore-folder-old-node'
Test-Case -Name 'restore-folder-old-node' -NoDir -First @('/METHOD=folder') -Record $inFolder -PreCreate $withStart -N8nThere '2.50.17' -Settings $otherDevices -AfterUninstall $backupsStay `
    -InstallArgs ((Get-Restore 'restore-folder-old-node' $renews) + '/FAKEFOLDERNODE=24.0.0') -ExpectInLog @('Node\.js version 24\.0\.0 is already installed in this folder\.', $isBack) -ExpectNotInLog @('reinstalled')

# Three backups stay, and the one that was restored too, however old it is.
$inBetween = 'n8n-2.46.6-2026-12-22_01-00', 'n8n-2.46.6-2026-12-22_02-00', 'n8n-2.46.6-2026-12-22_03-00', 'n8n-2.46.6-2026-12-22_04-00'
foreach ($name in $inBetween) { New-FolderBackup 'restore-folder-keeps-it' $name @{ made = $name.Substring(11).Replace('_', ' ').Replace('-00', ':00:12') } }
New-FolderBackup 'restore-folder-keeps-it'
Test-Case -Name 'restore-folder-keeps-it' @folderToday -InstallArgs ((Get-Restore 'restore-folder-keeps-it') + @($hasNode24, '/FAKEROW=5')) -AfterUninstall $backupsStay `
    -ExpectInLog @($goesTo246, "== Deleting old backups\.\.\.\r?\n  $($inBetween[0])\r?\n(?!  n8n-)", $isBack) -ExpectNotInLog @("would delete [^\r\n]*\\backups\\$firstTry")

# npm cannot bring the old n8n. Nothing is changed then, and n8n was not even stopped.
New-FolderBackup 'restore-folder-npm-fails'
Test-Case -Name 'restore-folder-npm-fails' @folderToday -InstallArgs ((Get-Restore 'restore-folder-npm-fails') + $hasNode24) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @(Get-LastMessage $noRestoring "$npmFailed\r?\n\r?\n$stillThere\r?\n\r?\n$pretended") -ExpectNotInLog @($stopsHere, 'would rename', '== Restoring data')
# The old one does not start, for example because the backup is not from this n8n. So everything is as it was again.
$todayStarts = "== Starting n8n version 2\.50\.17\.\.\.\r?\n.*$hasStarted"
$fromToday = "\\tar\.exe`"? -xf - --strip-components 1 <`"[^`"]*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar`""
$todayIsBack = 'n8n version 2\.46\.6 did not start\.\s+Rolled back to n8n version 2\.50\.17\. {0}\r?\n\r?\nError: The database is damaged\.'
New-FolderBackup 'restore-folder-back'
Test-Case -Name 'restore-folder-back' @folderToday -InstallArgs ((Get-Restore 'restore-folder-back') + $hasNode24 + $cannotStart) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @(("(?s)$itsData.*$changedGone.*$oldOneStarts.*== Rolling back to n8n version 2\.50\.17\.\.\..*would put back [^\r\n]*\\n8n-env\.cmd.*$n8nBack.*n8n-installer\.ini: change_data=n8n-2\.50\.17-$anyTime\r?\n" +
            ".*$fromToday.*$todayStarts.*$changedGone.*would put back [^\r\n]*\\n8n-installer\.ini"), (Get-LastMessage $noRestoring ($todayIsBack -f $dataIsBack))) -ExpectNotInLog @($isDone)

# The old one cannot take the place of the one of today, because another program holds on to a file.
New-FolderBackup 'restore-folder-held'
Test-Case -Name 'restore-folder-held' @folderToday -InstallArgs ((Get-Restore 'restore-folder-held') + @($hasNode24, '/FAKEHELD=node_modules')) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.50\.17.*$todayStarts.*$(Get-Deleted 'n8n-update')", (Get-LastMessage $noRestoring ($notReplaced -f '2\.50\.17'))) -ExpectNotInLog @('== Restoring data')

# Somebody has moved the data since that backup. It stays where it is today, and only what is in it is that of the backup.
$movedLine = 'set "N8N_USER_FOLDER=%N8N_HOME%"'
$movedTo = @{ $movedLine = 'set "N8N_USER_FOLDER=%N8N_HOME%\the flows"' }
$movedToday = $folderToday.Clone(); $movedToday.Settings = New-Settings $movedTo -from ($otherDevices.TrimEnd() -split '\r\n'); $movedToday.PreCreate = $withStart + 'the flows\.n8n\database.sqlite'
New-FolderBackup 'restore-folder-moved'
Test-Case -Name 'restore-folder-moved' @movedToday -InstallArgs ((Get-Restore 'restore-folder-moved') + $hasNode24) -ExpectFile @{ 'n8n-env.cmd' = (New-Settings $movedTo -from ($itsSettingsHere.TrimEnd() -split '\r\n')) } `
    -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'backups', 'n8n-env.cmd', 'the flows' } `
    -ExpectInLog @('(?s)== Restoring data\.\.\.\r?\n +[^\r\n]*\\the flows\\\.n8n\r?\n.*would move everything in [^\r\n]*\\the flows\\\.n8n to [^\r\n]*\\the flows\\\.n8n\.old\r?\n', $isBack, '(?m)^Restore location of the data:\r?\n +[^\r\n]*\\the flows\\\.n8n\r?$')
# One of the two files can have no such line, because somebody has deleted it. It is as today then too.
$noSuchLine = @{ $movedLine = '' }
New-NpmBackup 'restore-folder-moved-line' $inFolder (New-Settings $noSuchLine $itsLines)
Test-Case -Name 'restore-folder-moved-line' @movedToday -InstallArgs ((Get-Restore 'restore-folder-moved-line') + $hasNode24) `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings $noSuchLine $movedTo.$movedLine -from ($itsSettingsHere.TrimEnd() -split '\r\n')) } `
    -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'backups', 'n8n-env.cmd', 'the flows' } -ExpectInLog $isBack
$otherFlows = 'set "N8N_USER_FOLDER=D:\old flows"'
$noLineToday = $folderToday.Clone(); $noLineToday.Settings = New-Settings $noSuchLine -from ($otherDevices.TrimEnd() -split '\r\n')
New-NpmBackup 'restore-folder-no-line' $inFolder (New-Settings @{ $movedLine = $otherFlows } $itsLines)
Test-Case -Name 'restore-folder-no-line' @noLineToday -AfterUninstall $backupsStay -InstallArgs ((Get-Restore 'restore-folder-no-line') + $hasNode24) `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{ $movedLine = "rem $otherFlows" } -from ($itsSettingsHere.TrimEnd() -split '\r\n')) } -ExpectInLog $isBack

# n8n also reads a file .env in the folder that it starts in. That one belongs to the settings too.
$itsDotEnv = "EXECUTIONS_TIMEOUT=60`r`n"
$dotEnvToday = $folderToday.Clone(); $dotEnvToday.DotEnv = "EXECUTIONS_TIMEOUT=5`r`n"
$dotEnvStays = { param($dir) Test-Left $dir '.env', '.n8n', 'backups', 'n8n-env.cmd' }
foreach ($case in 'restore-folder-dotenv', 'restore-folder-dotenv-back') {
    New-FolderBackup $case
    if (-not $Only -or $case -match $Only) { [IO.File]::WriteAllText((Join-Path $work "$case\backups\$firstTry\settings\.env"), $itsDotEnv) }
}
Test-Case -Name 'restore-folder-dotenv' @dotEnvToday -InstallArgs ((Get-Restore 'restore-folder-dotenv') + $hasNode24) -ExpectFile @{ '.env' = $itsDotEnv } -AfterUninstall $dotEnvStays `
    -ExpectInLog @('(?m)^Restored from the backup: \.env\r?$', $isBack)
Test-Case -Name 'restore-folder-dotenv-back' @dotEnvToday -InstallArgs ((Get-Restore 'restore-folder-dotenv-back') + $hasNode24 + $cannotStart) -ExpectExit 3 -AfterUninstall $dotEnvStays `
    -ExpectInLog @('(?s)would write [^\r\n]*\\\.env\r?\n.*== Rolling back to n8n version 2\.50\.17.*would put back [^\r\n]*\\\.env\r?\n')
# Another line in the backup can lead to another place. Setup finds that out when its settings are there, and goes back. /FAKEPLACE= is
# that place, as n8n finds it with those settings.
New-FolderBackup 'restore-folder-elsewhere'
Test-Case -Name 'restore-folder-elsewhere' @folderToday -AfterUninstall $backupsStay -InstallArgs ((Get-Restore 'restore-folder-elsewhere') + $hasNode24 + '/FAKEPLACE="D:\old flows\.n8n"') -ExpectExit 3 `
    -ExpectNotInLog @('== Restoring data') -ExpectInLog @("(?s)$n8nIn.*$dataFollows.*would write [^\r\n]*\\n8n-env\.cmd.*== Rolling back to n8n version 2\.50\.17\.\.\..*$todayStarts",
        (Get-LastMessage $noRestoring ('The settings of this backup use a different data location: D:\\old flows\\\.n8n\. Current location: ' +
            "[^\r\n]*\\restore-folder-elsewhere\\\.n8n\.\r?\n\r?\nRolled back to n8n version 2\.50\.17\. $dataIsBack\r?\n\r?\nChange the data location in the settings of the backup first:\r?\n[^\r\n]*\\backups\\$firstTry\\settings")))
New-FolderBackup 'restore-folder-dotenv-today'
Test-Case -Name 'restore-folder-dotenv-today' @dotEnvToday -InstallArgs ((Get-Restore 'restore-folder-dotenv-today') + $hasNode24) -AfterUninstall $dotEnvStays `
    -ExpectInLog @('would rename [^\r\n]*\\\.env to [^\r\n]*\\\.env\.old\r?\n', '(?s)\nThe last page: .*\.env is not included in the backup and was renamed to \.env\.old\.\r?\n')

# The n8n of today has its data in another database, and that is in no backup. An older n8n does not change it, so when that one does
# not start, Setup can go back all the same.
$pgToday = $folderToday.Clone(); $pgToday.Settings = $otherDevices + "set `"DB_TYPE=postgresdb`"`r`n"
New-FolderBackup 'restore-folder-database'
Test-Case -Name 'restore-folder-database' @pgToday -InstallArgs ((Get-Restore 'restore-folder-database') + $hasNode24) -ExpectExit 1 -AfterUninstall $backupsStay `
    -ExpectInLog @($asksFirst + '0') -ExpectNotInLog @('npm\.cmd')
New-FolderBackup 'restore-folder-database-back' $firstTry @{ database = 'PostgreSQL' }
New-FolderBackup 'restore-folder-database-newer' $firstTry @{ database = 'PostgreSQL'; version = '2.50.18' }
Test-Case -Name 'restore-folder-database-back' @pgToday -InstallArgs ((Get-Restore 'restore-folder-database-back') + @($hasNode24, '/FAKEANSWER=yes') + $cannotStart) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @(($asksFirst + '1'), '(?m)^Restore location of the settings:\r?$', (Get-LastMessage $noRestoring ($todayIsBack -f $dataIsBack)))
Test-Case -Name 'restore-folder-database-newer' @pgToday -InstallArgs ((Get-Restore 'restore-folder-database-newer' $ofToday '2.50.18') + @($hasNode24, '/FAKEANSWER=yes') + $cannotStart) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @(Get-LastMessage $noRestoring 'n8n version 2\.50\.18 did not start\.\r?\n\r?\nA rollback to n8n version 2\.50\.17 is not possible because there is no backup of the data\.\r?\n\r?\nError: The database is damaged\.')
New-FolderBackup 'restore-folder-no-database' $firstTry @{ database = 'PostgreSQL' }
Test-Case -Name 'restore-folder-no-database' @folderToday -InstallArgs ((Get-Restore 'restore-folder-no-database') + $hasNode24) -AfterUninstall $backupsStay `
    -ExpectInLog @('(?m)^The last page: Restore Complete\r?\nn8n version 2\.46\.6 has been restored\. Settings and the encryption key are from the backup of December 21, 2026, 06:40\.\r?$')

# There is no backup of today. So the data of today stays in a folder of its own, and the last page says where.
$keptBeside = '(?s)\nThe last page: .*The previous data is not included in a backup and was kept in:\r?\n[^\r\n]*\\{0}\\\.n8n\.old\r?\n'
New-FolderBackup 'restore-folder-backup-off'
Test-Case -Name 'restore-folder-backup-off' @folderToday -InstallArgs ((Get-Restore 'restore-folder-backup-off') + @($hasNode24, '/BACKUP=0')) -AfterUninstall $backupsStay `
    -ExpectInLog @(($ofCurrent -f 'None \(/BACKUP=0\)'), $isBack, ($keptBeside -f 'restore-folder-backup-off')) -ExpectNotInLog @($changedGone, '== Creating a backup', 'Backup created before')
$couldNotToday = '\? The current installation could not be backed up\.\s+No changes were made\. Without a backup, the current installation cannot be restored later\.\s+Do you want to continue anyway\?\s+Error: Windows could not copy the data\.\s+-> {0}'
New-FolderBackup 'restore-folder-backup-fails'
Test-Case -Name 'restore-folder-backup-fails' @folderToday -InstallArgs ((Get-Restore 'restore-folder-backup-fails') + @($hasNode24, $copyFails)) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @(($couldNotToday -f 0), (Get-LastMessage $noRestoring "The current installation could not be backed up\.\s+No changes were made\.\s+Error: $whyNot")) -ExpectNotInLog @('would rename')
New-FolderBackup 'restore-folder-backup-fails-yes'
Test-Case -Name 'restore-folder-backup-fails-yes' @folderToday -InstallArgs ((Get-Restore 'restore-folder-backup-fails-yes') + @($hasNode24, $copyFails, '/FAKEANSWER=yes')) -AfterUninstall $backupsStay `
    -ExpectInLog @(($couldNotToday -f 1), $isBack, ($keptBeside -f 'restore-folder-backup-fails-yes')) -ExpectNotInLog @($changedGone)
New-FolderBackup 'restore-folder-off-back'
Test-Case -Name 'restore-folder-off-back' @folderToday -InstallArgs ((Get-Restore 'restore-folder-off-back') + @($hasNode24, '/BACKUP=0') + $cannotStart) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @(Get-LastMessage $noRestoring ('n8n version 2\.46\.6 did not start\.\r?\n\r?\nA rollback to n8n version 2\.50\.17 is not possible because there is no backup of the data\.\r?\n\r?\n' +
        'The previous data is not included in a backup and was kept in:\r?\n[^\r\n]*\\restore-folder-off-back\\\.n8n\.old\r?\n\r?\nError: The database is damaged\.')) -ExpectNotInLog @('(?s)== Restoring data.*== Restoring data')

# It was cut off. $t1 is the backup of that day's n8n. Restoring again starts from the beginning, and today's n8n is still the one from
# before the first try.
$t1 = 'n8n-2.50.17-2026-12-22_06-40'
$cutThere = @{ change = 'restore'; change_method = 'folder'; change_from = '2.50.17'; change_to = '2.46.6'; change_backup = $t1; change_restore = $firstTry; change_data_version = '2.50.17' }
$cutInData = $cutThere + @{ change_data = $firstTry }
function New-CutRestore([string]$case) {
    New-FolderBackup $case
    if (-not $Only -or $case -match $Only) {
        New-Backup $case $t1 @{ made = '2026-12-22 06:40:12'; before = 'restore'; to = '2.46.6'; version = '2.50.17' }
        Set-InBackup $case $t1 $inFolder @{ 'n8n-env.cmd' = $otherDevices }
    }
}
$cutFolder = @{ NoDir = $true; First = @('/METHOD=folder', '/PORT=5690'); PreCreate = $withStart + $oldFiles; N8nThere = '2.46.6'; Settings = $otherDevices; AfterUninstall = $backupsStay }
$didNotFinish = '(?m)^The last restore was interrupted\.\r?$'
$inThatOne = Get-BackupAtTheEnd 'restore' '2\.50\.17-' '2026-12-22_06-40'
$sinceT1 = "The data was restored from the backup of December 22, 2026, 06:40\. Later changes are included in this backup:\r?\n[^\r\n]*\\backups\\n8n-2\.50\.17-$anyTime"
New-CutRestore 'restore-again'
Test-Case -Name 'restore-again' @cutFolder -Record ($inFolder + $cutInData) -InstallArgs ((Get-Restore 'restore-again' @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }) + $hasNode24) `
    -ExpectFile @{ 'n8n-env.cmd' = $itsSettingsHere } `
    -ExpectInLog @($goesTo246, $didNotFinish, "(?s)$stopsHere.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark '2\.50\.17' $t1).*$dataFollows.*$itsData.*$oldOneStarts.*$isDone", $isBack, $inThatOne) `
    -ExpectNotInLog @('(?s)== Restoring data.*== Restoring data', $wasCutOff, 'Workflows and settings are preserved\.')
New-CutRestore 'restore-again-back'
Test-Case -Name 'restore-again-back' @cutFolder -Record ($inFolder + $cutInData) -InstallArgs ((Get-Restore 'restore-again-back' @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }) + $hasNode24 + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.50\.17.*$n8nBack.*n8n-installer\.ini: change_data=$t1\r?\n.*-xf - --strip-components 1 <`"[^`"]*\\backups\\$t1\\data\.tar`".*$todayStarts",
        (Get-LastMessage $noRestoring ($todayIsBack -f $sinceT1)))
# Update n8n finishes it too. The settings and the data were being put back, so that is done first, and the update goes on with those.
$updatesCut = @('/FAKECHOICE=update', '/FAKENUMBER=2.50.17', $hasNode24) + $allReady
$finishesData = '(?s)\r?\nThe last page: Update Complete\r?\n.*The interrupted restore was completed first\. The data is from the backup of December 21, 2026, 06:40\.'
New-CutRestore 'restore-cut-then-update'
Test-Case -Name 'restore-cut-then-update' @cutFolder -Record ($inFolder + $cutInData) -InstallArgs ($updatesCut + (Set-Answer 'restore-cut-then-update' @($ownNewest, @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }))) `
    -ExpectFile @{ 'n8n-env.cmd' = $itsSettingsHere } `
    -ExpectInLog @($didNotFinish, "(?s)npm\.cmd`" install n8n@2 .*$(Get-Mark 'update' '2\.50\.17' $t1).*$dataFollows.*would write [^\r\n]*\\n8n-env\.cmd.*$itsData.*== Verifying n8n version 2\.50\.17\.\.\..*$isDone", $finishesData)
# It was cut off before that, so settings and data are still those of today.
New-CutRestore 'restore-cut-early'
Test-Case -Name 'restore-cut-early' @cutFolder -Record ($inFolder + $cutThere) -InstallArgs ($updatesCut + (Set-Answer 'restore-cut-early' @($ownNewest, @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }))) -ExpectFile $untouched `
    -ExpectInLog @("(?s)npm\.cmd`" install n8n@2 .*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-Mark 'update' '2\.50\.17' $t1).*$isDone") -ExpectNotInLog @('== Restoring data', $wasCutOff)
# There was no backup of that day, so its data stays in the folder where it was put.
$cutAlone = $cutInData.Clone(); $cutAlone.Remove('change_backup')
New-FolderBackup 'restore-again-no-backup'
Test-Case -Name 'restore-again-no-backup' @cutFolder -Record ($inFolder + $cutAlone + @{ change_aside = 'C:\kept\.n8n.old' }) -InstallArgs ((Get-Restore 'restore-again-no-backup' @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }) + $hasNode24) `
    -ExpectInLog @($isBack, '(?s)\nThe last page: .*The data from before the last restore is not included in a backup and was kept in:\r?\nC:\\kept\\\.n8n\.old\r?\n') -ExpectNotInLog @('would delete C:\\kept')

# It was cut off while the data was on its way, and n8n's database is not in its place. So nobody has used n8n since then, and what is there is
# only a part of the data. No backup is made of that, and nobody is asked. When the backup of that day is there, the part goes.
$cutPart = $cutFolder.Clone(); $cutPart.PreCreate = $withStart.Where({ $_ -ne '.n8n\database.sqlite' }) + $oldFiles + '.n8n\nodes\package.json'
$cutAnswer = @($ownNewest, @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' })
$whatWasThere = 'The last restore was interrupted\. The incomplete data was kept in:\r?\n{0}\r?\n'
New-CutRestore 'restore-cut-part'
Test-Case -Name 'restore-cut-part' @cutPart -Record ($inFolder + $cutInData) -InstallArgs ($updatesCut + (Set-Answer 'restore-cut-part' $cutAnswer)) `
    -ExpectInLog @($onlyPart, "(?s)$dataFollows.*$itsData.*== Removing the previous data \(included in the backup\)\.\.\.\r?\n.*$isDone", $finishesData) -ExpectNotInLog ($asksNothing + 'The incomplete data was kept in')
# Without that backup nobody can say what the part is from, so it stays too.
New-FolderBackup 'restore-cut-part-kept'
Test-Case -Name 'restore-cut-part-kept' @cutPart -Record ($inFolder + $cutAlone + @{ change_aside = 'C:\kept\.n8n.old' }) -InstallArgs ($updatesCut + (Set-Answer 'restore-cut-part-kept' $cutAnswer)) `
    -ExpectInLog @($onlyPart, "(?s)\nThe last page: .*The data from before the last restore is not included in a backup and was kept in:\r?\nC:\\kept\\\.n8n\.old\r?\n.*$($whatWasThere -f '[^\r\n]*\\restore-cut-part-kept\\\.n8n\.old')") `
    -ExpectNotInLog ($asksNothing + @('would delete C:\\kept', '== Removing the previous data'))
# A backup is restored again. No new backup is made of the part, so the last page names the backup of that day. When the restored n8n does not
# start, that backup brings back what was there before the first try.
New-CutRestore 'restore-cut-part-again'
Test-Case -Name 'restore-cut-part-again' @cutPart -Record ($inFolder + $cutInData) -InstallArgs ((Get-Restore 'restore-cut-part-again' @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }) + $hasNode24) `
    -ExpectInLog @($onlyPart, "(?s)$dataFollows.*$itsData.*$isDone",
        $isBack.Replace('To start n8n', 'The previous installation is included in the backup of December 22, 2026, 06:40\.\r?\n\r?\nTo start n8n')) -ExpectNotInLog ($asksNothing + 'Backup created before')
New-CutRestore 'restore-cut-part-back'
Test-Case -Name 'restore-cut-part-back' @cutPart -Record ($inFolder + $cutInData) -InstallArgs ((Get-Restore 'restore-cut-part-back' @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }) + $hasNode24 + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @($onlyPart, (Get-LastMessage $noRestoring ($todayIsBack -f 'The data was restored from the backup of December 22, 2026, 06:40\.'))) -ExpectNotInLog $asksNothing
# The backup that was being put back is not there any more. Then nothing brings the rest, so the person decides.
if (-not $Only -or 'restore-cut-part-gone' -match $Only) { New-Backup 'restore-cut-part-gone' $t1 @{ made = '2026-12-22 06:40:12'; before = 'restore'; to = '2.46.6'; version = '2.50.17' } }
Test-Case -Name 'restore-cut-part-gone' @cutPart -Record ($inFolder + $cutInData) -InstallArgs ($updatesCut + (Set-Answer 'restore-cut-part-gone' $cutAnswer)) -ExpectExit 1 `
    -ExpectInLog @("(?m)^\? The backup could not be created\.\s+No changes were made\. Do you want to continue without a backup\?\s+Error: The n8n database database\.sqlite was not found in [^\r\n]*\\\.n8n\.\s+-> 0") -ExpectNotInLog 'is incomplete'

# Without that backup there is nothing to go back to. What was there when this run began is in the one that it has made.
New-FolderBackup 'restore-again-no-backup-fails'
Test-Case -Name 'restore-again-no-backup-fails' @cutFolder -Record ($inFolder + $cutAlone) -ExpectExit 3 `
    -InstallArgs ((Get-Restore 'restore-again-no-backup-fails' @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }) + $hasNode24 + $cannotStart) `
    -ExpectInLog @(Get-LastMessage $noRestoring ('n8n version 2\.46\.6 did not start\.\s+A rollback to n8n version 2\.50\.17 is not possible\. The last restore was interrupted, and there is no backup from before it\. ' +
            "The data from before this run is included in the backup:\r?\n[^\r\n]*\\backups\\n8n-2\.50\.17-$anyTime\r?\n\r?\nError: The database is damaged\."))

# An update was cut off, and the person wants to go back. That is what the backup from before it is for.
$cutInUpdate = @{ change = 'update'; change_method = 'folder'; change_from = '2.46.6'; change_to = '2.50.17'; change_backup = $firstTry }
New-FolderBackup 'restore-after-cut-update'
Test-Case -Name 'restore-after-cut-update' -NoDir -First @('/METHOD=folder', '/PORT=5690') -Record ($inFolder + $cutInUpdate) -PreCreate ($withStart + $oldFiles) -N8nThere '2.50.17' -Settings $otherDevices -AfterUninstall $backupsStay `
    -InstallArgs ((Get-Restore 'restore-after-cut-update') + $hasNode24) `
    -ExpectInLog @('(?m)^The last update was interrupted\.\r?$', "(?s)\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark '2\.46\.6' $firstTry).*$dataFollows.*$itsData.*$oldOneStarts.*$isDone", $isBack)

# For the user account and in Linux npm puts the old n8n in the place of the one of today, so that comes after the backup of today. The
# settings and the data come last here too.
$npmToday = Join-Path $work 'npm-today'
New-Item -ItemType Directory -Path "$npmToday\node_modules\n8n" -Force | Out-Null
Set-Content -Path "$npmToday\node_modules\n8n\package.json" -Value '{ "name": "n8n", "version": "2.50.17" }' -Encoding ascii
function New-CutNpmRestore([string]$case, [hashtable]$record, [string]$settings, [string]$today) {
    New-NpmBackup $case $record $settings
    New-NpmBackup $case $record $today $t1 @{ made = '2026-12-22 06:40:12'; before = 'restore'; to = '2.46.6'; version = '2.50.17' }
}
# (Which n8n npm brings is written down when it is there.)
$npmRestoreMark = (Get-RestoreMark).Replace('n8n-installer\.ini: change_to=[^\r\n]+\r?\n', '')
$getsOld = 'npm install -g n8n@2\.46\.6 --allow-scripts=sqlite3 --no-fund'
$hasOld = 'n8n-installer\.ini: change_to=2\.46\.6\r?\n'
$bringsToday = 'npm install -g n8n@2\.50\.17 --allow-scripts=sqlite3 --prefer-offline --no-fund'
$noOldOne = @('/FAKEFAIL="install -g n8n@2.46.6 "', '/FAKETOOLSAID="npm error code ENOTFOUND"')
$itStayed = 'n8n could not be installed{0}\. npm failed with exit code 1\.\s+Rolled back to n8n version 2\.50\.17\. ' + $dataIsBack + '\r?\n\r?\nError: npm error code ENOTFOUND\.'
$hasOldNow = @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }

$atHome = $forAccount.Clone(); $atHome.Remove('set "N8N_PORT=5678"')
$itsAtHome = New-Settings $atHome $itsLines
$itsAtHomeHere = New-Settings ($forAccount + @{ 'set "N8N_RUNNERS_BROKER_PORT=5679"' = 'set "N8N_RUNNERS_BROKER_PORT=5692"' }) $itsLines
$inAccount = @{ method = 'global'; port = '5691'; lan = '0'; n8n_version = '2.50.17' }
$accountToday = @{ NoDir = $true; First = @('/METHOD=global', '/FAKENODE=24.11.0', '/PORT=5691'); PreCreate = @('start-n8n.cmd'); Settings = (New-Settings $forAccount)
    AfterUninstall = { param($dir) Test-Left $dir 'backups', 'n8n-env.cmd' } }
$atHomeNow = @{ 'n8n-env.cmd' = $itsAtHomeHere }
Invoke-WithEnv 'npm_config_prefix' $npmToday {
    New-NpmBackup 'restore-global' $inAccount $itsAtHome
    Test-Case -Name 'restore-global' @accountToday -Record $inAccount -InstallArgs ((Get-Restore 'restore-global') + '/FAKEDATASIZE=480') -ExpectFile $atHomeNow `
        -ExpectInLog @($goesTo246, $isBack, (Get-BackupAtTheEnd 'restore' '2\.50\.17-'),
            "(?s)$stopsHere.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$npmRestoreMark.*$getsOld.*$hasOld.*$dataFollows.*would write [^\r\n]*\\n8n-env\.cmd.*$itsData.*$changedGone.*$oldOneStarts.*$isDone") `
        -ExpectNotInLog @('Rolling back', $npmGets, '--prefer-offline', 'would delete [^\r\n]*\\backups\\')
    New-NpmBackup 'restore-global-back' $inAccount $itsAtHome
    Test-Case -Name 'restore-global-back' @accountToday -Record $inAccount -InstallArgs ((Get-Restore 'restore-global-back') + '/FAKEDATASIZE=480' + $cannotStart) -ExpectExit 3 `
        -ExpectInLog @(("(?s)$itsData.*$changedGone.*$oldOneStarts.*== Rolling back to n8n version 2\.50\.17\.\.\..*would put back [^\r\n]*\\n8n-env\.cmd.*$bringsToday.*n8n-installer\.ini: change_data=n8n-2\.50\.17-$anyTime\r?\n" +
                ".*$fromToday.*$todayStarts.*$changedGone.*$recordBack"), (Get-LastMessage $noRestoring ($todayIsBack -f $dataIsBack))) -ExpectNotInLog @($isDone)
    # npm cannot bring the old one. The one of today is still there, and nothing else was changed.
    New-NpmBackup 'restore-global-npm-fails' $inAccount $itsAtHome
    Test-Case -Name 'restore-global-npm-fails' @accountToday -Record $inAccount -InstallArgs ((Get-Restore 'restore-global-npm-fails') + '/FAKEDATASIZE=480' + $noOldOne) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
        -ExpectInLog @((Get-LastMessage $noRestoring ($itStayed -f '')), "(?s)$asksOldOne.*$todayStarts") -ExpectNotInLog @($dataFollows, '== Restoring data', $bringsToday)
}
$cutAccount = $cutThere.Clone(); $cutAccount.change_method = 'global'
Invoke-WithEnv 'npm_config_prefix' $npmFolder {
    New-CutNpmRestore 'restore-again-global' $inAccount $itsAtHome $accountToday.Settings
    Test-Case -Name 'restore-again-global' @accountToday -Record ($inAccount + $cutAccount + @{ change_data = $firstTry }) -InstallArgs ((Get-Restore 'restore-again-global' $hasOldNow) + '/FAKEDATASIZE=480') -ExpectFile $atHomeNow `
        -ExpectInLog @($didNotFinish, "(?s)$stopsHere.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark '2\.50\.17' $t1).*$getsOld.*$dataFollows.*$itsData.*$oldOneStarts.*$isDone", $isBack, $inThatOne) `
        -ExpectNotInLog @('(?s)== Restoring data.*== Restoring data')
    # It was cut off when the old n8n was there and the data was still that of today. An older n8n cannot use that. So when npm brings no
    # other one, Setup goes back.
    New-CutNpmRestore 'restore-cut-global-npm-fails' $inAccount $itsAtHome $accountToday.Settings
    Test-Case -Name 'restore-cut-global-npm-fails' @accountToday -Record ($inAccount + $cutAccount) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
        -InstallArgs (@('/FAKECHOICE=update', '/FAKENUMBER=2.50.17', '/FAKEDATASIZE=480') + $allReady + $npmFails + (Set-Answer 'restore-cut-global-npm-fails' @($ownNewest, $hasOldNow))) `
        -ExpectInLog @("(?s)$npmGets.*== Rolling back to n8n version 2\.50\.17\.\.\..*$bringsToday.*$todayStarts.*$recordBack",
            (Get-LastMessage 'Update failed' "n8n could not be installed\. npm failed with exit code 1\.\s+Rolled back to n8n version 2\.50\.17\. $sinceT1\r?\n\r?\nError: npm error code ENOTFOUND\.")) -ExpectNotInLog @('The existing n8n installation was not changed')
}

$oldExtra = 'set "N8N_EXTRA=%N8N_EXTRA%export MY_KEY=old; "'
$itsInLinux = New-Settings @{ 'set "N8N_PORT=5691"' = 'set "N8N_PORT=5678"'; 'set "GENERIC_TIMEZONE=Asia/Tokyo"' = 'set "GENERIC_TIMEZONE=Africa/Cairo"' } $oldExtra $wslSettings
$itsInLinuxHere = New-Settings @{ 'set "GENERIC_TIMEZONE=Asia/Tokyo"' = 'set "GENERIC_TIMEZONE=Africa/Cairo"' } $oldExtra $wslSettings
$inLinuxNow = $inUbuntu + @{ n8n_version = '2.50.17' }
$linuxToday = @{ NoDir = $true; First = ($againInLinux + @('/WSLDISTRO=Ubuntu', '/PORT=5691')); PreCreate = @('start-n8n.cmd'); Settings = (New-Settings -from $wslSettings); StopShortcut = $true
    AfterUninstall = { param($dir) Test-Left $dir 'backups', 'n8n-env.cmd' } }
$linuxGetsOld = "wsl\.exe -d Ubuntu -u root --exec sh -c `"[^`"]*$getsOld"
$linuxBringsToday = "wsl\.exe -d Ubuntu -u root --exec sh -c `"[^`"]*PATH=/usr/bin:[^`"]*$bringsToday"
$linuxItsData = $linuxUnpacked.Replace(($fromBackup -f $anyTime), ($fromBackup -f '2026-12-21_06-40')) + ".*$dataIsOld"
$linuxTodayGone = $linuxChangedGone.Replace('Removing temporary data\.\.\.', 'Removing the previous data \(included in the backup\)\.\.\.')
$linuxFromToday = "== Restoring data\.\.\.\r?\n +/home/ken/\.n8n \(Ubuntu\)\r?\n.*exec tar -xf - --strip-components=1`" <`"[^`"]*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar`""
$hasTodayThere = @('/FAKEWSLN8N=2.50.17', '/FAKEDATASIZE=480')
New-NpmBackup 'restore-wsl' $inUbuntu $itsInLinux
Test-Case -Name 'restore-wsl' @linuxToday -Record $inLinuxNow -InstallArgs ((Get-Restore 'restore-wsl') + $hasTodayThere) -ExpectFile @{ 'n8n-env.cmd' = $itsInLinuxHere } `
    -ExpectInLog @($goesTo246, $isBack, (Get-BackupAtTheEnd 'restore' '2\.50\.17-'), '(?m)^Restore location of the data:\r?\n      \\\\wsl\$\\Ubuntu\\home\\ken\\\.n8n \(Ubuntu: /home/ken/\.n8n\)\r?$',
        "(?s)$looksInUbuntu.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$npmRestoreMark.*$linuxGetsOld.*$hasOld.*$dataFollows.*would write [^\r\n]*\\n8n-env\.cmd.*$linuxItsData.*$linuxTodayGone.*$oldOneStarts.*$isDone") `
    -ExpectNotInLog @('Rolling back', $npmGets, '--prefer-offline', 'Workflows and settings are preserved')
# The distribution of today is gone, with n8n and its data. Setup installs it again, and there is nothing to back up first. Nobody offers this one for
# download, as somebody has imported it, so an Ubuntu gets its name. The Linux user has the name from the record.
$inGone = $inUbuntu.Clone(); $inGone.wsl_distro = 'n8n-linux'
New-NpmBackup 'restore-distro-gone' $inGone $itsInLinux
Test-Case -Name 'restore-distro-gone' @linuxToday -Record ($inGone + @{ n8n_version = '2.50.17' }) -ExpectFile @{ 'n8n-env.cmd' = $itsInLinuxHere } `
    -InstallArgs (@('/FAKEWSL=Debian|2|Running') + (Get-Restore 'restore-distro-gone').Where({ $_ -notlike '/FAKEWSL=*' }) + '/FAKEWSLINSTALL="notfound|ok"') `
    -ExpectInLog @(("(?s)  n8n-linux \(WSL2\): Not installed\r?\n.*\\wsl\.exe --install n8n-linux --no-launch\r?\n.*  `"n8n-linux`" is not available for download\. Ubuntu is installed as `"n8n-linux`"\.\r?\n.*" +
            "\\wsl\.exe --install Ubuntu --name n8n-linux --no-launch\r?\n.*" + ($newUser -f 'n8n-linux', 'ken') + ".*  n8n-linux \(WSL2\): Installed\r?\n.*" +
            "wsl\.exe -d n8n-linux -u root --exec sh -c `"[^`"]*npm install -g n8n@2\.46\.6 .*== Restoring data\.\.\.\r?\n +/home/ken/\.n8n \(n8n-linux\)\r?\n.*$isDone"), $goesTo246, $isBack) `
    -ExpectNotInLog @('== Creating a backup', 'The current installation is backed up', '\\backups\\n8n-2\.50\.17-', 'Rolling back')
New-NpmBackup 'restore-wsl-back' $inUbuntu $itsInLinux
Test-Case -Name 'restore-wsl-back' @linuxToday -Record $inLinuxNow -InstallArgs ((Get-Restore 'restore-wsl-back') + $hasTodayThere + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @(("(?s)$linuxItsData.*$linuxTodayGone.*$oldOneStarts.*== Rolling back to n8n version 2\.50\.17\.\.\..*would put back [^\r\n]*\\n8n-env\.cmd.*$linuxBringsToday" +
            ".*n8n-installer\.ini: change_data=n8n-2\.50\.17-$anyTime\r?\n.*$linuxFromToday.*$todayStarts.*$linuxChangedGone.*$recordBack"), (Get-LastMessage $noRestoring ($todayIsBack -f $dataIsBack))) -ExpectNotInLog @($isDone)
# In Linux the data is moved with a line for N8N_EXTRA. The backup has another one than today, so Setup adds a line.
New-NpmBackup 'restore-wsl-moved' $inUbuntu $itsInLinux
Test-Case -Name 'restore-wsl-moved' @linuxToday -Record $inLinuxNow -InstallArgs ((Get-Restore 'restore-wsl-moved') + $hasTodayThere + '/FAKESETTINGS="N8N_USER_FOLDER=/data/my n8n"' + '/FAKEPLACE=/home/ken/.n8n') `
    -ExpectInLog @(('(?m)^Added to n8n-env\.cmd to keep the data folder: ' + [regex]::Escape('set "N8N_EXTRA=%N8N_EXTRA%export N8N_USER_FOLDER=''/data/my n8n''; "') + '\r?$'),
        '(?s)would write [^\r\n]*\\n8n-env\.cmd.*would write [^\r\n]*\\n8n-env\.cmd.*== Restoring data\.\.\.\r?\n +/data/my n8n/\.n8n \(Ubuntu\)', $isBack)
New-NpmBackup 'restore-wsl-npm-fails' $inUbuntu $itsInLinux
Test-Case -Name 'restore-wsl-npm-fails' @linuxToday -Record $inLinuxNow -InstallArgs ((Get-Restore 'restore-wsl-npm-fails') + $hasTodayThere + $noOldOne) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @((Get-LastMessage $noRestoring ($itStayed -f ' in Ubuntu')), "(?s)$linuxAsks.*$todayStarts") -ExpectNotInLog @($dataFollows, '== Restoring data', $bringsToday)
# The backup is from before the first update from version 0.3.1, so its settings are at the top of its start script.
New-NpmBackup 'restore-wsl-from-031' $inUbuntu ''
if (-not $Only -or 'restore-wsl-from-031' -match $Only) {
    $inIt = Join-Path $work "restore-wsl-from-031\backups\$firstTry\settings"
    Remove-Item -Path "$inIt\n8n-env.cmd"
    [IO.File]::WriteAllText((Join-Path $inIt 'start-n8n.cmd'), (New-OldStart $changedPart))
}
Test-Case -Name 'restore-wsl-from-031' @linuxToday -Record $inLinuxNow -InstallArgs ((Get-Restore 'restore-wsl-from-031') + $hasTodayThere) `
    -ExpectInLog @($movedPart, $zoneIsOff, $isBack) -ExpectNotInLog @('The backup does not include ', 'Settings preserved\. n8n-env\.cmd was not changed')
$cutLinux = $cutThere.Clone(); $cutLinux.change_method = 'wsl'; $cutLinux.change_distro = 'Ubuntu'
New-CutNpmRestore 'restore-again-wsl' $inUbuntu $itsInLinux $linuxToday.Settings
Test-Case -Name 'restore-again-wsl' @linuxToday -Record ($inLinuxNow + $cutLinux + @{ change_data = $firstTry }) -InstallArgs ((Get-Restore 'restore-again-wsl' $hasOldNow) + @('/FAKEWSLN8N=2.46.6', '/FAKEDATASIZE=480')) `
    -ExpectFile @{ 'n8n-env.cmd' = $itsInLinuxHere } -ExpectNotInLog @('(?s)== Restoring data.*== Restoring data') `
    -ExpectInLog @($didNotFinish, "(?s)\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark '2\.50\.17' $t1).*$linuxGetsOld.*$dataFollows.*$linuxItsData.*$oldOneStarts.*$isDone", $isBack, $inThatOne)
New-CutNpmRestore 'restore-cut-wsl-npm-fails' $inUbuntu $itsInLinux $linuxToday.Settings
Test-Case -Name 'restore-cut-wsl-npm-fails' @linuxToday -Record ($inLinuxNow + $cutLinux) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -InstallArgs (@('/FAKECHOICE=update', '/FAKENUMBER=2.50.17', '/FAKEWSLN8N=2.46.6', '/FAKEDATASIZE=480') + $allReady + $npmFails + (Set-Answer 'restore-cut-wsl-npm-fails' @($ownNewest, $hasOldNow))) `
    -ExpectInLog @("(?s)$linuxGets.*== Rolling back to n8n version 2\.50\.17\.\.\..*$linuxBringsToday.*$todayStarts.*$recordBack",
        (Get-LastMessage 'Update failed' "n8n could not be installed in Ubuntu\. npm failed with exit code 1\.\s+Rolled back to n8n version 2\.50\.17\. $sinceT1\r?\n\r?\nError: npm error code ENOTFOUND\.")) -ExpectNotInLog @('The existing n8n installation was not changed')

# In Docker the names, the port, who can connect and the secret of the two containers belong to this computer, so they stay. All other
# settings are those of the backup. Its compose.yml and n8n-task-runners.json come back byte for byte, and with them what somebody changed.
$itsFiles = @{ 'compose.yml' = "# The one of the backup`r`nname: ours`r`n"; 'n8n-task-runners.json' = "{ ""of"": ""the backup"" }`r`n"
    '.env' = (New-Settings @{ 'GENERIC_TIMEZONE = Asia/Tokyo' = 'GENERIC_TIMEZONE = Africa/Cairo'; 'TZ=Asia/Tokyo' = 'TZ=Africa/Cairo' } 'MY_KEY=from the backup' $dotEnv) }
function Get-Sha256([string]$text) {
    $sha = [Security.Cryptography.SHA256]::Create()
    return [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($text))).Replace('-', '').ToLower()
}
function New-DockerBackup([string]$case, [hashtable]$files = $itsFiles, [string]$name = $firstTry, [hashtable]$lines = @{}, [hashtable]$record = @{}) {
    if ($Only -and $case -notmatch $Only) { return }
    New-Backup $case $name $lines
    $itsRecord = $inDocker.Clone()
    $itsRecord.compose_sha256 = Get-Sha256 $itsFiles.'compose.yml'; $itsRecord.runners_sha256 = Get-Sha256 $itsFiles.'n8n-task-runners.json'
    foreach ($key in $record.Keys) { $itsRecord[$key] = $record[$key] }
    Set-InBackup $case $name $itsRecord $files
}
function Get-DockerToday([string]$version) {
    $today = Get-InFolder $version
    $today.Record.compose_sha256 = $ofTest; $today.Record.runners_sha256 = $ofTest
    return $today + @{ NoDir = $true; First = $first2; PreCreate = $ownFiles; StopShortcut = $true; AfterUninstall = { param($dir) Test-Left $dir '.env', 'backups' } }
}
$dockerToday = Get-DockerToday '2.50.17'
$dockerHere = @($docker[2], '/FAKEDATASIZE=480')
$dockerGetsOld = 'docker-pull\.ps1" -Version 2\.46\.6 '
$readsFiles = 'docker compose config --quiet'
$dockerWrites = 'would write [^\r\n]*\\compose\.yml.*would write [^\r\n]*\\n8n-task-runners\.json.*would write [^\r\n]*\\\.env'
$dockerItsData = "== Restoring data\.\.\.\r?\n +/home/node/\.n8n\r?\n.*$($emptied -f 'flows').*docker\.exe cp - `"flows:/home/node`" $($fromBackup -f '2026-12-21_06-40').*$dataIsOld"
$dockerStartsIt = "== Starting n8n version 2\.46\.6\.\.\.\r?\n.*$composeStarts"
$dockerFromToday = "docker\.exe cp - `"flows:/home/node`" <`"[^`"]*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar`""
$dockerTodayStarts = "== Starting n8n version 2\.50\.17\.\.\.\r?\n.*$composeStarts"
$asksHub = 'Checking Docker Hub'
$itsOwnFile = '(?m)^Restored from the backup: {0}\r?$'
New-DockerBackup 'restore-docker'
Test-Case -Name 'restore-docker' @dockerToday -InstallArgs ((Get-Restore 'restore-docker') + $dockerHere) -ExpectFile $itsFiles `
    -ExpectInLog @($goesTo246, 'Method: docker\s+Port: 5685\s+All devices: 0', '(?m)^n8n version: 2\.46\.6\r?\nTime zone: Africa/Cairo\r?$', '(?m)^Restore location of the data:\r?\n[^\r\n]*flows_data',
        ("(?s)$readsFiles.*$dockerGetsOld.*docker compose stop.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark).*$dataFollows.*$dockerWrites.*$dockerItsData.*$dockerStartsIt.*$isDone" +
            ".*docker rmi docker\.io/n8nio/n8n:2\.50\.17"),
        ($itsOwnFile -f 'compose\.yml'), ($itsOwnFile -f 'n8n-task-runners\.json'), ($itsOwnFile -f '\.env'), $isBack, (Get-BackupAtTheEnd 'restore' '2\.50\.17-')) `
    -ExpectNotInLog @('Rolling back', $asksHub, 'was modified and was not replaced', 'runners-config\.js', 'is older than the version of the data', 'would delete [^\r\n]*\\backups\\', '(?m)^Data location:')
# The backup was copied from another computer, where everything had another name. The secret of the containers is there too. What is typed
# on the command line about the version does not count, as the data belongs to the n8n of the backup.
$itsNames = @{ 'COMPOSE_PROJECT_NAME=flows' = 'COMPOSE_PROJECT_NAME=theirs'; 'CONTAINER_NAME=flows' = 'CONTAINER_NAME=theirs'; 'DATA_VOLUME=flows_data' = 'DATA_VOLUME=their_data'
    'HOST_IP=127.0.0.1' = 'HOST_IP='; 'HOST_PORT="5685"' = 'HOST_PORT=5700'; 'N8N_RUNNERS_AUTH_TOKEN=5ec2e7' = 'N8N_RUNNERS_AUTH_TOKEN=theirs' }
$fromThere = $itsFiles.Clone()
$fromThere.'.env' = New-Settings $itsNames @('N8N_SECURE_COOKIE=false', 'N8N_WEBHOOK_URL=http://localhost:5700/') $dotEnv
$onlyWhatBelongs = '(?m)^Restored from the backup: {0}\. Settings of this computer and changed options were updated\.\r?$'
New-DockerBackup 'restore-docker-other-computer' $fromThere -record @{ docker_name = 'theirs'; docker_volume = 'their_data'; docker_project = 'theirs'; port = '5700'; lan = '1' }
Test-Case -Name 'restore-docker-other-computer' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-other-computer') + $dockerHere + '/DOCKERTAG=2.50.18') `
    -ExpectFile @{ '.env' = (New-Settings @{ 'HOST_PORT="5685"' = 'HOST_PORT=5685' } @('N8N_SECURE_COOKIE=true', 'N8N_WEBHOOK_URL=http://localhost:5685/') $dotEnv) } `
    -ExpectInLog @('Method: docker\s+Port: 5685\s+All devices: 0', "(?s)$dockerGetsOld.*$dockerItsData.*$isDone", ($onlyWhatBelongs -f '\.env'), $isBack) -ExpectNotInLog @('their_data', '-Version 2\.50\.18')
# Today other devices can connect to one address of this computer only. After an older backup that has not opened up.
$oneAddress = @{ 'HOST_IP=127.0.0.1' = 'HOST_IP=192.168.1.5' }
$openThen = $itsFiles.Clone(); $openThen.'.env' = New-Settings @{ 'HOST_IP=127.0.0.1' = 'HOST_IP=' } 'N8N_SECURE_COOKIE=false' $dotEnv
$closedToday = $dockerToday.Clone(); $closedToday.DotEnv = New-Settings ($oneAddress + @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.17' }) -from $dotEnv
New-DockerBackup 'restore-docker-address' $openThen
Test-Case -Name 'restore-docker-address' @closedToday -InstallArgs ((Get-Restore 'restore-docker-address') + $dockerHere) -ExpectInLog @('All devices: 1', $isBack) `
    -ExpectFile @{ '.env' = (New-Settings $oneAddress 'N8N_SECURE_COOKIE=false' $dotEnv) }

# The old one does not start. Everything is as it was today, and so are the files.
New-DockerBackup 'restore-docker-back'
Test-Case -Name 'restore-docker-back' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-back') + $dockerHere + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @(("(?s)$dockerItsData.*$dockerStartsIt.*== Rolling back to n8n version 2\.50\.17\.\.\..*$n8nSaid.*$takenAway.*would put back [^\r\n]*\\\.env.*would put back [^\r\n]*\\compose\.yml.*would put back [^\r\n]*\\n8n-task-runners\.json" +
            ".*docker compose create.*$($asksAgain -f 'Dir').*n8n-installer\.ini: change_data=n8n-2\.50\.17-$anyTime\r?\n.*$($emptied -f 'flows').*$dockerFromToday.*$dockerTodayStarts.*$recordBack"),
        (Get-LastMessage $noRestoring ($todayIsBack -f $dataIsBack))) -ExpectNotInLog @($isDone, 'docker rmi', 'docker compose down')
New-DockerBackup 'restore-docker-download-fails'
Test-Case -Name 'restore-docker-download-fails' @dockerToday -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -InstallArgs ((Get-Restore 'restore-docker-download-fails') + $dockerHere + @('/FAKEFAIL="docker-pull"', '/FAKETOOLSAID="Error response from daemon: no such host"')) `
    -ExpectInLog @(Get-LastMessage $noRestoring 'The Docker image of n8n version 2\.46\.6 could not be downloaded\.\r?\n\r?\nError response from daemon: no such host[^\r\n]*') `
    -ExpectNotInLog @('docker compose stop', '== Creating a backup', 'would write', 'n8n-installer\.ini: change')

# Somebody has copied the data only. So the settings and the files of today stay, and only the version in them is changed. Docker Compose
# reads the files that will count before anything is changed, so there it reads those of today.
$hasMistake = @('/FAKEFAIL="config --quiet"', '/FAKETOOLSAID="services.n8n.environment must be a mapping"')
New-DockerBackup 'restore-docker-no-settings'
New-DockerBackup 'restore-docker-no-settings-mistake'
foreach ($case in 'restore-docker-no-settings', 'restore-docker-no-settings-mistake') {
    if (-not $Only -or $case -match $Only) { Remove-Item -Path (Join-Path $work "$case\backups\$firstTry\settings") -Recurse -Force }
}
Test-Case -Name 'restore-docker-no-settings' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-no-settings') + $dockerHere) -ExpectFile @{ '.env' = (New-Settings -from $dotEnv) } `
    -ExpectInLog @("(?s)$dockerGetsOld.*runners-config\.js.*$dataFollows.*$dockerWrites.*$dockerItsData.*$isDone", 'Settings preserved\. Only the n8n version was changed in \.env\.', $isBack,
        '(?s)\nThe last page: .*The backup does not include \.env\. The current settings were kept\.') -ExpectNotInLog @($asksHub, 'was modified and was not replaced', 'Restored from the backup: ')
Test-Case -Name 'restore-docker-no-settings-mistake' @dockerToday -DryRunSwitch '/DRYRUN=fail' -ExpectExit 1 `
    -InstallArgs ((Get-Restore 'restore-docker-no-settings-mistake') + $dockerHere + $hasMistake) `
    -ExpectInLog @('Docker Compose could not read the configuration\.\s+No changes were made\.') -ExpectNotInLog @('docker-pull')
New-DockerBackup 'restore-docker-mistake'
Test-Case -Name 'restore-docker-mistake' @dockerToday -DryRunSwitch '/DRYRUN=fail' -ExpectExit 1 -InstallArgs ((Get-Restore 'restore-docker-mistake') + $dockerHere + $hasMistake) -ExpectNotInLog @('docker-pull', 'docker compose stop') `
    -ExpectInLog @("Docker Compose could not read the configuration of the backup\.\s+No changes were made\. Check the configuration files in this folder:\r?\n[^\r\n]*\\restore-docker-mistake\\backups\\$firstTry\\settings\r?\n\r?\nError: services\.n8n\.environment must be a mapping\.")
# The backup does not say which n8n it is from, so n8n stays what it is.
$latestThen = $itsFiles.Clone(); $latestThen.'.env' = $itsFiles.'.env'.Replace('N8N_VERSION=2.46.6', 'N8N_VERSION=latest')
New-DockerBackup 'restore-docker-no-version' $latestThen -lines @{ version = '' }
Test-Case -Name 'restore-docker-no-version' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-no-version' $ofToday '2.50.17') + $dockerHere) `
    -ExpectFile @{ '.env' = $itsFiles.'.env'.Replace('N8N_VERSION=2.46.6', 'N8N_VERSION=2.50.17') } -ExpectInLog @('docker-pull\.ps1" -Version 2\.50\.17 ', '(?m)^The last page: Restore Complete\r?$') -ExpectNotInLog @($asksHub)

# Somebody had changed compose.yml then, and has changed it since too. The one from then comes back, and today's is in the backup of today.
$changedThen = $itsFiles.Clone(); $changedThen.'compose.yml' = "# Mine`r`nname: ours`r`n"
$changedToday = $dockerToday.Clone(); $changedToday.Record = $dockerToday.Record.Clone(); $changedToday.Record.compose_sha256 = 'x'
$changedToday.AfterUninstall = { param($dir) Test-Left $dir '.env', 'backups', 'compose.yml' }
New-DockerBackup 'restore-docker-changed-files' $changedThen
Test-Case -Name 'restore-docker-changed-files' @changedToday -InstallArgs ((Get-Restore 'restore-docker-changed-files') + $dockerHere) -ExpectFile $changedThen `
    -ExpectInLog @(($itsOwnFile -f 'compose\.yml'), $isBack) -ExpectNotInLog @('was modified and was not replaced', 'compose\.new\.yml would contain')
# Docker Compose also reads a file with what somebody adds to it. The one of the backup comes back, and one that is there only today must not count
# any more. So that it is not lost, it gets another name.
$withOverride = $itsFiles + @{ 'compose.override.yml' = "services:`r`n  n8n:`r`n    mem_limit: 2g`r`n" }
$otherOverride = $dockerToday.Clone(); $otherOverride.PreCreate = $ownFiles + @('compose.override.yaml', 'compose.override.yaml.old', 'docker-compose.override.yml')
$otherOverride.AfterUninstall = { param($dir) Test-Left $dir '.env', 'backups', 'compose.override.yaml', 'compose.override.yaml.old', 'docker-compose.override.yml' }
$setAsideToday = '{0} is not included in the backup and was renamed to {1}\.'
New-DockerBackup 'restore-docker-override' $withOverride
Test-Case -Name 'restore-docker-override' @otherOverride -InstallArgs ((Get-Restore 'restore-docker-override') + $dockerHere) -ExpectFile $withOverride `
    -ExpectInLog @(($itsOwnFile -f 'compose\.override\.yml'), 'would rename [^\r\n]*\\compose\.override\.yaml to [^\r\n]*\\compose\.override\.yaml\.old2\r?\n', 'would rename [^\r\n]*\\docker-compose\.override\.yml to [^\r\n]*\.yml\.old\r?\n',
        ('(?s)\nThe last page: .*' + ($setAsideToday -f 'compose\.override\.yaml', 'compose\.override\.yaml\.old2') + '\r?\n\r?\n' + ($setAsideToday -f 'docker-compose\.override\.yml', 'docker-compose\.override\.yml\.old')))
# These additions can need another file too. That one is in no backup, but it can be in the folder of today, so Docker Compose looks there as well.
New-DockerBackup 'restore-docker-other-file' $withOverride
Test-Case -Name 'restore-docker-other-file' @dockerToday -DryRunSwitch '/DRYRUN=fail' `
    -InstallArgs ((Get-Restore 'restore-docker-other-file') + $dockerHere + @('/FAKEFAIL="compose config --quiet"', '/FAKETOOLSAID="env file more.env not found"')) `
    -ExpectInLog @(('(?s)docker compose config --quiet.*docker compose --project-directory \. --env-file "{0}\.env" -f "{0}compose\.yml" -f "{0}compose\.override\.yml" config --quiet.*{1}' -f
        "[^`"]*\\backups\\$firstTry\\settings\\", $dockerGetsOld), $isBack)
New-DockerBackup 'restore-docker-override-back' $withOverride
Test-Case -Name 'restore-docker-override-back' @otherOverride -InstallArgs ((Get-Restore 'restore-docker-override-back') + $dockerHere + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @('(?s)== Rolling back to n8n version 2\.50\.17.*would delete [^\r\n]*\\compose\.override\.yml\r?\n.*would put back [^\r\n]*\\compose\.override\.yaml\r?\n.*would put back [^\r\n]*\\docker-compose\.override\.yml\r?\n',
        '(?s)== Rolling back.*would delete [^\r\n]*\\compose\.override\.yaml\.old2\r?\n', (Get-LastMessage $noRestoring ($todayIsBack -f $dataIsBack)))
New-DockerBackup 'restore-docker-only-data-override'
if (-not $Only -or 'restore-docker-only-data-override' -match $Only) { Remove-Item -Path (Join-Path $work "restore-docker-only-data-override\backups\$firstTry\settings") -Recurse -Force }
Test-Case -Name 'restore-docker-only-data-override' @otherOverride -InstallArgs ((Get-Restore 'restore-docker-only-data-override') + $dockerHere) -ExpectInLog $isBack -ExpectNotInLog @('would rename')

# These additions can also say where the data is, and somebody has moved it since that backup. It stays where it is today, so they stay too.
$movedAdditions = $dockerToday.Clone(); $movedAdditions.PreCreate = $ownFiles + 'compose.override.yml'
$movedAdditions.AfterUninstall = { param($dir) Test-Left $dir '.env', 'backups', 'compose.override.yml' }
$dataInFolder = '/FAKEMOUNT="bind|/home/node/.n8n|D:\the flows"'
$wasInVolume = '/FAKEMOUNTBACKUP="volume|/home/node/.n8n|flows_data"'
$additionsStay = 'compose\.override\.yml was not changed because it defines the data location\.'
$additionsLeft = @('would (rename|write|delete) [^\r\n]*\\compose\.override\.yml', 'compose\.override\.yml would contain')
New-DockerBackup 'restore-docker-moved'
Test-Case -Name 'restore-docker-moved' @movedAdditions -InstallArgs ((Get-Restore 'restore-docker-moved') + $dockerHere + @($dataInFolder, $wasInVolume)) -ExpectFile $itsFiles -ExpectNotInLog $additionsLeft `
    -ExpectInLog @(("(?s)docker-data\.ps1`"[^\r\n]* -Dir (`"[^`"]*`") -File `"([^`"]*\\backups\\$firstTry\\settings)\\compose\.yml`" -Additions `"\2`".*docker-data\.ps1`"[^\r\n]* -Dir \1 -File `"\2\\compose\.yml`" -Additions \1" +
            ".*docker stop|$readsFiles"), "(?s)$dockerItsData.*$dockerStartsIt.*\nThe last page: .*$additionsStay\r?\n", $isBack)
New-DockerBackup 'restore-docker-moved-both' $withOverride
Test-Case -Name 'restore-docker-moved-both' @movedAdditions -InstallArgs ((Get-Restore 'restore-docker-moved-both') + $dockerHere + @($dataInFolder, $wasInVolume)) -ExpectFile $itsFiles -ExpectNotInLog $additionsLeft `
    -ExpectInLog @("(?s)\nThe last page: .*$additionsStay\r?\nFile in the backup: [^\r\n]*\\backups\\$firstTry\\settings\\compose\.override\.yml\r?\n")
# Or they are from another computer, and their folder for the data is not here.
$theirFlows = '|/home/node/.n8n|D:\their flows"'
New-DockerBackup 'restore-docker-moved-then' $withOverride
Test-Case -Name 'restore-docker-moved-then' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-moved-then') + $dockerHere + ('/FAKEMOUNTBACKUP="bind' + $theirFlows)) -ExpectFile $itsFiles -ExpectNotInLog $additionsLeft `
    -ExpectInLog @(('(?s)\nThe last page: .*compose\.override\.yml was not restored because it uses a different data location: D:\\their flows\.\r?\nFile in the backup: [^\r\n]*' +
            "\\backups\\$firstTry\\settings\\compose\.override\.yml\r?\n"), $isBack)
# When it is compose.yml or .env that says it, Setup changes nothing, and says what to do.
New-DockerBackup 'restore-docker-elsewhere'
Test-Case -Name 'restore-docker-elsewhere' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-elsewhere') + $dockerHere + @(('/FAKEMOUNTBACKUP="bind' + $theirFlows), ('/FAKEMOUNTFILE="bind' + $theirFlows))) -ExpectExit 1 `
    -ExpectNotInLog @('docker-pull', 'docker (compose )?stop', '== ') `
    -ExpectInLog @('Message: The settings of this backup use a different data location: D:\\their flows\. Current location: Docker volume "flows_data"\.\s+' +
        "No changes were made\. Change the data location in the settings of the backup first:\s+[^\r\n]*\\backups\\$firstTry\\settings\r?\n")
# The folder inside the container is a line in .env.
$userFolder = @{ '.env' = "N8N_USER_FOLDER=/old`r`n" + $itsFiles.'.env'; 'compose.yml' = $itsFiles.'compose.yml'; 'n8n-task-runners.json' = $itsFiles.'n8n-task-runners.json' }
$userFolderToday = $dockerToday.Clone(); $userFolderToday.DotEnv = "N8N_USER_FOLDER=/data`r`n" + $userFolderToday.DotEnv
New-DockerBackup 'restore-docker-user-folder' $userFolder
Test-Case -Name 'restore-docker-user-folder' @userFolderToday -InstallArgs ((Get-Restore 'restore-docker-user-folder') + $dockerHere + '/FAKESETTINGS=N8N_USER_FOLDER=/data') `
    -ExpectFile @{ '.env' = $userFolder.'.env'.Replace('=/old', '=/data') } -ExpectInLog @('== Restoring data\.\.\.\r?\n +/data/\.n8n\r?\n', $isBack)
New-DockerBackup 'restore-docker-user-folder-then' $userFolder
Test-Case -Name 'restore-docker-user-folder-then' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-user-folder-then') + $dockerHere) `
    -ExpectFile @{ '.env' = '#' + $userFolder.'.env' } -ExpectInLog @('== Restoring data\.\.\.\r?\n +/home/node/\.n8n\r?\n', $isBack)

# From n8n v3 back to n8n v2, and the other way round. That is what the person chose on the page, so nothing is asked, and .env gets no line
# that was not in it.
$dockerOf3 = Get-DockerToday '3.6.8'
$noQuestion = @('(?m)^\? ', $asksHub, 'is older than the version of the data', 'To keep the current behavior', 'some nodes work differently')
New-DockerBackup 'restore-docker-from-3'
Test-Case -Name 'restore-docker-from-3' @dockerOf3 -InstallArgs ((Get-Restore 'restore-docker-from-3' @{ have = '3.6.8'; state = 'newest'; newest = '3.6.8' }) + $dockerHere) -ExpectFile $itsFiles `
    -ExpectInLog @("(?s)\\backups\\n8n-3\.6\.8-$anyTime\\data\.tar.*$(Get-RestoreMark '3\.6\.8' 'n8n-3\.6\.8-[^\r\n]*' '3\.6\.8').*$dockerItsData.*$isDone", $isBack) -ExpectNotInLog $noQuestion
$itsFiles3 = $itsFiles.Clone(); $itsFiles3.'.env' = $itsFiles.'.env'.Replace('N8N_VERSION=2.46.6', 'N8N_VERSION=3.6.8')
New-DockerBackup 'restore-docker-to-3' $itsFiles3 -lines @{ version = '3.6.8'; to = '3.7.4' }
Test-Case -Name 'restore-docker-to-3' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-to-3' $ofToday '3.6.8') + $dockerHere) -ExpectFile $itsFiles3 `
    -ExpectInLog @("(?s)$(Get-RestoreMark).*$dataFollows.*n8n-installer\.ini: change_data_version=3\.6\.8\r?\n.*docker\.exe cp - .*== Starting n8n version 3\.6\.8.*$isDone", '(?m)^The last page: Restore Complete\r?$') -ExpectNotInLog $noQuestion
# The backup is from before the first update from version 0.3.1: Setup has put the settings of that container into .env, and there were no
# files of Docker Compose yet.
$from031Files = @{ '.env' = $itsFiles.'.env'; 'compose.override.yml' = $withOverride.'compose.override.yml' }
function New-OldDockerBackup([string]$case, [hashtable]$files = $from031Files) {
    if ($Only -and $case -notmatch $Only) { return }
    New-DockerBackup $case $files
    Write-Record (Join-Path $work "$case\backups\$firstTry\settings") $from031
    Remove-Item -Path (Join-Path $work "$case\backups\$firstTry\settings\compose.yml")
}
# Docker Compose reads them together with the compose.yml that Setup is going to write.
$readsOld = 'docker compose --project-directory \. --env-file "{0}\.env" -f "(?!{0})[^"]*\\compose\.yml" -f "{0}compose\.override\.yml" config --quiet' -f "[^`"]*\\backups\\$firstTry\\settings\\"
New-OldDockerBackup 'restore-docker-from-031'
Test-Case -Name 'restore-docker-from-031' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-from-031') + $dockerHere) -ExpectFile $from031Files `
    -ExpectInLog @("(?s)$readsOld.*$dockerGetsOld.*runners-config\.js.*$dataFollows.*$dockerWrites.*$dockerItsData.*$isDone", ($itsOwnFile -f '\.env'), ($itsOwnFile -f 'compose\.override\.yml'), $isBack) `
    -ExpectNotInLog @('was modified and was not replaced', ($itsOwnFile -f 'compose\.yml'))
New-OldDockerBackup 'restore-docker-from-031-mistake'
Test-Case -Name 'restore-docker-from-031-mistake' @dockerToday -DryRunSwitch '/DRYRUN=fail' -ExpectExit 1 -InstallArgs ((Get-Restore 'restore-docker-from-031-mistake') + $dockerHere + $hasMistake) -ExpectNotInLog @('docker-pull', 'docker compose stop') `
    -ExpectInLog @("Docker Compose could not read the configuration of the backup\.\s+No changes were made\. Check the configuration files in this folder:\r?\n[^\r\n]*\\backups\\$firstTry\\settings\r?\n\r?\nError: services\.n8n\.environment must be a mapping\.")
New-OldDockerBackup 'restore-docker-from-031-moved'
Test-Case -Name 'restore-docker-from-031-moved' @movedAdditions -InstallArgs ((Get-Restore 'restore-docker-from-031-moved') + $dockerHere + @($dataInFolder, $wasInVolume)) -ExpectFile @{ '.env' = $itsFiles.'.env' } -ExpectNotInLog $additionsLeft `
    -ExpectInLog @(("(?s)docker-data\.ps1`"[^\r\n]* -Dir (`"[^`"]*`") -File `"(?![^`"]*\\backups\\)([^`"]*\\compose\.yml)`" -Additions `"[^`"]*\\backups\\$firstTry\\settings`".*docker-data\.ps1`"[^\r\n]* -Dir \1 -File `"\2`" -Additions \1" +
            ".*$dockerItsData.*$dockerStartsIt.*\nThe last page: .*$additionsStay\r?\nFile in the backup: "), $isBack)
# Whether n8n ran its Code nodes itself is one of the settings that come back, so it decides whether they need their own container.
$insideThen = $itsFiles.Clone(); $insideThen.'.env' = $itsFiles.'.env' + "N8N_RUNNERS_MODE=internal`r`n"
$insideToday = $dockerToday.Clone(); $insideToday.DotEnv = $dockerToday.DotEnv + "N8N_RUNNERS_MODE=internal`r`n"
New-DockerBackup 'restore-docker-code-inside' $insideThen
Test-Case -Name 'restore-docker-code-inside' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-code-inside') + $dockerHere) -ExpectFile $insideThen `
    -ExpectInLog @('docker-pull\.ps1" -Version 2\.46\.6 [^\r\n]* -NoRunner', '(?s)docker compose stop.*docker rm -f -v flows-runners-1".*would write [^\r\n]*\\compose\.yml', "(?s)\nThe last page: .*$pythonInside", $isBack)
New-DockerBackup 'restore-docker-code-outside'
Test-Case -Name 'restore-docker-code-outside' @insideToday -InstallArgs ((Get-Restore 'restore-docker-code-outside') + $dockerHere) -ExpectFile $itsFiles `
    -ExpectInLog @('docker-pull\.ps1" -Version 2\.46\.6 ', $isBack) -ExpectNotInLog @(' -NoRunner', 'docker rm -f -v flows-runners-1"', 'Python is not available')

# The n8n of today is still such a container, because its first update went back or was cut off. Its settings go into the backup of today, and
# those of the backup count. The container is set aside until the restored n8n runs.
$oldToday = @{ Record = $from031; Made = (New-Made @{ version = '2.50.17'; port = '5685' }); NoDir = $true; First = $first2; StopShortcut = $true; AfterUninstall = { param($dir) Test-Left $dir 'backups' } }
$asideHasData = "== Restoring data\.\.\.\r?\n +/home/node/\.n8n\r?\n.*$($emptied -f 'flows-before-update').*docker\.exe cp - `"flows-before-update:/home/node`" $($fromBackup -f '2026-12-21_06-40').*$dataIsOld"
$notItsOwn = @('\\after\\', 'would copy [^\r\n]* to [^\r\n]*\\(\.env|compose\.override\.yml)', 'The settings of the container ')
New-OldDockerBackup 'restore-old-docker'
Test-Case -Name 'restore-old-docker' @oldToday -InstallArgs ((Get-Restore 'restore-old-docker') + $dockerHere) -ExpectFile $from031Files -ExpectNotInLog $notItsOwn `
    -ExpectInLog @(("(?s)$readsOld.*$($writes -f 'flows', 'before') -Files\r?\n.*$dockerGetsOld.*docker stop -t 40 flows.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark).*$($aside -f 'flows')" +
            ".*$dataFollows.*$dockerWrites.*$asideHasData.*$dockerStartsIt.*$isDone.*docker rm flows-before-update"), 'Method: docker\s+Port: 5685\s+All devices: 0', $isBack)
New-OldDockerBackup 'restore-old-docker-back'
Test-Case -Name 'restore-old-docker-back' @oldToday -InstallArgs ((Get-Restore 'restore-old-docker-back') + $dockerHere + $cannotStart) -ExpectExit 3 -ExpectNotInLog @($isDone, 'docker rm flows', 'would put back [^\r\n]*\\(\.env|compose\.yml)\r?\n') `
    -ExpectInLog @(("(?s)$asideHasData.*$dockerStartsIt.*== Rolling back to n8n version 2\.50\.17\.\.\..*docker compose down.*would delete [^\r\n]*\\\.env\r?\n.*would delete [^\r\n]*\\compose\.override\.yml\r?\n.*$($back -f 'flows')" +
            ".*$($emptied -f 'flows').*$dockerFromToday.*docker start flows.*$recordBack"), (Get-LastMessage $noRestoring ($todayIsBack -f $dataIsBack)))
# The backup is one of an n8n that Docker Compose has made, for example on another computer.
New-DockerBackup 'restore-old-docker-from-compose' $withOverride
Test-Case -Name 'restore-old-docker-from-compose' @oldToday -InstallArgs ((Get-Restore 'restore-old-docker-from-compose') + $dockerHere) -ExpectFile $withOverride -ExpectNotInLog $notItsOwn `
    -ExpectInLog @("(?s)$dockerGetsOld.*$(Get-RestoreMark).*$($aside -f 'flows').*$dataFollows.*$dockerWrites.*$asideHasData.*$dockerStartsIt.*$isDone.*docker rm flows-before-update", ($itsOwnFile -f 'compose\.yml'), $isBack)
# What such a container has, and a new one does not get, is named here too.
New-OldDockerBackup 'restore-old-docker-others'
$othersToday = $oldToday.Clone(); $othersToday.Made = $hasOthers
Test-Case -Name 'restore-old-docker-others' @othersToday -InstallArgs ((Get-Restore 'restore-old-docker-others' $hasOldNow) + $dockerHere) -ExpectExit 1 -ExpectNotInLog @('docker-pull', 'docker stop') `
    -ExpectInLog @('\? The container has options that Setup does not support: --link db, [^\r\n]*\.\s+The restored container is created without them\.\s+Do you want to continue\?\s+-> 0')
# Somebody has copied the data only, so the settings are those of the container.
New-OldDockerBackup 'restore-old-docker-no-settings'
if (-not $Only -or 'restore-old-docker-no-settings' -match $Only) { Remove-Item -Path (Join-Path $work "restore-old-docker-no-settings\backups\$firstTry\settings") -Recurse -Force }
Test-Case -Name 'restore-old-docker-no-settings' @oldToday -InstallArgs ((Get-Restore 'restore-old-docker-no-settings') + $dockerHere) `
    -ExpectInLog (@("(?s)$($writes -f 'flows', 'before') -Files\r?\n.*$dockerGetsOld.*$($writes -f 'flows', 'after')\r?\n.*$($aside -f 'flows').*$dataFollows.*$bothGoIn.*$asideHasData.*$dockerStartsIt.*$isDone",
        '(?s)\nThe last page: .*The backup does not include \.env\. The current settings were kept\.', $isBack) + (Get-EnvLines @('N8N_VERSION=2.46.6', 'GENERIC_TIMEZONE=America/New_York')))
# The first update was cut off, and the person wants to go back.
$oldCut = @{ Record = $cutOld.Record; DotEnv = $cutOld.DotEnv; PreCreate = $cutOld.PreCreate; Made = (New-Made @{ port = '5685' }); NoDir = $true; First = $first2; StopShortcut = $true
    AfterUninstall = { param($dir) Test-Left $dir '.env', 'backups', 'compose.override.yml' } }
New-OldDockerBackup 'restore-old-docker-cut'
Test-Case -Name 'restore-old-docker-cut' @oldCut -InstallArgs ((Get-Restore 'restore-old-docker-cut' @{ have = '2.50.18'; state = 'newest'; newest = '2.50.18' }) + $dockerHere) -ExpectFile $from031Files -ExpectNotInLog ($notItsOwn + 'docker rename') `
    -ExpectInLog @('(?m)^The last update was interrupted\.\r?$', ("(?s)\\backups\\n8n-2\.50\.18-$anyTime\\data\.tar.*$(Get-RestoreMark '2\.46\.6' $firstTry '2\.50\.18').*n8n-installer\.ini: change_container=flows-before-update" +
            ".*n8n-installer\.ini: change_restart=always.*$dataFollows.*$dockerWrites.*$asideHasData.*$dockerStartsIt.*$isDone.*docker rm flows-before-update"), $isBack)
# Since then somebody has deleted that container.
$oldGone = @{ Record = $cutBefore.Record; Made = @{ container = @{ state = 'none' } }; NoDir = $true; First = $first2; StopShortcut = $true; AfterUninstall = { param($dir) Test-Left $dir 'backups' } }
$onPort5678 = $from031Files.Clone(); $onPort5678.'.env' = $from031Files.'.env'.Replace('"5685"', '"5678"')
New-OldDockerBackup 'restore-old-docker-gone'
Test-Case -Name 'restore-old-docker-gone' @oldGone -InstallArgs ((Get-Restore 'restore-old-docker-gone' $hasOldNow) + $dockerHere) -ExpectFile $onPort5678 `
    -ExpectNotInLog ($notItsOwn + @('docker-settings\.ps1', 'would run: [^\r\n]*docker (compose )?stop', 'docker rename')) `
    -ExpectInLog @("(?s)$readsOld.*$dockerGetsOld.*$dataFollows.*$dockerWrites.*== Restoring data.*docker\.exe cp - `"[^`"]*:/home/node`" $($fromBackup -f '2026-12-21_06-40').*$dockerStartsIt", $isBack)
# There is no container to go back to. The data of today comes back, though, also when the new n8n was not started yet.
$cannotPutBack = @('/FAKEFAIL="2026-12-21_06-40\data.tar"', '/FAKETOOLSAID="no space left on device"')
$putsBackToday = "(?s)$($fromBackup -f '2026-12-21_06-40').*FAILED: The backup could not be restored\.\s+Error: [^\r\n]*no space left on device[^\r\n]*\r?\n.*docker\.exe cp - `"[^`"]*:/home/node`" $($fromBackup -f $anyTime)"
New-OldDockerBackup 'restore-old-docker-gone-fails'
Test-Case -Name 'restore-old-docker-gone-fails' @oldGone -InstallArgs ((Get-Restore 'restore-old-docker-gone-fails' $hasOldNow) + $dockerHere + $cannotPutBack) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @($putsBackToday, (Get-LastMessage $noRestoring 'The backup could not be restored\.\r?\n\r?\nThe data is unchanged\.\r?\n\r?\nError: [^\r\n]*no space left on device\.')) -ExpectNotInLog @('docker compose up -d', $isDone)
# The same when Docker has deleted the container, because it was made with --rm.
$onceToday = $oldToday.Clone(); $onceToday.Made = New-Made @{ temporary = '1'; restart = 'no'; port = '5685' }
New-OldDockerBackup 'restore-old-docker-rm-fails'
Test-Case -Name 'restore-old-docker-rm-fails' @onceToday -InstallArgs ((Get-Restore 'restore-old-docker-rm-fails' $hasOldNow) + $dockerHere + $cannotPutBack) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @($putsBackToday, 'Docker deleted the previous container when it was stopped because it was created with --rm\. The data is unchanged\. To start n8n, run the previous docker command again\.') -ExpectNotInLog @('docker compose up -d', $isDone)

# Docker Compose cannot read the files of today, and that may be why somebody restores a backup. So they are not needed for it.
New-DockerBackup 'restore-docker-broken-files'
Test-Case -Name 'restore-docker-broken-files' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-broken-files') + $dockerHere + '/FAKEFAIL="compose stop"') -DryRunSwitch '/DRYRUN=fail' `
    -ExpectInLog @("(?s)docker compose stop.*docker stop -t 40 flows.*n8n was stopped\..*$dockerItsData.*$isDone", $isBack)
# A Docker volume has no room beside it for the data of today. So without a backup that data is gone, as the page has said.
New-DockerBackup 'restore-docker-backup-off'
Test-Case -Name 'restore-docker-backup-off' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-backup-off') + $dockerHere + '/BACKUP=0') `
    -ExpectInLog @('The current installation is not backed up \(/BACKUP=0\)\.', $isBack) -ExpectNotInLog @('was kept in', '== Creating a backup', 'Backup created before')
New-DockerBackup 'restore-docker-off-back'
Test-Case -Name 'restore-docker-off-back' @dockerToday -InstallArgs ((Get-Restore 'restore-docker-off-back') + $dockerHere + '/BACKUP=0' + $cannotStart) -ExpectExit 3 -ExpectNotInLog @('was kept in', $takenAway) `
    -ExpectInLog @(Get-LastMessage $noRestoring 'n8n version 2\.46\.6 did not start\.\r?\n\r?\nA rollback to n8n version 2\.50\.17 is not possible because there is no backup of the data\.\r?\n\r?\nError: The database is damaged\.')

# It was cut off while the data was put back. The files in the folder are those of the backup already. Restoring again starts from the beginning.
$dockerCut = $cutThere.Clone(); $dockerCut.change_method = 'docker'
$dockerHalf = Get-DockerToday '2.46.6'
$dockerHalf.Record = $dockerToday.Record + $dockerCut + @{ change_data = $firstTry }
function New-CutDockerRestore([string]$case, [hashtable]$files = $itsFiles, [string]$today = '2.50.17', [string]$itsName = $t1) {
    New-DockerBackup $case $files
    New-DockerBackup $case @{ '.env' = (Get-InFolder $today).DotEnv; 'compose.yml' = "test`r`n"; 'n8n-task-runners.json' = "test`r`n" } $itsName `
        @{ made = '2026-12-22 06:40:12'; before = 'restore'; to = '2.46.6'; version = $today } @{ n8n_version = $today; compose_sha256 = $ofTest; runners_sha256 = $ofTest }
}
New-CutDockerRestore 'restore-docker-again'
Test-Case -Name 'restore-docker-again' @dockerHalf -InstallArgs ((Get-Restore 'restore-docker-again' $hasOldNow) + $dockerHere) -ExpectFile $itsFiles `
    -ExpectInLog @($goesTo246, $didNotFinish, "(?s)docker compose stop.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark '2\.50\.17' $t1).*$dataFollows.*$dockerItsData.*$dockerStartsIt.*$isDone", $isBack, $inThatOne) `
    -ExpectNotInLog @('(?s)== Restoring data.*== Restoring data', $wasCutOff)
New-CutDockerRestore 'restore-docker-again-back'
Test-Case -Name 'restore-docker-again-back' @dockerHalf -InstallArgs ((Get-Restore 'restore-docker-again-back' $hasOldNow) + $dockerHere + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.50\.17.*n8n-installer\.ini: change_data=$t1\r?\n.*docker\.exe cp - `"flows:/home/node`" <`"[^`"]*\\backups\\$t1\\data\.tar`".*$dockerTodayStarts",
        (Get-LastMessage $noRestoring ($todayIsBack -f $sinceT1)))
# Update n8n finishes it too: the settings and the data of the backup are put back first, and the update goes on with those. Here it went from
# n8n v3 to n8n v2, and the settings in the folder are still those of n8n v3. So the version that goes with the data counts.
$t3 = 'n8n-3.6.8-2026-12-22_06-40'
$cutFrom3 = $dockerCut + @{ change_data = $firstTry }
$cutFrom3.change_from = '3.6.8'; $cutFrom3.change_backup = $t3; $cutFrom3.change_data_version = '3.6.8'
$still3 = Get-DockerToday '3.6.8'; $still3.Record += $cutFrom3
$to2 = @('/FAKECHOICE=update') + $allReady + $dockerHere
$then2 = @{ have = '2.46.6'; state = 'update'; newest = '2.50.18' }
$itsNewEnv = $itsFiles.'.env'.Replace('N8N_VERSION=2.46.6', 'N8N_VERSION=2.50.18')
New-CutDockerRestore 'restore-docker-then-update' $itsFiles '3.6.8' $t3
Test-Case -Name 'restore-docker-then-update' @still3 -InstallArgs ($to2 + (Set-Answer 'restore-docker-then-update' @($ownNewest, $then2))) -ExpectFile @{ '.env' = $itsNewEnv } `
    -ExpectInLog @($didNotFinish, ("(?s)Checking Docker Hub for the latest version of n8n v2\..*docker-pull\.ps1`" -Version 2\.50\.18 .*\\backups\\n8n-3\.6\.8-$anyTime\\data\.tar.*$(Get-Mark 'update' '3\.6\.8' $t3).*runners-config\.js.*$dataFollows.*$dockerWrites" +
            ".*$dockerItsData.*== Starting n8n version 2\.50\.18.*$isDone.*docker rmi docker\.io/n8nio/n8n:2\.46\.6"), '(?s)--- compose\.yml would contain:\r?\n(?:(?!--- end of ).)*N8N_VERSION_NOTIFICATIONS_INFO_URL', $finishesData) `
    -ExpectNotInLog ($noQuestion.Where({ $_ -ne $asksHub }) + @('was modified and was not replaced', 'Checking Docker Hub for the latest version of n8n v3'))
# n8n's database was not in the volume yet.
New-CutDockerRestore 'restore-docker-cut-part' $itsFiles '3.6.8' $t3
Test-Case -Name 'restore-docker-cut-part' @still3 -InstallArgs ($to2 + (Set-Answer 'restore-docker-cut-part' @($ownNewest, $then2)) + '/FAKENODATABASE') -ExpectFile @{ '.env' = $itsNewEnv } `
    -ExpectInLog @($onlyPart, "(?s)$dataFollows.*$dockerItsData.*== Starting n8n version 2\.50\.18.*$isDone", $finishesData) -ExpectNotInLog $asksNothing
# Somebody had changed the compose.yml in that backup. It comes back, and the new one goes next to it, as after every update.
New-CutDockerRestore 'restore-docker-then-update-changed' $changedThen '3.6.8' $t3
Test-Case -Name 'restore-docker-then-update-changed' @still3 -InstallArgs ($to2 + (Set-Answer 'restore-docker-then-update-changed' @($ownNewest, $then2))) -ExpectFile @{ '.env' = $itsNewEnv; 'compose.yml' = $changedThen.'compose.yml' } `
    -ExpectInLog @('would write [^\r\n]*\\compose\.new\.yml', '(?s)\nThe last page: .*compose\.yml was modified and was not replaced\. The new version was saved as compose\.new\.yml\.', $finishesData)
# It was cut off before anything of the backup was put back, so the settings and the data are those of today.
$dockerEarly = Get-DockerToday '2.50.17'; $dockerEarly.Record += $dockerCut
New-CutDockerRestore 'restore-docker-cut-early'
Test-Case -Name 'restore-docker-cut-early' @dockerEarly -InstallArgs ($to2 + (Set-Answer 'restore-docker-cut-early' @($ownNewest, @{ have = '2.50.17'; state = 'update'; newest = '2.50.18' }))) `
    -ExpectFile @{ '.env' = (Get-InFolder '2.50.18').DotEnv } -ExpectNotInLog @('== Restoring data', $wasCutOff) `
    -ExpectInLog @("(?s)\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-Mark 'update' '2\.50\.17' $t1).*$isDone")
# An update was cut off, and the person wants to go back.
$dockerCutUpdate = Get-DockerToday '2.50.17'
$dockerCutUpdate.Record.n8n_version = '2.46.6'; $dockerCutUpdate.Record += @{ change = 'update'; change_method = 'docker'; change_from = '2.46.6'; change_to = '2.50.17'; change_backup = $firstTry }
New-DockerBackup 'restore-docker-after-cut-update'
Test-Case -Name 'restore-docker-after-cut-update' @dockerCutUpdate -InstallArgs ((Get-Restore 'restore-docker-after-cut-update') + $dockerHere) -ExpectFile $itsFiles `
    -ExpectInLog @('(?m)^The last update was interrupted\.\r?$', "(?s)\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark '2\.46\.6' $firstTry).*$dataFollows.*$dockerItsData.*$dockerStartsIt.*$isDone.*docker rmi docker\.io/n8nio/n8n:2\.50\.17", $isBack)
# "Update n8n" goes on with it as well. For the person it is an update from the n8n from before, but that data can be from the one after it.
New-DockerBackup 'cut-docker-update'
Test-Case -Name 'cut-docker-update' @dockerCutUpdate -InstallArgs ($to2 + (Set-Answer 'cut-docker-update' @($ownNewest, @{ have = '2.50.17'; state = 'update'; newest = '2.50.18' }))) `
    -ExpectInLog @("(?s)\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-Mark 'update' '2\.46\.6' $firstTry).*$isDone.*docker rmi docker\.io/n8nio/n8n:2\.50\.17")

# In a folder of its own, too, the address of this computer that other devices connect to stays what it is today. A backup from another computer
# can even have one that this computer does not have.
$address = 'set "N8N_LISTEN_ADDRESS=127.0.0.1"'
$oneOfToday = @{ $address = 'set "N8N_LISTEN_ADDRESS=192.168.1.5"' }
$allThen = @{ $address = 'set "N8N_LISTEN_ADDRESS=0.0.0.0"' }
$addressToday = $folderToday.Clone(); $addressToday.Settings = New-Settings $oneOfToday
New-FolderBackup 'restore-folder-address'
New-FolderBackup 'restore-folder-address-none'
New-FolderBackup 'restore-folder-address-there'
if (-not $Only -or 'restore-folder-address' -match $Only) { Set-InBackup 'restore-folder-address' $firstTry $inFolder @{ 'n8n-env.cmd' = (New-Settings $allThen $itsLines) } }
if (-not $Only -or 'restore-folder-address-none' -match $Only) { Set-InBackup 'restore-folder-address-none' $firstTry $inFolder @{ 'n8n-env.cmd' = (New-Settings @{ $address = "rem $address" } $itsLines) } }
if (-not $Only -or 'restore-folder-address-there' -match $Only) { Set-InBackup 'restore-folder-address-there' $firstTry $inFolder @{ 'n8n-env.cmd' = (New-Settings $oneOfToday $itsLines) } }
Test-Case -Name 'restore-folder-address' @addressToday -InstallArgs ((Get-Restore 'restore-folder-address') + $hasNode24) -AfterUninstall $backupsStay `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings $oneOfToday $itsLines) } -ExpectInLog @('Method: folder\s+Port: 5678\s+All devices: 1', $isBack)
Test-Case -Name 'restore-folder-address-none' @addressToday -InstallArgs ((Get-Restore 'restore-folder-address-none') + $hasNode24) -AfterUninstall $backupsStay `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{ $address = "rem $address" } ($itsLines + $oneOfToday[$address])) }
Test-Case -Name 'restore-folder-address-there' @folderToday -InstallArgs ((Get-Restore 'restore-folder-address-there') + $hasNode24) -AfterUninstall $backupsStay `
    -ExpectFile @{ 'n8n-env.cmd' = (New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"'; 'set "N8N_RUNNERS_BROKER_PORT=5679"' = 'set "N8N_RUNNERS_BROKER_PORT=5692"'; $address = $allThen[$address] } $itsLines) }

# An update was cut off, and there is a newer n8n now. What the first run had downloaded goes too.
$cutBefore = Get-InFolder '2.50.17'
$cutBefore.Record.n8n_version = '2.46.6'; $cutBefore.Record.compose_sha256 = $ofTest; $cutBefore.Record.runners_sha256 = $ofTest; $cutBefore.PreCreate = $ownFiles
$cutBefore.Record += @{ change = 'update'; change_from = '2.46.6'; change_to = '2.50.17'; change_backup = $firstTry }
if (-not $Only -or 'cut-docker-newer' -match $Only) { New-Backup 'cut-docker-newer' $firstTry }
Test-Case -Name 'cut-docker-newer' -InstallArgs $dockerData @cutBefore -StopShortcut -Left @('.env', 'backups') `
    -ExpectInLog @("(?s)$isDone.*docker rmi docker\.io/n8nio/n8n:2\.50\.17`".*docker rmi ghcr\.io/n8n-io/runners:2\.50\.17`"")


# --- files that another program uses ------------------------------------------
# /FAKEHELD= are the files that are in use (see back-folder-held), with /FAKEHELDFOR=1 only the first time that Setup needs them, and /FAKEUSER= is the program that
# uses them (see port-program). When Setup has closed it, they are free.
$code = '/FAKEUSER="Visual Studio Code|C:\Code\Code.exe|window"'
$byCode = 'Visual Studio Code \(Code\.exe\)'
$looksWho = 'Checking which program is using the files\.\.\.\r?\n'
$whoHas = 'In use by {0}: [^\r\n]*\\{1}\r?\n'
$codeHas = $whoHas -f 'Visual Studio Code \(Code\.exe, process 1234\)', '{0}'
$filesInUse = 'Files in [^\r\n]*\\{0} are in use by {1}\.\s+'
$fileInUse = '[^\r\n]*\\{0} is in use by {1}\.\s+'
$closesCode = $mayBeLost + 'Do you want to close Visual Studio Code\?\s+-> {1}'
$asksCode = '\? ' + ($filesInUse -f '{0}', $byCode) + $closesCode
$asksCodeOne = '\? ' + ($fileInUse -f '{0}', $byCode) + $closesCode
$codeGone = 'Visual Studio Code \(Code\.exe, process 1234\) was closed\.'
$codeCloses = '== Closing Visual Studio Code\.\.\.\r?\n.*would run: [^\r\n]*taskkill\.exe /PID 1234\r?\n.*' + $codeGone
$heldBox = '\? {0}\r?\n\r?\n{1}, then click Try again\.\r?\n\r?\nError:\r?\n[^\r\n]*\\{2}\r?\n[^\r\n]+  -> {3}\r?\n'
$heldBoxOne = '\? {0}\r?\n\r?\n{1}, then click Try again\.\r?\n\r?\nError: [^\r\n]+  -> {2}\r?\n'
$cannotReplace = 'The existing n8n files could not be replaced\.'
$closeCode = 'Close Visual Studio Code'
$anyProgram = 'Close any program that is using the folder'
$codeHasNotReplaced = Get-LastMessage 'Installation failed' (($notReplaced -f '2\.46\.6').Replace($anyProgram, $closeCode))
$heldModules = $folderUpdate + '/FAKEHELD=node_modules'
# npm has brought the new n8n before that, and does not have to do it again.
Test-Case -Name 'held-close-yes' -InstallArgs ($heldModules + @($code, '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($runsNpm -f 'node').*$looksWho.*$($codeHas -f 'node_modules').*$($asksCode -f 'node_modules', 1).*$codeCloses.*$n8nAside.*$n8nIn.*$hasStarted.*$isDone") `
    -ExpectNotInLog @('-> Try again', 'Rolling back', '(?s)would write [^\r\n]*\\n8n-update\\\.npmrc.*would write [^\r\n]*\\n8n-update\\\.npmrc')
Test-Case -Name 'held-close-no-again' -InstallArgs ($heldModules + @('/FAKEHELDFOR=1', $code, '/FAKEANSWER=no', '/FAKEBUTTONS="Try again"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($asksCode -f 'node_modules', 0).*$($heldBox -f $cannotReplace, $closeCode, 'node_modules', 'Try again').*$n8nAside.*$hasStarted.*$isDone") -ExpectNotInLog @('taskkill', 'Rolling back')
Test-Case -Name 'held-nobody-known' -InstallArgs ($heldModules + @('/FAKEHELDFOR=1', '/FAKEBUTTONS="Try again"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$looksWho.*$($heldBox -f $cannotReplace, $anyProgram, 'node_modules', 'Try again').*$n8nAside.*$isDone") -ExpectNotInLog @('In use by', 'Do you want to', 'Rolling back')
Test-Case -Name 'held-cancel' -InstallArgs ($heldModules + @($code, '/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @(($heldBox -f $cannotReplace, $closeCode, 'node_modules', 'Cancel'), $codeHasNotReplaced) -ExpectNotInLog @('taskkill')
# Nobody is asked in a silent install, but the log and the message name the program.
Test-Case -Name 'held-silent' -InstallArgs ($heldModules + @($code, '/FAKEANSWER=yes', '/FAKESILENT=user')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @(($codeHas -f 'node_modules'), $codeHasNotReplaced) -ExpectNotInLog @('Do you want to close', '-> Cancel', 'taskkill')
Test-Case -Name 'held-admin' -InstallArgs ($heldModules + @($code.Replace('window', 'window|admin'), '/FAKEADMIN=', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)\? $($filesInUse -f 'node_modules', $byCode)$mayBeLost`Closing Visual Studio Code requires administrator rights\.\s+Do you want to close Visual Studio Code\?\s+-> 1.*as administrator: \(taskkill /PID 1234\)\r?\n.*$codeGone.*$n8nAside.*$isDone")
Test-Case -Name 'held-stays-end-task' -InstallArgs ($heldModules + @($code, '/FAKEANSWER=yes', '/FAKECLOSE="no|"', '/FAKEBUTTONS="End task"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($stillRuns.Replace('Skype \(Skype\.exe\)', $byCode).Replace('Skype', 'Visual Studio Code') -f 'End task').*would end process 1234 \(C:\\Code\\Code\.exe\)\r?\n.*$codeGone.*$n8nAside.*$isDone")
# Two that run in the same window of the command line, and the first one has started the second. A Ctrl+C reaches both.
$python = '/FAKEUSER="Python|C:\Python\python.exe|console;Python|C:\Python\python.exe|child"'
$pythonGone = 'Python \(python\.exe, process 1234\) was closed\.\r?\nPython \(python\.exe, process 1238\) was closed\.'
Test-Case -Name 'held-same-console' -InstallArgs ($heldModules + @($python, '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($filesInUse -f 'node_modules', 'Python \(python\.exe\)').*Do you want to close Python\?\s+-> 1.*would send Ctrl\+C to process 1234 .*$pythonGone.*$isDone") -ExpectNotInLog @('Ctrl\+C to process 1238')
Test-Case -Name 'held-same-console-admin' -InstallArgs ($heldModules + @($python.Replace('console', 'console|admin').Replace('child', 'child|admin'), '/FAKEADMIN=', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)as administrator: \(powershell [^\r\n]*foreach \(\`$id in 1234\) [^\r\n]*\|\| taskkill /F /PID 1234\)\r?\n.*$pythonGone")
# An n8n and another program, which both run as administrator: one command for both. It waits only for n8n, which may have to finish workflows.
Invoke-WithOtherInstall @{ method = 'folder'; port = '5678' } {
    $pythonAndN8n = "/FAKEUSER=`"Python|C:\Python\python.exe|console|admin;node.exe|$work\other-install\node\node.exe|console|admin`""
    Test-Case -Name 'held-admin-with-n8n' -InstallArgs ($heldModules + @($pythonAndN8n, '/FAKEADMIN=', '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
        -ExpectInLog @("(?s)as administrator: \(powershell [^`"\r\n]*`"[^`"\r\n]*\`$n8n = @\(1238\); [^`"\r\n]*foreach \(\`$id in 1234,1238\) [^`"\r\n]*Wait-Process -Id \`$n8n [^`"\r\n]*`" \|\| taskkill /F /PID 1234 /PID 1238\)\r?\n.*$isDone") `
        -ExpectNotInLog @('as administrator: [^\r\n]*powershell[^\r\n]*powershell', 'Rolling back')
}
# Windows lets nobody stop a program that it protects, such as a virus scanner. There is no question then.
$scanner = '/FAKEUSER="A Scanner|C:\Scanner\scan.exe|protected"'
$waitForIt = 'Wait until A Scanner no longer uses the {0}'
Test-Case -Name 'held-protected' -InstallArgs ($heldModules + @('/FAKEHELDFOR=1', $scanner, '/FAKEANSWER=yes', '/FAKEBUTTONS="Try again"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($whoHas -f 'A Scanner \(Windows service, process 1234\)', 'node_modules').*$($heldBox -f $cannotReplace, ($waitForIt -f 'files'), 'node_modules', 'Try again').*$n8nAside.*$isDone") -ExpectNotInLog @('Do you want to')
Test-Case -Name 'held-docker' -InstallArgs ($heldModules + @('/FAKEHELDFOR=1', $dockerHasIt, '/FAKEANSWER=yes', '/FAKEBUTTONS="Try again"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @($heldBox -f $cannotReplace, 'Stop the container that uses the files', 'node_modules', 'Try again') -ExpectNotInLog @('Do you want to', 'docker stop', 'port-user')

# The new files, and the ones that an update has left
Test-Case -Name 'held-new-files' -InstallArgs ($node22Update + @('/FAKEHELD=node-v24.x-win-x64', $code, '/FAKEANSWER=yes')) @ofNode22 `
    -ExpectInLog @("(?s)$n8nAside.*$($asksCode -f $newNode, 1).*$codeCloses.*$nodeIn.*$n8nIn.*$isDone") -ExpectNotInLog @('Rolling back') -AfterUninstall $onlyDataLeft
$withLeftovers = $ofOwnFolder.Clone(); $withLeftovers.PreCreate = $withStart + 'n8n-update\package.json'
Test-Case -Name 'held-leftovers' -InstallArgs ($folderUpdate + @('/FAKEHELD=n8n-update', $code, '/FAKEANSWER=yes')) @withLeftovers -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)== Removing temporary files of a previous update\.\.\..*$($asksCode -f 'n8n-update', 1).*$codeCloses.*$(Get-Deleted 'n8n-update').*$isDone")
Test-Case -Name 'held-leftovers-cancel' -InstallArgs ($folderUpdate + @('/FAKEHELD=n8n-update', $code, '/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) @withLeftovers -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' ("Temporary files of a previous update could not be deleted\.\r?\n\r?\nThe existing n8n installation was not changed\. $closeCode, then run Setup again\.\r?\n\r?\nError:\r?\n" + ($isHeld -f 'n8n-update')))
# The new n8n runs, so what is left of the old one is no reason to ask again.
Test-Case -Name 'held-old-files-yes' -InstallArgs ($folderUpdate + @('/FAKEHELD=node_modules.old', $code, '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$isDone.*== Removing the previous version\.\.\.\r?\n.*$($asksCode -f 'node_modules\.old', 1).*$codeCloses.*$(Get-Deleted 'node_modules\.old').*\r?\nDone\.") -ExpectNotInLog @('could not be deleted')
Test-Case -Name 'held-old-files-no' -InstallArgs ($folderUpdate + @('/FAKEHELD=node_modules.old', $code, '/FAKEANSWER=no')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$isDone.*Warning: Some files of the previous version could not be deleted:\r?\n\r?\n[^\r\n]*\\node_modules\.old\r?\nIn use by $byCode\.\r?\n.*\r?\nDone\.") -ExpectNotInLog @('-> Cancel', '-> Try again')
# Setup goes back to the old n8n, and a file of that one is in use.
Test-Case -Name 'held-rollback' -InstallArgs ($folderUpdate + $cannotStart + @('/FAKEHELD=node_modules.old', $code, '/FAKEANSWER=yes')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.46\.6.*$($asksCode -f 'node_modules\.old', 1).*$codeCloses.*$(Get-Rename 'node_modules\.old' 'node_modules').*$oldStarts", (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17')))
Test-Case -Name 'held-rollback-cancel' -InstallArgs ($folderUpdate + $cannotStart + @('/FAKEHELD=node_modules.old', $code, '/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @(($heldBox -f 'The previous n8n files could not be restored\.', $closeCode, 'node_modules\.old', 'Cancel'),
        (Get-LastMessage 'Installation failed' ("n8n version 2\.50\.17 did not start\.\s+The rollback to n8n version 2\.46\.6 failed\.\s+$inTheBackup\r?\n\r?\nThe previous n8n files could not be restored\.\r?\n\r?\n$closeCode, then run Setup again\.\r?\n\r?\nError:\r?\n" +
            ($isHeld -f 'node_modules\.old'))))

# The settings
$with5691 = New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"'; 'set "N8N_RUNNERS_BROKER_PORT=5679"' = 'set "N8N_RUNNERS_BROKER_PORT=5692"' }
$ofSettings = @{ Record = $inFolder; PreCreate = $n8nFiles; Settings = (New-Settings); KeepInFolder = $n8nFiles }
$notRead = 'The settings file could not be read: [^\r\n]*\\n8n-env\.cmd'
Test-Case -Name 'held-settings' -InstallArgs ($again + @('/PORT=5691', '/FAKEHELD=n8n-env.cmd', $code, '/FAKEANSWER=yes')) @ofSettings -ExpectFile @{ 'n8n-env.cmd' = $with5691 } -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)$($asksCodeOne -f 'n8n-env\.cmd', 1).*$codeCloses.*would write [^\r\n]*\\n8n-env\.cmd")
Test-Case -Name 'held-settings-cancel' -InstallArgs ($again + @('/PORT=5691', '/FAKEHELD=n8n-env.cmd', $code, '/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) @ofSettings -ExpectExit 3 `
    -ExpectInLog @(($heldBoxOne -f $notRead, $closeCode, 'Cancel'), "(?s)\r?\nThe last message: Installation failed\r?\n$notRead\s.*\r?\n$closeCode, then run Setup again\.\r?\n\r?\nError: [^\r\n]+")
Test-Case -Name 'held-settings-aside' -InstallArgs @('/METHOD=folder', '/FAKEHELD=n8n-env.cmd', $code, '/FAKEANSWER=yes') -Record @{ method = 'global'; port = '5678'; lan = '0' } -Settings (New-Settings) `
    -ExpectInLog @("(?s)$($asksCodeOne -f 'n8n-env\.cmd', 1).*$codeCloses.*$setAsideSettings", ($saysSetAside -f 'n8n-env\.cmd\.old'))
Test-Case -Name 'held-settings-aside-cancel' -InstallArgs @('/METHOD=folder', '/FAKEHELD=n8n-env.cmd', $code, '/FAKEANSWER="yes;no"', '/FAKEBUTTONS=Cancel') -Record @{ method = 'global'; port = '5678'; lan = '0' } -Settings (New-Settings) -ExpectExit 3 `
    -ExpectInLog @(($heldBoxOne -f 'The settings file could not be renamed: [^\r\n]*\\n8n-env\.cmd', $closeCode, 'Cancel'))
# In a backup, and the file that only the person writes. (A name can have a part of its folder in front, so that no other file is meant.)
New-FolderBackup 'held-own-file'
Test-Case -Name 'held-own-file' @dotEnvToday -InstallArgs ((Get-Restore 'held-own-file') + @($hasNode24, '/FAKEHELD=.env', $code, '/FAKEANSWER=yes')) -AfterUninstall $dotEnvStays `
    -ExpectInLog @("(?s)$($asksCodeOne -f '\.env', 1).*$codeCloses.*would rename [^\r\n]*\\\.env to [^\r\n]*\\\.env\.old\r?\n", $isBack)
foreach ($case in 'held-backup-file', 'held-backup-file-cancel') {
    New-FolderBackup $case
    if (-not $Only -or $case -match $Only) { [IO.File]::WriteAllText((Join-Path $work "$case\backups\$firstTry\settings\.env"), $itsDotEnv) }
}
Test-Case -Name 'held-backup-file' @dotEnvToday -InstallArgs ((Get-Restore 'held-backup-file') + @($hasNode24, '/FAKEHELD="settings\.env"', $code, '/FAKEANSWER=yes')) -ExpectFile @{ '.env' = $itsDotEnv } -AfterUninstall $dotEnvStays `
    -ExpectInLog @("(?s)$($asksCodeOne -f 'settings\\\.env', 1).*$codeCloses.*\r?\nRestored from the backup: \.env\r?\n", $isBack)
Test-Case -Name 'held-backup-file-cancel' @dotEnvToday -InstallArgs ((Get-Restore 'held-backup-file-cancel') + @($hasNode24, '/FAKEHELD="settings\.env"', $code, '/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) -ExpectExit 3 -AfterUninstall $dotEnvStays `
    -ExpectInLog @(($heldBoxOne -f 'The backup file could not be read: [^\r\n]*\\settings\\\.env', $closeCode, 'Cancel'))
New-DockerBackup 'held-docker-settings'
Test-Case -Name 'held-docker-settings' @dockerToday -InstallArgs ((Get-Restore 'held-docker-settings') + $dockerHere + @('/FAKEHELD="settings\.env"', $code, '/FAKEANSWER=yes')) `
    -ExpectInLog @("(?s)$($asksCodeOne -f 'settings\\\.env', 1).*$codeCloses.*would write [^\r\n]*\\\.env", $isBack)
# On the page where the folder is chosen, it stays there after Cancel, without another message.
$envNotRead = 'The settings file could not be read: [^\r\n]*\\\.env'
Test-Case -Name 'held-docker-folder' -InstallArgs ($dockerData + @('/FAKEHELD=.env', $code, '/FAKEANSWER=yes')) @has246 -StopShortcut -Left @('.env') `
    -ExpectInLog @("(?s)$($asksCodeOne -f '\.env', 1).*$codeCloses.*docker compose up -d")
Test-Case -Name 'held-docker-folder-cancel' -InstallArgs ($dockerData + @('/FAKEHELD=.env', $code, '/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) @has246 -ExpectExit 1 `
    -ExpectInLog @(($heldBoxOne -f $envNotRead, $closeCode, 'Cancel')) -ExpectNotInLog @('(?m)^Message: The settings file', 'docker-pull')
Test-Case -Name 'held-docker-folder-silent' -InstallArgs ($dockerData + @('/FAKEHELD=.env', $code, '/FAKESILENT=user')) @has246 -ExpectExit 1 `
    -ExpectInLog @("(?m)^Message: $envNotRead\r?\n\r?\n$closeCode, then run Setup again\.\r?\n\r?\nError: [^\r\n]+") -ExpectNotInLog @('docker-pull')

# The data
$browser = '/FAKEUSER="DB Browser for SQLite|C:\DB\DB Browser for SQLite.exe|window"'
$byBrowser = 'DB Browser for SQLite \(DB Browser for SQLite\.exe\)'
$asksBrowser = '\? ' + ($fileInUse -f '\.n8n\\database\.sqlite', $byBrowser) + $mayBeLost + 'Do you want to close DB Browser for SQLite\?\s+-> {0}'
$browserHas = "The file is in use by $byBrowser`: [^\r\n]*\\\.n8n\\database\.sqlite\."
$heldDatabase = $folderUpdate + @('/FAKEHELD=database.sqlite', '/FAKEDATASIZE=480')
Test-Case -Name 'held-database' -InstallArgs ($heldDatabase + @($browser, '/FAKEANSWER=yes')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("(?s)== Creating a backup\.\.\..*$($whoHas -f 'DB Browser for SQLite \(DB Browser for SQLite\.exe, process 1234\)', 'database\.sqlite').*$($asksBrowser -f 1).*DB Browser for SQLite \(DB Browser for SQLite\.exe, process 1234\) was closed\..*\\tar\.exe[^\r\n]*data\.tar.*$isDone",
        (Get-BackupAtTheEnd 'installation' '2\.46\.6-')) -ExpectNotInLog @('-> Try again', 'without a backup')
Test-Case -Name 'held-database-no' -InstallArgs ($heldDatabase + @($browser, '/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @("(?s)$($asksBrowser -f 0).*\? The backup could not be created\.\r?\n\r?\nClose DB Browser for SQLite, then click Try again\.\r?\n\r?\nError: $browserHas  -> Cancel\r?\n.*\? $noBackup Do you want to continue without a backup\?\s+Error: $browserHas\s+-> 0",
        (Get-LastMessage 'Installation failed' "$noBackup\r?\n\r?\nError: $browserHas")) -ExpectNotInLog @('would rename', 'taskkill')
Test-Case -Name 'held-database-protected' -InstallArgs ($heldDatabase + @($scanner, '/FAKEHELDFOR=1', '/FAKEBUTTONS="Try again"')) @ofOwnFolder -AfterUninstall $onlyDataLeft `
    -ExpectInLog @("\? The backup could not be created\.\r?\n\r?\n$($waitForIt -f 'file'), then click Try again\.\r?\n\r?\nError: The file is in use by A Scanner \(Windows service\): [^\r\n]+  -> Try again") -ExpectNotInLog @('Do you want to')
$configThere = $folderToday.Clone(); $configThere.PreCreate = $withStart + '.n8n\config'
$heldConfig = @($hasNode24, '/FAKEHELD=config', $code)
New-FolderBackup 'held-data-back'
Test-Case -Name 'held-data-back' @configThere -InstallArgs ((Get-Restore 'held-data-back') + $heldConfig + '/FAKEANSWER=yes') -AfterUninstall $backupsStay `
    -ExpectInLog @("(?s)== Restoring data\.\.\..*$($asksCodeOne -f '\.n8n\\config', 1).*$codeCloses.*would move everything in [^\r\n]*\\\.n8n to ", $isBack)
New-FolderBackup 'held-data-back-cancel'
Test-Case -Name 'held-data-back-cancel' @configThere -InstallArgs ((Get-Restore 'held-data-back-cancel') + $heldConfig + @('/FAKEANSWER=no', '/FAKEBUTTONS=Cancel')) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @(($heldBox -f 'The backup could not be restored\.', $closeCode, '\.n8n\\config', 'Cancel'), "(?s)\r?\nThe last message: $noRestoring\r?\nThe backup could not be restored\.\s.*$closeCode, then run Setup again\.\r?\n\r?\nError:\r?\n[^\r\n]*\\\.n8n\\config\r?\n")

# The uninstaller really deletes the folder of the case, and the files in it that are not in use are gone then.
$sixHeld = 1..6 | ForEach-Object { "held $_.txt" }
$heldThere = @{ Record = $inFolder; PreCreate = $withStart + ($sixHeld | ForEach-Object { "node_modules\n8n\$_" }); N8nThere = '2.46.6'; AfterUninstall = $onlyDataLeft }
$heldOnce = 'Could not be removed: [^\r\n]*\\held 1\.txt\r?\nIn use by ' + $byCode + '\.\r?\n'
Test-Case -Name 'uninstall-held-yes' -InstallArgs $folderUpdate @heldThere -UninstallArgs @('/FAKEHELD="held 1.txt"', $code, '/FAKEANSWER=yes') `
    -UninstallIn @("(?s)$looksWho.*$($codeHas -f 'held 1\.txt').*$($asksCodeOne -f 'held 1\.txt', 1).*$codeCloses") -UninstallNotIn @('Warning: Could not be removed')
Test-Case -Name 'uninstall-held-no' -InstallArgs $folderUpdate @heldThere -BlockedArgs @('/FAKEHELD="held 1.txt"', $code, '/FAKEANSWER=no') `
    -BlockedIn @("(?s)$($asksCodeOne -f 'held 1\.txt', 0).*Warning: $heldOnce") -BlockedNotIn @('taskkill', '-> Cancel', '-> Try again')
Test-Case -Name 'uninstall-held-silent' -InstallArgs $folderUpdate @heldThere -BlockedArgs @('/FAKEHELD="held 1.txt"', $code, '/FAKEANSWER=yes', '/FAKESILENT=user') `
    -BlockedIn @("Warning: $heldOnce") -BlockedNotIn @('taskkill', 'Do you want to')
Test-Case -Name 'uninstall-held-several' -InstallArgs $folderUpdate @heldThere -BlockedArgs @("/FAKEHELD=`"$($sixHeld -join ';')`"", $code, '/FAKEANSWER=no') `
    -BlockedIn @(($asksCode -f 'node_modules', 0), ($codeHas -f 'held 5\.txt'), "(?s)Warning: Could not be removed: ([^\r\n]*\\held \d\.txt\r?\nIn use by $byCode\.\r?\n\r?\n){5}and 1 more") -BlockedNotIn @($codeHas -f 'held 6\.txt')

# --- Move to Docker -----------------------------------------------------------
# An n8n of another install option goes on in Docker. The new one is downloaded while the old one runs. Then the old one is stopped, its data goes
# into a new volume, and its settings into .env. The record has the old install option until the new n8n works. After that the old program goes.
# /FAKEOLD= is the answer of read-settings.ps1. /FAKEFOUND= is the one of moved-workflows.js, and /FAKECHANGED= the one when it changes addresses.
function New-Old([string]$name, [hashtable]$settings, [hashtable]$files = @{}) {
    $file = Join-Path $work "$name-old.ini"
    $all = @{ state = 'ok'; ip = '127.0.0.1'; port = '5678'; timezone = 'Europe/Berlin'; codenodes = 'runner' }
    foreach ($k in $settings.Keys) { $all[$k] = $settings[$k] }
    $lines = @('[settings]') + @(foreach ($k in $all.Keys) { "$k=$($all[$k])" }) + '[files]' + @(foreach ($k in $files.Keys) { "$k=$($files[$k])" })
    Set-Content -Path $file -Value $lines -Encoding ascii
    return "/FAKEOLD=$file"
}
function New-Found([string]$name, [string[]]$lines) {
    $file = Join-Path $work "$name-found.txt"
    [IO.File]::WriteAllLines($file, $lines)
    return "/FAKEFOUND=$file"
}
function New-Changed([string]$name, [string[]]$lines) {
    $file = Join-Path $work "$name-changed.txt"
    [IO.File]::WriteAllLines($file, $lines)
    return "/FAKECHANGED=$file"
}
$moveLine = 'Migrate n8n version 2\.46\.6 to Docker \(n8n version 2\.50\.18\)\r?\n *If n8n is running, it is stopped first\.\r?\n'
$moveSummary = "(?s)$moveLine.*\nBackup:\r?\n +[^\r\n]*\\backups\r?\n.*\nData location:\r?\n +Docker volume `"n8n_data`"\r?\n" +
    '.*The current installation is removed after n8n has started in Docker\. Its data is not changed:\r?\n +{0}\r?\n'
$moveMark = 'n8n-installer\.ini: change=move\r?\n.*change_method=docker\r?\n.*change_from=2\.46\.6\r?\n.*change_to=2\.50\.18\r?\n.*change_backup=n8n-2\.46\.6-[^\r\n]*\r?\n.*change_project=n8n\r?\n'
$fillsVolume = 'n8n-installer\.ini: change_volume=n8n_data\r?\n.*docker\.exe volume create --label com\.docker\.compose\.project=n8n --label "com\.docker\.compose\.project\.working_dir=[^"\r\n]*" n8n_data\r?\n.*docker\.exe run --rm -i --user root --network none -v n8n_data:/data --entrypoint sh docker\.io/n8nio/n8n:2\.50\.18 ' +
    '-c "tar -xf - -C /data --strip-components=1 && chown -R node:node /data && chmod 700 /data && if \[ -f /data/config \]; then chmod 600 /data/config; fi" <"[^"\r\n]*\\data\.tar"'
$movedFiles = 'would copy [^\r\n]*\\\.env to [^\r\n]*\\\.env\r?\n.*would write [^\r\n]*\\compose\.yml'
$startsMoved = '== Starting n8n version 2\.50\.18\.\.\.\r?\n.*docker compose create.*docker update --restart=no n8n".*docker compose up -d.*wait-n8n\.ps1" -Compose '
$recordMoved = 'n8n-installer\.ini: docker_name=n8n\r?\n.*docker_volume=n8n_data\r?\n.*docker_project=n8n\r?\n.*moved_from={0}\r?\n.*moved_data=[^\r\n]*\.n8n[^\r\n]*\r?\n.*n8n-installer\.ini: method=docker\r?\n.*n8n-installer\.ini: the change is complete\r?\n.*' +
    'docker update --restart=unless-stopped n8n"'
$looksInside = 'docker exec -i n8n node - 5678{0} < "[^"\r\n]*\\moved-workflows\.js"'
$movedPage = '(?s)\nThe page after it: Migration to Docker Complete\r?\n  n8n version 2\.50\.18 is running at http://localhost:5678\.\r?\n'
$noFailure = @('FAILED: ', 'docker volume rm', 'compose [^\r\n]*down', 'would write [^\r\n]*\\n8n-env\.cmd')
$foundNone = @('workflows=14', 'credentials=6')

$inFolderNow = $ofOwnFolder.Clone(); $inFolderNow.Settings = New-Settings; $inFolderNow.AfterUninstall = { param($dir) Test-Left $dir '.n8n', 'n8n-env.cmd' }
Test-Case -Name 'stop-admin-move' @inFolderNow -InstallArgs ($dockerData + @($asAdmin, '/FAKEADMIN=') + (New-Found 'stop-admin-move' $foundNone)) -StopShortcut -ExpectNotInLog ($byItself + $stopFailed) `
    -ExpectInLog @($saysAdmin, "(?s)docker-pull\.ps1`" -Version 2\.50\.18 .*$(Get-AdminStop).*$n8nEnded.*== Creating a backup\.\.\.")
Test-Case -Name 'move-folder' @inFolderNow -InstallArgs ($dockerData + (New-Found 'move-folder' $foundNone)) -StopShortcut `
    -ExpectInLog @('Migrating to Docker: n8n version 2\.46\.6 in [^\r\n]*\\move-folder \(folder\)', ($moveSummary -f '[^\r\n]*\\move-folder\\\.n8n'),
        ("(?s)read-settings\.ps1`" -Before [^\r\n]* -EnvFile .*docker compose config --quiet.*== Determining the n8n version to install\.\.\..*docker-pull\.ps1`" -Version 2\.50\.18 .*read-settings\.ps1`" [^\r\n]* -EnvFile .*$stopsHere" +
            ".*== Creating a backup\.\.\..*\\backups\\n8n-2\.46\.6-$anyTime\\data\.tar.*$moveMark.*$fillsVolume.*$movedFiles.*$startsMoved.*$($recordMoved -f 'folder').*would write [^\r\n]*\\start-n8n\.cmd" +
            ".*would rename [^\r\n]*\\n8n-env\.cmd to [^\r\n]*\\n8n-env\.cmd\.old\r?\n.*$($looksInside -f '').*would delete [^\r\n]*\\node\r?\n.*n8n-installer\.ini: the migration is complete"),
        "$movedPage  Migrated: 14 workflows, 6 credentials, executions and settings\. n8n starts automatically with Docker Desktop\.\r?\n  The previous data was not changed: [^\r\n]*\\move-folder\\\.n8n\r?\n",
        '(?s)\nThe last page: Migration Complete\r?\nn8n has been migrated to Docker\. Workflows, credentials and settings were preserved\.') `
    -ExpectNotInLog ($noFailure + @('\n  \d+ workflows? requires? review', 'node_modules\\n8n[^\r\n]*npm', 'Restarting n8n'))
Test-Case -Name 'move-global' @ofAccount -InstallArgs ($dockerData + $hasNode24 + (New-Found 'move-global' $foundNone)) -StopShortcut -AfterUninstall { param($dir) } `
    -ExpectInLog @(($moveSummary -f '[^\r\n]*\\\.n8n'),
        ("(?s)docker-pull\.ps1`" -Version 2\.50\.18 .*== Creating a backup\.\.\..*$moveMark.*$fillsVolume.*$movedFiles.*$startsMoved.*$($recordMoved -f 'global').*$($looksInside -f '')" +
            '.*would delete [^\r\n]*\\node_modules\\n8n\r?\n.*npm uninstall -g n8n'),
        "$movedPage  Migrated: 14 workflows.*The previous data was not changed: [^\r\n]*\\\.n8n\r?\n") -ExpectNotInLog $noFailure
$inLinuxNow = @{ Record = $knows246; PreCreate = @('start-n8n.cmd'); KeepInFolder = @('start-n8n.cmd') }
$moveLinux = $dockerData + @('/FAKEWSL=Debian|1|Stopped;Ubuntu|2|Running')
$dataInUbuntu = '\\\\wsl\$\\Ubuntu\\home\\ken\\\.n8n \(Ubuntu: /home/ken/\.n8n\)'
Test-Case -Name 'move-wsl' @inLinuxNow -InstallArgs ($moveLinux + (New-Found 'move-wsl' $foundNone)) -StopShortcut `
    -ExpectInLog @(($moveSummary -f $dataInUbuntu),
        ("(?s)netsh\.exe[^\r\n]* interface portproxy show all.*read-settings\.ps1`" [^\r\n]* -Linux .*docker-pull\.ps1`" -Version 2\.50\.18 .*$looksInUbuntu.*== Creating a backup\.\.\..*$moveMark.*$fillsVolume.*$movedFiles.*$startsMoved" +
            ".*$($recordMoved -f 'wsl').*$($looksInside -f ' wsl').*wsl\.exe -d Ubuntu -u root --exec sh -c `"[^`"]*npm uninstall -g n8n"),
        "$movedPage  Migrated: 14 workflows.*The previous data was not changed: $dataInUbuntu\r?\n") -ExpectNotInLog $noFailure

# What the workflows use that has another name inside Docker. The addresses have a list of their own, with a check box for each. The rest a person
# has to change, and each kind has its own hint.
$foundSome = @('workflows=5', 'credentials=1', "change`ta1`tAsk my local AI`thttp://localhost:11434`thttp://host.docker.internal:11434`tA",
    "change`tb2`tOwn API`thttp://localhost:5690`thttp://n8n:5678`tA", "change`tb2`tOwn API`tlocalhost:3306`thost.docker.internal:3306`tB",
    "change`tc3`tSend invoices`thttp://localhost:3000`thttp://host.docker.internal:3000`tA", "change`td4`tSync customers`thttp://localhost:3000`thttp://host.docker.internal:3000`tA",
    "look`tSave invoices`tfile folder command`tC:\Invoices, a command (Zip them)")
$forLocal = @('Ask my local AI \| http://localhost:11434 \| {0}', 'Own API \| http://localhost:5690 \| {0}', 'Own API \| localhost:3306 \| {0}',
    'Send invoices \| http://localhost:3000 \| {0}', 'Sync customers \| http://localhost:3000 \| {0}')
$inDockerNow = @('http://host\.docker\.internal:11434', 'http://n8n:5678', 'host\.docker\.internal:3306', 'http://host\.docker\.internal:3000', 'http://host\.docker\.internal:3000')
# The rows of the list: x is selected, - is not, and . has no check box any more. ! is not updated.
function Get-Rows([string]$marks) {
    $boxes = @{ 'x' = '\[x\] '; '-' = '\[ \] '; '.' = ''; '!' = '\[ \] ' }
    return -join (0..4 | ForEach-Object { $to = $inDockerNow[$_]; if ($marks[$_] -eq '!') { $to = 'Not updated' }; "    $($boxes[[string]$marks[$_]])$($forLocal[$_] -f $to)\r?\n" })
}
$needsLook = "$($movedPage.Replace('5678', '5690'))  Migrated: 5 workflows, 1 credential, executions and settings\. [^\r\n]*\r?\n  The previous data was not changed: [^\r\n]*\r?\n" +
    '  Local addresses in workflows\r?\n  In Docker, localhost refers to the container\. Other programs on this computer are available at host\.docker\.internal\.\r?\n' +
    "      Tooltip: Addresses that n8n opens are selected\. Clear the check box of an address that does not refer to this computer\.\r?\n$(Get-Rows 'xx-xx')" +
    '  1 workflow requires review\r?\n  Addresses and folders of this computer have different names in Docker\.\r?\n    Save invoices \| C:\\Invoices, a command \(Zip them\)\r?\n' +
    '  Files: Move them to the "n8n files" folder \(Start menu\)\. In n8n, its path is /home/node/\.n8n-files\.\r?\n' +
    '  Local File Trigger: Move the folder there and enable the option "Use Polling" in the node\. [^\r\n]*\r?\n  Execute Command: Commands run in the container\. [^\r\n]*\r?\n' +
    '  Credentials: If a credential contains localhost \(for example, for a database\), use host\.docker\.internal instead\. Setup does not read credentials, so they are not listed above\.\r?\n'
$movedText = '(?s)--- moved-to-docker\.txt would contain:\r?\nMigration to Docker Complete\r?\n=+\r?\n\r?\nn8n version 2\.50\.18 is running at '
Test-Case -Name 'move-look' @inFolderNow -StopShortcut -InstallArgs ($dockerData + @('/SHOWFILES', (New-Found 'move-look' $foundSome), (New-Old 'move-look' @{ port = '5690' }))) `
    -ExpectInLog @($needsLook, 'docker exec -i n8n node - 5690 < ', 'This installation was migrated to Docker\. The file moved-to-docker\.txt',
        ("$movedText.*\r?\n\r?\nLocal addresses in workflows\r?\n\r?\nIn Docker, localhost [^\r\n]*host\.docker\.internal\.\r?\n\r?\nThe following addresses were not updated:\r?\n" +
            '\r?\n  Ask my local AI\r?\n    http://localhost:11434 -> http://host\.docker\.internal:11434\r?\n' +
            '\r?\n  Own API\r?\n    http://localhost:5690 -> http://n8n:5678\r?\n    localhost:3306 -> host\.docker\.internal:3306\r?\n.*' +
            '\r?\n\r?\n  Save invoices\r?\n    C:\\Invoices, a command \(Zip them\)\r?\n.*The settings are now stored in \.env\. The previous settings were saved as n8n-env\.cmd\.old\.\r?\n')) `
    -ExpectNotInLog @('Updating workflow', 'compose restart')
# A click on "Update addresses" (/FAKEROWS=). n8n takes two of the workflows, refuses one, and does not publish the last one again.
$answers = @("at=1`t4`tAsk my local AI", "done`ta1`tAsk my local AI", "at=2`t4`tOwn API", "done`tb2`tOwn API", "at=3`t4`tSend invoices",
    "left`tc3`tSend invoices`tThe credential `"Key`" no longer exists.", "at=4`t4`tSync customers", "offline`td4`tSync customers`tCannot publish workflow: refused")
Test-Case -Name 'move-addresses' @inFolderNow -StopShortcut `
    -InstallArgs ($dockerData + @('/SHOWFILES', '/FAKEROWS=', (New-Found 'move-addresses' $foundSome), (New-Changed 'move-addresses' $answers), (New-Old 'move-addresses' @{ port = '5690' }))) `
    -ExpectInLog @(("$needsLook.*n8n-installer\.ini: addresses=1\r?\n.*docker exec -i n8n node - 5690 < `"[^`"\r\n]*\\change-workflows\.js`".*Updating workflow 1 of 4: Ask my local AI\r?\n.*" +
            "Updating workflow 4 of 4: Sync customers\r?\n.*== Restarting n8n\.\.\.\r?\n.*docker compose restart n8n.*wait-n8n\.ps1`" -Compose .*\n$(Get-Rows '..-!!')  2 addresses in 2 workflows were updated\.\r?\n" +
            '  The workflow "Sync customers" is not published\. Publish it in n8n\.\r?\n  Error: Cannot publish workflow: refused\.\r?\n' +
            '  1 workflow was not updated because n8n cannot publish it again\.\r?\n  Send invoices: The credential "Key" no longer exists\.\r?\n'),
        ("$movedText.*$movedText.*host\.docker\.internal\.\r?\n\r?\n2 addresses in 2 workflows were updated\.\r?\n\r?\nThe workflow `"Sync customers`" is not published\. Publish it in n8n\.\r?\n\r?\n" +
            'Error: Cannot publish workflow: refused\.\r?\n\r?\n1 workflow was not updated because n8n cannot publish it again\.\r?\n\r?\nSend invoices: The credential "Key" no longer exists\.\r?\n\r?\n' +
            'The following addresses were not updated:\r?\n\r?\n  Own API\r?\n    localhost:3306 -> host\.docker\.internal:3306\r?\n\r?\n  Send invoices\r?\n'))
# Docker does not run it, and it is cut off in the middle.
$notRunning = @('/FAKEFAIL="docker exec -i"', '/FAKETOOLSAID="Error response from daemon: container n8n is not running"')
$dockerSaid = '\r?\n  Error response from daemon: container n8n is not running\.\r?\n'
Test-Case -Name 'move-addresses-fails' @inFolderNow -StopShortcut -DryRunSwitch '/DRYRUN=fail' `
    -InstallArgs ($dockerData + $notRunning + @('/FAKEROWS="2"', (New-Found 'move-addresses-fails' $foundSome), (New-Old 'move-addresses-fails' @{ port = '5690' }))) `
    -ExpectInLog @("(?s)\n$(Get-Rows '-x---')  The addresses could not be updated\. The workflows were not changed\.$dockerSaid") -ExpectNotInLog @('compose restart', 'were updated\.')
Test-Case -Name 'move-addresses-cut-off' @inFolderNow -StopShortcut -DryRunSwitch '/DRYRUN=fail' `
    -InstallArgs ($dockerData + $notRunning + @('/FAKEROWS=', (New-Found 'move-addresses-cut-off' $foundSome), (New-Changed 'move-addresses-cut-off' $answers[0..2]), (New-Old 'move-addresses-cut-off' @{ port = '5690' }))) `
    -ExpectInLog @("(?s)docker compose restart n8n.*\n$(Get-Rows '.x-xx')  1 address in 1 workflow was updated\.\r?\n  The remaining addresses could not be updated\.$dockerSaid")
# The next update completes the workflow that was being changed then.
$inCutChange = $inCompose.Clone(); $inCutChange.Record = $inCompose.Record.Clone(); $inCutChange.Record.addresses = '1'
Test-Case -Name 'update-addresses' @inCutChange -StopShortcut -Left @('.env') -InstallArgs ($dockerData + (New-Changed 'update-addresses' @("done`tb2`tOwn API"))) `
    -ExpectInLog @('(?s)n8n-installer\.ini: the change is complete\r?\n.*docker exec -i flows node - finish < "[^"\r\n]*\\moved-workflows\.js".*docker compose restart n8n.*wait-n8n\.ps1" -Compose ',
        '(?s)\nThe last page: Installation Complete\r?\n.*\nThe interrupted update of the workflow "Own API" was completed\.')
Test-Case -Name 'move-look-fails' @inFolderNow -StopShortcut -InstallArgs ($dockerData + (New-Found 'move-look-fails' @('problem=The database is locked'))) `
    -ExpectInLog @("$movedPage  Migrated: workflows, credentials, executions and settings\. ", ('(?m)^  Addresses and folders of this computer have different names in Docker\. The affected workflows could not be determined\. Error: The database is locked\.\r?\n' +
            '  Local services: .*\r?\n  Files: .*\r?\n  Execute Command: .*\r?\n  Credentials: .*Setup does not read credentials\.'))
$one = @('workflows=1', 'credentials=0', "look`tZip files`tcommand`tcommand (Zip them)")
Test-Case -Name 'move-look-one' @inFolderNow -StopShortcut -InstallArgs ($dockerData + (New-Found 'move-look-one' $one)) `
    -ExpectInLog @("$movedPage  Migrated: 1 workflow, executions and settings\. ", '(?m)^  1 workflow requires review\r?\n  Addresses and folders of this computer ') -ExpectNotInLog @('\n  Credentials: ', '\n  Files: ')

# What the old n8n has in its settings. Some of them are off, because they name a folder or an address of this computer. Its Code nodes go on
# as they are when they use modules that the container for them does not have.
$codeInside = New-Old 'move-settings' @{ port = '5691'; ip = ''; codenodes = 'inside'; later = 'DB_SQLITE_POOL_X N8N_CUSTOM_EXTENSIONS' } @{ names = 'NODE_FUNCTION_ALLOW_EXTERNAL N8N_SECURE_COOKIE'; own = 'services' }
Test-Case -Name 'move-settings' @inFolderNow -StopShortcut -InstallArgs ($dockerData + @($codeInside, '/SHOWFILES')) `
    -ExpectInLog @('Method: docker\s+Port: 5691\s+All devices: 1', "read-settings\.ps1`" [^\r\n]* -EnvFile [^\r\n]* -NoRunner", '(?m)^The settings of the existing installation were saved in \.env: NODE_FUNCTION_ALLOW_EXTERNAL, N8N_SECURE_COOKIE\r?$',
        '(?m)^Additional container options were saved in compose\.override\.yml: services\r?$', 'Python is not available in Code nodes',
        'The following settings contain a local folder or address and were disabled in \.env: DB_SQLITE_POOL_X, N8N_CUSTOM_EXTENSIONS\.') `
    -ExpectNotInLog @('runners-config', '\n  runners:')
# An own file .env, which such an n8n reads too, gets another name. Its settings are in the new one.
Test-Case -Name 'move-own-env' @inFolderNow -StopShortcut -DotEnv "MY_KEY=1`r`n" -InstallArgs ($dockerData + (New-Found 'move-own-env' $foundNone)) `
    -ExpectInLog @("(?s)n8n-installer\.ini: change_env=\.env\.old\r?\n.*would rename [^\r\n]*\\\.env to [^\r\n]*\\\.env\.old\r?\n.*$movedFiles", 'The settings are now stored in \.env\. The previous settings were saved as n8n-env\.cmd\.old and \.env\.old\.') `
    -AfterUninstall { param($dir) Test-Left $dir '.env', '.n8n', 'n8n-env.cmd' }
Test-Case -Name 'move-opened-by-hand' @inLinuxNow -StopShortcut -InstallArgs ($moveLinux + (New-Old 'move-opened-by-hand' @{ cookie = 'false' })) `
    -ExpectInLog @('n8n is accessible from this computer only\. To allow access from other devices, run Setup again, select Custom install, then select "Allow access from other devices on the network"\.')
Test-Case -Name 'move-no-backup' @inFolderNow -StopShortcut -InstallArgs ($dockerData + '/BACKUP=0') `
    -ExpectInLog @('(?s)Backup skipped\.\r?\n.*n8n-installer\.ini: change=move\r?\n.*docker\.exe volume create .*tar\.exe" -cHf - \.n8n >"[^"\r\n]*\.tmp\\data\.tar".*docker\.exe run --rm -i [^\r\n]* <"[^"\r\n]*\.tmp\\data\.tar"') -ExpectNotInLog $noFailure
$namesTaken = @{ 'container n8n' = @{ state = 'other'; next = 'n8n-2' }; 'volume n8n_data' = @{ state = 'data'; next = 'n8n_data_2' }; project = @{ name = 'n8n-2' } }
Test-Case -Name 'move-names-taken' @inFolderNow -StopShortcut -InstallArgs $dockerData -Names $namesTaken `
    -ExpectInLog @('In Docker: container n8n-2, volume n8n_data_2, ', '(?s)n8n-installer\.ini: change_volume=n8n_data_2\r?\n.*docker\.exe volume create --label [^\r\n]* n8n_data_2\r?\n') -ExpectNotInLog @('Existing n8n data')
# n8n has not answered yet, and nobody goes back. The old program stays until a later run, and there is nothing to show about the workflows.
Test-Case -Name 'move-late' @inFolderNow -StopShortcut -InstallArgs ($dockerData + '/FAKESTART=late') `
    -ExpectInLog @('n8n version 2\.50\.18 has not responded yet\. The first start in Docker migrates the database and can take longer\.', 'The previous installation was not removed because n8n has not responded yet\. When n8n is running, run Setup again and select Update n8n or Repair n8n to remove it\.') `
    -ExpectNotInLog @('moved-workflows', 'would delete [^\r\n]*\\node\r?\n', 'The page after it')
# The same when nobody can say whether it has started.
Test-Case -Name 'move-start-unknown' @inFolderNow -StopShortcut -InstallArgs ($dockerData + @('/FAKESTART=unknown', '/FAKESTARTMSG="PowerShell has stopped"')) `
    -ExpectInLog @('The n8n status could not be determined\. Error: PowerShell has stopped\.', 'The previous installation was not removed because n8n has not responded yet\. When n8n is running, run Setup again and select Update n8n or Repair n8n to remove it\.') `
    -ExpectNotInLog @('moved-workflows', 'would delete [^\r\n]*\\node\r?\n', 'The page after it')

# On the first page.
$canMove = '(?m)^  \( \) Move to Docker: Migrates this installation to Docker\.\s*$'
$noMove = '(?m)^  \(-\) Move to Docker: '
$postgres = 'This installation uses a PostgreSQL database\. Only the default SQLite database can be migrated\.'
$passedOn = 'Port 5678 is forwarded to WSL2 by Windows and cannot be used by Docker\.\s+Run Setup as administrator to remove the port forwarding\.'
$netsh = '/FAKENETSH="0.0.0.0 5678 172.20.1.2 5678"'
Test-Page 'move-page-folder' @($ownFolder) @($ownNewest, $update) -Says @(($isUpdate + '\(5690\), ' + $stays), $canMove, $custom)
Test-Page 'move-page-global' @($userAccount) @($ownNewest, $update) -Says @($canMove)
Test-Page 'move-page-wsl' @($linux) @($ownNewest, $update) -Says @($canMove)
Test-Page 'move-page-docker' @($docker2) @($ownNewest, $update) -Says @($isUpdate) -SaysNot @('\) Move to Docker: ')
Test-Page 'move-page-no-docker' @($ownFolder) @($ownNewest, $update) -With $noDesktop -Says @($isUpdate, (($moves -f ' and installs Docker Desktop\.') + $dockerIsMissing))
Test-Page 'move-page-no-docker-no-wsl' @($ownFolder) @($ownNewest, $update) -With $noDesktopNoWsl `
    -Says @(($moves -f ' and installs Docker Desktop and WSL2\. A restart is required\.') + $bothAreMissing)
Test-Page 'move-page-server' @($ownFolder) @($ownNewest, $update) -With (@('/FAKESYSTEM=server=yes') + $noDesktop) -Says @($noMove + $isServer)
if (-not $Only -or 'move-page-postgres' -match $Only) {
    New-Item -ItemType Directory -Path (Join-Path $work 'other-install') -Force | Out-Null
    Set-Content -Path (Join-Path $work 'other-install\n8n-env.cmd') -Value 'set "DB_TYPE=postgresdb"' -Encoding ascii
}
Test-Page 'move-page-postgres' @($ownFolder) @($ownNewest, $update) -Says @($isUpdate, ($noMove + $postgres))
Test-Page 'move-page-port' @($linux) @($ownNewest, $update) -With ($allReady + $netsh) `
    -Says @($isUpdate, ('(?m)^  \( \) Move to Docker: Migrates this installation to Docker\. Removes the port forwarding of port 5678\.' + $tip + 'Port 5678 is forwarded from 0\.0\.0\.0:5678 to 172\.20\.1\.2:5678\. ' +
        'Docker allows access from other devices without it\. Removing it requires administrator rights\. Workflows, credentials and settings are migrated\. '))
$cutMove = @{ change = 'move'; change_method = 'docker'; change_from = '2.46.6'; change_to = '2.50.18'; change_backup = $firstTry; change_name = 'n8n'; change_project = 'n8n'; change_volume = 'n8n_data' }
Test-Page 'move-page-cut-off' @(@{ Title = $ownFolder.Title; Date = $ownFolder.Date; Record = $ownFolder.Record + $cutMove }) @($ownNewest, $update) `
    -Says @('(?m)^  The migration to Docker was interrupted\. The existing installation is unchanged\. Select Move to Docker to try again\.\s*$', $isUpdate, $canMove)
Test-Page 'move-page-not-finished' @(@{ Title = $docker2.Title; Date = $docker2.Date; Record = $docker2.Record + @{ moved_from = 'folder' } }) @($ownNewest, $update) `
    -Says @('(?m)^\s*  The previous installation was not removed after the migration to Docker\. Select Update n8n to remove it\.\s*$', $isUpdate)
# (With a window nothing but the first page fills in the port, the version and the rest, so it has to do that itself.)
$inFolder5691 = $inFolderNow.Clone(); $inFolder5691.Settings = New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5691"' }
Test-Case -Name 'move-chosen' -NoDir -First @('/METHOD=folder', '/PORT=5690') @inFolder5691 -StopShortcut `
    -InstallArgs (@('/FAKECHOICE=move', '/FAKEFOLDERNODE=24.11.0', $docker[2], '/FAKEDATASIZE=480') + $allReady + (Set-Answer 'move-chosen' @($ownNewest, $update)) +
        (New-Old 'move-chosen' @{ port = '5691'; ip = '0.0.0.0' }) + (New-Found 'move-chosen' $foundNone)) `
    -ExpectInLog @('(?m)^Folder: [^\r\n]*\\move-chosen\r?$', '(?m)^Existing settings: port 5691, all devices 1, check for updates 1, n8n on the PATH 0, desktop shortcut 0\r?$',
        'Method: docker\s+Port: 5691\s+All devices: 1', ($moveSummary -f '[^\r\n]*\\move-chosen\\\.n8n'), '(?m)^Please wait while Setup migrates n8n to Docker\.\r?$', ($movedPage -replace '5678', '5691'),
        '(?m)^The last page: Migration Complete\r?$') -ExpectNotInLog $noFailure

# It cannot move, and nothing is changed.
$cannotMove = 'This installation cannot be migrated to Docker\.\s+'
$stays5678 = @{ Record = $inFolder; PreCreate = $withStart; N8nThere = '2.46.6'; KeepInFolder = $withStart; ExpectExit = 1 }
Test-Case -Name 'move-postgres' @stays5678 -Settings $ownDatabase -InstallArgs $dockerData -ExpectInLog @($cannotMove + $postgres) -ExpectNotInLog @('docker-pull', 'would stop')
Test-Case -Name 'move-port-passed-on' -Record $knows246 -PreCreate 'start-n8n.cmd' -KeepInFolder 'start-n8n.cmd' -StopShortcut -InstallArgs ($moveLinux + $netsh) -ExpectExit 1 -ExpectInLog @($passedOn) -ExpectNotInLog @('docker-pull')
Test-Case -Name 'move-settings-unreadable' @stays5678 -InstallArgs ($dockerData + (New-Old 'move-settings-unreadable' @{ state = 'error'; problem = 'The settings of this n8n have no end.' })) `
    -ExpectInLog @($cannotMove + 'The settings of this n8n have no end\.') -ExpectNotInLog @('docker-pull')
Test-Case -Name 'move-foreign-compose' -Record $inFolder -PreCreate ($withStart + 'compose.yaml') -N8nThere '2.46.6' -KeepInFolder ($withStart + 'compose.yaml') -ExpectExit 1 -InstallArgs $dockerData `
    -ExpectInLog @('The folder contains the file compose\.yaml of another Docker project\. Move the file to another folder, then try again\.') -ExpectNotInLog @('docker-pull') -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'compose.yaml' }

# The new n8n does not start. What is new goes, and the old one runs as before.
$fromDocker = 'docker rm -f -v n8n".*docker network rm n8n_default".*docker volume rm n8n_data"'
$notMoved = 'n8n version 2\.50\.18 did not start in Docker\.\s+The existing installation was not changed\.{0}\r?\n\r?\nError: The database is damaged\.'
$asItDid = ' n8n was restarted\.'
$fails = $dockerData + $cannotStart
Test-Case -Name 'move-fails' @inFolderNow -StopShortcut -InstallArgs ($fails + $itRuns) -ExpectExit 3 `
    -ExpectInLog @("(?s)$moveMark.*== Rolling back to n8n version 2\.46\.6.*$fromDocker.*would put back [^\r\n]*\\n8n-installer\.ini.*== Restarting n8n\.\.\.", (Get-LastMessage 'Migration failed' ($notMoved -f $asItDid))) `
    -ExpectNotInLog @('n8n-installer\.ini: method=docker', 'would delete [^\r\n]*\\node\r?\n', 'moved-workflows', 'tar\.exe" -xf')
Test-Case -Name 'move-fails-stopped' @inFolderNow -StopShortcut -InstallArgs $fails -ExpectExit 3 -ExpectInLog @(Get-LastMessage 'Migration failed' ($notMoved -f '')) -ExpectNotInLog @('Restarting n8n')
Test-Case -Name 'move-fails-wsl' @inLinuxNow -StopShortcut -InstallArgs ($moveLinux + $cannotStart + $ubuntuRuns[0]) -ExpectExit 3 `
    -ExpectInLog @("(?s)$moveMark.*$fromDocker", (Get-LastMessage 'Migration failed' ($notMoved -f $asItDid))) -ExpectNotInLog @('npm uninstall')
Test-Case -Name 'move-port-taken' @inFolderNow -StopShortcut -InstallArgs ($dockerData + '/FAKEPORTTAKEN=1') -ExpectExit 3 -ExpectInLog @("(?s)$moveMark.*== Rolling back", 'The last message: Migration failed') -ExpectNotInLog @('docker compose up', 'change_volume', 'docker (rm|network rm|volume rm) ')
Test-Case -Name 'move-backup-fails' @inFolderNow -StopShortcut -InstallArgs ($dockerData + $copyFails + $itRuns) -ExpectExit 3 `
    -ExpectInLog @("(?s)== Restarting n8n.*No changes were made\. n8n was restarted\.") -ExpectNotInLog @('change=move', 'docker\.exe volume create')

# Windows forwards the port to Linux, so that other devices can open n8n. One prompt for administrator rights removes that before n8n is stopped, and n8n in Docker is accessible from the other devices.
$netshTwo = '/FAKENETSH="0.0.0.0 5678 172.20.1.2 5678;:: 5678 172.20.1.2 5678;0.0.0.0 5690 172.20.1.2 5690"'
$removesTwo = '== Removing the port forwarding\.\.\.\r?\nn8n-installer\.ini: change_forwarding=0\.0\.0\.0 5678 172\.20\.1\.2 5678;:: 5678 172\.20\.1\.2 5678\r?\n.*as administrator: \(netsh interface portproxy delete v4tov4 listenport=5678 listenaddress=0\.0\.0\.0\) && ' +
    '\(netsh interface portproxy delete v6tov4 listenport=5678 listenaddress=::\)(?: && [^\r\n]*)?\r?\n.*'
$reachable = '(?s)\nAddress:\r?\n +http://localhost:5678 \(accessible from the local network\)\r?\n\r?\n'
$forwardedNow = $inLinuxNow + @{ StopShortcut = $true }
Test-Case -Name 'move-forwarding' @forwardedNow -InstallArgs ($moveLinux + @($netshTwo, '/FAKEADMIN=') + $ubuntuRuns + (New-Found 'move-forwarding' $foundNone)) `
    -ExpectInLog (@(($reachable + 'The port forwarding from 0\.0\.0\.0:5678 to 172\.20\.1\.2:5678 and from \[::\]:5678 to 172\.20\.1\.2:5678 is removed \(administrator rights required\)\.\r?\n'),
        "(?s)docker-pull\.ps1`" -Version 2\.50\.18 .*$removesTwo$stopsInUbuntu.*$moveMark.*$startsMoved.*$($recordMoved -f 'wsl')") + (Get-EnvLines @('HOST_IP=', 'N8N_SECURE_COOKIE=false')) +
        @('(?m)^Windows Firewall:\r?\n +Allow access to port 5678 on private networks \(administrator rights required\)', 'n8n-installer\.ini: firewall=n8n \(port 5678\)\r?\n')) `
    -ExpectNotInLog ($noFailure + @('accessible from this computer only\. To allow', 'portproxy add', 'portproxy[^\r\n]*5690', '(?s)> as administrator: .*> as administrator: '))
# The prompt is answered with No first. The new n8n does not start, so both come back before n8n in Linux starts again.
$bothBack = '== Restoring the port forwarding\.\.\.\r?\n.*as administrator: (?:[^\r\n]* && )?\(netsh interface portproxy add v4tov4 listenport=5678 listenaddress=0\.0\.0\.0 connectport=5678 connectaddress=172\.20\.1\.2\) && ' +
    '\(netsh interface portproxy add v6tov4 listenport=5678 listenaddress=:: connectport=5678 connectaddress=172\.20\.1\.2\)\r?\n'
$notRemoved = 'The port forwarding of port 5678 was not removed because administrator rights were not granted\.\s+Click Try again, then click Yes when Windows prompts for permission\.'
Test-Case -Name 'move-forwarding-back' @forwardedNow -InstallArgs ($moveLinux + @($netshTwo, '/FAKEADMIN="no|"', '/FAKEBUTTONS="Try again"') + $ubuntuRuns + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)$removesTwo$notRemoved.*as administrator: .*$stopsInUbuntu.*$moveMark.*$fromDocker.*$bothBack.*The port forwarding from [^\r\n]* was restored\.\r?\n.*== Restarting n8n\.\.\.",
        'The firewall rule "n8n \(port 5678\)" was removed\.', 'n8n-installer\.ini: no firewall rule', (Get-LastMessage 'Migration failed' ($notMoved -f $asItDid)))
# With Cancel nothing was changed. (The record knows from a migration that was cut off that n8n was accessible from other devices. What is there now is for this computer only.)
$cutAfterIt = $inLinuxNow.Clone(); $cutAfterIt.Record = $knows246 + @{ change_forwarding = '0.0.0.0 5678 172.20.1.2 5678' }
Test-Case -Name 'move-forwarding-no' @cutAfterIt -StopShortcut -InstallArgs ($moveLinux + @('/FAKENETSH="127.0.0.1 5678 172.20.1.2 5678"', '/FAKEADMIN="no"') + $ubuntuRuns) -ExpectExit 3 `
    -ExpectInLog @(($reachable + 'The port forwarding from 127\.0\.0\.1:5678 to 172\.20\.1\.2:5678 is removed \(administrator rights required\)\.\r?\n'), $notRemoved,
        (Get-LastMessage 'Migration canceled' 'The installation was canceled\. No changes were made\.')) `
    -ExpectNotInLog @('== Stopping n8n', '== Restarting n8n', 'portproxy add', 'change=move')
# A move that was cut off is taken away first, whatever is chosen now.
$retries = 'Setup retries the deletion at the next update or repair'
$remembers = 'n8n-installer\.ini: \[leftovers\] '
$ofCutMove = @{ Record = $inFolder + $cutMove; PreCreate = $withStart; N8nThere = '2.46.6'; KeepInFolder = $withStart; Settings = New-Settings }
$forgets = "The last migration to Docker was interrupted\. Removing its files and Docker items\.\.\.\r?\n.*$fromDocker"
if (-not $Only -or 'move-cut-again' -match $Only) { New-Backup 'move-cut-again' $firstTry }
Test-Case -Name 'move-cut-again' @ofCutMove -StopShortcut -InstallArgs ($dockerData + (New-Found 'move-cut-again' $foundNone)) `
    -ExpectInLog @("(?s)$forgets.*$moveMark.*$fillsVolume.*$startsMoved.*$($recordMoved -f 'folder')") -ExpectNotInLog @('FAILED: ', 'Setup completes it now') -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'backups', 'n8n-env.cmd' }
if (-not $Only -or 'move-cut-update' -match $Only) { New-Backup 'move-cut-update' $firstTry }
Test-Case -Name 'move-cut-update' @ofCutMove -InstallArgs ($again + @('/FAKENUMBER=2.50.17', '/FAKEDOCKER=ready')) -ExpectInLog @("(?s)$forgets.*$(Get-Mark 'install').*$isDone") -ExpectNotInLog @('was interrupted\. Setup', 'Rolling back') `
    -UninstallIn @("(?s)$forgets.*== Deleting files") -AfterUninstall { param($dir) Test-Left $dir '.n8n', 'backups', 'n8n-env.cmd' }
Test-Case -Name 'move-cut-no-docker' @ofCutMove -InstallArgs ($again + @('/FAKENUMBER=2.50.17', '/FAKEDOCKER=stopped')) `
    -ExpectInLog @(($remembers + 'migration\|n8n\|n8n\|n8n_data\r?\n'),
        "(?s)\nThe last page: .*The last migration to Docker was interrupted\. The following items could not be deleted because Docker is not running\. ${retries}:\r?\nDocker container n8n\r?\nDocker volume n8n_data\r?\n") -ExpectNotInLog @('docker rm') -AfterUninstall $onlyDataLeft
# Cut off before the volume was made: then nothing of it is in Docker, and what has these names there belongs to somebody else.
$cutEarly = $ofCutMove.Clone(); $cutEarly.Record = $inFolder + $cutMove; $cutEarly.Record.Remove('change_volume')
$cutEarly.ExpectInLog = 'n8n-installer\.ini: the interrupted migration was removed'; $cutEarly.ExpectNotInLog = @('docker (rm|network rm|volume rm) ', '(?m)^Docker (container|volume) ', 'was interrupted\. The following items could not be deleted', $remembers)
Test-Case -Name 'move-cut-early' @cutEarly -InstallArgs ($again + @('/FAKENUMBER=2.50.17', '/FAKEDOCKER=ready')) -AfterUninstall $onlyDataLeft
Test-Case -Name 'move-cut-early-no-docker' @cutEarly -InstallArgs ($again + @('/FAKENUMBER=2.50.17', '/FAKEDOCKER=stopped')) -AfterUninstall $onlyDataLeft

# A later run, when the one that moved n8n could not remove the old program.
$movedDocker = $inDocker + @{ moved_from = 'folder'; moved_data = 'C:\old\.n8n' }
$aDotEnv = New-Settings -from $dotEnv
Test-Case -Name 'moved-finishes' -Record $movedDocker -PreCreate @('node\node.exe', 'node_modules\n8n\package.json') -DotEnv $aDotEnv -StopShortcut -InstallArgs $dockerData `
    -ExpectInLog @('(?s)docker compose up -d.*the change is complete.*== Removing the previous installation.*would delete [^\r\n]*\\node\r?\n.*would delete [^\r\n]*\\node_modules\r?\n.*n8n-installer\.ini: the migration is complete\r?\n') -ExpectNotInLog @('The last message: ') `
    -AfterUninstall { param($dir) Test-Left $dir '.env' }
# The uninstaller names the old data, because another n8n can use it. What is in the install folder goes with "delete".
$oldPlace = Join-Path $work 'elsewhere\.n8n'
New-Item -ItemType Directory -Path $oldPlace -Force | Out-Null
Set-Content -Path (Join-Path $oldPlace 'config') -Value 'x'
$ofMoved = @{ DotEnv = $aDotEnv; StopShortcut = $true; InstallArgs = $docker }
Test-Case -Name 'moved-uninstall-names' @ofMoved -Record ($inDocker + @{ moved_data = $oldPlace }) -UninstallArgs '/DELETEDATA=1' `
    -UninstallIn @('docker volume rm flows_data', '(?s)The last window: .*\\elsewhere\\\.n8n') -AfterUninstall { param($dir) Check (Test-Path (Join-Path $oldPlace 'config')) 'the old data is still there' }
Test-Case -Name 'moved-uninstall-delete' @ofMoved -Record ($inDocker + @{ moved_data = (Join-Path $work 'moved-uninstall-delete\.n8n') }) -PreCreate '.n8n\config' -UninstallArgs '/DELETEDATA=1' `
    -UninstallIn @('docker volume rm flows_data') -UninstallNotIn @('moved-uninstall-delete\\\.n8n[^\r\n]*\s+To use them again')
Test-Case -Name 'moved-uninstall-keep' @ofMoved -Record ($inDocker + @{ moved_data = (Join-Path $work 'moved-uninstall-keep\.n8n') }) -PreCreate '.n8n\config' `
    -UninstallIn @('(?s)The last window: .*volume "flows_data"\r?\n.*\\moved-uninstall-keep\\\.n8n\r?\n') -AfterUninstall { param($dir) Test-Left $dir '.env', '.n8n' }
Test-Case -Name 'moved-uninstall-wsl' @ofMoved -Record ($inDocker + @{ moved_data = '/home/ken/.n8n'; moved_distro = 'Ubuntu' }) -UninstallArgs '/DELETEDATA=1' `
    -UninstallIn @("(?s)The last window: .*$dataInUbuntu")

# Windows writes the record in the letters of its own language, so a letter that is not in it stands there as %uXXXX. (The log has a ? for it.)
$letter = [string][char]0x5F20
Test-Case -Name "move-letters-$letter" @inFolderNow -InstallArgs ($dockerData + (New-Found 'move-letters' $foundNone)) -StopShortcut `
    -ExpectInLog @('n8n-installer\.ini: moved_data=[^\r\n]*\\move-letters-%u5F20\\\.n8n\r?\n', 'The previous data was not changed: [^\r\n]*\\move-letters-[^\\]\\\.n8n\r?\n')
Test-Case -Name "moved-uninstall-letters-$letter" @ofMoved -Record ($inDocker + @{ moved_data = (Join-Path $work 'moved-uninstall-letters-%u5F20\.n8n') }) -PreCreate '.n8n\config' `
    -UninstallIn @('(?s)The last window: Workflows, credentials and settings were kept:.*volume "flows_data"\r?\n[^\r\n]*\\moved-uninstall-letters-[^\\]\\\.n8n\r?\n') -AfterUninstall { param($dir) Test-Left $dir '.env', '.n8n' }

# What could not be removed from Docker stays in the list of installed apps, and the next try finds it again.
Test-Case -Name 'move-cut-uninstall' @ofCutMove -InstallArgs $again -BlockedArgs @('/DRYRUN=fail', '/FAKEFAIL="docker volume rm"') `
    -BlockedIn @('(?s)n8n-installer\.ini: the interrupted migration was kept for the next attempt\r?\n.*Warning: Could not be removed: Docker volume n8n_data\s') `
    -UninstallIn @("(?s)$forgets.*(n8n-installer\.ini: )the interrupted migration was removed") -AfterUninstall $onlyDataLeft

# --- another install option than Docker takes the folder of an n8n -----------
# The old n8n is closed first. When the new one works, the old program goes as with the uninstaller, its data stays, and its settings have
# other names. When the new one does not work, the old one is there as before.
$takesIt = @('/METHOD=folder', '/FAKENUMBER=2.50.17', '/FAKEANSWER=yes')
$takesGlobal = @('/METHOD=global', '/FAKENODE=24.11.0', '/FAKENUMBER=2.50.17', '/FAKEANSWER=yes')
$takenOut = 'n8n-installer\.ini: the previous installation was removed\r?\n'
$isMade = 'n8n-installer\.ini: change=install\r?\nn8n-installer\.ini: change_method={0}\r?\n'
$setAside = '\(dry run\) would rename [^\r\n]*\\{0} to [^\r\n]*\\{0}\.old\r?\n'
$newStarts = '== Verifying n8n version 2\.50\.17\.\.\.'
$oldGoes = '== Removing the previous installation\.\.\.\r?\n'
$wouldDelete = 'would delete [^\r\n]*\\{0}\r?\n'
$ofCompose = @('compose.yml', 'compose.override.yml', 'n8n-task-runners.json', 'compose.new.yml')
$ofDocker = @{ Record = $inDocker; DotEnv = $aDotEnv; PreCreate = $ofCompose; KeepInFolder = $ofCompose }
$dockerLeft = { param($dir) Test-Left $dir '.env', 'compose.yml', 'compose.override.yml', 'n8n-task-runners.json' }
Test-Case -Name 'takes-docker' @ofDocker -InstallArgs ($takesIt + '/PORT=5700') -ExpectInLog @(
        ('(?s)' + ($isMade -f 'folder') + '.*docker compose stop"\r?\n.*' + ($setAside -f '\.env') + ($setAside -f 'compose\.override\.yml') + '.*== Downloading and installing n8n .*' + $newStarts +
            '.*-Url "http://localhost:5700".*' + $oldGoes + '.*docker rm -f -v flows"\r?\n.*docker rm -f -v flows-runners-1"\r?\n.*docker network rm flows_default"\r?\n.*' + ($wouldDelete -f 'compose\.new\.yml') + '.*' + $takenOut + '.*' + $isDone),
        '(?s)\nThe summary:.*\nThe current data is not changed: Docker volume "flows_data"\r?\nThe current installation is removed after the new installation has started\.\r?\nIf n8n is running, it is stopped first\.\r?\n',
        '(?s)\r?\nThe last page: Installation Complete\r?\n.*The settings of the previous installation were saved as \.env\.old and compose\.override\.yml\.old\.') `
    -ExpectNotInLog @('docker volume rm', 'The last message: ', 'docker compose up') -AfterUninstall $dockerLeft
# Up to version 0.3.1 it was a container without Docker Compose.
$byHand = @{ method = 'docker'; port = '5678'; lan = '0'; docker_name = 'mine'; docker_volume = 'mine_data'; docker_image = 'docker.n8n.io/n8nio/n8n:2.46.6'; n8n_version = '2.46.6' }
Test-Case -Name 'takes-docker-old' -Record $byHand -InstallArgs $takesIt -ExpectNotInLog @('(?-i)docker compose', 'docker volume rm') `
    -ExpectInLog @("(?s)docker stop -t 40 mine`"\r?\n.*$newStarts.*docker rm -f -v mine`"\r?\n.*docker rmi docker\.n8n\.io/n8nio/n8n:2\.46\.6`"\r?\n.*$takenOut")
# Docker says no: the last page names what is still there.
Test-Case -Name 'takes-docker-not-removed' @ofDocker -InstallArgs ($takesIt + '/FAKEFAIL="docker network rm"') -DryRunSwitch '/DRYRUN=fail' -AfterUninstall $dockerLeft `
    -ExpectInLog @('The previous installation could not be removed completely\. It is no longer used\. The following items were not removed:\s+Docker network flows_default', $isDone) -ExpectNotInLog @('The last message: ', ($wouldDelete -f 'compose\.new\.yml'))
# An n8n that had moved to Docker before, and whose old program is still there.
$ofMovedOne = $ofDocker.Clone()
$ofMovedOne.Record = $inDocker + @{ moved_from = 'global'; moved_data = 'C:\old\.n8n' }
Test-Case -Name 'takes-docker-moved' @ofMovedOne -AfterUninstall $dockerLeft -InstallArgs ($takesIt + '/FAKENODE=24.11.0') `
    -ExpectInLog @("(?s)$newStarts.*npm uninstall -g n8n.*docker rm -f -v flows`"\r?\n.*$takenOut")
# From its own folder to the user account, and into Linux. The data in the folder stays.
$ofOwnOne = @{ Record = $inFolder + @{ n8n_version = '2.46.6' }; PreCreate = $withStart + 'bin\n8n.cmd'; KeepInFolder = $withStart; Settings = New-Settings }
$ofOwnOne.Record.path_added = '1'
$ofOwnOne.AfterUninstall = $onlyDataLeft
$folderGoes = ($wouldDelete -f 'node') + '.*' + ($wouldDelete -f 'node_modules') + '.*' + ($wouldDelete -f 'bin') + '.*' + ($wouldDelete -f 'package\.json')
$dataStays = @('would delete [^\r\n]*\\\.n8n\r?\n', 'The last message: ')
Test-Case -Name 'takes-folder' @ofOwnOne -InstallArgs ($takesGlobal + $itRuns) -ExpectNotInLog ($dataStays + 'The n8n command is no longer available') `
    -ExpectInLog @(('(?s)' + ($isMade -f 'global') + '.*would send Ctrl\+C to process 100 .*' + ($setAside -f 'n8n-env\.cmd') + ".*npm install -g n8n@2 .*$newStarts.*$folderGoes.*$offPath\r?\n$takenOut.*$isDone"))
Test-Case -Name 'stop-admin-switch' @ofOwnOne -InstallArgs ($takesGlobal + @($asAdmin, '/FAKEADMIN=')) -ExpectNotInLog ($dataStays + $byItself + $stopFailed) `
    -ExpectInLog @("(?s)$(Get-AdminStop).*$n8nEnded.*npm install -g n8n@2 .*$newStarts.*$folderGoes.*$isDone")
Test-Case -Name 'takes-folder-into-linux' @ofOwnOne -StopShortcut -InstallArgs @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKENUMBER=2.50.17', '/FAKEANSWER=yes') -ExpectNotInLog $dataStays `
    -ExpectInLog @(('(?s)' + ($isMade -f 'wsl') + "n8n-installer\.ini: change_distro=Ubuntu\r?\n.*$newStarts.*$folderGoes.*$takenOut.*$isDone"), 'The n8n command is no longer available in Windows terminals because n8n is installed in WSL2\.')
# From the user account and from Linux to a folder of its own.
Test-Case -Name 'takes-global' @ofAccount -InstallArgs $takesIt -ExpectNotInLog $dataStays -ExpectInLog @("(?s)$newStarts.*npm uninstall -g n8n.*$takenOut.*$isDone")
Test-Case -Name 'takes-linux' -Record $inUbuntu -InstallArgs ($takesIt + $fakeWsl + $ubuntuRuns[0]) -ExpectNotInLog $dataStays `
    -ExpectInLog @("(?s)$stopsInUbuntu.*$newStarts.*npm uninstall -g n8n.*$takenOut")

# The new one does not work out.
$notChanged = 'The existing installation was not changed\.'
$runsAgain = $notChanged + ' n8n was restarted\.'
$recordBack = 'would put back [^\r\n]*\\n8n-installer\.ini'
Test-Case -Name 'takes-not-installed' @ofDocker -InstallArgs ($takesIt + '/FAKEFAIL="npm.cmd"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectNotInLog @($oldGoes, 'docker rm') `
    -ExpectInLog @("(?s)$recordBack.*== Restarting n8n\.\.\..*docker compose start", "(?s)\nThe last message: Installation failed\r?\n.*$runsAgain")
Test-Case -Name 'takes-does-not-start' @ofOwnOne -InstallArgs ($takesGlobal + $itRuns + $cannotStart) -ExpectExit 3 -ExpectNotInLog @($oldGoes, ($wouldDelete -f 'node')) `
    -ExpectInLog @("(?s)$newStarts.*npm uninstall -g n8n.*$recordBack.*== Restarting n8n\.\.\.\r?\n",
        (Get-LastMessage 'Installation failed' "n8n version 2\.50\.17 did not start\.\r?\n\r?\n$runsAgain\r?\n\r?\nThe installed files were removed, except:\r?\n[^\r\n]*\\\.n8n\r?\n\r?\nError: The database is damaged\."))
Test-Case -Name 'takes-does-not-start-stopped' @ofOwnOne -InstallArgs ($takesGlobal + $cannotStart) -ExpectExit 3 -ExpectNotInLog @('Restarting n8n') -ExpectInLog @("(?s)did not start\.\r?\n\r?\n$notChanged\r?\n.*\r?\n\r?\nError: The database is damaged\.\r?\n")
Test-Case -Name 'takes-linux-does-not-start' @ofOwnOne -InstallArgs (@('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/FAKENUMBER=2.50.17', '/FAKEANSWER=yes') + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)$newStarts.*npm uninstall|npm' uninstall|uninstall -g n8n", $notChanged) -ExpectNotInLog @($oldGoes)
Test-Case -Name 'takes-late' @ofOwnOne -InstallArgs ($takesGlobal + $itRuns + @('/FAKESTART=late', '/FAKEBUTTONS="Roll back to the previous version"')) -ExpectExit 3 `
    -ExpectInLog @("(?s)has not responded for 4 minutes\.\s+The first start can take longer\..*\nThe last message: Installation failed\r?\n$runsAgain") -ExpectNotInLog @('Rollback selected\.\r?\n\r?\nThe existing')
Test-Case -Name 'takes-port-taken' @ofOwnOne -InstallArgs ($takesGlobal + $itRuns + @('/FAKEPORTTAKEN=1', '/FAKEBUTTONS="Roll back to the previous version"')) -ExpectExit 3 `
    -ExpectInLog @("(?s)\nThe last message: Installation failed\r?\nPort 5678 is already in use\. n8n cannot start\.\s+$notChanged") -ExpectNotInLog @($oldGoes)
# It was cut off. The next run has to be with the same install option, and finishes it.
$ofCutTaking = @{ Record = $inDocker + @{ change = 'install'; change_method = 'folder' }; PreCreate = $ofCompose + '.env.old'; KeepInFolder = $ofCompose }
Test-Case -Name 'takes-cut' @ofCutTaking -InstallArgs $takesIt -ExpectInLog @("(?s)The last installation was interrupted\. Setup completes it now\..*$newStarts.*docker rm -f -v flows`"\r?\n.*$takenOut.*$isDone") `
    -ExpectNotInLog @('The last message: ') -AfterUninstall { param($dir) Test-Left $dir '.env.old', 'compose.yml', 'compose.override.yml', 'n8n-task-runners.json' }
# --- Restore a backup: one from another install option ------------------------
# After "Move to Docker", the backup from before it brings the old install option back. Every other pair works in the same way: the n8n of today is
# closed and backed up, and when the one of the backup works, the program of today goes. Its data stays where it is.
function Get-Before([string]$method, [string]$what = 'move') { return @{ method = $method; before = $what; to = '2.50.17' } }
function Get-IsBack([string]$title) { return $isBack.Replace(' has been restored\.', " has been restored with the install option `"$title`"\.") }
$dockerNow = $dockerToday.Clone(); $dockerNow.Remove('StopShortcut')     # the own folder and the user account have no "Stop n8n"
$staysAsItIs = 'The previous data was not changed: {0}'
$volumeStays = $staysAsItIs -f 'Docker volume "flows_data"'
$todayStays = 'The existing installation was not changed\.'
$itsBackup = "Backup: [^\r\n]*\\backups\\n8n-2\.50\.17-$anyTime"
$dockerGoes = "$oldGoes.*docker rm -f -v flows`"\r?\n.*docker network rm flows_default`"\r?\n.*$takenOut"
$itsSettings5685 = New-Settings @{ 'set "N8N_PORT=5678"' = 'set "N8N_PORT=5685"'; 'set "N8N_RUNNERS_BROKER_PORT=5679"' = 'set "N8N_RUNNERS_BROKER_PORT=5686"' } $itsLines
New-FolderBackup 'restore-other-folder' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-folder' @dockerNow -InstallArgs ((Get-Restore 'restore-other-folder') + $dockerHere) -ExpectFile @{ 'n8n-env.cmd' = $itsSettings5685 } `
    -ExpectInLog @($goesTo246, 'Method: folder\s+Port: 5685\s+All devices: 0', '(?m)^  \(o\) December 21, 2026, 06:40 \| 2\.46\.6 \| 480 MB \| Migration to Docker\r?$',
        ($isReplaced -f '2\.46\.6 with the install option "npm folder install"'),
        '(?m)^Restore location of the data:\r?\n {6}[^\r\n]*\\restore-other-folder\\\.n8n\r?$',
        '(?m)^The current installation is removed after the new installation has started\. Its data is not changed:\r?\n {6}[^\r\n]*flows_data',
        ("(?s)npm\.cmd`" install n8n@2\.46\.6 .*docker compose stop.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$(Get-RestoreMark)$dataFollows.*n8n-installer\.ini: moved_volume=flows_data\r?\n.*n8n-installer\.ini: moved_from=docker\r?\n.*n8n-installer\.ini: method=folder\r?\n.*$($setAside -f '\.env')" +
            ".*$n8nIn.*would write [^\r\n]*\\n8n-env\.cmd.*== Restoring data\.\.\.\r?\n.*$dataIsOld.*$oldOneStarts.*$dockerGoes.*$isDone"),
        (Get-IsBack 'npm folder install'), $volumeStays, 'The settings of the previous installation were saved as \.env\.old\.') `
    -ExpectNotInLog @('docker volume rm', 'Rolling back', 'The last message: ', 'would move everything in')
# npm cannot bring the old one: nothing is changed, and Docker was not even stopped. It does not start: everything goes back.
New-FolderBackup 'restore-other-npm-fails' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-npm-fails' @dockerToday -InstallArgs ((Get-Restore 'restore-other-npm-fails') + $dockerHere + '/FAKEFAIL="npm.cmd"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage $noRestoring "$npmFailed\r?\n\r?\n$stillThere\r?\n\r?\n$pretended") -ExpectNotInLog @('docker compose stop', 'n8n-installer\.ini: change', '== Restoring data')
New-FolderBackup 'restore-other-back' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-back' @dockerToday -InstallArgs ((Get-Restore 'restore-other-back') + $dockerHere + $cannotStart) -ExpectExit 3 -ExpectNotInLog @($oldGoes, 'docker rm', $isDone, 'docker volume rm') `
    -ExpectInLog @("(?s)$oldOneStarts.*would delete everything in [^\r\n]*\\\.n8n\r?\n.*$recordBack.*== Restarting n8n\.\.\..*docker compose start",
        (Get-LastMessage $noRestoring "n8n version 2\.46\.6 did not start\.\r?\n\r?\n$todayStays n8n was restarted\.\r?\n\r?\n$itsBackup\r?\n\r?\nError: The database is damaged\."))
# Nobody knows yet whether it works, so the containers stay until the next run.
New-FolderBackup 'restore-other-late' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-late' @dockerNow -InstallArgs ((Get-Restore 'restore-other-late') + $dockerHere + '/FAKESTART=late') -ExpectNotInLog @($oldGoes, 'docker rm') `
    -ExpectInLog @('The previous installation was not removed because n8n has not responded yet\. When n8n is running, run Setup again and select Update n8n or Repair n8n to remove it\.', $volumeStays)
# The data from before the move is still there. It is kept under another name. /FAKEINPLACE= is how many files it has.
New-FolderBackup 'restore-other-in-place' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-in-place' @dockerNow -InstallArgs ((Get-Restore 'restore-other-in-place') + $dockerHere + '/FAKEINPLACE=3') `
    -ExpectInLog @("(?s)$itsData", 'Existing data at the restore location was moved to:\s+[^\r\n]*\\restore-other-in-place\\\.n8n\.old\r?\n', (Get-IsBack 'npm folder install'))
New-FolderBackup 'restore-other-in-place-back' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-in-place-back' @dockerToday -InstallArgs ((Get-Restore 'restore-other-in-place-back') + $dockerHere + '/FAKEINPLACE=3' + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @('(?s)would delete everything in [^\r\n]*\\\.n8n\r?\n.*would move everything in [^\r\n]*\\\.n8n\.old to [^\r\n]*\\\.n8n\r?\n')
# The other pairs.
New-NpmBackup 'restore-other-global' $inAccount $itsAtHome $firstTry (Get-Before 'global')
Test-Case -Name 'restore-other-global' @dockerNow -InstallArgs ((Get-Restore 'restore-other-global') + $dockerHere) `
    -ExpectInLog @('Method: global\s+Port: 5685', "(?s)docker compose stop.*\\data\.tar.*n8n-installer\.ini: method=global\r?\n.*$getsOld.*would write [^\r\n]*\\n8n-env\.cmd.*== Restoring data.*$dataIsOld.*$oldOneStarts.*$dockerGoes.*$isDone",
        (Get-IsBack 'npm global install'), $volumeStays)
# The address that n8n listens on inside Linux is the one in the backup too.
New-NpmBackup 'restore-other-wsl' $inUbuntu $itsInLinux.Replace('set "N8N_LISTEN=0.0.0.0"', 'set "N8N_LISTEN=127.0.0.1"') $firstTry (Get-Before 'wsl')
Test-Case -Name 'restore-other-wsl' @dockerToday -InstallArgs ((Get-Restore 'restore-other-wsl') + $dockerHere) `
    -ExpectInLog @('Method: wsl\s+Port: 5685', "(?s)docker compose stop.*n8n-installer\.ini: method=wsl\r?\n.*$linuxGetsOld.*== Restoring data\.\.\.\r?\n +/home/ken/\.n8n \(Ubuntu\).*$dataIsOld.*$oldOneStarts.*$dockerGoes.*$isDone",
        (Get-IsBack 'WSL2'), $volumeStays, 'set "N8N_LISTEN=127\.0\.0\.1"', 'Listen address +127\.0\.0\.1, port 5685')
$folderNow = $folderToday.Clone(); $folderNow.StopShortcut = $true
New-DockerBackup 'restore-other-docker' $itsFiles $firstTry (Get-Before 'docker' 'restore')
Test-Case -Name 'restore-other-docker' @folderNow -InstallArgs ((Get-Restore 'restore-other-docker') + $dockerHere) -AfterUninstall $backupsStay `
    -ExpectInLog @('Method: docker\s+Port: 5691\s+All devices: 1', (Get-IsBack 'Docker'), ($staysAsItIs -f '[^\r\n]*\\\.n8n'),
        "(?s)$dockerGetsOld.*$stopsHere.*\\data\.tar.*n8n-installer\.ini: moved_from=folder\r?\n.*n8n-installer\.ini: method=docker\r?\n.*$($setAside -f 'n8n-env\.cmd').*$dockerWrites.*volume create --label com\.docker\.compose\.project=flows .* flows_data.*$dataIsOld.*$dockerStartsIt.*$($wouldDelete -f 'node').*$($wouldDelete -f 'node_modules').*$($wouldDelete -f 'package\.json').*$isDone")
# It does not start in Docker: what this run has made there goes, and the n8n of today comes back.
New-DockerBackup 'restore-other-docker-back' $itsFiles $firstTry (Get-Before 'docker' 'restore')
Test-Case -Name 'restore-other-docker-back' @folderToday -InstallArgs ((Get-Restore 'restore-other-docker-back') + $dockerHere + $cannotStart) -ExpectExit 3 -AfterUninstall $backupsStay `
    -ExpectInLog @("(?s)$dockerStartsIt.*docker rm -f -v flows`"\r?\n.*docker network rm flows_default`"\r?\n.*docker volume rm flows_data`"\r?\n.*$recordBack",
        (Get-LastMessage $noRestoring "n8n version 2\.46\.6 did not start\.\r?\n\r?\n$todayStays\r?\n\r?\n$itsBackup\r?\n\r?\nError: The database is damaged\.")) `
    -ExpectNotInLog @($oldGoes, $isDone, ($wouldDelete -f 'node'))

# Setup was cut off after the folder had the n8n of the backup. The record is the one of that n8n, and it also says what the n8n in Docker from before
# has: its containers, its volume and its image. $t1 is the backup of that one. Update n8n finishes the restore, and then the containers go.
$cutOther = @{ method = 'folder'; port = '5685'; lan = '0'; n8n_version = '2.46.6'; path_added = '0'; docker_name = 'flows'; docker_volume = 'flows_data'; docker_project = 'flows'
    docker_image = 'docker.io/n8nio/n8n:2.50.17'; compose_sha256 = $ofTest; runners_sha256 = $ofTest; moved_from = 'docker'; moved_volume = 'flows_data'; change = 'restore'; change_method = 'folder'
    change_from = '2.50.17'; change_to = '2.46.6'; change_backup = $t1; change_restore = $firstTry; change_data = $firstTry; change_data_version = '2.50.17' }
$itsFilesToday = $itsFiles.Clone(); $itsFilesToday.'.env' = $itsFiles.'.env'.Replace('N8N_VERSION=2.46.6', 'N8N_VERSION=2.50.17')
function New-CutOther([string]$case) {
    New-FolderBackup $case $firstTry (Get-Before 'folder')
    New-DockerBackup $case $itsFilesToday $t1 @{ method = 'docker'; made = '2026-12-22 06:40:12'; before = 'restore'; to = '2.46.6'; version = '2.50.17' } @{ n8n_version = '2.50.17' }
}
$cutOtherDir = @{ NoDir = $true; First = @('/METHOD=folder', '/PORT=5685'); PreCreate = $withStart + $oldFiles; N8nThere = '2.46.6'; Settings = $itsSettings5685; AfterUninstall = $backupsStay }
$cutOtherNow = @{ have = '2.46.6'; state = 'update'; newest = '2.50.17' }
$beforeStays = 'The data from before the restore was not changed: {0}\r?\n'
New-CutOther 'restore-other-cut-update'
Test-Case -Name 'restore-other-cut-update' @cutOtherDir -Record $cutOther -InstallArgs ($updatesCut + (Set-Answer 'restore-other-cut-update' @($ownNewest, $cutOtherNow)) + $dockerHere) `
    -ExpectInLog @($didNotFinish, "(?s)== Restoring data\.\.\.\r?\n.*$isDone.*$dockerGoes", $finishesData, ($beforeStays -f 'Docker volume "flows_data"')) -ExpectNotInLog @('docker volume rm')
# It does not start. The backup from before the restore has another install option, so Setup says how to get that one back.
New-CutOther 'restore-other-cut-back'
Test-Case -Name 'restore-other-cut-back' @cutOtherDir -Record $cutOther -InstallArgs ($updatesCut + (Set-Answer 'restore-other-cut-back' @($ownNewest, $cutOtherNow)) + $dockerHere + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Update failed' ('n8n version 2\.50\.17 did not start\.\s+An automatic rollback to the previous version is not possible because the last restore was interrupted\. To roll back, run Setup again, ' +
        'select Restore a backup, then select the backup of December 22, 2026, 06:40\.\r?\n\r?\nError: The database is damaged\.')) -ExpectNotInLog @($oldGoes, 'docker rm')
# Restoring the same backup once more, and going back to Docker with the backup of the n8n from before. The containers from then make room first.
New-CutOther 'restore-other-cut-again'
Test-Case -Name 'restore-other-cut-again' @cutOtherDir -Record $cutOther -InstallArgs ((Get-Restore 'restore-other-cut-again' $cutOtherNow) + '/FAKEROW=2' + $dockerHere) `
    -ExpectInLog @($didNotFinish, "(?s)$isDone.*$dockerGoes", (Get-IsBack 'npm folder install'), $inThatOne, ($beforeStays -f 'Docker volume "flows_data"'))
New-CutOther 'restore-other-cut-to-docker'
Test-Case -Name 'restore-other-cut-to-docker' @cutOtherDir -Record $cutOther -StopShortcut -InstallArgs ((Get-Restore 'restore-other-cut-to-docker' $cutOtherNow '2.50.17') + '/FAKEROW=1' + $dockerHere) `
    -ExpectInLog @("(?s)docker rm -f -v flows`"\r?\n.*docker network rm flows_default`"\r?\n.*n8n-installer\.ini: method=docker\r?\n", '(?m)^The last page: Restore Complete\r?\nn8n version 2\.50\.17 has been restored with the install option "Docker"\. Workflows, credentials, executions and settings are from the backup of December 22, 2026, 06:40\.') `
    -ExpectNotInLog @('docker volume rm')
# It was cut off before the record had the other install option. Nothing was changed then.
$cutEarly = $dockerToday.Record + @{ docker_image = 'docker.io/n8nio/n8n:2.50.17'; moved_from = 'docker'; moved_volume = 'flows_data'; change = 'restore'; change_method = 'folder'; change_from = '2.50.17'
    change_to = '2.46.6'; change_backup = $t1; change_restore = $firstTry; change_data = $firstTry; change_data_version = '2.50.17' }
Test-Case -Name 'restore-other-cut-early' -Record $cutEarly -DotEnv $dockerToday.DotEnv -NoDir -First $first2 -PreCreate $ownFiles -StopShortcut -AfterUninstall $onlyDotEnv `
    -InstallArgs ($docker + (Set-Answer 'restore-other-cut-early' @($ownNewest, @{ have = '2.50.17'; state = 'update'; newest = '2.50.18' })) + '/FAKECHOICE=update' + $dockerHere) `
    -ExpectInLog @('The last restore was interrupted before any changes were made\.', '(?s)\r?\nThe last page: Update Complete\r?\n') -ExpectNotInLog @($oldGoes, $wasCutOff, 'The data from before the restore', '== Restoring data')
# It was cut off before the settings of the old n8n had other names.
New-CutOther 'restore-other-cut-settings'
$cutOtherDir.AfterUninstall = { param($dir) Test-Left $dir '.n8n', 'backups', 'n8n-env.cmd', '.env' }
Test-Case -Name 'restore-other-cut-settings' @cutOtherDir -Record ($cutOther + @{ moved_settings = '1' }) -DotEnv $dockerToday.DotEnv -InstallArgs ($updatesCut + (Set-Answer 'restore-other-cut-settings' @($ownNewest, $cutOtherNow)) + $dockerHere) `
    -ExpectInLog @($setAside -f '\.env', 'The settings of the n8n that was in this folder before are in \.env\.old now\.')
# Without a backup of today. The data stays where it is anyway.
New-FolderBackup 'restore-other-backup-off' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-backup-off' @dockerNow -InstallArgs ((Get-Restore 'restore-other-backup-off') + $dockerHere + '/BACKUP=0') -ExpectInLog @((Get-IsBack 'npm folder install'), $volumeStays) `
    -ExpectNotInLog @('== Creating a backup', 'n8n-installer\.ini: change_backup')
# Its containers could not be removed then. The next run tries it again, and the uninstaller names the volume.
$restoredLate = @{ method = 'folder'; port = '5685'; lan = '0'; n8n_version = '2.46.6'; path_added = '0'; docker_name = 'flows'; docker_volume = 'flows_data'; docker_project = 'flows'
    docker_image = 'docker.io/n8nio/n8n:2.50.17'; compose_sha256 = $ofTest; runners_sha256 = $ofTest; moved_from = 'docker'; moved_volume = 'flows_data' }
$cutOtherDir.AfterUninstall = { param($dir) Test-Left $dir '.n8n', 'n8n-env.cmd' }
Test-Case -Name 'restore-other-finishes' @cutOtherDir -Record $restoredLate -InstallArgs ($updatesCut + (Set-Answer 'restore-other-finishes' @($ownNewest, $cutOtherNow)) + $dockerHere) `
    -ExpectInLog @("(?s)$isDone.*$dockerGoes", '(?s)\r?\nThe last page: Update Complete\r?\n') -ExpectNotInLog @('The last [a-z ]+ was interrupted', $wasCutOff, 'The data from before the restore') `
    -UninstallArgs '/FAKEDOCKER=ready' -UninstallIn @('docker rm -f -v flows"', 'docker network rm flows_default"', 'docker rmi docker\.io/n8nio/n8n:2\.50\.17"', '(?m)^Docker volume "flows_data"\r?$') -UninstallNotIn @('docker volume rm')
# The n8n command of the backup's n8n goes off the PATH again when that one does not start.
$withCommand = $inFolder.Clone(); $withCommand.path_added = '1'
New-NpmBackup 'restore-other-path-back' $withCommand $itsSettings $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-path-back' @dockerToday -InstallArgs ((Get-Restore 'restore-other-path-back') + $dockerHere + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)$putOnPath.*$offPath.*$recordBack")
# Nobody could say where the data of today is, and the person went on without a backup. The volume from its settings is named then, now and later.
New-FolderBackup 'restore-other-not-known' $firstTry (Get-Before 'folder')
Test-Case -Name 'restore-other-not-known' @dockerNow -InstallArgs ((Get-Restore 'restore-other-not-known') + '/FAKEPROBLEM="Docker did not answer"' + '/FAKEANSWER=yes') `
    -ExpectInLog @(($ofCurrent -f 'Not available\. Docker did not answer\.'), 'n8n-installer\.ini: moved_volume=flows_data\r?\n', ($volumeStays + '\r?\nn8n may have stored data in other locations\. Error: Docker did not answer\.\r?\n'),
        'The data location could not be determined\. The data may be stored inside the container and would be deleted with it\.\r?\nError: Docker did not answer\.')
# Setup was cut off after it had given the data in that place another name. The record says which one.
New-CutOther 'restore-other-cut-aside'
$cutAsideDir = $cutOtherDir.Clone(); $cutAsideDir.PreCreate = $withStart + $oldFiles + '.n8n.old\database.sqlite'
$cutAsideDir.AfterUninstall = { param($dir) Test-Left $dir '.n8n', '.n8n.old', 'backups', 'n8n-env.cmd' }
Test-Case -Name 'restore-other-cut-aside' @cutAsideDir -Record ($cutOther + @{ moved_aside = 'C:\before\.n8n.old' }) -InstallArgs ($updatesCut + (Set-Answer 'restore-other-cut-aside' @($ownNewest, $cutOtherNow)) + $dockerHere) `
    -ExpectInLog @('(?s)\nThe last page: .*Existing data at the restore location was moved to:\s+C:\\before\\\.n8n\.old\r?\n')
# It was cut off before anything of that data was moved, so this run is the one that gives it the name in the record. It stays there then too.
New-CutOther 'restore-other-cut-before'
$cutBeforeDir = $cutOtherDir.Clone(); $cutBeforeDir.AfterUninstall = $backupsStay
$wasThere = '[^\r\n]*\\restore-other-cut-before\\\.n8n\.old\r?\n'
Test-Case -Name 'restore-other-cut-before' @cutBeforeDir -Record ($cutOther + @{ moved_aside = (Join-Path $work 'restore-other-cut-before\.n8n.old') }) `
    -InstallArgs ($updatesCut + (Set-Answer 'restore-other-cut-before' @($ownNewest, $cutOtherNow)) + $dockerHere) `
    -ExpectInLog @("(?s)would move everything in [^\r\n]*\\restore-other-cut-before\\\.n8n to $wasThere.*$isDone.*$dockerGoes",
        "(?s)\nThe last page: .*Existing data at the restore location was moved to:\s+$wasThere") `
    -ExpectNotInLog @("would delete $wasThere", '== Removing the previous data')
# It was cut off in the middle of that, so the rest of that data is still in the place. It gets another name too.
New-CutOther 'restore-other-cut-part'
$cutPartDir = $cutOtherDir.Clone(); $cutPartDir.PreCreate = $cutPart.PreCreate; $cutPartDir.AfterUninstall = $backupsStay
Test-Case -Name 'restore-other-cut-part' @cutPartDir -Record ($cutOther + @{ moved_aside = 'C:\before\.n8n.old' }) -InstallArgs ($updatesCut + (Set-Answer 'restore-other-cut-part' @($ownNewest, $cutOtherNow)) + $docker[2]) `
    -ExpectInLog @($onlyPart, "(?s)$isDone.*$dockerGoes", $finishesData, ($beforeStays -f 'Docker volume "flows_data"'), ($whatWasThere -f '[^\r\n]*\\restore-other-cut-part\\\.n8n\.old'),
        'Existing data at the restore location was moved to:\s+C:\\before\\\.n8n\.old\r?\n') -ExpectNotInLog ($asksNothing + '== Removing the previous data')
# The file about the move goes with the containers. The data of today can be inside the container only, so Docker is asked about that one, also when
# the record has the n8n of the backup already.
New-FolderBackup 'restore-other-moved-text' $firstTry (Get-Before 'folder')
$afterMove = $dockerNow.Clone(); $afterMove.PreCreate = $ownFiles + 'moved-to-docker.txt'
Test-Case -Name 'restore-other-moved-text' @afterMove -InstallArgs ((Get-Restore 'restore-other-moved-text') + $dockerHere) -ExpectInLog @("(?s)$oldGoes.*docker rm -f -v flows`"\r?\n.*$($wouldDelete -f 'moved-to-docker\.txt')")
Test-Case -Name 'restore-other-finishes-inside' @cutOtherDir -Record $restoredLate -InstallArgs ($updatesCut + (Set-Answer 'restore-other-finishes-inside' @($ownNewest, $cutOtherNow)) + $dockerHere + '/FAKEMOUNT=') `
    -ExpectInLog @("(?s)$oldGoes.*The container flows was not removed because it contains n8n data\.") -UninstallArgs '/FAKEDOCKER=ready' -UninstallIn @('docker-data\.ps1"? -Container "flows" -Volume "flows_data"\r?\n')
# What the page says about such a backup, and when it cannot be restored.
$ofFolder = @{ name = $firstTry; method = 'folder'; before = 'move'; to = '2.50.17' }
$dockerInstall = @{ Title = 'n8n (Docker, port 5685, folder flows)'; Date = '20261221'; Record = $dockerToday.Record }
Test-RestorePage 'restore-page-other-option' @($ofFolder) -Installs @($dockerInstall) `
    -Says @(($isReplaced -f '2\.46\.6 with the install option "npm folder install"'), $goesOn)
$ofAccountThen = @{ name = $firstTry; method = 'global'; before = 'move'; to = '2.50.17' }
$cutInUpdate = @{ Title = $dockerInstall.Title; Date = $dockerInstall.Date; Record = $dockerToday.Record + @{ change = 'update'; change_method = 'docker'; change_from = '2.46.6'; change_to = '2.50.17'; change_backup = $firstTry } }
Test-RestorePage 'restore-page-other-cut-off' @($ofFolder) -Installs @($cutInUpdate) `
    -Says @('(?m)^  The last update was interrupted and must be completed first\. Click Back to complete it\.\s*      Tooltip: This backup uses a different install option: npm folder install\.\s*$') -SaysNot $goesOn

# --- Docker: the sandbox of the n8n Assistant ----------------------------------
# A box on the page "Docker settings" adds it, or /SANDBOX=1. compose.yml has its four parts for everybody, and .env says whether they run.
# n8n is started and checked before it, so the sandbox can never keep n8n from working. The third version in /FAKEHUB= is the newest
# sandbox. /FAKESANDBOX=failed pretends that it does not start, and /FAKESANDBOXMSG="..." is why.
$sandboxHub = '/FAKEHUB=2.50.18;3.6.8;1.21.0'
$withSandbox = @('/METHOD=docker', '/FAKEDOCKER=ready', $sandboxHub, '/SANDBOX=1')
$sandboxBox = '(?m)^  \[{0}\] Install the n8n Assistant sandbox\r?$'
$sandboxAbout = @('', '# n8n Assistant sandbox. To remove it, run the installer, select "Custom install"', '# and this folder, then clear "Install the n8n Assistant sandbox".')
$sandboxSecrets = @('N8N_SANDBOX_SERVICE_API_KEY=a11ce', 'SANDBOX_RUNNER_REGISTRATION_TOKEN=b0b', 'SANDBOX_RUNNER_API_KEYS=ca401', 'SEARXNG_SECRET=da7e')
function Get-SandboxLines([string]$version = '1.20.0', [string]$profiles = 'sandbox', [string]$search = 'http://sandbox-searxng:8080') {
    return $sandboxAbout + @("COMPOSE_PROFILES=$profiles", "N8N_SANDBOX_VERSION=$version", 'N8N_INSTANCE_AI_SANDBOX_ENABLED=true', 'N8N_INSTANCE_AI_SANDBOX_PROVIDER=n8n-sandbox',
        'N8N_SANDBOX_SERVICE_URL=http://sandbox-api:8080') + $sandboxSecrets[0..2] + @("N8N_INSTANCE_AI_SEARXNG_URL=$search", $sandboxSecrets[3])
}
# What Setup writes: the same lines, with secrets of 64 characters. Before is all that has to stand above them.
function Get-NewSandbox([string]$version, [string]$before = '') {
    $lines = Get-SandboxLines $version | ForEach-Object { [regex]::Escape($_) -replace '=(a11ce|b0b|ca401|da7e)$', '=[0-9a-f]{64}' }
    $above = if ($before) { '\s+' + [regex]::Escape($before) } else { '(?:(?!--- end of ).)*?' }
    return "(?s)--- \.env would contain:$above$($lines -join '\r?\n')\s+--- end of"
}
$inSandbox = 'sandbox-certs sandbox-api sandbox-runner-1 sandbox-searxng'
$n8nFirst = 'docker compose up -d n8n runners".*wait-n8n\.ps1'
$thenSandbox = "== Starting the n8n Assistant sandbox\.\.\..*docker compose up -d $inSandbox`".*wait-sandbox\.ps1`" -Compose "
$getsSandbox = 'docker-pull\.ps1" -Sandbox {0} -Answer '
$sandboxGone = "docker rm -f -v {0}-sandbox-certs-1 {0}-sandbox-api-1 {0}-sandbox-runner-1-1 {0}-sandbox-searxng-1`".*docker volume rm {0}_sandbox-tls {0}_sandbox-api-data`""
$sandboxImages = 'docker rmi ghcr\.io/n8n-io/n8n-sandbox-service-api:{0}".*docker rmi ghcr\.io/n8n-io/n8n-sandbox-service-runner-dind:{0}"'
$lastPage = '(?s)\nThe last page: .*'
# (compose.yml and the start script are in the log too, and they name the sandbox.)
$sandboxPulled = 'docker-pull\.ps1" -Sandbox '
$sandboxWaited = 'wait-sandbox\.ps1" -Compose "[^"%]*" -Answer '
$sandboxRuns = 'The n8n Assistant sandbox is running\. Add an AI model in n8n under Settings > Assistant\.'
# The Read me says how to remove it, or how to add it.
$sandboxNotes = '\nn8n ASSISTANT SANDBOX\r?\n-+\r?\n(?:(?!--- end of ).)*'
$howToRemoveIt = $readme + $sandboxNotes + 'Settings\s+>\s+Assistant\.(?:(?!--- end of ).)*code\s+that\s+escapes\s+the\s+sandbox\s+reaches\s+the\s+host(?:(?!--- end of ).)*\nTo remove the sandbox, '
$howToAddIt = $readme + $sandboxNotes + 'The\s+sandbox\s+is\s+not\s+installed\.\s+To\s+install\s+it,\s+run\s+the\s+installer,\s+select\s+"Custom\s+install"\s+and\s+this\s+folder,'

# Off from the start: nothing of it is downloaded, and Docker Compose starts everything that there is.
Test-Case -Name 'sandbox-off' -InstallArgs ($docker[0..1] + $sandboxHub) -StopShortcut `
    -ExpectInLog @(($sandboxBox -f ' '), 'docker compose up -d"',
        '(?s)--- compose\.yml would contain:(?:(?!--- end of ).)*\n  sandbox-certs:\r?\n(?:(?!--- end of ).)*\n  sandbox-api:\r?\n(?:(?!--- end of ).)*\n  sandbox-runner-1:\r?\n(?:(?!--- end of ).)*\n  sandbox-searxng:\r?\n',
        '(?s)--- compose\.yml would contain:(?:(?!--- end of ).)*code that\r?\n  # escapes the sandbox reaches the host', $howToAddIt) `
    -ExpectNotInLog @('To remove the sandbox', $sandboxPulled, '\nCOMPOSE_PROFILES', '\nN8N_SANDBOX_VERSION', 'would write [^\r\n]*\\searxng-settings\.yml', '(?m)^== [^\r\n]*sandbox', 'docker rm', 'GRANIAN', '(?m)^n8n Assistant sandbox: ')
Test-Case -Name 'sandbox-on' -InstallArgs $withSandbox -StopShortcut `
    -ExpectInLog @(($sandboxBox -f 'x'), ("(?s)docker-pull\.ps1`" -Version 3\.6\.8 .*== Downloading the n8n Assistant sandbox\.\.\..*$getsSandbox" -f '1\.21\.0' +
            ".*would write [^\r\n]*\\searxng-settings\.yml.*would write [^\r\n]*\\\.env.*docker volume create n8n_data.*$n8nFirst.*would write [^\r\n]*\\start-n8n\.cmd.*$thenSandbox.*\nDone\."),
        (Get-NewSandbox '1.21.0'), '(?s)searxng-settings\.yml would contain:\s+use_default_settings: true\s+search:\s+formats:\s+- html\s+- json\s',
        ($lastPage + $sandboxRuns), 'n8n Assistant sandbox: Install\r?\n', $howToRemoveIt) `
    -ExpectNotInLog @('docker rm', 'docker volume rm', 'docker rmi', $howToAddIt)
Test-Case -Name 'sandbox-on-2' -InstallArgs ($withSandbox + '/DOCKERVERSION=2') -StopShortcut -ExpectInLog @("(?s)$n8nFirst.*$thenSandbox", (Get-NewSandbox '1.21.0'))
# Docker Hub does not say which sandbox is the newest. A first one can go on with the version that is built in.
Test-Case -Name 'sandbox-hub-silent' -InstallArgs ($docker + @('/SANDBOX=1', '/FAKEHUBMSG="hub.docker.com: timed out"')) -StopShortcut `
    -ExpectInLog @('Warning: The latest version of the sandbox could not be determined\. Version \d+\.\d+\.\d+ is installed instead\. Error: hub\.docker\.com: timed out\.', ($getsSandbox -f '\d+\.\d+\.\d+'))

# It needs Docker and Custom install, and an n8n with an Assistant. What is in the way stands next to the box, and a silent install stops.
$onlyCustom = 'The n8n Assistant sandbox requires a Custom install with Docker\. Add /METHOD=docker\.'
$notAdded = 'The n8n Assistant sandbox cannot be installed\. '
$noAssistant = 'n8n version 2\.30\.1 does not include the n8n Assistant\. n8n version 2\.35\.0 or later is required\.'
Test-Case -Name 'sandbox-express' -InstallArgs $withSandbox[1..3] -ExpectExit 1 -ExpectInLog @($onlyCustom) -ExpectNotInLog @('docker-pull')
Test-Case -Name 'sandbox-folder' -InstallArgs @('/METHOD=folder', '/SANDBOX=1') -ExpectExit 1 -ExpectInLog @($onlyCustom)
Test-Case -Name 'sandbox-too-old' -InstallArgs ($withSandbox + '/DOCKERTAG=2.30.1') -ExpectExit 1 -ExpectInLog @($notAdded + $noAssistant) -ExpectNotInLog @('docker-pull')
Test-Case -Name 'sandbox-too-old-off' -InstallArgs ($docker[0..1] + @($sandboxHub, '/DOCKERTAG=2.30.1')) -StopShortcut -ExpectInLog @('(?m)^  \[-\] Install the n8n Assistant sandbox: ' + $noAssistant + '\r?$') `
    -ExpectNotInLog @($readme + $sandboxNotes)
# (What a word stands for is known after the download. Then n8n is installed without it.)
Test-Case -Name 'sandbox-word-too-old' -InstallArgs ($withSandbox + @('/DOCKERTAG=next', '/FAKENUMBER=2.30.1')) -StopShortcut `
    -ExpectInLog @('docker compose up -d"', ($lastPage + 'The n8n Assistant sandbox was not installed\. ' + $noAssistant)) -ExpectNotInLog @($sandboxPulled, '\nCOMPOSE_PROFILES')

# An n8n that is there gets it later. Its compose.yml can have been changed by hand, and then only that file says whether it has a sandbox.
$inDocker246 = Get-InFolder '2.46.6'
Test-Case -Name 'sandbox-add' -InstallArgs $withSandbox @inDocker246 -StopShortcut -Left @('.env') `
    -ExpectInLog @(("(?s)$getsSandbox" -f '1\.21\.0' + ".*docker compose stop.*$n8nFirst.*$isDone.*$thenSandbox"), ($lastPage + $sandboxRuns),
        (Get-NewSandbox '1.21.0' $newer))
$byHandText = 'compose\.yml was modified and does not include the sandbox\. Setup saves the required services in compose\.new\.yml in the same folder\.'
$ownCompose = Get-InFolder '2.46.6'; $ownCompose.PreCreate = @('compose.yml'); $ownCompose.KeepInFolder = @('compose.yml')
$byHandOnPage = '(?m)^  \[-\] Install the n8n Assistant sandbox: compose\.yml was modified and does not include the sandbox\.\r?\n      Tooltip: Setup saves the required services in compose\.new\.yml in the same folder\.\r?$'
Test-Case -Name 'sandbox-by-hand' -InstallArgs $withSandbox @ownCompose -ExpectExit 1 -ExpectInLog @($notAdded + $byHandText)
Test-Case -Name 'sandbox-by-hand-off' -InstallArgs ($docker[0..1] + $sandboxHub) @ownCompose -StopShortcut -Left @('.env', 'compose.yml') -ExpectInLog @($byHandOnPage) `
    -ExpectNotInLog @($readme + $sandboxNotes)
$otherSandbox = $inDocker246.Clone(); $otherSandbox.DotEnv = New-Settings -added @('N8N_INSTANCE_AI_SANDBOX_ENABLED=true', 'N8N_INSTANCE_AI_SANDBOX_PROVIDER=daytona') -from $dotEnv
Test-Case -Name 'sandbox-another' -InstallArgs $withSandbox @otherSandbox -ExpectExit 1 -ExpectInLog @($notAdded + 'Another sandbox is already configured: daytona')
$otherAddress = $inDocker246.Clone(); $otherAddress.DotEnv = New-Settings -added @('N8N_SANDBOX_SERVICE_URL=http://10.0.0.5:8080') -from $dotEnv
Test-Case -Name 'sandbox-another-address' -InstallArgs $withSandbox @otherAddress -ExpectExit 1 -ExpectInLog @($notAdded + 'Another sandbox is already configured: http://10\.0\.0\.5:8080')

# An update brings the newest sandbox too. Its own data is only what it downloads again, so the old parts go first.
$hasSandbox = Get-InFolder '2.46.6'
$hasSandbox.DotEnv = New-Settings -added (Get-SandboxLines) -from $dotEnv
$to250 = @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.18' }
$noSandboxFile = @{ Left = @('.env') }
Test-Case -Name 'sandbox-update' -InstallArgs ($docker[0..1] + $sandboxHub) @hasSandbox @noSandboxFile -StopShortcut -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines '1.21.0') $dotEnv) } `
    -ExpectInLog @(($sandboxBox -f 'x'), ("(?s)docker-pull\.ps1`" -Version 2\.50\.18 .*$getsSandbox" -f '1\.21\.0' + ".*docker compose stop.*$n8nFirst.*$isDone.*== Starting the n8n Assistant sandbox\.\.\..*$($sandboxGone -f 'flows').*" +
            "docker compose up -d $inSandbox`".*wait-sandbox\.ps1.*$($sandboxImages -f '1\.20\.0')"),
        'Settings preserved\. Only the n8n and sandbox versions were changed in \.env\.', 'n8n Assistant sandbox: Update\r?\n') `
    -ExpectNotInLog @(($lastPage + 'andbox'), 'docker rmi ghcr\.io/searxng')
Test-Case -Name 'sandbox-update-express' -InstallArgs @($docker[1], $sandboxHub) @hasSandbox @noSandboxFile -StopShortcut -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines '1.21.0') $dotEnv) }
# The newest one is there already, so what it has downloaded stays.
Test-Case -Name 'sandbox-update-same' -InstallArgs ($docker[0..1] + '/FAKEHUB=2.50.18;3.6.8;1.20.0') @hasSandbox @noSandboxFile -StopShortcut -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines) $dotEnv) } `
    -ExpectInLog @("(?s)$n8nFirst.*$thenSandbox", 'Settings preserved\. Only the n8n version was changed in \.env\.') -ExpectNotInLog @('docker rm ', 'docker volume rm', 'docker rmi ghcr\.io/n8n-io/n8n-sandbox')
# A version never goes down by itself, and a word that somebody has written stays.
$newerSandbox = $hasSandbox.Clone(); $newerSandbox.DotEnv = New-Settings -added (Get-SandboxLines '1.21.0') -from $dotEnv
Test-Case -Name 'sandbox-update-newer' -InstallArgs ($docker[0..1] + $sandboxHub) @newerSandbox @noSandboxFile -StopShortcut -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines '1.21.0') $dotEnv) } `
    -ExpectInLog @($getsSandbox -f '1\.21\.0')
$wordSandbox = $hasSandbox.Clone(); $wordSandbox.DotEnv = New-Settings -added (Get-SandboxLines 'stable') -from $dotEnv
Test-Case -Name 'sandbox-update-word' -InstallArgs ($docker[0..1] + $sandboxHub) @wordSandbox @noSandboxFile -StopShortcut -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines 'stable') $dotEnv) } `
    -ExpectInLog @(($getsSandbox -f 'stable'), "(?s)$($sandboxGone -f 'flows')")
# Docker Hub does not say it, or the new one cannot be downloaded: the one that is there goes on.
$staysOn = 'The n8n Assistant sandbox was not updated \(installed version: 1\.20\.0\)\. '
Test-Case -Name 'sandbox-update-silent' -InstallArgs ($docker + '/FAKEHUBMSG="hub.docker.com: timed out"') @hasSandbox @noSandboxFile -StopShortcut `
    -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines) $dotEnv) } -ExpectInLog @(($lastPage + $staysOn + 'The latest version could not be determined\. Error: hub\.docker\.com: timed out\.'), "(?s)$n8nFirst.*$thenSandbox") `
    -ExpectNotInLog @('docker rm ', 'docker volume rm')
$pullFails = @('/FAKEFAIL="-Sandbox"', '/FAKETOOLSAID="Error response from daemon: no space left on device"')
Test-Case -Name 'sandbox-update-pull-fails' -InstallArgs ($docker[0..1] + $sandboxHub + $pullFails) -DryRunSwitch '/DRYRUN=fail' @hasSandbox @noSandboxFile -StopShortcut `
    -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines) $dotEnv) } -ExpectInLog @(($lastPage + $staysOn + 'Error response from daemon: no space left on device'), "(?s)$n8nFirst.*$thenSandbox") `
    -ExpectNotInLog @('docker rm ', 'docker volume rm')
# "Repair n8n" makes it anew.
$sameSandbox = @{ have = '2.46.6'; state = 'newest'; newest = '2.46.6' }
Test-Case -Name 'sandbox-repair' -NoDir -First ($docker[0..1] + @('/FAKEHUB=2.46.6;3.6.8;1.20.0', '/DOCKERVERSION=2')) -DotEnv $hasSandbox.DotEnv -StopShortcut -Left $noSandboxFile.Left -ExpectFile @{ '.env' = '' } `
    -InstallArgs (@('/FAKECHOICE=update', '/FAKEHUB=2.46.6;3.6.8;1.20.0') + $allReady + (Set-Answer 'sandbox-repair' @($ownNewest, $sameSandbox))) `
    -ExpectInLog @("(?s)$($getsSandbox -f '1\.20\.0').*$n8nFirst.*== Starting the n8n Assistant sandbox\.\.\..*$($sandboxGone -f 'flows').*docker compose up -d $inSandbox", 'n8n Assistant sandbox: Reinstall\r?\n')

# The first one could not be downloaded, or does not start. n8n is installed all the same, and Start n8n tries the sandbox again.
$notHurt = 'n8n is not affected\. Start n8n retries '
Test-Case -Name 'sandbox-pull-fails' -InstallArgs ($withSandbox + $pullFails) -DryRunSwitch '/DRYRUN=fail' -StopShortcut `
    -ExpectInLog @(($lastPage + 'The n8n Assistant sandbox could not be downloaded\. ' + $notHurt + 'the download\. Error response from daemon: no space left on device'), (Get-NewSandbox '1.21.0'), "(?s)$n8nFirst") `
    -ExpectNotInLog @("up -d $inSandbox", $sandboxWaited, $sandboxRuns)
$sandboxAsks = '\? The n8n Assistant sandbox could not be downloaded\. n8n is not affected\.\s+Resolve the error, then click Try again, or click Skip to continue\.\s+Error response from daemon: no space left on device\.\s+-> {0}\r?\n'
Test-Case -Name 'sandbox-pull-try-again' -InstallArgs ($withSandbox + $pullFails + '/FAKEBUTTONS="Try again"') -DryRunSwitch '/DRYRUN=fail' -StopShortcut `
    -ExpectInLog @("(?s)$($getsSandbox -f '1\.21\.0').*$($sandboxAsks -f 'Try again').*$($getsSandbox -f '1\.21\.0').*$($sandboxAsks -f 'Skip').*$n8nFirst.*\nDone\.")
$sandboxNotYet = $lastPage + 'The n8n Assistant sandbox is not running\. ' + $notHurt + 'the start of the sandbox\. {0}\.\s'
$sandboxLogged = "$n8nSaid $inSandbox"
Test-Case -Name 'sandbox-start-fails' -InstallArgs ($withSandbox + @('/FAKESANDBOX=failed', '/FAKESANDBOXMSG="docker pull: no such host"')) -StopShortcut `
    -ExpectInLog @(($sandboxNotYet -f 'Error: docker pull: no such host'), "(?s)$sandboxWaited.*$sandboxLogged") -ExpectNotInLog @($sandboxRuns)
Test-Case -Name 'sandbox-up-fails' -InstallArgs ($withSandbox + @('/FAKEFAIL="up -d sandbox"', '/FAKETOOLSAID="Error response from daemon: privileged mode is off"')) -DryRunSwitch '/DRYRUN=fail' -StopShortcut `
    -ExpectInLog @(($sandboxNotYet -f 'Error response from daemon: privileged mode is off'), $sandboxLogged) -ExpectNotInLog @($sandboxWaited)

# Clearing the box deletes it, and .env is as it would be without it. Lines of the person stay.
$removed = 'The n8n Assistant sandbox was removed\.'
Test-Case -Name 'sandbox-remove' -InstallArgs ($docker[0..1] + @($sandboxHub, '/SANDBOX=0')) @hasSandbox -StopShortcut -Left @('.env') -ExpectFile @{ '.env' = $newer } `
    -ExpectInLog @(("(?s)docker compose stop.*docker compose up -d`".*$isDone.*== Removing the n8n Assistant sandbox\.\.\..*$($sandboxGone -f 'flows').*$($sandboxImages -f '1\.20\.0').*docker rmi ghcr\.io/searxng/searxng:latest"),
        ($lastPage + $removed), ($sandboxBox -f ' '), 'n8n Assistant sandbox: Remove \(workflows and Assistant conversations are preserved\)\r?\n', $howToAddIt) -ExpectNotInLog @($sandboxPulled, $sandboxWaited)
Test-Case -Name 'sandbox-remove-express' -InstallArgs @($docker[1], $sandboxHub, '/SANDBOX=0') @hasSandbox -StopShortcut -Left @('.env') -ExpectFile @{ '.env' = $newer } -ExpectInLog @($lastPage + $removed)
$ownSearch = 'http://192.168.1.9:8888'
$ownPart = $hasSandbox.Clone(); $ownPart.DotEnv = New-Settings -added ((Get-SandboxLines '1.20.0' 'mine,sandbox' $ownSearch) + 'MY_KEY=stays') -from $dotEnv
Test-Case -Name 'sandbox-remove-own' -InstallArgs ($docker[0..1] + @($sandboxHub, '/SANDBOX=0')) @ownPart -StopShortcut -Left @('.env') `
    -ExpectFile @{ '.env' = (New-Settings $to250 @('COMPOSE_PROFILES=mine', "N8N_INSTANCE_AI_SEARXNG_URL=$ownSearch", 'MY_KEY=stays') $dotEnv) }
$ownProfile = Get-InFolder '2.46.6'; $ownProfile.DotEnv = New-Settings -added 'COMPOSE_PROFILES=mine' -from $dotEnv
Test-Case -Name 'sandbox-add-own' -InstallArgs $withSandbox @ownProfile @noSandboxFile -StopShortcut `
    -ExpectInLog (Get-EnvLines @('COMPOSE_PROFILES=mine,sandbox', 'N8N_SANDBOX_VERSION=1.21.0')) -ExpectNotInLog @('\nCOMPOSE_PROFILES=sandbox')
# An older n8n without an Assistant: the sandbox has nothing to do there.
$to230 = $hasSandbox.Clone(); $to230.Record = $hasSandbox.Record.Clone(); $to230.Record.n8n_version = '2.50.18'
$to230.DotEnv = New-Settings $to250 (Get-SandboxLines) $dotEnv
Test-Case -Name 'sandbox-older-n8n' -InstallArgs ($docker[0..1] + @($sandboxHub, '/DOCKERTAG=2.30.1', '/FAKEANSWER=yes')) @to230 -StopShortcut -Left @('.env') -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.30.1' } -from $dotEnv) } `
    -ExpectInLog @($lastPage + 'The n8n Assistant sandbox was removed\. ' + $noAssistant)
# Somebody has taken the parts out of compose.yml by hand. Then Setup leaves the settings of the sandbox alone.
$cutOut = $ownCompose.Clone(); $cutOut.DotEnv = $hasSandbox.DotEnv
Test-Case -Name 'sandbox-update-by-hand' -InstallArgs @($docker[1], $sandboxHub) @cutOut -StopShortcut -Left @('.env', 'compose.yml') -ExpectFile @{ '.env' = (New-Settings $to250 (Get-SandboxLines) $dotEnv) } `
    -ExpectInLog @('compose\.yml was modified and does not include the sandbox\. The sandbox settings were not changed\.', 'docker compose up -d"') -ExpectNotInLog @($sandboxPulled, $sandboxWaited, '(?m)^== [^\r\n]*sandbox')

# Going back starts the old n8n first, and then the old sandbox. (Only the containers of n8n are made again.)
Test-Case -Name 'sandbox-back' -InstallArgs (@($docker[1], $sandboxHub, '/FAKEDATASIZE=480') + $cannotStart) @hasSandbox @noSandboxFile -ExpectExit 3 `
    -ExpectInLog @(("(?s)== Rolling back to n8n version 2\.46\.6.*$takenAway.*docker compose create n8n runners`".*docker compose up -d n8n runners`".*wait-n8n\.ps1.*docker compose up -d --pull never $inSandbox"),
        (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.18'))) -ExpectNotInLog @('docker rm ', 'docker volume rm', $sandboxWaited, '== Starting the n8n Assistant sandbox')
Test-Case -Name 'sandbox-back-sandbox-fails' -InstallArgs (@($docker[1], $sandboxHub, '/FAKEDATASIZE=480', '/FAKEFAIL="--pull never"', '/FAKETOOLSAID="Error response from daemon: privileged mode is off"') + $cannotStart) `
    @hasSandbox @noSandboxFile -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @('(?s)The last message: Installation failed\r?\n.*The n8n Assistant sandbox is not running\. Start n8n retries the start of the sandbox\. Error response from daemon: privileged mode is off')
# An upgrade to n8n v3 keeps it.
Test-Case -Name 'sandbox-upgrade' -NoDir -First ($first2[0..1] + @($sandboxHub, $first2[3])) -DotEnv $to230.DotEnv -StopShortcut -Left $noSandboxFile.Left `
    -InstallArgs (@('/FAKECHOICE=upgrade', $sandboxHub, '/FAKEDATASIZE=480', '/FAKEANSWER=yes') + $allReady + (Set-Answer 'sandbox-upgrade' @($ownNewest, $newest2))) `
    -ExpectInLog @("(?s)docker-pull\.ps1`" -Version 3\.6\.8 .*$($getsSandbox -f '1\.21\.0').*$n8nFirst.*$isDone.*== Starting the n8n Assistant sandbox\.\.\..*$($sandboxGone -f 'flows')") `
    -ExpectFile @{ '.env' = (New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=3.6.8' } ((Get-SandboxLines '1.21.0') + @($nodesTrue, $codeTime)) $dotEnv) }

# An n8n that moves to Docker can get it at the same time. It is downloaded while the old n8n still runs.
$movesWith = $withSandbox + '/FAKEDATASIZE=480'
Test-Case -Name 'sandbox-move' @inFolderNow -InstallArgs ($movesWith + (New-Found 'sandbox-move' $foundNone)) -StopShortcut `
    -ExpectInLog @(("(?s)docker-pull\.ps1`" -Version 2\.50\.18 .*$getsSandbox" -f '1\.21\.0' + ".*$stopsHere.*would write [^\r\n]*\\searxng-settings\.yml.*docker compose create n8n runners`".*docker update --restart=no n8n`".*" +
            "$n8nFirst.*$($recordMoved -f 'folder').*the migration is complete.*$thenSandbox"), (Get-NewSandbox '1.21.0'), ($lastPage + $sandboxRuns), 'n8n Assistant sandbox: Install\r?\n', $howToRemoveIt) `
    -ExpectNotInLog $noFailure
Test-Case -Name 'sandbox-move-off' @inFolderNow -InstallArgs ($dockerData + (New-Found 'sandbox-move-off' $foundNone)) -StopShortcut -ExpectInLog @(($sandboxBox -f ' '), 'docker compose create"', $howToAddIt) `
    -ExpectNotInLog ($noFailure + @($sandboxPulled, $sandboxWaited, '(?m)^n8n Assistant sandbox: '))
Test-Case -Name 'sandbox-move-fails' @inFolderNow -StopShortcut -InstallArgs ($movesWith + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)$moveMark.*would write [^\r\n]*\\searxng-settings\.yml.*== Rolling back.*$fromDocker", (Get-LastMessage 'Migration failed' ($notMoved -f ''))) -ExpectNotInLog @($sandboxWaited, 'sandbox-certs"', "up -d $inSandbox")
# Its settings can name another sandbox already.
Test-Case -Name 'sandbox-move-other' @stays5678 -InstallArgs ($movesWith + (New-Old 'sandbox-move-other' @{ sandbox = 'http://localhost:8080' })) `
    -ExpectInLog @($notAdded + 'Another sandbox is already configured: http://localhost:8080') -ExpectNotInLog @('docker-pull')
Test-Case -Name 'sandbox-move-other-off' @inFolderNow -StopShortcut -InstallArgs ($dockerData + @((New-Found 'sandbox-move-other-off' $foundNone), (New-Old 'sandbox-move-other-off' @{ sandbox = 'daytona' }))) `
    -ExpectInLog @('(?m)^  \[-\] Install the n8n Assistant sandbox: Another sandbox is already configured: daytona\s*$') -ExpectNotInLog ($noFailure + $sandboxPulled)
# Cut off while it moved: the files of the sandbox go with the others.
$cutWith = $ofCutMove.Clone(); $cutWith.PreCreate = $withStart + @('compose.yml', 'searxng-settings.yml'); $cutWith.KeepInFolder = $cutWith.PreCreate
Test-Case -Name 'sandbox-move-cut' @cutWith -DotEnv $hasSandbox.DotEnv -InstallArgs ($again + @('/FAKENUMBER=2.50.17', '/FAKEDOCKER=ready')) `
    -ExpectInLog @("(?s)$forgets.*$($wouldDelete -f '\.env').*$($wouldDelete -f 'compose\.yml').*$($wouldDelete -f 'searxng-settings\.yml').*(n8n-installer\.ini: )the interrupted migration was removed") -AfterUninstall { param($dir) }

# Another install option takes the folder: the sandbox goes with the old n8n.
$itsParts = $ofCompose + @('searxng-settings.yml', 'searxng-settings.new.yml')
$ofSandbox = @{ Record = $hasSandbox.Record; DotEnv = $hasSandbox.DotEnv; PreCreate = $itsParts; KeepInFolder = $itsParts; AfterUninstall = { param($dir) } }
Test-Case -Name 'sandbox-taken' @ofSandbox -InstallArgs ($takesIt + '/PORT=5700') -ExpectNotInLog @('docker volume rm flows_data', 'The last message: ') `
    -ExpectInLog @("(?s)docker compose stop`".*$newStarts.*$oldGoes.*docker rm -f -v flows`".*docker rm -f -v flows-sandbox-certs-1`".*docker rm -f -v flows-sandbox-searxng-1`".*docker volume rm flows_sandbox-tls`".*$($wouldDelete -f 'searxng-settings\.new\.yml').*$takenOut")
# When the new one does not work out, the old n8n starts again first, and then its sandbox. Nobody waits for a download then.
$bothAgain = "docker compose start n8n runners`".*docker compose up -d --pull never $inSandbox`""
Test-Case -Name 'sandbox-taken-fails' @ofSandbox -InstallArgs ($takesIt + '/FAKEFAIL="npm.cmd"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectInLog @("(?s)== Restarting n8n.*$bothAgain.*$runsAgain") -ExpectNotInLog @($oldGoes, 'docker rm')
Test-Case -Name 'sandbox-backup-fails' @hasSandbox -InstallArgs (@($docker[1], $sandboxHub, '/FAKEDATASIZE=480') + $copyFails) -ExpectExit 3 `
    -ExpectInLog @("(?s)docker compose stop`".*== Restarting n8n\.\.\..*$bothAgain.*No changes were made\. n8n was restarted\.") -ExpectNotInLog @('would write', 'docker compose up -d n8n', 'is not running')
Test-Case -Name 'sandbox-backup-fails-too' @hasSandbox -InstallArgs (@($docker[1], $sandboxHub, '/FAKEDATASIZE=480', '/FAKEFAIL="--pull never"', '/FAKETOOLSAID="Error response from daemon: No such image"') + $copyFails) `
    -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectInLog @('No changes were made\. n8n was restarted\. The n8n Assistant sandbox is not running\. Start n8n retries the start of the sandbox\. Error response from daemon: No such image\.')

# A new sandbox needs room too. The one that is there has it already.
$muchData = '/FAKEDATASIZE=99000000'
$noRoom = 'Setup requires about {0} MB of free disk space, but only \d+ MB are available on this drive\.'
Test-Case -Name 'sandbox-no-room' @inDocker246 -InstallArgs ($withSandbox + $muchData) -ExpectExit 1 -ExpectInLog @($noRoom -f '99006000')
Test-Case -Name 'sandbox-no-room-update' @hasSandbox -InstallArgs @($docker[1], $sandboxHub, $muchData) -ExpectExit 1 -ExpectInLog @($noRoom -f '99003000')

# A backup brings the sandbox back the way it was, with its version, and an n8n that had none gets rid of it.
$itsSandbox = $itsFiles.Clone()
$itsSandbox.'compose.yml' = "# The one of the backup`r`nservices:`r`n  sandbox-api:`r`n"
$itsSandbox.'.env' = New-Settings -added (Get-SandboxLines '1.18.1') -from $dotEnv
$itsSandbox.'searxng-settings.yml' = "use_default_settings: true`r`n# The one of the backup`r`n"
$itsTwoFiles = @{ compose_sha256 = (Get-Sha256 $itsSandbox.'compose.yml'); searxng_sha256 = (Get-Sha256 $itsSandbox.'searxng-settings.yml') }
$sandboxToday = Get-DockerToday '2.50.17'
$sandboxToday.DotEnv = New-Settings @{ 'N8N_VERSION=2.46.6' = 'N8N_VERSION=2.50.17' } (Get-SandboxLines) $dotEnv
$sandboxToday.AfterUninstall = { param($dir) Test-Left $dir '.env', 'backups' }
New-DockerBackup 'restore-sandbox-comes' $itsSandbox -record $itsTwoFiles
Test-Case -Name 'restore-sandbox-comes' @dockerToday -InstallArgs ((Get-Restore 'restore-sandbox-comes') + @($sandboxHub, '/FAKEDATASIZE=480')) `
    -ExpectInLog @("(?s)$dockerGetsOld.*$($getsSandbox -f '1\.18\.1').*would write [^\r\n]*\\searxng-settings\.yml.*$n8nFirst.*$isDone.*$thenSandbox", 'n8n Assistant sandbox: Restore from the backup\r?\n') `
    -ExpectNotInLog @('latest version of the sandbox', 'docker rm -f') -ExpectFile @{ '.env' = $itsSandbox.'.env' }
New-DockerBackup 'restore-sandbox-goes'
Test-Case -Name 'restore-sandbox-goes' @sandboxToday -InstallArgs ((Get-Restore 'restore-sandbox-goes') + @($sandboxHub, '/FAKEDATASIZE=480')) `
    -ExpectInLog @("(?s)docker compose up -d`".*$isDone.*== Removing the n8n Assistant sandbox\.\.\..*$($sandboxGone -f 'flows')", ($lastPage + 'The n8n Assistant sandbox was removed\. The backup does not include it\.'),
        'n8n Assistant sandbox: Remove \(not included in the backup\)') -ExpectNotInLog @($getsSandbox -f '[^ ]*')
New-DockerBackup 'restore-sandbox-other' $itsSandbox -record $itsTwoFiles
Test-Case -Name 'restore-sandbox-other' @sandboxToday -InstallArgs ((Get-Restore 'restore-sandbox-other') + @($sandboxHub, '/FAKEDATASIZE=480')) `
    -ExpectInLog @("(?s)$($getsSandbox -f '1\.18\.1').*$n8nFirst.*$isDone.*$($sandboxGone -f 'flows').*docker compose up -d $inSandbox.*$($sandboxImages -f '1\.20\.0')")

# The uninstaller takes the sandbox away in both cases: there are no workflows in it.
$inParts = '(?s)docker rm -f -v flows-sandbox-certs-1".*docker rm -f -v flows-sandbox-api-1".*docker rm -f -v flows-sandbox-runner-1-1".*docker rm -f -v flows-sandbox-searxng-1".*' +
    ($sandboxImages -f '1\.20\.0') + '.*docker rmi ghcr\.io/searxng/searxng:latest".*docker volume rm flows_sandbox-tls".*docker volume rm flows_sandbox-api-data"'
Test-Case -Name 'sandbox-uninstall-keep' -InstallArgs ($docker[0..1] + $sandboxHub) @hasSandbox -StopShortcut -Left '.env' `
    -UninstallIn @($inParts, ($keptIn + 'Docker volume "flows_data"\s+[^\r\n]*\\\.env\s+' + $carryOn)) -UninstallNotIn @('docker volume rm flows_data', 'not created by Setup')
Test-Case -Name 'sandbox-uninstall-delete' -InstallArgs ($docker[0..1] + $sandboxHub) @hasSandbox -PreCreate @('searxng-settings.new.yml') -StopShortcut -UninstallArgs '/DELETEDATA=1' `
    -UninstallIn @($inParts, 'docker volume rm flows_data"') -UninstallNotIn @('The last window: ', 'not created by Setup')

# How much memory and how many processor cores Docker has stands next to what n8n asks for.
$asksFor = 'Requires 4 GB of memory, 2 CPU cores and 3 GB of disk space\. Available to Docker: '
Test-Case -Name 'sandbox-docker-has' -InstallArgs ($withSandbox + '/FAKEDOCKERHAS=8160437862;8') -StopShortcut -ExpectInLog @(('(?m)^  [^\r\n]*' + $asksFor + '7\.6 GB of memory, 8 CPU cores\.\r?$')) -ExpectNotInLog @('The requirements are not met')
Test-Case -Name 'sandbox-docker-has-less' -InstallArgs ($withSandbox + '/FAKEDOCKERHAS=2061584302;1') -StopShortcut -ExpectInLog @(($asksFor + '1\.9 GB of memory, 1 CPU core\.'), 'The requirements are not met\.', ($lastPage + $sandboxRuns))

# --- the page "Required Components" -------------------------------------------
# It comes after the choice when Docker Desktop is not running or does not respond. It starts Docker Desktop, or waits for it, and goes on by
# itself. In a trial install /FAKEDESKTOPSTART= says how each start goes (after the last one Docker is ready), /FAKECLICK= what the person
# clicks after one that did not work, and /FAKEDESKTOP=new is a Docker Desktop that was never started.
$requires = '(?s)\nThe page "Required Components": The selected {0} requires the following components\.\r?\n  Docker Desktop: {1}\r?\n.*'
$itsWindow = '  If Docker Desktop displays a message, respond to it in the Docker Desktop window\.\r?\n'
$runsScript = '[^\r\n]*\\docker-start\.ps1" -Answer "[^"\r\n]*"\r?\n.*'
$startsDesktop = "== Starting Docker Desktop\.\.\.\r?\n$itsWindow$runsScript"
$waitsForDesktop = "== Waiting for Docker Desktop\.\.\.\r?\n$itsWindow$runsScript"
$isRunning = '  Docker Desktop: Running\r?\n.*'
$tryOrBack = '  Click Try again to continue, or click Back to select another {0}\.\r?\n'
$stopped = '/FAKEDOCKER=stopped'
$noPage = @('Required Components', 'docker-start\.ps1" -Answer')
$inExpress = @($stopped, $docker[2])
$isInstalled = '== Creating the Read me file\.\.\.'         # the last step of a new install
$withRestart = 'docker-start\.ps1" -Answer "[^"\r\n]*" -Restart'
Test-Case -Name 'components-express' -InstallArgs $inExpress -StopShortcut -ExpectNotInLog @($withRestart, 'click Install', 'Accept the license') `
    -ExpectInLog @(($requires -f 'install option', 'Not running') + $startsDesktop + $isRunning + 'Method: docker\s+Port: 5678.*' + $isInstalled)
Test-Case -Name 'components-custom' -InstallArgs ($inExpress + '/METHOD=docker') -StopShortcut `
    -ExpectInLog @(($requires -f 'install option', 'Not running') + $startsDesktop + $isRunning + 'Method: docker\s+Port: 5678.*' + $isInstalled)
Test-Case -Name 'components-none' -InstallArgs $docker -StopShortcut -ExpectNotInLog $noPage
Test-Case -Name 'components-express-without-docker' -InstallArgs ($inExpress + '/FAKECHOICE=express-without-docker') -ExpectInLog @('Method: folder\s+Port: 5678') -ExpectNotInLog $noPage
Test-Case -Name 'components-first-start' -InstallArgs ($inExpress + '/FAKEDESKTOP=new') -StopShortcut -ExpectNotInLog @($itsWindow) `
    -ExpectInLog @("(?s)== Starting Docker Desktop\.\.\.\r?\n  Accept the license agreement in the Docker Desktop window to continue\.\r?\n$runsScript$isRunning$isInstalled")

# What is done with an n8n that is there needs Docker too.
$forDocker2 = @{ NoDir = $true; First = $first2; DotEnv = $env2; StopShortcut = $true; AfterUninstall = $onlyDotEnv }
$isAt2 = @{ have = '2.50.18'; state = 'newest'; newest = '2.50.18' }
Test-Case -Name 'components-update' -NoDir -First $first2 -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv `
    -InstallArgs (@($stopped, '/FAKECHOICE=update', $docker[2]) + $allReady + (Set-Answer 'components-update' @($ownNewest, $update))) `
    -ExpectInLog @(($requires -f 'operation', 'Not running') + $startsDesktop + $isRunning + 'Method: docker\s+Port: 5685.*' + $isDone)
Test-Case -Name 'components-repair' @forDocker2 -InstallArgs (@($stopped, '/FAKECHOICE=update', $docker[2]) + $allReady + (Set-Answer 'components-repair' @($ownNewest, $isAt2))) `
    -ExpectInLog @(($requires -f 'operation', 'Not running') + $startsDesktop + $isRunning + $isDone)
Test-Case -Name 'components-upgrade' @forDocker2 -InstallArgs (@($stopped, '/FAKEANSWER=yes') + (Get-Upgrade 'components-upgrade')) `
    -ExpectInLog @(($requires -f 'operation', 'Not running') + $startsDesktop + $isRunning + 'docker-pull\.ps1" -Version 3\.6\.8 .*' + $isDone)
$chooseMove = @('/FAKECHOICE=move', '/FAKEFOLDERNODE=24.11.0', $docker[2], '/FAKEDATASIZE=480')
Test-Case -Name 'components-move' -NoDir -First @('/METHOD=folder', '/PORT=5690') @inFolder5691 -StopShortcut `
    -InstallArgs (@($stopped) + $chooseMove + $allReady + (Set-Answer 'components-move' @($ownNewest, $update)) + (New-Old 'components-move' @{ port = '5691' }) + (New-Found 'components-move' $foundNone)) `
    -ExpectInLog @(($requires -f 'operation', 'Not running') + $startsDesktop + $isRunning + 'Method: docker\s+Port: 5691.*\nThe last page: Migration Complete')
New-DockerBackup 'components-restore'
Test-Case -Name 'components-restore' @dockerToday -InstallArgs (@($stopped) + (Get-Restore 'components-restore') + $dockerHere) `
    -ExpectInLog @(($requires -f 'operation', 'Not running') + $startsDesktop + $isRunning + $dockerGetsOld + '.*' + $isDone)
# A backup of another install option: Docker is needed for the n8n that it brings back, or for the one of today, which is stopped and backed up first.
New-DockerBackup 'components-restore-docker' $itsFiles $firstTry (Get-Before 'docker' 'restore')
Test-Case -Name 'components-restore-docker' @folderNow -InstallArgs (@($stopped) + (Get-Restore 'components-restore-docker') + $dockerHere) -AfterUninstall $backupsStay `
    -ExpectInLog @(($requires -f 'operation', 'Not running') + $startsDesktop + $isRunning + 'Method: docker.*' + $isDone)
New-FolderBackup 'components-restore-folder' $firstTry (Get-Before 'folder')
Test-Case -Name 'components-restore-folder' @dockerNow -InstallArgs (@($stopped) + (Get-Restore 'components-restore-folder') + $dockerHere) `
    -ExpectInLog @(($requires -f 'operation', 'Not running') + $startsDesktop + $isRunning + 'Method: folder.*docker compose stop.*' + $isDone)

# Docker Desktop is closed, or cannot be started. The page says why, and offers to try again. Cancel ends the waiting.
$wasClosed = '  Docker Desktop: Failed\r?\n  Docker Desktop was closed before it was ready\.{0}\r?\n'
Test-Case -Name 'components-closed' -InstallArgs ($inExpress + '/FAKEDESKTOPSTART=closed') -ExpectExit 1 -ExpectNotInLog @('Method: docker', '(?m)^Message: ') `
    -ExpectInLog @("(?s)$startsDesktop" + ($wasClosed -f '') + ($tryOrBack -f 'install option'))
Test-Case -Name 'components-closed-reason' -InstallArgs ($inExpress + '/FAKEDESKTOPSTART="closed:WSL needs updating"') -ExpectExit 1 `
    -ExpectInLog @(($wasClosed -f ' Error: WSL needs updating\.') + ($tryOrBack -f 'install option'))
Test-Case -Name 'components-closed-update' -NoDir -First $first2 -DotEnv $env2 -StopShortcut -AfterUninstall $onlyDotEnv -ExpectExit 1 `
    -InstallArgs (@($stopped, '/FAKEDESKTOPSTART=closed', '/FAKECHOICE=update', $docker[2]) + $allReady + (Set-Answer 'components-closed-update' @($ownNewest, $isAt2))) `
    -ExpectInLog @(($wasClosed -f '') + ($tryOrBack -f 'operation'))
Test-Case -Name 'components-not-started' -InstallArgs ($inExpress + '/FAKEDESKTOPSTART="failed:Access is denied."') -ExpectExit 1 `
    -ExpectInLog @('  Docker Desktop: Failed\r?\n  Docker Desktop could not be started\. Error: Access is denied\.\r?\n' + ($tryOrBack -f 'install option'))
Test-Case -Name 'components-cancel' -InstallArgs ($inExpress + '/FAKEDESKTOPSTART=canceled') -ExpectExit 1 -ExpectNotInLog @('Docker Desktop: Failed', 'was closed before') `
    -ExpectInLog @("(?s)$startsDesktop  Docker Desktop: Not running\r?\n" + ($tryOrBack -f 'install option'))
Test-Case -Name 'components-try-again' -InstallArgs ($inExpress + @('/FAKEDESKTOPSTART="closed|canceled|"', '/FAKECLICK="Try again|Try again"')) -StopShortcut `
    -ExpectInLog @("(?s)$startsDesktop$($wasClosed -f '').*$startsDesktop  Docker Desktop: Not running\r?\n.*$startsDesktop$isRunning$isInstalled")
# Docker Desktop has started, but Docker cannot be used.
Test-Case -Name 'components-then-failed' -InstallArgs ($inExpress + @('/FAKEDOCKERMSG="the pipe docker_engine was not found"', '/FAKEDOCKERLATER=failed')) -ExpectExit 1 `
    -ExpectInLog @("(?s)$startsDesktop  Docker Desktop: Failed\r?\n  Docker returned an error\. Error: the pipe docker_engine was not found\. Resolve the error, then click Try again\.\r?\n" +
        '  Click Back to select another install option\.\r?\n')
# What the choice still has to ask Docker comes after the start. When that is not possible, the wizard goes back to the choice.
Test-Case -Name 'components-not-possible' -NoDir -First @('/METHOD=folder', '/PORT=5690') @inFolder5691 -ExpectExit 1 -ExpectNotInLog @('docker-pull') `
    -InstallArgs (@($stopped) + $chooseMove + $allReady + (Set-Answer 'components-not-possible' @($ownNewest, $update)) + (New-Old 'components-not-possible' @{ state = 'error'; problem = 'The settings of this n8n have no end.' })) `
    -ExpectInLog @("(?s)$startsDesktop$isRunning" + $cannotMove + 'The settings of this n8n have no end\.')

# Docker Desktop does not respond. Setup waits, and has a button that restarts it, with a question.
$noResponse = @('/FAKEDOCKER=timeout', $docker[2])
$asksRestart = '\? Running containers are stopped\.\s+Do you want to restart Docker Desktop\?\s+-> {0}\r?\n.*'
$restarts = "== Restarting Docker Desktop\.\.\.\r?\n$itsWindow" + '[^\r\n]*\\docker-start\.ps1" -Answer "[^"\r\n]*" -Restart\r?\n.*'
Test-Case -Name 'components-wait' -InstallArgs $noResponse -StopShortcut -ExpectNotInLog @($withRestart) `
    -ExpectInLog @(($requires -f 'install option', 'Not responding') + $waitsForDesktop + $isRunning + $isInstalled)
Test-Case -Name 'components-wait-cancel' -InstallArgs ($noResponse + '/FAKEDESKTOPSTART=canceled') -ExpectExit 1 -ExpectInLog @("(?s)$waitsForDesktop  Docker Desktop: Not responding\r?\n" + ($tryOrBack -f 'install option'))
Test-Case -Name 'components-restart' -InstallArgs ($noResponse + @('/FAKEDESKTOPSTART="restart|"', '/FAKEANSWER=yes')) -StopShortcut `
    -ExpectInLog @("(?s)$waitsForDesktop" + ($asksRestart -f 1) + $restarts + $isRunning + $isInstalled)
Test-Case -Name 'components-restart-no' -InstallArgs ($noResponse + @('/FAKEDESKTOPSTART="restart|"', '/FAKEANSWER=no')) -StopShortcut -ExpectNotInLog @($withRestart, 'Restarting Docker Desktop') `
    -ExpectInLog @("(?s)$waitsForDesktop" + ($asksRestart -f 0) + $isRunning + $isInstalled)

# Docker Desktop uses Windows containers. Setup asks, and switches it. An older one has no command for that, and is updated first, after another
# question: here one that is installed for all users.
$windowsNow = @('/FAKEDOCKER=windows', $docker[2]) + $allReady
$asksSwitch = '\? Docker Desktop is using Windows containers\. n8n requires Linux containers\.\s+Windows containers cannot be used until you switch back in Docker Desktop\.\s+' +
    'Do you want to switch to Linux containers\?\s+-> {0}\r?\n.*'
$switches = "  Docker Desktop: Switching\r?\n.*== Switching Docker Desktop to Linux containers\.\.\.\r?\n$itsWindow" + '[^\r\n]*\\docker-start\.ps1" -Answer "[^"\r\n]*" -Linux\r?\n.*'
$asksUpdate = '\? This version of Docker Desktop {0}\.\s+{1}\s+Do you want to update Docker Desktop\?\s+-> {2}\r?\n.*'
$noSwitch = 'cannot be switched to Linux containers by Setup'
$noCompose = 'does not include Docker Compose, which n8n requires'
$downloads = '  Docker Desktop: Downloading\r?\n.*== Downloading Docker Desktop\.\.\.\r?\n[^=]*Downloading https://desktop\.docker\.com/win/main/amd64/Docker%20Desktop%20Installer\.exe\r?\n.*'
$verifies = '== Verifying the download\.\.\.\r?\n.*'
$updates = '  Docker Desktop: Updating\r?\n.*== Updating Docker Desktop\.\.\.\r?\n.*'
Test-Case -Name 'desktop-switch' -InstallArgs ($windowsNow + '/FAKEANSWER=yes') -StopShortcut `
    -ExpectInLog @(($requires -f 'install option', 'Windows containers') + ($asksSwitch -f 1) + $switches + $isRunning + $isInstalled)
Test-Case -Name 'desktop-switch-no' -InstallArgs ($windowsNow + '/FAKEANSWER=no') -ExpectExit 1 -ExpectNotInLog @('-Linux', 'Try again', 'Method: docker') `
    -ExpectInLog @("(?s)$($asksSwitch -f 0)  Docker Desktop: Windows containers\r?\n")
Test-Case -Name 'desktop-switch-old' -InstallArgs ($windowsNow + @('/FAKEDOCKERLATER="|windows|"', '/FAKEDESKTOPSTART="unknown|"', '/FAKEADMIN=', '/FAKEANSWER=yes;yes;no')) -StopShortcut `
    -ExpectNotInLog @("(?s)$switches$($asksSwitch -f 1)") -ExpectInLog @("(?s)$switches" + ($asksUpdate -f $noSwitch, 'Running containers are stopped during the update\. Administrator rights are required\.', 1) +
        $downloads + $verifies + $updates + 'as administrator: "[^"\r\n]*\\Docker Desktop Installer\.exe" install --quiet --disable-analytics\r?\n.*' + $startsDesktop + '.*' + $switches + $isRunning + $isInstalled)
# It has no Docker Compose. The one of the current user is updated without administrator rights, but not a WSL2 that is too old for the new one.
Test-Case -Name 'desktop-update-old' -InstallArgs (@('/FAKEDOCKER=nocompose', '/FAKEDESKTOP=user', $docker[2], '/FAKESYSTEM=wsl=2.0.9', '/FAKEADMIN=', '/FAKEANSWER=yes') + $allReady) -StopShortcut `
    -ExpectInLog @(($requires -f 'install option', 'Update required') + ($asksUpdate -f $noCompose, 'WSL2 is updated as well\. Running containers and Linux programs are stopped during the update\. Administrator rights are required\.', 1) +
        '== Updating WSL2\.\.\.\r?\n.*' + $downloads + $verifies + $updates + 'Docker Desktop Installer\.exe"? install --user --quiet --disable-analytics\r?\n.*' + $startsDesktop + $isRunning + $isInstalled)
Test-Case -Name 'desktop-update-in-vain' -InstallArgs (@('/FAKEDOCKER=nocompose', $docker[2], '/FAKEDOCKERLATER="|nocompose"', '/FAKEADMIN=', '/FAKEANSWER=yes') + $allReady) -ExpectExit 1 `
    -ExpectInLog @("(?s)$updates.*$startsDesktop.*  Docker Desktop: Update required\r?\n" + '  Docker Compose is still missing\. Uninstall Docker Desktop in Windows Settings, then click Try again\.\r?\n')

# Docker Desktop is not installed. The page waits for a click on Install, which every trial install does by itself. Then Setup downloads Docker
# Desktop, looks who has signed it, installs it for this account, and starts it. /FAKEDOWNLOAD= is for the download (canceled = a click on
# Cancel), /FAKESIGNATURE="<message>|" for the signature, and /FAKEDESKTOPSETUP="5|listed|" for Docker's installer: an exit code with nothing
# installed, or listed = Windows has it in its list, but the files are missing.
$noDesktopYet = @('/FAKEDOCKER=missing', $docker[2]) + $allReady
$license = '  Docker Desktop displays its license agreement at the first start\.' + $tip + 'Docker Desktop is free for personal use, education, non-commercial open source projects and ' +
    'businesses with fewer than 250 employees and less than \$10 million in annual revenue\.\r?\n'
$clickInstall = '  Click Install to install the components, or click Back to select another {0}\.\r?\n.*'
$needsDesktop = '(?s)\nThe page "Required Components": The selected {0} requires the following components\.\r?\n  Docker Desktop: Not installed\r?\n' + $license + $clickInstall
$installs = '  Docker Desktop: Installing\r?\n.*== Installing Docker Desktop\.\.\.\r?\n.*\\Docker Desktop Installer\.exe"? install --user --quiet --disable-analytics\r?\n.*'
$firstStart = "== Starting Docker Desktop\.\.\.\r?\n  Accept the license agreement in the Docker Desktop window to continue\.\r?\n$runsScript"
$getsIt = $downloads + $verifies + $installs + '  Docker Desktop: Installed\r?\n.*' + $firstStart + $isRunning
$tryOnlyBack = '  Click Back to select another {0}\.\r?\n'
$neverAccepts = @('accept-license', 'docker\.com/products')
Test-Case -Name 'desktop-express' -InstallArgs $noDesktopYet -StopShortcut -ExpectNotInLog ($neverAccepts + 'Download size') `
    -ExpectInLog @(($needsDesktop -f 'install option') + $getsIt + 'Method: docker\s+Port: 5678.*' + $isInstalled)
Test-Case -Name 'desktop-custom' -InstallArgs ($noDesktopYet + '/METHOD=docker') -StopShortcut -ExpectInLog @(($needsDesktop -f 'install option') + $getsIt + 'Method: docker.*' + $isInstalled)
Test-Case -Name 'desktop-not-chosen' -InstallArgs ($noDesktopYet + '/FAKECHOICE=express-without-docker') -ExpectInLog @('Method: folder\s+Port: 5678') -ExpectNotInLog @('Required Components', 'Docker Desktop Installer\.exe"? install')
Test-Case -Name 'desktop-little-memory' -InstallArgs ($noDesktopYet + '/FAKESYSTEM=memory=4') -ExpectInLog @('Method: folder\s+Port: 5678') -ExpectNotInLog @('Required Components')
Test-Case -Name 'desktop-little-memory-chosen' -InstallArgs ($noDesktopYet + @('/FAKESYSTEM=memory=4', '/FAKECHOICE=express-with-docker')) -StopShortcut `
    -ExpectInLog @(($needsDesktop -f 'install option') + $getsIt + 'Method: docker\s+Port: 5678.*' + $isInstalled)
Test-Case -Name 'desktop-update' -NoDir -First $first2 -DotEnv (New-Settings -from $dotEnv) -StopShortcut -AfterUninstall $onlyDotEnv `
    -InstallArgs (@('/FAKECHOICE=update') + $noDesktopYet + (Set-Answer 'desktop-update' @($ownNewest, $update))) `
    -ExpectInLog @(($needsDesktop -f 'operation') + $getsIt + 'Method: docker\s+Port: 5685.*' + $isDone)
Test-Case -Name 'desktop-repair' @forDocker2 -InstallArgs (@('/FAKECHOICE=update') + $noDesktopYet + (Set-Answer 'desktop-repair' @($ownNewest, $isAt2))) `
    -ExpectInLog @(($needsDesktop -f 'operation') + $getsIt + $isDone)
Test-Case -Name 'desktop-upgrade' @forDocker2 -InstallArgs (@('/FAKEDOCKER=missing', '/FAKEANSWER=yes') + (Get-Upgrade 'desktop-upgrade')) `
    -ExpectInLog @(($needsDesktop -f 'operation') + $getsIt + 'docker-pull\.ps1" -Version 3\.6\.8 .*' + $isDone)
Test-Case -Name 'desktop-move' -NoDir -First @('/METHOD=folder', '/PORT=5690') @inFolder5691 -StopShortcut `
    -InstallArgs (@('/FAKEDOCKER=missing') + $chooseMove + $allReady + (Set-Answer 'desktop-move' @($ownNewest, $update)) + (New-Old 'desktop-move' @{ port = '5691' }) + (New-Found 'desktop-move' $foundNone)) `
    -ExpectInLog @(($needsDesktop -f 'operation') + $getsIt + 'Method: docker\s+Port: 5691.*\nThe last page: Migration Complete')
New-DockerBackup 'desktop-restore'
Test-Case -Name 'desktop-restore' @dockerToday -InstallArgs (@('/FAKEDOCKER=missing') + (Get-Restore 'desktop-restore') + $dockerHere) `
    -ExpectInLog @(($needsDesktop -f 'operation') + $getsIt + $dockerGetsOld + '.*' + $isDone)
# How large the download is comes from the check of the first page. Without an answer the page does not say it, and the log says why.
Test-Case -Name 'desktop-size' -InstallArgs ($noDesktopYet + (Set-Answer 'desktop-size' @($ownNewest) @{ size = '641728512' })) -StopShortcut `
    -ExpectInLog @('  Docker Desktop: Not installed\r?\n  Download size: 612 MB\r?\n' + $license)
Test-Case -Name 'desktop-size-unknown' -InstallArgs ($noDesktopYet + (Set-Answer 'desktop-size-unknown' @($ownNewest) @{ problem = 'desktop.docker.com: The remote name could not be resolved.' })) -StopShortcut `
    -ExpectNotInLog @('Download size: ') -ExpectInLog @('The size of the download could not be determined\. Error: desktop\.docker\.com: The remote name could not be resolved\.')

# What can go wrong. The page says what, and offers to try again. A file that is there and right is not downloaded again.
$failed = '  Docker Desktop: Failed\r?\n  '
$notSigned = $failed + 'The downloaded file is not signed by Docker\. Click Try again to download it again\. Error: The file has no digital signature\.\r?\n' + ($tryOnlyBack -f 'install option')
$noInstaller = 'Docker Desktop Installer\.exe"? install'
Test-Case -Name 'desktop-not-signed' -InstallArgs ($noDesktopYet + '/FAKESIGNATURE="The file has no digital signature."') -ExpectExit 1 -ExpectNotInLog @($noInstaller, 'Method: docker') -ExpectInLog @("(?s)$downloads$verifies$notSigned")
Test-Case -Name 'desktop-not-signed-again' -InstallArgs ($noDesktopYet + @('/FAKESIGNATURE="The file has no digital signature.|"', '/FAKECLICK="Try again"')) -StopShortcut `
    -ExpectInLog @("(?s)$downloads$verifies$notSigned.*$getsIt$isInstalled")
$notInstalled = $failed + 'Docker Desktop could not be installed\. Installer log: [^\r\n]*\\Docker\\install-log\.txt Error: Docker Desktop Installer failed with exit code 5\.\r?\n' + ($tryOrBack -f 'install option')
Test-Case -Name 'desktop-failed' -InstallArgs ($noDesktopYet + '/FAKEDESKTOPSETUP=5') -ExpectExit 1 -ExpectNotInLog @('Starting Docker Desktop') -ExpectInLog @("(?s)$installs$notInstalled")
Test-Case -Name 'desktop-failed-again' -InstallArgs ($noDesktopYet + @('/FAKEDESKTOPSETUP="5|"', '/FAKECLICK="Try again"')) -StopShortcut -ExpectNotInLog @("(?s)$downloads$downloads") `
    -ExpectInLog @("(?s)$downloads$verifies$installs$notInstalled.*$installs  Docker Desktop: Installed\r?\n.*$firstStart$isRunning$isInstalled")
Test-Case -Name 'desktop-leftover-key' -InstallArgs ($noDesktopYet + '/FAKEDESKTOPSETUP=listed') -ExpectExit 1 -ExpectNotInLog @('could not be installed') `
    -ExpectInLog @("(?s)$installs$failed" + 'Docker Desktop is listed as installed, but its files are missing\. Uninstall Docker Desktop in Windows Settings, then click Try again\.\r?\n' + ($tryOnlyBack -f 'install option'))
Test-Case -Name 'desktop-failed-update' @forDocker2 -ExpectExit 1 -InstallArgs (@('/FAKEDESKTOPSETUP=5', '/FAKECHOICE=update') + $noDesktopYet + (Set-Answer 'desktop-failed-update' @($ownNewest, $isAt2))) `
    -ExpectInLog @("(?s)$installs$failed" + 'Docker Desktop could not be installed\..*' + ($tryOrBack -f 'operation'))
$noFile = 'Download failed: 404 Not Found'
Test-Case -Name 'desktop-download-fails' -InstallArgs ($noDesktopYet + "/FAKEDOWNLOAD=`"$noFile`"") -ExpectExit 1 -ExpectNotInLog @('-> Cancel', 'run Setup again', 'Verifying the download') `
    -ExpectInLog @("(?s)$downloads$failed" + 'The download failed: https://desktop\.docker\.com/[^\r\n]*\.exe Check the internet connection, then click Try again\. Error: 404 Not Found\.\r?\n' + ($tryOnlyBack -f 'install option'))
Test-Case -Name 'desktop-download-fails-again' -InstallArgs ($noDesktopYet + @("/FAKEDOWNLOAD=`"$noFile|`"", '/FAKECLICK="Try again"')) -StopShortcut -ExpectInLog @("(?s)$downloads$failed.*$getsIt$isInstalled")
Test-Case -Name 'desktop-download-canceled' -InstallArgs ($noDesktopYet + '/FAKEDOWNLOAD=canceled') -ExpectExit 1 -ExpectNotInLog @('Docker Desktop: Failed', 'The download failed', 'Verifying the download') `
    -ExpectInLog @("(?s)$downloads  Docker Desktop: Not installed\r?\n" + ($tryOrBack -f 'install option'))
Test-Case -Name 'desktop-download-canceled-again' -InstallArgs ($noDesktopYet + @('/FAKEDOWNLOAD="canceled|"', '/FAKECLICK="Try again"')) -StopShortcut -ExpectInLog @("(?s)$downloads  Docker Desktop: Not installed\r?\n.*$getsIt$isInstalled")
# It is installed, and then it does not start. Trying again only starts it.
Test-Case -Name 'desktop-then-closed' -InstallArgs ($noDesktopYet + @('/FAKEDESKTOPSTART="closed|"', '/FAKECLICK="Try again"')) -StopShortcut -ExpectNotInLog @("(?s)$downloads$downloads", "(?s)$installs$installs") `
    -ExpectInLog @("(?s)$installs$firstStart$($wasClosed -f '').*$firstStart$isRunning$isInstalled")

# Docker Desktop needs WSL2. One that is missing is installed first, with one prompt for administrator rights, and then Windows has to be restarted.
$noWslYet = @('/FAKEDOCKER=missing', $docker[2], '/FAKENODE=24.11.0', '/FAKEWSLEXE=missing')
$needsBoth = '(?s)\nThe page "Required Components": The selected install option requires the following components\.\r?\n  WSL2: Not installed\r?\n  Docker Desktop: Not installed\r?\n' +
    '  Installing WSL2 requires administrator rights and a restart of Windows\.\r?\n' + $license + ($clickInstall -f 'install option')
$installsWsl = '  WSL2: Installing\r?\n.*== Installing WSL2\.\.\.\r?\n.*\(dry run\) as administrator: \(wsl\.exe --install --no-distribution \|\| wsl\.exe --install --no-distribution --web-download \|\| ' +
    '\(dism\.exe /online /enable-feature /featurename:Microsoft-Windows-Subsystem-Linux /all /norestart & dism\.exe /online /enable-feature /featurename:VirtualMachinePlatform /all /norestart\)\)\r?\n.*'
$noDownload = @('Downloading Docker Desktop')
# Setup writes down what was chosen, and goes on after the restart. (Two starts of Setup after each other cannot be tried in here.)
$asksForRestart = '  WSL2: Restart required\r?\n.*continue\.ini: mode={0}\r?\n.*continue\.ini: method={1}\r?\n.*at the next sign-in: "[^"\r\n]*\.exe" /CONTINUE\r?\n' +
    '\? WSL2 has been installed\. A restart of Windows is required to complete the installation\.\s+Save your work and close all programs first\. ' +
    'After the restart, Setup continues when you sign in\.\s+Do you want to restart Windows now\?\s+-> {2}\r?\n'
$restartsWindows = '\(dry run\) would run: [^\r\n]*\\shutdown\.exe /r /t 0'
Test-Case -Name 'desktop-needs-wsl' -InstallArgs ($noWslYet + '/FAKEADMIN=') -ExpectExit 1 -ExpectNotInLog ($noDownload + $restartsWindows) `
    -ExpectInLog @($needsBoth + $installsWsl + ($asksForRestart -f 'express', 'docker', 0))
Test-Case -Name 'desktop-needs-wsl-restart' -InstallArgs ($noWslYet + @('/FAKEADMIN=', '/FAKEANSWER=yes')) -ExpectExit 1 -ExpectNotInLog $noDownload `
    -ExpectInLog @("(?s)$installsWsl" + ($asksForRestart -f 'express', 'docker', 1) + ".*$restartsWindows")
# The same for the install option WSL2. A silent install does it only as administrator, and does not ask.
$onlyWsl = @('/METHOD=wsl', '/FAKENODE=24.11.0', '/FAKEWSLEXE=missing', '/FAKEADMIN=')
Test-Case -Name 'wsl-missing' -InstallArgs $onlyWsl -ExpectExit 1 -ExpectNotInLog @('  Docker Desktop: ') -ExpectInLog @(("(?s)  WSL2: Not installed\r?\n.*$installsWsl" + ($asksForRestart -f 'custom', 'wsl', 0)))
Test-Case -Name 'wsl-missing-silent' -InstallArgs ($onlyWsl + '/FAKESILENT=admin') -ExpectExit 1 -ExpectNotInLog @('restart Windows now', 'continue\.ini') `
    -ExpectInLog @("(?s)$installsWsl  WSL2: Restart required\r?\n.*Message: WSL2 has been installed\. Restart Windows, then run Setup again\.")
# dism says 3010 when it has worked and Windows has to be restarted.
Test-Case -Name 'desktop-needs-wsl-3010' -InstallArgs ($noWslYet + '/FAKEADMIN=3010') -ExpectExit 1 -ExpectNotInLog $noDownload -ExpectInLog @("(?s)$installsWsl  WSL2: Restart required\r?\n")
Test-Case -Name 'desktop-needs-wsl-declined' -InstallArgs ($noWslYet + '/FAKEADMIN=no') -ExpectExit 1 -ExpectNotInLog $noDownload `
    -ExpectInLog @("(?s)$installsWsl  WSL2: Failed\r?\n" + '  WSL2 was not installed because administrator rights were not granted\. Click Try again, then click Yes when Windows prompts for permission\.\r?\n' + ($tryOnlyBack -f 'install option'))
Test-Case -Name 'desktop-needs-wsl-failed' -InstallArgs ($noWslYet + @('/FAKEADMIN=1', '/FAKEADMINMSG="Error: 0x800f0954"')) -ExpectExit 1 -ExpectNotInLog $noDownload `
    -ExpectInLog @("(?s)$installsWsl  WSL2: Failed\r?\n" + '  WSL2 could not be installed\. Error: 0x800f0954\.\r?\n' + ($tryOrBack -f 'install option'))
# One that is too old is updated. That needs no restart.
$needsNewerWsl = '(?s)  WSL2: Update required\r?\n  Docker Desktop: Not installed\r?\n  Updating WSL2 requires administrator rights\. All running Linux programs are closed\.\r?\n' + $license + ($clickInstall -f 'install option')
$updatesWsl = '  WSL2: Updating\r?\n.*== Updating WSL2\.\.\.\r?\n.*\(dry run\) as administrator: \(wsl\.exe --update\)\r?\n.*'
foreach ($version in '2.0.9', 'inbox') {
    Test-Case -Name "desktop-needs-newer-wsl-$version" -InstallArgs ($noDesktopYet + @("/FAKESYSTEM=wsl=$version", '/FAKEADMIN=')) -StopShortcut `
        -ExpectInLog @($needsNewerWsl + $updatesWsl + '  WSL2: Installed\r?\n.*' + $getsIt + $isInstalled) -ExpectNotInLog @('restart of Windows')
}
Test-Case -Name 'desktop-needs-newer-wsl-declined' -InstallArgs ($noDesktopYet + @('/FAKESYSTEM=wsl=2.0.9', '/FAKEADMIN=no')) -ExpectExit 1 -ExpectNotInLog $noDownload `
    -ExpectInLog @("(?s)$updatesWsl  WSL2: Failed\r?\n" + '  WSL2 was not updated because administrator rights were not granted\. Click Try again, then click Yes when Windows prompts for permission\.\r?\n' + ($tryOnlyBack -f 'install option'))
Test-Case -Name 'desktop-wsl-new-enough' -InstallArgs ($noDesktopYet + '/FAKESYSTEM=wsl=2.1.5') -StopShortcut -ExpectNotInLog @('  WSL2: ') -ExpectInLog @(($needsDesktop -f 'install option') + $getsIt)

# --- a Linux distribution that uses WSL1 ---
# Setup converts it to WSL2 when the user wants that, after the click on Install and with a backup first. (/FAKEWSLSIZE= says how many MB there are in the
# distribution each time, and /FAKEWSLCONVERT= how each conversion ends.) n8n is not one of the programs that are just closed.
$asksToConvert = '\? Debian uses WSL1, which is slow and unreliable with n8n\.\s+Setup can {0}convert Debian to WSL2 during the installation\. ' +
    'All {1} are closed, and a backup is created first\. This may take several minutes\.\s+-> Convert to WSL2\r?\n'
$ofDebian = 'Debian-\d{8}-\d{6}\.tar'
$exportsDebian = '== Calculating the size of Debian\.\.\.\r?\n.*would ask: [^\r\n]*wsl\.exe -d Debian -u root --exec sh -c "[^"]*du -skx / [^"]*"\r?\n.*' +
    '== Backing up Debian \(this may take several minutes\)\.\.\.\r?\n.*wsl\.exe --terminate Debian\r?\n.*wsl\.exe --export Debian ' + $ofDebian + '\r?\n.*'
$convertsDebian = '== Converting Debian to WSL2 \(this may take several minutes\)\.\.\.\r?\n.*wsl\.exe --set-version Debian 2\r?\n.*' +
    '== Verifying Debian\.\.\.\r?\n.*wsl\.exe -d Debian --exec sh -c "[^"]*id -un"\r?\n.*'
$dropsBackup = "would delete [^\r\n]*\\n8n-installer\\$ofDebian\r?\n.*"
$notConverted = '\? Debian could not be converted to WSL2{0}\.\s+{1}\s+Error: {2}\s+-> {3}\r?\n.*'
Test-Case -Name 'wsl1-convert' -InstallArgs ($againInLinux + @('/WSLDISTRO=Debian', '/FAKEWSLRUNS=/usr/bin/n8n', '/FAKESYSTEM=wsl=inbox', '/FAKEADMIN=', '/FAKEBUTTONS="Convert to WSL2"')) `
    -Record $inDebian -StopShortcut -Settings (New-Settings @{ 'set "N8N_LISTEN=0.0.0.0"' = 'set "N8N_LISTEN=127.0.0.1"' } @() $wslSettings) `
    -ExpectInLog @(($asksToConvert -f 'update WSL2 \(administrator rights required\) and ', 'running Linux programs'),
        '(?m)^Linux distribution:\r?\n      Debian\r?\n      Is converted from WSL1 to WSL2 \(a backup is created first\)\r?\n      Update WSL2 \(administrator rights required\)\r?$',
        ("(?s)\nInstall option:.*$(Get-LinuxSearch 'Debian' '/usr/bin' 'kill -9 ').*as administrator: \(wsl\.exe --update\)\r?\n.*$exportsDebian$convertsDebian$dropsBackup" +
            "Debian was converted to WSL2\. The backup was deleted\.\r?\n.*npm install -g n8n@2 ")) `
    -ExpectNotInLog @('Warning: Debian uses WSL1') -ExpectFile @{ 'n8n-env.cmd' = (New-Settings -from $wslSettings) }
# There is not enough room, then the conversion fails, and then the distribution cannot be started any more. Its backup becomes a new one.
Test-Case -Name 'wsl1-fails' -StopShortcut `
    -InstallArgs @('/METHOD=wsl', '/FAKEWSL=Debian|1|Stopped', '/FAKEWSLSIZE="90000000|800"', '/FAKEBUTTONS="Convert to WSL2;Try again;Try again;Restore the backup"',
        '/FAKEWSLCONVERT="failed:The operation could not be started.|broken:The virtual disk could not be attached."') `
    -ExpectInLog @(('(?s)' + ($asksToConvert -f '', 'programs in Debian') +
            '.*' + ($notConverted -f '', 'Free up disk space, then click Try again\.', 'Not enough disk space on C: \(required: 180000000 MB, available: \d+ MB\)\.', 'Try again') +
            $exportsDebian + $convertsDebian + $dropsBackup + ($notConverted -f '', 'The distribution was not changed\.', 'The operation could not be started\.', 'Try again') +
            $exportsDebian + $convertsDebian + ($notConverted -f ' and cannot be started', ('Setup can restore the backup as a new distribution, "Debian-restored", ' +
                    'and install n8n in it\. Debian is not changed\.'), 'The virtual disk could not be attached\.', 'Restore the backup') +
            "== Restoring the backup of Debian \(this may take several minutes\)\.\.\.\r?\n.*wsl\.exe --import Debian-restored Debian-restored $ofDebian --version 2\r?\n.*" +
            'wsl\.exe -d Debian-restored -u root --exec sh -c "exec </dev/null; cd /; [^"]* u=''ken''; [^"]*; echo user=\$u"\r?\n.*wsl\.exe --terminate Debian-restored\r?\n.*' +
            'wsl\.exe -d Debian-restored --exec sh -c "[^"]*id -un"\r?\n.*The backup of Debian was restored as "Debian-restored"\.\r?\n.*' +
            'wsl\.exe -d Debian-restored -u root --exec sh -c "[^"]*npm install -g n8n@2 '),
        ($lastPage + "n8n was installed in `"Debian-restored`"\. Backup of Debian: [^\r\n]*\\n8n-installer\\$ofDebian\r?\n"))
# This computer has no WSL2 yet. The question comes before the page "Required Components", because Windows has to be restarted.
Test-Case -Name 'wsl1-needs-wsl2' -InstallArgs @('/METHOD=wsl', '/FAKEWSL=Debian|1|Stopped', '/FAKESYSTEM=platform=no', '/FAKEADMIN=', '/FAKEANSWER=yes;no') -ExpectExit 1 `
    -ExpectInLog @('(?s)\? The installed Linux distributions use WSL1, which is slow and unreliable with n8n\.\s+Installing WSL2 requires administrator rights and a restart of Windows\.\s+' +
        'Do you want to install WSL2\?\s+-> 1\r?\n.*' + $installsWsl + ($asksForRestart -f 'custom', 'wsl', 0))

# WSL2 does not respond. Setup waits for it on the same page, with a button that restarts it. (/FAKEWSLWAIT= says how each wait ends.)
$noWslAnswer = '/FAKEWSLMSG="timeout|No response within 15 seconds."'
$waitsForWsl = '(?s)\nThe page "Required Components": The selected {0} requires the following components\.\r?\n  WSL2: Not responding\r?\n.*== Waiting for WSL2\.\.\.\r?\n.*'
$asksRestartWsl = '\? All running Linux programs{0}\s+Do you want to restart WSL2\?\s+-> {1}\r?\n'
$restartsLinux = '  WSL2: Restarting\r?\n.*== Restarting WSL2\.\.\.\r?\n[^\r\n]*wsl\.exe --shutdown\r?\n'
Test-Case -Name 'wsl-respond-restart' -StopShortcut -InstallArgs @('/METHOD=wsl', '/WSLDISTRO=Ubuntu', $fakeWsl, $noWslAnswer, '/FAKEDOCKER=missing', '/FAKEWSLWAIT="restart|restart"', '/FAKEANSWER=no;yes') `
    -ExpectInLog @(($waitsForWsl -f 'install option') + ($asksRestartWsl -f ' are closed\.', 0) + ($asksRestartWsl -f ' are closed\.', 1) + "$restartsLinux.*  WSL2: Running\r?\n.*Method: wsl\s+Port: 5678.*$isInstalled")
# After a forced shutdown it does not respond either, so Windows has to be restarted. Docker Desktop runs in WSL2 too.
Test-Case -Name 'wsl-respond-stuck' -ExpectExit 1 -ExpectNotInLog @('Method: wsl', 'continue\.ini: installed') `
    -InstallArgs @('/METHOD=wsl', '/WSLDISTRO=Ubuntu', $fakeWsl, $noWslAnswer, '/FAKEDOCKER=ready', '/FAKEWSLWAIT=restart', '/FAKEWSLSHUTDOWN="stuck|stuck"', '/FAKEANSWER=yes;yes;no') `
    -ExpectInLog @('(?s)' + ($asksRestartWsl -f ' and Docker containers are stopped\.', 1) + $restartsLinux + '\? WSL2 could not be shut down\.\s+A forced shutdown can cause data loss in running Linux programs\.\s+' +
        'Do you want to force the shutdown\?\s+-> 1\r?\n.*wsl\.exe --shutdown --force\r?\n.*  WSL2: Restart required\r?\n.*continue\.ini: method=wsl\r?\n.*\? WSL2 could not be restarted\. ' +
        'A restart of Windows is required to continue the installation\.\s+Error: No response within 15 seconds\.\s+Save your work and close all programs first\. ' +
        'After the restart, Setup continues when you sign in\.\s+Do you want to restart Windows now\?\s+-> 0\r?\n')
# An n8n in WSL2 can be updated as soon as it responds. Nobody can restart it in a silent install.
Test-Case -Name 'wsl-respond-update' -NoDir -StopShortcut -First ($againInLinux + '/WSLDISTRO=Ubuntu') -Settings (New-Settings -from $wslSettings) `
    -InstallArgs (@('/FAKECHOICE=update', '/FAKEDOCKER=ready', '/FAKENODE=24.11.0', $againInLinux[1], $noWslAnswer) + (Set-Answer 'wsl-respond-update' @($ownNewest, $update))) `
    -ExpectInLog @(($waitsForWsl -f 'operation') + '  WSL2: Running\r?\n.*Method: wsl\s+Port: 5691.*' + $isDone) -ExpectNotInLog @('wsl\.exe --shutdown')
Test-Case -Name 'wsl-respond-silent' -InstallArgs @('/METHOD=wsl', $fakeWsl, $noWslAnswer, '/FAKESILENT=user') -ExpectExit 1 -ExpectNotInLog @('wsl\.exe --shutdown', 'Waiting for WSL2') `
    -ExpectInLog @('(?m)^Message: The install option "wsl" is not available\. WSL2 is not responding\. Run "wsl --shutdown", then run Setup again\.')

# The n8n of today keeps its data in a volume of Docker. Docker Desktop takes all volumes with it when it is uninstalled, so after a new
# installation of Docker Desktop the volume can be gone. /FAKEVOLUME=gone is that.
$dataIsGone = '\? The data of this installation was not found\. The Docker volume flows_data does not exist\.\s+{0}If you continue, n8n starts without the existing workflows and credentials\.\s+Do you want to continue\?\s+-> {1}'
$hasBackups = 'Backups are available\. To restore one, click No, then select Restore a backup on the first page\.\s+'
$isGone = @('/FAKEVOLUME=gone', '/FAKECHOICE=update')
Test-Case -Name 'docker-data-gone' @forDocker2 -ExpectExit 1 -InstallArgs ($isGone + @('/FAKEDOCKER=ready', $docker[2]) + $allReady + (Set-Answer 'docker-data-gone' @($ownNewest, $isAt2))) `
    -ExpectNotInLog @('docker-pull', 'Backups are available') -ExpectInLog @($dataIsGone -f '', 0)
Test-Case -Name 'docker-data-gone-yes' @forDocker2 -InstallArgs ($isGone + @('/FAKEANSWER=yes', $docker[2]) + $allReady + (Set-Answer 'docker-data-gone-yes' @($ownNewest, $isAt2))) `
    -ExpectInLog @(('(?s)' + ($dataIsGone -f '', 1) + '.*' + $isDone))
Test-Case -Name 'docker-data-gone-desktop' @forDocker2 -ExpectExit 1 -InstallArgs ($isGone + $noDesktopYet + (Set-Answer 'docker-data-gone-desktop' @($ownNewest, $isAt2))) `
    -ExpectInLog @(('(?s)' + $getsIt + ($dataIsGone -f '', 0)))
New-DockerBackup 'docker-data-gone-backups'
Test-Case -Name 'docker-data-gone-backups' @dockerToday -ExpectExit 1 -InstallArgs ($isGone + $allReady + (Set-Answer 'docker-data-gone-backups' @($ownNewest, $isAt2)) + $dockerHere) `
    -ExpectNotInLog @('docker-pull') -ExpectInLog @($dataIsGone -f $hasBackups, 0)
New-DockerBackup 'docker-data-gone-restore'
Test-Case -Name 'docker-data-gone-restore' @dockerToday -InstallArgs (@('/FAKEVOLUME=gone') + (Get-Restore 'docker-data-gone-restore') + $dockerHere) `
    -ExpectNotInLog @('The data of this installation was not found') -ExpectInLog @("(?s)$dockerGetsOld.*$isDone")
Test-Case -Name 'docker-data-gone-new' -InstallArgs ($docker + '/FAKEVOLUME=gone') -StopShortcut -ExpectNotInLog @('was not found') -ExpectInLog @($isInstalled)

# A silent install that nobody watches only starts a Docker Desktop that was started before, because nobody would see its license agreement.
$unwatched = '/FAKESILENT=user'
Test-Case -Name 'components-silent' -InstallArgs ($inExpress + @('/METHOD=docker', $unwatched)) -StopShortcut -ExpectInLog @("(?s)$startsDesktop$isRunning" + 'Method: docker.*' + $isInstalled)
Test-Case -Name 'components-silent-express' -InstallArgs ($inExpress + $unwatched) -StopShortcut -ExpectInLog @("(?s)$startsDesktop$isRunning" + 'Method: docker.*' + $isInstalled)
Test-Case -Name 'components-silent-express-first' -InstallArgs ($inExpress + @($unwatched, '/FAKEDESKTOP=new')) -ExpectInLog @('Method: folder\s+Port: 5678') -ExpectNotInLog $noPage
Test-Case -Name 'components-silent-express-wait' -InstallArgs ($noResponse + $unwatched) -ExpectInLog @('Method: folder\s+Port: 5678') -ExpectNotInLog $noPage
Test-Case -Name 'components-silent-closed' -InstallArgs ($inExpress + @('/METHOD=docker', $unwatched, '/FAKEDESKTOPSTART=closed')) -ExpectExit 1 `
    -ExpectInLog @('(?m)^Message: Docker Desktop was closed before it was ready\.\s+Start Docker Desktop, then run Setup again\.\s*$')

# Docker is asked again when the installation begins (/FAKEDOCKERLATER=, one answer for each time). Nothing has been changed then.
$checksAgain = '(?s)== Checking Docker\.\.\.\r?\n.*'
$closedNow = $docker + '/FAKEDOCKERLATER=stopped'
Test-Case -Name 'needs-docker' -InstallArgs $closedNow -StopShortcut -ExpectNotInLog @('Required Components', '-> Try again') -ExpectInLog @($checksAgain + $startsDesktop + 'docker-pull\.ps1".*' + $isInstalled)
Test-Case -Name 'needs-docker-wait' -InstallArgs ($docker + '/FAKEDOCKERLATER=timeout') -StopShortcut -ExpectInLog @($checksAgain + $waitsForDesktop + 'docker-pull\.ps1".*' + $isInstalled)
Test-Case -Name 'needs-docker-restart' -InstallArgs ($docker + @('/FAKEDOCKERLATER=timeout', '/FAKEDESKTOPSTART="restart|"', '/FAKEANSWER=yes')) -StopShortcut `
    -ExpectInLog @($checksAgain + $waitsForDesktop + ($asksRestart -f 1) + $restarts + 'docker-pull\.ps1".*' + $isInstalled)
$nothingChanged = 'The installation was canceled\. No changes were made\.'
Test-Case -Name 'needs-docker-cancel' -InstallArgs ($closedNow + '/FAKEDESKTOPSTART=canceled') -ExpectExit 3 -ExpectNotInLog @('docker-pull', '-> Try again') `
    -ExpectInLog @(Get-LastMessage 'Installation canceled' $nothingChanged)
$asksToStart = '\? Docker Desktop was closed before it was ready\.\s+Click Try again to start it\.\s+-> {0}\r?\n.*'
Test-Case -Name 'needs-docker-try-again' -InstallArgs ($closedNow + @('/FAKEDESKTOPSTART="closed|"', '/FAKEBUTTONS="Try again"')) -StopShortcut `
    -ExpectInLog @($checksAgain + $startsDesktop + ($asksToStart -f 'Try again') + $startsDesktop + $isInstalled)
Test-Case -Name 'needs-docker-closed' -InstallArgs ($closedNow + '/FAKEDESKTOPSTART=closed') -ExpectExit 3 -ExpectNotInLog @('docker-pull') `
    -ExpectInLog @(($checksAgain + $startsDesktop + ($asksToStart -f 'Cancel')), (Get-LastMessage 'Installation canceled' $nothingChanged))
Test-Case -Name 'needs-docker-update-cancel' @inCompose -InstallArgs ($closedNow + '/FAKEDESKTOPSTART=canceled') -ExpectExit 3 -ExpectNotInLog @('docker-pull', 'docker compose stop') `
    -ExpectInLog @(Get-LastMessage 'Installation canceled' 'The operation was canceled\. No changes were made\. n8n version 2\.46\.6 is still installed\.')
$runAgain = 'Start Docker Desktop, then run Setup again\.'
Test-Case -Name 'needs-docker-silent' -InstallArgs ($closedNow + $unwatched) -StopShortcut -ExpectInLog @($checksAgain + $startsDesktop + 'docker-pull\.ps1".*' + $isInstalled)
Test-Case -Name 'needs-docker-silent-closed' -InstallArgs ($closedNow + @($unwatched, '/FAKEDESKTOPSTART=closed')) -ExpectExit 3 `
    -ExpectInLog @(Get-LastMessage 'Installation failed' "Docker Desktop was closed before it was ready\.\r?\n\r?\n$runAgain")
Test-Case -Name 'needs-docker-silent-wait' -InstallArgs ($docker + @('/FAKEDOCKERLATER=timeout', $unwatched)) -ExpectExit 3 -ExpectNotInLog @('docker-start\.ps1" -Answer') `
    -ExpectInLog @(Get-LastMessage 'Installation failed' 'Docker Desktop is not responding\. Wait until Docker Desktop is running, or restart it, then run Setup again\.')
Test-Case -Name 'needs-docker-then-failed' -InstallArgs ($docker + @('/FAKEDOCKERLATER="stopped|failed"', '/FAKEDOCKERMSG="the pipe docker_engine was not found"')) -ExpectExit 3 `
    -ExpectNotInLog @("(?s)$startsDesktop.*$startsDesktop") -ExpectInLog @(($checksAgain + $startsDesktop),
        (Get-LastMessage 'Installation failed' 'Docker returned an error\. Error: the pipe docker_engine was not found\. Resolve the error, then run Setup again\.'))
Test-Case -Name 'needs-docker-missing' -InstallArgs ($docker + '/FAKEDOCKERLATER=missing') -ExpectExit 3 -ExpectNotInLog @('docker-start\.ps1" -Answer', $noInstaller) `
    -ExpectInLog @(Get-LastMessage 'Installation failed' 'Docker Desktop is not installed\. Install and start Docker Desktop from docker\.com, then run Setup again\. Docker Desktop is free for personal use and small businesses\.')
Test-Case -Name 'needs-docker-windows' -InstallArgs ($docker + '/FAKEDOCKERLATER=windows') -ExpectExit 3 -ExpectNotInLog @('docker-start\.ps1" -Answer') `
    -ExpectInLog @(Get-LastMessage 'Installation failed' 'Docker Desktop is using Windows containers\. Switch to Linux containers, then run Setup again\.[^\r\n]*')

# The new n8n does not start, and Docker Desktop was closed meanwhile. The way back starts it. When that does not work, the message says so.
$closedLater = '/FAKEDOCKERLATER="ready|stopped"'
Test-Case -Name 'back-docker-closed' @inCompose -InstallArgs ($dockerData + $cannotStart + $closedLater) -ExpectExit 3 `
    -ExpectInLog @("(?s)$startsDesktop.*== Rolling back to n8n version 2\.46\.6\.\.\..*$takenAway.*docker compose up -d", (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.18')))
Test-Case -Name 'back-docker-gone' @inCompose -InstallArgs ($dockerData + $cannotStart + @($closedLater, '/FAKEDESKTOPSTART=closed')) -ExpectExit 3 -ExpectNotInLog @($takenAway) `
    -ExpectInLog @("(?s)$startsDesktop.*\nThe last message: [^\r\n]*\r?\n.*Docker is no longer available\. The rollback to n8n version 2\.46\.6 could not be completed\.\s+Docker Desktop is not running\. $runAgain Error: Docker Desktop was closed before it was ready\.")
Test-Case -Name 'move-fails-docker-closed' @inFolderNow -StopShortcut -InstallArgs ($fails + $itRuns + $closedLater) -ExpectExit 3 `
    -ExpectInLog @("(?s)== Rolling back to n8n version 2\.46\.6.*$startsDesktop.*$fromDocker.*== Restarting n8n\.\.\.", (Get-LastMessage 'Migration failed' ($notMoved -f $asItDid)))
Test-Case -Name 'move-fails-docker-gone' @inFolderNow -StopShortcut -InstallArgs ($fails + $itRuns + @($closedLater, '/FAKEDESKTOPSTART=closed')) -ExpectExit 3 -ExpectNotInLog @('docker rm -f') `
    -ExpectInLog @("(?s)$startsDesktop.*\nThe last message: Migration failed\r?\n.*Docker container n8n\r?\nDocker volume n8n_data\r?\nDocker Desktop is not running\. $runAgain")
# Another install option takes the folder of an n8n in Docker. When the new one works, the containers of the old one are removed.
Test-Case -Name 'takes-docker-stopped' @ofDocker -InstallArgs ($takesIt + $stopped) -AfterUninstall $dockerLeft -ExpectNotInLog @('Required Components') `
    -ExpectInLog @("(?s)$newStarts.*$oldGoes.*$startsDesktop.*docker rm -f -v flows`"\r?\n.*$takenOut.*$isDone")
Test-Case -Name 'takes-docker-gone' @ofDocker -InstallArgs ($takesIt + @($stopped, '/FAKEDESKTOPSTART=closed')) -AfterUninstall $dockerLeft -ExpectNotInLog @('docker rm -f') `
    -ExpectInLog @("(?s)$startsDesktop.*The connection to Docker failed\. Start Docker Desktop, then delete the items listed above there\. Otherwise, the previous n8n starts with Docker Desktop\.\s+Error: Docker Desktop was closed before it was ready\.")

# The uninstaller starts Docker Desktop too. It asks with docker-probe.ps1, which is in the folder "support".
$goes = 'docker rm -f -v n8n"'
$noConnection = '(?s)The connection to Docker failed\. Start Docker Desktop, then uninstall n8n again\.\s+Error: '
Test-Case -Name 'uninstall-docker-stopped' -InstallArgs $docker -StopShortcut -UninstallArgs $stopped -UninstallIn @("(?s)$startsDesktop.*$goes")
Test-Case -Name 'uninstall-docker-wait' -InstallArgs $docker -StopShortcut -UninstallArgs '/FAKEDOCKER=timeout' -UninstallIn @("(?s)$waitsForDesktop.*$goes")
Test-Case -Name 'uninstall-docker-restart' -InstallArgs $docker -StopShortcut -UninstallArgs @('/FAKEDOCKER=timeout', '/FAKEDESKTOPSTART="restart|"', '/FAKEANSWER=yes') `
    -UninstallIn @("(?s)$waitsForDesktop" + ($asksRestart -f 1) + $restarts + $goes)
Test-Case -Name 'uninstall-docker-closed' -InstallArgs $docker -StopShortcut -BlockedArgs @($stopped, '/FAKEDESKTOPSTART=closed') -BlockedNotIn @($goes) `
    -BlockedIn @("(?s)$startsDesktop", ($noConnection + 'Docker Desktop was closed before it was ready\.'))
Test-Case -Name 'uninstall-docker-cancel' -InstallArgs $docker -StopShortcut -BlockedArgs @($stopped, '/FAKEDOCKERMSG="the pipe docker_engine was not found"', '/FAKEDESKTOPSTART=canceled') `
    -BlockedNotIn @($goes) -BlockedIn @("(?s)$startsDesktop", ($noConnection + 'the pipe docker_engine was not found\.'))
Test-Case -Name 'uninstall-docker-missing' -InstallArgs $docker -StopShortcut -UninstallArgs '/FAKEDOCKER=missing' -UninstallIn @('Docker is not installed\. Nothing was removed from Docker\.') -UninstallNotIn @($goes, 'Starting Docker Desktop')
Test-Case -Name 'uninstall-docker-no-exe' -InstallArgs $docker -StopShortcut -BlockedArgs @('/FAKEDOCKER=missing', '/FAKEDOCKERMSG=installed') -BlockedNotIn @($goes) -BlockedIn @($noConnection + 'docker\.exe was not found\.')
Test-Case -Name 'uninstall-docker-windows' -InstallArgs $docker -StopShortcut -UninstallArgs '/FAKEDOCKER=windows' -UninstallIn @($goes) -UninstallNotIn @('Starting Docker Desktop')
Test-Case -Name 'uninstall-docker-silent' -InstallArgs $docker -StopShortcut -UninstallArgs @($stopped, $unwatched) -UninstallIn @("(?s)$startsDesktop.*$goes")
Test-Case -Name 'uninstall-docker-silent-first' -InstallArgs $docker -StopShortcut -BlockedArgs @($stopped, $unwatched, '/FAKEDESKTOP=new') -BlockedNotIn @($goes, 'Starting Docker Desktop') `
    -BlockedIn @('The connection to Docker failed\. Start Docker Desktop, then uninstall n8n again\.')
Test-Case -Name 'uninstall-docker-silent-wait' -InstallArgs $docker -StopShortcut -BlockedArgs @('/FAKEDOCKER=timeout', '/FAKEDOCKERMSG="No response within 15 seconds."', $unwatched) `
    -BlockedNotIn @($goes, 'Waiting for Docker Desktop') -BlockedIn @($noConnection + 'No response within 15 seconds\.')
# What an interrupted migration has left in Docker goes with the same start.
Test-Case -Name 'uninstall-cut-move-stopped' @ofCutMove -InstallArgs $again -UninstallArgs $stopped -UninstallIn @("(?s)$startsDesktop.*$fromDocker") -AfterUninstall $onlyDataLeft

# --- long paths and web addresses in messages ----------------------------------
# A message box and the last page start a new line between two words only, and cut off what is longer than a line. So they get a line
# break in every word of more than 60 letters, after a \ or / when it has one. When the text has no path like C:\ in it, the box is
# narrower, so there it is 40. The rest of the log has the word in one piece. /SHOWMESSAGES puts what they show in the log.
function Get-Shown([string]$text, [int]$most = 60) { return "(?s)--- This is shown:\r?\n(?:\S{1,$most}\s+)*?$text(?:\S{1,$most}\s+)*--- end of what is shown" }
$longPath = 'C:\Users\username\AppData\Local\Programs\n8n\n8n-update\node_modules\sqlite3\build\Release\node_sqlite3.node'
$longAddress = 'https://release-assets.githubusercontent.com/github-production-release-asset/715507877/sqlite3.tar.gz'
$pathInTwo = 'C:\\Users\\username\\AppData\\Local\\Programs\\n8n\\n8n-update\\\r\nnode_modules\\sqlite3\\build\\Release\\node_sqlite3\.node'
$addressInTwo = 'https://release-assets\.githubusercontent\.com/\r\ngithub-production-release-asset/715507877/sqlite3\.tar\.gz'
Test-Case -Name 'long-words-failure' -InstallArgs ($docker + @('/SHOWMESSAGES', "/FAKETOOLSAID=`"$longPath $longAddress $('x' * 70) short`"")) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 `
    -ExpectInLog @((Get-Shown "Docker image of n8n version 3\.6\.8 could not be downloaded\.\s+Error: $pathInTwo $addressInTwo x{60}\r\nx{10} short\.\s+"),
        "FAILED: The Docker image of n8n version 3\.6\.8 could not be downloaded\.\s+Error: $([regex]::Escape("$longPath $longAddress")) x{70} short\.\r?\n",
        "The last message: Installation failed\r?\nThe Docker image of n8n version 3\.6\.8 could not be downloaded\.\s+Error: $([regex]::Escape("$longPath $longAddress")) x{70} short\.\r?\n")
Test-Case -Name 'long-words-problem' -ExpectExit 1 -InstallArgs @('/METHOD=docker', '/SHOWMESSAGES', '/FAKEDOCKER=stopped', '/FAKEDESKTOP=none',
        '/FAKEDOCKERMSG="error during connect: Get http://%2F%2F.%2Fpipe%2FdockerDesktopLinuxEngine/v1.51/containers/json: open //./pipe/dockerDesktopLinuxEngine: The system cannot find the file specified."') `
    -ExpectInLog @((Get-Shown 'http://\r\n%2F%2F\.%2Fpipe%2FdockerDesktopLinuxEngin\r\ne/v1\.51/containers/json: open ' 40))
Test-Case -Name 'long-words-question' -InstallArgs @('/METHOD=folder', '/SHOWMESSAGES') -PreCreate "$('a' * 70).txt" -ExpectExit 1 `
    -ExpectInLog @((Get-Shown 'for example "a{39}\r\na{31}\.txt"\.\s+' 40), 'for example "a{70}\.txt"\.\r?\n')
Test-Case -Name 'long-words-choice-and-last-window' -InstallArgs ($folderUpdate + @('/SHOWMESSAGES', '/FAKESTART=late', "/FAKESTARTMSG=`"$longPath`"")) @ofOwnFolder `
    -ExpectInLog @((Get-Shown "Last log entry: $pathInTwo\s+"), "Last log entry: $([regex]::Escape($longPath))\s+-> Keep n8n") `
    -UninstallArgs '/SHOWMESSAGES' -UninstallIn @((Get-Shown 'Workflows, credentials and settings were kept:\s+(?:\S{1,60}\s+)*To use them again, install n8n with ')) -AfterUninstall $onlyDataLeft
# The paths in these are those of the folder of the case.
Test-Case -Name 'long-words-update-and-last-page' -InstallArgs ($node22Update + @('/SHOWMESSAGES', '/FAKEHELD=node_modules.old')) -Record $ofNode22.Record -PreCreate $withStart -N8nThere '2.46.6' `
    -ExpectInLog @((Get-Shown 'Some files of the previous version could not be deleted:\s+(?:\S{1,60}\s+)*Setup retries the deletion at the next update or repair\. Location:\s+'), (Get-Shown 'Backup created before the installation: ')) `
    -BlockedArgs @('/SHOWMESSAGES', $asAdmin) -BlockedIn @((Get-Shown 'n8n could not be removed completely\. The following items were not removed:\s+(?:\S{1,60}\s+)*Log file:\s+')) -AfterUninstall $onlyDataLeft

# --- Windows Firewall ---------------------------------------------------------
# With /LAN=1 other devices can open n8n, and Windows Firewall needs a rule for that. What firewall.ps1 finds out is /FAKEFIREWALL= here: closed (when nothing is
# given), allowed|<rule>, blocked|<rule>|<numbers of rules from a canceled prompt>|<rule of somebody>, off, off|<product>, all-blocked, policy, error|<message>.
# /FAKERULES="n8n (port 5678)|public" are the rules of this installer that Windows has, and /FAKENETWORKS="private public" the connected networks. /FAKEADMIN=
# stands for somebody who answers Yes to the prompt of Windows. Setup looks again after its commands, and sees then what they have changed.
function Get-RuleCommands([int]$Add, [int]$Remove, [string]$Networks = 'private', [string[]]$Ids = @(), [switch]$TurnedOff) {
    $about = 'netsh advfirewall firewall {0} rule name="n8n (port {1})"'
    $where = ' dir=in protocol=TCP localport={0}'
    $commands = @()
    if ($Remove) { $commands += ($about -f 'delete', $Remove) + ($where -f $Remove) + ' || ver>nul' }
    if ($Add) {
        $new = ($about -f 'add', $Add) + ' description="Allows access to n8n from the local network. Added by n8n Windows Community Installer." dir=in action=allow' +
            $(if ($TurnedOff) { ' enable=no' }) + " protocol=TCP localport=$Add"
        $commands += (($about -f 'delete', $Add) + ($where -f $Add) + ' >nul || ver>nul'), "$new profile=domain", "$new remoteip=localsubnet profile=$Networks", ($about -f 'show', $Add)
    }
    if ($Ids) {
        $commands += 'powershell -NoProfile -NonInteractive -Command "Get-NetFirewallRule -Name ' + (($Ids | ForEach-Object { "'TCP Query User$_*'" }) -join ',') + ' | Remove-NetFirewallRule"'
    }
    return '\(dry run\) as administrator: ' + [regex]::Escape(($commands | ForEach-Object { "($_)" }) -join ' && ') + '\r?\n'
}
function Get-RuleSummary([string[]]$lines) { return '(?m)^Windows Firewall:\r?\n' + (($lines | ForEach-Object { " +$_\r?\n" }) -join '') + '\r?\n' }
function Get-RuleNote([string]$text) { return "(?s)\nThe last page: .*\n$text\r?\n" }
# What the record of a new installation says about the rule. (A trial install does not change one that is there already.)
function Test-RuleRecord([string]$name, [string]$value) {
    $line = @(Get-Content (Join-Path $work "$name\n8n-installer.ini") -ErrorAction SilentlyContinue | Where-Object { $_ -like 'firewall=*' }) -join ''
    Check ($line -ceq $(if ($value) { "firewall=$value" } else { '' })) "the record says about the rule: '$value' (there is: '$line')"
}
$ruleAdded = 'The firewall rule "n8n \(port {0}\)" was added\.'
$ruleRemoved = 'The firewall rule "n8n \(port {0}\)" was removed\.'
$ruleMark = 'n8n-installer\.ini: firewall={0}\r?\n'
$ruleLine = 'Allow access to port 5678 on private networks \(administrator rights required\)'
$ruleNotAdded = 'The firewall rule was not added because administrator rights were not granted\.'
$ruleFailed = 'The firewall rule could not be added\.\s+Resolve the error, then click Try again\.\s+Error: {0}  -> {1}\r?\n'
$noRuleNote = Get-RuleNote 'Windows Firewall may block access from other devices because the firewall rule was not added\. To add it, run Setup again and select Repair n8n\.'
$noAdmin = 'as administrator: '
$twoPrompts = '(?s)\(dry run\) as administrator: .*\(dry run\) as administrator: '
$ruleByHand = '(?s)--- README\.txt would contain:(?:(?!--- end of ).)*remove the firewall\r?\nrule manually\.(?:(?!--- end of ).)*\n   netsh advfirewall firewall delete rule name="n8n \(port {0}\)"\r?\n'
# The uninstaller takes away the rule that is in the record. So the record of a new installation has it.
$hasRule = @('/FAKEADMIN=', '/FAKERULES="n8n (port 5678)"')
$ruleGoes = "(?s)== Removing the firewall rule\.\.\.\r?\n.*$(Get-RuleCommands -Remove 5678).*$($ruleRemoved -f 5678)"
$openToAll = New-Settings @{ 'set "N8N_LISTEN_ADDRESS=127.0.0.1"' = 'set "N8N_LISTEN_ADDRESS=0.0.0.0"' }

Test-Case -Name 'lan-rule-folder' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=') -UninstallArgs $hasRule -UninstallIn $ruleGoes -UninstallNotIn @('Could not be removed', $twoPrompts) `
    -ExpectInLog @((Get-RuleSummary $ruleLine), 'firewall\.ps1"? -Port 5678 -Program "[^"]*\\lan-rule-folder\\node\\node\.exe"',
        "(?s)== Adding the firewall rule\.\.\.\r?\n.*$(Get-RuleCommands 5678).*$($ruleAdded -f 5678).*latest-v24\.x/SHASUMS256\.txt", ($ruleByHand -f 5678)) `
    -ExpectNotInLog @($twoPrompts, 'Windows Firewall may', '\? The firewall rule') -CheckLog { Test-RuleRecord 'lan-rule-folder' 'n8n (port 5678)' }
Test-Case -Name 'lan-rule-global' -InstallArgs @('/METHOD=global', '/FAKENODE=24.11.0', '/PORT=5690', '/LAN=1', '/FAKEADMIN=') -UninstallArgs @('/FAKEADMIN=', '/FAKERULES="n8n (port 5690)"') `
    -ExpectInLog @('firewall\.ps1"? -Port 5690 -Program "[^"]*\\node\.exe"', "(?s)$(Get-RuleCommands 5690).*$($ruleAdded -f 5690).*npm install -g n8n@2 ", ($ruleByHand -f 5690)) `
    -UninstallIn @("(?s)$(Get-RuleCommands -Remove 5690).*$($ruleRemoved -f 5690)")
Test-Case -Name 'lan-rule-docker' -InstallArgs ($docker + @('/LAN=1', '/FAKEADMIN=')) -StopShortcut -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678).*== Downloading the Docker image", ($ruleByHand -f 5678))
# Windows takes many home networks for public ones. A rule for private networks only would change nothing there.
Test-Case -Name 'lan-rule-public' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', '/FAKENETWORKS="private public"') -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @((Get-RuleSummary 'Allow access to port 5678 on private and public networks \(administrator rights required\)'), "(?s)$(Get-RuleCommands 5678 -Networks 'private,public').*$($ruleAdded -f 5678)")
Test-Case -Name 'lan-rule-domain' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', '/FAKENETWORKS=domain') -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @((Get-RuleSummary $ruleLine), (Get-RuleCommands 5678), ($ruleAdded -f 5678))
# Nothing has to be done: another rule allows it already, or no firewall is in the way.
$openNew = @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=')
$nothingToDo = @{ ExpectNotInLog = @($noAdmin, '(?m)^Windows Firewall:', 'Windows Firewall may', ($ruleByHand -f '\d+')); UninstallArgs = $hasRule; UninstallNotIn = @($noAdmin) }
Test-Case -Name 'lan-rule-allowed' @nothingToDo -InstallArgs ($openNew + '/FAKEFIREWALL="allowed|Node.js JavaScript Runtime"') -CheckLog { Test-RuleRecord 'lan-rule-allowed' '' } `
    -ExpectInLog @('Windows Firewall already allows access to port 5678 \(rule: Node\.js JavaScript Runtime\)\.')
Test-Case -Name 'lan-rule-allowed-all' @nothingToDo -InstallArgs ($openNew + '/FAKEFIREWALL=allowed') -ExpectInLog @('Windows Firewall already allows access to port 5678\.\r?\n')
Test-Case -Name 'lan-rule-off' @nothingToDo -InstallArgs ($openNew + '/FAKEFIREWALL=off') -CheckLog { Test-RuleRecord 'lan-rule-off' '' } -ExpectInLog @('Windows Firewall is turned off\. No rule was added\.')
Test-Case -Name 'lan-rule-off-product' @nothingToDo -InstallArgs ($openNew + '/FAKEFIREWALL="off|Contoso Security"') -ExpectInLog @('Contoso Security is used instead of Windows Firewall\. No rule was added\.')
# Somebody has canceled the prompt of Windows for this program once. Windows has made rules then that block it, and they count more than one that allows it.
$promptRule = '{1B5D3C2A-0F4E-4D6B-9A7C-8E1F2A3B4C5D}'
$canceledOnce = "/FAKEFIREWALL=`"blocked|Node.js JavaScript Runtime|$promptRule`""
$blockLine = 'Remove the rules that block {0} \(created by Windows when its prompt was canceled\)'
Test-Case -Name 'lan-rule-blocked' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', $canceledOnce) -UninstallArgs $hasRule -UninstallIn $ruleGoes -ExpectNotInLog @('blocks access from other devices') `
    -ExpectInLog @((Get-RuleSummary $ruleLine, ($blockLine -f 'Node\.js')), "(?s)$(Get-RuleCommands 5678 -Ids $promptRule).*$($ruleAdded -f 5678).*The rules that block Node\.js were removed\.")
Test-Case -Name 'lan-rule-blocked-twice' -InstallArgs ($docker + @('/LAN=1', '/FAKEADMIN=', "/FAKEFIREWALL=`"blocked|Docker Desktop Backend|$promptRule;$($promptRule.Replace('1B5D', '2C6E'))`"")) -StopShortcut `
    -UninstallArgs $hasRule -UninstallIn $ruleGoes -ExpectInLog @((Get-RuleSummary $ruleLine, ($blockLine -f 'Docker Desktop')), (Get-RuleCommands 5678 -Ids $promptRule, $promptRule.Replace('1B5D', '2C6E')))
$blocksIt = 'The firewall rule "{0}" blocks access from other devices\. It was not created by Setup and was not changed\.'
# The rule is there after the fourth command, and the last one, which removes the others, does not work.
Test-Case -Name 'lan-rule-blocked-stays' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN="1@5|"', '/FAKEADMINMSG="Access is denied."', $canceledOnce) -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @(($ruleAdded -f 5678), '\? The rules that block Node\.js could not be removed\.\s+Resolve the error, then click Try again\.\s+Error: Access is denied\.  -> Continue\r?\n',
        (Get-RuleNote ($blocksIt -f 'Node\.js JavaScript Runtime'))) -CheckLog { Test-RuleRecord 'lan-rule-blocked-stays' 'n8n (port 5678)' }
Test-Case -Name 'lan-rule-blocked-by-somebody' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', '/FAKEFIREWALL="blocked|No n8n"') -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)", (Get-RuleNote ($blocksIt -f 'No n8n')))
Test-Case -Name 'lan-rule-blocked-by-both' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', "/FAKEFIREWALL=`"blocked|Node.js JavaScript Runtime|$promptRule|No n8n`"") -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @((Get-RuleSummary $ruleLine, ($blockLine -f 'Node\.js')), (Get-RuleCommands 5678 -Ids $promptRule), (Get-RuleNote ($blocksIt -f 'No n8n')))
Test-Case -Name 'lan-rule-all-blocked' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', '/FAKEFIREWALL=all-blocked') -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @(($ruleAdded -f 5678), (Get-RuleNote 'Windows Firewall blocks all incoming connections\. Other devices cannot access n8n\.'))
Test-Case -Name 'lan-rule-policy' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', '/FAKEFIREWALL=policy') -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @(($ruleAdded -f 5678), (Get-RuleNote 'Windows Firewall is managed by Group Policy\. The firewall rule may have no effect\.'))
# The rules cannot be read. A new n8n gets one anyway, and then the answer of netsh counts.
$cannotRead = '/FAKEFIREWALL="error|Access is denied."'
$saysUnread = 'Warning: The rules of Windows Firewall could not be read: Access is denied\.'
Test-Case -Name 'lan-rule-unread' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=', $cannotRead) -CheckLog { Test-RuleRecord 'lan-rule-unread' 'n8n (port 5678)' } `
    -UninstallArgs @('/FAKEADMIN=', $cannotRead) -UninstallIn @($saysUnread, $ruleGoes) -ExpectInLog @($saysUnread, (Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)")

# The prompt of Windows is answered with No. Setup goes on, and does not ask again at the next update.
Test-Case -Name 'lan-rule-no' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN="no|"') -CheckLog { Test-RuleRecord 'lan-rule-no' 'declined' } -UninstallArgs $hasRule -UninstallNotIn @($noAdmin, 'Could not be removed') `
    -ExpectInLog @(("(?s)$(Get-RuleCommands 5678).*" + ($askAgain -f $ruleNotAdded, $confirm, 'Continue without the rule') + '.*SHASUMS256'), $noRuleNote) `
    -ExpectNotInLog @($twoPrompts, ($ruleAdded -f 5678), ($ruleByHand -f 5678))
Test-Case -Name 'lan-rule-no-then-yes' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN="no|"', '/FAKEBUTTONS="Try again"') -CheckLog { Test-RuleRecord 'lan-rule-no-then-yes' 'n8n (port 5678)' } `
    -UninstallArgs $hasRule -UninstallIn $ruleGoes -ExpectNotInLog @('Windows Firewall may') `
    -ExpectInLog @("(?s)$(Get-RuleCommands 5678).*" + ($askAgain -f $ruleNotAdded, $confirm, 'Try again') + ".*$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)")
# An n8n that other devices can open, in a folder of its own. $key is what its record says about the rule.
function Get-OpenFolder([string]$key, [hashtable]$more = @{}) {
    $record = $inFolder.Clone()
    $record.lan = '1'
    if ($key) { $record.firewall = $key }
    foreach ($k in $more.Keys) { $record[$k] = $more[$k] }
    return @{ Record = $record; PreCreate = $withStart; N8nThere = '2.46.6'; Settings = $openToAll; AfterUninstall = $onlyDataLeft }
}
function Get-OnFirstPage([string]$name, [hashtable]$found = $update) { return $updating + @('/FAKENUMBER=2.50.17', (Set-Answer $name @($ownNewest, $found))) }
$onFirstPage = @{ NoDir = $true; First = @('/METHOD=folder') }
$isNewest = @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }
$openFolder = Get-OpenFolder 'declined'
Test-Case -Name 'lan-rule-no-then-update' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-no-then-update') + '/FAKEADMIN=') `
    -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:', 'Windows Firewall may', 'firewall\.ps1', 'n8n-installer\.ini: firewall=') -ExpectInLog @($updates, 'administrator rights were not granted earlier\. Setup prompts again if Repair n8n is selected\.')
$openFolder.N8nThere = '2.50.17'
Test-Case -Name 'lan-rule-no-then-repair' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-no-then-repair' $isNewest) + '/FAKEADMIN=') `
    -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678).*$($ruleMark -f 'n8n \(port 5678\)')")
$openFolder = Get-OpenFolder 'declined'
Test-Case -Name 'lan-rule-no-then-custom' @openFolder -InstallArgs ($folderUpdate + '/FAKEADMIN=') -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleMark -f 'n8n \(port 5678\)')")
# netsh does not get it done. The next update tries again. (/FAKEADMIN="0@1|" is a command that ends with exit code 0 and has done nothing, from the first part on.)
$ruleError = '/FAKEADMINMSG="The requested operation requires elevation (Run as administrator)."'
$elevation = 'The requested operation requires elevation \(Run as administrator\)\.'
Test-Case -Name 'lan-rule-fails' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN="1|"', $ruleError) -CheckLog { Test-RuleRecord 'lan-rule-fails' '' } `
    -ExpectInLog @("(?s)$(Get-RuleCommands 5678).*\? $($ruleFailed -f $elevation, 'Continue without the rule').*SHASUMS256", $noRuleNote) -ExpectNotInLog @(($ruleAdded -f 5678), $twoPrompts)
Test-Case -Name 'lan-rule-fails-then-works' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN="1|"', $ruleError, '/FAKEBUTTONS="Try again"') -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @("(?s)\? $($ruleFailed -f $elevation, 'Try again').*$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)") -ExpectNotInLog @('Windows Firewall may')
Test-Case -Name 'lan-rule-lost' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN="0@1|"') -CheckLog { Test-RuleRecord 'lan-rule-lost' '' } `
    -ExpectInLog @(("\? $ruleFailed" -f 'Windows Firewall has no rule "n8n \(port 5678\)"\.', 'Continue without the rule'), $noRuleNote) -ExpectNotInLog @(($ruleAdded -f 5678))

# Other settings for the network
$openFolder = Get-OpenFolder 'n8n (port 5678)'
$otherPortLine = 'Allow access to port 5700 instead of port 5678 on private networks \(administrator rights required\)'
Test-Case -Name 'lan-rule-port-changed' @openFolder -InstallArgs ($folderUpdate + @('/PORT=5700') + $hasRule) -ExpectNotInLog @($twoPrompts) `
    -ExpectInLog @((Get-RuleSummary $otherPortLine), "(?s)$(Get-RuleCommands 5700 -Remove 5678).*$($ruleRemoved -f 5678).*$($ruleAdded -f 5700).*$($ruleMark -f 'n8n \(port 5700\)')", ($ruleByHand -f 5700))
$staysNote = 'The firewall rule "n8n \(port 5678\)" was not removed because administrator rights were not granted\. To remove it, run Setup again and select Repair n8n\.'
Test-Case -Name 'lan-rule-port-changed-no' @openFolder -InstallArgs ($folderUpdate + @('/PORT=5700', '/FAKEADMIN="no|"', $hasRule[1])) -ExpectNotInLog @($twoPrompts, ($ruleMark -f 'declined')) `
    -ExpectInLog @(($askAgain -f $ruleNotAdded, $confirm, 'Continue without the rule'), $noRuleNote, (Get-RuleNote $staysNote), ($ruleMark -f 'n8n \(port 5678\)'))
$noMoreLine = 'Remove the rule for port 5678 \(administrator rights required\)'
Test-Case -Name 'lan-rule-lan-off' @openFolder -InstallArgs ($folderUpdate + @('/LAN=0') + $hasRule) -ExpectNotInLog @($twoPrompts, ($ruleByHand -f 5678)) `
    -ExpectInLog @((Get-RuleSummary $noMoreLine), "(?s)== Removing the firewall rule\.\.\.\r?\n.*$(Get-RuleCommands -Remove 5678).*$($ruleRemoved -f 5678).*n8n-installer\.ini: no firewall rule\r?\n")
$ruleNotRemoved = 'The firewall rule was not removed because administrator rights were not granted\.'
Test-Case -Name 'lan-rule-lan-off-no' @openFolder -InstallArgs ($folderUpdate + @('/LAN=0', '/FAKEADMIN="no|"', $hasRule[1])) -ExpectNotInLog @($twoPrompts, 'n8n-installer\.ini: no firewall rule') `
    -ExpectInLog @(($askAgain -f $ruleNotRemoved, $confirm, 'Continue'), (Get-RuleNote $staysNote), ($ruleMark -f 'n8n \(port 5678\)'))
Test-Case -Name 'lan-rule-lan-off-gone' @openFolder -InstallArgs ($folderUpdate + @('/LAN=0', '/FAKEADMIN=')) -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:') -ExpectInLog @('n8n-installer\.ini: no firewall rule\r?\n')
# Another install option with the same port needs no other rule.
$openAccount = @{ Record = @{ method = 'global'; port = '5678'; lan = '1'; firewall = 'n8n (port 5678)' }; Settings = $openToAll }
Test-Case -Name 'lan-rule-switch-option' @openAccount -InstallArgs (@('/METHOD=folder', '/FAKEANSWER=yes') + $hasRule) -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:') `
    -ExpectInLog @('Windows Firewall already allows access to port 5678 \(rule: n8n \(port 5678\)\)\.', 'Method: folder\s+Port: 5678\s+All devices: 1')

# An installation that fails after that takes the rule back, with a second prompt. The rule of the n8n that is there comes back before this n8n starts again.
Test-Case -Name 'lan-rule-install-fails' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectNotInLog @('was not removed') `
    -ExpectInLog @("(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678).*\nFAILED: .*== Removing the firewall rule\.\.\.\r?\n.*$(Get-RuleCommands -Remove 5678).*$($ruleRemoved -f 5678)")
Test-Case -Name 'lan-rule-install-fails-no' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN="|no"') -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectNotInLog @(($ruleRemoved -f 5678), '\? The firewall rule') `
    -ExpectInLog @('(?s)\nThe last message: Installation failed\r?\n.*\nThe firewall rule "n8n \(port 5678\)" was not removed because administrator rights were not granted\.\r?\n\r?\nError: ')
Test-Case -Name 'lan-rule-update-fails' @openFolder -InstallArgs ($folderUpdate + @('/PORT=5700', '/FAKEADMIN=', '/FAKERULES="n8n (port 5678)|public"') + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)$(Get-RuleCommands 5700 -Remove 5678).*\nFAILED: .*$(Get-RuleCommands 5678 -Remove 5700 -Networks 'private,public').*$oldStarts.*$($ruleMark -f 'n8n \(port 5678\)')",
        (Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17')))
Test-Case -Name 'lan-rule-update-fails-turned-off' @openFolder -InstallArgs ($folderUpdate + @('/PORT=5700', '/FAKEADMIN=', '/FAKERULES="n8n (port 5678)|off"') + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)$(Get-RuleCommands 5700 -Remove 5678).*\nFAILED: .*$(Get-RuleCommands 5678 -Remove 5700 -TurnedOff)")
$bothRules = 'The firewall rule "n8n \(port 5700\)" was not removed and "n8n \(port 5678\)" was not added because administrator rights were not granted\.'
Test-Case -Name 'lan-rule-update-fails-no' @openFolder -InstallArgs ($folderUpdate + @('/PORT=5700', '/FAKEADMIN="|no"', $hasRule[1]) + $cannotStart) -ExpectExit 3 `
    -ExpectInLog @("(?s)$(Get-RuleCommands 5678 -Remove 5700).*$oldStarts.*$($ruleMark -f 'n8n \(port 5700\)')", (Get-LastMessage 'Installation failed' ($didNotStartAnd -f '2\.50\.17', $bothRules)))
Test-Case -Name 'lan-rule-update-fails-same' @openFolder -InstallArgs ($folderUpdate + $hasRule + $cannotStart) -ExpectExit 3 -ExpectNotInLog @($noAdmin) -ExpectInLog @((Get-LastMessage 'Installation failed' ($didNotStart -f '2\.50\.17')))

# Nobody is there: with administrator rights Setup does the same, and without them it says so in the log.
$noRuleAdded = 'No firewall rule was added for port 5678 because Setup does not run as administrator\. Windows Firewall may prompt for permission when n8n starts\.'
Test-Case -Name 'lan-rule-silent' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKESILENT=user') -CheckLog { Test-RuleRecord 'lan-rule-silent' '' } `
    -ExpectInLog @($noRuleAdded) -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:', $noRuleNote)
Test-Case -Name 'lan-rule-silent-admin' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKESILENT=admin', '/FAKEADMIN=') -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @("(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)") -ExpectNotInLog @('(?m)^\? ', $noRuleAdded)
Test-Case -Name 'lan-rule-silent-fails' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKESILENT=admin', '/FAKEADMIN="1|"', $ruleError) -ExpectNotInLog @('(?m)^\? ', $twoPrompts) `
    -ExpectInLog @("Warning: The firewall rule could not be added\. Error: $elevation", $noRuleNote)
Test-Case -Name 'lan-rule-lan-off-silent' @openFolder -InstallArgs ($folderUpdate + @('/LAN=0', '/FAKESILENT=user', $hasRule[1])) -ExpectNotInLog @($noAdmin, 'n8n-installer\.ini: no firewall rule') `
    -ExpectInLog @('The firewall rule "n8n \(port 5678\)" was not removed because Setup does not run as administrator\.')

# Later runs. An update leaves its rule as it is, also in another network or when somebody has turned it off. A repair makes it as it should be.
Test-Case -Name 'lan-rule-update' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-update') + $hasRule + '/FAKENETWORKS=public') -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:', 'Windows Firewall may') `
    -ExpectInLog @($updates)
Test-Case -Name 'lan-rule-update-turned-off' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-update-turned-off') + @('/FAKEADMIN=', '/FAKERULES="n8n (port 5678)|off"')) `
    -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:') -ExpectInLog @($updates)
Test-Case -Name 'lan-rule-unread-update' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-unread-update') + @('/FAKEADMIN=', $cannotRead)) -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:') -ExpectInLog @($updates, $saysUnread)
Test-Case -Name 'lan-rule-update-gone' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-update-gone') + '/FAKEADMIN=') -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)")
# One that was installed with an earlier version has no rule in its record. The prompt of Windows was closed, or there was none.
$openBefore = Get-OpenFolder ''
Test-Case -Name 'lan-rule-update-first' @openBefore @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-update-first') + '/FAKEADMIN=') -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleMark -f 'n8n \(port 5678\)')")
$openFolder.N8nThere = '2.50.17'
Test-Case -Name 'lan-rule-repair' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-repair' $isNewest) + '/FAKEADMIN=') -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)")
Test-Case -Name 'lan-rule-repair-turned-off' @openFolder @onFirstPage -InstallArgs ((Get-OnFirstPage 'lan-rule-repair-turned-off' $isNewest) + @('/FAKEADMIN=', '/FAKERULES="n8n (port 5678)|off"')) `
    -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)")
# The last run had added the rule and was cut off before it could write that down. So it is in Windows, but not in the record.
$cutOpen = Get-OpenFolder '' @{ change = 'install'; change_method = 'folder'; change_from = '2.46.6'; change_to = '2.50.17' }
Test-Case -Name 'lan-rule-cut-off' @cutOpen -InstallArgs ($folderUpdate + $hasRule) -ExpectNotInLog @($noAdmin, '(?m)^Windows Firewall:') `
    -ExpectInLog @('The last installation was interrupted\.', 'Windows Firewall already allows access to port 5678 \(rule: n8n \(port 5678\)\)\.', ($ruleMark -f 'n8n \(port 5678\)'))
Test-Case -Name 'no-lan-no-rule' -InstallArgs @('/METHOD=folder', '/FAKEADMIN=', '/FAKEFIREWALL="blocked|No n8n"') -ExpectNotInLog @($noAdmin, '(?i)firewall(?!=| \(administrator rights required\)\.)') -UninstallArgs $hasRule -UninstallNotIn @($noAdmin, '(?i)firewall(?!=)')

# The uninstaller
$openFolder = Get-OpenFolder 'n8n (port 5678)'
Test-Case -Name 'uninstall-rule' @openFolder -InstallArgs ($folderUpdate + $hasRule) -UninstallArgs $hasRule -UninstallNotIn @('Could not be removed', $twoPrompts) `
    -UninstallIn @("(?s)== Removing the firewall rule\.\.\.\r?\n.*$(Get-RuleCommands -Remove 5678).*$($ruleRemoved -f 5678).*\n== Deleting files\.\.\.")
$ruleStays = 'Warning: Could not be removed: The firewall rule "n8n \(port 5678\)"\s+Administrator rights were not granted\.'
Test-Case -Name 'uninstall-rule-no' @openFolder -InstallArgs ($folderUpdate + $hasRule) -BlockedArgs @('/FAKEADMIN="no|"', $hasRule[1]) -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -BlockedIn @(($askAgain -f $ruleNotRemoved, $confirm, 'Cancel'), $ruleStays, '\n== Deleting files\.\.\.')
Test-Case -Name 'uninstall-rule-fails' @openFolder -InstallArgs ($folderUpdate + $hasRule) -BlockedArgs @('/FAKEADMIN="1|"', $ruleError, $hasRule[1]) -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -BlockedIn @("\? The firewall rule could not be removed\.\s+Resolve the error, then click Try again\.\s+Error: $elevation  -> Cancel\r?\n", "Warning: Could not be removed: The firewall rule ""n8n \(port 5678\)""\s+$elevation")
Test-Case -Name 'uninstall-rule-silent' @openFolder -InstallArgs ($folderUpdate + $hasRule) -BlockedArgs @($hasRule[1]) -BlockedNotIn @($noAdmin, '(?m)^\? The firewall') -BlockedIn @($ruleStays) -UninstallArgs $hasRule -UninstallIn $ruleGoes
Test-Case -Name 'uninstall-rule-gone' @openFolder -InstallArgs ($folderUpdate + $hasRule) -UninstallArgs @('/FAKEADMIN=') -UninstallNotIn @($noAdmin, 'Could not be removed') -UninstallIn @('Windows Firewall no longer has the rule "n8n \(port 5678\)"\.')
Invoke-WithOtherInstall @{ method = 'docker'; port = '5678'; lan = '1'; firewall = 'n8n (port 5678)' } {
    Test-Case -Name 'uninstall-rule-shared' @openFolder -InstallArgs ($folderUpdate + $hasRule) -UninstallArgs $hasRule -UninstallNotIn @($noAdmin, 'Warning: Could not be removed') `
        -UninstallIn @('The firewall rule "n8n \(port 5678\)" was not removed because the installation in [^\r\n]*\\other-install also uses it\.')
    Test-Case -Name 'lan-rule-port-changed-shared' @openFolder -InstallArgs ($folderUpdate + @('/PORT=5700') + $hasRule) -ExpectInLog @((Get-RuleSummary 'Allow access to port 5700 on private networks \(administrator rights required\)'), (Get-RuleCommands 5700), ($ruleMark -f 'n8n \(port 5700\)'))
}
# What the page says before that
Test-Case -Name 'page-lan-rule' -InstallArgs @('/METHOD=folder', '/LAN=1', '/FAKEADMIN=') `
    -ExpectInLog @(Get-NetPage ('\[x\] Allow access from other devices on the network: Makes n8n accessible to all devices on the local network\. Adds a rule to Windows Firewall \(administrator rights required\)\.' + $tip +
        'Not required if n8n is used on this computer only\. The rule allows incoming connections from the local network to the port of n8n\.'))

# --- access from other devices with WSL2 -------------------------------------
# n8n listens on :: in Linux. Windows has it at [::1] then, and passes its own port on to that. The forwarding and the rule are added with one prompt. Setup tests the
# connection before it installs n8n. /FAKEWSLNETMODE= is the network mode of the distribution, and /FAKEFORWARDTEST="loopback:<error>" is a test that fails.
$forward = 'netsh interface portproxy add v4tov6 listenport=5678 listenaddress=0.0.0.0 connectport=5678 connectaddress=::1'
$unforward = 'netsh interface portproxy delete v4tov6 listenport=5678 listenaddress=0.0.0.0'
$addsForwarding = @("$unforward >nul || ver>nul", $forward)
# The commands for the rule (see Get-RuleCommands), and these behind them in the same prompt
function Get-WithForwarding([string]$rule, [string[]]$commands) {
    return $rule.Substring(0, $rule.Length - 5) + [regex]::Escape((($commands | ForEach-Object { " && ($_)" }) -join '')) + '\r?\n'
}
function Get-LanSummary([string]$forwarding, [string]$rule) { return "(?m)^Port forwarding:\r?\n +$forwarding\r?\n\r?\n" + (Get-RuleSummary $rule).Replace('(?m)^', '') }
function Test-LanRecord([string]$name, [string[]]$lines) {
    $there = @(Get-Content (Join-Path $work "$name\n8n-installer.ini") -ErrorAction SilentlyContinue | Where-Object { $_ -match '^(lan|firewall|forwarding)=' } | Sort-Object) -join ', '
    Check ($there -ceq (($lines | Sort-Object) -join ', ')) "the record says about the network: $($lines -join ', ') (there is: $there)"
}
$inLinuxLan = @('/METHOD=wsl', $fakeWsl, '/WSLDISTRO=Ubuntu', '/LAN=1')
$hasBoth = $hasRule + '/FAKENETSH="0.0.0.0 5678 ::1 5678"'
$addsBoth = "(?s)== Configuring port forwarding and Windows Firewall\.\.\.\r?\n.*$(Get-WithForwarding (Get-RuleCommands 5678) $addsForwarding).*$($ruleAdded -f 5678)"
$removesBoth = Get-WithForwarding (Get-RuleCommands -Remove 5678) $unforward
$testsLan = '== Testing access from other devices\.\.\.\r?\n'
$isForwarded = 'Port 5678 is forwarded to WSL2\.\r?\n'
$lanReadme = '(?s)--- README\.txt would contain:(?:(?!--- end of ).)*\nNETWORK ACCESS\r?\n-+\r?\n'
$lanReadmeOff = $lanReadme + 'n8n is accessible from this computer only\.\r?\n\r?\nTo allow access from other devices on the network, run the installer again,\r?\n'
$lanReadmeOn = $lanReadme + 'n8n is accessible from other devices on the network at this address:\r?\n\r?\n   http://<address of this computer>:5678\r?\n(?:(?!--- end of ).)*'
$noLan = 'Other devices cannot access n8n'

Test-Case -Name 'wsllan-nat' -InstallArgs ($inLinuxLan + '/FAKEADMIN=') -StopShortcut -ExpectNotInLog @($twoPrompts, $noLan, 'net start ') `
    -ExpectInLog @((Get-NetPage ('\[x\] Allow access from other devices on the network: Makes n8n accessible to all devices on the local network\. Configures port forwarding and Windows Firewall ' +
                '\(administrator rights required\)\.' + $tip + '[^\r\n]+')), (Get-LanSummary 'Forward port 5678 to WSL2 \(administrator rights required\)' $ruleLine),
        "$addsBoth.*$isForwarded.*${testsLan}.*The connection test succeeded: http://192\.168\.1\.10:5678\r?\n.*$linuxGets",
        ($settingsWith + 'set "N8N_LISTEN=::"'), '#update-n8n; export N8N_SECURE_COOKIE=false;',
        ($lanReadmeOn + 'The installer added a port forwarding \(0\.0\.0\.0:5678 to \[::1\]:5678\) and the\r?\nfirewall rule "n8n \(port 5678\)"\. The uninstaller removes both\.\r?\n' +
            '.*' + [regex]::Escape($unforward) + '\r?\n')) `
    -CheckLog { Test-LanRecord 'wsllan-nat' 'lan=1', 'firewall=n8n (port 5678)', 'forwarding=0.0.0.0 5678 ::1 5678' } `
    -UninstallArgs $hasBoth -UninstallNotIn @('Could not be removed', $twoPrompts) `
    -UninstallIn @("(?s)== Removing the port forwarding\.\.\.\r?\n.*$removesBoth.*The port forwarding from 0\.0\.0\.0:5678 to \[::1\]:5678 was removed\.\r?\n.*\n== Deleting files\.\.\.", ($ruleRemoved -f 5678))
# With mirrored networking the distribution has the network of Windows, so only the rule is needed.
Test-Case -Name 'wsllan-mirrored' -InstallArgs ($inLinuxLan + @('/FAKEADMIN=', '/FAKEWSLNETMODE=mirrored')) -StopShortcut -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectNotInLog @('portproxy (?:add|delete)', '(?m)^Port forwarding:', $testsLan, $noLan) `
    -ExpectInLog @((Get-RuleSummary $ruleLine), "(?s)$(Get-RuleCommands 5678).*$($ruleAdded -f 5678)", ($settingsWith + 'set "N8N_LISTEN=0\.0\.0\.0"'),
        ($lanReadmeOn + 'The installer added the firewall rule "n8n \(port 5678\)"\. The uninstaller\r?\nremoves it\.\r?\n')) `
    -CheckLog { Test-LanRecord 'wsllan-mirrored' 'lan=1', 'firewall=n8n (port 5678)' }
Test-Case -Name 'wsllan-declined' -InstallArgs ($inLinuxLan + '/FAKEADMIN="no|"') -StopShortcut -ExpectNotInLog @($twoPrompts, $isForwarded, $testsLan, 'Windows Firewall may') `
    -ExpectInLog @(($askAgain -f 'The port forwarding and the firewall rule were not added because administrator rights were not granted\.', $confirm, 'Continue without access from other devices'),
        (Get-RuleNote "$noLan because the port forwarding was not added\. To add it, run Setup again and select Repair n8n\."), ($settingsWith + 'set "N8N_LISTEN=0\.0\.0\.0"'), $lanReadmeOff) `
    -CheckLog { Test-LanRecord 'wsllan-declined' 'lan=1', 'firewall=declined', 'forwarding=declined' } -UninstallArgs $hasRule -UninstallNotIn @($noAdmin, 'Could not be removed')
# n8n cannot be opened through the forwarding, so it goes again, and n8n works on this computer.
Test-Case -Name 'wsllan-test-loopback' -InstallArgs ($inLinuxLan + @('/FAKEADMIN=', '/FAKEFORWARDTEST="loopback:Unable to connect to the remote server"')) -StopShortcut -UninstallArgs $hasRule -UninstallIn $ruleGoes `
    -ExpectInLog @(("$addsBoth.*${testsLan}.*http://\[::1\]:5678.*Unable to connect to the remote server.*== Removing the port forwarding\.\.\.\r?\n.*as administrator: " + [regex]::Escape("($unforward)") + "\r?\n.*$linuxGets"),
        (Get-RuleNote "$noLan because the port forwarding to WSL2 does not work\. The port forwarding was removed\."), ($settingsWith + 'set "N8N_LISTEN=0\.0\.0\.0"'), $lanReadmeOff) `
    -CheckLog { Test-LanRecord 'wsllan-test-loopback' 'lan=1', 'firewall=n8n (port 5678)', 'forwarding=declined' }
# Somebody has set up a forwarding of this port by hand.
Test-Case -Name 'wsllan-foreign' -InstallArgs ($inLinuxLan + @('/FAKEADMIN=', '/FAKENETSH="0.0.0.0 5678 172.20.1.2 5678"', '/FAKEANSWER=yes')) -StopShortcut -UninstallArgs $hasBoth -ExpectNotInLog @('already in use', $twoPrompts) `
    -ExpectInLog @(('(?s)\? Port 5678 is already forwarded to 172\.20\.1\.2:5678\.\s+This port forwarding was not created by Setup\. n8n in WSL2 requires its own port forwarding\.\s+Do you want to replace it\?\s+-> 1\r?\n.*' +
            (Get-WithForwarding (Get-RuleCommands 5678) (@('netsh interface portproxy delete v4tov4 listenport=5678 listenaddress=0.0.0.0') + $addsForwarding)) + ".*$isForwarded.*$testsLan"))
# Later runs. An update finds both in Windows and changes nothing. Without the box both go, and they come back when the new n8n does not start.
$lanRecord = $inUbuntu.Clone(); $lanRecord.lan = '1'; $lanRecord.firewall = 'n8n (port 5678)'; $lanRecord.forwarding = '0.0.0.0 5678 ::1 5678'
$lanSettings = New-Settings @{ 'set "N8N_PORT=5691"' = 'set "N8N_PORT=5678"'; 'set "N8N_LISTEN=0.0.0.0"' = 'set "N8N_LISTEN=::"' } @() $wslSettings
Test-Case -Name 'wsllan-update' -Record $lanRecord -Settings $lanSettings -InstallArgs ($againInLinux + '/WSLDISTRO=Ubuntu' + $hasBoth) -StopShortcut -ExpectFile $untouched -UninstallArgs $hasBoth `
    -ExpectInLog @('Method: wsl\s+Port: 5678\s+All devices: 1', ($lanReadmeOn + 'The installer added a port forwarding ')) -ExpectNotInLog @($noAdmin, '(?m)^Port forwarding:', $testsLan, 'already in use', $noLan)
$lan246 = $lanRecord.Clone(); $lan246.n8n_version = '2.46.6'
Test-Case -Name 'wsllan-off-fails' -Record $lan246 -Settings $lanSettings -PreCreate @('start-n8n.cmd') -InstallArgs ($linuxUpdate + $cannotStart + @($has246There, '/WSLDISTRO=Ubuntu', '/LAN=0') + $hasBoth) -ExpectExit 3 `
    -ExpectInLog @((Get-LanSummary 'Remove the forwarding of port 5678 \(administrator rights required\)' $noMoreLine),
        "(?s)$removesBoth.*The port forwarding from 0\.0\.0\.0:5678 to \[::1\]:5678 was removed\..*FAILED: .*$(Get-WithForwarding (Get-RuleCommands 5678) $forward).*The port forwarding from [^\r\n]+ was restored\..*$oldStarts",
        ($settingsWith + 'set "N8N_LISTEN=0\.0\.0\.0"'))
# Nobody is there to answer the prompt.
Test-Case -Name 'wsllan-silent' -InstallArgs ($inLinuxLan + '/FAKESILENT=user') -StopShortcut -ExpectNotInLog @($noAdmin, '/LAN is ignored', 'No firewall rule was added', $testsLan) `
    -ExpectInLog @("No port forwarding was added for port 5678 because Setup does not run as administrator\. $noLan\.", ($settingsWith + 'set "N8N_LISTEN=0\.0\.0\.0"'), $lanReadmeOff) `
    -CheckLog { Test-LanRecord 'wsllan-silent' 'lan=1' }
# A move to Docker was cut off after it had removed a forwarding that somebody had set up (see change_forwarding in move.iss).
$wasMoving = $inUbuntu.Clone(); $wasMoving.change_forwarding = '0.0.0.0 5678 172.20.1.2 5678'
Test-Case -Name 'wsllan-restored' -Record $wasMoving -InstallArgs ($againInLinux + @('/WSLDISTRO=Ubuntu', '/FAKEADMIN=')) -StopShortcut -ExpectNotInLog @($testsLan, 'N8N_LISTEN=::') `
    -ExpectInLog @(("(?s)as administrator: " + [regex]::Escape('(netsh interface portproxy add v4tov4 listenport=5678 listenaddress=0.0.0.0 connectport=5678 connectaddress=172.20.1.2)') +
            '\r?\n.*n8n-installer\.ini: forwarding=0\.0\.0\.0 5678 172\.20\.1\.2 5678\r?\n'))
# --- what could not be deleted goes the next time -----------------------------
# Something can be in use when Setup wants to delete it, or Docker is not running. Setup writes that into the part [leftovers] of the install
# record, and the next run on this n8n tries it again: an update, a repair, a restore, a move, and the uninstaller.
$forgetsIt = 'n8n-installer\.ini: \[leftovers\] removed: '
$fromBefore = ' \(left from a previous update\)\r?\n'
$dockerIsBusy = 'Error response from daemon: device or resource busy'
$someFail = @{ DryRunSwitch = '/DRYRUN=fail' }
function Get-Failing([string]$command, [string]$said = $dockerIsBusy) { return @("/FAKEFAIL=`"$command`"", "/FAKETOOLSAID=`"$said`"") }

# The first time: the container from before Docker Compose, and an image.
Test-Case -Name 'leftover-container' @someFail -Record $from031 -StopShortcut -InstallArgs ($dockerData + (Get-Failing 'docker rm flows-before-update')) `
    -ExpectInLog @("(?s)docker compose up -d.*docker rm flows-before-update`"\r?\n.*${remembers}container\|id-of-flows-before-update\|flows-before-update\r?\n",
        ($lastPage + "The previous container flows-before-update could not be deleted\. $retries\. $dockerIsBusy\."))
Test-Case -Name 'leftover-container-gone' @someFail -Record $from031 -StopShortcut -InstallArgs ($dockerData + (Get-Failing 'docker rm flows-before-update' 'Error response from daemon: No such container: flows-before-update')) `
    -ExpectInLog @('docker rm flows-before-update"') -ExpectNotInLog @($remembers, 'could not be deleted')
Test-Case -Name 'leftover-image' @someFail @has246 -StopShortcut -Left @('.env') -InstallArgs ($dockerData + (Get-Failing 'docker rmi docker.io/n8nio/n8n:2.46.6')) `
    -ExpectInLog @(($remembers + 'image\|[^|\r\n]*\|docker\.io/n8nio/n8n:2\.46\.6\r?\n'), ($lastPage + "The previous Docker image docker\.io/n8nio/n8n:2\.46\.6 could not be deleted\. $retries\. $dockerIsBusy\."))

# The next run. All of it goes before n8n is stopped, and only the log says so. The uninstaller does the same.
$leftInDocker = @('container|3f2a9c|flows-before-update', 'image|sha256:0a1b|docker.n8n.io/n8nio/n8n:2.45.0', 'project|old|old-n8n', 'migration|tried|tried-n8n|tried_data')
$leftThere = $leftInDocker + 'folder|||D:\data\.n8n.old'
$dockerForgets = @($leftInDocker | ForEach-Object { $forgetsIt + [regex]::Escape($_) + '\r?\n' })
$dockerIsRid = (@(('docker rm 3f2a9c"\r?\n.*Deleted: Docker container flows-before-update' + $fromBefore), ('docker rmi docker\.n8n\.io/n8nio/n8n:2\.45\.0"\r?\n.*Deleted: Docker image docker\.n8n\.io/n8nio/n8n:2\.45\.0' + $fromBefore),
            ('docker rm -f -v old-n8n"\r?\n.*Deleted: Docker container old-n8n' + $fromBefore), ('docker rm -f -v old-runners-1"\r?\n.*docker network rm old_default"\r?\n.*Deleted: Docker network old_default' + $fromBefore),
            ('docker rm -f -v tried-n8n"\r?\n.*docker volume rm tried_data"\r?\n.*Deleted: Docker volume tried_data' + $fromBefore)) -join '.*')
$folderGoes = 'would delete D:\\data\\\.n8n\.old\r?\n.*Deleted: D:\\data\\\.n8n\.old' + $fromBefore
Test-Case -Name 'leftover-retry' @has246 -Leftovers $leftThere -StopShortcut -Left @('.env') -InstallArgs $dockerData `
    -ExpectInLog ($dockerForgets + @(($forgetsIt + 'folder\|'), "(?s)== Removing the previous version\.\.\.\r?\n.*$dockerIsRid.*$folderGoes.*docker-pull\.ps1.*docker compose stop")) -ExpectNotInLog @('could not be deleted') `
    -UninstallIn ($dockerForgets + "(?s)$dockerIsRid.*$folderGoes") -UninstallNotIn @('Could not be removed: ')
Test-Case -Name 'leftover-gone' @someFail @has246 -Leftovers $leftInDocker[0] -StopShortcut -Left @('.env') -InstallArgs ($dockerData + (Get-Failing 'docker rm 3f2a9c' 'Error response from daemon: No such container: 3f2a9c')) `
    -ExpectInLog @($dockerForgets[0]) -ExpectNotInLog @('could not be deleted', 'Deleted: ')

# It still cannot be deleted. The last page says so again, the rest of the update goes on, and the uninstaller names it.
$unused = "The following Docker items are no longer used and could not be deleted\. ${retries}:\r?\n"
$cutItems = 'The last migration to Docker was interrupted\. The following items could not be deleted{0}\. ' + $retries + ':\r?\n'
$folderStays = 'A folder that is no longer required could not be deleted: {0}\. ' + $retries + '\.'
$staysBusy = "Docker container {0}\r?\n$dockerIsBusy\r?\n"
Test-Case -Name 'leftover-again' @someFail @has246 -Leftovers $leftThere -StopShortcut -Left @('.env') -InstallArgs ($dockerData + (Get-Failing 'docker rm ') + '/FAKEHELD=.n8n.old') `
    -ExpectInLog @(($lastPage + $unused + ($staysBusy -f 'flows-before-update') + ($staysBusy -f 'old-n8n') + ($staysBusy -f 'old-runners-1')), ($lastPage + ($cutItems -f '') + ($staysBusy -f 'tried-n8n')),
        ($lastPage + ($folderStays -f 'D:\\data\\\.n8n\.old')), $dockerForgets[1], '(?s)docker compose stop.*docker compose up -d') `
    -ExpectNotInLog @($dockerForgets[0], $dockerForgets[2], $dockerForgets[3], ($forgetsIt + 'folder'), 'Deleted: Docker container') `
    -BlockedArgs (@('/DRYRUN=fail', '/FAKEHELD=.n8n.old') + (Get-Failing 'docker rm ')) `
    -BlockedIn @(('Could not be removed: ' + ($staysBusy -f 'flows-before-update')), ('Could not be removed: ' + ($staysBusy -f 'old-n8n')), 'Could not be removed: D:\\data\\\.n8n\.old\r?\n') -BlockedNotIn @($dockerForgets[0], $retries)

# An n8n without Docker. Docker Desktop is not started for this.
$folderAgain = @{ Record = $inFolder; PreCreate = $withStart; N8nThere = '2.46.6'; AfterUninstall = $onlyDataLeft }
$triedOnes = 'Docker container tried-n8n\r?\nDocker volume tried_data\r?\n'
$noConnection = 'The connection to Docker failed\. Start Docker Desktop, then uninstall n8n again\.'
Test-Case -Name 'leftover-no-docker' @folderAgain -Leftovers $leftInDocker -InstallArgs ($folderUpdate + '/FAKEDOCKER=stopped') -ExpectNotInLog @('docker rm', $forgetsIt) `
    -ExpectInLog @(($lastPage + $unused + 'Docker container flows-before-update\r?\nDocker image docker\.n8n\.io/n8nio/n8n:2\.45\.0\r?\nDocker container old-n8n\r?\nError: Docker Desktop is not running\.\r?\n'),
        ($lastPage + ($cutItems -f ' because Docker is not running') + $triedOnes)) `
    -BlockedArgs (@('/DRYRUN=fail') + (Get-Failing 'docker version' 'error during connect: the pipe was not found')) `
    -BlockedIn @("(?s)Could not be removed: Docker container flows-before-update\r?\n.*Docker container old-n8n\r?\n$triedOnes$noConnection") -BlockedNotIn @('docker rm', $forgetsIt) -UninstallIn ($dockerForgets + "(?s)$dockerIsRid")
Test-Case -Name 'leftover-docker-error' @folderAgain -Leftovers $leftInDocker[3] -InstallArgs ($folderUpdate + @('/FAKEDOCKER=failed', '/FAKEDOCKERMSG="request returned 500 Internal Server Error"')) -ExpectNotInLog @('docker rm', $forgetsIt) `
    -ExpectInLog @($lastPage + ($cutItems -f '') + $triedOnes + 'Error: Docker returned an error\. [^\r\n]*request returned 500 Internal Server Error\.')
# Docker Desktop was uninstalled, and has taken its containers along.
Test-Case -Name 'leftover-docker-gone' @folderAgain -Leftovers $leftInDocker -InstallArgs ($folderUpdate + '/FAKEDOCKER=missing') -ExpectInLog $dockerForgets -ExpectNotInLog @('docker rm', 'could not be deleted', 'Deleted: ')

# The names have an owner again. What belongs to the n8n of today is never deleted, only what is left of the other one. And a line that
# only a later version knows stays.
$itsNamesNow = @('project|flows|flows', 'migration|flows|flows|flows_data', 'migration|flows|flows|n8n_data', 'something|new|1')
Test-Case -Name 'leftover-used' @has246 -Leftovers $itsNamesNow -StopShortcut -Left @('.env') -InstallArgs $dockerData `
    -ExpectInLog (@($itsNamesNow[0..2] | ForEach-Object { $forgetsIt + [regex]::Escape($_) + '\r?\n' }) + ('docker volume rm n8n_data"\r?\n.*\r?\n?Deleted: Docker volume n8n_data' + $fromBefore)) `
    -ExpectNotInLog @('docker rm -f -v flows', 'docker network rm', 'docker volume rm flows_data', ($forgetsIt + 'something'), 'could not be deleted')

# A folder where data was set aside. Linux deletes it itself, and a distribution that was unregistered has taken it along.
Test-Case -Name 'leftover-folder' -InstallArgs ($folderUpdate + $cannotStart + '/FAKEHELD=.n8n.old') @ofOwnFolder -ExpectExit 3 `
    -ExpectInLog @(($remembers + 'folder\|\|\|[^\r\n]*\\leftover-folder\\\.n8n\.old\r?\n'), ('(?s)\nThe last message: [^\r\n]*\r?\n.*' + ($folderStays -f '[^\r\n]*\\leftover-folder\\\.n8n\.old')))
Test-Case -Name 'leftover-folder-linux' @someFail -InstallArgs ($linuxUpdate + $cannotStart + $has246There + (Get-Failing "rm -rf '/home/ken/.n8n.old'" 'rm: cannot remove /home/ken/.n8n.old: Device or resource busy')) @inLinuxNow -ExpectExit 3 `
    -ExpectInLog @(($remembers + 'folder\|Ubuntu\|\|/home/ken/\.n8n\.old\r?\n'), ('(?s)\nThe last message: [^\r\n]*\r?\n.*' + ($folderStays -f '/home/ken/\.n8n\.old \(Ubuntu\)')))
# The first install into a folder fails, on a Linux where an n8n was installed by hand. There is no install record after that.
Test-Case -Name 'leftover-folder-first' @someFail -InstallArgs ($linuxUpdate + $cannotStart + $has246There + @('/FAKEANSWER=yes', '/WSLDISTRO=Ubuntu') + (Get-Failing "rm -rf '/home/ken/.n8n.old'" 'rm: cannot remove /home/ken/.n8n.old: Device or resource busy')) `
    -ExpectExit 3 -ExpectInLog @('(?s)\nThe last message: [^\r\n]*\r?\n.*A folder that is no longer required could not be deleted\. Delete it manually: /home/ken/\.n8n\.old \(Ubuntu\)') -ExpectNotInLog @($remembers, $retries)
Test-Case -Name 'leftover-folder-linux-retry' -InstallArgs ($linuxUpdate + $has246There) -Record $knows246 -PreCreate 'start-n8n.cmd' -StopShortcut -Leftovers @('folder|Ubuntu||/home/ken/.n8n.old', 'folder|Fedora||/root/.n8n.old') `
    -ExpectInLog @("(?s)${inLinux}chmod -R u\+rwX '/home/ken/\.n8n\.old' 2>/dev/null; rm -rf '/home/ken/\.n8n\.old'`"\r?\n.*Deleted: /home/ken/\.n8n\.old \(Ubuntu\)$fromBefore.*== Creating a backup",
        ($forgetsIt + 'folder\|Ubuntu\|'), ($forgetsIt + 'folder\|Fedora\|')) -ExpectNotInLog @('-d Fedora', 'could not be deleted')
# A name that is free means that this folder is gone. The next folder with that name can hold data that is in no backup, so the line goes first.
Test-Case -Name 'leftover-folder-new' -InstallArgs ($folderUpdate + $cannotStart + '/FAKEHELD=.n8n.old') @ofOwnFolder -ExpectExit 3 -Leftovers "folder|||$work\leftover-folder-new\.n8n.old" `
    -ExpectInLog @("(?s)== Creating a backup.*${forgetsIt}folder\|\|\|[^\r\n]*\\\.n8n\.old\r?\n.*n8n-installer\.ini: change_aside=[^\r\n]*\\\.n8n\.old\r?\n.*${remembers}folder\|\|\|[^\r\n]*\\\.n8n\.old\r?\n")

# The files of a move that was cut off, and the settings file that had to make room for them.
$cutWithFiles = $inFolder + $cutMove + @{ change_env = '.env.old' }
$cutWithFiles.Remove('change_volume')
Test-Case -Name 'leftover-files' -Record $cutWithFiles -PreCreate ($withStart + @('compose.yml', '.env.old')) -N8nThere '2.46.6' -DotEnv $aDotEnv -InstallArgs ($folderUpdate + @('/FAKEDOCKER=stopped', '/FAKEHELD="compose.yml;.env"')) `
    -ExpectInLog @(($remembers + 'file\|\d+-\d+\|\.env\|\.env\.old\r?\n'), ($remembers + 'file\|\d+-\d+\|compose\.yml\|\r?\n'),
        ($lastPage + ($cutItems -f '') + ($isHeld -f '\.env') + '\r?\n' + ($isHeld -f 'compose\.yml') + '\r?\n')) -ExpectNotInLog @('would rename [^\r\n]*\\\.env\.old ') `
    -AfterUninstall { param($dir) Test-Left $dir '.n8n', '.env', '.env.old', 'compose.yml' }
# One that was changed since then belongs to somebody now, and stays. So does one with that name in another install option.
function Get-Stamp([string]$path) { $file = Get-Item -LiteralPath $path -Force; return "$($file.Length)-$($file.LastWriteTimeUtc.ToFileTimeUtc())" }
function New-LeftFiles([string]$case) {
    $dir = Join-Path $work $case
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    foreach ($name in 'compose.yml', '.env', '.env.old', 'n8n-task-runners.json') { Set-Content -Path (Join-Path $dir $name) -Value 'test' }
    return @("file|$(Get-Stamp "$dir\compose.yml")|compose.yml|", "file|$(Get-Stamp "$dir\.env")|.env|.env.old", 'file|5-1|n8n-task-runners.json|', 'file|5-1|searxng-settings.yml|')
}
$leftFiles = if (-not $Only -or 'leftover-files-retry' -match $Only) { New-LeftFiles 'leftover-files-retry' } else { @() }
$filesForgotten = @($leftFiles | ForEach-Object { $forgetsIt + [regex]::Escape($_) + '\r?\n' })
Test-Case -Name 'leftover-files-retry' -Record $inFolder -PreCreate $withStart -N8nThere '2.46.6' -Leftovers $leftFiles -InstallArgs $folderUpdate `
    -ExpectInLog ($filesForgotten + ("(?s)would delete [^\r\n]*\\compose\.yml\r?\n.*Deleted: [^\r\n]*\\compose\.yml$fromBefore.*would delete [^\r\n]*\\\.env\r?\n.*would rename [^\r\n]*\\\.env\.old to [^\r\n]*\\\.env\r?\n.*== Creating a backup")) `
    -ExpectNotInLog @('would delete [^\r\n]*\\(n8n-task-runners\.json|searxng-settings\.yml)', 'could not be deleted') `
    -AfterUninstall { param($dir) Test-Left $dir '.n8n', '.env', '.env.old', 'compose.yml', 'n8n-task-runners.json' }
$leftFiles = if (-not $Only -or 'leftover-files-docker' -match $Only) { New-LeftFiles 'leftover-files-docker' } else { @() }
Test-Case -Name 'leftover-files-docker' @has246 -Leftovers $leftFiles -StopShortcut -InstallArgs $dockerData -ExpectInLog @($forgetsIt + 'file\|\d+-\d+\|compose\.yml\|') -ExpectNotInLog @('would delete [^\r\n]*\\(compose\.yml|\.env)\r?\n', 'would rename [^\r\n]*\\\.env\.old ') `
    -AfterUninstall { param($dir) Test-Left $dir '.env', '.env.old', 'compose.yml', 'n8n-task-runners.json' }

# What a move has made in Docker, with another error than a Docker that is not running. And the containers of an n8n that a restore has replaced.
Test-Case -Name 'leftover-move-volume' @someFail @ofCutMove -InstallArgs ($folderUpdate + '/FAKEDOCKER=ready' + (Get-Failing 'docker volume rm')) `
    -ExpectInLog @(($remembers + 'migration\|n8n\|n8n\|n8n_data\r?\n'), ($lastPage + ($cutItems -f '') + "Docker volume n8n_data\r?\n$dockerIsBusy\r?\n")) -AfterUninstall $onlyDataLeft
# A backup that should have brought n8n back into Docker: it does not start there, and what was made for it cannot be deleted.
New-DockerBackup 'leftover-restore' $itsFiles $firstTry (Get-Before 'docker' 'restore')
Test-Case -Name 'leftover-restore' @someFail @folderToday -ExpectExit 3 -AfterUninstall $backupsStay `
    -InstallArgs ((Get-Restore 'leftover-restore') + $dockerHere + $cannotStart + (Get-Failing 'docker volume rm')) `
    -ExpectInLog @(($remembers + 'migration\|flows\|flows\|flows_data\r?\n'), (Get-LastMessage $noRestoring ("n8n version 2\.46\.6 did not start\.\r?\n\r?\n$todayStays\r?\n\r?\n$itsBackup\r?\n\r?\n" +
            "The installed files were removed, except:\r?\nDocker volume flows_data\r?\n$dockerIsBusy\r?\n$retries\.\r?\n\r?\nError: The database is damaged\.")))
New-CutOther 'leftover-older-containers'
$cutOtherDir.AfterUninstall = $backupsStay
Test-Case -Name 'leftover-older-containers' @someFail @cutOtherDir -Record $cutOther -StopShortcut `
    -InstallArgs ((Get-Restore 'leftover-older-containers' $cutOtherNow '2.50.17') + '/FAKEROW=1' + $dockerHere + (Get-Failing 'docker rm -f -v flows')) `
    -ExpectInLog @(($remembers + 'project\|flows\|flows\r?\n'), ($lastPage + $unused + ($staysBusy -f 'flows') + ($staysBusy -f 'flows-runners-1')))

# The container for Code nodes and the sandbox are found by what Docker Compose has written on them, so every run looks for them.
Test-Case -Name 'runner-stays' @someFail @inside -StopShortcut -Left @('.env') -InstallArgs ($dockerData + (Get-Failing 'docker rm -f -v flows-runners-1')) `
    -ExpectInLog @($lastPage + "The previous task runner container could not be deleted\. $retries\. $dockerIsBusy\.") -ExpectNotInLog @($remembers)
$otherRunner = Join-Path $work 'other-runner.ini'
Set-Content -Path $otherRunner -Encoding ascii -Value @('[parts]', 'container=flows|n8n||docker.io/n8nio/n8n:2.46.6|flows_data;mine-runners-1|runners|D:\elsewhere|ghcr.io/n8n-io/runners:2.46.6|')
Test-Case -Name 'runner-other-folder' @inside -StopShortcut -Left @('.env') -InstallArgs ($dockerData + "/FAKEPARTS=`"$otherRunner`"") -ExpectNotInLog @('docker rm -f -v')
$sandboxVolumes = Join-Path $work 'sandbox-volumes.ini'
Set-Content -Path $sandboxVolumes -Encoding ascii -Value @('[parts]', 'container=flows|n8n||docker.io/n8nio/n8n:2.46.6|flows_data', 'volume=flows_data;flows_sandbox-tls;flows_sandbox-api-data;flows_mine')
Test-Case -Name 'sandbox-volumes-left' @has246 -StopShortcut -Left @('.env') -InstallArgs ($dockerData + "/FAKEPARTS=`"$sandboxVolumes`"") -ExpectNotInLog @('sandbox was removed', 'docker rm -f') `
    -ExpectInLog @("(?s)$isDone.*docker volume rm flows_sandbox-tls flows_sandbox-api-data`"\r?\n.*Deleted: Docker volume flows_sandbox-tls${fromBefore}Deleted: Docker volume flows_sandbox-api-data$fromBefore")
$ofSandbox = "of the previous n8n Assistant sandbox could not be deleted\. $retries\. $dockerIsBusy\."
Test-Case -Name 'sandbox-containers-stay' @someFail @hasSandbox -StopShortcut -Left @('.env') -InstallArgs ($docker[0..1] + @($sandboxHub, '/SANDBOX=0') + (Get-Failing 'docker rm -f -v flows-sandbox')) -ExpectInLog @($lastPage + 'The containers ' + $ofSandbox)
Test-Case -Name 'sandbox-volumes-stay' @someFail @hasSandbox -StopShortcut -Left @('.env') -InstallArgs ($docker[0..1] + @($sandboxHub, '/SANDBOX=0') + (Get-Failing 'docker volume rm flows_sandbox')) -ExpectInLog @($lastPage + 'The volumes ' + $ofSandbox)

# --- an installation folder that was moved ------------------------------------
# Somebody has moved the folder of an n8n. Its entry in Windows Settings still has the old folder, and the ID in unins000.dat says which entry that
# is. /FAKEBROWSE=<folder> is what the person selects with the button on the first page, and without a folder that window was canceled.
$itsOld = Join-Path $work 'other-install'
$placeBefore = '[^\r\n]*\\other-install'
function Get-Browse([string]$folder) { return "/FAKEBROWSE=`"$(Join-Path $work $folder)`"" }
# What stands in the log at the end: the previous folder in the record, the uninstaller from there and its entry in Windows Settings.
function Get-Entry([string]$id = 'other') { return "\(dry run\) would delete HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\\{3E8EFF73-81C1-46E7-B2C0-1D0164C986A5\}-${id}_is1\r?\n" }
function Get-OldUninstaller([string]$case) { return "would delete [^\r\n]*\\$case\\unins000\.exe\r?\n.*would delete [^\r\n]*\\$case\\unins000\.dat\r?\n" }
function Get-MovedEnd([string]$case, [string]$from = $placeBefore, [string]$id = 'other') {
    return "(?s)$isDone.*n8n-installer\.ini: earlier_folders=$from\r?\n.*$(Get-OldUninstaller $case).*$(Get-Entry $id)"
}
$previousFolder = "(?m)^Installation folder:\r?\n +[^\r\n]*\\{0}\r?\n +Previous folder: $placeBefore\r?$"
$filesLeft = 'The previous folder still contains files: '
$nothingForgotten = @('earlier_folders=', 'would delete HKCU', 'would delete [^\r\n]*\\unins000')
$movedNotice = '(?m)^  The installation folder was moved to [^\r\n]*\\{0}\. Select {1} n8n to correct the paths\.\s*$'
$movedInDocker = @{ MovedFrom = 'other'; Record = $inDocker; DotEnv = (New-Settings -from $dotEnv); StopShortcut = $true; AfterUninstall = $onlyDotEnv }
$movedOwn = @{ MovedFrom = 'other'; PreCreate = $withStart; N8nThere = '2.46.6'; AfterUninstall = $onlyDataLeft }
$needsRepair = @{ have = '2.50.17'; state = 'newest'; newest = '2.50.17' }

# The first page says that it is not found. After Browse it is an n8n like any other, and the update corrects everything that has the old folder.
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder' @movedInDocker -NoDir -ExpectFile @{ '.env' = $newer } `
        -InstallArgs (@('/FAKECHOICE=update', $docker[2], (Get-Browse 'moved-folder')) + $allReady + (Set-Answer 'moved-folder' @($ownNewest, $update))) `
        -ExpectInLog @(($thisDocker + $gone + $without + $button), $n8nIsThere, ($movedNotice -f 'moved-folder', 'Update'), $isUpdate,
            "(?m)^  Installed: $docker2Now in [^\r\n]*\\moved-folder \(moved from $placeBefore\)\r?$", '(?m)^Folder: [^\r\n]*\\moved-folder\r?$',
            ($previousFolder -f 'moved-folder'), (Get-MovedEnd 'moved-folder')) `
        -ExpectNotInLog @('(?s)The first page: .*The first page: .*Installation not found', 'could not be deleted', $filesLeft, 'belongs to the folder')
    # A silent install has no page. The ID says it, too.
    Test-Case -Name 'moved-folder-silent' @movedInDocker -InstallArgs $docker -ExpectFile @{ '.env' = $newer } `
        -ExpectInLog @(($previousFolder -f 'moved-folder-silent'), (Get-MovedEnd 'moved-folder-silent'))
    # It does not start. Nothing is forgotten then, and the page finds the same again.
    Test-Case -Name 'moved-folder-fails' @movedInDocker -InstallArgs ($dockerData + $cannotStart) -ExpectExit 3 -ExpectInLog @('would put back [^\r\n]*\\n8n-installer\.ini') -ExpectNotInLog $nothingForgotten
}
# The folder was moved twice, and n8n was installed again after the first time. So two places are known. (Windows sorts their entries.)
if (-not $Only -or 'moved-folder-twice' -match $Only) { New-Uninstaller (Join-Path $work 'moved-folder-twice') 'other-2' 'unins001' }
Invoke-WithInstalls @($dockerGone, $dockerGone) {
    Test-Case -Name 'moved-folder-twice' @movedInDocker -InstallArgs $docker `
        -ExpectInLog @("(?s)earlier_folders=$placeBefore-2\|$placeBefore\r?\n.*\\unins000\.exe\r?\n.*\\unins000\.dat\r?\n.*\\unins001\.exe\r?\n.*\\unins001\.dat\r?\n", (Get-Entry), (Get-Entry 'other-2'))
}

# What was selected is not that n8n. Then the page stays what it was.
$noMovedOne = 'The folder [^\r\n]*\\{0} does not contain an n8n installation\.\r?\n\r?\nSelect the folder that contains the file n8n-installer\.ini\.\r?\n'
$anotherOne = 'The folder [^\r\n]*\\{0} belongs to a different installation\.\r?\n\r?\nSelect the new location of n8n \(Docker, port 5678, folder n8n-docker\)\.\r?\n'
$onePage = '(?s)The first page: .*The first page: '
Test-Page 'moved-folder-wrong' @($dockerGone) @($ownNewest) -With ($allReady + (Get-Browse 'no-n8n')) -Says @(($thisDocker + $gone), ('Message: ' + ($noMovedOne -f 'no-n8n'))) -SaysNot $onePage
Test-Page 'moved-folder-other' @($dockerGone, $ownFolder) @($ownNewest, $update) -With ($allReady + (Get-Browse 'other-install-2')) -Says @('Message: ' + ($anotherOne -f 'other-install-2')) -SaysNot $onePage
Test-Page 'moved-folder-canceled' @($dockerGone) @($ownNewest) -With ($allReady + '/FAKEBROWSE=') -Says @($thisDocker + $gone) -SaysNot @($onePage, 'does not contain an n8n', 'different installation')
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder-other-id' -NoDir -MovedFrom 'unknown' -Record $inDocker -ExpectExit 1 -InstallArgs (@('/PORT=1', (Get-Browse 'moved-folder-other-id'), (Set-Answer 'moved-folder-other-id' @($ownNewest))) + $allReady) `
        -ExpectInLog @('Message: ' + ($anotherOne -f 'moved-folder-other-id')) -ExpectNotInLog $onePage
    # Without unins000.dat it is this one, as no other one is missing.
    Test-Case -Name 'moved-folder-no-uninstaller' -NoDir -Record $inDocker -ExpectExit 1 -InstallArgs (@('/PORT=1', (Get-Browse 'moved-folder-no-uninstaller'), (Set-Answer 'moved-folder-no-uninstaller' @($ownNewest, $update))) + $allReady) `
        -ExpectInLog @(($movedNotice -f 'moved-folder-no-uninstaller', 'Update'))
}
# "Update n8n" in the Start menu still has the old folder. Setup updates itself, and the new one asks for the folder.
Test-Page 'start-menu-moved' @($dockerGone) @($newSetup) -With ($allReady + "/UPDATE=$itsOld") `
    -Says @(($thisDocker + $gone), "(?s)$getsSetup.*$startsSetup(?-s).*`"/UPDATE=[^`"\r\n]+\\other-install`" .*/WAITFOREXIT\r?\n")
# Two are missing. The ID says which one it is, and the other one stays missing.
$flowsGone = @{ Title = $ownFolder.Title; Date = '20261221'; Dir = 'Q:\flows' }
Invoke-WithInstalls @($dockerGone, $flowsGone) {
    Test-Case -Name 'moved-folder-two-missing' -NoDir -MovedFrom 'other-2' -Record $inFolder -ExpectExit 1 `
        -InstallArgs (@('/PORT=1', (Get-Browse 'moved-folder-two-missing'), (Set-Answer 'moved-folder-two-missing' @($ownNewest, $needsRepair))) + $allReady) `
        -ExpectInLog @("(?s)Installations not found: .*The first page: .*Installation not found: $docker2Now", ($movedNotice -f 'moved-folder-two-missing', 'Repair'),
            "(?m)^  Installed: $ownFolderNow in [^\r\n]*\\moved-folder-two-missing \(moved from Q:\\flows\)\r?$")
    Test-Case -Name 'moved-folder-not-identified' -NoDir -Record $inFolder -ExpectExit 1 -InstallArgs (@('/PORT=1', (Get-Browse 'moved-folder-not-identified'), (Set-Answer 'moved-folder-not-identified' @($ownNewest))) + $allReady) `
        -ExpectInLog @('Message: The installation in [^\r\n]*\\moved-folder-not-identified could not be identified because the file unins000\.dat is missing\.') -ExpectNotInLog $onePage
}

# It was on a drive that is not there now. Its letter can have changed, which the person says by selecting the folder. A silent install does not
# know that, so it leaves the entry of the other place alone.
$onQ = @{ Title = $docker2.Title; Date = '20261222'; Dir = 'Q:\n8n-docker' }
Invoke-WithInstalls @($onQ) {
    Test-Case -Name 'moved-folder-drive' @movedInDocker -NoDir -InstallArgs (@('/FAKECHOICE=update', $docker[2], (Get-Browse 'moved-folder-drive')) + $allReady + (Set-Answer 'moved-folder-drive' @($ownNewest, $update))) `
        -ExpectInLog @(($thisDocker + $noDrive + $without + $button), (Get-MovedEnd 'moved-folder-drive' 'Q:\\n8n-docker')) -ExpectNotInLog @($filesLeft, 'in Windows Settings was not changed')
    Test-Case -Name 'moved-folder-drive-silent' @movedInDocker -InstallArgs $docker -ExpectNotInLog ($nothingForgotten + 'Previous folder: ') `
        -ExpectInLog @('Drive Q: is not available\. The entry of Q:\\n8n-docker in Windows Settings was not changed\.\r?\n')
}
# The other folder still has its n8n, so this one is a copy. Its unins000.exe would uninstall the other n8n, so only that goes.
Invoke-WithInstalls @($ownFolder) {
    Test-Case -Name 'moved-folder-copied' @movedOwn -Record $inFolder -InstallArgs $folderUpdate -ExpectInLog @("(?s)$isDone.*$(Get-OldUninstaller 'moved-folder-copied')") `
        -ExpectNotInLog @('earlier_folders=', 'would delete HKCU', 'Previous folder: ')
}

# The settings files belong to the user, and lines in them can have the old folder. Setup corrects these, in every way to write a folder.
$new = 'C:\new'          # (stands for the folder of the case)
$linesBefore = @{
    'set "N8N_USER_FOLDER=%N8N_HOME%"' = "set `"N8N_USER_FOLDER=$itsOld\data`""
    'rem set "EXECUTIONS_DATA_PRUNE=true"' = @("set `"NODE_EXTRA_CA_CERTS=$($itsOld.ToUpper())\root.pem`" & rem $itsOld & more", "set `"N8N_RESTRICT_FILE_ACCESS_TO=$($itsOld.Replace('\', '/'));$itsOld-files;$itsOld old`"") }
$linesAfter = @{
    'set "N8N_USER_FOLDER=%N8N_HOME%"' = 'set "N8N_USER_FOLDER=%N8N_HOME%\data"'
    'rem set "EXECUTIONS_DATA_PRUNE=true"' = @('set "NODE_EXTRA_CA_CERTS=%N8N_HOME%\root.pem" & rem %N8N_HOME% & more', "set `"N8N_RESTRICT_FILE_ACCESS_TO=$($new.Replace('\', '/'));$itsOld-files;$itsOld old`"") }
function Get-Corrected([string]$text, [string]$case) { $dir = Join-Path $work $case; return $text.Replace('C:\\new', $dir.Replace('\', '\\')).Replace($new, $dir).Replace('C:/new', $dir.Replace('\', '/')) }
$dataInside = @{ MovedFrom = 'other'; PreCreate = $withStart + 'data\.n8n\database.sqlite'; N8nThere = '2.46.6'; Settings = (New-Settings $linesBefore); AfterUninstall = { param($dir) Test-Left $dir '.n8n', 'data', 'n8n-env.cmd' } }
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder-settings' @dataInside -Record $inFolder -InstallArgs $folderUpdate -ExpectFile @{ 'n8n-env.cmd' = (Get-Corrected (New-Settings $linesAfter) 'moved-folder-settings') } `
        -ExpectInLog @('(?m)^Data location:\r?\n +[^\r\n]*\\moved-folder-settings\\data\\\.n8n\r?$', '(?m)^Paths corrected: [^\r\n]*\\moved-folder-settings\\n8n-env\.cmd\r?$', "(?s)== Creating a backup\.\.\..*tar\.exe`"? .*\\moved-folder-settings\\data")
}
# In Docker it is .env, and the file with the user's own additions.
$envBefore = @("SHARED=$itsOld\shared", "SHARED_TOO=$($itsOld.Replace('\', '/'))/shared # in $itsOld", "OTHER=$itsOld-files")
$envAfter = @("SHARED=$new\shared", 'SHARED_TOO=C:/new/shared # in C:\new', "OTHER=$itsOld-files")
$override = "services:`n  n8n:`n    volumes:`n      - {0}\shared:/data/a`n      - `"{1}\\shared:/data/b`"`n      - {2}/shared:/data/c`n      - {3}:/data/d`n      - {0}-files:/data/e`n"
function Get-Override([string]$dir) { return $override -f $dir, $dir.Replace('\', '\\'), $dir.Replace('\', '/'), "/mnt/$($dir.Substring(0, 1).ToLower())$($dir.Substring(2).Replace('\', '/'))" }
$ofCase = Join-Path $work 'moved-folder-env'
$movedEnv = $movedInDocker.Clone()
$movedEnv.DotEnv = New-Settings -added $envBefore -from $dotEnv
$movedEnv.AfterUninstall = { param($dir) Test-Left $dir '.env', 'compose.override.yml' }
if (-not $Only -or 'moved-folder-env' -match $Only) {
    New-Item -ItemType Directory -Path $ofCase -Force | Out-Null
    [IO.File]::WriteAllText("$ofCase\compose.override.yml", (Get-Override $itsOld))
}
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder-env' @movedEnv -InstallArgs $docker `
        -ExpectFile @{ '.env' = (Get-Corrected (New-Settings -added $envAfter -from $dotEnv) 'moved-folder-env'); 'compose.override.yml' = (Get-Override $ofCase).Replace("$ofCase-files", "$itsOld-files") } `
        -ExpectInLog (Get-EnvLines @('N8N_VERSION=2.50.18', "SHARED=$ofCase\shared"))
}
# A $ has a meaning of its own in .env, so Setup cannot write a folder with one there. The last page says it then.
$dollarFolder = Join-Path $work 'moved-$folder'
$withShared = New-Settings -added $envBefore[0] -from $dotEnv
if (-not $Only -or 'moved-folder-env-dollar' -match $Only) {
    New-Uninstaller $dollarFolder 'other'
    Write-Record $dollarFolder $inDocker
    [IO.File]::WriteAllText("$dollarFolder\.env", $withShared)
}
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder-env-dollar' -NoDir -GoesTo 'moved-$folder' -StopShortcut -InstallArgs ($docker + "/DIR=`"$dollarFolder`"") -AfterUninstall $onlyDotEnv -ExpectFile @{ '.env' = $withShared.Replace('2.46.6', '2.50.18') } `
        -ExpectInLog @($lastPage + "The file [^\r\n]*\\moved-\`$folder\\\.env still contains the previous folder: $placeBefore\. Correct the path in the file, then restart n8n\.")
}
# Later runs do not touch these lines any more: somebody can have a new folder in the old place.
Test-Case -Name 'moved-folder-before' -Record ($inFolder + @{ earlier_folders = $itsOld }) -PreCreate $withStart -N8nThere '2.46.6' -Settings (New-Settings $linesBefore) -InstallArgs $folderUpdate -ExpectFile $untouched `
    -ExpectNotInLog @('earlier_folders=', 'Previous folder: ', 'Paths corrected: ') -AfterUninstall $onlyDataLeft
# But a backup from before the move has the settings of that time.
$sinceMoved = $folderToday.Clone(); $sinceMoved.Record = $inFolder + @{ earlier_folders = $itsOld }
New-NpmBackup 'moved-folder-restore' $inFolder (New-Settings -added ($itsLines + "set `"NODE_EXTRA_CA_CERTS=$itsOld\root.pem`""))
Test-Case -Name 'moved-folder-restore' @sinceMoved -InstallArgs ((Get-Restore 'moved-folder-restore') + $hasNode24) -AfterUninstall $backupsStay `
    -ExpectFile @{ 'n8n-env.cmd' = $itsSettingsHere + "set `"NODE_EXTRA_CA_CERTS=%N8N_HOME%\root.pem`"`r`n" } -ExpectInLog $isBack
$sinceMoved = $dockerToday.Clone(); $sinceMoved.Record = $dockerToday.Record + @{ earlier_folders = $itsOld }
$filesOfThen = $itsFiles.Clone(); $filesOfThen['.env'] = New-Settings -added "SHARED=$itsOld\shared" -from $dotEnv
New-DockerBackup 'moved-folder-restore-docker' $filesOfThen
Test-Case -Name 'moved-folder-restore-docker' @sinceMoved -InstallArgs ((Get-Restore 'moved-folder-restore-docker') + $dockerHere) -ExpectInLog @((Get-EnvLines "SHARED=$work\moved-folder-restore-docker\shared"), $isBack)

# What is left in the old place. Docker makes local-files there again when it starts the old container, and that goes when nothing is in it.
Invoke-WithInstalls @($dockerGone) {
    if (-not $Only -or 'moved-folder-files-left' -match $Only) {
        New-Item -ItemType Directory -Path "$itsOld\local-files" -Force | Out-Null
        Set-Content -Path "$itsOld\local-files\report.txt" -Value 'test'
    }
    Test-Case -Name 'moved-folder-files-left' @movedInDocker -InstallArgs $docker -ExpectInLog @((Get-MovedEnd 'moved-folder-files-left'), ($lastPage + $filesLeft + $placeBefore + '\\local-files\r?\n')) `
        -ExpectNotInLog @("would delete $placeBefore(\\local-files)?\r?\n")
}
Invoke-WithInstalls @($dockerGone) {
    if (-not $Only -or 'moved-folder-empty' -match $Only) { New-Item -ItemType Directory -Path "$itsOld\local-files" -Force | Out-Null }
    Test-Case -Name 'moved-folder-empty' @movedInDocker -InstallArgs $docker -ExpectInLog @("(?s)would delete $placeBefore\\local-files\r?\n.*would delete $placeBefore\r?\n") -ExpectNotInLog $filesLeft
}
# The new folder is inside the old one. There is nothing to say about that one then.
$inOldOne = @{ Title = $ownFolder.Title; Date = '20261221'; Dir = $work }
Invoke-WithInstalls @($inOldOne) {
    Test-Case -Name 'moved-folder-inside' @movedOwn -Record $inFolder -InstallArgs $folderUpdate -ExpectInLog @(Get-MovedEnd 'moved-folder-inside' '[^\r\n]*') -ExpectNotInLog @($filesLeft, "would delete $([regex]::Escape($work))\r?\n")
}

# The n8n command in a terminal gets the new folder.
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder-path' @movedOwn -Record $onPath -InstallArgs $folderUpdate -ExpectInLog @($command, 'would put [^\r\n]*\\moved-folder-path\\bin on the PATH', "would take $placeBefore\\bin off the PATH") -UninstallIn $offPath
}

# An update or a restore was interrupted, and then the folder was moved. What was set aside has moved with it.
New-FolderBackup 'moved-folder-cut-off'
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder-cut-off' -NoDir -MovedFrom 'other' -Record ($inFolder + $cutAlone + @{ change_aside = "$itsOld\.n8n.old" }) -PreCreate ($cutPart.PreCreate + '.n8n.old\database.sqlite') -N8nThere '2.46.6' -Settings $otherDevices `
        -InstallArgs ($updatesCut + @((Get-Browse 'moved-folder-cut-off'), (Set-Answer 'moved-folder-cut-off' $cutAnswer))) -AfterUninstall { param($dir) } `
        -ExpectInLog @('(?m)^  The installation folder was moved to [^\r\n]*\\moved-folder-cut-off\. The last restore was interrupted\. Select ',
            '(?s)\nThe last page: .*The data from before the last restore is not included in a backup and was kept in:\r?\n[^\r\n]*\\moved-folder-cut-off\\\.n8n\.old\r?\n') -ExpectNotInLog @("$placeBefore\\\.n8n\.old")
    # The same goes for what could not be deleted.
    Test-Case -Name 'moved-folder-leftovers' @movedOwn -Record $inFolder -Leftovers "folder|||$itsOld\.n8n.old" -InstallArgs $folderUpdate -ExpectNotInLog 'could not be deleted' `
        -ExpectInLog @("(?s)would delete [^\r\n]*\\moved-folder-leftovers\\\.n8n\.old\r?\n.*Deleted: [^\r\n]*\\moved-folder-leftovers\\\.n8n\.old$fromBefore.*$forgetsIt")
    # Every other operation corrects the paths too. A migration that was interrupted before the move has left a container with the old folder.
    $movedNow = $inFolderNow.Clone(); $movedNow.MovedFrom = 'other'
    Test-Case -Name 'moved-folder-move' @movedNow -StopShortcut -InstallArgs ($dockerData + (New-Found 'moved-folder-move' $foundNone)) -ExpectNotInLog $noFailure `
        -ExpectInLog @("docker-names\.ps1`" [^\r\n]* -Dir `"[^`"|]*\\moved-folder-move\|$placeBefore`"", (Get-MovedEnd 'moved-folder-move'), '(?m)^The last page: Migration Complete\r?$')
}
# The person has moved the folder and installed n8n there again with an earlier version of Setup. So the new folder has an entry of its own, and
# the old one is still in Windows Settings.
Invoke-WithInstalls @($dockerGone) {
    Test-Case -Name 'moved-folder-updated-before' @movedInDocker -NoDir -First ($docker + '/DOCKERVERSION=2') -InstallArgs (@('/FAKECHOICE=update', $docker[2]) + $allReady + (Set-Answer 'moved-folder-updated-before' @($ownNewest, $update))) `
        -ExpectInLog @(($movedNotice -f 'moved-folder-updated-before', 'Update'), (Get-MovedEnd 'moved-folder-updated-before')) -ExpectNotInLog @('Installations? not found: ', '  List: ')
}

# The containers and the volume keep the label with the old folder until Docker Compose makes them again, and a volume keeps it for good.
$oldLabel = Join-Path $work 'old-label-parts.ini'
Set-Content -Path $oldLabel -Encoding ascii -Value @('[parts]', "container=flows|n8n|$itsOld|docker.io/n8nio/n8n:2.46.6|flows_data", 'network=flows_default')
Test-Case -Name 'moved-folder-uninstall' -InstallArgs $docker -Record ($inDocker + @{ earlier_folders = "D:\first|$itsOld" }) -DotEnv (New-Settings -from $dotEnv) -StopShortcut -UninstallArgs "/FAKEPARTS=`"$oldLabel`"" `
    -UninstallIn @('docker rm -f -v flows"') -UninstallNotIn @('belongs to the folder') -Left '.env'
# Somebody has a new n8n in the old place, so what has that label can be the one of that n8n.
Invoke-WithInstalls @($docker2) {
    Test-Case -Name 'moved-folder-uninstall-taken' -InstallArgs $docker -Record ($inDocker + @{ earlier_folders = $itsOld }) -DotEnv (New-Settings -from $dotEnv) -StopShortcut -UninstallArgs "/FAKEPARTS=`"$oldLabel`"" `
        -UninstallIn @("The container flows was not removed because it belongs to the folder $placeBefore\.") -UninstallNotIn @('docker rm ') -Left '.env'
}

# With a folder that Setup has really made and that was moved then: its shortcuts are in the Start menu and on the desktop.
function Get-Menu([string]$name) { return Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\$name" }
function Install-Test([string]$dir, [string[]]$more = @()) { Invoke-Logged $Installer (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/SP-', '/DRYRUN', "/DIR=`"$dir`"") + $docker + $more) 'install' | Out-Null }
if (-not $Only -or 'moved-folder-shortcuts' -match $Only) {
    $before = Join-Path $work 'moved-from-here'
    $desktopIsFree = -not (Test-Path $onDesktop)
    Install-Test $before @(if ($desktopIsFree) { '/DESKTOP=1' })
    $itsKey = (Get-UninstallEntry $before).PSPath
    Set-Content -Path (Join-Path (Get-Menu 'moved-from-here') 'mine.txt') -Value 'test'
    Move-Item -Path $before -Destination (Join-Path $work 'moved-folder-shortcuts')
    Test-Case -Name 'moved-folder-shortcuts' -Record $inDocker -DotEnv (New-Settings -from $dotEnv) -StopShortcut -InstallArgs $docker[1..2] -AfterUninstall $onlyDotEnv `
        -ExpectInLog @("(?s)earlier_folders=[^\r\n]*\\moved-from-here\r?\n.*would delete [^\r\n]*\\Programs\\moved-from-here\\Uninstall n8n\.lnk\r?\n.*would delete [^\r\n]*\\Programs\\moved-from-here\\Start n8n\.lnk\r?\n.*$(Get-Entry '[0-9a-f]{8}')",
            "desktop shortcut $([int]$desktopIsFree)") -ExpectNotInLog @('mine\.txt', 'would delete [^\r\n]*\\Programs\\moved-from-here\r?\n', 'would delete [^\r\n]*\\Desktop\\')
    Remove-Item -Path $itsKey -Force
    Remove-Item -Path (Get-Menu 'moved-from-here') -Recurse -Force
}
# The Start menu entry with the name of the old folder can be the one of another n8n.
if (-not $Only -or 'moved-folder-shortcuts-of-another' -match $Only) {
    $another = Join-Path $work 'elsewhere\other-install'
    Install-Test $another
    Invoke-WithInstalls @($dockerGone) {
        Test-Case -Name 'moved-folder-shortcuts-of-another' @movedInDocker -InstallArgs $docker -ExpectInLog @(Get-MovedEnd 'moved-folder-shortcuts-of-another') -ExpectNotInLog @('would delete [^\r\n]*\\Programs\\')
    }
    Invoke-Logged "$another\unins000.exe" @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/DRYRUN') 'uninstall' { $null -eq (Get-UninstallEntry $another) } | Out-Null
}

# --- Restore a backup: another n8n is in its place ----------------------------
# npm has one n8n for a user account, and a Linux distribution has one too. When a backup brings its n8n there, Setup asks first. Then the one that is
# there is backed up as well, and replaced. When this installer had installed it, its shortcuts, its entry in Windows Settings and its program files go
# at the end. Its settings and its backups stay.
$otherAccount = @{ method = 'global'; port = '5690'; lan = '0'; n8n_version = '2.50.17' }
$otherLinux = $inUbuntu.Clone(); $otherLinux.port = '5690'; $otherLinux.n8n_version = '2.50.17'
$otherDir = Join-Path $work 'other-install'
function Invoke-WithReplaced([hashtable]$record, [string]$settings, [scriptblock]$there) {
    Invoke-WithInstalls @(@{ Title = "n8n ($($record.method), port $($record.port), folder n8n-other)"; Date = '20261220'; Record = $record }) {
        foreach ($file in 'start-n8n.cmd', 'README.txt', 'support\wait-n8n.ps1', 'unins000.exe', 'backups\n8n-2.46.6-2026-12-01_06-40\backup.ini') {
            New-Item -ItemType Directory -Path (Split-Path -Parent "$otherDir\$file") -Force | Out-Null
            Set-Content -Path "$otherDir\$file" -Value 'test'
        }
        [IO.File]::WriteAllText("$otherDir\n8n-env.cmd", $settings)
        & $there
    }
}
# (The other one is the second in the list of the first page, when it is in there.)
function Get-Replacing([string]$case, [string]$answer = 'yes', [string[]]$data = $dockerHere) {
    return @('/FAKECHOICE=restore', '/FAKENUMBER=2.46.6', "/FAKEANSWER=$answer") + $allReady + (Set-Answer $case @($ownNewest, $ofToday, $ofToday)) + $data
}
$inOther = '[^\r\n]*\\other-install'
$thenReplaces = 'Setup creates a backup of it, then replaces it with n8n version 2\.46\.6 from the selected backup\. If n8n is running, it is stopped first\.\s+Do you want to continue\?\s+-> {0}'
$onlyReplaces = $thenReplaces.Replace('creates a backup of it, then replaces it', 'replaces it')
$asksAccount = '(?m)^\? Another npm global install exists for this user account: n8n version 2\.50\.17{0}\.\s+'
$asksAboutOurs = $asksAccount -f " \($inOther\)"
$asksLinux = '(?m)^\? n8n version 2\.50\.17 is already installed in Ubuntu\.\s+'
$isBackedUp = '(?m)^\s*Another npm global install \(n8n version 2\.50\.17\) is backed up and replaced\.\r?$'
$linuxIsBackedUp = '(?m)^\s*n8n version 2\.50\.17 in Ubuntu is backed up and replaced\.\r?$'
$itsShortcuts = "(?m)^Its shortcuts and its entry in Windows Settings are removed\. Its settings and backups are kept in $inOther\.\r?$"
$wasReplaced = 'n8n version 2\.50\.17 was replaced\. Its backup is available under Restore a backup\.'
$itsRest = "The settings and backups of the replaced installation were kept in $inOther\."
$backsUpAccount = 'Backing up n8n version 2\.50\.17 \(npm global install\)\r?\n.*' + (Get-Backup '2\.50\.17-' $windowsTar)
$writesItDown = "n8n-installer\.ini: change_replaced=\d+-\d+\|$inOther\r?\nn8n-installer\.ini: change_replaced_version=2\.50\.17\r?\nn8n-installer\.ini: change_replaced_backup=n8n-2\.50\.17-$anyTime\r?\n"
$othersGo = "== Removing the replaced installation\.\.\.\r?\n.*would delete HKCU\\[^\r\n]*-other_is1\r?\n.*would delete $inOther\\README\.txt\r?\n.*would delete $inOther\\start-n8n\.cmd\r?\n.*would delete $inOther\\support\r?\n" +
    ".*would delete $inOther\\unins000\.exe\r?\n.*would delete $inOther\\n8n-installer\.ini\r?\n.*n8n-installer\.ini: the replacement is complete\r?\n"
$othersStay = @("would delete $inOther\\(backups|n8n-env\.cmd)", "would delete $inOther\r?\n")
$nothingGoes = @('== Removing the replaced installation', 'would delete HKCU')
# (When the other one is as it was, nobody needs its new backup.)
$backupGoes = "would delete [^\r\n]*\\backups\\n8n-2\.50\.17-$anyTime\r?\n"
Invoke-WithEnv 'npm_config_prefix' $npmToday {
    Invoke-WithReplaced $otherAccount (New-Settings $forAccount) {
        New-NpmBackup 'replaces-global' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global' @dockerNow -InstallArgs (Get-Replacing 'replaces-global') -ExpectNotInLog ($othersStay + @('Rolling back', 'The last message: ', 'change_replaced_aside=[^\r\n]')) `
            -ExpectInLog @(($asksAboutOurs + ($thenReplaces -f 1)), $isBackedUp, $itsShortcuts, "$lastPage$wasReplaced\r?\n.*$itsRest",
                ("(?s)docker compose stop.*docker cp .*$stopsHere[^\r\n]*\\npm-today\\node_modules\\n8n\\\r?\n.*$backsUpAccount.*$writesItDown.*n8n-installer\.ini: method=global\r?\n" +
                    ".*$getsOld.*would write [^\r\n]*\\n8n-env\.cmd.*== Restoring data.*$dataIsOld.*$oldOneStarts.*$dockerGoes.*$isDone.*$othersGo"))
        # A no changes nothing.
        New-NpmBackup 'replaces-global-no' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-no' @dockerToday -InstallArgs (Get-Replacing 'replaces-global-no' 'no') -ExpectExit 1 -ExpectInLog @($asksAboutOurs + ($thenReplaces -f 0)) `
            -ExpectNotInLog @('docker compose stop', '== Creating a backup', 'n8n-installer\.ini: ')
        # Its data is always backed up, also with /BACKUP=0. That switch is about the n8n of today.
        New-NpmBackup 'replaces-global-backup-off' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-backup-off' @dockerNow -InstallArgs ((Get-Replacing 'replaces-global-backup-off') + '/BACKUP=0') -ExpectInLog @("(?s)$backsUpAccount.*$getsOld", ($lastPage + $wasReplaced)) `
            -ExpectNotInLog @('docker cp ', 'n8n-installer\.ini: change_backup')
        New-NpmBackup 'replaces-global-backup-fails' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-backup-fails' @dockerToday -InstallArgs ((Get-Replacing 'replaces-global-backup-fails') + @('/BACKUP=0', $copyFails)) -ExpectExit 3 -ExpectNotInLog (@($getsOld, 'n8n-installer\.ini: change') + $nothingGoes) `
            -ExpectInLog @('(?s)docker compose stop.*Backing up n8n version 2\.50\.17 \(npm global install\).*docker compose start', (Get-LastMessage $noRestoring "The backup could not be created\.\r?\n\r?\n$todayStays n8n was restarted\.\r?\n\r?\nError: $whyNot"))
        # The n8n of the backup does not start, so npm brings the other one back. It is started again when it ran.
        $otherRuns = "/FAKEPROCESSES=`"100|90|node.exe|'node' '$npmToday\node_modules\n8n\bin\n8n' start`""
        New-NpmBackup 'replaces-global-back' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-back' @dockerToday -InstallArgs ((Get-Replacing 'replaces-global-back') + $cannotStart + @('/FAKEINPLACE=3', $otherRuns)) -ExpectExit 3 -ExpectNotInLog ($nothingGoes + @('npm uninstall', $isDone)) `
            -ExpectInLog @("(?s)$writesItDown.*$getsOld.*== Verifying n8n version 2\.46\.6\.\.\..*would move everything in [^\r\n]*\\\.n8n\.old to [^\r\n]*\\\.n8n\r?\n.*$bringsToday.*$recordBack.*$backupGoes",
                (Get-LastMessage $noRestoring "n8n version 2\.46\.6 did not start\.\r?\n\r?\n$todayStays n8n was restarted\. n8n version 2\.50\.17 \(npm global install\) was restarted\.\r?\n\r?\n$itsBackup\r?\n\r?\nError: The database is damaged\."))
        New-NpmBackup 'replaces-global-lost' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-lost' @dockerToday -InstallArgs ((Get-Replacing 'replaces-global-lost') + $cannotStart + @($otherRuns, '/FAKEFAIL="install -g n8n@2.50.17 "')) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectNotInLog ($nothingGoes + $backupGoes) `
            -ExpectInLog @(Get-LastMessage $noRestoring ("n8n version 2\.46\.6 did not start\.\r?\n\r?\n$todayStays n8n was restarted\.\r?\n\r?\nn8n version 2\.50\.17 could not be reinstalled: \(dry run\) pretend error output\. " +
                    "Its data is included in the backup:\r?\n[^\r\n]*\\backups\\n8n-2\.50\.17-$anyTime\r?\n\r?\n$itsBackup\r?\n\r?\nError: The database is damaged\."))
        # npm does not bring the one of the backup, and the other one is still there.
        New-NpmBackup 'replaces-global-npm-fails' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-npm-fails' @dockerToday -InstallArgs ((Get-Replacing 'replaces-global-npm-fails') + $noOldOne) -DryRunSwitch '/DRYRUN=fail' -ExpectExit 3 -ExpectNotInLog ($nothingGoes + @($bringsToday, '== Restoring data')) `
            -ExpectInLog @($backupGoes, (Get-LastMessage $noRestoring "n8n could not be installed\. npm failed with exit code 1\.\r?\n\r?\n$todayStays n8n was restarted\.\r?\n\r?\n$itsBackup\r?\n\r?\nError: npm error code ENOTFOUND\."))
        # The data of the backup goes where the other one has its data. That is in the new backup too, so the copy that was set aside goes at the end.
        New-NpmBackup 'replaces-global-aside' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-aside' @dockerNow -InstallArgs ((Get-Replacing 'replaces-global-aside') + '/FAKEINPLACE=3') -ExpectNotInLog @('Existing data at the restore location was moved') `
            -ExpectInLog @("(?s)$itsData.*$isDone.*== Removing the previous data \(included in the backup\)\.\.\.\r?\n.*would delete [^\r\n]*\\\.n8n\.old\r?\n",
                '(?s)n8n-installer\.ini: change_replaced_aside=[^\r\n]*\\\.n8n\.old\r?\n.*n8n-installer\.ini: the replacement is complete\r?\n')
        # Nobody knows yet whether it works. The next run removes the other one then.
        New-NpmBackup 'replaces-global-late' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-late' @dockerNow -InstallArgs ((Get-Replacing 'replaces-global-late') + @('/FAKESTART=late', '/FAKEINPLACE=3')) -ExpectInLog @($lastPage + $wasReplaced) `
            -ExpectNotInLog ($nothingGoes + @('n8n-installer\.ini: the replacement is complete', 'would delete [^\r\n]*\\\.n8n\.old', $itsRest))
        # There is nothing to back up. (Without /FAKEDATASIZE Setup counts the files.)
        New-NpmBackup 'replaces-global-no-data' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-no-data' @dockerNow -InstallArgs (Get-Replacing 'replaces-global-no-data' 'yes' @($docker[2])) -ExpectNotInLog @('== Creating a backup', 'Its backup is available', 'change_replaced_backup=n8n') `
            -ExpectInLog @(($asksAboutOurs + ($onlyReplaces -f 1)), '(?m)^Another npm global install \(n8n version 2\.50\.17\) is replaced\.\r?$', "${lastPage}n8n version 2\.50\.17 was replaced\.\r?\n", "(?s)$isDone.*$othersGo")
        # Its data is in another place, so nobody touches it.
        $elsewhere = $forAccount.Clone(); $elsewhere.'set "N8N_USER_FOLDER=%N8N_HOME%"' = 'set "N8N_USER_FOLDER=C:\n8n data"'
        [IO.File]::WriteAllText("$otherDir\n8n-env.cmd", (New-Settings $elsewhere))
        New-NpmBackup 'replaces-global-other-data' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-other-data' @dockerNow -InstallArgs ((Get-Replacing 'replaces-global-other-data') + '/FAKEINPLACE=3') -ExpectNotInLog @('change_replaced_aside=[^\r\n]', 'would delete [^\r\n]*\\\.n8n\.old') `
            -ExpectInLog @(($lastPage + ($staysAsItIs -f 'C:\\n8n data\\\.n8n')), 'Existing data at the restore location was moved to:\s+[^\r\n]*\\\.n8n\.old\r?\n')
        # Setup was cut off in the middle of it. The next run finds in the record what was replaced, and whether that is still the same installation.
        $cutReplacing = $cutOther.Clone(); $cutReplacing.method = 'global'; $cutReplacing.change_method = 'global'
        $cutReplacing.change_replaced_version = '2.50.17'; $cutReplacing.change_replaced_backup = 'n8n-2.50.17-2026-12-22_06-41'
        $cutReplacingDir = @{ NoDir = $true; First = @('/METHOD=global', '/FAKENODE=24.11.0', '/PORT=5685'); PreCreate = @('start-n8n.cmd'); Settings = $itsAtHome; AfterUninstall = { param($dir) Test-Left $dir 'backups', 'n8n-env.cmd' } }
        foreach ($case in 'replaces-cut-off', 'replaces-cut-off-changed') {
            New-NpmBackup $case $inAccount $itsAtHome $firstTry (Get-Before 'global')
            New-NpmBackup $case $inAccount $itsAtHome 'n8n-2.50.17-2026-12-22_06-41' @{ made = '2026-12-22 06:41:12'; before = 'restore'; to = '2.46.6'; version = '2.50.17'; other = '1' }
            New-DockerBackup $case $itsFilesToday $t1 @{ method = 'docker'; made = '2026-12-22 06:40:12'; before = 'restore'; to = '2.46.6'; version = '2.50.17' } @{ n8n_version = '2.50.17' }
        }
        $cutReplacing.change_replaced = "$(Get-Stamp "$otherDir\n8n-installer.ini")|$otherDir"
        Test-Case -Name 'replaces-cut-off' @cutReplacingDir -Record $cutReplacing -InstallArgs ($updatesCut + (Set-Answer 'replaces-cut-off' @($ownNewest, $cutOtherNow, $ofToday)) + $dockerHere) `
            -ExpectInLog @($didNotFinish, "(?s)$isDone.*$dockerGoes.*$othersGo", "$lastPage$wasReplaced\r?\n.*$itsRest") -ExpectNotInLog ($othersStay + '\? Another npm global install')
        # Somebody has installed that one again in the meantime, so it stays.
        $cutReplacing.change_replaced = "5-1|$otherDir"
        Test-Case -Name 'replaces-cut-off-changed' @cutReplacingDir -Record $cutReplacing -InstallArgs ($updatesCut + (Set-Answer 'replaces-cut-off-changed' @($ownNewest, $cutOtherNow, $ofToday)) + $dockerHere) `
            -ExpectInLog @("(?s)$isDone.*n8n-installer\.ini: the replacement is complete\r?\n", ($lastPage + $wasReplaced)) -ExpectNotInLog ($nothingGoes + $itsRest)
    }
    # Somebody has installed the other one with npm. It has no folder, no shortcuts and no entry in Windows Settings.
    New-NpmBackup 'replaces-global-not-ours' $inAccount $itsAtHome $firstTry (Get-Before 'global')
    Test-Case -Name 'replaces-global-not-ours' @dockerNow -InstallArgs (Get-Replacing 'replaces-global-not-ours') -ExpectNotInLog ($nothingGoes + @('Its shortcuts', $itsRest, 'change_replaced=\d')) `
        -ExpectInLog @((($asksAccount -f '') + ($thenReplaces -f 1)), $isBackedUp, ($lastPage + $wasReplaced), "(?s)$backsUpAccount.*n8n-installer\.ini: change_replaced_version=2\.50\.17\r?\n.*$getsOld.*$isDone.*n8n-installer\.ini: the replacement is complete\r?\n")
}
# Other devices can open the other one. Its rule in Windows Firewall goes with it, and stays in the record when Windows does not get a Yes.
$openToOthers = $otherAccount.Clone(); $openToOthers.lan = '1'; $openToOthers.firewall = 'n8n (port 5690)'
Invoke-WithEnv 'npm_config_prefix' $npmToday {
    Invoke-WithReplaced $openToOthers (New-Settings $forAccount) {
        New-NpmBackup 'replaces-global-rule' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-rule' @dockerNow -InstallArgs ((Get-Replacing 'replaces-global-rule') + @('/FAKEADMIN=', '/FAKERULES="n8n (port 5690)"')) -ExpectNotInLog @('not removed', 'could not be removed') `
            -ExpectInLog @("(?s)$isDone.*== Removing the firewall rule\.\.\.\r?\n.*$(Get-RuleCommands -Remove 5690).*$($ruleRemoved -f 5690).*would delete $inOther\\n8n-installer\.ini\r?\n")
        New-NpmBackup 'replaces-global-rule-no' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-rule-no' @dockerNow -InstallArgs ((Get-Replacing 'replaces-global-rule-no') + @('/FAKEADMIN="no|"', '/FAKERULES="n8n (port 5690)"')) `
            -ExpectNotInLog @("would delete $inOther\\n8n-installer\.ini", 'the replacement is complete') `
            -ExpectInLog @(($askAgain -f $ruleNotRemoved, $confirm, 'Continue'), "$lastPage[^=]*The following items were not removed:\r?\nThe firewall rule `"n8n \(port 5690\)`"\r?\nAdministrator rights were not granted\.\r?\n")
    }
}
# With nvm for Windows each version of Node.js has a global folder of its own. So npm leaves the other n8n in its place there, and Setup removes it.
Invoke-WithEnv 'npm_config_prefix' (Join-Path $work 'npm-empty') {
    Invoke-WithReplaced ($otherAccount + @{ npm_root = "$npmToday\node_modules" }) (New-Settings $forAccount) {
        New-NpmBackup 'replaces-global-elsewhere' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-elsewhere' @dockerNow -InstallArgs (Get-Replacing 'replaces-global-elsewhere') `
            -ExpectInLog @(($asksAboutOurs + ($thenReplaces -f 1)), "(?s)$getsOld.*$isDone.*== Removing the replaced installation\.\.\.\r?\n.*would delete [^\r\n]*\\npm-today\\node_modules\\n8n\r?\n.*npm uninstall -g n8n --prefix `"?[^\r\n]*\\npm-today`"?")
        New-NpmBackup 'replaces-global-elsewhere-back' $inAccount $itsAtHome $firstTry (Get-Before 'global')
        Test-Case -Name 'replaces-global-elsewhere-back' @dockerToday -InstallArgs ((Get-Replacing 'replaces-global-elsewhere-back') + $cannotStart) -ExpectExit 3 -ExpectNotInLog ($nothingGoes + @($bringsToday, 'would delete [^\r\n]*\\npm-today\\node_modules\\n8n\r?\n')) `
            -ExpectInLog @("(?s)$getsOld.*npm uninstall -g n8n --prefix `"?[^\r\n]*\\npm-empty`"?.*$recordBack")
    }
}
# In Linux. (npm there brings it back too.)
$replacedInLinux = '/FAKEWSLN8N=2.50.17'
Invoke-WithReplaced $otherLinux (New-Settings -from $wslSettings) {
    New-NpmBackup 'replaces-wsl' $inUbuntu $itsInLinux $firstTry (Get-Before 'wsl')
    Test-Case -Name 'replaces-wsl' @dockerToday -InstallArgs ((Get-Replacing 'replaces-wsl') + $replacedInLinux) -ExpectNotInLog ($othersStay + @('Rolling back', 'The last message: ')) `
        -ExpectInLog @(($asksLinux + ($thenReplaces -f 1)), $linuxIsBackedUp, $itsShortcuts, "$lastPage$wasReplaced\r?\n.*$itsRest",
            "(?s)docker compose stop.*Backing up n8n version 2\.50\.17 in Ubuntu\r?\n.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$writesItDown.*n8n-installer\.ini: method=wsl\r?\n.*$linuxGetsOld.*== Restoring data.*$oldOneStarts.*$dockerGoes.*$isDone.*$othersGo")
    New-NpmBackup 'replaces-wsl-no' $inUbuntu $itsInLinux $firstTry (Get-Before 'wsl')
    Test-Case -Name 'replaces-wsl-no' @dockerToday -InstallArgs ((Get-Replacing 'replaces-wsl-no' 'no') + $replacedInLinux) -ExpectExit 1 -ExpectInLog @($asksLinux + ($thenReplaces -f 0)) `
        -ExpectNotInLog @('docker compose stop', '== Creating a backup', 'n8n-installer\.ini: ')
    New-NpmBackup 'replaces-wsl-back' $inUbuntu $itsInLinux $firstTry (Get-Before 'wsl')
    Test-Case -Name 'replaces-wsl-back' @dockerToday -InstallArgs ((Get-Replacing 'replaces-wsl-back') + $replacedInLinux + $cannotStart + '/FAKEWSLRUNS=/usr/bin/n8n') -ExpectExit 3 -ExpectNotInLog ($nothingGoes + @('npm uninstall', $isDone)) `
        -ExpectInLog @("(?s)$linuxGetsOld.*$linuxBringsToday.*$recordBack", (Get-LastMessage $noRestoring "n8n version 2\.46\.6 did not start\.\r?\n\r?\n$todayStays n8n was restarted\. n8n version 2\.50\.17 in Ubuntu was restarted\.\r?\n\r?\n$itsBackup\r?\n\r?\nError: The database is damaged\."))
}
New-NpmBackup 'replaces-wsl-not-ours' $inUbuntu $itsInLinux $firstTry (Get-Before 'wsl')
Test-Case -Name 'replaces-wsl-not-ours' @dockerToday -InstallArgs ((Get-Replacing 'replaces-wsl-not-ours') + $replacedInLinux) -ExpectNotInLog ($nothingGoes + 'Its shortcuts') `
    -ExpectInLog @(($asksLinux + ($thenReplaces -f 1)), $linuxIsBackedUp, ($lastPage + $wasReplaced), "(?s)Backing up n8n version 2\.50\.17 in Ubuntu\r?\n.*$linuxGetsOld.*$isDone")
# Nobody is there to say yes.
New-NpmBackup 'replaces-wsl-silent' $inUbuntu $itsInLinux $firstTry (Get-Before 'wsl')
Test-Case -Name 'replaces-wsl-silent' @dockerToday -InstallArgs ((Get-Replacing 'replaces-wsl-silent') + @($replacedInLinux, '/FAKESILENT=user')) -ExpectExit 1 -ExpectNotInLog @('(?m)^\? n8n', 'docker compose stop') `
    -ExpectInLog @('n8n version 2\.50\.17 \(/usr/bin/n8n\) is already installed in Ubuntu and would be replaced by this backup\. No changes were made\.')

# What the page says about it.
$isInstead = '(?m)^  Another npm global install \(n8n version 2\.46\.6\) is backed up and replaced\.\s*$'
Test-RestorePage 'restore-page-other-account' @($ofAccountThen) -Installs @($dockerInstall, $userAccount) -Says @($isInstead, $todayFirst, $goesOn)
Test-RestorePage 'restore-page-other-account-silent' @($ofAccountThen) -Installs @($dockerInstall, $userAccount) -Has ($allReady + '/FAKESILENT=user') -SaysNot @($isInstead, $goesOn) `
    -Says @('(?m)^  Another npm global install exists for this user account and would be replaced by this backup\. Uninstall it first, then go back and click Check again\.\s*$')
$accountCut = @{ Title = $userAccount.Title; Date = $userAccount.Date; Record = $userAccount.Record + @{ change = 'update'; change_method = 'global'; change_from = '2.46.6' } }
Test-RestorePage 'restore-page-other-account-cut-off' @($ofAccountThen) -Installs @($dockerInstall, $accountCut) -SaysNot @($isInstead, $goesOn) `
    -Says @("(?m)^  The last update of the installation in $inOther-2 was interrupted and must be completed first\. Click Back to complete it\.\s*      Tooltip: This backup replaces that installation\.\s*$")
$otherDistro = @{ Title = $linux.Title; Date = $linux.Date; Record = $linux.Record.Clone() }; $otherDistro.Record.wsl_distro = 'Debian'
function New-LinuxBackup([string]$case) {
    if ($Only -and $case -notmatch $Only) { return }
    New-Backup 'other-install' $firstTry @{ method = 'wsl'; before = 'move'; to = '2.50.17' }
    Write-Record (Join-Path $work "other-install\backups\$firstTry\settings") $linux.Record
}
New-LinuxBackup 'restore-page-replaces-linux'
Test-RestorePage 'restore-page-replaces-linux' @() -Installs @($dockerInstall, $linux) -Says @('(?m)^  n8n version 2\.46\.6 in Ubuntu is backed up and replaced\.\s*$', $goesOn)
New-LinuxBackup 'restore-page-replaces-not-linux'
Test-RestorePage 'restore-page-replaces-not-linux' @() -Installs @($dockerInstall, $otherDistro) -Says @($goesOn) -SaysNot @('is backed up and replaced')
# The backup of a replaced n8n stays as long as nobody deletes it, and the three newest others stay beside it.
Test-RestorePage 'restore-page-replaced-backup' @(@{ name = $firstTry; before = 'restore'; to = '2.35.7'; other = '1' }) -Says @('(?m)^  \(o\) December 21, 2026, 06:40 \| 2\.46\.6 \| 480 MB \| Restore of version 2\.35\.7 \(replaced installation\)\s*$')
foreach ($name in $inBetween) { New-FolderBackup 'backups-other' $name @{ made = $name.Substring(11).Replace('_', ' ').Replace('-00', ':00:12') } }
foreach ($time in '2026-12-20 01:00', '2026-12-22 04:30') { New-FolderBackup 'backups-other' ('n8n-2.50.17-' + $time.Replace(' ', '_').Replace(':', '-')) @{ made = "${time}:12"; before = 'restore'; other = '1' } }
New-FolderBackup 'backups-other'
Test-Case -Name 'backups-other' @folderToday -InstallArgs ((Get-Restore 'backups-other') + @($hasNode24, '/FAKEROW=6')) -AfterUninstall $backupsStay `
    -ExpectInLog @($goesTo246, "== Deleting old backups\.\.\.\r?\n  $($inBetween[0])\r?\n(?!  n8n-)", $isBack)
# --- names with spaces or special characters in Linux ------------------------
# WSL has a rule for the names of new distributions: letters, digits, periods, underscores and hyphens, up to 256 of them. Older versions took any
# name, and wsl.exe ends the name behind -d at the first space. So a distribution with such a name is called by its ID. Setup reads the ID from the
# registry, and here it is the fourth field of /FAKEWSL=. (%uXXXX is a letter in a name, as in the record of an install.)
$oddId = '{4F7C2A5E-9D1B-4C38-8A60-2B7E5D9C1F43}'
$oddArg = '--distribution-id ' + [regex]::Escape($oddId)
$oddWsl = "/FAKEWSL=`"Ubuntu|2|Running;My Linux|2|Running|$oddId`""
$oddDistro = @('/METHOD=wsl', $oddWsl, '/WSLDISTRO="My Linux"')
$byName = 'wsl(?:\.exe"?)? -d '
function Get-Odd([string]$pattern) { return $pattern.Replace('-d Ubuntu', $oddArg).Replace('Ubuntu', 'My Linux') }
$inOdd = $knows246.Clone(); $inOdd.wsl_distro = 'My Linux'
$againInOdd = @('/METHOD=wsl', "/FAKEWSL=`"Debian|1|Stopped;My Linux|2|Running|$oddId`"")

$longName = '.' + 'x' * 99
Test-Case -Name 'long-distro-name' -InstallArgs @('/METHOD=wsl', "/FAKEWSL=$longName|2|Running") -StopShortcut `
    -ExpectInLog @("wsl\.exe -d \$longName -u root --exec sh -c `"[^`"]*npm install -g n8n@2 ", "(?m)^title n8n \(WSL2: \$longName\)\r?$") `
    -UninstallIn @("wsl\.exe -d \$longName -u root --exec sh -c `"[^`"]*npm uninstall -g n8n ")
Test-Case -Name 'odd-distro-install' -InstallArgs $oddDistro -StopShortcut `
    -ExpectInLog @('(?m)^Linux distribution:\r?\n      My Linux\r?$', "would ask: [^\r\n]*wsl\.exe $oddArg --exec sh -c `"[^`"]*WSLHOME=", '\\\\wsl\$\\My Linux\\home\\ken\\\.n8n \(My Linux: /home/ken/\.n8n\)',
        "wsl\.exe $oddArg -u root --exec sh -c `"[^`"]*npm install -g n8n@2 --allow-scripts=sqlite3", "wsl\.exe $oddArg --exec sh -c `"mkdir -p /home/ken/\.n8n-files`"",
        "(?s)--- start-n8n\.cmd would contain:(?:(?!--- end of ).)*\ntitle n8n \(WSL2: My Linux\)\r?\n(?:(?!--- end of ).)*wsl\.exe`" $oddArg --exec sh -c `"PATH=/usr/bin:",
        ($asksForIt -f "for /f `"tokens=2\*`" %%A in \('%N8N_SYSTEM%\\reg\.exe query `"HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Lxss\\$([regex]::Escape($oddId))`" /v DistributionName 2\^>nul'\) do if `"%%A`"==`"REG_SZ`" set `"N8N_FOUND=1`""),
        ('(?s)--- stop-n8n\.cmd would contain:(?:(?!--- end of ).)*' + (Get-Odd $stopsInUbuntu))) `
    -ExpectNotInLog @($byName, 'chcp[^\r\n]*\r?\ntitle Stop') `
    -UninstallArgs $oddWsl -UninstallIn @((Get-Odd $looksInUbuntu), "wsl\.exe $oddArg -u root --exec sh -c `"[^`"]*npm uninstall -g n8n ") -UninstallNotIn $byName
$ofReadme = '(?s)--- README\.txt would contain:(?:(?!--- end of ).)*'
Test-Case -Name 'odd-readme' -InstallArgs ($oddDistro + '/FAKEWSLHOME="/home/ken''s files"') -StopShortcut -UninstallArgs $oddWsl `
    -ExpectInLog @("wsl $oddArg --exec cat `"/home/ken's files/\.n8n/config`"\r?\n", "wsl $oddArg --exec hostname -I\r?\n", "Open a Linux shell:       wsl $oddArg\r?\n", "wsl $oddArg --exec pkill -f `"n8n start`"\r?\n",
        "wsl $oddArg --exec sh -c `"PATH=/usr/bin:[^`"\r\n]* export N8N_USER_FOLDER='/home/ken'\\''s files'; [^`"\r\n]*exec n8n start`"\r?\n", "\n   export N8N_USER_FOLDER='/home/ken'\\''s files'\r?\n",
        "wsl $oddArg -u root --exec sh -c `"PATH=/usr/bin:[^`"\r\n]*npm install -g n8n@2 --allow-scripts=sqlite3`"\r?\n", "wsl $oddArg -u root --exec sh -c `"PATH=/usr/bin:[^`"\r\n]*npm uninstall -g n8n`"\r?\n",
        "wsl $oddArg --exec ls -la `"/home/ken's files/\.n8n`"\r?\n", 'robocopy "\\\\wsl\$\\My Linux\\home\\ken''s files\\\.n8n" ').ForEach({ $ofReadme + $_ }) `
    -ExpectNotInLog $byName
# cmd reads some letters of a name in its own way, so these have another form in the texts of the start and stop scripts.
$hardName = 'R&D 100% ^1 (old)'
$hardWsl = "/FAKEWSL=`"R&D 100%u0025 ^1 (old)|2|Running|$oddId`""
Test-Case -Name 'odd-distro-cmd' -InstallArgs @('/METHOD=wsl', $hardWsl, "/WSLDISTRO=`"$hardName`"") -StopShortcut -UninstallArgs $hardWsl `
    -ExpectInLog @('(?m)^Linux distribution:\r?\n      R&D 100% \^1 \(old\)\r?$', '\ntitle n8n \(WSL2: R\^&D 100%% \^\^1 \^\(old\^\)\)\r?\n', '\necho   Starting n8n in WSL2 \(R\^&D 100%% \^\^1 \^\(old\^\)\)\.\.\.\r?\n',
        '\n    echo   n8n could not be started\. The Linux distribution "R&D 100%% \^1 \(old\)" is not installed in WSL2\.\r?\n', '\necho   Stopping n8n in WSL2 \(R\^&D 100%% \^\^1 \^\(old\^\)\)\. ',
        '\n    echo   Workflows and credentials are stored in R\^&D 100%% \^\^1 \^\(old\^\) \^\(/home/ken/\.n8n\^\)\.\r?\n', '\n    echo   The connection to R\^&D 100%% \^\^1 \^\(old\^\) failed ') `
    -ExpectNotInLog $byName
Test-Case -Name 'odd-distro-letters' -InstallArgs @('/METHOD=wsl', "/FAKEWSL=`"J%u00F6rg|2|Running|$oddId`"", "/WSLDISTRO=J$([char]0xF6)rg") -StopShortcut -UninstallArgs "/FAKEWSL=`"J%u00F6rg|2|Running|$oddId`"" `
    -ExpectInLog @("wsl\.exe $oddArg -u root --exec sh -c `"[^`"]*npm install -g n8n@2 ", '(?s)--- stop-n8n\.cmd would contain:\r?\n@echo off\r?\nsetlocal\r?\nchcp 65001 >nul 2>&1\r?\n') -ExpectNotInLog $byName `
    -UninstallIn @("wsl\.exe $oddArg -u root --exec sh -c `"[^`"]*npm uninstall -g n8n ") -UninstallNotIn $byName
$oddRuns = @('/FAKEWSLRUNS=/usr/bin/n8n')
Test-Case -Name 'odd-distro-update' -InstallArgs ($againInOdd + $oddRuns) -Record $inOdd -StopShortcut -UninstallArgs ($againInOdd[1..1] + $oddRuns) `
    -ExpectInLog @('(?m)^Linux distribution: My Linux\r?$', "(?s)$(Get-Odd $stopsInUbuntu).*\nn8n was stopped\..*wsl\.exe $oddArg -u root --exec sh -c `"[^`"]*npm install -g n8n@2 ") -ExpectNotInLog $byName `
    -UninstallIn @("(?s)$(Get-Odd $stopsInUbuntu).*npm uninstall -g n8n") -UninstallNotIn $byName
# The uninstaller finds no ID when the distribution is gone. Then there is nothing to remove, and no command runs.
Test-Case -Name 'odd-distro-uninstall-gone' -InstallArgs $againInOdd -Record $inOdd -StopShortcut -UninstallArgs '/FAKEWSL=Debian|1|Stopped' `
    -UninstallIn @('The Linux distribution My Linux no longer exists in WSL2\.') -UninstallNotIn @('wsl\.exe ')
Test-Case -Name 'odd-distro-no-id' -InstallArgs @('/METHOD=wsl', '/FAKEWSL="My Linux|2|Running"', '/WSLDISTRO="My Linux"') -ExpectExit 1 -ExpectInLog @('The Linux distribution "My Linux" is not installed in WSL2\.') -ExpectNotInLog @('wsl\.exe ')

# Backup, going back, restore and the move to Docker: every command that Ubuntu gets, this one gets with its ID.
$oddUpdate = $againInOdd + @('/FAKENUMBER=2.50.17', '/FAKEDATASIZE=480')
$ofOdd = @{ Record = $inOdd; PreCreate = @('start-n8n.cmd'); KeepInFolder = @('start-n8n.cmd') }
Test-Case -Name 'odd-distro-back' -InstallArgs ($oddUpdate + $cannotStart + $has246There) @ofOdd -ExpectExit 3 -ExpectNotInLog @($byName, $isDone) `
    -ExpectInLog @((Get-Odd "(?s)$looksInUbuntu.*== Creating a backup\.\.\..*$(Get-NpmMark).*$linuxGets.*$checksStart.*$goesBack.*$linuxBrings.*$dataGoesBack.*$linuxUnpacked.*$oldStarts.*$linuxChangedGone.*$recordBack"))
$oddToday = $linuxToday.Clone(); $oddToday.First = $againInOdd + @('/WSLDISTRO="My Linux"', '/PORT=5691'); $oddToday.UninstallArgs = $againInOdd[1..1]
$inOddNow = $inOdd + @{}; $inOddNow.n8n_version = '2.50.17'
New-NpmBackup 'odd-distro-backup-restore' $inOdd $itsInLinux
Test-Case -Name 'odd-distro-backup-restore' @oddToday -Record $inOddNow -InstallArgs ((Get-Restore 'odd-distro-backup-restore').Where({ $_ -notlike '/FAKEWSL=*' }) + $againInOdd[1..1] + $hasTodayThere) `
    -ExpectInLog @($isBack, '(?m)^Restore location of the data:\r?\n      \\\\wsl\$\\My Linux\\home\\ken\\\.n8n \(My Linux: /home/ken/\.n8n\)\r?$',
        (Get-Odd "(?s)$looksInUbuntu.*\\backups\\n8n-2\.50\.17-$anyTime\\data\.tar.*$npmRestoreMark.*$linuxGetsOld.*$hasOld.*$dataFollows.*$linuxItsData.*$linuxTodayGone.*$oldOneStarts.*$isDone")) `
    -ExpectNotInLog @($byName, 'Rolling back')
$oddNow = @{ Record = $inOdd; PreCreate = @('start-n8n.cmd'); KeepInFolder = @('start-n8n.cmd') }
Test-Case -Name 'odd-distro-move' @oddNow -InstallArgs ($dockerData + $againInOdd[1..1] + (New-Found 'odd-distro-move' $foundNone)) -StopShortcut `
    -ExpectInLog @((Get-Odd ("(?s)read-settings\.ps1`" [^\r\n]* -Linux .*$looksInUbuntu.*== Creating a backup\.\.\..*$moveMark.*$fillsVolume.*$startsMoved" +
            ".*wsl\.exe -d Ubuntu -u root --exec sh -c `"[^`"]*npm uninstall -g n8n")), "$movedPage  Migrated: 14 workflows.*The previous data was not changed: $(Get-Odd $dataInUbuntu)\r?\n") -ExpectNotInLog ($noFailure + $byName)

# wsl.exe knows --distribution-id from version 2.6.1. /FAKESYSTEM= is the answer of system-info.ps1.
$oldWsl = '/FAKESYSTEM="wsl=2.0.9"'
$oddUpdatesWsl = '\? "My Linux" requires WSL version 2\.6\.1 or later because its name contains spaces or special characters \(installed version: 2\.0\.9\)\.\r?\n\r?\n' +
    'Updating WSL2 requires administrator rights\. All running Linux programs and Docker containers are stopped\.\r?\n\r?\nDo you want Setup to update WSL2 during the installation\?  -> {0}\r?\n'
Test-Case -Name 'odd-distro-old-wsl-yes' -InstallArgs ($oddDistro + @($oldWsl, '/FAKEADMIN=', '/FAKEANSWER=yes')) -StopShortcut -UninstallArgs $oddWsl `
    -ExpectInLog @(($oddUpdatesWsl -f '1'), '(?m)^      Update WSL2 \(administrator rights required\)\r?$', "(?s)\nInstall option:.*\n== Updating WSL2\.\.\.\r?\n(?:  [^\r\n]*\r?\n)*> as administrator: \(wsl\.exe --update\)\r?\n.*wsl\.exe $oddArg --exec sh -c `"[^`"]*WSLHOME=.*npm install -g n8n@2 ") `
    -ExpectNotInLog @($byName, "(?s)wsl\.exe $oddArg.*== Updating WSL2\.\.\.")
Test-Case -Name 'odd-distro-old-wsl-no' -InstallArgs ($oddDistro + @($oldWsl, '/FAKEADMIN=', '/FAKEANSWER=no')) -ExpectExit 1 -ExpectInLog @($oddUpdatesWsl -f '0') -ExpectNotInLog @('--update', 'wsl\.exe ')
Test-Case -Name 'odd-distro-old-wsl-silent' -InstallArgs ($oddDistro + @($oldWsl, '/FAKESILENT=user')) -ExpectExit 1 -ExpectNotInLog @('wsl\.exe ', 'Do you want Setup to update WSL2') `
    -ExpectInLog @('The distribution "My Linux" requires WSL version 2\.6\.1 or later because its name contains spaces or special characters\. Run "wsl --update" as administrator, then run Setup again\.')
$notUpdated = 'WSL2 was not updated because administrator rights were not granted\.'
Test-Case -Name 'odd-distro-old-wsl-declined' -InstallArgs ($oddDistro + @($oldWsl, '/FAKEADMIN="no|"', '/FAKEANSWER=yes', '/FAKEBUTTONS="Try again"')) -StopShortcut -UninstallArgs $oddWsl `
    -ExpectInLog @("(?s)\(wsl\.exe --update\).*\? $notUpdated\s+Click Try again, then click Yes when Windows prompts for permission\.\s+-> Try again\r?\n.*\(wsl\.exe --update\).*npm install -g n8n@2 ")
Test-Case -Name 'odd-distro-old-wsl-fails' -InstallArgs ($oddDistro + @($oldWsl, '/FAKEADMIN="5|5"', '/FAKEADMINMSG="The update could not be downloaded."', '/FAKEANSWER=yes')) -ExpectExit 3 `
    -ExpectInLog @('FAILED: WSL2 could not be updated\.\s+Error: The update could not be downloaded\.') -ExpectNotInLog @("wsl\.exe $oddArg", 'npm install')
Test-Case -Name 'odd-distro-old-wsl-stays' -InstallArgs ($oddDistro + @($oldWsl, '/FAKEADMIN=', '/FAKEWSLUPDATED=2.5.10', '/FAKEANSWER=yes')) -ExpectExit 3 `
    -ExpectInLog @('FAILED: WSL2 could not be updated\.\s+Error: [^\r\n]*2\.5\.10') -ExpectNotInLog @("wsl\.exe $oddArg", 'npm install')
# Only after the update can Setup see what is in this distribution, so the question about an n8n in it comes then.
$thenAsks = "(?s)\(wsl\.exe --update\).*wsl\.exe $oddArg --exec sh -c `"[^`"]*WSLHOME=.*\? n8n version 2\.40\.0 \(/usr/bin/n8n\) is already installed in My Linux\..*  -> "
Test-Case -Name 'odd-distro-old-wsl-n8n-no' -InstallArgs ($oddDistro + @($oldWsl, '/FAKEADMIN=', '/FAKEWSLN8N=2.40.0', '/FAKEANSWER=yes;no')) -ExpectExit 3 `
    -ExpectInLog @(($thenAsks + '0\r?\n'), 'FAILED: The installation was canceled\. WSL2 was updated\. No other changes were made\.') -ExpectNotInLog @('npm install')
Test-Case -Name 'odd-distro-old-wsl-n8n-yes' -InstallArgs ($oddDistro + @($oldWsl, '/FAKEADMIN=', '/FAKEWSLN8N=2.40.0', '/FAKEANSWER=yes')) -StopShortcut -UninstallArgs $oddWsl `
    -ExpectInLog @($thenAsks + '1\r?\n.*npm install -g n8n@2 ')
Test-Case -Name 'odd-distro-inbox-wsl' -InstallArgs ($oddDistro + @('/FAKESYSTEM="wsl=inbox"', '/FAKEADMIN=', '/FAKEANSWER=no')) -ExpectExit 1 `
    -ExpectInLog @('\? "My Linux" requires WSL version 2\.6\.1 or later because its name contains spaces or special characters\.\r?\n')
Test-Case -Name 'odd-distro-new-wsl' -InstallArgs ($oddDistro + '/FAKESYSTEM="wsl=2.6.1.0"') -StopShortcut -UninstallArgs $oddWsl -ExpectNotInLog @('--update', 'Update WSL2 \(')
# Another n8n of Setup is in this distribution, with a Node.js of its own. Setup sees it after the update of WSL2, and that folder goes with it.
$otherOdd = $inOwn.Clone(); $otherOdd.wsl_distro = 'My Linux'; $otherOdd.port = '5690'; $otherOdd.n8n_version = '2.50.17'
Invoke-WithReplaced $otherOdd (New-Settings -from $wslSettings) {
    New-NpmBackup 'replaces-wsl-odd' $inOdd $itsInLinux $firstTry (Get-Before 'wsl')
    Test-Case -Name 'replaces-wsl-odd' @dockerToday -InstallArgs ((Get-Replacing 'replaces-wsl-odd').Where({ $_ -notlike '/FAKEWSL=*' }) + @($oddWsl, $oldWsl, '/FAKEADMIN=')) `
        -ExpectInLog @(('(?s)' + ($oddUpdatesWsl -f '1') + '.*\(wsl\.exe --update\).*\n\? n8n version 2\.50\.17 is already installed in My Linux\.\s+' + ($thenReplaces -f 1) + ".*Backing up n8n version 2\.50\.17 in My Linux\r?\n.*$writesItDown" +
                ".*$isDone.*== Removing the replaced installation\.\.\.\r?\n.*wsl\.exe $oddArg -u root --exec sh -c `"[^`"]*rm -rf $own0Pattern "), "$lastPage$wasReplaced\r?\n.*$itsRest") -ExpectNotInLog @($byName, 'Rolling back')
}
Test-Case -Name 'old-wsl-usual-name' -InstallArgs @('/METHOD=wsl', $oddWsl, '/WSLDISTRO=Ubuntu', $oldWsl) -StopShortcut -ExpectNotInLog @('--update', 'Update WSL2 \(')
# An update skips the page with the distributions, so the page "Required Components" updates WSL2 for it.
Test-Case -Name 'odd-distro-update-old-wsl' -NoDir -StopShortcut -First ($againInOdd + '/WSLDISTRO="My Linux"') -Settings (New-Settings -from $wslSettings) -UninstallArgs $againInOdd[1] `
    -InstallArgs (@('/FAKECHOICE=update', '/FAKEDOCKER=ready', '/FAKENODE=24.11.0', $againInOdd[1], '/FAKESYSTEM=wsl=2.0.9', '/FAKEADMIN=') + (Set-Answer 'odd-distro-update-old-wsl' @($ownNewest, $update))) `
    -ExpectInLog @('(?s)\nThe page "Required Components": The selected operation requires the following components\.\r?\n  WSL2: Update required\r?\n  Updating WSL2 requires administrator rights\. ' +
        'All running Linux programs and Docker containers are stopped\.\r?\n.*  WSL2: Updating\r?\n.*as administrator: \(wsl\.exe --update\)\r?\n.*  WSL2: Installed\r?\n.*Method: wsl\s+Port: 5691.*' + $isDone)
# wsl --set-version takes the name only, so a distribution like this one stays with WSL1.
Test-Case -Name 'odd-distro-v1' -InstallArgs @('/METHOD=wsl', "/FAKEWSL=`"My Linux|1|Stopped|$oddId`"", '/FAKEANSWER=yes') -StopShortcut -UninstallArgs "/FAKEWSL=`"My Linux|1|Stopped|$oddId`"" -ExpectNotInLog @($byName, '--set-version') `
    -ExpectInLog @('\? My Linux uses WSL1, which is slow and unreliable with n8n\.\s+Do you want to continue with WSL1\?\s+-> 1\r?\n',
        'Warning: My Linux uses WSL1, which is slow and unreliable with n8n\. This distribution cannot be converted because its name contains spaces or special characters\.')

# A folder of Linux can have any name as well. It stands in a command in single quotation marks. What cannot stand there, or in a .cmd file, is
# $(printf '\NNN') between them, with the octal digits of its bytes. In a user name nothing has to be replaced, as no command has it.
Test-Case -Name 'odd-user' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/FAKEWSLUSER="ken doe"', '/FAKEWSLHOME=/home/ken') -StopShortcut `
    -ExpectInLog @('Linux user: ken doe, home folder: /home/ken,', 'Linux user           ken doe \(runs n8n\)') -ExpectNotInLog @('wsl(?:\.exe"?)? -d [^\r\n]*ken doe') -UninstallNotIn @('wsl\.exe -d [^\r\n]*ken doe')
function Get-OddHome([string]$folder, [string]$word) {
    # A longer folder goes on inside the last quotation marks.
    $more = { param($name) if ($word.EndsWith("'")) { $word.Substring(0, $word.Length - 1) + $name + "'" } else { $word + "'$name'" } }
    $itself, $data, $files = [regex]::Escape($word), [regex]::Escape((& $more '/.n8n')), [regex]::Escape((& $more '/.n8n-files'))
    return @{
        InstallArgs = @('/METHOD=wsl', $fakeWsl, "/FAKEWSLHOME=`"$folder`""); StopShortcut = $true; UninstallArgs = '/DELETEDATA=1'
        ExpectInLog = @("(?s)--- start-n8n\.cmd would contain:(?:(?!--- end of ).)* cd $itself; export N8N_USER_FOLDER=$itself; export N8N_PORT=%N8N_PORT%; ", "wsl\.exe -d Ubuntu --exec sh -c `"mkdir -p $files`"")
        UninstallIn = @("wsl\.exe -d Ubuntu --exec sh -c `"[^`"]*find $data -print -delete [^`"]*rm -rfv $data \|", "wsl\.exe -d Ubuntu --exec sh -c `"rmdir $files 2>/dev/null; exit 0`"")
    }
}
$it = Get-OddHome '/home/ken doe' "'/home/ken doe'"; Test-Case -Name 'odd-home-space' @it
$it = Get-OddHome '/home/J%u00F6rg' "'/home/J'`$(printf '\303\266')'rg'"; Test-Case -Name 'odd-home-umlaut' @it
$it = Get-OddHome '/home/%u65E5%u672C' "'/home/'`$(printf '\346\227\245\346\234\254')"; Test-Case -Name 'odd-home-japanese' @it
$it = Get-OddHome '/home/%uD83D%uDE00x' "'/home/'`$(printf '\360\237\230\200')'x'"; Test-Case -Name 'odd-home-emoji' @it
$it = Get-OddHome "/home/o'neil" "'/home/o'`$(printf '\047')'neil'"; Test-Case -Name 'odd-home-apostrophe' @it
$it = Get-OddHome '/home/a%u0022b' "'/home/a'`$(printf '\042')'b'"; Test-Case -Name 'odd-home-quote' @it
$it = Get-OddHome '/home/100%u0025' "'/home/100'`$(printf '\045')"; Test-Case -Name 'odd-home-percent' @it
$it = Get-OddHome '/home/$HOME`id`' "'/home/`$HOME``id``'"; Test-Case -Name 'odd-home-dollar' @it
$it = Get-OddHome '/home/*?[a]' "'/home/*?[a]'"; Test-Case -Name 'odd-home-pattern' @it
$it = Get-OddHome '/home/a&b;(c)^<d>' "'/home/a&b;(c)^<d>'"; Test-Case -Name 'odd-home-signs' @it
$it = Get-OddHome '/home/a\b' "'/home/a\b'"; Test-Case -Name 'odd-home-backslash' @it
# Its backup, going back to it, and the same after an update that was cut off.
$oddFolder = "/home/J%u00F6rg's files"
$oddWord = "'/home/J'`$(printf '\303\266')'rg'`$(printf '\047')'s files"
$inOddHome = $knows246.Clone(); $inOddHome.wsl_home = $oddFolder
function Get-OddFolder([string]$pattern) { return $pattern.Replace("'/home/ken/\.n8n", ([regex]::Escape($oddWord) + '/\.n8n')).Replace('/home/ken/', "/home/J[^\r\n]rg's files/") }
Test-Case -Name 'odd-home-back' -InstallArgs ($linuxUpdate + $cannotStart + $has246There + "/FAKEWSLHOME=`"$oddFolder`"") -Record $inOddHome -PreCreate @('start-n8n.cmd') -ExpectExit 3 `
    -ExpectInLog @((Get-OddFolder "(?s)$looksInUbuntu.*== Creating a backup\.\.\..*$(Get-NpmMark).*$linuxGets.*$checksStart.*$goesBack.*$linuxBrings.*$dataGoesBack.*$linuxUnpacked.*$oldStarts.*$linuxChangedGone.*$recordBack"))
$oddCut = @{ Record = $inOddHome + $cutInNpm + $puttingBack + @{ change_to = '2.50.17'; change_aside = "$oddFolder/.n8n.old" }; PreCreate = @('start-n8n.cmd') }
if (-not $Only -or 'odd-home-cut' -match $Only) { New-Backup 'odd-home-cut' $firstTry }
Test-Case -Name 'odd-home-cut' -InstallArgs ($linuxUpdate + @('/FAKEWSLN8N=2.50.17', "/FAKEWSLHOME=`"$oddFolder`"")) @oddCut -StopShortcut -UninstallArgs '/DELETEDATA=1' `
    -UninstallIn @("(?s)find $([regex]::Escape("$oddWord/.n8n'")) -print -delete.*find $([regex]::Escape("$oddWord/.n8n.old'")) -print -delete", "rm -rfv $([regex]::Escape("$oddWord/.n8n.old'")) \|")

# The folder of Node.js, and of n8n with it. Linux says which programs run with cat -v, where a letter outside ASCII is M- and another letter.
$nodeWord = "'/opt/J'`$(printf '\303\266')'rg'`$(printf '\047')'s node"
$shownWord = "'/opt/JM-CM-6rg'`$(printf '\047')'s node/bin"
$inNode = @{ bin = [regex]::Escape("$nodeWord/bin'"); n8n = [regex]::Escape("$nodeWord/bin/n8n'"); packages = [regex]::Escape("$nodeWord/lib/node_modules/n8n'"); itself = [regex]::Escape("$nodeWord'")
    shown = [regex]::Escape("$shownWord'"); shownN8n = [regex]::Escape("$shownWord/n8n'") }
$oddNode = "/FAKEWSLNODEDIR=`"/opt/J%u00F6rg's node/bin`""
$findsOdd = "wsl\.exe`"? -d Ubuntu --exec sh -c `"exec </dev/null; cd /; Z=\^@; R=\`$\(cd $($inNode.packages) 2>/dev/null && pwd -P\); [^`"]*in \*node\`$Z$($inNode.shownN8n)\`$Z\*\|\*\`$Z$($inNode.shownN8n)\`$\{Z\}start\`$Z\*\) " +
    "[^`"]* in \*\`$\{Z\}PATH=$($inNode.shown):\*\) ;; \*\) \(IFS=; set -f; grep -qF \`$\{R:-none\}/ \`$F/maps\) \|\| continue;; "
Test-Case -Name 'odd-node-folder' -InstallArgs @('/METHOD=wsl', $fakeWsl, $oddNode) -StopShortcut `
    -ExpectInLog @("wsl\.exe -d Ubuntu -u root --exec sh -c `"[^`"]*PATH=$($inNode.bin):/usr/local/bin:/usr/bin:/bin:\`$PATH; export PATH; npm install -g n8n@2 --allow-scripts=sqlite3",
        "(?s)--- start-n8n\.cmd would contain:(?:(?!--- end of ).)*--exec sh -c `"PATH=$($inNode.bin):/usr/local/bin:/usr/bin:/bin:\`$PATH; export PATH; cd /home/ken; ", "(?s)--- stop-n8n\.cmd would contain:(?:(?!--- end of ).)*${findsOdd}[^`"]*kill -9 ",
        "n8n version [0-9.]+ was installed in Ubuntu \(/opt/J[^\r\n]rg's node/bin/n8n\)") `
    -UninstallIn @("${findsOdd}[^`"]*echo N8NRUNS=", "wsl\.exe -d Ubuntu -u root --exec sh -c `"[^`"]*find $($inNode.packages) -mindepth 1 ! -path $([regex]::Escape("$nodeWord/lib/node_modules/n8n/package.json'")) -print -delete",
        "npm\) in /mnt/\* \| ''\) rm -rf $($inNode.packages) $($inNode.n8n);; \*\) npm uninstall -g n8n --no-fund --no-audit --loglevel=error;; esac`"")
# find takes the name behind -path for a pattern.
Test-Case -Name 'odd-node-pattern' -InstallArgs @('/METHOD=wsl', $fakeWsl, '/FAKEWSLNODEDIR="/opt/a*[b]?\c/bin"') -StopShortcut `
    -UninstallIn @([regex]::Escape("find '/opt/a*[b]?\c/lib/node_modules/n8n' -mindepth 1 ! -path '/opt/a\*\[b]\?\\c/lib/node_modules/n8n/package.json' -print -delete"),
        [regex]::Escape("IFS=; [ -h '/opt/a*[b]?\c/lib/node_modules/n8n' ] || for X in '/opt/a*[b]?\c/lib/node_modules/n8n'/* '/opt/a*[b]?\c/lib/node_modules/n8n'/.[!.]*; do set -f; [ `$X = '/opt/a*[b]?\c/lib/node_modules/n8n/package.json' ] || rm -rfv `$X; done"))

Write-Host ''
Remove-Item -Path $work -Recurse -Force -ErrorAction SilentlyContinue
if ($script:problems.Count -gt 0) {
    Write-Host "::error::$($script:problems.Count) check(s) failed"
    $script:problems | ForEach-Object { Write-Host "  - $_" }
    exit 1
}
Write-Host 'All checks passed.'
