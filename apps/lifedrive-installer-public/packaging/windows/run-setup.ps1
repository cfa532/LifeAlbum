[CmdletBinding()]
param(
    [switch]$Upgrade
)

$ErrorActionPreference = "Stop"
$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    $elevatedArguments = @(
        "-NoLogo",
        "-NoProfile",
        "-ExecutionPolicy", "Bypass",
        "-File", "`"$PSCommandPath`""
    )
    if ($Upgrade) { $elevatedArguments += "-Upgrade" }
    Start-Process -FilePath "powershell.exe" -Verb RunAs -ArgumentList $elevatedArguments
    exit 0
}

$installRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$nodePath = Join-Path $installRoot "runtime\node.exe"
$launcherPath = Join-Path $installRoot "package\bin\lifedrive.js"
$exitCode = 1

try {
    if (-not (Test-Path -LiteralPath $nodePath -PathType Leaf)) {
        throw "The private Node.js runtime is missing. Reinstall LePan Setup and try again."
    }
    if (-not (Test-Path -LiteralPath $launcherPath -PathType Leaf)) {
        throw "The LePan setup files are incomplete. Reinstall LePan Setup and try again."
    }

    $env:PATH = "$(Split-Path -Parent $nodePath);$env:PATH"
    Write-Host ""
    Write-Host "LePan Setup" -ForegroundColor Cyan
    Write-Host "This window will guide you through setting up your private cloud drive."
    Write-Host ""

    $arguments = @($launcherPath)
    if ($Upgrade) { $arguments += "--upgrade" }
    & $nodePath @arguments
    $exitCode = $LASTEXITCODE
    if ($exitCode -eq 0) {
        Write-Host ""
        Write-Host "LePan setup finished successfully." -ForegroundColor Green
    } else {
        Write-Host ""
        Write-Host "LePan setup stopped with exit code $exitCode." -ForegroundColor Red
    }
} catch {
    Write-Host ""
    Write-Host "LePan setup stopped: $($_.Exception.Message)" -ForegroundColor Red
    $exitCode = 1
}

Write-Host ""
[void](Read-Host "Press Enter to close this window")
exit $exitCode
