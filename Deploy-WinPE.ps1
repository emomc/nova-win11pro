#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
try {
    if ($env:SystemDrive -ne 'X:' -or
        -not (Test-Path -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT')) {
        throw 'Run this script only from the prepared WinPE image.'
    }

    . (Join-Path $PSScriptRoot 'Checks.ps1')
    . (Join-Path $PSScriptRoot 'Offline-Oobe.ps1')
    $profile = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Profile.json') -Raw -Encoding UTF8 |
        ConvertFrom-Json
    $modules = Join-Path $PSScriptRoot 'Modules'
    $env:PSModulePath = "$modules;$env:PSModulePath"
    Import-Module Nova.Disk, Nova.Imaging -ErrorAction Stop
    if ((Get-FirmwareType) -ne 'UEFI') {
        throw 'The recovery environment did not boot in UEFI mode.'
    }

    $bootDrivers = Get-NovaDriverPath -PackageRoot $PSScriptRoot
    foreach ($inf in Get-ChildItem -LiteralPath $bootDrivers -Recurse -File -Filter '*.inf') {
        & drvload.exe $inf.FullName | Out-Host
        if ($LASTEXITCODE -ne 0) {
            Write-Warning "Could not load $($inf.Name). Both physical disks must still pass the identity checks."
        }
    }
    $systemDisk = Get-NovaSystemDisk -Profile $profile
    $mediaDisk = Get-NovaMediaDisk -Profile $profile
    $packages = @(Get-Partition -DiskNumber $mediaDisk.Number | Where-Object DriveLetter |
        ForEach-Object { Join-Path "$($_.DriveLetter):\" $profile.RelativePackagePath } |
        Where-Object { Test-Path -LiteralPath (Join-Path $_ $profile.RelativeImagePath) -PathType Leaf })
    if ($packages.Count -ne 1) {
        throw 'The verified image was not found on the expected data disk.'
    }
    $imagePath = Join-Path $packages[0] $profile.RelativeImagePath
    $drivers = Get-NovaDriverPath -PackageRoot $packages[0]
    $image = Get-NovaProfessionalImage -ImagePath $imagePath -Profile $profile
    $adk = Join-Path $PSScriptRoot 'DISM'
    $dism = Join-Path $adk 'dism.exe'
    $setupDriver = Join-Path $adk 'WimMountAdkSetupAmd64.exe'
    & $setupDriver /Install
    if ($LASTEXITCODE -ne 0) { throw "ADK driver setup returned $LASTEXITCODE." }
    & $dism /Get-ImageInfo "/ImageFile:$imagePath" "/Index:$($image.ImageIndex)" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw 'The ADK could not open the Professional image.' }
    $osLetter = 'W'
    if (Get-PSDrive -Name $osLetter -ErrorAction SilentlyContinue) {
        throw 'Drive W: is already in use in WinPE.'
    }

    Write-Host "Windows 11 26H2 Pro x64 (zh-CN), image index $($image.ImageIndex)"
    Write-Host "ERASE: Samsung system disk $($systemDisk.Number) ($($systemDisk.FriendlyName))." -ForegroundColor Yellow
    Write-Host "Media: ZHITAI data disk $($mediaDisk.Number)."
    if ((Read-Host 'Type ERASE-SAMSUNG to clear every partition on the Samsung disk') -cne 'ERASE-SAMSUNG') {
        Write-Host 'Cancelled. Use wpeutil reboot to return to Windows.'
        return
    }
    $localPassword = Read-NovaLocalPassword
    try {
        $offlineAnswer = New-NovaOfflineAnswer -Password $localPassword
    } finally {
        $localPassword.Dispose()
    }
    if ((Get-NovaSystemDisk -Profile $profile).Number -ne $systemDisk.Number -or
        (Get-NovaMediaDisk -Profile $profile).Number -ne $mediaDisk.Number) {
        throw 'Disk numbers changed after the last check.'
    }

    $null = Initialize-TargetDisk -DiskNumber $systemDisk.Number -FirmwareType UEFI -OSDriveLetter $osLetter `
        -CreateRecoveryPartition -RecoveryPartitionSize 2GB -Confirm:$false
    $osPartition = Get-Partition -DriveLetter $osLetter
    if ($osPartition.DiskNumber -ne $systemDisk.Number) {
        throw 'The new Windows partition is on an unexpected disk.'
    }
    $osRoot = "${osLetter}:\"
    $scratch = Join-Path $osRoot 'WindowsImageScratch'
    $null = New-Item -ItemType Directory -Path $scratch
    & $dism /Apply-Image "/ImageFile:$imagePath" "/Index:$($image.ImageIndex)" "/ApplyDir:$osRoot" `
        "/ScratchDir:$scratch" /CheckIntegrity | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Applying the Windows image returned $LASTEXITCODE." }
    & $dism "/Image:$osRoot" /Add-Driver "/Driver:$drivers" /Recurse "/ScratchDir:$scratch" | Out-Host
    if ($LASTEXITCODE -ne 0) { throw "Adding the offline drivers returned $LASTEXITCODE." }
    Write-NovaOfflineAnswer -WindowsPath (Join-Path $osRoot 'Windows') -Answer $offlineAnswer
    $offlineAnswer = $null
    Set-Bootloader -OSDriveLetter $osLetter -FirmwareType UEFI -DiskNumber $systemDisk.Number

    try {
        $recovery = Get-Partition -DiskNumber $systemDisk.Number |
            Where-Object GptType -eq '{de94bba4-06d1-4d40-a16a-bfd50179d6ac}'
        if (@($recovery).Count -ne 1) { throw 'A single Windows recovery partition was not found.' }
        $partition = @{ DiskNumber = $systemDisk.Number; PartitionNumber = $recovery.PartitionNumber }
        if (-not $recovery.DriveLetter) {
            Add-PartitionAccessPath @partition -AssignDriveLetter
            $recovery = Get-Partition @partition
        }
        $recoveryDrive = "$($recovery.DriveLetter):\"
        try {
            $recoveryPath = Join-Path $recoveryDrive 'Recovery\WindowsRE'
            $null = New-Item -ItemType Directory -Path $recoveryPath -Force
            $windowsRE = Join-Path $osRoot 'Windows\System32\Recovery\winre.wim'
            Copy-Item -LiteralPath $windowsRE -Destination $recoveryPath -Force
            $reagent = Join-Path $osRoot 'Windows\System32\reagentc.exe'
            & $reagent /setreimage /path $recoveryPath /target (Join-Path $osRoot 'Windows')
            if ($LASTEXITCODE -ne 0) { throw "ReAgentC returned $LASTEXITCODE." }
        } finally {
            Remove-PartitionAccessPath @partition -AccessPath $recoveryDrive
            Set-Partition @partition -NoDefaultDriveLetter $true
        }
    } catch {
        Write-Warning "Windows is installed. Check WinRE after setup: $($_.Exception.Message)"
    }

    Write-Host 'Windows was installed. Continue to Windows first-time setup.' -ForegroundColor Green
    & wpeutil.exe reboot
} catch {
    Write-Host $_.Exception.Message -ForegroundColor Red
    Write-Host 'Deployment stopped. The console is still available.'
    exit 1
}
