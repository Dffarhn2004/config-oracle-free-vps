# Mock-response checks only; this script never calls OCI.
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
Import-Module (Join-Path $root 'modules\Common.psm1') -Force
Import-Module (Join-Path $root 'modules\Safety.psm1') -Force
Import-Module (Join-Path $root 'modules\Provisioning.psm1') -Force
$script:Passed=0; $script:Failed=0
function Assert-Test([string]$Name,[scriptblock]$Block) {
    try { if (& $Block) { $script:Passed++; Write-Host "PASS $Name" -ForegroundColor Green } else { $script:Failed++; Write-Host "FAIL $Name" -ForegroundColor Red } }
    catch { $script:Failed++; Write-Host "FAIL $Name : $($_.Exception.Message)" -ForegroundColor Red }
}
function Get-MockOciResponse([string]$Name) { Get-Content (Join-Path $PSScriptRoot "fixtures\oci\$Name.json") -Raw | ConvertFrom-Json }
$ok=Get-MockOciResponse 'success'; $capacity=Get-MockOciResponse 'capacity'; $rate=Get-MockOciResponse 'rate-limit'; $unauth=Get-MockOciResponse 'unauthorized'; $forbidden=Get-MockOciResponse 'forbidden'; $timeout=Get-MockOciResponse 'timeout'
Assert-Test '1. Mock successful provisioning response' { (Classify-OciResponse $ok.status $ok.message) -eq 'SUCCESS' }
Assert-Test '2. Out of Host Capacity classification' { (Classify-OciResponse $capacity.status $capacity.message) -eq 'CAPACITY' }
Assert-Test '3. HTTP 429 rate limit classification' { (Classify-OciResponse $rate.status $rate.message) -eq 'RATE_LIMIT' }
Assert-Test '4. HTTP 401 authentication classification' { (Classify-OciResponse $unauth.status $unauth.message) -eq 'AUTHENTICATION' }
Assert-Test '5. HTTP 403 authorization classification' { (Classify-OciResponse $forbidden.status $forbidden.message) -eq 'AUTHORIZATION' }
Assert-Test '6. Unexpected API timeout classification' { (Classify-OciResponse $timeout.status $timeout.message -TimedOut) -eq 'TIMEOUT' }
$already=[pscustomobject]@{targetInstances=@([pscustomobject]@{id='mock'})}
Assert-Test '7. Existing target instance blocks duplicate launch' { Test-InstanceAlreadyExists $already }
$processFixture=@([pscustomobject]@{CommandLine='powershell.exe -File C:\Users\ACER\Documents\mibebi-retry.ps1'})
Assert-Test '8. Duplicate V1 retry process is detected' { Test-LegacyRetryProcess $processFixture }
$saved=Join-Path $PSScriptRoot 'runtime-state-test.json'
$stateFixture=[pscustomobject]@{status='WAITING';nextAllowedRequestAt='2026-12-06T00:00:00Z';attempts=@([pscustomobject]@{httpCode=429})}
Save-JsonAtomic $stateFixture $saved
$recovered=Get-Content $saved -Raw | ConvertFrom-Json
Assert-Test '9. Persistent state survives JSON recovery' { $recovered.status -eq 'WAITING' -and $recovered.attempts[0].httpCode -eq 429 }
$config=[pscustomobject]@{bootVolumeSizeGB=50}
$unverified=[pscustomobject]@{freeTierStatusVerified=$false;imageEligible=$true;storage=[pscustomobject]@{verified=$true;usedGB=0};a1Usage=[pscustomobject]@{verified=$true;ocpus=0;memoryGB=0};e2Usage=[pscustomobject]@{verified=$true;instances=0}}
$candidate=[pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=2;memoryGB=4}
Assert-Test '10. Unverified Free Tier is rejected' { try { Assert-AlwaysFreeCandidate $candidate $unverified $config; $false } catch { $true } }
$verified=$unverified.PSObject.Copy(); $verified.freeTierStatusVerified=$true
Assert-Test '11. Eligible A1 candidate passes resource quota checks' { try { Assert-AlwaysFreeCandidate $candidate $verified $config; $true } catch { $false } }
Assert-Test '12. Maximum attempt guard trips at limit' { Test-ProvisioningAttemptLimit 5 5 }
$five=@(1..5 | ForEach-Object { [pscustomobject]@{httpCode=500} })
Assert-Test '13. Five capacity failures exhaust primary matrix' { Test-PrimaryCapacityExhausted $five 5 }
$matrix=Get-ProvisionMatrix
Assert-Test '14. Provisioning matrix contains five ordered candidates' { $matrix.Count -eq 5 -and $matrix[0].ocpus -eq 2 -and $matrix[4].shape -eq 'VM.Standard.E2.1.Micro' }
$images=@([pscustomobject]@{shape='VM.Standard.A1.Flex';os='Canonical Ubuntu';version='24.04';sizeGB=4;id='arm-mock'},[pscustomobject]@{shape='VM.Standard.E2.1.Micro';os='Canonical Ubuntu';version='24.04';sizeGB=4;id='amd-mock'})
$d=[pscustomobject]@{images=$images}
Assert-Test '15. ARM64 image selection follows A1 shape' { (Get-CandidateImage $matrix[0] $d ([pscustomobject]@{ubuntuVersion='24.04';bootVolumeSizeGB=50})).id -eq 'arm-mock' }
Assert-Test '16. AMD64 image selection follows E2 Micro shape' { (Get-CandidateImage $matrix[4] $d ([pscustomobject]@{ubuntuVersion='24.04';bootVolumeSizeGB=50})).id -eq 'amd-mock' }
$shapeDiscovery=[pscustomobject]@{shapes=@([pscustomobject]@{name='VM.Standard.A1.Flex';ocpuOptions=[pscustomobject]@{min=1;max=80;increment=1};memoryOptions=[pscustomobject]@{min=1;max=1024;increment=1}})}
Assert-Test '17. Supported flexible shape configuration passes' { Test-ShapeConfiguration ([pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=1;memoryGB=1}) $shapeDiscovery }
Assert-Test '18. Unsupported fractional OCPU configuration is skipped' { !(Test-ShapeConfiguration ([pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=0.5;memoryGB=1}) $shapeDiscovery) }
Assert-Test '19. Retry-After header is converted to a cooldown' { (Get-RetryAfterMinutes 'Retry-After: 7200') -eq 120 }
$actualShape=[pscustomobject]@{shapes=@([pscustomobject]@{name='VM.Standard.A1.Flex';ocpuOptions=[pscustomobject]@{min=1;max=80};memoryOptions=[pscustomobject]@{'min-in-g-bs'=1;'max-in-g-bs'=512;'min-per-ocpu-in-gbs'=1;'max-per-ocpu-in-gbs'=64}})}
Assert-Test '20. Actual OCI A1 memory-per-OCPU fields accept 2 OCPU/4 GB' { Test-ShapeConfiguration ([pscustomobject]@{shape='VM.Standard.A1.Flex';ocpus=2;memoryGB=4}) $actualShape }
Write-Host "Mock OCI tests: $script:Passed passed, $script:Failed failed. No live cloud request was made."
if ($script:Failed -gt 0) { exit 1 }
