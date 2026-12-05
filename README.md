Nama: Muhammad Daffa Raihan
NIM: 25917045

# Mibebi Oracle VPS Automation

PowerShell orchestration for OCI discovery and guarded Always Free provisioning, with Ubuntu Bash assets for a later WAHA GOWS deployment.

## Safety model

- Default execution is preflight only.
- Provisioning requires live checks for the home region, account usage, eligible shape and image, existing networking, no active Resource Manager apply, no duplicate request, and no existing project instance.
- Paid account changes, region changes, resource deletion, and parallel launches are disabled in configuration and enforced in code.
- A 429 response persists a cooldown of at least 60 minutes. Capacity failures move to the next candidate; they do not trigger rapid retries.
- Private SSH keys and OCI credentials are not copied into generated state or reports.

## Commands

Run from this folder:

```powershell
.\start.ps1
.\start.ps1 -Mode Preflight
.\start.ps1 -Mode Provision -ConfirmProvisioning
.\start.ps1 -Mode Deploy
.\start.ps1 -Mode Monitor
.\start.ps1 -Mode Report
.\start.ps1 -Mode Status
.\start.ps1 -Mode Resume
.\start.ps1 -Mode DryRun
```

Provisioning creates cloud resources and runs only when all safety checks pass. DryRun never calls a create operation.

## First run

```powershell
.\start.ps1 -Mode Preflight
```

Review `reports/01-environment-discovery.md` and `state/discovery.json`. If the account's Always Free entitlement or current usage cannot be verified, provisioning stops.

The existing SSH key pair stays in this folder. The private key is excluded from version control and never printed. The V1 retry script is backed up under `backups/`; it is not started or overwritten.
# config-oracle-free-vps
