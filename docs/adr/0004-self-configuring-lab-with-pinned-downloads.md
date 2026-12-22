# 0004. Make the lab configure itself, with pinned and verified downloads

- Status: Accepted. Decided in Sprint 1 (November 2026); recorded retrospectively
  on 2026-12-22.

## Context

A fresh lab VM is a plain Windows Server 2022 image. Before any attack test it
needs Sysmon with a good config, an audit policy that produces the Security
events the rules use, and Atomic Red Team. Doing this by hand over RDP after
every rebuild is slow and easy to get wrong.

The setup downloads code from the internet and runs it as SYSTEM. Upstream
projects change without notice: the sysmon-modular release moved once during
Sprint 1.

## Decision

`infra/lab/setup.ps1` runs on every deploy through the managed Run Command
`rc-dac-setup`. Bicep embeds the script with `loadTextContent`. The Run Command
runs as SYSTEM with a 1800-second timeout, and a script failure fails the
deployment (`treatFailureAsDeploymentFailure`). The Azure Monitor Agent is
installed after the Run Command, because the agent only subscribes to event
channels that exist when it starts.

Every download is pinned and verified (pinned 2026-11-07):

- **Sysmon config**: sysmon-modular release tag `configs-a45dedb13a43`, file
  `sysmonconfig-15.21.xml`, checked against a SHA-256 hash.
- **Sysmon binary**: Sysinternals publishes only a "latest" `Sysmon.zip`, so
  its hash cannot be pinned. Instead the script requires a valid Authenticode
  signature from Microsoft and a minimum version of 15.21.
- **Modules**: Invoke-AtomicRedTeam 2.3.0 and powershell-yaml 0.4.12 from
  PSGallery, exact versions, installed for all users.
- **Atomics**: redcanaryco/atomic-red-team commit
  `a0e3f9bc69fed2fd711bd1f1aa87a40c33482fe6`, archive checked against a
  SHA-256 hash.

Audit policy is set by subcategory GUID, not name, because `auditpol`
subcategory names are localized. The script reads the policy back to verify it.

`C:\AtomicRedTeam` is added as a Microsoft Defender folder exclusion before
anything is downloaded. Otherwise Defender quarantines atomic payloads during
extraction. Adding an exclusion is itself an attacker technique (T1562.001,
Defender event 5007). I accept it as known baseline activity in the lab and
plan to detect it (#8).

## Consequences

### Positive

- One command gives a ready lab. The setup script's install path takes about
  66 seconds, and the first Sysmon events reach the workspace about 4 minutes
  after a deploy starts.
- A changed upstream file fails the hash check and the deployment, instead of
  silently changing the lab. This caught the sysmon-modular change.
- The script is idempotent, and the audit policy step does not depend on the
  Windows display language.
- Each Atomic Red Team download is tied to a known commit, recorded on the VM
  in `C:\AtomicRedTeam\atomics.commit`.

### Negative

- Pins must be bumped by hand. Nothing warns when a newer Sysmon config,
  module or atomics commit is out. Dependabot covers GitHub Actions only.
- The Sysmon binary is not hash-pinned. A new Sysmon release changes what is
  installed on the next rebuild, as long as it is signed and at least 15.21.
- The Defender exclusion is a gap. On a real host, an attacker could drop
  tools in an excluded folder and Defender would not scan them. It is
  acceptable only because the lab is disposable and isolated (RDP from one IP).
- An unchanged Run Command does not run again on redeploy; it re-runs only
  when the script changes. Measured in Sprint 1; the Azure docs do not say
  this.
- `setup.ps1` must target Windows PowerShell 5.1 and stay ASCII, because 5.1
  reads a BOM-less script as ANSI.
- A failed download (GitHub, PSGallery or Sysinternals down) fails the whole
  deployment.
