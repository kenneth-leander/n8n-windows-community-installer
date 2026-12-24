# Which settings does this n8n have that runs without Docker? "Move to Docker" gives them to the n8n in Docker. Setup has run its
# settings file, or its start script inside Linux, and this script reads the variables that there were without it (-Before) and with
# it (-After): what "set" prints in Windows, or "env -0" in Linux (-Linux). -DotEnv is the file .env that n8n reads in the folder that
# it starts in. -DataFolder is its .n8n folder, and -TimeZone the time zone of Windows. The answer is an .ini file:
#   [settings]   state = ok or error;  problem = why they could not be read;  ip and port = where a browser reaches this n8n on this
#                computer, no ip when all devices do;  address = the web address that n8n made of its port by itself, when it has to
#                be a setting in Docker;  timezone = the time zone of schedules;  unverified and cookie = its settings for community
#                nodes that n8n has not checked and for the secure cookie;  codenodes = inside when they have to go on running inside
#                n8n, or runner when a container of their own can do it;  sandbox = the sandbox of the n8n Assistant that they name,
#                when it is not the one that Setup can add;  later = the settings that name a folder or an address of this computer,
#                which has another name inside Docker
# With -EnvFile, a .env that the installer has filled in, and -OverrideFile it also writes the settings there (see compose-files.ps1).
# Those in "later" get a # in front. -NoRunner says that compose.yml has no container for Code nodes.
param(
    [string]$Before = '', [string]$After = '', [switch]$Linux, [string]$DotEnv = '', [string]$DataFolder = '', [string]$TimeZone = '',
    [string]$Answer = '', [string]$EnvFile = '', [string]$OverrideFile = '', [switch]$NoRunner
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'docker-tag.ps1')
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'compose-files.ps1')

# Names that begin like this, and these others, are settings of n8n or of its Node.js. They also count when Windows or Linux has them.
$ofN8n = '^(N8N|EXECUTIONS|DB|QUEUE|CREDENTIALS|NODES|NODE_FUNCTION|EXTERNAL|WEBHOOK|WORKFLOWS|GENERIC|DAYTONA|INSTANCE|OTEL)_|' +
    '^((ALL|HTTP|HTTPS|NO)_PROXY|NO_COLOR|NODE_OPTIONS|NODE_EXTRA_CA_CERTS|NODE_TLS_REJECT_UNAUTHORIZED|CODE_ENABLE_STDOUT|ENABLE_OBSERVABILITY|' +
    'ENABLE_A365_OBSERVABILITY_EXPORTER|VUE_APP_URL_BASE_API|https_proxy_license_server|TZ)$'
# These say how the old n8n was set up on this computer. In Docker, compose.yml and .env do that.
$notTaken = 'PATH', 'PWD', 'OLDPWD', 'SHLVL', '_', 'N8N_HOME', 'N8N_USER_FOLDER', 'N8N_PORT', 'N8N_LISTEN_ADDRESS', 'N8N_RUNNERS_BROKER_PORT', 'N8N_ENFORCE_SETTINGS_FILE_PERMISSIONS'
# These name this computer for a browser or for a program on it, or they are no address at all.
$asTheyAre = 'N8N_WEBHOOK_URL', 'WEBHOOK_URL', 'N8N_EDITOR_BASE_URL', 'N8N_HOST', 'VUE_APP_URL_BASE_API', 'NO_PROXY', 'N8N_ENCRYPTION_KEY', 'DB_SQLITE_DATABASE'

# Windows takes A and a for the same in a name, Linux does not.
function New-Table { if ($Linux) { New-NameTable } else { New-Object Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase) } }
function Read-Variables([string]$File) {
    $table = New-Table
    $list = if ($Linux) { [IO.File]::ReadAllText($File) -split "`0" } else { [IO.File]::ReadAllText($File, [Text.Encoding]::Unicode) -split "`r?`n" }
    foreach ($text in $list) {
        $i = $text.IndexOf('=')
        if ($i -gt 0) { $table[$text.Substring(0, $i)] = $text.Substring($i + 1) }
    }
    return $table
}
# The same expression that n8n reads a file .env with (from the package dotenv). The last line with a name counts.
function Read-DotEnv([string]$File) {
    $table = New-Table
    $text = [IO.File]::ReadAllText($File) -replace "`r`n?", "`n"
    $line = '(?m)^\s*(?:export\s+)?([A-Za-z0-9_.-]+)(?:\s*=\s*?|:\s+?)(\s*''(?:\\''|[^''])*''|\s*"(?:\\"|[^"])*"|\s*`(?:\\`|[^`])*`|[^#\r\n]+)?\s*(?:#.*)?$'
    foreach ($m in [regex]::Matches($text, $line)) {
        $value = $m.Groups[2].Value.Trim()
        $quote = $value.StartsWith('"')
        $value = $value -replace '(?ms)^([''"`])(.*)\1$', '$2'
        if ($quote) { $value = $value.Replace('\n', "`n").Replace('\r', "`r") }
        $table[$m.Groups[1].Value] = $value
    }
    return $table
}

# n8n takes blanks and quotes around a value away.
function Get-Plain($Value) { return "$Value" -replace '^[\s"'']+|[\s"'']+\z' }

# Does this value name a folder, a file or an address of this computer?
function Test-OfThisComputer([string]$Value) {
    $start = '(?:^|[\s"''=;,(])'
    if ($Value -match "$start(?:[a-z]:[\\/]|\\\\[^\\\s]+\\|\.\.?[\\/])|file:/") { return $true }
    if ($Linux -and $Value -cmatch '(?:^|[\s"''=:;,(])/(?:bin|boot|dev|etc|home|lib|lib64|media|mnt|opt|proc|root|run|sbin|snap|srv|sys|tmp|usr|var)(?:/|\s|$)') { return $true }
    return $Value -match '(?:^|[^\w.-])(?:localhost|127\.\d+\.\d+\.\d+|\[::1\])(?![\w.-])' -or $Value.Trim() -eq '::1'
}
# A place inside the data folder, or several with a ; between them, as it is called in Docker. Any other value stays as it is.
function Convert-Inside([string]$Value) {
    if (-not $DataFolder) { return $Value }
    $parts = foreach ($part in $Value -split ';') {
        $path = $part.Trim()
        $rest = $path.Substring([Math]::Min($path.Length, $DataFolder.Length))
        $same = if ($Linux) { $path.StartsWith($DataFolder, 'Ordinal') } else { $path.Replace('/', '\').StartsWith($DataFolder, 'OrdinalIgnoreCase') }
        if (-not $same -or $rest -notmatch '^([\\/]|$)') { return $Value }
        '/home/node/.n8n' + $(if ($Linux) { $rest } else { $rest.Replace('\', '/') })
    }
    return $parts -join ';'
}

try {
    $without = Read-Variables $Before
    $with = Read-Variables $After
    $value = New-NameTable
    $all = New-Table
    # The file .env comes last: what n8n has already stays.
    if ($DotEnv -and (Test-Path -LiteralPath $DotEnv)) {
        $more = Read-DotEnv $DotEnv
        foreach ($name in $more.Keys) {
            if ($with.ContainsKey($name)) { continue }
            $all[$name] = $more[$name]
            if ($name -cnotmatch '^COMPOSE_|^(CONTAINER_NAME|DATA_VOLUME|HOST_IP|HOST_PORT|N8N_VERSION|N8N_RUNNERS_AUTH_TOKEN)$') { $value[$name] = $more[$name] }
        }
    }
    foreach ($name in $with.Keys) {
        $all[$name] = $with[$name]
        $known = if ($Linux) { $name -cmatch $ofN8n -or $name -cmatch '^(all|http|https|no)_proxy$' } else { $name -match $ofN8n }
        if (-not $known -and $without.ContainsKey($name) -and $without[$name] -ceq $with[$name]) { continue }
        $itsName = if ($Linux -or -not $known) { $name } elseif ($name -eq 'https_proxy_license_server') { 'https_proxy_license_server' } else { $name.ToUpperInvariant() }
        $value[$itsName] = $with[$name]
    }
    foreach ($name in $notTaken) { if ($Linux) { $value.Remove($name) } else { foreach ($n in @($value.Keys | Where-Object { $_ -eq $name })) { $value.Remove($n) } } }
    # As the installer wrote them, they say nothing.
    if ((Get-Plain $value['N8N_HOST']) -eq 'localhost') { $value.Remove('N8N_HOST') }
    if ((Get-Plain $value['N8N_PROTOCOL']) -eq 'http') { $value.Remove('N8N_PROTOCOL') }
    if ($value['N8N_VERSION_NOTIFICATIONS_INFO_URL'] -match 'github\.com/kenneth-leander/n8n-windows-community-installer') { $value.Remove('N8N_VERSION_NOTIFICATIONS_INFO_URL') }
    # Code nodes went by the clock of this computer.
    if (-not $value['TZ'] -or $value['TZ'].Contains('/etc/')) { $value['TZ'] = $TimeZone }
    if (-not $value['GENERIC_TIMEZONE']) { $value.Remove('GENERIC_TIMEZONE') }

    $names = [string[]]@($value.Keys)
    [Array]::Sort($names, [StringComparer]::Ordinal)
    $settings = @(); $later = @()
    foreach ($name in $names) {
        $text = Convert-Inside $value[$name]
        $moved = $text -cne $value[$name]
        if ($name -ceq 'DB_SQLITE_DATABASE' -and -not $Linux) { $text = $text.Replace('\', '/') }
        if (-not $moved -and $asTheyAre -cnotcontains $name -and (Test-OfThisComputer $text)) { $later += "$name=$text" } else { $settings += "$name=$text" }
    }

    $port = Get-Plain $all['N8N_PORT']
    if (-not $port) { $port = '5678' }
    $ip = Get-Plain $all['N8N_LISTEN_ADDRESS']
    if ($Linux -or $ip -in 'localhost', '::1') { $ip = '127.0.0.1' } elseif ($ip -in '0.0.0.0', '::') { $ip = '' } elseif ($ip.Contains(':')) { $ip = "[$ip]" }
    # In its container n8n always has the port 5678.
    $address = ''
    if ($port -ne '5678' -and -not $value['N8N_WEBHOOK_URL'] -and -not $value['WEBHOOK_URL']) {
        $protocol, $host_, $path = foreach ($name in 'N8N_PROTOCOL', 'N8N_HOST', 'N8N_PATH') { Get-Plain $all[$name] }
        if (-not $protocol) { $protocol = 'http' }
        if (-not $host_) { $host_ = 'localhost' }
        if (-not $path) { $path = '/' }
        $at = if (($protocol -eq 'http' -and $port -eq '80') -or ($protocol -eq 'https' -and $port -eq '443')) { '' } else { ":$port" }
        $address = "${protocol}://$host_$at$path"
    }
    $sandbox = Get-Plain $value['N8N_INSTANCE_AI_SANDBOX_PROVIDER']
    if (-not $sandbox -or $sandbox -eq 'n8n-sandbox') { $sandbox = Get-Plain $value['N8N_SANDBOX_SERVICE_URL'] }
    $lines = Format-Section 'settings' @('state', 'ok', 'problem', '', 'ip', $ip, 'port', $port, 'address', $address,
        'timezone', $(if ($value['GENERIC_TIMEZONE']) { $value['GENERIC_TIMEZONE'] } else { 'America/New_York' }),
        'unverified', $value['N8N_UNVERIFIED_PACKAGES_ENABLED'], 'cookie', (Get-Plain $value['N8N_SECURE_COOKIE']),
        'codenodes', $(if (Test-CodeInside $settings) { 'inside' } else { 'runner' }), 'sandbox', $sandbox, 'later', (@($later | ForEach-Object { ($_ -split '=')[0] }) -join ' '))
    if ($EnvFile) { $lines += Write-ComposeFiles $EnvFile $OverrideFile $settings ([ordered]@{}) 'unless-stopped' @{} $false (-not $NoRunner) $later }
}
catch { $lines = Format-Section 'settings' @('state', 'error', 'problem', (Get-FailureReason $_.Exception)) }
Write-Answer $Answer $lines
exit 0
