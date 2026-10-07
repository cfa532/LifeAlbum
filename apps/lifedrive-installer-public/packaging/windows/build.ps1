[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Version,
    [Parameter(Mandatory = $true)]
    [string]$PackageDirectory,
    [Parameter(Mandatory = $true)]
    [string]$OutputDirectory
)

$ErrorActionPreference = "Stop"
$nodeVersion = if ($env:NODE_RUNTIME_VERSION) { $env:NODE_RUNTIME_VERSION } else { "22.23.3" }
$scriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path
$packageDirectoryPath = [IO.Path]::GetFullPath($PackageDirectory)
$outputDirectoryPath = [IO.Path]::GetFullPath($OutputDirectory)
$workDirectory = Join-Path ([IO.Path]::GetTempPath()) "lepan-windows-installer-$([Guid]::NewGuid().ToString('N'))"

if ($Version -notmatch '^\d+\.\d+\.\d+([-.][0-9A-Za-z.-]+)?$') {
    throw "Invalid LePan version: $Version"
}
foreach ($required in @("package.json", "bin\lifedrive.js", "dist\lifedrive-install.ps1", "dist\lifedrive-bundle.tar.gz", "dist\lifedrive-bundle.tar.gz.sha256")) {
    if (-not (Test-Path -LiteralPath (Join-Path $packageDirectoryPath $required) -PathType Leaf)) {
        throw "Package input is missing $required."
    }
}

try {
    New-Item -ItemType Directory -Path $workDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $outputDirectoryPath -Force | Out-Null
    $nodeArchive = "node-v$nodeVersion-win-x64.zip"
    $nodeBaseUrl = "https://nodejs.org/download/release/v$nodeVersion"
    $archivePath = Join-Path $workDirectory $nodeArchive
    $checksumsPath = Join-Path $workDirectory "SHASUMS256.txt"
    Invoke-WebRequest -UseBasicParsing -Uri "$nodeBaseUrl/SHASUMS256.txt" -OutFile $checksumsPath
    Invoke-WebRequest -UseBasicParsing -Uri "$nodeBaseUrl/$nodeArchive" -OutFile $archivePath

    $checksumLine = Get-Content -LiteralPath $checksumsPath | Where-Object { $_ -match "  $([Regex]::Escape($nodeArchive))$" } | Select-Object -First 1
    if (-not $checksumLine) { throw "Node.js checksum was not found for $nodeArchive." }
    $expectedHash = ($checksumLine -split '\s+')[0].ToUpperInvariant()
    $actualHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $archivePath).Hash.ToUpperInvariant()
    if ($actualHash -ne $expectedHash) { throw "Node.js checksum verification failed for $nodeArchive." }

    $expandedDirectory = Join-Path $workDirectory "node-expanded"
    Expand-Archive -LiteralPath $archivePath -DestinationPath $expandedDirectory
    $nodeSource = Join-Path $expandedDirectory "node-v$nodeVersion-win-x64"
    $sourceDirectory = Join-Path $workDirectory "source"
    $runtimeDirectory = Join-Path $sourceDirectory "runtime"
    $embeddedPackageDirectory = Join-Path $sourceDirectory "package"
    New-Item -ItemType Directory -Path $runtimeDirectory -Force | Out-Null
    New-Item -ItemType Directory -Path $embeddedPackageDirectory -Force | Out-Null
    Copy-Item -Path (Join-Path $nodeSource "*") -Destination $runtimeDirectory -Recurse -Force
    Copy-Item -Path (Join-Path $packageDirectoryPath "*") -Destination $embeddedPackageDirectory -Recurse -Force
    # Native setup runs the launcher directly, without npx resolving libraries.
    # Run npm inside the folder: with --prefix, a folder on another drive (the temporary
    # folder is on C:, the checkout on D:) made npm read the checkout's package.json instead.
    Push-Location -LiteralPath $embeddedPackageDirectory
    try {
        & npm.cmd install --omit=dev --ignore-scripts --no-package-lock
        $installExit = $LASTEXITCODE
    } finally { Pop-Location }
    if ($installExit -ne 0) { throw "Could not install the setup runtime dependencies." }
    Copy-Item -LiteralPath (Join-Path $scriptDirectory "run-setup.ps1") -Destination $sourceDirectory

    $iscc = @(
        "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
        "$env:ProgramFiles\Inno Setup 6\ISCC.exe"
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
    if (-not $iscc) { throw "Inno Setup 6 was not found." }

    & $iscc "/DAppVersion=$Version" "/DSourceDir=$sourceDirectory" "/DOutputDir=$outputDirectoryPath" (Join-Path $scriptDirectory "LePanInstaller.iss")
    if ($LASTEXITCODE -ne 0) { throw "Inno Setup failed with exit code $LASTEXITCODE." }
} finally {
    if (Test-Path -LiteralPath $workDirectory) {
        Remove-Item -LiteralPath $workDirectory -Recurse -Force
    }
}
