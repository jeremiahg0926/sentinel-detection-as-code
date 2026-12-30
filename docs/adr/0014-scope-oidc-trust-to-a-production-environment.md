# 0014. Scope OIDC trust to a production environment

- Status: Accepted. Decided in Sprint 3 (2026-12-30).

## Context

The planned deploy workflow (#25) must sign in to Azure from GitHub Actions. I
want no stored credentials, so the sign-in uses OpenID Connect (OIDC): GitHub
signs a short-lived token for the job, and Azure accepts it if it matches a
trust I set up in advance (#24).

That trust matches one exact text, the token's subject, which says where the
job runs. I had to choose what the subject names, what the identity may do in
Azure, and where its IDs are kept. This repo and its workflow logs are public.

## Decision

Trust the GitHub environment `production`, not the `main` branch.

- **Identity**: an Entra app registration and service principal,
  `gh-dac-deploy`, single tenant, with no client secret or certificate.
- **Trust**: one federated credential, `github-production`, with this subject:

  ```text
  repo:jeremiahg0926@336298115/sentinel-detection-as-code@1439077849:environment:production
  ```

  The numbers are public GitHub owner and repo IDs. GitHub uses this immutable
  format by default for repos created after 2026-07-15.
- **Environment**: `production` allows deployments from the `main` branch only.
  Admin bypass is off. There are no required reviewers.
- **Role**: Microsoft Sentinel Contributor on `rg-dac-core`, and no other role
  in the subscription.
- **IDs**: the client, tenant and subscription IDs are `production` environment
  secrets. They are identifiers, not credentials. Issue #24 said variables, but
  GitHub does not mask variables in logs.

I made these changes by hand. The steps are in
[docs/oidc-setup.md](../oidc-setup.md).

## Consequences

### Positive

- There is no stored credential to leak or rotate.
- Only jobs that name the `production` environment can sign in. Another job in
  this repo gets a different subject, and Azure refuses it.
- GitHub keeps a deployment history for the environment.
- I can add an approval step later in GitHub, without touching Azure.
- The subject contains the owner and repo IDs. Someone who later takes the same
  repo name gets different IDs, so they cannot reuse the trust.

### Negative

- The subject has no branch in it. "Only `main`" depends on a GitHub setting
  that Azure cannot see. If that setting is removed, Azure still accepts the
  sign-in.
- Anything merged to `main` can use the identity. There is no second approval.
- The role is broad within Sentinel. `Microsoft.SecurityInsights/*` covers
  incidents and the onboarding state (whether Sentinel is on), not only rules.
- The app, federated credential, role assignment and environment are not in
  Bicep, so nothing detects drift. ADR 0002 expected the deploy identity to
  live in `core`; it does not.
- Pull request runs cannot sign in, so a pull request cannot show a what-if
  against Azure.
- Neither part is proven yet. The sign-in test runs after the pull request for
  #24 merges. Whether the role is enough to deploy a rule will be shown by the
  first deploy (#25).

## Alternatives

- **Trust the `main` branch**: a subject ending in `ref:refs/heads/main`. Azure
  would enforce the branch itself. But any job on `main` with
  `id-token: write` and no environment could sign in.
- **Client secret**: a password for the app. It would have to be stored in
  GitHub and rotated, and it works from anywhere if it leaks.
- **User-assigned managed identity**: it can be defined in Bicep with the other
  Azure resources and cannot have a client secret. It also supports federated
  credentials. I kept the app registration that issue #24 specified.
- **Role on the workspace only**: narrower, but the rule templates deploy at
  resource group level and need `Microsoft.Resources/deployments` permissions
  there.
