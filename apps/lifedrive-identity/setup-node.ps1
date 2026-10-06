[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$LeitherRoot,
    [switch]$Upgrade
)

$ErrorActionPreference = "Stop"
$taskName = "LifeDrive Identity"
$identityDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$binary = Join-Path $identityDir "lifedrive-identity-windows-amd64.exe"
$root = [IO.Path]::GetFullPath($LeitherRoot)

if (-not (Test-Path -LiteralPath $binary -PathType Leaf)) {
    throw "The release is missing the Windows identity service."
}
if (-not (Test-Path -LiteralPath (Join-Path $root "Leither.exe") -PathType Leaf)) {
    throw "Leither.exe was not found in $root."
}

$principal = [Security.Principal.WindowsPrincipal]::new([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Run Windows Terminal or PowerShell as Administrator."
}

function Protect-PrivateDirectory {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
    $acl = [Security.AccessControl.DirectorySecurity]::new()
    $acl.SetAccessRuleProtection($true, $false)
    $inheritance = [Security.AccessControl.InheritanceFlags]"ContainerInherit, ObjectInherit"
    $propagation = [Security.AccessControl.PropagationFlags]::None
    foreach ($sidText in @("S-1-5-18", "S-1-5-32-544", [Security.Principal.WindowsIdentity]::GetCurrent().User.Value)) {
        $sid = [Security.Principal.SecurityIdentifier]::new($sidText)
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $sid, [Security.AccessControl.FileSystemRights]::FullControl, $inheritance,
            $propagation, [Security.AccessControl.AccessControlType]::Allow)
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}

Protect-PrivateDirectory (Join-Path $root ".lifedrive-household")

$configOutput = & $binary -configure-node $root 2>&1
if ($LASTEXITCODE -ne 0) {
    throw "LifeDrive identity configuration failed: $($configOutput -join ' ')"
}
$config = [string]($configOutput | Select-Object -Last 1)
if (-not [IO.Path]::IsPathRooted($config) -or -not (Test-Path -LiteralPath $config -PathType Leaf)) {
    throw "The identity service returned an invalid configuration path."
}
$expected = Get-Content -LiteralPath $config -Raw | ConvertFrom-Json
$identityArguments = '-config "' + $config + '"'

function Test-ManagedIdentityTask {
    param($Task)
    if (-not $Task -or $Task.Actions.Count -ne 1) { return $false }
    $action = $Task.Actions[0]
    return ([IO.Path]::GetFullPath([Environment]::ExpandEnvironmentVariables($action.Execute)) -eq [IO.Path]::GetFullPath($binary)) -and
        ($action.Arguments -eq $identityArguments) -and
        ([IO.Path]::GetFullPath($action.WorkingDirectory) -eq $root)
}

$existing = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
if ($existing -and -not (Test-ManagedIdentityTask $existing)) {
    throw "A different scheduled task named '$taskName' already exists. It was not replaced."
}

if ($existing) {
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        if ((Get-ScheduledTask -TaskName $taskName).State -ne "Running") { break }
        Start-Sleep -Seconds 1
    }
}

$invitation = $null
if (-not $Upgrade) {
    $invitationOutput = & $binary -config $config -issue-setup 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "Could not create the one-time mobile invitation: $($invitationOutput -join ' ')"
    }
    $invitation = $invitationOutput -join [Environment]::NewLine
    try { $null = $invitation | ConvertFrom-Json } catch { throw "The identity service returned an invalid invitation." }
}

$action = New-ScheduledTaskAction -Execute $binary -Argument $identityArguments -WorkingDirectory $root
$trigger = New-ScheduledTaskTrigger -AtStartup
$trigger.Delay = "PT30S"
$taskPrincipal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest
$settingsParameters = @{
    AllowStartIfOnBatteries = $true
    DontStopIfGoingOnBatteries = $true
    ExecutionTimeLimit = [TimeSpan]::Zero
    RestartCount = 999
    RestartInterval = (New-TimeSpan -Minutes 1)
    StartWhenAvailable = $true
    MultipleInstances = "IgnoreNew"
}
$settings = New-ScheduledTaskSettingsSet @settingsParameters
$definition = New-ScheduledTask -Action $action -Trigger $trigger -Principal $taskPrincipal -Settings $settings -Description "LifeDrive household identity service"
Register-ScheduledTask -TaskName $taskName -InputObject $definition -Force | Out-Null
Start-ScheduledTask -TaskName $taskName

$ready = $false
for ($attempt = 0; $attempt -lt 30; $attempt++) {
    try {
        $health = Invoke-RestMethod -Uri "http://127.0.0.1:4811/health" -TimeoutSec 2
        if ($health.service -eq "lifedrive-identity" -and $health.node_id -eq $expected.node_id) {
            $ready = $true
            break
        }
    } catch {}
    Start-Sleep -Seconds 1
}
if (-not $ready) {
    throw "LifeDrive identity did not become ready. Check Task Scheduler history for '$taskName'."
}

if ($Upgrade) {
    Write-Host "LifeDrive identity restarted with the upgraded files. Existing users and keys were preserved."
    return
}

Write-Output $invitation
Write-Host ""
Write-Host "Keep the invitation above private. It expires in ten minutes."
Write-Host "On iPhone or Android: Settings -> Set up users. Paste the invitation above."
Write-Host "LifeDrive identity now starts automatically with Windows. Leither was not restarted."
if ($env:LIFEDRIVE_PAIRING_RESULT) {
    [IO.File]::WriteAllText($env:LIFEDRIVE_PAIRING_RESULT, $invitation, [Text.UTF8Encoding]::new($false))
    # This directory has an explicit private ACL, including on existing nodes.
    [IO.File]::WriteAllText(($env:LIFEDRIVE_PAIRING_RESULT + ".directory"), (Join-Path $root ".lifedrive-household"), [Text.UTF8Encoding]::new($false))
}
