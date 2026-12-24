# Functions that several of the scripts use. They load it with  . common.ps1 ; by itself it does nothing.

# The installer reads UTF-8. Where that cannot be set, only letters outside A to Z come out wrong.
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }

# Starts a program whose output is read here, as UTF-8. This is not Start-Process, on purpose: in Windows PowerShell 5.1 the
# exit code of a program that Start-Process started comes back empty.
function Start-Reading([string]$Path, [string]$Arguments, [switch]$KeepInput) {
    $info = New-Object System.Diagnostics.ProcessStartInfo $Path, $Arguments
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $info.StandardOutputEncoding = New-Object System.Text.UTF8Encoding $false
    $info.StandardErrorEncoding = $info.StandardOutputEncoding
    $p = [System.Diagnostics.Process]::Start($info)
    if (-not $KeepInput) { $p.StandardInput.Close() }     # a program that waits for a key ends instead
    return $p
}

# Runs a program and returns its exit code and what it wrote to its two outputs.
function Invoke-Program([string]$Path, [string]$Arguments) {
    $p = Start-Reading $Path $Arguments
    try {
        $said = $p.StandardError.ReadToEndAsync()
        $printed = $p.StandardOutput.ReadToEnd()
        $p.WaitForExit()
        return [pscustomobject]@{ Code = $p.ExitCode; Out = $printed; Err = $said.Result }
    }
    finally { $p.Dispose() }
}

# Runs a program, waits for it for at most $Seconds seconds and says what happened:
#   Problem   why Windows could not start it ('' when it started)
#   TimedOut  it did not finish in time and was stopped
#   Code      its exit code
#   Out, Err  what it printed, and what it wrote to its error output, as bytes
function Invoke-Limited([string]$Path, [string]$Arguments, [int]$Seconds) {
    $ErrorActionPreference = 'Stop'
    $result = [pscustomobject]@{ Problem = ''; TimedOut = $false; Code = -1; Out = (New-Object byte[] 0); Err = (New-Object byte[] 0) }
    $p = $null
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $Path
        $info.Arguments = $Arguments
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $info.RedirectStandardInput = $true
        $info.RedirectStandardOutput = $true
        $info.RedirectStandardError = $true
        $p = [System.Diagnostics.Process]::Start($info)
        $out = New-Object System.IO.MemoryStream
        $err = New-Object System.IO.MemoryStream
        $outTask = $p.StandardOutput.BaseStream.CopyToAsync($out)
        $errTask = $p.StandardError.BaseStream.CopyToAsync($err)
        $p.StandardInput.Close()      # nothing to read: a program that waits for a key press ends instead
        if (-not $p.WaitForExit($Seconds * 1000)) {
            try { $p.Kill() } catch { }
            $result.TimedOut = $true
            return $result
        }
        # It has ended. What it printed may still be on its way, so give it a moment.
        [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($outTask, $errTask), 3000)
        $result.Code = $p.ExitCode
        $result.Out = $out.ToArray()
        $result.Err = $err.ToArray()
    }
    catch {
        # PowerShell wraps the error of Windows in one of its own.
        $e = $_.Exception
        while ($e.InnerException) { $e = $e.InnerException }
        $result.Problem = $e.Message
    }
    finally {
        if ($p) { $p.Dispose() }
    }
    return $result
}

# The lines in what wsl.exe wrote: UTF-16, or UTF-8 when WSL was asked for that.
function Read-WslBytes([byte[]]$Bytes) {
    if ($Bytes.Length -eq 0) { return @() }
    if ($Bytes -contains 0) { $text = [Text.Encoding]::Unicode.GetString($Bytes) } else { $text = [Text.Encoding]::UTF8.GetString($Bytes) }
    return @($text -split "`r?`n" | ForEach-Object { ($_ -replace '[\u0000\uFEFF]', '').Trim() } | Where-Object { $_ })
}

# Asks Docker something and returns the lines that it prints. When Docker does not answer, its own words are the reason. The
# script that uses this says in $DockerPath which program that is.
function Read-Docker([string]$Arguments) {
    $ErrorActionPreference = 'Stop'
    $r = Invoke-Program $DockerPath $Arguments
    if ($r.Code -ne 0) { throw ($r.Err.Trim() -replace '^Error response from daemon:\s*', '') }
    return $r.Out -split "`n" | ForEach-Object { $_.TrimEnd() } | Where-Object { $_ }
}

# How Docker says that it is not running. These words of its own are English everywhere. An older one adds only what Windows
# says about its pipe, and that is in the language of Windows, so in another language its message counts as another error.
$notRunning = 'if the daemon is running|Is the docker daemon running|open //\./pipe/\S+ The system cannot find the file specified'
# While it starts, and when its engine has stopped, Docker Desktop answers with an error without a message. docker.exe then says this:
$noMessage = 'check if the server supports the requested API version'

# ---------------------------------------------------------------------------
# Does a container start? A script that asks this keeps in $first what Get-FirstLook has returned.
# ---------------------------------------------------------------------------

# Docker waits a moment before it starts a container again that has ended, and counts how often it did that. This many
# times in a row mean that the container cannot start. One time can be a fault that passes.
$tries = 3

# Docker leaves zeros out at the end of a time. With all nine digits, two times can be compared as text.
function Get-Stamp([string]$Time) {
    if ($Time -notmatch '^(.+?)(?:\.(\d+))?Z$') { return $Time }
    return "$($Matches[1]).$("$($Matches[2])".PadRight(9, '0'))Z"
}
function Test-Before([string]$Time, [string]$Other) { return [string]::CompareOrdinal($Time, $Other) -lt 0 }

# How the containers are doing: the part of the install (n8n, runners and so on, or nothing without Docker Compose), how often Docker
# has started it again, and since when it runs. What "docker compose run" has left behind has the same service name, and is left out.
function Get-ContainerStates([string[]]$Ids) {
    if ($Ids.Count -eq 0) { return }
    $format = '{{index .Config.Labels \"com.docker.compose.service\"}}|{{.Id}}|{{.Name}}|' +
        '{{.State.Status}}|{{.RestartCount}}|{{.State.StartedAt}}|{{index .Config.Labels \"com.docker.compose.oneoff\"}}'
    foreach ($line in Read-Docker "inspect --format `"$format`" $($Ids -join ' ')") {
        $w = $line.Split('|')
        if ($w[6] -eq 'True') { continue }
        [pscustomobject]@{
            Service = $w[0]; Id = $w[1]; Name = $w[2].TrimStart('/')
            Status = $w[3]; Count = [int]$w[4]; Started = (Get-Stamp $w[5])
        }
    }
}

# Each container as it is when a script begins to look at it: a table with their ids.
function Get-FirstLook([string[]]$Ids) {
    $look = @{}
    foreach ($container in Get-ContainerStates $Ids) {
        $look[$container.Id] = $container
        # Right now Docker waits before it starts this one again, so what it counted before belongs to the same trouble.
        if ($container.Status -eq 'restarting') { $container.Count = 0 }
    }
    return $look
}

# Docker does not start this one again by itself, or it has done so too often.
function Test-Failing($Container) {
    return ('exited', 'dead' -contains $Container.Status) -or ($Container.Count - $first[$Container.Id].Count -ge $tries)
}

# The last lines that a container wrote since a script began to look at it. It writes to two outputs, so the times bring
# them into order.
function Read-ContainerLog($Container) {
    $r = Invoke-Program $DockerPath "logs --timestamps --tail 1000 --since $($first[$Container.Id].Started) $($Container.Id)"
    $n = 0
    return ($r.Out + "`n" + $r.Err) -split "`n" | Where-Object { $_ -match '^(\S+Z) ?(.*)$' } |
        ForEach-Object { $n++; [pscustomobject]@{ Time = $Matches[1]; Place = $n; Text = $Matches[2] } } | Sort-Object Time, Place
}

# The same for a container that does not start. When it is just being tried once more, the lines of that try do not count yet.
function Read-EndedLog($Container) {
    $lines = @(Read-ContainerLog $Container)
    $now = @(Get-ContainerStates $Container.Id)[0]
    if ($now.Status -eq 'running') { $lines = @($lines | Where-Object { Test-Before $_.Time $now.Started }) }
    return $lines
}

# ---------------------------------------------------------------------------

# A table where A and a are two names, as they are for programs in Linux.
function New-NameTable { return New-Object Collections.Hashtable ([StringComparer]::Ordinal) }

# The folders of this computer that a container has, by their names in the container. Docker itself names the place inside its
# own Linux. What somebody typed is in a label (Docker Desktop writes those), in Binds ("docker run -v") or in Mounts (--mount).
function Read-OwnFolders([string]$Container) {
    $format = '{{range $name, $value := .Config.Labels}}{{if eq (index (split $name \"/\") 0) \"desktop.docker.io\"}}label {{$name}}={{println $value}}{{end}}{{end}}' +
        '{{range .Mounts}}real {{println (json .)}}{{end}}{{range .HostConfig.Mounts}}typed {{println (json .)}}{{end}}{{range .HostConfig.Binds}}bind {{println .}}{{end}}'
    $own = New-NameTable
    $typed = New-NameTable
    $labels = @{}
    foreach ($line in Read-Docker "container inspect --format `"$format`" $Container") {
        $kind, $text = $line -split ' ', 2
        switch ($kind) {
            'real' { $m = ConvertFrom-Json $text; if ($m.Type -eq 'bind') { $own[$m.Destination] = $m.Source } }
            'typed' { $m = ConvertFrom-Json $text; $typed[$m.Target] = $m.Source }
            'bind' { if ($text -match '^(.+):(/[^:]*)(:[^:/]*)?$') { $typed[$Matches[2]] = $Matches[1] } }
            'label' { if ($text -match '^desktop\.docker\.io/binds/(\d+/\w+)=(.*)$') { $labels[$Matches[1]] = $Matches[2] } }
        }
    }
    foreach ($name in $labels.Keys) { if ($name -match '^(\d+)/Target$') { $typed[$labels[$name]] = $labels["$($Matches[1])/Source"] } }
    foreach ($target in @($own.Keys)) {
        $path = if ($typed[$target]) { $typed[$target] } else { $own[$target] }
        if ($env:OS -eq 'Windows_NT') {
            if ($path -match '^/?/var/run/docker\.sock$') { $path = '/var/run/docker.sock' }
            elseif ($path -match '^(?:/run/desktop/mnt/host|/host_mnt|/mnt|/)?/([a-z])(/.*)?$') {
                $path = "$($Matches[1].ToUpper()):" + "$($Matches[2])/".Replace('/', '\').TrimEnd('\') + $(if (-not $Matches[2]) { '\' })
            }
        }
        $own[$target] = $path
    }
    return $own
}

# n8n has the same name in every registry. A version or a digest can come after it.
function Test-N8nImage([string]$Image) { return $Image -match '(^|/)(n8nio|n8n-io)/n8n(:[^/@]+)?(@.+)?$' }

# "1 second", "14 seconds"
function Format-Seconds([int]$Seconds) {
    if ($Seconds -eq 1) { '1 second' } else { "$Seconds seconds" }
}

# The answers for the installer are .ini files. This makes the lines of one part: a name, a value, a name, a value...
function Format-Section([string]$Name, [object[]]$Pairs) {
    "[$Name]"
    for ($i = 0; $i -lt $Pairs.Count; $i += 2) { "$($Pairs[$i])=" + ("$($Pairs[$i + 1])" -replace '\s+', ' ').Trim() }
}

# Written under another name first, so that a half-written answer is never read. UTF-16 is what Windows reads an .ini file in
# when it has letters of every language.
function Write-Answer([string]$File, [string[]]$Lines) {
    [IO.File]::WriteAllText("$File.new", ($Lines -join "`r`n") + "`r`n", [Text.Encoding]::Unicode)
    if (Test-Path -LiteralPath $File) { Remove-Item -LiteralPath $File }
    [IO.File]::Move("$File.new", $File)
}
