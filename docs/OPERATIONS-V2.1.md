# Mibebi V2.1 operational checklist

This source revision was edited remotely without running tests, OCI calls, or deployments. Do not infer live success from this document.

## Preflight and billing

1. Stop the original V1 retry PowerShell session and verify no Resource Manager Apply is active.
2. Confirm in Oracle Console that the account is still Free Tier, Singapore is the home region, and the candidate shapes and 50 GB balanced boot volume remain Always Free eligible. Do not upgrade the account.
3. Run start.ps1 with Mode Preflight and ConfirmFreeTier only after that verification. The attestation is local, bound to tenancy/region and valid for up to 24 hours; it is not proof from a billing API.
4. Review the discovery report and run DryRun before explicitly authorizing Provision. Do not suppress safety failures.

## Resume and uncertain requests

- Stop locally with Ctrl+C or scripts/stop.ps1. The latter creates state/stop.request. An already submitted OCI request may continue.
- Resume with Mode Resume and ConfirmProvisioning; remove the stop marker only after reviewing cloud state. The persisted matrix cursor and cooldown are retained.
- A failed or missing response may still represent an accepted cloud operation. A pending intent blocks further launch. Inspect Compute Instances, Audit and relevant operations; do not simply erase state. A matching request intent tag can be reconciled automatically.
- The OCI CLI client request ID is correlation only, not a server-side retry token. No automatic replay is performed for ambiguous requests.
- Do not run V1 and V2 together. A PowerShell command executed inside an interactive session may not be visible in the process command line.

## Deployment and QR pairing

Wait for the instance to be RUNNING. Verify its SSH host public-key fingerprint using trusted OCI console/instance evidence and add the verified host key to your Windows known_hosts before deploying. Do not bypass StrictHostKeyChecking. The initial image tag is selected from official WAHA documentation; the remote script checks actual architecture and pins the pulled digest. Verify GOWS engine functionality on the real instance.

After deploying, use scripts/access-waha.ps1 to establish a local SSH tunnel, and use its ApiKey or DashboardPassword action to retrieve only the required secret to the clipboard. Scan the WhatsApp QR manually. Clear the clipboard afterward. Send messages only to authorized test recipients.

## Optional HTTPS

The service stays on loopback by default. Do not expose port 3000 to the public internet. The optional remote/docker-compose.tunnel.yml overlay supports a dedicated, explicitly authorized existing remotely managed Cloudflare Tunnel (cloudflared 2025.4.0 or later for token-file support). Do not attach to an unrelated tunnel or overwrite DNS.

On the verified VPS, copy the overlay into /opt/waha. Obtain the tunnel token through an authorized channel, not through Git, chat logs or shell history. Store it in /opt/waha/secrets/cloudflare-token with directory access restricted and file owner UID 65532, mode 0400. Configure the authorized Cloudflare hostname to origin http://waha:3000 on the Compose network, with appropriate Access rules for dashboards and authenticated API clients. Run docker compose with both the base and overlay files from /opt/waha. Check the exact image version/digest and architecture before running. Verify HTTPS, API authorization and dashboard restrictions before allowing production traffic. If the domain or tunnel authorization is absent, do not enable the overlay; keep using SSH forwarding.

## Monitoring and report

Start monitoring after WAHA infrastructure checks, and after pairing when practical. The systemd timer samples every five minutes and survives reboot. The 24-hour coverage check requires actual time span, sufficient samples, and no gap greater than 15 minutes. An incomplete period is never marked complete. An infrastructure health check does not prove message delivery or session recovery: record actual send/receive, restart, and reboot evidence separately.

Run Monitor again to retrieve actual CSV evidence and Report to generate current reports. Review all generated files for secrets before publishing. The previous historical reports are not evidence for this revision. Tests and live verification remain pending.
