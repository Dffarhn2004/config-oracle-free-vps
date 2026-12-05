param([switch]$ConfirmProvisioning,[switch]$ConfirmFreeTier)
& (Join-Path $PSScriptRoot '..\start.ps1') -Mode Provision -ConfirmProvisioning:$ConfirmProvisioning -ConfirmFreeTier:$ConfirmFreeTier
