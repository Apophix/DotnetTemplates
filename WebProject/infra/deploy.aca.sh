#!/usr/bin/env bash
# Deploys one environment of the WebProject infrastructure as a subscription-scope deployment stack.
# The stack owns the resource group rg-webprojectazureprefix-<environment> and everything that main.bicep puts in it.
#
# Usage: bash infra/deploy.sh <staging|production> [--setup] [--preview] [--yes] [--detach]
#   --setup    run once for each environment, before the first deployment: register the Azure resource providers and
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

ENVIRONMENT="${1:-}"
# Hardcoded on purpose: the active az login must never decide where this deploys.
# To keep production in a subscription of its own, change its line.
case "$ENVIRONMENT" in
  staging)    readonly SUBSCRIPTION_ID="your-azure-subscription-id" ;;
  production) readonly SUBSCRIPTION_ID="your-azure-subscription-id" ;;
  *) echo "Usage: $0 <staging|production> [--setup] [--preview] [--yes] [--detach]" >&2; exit 1 ;;
esac
shift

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
readonly STACK_NAME="stack-${APP}-${ENVIRONMENT}"
readonly RESOURCE_GROUP="rg-${APP}-${ENVIRONMENT}"
readonly IDENTITY_NAME="id-${APP}-${ENVIRONMENT}"
readonly API_NAME="app-${APP}-api-${ENVIRONMENT}"
# One group for each environment, so the staging identity (which pull requests use) has no access to production data.
readonly SQL_ADMIN_GROUP_NAME="sql-admins-${APP}-${ENVIRONMENT}"
VARIABLE_SUFFIX="$(tr '[:lower:]' '[:upper:]' <<<"$ENVIRONMENT")" # not ${X^^}: the bash of macOS is too old for it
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
  for provider in Microsoft.App Microsoft.AppConfiguration Microsoft.ContainerRegistry Microsoft.KeyVault \
    Microsoft.ManagedIdentity Microsoft.OperationalInsights Microsoft.Sql Microsoft.Storage Microsoft.Web; do
    az provider register --subscription "$SUBSCRIPTION_ID" -n "$provider" --wait
    echo "✓ ${provider}"
  done
  if [[ -z "$SQL_ADMIN_GROUP_ID" ]]; then
    SQL_ADMIN_GROUP_ID="$(az ad group create --display-name "$SQL_ADMIN_GROUP_NAME" \
      --mail-nickname "$SQL_ADMIN_GROUP_NAME" --query id -o tsv)"
    echo "✓ Made the Entra group '${SQL_ADMIN_GROUP_NAME}'"
  fi
  add_to_group "$(az ad signed-in-user show --query id -o tsv)" "your account"
  echo "Setup done. Next: bash infra/deploy.sh ${ENVIRONMENT} --preview"
  exit 0
fi

if [[ -z "$SQL_ADMIN_GROUP_ID" ]]; then
  echo "ERROR: no Entra group is named '${SQL_ADMIN_GROUP_NAME}'. Run: bash infra/deploy.sh ${ENVIRONMENT} --setup" >&2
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

# Prints the image that the API runs now, so that this deployment keeps it.
current_image() {
  local image live_images
  image="$(az containerapp list --subscription "$SUBSCRIPTION_ID" \
    --query "[?name=='${API_NAME}'].properties.template.containers[0].image" -o tsv)" || return 1
  if [[ -z "$image" ]]; then
    # A new app starts with a public placeholder that listens on port 8080, like the API.
    image="mcr.microsoft.com/dotnet/samples:aspnetapp"
  elif [[ "$ENVIRONMENT" == production ]]; then
    # The newest revision is not always the live one: a release that failed leaves a revision at 0% traffic, and this
    # deployment sends all traffic to the image that it deploys. So use the image that serves traffic.
    live_images="$(az containerapp revision list --subscription "$SUBSCRIPTION_ID" -g "$RESOURCE_GROUP" -n "$API_NAME" \
      --query "[?properties.trafficWeight > \`0\`].properties.template.containers[0].image" -o tsv)" || return 1
    image="$(sort -u <<<"$live_images")"
    if [[ -z "$image" || "$image" == *$'\n'* ]]; then
      echo "ERROR: expected one image that serves traffic on ${API_NAME}, found: ${image:-none}" >&2
      echo "       Send all traffic to one revision (az containerapp ingress traffic set), then run this again." >&2
      return 1
    fi
  fi
  echo "$image"
}
CONTAINER_IMAGE="$(current_image)"
echo "API image: ${CONTAINER_IMAGE}"
export CONTAINER_IMAGE
export SQL_ADMIN_GROUP_NAME SQL_ADMIN_GROUP_ID GITHUB_SUBJECT_PREFIX

# The preview and the deployment must use the same arguments, or the preview is wrong.
STACK_ARGS=(
  --subscription "$SUBSCRIPTION_ID"
  --location "$LOCATION"
  --template-file "$SCRIPT_DIR/main.bicep"
  --parameters "$SCRIPT_DIR/${ENVIRONMENT}.bicepparam"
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
  read -r -p "Type '${ENVIRONMENT}' to deploy: " answer
  if [[ "$answer" != "$ENVIRONMENT" ]]; then echo "Cancelled."; exit 1; fi
fi

# ── Deploy ────────────────────────────────────────────────────────────────────

# A release can finish while the question above waits. Deploying the old image would then undo it.
IMAGE_NOW="$(current_image)"
if [[ "$IMAGE_NOW" != "$CONTAINER_IMAGE" ]]; then
  echo "ERROR: the API image changed to ${IMAGE_NOW} after the preview. Run this again." >&2
  exit 1
fi
az stack sub create "${STACK_ARGS[@]}" --name "$STACK_NAME" --yes --output table

# The API and the workflows sign in to Azure SQL as this identity, so it must be in the admin group.
IDENTITY=(az identity show --subscription "$SUBSCRIPTION_ID" -g "$RESOURCE_GROUP" -n "$IDENTITY_NAME" -o tsv)
PRINCIPAL_ID="$("${IDENTITY[@]}" --query principalId)"
CLIENT_ID="$("${IDENTITY[@]}" --query clientId)"
add_to_group "$PRINCIPAL_ID" "$IDENTITY_NAME"

# The workflows sign in with these. They are IDs, not secrets.
gh variable set "AZURE_TENANT_ID_${VARIABLE_SUFFIX}" --body "$TENANT_ID"
gh variable set "AZURE_SUBSCRIPTION_ID_${VARIABLE_SUFFIX}" --body "$SUBSCRIPTION_ID"
gh variable set "AZURE_CLIENT_ID_${VARIABLE_SUFFIX}" --body "$CLIENT_ID"
echo "✓ Deployed ${STACK_NAME}"
