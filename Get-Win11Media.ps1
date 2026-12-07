#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Checks.ps1')
$profile = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Profile.json') -Raw -Encoding UTF8 |
    ConvertFrom-Json
$image = Join-Path $PSScriptRoot $profile.RelativeImagePath
if (Test-Path -LiteralPath $image -PathType Leaf) {
    Get-NovaProfessionalImage -ImagePath $image -Profile $profile
    return
}

$directory = Split-Path $image -Parent
$temporaryName = (Split-Path $image -Leaf) + '.aria-part'
$temporary = Join-Path $directory $temporaryName
$null = New-Item -ItemType Directory -Path $directory -Force
$downloader = Get-Command aria2c.exe -ErrorAction Stop
foreach ($attempt in 1..4) {
    & $downloader.Path "--dir=$directory" "--out=$temporaryName" --continue=true --split=8 `
        --max-connection-per-server=8 --min-split-size=8M --file-allocation=none --max-tries=5 `
        --retry-wait=3 --timeout=45 --auto-file-renaming=false --check-integrity=true `
        --summary-interval=20 --show-console-readout=false --enable-color=false `
        '--header=Cache-Control: no-cache' "--checksum=sha-256=$($profile.ImageSHA256)" $profile.ImageUrl
    $downloadStatus = $LASTEXITCODE
    if ($downloadStatus -eq 0) { break }
    if ($downloadStatus -notin 2, 3, 5, 6, 19, 21, 22, 29 -or $attempt -eq 4) {
        throw "aria2 returned exit code $downloadStatus. Run this command again to resume."
    }
    Start-Sleep -Seconds 3
}

if ((Get-Item -LiteralPath $temporary).Length -ne [long]$profile.ImageBytes -or
    (Get-NovaFileSHA256 -Path $temporary) -ne $profile.ImageSHA256) {
    throw 'The partial download did not pass size and SHA-256 verification.'
}
Move-Item -LiteralPath $temporary -Destination $image
$info = Get-NovaProfessionalImage -ImagePath $image -Profile $profile
$info | Select-Object ImageIndex, ImageName, EditionId, Architecture, Version, Languages
