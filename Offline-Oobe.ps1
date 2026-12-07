function Read-NovaLocalPassword {
    Write-Host 'Set the password for the new Windows local administrator, LocalUser.'
    Write-Host 'Use 8 to 127 printable ASCII characters without spaces.'
    while ($true) {
        $password = Read-Host 'New password' -AsSecureString
        $confirmation = Read-Host 'Re-enter password' -AsSecureString
        $first = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
        $second = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($confirmation)
        try {
            $value = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($first)
            $repeated = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($second)
            $valid = $value -cmatch '\A[!-~]{8,127}\z' -and
                [string]::Equals($value, $repeated, [StringComparison]::Ordinal)
        } finally {
            $value = $null
            $repeated = $null
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($first)
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($second)
            $confirmation.Dispose()
        }
        if ($valid) { return $password }
        $password.Dispose()
        Write-Warning 'The passwords did not match or do not meet the length and character requirement.'
    }
}

function New-NovaOfflineAnswer {
    param([Parameter(Mandatory)] [securestring] $Password)

    $pointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Password)
    try {
        $value = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
        if ($value -cnotmatch '\A[!-~]{8,127}\z') {
            throw 'The local account password does not meet the length and character requirement.'
        }
        # Windows SIM represents a hidden LocalAccount password as UTF-16LE text
        # with the element name appended, then encoded in Base64.
        $bytes = [Text.Encoding]::Unicode.GetBytes($value + 'Password')
        try {
            $encoded = [Convert]::ToBase64String($bytes)
        } finally {
            [Array]::Clear($bytes, 0, $bytes.Length)
        }
    } finally {
        $value = $null
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
    }

    return [xml] @"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <InputLocale>zh-CN</InputLocale>
      <SystemLocale>zh-CN</SystemLocale>
      <UILanguage>zh-CN</UILanguage>
      <UserLocale>zh-CN</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <OOBE>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <LocalAccounts>
          <LocalAccount wcm:action="add">
            <Password>
              <Value>$encoded</Value>
              <PlainText>false</PlainText>
            </Password>
            <DisplayName>LocalUser</DisplayName>
            <Group>Administrators</Group>
            <Name>LocalUser</Name>
          </LocalAccount>
        </LocalAccounts>
      </UserAccounts>
    </component>
  </settings>
</unattend>
"@
}

function Write-NovaOfflineAnswer {
    param(
        [Parameter(Mandatory)] [string] $WindowsPath,
        [Parameter(Mandatory)] [xml] $Answer
    )

    $systemHive = Join-Path $WindowsPath 'System32\config\SYSTEM'
    if (-not (Test-Path -LiteralPath $systemHive -PathType Leaf)) {
        throw 'The Windows image must be applied before writing the OOBE answer file.'
    }
    $panther = Join-Path $WindowsPath 'Panther'
    $null = [IO.Directory]::CreateDirectory($panther)
    $answerPath = Join-Path $panther 'Unattend.xml'
    if (Test-Path -LiteralPath $answerPath -PathType Leaf) {
        throw 'The applied Windows image already contains an answer file.'
    }
    $file = New-Item -ItemType File -Path $answerPath
    $security = $file.GetAccessControl()
    $security.SetAccessRuleProtection($true, $false)
    foreach ($sid in 'S-1-5-18', 'S-1-5-32-544') {
        $identity = [Security.Principal.SecurityIdentifier]::new($sid)
        $permission = [Security.AccessControl.FileSystemAccessRule]::new($identity, 'FullControl', 'Allow')
        $security.SetAccessRule($permission)
    }
    $file.SetAccessControl($security)
    $Answer.Save($answerPath)
}
