<#
.SYNOPSIS
    Builds the XenTerm Windows MSI installer from a Flutter desktop release bundle.

.DESCRIPTION
    Stages apps/xenterm/build/windows/x64/runner/Release (the Flutter release
    bundle with xenterm_bridge.dll already copied in by bundle_native.sh),
    harvests it with heat.exe, and links a per-machine MSI with candle/light
    from WiX Toolset 3.14.

    Installer behaviour (see packaging/windows/main.wxs):
      * installs to the system-declared Program Files directory (per-machine,
        elevated); no drive or absolute path is hardcoded
      * optional Start menu shortcut, desktop shortcut and PATH entry, all
        selected by default and deselectable in the MSI feature tree
      * the install directory is remembered in
        HKLM\SOFTWARE\XenTerm InstallLocation and restored on upgrade, repair
        and Change; a command-line INSTALLFOLDER always wins
      * major upgrade over any older XenTerm MSI (fixed UpgradeCode), keeping
        the previous feature choices and install directory
      * Add/Remove Programs provides Change and Repair; uninstall removes only
        the entries this installer owns (user data under %APPDATA% is kept)
      * silent install / uninstall: msiexec /i <msi> /qn  and  msiexec /x <msi> /qn
      * silent custom directory: msiexec /i <msi> /qn INSTALLFOLDER="D:\XenTerm"
      * silent feature selection: msiexec /i <msi> /qn ADDLOCAL=ALL
        REMOVE=CommandLineIntegration,DesktopIntegration

    The MSI uses two immediate custom actions compiled from
    packaging/windows/installer_actions.c: RestoreInstallLocation (registry
    based install-dir restore) and PreserveForeignPath (never claim or remove a
    PATH entry that existed before install). They are compiled here with the
    MSVC C toolchain that Flutter's Windows desktop build already requires, so
    this script still never downloads anything.

    The portable zip is a separate artifact and keeps working: it lives in a
    user-chosen folder and keeps its profile next to the executable, while this
    MSI installs read-only program files and the core falls back to %APPDATA%.

    WiX is not vendored. Locally/CI install the pinned toolchain first with
    `pwsh scripts/install-wix.ps1` (or pass -WixBin).

.PARAMETER Version
    Artifact version used in the MSI file name, e.g. v0.7.3 (stable tag),
    beta-56554d7, or a dry-run ref name. When the release workflow exports
    XT_VERSION (the canonical version.sh string, xt-vX.Y.Z or
    xt-beta-<hash>-T<ts>), that string is recorded as the installer's
    provenance/registry Version instead.

.PARAMETER BundleDir
    Flutter release bundle directory. Defaults to
    apps/xenterm/build/windows/x64/runner/Release.

.PARAMETER ProductVersion
    MSI ProductVersion (three numeric fields). Defaults to the numeric part of
    -Version when it looks like vX.Y.Z, otherwise to crates/xenterm/Cargo.toml's
    [package] version. The full -Version is kept in the installer description.

.PARAMETER OutputDir
    Directory the final xenterm-<version>-windows-x86_64.msi is written to.
    Defaults to the repository root (same as package_desktop.sh).

.PARAMETER WixBin
    Directory containing candle.exe/light.exe/heat.exe.

.PARAMETER InstallerActionsDll
    Use an already compiled packaging/windows/installer_actions.c DLL instead
    of compiling it with the local MSVC toolchain. The default compiles the
    source next to the WiX intermediates with cl.exe (found through vswhere or
    an x64 Visual Studio developer prompt).

.PARAMETER DryRun
    Validate inputs and print the planned toolchain commands without running
    WiX. Useful for script checks on machines without WiX.

.PARAMETER KeepWorkDir
    Keep target/wix/installer (staged files and WiX intermediates) for debugging.

.EXAMPLE
    pwsh scripts/install-wix.ps1            # once, installs pinned WiX 3.14.1
    pwsh apps/xenterm/tool/package_windows_installer.ps1 -Version v0.7.3
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string] $Version,

    [string] $BundleDir = "",
    [string] $OutputDir = "",
    [string] $ProductVersion = "",
    [string] $WixBin = "",
    [string] $InstallerActionsDll = "",
    [switch] $DryRun,
    [switch] $KeepWorkDir
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Resolve-InputPath {
    param([string] $Path, [string] $BaseDir)
    if ([System.IO.Path]::IsPathRooted($Path)) {
        return [System.IO.Path]::GetFullPath($Path)
    }
    return [System.IO.Path]::GetFullPath((Join-Path $BaseDir $Path))
}

function Get-CrateProductVersion {
    param([string] $RepoRoot)
    $cargoToml = Join-Path $RepoRoot "crates\xenterm\Cargo.toml"
    if (-not (Test-Path -LiteralPath $cargoToml)) {
        throw "cannot read the product version: $cargoToml does not exist"
    }
    $match = Select-String -LiteralPath $cargoToml -Pattern '^version\s*=\s*"([0-9]+\.[0-9]+\.[0-9]+)"' |
        Select-Object -First 1
    if (-not $match) {
        throw "cannot read [package] version from $cargoToml"
    }
    return $match.Matches[0].Groups[1].Value
}

function Assert-MsiProductVersion {
    param([string] $Value)
    if ($Value -notmatch '^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,5})$') {
        throw "MSI ProductVersion '$Value' must be three numeric fields (X.Y.Z, X/Y <= 255, Z <= 65535)"
    }
    # Windows Installer limits: major/minor are 8-bit, build is 16-bit.
    $major = [int]$Matches[1]
    $minor = [int]$Matches[2]
    $build = [int]$Matches[3]
    if ($major -gt 255 -or $minor -gt 255 -or $build -gt 65535) {
        throw "MSI ProductVersion '$Value' exceeds the Windows Installer field limits (major/minor <= 255, build <= 65535)"
    }
}

function Find-WixBin {
    param([string] $Explicit)
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Explicit)) {
        $candidates.Add($Explicit)
    }
    if (-not [string]::IsNullOrEmpty($env:WIX)) {
        $candidates.Add((Join-Path $env:WIX "bin"))
    }
    $onPath = Get-Command "candle.exe" -ErrorAction SilentlyContinue
    if ($onPath) {
        $candidates.Add((Split-Path -Parent $onPath.Source))
    }
    $programFilesX86 = [Environment]::GetFolderPath("ProgramFilesX86")
    if ($programFilesX86) {
        $candidates.Add((Join-Path $programFilesX86 "WiX Toolset v3.14\bin"))
        $candidates.Add((Join-Path $programFilesX86 "WiX Toolset v3.11\bin"))
    }
    foreach ($candidate in $candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
        $candle = Join-Path $candidate "candle.exe"
        if (Test-Path -LiteralPath $candle) {
            return (Resolve-Path -LiteralPath $candidate).Path
        }
    }
    return $null
}

function Copy-ReleaseBundle {
    param([string] $SourceDir, [string] $DestinationDir)
    # robocopy exit codes 0-7 are success (files copied / extra files present).
    # Exclude a local launcher profile (may contain real sessions) and symbols;
    # xenterm_app.exe is a stale pre-CMake-rename artifact, the canonical
    # executable is xenterm.exe (apps/xenterm/windows/CMakeLists.txt).
    $robocopyArgs = @(
        $SourceDir, $DestinationDir,
        "/E",
        "/XD", "config",
        "/XF", "*.pdb", "xenterm_app.exe",
        "/NFL", "/NDL", "/NJH", "/NJS", "/NP",
        "/R:1", "/W:1"
    )
    & robocopy @robocopyArgs | Out-Null
    $code = $LASTEXITCODE
    if ($code -ge 8) {
        throw "robocopy failed with exit code $code"
    }
    $global:LASTEXITCODE = 0
}

function Find-VcVars64 {
    # 1) An x64 developer prompt already has cl.exe (and INCLUDE/LIB) on PATH.
    if (Get-Command "cl.exe" -ErrorAction SilentlyContinue) {
        return $null
    }
    # 2) Otherwise locate the VS installation with the C++ toolset through
    #    vswhere and enter its build environment with vcvars64.bat.
    $programFilesX86 = [Environment]::GetFolderPath("ProgramFilesX86")
    if ([string]::IsNullOrWhiteSpace($programFilesX86)) { return $null }
    $vswhere = Join-Path $programFilesX86 "Microsoft Visual Studio\Installer\vswhere.exe"
    if (-not (Test-Path -LiteralPath $vswhere -PathType Leaf)) { return $null }
    $installation = @(& $vswhere -latest -products "*" `
        -requires "Microsoft.VisualStudio.Component.VC.Tools.x86.x64" `
        -property installationPath 2>$null)
    if ($installation.Count -eq 0 -or [string]::IsNullOrWhiteSpace([string]$installation[0])) {
        return $null
    }
    $vcvars = Join-Path ([string]$installation[0]).Trim() "VC\Auxiliary\Build\vcvars64.bat"
    if (Test-Path -LiteralPath $vcvars -PathType Leaf) {
        return $vcvars
    }
    return $null
}

function Build-InstallerActions {
    param([string] $RepoRoot, [string] $WorkDir, [string] $ExplicitDll)
    $source = Join-Path $RepoRoot "packaging\windows\installer_actions.c"
    if ([string]::IsNullOrWhiteSpace($ExplicitDll)) {
        if (-not (Test-Path -LiteralPath $source -PathType Leaf)) {
            throw "missing installer custom-action source: $source"
        }
    } else {
        $resolved = Resolve-InputPath -Path $ExplicitDll -BaseDir $RepoRoot
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            throw "-InstallerActionsDll does not exist: $resolved"
        }
        return $resolved
    }

    New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null
    $dll = Join-Path $WorkDir "installer_actions.dll"
    $obj = Join-Path $WorkDir "installer_actions.obj"
    # /MT statically links the CRT: the MSI must not depend on a redistributable.
    $clArgs = @(
        "/nologo", "/LD", "/O2", "/W4", "/WX", "/MT",
        # C5105 is emitted by older Windows SDK headers under /std:c11;
        # /WX must still police this file, so disable only that SDK diagnostic.
        "/wd5105",
        "/DUNICODE", "/D_UNICODE", "/std:c11",
        $source, "/Fo$obj", "/Fe$dll",
        "/link", "msi.lib", "advapi32.lib"
    )
    # cmd-style quoting for the vcvars64 path (paths may contain spaces).
    $quoted = {
        param([string] $value)
        if ($value -match '[\s"]') { return '"' + ($value -replace '"', '\"') + '"' }
        return $value
    }
    $vcvars = Find-VcVars64
    if ($vcvars) {
        # vcvars64.bat must run inside cmd; pass the complete command as one
        # string (cmd handles the Unicode command line, unlike an ANSI batch
        # file) and surface cl.exe's exit code.
        $quotedArgs = ($clArgs | ForEach-Object { & $quoted $_ }) -join ' '
        $command = "call `"$vcvars`" >nul 2>&1 && cl.exe $quotedArgs"
        Write-Host "Compiling installer actions (cl.exe via vcvars64)..."
        & cmd.exe /d /s /c $command 2>&1 | Write-Host
    } else {
        if (-not (Get-Command "cl.exe" -ErrorAction SilentlyContinue)) {
            throw "cannot build the installer custom actions: cl.exe was not found.`nInstall the Visual Studio C++ build tools (the Flutter Windows desktop build already needs them), run this script from an x64 Visual Studio developer prompt, or pass -InstallerActionsDll <path>."
        }
        Write-Host "Compiling installer actions (cl.exe from the current environment)..."
        & cl.exe @clArgs 2>&1 | Write-Host
    }
    if ($LASTEXITCODE -ne 0) { throw "cl.exe failed with exit code $LASTEXITCODE" }
    $global:LASTEXITCODE = 0
    if (-not (Test-Path -LiteralPath $dll -PathType Leaf)) {
        throw "compiler reported success but the installer action DLL is missing: $dll"
    }
    return (Resolve-Path -LiteralPath $dll).Path
}

$repoRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot "..\..\..")).Path

if ($Version -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') {
    throw "Version '$Version' must be a single path-safe token (letters, digits, '.', '_', '-'): it becomes the artifact file name"
}

if ([string]::IsNullOrWhiteSpace($BundleDir)) {
    $BundleDir = Join-Path $repoRoot "apps\xenterm\build\windows\x64\runner\Release"
} else {
    $BundleDir = Resolve-InputPath -Path $BundleDir -BaseDir $repoRoot
}
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = $repoRoot
} else {
    $OutputDir = Resolve-InputPath -Path $OutputDir -BaseDir $repoRoot
}

if ([string]::IsNullOrWhiteSpace($ProductVersion)) {
    if ($Version -match '^v?([0-9]+\.[0-9]+\.[0-9]+)$') {
        $ProductVersion = $Matches[1]
    } else {
        $ProductVersion = Get-CrateProductVersion -RepoRoot $repoRoot
    }
}
Assert-MsiProductVersion -Value $ProductVersion

$iconRel = "assets\xenterm.ico"
$licenseRel = "packaging\windows\LICENSE.rtf"
$mainWxsRel = "packaging\windows\main.wxs"
$actionsSourceRel = "packaging\windows\installer_actions.c"
$workRel = "target\wix\installer"
$stageRel = "$workRel\stage"
$msiName = "xenterm-$Version-windows-x86_64.msi"
# 版本号规范 v1: release.yml exports XT_VERSION (the version.sh string, e.g.
# xt-v0.8.0 or xt-beta-<hash>-T<ts>). Record that canonical string in the
# installer provenance/registry when present; the artifact file name keeps
# using -Version. Unrelated or invalid XT_VERSION values are ignored.
$appVersion = $Version
if (-not [string]::IsNullOrWhiteSpace($env:XT_VERSION) -and
    $env:XT_VERSION -match '^xt-(v[0-9]+\.[0-9]+\.[0-9]+|(beta|alpha|dev)-[0-9a-f]{7}-T[0-9]{10})$') {
    $appVersion = $env:XT_VERSION
}
$finalMsi = Join-Path $OutputDir $msiName

foreach ($rel in @($mainWxsRel, $licenseRel, $iconRel, $actionsSourceRel)) {
    if (-not (Test-Path -LiteralPath (Join-Path $repoRoot $rel))) {
        throw "missing installer source file: $rel"
    }
}
if (-not (Test-Path -LiteralPath $BundleDir)) {
    throw "Flutter release bundle not found: $BundleDir`nRun 'flutter build windows --release' first (see docs/release.md)"
}

# The bundle must contain the executable, the FFI bridge and Flutter's data dir;
# anything less would produce an MSI that installs a broken application.
$requiredFiles = @("xenterm.exe", "xenterm_bridge.dll")
$requiredDirs = @("data\flutter_assets")
foreach ($name in $requiredFiles) {
    $path = Join-Path $BundleDir $name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw "the Flutter release bundle is incomplete: missing $name in $BundleDir"
    }
    if ((Get-Item -LiteralPath $path).Length -le 0) {
        throw "the Flutter release bundle is incomplete: $name is empty"
    }
}
foreach ($name in $requiredDirs) {
    if (-not (Test-Path -LiteralPath (Join-Path $BundleDir $name) -PathType Container)) {
        throw "the Flutter release bundle is incomplete: missing directory $name in $BundleDir"
    }
}

$wixBinResolved = Find-WixBin -Explicit $WixBin
if (-not $DryRun) {
    if (-not $wixBinResolved) {
        throw "WiX Toolset 3.14 not found (candle.exe/light.exe/heat.exe).`nRun 'pwsh scripts/install-wix.ps1' first, or pass -WixBin <dir>."
    }
    foreach ($tool in @("candle.exe", "light.exe", "heat.exe")) {
        if (-not (Test-Path -LiteralPath (Join-Path $wixBinResolved $tool))) {
            throw "WiX Toolset at $wixBinResolved is missing $tool"
        }
    }
}

# Resolve an explicitly supplied DLL up front so a bad path fails before the
# staging directory is built; the default is compiled below, next to the WiX
# intermediates.
$explicitActionsDll = ""
if (-not [string]::IsNullOrWhiteSpace($InstallerActionsDll)) {
    $explicitActionsDll = Resolve-InputPath -Path $InstallerActionsDll -BaseDir $repoRoot
    if (-not (Test-Path -LiteralPath $explicitActionsDll -PathType Leaf)) {
        throw "-InstallerActionsDll does not exist: $explicitActionsDll"
    }
}

if ($DryRun) {
    Write-Host "Dry run: no files written, no toolchain invoked."
    Write-Host "  repository       : $repoRoot"
    Write-Host "  bundle           : $BundleDir"
    Write-Host "  version          : $Version"
    Write-Host "  app version      : $appVersion"
    Write-Host "  product version  : $ProductVersion"
    Write-Host "  output           : $finalMsi"
    if ($wixBinResolved) {
        Write-Host "  WiX bin          : $wixBinResolved"
    } else {
        Write-Host "  WiX bin          : <not found; required for a real build>"
    }
    if ($explicitActionsDll) {
        Write-Host "  action DLL       : $explicitActionsDll"
    } else {
        Write-Host "  action DLL       : <compiled from packaging/windows/installer_actions.c with cl.exe>"
    }
    Write-Host "  staging dir      : $(Join-Path $repoRoot $stageRel)"
    Write-Host "Planned commands (working directory: $repoRoot):"
    Write-Host "  cl.exe /nologo /LD /O2 /W4 /WX /MT /DUNICODE /D_UNICODE /std:c11 packaging\windows\installer_actions.c /Fo$workRel\installer_actions.obj /Fe$workRel\installer_actions.dll /link msi.lib advapi32.lib"
    Write-Host "  heat.exe dir $stageRel -nologo -cg XenTermFiles -dr INSTALLFOLDER -ag -sfrag -srd -sreg -scom -var var.SourceDir -out $workRel\Files.wxs"
    Write-Host "  candle.exe -nologo -arch x64 -ext WixUtilExtension -dSourceDir=$stageRel -dProductVersion=$ProductVersion -dAppVersion=$appVersion -dIconFile=$iconRel -dLicenseRtf=$licenseRel -dInstallerActionsDll=$workRel\installer_actions.dll -out $workRel\main.wixobj $mainWxsRel"
    Write-Host "  candle.exe -nologo -arch x64 -dSourceDir=$stageRel -out $workRel\Files.wixobj $workRel\Files.wxs"
    Write-Host "  light.exe -nologo -ext WixUIExtension -ext WixUtilExtension -cultures:en-us -sice:ICE60 -out $workRel\$msiName $workRel\main.wixobj $workRel\Files.wixobj"
    Write-Host "  Copy-Item $workRel\$msiName -> $finalMsi"
    Write-Output $finalMsi
    return
}

$oldLocation = Get-Location
$createdWorkDir = $false
try {
    Set-Location -LiteralPath $repoRoot

    if (Test-Path -LiteralPath $workRel) {
        Remove-Item -LiteralPath $workRel -Recurse -Force
    }
    New-Item -ItemType Directory -Path $stageRel -Force | Out-Null
    $createdWorkDir = $true

    Write-Host "Staging the Flutter release bundle..."
    Copy-ReleaseBundle -SourceDir $BundleDir -DestinationDir $stageRel

    # Ship build provenance and the same documents as the portable archives.
    foreach ($extra in @("README.md", "README.zh.md", "CHANGELOG.md", "THIRD_PARTY_NOTICES.md", "version.json")) {
        $source = Join-Path $repoRoot $extra
        if (Test-Path -LiteralPath $source -PathType Leaf) {
            Copy-Item -LiteralPath $source -Destination $stageRel -Force
        } elseif ($extra -eq "version.json") {
            Write-Warning "version.json not found; the MSI will not carry build provenance (run a Rust build first)"
        }
    }

    $candle = Join-Path $wixBinResolved "candle.exe"
    $light = Join-Path $wixBinResolved "light.exe"
    $heat = Join-Path $wixBinResolved "heat.exe"

    $installerActionsDll = Build-InstallerActions -RepoRoot $repoRoot -WorkDir (Join-Path $repoRoot $workRel) -ExplicitDll $explicitActionsDll

    Write-Host "Harvesting the bundle (heat.exe)..."
    # Tool output goes to the host stream: this script's *pipeline* output is the
    # MSI path only, so callers can safely capture it in a variable.
    & $heat dir $stageRel -nologo -cg XenTermFiles -dr INSTALLFOLDER -ag -sfrag -srd -sreg -scom `
        -var var.SourceDir -out "$workRel\Files.wxs" 2>&1 | Write-Host
    if ($LASTEXITCODE -ne 0) { throw "heat.exe failed with exit code $LASTEXITCODE" }

    Write-Host "Compiling the installer (candle.exe)..."
    # -ext WixUtilExtension is required at compile time for the
    # util:CloseApplication element in main.wxs.
    & $candle -nologo -arch x64 -ext WixUtilExtension `
        "-dSourceDir=$stageRel" "-dProductVersion=$ProductVersion" "-dAppVersion=$appVersion" `
        "-dIconFile=$iconRel" "-dLicenseRtf=$licenseRel" "-dInstallerActionsDll=$installerActionsDll" `
        -out "$workRel\main.wixobj" $mainWxsRel 2>&1 | Write-Host
    if ($LASTEXITCODE -ne 0) { throw "candle.exe failed with exit code $LASTEXITCODE" }

    & $candle -nologo -arch x64 "-dSourceDir=$stageRel" -out "$workRel\Files.wixobj" "$workRel\Files.wxs" 2>&1 | Write-Host
    if ($LASTEXITCODE -ne 0) { throw "candle.exe failed with exit code $LASTEXITCODE" }

    Write-Host "Linking the MSI (light.exe)..."
    # ICE60 fires for third-party Flutter/plugin DLLs whose version resource
    # has no language column; harmless for a private installer, so suppressed
    # to keep CI logs readable. ICE61 is intentionally left visible: it checks
    # the AllowSameVersionUpgrades window in main.wxs.
    & $light -nologo -ext WixUIExtension -ext WixUtilExtension -cultures:en-us -sice:ICE60 `
        -out "$workRel\$msiName" "$workRel\main.wixobj" "$workRel\Files.wixobj" 2>&1 | Write-Host
    if ($LASTEXITCODE -ne 0) { throw "light.exe failed with exit code $LASTEXITCODE" }

    $builtMsi = Join-Path $repoRoot (Join-Path $workRel $msiName)
    if (-not (Test-Path -LiteralPath $builtMsi -PathType Leaf)) {
        throw "light.exe reported success but $builtMsi does not exist"
    }
    if ((Get-Item -LiteralPath $builtMsi).Length -le 0) {
        throw "the generated MSI is empty: $builtMsi"
    }

    if (-not (Test-Path -LiteralPath $OutputDir -PathType Container)) {
        New-Item -ItemType Directory -Path $OutputDir -Force | Out-Null
    }
    Copy-Item -LiteralPath $builtMsi -Destination $finalMsi -Force
    Write-Host "Installer written: $finalMsi"
    Write-Output $finalMsi
} finally {
    Set-Location -LiteralPath $oldLocation
    if ($createdWorkDir -and -not $KeepWorkDir) {
        $workFull = Join-Path $repoRoot $workRel
        if (Test-Path -LiteralPath $workFull) {
            Remove-Item -LiteralPath $workFull -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}
