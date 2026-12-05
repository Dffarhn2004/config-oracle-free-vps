param([switch]$ConfirmProvisioning)
& (Join-Path $PSScriptRoot '..\start.ps1') -Mode Provision -ConfirmProvisioning:$ConfirmProvisioning
