Set-StrictMode -Version Latest

function Get-NovaFileSHA256 {
    param([Parameter(Mandatory)] [string] $Path)

    $file = Get-Item -LiteralPath $Path -ErrorAction Stop
    $stream = [IO.File]::OpenRead($file.FullName)
    try {
        $algorithm = [Security.Cryptography.SHA256]::Create()
        try {
            return [BitConverter]::ToString($algorithm.ComputeHash($stream)).Replace('-', '')
        } finally {
            $algorithm.Dispose()
        }
    } finally {
        $stream.Dispose()
    }
}

function Get-NovaSystemDisk {
    param([Parameter(Mandatory)] $Profile)

    $matched = @(Get-Disk | Where-Object {
        $_.PartitionStyle -eq 'GPT' -and $_.Guid -and
        [guid]$_.Guid -eq [guid]$Profile.SystemDiskGuid -and
        [long]$_.Size -eq [long]$Profile.SystemDiskBytes
    })
    if ($matched.Count -ne 1 -or $matched[0].IsOffline -or $matched[0].IsReadOnly) {
        throw 'The expected Samsung system disk was not found online and writable.'
    }
    return $matched[0]
}

function Get-NovaMediaDisk {
    param([Parameter(Mandatory)] $Profile)

    $matched = @(Get-Disk | Where-Object {
        $_.PartitionStyle -eq 'MBR' -and
        [uint32]$_.Signature -eq [uint32]$Profile.MediaDiskSignature -and
        [long]$_.Size -eq [long]$Profile.MediaDiskBytes
    })
    if ($matched.Count -ne 1 -or $matched[0].IsOffline) {
        throw 'The expected ZHITAI media disk was not found online.'
    }
    return $matched[0]
}

function Get-NovaProfessionalImage {
    param(
        [Parameter(Mandatory)] [string] $ImagePath,
        [Parameter(Mandatory)] $Profile
    )

    $image = Get-Item -LiteralPath $ImagePath -ErrorAction Stop
    if ($image.Length -ne [long]$Profile.ImageBytes) {
        throw 'The image length does not match the Microsoft media catalog.'
    }
    if ((Get-NovaFileSHA256 -Path $image.FullName) -ne $Profile.ImageSHA256) {
        throw 'The image SHA-256 does not match the Microsoft media catalog.'
    }

    $details = Get-WindowsImage -ImagePath $image.FullName -Index $Profile.ImageIndex
    if ($details.EditionId -ne 'Professional' -or [int]$details.Architecture -ne 9 -or
        ([version]$details.Version).Build -ne 26300 -or $details.Languages -notcontains 'zh-CN') {
        throw 'The image index is not Windows 11 26H2 Professional x64 Simplified Chinese.'
    }
    return $details
}

function Get-NovaDriverPath {
    param([Parameter(Mandatory)] [string] $PackageRoot)

    $driverRoot = Join-Path $PackageRoot 'Drivers'
    $required = @(
        @{ Folder = 'Intel-RST-VMD'; Name = 'iastorvd.inf' }
        @{ Folder = 'Intel-AX211-WiFi'; Name = 'netwtw6e.inf' }
        @{ Folder = 'Realtek-Ethernet'; Name = 'rt68cx21x64.inf' }
    )
    foreach ($driver in $required) {
        $path = Join-Path $driverRoot $driver.Folder
        if (@(Get-ChildItem -LiteralPath $path -Recurse -File -Filter $driver.Name).Count -ne 1) {
            throw "The required driver INF was not found: $($driver.Name)"
        }
    }
    return $driverRoot
}
