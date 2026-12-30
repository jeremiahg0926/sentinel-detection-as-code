# OIDC sign-in from GitHub Actions to Azure

How GitHub Actions signs in to Azure with no stored credentials, how to set it
up, and how to test it. For the reasons behind the choices, see
[ADR 0014](adr/0014-scope-oidc-trust-to-a-production-environment.md).

Status on 2026-12-30: the setup is done, but the sign-in has not been tested.
Nothing uses it to deploy yet; `deploy.yml` is planned (#25).

## How it works

1. A job that names the `production` environment asks GitHub for a token. GitHub
   signs it with its private key. The token is short-lived and says which repo
   and environment the job belongs to.
2. The job sends the token to Microsoft Entra ID. Entra checks the signature
   with GitHub's public key, so it knows that GitHub issued the token and nobody
   changed it.
3. Entra compares three values with the federated credential: the issuer (who
   signed it), the subject (which repo and environment) and the audience (who
   it is for). All three must match exactly.
4. Entra returns a temporary Azure access token. The role assignment limits what
   it can do: Microsoft Sentinel Contributor on `rg-dac-core` only.

GitHub stores three IDs (client, tenant, subscription). They say which identity
to use. They are not credentials and cannot sign in on their own.

## Setup

You need PowerShell 7, the Azure CLI, the GitHub CLI (`gh`), and `rg-dac-core`
already deployed. Sign in with `az login` and `gh auth login` first. You need
permission to create app registrations in Entra, to assign roles on
`rg-dac-core`, and to administer the GitHub repo.

Run all the steps in the same PowerShell session, because later steps use
variables from earlier ones. The Azure IDs are read into variables and never
printed. If a command fails, stop and fix it before you continue.

> **Do not use `az ad sp create-for-rbac`.** By default it creates a client
> secret and prints it, which is what this setup avoids.

### 1. Create the GitHub environment

Do this first. If a workflow names an environment that does not exist, GitHub
creates one with no protection.

```powershell
$repo = '<OWNER>/<REPO>'

# Allow only the branches listed in the environment, then list only main.
gh api --method PUT "repos/$repo/environments/production" `
    -F 'deployment_branch_policy[protected_branches]=false' `
    -F 'deployment_branch_policy[custom_branch_policies]=true' --silent
gh api --method POST "repos/$repo/environments/production/deployment-branch-policies" `
    -f name=main -f type=branch --silent
```

Then turn off admin bypass in the browser: **Settings > Environments >
production**, clear **Allow administrators to bypass configured protection
rules**, and save. GitHub's REST API reference does not list this setting.

### 2. Create the app and service principal

```powershell
$appId = az ad app create --display-name gh-dac-deploy --sign-in-audience AzureADMyOrg --query appId -o tsv
$spObjectId = az ad sp create --id $appId --query id -o tsv
```

### 3. Add the federated credential

Ask GitHub for the subject prefix instead of typing it. Repos created after
2026-07-15 use a format that includes the owner and repo IDs. Microsoft's
example still shows the older format with names only.

```powershell
$prefix = gh api "repos/$repo/actions/oidc/customization/sub" --jq .sub_claim_prefix
$subject = "${prefix}:environment:production"
$subject
```

The subject must look like this, with no missing or doubled colon:

```text
repo:<OWNER>@<OWNER_ID>/<REPO>@<REPO_ID>:environment:production
```

Check it carefully. Azure accepts a wrong subject here, and it only fails later,
at sign-in. The match is exact and case-sensitive, with no wildcards.

```powershell
$credentialFile = Join-Path $env:TEMP 'github-production.json'
[ordered]@{
    name      = 'github-production'
    issuer    = 'https://token.actions.githubusercontent.com'
    subject   = $subject
    audiences = @('api://AzureADTokenExchange')
} | ConvertTo-Json | Set-Content -LiteralPath $credentialFile

az ad app federated-credential create --id $appId --parameters $credentialFile --output none
Remove-Item -LiteralPath $credentialFile
```

### 4. Assign the role

```powershell
$rgId = az group show --name rg-dac-core --query id -o tsv
az role assignment create --assignee-object-id $spObjectId --assignee-principal-type ServicePrincipal `
    --role 'Microsoft Sentinel Contributor' --scope $rgId --output none
```

If Azure says the principal does not exist, wait a minute and try again. A new
service principal can take a short time to appear everywhere.

### 5. Store the IDs as environment secrets

They are secrets, not variables, because GitHub does not mask variables in logs.

```powershell
$tenantId = az account show --query tenantId -o tsv
$subscriptionId = az account show --query id -o tsv

gh secret set AZURE_CLIENT_ID --repo $repo --env production --body $appId
gh secret set AZURE_TENANT_ID --repo $repo --env production --body $tenantId
gh secret set AZURE_SUBSCRIPTION_ID --repo $repo --env production --body $subscriptionId
```

### 6. Check the setup

```powershell
# Environment: expect only "main", then false (admin bypass), then the three
# AZURE_ secret names.
gh api "repos/$repo/environments/production/deployment-branch-policies" --jq '.branch_policies[].name'
gh api "repos/$repo/environments/production" --jq .can_admins_bypass
gh secret list --repo $repo --env production

# Federated credential: expect one, with the exact subject from step 3.
az ad app federated-credential list --id $appId --query "[].[name,subject]" -o tsv

# Client secrets and certificates on the app and service principal: expect 0.
$keys = @(
    az ad app credential list --id $appId --query "[].keyId" -o tsv
    az ad app credential list --id $appId --cert --query "[].keyId" -o tsv
    az ad sp credential list --id $spObjectId --query "[].keyId" -o tsv
    az ad sp credential list --id $spObjectId --cert --query "[].keyId" -o tsv
)
$keys.Count

# Roles in the subscription: expect one row, with OnCoreGroup True.
$roles = @(az role assignment list --all --assignee $spObjectId -o json | ConvertFrom-Json)
$roles | Select-Object roleDefinitionName, @{ Name = 'OnCoreGroup'; Expression = { $_.scope -eq $rgId } }
```

An empty result can also mean that the command failed, so read any error before
you trust a 0.

## Test the sign-in

[`azure-login-test.yml`](../.github/workflows/azure-login-test.yml) is a
temporary workflow. It signs in and lists the resource groups the identity can
see. It is started by hand and only works once the file is on `main`. It will be
removed in #25.

```powershell
gh workflow run azure-login-test.yml --repo $repo --ref main
gh workflow run azure-login-test.yml --repo $repo --ref '<OTHER_BRANCH>'
```

`<OTHER_BRANCH>` must also contain the workflow file, so create it from `main`
after the merge.

| Run from | Expected result | What it shows |
| --- | --- | --- |
| `main` | Passes and prints one name, `rg-dac-core` | The sign-in works, and the identity can see only that resource group |
| Another branch | Refused by the environment before any step runs | GitHub's branch rule works |

The second test proves GitHub's rule, not Azure's subject check. The job never
starts, so Azure never sees a token.

If the run from `main` fails at the sign-in step, compare the `subject claim` in
the log with the subject in the federated credential. They must be identical.

The test does not show that the role can deploy a rule. The first deploy (#25)
will.

## Remove it

First remove any workflow that names `production`, or its next run creates the
environment again with no protection. Then:

```powershell
$repo = '<OWNER>/<REPO>'
$appId = @(az ad app list --filter "displayName eq 'gh-dac-deploy'" --query "[].appId" -o tsv)
if ($appId.Count -ne 1) { throw "Expected one app named gh-dac-deploy, found $($appId.Count)." }
$rgId = az group show --name rg-dac-core --query id -o tsv

# The role assignment first: deleting the app does not delete it.
az role assignment delete --assignee $appId[0] --role 'Microsoft Sentinel Contributor' --scope $rgId

# The app registration, with its service principal and federated credential.
az ad app delete --id $appId[0]

# The GitHub environment, with its secrets and branch rule.
gh api --method DELETE "repos/$repo/environments/production"
```
