#!/usr/bin/env pwsh
<#
.SYNOPSIS
    Deploys all WebProject container infrastructure to Azure using a Deployment Stack.
    Creates/updates the stack-webprojectazureprefix deployment stack at subscription scope,
    which owns rg-webprojectazureprefix and all resources within it.
    Run from the repo root or the infra/ directory.

.PARAMETER Location
    Azure region. Defaults to 'centralus'.

.PARAMETER SqlAdminPassword
    SQL Server administrator password. Prompted securely if not provided.

.PARAMETER WhatIf
    Shows the changes and stops.

.PARAMETER Yes
    Deploys without the confirmation question.

.EXAMPLE
    ./infra/deploy.ps1

.EXAMPLE
    ./infra/deploy.ps1 -WhatIf
#>

[CmdletBinding()]
param(
    [Parameter()]
    [string] $Location = 'centralus',

    [Parameter()]
    [securestring] $SqlAdminPassword,

    [Parameter()]
    [switch] $WhatIf,

    [Parameter()]
    [switch] $Yes
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Hardcoded on purpose: the active az login must never decide where this deploys.
$SubscriptionId = 'your-azure-subscription-id'

function Debug-Log([string] $msg) {
    Write-Host "[DEBUG] $msg" -ForegroundColor DarkGray
}

Debug-Log "PowerShell version : $($PSVersionTable.PSVersion)"
Debug-Log "OS                 : $($PSVersionTable.OS)"
Debug-Log "CWD                : $(Get-Location)"

# Verify az is reachable
$azCmd = Get-Command az -ErrorAction SilentlyContinue
if (-not $azCmd) {
    Write-Error 'az CLI not found in PATH'
    exit 1
}
Debug-Log "az path            : $($azCmd.Source)"
if ($SubscriptionId -notmatch '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$') {
    Write-Error "Set `$SubscriptionId at the top of this script to your Azure subscription ID"
    exit 1
}
az account show --subscription $SubscriptionId --output none
if ($LASTEXITCODE -ne 0) {
    Write-Error "This az login cannot see subscription $SubscriptionId. Run: az login"
    exit 1
}
Debug-Log "az version         :"
az version
Debug-Log "az bicep version   :"
az bicep version

# az.cmd is a batch file; calling it from a PS script goes through an extra
# cmd.exe layer that causes exit 255 on deployment commands. Call Python
# directly instead — PS handles .exe args reliably with no cmd.exe middleman.
$azDir     = Split-Path $azCmd.Source
$pythonExe = Join-Path $azDir '..\python.exe'
if (Test-Path $pythonExe) {
    $azExe    = (Resolve-Path $pythonExe).Path
    $azPrefix = @('-IBm', 'azure.cli')
}
else {
    # Linux and macOS have no python.exe next to az. There, az is not a batch file.
    $azExe    = $azCmd.Source
    $azPrefix = @()
}
Debug-Log "az executable      : $azExe"

if (-not $SqlAdminPassword) {
    $SqlAdminPassword = Read-Host 'SQL admin password' -AsSecureString
}

$plainPassword = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($SqlAdminPassword)
)

Debug-Log "Location           : $Location"
Debug-Log "WhatIf             : $WhatIf"

# Resolve the infra directory regardless of where the script is called from
$scriptDir = Split-Path $MyInvocation.MyCommand.Path
$bicepFile = (Resolve-Path (Join-Path $scriptDir 'main.bicep')).Path
$armFile   = [IO.Path]::ChangeExtension($bicepFile, '.compiled.json')

Debug-Log "main.bicep         : $bicepFile"
Debug-Log "modules/ exists    : $(Test-Path (Join-Path $scriptDir 'modules'))"

# Compile Bicep -> ARM JSON using the working az bicep path.
# az stack sub create invokes the Bicep compiler through a different internal
# lookup that fails on some systems; passing pre-compiled ARM JSON avoids it.
Debug-Log "Compiling          : $bicepFile"
az bicep build --file $bicepFile --outfile $armFile 2>&1
Debug-Log "az bicep build exit: $LASTEXITCODE"
if ($LASTEXITCODE -ne 0) {
    Write-Error 'Bicep compilation failed'
    exit 1
}
Debug-Log "Compiled to        : $armFile"

try {
    $stackName  = 'stack-webprojectazureprefix'
    $parameters = @(
        "location=$Location"
        "staticWebAppLocation=$Location"
        'sqlAdminLogin=sqladmin'
        "sqlAdminPassword=$plainPassword"
    )

    # Keep the images the apps run now: without these parameters main.bicep resets them to the hello-world image.
    # An app that does not exist yet gives no output.
    foreach ($app in @(
        @{ Name = 'app-webprojectazureprefix-api'; Parameter = 'prodContainerImage' }
        @{ Name = 'app-webprojectazureprefix-api-stg'; Parameter = 'stgContainerImage' }
    )) {
        $image = & $azExe @azPrefix containerapp list --subscription $SubscriptionId `
            --query "[?name=='$($app.Name)'].properties.template.containers[0].image" --output tsv
        if ($LASTEXITCODE -ne 0) { throw "Could not read the current image of $($app.Name)" }
        if ($image) { $parameters += "$($app.Parameter)=$image" }
        Debug-Log "$($app.Parameter) : $(if ($image) { $image } else { 'none yet' })"
    }

    # The preview and the deployment must use the same arguments, or the preview is wrong.
    $stackArgs = @(
        '--subscription', $SubscriptionId
        '--location', $Location
        '--template-file', $armFile
        '--parameters'
    ) + $parameters + @(
        '--deny-settings-mode', 'none'
        '--action-on-unmanage', 'deleteAll'
        '--resources-without-delete-support', 'detach' # Key Vault secrets, for example
    )

    Write-Host "Previewing WebProject container infrastructure in subscription $SubscriptionId..." -ForegroundColor Cyan
    # PT3H follows the Azure docs (1 to 3 hours). The CLI 2.90 help says 1 to 30 days: if Azure rejects PT3H, use P1D.
    & $azExe @azPrefix stack-whatif sub create @stackArgs `
        --name "$stackName-$([DateTime]::UtcNow.ToString('yyyyMMddHHmmss'))" `
        --stack-id "/subscriptions/$SubscriptionId/providers/Microsoft.Resources/deploymentStacks/$stackName" `
        --retention-interval PT3H
    if ($LASTEXITCODE -ne 0) { throw "Preview failed with exit code $LASTEXITCODE" }

    if ($WhatIf) { exit 0 }

    if (-not $Yes) {
        $answer = Read-Host "Type 'deploy' to apply these changes to staging and production"
        if ($answer -ne 'deploy') { Write-Host 'Cancelled.'; exit 1 }
    }

    Write-Host 'Deploying WebProject container infrastructure...' -ForegroundColor Cyan
    & $azExe @azPrefix stack sub create @stackArgs --name $stackName --yes --output table
}
finally {
    Remove-Item $armFile -ErrorAction SilentlyContinue
    Debug-Log "Cleaned up         : $armFile"
}

Debug-Log "Exit code          : $LASTEXITCODE"

if ($LASTEXITCODE -ne 0) {
    Write-Error "Deployment failed with exit code $LASTEXITCODE"
    exit $LASTEXITCODE
}

Write-Host 'Deployment complete.' -ForegroundColor Green
