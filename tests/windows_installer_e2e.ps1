#Requires -Version 7.0
<#
.SYNOPSIS
    Real end-to-end lifecycle regression for the XenTerm per-machine Windows MSI.

.DESCRIPTION
    Installs two real MSIs built from packaging/windows/main.wxs (an older v1 and
    a newer v2) on a disposable runner and verifies the installer contract that
    unit tests cannot reach: the MSI feature tree, the registry-recorded install
    directory, Add/Remove Programs registration, Change/Repair, the PATH entry
    ownership guard and uninstall cleanup.

    Covered scenarios:
      1. Default install with every optional feature selected (custom install
         directory containing spaces and non-ASCII characters): shortcuts,
         their targets, PATH entry, registry install state and ARP data are all
         derived from the registry / shell-known folders, never hardcoded.
      2. Silent feature selection: a maintenance REMOVE=DesktopIntegration
         hides only the desktop shortcut, and a first install with
         ADDLOCAL=MainProgram installs no optional integration at all.
      3. Repair (msiexec /fomus {ProductCode}) restores a deleted executable
         and Start menu shortcut without re-enabling the user's opt-out and
         without duplicating the PATH entry.
      4. Major upgrade v1 -> v2 keeps the custom install directory and the
         migrated feature selection; Add/Remove Programs keeps exactly one
         entry whose DisplayVersion is the v2 product version. A v2 upgrade
         over a v1 install that has no stable registry key (pre-0.8 MSI)
         still recovers the directory from the old ARP InstallLocation.
      5. Silent uninstall removes the install directory, the shortcuts, the
         installer-owned PATH entry and the ARP entry, but keeps an unrelated
         machine PATH sentinel and pre-existing %APPDATA%\xenterm\XenTerm user data.
      6. PATH ownership: when the install directory is already on the machine
         PATH before install, the installer neither duplicates, claims nor
         removes that entry.
      7. ARP registration: DisplayName, DisplayVersion and InstallLocation are
         readable and ARPNOMODIFY/ARPNOREPAIR are not set, so Change and
         Repair remain available from Apps & features.

    SAFETY - READ BEFORE RUNNING:
      This script installs and uninstalls a per-machine application, writes to
      HKEY_LOCAL_MACHINE and rewrites the machine PATH (restored in a finally
      block). It refuses to run unless it is executed on a disposable,
      GitHub-hosted Windows runner under an elevated process. Never run it on a
      developer or production machine: it would replace an existing XenTerm
      installation and briefly modify the machine PATH.

    The script exits non-zero on any failure and prints the tail of the failing
    MSI log. MSI logs are kept under $env:RUNNER_TEMP\xenterm-msi-e2e-<id>\logs
    on failure (and with -KeepLogs on success), which the CI job uploads as an
    artifact.

.PARAMETER MsiV1
    Absolute path to the older XenTerm MSI (the upgrade source).

.PARAMETER MsiV2
    Absolute path to the newer XenTerm MSI (the upgrade target).

.PARAMETER KeepLogs
    Keep the MSI logs on success. Logs are always kept on failure.

.EXAMPLE
    pwsh tests/windows_installer_e2e.ps1 `
        -MsiV1 'D:\a\_temp\dist\xenterm-v0.0.1-windows-x86_64.msi' `
        -MsiV2 'D:\a\_temp\dist\xenterm-v0.0.2-windows-x86_64.msi'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0, HelpMessage = 'Absolute path of the older XenTerm MSI (v1).')]
    [string] $MsiV1,

    [Parameter(Mandatory = $true, Position = 1, HelpMessage = 'Absolute path of the newer XenTerm MSI (v2).')]
    [string] $MsiV2,

    [switch] $KeepLogs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------------------
# Contract constants (keep in sync with packaging/windows/main.wxs and
# packaging/windows/installer_actions.c; no absolute path or product code is
# hardcoded anywhere in this script).
# ---------------------------------------------------------------------------
$script:ProductDisplayName = 'XenTerm'
$script:XenTermRegistryKey = 'SOFTWARE\XenTerm'
$script:EnvironmentRegistryKey = 'SYSTEM\CurrentControlSet\Control\Session Manager\Environment'
$script:InstallerOwnedPathValue = 'CommandLinePath'

# ---------------------------------------------------------------------------
# Script-scope state shared with the helper functions below.
# ---------------------------------------------------------------------------
$script:Succeeded = $false
$script:LoggedMsiFailure = $false
$script:MsiLogSerial = 0
$script:KnownProductCodes = [System.Collections.Generic.List[string]]::new()
$script:KeepLogs = [bool]$KeepLogs
$script:OriginalPathState = $null

# ---------------------------------------------------------------------------
# Small assertion / logging helpers.
# ---------------------------------------------------------------------------
function Write-Phase {
    param([Parameter(Mandatory = $true)][string] $Message)
    Write-Host ''
    Write-Host "=== $Message ==="
}

function Assert-Condition {
    param(
        [Parameter(Mandatory = $true)][bool] $Condition,
        [Parameter(Mandatory = $true)][string] $Message
    )
    if (-not $Condition) { throw $Message }
}

# Case-insensitive path comparison with a trailing separator normalisation, so
# 'D:\Apps\XenTerm' and 'd:\apps\xenterm\' compare equal.
function Test-SamePath {
    param([string] $Left, [string] $Right)
    if ([string]::IsNullOrEmpty($Left) -or [string]::IsNullOrEmpty($Right)) { return $false }
    return [string]::Equals($Left.TrimEnd('\'), $Right.TrimEnd('\'), [System.StringComparison]::OrdinalIgnoreCase)
}

# ---------------------------------------------------------------------------
# Registry helpers (64-bit view; the MSI components are Win64="yes").
# ---------------------------------------------------------------------------
function Get-XenTermRegistryValue {
    param([Parameter(Mandatory = $true)][string] $Name)
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
        [Microsoft.Win32.RegistryHive]::LocalMachine,
        [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $baseKey.OpenSubKey($script:XenTermRegistryKey)
        if ($null -eq $key) { return $null }
        try {
            return $key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        } finally {
            $key.Close()
        }
    } finally {
        $baseKey.Close()
    }
}

# Reads the machine PATH exactly as stored (REG_EXPAND_SZ kept unexpanded) and
# remembers its registry value kind so it can be restored byte-for-byte.
function Get-MachinePathState {
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
        [Microsoft.Win32.RegistryHive]::LocalMachine,
        [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $baseKey.OpenSubKey($script:EnvironmentRegistryKey)
        Assert-Condition -Condition ($null -ne $key) -Message "cannot open the machine environment registry key '$($script:EnvironmentRegistryKey)'"
        try {
            $value = $key.GetValue('Path', $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
            Assert-Condition -Condition ($null -ne $value) -Message 'the machine PATH registry value is missing'
            return [pscustomobject]@{
                Value = [string]$value
                Kind  = $key.GetValueKind('Path')
            }
        } finally {
            $key.Close()
        }
    } finally {
        $baseKey.Close()
    }
}

function Set-MachinePathValue {
    param(
        [Parameter(Mandatory = $true)][string] $Value,
        [Parameter(Mandatory = $true)][Microsoft.Win32.RegistryValueKind] $Kind
    )
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
        [Microsoft.Win32.RegistryHive]::LocalMachine,
        [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $baseKey.OpenSubKey($script:EnvironmentRegistryKey, $true)
        Assert-Condition -Condition ($null -ne $key) -Message "cannot open the machine environment registry key for writing: '$($script:EnvironmentRegistryKey)'"
        try {
            # Keep the original REG_EXPAND_SZ kind; expanding the value here
            # would rewrite unrelated entries such as %SystemRoot%.
            $key.SetValue('Path', $Value, $Kind)
        } finally {
            $key.Close()
        }
    } finally {
        $baseKey.Close()
    }
}

function Get-MachinePathEntries {
    $state = Get-MachinePathState
    if ([string]::IsNullOrEmpty($state.Value)) { return @() }
    $entries = foreach ($entry in ($state.Value -split ';')) {
        $trimmed = $entry.Trim()
        if ($trimmed.Length -eq 0) { continue }
        $trimmed.TrimEnd('\')
    }
    return @($entries)
}

# Number of machine PATH entries naming $Directory (trimmed, case-insensitive).
function Get-PathEntryCount {
    param([Parameter(Mandatory = $true)][string] $Directory)
    $normalized = $Directory.TrimEnd('\')
    $count = 0
    foreach ($entry in @(Get-MachinePathEntries)) {
        if ([string]::Equals($entry, $normalized, [System.StringComparison]::OrdinalIgnoreCase)) { $count++ }
    }
    return $count
}

function Assert-PathState {
    param(
        [Parameter(Mandatory = $true)][string] $Directory,
        [Parameter(Mandatory = $true)][int] $ExpectedCount,
        [Parameter(Mandatory = $true)][string] $Context
    )
    $entries = @(Get-MachinePathEntries)
    $normalized = $Directory.TrimEnd('\')
    $count = @($entries | Where-Object { [string]::Equals($_, $normalized, [System.StringComparison]::OrdinalIgnoreCase) }).Count
    $sentinelText = $script:Sentinel.TrimEnd('\')
    $sentinelCount = @($entries | Where-Object { [string]::Equals($_, $sentinelText, [System.StringComparison]::OrdinalIgnoreCase) }).Count
    if ($count -ne $ExpectedCount) {
        throw "$Context`: expected $ExpectedCount machine PATH entry/entries equal to '$Directory', found $count. Machine PATH: $($entries -join ' | ')"
    }
    if ($sentinelCount -ne 1) {
        throw "$Context`: the unrelated sentinel PATH entry '$($script:Sentinel)' must be present exactly once, found $sentinelCount. Machine PATH: $($entries -join ' | ')"
    }
    Write-Host "  PATH OK: '$Directory' entries=$count (expected $ExpectedCount); sentinel preserved"
}

# ---------------------------------------------------------------------------
# Add/Remove Programs helpers. The Uninstall subkey name is the ProductCode,
# so no product code ever has to be hardcoded or parsed out of the MSI.
# ---------------------------------------------------------------------------
function Get-ArpEntries {
    $roots = @(
        'SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
        'SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
    )
    $entries = [System.Collections.Generic.List[object]]::new()
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
        [Microsoft.Win32.RegistryHive]::LocalMachine,
        [Microsoft.Win32.RegistryView]::Registry64)
    try {
        foreach ($root in $roots) {
            $rootKey = $baseKey.OpenSubKey($root)
            if ($null -eq $rootKey) { continue }
            try {
                foreach ($subName in $rootKey.GetSubKeyNames()) {
                    $subKey = $rootKey.OpenSubKey($subName)
                    if ($null -eq $subKey) { continue }
                    try {
                        $displayName = $subKey.GetValue('DisplayName', $null)
                        if ([string]::IsNullOrEmpty([string]$displayName)) { continue }
                        if (-not [string]::Equals([string]$displayName, $script:ProductDisplayName, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
                        $entries.Add([pscustomobject]@{
                            ProductCode     = [string]$subName
                            DisplayName     = [string]$displayName
                            DisplayVersion  = [string]$subKey.GetValue('DisplayVersion', '')
                            InstallLocation = [string]$subKey.GetValue('InstallLocation', '')
                            NoModify        = $subKey.GetValue('NoModify', $null)
                            NoRepair        = $subKey.GetValue('NoRepair', $null)
                        })
                    } finally {
                        $subKey.Close()
                    }
                }
            } finally {
                $rootKey.Close()
            }
        }
    } finally {
        $baseKey.Close()
    }
    return @($entries.ToArray())
}

function Assert-ArpState {
    param(
        [Parameter(Mandatory = $true)][int] $ExpectedCount,
        [Parameter(Mandatory = $true)][string] $Context,
        [string] $ExpectedVersion = '',
        [string] $ExpectedInstallLocation = ''
    )
    $entries = @(Get-ArpEntries)
    if ($entries.Count -ne $ExpectedCount) {
        $codes = @($entries | ForEach-Object { $_.ProductCode }) -join ', '
        throw "$Context`: expected $ExpectedCount '$($script:ProductDisplayName)' Add/Remove Programs entry/entries, found $($entries.Count) [$codes]"
    }
    if ($ExpectedCount -eq 0) {
        Write-Host '  ARP OK: no XenTerm Add/Remove Programs entry remains'
        return @()
    }
    $entry = $entries[0]
    if (-not [string]::Equals($entry.DisplayName, $script:ProductDisplayName, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "$Context`: ARP DisplayName is '$($entry.DisplayName)', expected '$($script:ProductDisplayName)'"
    }
    if (-not [string]::IsNullOrEmpty($ExpectedVersion) -and -not [string]::Equals($entry.DisplayVersion, $ExpectedVersion, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "$Context`: ARP DisplayVersion is '$($entry.DisplayVersion)', expected '$ExpectedVersion'"
    }
    if (-not [string]::IsNullOrEmpty($ExpectedInstallLocation)) {
        if ([string]::IsNullOrEmpty($entry.InstallLocation)) {
            throw "$Context`: ARP InstallLocation is not readable (expected '$ExpectedInstallLocation')"
        }
        if (-not (Test-SamePath $entry.InstallLocation $ExpectedInstallLocation)) {
            throw "$Context`: ARP InstallLocation is '$($entry.InstallLocation)', expected '$ExpectedInstallLocation'"
        }
    }
    if ($null -ne $entry.NoModify) {
        throw "$Context`: ARP sets ARPNOMODIFY (NoModify=$($entry.NoModify)); the Change button would be hidden"
    }
    if ($null -ne $entry.NoRepair) {
        throw "$Context`: ARP sets ARPNOREPAIR (NoRepair=$($entry.NoRepair)); the Repair button would be hidden"
    }
    Write-Host "  ARP OK: DisplayName='$($entry.DisplayName)' DisplayVersion='$($entry.DisplayVersion)' InstallLocation='$($entry.InstallLocation)' (Change/Repair available)"
    return $entries
}

# ---------------------------------------------------------------------------
# XenTerm install-state registry contract and shortcut helpers.
# ---------------------------------------------------------------------------
function Assert-XenTermRegistryState {
    param(
        [Parameter(Mandatory = $true)][string] $Context,
        [Parameter(Mandatory = $true)][string] $ExpectedInstallLocation,
        [string] $ExpectedVersion = '',
        [switch] $OwnsPath,
        [switch] $DoesNotOwnPath
    )
    Assert-Condition -Condition (-not ($OwnsPath -and $DoesNotOwnPath)) -Message 'internal error: both -OwnsPath and -DoesNotOwnPath were set'
    $location = Get-XenTermRegistryValue -Name 'InstallLocation'
    if ($null -eq $location -or [string]::IsNullOrEmpty([string]$location)) {
        throw "$Context`: HKLM\$($script:XenTermRegistryKey) InstallLocation is not readable"
    }
    if (-not (Test-SamePath ([string]$location) $ExpectedInstallLocation)) {
        throw "$Context`: HKLM\$($script:XenTermRegistryKey) InstallLocation is '$location', expected '$ExpectedInstallLocation'"
    }
    $version = Get-XenTermRegistryValue -Name 'Version'
    if ($null -eq $version -or [string]::IsNullOrEmpty([string]$version)) {
        throw "$Context`: HKLM\$($script:XenTermRegistryKey) Version is not readable"
    }
    if (-not [string]::IsNullOrEmpty($ExpectedVersion) -and -not [string]::Equals([string]$version, $ExpectedVersion, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw "$Context`: HKLM\$($script:XenTermRegistryKey) Version is '$version', expected '$ExpectedVersion'"
    }
    $owned = Get-XenTermRegistryValue -Name $script:InstallerOwnedPathValue
    if ($OwnsPath) {
        if ($null -eq $owned -or [int]$owned -ne 1) {
            throw "$Context`: HKLM\$($script:XenTermRegistryKey) $($script:InstallerOwnedPathValue) should record PATH ownership (1), found '$owned'"
        }
    } elseif ($DoesNotOwnPath) {
        if ($null -ne $owned) {
            throw "$Context`: HKLM\$($script:XenTermRegistryKey) $($script:InstallerOwnedPathValue) must be absent because the installer does not own this PATH entry, found '$owned'"
        }
    }
    Write-Host "  Registry OK: InstallLocation='$location' Version='$version'"
}

function Remove-XenTermRegistryValue {
    param([Parameter(Mandatory = $true)][string] $Name)
    $baseKey = [Microsoft.Win32.RegistryKey]::OpenBaseKey(
        [Microsoft.Win32.RegistryHive]::LocalMachine,
        [Microsoft.Win32.RegistryView]::Registry64)
    try {
        $key = $baseKey.OpenSubKey($script:XenTermRegistryKey, $true)
        Assert-Condition -Condition ($null -ne $key) -Message "cannot open HKLM\$($script:XenTermRegistryKey) for writing"
        try {
            $key.DeleteValue($Name, $false)
        } finally {
            $key.Close()
        }
    } finally {
        $baseKey.Close()
    }
}

function Assert-XenTermRegistryCleared {
    param([Parameter(Mandatory = $true)][string] $Context)
    foreach ($name in @('InstallLocation', 'Version', $script:InstallerOwnedPathValue)) {
        $value = Get-XenTermRegistryValue -Name $name
        if ($null -ne $value) {
            throw "$Context`: HKLM\$($script:XenTermRegistryKey) $name survived uninstall ('$value')"
        }
    }
    Write-Host "  Registry OK: HKLM\$($script:XenTermRegistryKey) install state removed"
}

# Reads a .lnk target through Unicode-capable APIs. WScript.Shell replaces
# non-ANSI characters in the target with '?' (the MSI itself writes Unicode
# shortcuts correctly - the verbose log shows the real path), so it is only a
# last-resort fallback: the shell property system and WMI are tried first.
function Get-ShortcutTarget {
    param([Parameter(Mandatory = $true)][string] $Path)

    $shell = $null
    try {
        $shell = New-Object -ComObject Shell.Application
        $folder = $shell.NameSpace((Split-Path -Parent $Path))
        if ($null -ne $folder) {
            $item = $folder.ParseName((Split-Path -Leaf $Path))
            if ($null -ne $item) {
                $target = [string]$item.ExtendedProperty('System.Link.TargetParsingPath')
                if (-not [string]::IsNullOrWhiteSpace($target)) {
                    return $target
                }
                $link = $item.GetLink()
                if ($null -ne $link) {
                    $target = [string]$link.Target.Path
                    if (-not [string]::IsNullOrWhiteSpace($target)) {
                        return $target
                    }
                }
            }
        }
    } catch {
        Write-Host "  (shell shortcut reader unavailable: $($_.Exception.Message))"
    } finally {
        if ($null -ne $shell) { [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) }
    }

    # Win32_ShortcutFile exposes the parsed target as a Unicode WMI string.
    $escaped = $Path.Replace('\', '\\').Replace("'", "\'")
    try {
        $shortcutFile = Get-CimInstance -ClassName Win32_ShortcutFile -Filter "name = '$escaped'" -ErrorAction Stop
        if ($null -ne $shortcutFile -and -not [string]::IsNullOrWhiteSpace([string]$shortcutFile.Target)) {
            return [string]$shortcutFile.Target
        }
    } catch {
        Write-Host "  (CIM shortcut reader unavailable: $($_.Exception.Message))"
    }

    $wscript = New-Object -ComObject WScript.Shell
    try {
        $shortcut = $wscript.CreateShortcut($Path)
        return [string]$shortcut.TargetPath
    } finally {
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($wscript)
    }
}

function Assert-ShortcutState {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][bool] $ShouldExist,
        [Parameter(Mandatory = $true)][string] $Context,
        [string] $ExpectedTarget = ''
    )
    $exists = Test-Path -LiteralPath $Path -PathType Leaf
    if ($exists -ne $ShouldExist) {
        throw "$Context`: shortcut '$Path' exists=$exists, expected exists=$ShouldExist"
    }
    if (-not $exists) {
        Write-Host "  Shortcut absent OK: '$Path'"
        return
    }
    $target = Get-ShortcutTarget -Path $Path
    if ([string]::IsNullOrWhiteSpace($target)) {
        throw "$Context`: shortcut '$Path' has an empty target"
    }
    if (-not [string]::IsNullOrEmpty($ExpectedTarget) -and -not (Test-SamePath $target $ExpectedTarget)) {
        throw "$Context`: shortcut '$Path' targets '$target', expected '$ExpectedTarget'"
    }
    Write-Host "  Shortcut OK: '$Path' -> '$target'"
}

function Assert-InstallDirState {
    param(
        [Parameter(Mandatory = $true)][string] $Directory,
        [Parameter(Mandatory = $true)][bool] $ShouldExist,
        [Parameter(Mandatory = $true)][string] $Context
    )
    $exists = Test-Path -LiteralPath $Directory -PathType Container
    if ($exists -ne $ShouldExist) {
        throw "$Context`: install directory '$Directory' exists=$exists, expected exists=$ShouldExist"
    }
    if ($ShouldExist) {
        $executable = Join-Path $Directory 'xenterm.exe'
        if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
            throw "$Context`: installed executable is missing: $executable"
        }
        Write-Host "  Install dir OK: '$Directory' contains xenterm.exe"
    } else {
        Write-Host "  Install dir removed OK: '$Directory'"
    }
}

# ---------------------------------------------------------------------------
# MSI helpers: property lookup from the package database and msiexec runner.
# ---------------------------------------------------------------------------
function Get-MsiProperty {
    param(
        [Parameter(Mandatory = $true)][string] $MsiPath,
        [Parameter(Mandatory = $true)][string] $Name
    )
    Assert-Condition -Condition ($Name -match '^[A-Za-z0-9_]+$') -Message "unsupported MSI property name: '$Name'"
    $installer = $null
    $database = $null
    $view = $null
    $record = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $database = $installer.GetType().InvokeMember(
            'OpenDatabase',
            [System.Reflection.BindingFlags]::InvokeMethod,
            $null,
            $installer,
            @($MsiPath, 0))
        $query = "SELECT ``Value`` FROM ``Property`` WHERE ``Property``='$Name'"
        $view = $installer.GetType().InvokeMember(
            'OpenView',
            [System.Reflection.BindingFlags]::InvokeMethod,
            $null,
            $database,
            @($query))
        [void]$view.GetType().InvokeMember(
            'Execute',
            [System.Reflection.BindingFlags]::InvokeMethod,
            $null,
            $view,
            $null)
        $record = $view.GetType().InvokeMember(
            'Fetch',
            [System.Reflection.BindingFlags]::InvokeMethod,
            $null,
            $view,
            $null)
        if ($null -eq $record) { return $null }
        return [string]$record.GetType().InvokeMember(
            'StringData',
            [System.Reflection.BindingFlags]::GetProperty,
            $null,
            $record,
            @(1))
    } finally {
        foreach ($comObject in @($record, $view, $database, $installer)) {
            if ($null -ne $comObject) {
                [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($comObject)
            }
        }
    }
}

# Runs msiexec silently with a verbose log. MSI exit codes 0 and 3010
# (ERROR_SUCCESS_REBOOT_REQUIRED) are accepted; anything else fails the test
# after the tail of the MSI log is printed for debugging.
function Invoke-Msi {
    param(
        [Parameter(Mandatory = $true)][string[]] $Arguments,
        [Parameter(Mandatory = $true)][string] $Name
    )
    $script:MsiLogSerial++
    $log = Join-Path $script:LogDir ('{0:d2}-{1}-{2}.log' -f $script:MsiLogSerial, $Name, [guid]::NewGuid().ToString('N').Substring(0, 8))
    $msiArguments = @($Arguments) + @('/qn', '/norestart', '/l*v', "`"$log`"")
    Write-Host "  msiexec $($Arguments -join ' ')  (log: $log)"
    $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList $msiArguments -Wait -PassThru
    if ($process.ExitCode -notin @(0, 3010)) {
        $script:LoggedMsiFailure = $true
        Write-Host "  msiexec exit code: $($process.ExitCode)"
        if (Test-Path -LiteralPath $log -PathType Leaf) {
            Write-Host "  --- last 120 lines of $log ---"
            Get-Content -LiteralPath $log -Tail 120 | ForEach-Object { Write-Host $_ }
            Write-Host '  --- end of MSI log ---'
        } else {
            Write-Host "  (MSI log was not created: $log)"
        }
        throw "msiexec failed with exit code $($process.ExitCode); full log: $log"
    }
    Write-Host "  msiexec exit code: $($process.ExitCode) (accepted)"
    return $log
}

# Installs $MsiPath silently, asserts that exactly one XenTerm ARP entry exists
# afterwards and returns its ProductCode (taken from the Uninstall key name).
function Invoke-MsiInstall {
    param(
        [Parameter(Mandatory = $true)][string] $MsiPath,
        [Parameter(Mandatory = $true)][string] $Name,
        [string[]] $Properties = @()
    )
    $arguments = @('/i', "`"$MsiPath`"") + $Properties
    [void](Invoke-Msi -Arguments $arguments -Name $Name)
    $entries = @(Get-ArpEntries)
    if ($entries.Count -ne 1) {
        throw "$Name`: expected exactly one XenTerm Add/Remove Programs entry after install, found $($entries.Count)"
    }
    $productCode = $entries[0].ProductCode
    if (-not $script:KnownProductCodes.Contains($productCode)) {
        $script:KnownProductCodes.Add($productCode)
    }
    return $productCode
}

# ---------------------------------------------------------------------------
# Cleanup helpers.
# ---------------------------------------------------------------------------
function Remove-TestPath {
    param([string] $Path)
    if ([string]::IsNullOrWhiteSpace($Path)) { return }
    $full = [System.IO.Path]::GetFullPath($Path)
    $root = $script:TempRoot.TrimEnd('\')
    if (-not $full.StartsWith($root + '\', [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-Warning "refusing to remove a path outside `$env:RUNNER_TEMP: $full"
        return
    }
    if (Test-Path -LiteralPath $full) {
        Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Invoke-Cleanup {
    # 1) Uninstall every product this test installed, including the one that may
    #    still be registered after a mid-test failure. Preconditions guaranteed
    #    that no XenTerm product existed before the test started, so every ARP
    #    entry found here belongs to this run.
    try {
        $codes = [System.Collections.Generic.List[string]]::new()
        foreach ($entry in @(Get-ArpEntries)) {
            if (-not $codes.Contains($entry.ProductCode)) { $codes.Add($entry.ProductCode) }
        }
        foreach ($code in $script:KnownProductCodes) {
            if (-not $codes.Contains($code)) { $codes.Add($code) }
        }
        foreach ($code in $codes) {
            try {
                Write-Host "Cleanup: uninstalling $code"
                $process = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $code, '/qn', '/norestart') -Wait -PassThru
                if ($process.ExitCode -notin @(0, 1605, 3010)) {
                    Write-Warning "Cleanup: msiexec /x $code exited with $($process.ExitCode)"
                }
            } catch {
                Write-Warning "Cleanup: could not uninstall $code - $_"
            }
        }
    } catch {
        Write-Warning "Cleanup: could not enumerate Add/Remove Programs entries - $_"
    }

    # 2) Remove any shortcut the product left behind if its uninstall failed.
    try {
        foreach ($shortcut in @($script:StartMenuShortcut, $script:DesktopShortcut)) {
            if ((Test-Path -LiteralPath $shortcut -PathType Leaf)) {
                Remove-Item -LiteralPath $shortcut -Force -ErrorAction SilentlyContinue
            }
        }
        if (Test-Path -LiteralPath $script:StartMenuFolder -PathType Container) {
            $remaining = @(Get-ChildItem -LiteralPath $script:StartMenuFolder -Force -ErrorAction SilentlyContinue)
            if ($remaining.Count -eq 0) {
                Remove-Item -LiteralPath $script:StartMenuFolder -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
        Write-Warning "Cleanup: could not remove leftover shortcuts - $_"
    }

    # 3) Remove the disposable install directories (unique paths below RUNNER_TEMP).
    foreach ($directory in @($script:InstallDirPrimary, $script:InstallDirMinimal, $script:InstallDirForeign)) {
        try {
            Remove-TestPath -Path $directory
        } catch {
            Write-Warning "Cleanup: could not remove install directory '$directory' - $_"
        }
    }

    # 4) Remove only the pre-seeded user-data marker; keep anything that existed
    #    before the test started.
    try {
        if (Test-Path -LiteralPath $script:UserDataFile -PathType Leaf) {
            Remove-Item -LiteralPath $script:UserDataFile -Force
        }
        if (-not $script:UserDataDirExisted -and (Test-Path -LiteralPath $script:UserDataDir -PathType Container)) {
            $remaining = @(Get-ChildItem -LiteralPath $script:UserDataDir -Force -ErrorAction SilentlyContinue)
            if ($remaining.Count -eq 0) {
                Remove-Item -LiteralPath $script:UserDataDir -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {
        Write-Warning "Cleanup: could not remove the user-data marker - $_"
    }

    # 5) Restore the machine PATH last, exactly as it was before the test.
    try {
        if ($null -ne $script:OriginalPathState) {
            Set-MachinePathValue -Value $script:OriginalPathState.Value -Kind $script:OriginalPathState.Kind
            $restored = Get-MachinePathState
            if ([string]::Equals($restored.Value, $script:OriginalPathState.Value, [System.StringComparison]::Ordinal)) {
                Write-Host 'Cleanup: original machine PATH restored byte-for-byte.'
            } else {
                Write-Warning 'Cleanup: the restored machine PATH differs from the original value!'
            }
        }
    } catch {
        Write-Warning "Cleanup: could not restore the machine PATH - $_"
    }

    # 6) Keep diagnostics on failure (the CI job uploads them) or on -KeepLogs.
    try {
        if ($script:KeepLogs -or -not $script:Succeeded) {
            if (Test-Path -LiteralPath $script:LogDir -PathType Container) {
                Write-Host "MSI logs retained: $($script:LogDir)"
            }
        } else {
            Remove-TestPath -Path $script:WorkRoot
        }
    } catch {
        Write-Warning "Cleanup: could not clean up the log directory - $_"
    }
}

# ===========================================================================
# Safety gate and read-only preconditions. Nothing on the machine is modified
# before this block has passed.
# ===========================================================================
Write-Host 'XenTerm Windows MSI end-to-end regression'
Write-Host 'This installs, changes, repairs, upgrades and uninstalls a per-machine product.'

if ($env:GITHUB_ACTIONS -ne 'true') {
    throw 'SAFETY: this destructive MSI regression may only run on a disposable GitHub-hosted runner ($env:GITHUB_ACTIONS must be true). Never run it on a developer or production machine.'
}
$principal = [System.Security.Principal.WindowsPrincipal][System.Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'SAFETY: the Windows MSI end-to-end regression needs an elevated process (WindowsPrincipal.IsInRole(Administrator) is false).'
}

foreach ($pair in @(@('MsiV1', $MsiV1), @('MsiV2', $MsiV2))) {
    $parameterName = [string]$pair[0]
    $msiPath = [string]$pair[1]
    if (-not [System.IO.Path]::IsPathRooted($msiPath)) {
        throw "-$parameterName must be an absolute path: '$msiPath'"
    }
    if (-not (Test-Path -LiteralPath $msiPath -PathType Leaf)) {
        throw "-$parameterName does not point to an existing MSI file: '$msiPath'"
    }
}
$MsiV1 = [System.IO.Path]::GetFullPath($MsiV1)
$MsiV2 = [System.IO.Path]::GetFullPath($MsiV2)

if ([string]::IsNullOrWhiteSpace($env:RUNNER_TEMP)) {
    throw 'SAFETY: $env:RUNNER_TEMP is required so every temporary file stays on the runner.'
}
if (-not (Test-Path -LiteralPath $env:RUNNER_TEMP -PathType Container)) {
    throw "the runner temp directory does not exist: $($env:RUNNER_TEMP)"
}
if ([string]::IsNullOrWhiteSpace($env:APPDATA)) {
    throw '$env:APPDATA is required to verify that uninstall keeps the user profile data.'
}

# All test paths are derived from the runner temp directory and a fresh GUID;
# the install directory deliberately contains spaces and non-ASCII characters.
$id = [guid]::NewGuid().ToString('N')
$shortId = $id.Substring(0, 8)
$script:TempRoot = [System.IO.Path]::GetFullPath($env:RUNNER_TEMP).TrimEnd('\')
$script:WorkRoot = Join-Path $script:TempRoot "xenterm-msi-e2e-$shortId"
$script:LogDir = Join-Path $script:WorkRoot 'logs'
$script:InstallDirPrimary = [System.IO.Path]::GetFullPath((Join-Path $script:TempRoot "XenTerm 安装 测试 $shortId"))
$script:InstallDirMinimal = [System.IO.Path]::GetFullPath((Join-Path $script:TempRoot "XenTerm 最小 安装 $shortId"))
$script:InstallDirForeign = [System.IO.Path]::GetFullPath((Join-Path $script:TempRoot "XenTerm PATH 归属 $shortId"))
$script:Sentinel = [System.IO.Path]::GetFullPath((Join-Path $script:TempRoot "XenTermSentinelPath $shortId"))
$script:StartMenuFolder = Join-Path ([Environment]::GetFolderPath('CommonPrograms')) 'XenTerm'
$script:StartMenuShortcut = Join-Path $script:StartMenuFolder 'XenTerm.lnk'
$script:DesktopShortcut = Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'XenTerm.lnk'
# Mirror the real per-user profile directory (crates/xenterm config::data_dir),
# so the test proves the MSI never touches the application's user data.
$script:UserDataDir = Join-Path $env:APPDATA 'xenterm\XenTerm'
$script:UserDataFile = Join-Path $script:UserDataDir "windows-installer-e2e-$shortId.txt"
$script:UserDataDirExisted = Test-Path -LiteralPath $script:UserDataDir -PathType Container

Assert-Condition -Condition (-not [string]::IsNullOrWhiteSpace($script:StartMenuFolder)) -Message 'cannot resolve the CommonPrograms known folder'
Assert-Condition -Condition (-not [string]::IsNullOrWhiteSpace($script:DesktopShortcut)) -Message 'cannot resolve the CommonDesktopDirectory known folder'

Write-Host "  runner temp     : $($script:TempRoot)"
Write-Host "  test work root  : $($script:WorkRoot)"
Write-Host "  v1 MSI          : $MsiV1"
Write-Host "  v2 MSI          : $MsiV2"
Write-Host "  install dir     : $($script:InstallDirPrimary)"
Write-Host "  minimal dir     : $($script:InstallDirMinimal)"
Write-Host "  PATH-owner dir  : $($script:InstallDirForeign)"
Write-Host "  PATH sentinel   : $($script:Sentinel)"
Write-Host "  user data file  : $($script:UserDataFile)"

# Refuse to disturb an existing XenTerm installation or a dirty test state.
$existingArp = @(Get-ArpEntries)
if ($existingArp.Count -ne 0) {
    $codes = @($existingArp | ForEach-Object { "$($_.ProductCode) ($($_.DisplayVersion))" }) -join ', '
    throw "SAFETY: XenTerm is already registered in Add/Remove Programs [$codes]. This script only runs on a clean, disposable runner."
}
foreach ($registryValueName in @('InstallLocation', 'Version', $script:InstallerOwnedPathValue)) {
    if ($null -ne (Get-XenTermRegistryValue -Name $registryValueName)) {
        throw "SAFETY: HKLM\$($script:XenTermRegistryKey) $registryValueName already exists; the runner is not clean."
    }
}
foreach ($testDirectory in @($script:InstallDirPrimary, $script:InstallDirMinimal, $script:InstallDirForeign)) {
    if (Test-Path -LiteralPath $testDirectory) {
        throw "SAFETY: a test install directory already exists: $testDirectory"
    }
}
if ((Get-PathEntryCount -Directory $script:Sentinel) -ne 0) {
    throw "SAFETY: the sentinel PATH entry is already present: $($script:Sentinel)"
}

# The repair/upgrade assertions need the product versions embedded in the two
# packages. Reading them through the Windows Installer database API avoids
# hardcoding any version: the CI command is free to build any v1/v2 pair.
$expectedVersionV1 = Get-MsiProperty -MsiPath $MsiV1 -Name 'ProductVersion'
$expectedVersionV2 = Get-MsiProperty -MsiPath $MsiV2 -Name 'ProductVersion'
if ([string]::IsNullOrEmpty($expectedVersionV1)) { throw "cannot read the ProductVersion property from '$MsiV1'" }
if ([string]::IsNullOrEmpty($expectedVersionV2)) { throw "cannot read the ProductVersion property from '$MsiV2'" }
$expectedAppVersionV1 = Get-MsiProperty -MsiPath $MsiV1 -Name 'ARPCOMMENTS'
$expectedAppVersionV2 = Get-MsiProperty -MsiPath $MsiV2 -Name 'ARPCOMMENTS'
if ([string]::IsNullOrEmpty($expectedAppVersionV1)) { Write-Warning "MSI v1 does not carry an ARPCOMMENTS (app version); the registry Version value will only be checked for presence." }
if ([string]::IsNullOrEmpty($expectedAppVersionV2)) { Write-Warning "MSI v2 does not carry an ARPCOMMENTS (app version); the registry Version value will only be checked for presence." }
Write-Host "  v1 product ver  : $expectedVersionV1 (app '$expectedAppVersionV1')"
Write-Host "  v2 product ver  : $expectedVersionV2 (app '$expectedAppVersionV2')"

# Save the original machine PATH (raw REG_EXPAND_SZ value + kind) before the
# test touches it. The finally block restores it exactly.
$script:OriginalPathState = Get-MachinePathState
Write-Host "  machine PATH length (before): $($script:OriginalPathState.Value.Length) characters, kind $($script:OriginalPathState.Kind)"

# ===========================================================================
# Test lifecycle.
# ===========================================================================
$productCodeV1 = $null
$productCodeV2 = $null

try {
    # --- setup -------------------------------------------------------------
    New-Item -ItemType Directory -Path $script:LogDir -Force | Out-Null

    $pathState = Get-MachinePathState
    $newRawPath = if ([string]::IsNullOrEmpty($pathState.Value)) {
        $script:Sentinel
    } else {
        $pathState.Value.TrimEnd(';') + ';' + $script:Sentinel
    }
    Set-MachinePathValue -Value $newRawPath -Kind $pathState.Kind
    Assert-Condition -Condition ((Get-PathEntryCount -Directory $script:Sentinel) -eq 1) -Message 'could not seed the unrelated machine PATH sentinel entry'
    Write-Host "Setup: unrelated sentinel PATH entry added: $($script:Sentinel)"

    if (-not (Test-Path -LiteralPath $script:UserDataDir -PathType Container)) {
        New-Item -ItemType Directory -Path $script:UserDataDir -Force | Out-Null
    }
    Set-Content -LiteralPath $script:UserDataFile -Value "pre-existing XenTerm user data $id - must survive uninstall" -Encoding utf8
    Write-Host "Setup: pre-existing user data created: $($script:UserDataFile)"

    # -----------------------------------------------------------------------
    # Scenario 1: default install, every optional feature selected.
    # -----------------------------------------------------------------------
    Write-Phase 'Scenario 1/7: default install with all optional features, custom non-ASCII install directory'
    $expectedExecutable = Join-Path $script:InstallDirPrimary 'xenterm.exe'
    $productCodeV1 = Invoke-MsiInstall -MsiPath $MsiV1 -Name 'install-v1-default' -Properties @("INSTALLFOLDER=`"$($script:InstallDirPrimary)`"")
    Assert-InstallDirState -Directory $script:InstallDirPrimary -ShouldExist $true -Context 'v1 default install'
    Assert-XenTermRegistryState -Context 'v1 default install' -ExpectedInstallLocation $script:InstallDirPrimary -ExpectedVersion $expectedAppVersionV1 -OwnsPath
    Assert-ShortcutState -Path $script:StartMenuShortcut -ShouldExist $true -ExpectedTarget $expectedExecutable -Context 'v1 default install'
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $true -ExpectedTarget $expectedExecutable -Context 'v1 default install'
    Assert-PathState -Directory $script:InstallDirPrimary -ExpectedCount 1 -Context 'v1 default install'
    [void](Assert-ArpState -ExpectedCount 1 -Context 'v1 default install' -ExpectedVersion $expectedVersionV1 -ExpectedInstallLocation $script:InstallDirPrimary)
    Assert-Condition -Condition (-not [string]::IsNullOrEmpty($productCodeV1)) -Message 'could not determine the v1 ProductCode from Add/Remove Programs'
    Write-Host "  v1 ProductCode: $productCodeV1"

    # -----------------------------------------------------------------------
    # Scenario 2a: silent Change deselects only the desktop shortcut.
    # -----------------------------------------------------------------------
    Write-Phase 'Scenario 2/7: silent Change toggles one optional integration (REMOVE/ADDLOCAL=DesktopIntegration)'
    [void](Invoke-Msi -Arguments @('/i', $productCodeV1, 'REMOVE=DesktopIntegration') -Name 'change-remove-desktop')
    Assert-InstallDirState -Directory $script:InstallDirPrimary -ShouldExist $true -Context 'v1 Change REMOVE=DesktopIntegration'
    Assert-XenTermRegistryState -Context 'v1 Change REMOVE=DesktopIntegration' -ExpectedInstallLocation $script:InstallDirPrimary -ExpectedVersion $expectedAppVersionV1 -OwnsPath
    Assert-ShortcutState -Path $script:StartMenuShortcut -ShouldExist $true -ExpectedTarget (Join-Path $script:InstallDirPrimary 'xenterm.exe') -Context 'v1 Change REMOVE=DesktopIntegration'
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $false -Context 'v1 Change REMOVE=DesktopIntegration'
    Assert-PathState -Directory $script:InstallDirPrimary -ExpectedCount 1 -Context 'v1 Change REMOVE=DesktopIntegration'
    [void](Assert-ArpState -ExpectedCount 1 -Context 'v1 Change REMOVE=DesktopIntegration' -ExpectedVersion $expectedVersionV1 -ExpectedInstallLocation $script:InstallDirPrimary)

    # Change must also be able to re-enable a deselected integration, and the
    # new component has to land in the remembered custom install directory
    # (RestoreInstallLocation must have restored INSTALLFOLDER in maintenance
    # mode; otherwise the shortcut would point at the Program Files default).
    [void](Invoke-Msi -Arguments @('/i', $productCodeV1, 'ADDLOCAL=DesktopIntegration') -Name 'change-add-desktop')
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $true -ExpectedTarget (Join-Path $script:InstallDirPrimary 'xenterm.exe') -Context 'v1 Change ADDLOCAL=DesktopIntegration'
    Assert-XenTermRegistryState -Context 'v1 Change ADDLOCAL=DesktopIntegration' -ExpectedInstallLocation $script:InstallDirPrimary -ExpectedVersion $expectedAppVersionV1 -OwnsPath
    Assert-PathState -Directory $script:InstallDirPrimary -ExpectedCount 1 -Context 'v1 Change ADDLOCAL=DesktopIntegration'
    Write-Host '  Change re-enabled the desktop shortcut in the remembered custom directory'

    # Return to the opt-out state that the repair and upgrade scenarios assert.
    [void](Invoke-Msi -Arguments @('/i', $productCodeV1, 'REMOVE=DesktopIntegration') -Name 'change-remove-desktop-again')
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $false -Context 'v1 Change REMOVE=DesktopIntegration (again)'

    # -----------------------------------------------------------------------
    # Scenario 3: repair restores a missing executable and Start menu shortcut
    # without re-enabling the desktop opt-out and without duplicating PATH.
    # -----------------------------------------------------------------------
    Write-Phase 'Scenario 3/7: repair (/fomus) restores files and shortcuts, keeps the opt-out'
    Remove-Item -LiteralPath (Join-Path $script:InstallDirPrimary 'xenterm.exe') -Force
    Remove-Item -LiteralPath $script:StartMenuShortcut -Force
    Assert-Condition -Condition (-not (Test-Path -LiteralPath (Join-Path $script:InstallDirPrimary 'xenterm.exe'))) -Message 'failed to delete xenterm.exe before repair'
    Assert-Condition -Condition (-not (Test-Path -LiteralPath $script:StartMenuShortcut)) -Message 'failed to delete the Start menu shortcut before repair'
    Write-Host '  deliberately removed xenterm.exe and the Start menu shortcut'
    [void](Invoke-Msi -Arguments @('/fomus', $productCodeV1) -Name 'repair-v1')
    Assert-InstallDirState -Directory $script:InstallDirPrimary -ShouldExist $true -Context 'repair'
    Assert-XenTermRegistryState -Context 'repair' -ExpectedInstallLocation $script:InstallDirPrimary -ExpectedVersion $expectedAppVersionV1 -OwnsPath
    Assert-ShortcutState -Path $script:StartMenuShortcut -ShouldExist $true -ExpectedTarget (Join-Path $script:InstallDirPrimary 'xenterm.exe') -Context 'repair'
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $false -Context 'repair does not re-enable the deselected desktop shortcut'
    Assert-PathState -Directory $script:InstallDirPrimary -ExpectedCount 1 -Context 'repair'
    [void](Assert-ArpState -ExpectedCount 1 -Context 'repair' -ExpectedVersion $expectedVersionV1 -ExpectedInstallLocation $script:InstallDirPrimary)

    # -----------------------------------------------------------------------
    # Scenario 4: major upgrade v1 -> v2 keeps the custom directory and the
    # migrated feature selection; Add/Remove Programs still has one entry.
    # No ADDLOCAL/REMOVE is passed: those would set a Preselected property and
    # skip MigrateFeatures.
    # -----------------------------------------------------------------------
    Write-Phase 'Scenario 4/7: major upgrade v1 -> v2 keeps the install directory and feature choices'
    $productCodeV2 = Invoke-MsiInstall -MsiPath $MsiV2 -Name 'upgrade-to-v2'
    Assert-Condition -Condition (-not [string]::Equals($productCodeV2, $productCodeV1, [System.StringComparison]::OrdinalIgnoreCase)) -Message "the upgrade did not replace the v1 product ($productCodeV1 == $productCodeV2)"
    Assert-InstallDirState -Directory $script:InstallDirPrimary -ShouldExist $true -Context 'v2 upgrade'
    Assert-XenTermRegistryState -Context 'v2 upgrade' -ExpectedInstallLocation $script:InstallDirPrimary -ExpectedVersion $expectedAppVersionV2 -OwnsPath
    Assert-ShortcutState -Path $script:StartMenuShortcut -ShouldExist $true -ExpectedTarget (Join-Path $script:InstallDirPrimary 'xenterm.exe') -Context 'v2 upgrade'
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $false -Context 'v2 upgrade keeps the migrated desktop opt-out'
    Assert-PathState -Directory $script:InstallDirPrimary -ExpectedCount 1 -Context 'v2 upgrade'
    [void](Assert-ArpState -ExpectedCount 1 -Context 'v2 upgrade' -ExpectedVersion $expectedVersionV2 -ExpectedInstallLocation $script:InstallDirPrimary)
    Write-Host "  v2 ProductCode: $productCodeV2 (replaced the v1 product)"

    # -----------------------------------------------------------------------
    # Scenario 5: silent uninstall removes installer-owned state and keeps
    # foreign PATH entries plus %APPDATA% user data.
    # -----------------------------------------------------------------------
    Write-Phase 'Scenario 5/7: silent uninstall cleans owned state, keeps user data and foreign PATH'
    # Uninstall by MSI path (the documented alternative to the ProductCode) so
    # both documented forms are exercised in this run.
    [void](Invoke-Msi -Arguments @('/x', "`"$MsiV2`"") -Name 'uninstall-v2')
    Assert-InstallDirState -Directory $script:InstallDirPrimary -ShouldExist $false -Context 'uninstall'
    Assert-ShortcutState -Path $script:StartMenuShortcut -ShouldExist $false -Context 'uninstall'
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $false -Context 'uninstall'
    Assert-PathState -Directory $script:InstallDirPrimary -ExpectedCount 0 -Context 'uninstall removes only the installer-owned PATH entry'
    Assert-XenTermRegistryCleared -Context 'uninstall'
    [void](Assert-ArpState -ExpectedCount 0 -Context 'uninstall')
    Assert-Condition -Condition (Test-Path -LiteralPath $script:UserDataFile -PathType Leaf) -Message "uninstall deleted the pre-existing user data file: $($script:UserDataFile)"
    $userData = Get-Content -LiteralPath $script:UserDataFile -Raw
    Assert-Condition -Condition ($userData.Contains($id)) -Message "the pre-existing user data file was modified: $($script:UserDataFile)"
    Write-Host "  user data preserved: $($script:UserDataFile)"

    # -----------------------------------------------------------------------
    # Scenario 2b (fresh install): ADDLOCAL=MainProgram installs no optional
    # integration at all; PATH/Start menu/desktop must stay absent.
    # -----------------------------------------------------------------------
    Write-Phase 'Scenario 2b/7: minimal install (ADDLOCAL=MainProgram) and legacy upgrade fallback'
    $productCodeMinimal = Invoke-MsiInstall -MsiPath $MsiV1 -Name 'install-minimal' -Properties @('ADDLOCAL=MainProgram', "INSTALLFOLDER=`"$($script:InstallDirMinimal)`"")
    Assert-InstallDirState -Directory $script:InstallDirMinimal -ShouldExist $true -Context 'minimal install'
    Assert-XenTermRegistryState -Context 'minimal install' -ExpectedInstallLocation $script:InstallDirMinimal -ExpectedVersion $expectedAppVersionV1 -DoesNotOwnPath
    Assert-ShortcutState -Path $script:StartMenuShortcut -ShouldExist $false -Context 'minimal install'
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $false -Context 'minimal install'
    Assert-PathState -Directory $script:InstallDirMinimal -ExpectedCount 0 -Context 'minimal install (PATH feature not selected)'
    [void](Assert-ArpState -ExpectedCount 1 -Context 'minimal install' -ExpectedVersion $expectedVersionV1 -ExpectedInstallLocation $script:InstallDirMinimal)

    # Simulate an MSI built before this installer remembered the directory in
    # HKLM\SOFTWARE\XenTerm (for example 0.7.3): the upgrade must fall back to
    # the old product's Add/Remove Programs InstallLocation instead of
    # defaulting to Program Files. No ADDLOCAL/REMOVE is passed, so the upgrade
    # also migrates the all-deselected feature state.
    Remove-XenTermRegistryValue -Name 'InstallLocation'
    Assert-Condition -Condition ($null -eq (Get-XenTermRegistryValue -Name 'InstallLocation')) -Message 'failed to remove the v1 InstallLocation registry value before the legacy upgrade test'
    [void](Assert-ArpState -ExpectedCount 1 -Context 'legacy upgrade setup (registry value removed)' -ExpectedVersion $expectedVersionV1 -ExpectedInstallLocation $script:InstallDirMinimal)
    Write-Host '  removed HKLM\SOFTWARE\XenTerm InstallLocation; the upgrade must rely on the v1 ARP InstallLocation'

    $productCodeMinimalV2 = Invoke-MsiInstall -MsiPath $MsiV2 -Name 'upgrade-minimal-legacy'
    Assert-Condition -Condition (-not [string]::Equals($productCodeMinimalV2, $productCodeMinimal, [System.StringComparison]::OrdinalIgnoreCase)) -Message 'the legacy fallback upgrade did not replace the v1 minimal product'
    Assert-InstallDirState -Directory $script:InstallDirMinimal -ShouldExist $true -Context 'legacy upgrade (ARP InstallLocation fallback)'
    Assert-XenTermRegistryState -Context 'legacy upgrade (ARP InstallLocation fallback)' -ExpectedInstallLocation $script:InstallDirMinimal -ExpectedVersion $expectedAppVersionV2 -DoesNotOwnPath
    Assert-ShortcutState -Path $script:StartMenuShortcut -ShouldExist $false -Context 'legacy upgrade keeps the migrated minimal selection'
    Assert-ShortcutState -Path $script:DesktopShortcut -ShouldExist $false -Context 'legacy upgrade keeps the migrated minimal selection'
    Assert-PathState -Directory $script:InstallDirMinimal -ExpectedCount 0 -Context 'legacy upgrade keeps the PATH feature absent'
    [void](Assert-ArpState -ExpectedCount 1 -Context 'legacy upgrade' -ExpectedVersion $expectedVersionV2 -ExpectedInstallLocation $script:InstallDirMinimal)
    Write-Host '  legacy upgrade kept the custom install directory through the ARP fallback'

    [void](Invoke-Msi -Arguments @('/x', $productCodeMinimalV2) -Name 'uninstall-minimal')
    Assert-InstallDirState -Directory $script:InstallDirMinimal -ShouldExist $false -Context 'minimal uninstall'
    Assert-PathState -Directory $script:InstallDirMinimal -ExpectedCount 0 -Context 'minimal uninstall'
    Assert-XenTermRegistryCleared -Context 'minimal uninstall'
    [void](Assert-ArpState -ExpectedCount 0 -Context 'minimal uninstall')

    # -----------------------------------------------------------------------
    # Scenario 6: a PATH entry that exists before install is foreign. The
    # installer must not duplicate it, must not claim ownership and must not
    # remove it on uninstall.
    # -----------------------------------------------------------------------
    Write-Phase 'Scenario 6/7: pre-existing install directory PATH entry is never claimed or removed'
    $existingForeignEntries = Get-PathEntryCount -Directory $script:InstallDirForeign
    if ($existingForeignEntries -ne 0) {
        Write-Host "  SKIP: '$($script:InstallDirForeign)' is already on the machine PATH; the ownership sub-scenario does not apply."
    } else {
        $foreignPathState = Get-MachinePathState
        $seededValue = if ([string]::IsNullOrEmpty($foreignPathState.Value)) {
            $script:InstallDirForeign
        } else {
            $foreignPathState.Value.TrimEnd(';') + ';' + $script:InstallDirForeign
        }
        Set-MachinePathValue -Value $seededValue -Kind $foreignPathState.Kind
        Assert-PathState -Directory $script:InstallDirForeign -ExpectedCount 1 -Context 'PATH ownership setup'
        Write-Host "  pre-seeded the install directory on the machine PATH: $($script:InstallDirForeign)"

        $productCodeForeign = Invoke-MsiInstall -MsiPath $MsiV1 -Name 'install-foreign-path' -Properties @("INSTALLFOLDER=`"$($script:InstallDirForeign)`"")
        Assert-InstallDirState -Directory $script:InstallDirForeign -ShouldExist $true -Context 'install over a foreign PATH entry'
        Assert-XenTermRegistryState -Context 'install over a foreign PATH entry' -ExpectedInstallLocation $script:InstallDirForeign -ExpectedVersion $expectedAppVersionV1 -DoesNotOwnPath
        Assert-PathState -Directory $script:InstallDirForeign -ExpectedCount 1 -Context 'install over a foreign PATH entry does not duplicate it'
        [void](Assert-ArpState -ExpectedCount 1 -Context 'install over a foreign PATH entry' -ExpectedVersion $expectedVersionV1 -ExpectedInstallLocation $script:InstallDirForeign)

        [void](Invoke-Msi -Arguments @('/x', $productCodeForeign) -Name 'uninstall-foreign-path')
        Assert-InstallDirState -Directory $script:InstallDirForeign -ShouldExist $false -Context 'uninstall after a foreign PATH entry'
        Assert-PathState -Directory $script:InstallDirForeign -ExpectedCount 1 -Context 'uninstall leaves the foreign PATH entry behind'
        Assert-XenTermRegistryCleared -Context 'uninstall after a foreign PATH entry'
        [void](Assert-ArpState -ExpectedCount 0 -Context 'uninstall after a foreign PATH entry')
        Write-Host '  the pre-existing PATH entry survived both install and uninstall unchanged'
    }

    # -----------------------------------------------------------------------
    # Final invariant: the user data seeded before the first install is still
    # present after every install/upgrade/uninstall cycle above.
    # -----------------------------------------------------------------------
    Write-Phase 'Final check: user data seeded before the first install is intact'
    Assert-Condition -Condition (Test-Path -LiteralPath $script:UserDataFile -PathType Leaf) -Message "the pre-existing user data file disappeared: $($script:UserDataFile)"
    $finalUserData = Get-Content -LiteralPath $script:UserDataFile -Raw
    Assert-Condition -Condition ($finalUserData.Contains($id)) -Message 'the pre-existing user data file content changed'
    Write-Host "  user data intact: $($script:UserDataFile)"

    $script:Succeeded = $true

    Write-Host ''
    Write-Host 'PASS: Windows MSI end-to-end regression succeeded.'
    Write-Host '  [1] default install: all optional features selected, custom non-ASCII install directory honoured,'
    Write-Host '      registry InstallLocation/Version recorded, shortcuts target the installed executable, PATH entry added.'
    Write-Host '  [2] silent feature selection: REMOVE=DesktopIntegration hides only the desktop shortcut;'
    Write-Host '      a first install with ADDLOCAL=MainProgram installs no optional integration, and a later'
    Write-Host '      legacy upgrade falls back to the old ARP InstallLocation to keep its custom directory.'
    Write-Host '  [3] repair /fomus: restores a deleted executable and Start menu shortcut, keeps the desktop opt-out,'
    Write-Host '      does not duplicate the PATH entry.'
    Write-Host '  [4] major upgrade v1 -> v2: keeps the custom install directory (falling back to the old'
    Write-Host '      ARP InstallLocation when the stable registry value is missing) and the migrated feature selection;'
    Write-Host '      one ARP entry with the v2 DisplayVersion.'
    Write-Host '  [5] uninstall: removes install dir, shortcuts, installer-owned PATH entry, registry state and ARP entry;'
    Write-Host '      keeps the foreign PATH sentinel and %APPDATA%\xenterm\XenTerm user data.'
    Write-Host '  [6] PATH ownership: a pre-existing install-directory PATH entry is neither duplicated, claimed nor removed.'
    Write-Host '  [7] ARP: DisplayName/DisplayVersion/InstallLocation readable, ARPNOMODIFY/ARPNOREPAIR not set'
    Write-Host '      (Change and Repair available).'
} catch {
    Write-Host ''
    Write-Host 'FAIL: Windows MSI end-to-end regression failed.'
    if (-not $script:LoggedMsiFailure) {
        $latestLog = @(Get-ChildItem -LiteralPath $script:LogDir -Filter '*.log' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime | Select-Object -Last 1)
        if ($latestLog.Count -eq 1) {
            Write-Host "Last MSI log: $($latestLog[0].FullName)"
            Write-Host "--- last 120 lines of $($latestLog[0].FullName) ---"
            Get-Content -LiteralPath $latestLog[0].FullName -Tail 120 | ForEach-Object { Write-Host $_ }
            Write-Host '--- end of MSI log ---'
        }
    }
    Write-Host "MSI logs retained at: $($script:LogDir)"
    throw
} finally {
    Invoke-Cleanup
}
