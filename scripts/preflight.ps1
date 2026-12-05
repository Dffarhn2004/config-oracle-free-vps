param([switch]$ConfirmFreeTier)
& (Join-Path $PSScriptRoot '..\start.ps1') -Mode Preflight -ConfirmFreeTier:$ConfirmFreeTier
