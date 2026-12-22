# 0009. Gate pull requests with one validate job

- Status: Accepted. Decided in Sprint 2 (December 2026); recorded retrospectively
  on 2026-12-22.

## Context

Every change to `main` goes through a pull request. I need one clear signal
that a pull request is safe to merge: the rules are well formed, the tests pass
and the Bicep builds. CI cannot show that a rule detects an attack; that is
planned for the attack tests in Sprint 3. CI also downloads code (actions,
PowerShell modules, Bicep, the KQL parser) and runs it, so what it downloads
must be pinned.

## Decision

`.github/workflows/validate.yml` has one job, `validate`. It runs on every pull
request to `main`, and by hand (`workflow_dispatch`). Its steps are the layout
check (0008), the converter (0007), the KQL check (0010), all Pester tests,
and Bicep build and lint. Each check runs even if an earlier one failed, so
one run shows every problem.

- `validate` is a required status check in the `protect-main` ruleset. Its
  source is pinned to GitHub Actions, there are no bypass actors, and
  "require branches to be up to date" is off.
- No path filter. A required check that a path filter skips stays pending and
  blocks the merge.
- Permissions are `contents: read`. Checkout keeps no credentials
  (`persist-credentials: false`).

What is pinned, and how:

- **Actions** (`actions/checkout`, `actions/upload-artifact`): pinned by full
  commit SHA, with the version in a comment. Dependabot updates these pins.
- **Hash-checked downloads**: the Bicep binary (v0.49.2, SHA-256), and the
  KQL parser's `.nupkg` and DLL (SHA-256 each, see 0010).
- **Version-pinned only, not hash-checked**: `powershell-yaml` 0.4.12 and
  Pester 6.2.0 from PSGallery.
- **Not pinned**: the runner image (`ubuntu-24.04` is a label that GitHub
  updates) and the PowerShell and git on it. The workflow prints their
  versions and fails if PowerShell is older than 7.4.

## Consequences

### Positive

- One check name to require, whatever the pull request changes. I tested it:
  a throwaway pull request with a broken rule failed `validate` and could not
  be merged.
- A tampered or swapped Bicep or parser download fails the hash check.
- The job has read-only access to the repo, so a compromised step cannot push
  with the workflow's token.

### Negative

- Every pull request runs the full job, including docs-only changes.
- Every annotation the rule checks add lands on line 1 of the file, because
  the scripts do not track YAML line numbers yet (#55).
- With "require branches to be up to date" off, a pull request can pass
  against an older `main`. Two pull requests that each pass can still break
  `main` together.
- PSGallery modules are trusted by name and version only.
- The runner image can change under me between runs.
- Bicep, the modules and the KQL parser are bumped by hand. Nothing warns me
  when a new version is out. Dependabot covers GitHub Actions only, and
  nothing checks that `dependabot.yml` itself parses (#56).
- If GitHub creates no run for a pull request, the required check stays
  missing and the merge is blocked. This happened once, on #47, cause
  unknown. Pushing an empty commit started a run.
- Because later steps run after a failure, templates can be uploaded from a
  run whose KQL check failed. An uploaded template is not proof of a valid
  rule. `validate` only gates pull requests, so the planned deploy workflow
  must run the checks itself (#25), with OIDC sign-in to Azure (#24); neither
  exists yet.
