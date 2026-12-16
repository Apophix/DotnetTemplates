<#
.SYNOPSIS
    Runs infra/deploy.sh on Windows, with the bash that Git for Windows installs.

.EXAMPLE
    ./infra/deploy.ps1 <the options of deploy.sh>
#>

$ErrorActionPreference = 'Stop'

# Not "bash" from the PATH: on Windows that can be WSL, which does not have this az login.
$bash = 'bash'
if ($env:OS -eq 'Windows_NT') {
    $git = Get-Command git -ErrorAction SilentlyContinue
    # git.exe is in <Git>\cmd or <Git>\bin; bash.exe is in <Git>\bin.
    if ($git) { $bash = Join-Path (Split-Path (Split-Path $git.Source)) 'bin\bash.exe' }
    if (-not $git -or -not (Test-Path $bash)) {
        Write-Error 'Git Bash not found. Install Git for Windows: https://git-scm.com'
        exit 1
    }
}

& $bash "$($PSScriptRoot -replace '\\', '/')/deploy.sh" @args
exit $LASTEXITCODE
