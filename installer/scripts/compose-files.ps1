# Functions that write what an n8n was started with into the files of Docker Compose: its settings into .env, and everything
# else into compose.override.yml. The scripts load it after common.ps1, with  . compose-files.ps1 ; by itself it does nothing.

# A value for .env, as Docker Compose reads it again letter for letter.
function Format-EnvValue([string]$Value) {
    if ($Value -cmatch '^[A-Za-z0-9_./:@%+,=\[\]-]*\z') { return $Value }
    if ($Value -notmatch "['\r\n]" -and -not $Value.EndsWith('\')) { return "'$Value'" }
    return '"' + $Value.Replace('\', '\\').Replace('"', '\"').Replace('$', '\$').Replace("`n", '\n').Replace("`r", '\r') + '"'
}

# Writes settings ("NAME=value") into a .env that the installer has filled in, and takes the lines of $Without away. A setting
# takes the place of the line that has its name, or of the example with a # in front of it. The others come at the end, and after them
# the settings in $Later, which are off. $Notes has remarks for the lines above some of them, by their names.
function Set-EnvFile([string]$File, [string[]]$Settings, [string[]]$Without, [string[]]$Later = @(), $Notes = @{}) {
    $text = [IO.File]::ReadAllText($File)
    $end = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $lines = @($text -split $end | Where-Object { $Without -cnotcontains ($_ -split '=')[0] })
    $more = @()
    foreach ($setting in $Settings) {
        $name, $value = $setting -split '=', 2
        $line = "$name=" + (Format-EnvValue $value)
        $at = -1
        foreach ($start in "$name=", "#$name=") {
            for ($i = 0; $at -lt 0 -and $i -lt $lines.Count; $i++) { if ($lines[$i].StartsWith($start, 'Ordinal')) { $at = $i } }
        }
        if ($at -ge 0) { $lines[$at] = $line } else { $more += $line }
    }
    $lines = @($lines | ForEach-Object { if ($Notes[($_ -split '=')[0]]) { $Notes[($_ -split '=')[0]] }; $_ })
    if ($more.Count) { $lines += @('# Settings from the previous installation:') + $more + '' }
    if ($Later.Count) {
        $lines += '# Disabled because the values refer to folders or addresses of this computer. In Docker, this',
            '# computer is host.docker.internal, and "n8n files" is /home/node/.n8n-files. To enable a',
            '# setting, change its value, then remove the # at the start of the line.'
        foreach ($setting in $Later) { $name, $value = $setting -split '=', 2; $lines += "#$name=" + (Format-EnvValue $value) }
        $lines += ''
    }
    if ((Test-CodeInside $Settings) -and $Settings -cnotcontains 'N8N_RUNNERS_MODE=internal') { $lines += $codeInside }
    [IO.File]::WriteAllText($File, ($lines -join $end))
}

# The container for Code nodes does not have the modules that these settings allow, so Code nodes go on running inside n8n.
function Test-CodeInside([string[]]$Settings) {
    return [bool]($Settings -cmatch '^(NODE_FUNCTION_ALLOW_BUILTIN|NODE_FUNCTION_ALLOW_EXTERNAL|N8N_RUNNERS_MAX_OLD_SPACE_SIZE)=.|^N8N_RUNNERS_INSECURE_MODE=true\z|^N8N_RUNNERS_MODE=internal\z')
}
$codeInside = @"
# Code nodes run in the n8n container, because the settings allow modules that the task
# runner container does not include. Python requires the task runner container. To use it,
# delete the next line, run the installer and select "Repair n8n".
N8N_RUNNERS_MODE=internal

"@ -split "`r?`n"

# Writes both files, so that the n8n of Docker Compose has these settings, and what is in $Own besides (as compose.yml has it
# under the name n8n). $Top are the networks and volumes that $Own names. With $AllVolumes, the volumes of $Own count in the place
# of the ones in compose.yml, not next to them. $Runner says whether compose.yml has a container for Code nodes, and
# $Later are settings that come into .env with a # in front. It returns the part [files] of the answer.
function Write-ComposeFiles([string]$EnvFile, [string]$OverrideFile, [string[]]$Settings, $Own, [string]$Restart, $Top = @{}, [bool]$AllVolumes = $false, [bool]$Runner = $true, [string[]]$Later = @()) {
    $names = New-NameTable
    foreach ($setting in $Settings) { $names[($setting -split '=')[0]] = $true }
    # .env has N8N_VERSION already. It has some other names for Docker Compose, which cannot read every name there.
    $kept = @($Settings | Where-Object { $_ -cnotlike 'N8N_VERSION=*' })
    $there = @($kept | Where-Object { $_ -cnotmatch '^(?!COMPOSE_|CONTAINER_NAME=|DATA_VOLUME=|HOST_IP=|HOST_PORT=)[\w.-]+=' })
    $inEnv = @($kept | Where-Object { $there -cnotcontains $_ })
    $without = @()
    $notes = @{}
    # Without these two, n8n goes by the clock of New York and the programs in its container by UTC.
    if (-not $names['GENERIC_TIMEZONE']) {
        $inEnv += 'GENERIC_TIMEZONE=America/New_York'
        $notes['GENERIC_TIMEZONE'] = '# This installation used the n8n default time zone until now. Change it if required.'
    }
    if (-not $names['TZ']) { $without += 'TZ' }
    Set-EnvFile $EnvFile $inEnv $without $Later $notes

    if (Test-CodeInside $Settings) { $Runner = $false }
    $services = [ordered]@{}
    if ($Restart -ne 'unless-stopped') { $Own.restart = $Restart }
    if ($there.Count) { $Own.environment = $there }
    $parts = @($Own.Keys) -join ' '
    if ($Own.Count) { $services.n8n = $Own }
    if ($Restart -ne 'unless-stopped' -and $Runner) { $services.runners = @{ restart = $Restart } }
    if ($services.Count) {
        $lines = @(Format-Yaml @{ services = $services }) + @(Format-Yaml $Top)
        if ($AllVolumes) { $lines = $lines -creplace '^    volumes:$', '    volumes: !override' }
        [IO.File]::WriteAllText($OverrideFile, ($lines -join "`r`n") + "`r`n")
    }
    return Format-Section 'files' @('names', ((@($inEnv | Where-Object { $names[($_ -split '=')[0]] }) + $there | ForEach-Object { ($_ -split '=')[0] }) -join ' '),
        'own', $parts, 'runner', [int]$Runner)
}

# Text in a .yml file. Docker Compose takes a $ for the beginning of a name there, unless it stands twice.
function Format-YamlText([string]$Text) {
    $Text = $Text.Replace('$', '$$')
    if ($Text -match '^[a-z_/][\w./-]*\z' -and $Text -notmatch '^(true|false|yes|no|on|off|y|n|null)\z') { return $Text }
    if ($Text -notmatch '[\x00-\x1f\x7f-\x9f\u2028\u2029]') { return "'" + $Text.Replace("'", "''") + "'" }
    return '"' + [regex]::Replace($Text, '["\\\x00-\x1f\x7f-\x9f\u2028\u2029]', { param($found) '\u{0:x4}' -f [int][char]$found.Value }) + '"'
}

# Tables and lists as the lines of a .yml file.
function Format-Yaml($Value, [string]$Indent = '') {
    if ($Value -is [Management.Automation.PSCustomObject]) {
        $table = [ordered]@{}
        foreach ($p in $Value.PSObject.Properties) { $table[$p.Name] = $p.Value }
        $Value = $table
    }
    if ($Value -is [Collections.IDictionary]) {
        foreach ($name in $Value.Keys) {
            $v = $Value[$name]
            $start = "$Indent$(Format-YamlText $name):"
            if ($v -isnot [Collections.IDictionary] -and $v -isnot [array] -and $v -isnot [Management.Automation.PSCustomObject]) { "$start $(Format-YamlValue $v)"; continue }
            $lines = @(Format-Yaml $v "$Indent  ")
            if ($lines.Count) { $start; $lines } else { "$start {}" }
        }
        return
    }
    foreach ($v in $Value) {
        if ($v -isnot [Collections.IDictionary]) { "$Indent- $(Format-YamlValue $v)"; continue }
        $lines = @(Format-Yaml $v "$Indent  ")
        $lines[0] = "$Indent- " + $lines[0].Substring($Indent.Length + 2)
        $lines
    }
}
function Format-YamlValue($Value) {
    if ($Value -is [string]) { return Format-YamlText $Value }
    return [string]::Format([Globalization.CultureInfo]::InvariantCulture, '{0}', $Value).ToLowerInvariant()
}
