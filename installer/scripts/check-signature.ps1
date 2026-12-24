# Checks who signed a program that was downloaded, before Setup runs it. Prints one line:
#   valid|<signer>      Windows accepts the signature, and the organization of the signer is this company
#   invalid|<message>   it is not signed by this company, or Windows does not accept the signature
#   check-signature.ps1 -File <file> -Company <first word of the name>
param([string]$File, [string]$Company)
$ErrorActionPreference = 'Stop'

try {
    $signature = Get-AuthenticodeSignature -LiteralPath $File
    $signer = "$($signature.SignerCertificate.Subject)"
    # PowerShell writes its messages for scripts ("You cannot run this script on the current system"), so two have words of their own here.
    if ($signature.Status -eq 'NotSigned') { throw 'The file has no digital signature.' }
    if ($signature.Status -eq 'HashMismatch') { throw 'The file does not match its digital signature.' }
    if ($signature.Status -ne 'Valid') { throw $signature.StatusMessage }
    # CN=Docker Inc, O=Docker Inc, L=Palo Alto, S=California, C=US. The organization (O) is what the certificate authority has checked. A name
    # with a comma is in quotation marks.
    $organization = ''
    if ($signer -match '(?:^|, )O=(?:"((?:[^"]|"")*)"|([^,]*))') { $organization = "$($Matches[1])$($Matches[2])" }
    if ($organization -notmatch "^$([regex]::Escape($Company))\b") {
        if (-not $organization) { $organization = $signer }
        throw "The file is signed by $organization."
    }
    $answer = "valid|$signer"
}
catch { $answer = 'invalid|' + $_.Exception.Message }

($answer -replace '\s+', ' ' -replace '[^\x20-\x7E]', '?').Trim()
exit 0
