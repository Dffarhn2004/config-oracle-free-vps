function Get-OciCliVersion {
    $oldPreference=$ErrorActionPreference; $ErrorActionPreference='Continue'
    try { $text = & oci --version 2>&1 } finally { $ErrorActionPreference=$oldPreference }
    if ($LASTEXITCODE -ne 0) { throw 'OCI CLI is unavailable.' }
    return (($text | Select-Object -First 1) -replace '[^0-9.]','')
}
function Get-ActiveProfileName {
    $null = Get-OciProfileValues
    return 'DEFAULT'
}
function Assert-SshPrivateKeyAcl([string]$Path) {
    if (!(Test-Path -LiteralPath $Path)) { throw 'SSH private key is missing.' }
    $acl=& icacls $Path 2>&1
    if ($LASTEXITCODE -ne 0) { throw 'Could not verify SSH private key ACL.' }
    $allowed=@("$env:USERDOMAIN\$env:USERNAME",'NT AUTHORITY\SYSTEM','BUILTIN\Administrators')
    $principals=@()
    foreach($line in $acl) { if ([string]$line -match '([^\r\n]+?):\((?:F|M|RX|R|W|RD|WD|D|N|IO|I|CI|OI)') { $principals+=($Matches[1].Trim() -replace ('^'+[regex]::Escape($Path)+'\s*','')) } }
    if (!$principals.Count -or @($principals | Where-Object { $_ -notin $allowed }).Count -gt 0 -or @($principals | Where-Object { $_ -eq "$env:USERDOMAIN\$env:USERNAME" }).Count -eq 0) {
        throw 'SSH private key ACL is not restricted to the current user, SYSTEM, and Administrators.'
    }
    return $true
}
Export-ModuleMember -Function *
