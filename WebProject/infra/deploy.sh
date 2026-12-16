#!/usr/bin/env bash
# Deploys the WebProject infrastructure (staging and production) as one subscription-scope deployment stack.
# The stack owns the resource group rg-webprojectazureprefix and everything that main.bicep puts in it.
#
# Usage: bash infra/deploy.sh [--setup] [--preview] [--yes] [--detach]
#   --setup    run once, before the first deployment: register the Azure resource providers and
#              make the SQL admin group, then stop. It creates nothing that costs money.
#   --preview  show the changes and stop
#   --yes      deploy without the confirmation question
#   --detach   keep resources that are no longer in the Bicep files (default: delete them)
#
# After a deployment the script adds the managed identity to the SQL admin group, and stores the IDs that the GitHub
# workflows sign in with as repository variables.
#
# Needs: az (logged in as Owner of the subscription) and gh (logged in), in a clone of the GitHub repository.
set -euo pipefail

readonly APP="webprojectazureprefix"
# Where Azure keeps the record of the stack. The region of the resources is in the .bicepparam file.
readonly LOCATION="centralus"

# Hardcoded on purpose: the active az login must never decide where this deploys.
readonly SUBSCRIPTION_ID="your-azure-subscription-id"

SETUP=false
PREVIEW_ONLY=false
ASSUME_YES=false
ON_UNMANAGE=deleteAll
for arg in "$@"; do
  case "$arg" in
    --setup)   SETUP=true ;;
    --preview) PREVIEW_ONLY=true ;;
    --yes)     ASSUME_YES=true ;;
    --detach)  ON_UNMANAGE=detachAll ;;
    *) echo "Unknown argument: $arg" >&2; exit 1 ;;
  esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR" # gh finds the repository from the current folder
readonly STACK_NAME="stack-${APP}"
readonly RESOURCE_GROUP="rg-${APP}"
readonly IDENTITY_NAME="id-${APP}"
readonly SQL_ADMIN_GROUP_NAME="sql-admins-${APP}"
# Git Bash on Windows changes arguments that look like paths. Azure resource IDs must stay as they are.
export MSYS2_ARG_CONV_EXCL="/subscriptions"
# On Windows, az can end its lines with a carriage return, which would become part of the IDs that this script reads.
az() {
  case " $* " in
    *" tsv "*) command az "$@" | tr -d '\r' ;;
    *) command az "$@" ;;
  esac
}

# ── Checks ────────────────────────────────────────────────────────────────────

if [[ "$SETUP" == true && $# -gt 1 ]]; then
  echo "ERROR: --setup runs alone, without other options." >&2
  exit 1
fi
if [[ ! "$SUBSCRIPTION_ID" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]]; then
  echo "ERROR: set SUBSCRIPTION_ID at the top of infra/deploy.sh to your Azure subscription ID." >&2
  exit 1
fi
if ! TENANT_ID="$(az account show --subscription "$SUBSCRIPTION_ID" --query tenantId -o tsv 2>/dev/null)"; then
  echo "ERROR: this az login cannot see subscription ${SUBSCRIPTION_ID}. Run: az login" >&2
  exit 1
fi
# az ad commands take no --subscription: they use the tenant of the active account.
if [[ "$(az account show --query tenantId -o tsv)" != "$TENANT_ID" ]]; then
  echo "ERROR: the active az account is in another tenant. Run: az login --tenant ${TENANT_ID}" >&2
  exit 1
fi

# ── SQL admin group (Microsoft Entra) ─────────────────────────────────────────

# Azure SQL accepts Microsoft Entra sign-in only. The members of this group are its admins. A Bicep stack cannot make
# Entra groups, so this script does.
SQL_ADMIN_GROUP_ID="$(az ad group list --filter "displayName eq '${SQL_ADMIN_GROUP_NAME}'" --query "[].id" -o tsv)"
if [[ "$SQL_ADMIN_GROUP_ID" == *$'\n'* ]]; then
  echo "ERROR: more than one Entra group is named '${SQL_ADMIN_GROUP_NAME}'. Rename or delete the others." >&2
  exit 1
fi

# Adds a member to the group unless it is in it already.
add_to_group() {
  local member_id="$1" label="$2" attempt
  if [[ "$(az ad group member check --group "$SQL_ADMIN_GROUP_ID" --member-id "$member_id" --query value -o tsv)" == true ]]; then
    echo "✓ ${label} is in the group '${SQL_ADMIN_GROUP_NAME}'"
    return
  fi
  # A group or identity made seconds ago may not have reached every Entra replica yet: try a few times.
  for attempt in 1 2 3 4 5 6; do
    if az ad group member add --group "$SQL_ADMIN_GROUP_ID" --member-id "$member_id"; then
      echo "✓ Added ${label} to the group '${SQL_ADMIN_GROUP_NAME}'"
      return
    fi
    if [[ "$attempt" -lt 6 ]]; then echo "Retrying in 10 s..."; sleep 10; fi
  done
  echo "ERROR: could not add ${label} to the group. Wait a minute, then run this script again." >&2
  exit 1
}

if [[ "$SETUP" == true ]]; then
  echo "Registering resource providers in ${SUBSCRIPTION_ID}..."
  for provider in Microsoft.AppConfiguration Microsoft.KeyVault Microsoft.ManagedIdentity Microsoft.Sql \
    Microsoft.Storage Microsoft.Web; do
    az provider register --subscription "$SUBSCRIPTION_ID" -n "$provider" --wait
    echo "✓ ${provider}"
  done
  if [[ -z "$SQL_ADMIN_GROUP_ID" ]]; then
    SQL_ADMIN_GROUP_ID="$(az ad group create --display-name "$SQL_ADMIN_GROUP_NAME" \
      --mail-nickname "$SQL_ADMIN_GROUP_NAME" --query id -o tsv)"
    echo "✓ Made the Entra group '${SQL_ADMIN_GROUP_NAME}'"
  fi
  add_to_group "$(az ad signed-in-user show --query id -o tsv)" "your account"
  echo "Setup done. Next: bash infra/deploy.sh --preview"
  exit 0
fi

if [[ -z "$SQL_ADMIN_GROUP_ID" ]]; then
  echo "ERROR: no Entra group is named '${SQL_ADMIN_GROUP_NAME}'. Run: bash infra/deploy.sh --setup" >&2
  exit 1
fi

# ── Parameters that the .bicepparam file reads ────────────────────────────────

# The start of the subject in this repository's GitHub sign-in tokens, such as repo:owner/name. GitHub adds ID numbers
# to it for some repositories, so ask GitHub.
if ! GITHUB_SUBJECT_PREFIX="$(gh api 'repos/{owner}/{repo}/actions/oidc/customization/sub' --jq '.sub_claim_prefix // ""')" ||
  [[ "$GITHUB_SUBJECT_PREFIX" != repo:* ]]; then
  echo "ERROR: could not read this repository's OIDC subject from GitHub." >&2
  echo "       Push the project to GitHub and run: gh auth login" >&2
  exit 1
fi
export SQL_ADMIN_GROUP_NAME SQL_ADMIN_GROUP_ID GITHUB_SUBJECT_PREFIX

# The preview and the deployment must use the same arguments, or the preview is wrong.
STACK_ARGS=(
  --subscription "$SUBSCRIPTION_ID"
  --location "$LOCATION"
  --template-file "$SCRIPT_DIR/main.bicep"
  --parameters "$SCRIPT_DIR/main.bicepparam"
  --action-on-unmanage "$ON_UNMANAGE"
  --resources-without-delete-support detach # Key Vault secrets, for example
  --deny-settings-mode none
)

# ── Preview ───────────────────────────────────────────────────────────────────

# PT3H follows the Azure docs (1 to 3 hours). The CLI 2.90 help says 1 to 30 days: if Azure rejects PT3H, use P1D.
echo "Preview: ${STACK_NAME} in subscription ${SUBSCRIPTION_ID}"
az stack-whatif sub create "${STACK_ARGS[@]}" \
  --name "${STACK_NAME}-$(date -u +%Y%m%d%H%M%S)" \
  --stack-id "/subscriptions/${SUBSCRIPTION_ID}/providers/Microsoft.Resources/deploymentStacks/${STACK_NAME}" \
  --retention-interval PT3H

if [[ "$PREVIEW_ONLY" == true ]]; then exit 0; fi

if [[ "$ASSUME_YES" != true ]]; then
  read -r -p "Type 'deploy' to apply these changes to staging and production: " answer
  if [[ "$answer" != deploy ]]; then echo "Cancelled."; exit 1; fi
fi

# ── Deploy ────────────────────────────────────────────────────────────────────

az stack sub create "${STACK_ARGS[@]}" --name "$STACK_NAME" --yes --output table

# The API and the workflows sign in to Azure SQL as this identity, so it must be in the admin group.
IDENTITY=(az identity show --subscription "$SUBSCRIPTION_ID" -g "$RESOURCE_GROUP" -n "$IDENTITY_NAME" -o tsv)
PRINCIPAL_ID="$("${IDENTITY[@]}" --query principalId)"
CLIENT_ID="$("${IDENTITY[@]}" --query clientId)"
add_to_group "$PRINCIPAL_ID" "$IDENTITY_NAME"

# The workflows sign in with these. They are IDs, not secrets.
gh variable set "AZURE_TENANT_ID" --body "$TENANT_ID"
gh variable set "AZURE_SUBSCRIPTION_ID" --body "$SUBSCRIPTION_ID"
gh variable set "AZURE_CLIENT_ID" --body "$CLIENT_ID"
echo "✓ Deployed ${STACK_NAME}"
