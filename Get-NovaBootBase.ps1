#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Checks.ps1')
$basePath = Join-Path $PSScriptRoot 'Nova-Boot-Base'
$null = New-Item -ItemType Directory -Path $basePath -Force
$assets = @(
    @{ Name = 'boot.sdi'; Bytes = 3170304; SHA256 = 'cd2c00ce027687ce4a8bdc967f26a8ab82f651c9becd703658ba282ec49702bd' }
    @{ Name = 'boot.wim'; Bytes = 668601391; SHA256 = '029d47831527eacfec6252b89263eb3ee4703dea2b3314079d19cf8fd284e83f' }
)
foreach ($asset in $assets) {
    $path = Join-Path $basePath $asset.Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        $pending = $path + '.pending'
        if (-not (Test-Path -LiteralPath $pending -PathType Leaf)) {
            if ($asset.Name -eq 'boot.wim') {
                python.exe (Join-Path $PSScriptRoot 'Download-NovaWim.py') $pending
            } else {
                $uri = 'https://github.com/araduti/Nova/releases/download/boot-image/' + $asset.Name
                curl.exe --fail --silent --show-error --location --retry 3 --output $pending $uri
            }
            if ($LASTEXITCODE -ne 0) { throw "Nova boot-base transfer returned $LASTEXITCODE." }
        }
        if ((Get-Item -LiteralPath $pending).Length -ne $asset.Bytes -or
            (Get-NovaFileSHA256 -Path $pending) -ne $asset.SHA256) {
            throw "The downloaded base failed verification: $($asset.Name)"
        }
        Move-Item -LiteralPath $pending -Destination $path
    }
    if ((Get-Item -LiteralPath $path).Length -ne $asset.Bytes -or
        (Get-NovaFileSHA256 -Path $path) -ne $asset.SHA256) {
        throw "The base failed verification: $($asset.Name)"
    }
}

if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'Boot.json') -PathType Leaf)) {
    & (Join-Path $PSScriptRoot 'Start-Nova.ps1') -Mode Build
}
