$ErrorActionPreference='Stop'
$project=(Split-Path $PSScriptRoot -Parent).Replace('\','\\')
$candidates=@(Get-CimInstance Win32_Process | Where-Object { $_.ProcessId -ne $PID -and $_.CommandLine -match [regex]::Escape($project) -and $_.CommandLine -match '(?i)(monitor|provision)\.ps1' })
if ($candidates.Count) { throw 'A worker process was found. Stop it from its owning terminal after reviewing its status; this script never kills unrelated processes.' }
Write-Host 'No project worker process was found. No OCI resources were changed.'
