#!/usr/bin/env bash
# WebProject — One-time bootstrap for container-based infrastructure.
#
# Run this ONCE before the first CI/CD deployment. After this, infra.yml
# handles all infrastructure changes automatically.
#
# Prerequisites:
#   - az CLI installed and logged in (az login) with Contributor on the subscription
#   - gh CLI installed and authenticated to the GitHub repo
#   - Bicep extension: az bicep install
#
# Usage:
#   bash infra/bootstrap.sh [--location <region>]

set -euo pipefail

# Hardcoded on purpose: the active az login must never decide where this deploys. Keep it the same as in deploy.sh.
readonly SUBSCRIPTION_ID="your-azure-subscription-id"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCATION="centralus"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --location) LOCATION="$2"; shift 2 ;;
    *) echo "Unknown argument: $1"; exit 1 ;;
  esac
done

echo "WebProject Bootstrap"
echo "===================="
echo "Location: ${LOCATION}"
echo ""

# ── Preflight checks ──────────────────────────────────────────────────────────

if ! command -v az &>/dev/null; then
  echo "ERROR: az CLI not found. Install from https://aka.ms/installazurecliwindows" >&2
  exit 1
fi
if ! command -v gh &>/dev/null; then
  echo "ERROR: gh CLI not found. Install from https://cli.github.com" >&2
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
if ! gh auth status &>/dev/null; then
  echo "ERROR: Not logged in to GitHub. Run: gh auth login" >&2
  exit 1
fi

echo "✓ Preflight checks passed"
echo ""

# ── SQL admin password ────────────────────────────────────────────────────────

if [[ -n "${AZURE_SQL_ADMIN_PASSWORD:-}" ]]; then
  SQL_ADMIN_PASSWORD="$AZURE_SQL_ADMIN_PASSWORD"
  echo "✓ SQL admin password read from AZURE_SQL_ADMIN_PASSWORD env var"
else
  read -r -s -p "SQL admin password: " SQL_ADMIN_PASSWORD
  echo
fi

# ── Set GitHub Actions secret ─────────────────────────────────────────────────

echo "Setting AZURE_SQL_ADMIN_PASSWORD as a GitHub Actions secret..."
echo "${SQL_ADMIN_PASSWORD}" | gh secret set AZURE_SQL_ADMIN_PASSWORD
echo "✓ GitHub secret set"
echo ""

# ── Register required resource providers ─────────────────────────────────────

echo "Registering required Azure resource providers..."
az provider register --subscription "$SUBSCRIPTION_ID" -n Microsoft.App --wait
az provider register --subscription "$SUBSCRIPTION_ID" -n Microsoft.ContainerRegistry --wait
echo "✓ Resource providers registered"
echo ""

# ── Preview and deploy ───────────────────────────────────────────────────────

echo "Deploying infrastructure stack (this takes ~5-10 minutes)..."
AZURE_SQL_ADMIN_PASSWORD="$SQL_ADMIN_PASSWORD" bash "${SCRIPT_DIR}/deploy.sh" --location "$LOCATION"

echo ""
echo "✓ Infrastructure deployed"
echo ""

# ── Next steps ────────────────────────────────────────────────────────────────

echo "========================================"
echo "Bootstrap complete!"
echo "========================================"
echo ""
echo "Next steps:"
echo "  1. Push a commit to main to trigger the first full deployment:"
echo "     git commit --allow-empty -m 'chore: trigger first container deployment'"
echo "     git push"
echo ""
echo "  2. Watch the pipeline at:"
echo "     https://github.com/$(gh repo view --json nameWithOwner -q .nameWithOwner)/actions"
echo ""
echo "  From now on, all infrastructure changes via PR to infra/** are deployed"
echo "  automatically by infra.yml. All app deploys trigger via push to main."
