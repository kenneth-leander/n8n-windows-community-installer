# Finds out whether WSL2 is installed and whether this PC supports it. Docker Desktop needs WSL2 as well. Prints four lines:
#   wsl|<version>              the version of WSL
#       inbox                  the WSL that is a part of Windows. It has no version number
#       missing                WSL is not installed
#   platform|yes or no         whether the Windows feature "Virtual Machine Platform" is enabled
#   virtualization|yes or no   whether virtualization is enabled in the BIOS/UEFI settings
#   slat|yes or no             whether the processor supports Second Level Address Translation
# Nothing is after the | when Windows does not say it. Then Setup does not say anything about it either.
# -WslPath is for the tests, which point it at a stand-in for wsl.exe.
param([int]$TimeoutSec = 15, [string]$WslPath = '')
$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'common.ps1')

# The state of a Windows feature: https://learn.microsoft.com/windows/win32/cimwin32prov/win32-optionalfeature
function Get-Feature([string]$Name) {
    $state = @(Get-CimInstance -ClassName Win32_OptionalFeature -Filter "Name = '$Name'" -ErrorAction Stop)[0].InstallState
    if ($state -eq 1) { return 'yes' }
    if ($state -eq 2 -or $state -eq 3) { return 'no' }                # disabled, absent
    return ''
}
$linux = ''
$platform = ''
try { $linux = Get-Feature 'Microsoft-Windows-Subsystem-Linux'; $platform = Get-Feature 'VirtualMachinePlatform' } catch { }

# Windows can have a wsl.exe although WSL is not installed. It says so in the language of Windows, with this address.
$notInstalled = 'aka\.ms/wslinstall|Windows Subsystem for Linux is not installed'

function Get-Wsl {
    $wsl = $WslPath
    if (-not $wsl) { $wsl = (Get-Command wsl.exe).Source }
    if (-not $wsl -or -not (Test-Path -LiteralPath $wsl)) { return 'missing' }
    $run = Invoke-Limited $wsl '--version' $TimeoutSec
    if ($run.Problem -or $run.TimedOut) { return '' }
    $lines = @(Read-WslBytes $run.Out) + @(Read-WslBytes $run.Err)
    if ("$lines" -match $notInstalled) { return 'missing' }
    # The first line is the version of WSL. The words before the number are in the language of Windows.
    if ($run.Code -eq 0 -and "$($lines[0])" -match '(\d+\.\d+\.\d+(?:\.\d+)?)\s*$') { return $Matches[1] }
    if ($linux -eq 'no') { return 'missing' }
    return 'inbox'
}

# While a hypervisor is running, for example the one of WSL2, Windows says "no" for both, because the hypervisor uses them. They are
# features of x64 processors, so an ARM64 processor (12) is not asked for them.
$virtualization = ''
$slat = ''
try {
    $processor = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop)[0]
    if ((Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop).HypervisorPresent) { $virtualization = $slat = 'yes' }
    elseif ($processor.Architecture -ne 12) {
        $words = @{ $true = 'yes'; $false = 'no' }
        if ($null -ne $processor.VirtualizationFirmwareEnabled) { $virtualization = $words[$processor.VirtualizationFirmwareEnabled] }
        if ($null -ne $processor.SecondLevelAddressTranslationExtensions) { $slat = $words[$processor.SecondLevelAddressTranslationExtensions] }
    }
}
catch { }

"wsl|$(Get-Wsl)"
"platform|$platform"
"virtualization|$virtualization"
"slat|$slat"
exit 0
