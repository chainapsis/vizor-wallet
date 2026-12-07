[CmdletBinding()]
param(
  [string]$Version = "",
  [ValidateSet("mainnet", "testnet", "bonsai")]
  [string]$Network = "mainnet",
  [string]$PackId = "",
  [string]$PackTitle = "",
  [string]$Channel = "",
  [string]$OutputDir = "",
  [string]$UpdateFeedSigningKey = $env:VIZOR_UPDATE_FEED_SIGNING_KEY_B64,
  [string]$UpdateFeedPublicKey = $env:VIZOR_UPDATE_FEED_PUBLIC_KEY_B64,
  [string]$UpdateRepositoryUrl = $env:VIZOR_UPDATE_GITHUB_REPO_URL,
  [string]$UpdateReleaseBaseUrl = $env:VIZOR_UPDATE_RELEASE_BASE_URL,
  [string]$CoinGeckoPriceBaseUrl = $env:VIZOR_COINGECKO_PRICE_BASE_URL,
  [string]$WalletLinkBackendUrl = $env:VIZOR_WALLET_LINK_BACKEND_URL,
  [string]$SignToolPath = $env:VIZOR_WINDOWS_SIGNTOOL_PATH,
  [string]$CodeSignParams = $env:VIZOR_WINDOWS_CODE_SIGN_PARAMS,
  [string]$CodeSignParallel = $env:VIZOR_WINDOWS_CODE_SIGN_PARALLEL,
  [string]$CodeSignExclude = $env:VIZOR_WINDOWS_CODE_SIGN_EXCLUDE,
  [ValidateSet("x64", "arm64")]
  [string]$Arch = "x64",
  [switch]$Msi,
  [switch]$Clean
)

$ErrorActionPreference = "Stop"

if ([string]::IsNullOrWhiteSpace($CoinGeckoPriceBaseUrl)) {
  $CoinGeckoPriceBaseUrl = "https://api.coingecko.com/api/v3"
}
if ([string]::IsNullOrWhiteSpace($WalletLinkBackendUrl)) {
  $WalletLinkBackendUrl = "https://functions.vizor.cash"
}

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$repoRoot = (Resolve-Path (Join-Path $scriptDir "..")).Path
Set-Location $repoRoot

function Add-PathIfExists($path) {
  if ($path -and (Test-Path $path)) {
    $env:PATH = "$path;$env:PATH"
  }
}

function Resolve-Command($name, $fallbacks, $installHint) {
  $command = Get-Command $name -ErrorAction SilentlyContinue
  if ($command) {
    return $command.Source
  }

  foreach ($fallback in $fallbacks) {
    if ($fallback -and (Test-Path $fallback)) {
      return $fallback
    }
  }

  throw "$name was not found on PATH. $installHint"
}

function Remove-BuildSubdirectory($path) {
  $buildRoot = [System.IO.Path]::GetFullPath((Join-Path $repoRoot "build"))
  if (-not $buildRoot.EndsWith([System.IO.Path]::DirectorySeparatorChar)) {
    $buildRoot = "$buildRoot$([System.IO.Path]::DirectorySeparatorChar)"
  }

  $targetFullPath = [System.IO.Path]::GetFullPath($path)
  if (-not $targetFullPath.StartsWith($buildRoot, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to remove build output outside build directory: $targetFullPath"
  }

  if (Test-Path $targetFullPath) {
    Remove-Item -LiteralPath $targetFullPath -Recurse -Force
  }
}

function Assert-WindowsBuildArch($fvmCommand, $requestedArch) {
  # Flutter selects the Windows target from its Dart process ABI, not the OS.
  # Use FVM for both this probe and the build, including custom FVM cache paths.
  $probePath = Join-Path $scriptDir "windows-build-arch.dart"
  Write-Host "SDK probe: PowerShell $($PSVersionTable.PSVersion); requested=$requestedArch"
  Write-Host "Pinned Flutter: $((Get-Content -Raw (Join-Path $repoRoot '.fvmrc') | ConvertFrom-Json).flutter)"
  $probeOutput = @()
  $probeExitCode = $null
  $savedErrorActionPreference = $ErrorActionPreference
  try {
    # Windows PowerShell 5.1 turns redirected native stderr into ErrorRecords.
    # A warning must not abort before the process exits. Scope this preference
    # to the probe and continue to reject nonzero exits and invalid ABI output.
    $ErrorActionPreference = "Continue"
    $global:LASTEXITCODE = $null
    $probeOutput = @(& $fvmCommand dart $probePath 2>&1)
    $probeExitCode = $LASTEXITCODE
  } catch {
    throw "FVM Dart architecture probe could not run: $($_.Exception.Message)"
  } finally {
    $ErrorActionPreference = $savedErrorActionPreference
  }
  if ($null -eq $probeExitCode -or $probeExitCode -ne 0) {
    foreach ($line in $probeOutput) { Write-Host "FVM probe: $line" }
    throw "FVM Dart architecture probe failed with exit code '$probeExitCode'. See FVM probe output above."
  }
  $archLines = @($probeOutput | ForEach-Object { "$($_)".Trim() } |
    Where-Object { $_ -cmatch '^VIZOR_WINDOWS_BUILD_ARCH=(x64|arm64)$' })
  if ($archLines.Count -ne 1) {
    foreach ($line in $probeOutput) { Write-Host "FVM probe: $line" }
    throw "Could not determine a unique Windows architecture from the FVM Dart SDK. Run 'fvm dart scripts/windows-build-arch.dart' to check the pinned SDK."
  }
  $sdkArch = ($archLines[0] -split '=')[1]
  if ($requestedArch -ne $sdkArch) {
    throw "Requested Windows $requestedArch, but the FVM Dart SDK builds $sdkArch. Install the pinned Flutter SDK with Windows $requestedArch Dart, or explicitly select -Arch $sdkArch (VIZOR_WINDOWS_ARCH=$sdkArch for Fastlane)."
  }
}

function Get-PeImage($path) {
  # Returns a PE image's machine type and the DLL names in its import table.
  $bytes = [System.IO.File]::ReadAllBytes($path)
  if ($bytes.Length -lt 64 -or [BitConverter]::ToUInt16($bytes, 0) -ne 0x5a4d) {
    throw "Not a PE image: $path"
  }
  $pe = [BitConverter]::ToInt32($bytes, 0x3c)
  if ([BitConverter]::ToInt32($bytes, $pe) -ne 0x4550) {
    throw "Not a PE image: $path"
  }
  $optionalHeader = $pe + 24
  $sectionTable = $optionalHeader + [BitConverter]::ToUInt16($bytes, $pe + 20)
  $sectionCount = [BitConverter]::ToUInt16($bytes, $pe + 6)
  $toFileOffset = {
    param($rva)
    for ($section = $sectionTable; $section -lt $sectionTable + 40 * $sectionCount; $section += 40) {
      $start = [BitConverter]::ToInt32($bytes, $section + 12)
      $size = [Math]::Max([BitConverter]::ToInt32($bytes, $section + 8), [BitConverter]::ToInt32($bytes, $section + 16))
      if ($rva -ge $start -and $rva -lt $start + $size) {
        return $rva - $start + [BitConverter]::ToInt32($bytes, $section + 20)
      }
    }
    throw "Invalid import table: $path"
  }
  # The import table is the second data directory, which follows the first
  # 112 (PE32+) or 96 (PE32) bytes of the optional header.
  $pe32Plus = [BitConverter]::ToUInt16($bytes, $optionalHeader) -eq 0x20b
  $importRva = [BitConverter]::ToInt32($bytes, $optionalHeader + $(if ($pe32Plus) { 120 } else { 104 }))
  $imports = @()
  if ($importRva -ne 0) {
    for ($descriptor = & $toFileOffset $importRva; ($nameRva = [BitConverter]::ToInt32($bytes, $descriptor + 12)) -ne 0; $descriptor += 20) {
      $name = & $toFileOffset $nameRva
      $end = [Array]::IndexOf($bytes, [byte]0, $name)
      if ($end -lt 0) {
        throw "Invalid import table: $path"
      }
      $imports +=[System.Text.Encoding]::ASCII.GetString($bytes, $name, $end - $name)
    }
  }
  [pscustomobject]@{ Machine = [BitConverter]::ToUInt16($bytes, $pe + 4); Imports = $imports }
}

function Assert-MsvcRuntimeBundled($dir, $arch) {
  # Windows does not include the MSVC runtime; the Visual C++ Redistributable
  # installs it. Every runtime DLL that a packaged binary imports must ship next
  # to the executable, and every bundled one must be built for the package's
  # architecture.
  $runtimePattern = '^(concrt|mfcm?|msvcp|msvcr|vcamp|vccorlib|vcomp|vcruntime)\d'
  $machine = if ($arch -eq "arm64") { 0xaa64 } else { 0x8664 }
  $bundledFiles = @{}
  Get-ChildItem -LiteralPath $dir -File | ForEach-Object { $bundledFiles[$_.Name] = $_.FullName }
  $binaries = Get-ChildItem -LiteralPath $dir -File -Recurse | Where-Object { $_.Extension -in ".exe", ".dll" }
  foreach ($binary in $binaries) {
    foreach ($import in @((Get-PeImage $binary.FullName).Imports) -match $runtimePattern) {
      if (-not $bundledFiles.ContainsKey($import)) {
        throw "$($binary.Name) imports $import, which the Windows build did not bundle. See the MSVC runtime install rule in windows/CMakeLists.txt."
      }
    }
  }
  $runtimeDlls = @(@($bundledFiles.Keys) -match $runtimePattern | Sort-Object)
  foreach ($runtimeDll in $runtimeDlls) {
    if ((Get-PeImage $bundledFiles[$runtimeDll]).Machine -ne $machine) {
      throw "$runtimeDll is not built for Windows $arch."
    }
  }
  Write-Host "Bundled MSVC runtime: $($runtimeDlls -join ', ')"
}

function Get-PubspecVersion {
  $versionLine = Get-Content -Path "pubspec.yaml" |
    Where-Object { $_ -match '^version:\s*' } |
    Select-Object -First 1
  if (-not $versionLine) {
    throw "Could not find a version: line in pubspec.yaml."
  }

  $rawVersion = ($versionLine -replace '^version:\s*', '').Trim()
  return ($rawVersion -split '\+')[0]
}

function Initialize-UpdateFeedSigner {
  if ("VizorUpdateFeedSigner" -as [type]) {
    return
  }

  Add-Type -TypeDefinition @"
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security.Cryptography;

public static class VizorUpdateFeedSigner
{
    private const int BCRYPT_ECDSA_PRIVATE_P256_MAGIC = 0x32534345;
    private const int KeySize = 32;

    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
    private static extern int BCryptOpenAlgorithmProvider(
        out IntPtr phAlgorithm,
        string pszAlgId,
        string pszImplementation,
        int dwFlags);

    [DllImport("bcrypt.dll", CharSet = CharSet.Unicode)]
    private static extern int BCryptImportKeyPair(
        IntPtr hAlgorithm,
        IntPtr hImportKey,
        string pszBlobType,
        out IntPtr phKey,
        byte[] pbInput,
        int cbInput,
        int dwFlags);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptSignHash(
        IntPtr hKey,
        IntPtr pPaddingInfo,
        byte[] pbInput,
        int cbInput,
        byte[] pbOutput,
        int cbOutput,
        out int pcbResult,
        int dwFlags);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptDestroyKey(IntPtr hKey);

    [DllImport("bcrypt.dll")]
    private static extern int BCryptCloseAlgorithmProvider(IntPtr hAlgorithm, int dwFlags);

    public static byte[] SignP256(byte[] rawPrivateKey, byte[] data)
    {
        if (rawPrivateKey == null || rawPrivateKey.Length != 96)
        {
            throw new ArgumentException("Expected a 96-byte raw P-256 key: X || Y || D.");
        }

        byte[] blob = new byte[8 + rawPrivateKey.Length];
        Array.Copy(BitConverter.GetBytes(BCRYPT_ECDSA_PRIVATE_P256_MAGIC), 0, blob, 0, 4);
        Array.Copy(BitConverter.GetBytes(KeySize), 0, blob, 4, 4);
        Array.Copy(rawPrivateKey, 0, blob, 8, rawPrivateKey.Length);

        byte[] hash;
        using (SHA256 sha256 = SHA256.Create())
        {
            hash = sha256.ComputeHash(data);
        }

        IntPtr algorithm = IntPtr.Zero;
        IntPtr key = IntPtr.Zero;
        try
        {
            Check(BCryptOpenAlgorithmProvider(out algorithm, "ECDSA_P256", null, 0));
            Check(BCryptImportKeyPair(algorithm, IntPtr.Zero, "ECCPRIVATEBLOB", out key, blob, blob.Length, 0));

            int signatureLength;
            Check(BCryptSignHash(key, IntPtr.Zero, hash, hash.Length, null, 0, out signatureLength, 0));
            byte[] signature = new byte[signatureLength];
            Check(BCryptSignHash(key, IntPtr.Zero, hash, hash.Length, signature, signature.Length, out signatureLength, 0));
            if (signatureLength != signature.Length)
            {
                Array.Resize(ref signature, signatureLength);
            }
            if (signature.Length != 64)
            {
                throw new InvalidOperationException("Expected a 64-byte P1363 ECDSA signature.");
            }
            return signature;
        }
        finally
        {
            if (key != IntPtr.Zero)
            {
                BCryptDestroyKey(key);
            }
            if (algorithm != IntPtr.Zero)
            {
                BCryptCloseAlgorithmProvider(algorithm, 0);
            }
        }
    }

    private static void Check(int status)
    {
        if (status < 0)
        {
            throw new Win32Exception(status);
        }
    }
}
"@
}

function Get-UpdateFeedSigningKeyBytes($signingKeyBase64) {
  $bytes = [Convert]::FromBase64String($signingKeyBase64.Trim())
  if ($bytes.Length -ne 96) {
    throw "VIZOR_UPDATE_FEED_SIGNING_KEY_B64 must be a 96-byte raw P-256 key: X || Y || D."
  }
  return $bytes
}

function Get-UpdateFeedPublicKeyBase64($signingKeyBase64) {
  $keyBytes = Get-UpdateFeedSigningKeyBytes $signingKeyBase64
  $publicKey = New-Object byte[] 64
  [Array]::Copy($keyBytes, 0, $publicKey, 0, 64)
  return [Convert]::ToBase64String($publicKey)
}

function Write-UpdateFeedSignature($feedPath, $signingKeyBase64) {
  if (-not (Test-Path $feedPath)) {
    throw "Could not find Velopack release feed: $feedPath"
  }

  Initialize-UpdateFeedSigner
  $keyBytes = Get-UpdateFeedSigningKeyBytes $signingKeyBase64
  $feedBytes = [System.IO.File]::ReadAllBytes($feedPath)
  $signature = [VizorUpdateFeedSigner]::SignP256($keyBytes, $feedBytes)
  [System.IO.File]::WriteAllText(
    "$feedPath.sig",
    [Convert]::ToBase64String($signature),
    [System.Text.Encoding]::ASCII
  )
}

# Keep the host Dart that activated FVM on PATH. Prepending Flutter's bundled
# Dart here can invalidate FVM's cached snapshot (the two SDKs may differ).
# FVM itself selects the project's pinned SDK for both the probe and build.
Add-PathIfExists "C:\Program Files\Git\cmd"
$userDotnetRoot = Join-Path $env:USERPROFILE ".dotnet"
$dotnetRoot = $env:DOTNET_ROOT
if ([string]::IsNullOrWhiteSpace($dotnetRoot) -or -not (Test-Path (Join-Path $dotnetRoot "dotnet.exe"))) {
  $programFilesDotnetRoot = "C:\Program Files\dotnet"
  if (Test-Path (Join-Path $programFilesDotnetRoot "dotnet.exe")) {
    $dotnetRoot = $programFilesDotnetRoot
  } elseif (Test-Path (Join-Path $userDotnetRoot "dotnet.exe")) {
    $dotnetRoot = $userDotnetRoot
  }
}
if (-not [string]::IsNullOrWhiteSpace($dotnetRoot) -and (Test-Path (Join-Path $dotnetRoot "dotnet.exe"))) {
  $env:DOTNET_ROOT = $dotnetRoot
  Add-PathIfExists $dotnetRoot
}
Add-PathIfExists (Join-Path $userDotnetRoot "tools")

$fvmExe = Resolve-Command `
  "fvm" `
  @((Join-Path $env:LOCALAPPDATA "Pub\Cache\bin\fvm.bat")) `
  "Install FVM, then run this script again."
# Validate before resolving packaging tools, changing build settings, or cleaning
# output. Normalize accepted case variants so artifact names remain canonical.
$Arch = $Arch.ToLowerInvariant()
Assert-WindowsBuildArch $fvmExe $Arch
$vpkExe = Resolve-Command `
  "vpk" `
  @((Join-Path $env:USERPROFILE ".dotnet\tools\vpk.exe")) `
  "Install the Velopack CLI with: dotnet tool install -g vpk"

if ([string]::IsNullOrWhiteSpace($Version)) {
  $Version = Get-PubspecVersion
}

Write-Host "Packaging Windows $Arch $Network release."

if ($Network -eq "mainnet") {
  if ([string]::IsNullOrWhiteSpace($PackId)) {
    $PackId = "com.keplr.vizor"
  }
  if ([string]::IsNullOrWhiteSpace($PackTitle)) {
    $PackTitle = "Vizor"
  }
  if ([string]::IsNullOrWhiteSpace($Channel)) {
    $Channel = "win-$Arch-mainnet"
  }
  if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = "build\velopack\mainnet"
  }
  $NetworkDartDefine = "main"
  $WindowsStoragePrefix = "Vizor"
} elseif ($Network -eq "bonsai") {
  if ([string]::IsNullOrWhiteSpace($PackId)) { $PackId = "com.keplr.vizor.bonsai" }
  if ([string]::IsNullOrWhiteSpace($PackTitle)) { $PackTitle = "Vizor Bonsai" }
  if ([string]::IsNullOrWhiteSpace($Channel)) { $Channel = "win-$Arch-bonsai" }
  if ([string]::IsNullOrWhiteSpace($OutputDir)) { $OutputDir = "build\velopack\bonsai" }
  $NetworkDartDefine = "regtest"
  $WindowsStoragePrefix = "VizorBonsai"
} else {
  if ([string]::IsNullOrWhiteSpace($PackId)) {
    $PackId = "com.keplr.vizor.testnet"
  }
  if ([string]::IsNullOrWhiteSpace($PackTitle)) {
    $PackTitle = "Vizor Testnet"
  }
  if ([string]::IsNullOrWhiteSpace($Channel)) {
    $Channel = "win-$Arch-testnet"
  }
  if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = "build\velopack\testnet"
  }
  $NetworkDartDefine = "test"
  $WindowsStoragePrefix = "VizorTestnet"
}

$env:VIZOR_WINDOWS_COMPANY_NAME = "com.keplr"
$env:VIZOR_WINDOWS_FILE_DESCRIPTION = $PackTitle
$env:VIZOR_WINDOWS_INTERNAL_NAME = $PackTitle
$env:VIZOR_WINDOWS_LEGAL_COPYRIGHT = "Copyright (C) 2026 com.keplr. All rights reserved."
$env:VIZOR_WINDOWS_ORIGINAL_FILENAME = "Vizor.exe"
$env:VIZOR_WINDOWS_PRODUCT_NAME = $PackTitle
$env:VIZOR_WINDOWS_STORAGE_PREFIX = $WindowsStoragePrefix
$env:VIZOR_WINDOWS_BONSAI = if ($Network -eq "bonsai") { "1" } else { "0" }
$packageIcon = if ($Network -eq "bonsai") { "app_icon_bonsai.ico" } else { "app_icon.ico" }

if (-not [string]::IsNullOrWhiteSpace($UpdateFeedSigningKey)) {
  $env:VIZOR_UPDATE_FEED_SIGNING_KEY_B64 = $UpdateFeedSigningKey.Trim()
  $derivedPublicKey = Get-UpdateFeedPublicKeyBase64 $UpdateFeedSigningKey

  if ([string]::IsNullOrWhiteSpace($UpdateFeedPublicKey)) {
    $UpdateFeedPublicKey = $derivedPublicKey
  } elseif ($UpdateFeedPublicKey.Trim() -ne $derivedPublicKey) {
    throw "VIZOR_UPDATE_FEED_PUBLIC_KEY_B64 does not match VIZOR_UPDATE_FEED_SIGNING_KEY_B64."
  }
}

if ([string]::IsNullOrWhiteSpace($UpdateFeedPublicKey)) {
  $env:VIZOR_UPDATE_FEED_PUBLIC_KEY_B64 = ""
  Write-Warning "VIZOR_UPDATE_FEED_PUBLIC_KEY_B64 is not set. Windows update checks will be disabled in this build."
} else {
  $env:VIZOR_UPDATE_FEED_PUBLIC_KEY_B64 = $UpdateFeedPublicKey.Trim()
}
if (-not [string]::IsNullOrWhiteSpace($UpdateRepositoryUrl)) {
  $env:VIZOR_UPDATE_GITHUB_REPO_URL = $UpdateRepositoryUrl.Trim()
}
if (-not [string]::IsNullOrWhiteSpace($UpdateReleaseBaseUrl)) {
  $env:VIZOR_UPDATE_RELEASE_BASE_URL = $UpdateReleaseBaseUrl.Trim()
}

$packDir = Join-Path $repoRoot "build\windows\$Arch\runner\Release"
$mainExe = Join-Path $packDir "Vizor.exe"
$resolvedOutputDir = Join-Path $repoRoot $OutputDir

$effectiveCodeSignParams = ""
if ($Network -eq "mainnet" -and -not [string]::IsNullOrWhiteSpace($CodeSignParams)) {
  $effectiveCodeSignParams = $CodeSignParams.Trim()
} elseif ($Network -ne "mainnet" -and -not [string]::IsNullOrWhiteSpace($CodeSignParams)) {
  Write-Host "Ignoring Windows code signing parameters for $Network package."
}

if ($Clean) {
  Remove-BuildSubdirectory $resolvedOutputDir
}

$flutterBuildArgs = @(
  "flutter",
  "build",
  "windows",
  "--release",
  "--dart-define=ZCASH_DEFAULT_NETWORK=$NetworkDartDefine",
  "--dart-define=VIZOR_RELEASE_VERSION=$Version",
  "--dart-define=VIZOR_COINGECKO_PRICE_BASE_URL=$CoinGeckoPriceBaseUrl",
  "--dart-define=VIZOR_WALLET_LINK_BACKEND_URL=$WalletLinkBackendUrl"
)

if ($Network -eq "bonsai") {
  $env:VIZOR_BONSAI_REGTEST = "1"
  $flutterBuildArgs += "--dart-define-from-file=scripts/release-config/bonsai.json"
} else {
  $env:VIZOR_BONSAI_REGTEST = ""
}

$cmakeCache = Join-Path $repoRoot "build\windows\$Arch\CMakeCache.txt"
if (Test-Path $cmakeCache) {
  Remove-Item -LiteralPath $cmakeCache -Force
}
Remove-BuildSubdirectory $packDir

& $fvmExe @flutterBuildArgs
if ($LASTEXITCODE -ne 0) {
  throw "Flutter Windows release build failed with exit code $LASTEXITCODE."
}

if (-not (Test-Path $mainExe)) {
  throw "Windows release build did not produce $mainExe"
}
Assert-MsvcRuntimeBundled $packDir $Arch

$packArgs = @(
  "pack",
  "--verbose",
  "--packId", $PackId,
  "--packTitle", $PackTitle,
  "--packVersion", $Version,
  "--channel", $Channel,
  "--packDir", $packDir,
  "--mainExe", "Vizor.exe",
  "--outputDir", $resolvedOutputDir,
  "--icon", (Join-Path $repoRoot "windows\runner\resources\$packageIcon"),
  "--delta", "None",
  "--noPortable",
  "--skipVeloAppCheck"
)

if ($Arch -eq "arm64") {
  $packArgs += @("--runtime", "win-arm64")
}

if ($Msi) {
  $packArgs += "--msi"
}

if (-not [string]::IsNullOrWhiteSpace($effectiveCodeSignParams)) {
  if (-not [string]::IsNullOrWhiteSpace($SignToolPath)) {
    if (-not [System.IO.Path]::IsPathRooted($SignToolPath) -or -not (Test-Path -LiteralPath $SignToolPath -PathType Leaf) -or $SignToolPath.Contains('"')) {
      throw "VIZOR_WINDOWS_SIGNTOOL_PATH must point to an existing absolute SignTool path."
    }
    # Velopack --signParams uses its embedded tool, which may be x64 on ARM64.
    $signTemplate = '"' + $SignToolPath + '" sign ' + $effectiveCodeSignParams + ' {{file}}'
    $packArgs += @("--signTemplate", $signTemplate)
  } else {
    $packArgs += @("--signParams", $effectiveCodeSignParams)
  }

  if (-not [string]::IsNullOrWhiteSpace($CodeSignParallel)) {
    $parsedParallel = 0
    if (-not [int]::TryParse($CodeSignParallel.Trim(), [ref]$parsedParallel) -or $parsedParallel -lt 1) {
      throw "VIZOR_WINDOWS_CODE_SIGN_PARALLEL must be a positive integer."
    }
    $packArgs += @("--signParallel", $parsedParallel.ToString())
  }

  if (-not [string]::IsNullOrWhiteSpace($CodeSignExclude)) {
    $packArgs += @("--signExclude", $CodeSignExclude.Trim())
  }
}

if ($packArgs -contains '--signTemplate' -and [System.IO.Path]::GetExtension($vpkExe) -eq '.exe') {
  . (Join-Path $scriptDir 'windows-native-command.ps1')
  $packExitCode = Invoke-WindowsNativeCommand -FilePath $vpkExe -ArgumentList $packArgs
} else {
  # Preserve the existing x64 invocation and PowerShell-based local fixtures.
  & $vpkExe @packArgs
  $packExitCode = $LASTEXITCODE
}
if ($packExitCode -ne 0) {
  throw "Velopack packaging failed with exit code $packExitCode."
}

if (-not [string]::IsNullOrWhiteSpace($UpdateFeedSigningKey)) {
  $releaseFeedPath = Join-Path $resolvedOutputDir "releases.$Channel.json"
  if (-not (Test-Path $releaseFeedPath)) {
    throw "Could not find Velopack release feed: $releaseFeedPath"
  }
  Write-UpdateFeedSignature $releaseFeedPath $UpdateFeedSigningKey
  $signedPublicKey = Get-UpdateFeedPublicKeyBase64 $UpdateFeedSigningKey
  if ($signedPublicKey.Trim() -ne $env:VIZOR_UPDATE_FEED_PUBLIC_KEY_B64) {
    throw "Signed release feed public key does not match the app build public key."
  }
  Write-Host "Signed Velopack release feed: $releaseFeedPath.sig"
} else {
  Write-Warning "VIZOR_UPDATE_FEED_SIGNING_KEY_B64 is not set. Release feed signature was not created."
}

Write-Host "Velopack $Network $Arch package created in $resolvedOutputDir"
