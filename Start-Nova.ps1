#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [ValidateSet('Check', 'Build', 'Arm')]
    [string] $Mode = 'Check',

    [switch] $Rebuild,

    [string] $AdkRoot = (Join-Path ([Environment]::GetEnvironmentVariable('ProgramFiles(x86)')) `
        'Windows Kits\10\Assessment and Deployment Kit')
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Checks.ps1')
$profilePath = Join-Path $PSScriptRoot 'Profile.json'
$profile = Get-Content -LiteralPath $profilePath -Raw -Encoding UTF8 | ConvertFrom-Json
$systemDisk = Get-NovaSystemDisk -Profile $profile
$mediaDisk = Get-NovaMediaDisk -Profile $profile
$windowsPartition = Get-Partition -DriveLetter $env:SystemDrive.TrimEnd(':')
$packagePartition = Get-Partition -DriveLetter ([IO.Path]::GetPathRoot($PSScriptRoot).Substring(0, 1))
if ($systemDisk.Number -ne $windowsPartition.DiskNumber -or $mediaDisk.Number -ne $packagePartition.DiskNumber) {
    throw 'The package and running Windows must be on their original separate physical disks.'
}

$drivers = Get-NovaDriverPath -PackageRoot $PSScriptRoot
$imagePath = Join-Path $PSScriptRoot $profile.RelativeImagePath
$source = Join-Path $PSScriptRoot "Nova-$($profile.NovaRevision)"
$moduleRoot = Join-Path $source 'src\modules'
$portableAdk = Join-Path $PSScriptRoot 'Microsoft-ADK\Portable-WinPE'
if (-not $PSBoundParameters.ContainsKey('AdkRoot') -and
    -not (Test-Path -LiteralPath (Join-Path $AdkRoot 'Windows Preinstallation Environment\amd64\en-us\winpe.wim')) -and
    (Test-Path -LiteralPath (Join-Path $portableAdk 'Windows Preinstallation Environment\amd64\en-us\winpe.wim'))) {
    $AdkRoot = $portableAdk
}
$winpe = Join-Path $AdkRoot 'Windows Preinstallation Environment\amd64'
$baseWim = Join-Path $winpe 'en-us\winpe.wim'
$sdi = Join-Path $winpe 'Media\Boot\boot.sdi'
$adkDism = Join-Path $portableAdk 'Deployment Tools\amd64\DISM'
$releaseBase = Join-Path $PSScriptRoot 'Nova-Boot-Base'
$releaseWim = Join-Path $releaseBase 'boot.wim'
$releaseSdi = Join-Path $releaseBase 'boot.sdi'
$buildManifest = Join-Path $PSScriptRoot 'Boot.json'
$moduleNames = @('Nova.Logging', 'Nova.Platform', 'Nova.Disk', 'Nova.Imaging', 'Nova.BCD')

$sourceManifest = (Get-Content -LiteralPath (Join-Path $source 'config\hashes.json') -Raw).Trim() | ConvertFrom-Json
foreach ($moduleName in $moduleNames) {
    foreach ($extension in 'psd1', 'psm1') {
        $modulePath = "src/modules/$moduleName/$moduleName.$extension"
        $file = Join-Path $source $modulePath
        if ((Get-NovaFileSHA256 -Path $file) -ne $sourceManifest.files.$modulePath) {
            throw "Nova source file failed verification: $modulePath"
        }
    }
}

$media = if (Test-Path -LiteralPath $imagePath -PathType Leaf) {
    Get-NovaProfessionalImage -ImagePath $imagePath -Profile $profile
}
$adkReady = (Test-Path -LiteralPath $baseWim -PathType Leaf) -and
    (Test-Path -LiteralPath $sdi -PathType Leaf)
$releaseReady = (Test-Path -LiteralPath $releaseWim -PathType Leaf) -and
    (Test-Path -LiteralPath $releaseSdi -PathType Leaf)
[pscustomobject]@{
    SystemDisk = "$($systemDisk.Number) / $($systemDisk.FriendlyName)"
    MediaDisk  = "$($mediaDisk.Number) / $($mediaDisk.FriendlyName)"
    ImageIndex = if ($media) { $media.ImageIndex } else { 'Pending download' }
    Drivers    = 'VMD, Intel Wi-Fi, Realtek Ethernet'
    ADKReady   = $adkReady
    NovaBase   = $releaseReady
    BootBuilt  = Test-Path -LiteralPath $buildManifest -PathType Leaf
}

if ($Mode -eq 'Check') { return }

if ($Mode -eq 'Build') {
    if ((Test-Path -LiteralPath $buildManifest -PathType Leaf) -and -not $Rebuild) {
        throw 'This package already has a prepared boot image.'
    }
    if (-not $adkReady -and -not $releaseReady) {
        throw 'The Nova boot base or the Microsoft ADK with WinPE add-on is required.'
    }
    if (-not (Test-Path -LiteralPath $adkDism -PathType Container)) {
        $adkDism = Join-Path $AdkRoot 'Deployment Tools\amd64\DISM'
    }
    foreach ($name in 'dism.exe', 'WimMountAdkSetupAmd64.exe') {
        $signature = Get-AuthenticodeSignature -LiteralPath (Join-Path $adkDism $name)
        if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Microsoft Corporation') {
            throw "Microsoft ADK signature verification failed: $name"
        }
    }
    if ($releaseReady) {
        if ((Get-NovaFileSHA256 -Path $releaseWim) -ne
            '029d47831527eacfec6252b89263eb3ee4703dea2b3314079d19cf8fd284e83f' -or
            (Get-NovaFileSHA256 -Path $releaseSdi) -ne
            'cd2c00ce027687ce4a8bdc967f26a8ab82f651c9becd703658ba282ec49702bd') {
            throw 'The Nova boot base does not match the published release.'
        }
        $baseWim = $releaseWim
        $sdi = $releaseSdi
    }

    $folder = 'Boot-' + [guid]::NewGuid().ToString('N')
    $output = Join-Path $PSScriptRoot $folder
    $scratch = Join-Path ([IO.Path]::GetTempPath()) ('NovaWinPE-' + [guid]::NewGuid().ToString('N'))
    $mount = Join-Path $scratch 'Mount'
    $bootFiles = Join-Path $output 'Media\Boot'
    $null = New-Item -ItemType Directory -Path $mount, $bootFiles
    $wim = Join-Path $output 'boot.wim'
    $temporaryWim = Join-Path $scratch 'boot.wim'
    $bootSdi = Join-Path $bootFiles 'boot.sdi'
    $dismLog = Join-Path $scratch 'dism.log'
    Copy-Item -LiteralPath $baseWim -Destination $temporaryWim
    Copy-Item -LiteralPath $sdi -Destination $bootSdi
    $null = Mount-WindowsImage -ImagePath $temporaryWim -Index 1 -Path $mount -LogPath $dismLog
    $mounted = $true
    try {
        if (-not $releaseReady) {
            $components = Join-Path $winpe 'WinPE_OCs'
            foreach ($component in 'WMI', 'NetFX', 'Scripting', 'PowerShell', 'StorageWMI', 'DismCmdlets') {
                $cab = Join-Path $components "WinPE-$component.cab"
                $langCab = Join-Path $components "en-us\WinPE-${component}_en-us.cab"
                $null = Add-WindowsPackage -Path $mount -PackagePath $cab -LogPath $dismLog
                $null = Add-WindowsPackage -Path $mount -PackagePath $langCab -LogPath $dismLog
            }
        }
        $system32 = Join-Path $mount 'Windows\System32'
        $psRoot = Join-Path $system32 'WindowsPowerShell\v1.0'
        foreach ($required in 'powershell.exe', 'Modules\Storage\Storage.psd1', 'Modules\Dism\Dism.psd1') {
            if (-not (Test-Path -LiteralPath (Join-Path $psRoot $required) -PathType Leaf)) {
                throw "The boot base is missing $required."
            }
        }
        $payload = Join-Path $mount 'NovaLocal'
        $payloadModules = Join-Path $payload 'Modules'
        $null = New-Item -ItemType Directory -Path $payloadModules
        foreach ($name in 'Checks.ps1', 'Deploy-WinPE.ps1', 'Offline-Oobe.ps1', 'Profile.json') {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $name) -Destination $payload
        }
        Copy-Item -LiteralPath (Join-Path $source 'LICENSE') -Destination $payload
        Copy-Item -LiteralPath $drivers -Destination $payload -Recurse
        Copy-Item -LiteralPath $adkDism -Destination $payload -Recurse
        foreach ($moduleName in $moduleNames) {
            Copy-Item -LiteralPath (Join-Path $moduleRoot $moduleName) -Destination $payloadModules -Recurse
        }
        @(
            '@echo off'
            'wpeinit'
            '%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe -NoProfile -ExecutionPolicy Bypass -File X:\NovaLocal\Deploy-WinPE.ps1'
        ) | Set-Content -LiteralPath (Join-Path $system32 'startnet.cmd') -Encoding ASCII
        @(
            '[LaunchApps]'
            'X:\Windows\System32\cmd.exe, /k X:\Windows\System32\startnet.cmd'
        ) | Set-Content -LiteralPath (Join-Path $system32 'winpeshl.ini') -Encoding ASCII

        $null = Dismount-WindowsImage -Path $mount -Save -LogPath $dismLog
        $mounted = $false
    } finally {
        if ($mounted) {
            Dismount-WindowsImage -Path $mount -Discard -LogPath $dismLog -ErrorAction Continue | Out-Null
        }
        Copy-Item -LiteralPath $dismLog -Destination $output -ErrorAction Continue
    }
    Copy-Item -LiteralPath $temporaryWim -Destination $wim

    $pendingManifest = Join-Path $output 'Boot.checked.json'
    [pscustomobject]@{
        Folder = $folder
        WimSHA256 = Get-NovaFileSHA256 -Path $wim
        SdiSHA256 = Get-NovaFileSHA256 -Path $bootSdi
        ProfileSHA256 = Get-NovaFileSHA256 -Path $profilePath
    } | ConvertTo-Json | Set-Content -LiteralPath $pendingManifest -Encoding UTF8
    if (Test-Path -LiteralPath $buildManifest -PathType Leaf) {
        [IO.File]::Replace($pendingManifest, $buildManifest, (Join-Path $output 'PreviousBoot.json'))
    } else {
        Move-Item -LiteralPath $pendingManifest -Destination $buildManifest
    }
    Write-Host "Boot image created at $wim. Check or Arm can now be run." -ForegroundColor Green
    return
}

if (-not $media) { throw 'Finish downloading and verifying the Windows image first.' }
$build = Get-Content -LiteralPath $buildManifest -Raw -Encoding UTF8 | ConvertFrom-Json
if ($build.Folder -notmatch '^Boot-[0-9a-f]{32}$') { throw 'Invalid boot build path.' }
$output = Join-Path $PSScriptRoot $build.Folder
$mediaFolder = Join-Path $output 'Media'
$wim = Join-Path $output 'boot.wim'
if ((Get-NovaFileSHA256 -Path $wim) -ne $build.WimSHA256 -or
    (Get-NovaFileSHA256 -Path (Join-Path $mediaFolder 'Boot\boot.sdi')) -ne $build.SdiSHA256 -or
    (Get-NovaFileSHA256 -Path $profilePath) -ne $build.ProfileSHA256) {
    throw 'The prepared boot files or profile have changed.'
}
if ((Read-Host 'Type ARM-NOVA to schedule a one-time boot to the installer') -cne 'ARM-NOVA') { return }

$env:PSModulePath = "$moduleRoot;$env:PSModulePath"
Import-Module Nova.BCD -ErrorAction Stop
$bcdBackup = Join-Path $output ('BCD-' + (Get-Date -Format 'yyyyMMdd-HHmmss-fff') + '.bak')
& bcdedit.exe /export $bcdBackup | Out-Host
if ($LASTEXITCODE -ne 0) { throw 'Could not back up the BCD store.' }
$null = New-BCDRamdiskEntry -BootWim $wim -MediaDir $mediaFolder -RamdiskDir (Join-Path $output 'Ramdisk')
Write-Host 'The next restart will enter WinPE and ask for the disk-erasure confirmation.'
