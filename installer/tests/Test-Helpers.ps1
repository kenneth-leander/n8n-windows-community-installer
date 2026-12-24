# Runs the helper scripts that look at the computer (docker-probe.ps1, wsl-list.ps1 and system-info.ps1), the one that checks who
# signed a program (check-signature.ps1) and the one that starts Docker Desktop (docker-start.ps1) against stand-ins for docker.exe,
# wsl.exe and Docker Desktop, and checks that every way the real ones can answer gives the right line: when they work, when they say
# something is wrong, when they print nonsense, when they fail without a word, and when they never answer.
# Nothing may fail quietly: whatever happened is in the line the installer gets, so that it can show it.
#
# On Windows, run it with Windows PowerShell 5.1, which is what the installer uses on a user's computer (and which has
# its own ways, one of them found by this very test: Start-Process loses the exit code of the program it starts):
#   powershell -NoProfile -ExecutionPolicy Bypass -File installer\tests\Test-Helpers.ps1
# It also runs with PowerShell 7 on Linux, except for the cases that need wsl.exe's UTF-16 output, which are left out there.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$onWindows = ($PSVersionTable.PSVersion.Major -lt 6) -or $IsWindows
$scripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts'
$work = Join-Path ([IO.Path]::GetTempPath()) ('n8n-helpers-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work -Force | Out-Null
$script:problems = @()

# The program that runs the helper scripts and the stand-in: the one this script runs in.
$shell = (Get-Process -Id $PID).Path

# The stand-in for docker.exe and wsl.exe. It answers as the environment variables FAKE_* say, so one program serves every case:
#   FAKE_OUT, FAKE_CODE     what it prints and its exit code
#   FAKE_OUT_V, FAKE_CODE_V the same when it is asked with -v (wsl -l -v), if they are given
#   FAKE_COMPOSE            what it prints when it is asked with compose. When it is not given, it has no such command
#   FAKE_UTF16=1            print as UTF-16, like wsl.exe does
#   FAKE_ERR                what it writes to its error output
#   FAKE_SLEEP              seconds to wait before it does anything (to look like a program that never answers)
#   FAKE_ONCE               a file. The program waits only as long as it is not there, and makes it
#   FAKE_READY              a file. As long as it is not there, the program says that Docker is not running
#   FAKE_BUSY               what it says instead while that file is not there
#   FAKE_HAS                the Linux distributions, like ;Ubuntu;, in which a program has the port that port-user.ps1 asks about (--exec)
#   FAKE_ENGINE             what "docker desktop" does: ok (Docker is ready, with Linux containers), unknown (there is no such
#                           command), help (it prints how it is used), never (it does not end), or the error that it gives
if ($onWindows) {
    # A program of its own, like docker.exe and wsl.exe. A batch file would not do: cmd.exe takes a | in the arguments for a
    # pipe, and stopping it would leave the PowerShell that it started running.
    $fake = Join-Path $work 'fake.exe'
    Add-Type -OutputAssembly $fake -OutputType ConsoleApplication -TypeDefinition @'
using System;
using System.Text;
using System.Threading;
public static class FakeProgram
{
    public static int Main(string[] args)
    {
        string text = Environment.GetEnvironmentVariable("FAKE_OUT");
        string code = Environment.GetEnvironmentVariable("FAKE_CODE");
        if (Array.IndexOf(args, "-v") >= 0)
        {
            string textV = Environment.GetEnvironmentVariable("FAKE_OUT_V");
            string codeV = Environment.GetEnvironmentVariable("FAKE_CODE_V");
            if (!string.IsNullOrEmpty(textV)) { text = textV; }
            if (!string.IsNullOrEmpty(codeV)) { code = codeV; }
        }
        string err = Environment.GetEnvironmentVariable("FAKE_ERR");
        string sleep = Environment.GetEnvironmentVariable("FAKE_SLEEP");
        string ready = Environment.GetEnvironmentVariable("FAKE_READY");
        if (System.Diagnostics.Process.GetCurrentProcess().ProcessName == "Docker Desktop")
        {
            // Docker Desktop. The file "started" in the folder that it is started in says how often it was. FAKE_DESKTOP=2;5: after 2
            // seconds Docker is ready, and after 5 seconds Docker Desktop ends. 0 is never.
            string[] times = Environment.GetEnvironmentVariable("FAKE_DESKTOP").Split(';');
            System.IO.File.AppendAllText("started", "x");
            int soon = int.Parse(times[0]), end = int.Parse(times[1]);
            if (soon > 0) { Thread.Sleep(soon * 1000); System.IO.File.WriteAllText(ready, ""); }
            Thread.Sleep(end > 0 ? (end - soon) * 1000 : 60000);
            return 0;
        }
        if (args.Length > 0 && args[0] == "desktop")
        {
            string engine = Environment.GetEnvironmentVariable("FAKE_ENGINE");
            System.IO.File.AppendAllText(ready + ".calls", string.Join(" ", args) + "\n");
            if (engine == "ok") { System.IO.File.WriteAllText(ready, "linux"); return 0; }
            if (engine == "help") { Console.WriteLine("Usage:  docker desktop COMMAND"); return 0; }
            if (engine == "never") { Thread.Sleep(40000); return 0; }
            Console.Error.Write(engine == "unknown" ? "docker: unknown command: docker desktop\n\nRun 'docker --help' for more information" : engine);
            return 1;
        }
        if (!string.IsNullOrEmpty(ready) && System.IO.File.Exists(ready) && System.IO.File.ReadAllText(ready) == "linux")
        {
            text = text.Replace("windows", "linux");
        }
        if (!string.IsNullOrEmpty(ready) && !System.IO.File.Exists(ready))
        {
            text = "";
            code = "1";
            err = Environment.GetEnvironmentVariable("FAKE_BUSY");
            if (string.IsNullOrEmpty(err)) { err = "Cannot connect to the Docker daemon. Is the docker daemon running?"; }
        }
        if (Array.IndexOf(args, "--exec") >= 0)
        {
            text = Environment.GetEnvironmentVariable("FAKE_HAS").Contains(";" + args[1] + ";") ? "found\n" : "";
        }
        if (Array.IndexOf(args, "compose") >= 0)
        {
            text = Environment.GetEnvironmentVariable("FAKE_COMPOSE");
            if (string.IsNullOrEmpty(text)) { code = "1"; err = "docker: 'compose' is not a docker command."; }
            if (text == "never") { sleep = "40"; }
        }
        string once = Environment.GetEnvironmentVariable("FAKE_ONCE");
        if (!string.IsNullOrEmpty(once))
        {
            if (System.IO.File.Exists(once)) { sleep = ""; } else { System.IO.File.WriteAllText(once, ""); }
        }
        if (!string.IsNullOrEmpty(sleep)) { Thread.Sleep(int.Parse(sleep) * 1000); }
        if (!string.IsNullOrEmpty(text))
        {
            bool utf16 = !string.IsNullOrEmpty(Environment.GetEnvironmentVariable("FAKE_UTF16"));
            byte[] bytes = utf16 ? Encoding.Unicode.GetBytes(text) : Encoding.UTF8.GetBytes(text);
            using (System.IO.Stream o = Console.OpenStandardOutput()) { o.Write(bytes, 0, bytes.Length); o.Flush(); }
        }
        if (!string.IsNullOrEmpty(err)) { Console.Error.Write(err); }
        return string.IsNullOrEmpty(code) ? 0 : int.Parse(code);
    }
}
'@
}
else {
    # The same as a shell script that starts a PowerShell script.
    @'
$text = $env:FAKE_OUT
$code = $env:FAKE_CODE
$said = $env:FAKE_ERR
$sleep = $env:FAKE_SLEEP
if ($args[0] -eq 'desktop') {
    Add-Content -LiteralPath "$env:FAKE_READY.calls" ($args -join ' ')
    switch -CaseSensitive ($env:FAKE_ENGINE) {
        'ok' { Set-Content -LiteralPath $env:FAKE_READY 'linux' -NoNewline; exit 0 }
        'help' { 'Usage:  docker desktop COMMAND'; exit 0 }
        'never' { Start-Sleep -Seconds 40; exit 0 }
        'unknown' { [Console]::Error.Write("docker: unknown command: docker desktop`n`nRun 'docker --help' for more information"); exit 1 }
    }
    [Console]::Error.Write($env:FAKE_ENGINE)
    exit 1
}
if ($env:FAKE_READY -and (Test-Path -LiteralPath $env:FAKE_READY) -and "$(Get-Content -LiteralPath $env:FAKE_READY)" -eq 'linux') {
    $text = $text -replace 'windows', 'linux'
}
if ($env:FAKE_READY -and -not (Test-Path -LiteralPath $env:FAKE_READY)) {
    $text = ''
    $code = 1
    $said = if ($env:FAKE_BUSY) { $env:FAKE_BUSY } else { 'Cannot connect to the Docker daemon. Is the docker daemon running?' }
}
if ($args -contains '-v') {
    if ($env:FAKE_OUT_V) { $text = $env:FAKE_OUT_V }
    if ($env:FAKE_CODE_V) { $code = $env:FAKE_CODE_V }
}
if ($args -contains '--exec') { $text = if ("$env:FAKE_HAS".Contains(";$($args[1]);")) { "found`n" } else { '' } }
if ($args -contains 'compose') {
    $text = $env:FAKE_COMPOSE
    if (-not $text) { $code = 1; $said = "docker: 'compose' is not a docker command." }
    if ($text -eq 'never') { $sleep = 40 }
}
if ($env:FAKE_ONCE) {
    if (Test-Path -LiteralPath $env:FAKE_ONCE) { $sleep = '' } else { Set-Content -LiteralPath $env:FAKE_ONCE '' }
}
if ($sleep) { Start-Sleep -Seconds ([int]$sleep) }
if ($text) {
    if ($env:FAKE_UTF16) { $bytes = [Text.Encoding]::Unicode.GetBytes($text) } else { $bytes = [Text.Encoding]::UTF8.GetBytes($text) }
    $out = [Console]::OpenStandardOutput()
    $out.Write($bytes, 0, $bytes.Length)
    $out.Flush()
}
if ($said) { [Console]::Error.Write($said) }
exit ([int]$code)
'@ | Set-Content -Path (Join-Path $work 'fake.ps1') -Encoding ascii
    $fake = Join-Path $work 'fake'
    "#!/bin/sh`nexec '$shell' -NoProfile -File `"`$(dirname `"`$0`")/fake.ps1`" `"`$@`"`n" | Set-Content -Path $fake -Encoding ascii -NoNewline
    & chmod +x $fake
}

# Runs a block with the FAKE_* variables as given. They are put back afterwards.
function Use-Fakes([hashtable]$fakes, [scriptblock]$block) {
    $names = 'FAKE_OUT', 'FAKE_OUT_V', 'FAKE_HAS', 'FAKE_COMPOSE', 'FAKE_UTF16', 'FAKE_ERR', 'FAKE_CODE', 'FAKE_CODE_V', 'FAKE_SLEEP', 'FAKE_ONCE', 'FAKE_READY', 'FAKE_BUSY',
        'FAKE_ENGINE', 'FAKE_DESKTOP', 'BASH_ENV', 'APPDATA'
    $saved = @{}
    foreach ($n in $names) { $saved[$n] = [Environment]::GetEnvironmentVariable($n, 'Process') }
    try {
        foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $fakes[$n], 'Process') }
        & $block
    }
    finally {
        foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $saved[$n], 'Process') }
    }
}

# Runs a helper script with the stand-in set up as the FAKE_* variables say and returns what it printed (one string
# per line).
$flags = @('-NoProfile')
if ($onWindows) { $flags += @('-ExecutionPolicy', 'Bypass') }
function Invoke-Helper([string]$script, [string[]]$arguments, [hashtable]$fakes) {
    Use-Fakes $fakes {
        $started = Get-Date
        if (-not [IO.Path]::IsPathRooted($script)) { $script = Join-Path $scripts $script }
        $lines = @(& $shell @flags -File $script @arguments)
        $code = $LASTEXITCODE
        [pscustomobject]@{ Lines = $lines; Code = $code; Seconds = ((Get-Date) - $started).TotalSeconds }
    }
}

function Check([string]$name, $result, [string]$expected) {
    $got = ($result.Lines -join "`n")
    if ($result.Code -eq 0 -and $got -match $expected) { Write-Host "  ok    $name" }
    else { Write-Host "  FAIL  $name`n        expected /$expected/ and exit code 0, got exit code $($result.Code): [$got]"; $script:problems += $name }
}

Write-Host '=== docker-probe.ps1'
$probe = @('-DockerPath', $fake)
$linux = @{ FAKE_OUT = '27.3.1|linux' }
Check 'Docker is ready' (Invoke-Helper 'docker-probe.ps1' $probe ($linux + @{ FAKE_COMPOSE = '2.29.7' })) '^ready\|27\.3\.1\|2\.29\.7$'
Check 'the Docker Compose of Docker Desktop' (Invoke-Helper 'docker-probe.ps1' $probe ($linux + @{ FAKE_COMPOSE = 'v2.29.7-desktop.1' })) '^ready\|27\.3\.1\|2\.29\.7-desktop\.1$'
Check 'Docker has no Docker Compose' (Invoke-Helper 'docker-probe.ps1' $probe $linux) '^nocompose\|27\.3\.1$'
Check 'Docker Compose prints nonsense' (Invoke-Helper 'docker-probe.ps1' $probe ($linux + @{ FAKE_COMPOSE = 'hello' })) '^error\|Unexpected output of docker compose version: hello$'
Check 'Docker Compose never answers' (Invoke-Helper 'docker-probe.ps1' ($probe + @('-TimeoutSec', '3')) ($linux + @{ FAKE_COMPOSE = 'never' })) '^timeout\|No response from Docker Compose within 3 seconds\.$'
Check 'Docker is set to Windows containers' (Invoke-Helper 'docker-probe.ps1' $probe @{ FAKE_OUT = '27.3.1|windows' }) '^windows\|27\.3\.1$'
Check 'Docker is ready and also complains about something' (Invoke-Helper 'docker-probe.ps1' $probe @{ FAKE_OUT = '27.3.1|linux'; FAKE_COMPOSE = '5.8.1'; FAKE_ERR = 'WARNING: a context could not be read' }) '^ready\|27\.3\.1\|5\.8\.1$'
# What Docker says when it is not running. Newer versions have words of their own for it, and Windows' part behind them is in the
# language of Windows. Older ones have only that part.
$pipe = 'open //./pipe/dockerDesktopLinuxEngine: '
$notRunning = @{
    'a newer Docker' = "failed to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine; check if the path is correct and if the daemon is running: ${pipe}Das System kann die angegebene Datei nicht finden."
    'an older Docker' = "error during connect: this error may indicate that the docker daemon is not running: Get ""http://x/v1.47/version"": ${pipe}The system cannot find the file specified."
    'Docker over the network' = 'Cannot connect to the Docker daemon at tcp://localhost:2375. Is the docker daemon running?'
}
foreach ($k in $notRunning.Keys) {
    Check "Docker is not running ($k)" (Invoke-Helper 'docker-probe.ps1' $probe @{ FAKE_ERR = $notRunning[$k]; FAKE_CODE = '1' }) ('^stopped\|' + [regex]::Escape($notRunning[$k]) + '$')
}
# While Docker Desktop starts, and when its engine has stopped, it answers with an error that has no message. Then it helps to wait, or to restart it.
$noWords = 'request returned 500 Internal Server Error for API route and version http://%2F%2F.%2Fpipe%2FdockerDesktopLinuxEngine/v1.51/version, check if the server supports the requested API version'
Check 'Docker answers without a message' (Invoke-Helper 'docker-probe.ps1' $probe @{ FAKE_ERR = $noWords; FAKE_CODE = '1' }) ('^timeout\|' + [regex]::Escape($noWords) + '$')
$refused = 'permission denied while trying to connect to the docker API at npipe:////./pipe/dockerDesktopLinuxEngine'
Check 'Docker says something else' (Invoke-Helper 'docker-probe.ps1' $probe @{ FAKE_ERR = $refused; FAKE_CODE = '1' }) ('^failed\|' + [regex]::Escape($refused) + '$')
Check 'Docker prints nonsense' (Invoke-Helper 'docker-probe.ps1' $probe @{ FAKE_OUT = 'hello' }) '^error\|Unexpected output of docker version: hello$'
Check 'Docker fails without a word' (Invoke-Helper 'docker-probe.ps1' $probe @{ FAKE_CODE = '3' }) '^error\|docker version failed with exit code 3\.$'
$r = Invoke-Helper 'docker-probe.ps1' ($probe + @('-TimeoutSec', '3')) @{ FAKE_SLEEP = '40' }
Check 'Docker never answers' $r '^timeout\|No response within 3 seconds\.$'
if ($r.Seconds -gt 30) { Write-Host "  FAIL  Docker never answers: the probe took $([int]$r.Seconds) seconds"; $script:problems += 'probe time' }
$notAProgram = Join-Path $work 'not-a-program.txt'
Set-Content -Path $notAProgram -Value 'text'
Check 'docker.exe cannot be started' (Invoke-Helper 'docker-probe.ps1' @('-DockerPath', $notAProgram) @{}) '^error\|docker\.exe could not be started: '
# With docker.exe off the PATH, the answer is "missing".
# The PATH is an empty folder here: some computers keep docker.exe in a folder that is always on the PATH.
$emptyFolder = Join-Path $work 'empty'
New-Item -ItemType Directory -Path $emptyFolder -Force | Out-Null
$savedPath = $env:PATH
try {
    $env:PATH = $emptyFolder
    Check 'Docker is not installed' (Invoke-Helper 'docker-probe.ps1' @() @{}) '^missing$'
}
finally { $env:PATH = $savedPath }

Write-Host '=== wsl-list.ps1'
$list = @('-WslPath', $fake, '-TimeoutSec', '5')
$table = "  NAME              STATE           VERSION`r`n* Ubuntu            Running         2`r`n  docker-desktop    Stopped         2`r`n"
$tableTwo = "  NAME              STATE           VERSION`r`n* Ubuntu-22.04      Running         2`r`n  Debian            Stopped         1`r`n"
$none = "Windows Subsystem for Linux has no installed distributions.`r`nUse 'wsl.exe --list --online' to list available distributions`r`nand 'wsl.exe --install <Distro>' to install.`r`n"
$noneToday = "Windows-Subsystem fuer Linux: Es sind keine Distributionen installiert.`r`nFehlercode: Wsl/WSL_E_DEFAULT_DISTRO_NOT_FOUND`r`n"
$notInstalled = "The Windows Subsystem for Linux is not installed. You can install by running 'wsl.exe --install'.`r`nFor more information please visit https://aka.ms/wslinstall`r`n"
# On Linux, PowerShell turns the stand-in's UTF-16 into something else on its way into a file, so those cases only run on Windows.
if ($onWindows) {
    Check 'one distribution' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_UTF16 = '1'; FAKE_OUT = "Ubuntu`r`ndocker-desktop`r`n"; FAKE_OUT_V = $table }) '^Ubuntu\|2\|Running$'
    Check 'two distributions, one on WSL 1' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_UTF16 = '1'; FAKE_OUT = "Ubuntu-22.04`r`nDebian`r`n"; FAKE_OUT_V = $tableTwo }) '^Ubuntu-22\.04\|2\|Running\nDebian\|1\|Stopped$'
    Check 'no distribution: WSL says so' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_UTF16 = '1'; FAKE_OUT = $none; FAKE_CODE = '1' }) '^!none\|Windows Subsystem for Linux has no installed distributions\.'
    Check 'WSL is not installed (only its stub is)' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_UTF16 = '1'; FAKE_OUT = $notInstalled; FAKE_CODE = '1' }) '^!missing\|The Windows Subsystem for Linux is not installed\.'
    Check 'the same message with exit code 0 is not a distribution either' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_UTF16 = '1'; FAKE_OUT = $notInstalled }) '^!missing\|The Windows Subsystem for Linux is not installed\.'
    Check 'only the distributions of Docker Desktop' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_UTF16 = '1'; FAKE_OUT = "docker-desktop`r`ndocker-desktop-data`r`n"; FAKE_OUT_V = $table }) '^!none\|Reserved for Docker Desktop or Rancher Desktop: docker-desktop, docker-desktop-data\.$'
    Check 'an old Windows that does not know wsl -l -v' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_UTF16 = '1'; FAKE_OUT = "Ubuntu`r`n"; FAKE_OUT_V = "Invalid command line option: -v`r`n"; FAKE_CODE_V = '1' }) '^Ubuntu\|1\|Unknown$'
}
Check 'one distribution (UTF-8 output)' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = "Ubuntu`nDebian`n"; FAKE_OUT_V = "  NAME    STATE    VERSION`n* Ubuntu  Running  2`n  Debian  Stopped  1`n" }) '^Ubuntu\|2\|Running\nDebian\|1\|Stopped$'
# A name from an earlier version of WSL can have spaces and any letters in it. It comes whole, as the record of an install has it (PathForRecord
# in util.iss). The table belongs to the name that it says, also when another name begins with the same letters.
$long = 'Ubuntu-' + ('24.04-' * 16) + 'x'
$umlaut = 'J' + [char]0xF6 + 'rg'
$kanji = [string][char]0x65E5 + [char]0x672C
$names = @('My', 'My Linux', $umlaut, $kanji, '50% off|x', $long, '!new')
$rows = "  NAME    STATE    VERSION`n* My Linux    Running   2`n  My    Stopped   1`n  $umlaut   Stopped   2`n  $kanji   Running   2`n  50% off|x   Stopped   2`n  $long   Stopped   1`n  !new   Stopped   2`n"
Check 'names with spaces and other letters, and a long one' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = ($names -join "`n") + "`n"; FAKE_OUT_V = $rows }) `
    ("^My\|1\|Stopped\nMy Linux\|2\|Running\nJ%u00F6rg\|2\|Stopped\n%u65E5%u672C\|2\|Running\n50%u0025 off%u007Cx\|2\|Stopped\n$([regex]::Escape($long))\|1\|Stopped\n" +
        '%u0021new\|2\|Stopped$')
Check 'the distribution of Docker Desktop is running' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = "docker-desktop`nUbuntu`n"; FAKE_OUT_V = "  NAME    STATE    VERSION`n* Ubuntu  Stopped  2`n  docker-desktop   Running   2`n" }) `
    '^Ubuntu\|2\|Stopped\ndocker\|running$'
Check 'only the distribution of Docker Desktop, and it is running' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = "docker-desktop`n"; FAKE_OUT_V = "  NAME    STATE    VERSION`n* docker-desktop   Running   2`n" }) `
    '^!none\|Reserved for Docker Desktop or Rancher Desktop: docker-desktop\.\ndocker\|running$'
Check 'no distribution (UTF-8 output)' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = $none; FAKE_CODE = '1' }) '^!none\|Windows Subsystem for Linux has no installed distributions\.'
Check 'no distribution, in another language' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = $noneToday; FAKE_CODE = '1' }) '^!none\|Windows-Subsystem fuer Linux: Es sind keine Distributionen installiert\. Fehlercode: Wsl/WSL_E_DEFAULT_DISTRO_NOT_FOUND$'
Check 'WSL is not installed (UTF-8 output)' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = $notInstalled; FAKE_CODE = '1' }) '^!missing\|The Windows Subsystem for Linux is not installed\.'
$notInstalledFr = "Le Sous-syst$([char]0xE8)me Windows pour Linux n'est pas install$([char]0xE9). Vous pouvez l'installer en ex$([char]0xE9)cutant 'wsl.exe --install'.`r`nPour plus d'informations, consultez https://aka.ms/wslinstall`r`n"
Check 'WSL is not installed, in another language' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = $notInstalledFr; FAKE_CODE = '1' }) '^!missing\|Le Sous-syst.me Windows pour Linux'
Check 'only the distributions of Docker Desktop (UTF-8 output)' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_OUT = "docker-desktop`ndocker-desktop-data`n" }) '^!none\|Reserved for Docker Desktop or Rancher Desktop: docker-desktop, docker-desktop-data\.$'
Check 'WSL fails with a message' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_ERR = 'something went wrong'; FAKE_CODE = '2' }) '^!failed\|something went wrong$'
Check 'WSL fails without a word' (Invoke-Helper 'wsl-list.ps1' $list @{ FAKE_CODE = '2' }) '^!error\|wsl --list failed with exit code 2\.$'
$r = Invoke-Helper 'wsl-list.ps1' @('-WslPath', $fake, '-TimeoutSec', '3') @{ FAKE_SLEEP = '40' }
Check 'WSL never answers' $r '^!timeout\|No response within 3 seconds\.$'
if ($r.Seconds -gt 30) { Write-Host "  FAIL  WSL never answers: the helper took $([int]$r.Seconds) seconds"; $script:problems += 'wsl time' }
# With -Wait it asks again until WSL responds.
$r = Invoke-Helper 'wsl-list.ps1' @('-WslPath', $fake, '-TimeoutSec', '3', '-Wait') @{ FAKE_SLEEP = '40'; FAKE_ONCE = (Join-Path $work 'asked'); FAKE_OUT = "Ubuntu`n"; FAKE_OUT_V = "  NAME    STATE    VERSION`n* Ubuntu  Running  2`n" }
Check 'WSL responds after a while' $r '^Ubuntu\|2\|Running$'
Check 'wsl.exe cannot be started' (Invoke-Helper 'wsl-list.ps1' @('-WslPath', $notAProgram) @{}) '^!error\|wsl\.exe could not be started: '

Write-Host '=== forwarding.ps1'
# The small server runs in the Node.js of this computer, as TestServer in forwarding.iss starts it in Linux. Its stand-in for wsl.exe runs what stands behind
# --exec, so this is for Linux only. The server is on every address of IPv4, and not on [::1].
if (-not $onWindows) {
    $runs = Join-Path $work 'runs'
    "#!/bin/sh`nwhile [ `"`$1`" != --exec ]; do shift; done; shift; exec `"`$@`"`n" | Set-Content -Path $runs -Encoding ascii -NoNewline
    & chmod +x $runs
    $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Any), 0
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $server = @'
const s=require(`http`).createServer((q,r)=>r.end(`n8n-installer`));s.on(`error`,e=>{console.log(`ERROR=`+e.message);process.exit(1)});
s.listen(PORT,`0.0.0.0`,()=>console.log(`READY`));process.stdin.resume().on(`end`,()=>process.exit());setTimeout(()=>process.exit(),45000)
'@ -replace '\r?\n', '' -replace 'PORT', $port
    $file = Join-Path $work 'server.txt'
    function Test-Server([string]$Path, [string[]]$Switches) {
        "-d Ubuntu --exec sh -c `"cd /; exec node -e '$server'`"" | Set-Content -Path $file -Encoding ascii -NoNewline
        return Invoke-Helper 'forwarding.ps1' (@('-ArgumentsFile', $file, '-Port', $port, '-TimeoutSec', '3', '-WslPath', $Path) + $Switches) @{}
    }
    Check 'another program has the port' (Test-Server $runs @('-Loopback', '-Lan')) "^server\|listen EADDRINUSE: address already in use 0\.0\.0\.0:$port$"
    $listener.Stop()
    Check 'other devices can connect' (Test-Server $runs @('-Lan')) "^lan\|http://\d+\.\d+\.\d+\.\d+:$port\|ok$"
    Check 'Windows cannot connect to [::1]' (Test-Server $runs @('-Loopback', '-Lan')) '^loopback\|failed\|[^|\r\n]+$'
    Check 'wsl.exe cannot be started for the server' (Test-Server $notAProgram @('-Lan')) '^server\|wsl\.exe could not be started: [^|\r\n]+$'
}

# Runs a helper script after other lines: stand-ins for commands of Windows, which are there instead of the real ones.
function Invoke-After([string]$Lines, [string]$Script, [string]$Arguments, [hashtable]$Fakes = @{}) {
    $file = Join-Path $work 'after.ps1'
    Set-Content -Path $file -Encoding ascii -Value "$Lines`n& '$(Join-Path $scripts $Script)' $Arguments`nexit `$LASTEXITCODE"
    return Invoke-Helper $file @() $Fakes
}

Write-Host '=== system-info.ps1'
# What Windows answers is given here: the state of its two features (1 is enabled, 2 is disabled), whether a hypervisor is running, and
# what it says about the processor. Without $Windows, it gives an error.
function Get-System([hashtable]$Fakes, [string]$Windows, [string]$Wsl = $fake) {
    $asked = 'function Get-CimInstance([string]$ClassName, [string]$Filter) { ' + $(if ($Windows) {
        '$feature, $machine, $hypervisor, $firmware, $slat, $architecture = ' + $Windows + '
        switch ($ClassName) {
            "Win32_OptionalFeature" {
                if ($Filter -match "Microsoft-Windows-Subsystem-Linux") { if ($feature) { [pscustomobject]@{ InstallState = $feature } } }
                elseif ($Filter -match "VirtualMachinePlatform") { if ($machine) { [pscustomobject]@{ InstallState = $machine } } }
            }
            "Win32_ComputerSystem" { [pscustomobject]@{ HypervisorPresent = $hypervisor } }
            "Win32_Processor" {
                $answer = [pscustomobject]@{ VirtualizationFirmwareEnabled = $firmware; SecondLevelAddressTranslationExtensions = $slat; Architecture = $architecture }
                $answer, $answer
            }
        }' } else { 'throw "Access denied"' }) + ' }'
    return Invoke-After $asked 'system-info.ps1' "-WslPath '$Wsl' -TimeoutSec 3" $Fakes
}
$usual = '1, 1, $true, $false, $false, 9'                                    # everything is enabled, and the hypervisor is running
$off = '2, 2, $false, $true, $true, 9'                                       # Windows without these features
$wslNow = "WSL version: 2.6.1.0`r`nKernel version: 6.6.87.2-1`r`nWSLg version: 1.0.66`r`nWindows version: 10.0.26200.7462`r`n"
Check 'WSL is installed' (Get-System @{ FAKE_OUT = $wslNow } $usual) '^wsl\|2\.6\.1\.0\nplatform\|yes\nvirtualization\|yes\nslat\|yes$'
if ($onWindows) { Check 'WSL is installed (UTF-16 output)' (Get-System @{ FAKE_UTF16 = '1'; FAKE_OUT = $wslNow } $usual) '^wsl\|2\.6\.1\.0\n' }
Check 'WSL is installed, in another language' (Get-System @{ FAKE_OUT = "Version WSL : 2.1.5.0`nVersion du noyau : 5.15.146.1-2`n" } $usual) '^wsl\|2\.1\.5\.0\n'
Check 'WSL is not installed' (Get-System @{ FAKE_OUT = $notInstalled; FAKE_CODE = '1' } $off) '^wsl\|missing\nplatform\|no\nvirtualization\|yes\nslat\|yes$'
$notInstalledDe = "Das Windows-Subsystem fuer Linux ist nicht installiert. Fuehren Sie 'wsl.exe --install' aus.`r`nWeitere Informationen finden Sie unter https://aka.ms/wslinstall`r`n"
Check 'WSL is not installed, in another language, and Windows does not say anything' (Get-System @{ FAKE_OUT = $notInstalledDe; FAKE_CODE = '1' } '') '^wsl\|missing\nplatform\|\nvirtualization\|\nslat\|$'
$unknown = "Ungueltige Befehlszeilenoption: --version`r`nCopyright (c) Microsoft Corporation. Alle Rechte vorbehalten.`r`n"
Check 'the WSL of Windows has no version number' (Get-System @{ FAKE_OUT = $unknown; FAKE_CODE = '1' } $usual) '^wsl\|inbox\nplatform\|yes\n'
Check 'the wsl.exe of Windows, but its feature is disabled' (Get-System @{ FAKE_OUT = $unknown; FAKE_CODE = '1' } $off) '^wsl\|missing\nplatform\|no\n'
Check 'there is no wsl.exe' (Get-System @{} $off (Join-Path $work 'none.exe')) '^wsl\|missing\nplatform\|no\n'
Check 'WSL does not answer: nothing is said about it' (Get-System @{ FAKE_SLEEP = '40' } $usual) '^wsl\|\nplatform\|yes\n'
Check 'WSL is installed, but not the Virtual Machine Platform' (Get-System @{ FAKE_OUT = $wslNow } '2, 2, $false, $true, $true, 9') '^wsl\|2\.6\.1\.0\nplatform\|no\nvirtualization\|yes\nslat\|yes$'
Check 'virtualization is disabled' (Get-System @{ FAKE_OUT = $notInstalled; FAKE_CODE = '1' } '2, 2, $false, $false, $true, 9') '\nvirtualization\|no\nslat\|yes$'
Check 'the processor has no SLAT' (Get-System @{ FAKE_OUT = $notInstalled; FAKE_CODE = '1' } '2, 2, $false, $true, $false, 9') '\nvirtualization\|yes\nslat\|no$'
Check 'an ARM64 processor: Windows does not answer these two for it' (Get-System @{ FAKE_OUT = $notInstalled; FAKE_CODE = '1' } '2, 2, $false, $false, $false, 12') '\nvirtualization\|\nslat\|$'
Check 'Windows does not know the features' (Get-System @{ FAKE_OUT = $wslNow } '$null, $null, $null, $null, $null, $null') '^wsl\|2\.6\.1\.0\nplatform\|\nvirtualization\|\nslat\|$'

Write-Host '=== check-signature.ps1'
# Windows gives the state of the signature, a message, and the name of the signer.
function Get-Signature([string]$State, [string]$Subject, [string]$Message = '') {
    $asked = "function Get-AuthenticodeSignature([string]`$LiteralPath) { [pscustomobject]@{ Status = '$State'; StatusMessage = '$Message'; SignerCertificate = " +
        $(if ($Subject) { "[pscustomobject]@{ Subject = '$Subject' }" } else { '$null' }) + ' } }'
    return Invoke-After $asked 'check-signature.ps1' "-File '$fake' -Company Docker"
}
$dockerInc = 'CN=Docker Inc, O=Docker Inc, L=Palo Alto, S=California, C=US'
Check 'signed by Docker' (Get-Signature 'Valid' $dockerInc) '^valid\|CN=Docker Inc, O=Docker Inc, L=Palo Alto, S=California, C=US$'
Check 'signed by Docker, whose name has a comma' (Get-Signature 'Valid' 'CN="Docker, Inc.", O="Docker, Inc.", C=US') '^valid\|'
Check 'signed by somebody else' (Get-Signature 'Valid' 'CN=Docker Inc, O=Another Company, C=US') '^invalid\|The file is signed by Another Company\.$'
Check 'a company whose name only begins like it' (Get-Signature 'Valid' 'CN=x, O=Dockerize Ltd, C=US') '^invalid\|The file is signed by Dockerize Ltd\.$'
Check 'signed by a person' (Get-Signature 'Valid' 'CN=Docker Inc, C=US') '^invalid\|The file is signed by CN=Docker Inc, C=US\.$'
Check 'not signed' (Get-Signature 'NotSigned' '' 'The file x is not digitally signed. You cannot run this script on the current system.') '^invalid\|The file has no digital signature\.$'
Check 'changed after it was signed' (Get-Signature 'HashMismatch' $dockerInc 'The contents of file x might have been changed.') '^invalid\|The file does not match its digital signature\.$'
Check 'a signature that Windows does not trust' (Get-Signature 'NotTrusted' $dockerInc 'A certificate was explicitly revoked by its issuer.') '^invalid\|A certificate was explicitly revoked by its issuer\.$'
Check 'the check fails' (Invoke-After 'function Get-AuthenticodeSignature([string]$LiteralPath) { throw "Access is denied." }' 'check-signature.ps1' "-File '$fake' -Company Docker") '^invalid\|Access is denied\.$'
if ($onWindows) { Check 'a real program that is not signed' (Invoke-Helper 'check-signature.ps1' @('-File', $fake, '-Company', 'Docker') @{}) '^invalid\|The file has no digital signature\.$' }

Write-Host '=== docker-start.ps1'
$appData = Join-Path $work 'appdata'
$settings = Join-Path $appData 'Docker'
New-Item -ItemType Directory -Path $settings -Force | Out-Null
# What the stand-in for Docker Desktop does when it is started: "2;5" makes Docker ready after 2 seconds and ends Docker Desktop
# after 5 seconds, and 0 is never.
function Set-Times($Desktop, [string]$Times) {
    $Desktop.Fakes.FAKE_DESKTOP = $Times
    if ($onWindows) { return }
    # On Linux, it is a copy of bash. It has nothing to run but the file in BASH_ENV.
    $soon, $end = $Times.Split(';')
    $lines = @('exec > /dev/null 2>&1 < /dev/null', 'unset BASH_ENV', 'printf x >> started')
    if ([int]$soon) { $lines += "sleep $soon", "touch '$($Desktop.Ready)'" }
    $lines += "sleep $(if ([int]$end) { [int]$end - [int]$soon } else { 60 })", 'exit'
    Set-Content -Path $Desktop.Fakes.BASH_ENV -Encoding ascii -Value $lines
}
# A folder of Docker Desktop with a stand-in for its program, and Docker, which is ready when a file is there.
function New-Desktop([string]$Name, [string]$Times) {
    $place = Join-Path $work $Name
    New-Item -ItemType Directory -Path (Join-Path $place 'resources/bin') -Force | Out-Null
    $ready = Join-Path $work "$Name.ready"
    $new = [pscustomobject]@{ Place = $place; Program = (Join-Path $place 'Docker Desktop.exe'); Ready = $ready; Answer = "$ready.ini"
        Fakes = @{ FAKE_READY = $ready; FAKE_OUT = '27.3.1|linux'; BASH_ENV = "$ready.sh"; APPDATA = $appData } }
    Copy-Item $(if ($onWindows) { $fake } else { '/bin/bash' }) $new.Program
    Set-Times $new $Times
    return $new
}
function Open-Desktop($Desktop) {
    Use-Fakes $Desktop.Fakes { Start-Process -FilePath $Desktop.Program -WorkingDirectory $Desktop.Place -PassThru }
    Start-Sleep -Milliseconds 500
}
function Get-Arguments($Desktop, [string[]]$More) { return @('-DockerPath', $fake, '-Folder', $Desktop.Place) + $More }
function Start-Docker($Desktop, [string[]]$More = @(), [hashtable]$Fakes = @{}) {
    return Invoke-Helper 'docker-start.ps1' (Get-Arguments $Desktop $More) ($Desktop.Fakes + $Fakes)
}
# The same for the installer, which gets an answer in a file.
function Get-DockerStart($Desktop, [string[]]$More = @(), [hashtable]$Fakes = @{}) {
    return Start-Docker $Desktop (@('-Answer', $Desktop.Answer) + $More) $Fakes
}
function Check-Start([string]$Name, $Result, [int]$Code, [string]$Expected, $Desktop, [string]$State, [int]$Started) {
    $problems = @()
    $printed = $Result.Lines -join "`n"
    if ($Result.Code -ne $Code) { $problems += "exit code $($Result.Code), expected $Code" }
    if ($printed -notmatch $Expected) { $problems += "printed [$printed], expected /$Expected/" }
    if ($State) {
        $answer = if (Test-Path $Desktop.Answer) { [IO.File]::ReadAllText($Desktop.Answer) -replace "`r" } else { '(no answer)' }
        if ($answer -notmatch $State) { $problems += "answered [$answer], expected /$State/" }
    }
    # (It counts only when it was started in its own folder. In the folder of n8n, that folder could not be deleted afterwards.)
    $file = Join-Path $Desktop.Place 'started'
    $times = if (Test-Path $file) { (Get-Item $file).Length } else { 0 }
    if ($times -ne $Started) { $problems += "Docker Desktop was started $times times in its folder, expected $Started" }
    if ($problems.Count -eq 0) { Write-Host "  ok    $Name" }
    else { Write-Host "  FAIL  $Name`n        $($problems -join "`n        ")"; $script:problems += $Name }
    Get-Process | Where-Object { "$($_.Path)".StartsWith($Desktop.Place) } | Stop-Process -Force -ErrorAction SilentlyContinue
}
$seconds = 'Elapsed time: \d+ seconds?'
$hint = 'If Docker Desktop displays a message, respond to it in the Docker Desktop window\.'
$accept = 'Accept the license agreement in the Docker Desktop window to continue\.'

$d = New-Desktop 'there' '0;0'
Set-Content $d.Ready ''
Check-Start 'Docker is running: nothing is started or printed' (Start-Docker $d) 0 '^$' $d '' 0

$d = New-Desktop 'first' '3;0'
Check-Start 'the first start: Docker Desktop asks to accept its license agreement' (Start-Docker $d) 0 "^\n  Starting Docker Desktop\.\.\.\n  $accept\n(  $seconds\n)+  Docker Desktop is running\.$" $d '' 1

Set-Content (Join-Path $settings 'settings-store.json') '{}'
$d = New-Desktop 'usual' '3;0'
Check-Start 'Docker Desktop is started, and Docker becomes ready' (Start-Docker $d) 0 "^\n  Starting Docker Desktop\.\.\.\n  $hint\n(  $seconds\n)+  Docker Desktop is running\.$" $d '' 1

$d = New-Desktop 'setup' '3;0'
Check-Start 'the same for the installer: an answer, and nothing is printed' (Get-DockerStart $d) 0 '^$' $d '^\[start\]\nstate=ready\nreason=\n$' 1

# In the window of Start n8n, the elapsed time is one line that changes. (PowerShell itself would take every change for a new line.)
$d = New-Desktop 'line' '5;0'
$raw = Use-Fakes $d.Fakes {
    $quoted = $flags + @('-File', (Join-Path $scripts 'docker-start.ps1')) + (Get-Arguments $d) | ForEach-Object { '"' + $_ + '"' }
    $info = New-Object System.Diagnostics.ProcessStartInfo $shell, ($quoted -join ' ')
    $info.UseShellExecute = $false
    $info.RedirectStandardOutput = $true
    $p = [System.Diagnostics.Process]::Start($info)
    $printed = $p.StandardOutput.ReadToEnd()
    $p.WaitForExit()
    [pscustomobject]@{ Lines = @($printed); Code = $p.ExitCode }
}
Check-Start 'the elapsed time stays in one line' $raw 0 "\n  $seconds(\r  $seconds)+\r?\n  Docker Desktop is running\.\r?\n$" $d '' 1

$d = New-Desktop 'closed' '0;3'
Check-Start 'Docker Desktop is closed before Docker is ready' (Start-Docker $d) 1 "\n(  $seconds\n)+  Docker Desktop was closed before it was ready\. Run Start n8n again\.$" $d '' 1
$d = New-Desktop 'closed-setup' '0;3'
Check-Start 'the same for the installer: closed' (Get-DockerStart $d) 1 '^$' $d '^\[start\]\nstate=closed\nreason=\n$' 1

$d = New-Desktop 'running' '4;0'
Open-Desktop $d | Out-Null
Check-Start 'Docker Desktop is starting already: it is not started again' (Get-DockerStart $d) 0 '^$' $d 'state=ready' 1

$d = New-Desktop 'tools' '3;0'
$tool = Join-Path $d.Place 'resources/bin/tool.exe'
Copy-Item $(if ($onWindows) { $fake } else { '/bin/sleep' }) $tool
Use-Fakes @{ FAKE_SLEEP = '60' } { Start-Process -FilePath $tool -ArgumentList '60' }
Check-Start 'a command-line tool of Docker is not Docker Desktop' (Get-DockerStart $d) 0 '^$' $d 'state=ready' 1

$d = New-Desktop 'gone' '0;0'
Remove-Item $d.Program
Check-Start 'Docker Desktop is not installed' (Start-Docker $d) 1 '^\n  Docker Desktop was not found\. Error: Cannot connect to the Docker daemon\. Is the docker daemon running\?$' $d '' 0
Check-Start 'the same for the installer: missing' (Get-DockerStart $d) 1 '^$' $d '^\[start\]\nstate=missing\nreason=Cannot connect to the Docker daemon\. Is the docker daemon running\?\n$' 0
$d = New-Desktop 'no-docker' '0;0'
$none = Invoke-Helper 'docker-start.ps1' @('-DockerPath', (Join-Path $work 'none.exe'), '-Folder', $d.Place, '-Answer', $d.Answer) $d.Fakes
Check-Start 'docker.exe is missing' $none 1 '^$' $d '^\[start\]\nstate=missing\nreason=\S.*\n$' 0

$d = New-Desktop 'broken' '0;0'
Set-Content $d.Program 'text'
Check-Start 'Docker Desktop cannot be started' (Start-Docker $d) 1 '^\n  Starting Docker Desktop\.\.\.\n  Docker Desktop could not be started\. Error: \S.*$' $d '' 0
Check-Start 'the same for the installer: failed' (Get-DockerStart $d) 1 '^$' $d '^\[start\]\nstate=failed\nreason=\S.*\n$' 0

# While it starts, Docker Desktop answers without a message. That is not an error to display. Other errors are displayed once.
$d = New-Desktop 'busy' '5;0'
$busy = @{ FAKE_BUSY = 'request returned 500 Internal Server Error for API route and version http://x/v1.51/version, check if the server supports the requested API version' }
Check-Start 'an answer without a message while Docker Desktop starts' (Start-Docker $d @() $busy) 0 "^\n  Starting Docker Desktop\.\.\.\n  $hint\n(  $seconds\n)+  Docker Desktop is running\.$" $d '' 1
$paused = @{ FAKE_BUSY = "Error response from daemon: Docker Desktop is manually paused. Unpause it through the Whale menu or Dashboard.`n" }
$error1 = 'Error: Docker Desktop is manually paused\. Unpause it through the Whale menu or Dashboard\.'
$d = New-Desktop 'paused' '5;0'
Check-Start 'an error of Docker while Docker Desktop starts is displayed once' (Start-Docker $d @() $paused) 0 "^\n  Starting Docker Desktop\.\.\.\n  $hint\n  $error1\n(  $seconds\n)+  Docker Desktop is running\.$" $d '' 1
$d = New-Desktop 'paused-setup' '5;0'
Check-Start 'the same for the installer: an error of Docker' (Get-DockerStart $d @() $paused) 0 "^$error1$" $d 'state=ready' 1

# Docker does not respond. The button of the installer restarts Docker Desktop.
function Check-Restart([string]$Name, [string]$Engine, [bool]$ByCommand) {
    $d = New-Desktop "restart-$($Engine.Split(' ')[0])" '0;0'
    $old = @(Open-Desktop $d)[0]
    Set-Times $d '2;0'
    $r = Get-DockerStart $d @('-Restart', '-TimeoutSec', '3') @{ FAKE_ENGINE = $Engine }
    $calls = "$(Get-Content "$($d.Ready).calls")"
    if ($calls -ne 'desktop restart --detach') { $r.Lines += "docker was called with [$calls]" }
    if ($old.HasExited -eq $ByCommand) { $r.Lines += "the program that did not respond has ended: $($old.HasExited)" }
    Check-Start $Name $r 0 '^$' $d 'state=ready' $(if ($ByCommand) { 1 } else { 2 })
}
Check-Restart 'Docker Desktop is restarted with its own command' 'ok' $true
Check-Restart 'an older Docker Desktop does not know the command: its programs are ended and it is started again' 'unknown' $false
Check-Restart 'the command fails' 'Docker Desktop does not respond' $false
Check-Restart 'the command does not end' 'never' $false

# Docker Desktop uses Windows containers, and the installer switches it.
function Check-Switch([string]$Name, [string]$Engine, [int]$Code, [string]$State) {
    $d = New-Desktop "switch-$($Engine.Split(' ')[0])" '0;0'
    $d.Fakes.FAKE_OUT = '27.3.1|windows'
    Set-Content $d.Ready ''
    Open-Desktop $d | Out-Null
    $r = Get-DockerStart $d @('-Linux') @{ FAKE_ENGINE = $Engine }
    $calls = "$(Get-Content "$($d.Ready).calls")"
    if ($calls -ne 'desktop engine use linux') { $r.Lines += "docker was called with [$calls]" }
    Check-Start $Name $r $Code '^$' $d $State 1
}
Check-Switch 'Docker Desktop is switched to Linux containers' 'ok' 0 'state=ready'
Check-Switch 'an older Docker Desktop has no command to switch' 'unknown' 1 '^\[start\]\nstate=unknown\nreason=docker: unknown command: docker desktop'
Check-Switch 'it only prints how the command is used' 'help' 1 'state=unknown'
Check-Switch 'Docker Desktop cannot be switched' 'engine is not available' 1 '^\[start\]\nstate=failed\nreason=engine is not available\n$'
# After an update, it is not running. It is started first, and the command comes when Docker answers.
$d = New-Desktop 'switch-stopped' '3;0'
$d.Fakes.FAKE_OUT = '27.3.1|windows'
$r = Get-DockerStart $d @('-Linux') @{ FAKE_ENGINE = 'ok' }
$calls = "$(Get-Content "$($d.Ready).calls")"
if ($calls -ne 'desktop engine use linux') { $r.Lines += "docker was called with [$calls]" }
Check-Start 'it is not running: it is started, and then switched' $r 0 '^$' $d 'state=ready' 1

# Who has a port that Docker Desktop or WSL2 passes on. The answer is a file, because Setup does not wait for it.
Write-Host '=== port-user.ps1'
function Get-PortUser([string]$of, [hashtable]$fakes, [string]$program = $fake, [int]$seconds = 10) {
    $answer = Join-Path $work 'port-user.ini'
    Remove-Item -LiteralPath $answer -ErrorAction SilentlyContinue
    $r = Invoke-Helper 'port-user.ps1' @('-Port', '5678', '-Of', $of, '-Answer', $answer, '-DockerPath', $program, '-WslPath', $program, '-TimeoutSec', $seconds) $fakes
    $r.Lines += @(Get-Content -LiteralPath $answer)
    return $r
}
$isPort = '^\[port\]\nnames={0}\nproblem={1}$'
Check 'the container' (Get-PortUser 'docker' @{ FAKE_OUT = "web`n" }) ($isPort -f 'web', '')
Check 'a container that others have linked to under another name' (Get-PortUser 'docker' @{ FAKE_OUT = "shop/web,web`n" }) ($isPort -f 'web', '')
Check 'two containers, each on an address of its own' (Get-PortUser 'docker' @{ FAKE_OUT = "web`nshop-1`n" }) ($isPort -f 'web;shop-1', '')
Check 'no container has it' (Get-PortUser 'docker' @{}) ($isPort -f '', 'No container uses port 5678\.')
Check 'Docker gives an error' (Get-PortUser 'docker' @{ FAKE_CODE = '1'; FAKE_ERR = 'Error response from daemon: something went wrong' }) ($isPort -f '', 'something went wrong')
Check 'Docker fails without a word' (Get-PortUser 'docker' @{ FAKE_CODE = '3' }) ($isPort -f '', 'docker ps failed with exit code 3\.')
Check 'Docker does not answer' (Get-PortUser 'docker' @{ FAKE_SLEEP = '40' } $fake 3) ($isPort -f '', 'No response within 3 seconds\.')
Check 'docker.exe cannot be started' (Get-PortUser 'docker' @{} $notAProgram) ($isPort -f '', 'docker\.exe could not be started: [^\n]+')
$running = @{ FAKE_OUT = "Ubuntu`r`ndocker-desktop`r`nDebian`r`n" }
Check 'the Linux distribution' (Get-PortUser 'wsl' ($running + @{ FAKE_HAS = ';Debian;' })) ($isPort -f 'Debian', '')
Check 'the one of Docker Desktop is not asked' (Get-PortUser 'wsl' ($running + @{ FAKE_HAS = ';docker-desktop;' })) ($isPort -f '', 'No Linux distribution uses port 5678\.')
Check 'no distribution is running' (Get-PortUser 'wsl' @{ FAKE_CODE = '1'; FAKE_OUT = "There are no running distributions.`r`n" }) ($isPort -f '', 'There are no running distributions\.')
Check 'WSL does not answer' (Get-PortUser 'wsl' @{ FAKE_SLEEP = '40' } $fake 3) ($isPort -f '', 'No response within 3 seconds\.')
Check 'wsl.exe cannot be started' (Get-PortUser 'wsl' @{} $notAProgram) ($isPort -f '', 'wsl\.exe could not be started: [^\n]+')

# What the rules of Windows Firewall mean for the port of n8n. Windows itself is a stand-in here: a file with functions that have the names of its commands and
# give what the test says. Each check runs $says first, and compares what has a value in the answer.
Write-Host '=== firewall.ps1'
$asWindows = @'
$rules = @(); $promptRules = @(); $products = @(); $service = 'Running'; $modifyState = 0; $firewallOff = @(); $allBlocked = @(); $openByDefault = @()
$networks = @{ 7 = 'Private' }; $gateways = @(7)                              # the connected networks by the number of their adapter
$ours = 'Allows access to n8n from the local network. Added by n8n Windows Community Installer.'
$node = 'C:\Users\Me\n8n\node\node.exe'
function Rule([string]$Name, [hashtable]$More = @{}) {
    $rule = [ordered]@{ Name = $Name; Description = 'x'; ApplicationName = $null; serviceName = $null; Protocol = 6; LocalPorts = '5678'; RemotePorts = '*'; LocalAddresses = '*'
        RemoteAddresses = '*'; Direction = 1; Interfaces = $null; InterfaceTypes = 'All'; Enabled = $true; Profiles = 0x7FFFFFFF; Action = 1; LocalAppPackageId = $null; LocalUserOwner = $null
        LocalUserAuthorizedList = $null; RemoteUserAuthorizedList = $null; RemoteMachineAuthorizedList = $null; SecureFlags = 0 }
    foreach ($key in $More.Keys) { if (-not $rule.Contains($key)) { throw "A rule has no $key." }; $rule[$key] = $More[$key] }
    return [pscustomobject]$rule
}
# What the prompt of Windows leaves when it is canceled: two rules that block, whose real names say what they are
function Prompted([string]$Path, [string]$Number, [string]$Action = 'Block') {
    foreach ($protocol in 'TCP', 'UDP') { [pscustomobject]@{ Name = "$protocol Query User{$Number}$Path"; DisplayName = 'Node.js JavaScript Runtime'; Direction = 'Inbound'; Action = $Action; Enabled = 'True' } }
}
function Blocks([string]$Name = 'Node.js JavaScript Runtime', [hashtable]$More = @{ ApplicationName = $node; LocalPorts = '*' }) { Rule $Name ($More + @{ Action = 0 }) }
function New-Object([string]$TypeName, [object[]]$ArgumentList, [string]$ComObject) {
    if ($ComObject -eq 'HNetCfg.FwProducts') { return $products }
    if ($ComObject -ne 'HNetCfg.FwPolicy2') { throw "wrong object: $TypeName $ComObject" }
    $policy = [pscustomobject]@{ Rules = $rules; LocalPolicyModifyState = $modifyState }
    $policy | Add-Member ScriptMethod FirewallEnabled { param($profile) $firewallOff -notcontains $profile }
    $policy | Add-Member ScriptMethod BlockAllInboundTraffic { param($profile) $allBlocked -contains $profile }
    $policy | Add-Member ScriptMethod DefaultInboundAction { param($profile) [int]($openByDefault -contains $profile) }
    return $policy
}
function Get-Service { [CmdletBinding()] param([string]$Name) if ($Name -ne 'mpssvc') { throw "wrong service: $Name" }; [pscustomobject]@{ Status = $service } }
function Get-NetConnectionProfile { [CmdletBinding()] param() foreach ($number in $networks.Keys | Sort-Object) { [pscustomobject]@{ InterfaceIndex = $number; NetworkCategory = $networks[$number] } } }
function Get-NetRoute {
    [CmdletBinding()] param([string]$DestinationPrefix)
    if ($DestinationPrefix -notin '0.0.0.0/0', '::/0') { throw "wrong route: $DestinationPrefix" }
    if ($DestinationPrefix -eq '::/0' -or -not $gateways) { Write-Error "No MSFT_NetRoute objects found with property 'DestinationPrefix' equal to '$DestinationPrefix'." -Category ObjectNotFound }
    foreach ($number in $gateways) { [pscustomobject]@{ InterfaceIndex = $number } }
}
function Get-NetFirewallRule { [CmdletBinding()] param([string]$Name) if ($Name -ne '*Query User*') { throw "wrong name: $Name" }; $promptRules }
'@
function Check-Firewall([string]$name, [string]$says, [string]$expected, [string]$program = 'C:\Users\Me\n8n\node\node.exe') {
    $answer = Join-Path $work 'firewall.ini'
    $standIns = Join-Path $work 'as-windows.ps1'
    Remove-Item -LiteralPath $answer -ErrorAction SilentlyContinue
    Set-Content -LiteralPath $standIns -Value ($asWindows + "`r`n" + $says) -Encoding UTF8
    $r = Invoke-Helper 'firewall.ps1' @('-Port', '5678', '-Program', $program, '-Answer', $answer, '-StandIns', $standIns) @{}
    $lines = @(Get-Content -LiteralPath $answer -ErrorAction SilentlyContinue)
    $r.Lines = @($r.Lines) + ($lines[0] + ' ' + (($lines | Select-Object -Skip 1 | Where-Object { $_ -notmatch '=$' }) -join ', '))
    Check $name $r ('^' + [regex]::Escape("[firewall] $expected") + '$')
}
Check-Firewall 'no rule for the port' '$rules = @(Rule ''File and Printer Sharing'' @{ LocalPorts = ''445'' })' 'state=closed, networks=private'
Check-Firewall 'a rule for the port' '$rules = @(Rule ''My n8n'')' 'state=allowed, rule=My n8n, networks=private'
Check-Firewall 'a rule for a list with a range of ports' '$rules = @(Rule ''Tools'' @{ LocalPorts = ''80,5000-6000'' })' 'state=allowed, rule=Tools, networks=private'
Check-Firewall 'rules for ports that only look like it' '$rules = @(''56780'', ''5000-5677'', ''5679-6000'', ''RPC,IPHTTPS'' | ForEach-Object { Rule $_ @{ LocalPorts = $_ } })' 'state=closed, networks=private'
Check-Firewall 'a rule for all ports and all protocols' '$rules = @(Rule ''Everything'' @{ Protocol = 256; LocalPorts = $null; RemotePorts = $null })' 'state=allowed, rule=Everything, networks=private'
Check-Firewall 'a rule for UDP' '$rules = @(Rule ''UDP'' @{ Protocol = 17 })' 'state=closed, networks=private'
Check-Firewall 'a rule for the program, written in another way' '$env:Mine = ''c:\users\ME\n8n''; $rules = @(Rule ''Node.js'' @{ ApplicationName = ''%Mine%\Node\node.EXE''; LocalPorts = ''*'' })' 'state=allowed, rule=Node.js, networks=private'
Check-Firewall 'a rule for another program' '$rules = @(Rule ''Node.js'' @{ ApplicationName = ''C:\Program Files\nodejs\node.exe''; LocalPorts = ''*'' })' 'state=closed, networks=private'
Check-Firewall 'n8n has no program in Windows' '$rules = @(Rule ''Node.js'' @{ ApplicationName = $node })' 'state=closed, networks=private' ''
Check-Firewall 'rules that are turned off, or are for outgoing connections' '$rules = @((Rule ''Off'' @{ Enabled = $false }), (Rule ''Out'' @{ Direction = 2 }))' 'state=closed, networks=private'
# A rule that is only for some connections does not make n8n accessible to the local network.
foreach ($only in 'RemoteAddresses = ''192.168.1.10/255.255.255.255''', 'LocalAddresses = ''192.168.1.5/255.255.255.255''', 'RemotePorts = ''80''', 'serviceName = ''iphlpsvc''', 'LocalAppPackageId = ''S-1-15-2-1''',
    'LocalUserAuthorizedList = ''O:LSD:(A;;CC;;;S-1-5-84-0-0-0-0-0)''', 'LocalUserOwner = ''S-1-5-21-1''', 'RemoteUserAuthorizedList = ''O:LSD:''', 'RemoteMachineAuthorizedList = ''O:LSD:''', 'SecureFlags = 1',
    'InterfaceTypes = ''Wireless''', 'Interfaces = @(''Wi-Fi'')') {
    Check-Firewall "a rule with $only" "`$rules = @(Rule 'Only' @{ $only })" 'state=closed, networks=private'
}
Check-Firewall 'a rule for the local network' '$rules = @(Rule ''Local'' @{ RemoteAddresses = ''10.0.0.5/255.255.255.255,LocalSubnet'' })' 'state=allowed, rule=Local, networks=private'
# The networks. One without a gateway leads nowhere: it belongs to a program for virtual machines, and Windows takes it for a public one.
Check-Firewall 'a rule for another kind of network' '$rules = @(Rule ''Domain'' @{ Profiles = 1 })' 'state=closed, networks=private'
Check-Firewall 'a rule for private networks in a public one' '$networks = @{ 7 = ''Public'' }; $rules = @(Rule ''Private'' @{ Profiles = 2 })' 'state=closed, networks=public'
Check-Firewall 'a network of a company' '$networks = @{ 7 = ''DomainAuthenticated'' }; $rules = @(Rule ''Domain'' @{ Profiles = 1 })' 'state=allowed, rule=Domain, networks=domain'
Check-Firewall 'two networks, and a rule for one of them' '$networks = @{ 7 = ''Private''; 9 = ''Public'' }; $gateways = 7, 9; $rules = @(Rule ''Private'' @{ Profiles = 2 })' 'state=closed, networks=private;public'
Check-Firewall 'two networks, and a rule for each of them' '$networks = @{ 7 = ''Private''; 9 = ''Public'' }; $gateways = 7, 9, 9; $rules = @((Rule ''Private'' @{ Profiles = 2 }), (Rule ''Public'' @{ Profiles = 4 }))' `
    'state=allowed, rule=Private, networks=private;public'
Check-Firewall 'a network of virtual machines beside the real one' '$networks = @{ 7 = ''Private''; 9 = ''Public'' }; $rules = @(Rule ''Private'' @{ Profiles = 2 })' 'state=allowed, rule=Private, networks=private'
Check-Firewall 'networks without a gateway' '$networks = @{ 9 = ''Public'' }; $gateways = @(); $rules = @(Rule ''Private'' @{ Profiles = 2 })' 'state=closed, networks=public'
Check-Firewall 'no network' '$networks = @{}; $gateways = @(); $rules = @(Rule ''Private'' @{ Profiles = 2 })' 'state=allowed, rule=Private'
# What blocks it. The rules of a canceled prompt have a number, and Setup removes only those.
$canceled = '{1B5D3C2A-0F4E-4D6B-9A7C-8E1F2A3B4C5D}'
Check-Firewall 'the prompt of Windows was canceled' ('$rules = @(Blocks); $promptRules = Prompted $node ''' + $canceled.Trim('{}') + "'") "state=blocked, rule=Node.js JavaScript Runtime, ids=$canceled, networks=private"
Check-Firewall 'it blocks although another rule allows the port' ('$rules = @((Rule ''My n8n''), (Blocks)); $promptRules = Prompted $node ''' + $canceled.Trim('{}') + "'") "state=blocked, rule=Node.js JavaScript Runtime, open=1, ids=$canceled, networks=private"
Check-Firewall 'the prompt was canceled twice, and once for another program' ('$rules = @((Blocks), (Blocks)); $promptRules = @(Prompted $node ''' + $canceled.Trim('{}') + "') + @(Prompted `$node.ToUpper() '" + $canceled.Trim('{}').Replace('1B5D', '2C6E') +
    "') + @(Prompted 'C:\Other\node.exe' '" + $canceled.Trim('{}').Replace('1B5D', '3D7F') + "')") "state=blocked, rule=Node.js JavaScript Runtime, ids=$canceled;$($canceled.Replace('1B5D', '2C6E')), networks=private"
Check-Firewall 'the prompt was answered with Allow' ('$rules = @(Rule ''Node.js JavaScript Runtime'' @{ ApplicationName = $node; LocalPorts = ''*'' }); $promptRules = Prompted $node ''' + $canceled.Trim('{}') + "' 'Allow'") `
    'state=allowed, rule=Node.js JavaScript Runtime, networks=private'
Check-Firewall 'a number that is not one' '$rules = @(Blocks); $promptRules = Prompted $node ''1; calc''' 'state=blocked, rule=Node.js JavaScript Runtime, other=Node.js JavaScript Runtime, networks=private'
Check-Firewall 'a rule that somebody made blocks the port' '$rules = @((Rule ''My n8n''), (Blocks ''No n8n'' @{}))' 'state=blocked, rule=No n8n, open=1, other=No n8n, networks=private'
Check-Firewall 'both block it' ('$rules = @((Blocks), (Blocks ''No n8n'' @{})); $promptRules = Prompted $node ''' + $canceled.Trim('{}') + "'") "state=blocked, rule=Node.js JavaScript Runtime, ids=$canceled, other=No n8n, networks=private"
Check-Firewall 'a rule blocks it only in public networks' '$rules = @((Rule ''My n8n''), (Blocks ''Public'' @{ Profiles = 4 }))' 'state=allowed, rule=My n8n, networks=private'
Check-Firewall 'a rule blocks one computer' '$rules = @((Rule ''My n8n''), (Blocks ''One'' @{ RemoteAddresses = ''192.168.1.10/255.255.255.255'' }))' 'state=allowed, rule=My n8n, networks=private'
Check-Firewall 'the rules of the prompt cannot be read' '$rules = @(Blocks); function Get-NetFirewallRule { [CmdletBinding()] param($Name) throw ''Access is denied.'' }' `
    'state=blocked, rule=Node.js JavaScript Runtime, other=Node.js JavaScript Runtime, networks=private, problem=Access is denied.'
# When the firewall does not decide, or decides something else
Check-Firewall 'Windows Firewall is turned off' '$firewallOff = @(2)' 'state=off, networks=private'
Check-Firewall 'it is turned off in one of two networks' '$networks = @{ 7 = ''Private''; 9 = ''Public'' }; $gateways = 7, 9; $firewallOff = @(2)' 'state=closed, networks=private;public'
Check-Firewall 'its service does not run' '$service = ''Stopped''; $rules = $null' 'state=off, networks=private, problem=The Windows service "Windows Defender Firewall" is not running.'
Check-Firewall 'another firewall has taken its place' '$products = @([pscustomobject]@{ DisplayName = ''Contoso Security''; RuleCategories = @(0, 2) })' 'state=off, networks=private, product=Contoso Security'
Check-Firewall 'another product has only taken a part of it' '$products = @([pscustomobject]@{ DisplayName = ''Contoso VPN''; RuleCategories = @(3) })' 'state=closed, networks=private'
Check-Firewall 'it lets everything in that no rule blocks' '$openByDefault = @(2)' 'state=allowed, networks=private'
Check-Firewall 'it blocks all incoming connections' '$allBlocked = @(2); $rules = @(Rule ''My n8n'')' 'state=allowed, rule=My n8n, all_blocked=1, networks=private'
Check-Firewall 'Group Policy decides' '$modifyState = 1' 'state=closed, policy=1, networks=private'
Check-Firewall 'Group Policy has turned it off' '$modifyState = 1; $firewallOff = @(2)' 'state=off, networks=private'
Check-Firewall 'the service is not there' 'function Get-Service { [CmdletBinding()] param($Name) Write-Error ''Cannot find any service.'' -Category ObjectNotFound }' `
    'state=off, networks=private, problem=The Windows service "Windows Defender Firewall" is not running.'
Check-Firewall 'the routes cannot be read' 'function Get-NetRoute { [CmdletBinding()] param($DestinationPrefix) Write-Error ''Access denied'' -Category PermissionDenied }' 'problem=Access denied'
Check-Firewall 'only the other products cannot be read' 'function New-Policy { New-Object -ComObject HNetCfg.FwPolicy2 }; $made = New-Policy; function New-Object { param($TypeName, $ComObject) if ($ComObject -match ''Products'') { throw ''Class not registered'' }; $made }' `
    'state=closed, networks=private, problem=Class not registered'
# The rules of this installer, also those that somebody has turned off
Check-Firewall 'a rule of this installer' '$rules = @((Rule ''n8n (port 5678)'' @{ Profiles = 1; Description = $ours }), (Rule ''n8n (port 5678)'' @{ Profiles = 2; Description = $ours; RemoteAddresses = ''LocalSubnet'' }))' `
    'state=allowed, rule=n8n (port 5678), ours=n8n (port 5678), networks=private'
Check-Firewall 'rules of this installer for other ports' '$rules = @((Rule ''n8n (port 5680)'' @{ LocalPorts = ''5680''; Profiles = 1; Description = $ours }), (Rule ''n8n (port 5690)'' @{ LocalPorts = ''5690''; Profiles = 1; Description = $ours }))' `
    'state=closed, ours=n8n (port 5680);n8n (port 5690), networks=private'
Check-Firewall 'a rule of this installer that is for public networks too' '$rules = @((Rule ''n8n (port 5678)'' @{ Profiles = 1; Description = $ours }), (Rule ''n8n (port 5678)'' @{ Profiles = 6; Description = $ours }))' `
    'state=allowed, rule=n8n (port 5678), ours=n8n (port 5678)|public, networks=private'
Check-Firewall 'somebody has turned off a part of it' '$rules = @((Rule ''n8n (port 5678)'' @{ Profiles = 1; Description = $ours }), (Rule ''n8n (port 5678)'' @{ Profiles = 6; Enabled = $false; Description = $ours }))' `
    'state=closed, ours=n8n (port 5678)|public|off, networks=private'
Check-Firewall 'somebody has changed it, so it is not one of this installer any more' '$rules = @((Rule ''n8n (port 5678)'' @{ LocalPorts = ''5678,8080''; Description = $ours }), (Rule ''n8n (port 5680)'' @{ LocalPorts = ''5680''; Protocol = 17; Description = $ours }))' `
    'state=allowed, rule=n8n (port 5678), networks=private'
Check-Firewall 'a rule of somebody with such a name' '$rules = @(Rule ''n8n (port 5678)'')' 'state=allowed, rule=n8n (port 5678), networks=private'
Check-Firewall 'the rules cannot be read' 'function New-Object { throw ''Class not registered'' }' 'problem=Class not registered'
Check-Firewall 'the networks cannot be read' 'function Get-NetConnectionProfile { [CmdletBinding()] param() throw ''Invalid class'' }' 'problem=Invalid class'

# Before n8n is replaced or removed, Setup has PowerShell list the programs that n8n can be or run in. The question itself is a
# text in stop.iss. $Before is run first: a stand-in for the command that asks Windows.
Write-Host '=== the question in stop.iss: which programs run'
$source = [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $PSScriptRoot) 'code/stop.iss'))
$pascal = [regex]::Match($source, "(?s)AskWhatRuns =(.*?');").Groups[1].Value
$question = -join ([regex]::Matches($pascal, "'((?:[^']|'')*)'") | ForEach-Object { $_.Groups[1].Value -replace "''", "'" })
function Ask([string]$Before) {
    $said = Join-Path $work 'said.txt'
    $out = Join-Path $work 'out.txt'
    $ErrorActionPreference = 'Continue'
    & $shell -NoProfile -NonInteractive -Command ($Before + $question) 2> $said > $out
    return [pscustomobject]@{ Code = $LASTEXITCODE; Lines = @(Get-Content $out); Said = ((Get-Content $said) -join ' ') }
}
$name = 'J' + [char]0xF8 + 'rgen'
$stand = 'function Get-CimInstance { [CmdletBinding()] param($ClassName) if ($ClassName -ne ''Win32_Process'') { throw ''wrong class'' }; ' +
    "@(@(100, 90, 'node.exe', 'C:\Users\$name\n8n\node\node.exe n8n start'), @(90, 80, 'cmd.exe', `$null), @(95, 90, 'powershell.exe', 'powershell -File x.ps1'), @(7, 1, 'notepad.exe', 'notepad')) | " +
    'ForEach-Object { [pscustomobject]@{ ProcessId = $_[0]; ParentProcessId = $_[1]; Name = $_[2]; CommandLine = $_[3] } } }; '
Check 'the programs, one per line' (Ask $stand) "^100\|90\|node\.exe\|C:\\Users\\$name\\n8n\\node\\node\.exe n8n start\n90\|80\|cmd\.exe\|\n95\|90\|powershell\.exe\|powershell -File x\.ps1$"
$r = Ask 'function Get-CimInstance { [CmdletBinding()] param($ClassName) throw ''Access denied'' }; '
if ($r.Code -eq 1 -and $r.Said -eq 'Access denied' -and $r.Lines.Count -eq 0) { Write-Host '  ok    Windows does not answer' }
else { Write-Host "  FAIL  Windows does not answer: exit code $($r.Code), printed [$($r.Lines)], said [$($r.Said)]"; $script:problems += 'Windows does not answer' }
if ($onWindows) { Check 'this test itself is in the real list' (Ask '') "(?m)^$PID\|\d+\|powershell\.exe\|.*Test-Helpers\.ps1" }

# Setup is a 32-bit program. A script that Windows opens for it (shellexec) runs in the 32-bit command prompt, which cannot find wsl.exe.
Write-Host '=== the last page of Setup: "Start n8n"'
$source = [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $PSScriptRoot) 'n8n-installer.iss'))
$line = [regex]::Match($source, '(?m)^Filename: "\{app\}\\start-n8n\.cmd";[^\r\n]*').Value
if ($line -match ' Flags: [^;]*\bpostinstall\b' -and $line -notmatch '\bshellexec\b') { Write-Host '  ok    Setup starts the 64-bit command prompt itself' }
else { Write-Host "  FAIL  Setup starts the 64-bit command prompt itself: [$line]"; $script:problems += 'the last page of Setup' }

Remove-Item -Path $work -Recurse -Force -ErrorAction SilentlyContinue
Write-Host ''
if ($script:problems.Count -gt 0) {
    Write-Host "::error::$($script:problems.Count) check(s) failed"
    $script:problems | ForEach-Object { Write-Host "  - $_" }
    exit 1
}
Write-Host 'All helper checks passed.'
