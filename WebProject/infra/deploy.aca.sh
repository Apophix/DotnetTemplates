#!/usr/bin/env bash
# Deploys all WebProject container infrastructure to Azure using a Deployment Stack.
# Creates/updates the stack-webprojectazureprefix deployment stack at subscription scope,
# which owns rg-webprojectazureprefix and all resources within it.
#
# Usage:
#   bash infra/deploy.sh [--location <region>] [--what-if] [--yes]
#
# Options:
#   --location <region>   Azure region (default: centralus)
#   --what-if             Show the changes and stop
#   --yes                 Deploy without the confirmation question
#
# The SQL admin password is read from the AZURE_SQL_ADMIN_PASSWORD environment
# variable if set, otherwise prompted interactively.
#
# Prerequisites:
#   - az CLI installed and logged in (az login)
#   - Bicep extension: az bicep install

set -euo pipefail

# Hardcoded on purpose: the active az login must never decide where this deploys.
readonly SUBSCRIPTION_ID="your-azure-subscription-id"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCATION="centralus"
WHAT_IF=false
ASSUME_YES=false

# Parse arguments
while [[ $# -gt 0 ]]; do
  case "$1" in
    --location) LOCATION="$2"; shift 2 ;;
    --what-if)  WHAT_IF=true; shift ;;
    --yes)      ASSUME_YES=true; shift ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

# Verify az CLI
if ! command -v az &>/dev/null; then
  echo "ERROR: az CLI not found in PATH" >&2
  exit 1
fi

if [[ ! "$SUBSCRIPTION_ID" =~ ^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$ ]]; then
  echo "ERROR: set SUBSCRIPTION_ID at the top of $(basename "$0") to your Azure subscription ID" >&2
  exit 1
fi
if ! az account show --subscription "$SUBSCRIPTION_ID" --output none 2>/dev/null; then
  echo "ERROR: this az login cannot see subscription ${SUBSCRIPTION_ID}. Run: az login" >&2
  exit 1
fi

echo "[DEBUG] az version:"
az version

echo "[DEBUG] az bicep version:"
az bicep version

echo "[DEBUG] Subscription  : $SUBSCRIPTION_ID"
echo "[DEBUG] Location      : $LOCATION"
echo "[DEBUG] WhatIf        : $WHAT_IF"
echo "[DEBUG] Script dir    : $SCRIPT_DIR"

# Resolve paths
BICEP_FILE="$SCRIPT_DIR/main.bicep"
ARM_FILE="${BICEP_FILE%.bicep}.compiled.json"

if [[ ! -f "$BICEP_FILE" ]]; then
  echo "ERROR: main.bicep not found at $BICEP_FILE" >&2
  exit 1
fi

# Get SQL admin password
if [[ -n "${AZURE_SQL_ADMIN_PASSWORD:-}" ]]; then
  SQL_ADMIN_PASSWORD="$AZURE_SQL_ADMIN_PASSWORD"
else
  read -r -s -p "SQL admin password: " SQL_ADMIN_PASSWORD
  echo
fi

# Compile Bicep -> ARM JSON
echo "[DEBUG] Compiling: $BICEP_FILE"
az bicep build --file "$BICEP_FILE" --outfile "$ARM_FILE"
echo "[DEBUG] Compiled to: $ARM_FILE"

# Cleanup ARM file on exit
trap 'rm -f "$ARM_FILE"; echo "[DEBUG] Cleaned up: $ARM_FILE"' EXIT

STACK_NAME="stack-webprojectazureprefix"
PARAMS=(
  "location=$LOCATION"
  "staticWebAppLocation=$LOCATION"
  "sqlAdminLogin=sqladmin"
  "sqlAdminPassword=$SQL_ADMIN_PASSWORD"
)

# Keep the images the apps run now: without these parameters main.bicep resets them to the hello-world image.
# An app that does not exist yet gives no output; any az error stops the script (set -e).
current_image() {
  az containerapp list --subscription "$SUBSCRIPTION_ID" \
    --query "[?name=='$1'].properties.template.containers[0].image" -o tsv
}
PROD_IMAGE="$(current_image app-webprojectazureprefix-api)"
STG_IMAGE="$(current_image app-webprojectazureprefix-api-stg)"
if [[ -n "$PROD_IMAGE" ]]; then PARAMS+=("prodContainerImage=$PROD_IMAGE"); fi
if [[ -n "$STG_IMAGE" ]]; then PARAMS+=("stgContainerImage=$STG_IMAGE"); fi
echo "[DEBUG] Prod image    : ${PROD_IMAGE:-none yet}"
echo "[DEBUG] Staging image : ${STG_IMAGE:-none yet}"

# The preview and the deployment must use the same arguments, or the preview is wrong.
STACK_ARGS=(
  --subscription "$SUBSCRIPTION_ID"
  --location "$LOCATION"
  --template-file "$ARM_FILE"
  --parameters "${PARAMS[@]}"
  --deny-settings-mode none
  --action-on-unmanage deleteAll
  --resources-without-delete-support detach # Key Vault secrets, for example
)

echo "Previewing WebProject container infrastructure in subscription ${SUBSCRIPTION_ID}..."
# PT3H follows the Azure docs (1 to 3 hours). The CLI 2.90 help says 1 to 30 days: if Azure rejects PT3H, use P1D.
az stack-whatif sub create "${STACK_ARGS[@]}" \
  --name "${STACK_NAME}-$(date -u +%Y%m%d%H%M%S)" \
  --stack-id "/subscriptions/${SUBSCRIPTION_ID}/providers/Microsoft.Resources/deploymentStacks/${STACK_NAME}" \
  --retention-interval PT3H

if [[ "$WHAT_IF" == "true" ]]; then exit 0; fi

if [[ "$ASSUME_YES" != "true" ]]; then
  read -r -p "Type 'deploy' to apply these changes to staging and production: " ANSWER
  if [[ "$ANSWER" != "deploy" ]]; then echo "Cancelled."; exit 1; fi
fi

echo "Deploying WebProject container infrastructure..."
az stack sub create "${STACK_ARGS[@]}" --name "$STACK_NAME" --yes --output table

echo "Deployment complete."
