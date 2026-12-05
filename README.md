Nama: Muhammad Daffa Raihan
NIM: 25917045

# Mibebi Oracle VPS Automation V2.1

Guarded PowerShell orchestration for Oracle Cloud Always Free in Singapore, with Ubuntu deployment assets for WAHA GOWS. The purpose is one stable free VPS, not maximum specifications.

**Revision status:** V2.1 source changes have been committed remotely without executing tests, preflight, OCI provisioning, deployment or monitoring. Historical reports in this repository describe the earlier V2 run only. Do not consider V2.1 production-verified yet.

## Approved provisioning sequence

| Shape | OCPU | RAM |
|---|---:|---:|
| VM.Standard.A1.Flex | 2 | 4 GB |
| VM.Standard.A1.Flex | 1 | 4 GB |
| VM.Standard.A1.Flex | 1 | 2 GB |
| VM.Standard.A1.Flex | 1 | 1 GB |
| VM.Standard.E2.1.Micro | Fixed | 1 GB |

Try automatic placement first, then discovered fault domains when required. Use Singapore AD-1, the existing public subnet, Ubuntu 24.04 platform image, 50 GB balanced boot volume and on-demand capacity.

## Safety and recovery

- Default mode is read-only preflight. No automatic account upgrade, region change, resource deletion, paid resources or duplicate VPS.
- Operator must confirm the current Free Tier subscription in the Console. This confirmation expires after 24 hours and is not a billing API attestation.
- Live inventory covers discovered compartments and checks existing instances, storage, shapes/images and Resource Manager jobs. Unknown inventory blocks provisioning.
- OCI CLI stdout and stderr are handled separately; successful empty lists are explicitly supported.
- A local workflow mutex and a provisioning mutex guard against concurrent launches.
- Candidate outcomes and cursor, launch intent, attempt counters and cooldown survive interruption. A client request identifier and intent tag correlate the launch; ambiguous requests are not blindly replayed.
- Launch failures due to capacity enforce at least 60 minutes of cooldown. Rate limiting uses conservative backoff with jitter and stops after a bounded number of attempts.
- Stop immediately after one accepted/reconciled target. Verify RUNNING before deployment.
- The V1 interactive PowerShell session must be stopped manually; process detection cannot guarantee discovery of every interactive command.
- Keep existing SSH/API private keys outside version control. WAHA secrets use Windows DPAPI outside the project.

## Commands (Windows PowerShell)

Before the first live operation, check the account plan and Always Free eligibility in OCI Console, stop the V1 worker, and inspect the existing local configuration and state.

    .\start.ps1 -Mode Preflight -ConfirmFreeTier
    .\start.ps1 -Mode DryRun

Only after safety checks pass:

    .\start.ps1 -Mode Provision -ConfirmProvisioning

After interruption:

    .\start.ps1 -Mode Status
    .\start.ps1 -Mode Resume -ConfirmProvisioning

Confirm the Free Tier plan again if the local confirmation has expired. A stop marker must be removed manually after reconciling OCI state. Never erase an unresolved launch intent merely to make a retry work.

When the VPS is RUNNING and its SSH host key has been independently verified and stored in known_hosts:

    .\start.ps1 -Mode Deploy
    .\scripts\access-waha.ps1 -Action Tunnel

Retrieve the API key or dashboard password to the clipboard only when needed:

    .\scripts\access-waha.ps1 -Action ApiKey
    .\scripts\access-waha.ps1 -Action DashboardPassword

After QR pairing and authorized functional tests, start or retrieve server-side monitoring:

    .\start.ps1 -Mode Monitor
    .\start.ps1 -Mode Report

To request a cooperative provisioning stop:

    .\scripts\stop.ps1

An already submitted OCI operation may continue after the local worker stops.

## WAHA and monitoring

The deployment uses an architecture-checked WAHA image with GOWS selected, pins the pulled image digest, reuses credentials, stores sessions/media persistently and binds port 3000 only to localhost. SSH forwarding is the safe default. A separate optional Cloudflare Tunnel overlay requires an authorized existing tunnel and DNS configuration; it is not enabled automatically.

The systemd monitoring timer is designed to survive a VPS reboot. Completion requires actual elapsed coverage and sample completeness, not simply process exit. QR pairing, authorized message delivery, session recovery, reboot testing and HTTPS verification still require real evidence.

See [V2.1 operations](docs/OPERATIONS-V2.1.md) for constraints and handoffs.

## Testing status

The earlier V2 reports claimed 20 mock tests passed. Those tests and the updated workflow have **not been run against V2.1**. Perform local validation before authorizing live provisioning. Do not present historical test results as evidence for this revision.

References:
- https://docs.oracle.com/en-us/iaas/tools/oci-cli/latest/oci_cli_docs/cmdref/compute/instance/launch.html
- https://github.com/oracle/oci-cli/blob/master/src/oci_cli/cli_util.py
- https://waha.devlike.pro/docs/how-to/engines/
- https://developers.cloudflare.com/tunnel/reference/run-parameters/
