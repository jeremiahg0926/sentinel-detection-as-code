# 0002. Split infrastructure into a long-lived core and a disposable lab

- Status: Accepted. Decided in Sprint 1 (November 2026); recorded retrospectively
  on 2026-12-22.

## Context

Some resources must last for the whole project: the workspace that holds the
logs, the DCR that decides what is collected, and Sentinel. Others are only
needed while attack tests run: a Windows VM with a public IP, a disk, a
network and an agent. The project runs on a $100 student credit, and a VM left
running costs money every hour.

The lab will be built and deleted many times. Deleting it must never touch the
workspace, because that would lose the logs and the evidence for each rule.

## Decision

Use two layers, each in its own resource group:

- **Core** (`rg-dac-core`, `infra/core/main.bicep`): the Log Analytics
  workspace `law-dac-core`, the DCR `dcr-dac-windows`, and Sentinel, which is
  deployed only when `enableSentinel` is true. Deployed once and kept.
- **Lab** (`rg-dac-lab`, `infra/lab/main.bicep`): NSG, VNet and subnet, public
  IP, NIC, the Windows Server 2022 VM `vm-dac-lab`, the setup Run Command, the
  Azure Monitor Agent, the DCR association and a nightly auto-shutdown at
  23:30 Eastern. Deployed as the deployment stack `stack-dac-lab`.

The lab only reads the core DCR (an `existing` reference) and never changes
it. `scripts/lab-up.ps1` builds or updates the lab; `scripts/lab-down.ps1`
deletes the stack and everything it manages. Both scripts:

- support `-WhatIf`;
- check the Azure context first: signed in, subscription `Enabled`,
  `rg-dac-core` tagged `project=dac`, `rg-dac-lab` present. No subscription or
  tenant ID is hardcoded.

`lab-down.ps1` also has a core-safety guard. It refuses to delete anything if
any stack resource is outside `rg-dac-lab`, asks for confirmation unless
`-Force`, and checks afterwards that `law-dac-core` and `dcr-dac-windows` are
still in `rg-dac-core`.

Core is also where the deploy identity will live once it is added in
Sprint 3 (#24).

## Consequences

### Positive

- The lab costs close to nothing when it is down. `lab-down` leaves
  `rg-dac-lab` empty, and an empty resource group is free.
- The lab is repeatable. Every rebuild starts from the same template, so a
  test runs on a known machine, not one changed by earlier tests.
- Measured on 2026-11-08: rebuild from nothing 5 min 33 s, teardown 7 min
  12 s, start a deallocated lab 2 min 18 s.
- The guard's pure helpers are unit-tested with Pester (36 tests in
  `scripts/lab-common.Tests.ps1`), including `Test-DacIdInResourceGroup`,
  which decides whether a resource is inside `rg-dac-lab`.
- The nightly auto-shutdown deallocates the VM if I forget to stop it,
  which caps the cost of a forgotten lab.

### Negative

- Each session that starts from nothing waits about 5.5 minutes for a
  rebuild. Pausing with `az vm deallocate` (which the nightly auto-shutdown also does) 
  is faster to resume, but the OS disk and the Standard public IP are still billed while
  the VM is deallocated.
- The guard logic is safety-critical and must stay tested. A bug in it could
  delete core resources.
- Known untested paths: `Assert-DacContext` and the post-delete core check in
  `lab-down.ps1` call `az` and have no Pester tests. They are tested only by
  real deploys and deletes. The guard's `throw` branch (a stack resource
  outside `rg-dac-lab`) has not been triggered against a real stack.
- Two layers means two deployments to keep in step. The lab depends on names
  in core (`rg-dac-core`, `dcr-dac-windows`) as parameter defaults, so
  renaming a core resource breaks the lab.
