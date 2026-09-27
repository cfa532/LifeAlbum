[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$Domain,
    [string]$PhotoListen = "0.0.0.0:8443",
    [string]$Config,
    [string]$Binary,
    [string]$ServiceName = "LifeDriveIdentity",
    [switch]$AgreeAcmeTerms
)

$ErrorActionPreference = "Stop"
if (-not $AgreeAcmeTerms) {
    throw "Automatic HTTPS requires -AgreeAcmeTerms."
}

$identityDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Split-Path -Parent $identityDir
if (-not $Config) { $Config = Join-Path $root ".lifedrive-household\identity.json" }
if (-not $Binary) { $Binary = Join-Path $identityDir "lifedrive-identity-windows-amd64.exe" }
if (-not (Test-Path -LiteralPath $Config -PathType Leaf)) { throw "Missing identity configuration: $Config" }
if (-not (Test-Path -LiteralPath $Binary -PathType Leaf)) { throw "Missing identity binary: $Binary" }

$saved = Get-Content -LiteralPath $Config -Raw | ConvertFrom-Json
if ($saved.transport -ne "leither" -or -not $saved.state_dir -or -not $saved.node_id) {
    throw "This is not a complete LifeDrive identity configuration."
}
$stateDir = [string]$saved.state_dir
if (-not (Test-Path -LiteralPath $stateDir -PathType Container)) {
    throw "The configured private state directory is unavailable."
}
$lock = Join-Path $stateDir "photo-https-setup.lock"
try {
    New-Item -ItemType Directory -Path $lock -ErrorAction Stop | Out-Null
} catch {
    throw "Another photo HTTPS setup is running, or $lock needs manual removal after an interrupted setup."
}
$backup = Join-Path $stateDir ("identity-before-photo-https-{0}.json" -f (Get-Date -Format "yyyyMMddHHmmssfff"))
$configured = $false
$success = $false

try {
    Copy-Item -LiteralPath $Config -Destination $backup
    & $Binary -config $Config -configure-photo-acme ("https://" + $Domain) -photo-upload-listen $PhotoListen -agree-acme-terms
    if ($LASTEXITCODE -ne 0) { throw "The identity service rejected the photo HTTPS configuration." }
    $configured = $true

    $service = Get-Service -Name $ServiceName -ErrorAction Stop
    Restart-Service -InputObject $service
    $service.WaitForStatus([System.ServiceProcess.ServiceControllerStatus]::Running, [TimeSpan]::FromSeconds(30))

    $health = Invoke-RestMethod -Uri "http://127.0.0.1:4811/health" -TimeoutSec 5
    if ($health.service -ne "lifedrive-identity" -or $health.node_id -ne $saved.node_id) {
        throw "A different service answered on the LifeDrive identity port."
    }

    $port = ($PhotoListen -split ":")[-1]
    $status = & curl.exe --silent --show-error --output NUL --write-out "%{http_code}" `
        --max-time 180 --connect-to ("{0}:443:127.0.0.1:{1}" -f $Domain, $port) `
        ("https://{0}/v1/photo-control" -f $Domain)
    if ($LASTEXITCODE -ne 0 -or $status -ne "405") {
        throw "Certificate issuance failed. Confirm DNS and public TCP 443 forwarding, then retry."
    }
    $success = $true
    Write-Host "Photo HTTPS is ready at https://$Domain. Keep public TCP 443 forwarded to $PhotoListen. Port 80 is not needed."
    Write-Host "The certificate account and renewed certificates stay private in $stateDir\photo-acme."
    Write-Host "Leither was not restarted. Reopen LePan on paired iPhones to discover the endpoint."
} finally {
    if (-not $success -and $configured) {
        Copy-Item -LiteralPath $backup -Destination $Config -Force
        try { Restart-Service -Name $ServiceName } catch {}
        Write-Warning "Photo HTTPS setup failed. The previous identity configuration was restored."
    }
    Remove-Item -LiteralPath $lock -Force -ErrorAction SilentlyContinue
}
