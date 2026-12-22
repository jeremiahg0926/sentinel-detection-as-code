# 0001. Use Bicep for infrastructure

- Status: Accepted. Decided in Sprint 1 (November 2026); recorded retrospectively
  on 2026-12-22.

## Context

The project needs repeatable Azure infrastructure: a Log Analytics workspace, a
data collection rule (DCR), Microsoft Sentinel, and a lab VM that is built and
deleted often. Everything runs on Azure and Microsoft tools. Nothing runs on
another cloud.

The detection rules also end up in Azure. Sentinel scheduled rules are deployed
as ARM templates, so whatever defines the infrastructure should sit close to
ARM.

## Decision

Write all infrastructure in Bicep: `infra/core/main.bicep` and
`infra/lab/main.bicep`, each with a `.bicepparam` file. Deploy with the Azure
CLI. The lab is deployed as a deployment stack.

## Consequences

### Positive

- Bicep is Microsoft's own language for Azure. New resource types and API
  versions are available in it without waiting for a third-party provider.
- There is no state file to store, lock or secure. Azure holds the state of
  what is deployed.
- Built-in `what-if`: `lab-up.ps1 -WhatIf` runs `az deployment group what-if`
  and changes nothing.
- Built-in deployment stacks: `lab-down.ps1` deletes the stack with
  `--action-on-unmanage deleteAll`, which removes every resource the stack
  created in one step. The teardown design depends on this.
- It fits a Microsoft-only stack: Azure CLI, Sentinel, Azure Monitor Agent, 
  and GitHub Actions (with OIDC sign-in to Azure planned for Sprint 3).
- Bicep compiles to ARM, and Sentinel rules deploy as ARM templates. The YAML
  converter added in Sprint 2 (`scripts/convert-to-arm.ps1`) produces one ARM
  template per rule, so infrastructure and rules share one deployment model.
- `loadTextContent` embeds `infra/lab/setup.ps1` in the template at build
  time, so there is no storage account or download URL for the setup script.

### Negative

- Not multi-cloud. If the project ever needed AWS or GCP resources, Bicep
  could not describe them.
- Terraform is more common in job postings and has a larger ecosystem of
  modules, examples and community help. Bicep skills transfer less widely.
- Bicep only knows about Azure Resource Manager. Anything outside ARM (for
  example GitHub repository settings) needs a different tool or a script.

## Alternatives

I did not evaluate Terraform at the time. I chose Bicep because the stack is
Microsoft-only and the features above (no state file, what-if, deployment
stacks) were available with no extra setup. This was a default choice, not the
result of a comparison.

Terraform is the option to evaluate if the project needs to manage resources
on more than one cloud, or needs to share infrastructure modules with teams
that already use Terraform. That evaluation should look at state storage and
locking, the AzureRM provider's support for Sentinel and deployment stacks,
and how the rule ARM templates would be deployed.
