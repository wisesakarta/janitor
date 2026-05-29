[CmdletBinding()]
param(
    [string]$CleanupDrive = "",
    [string[]]$SnapshotDrives = @(),
    [string]$ConfigPath = (Join-Path $PSScriptRoot "..\configs\janitor-targets.json"),
    [switch]$Execute,
    [switch]$Force,
    [switch]$IncludeMediumRisk,
    [switch]$IncludeHighRisk,
    [switch]$IncludeDisabledTargets,
    [double]$TargetFreeGb = -1
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$workspaceRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$modulePath = Join-Path $PSScriptRoot "janitor-common.psm1"
Import-Module $modulePath -Force -DisableNameChecking

$reportsDir = Join-Path $workspaceRoot "reports"
$logsDir = Join-Path $workspaceRoot "logs"
Ensure-JanitorDirectory -Path $reportsDir
Ensure-JanitorDirectory -Path $logsDir

$runId = New-JanitorTimestamp
$logPath = Join-Path $logsDir ("janitor-execute-{0}.log" -f $runId)

$config = Get-JanitorConfig -ConfigPath $ConfigPath
$auditProfile = Resolve-JanitorAuditProfile -Config $config

if ([string]::IsNullOrWhiteSpace($CleanupDrive)) {
    if ($config.default_drive) {
        $CleanupDrive = Resolve-JanitorDriveId -Drive ([string]$config.default_drive)
    }
    else {
        $CleanupDrive = $auditProfile.default_drives[0]
    }
}
else {
    $CleanupDrive = Resolve-JanitorDriveId -Drive $CleanupDrive
}

$rawSnapshotDriveTokens = [System.Collections.Generic.List[string]]::new()
foreach ($token in @($SnapshotDrives)) {
    foreach ($part in @(([string]$token) -split '[,;\\s]+')) {
        if (-not [string]::IsNullOrWhiteSpace($part)) {
            $rawSnapshotDriveTokens.Add($part)
        }
    }
}

$effectiveSnapshotDrives = if ($rawSnapshotDriveTokens.Count -gt 0) {
    @($rawSnapshotDriveTokens | ForEach-Object { Resolve-JanitorDriveId -Drive ([string]$_) } | Select-Object -Unique)
}
else {
    @($auditProfile.default_drives)
}

if (@($effectiveSnapshotDrives).Count -eq 0) {
    $effectiveSnapshotDrives = @($CleanupDrive)
}
elseif (-not ($effectiveSnapshotDrives -contains $CleanupDrive)) {
    $effectiveSnapshotDrives += $CleanupDrive
}

$defaultTargetFreeGb = [double]$config.target_free_gb
if ($TargetFreeGb -lt 0) {
    $TargetFreeGb = $defaultTargetFreeGb
}

if ($Execute) {
    if (-not (Test-JanitorIsAdmin)) {
        throw (New-JanitorErrorMessage -Code "JNR405" -Message "Execution mode requires Administrator shell.")
    }
    if (-not $Force) {
        throw (New-JanitorErrorMessage -Code "JNR406" -Message "Execution mode requires -Force to prevent accidental destructive runs.")
    }
}

$allowedRisks = @("low")
if ($IncludeMediumRisk) { $allowedRisks += "medium" }
if ($IncludeHighRisk) { $allowedRisks += "high" }

$targets = Resolve-JanitorTargets -Config $config |
Where-Object {
    ($IncludeDisabledTargets -or $_.enabled) -and ($allowedRisks -contains $_.risk)
}
$selectedTargetCount = @($targets).Count

$blockedRoots = @($config.blocked_roots | ForEach-Object { Resolve-JanitorPath -Path ([string]$_) })
$blockedRoots += (Resolve-JanitorPath -Path $workspaceRoot.Path)
$allowedCleanupRoots = Resolve-JanitorAllowedCleanupRoots -Config $config -CleanupDrive $CleanupDrive

$preSnapshots = foreach ($drive in $effectiveSnapshotDrives) {
    Get-JanitorDriveSnapshot -Drive $drive
}
$preCleanupDrive = @($preSnapshots | Where-Object { $_.drive -eq $CleanupDrive })[0]

Write-JanitorLog -Level INFO -Message ("Run mode: {0}; cleanup_drive={1}; selected targets={2}" -f ($(if ($Execute) { "EXECUTE" } else { "DRY-RUN" }), $CleanupDrive, $selectedTargetCount)) -LogPath $logPath

$results = foreach ($target in $targets) {
    Invoke-JanitorDeleteTarget -Target $target -BlockedRoots $blockedRoots -AllowedRoots $allowedCleanupRoots -Execute:$Execute -LogPath $logPath
}

$postSnapshots = foreach ($drive in $effectiveSnapshotDrives) {
    Get-JanitorDriveSnapshot -Drive $drive
}
$postCleanupDrive = @($postSnapshots | Where-Object { $_.drive -eq $CleanupDrive })[0]

$plannedBytes = ($results | Measure-Object -Property before_bytes -Sum).Sum
if ($null -eq $plannedBytes) { $plannedBytes = 0 }
$reclaimedBytes = ($results | Measure-Object -Property reclaimed_bytes -Sum).Sum
if ($null -eq $reclaimedBytes) { $reclaimedBytes = 0 }
$failedByErrorCode = @(
    $results |
    Where-Object { $_.status -eq "failed" -and -not [string]::IsNullOrWhiteSpace($_.error_code) } |
    Group-Object -Property error_code |
    Sort-Object Count -Descending |
    ForEach-Object {
        [pscustomobject]@{
            error_code = [string]$_.Name
            count = [int]$_.Count
        }
    }
)

$summary = [pscustomobject]@{
    run_id = $runId
    generated_at = Get-Date
    mode = if ($Execute) { "execute" } else { "dry-run" }
    cleanup_drive = $CleanupDrive
    snapshot_drives = $effectiveSnapshotDrives
    risk_levels = $allowedRisks
    target_free_gb = $TargetFreeGb
    allowed_cleanup_roots = @($allowedCleanupRoots)
    pre_drive = $preCleanupDrive
    post_drive = $postCleanupDrive
    pre_snapshots = @($preSnapshots)
    post_snapshots = @($postSnapshots)
    selected_target_count = $selectedTargetCount
    results = $results
    planned_total_bytes = [double]$plannedBytes
    planned_total_human = Convert-JanitorBytesToHuman -Bytes $plannedBytes
    reclaimed_total_bytes = [double]$reclaimedBytes
    reclaimed_total_human = Convert-JanitorBytesToHuman -Bytes $reclaimedBytes
    failed_by_error_code = $failedByErrorCode
    delta_free_gb = [math]::Round(($postCleanupDrive.free_gb - $preCleanupDrive.free_gb), 2)
    target_achieved = ($postCleanupDrive.free_gb -ge $TargetFreeGb)
}

$jsonPath = Join-Path $reportsDir ("janitor-execute-{0}.json" -f $runId)
$mdPath = Join-Path $reportsDir ("janitor-execute-{0}.md" -f $runId)
Export-JanitorObjectJson -InputObject $summary -Path $jsonPath -Depth 12

$resultRows = ($results | ForEach-Object { "| $($_.name) | $($_.risk) | $($_.status) | $($_.error_code) | $($_.reclaimed_human) | $($_.resolved_path) |" }) -join "`n"
$snapshotRows = ($summary.post_snapshots | ForEach-Object { "| $($_.drive) | $($_.used_gb) GB | $($_.free_gb) GB | $($_.used_percent)% |" }) -join "`n"
$failureRows = ($failedByErrorCode | ForEach-Object { "| $($_.error_code) | $($_.count) |" }) -join "`n"

$md = @"
# janitor execute report

generated: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
run-id: $runId
mode: $($summary.mode)

## cleanup drive outcome

| metric | before | after |
|---|---:|---:|
| free on $CleanupDrive | $($preCleanupDrive.free_gb) GB | $($postCleanupDrive.free_gb) GB |
| used on $CleanupDrive | $($preCleanupDrive.used_gb) GB | $($postCleanupDrive.used_gb) GB |

- target free: $TargetFreeGb GB
- target achieved: $($summary.target_achieved)
- total planned: $($summary.planned_total_human)
- total reclaimed: $($summary.reclaimed_total_human)

## snapshot drives after run

| drive | used | free | used% |
|---|---:|---:|---:|
$snapshotRows

## target results

| target | risk | status | error-code | reclaimed | path |
|---|---|---|---|---:|---|
$resultRows
"@

if (@($failedByErrorCode).Count -gt 0) {
    $md += @"

## failure summary

| error-code | count |
|---|---:|
$failureRows
"@
}

Set-Content -LiteralPath $mdPath -Value $md -Encoding UTF8 -NoNewline

if ($summary.target_achieved) {
    Write-JanitorLog -Level SUCCESS -Message "Target free space achieved." -LogPath $logPath
}
else {
    Write-JanitorLog -Level WARN -Message "Target free space not achieved yet." -LogPath $logPath
}

Write-JanitorLog -Level SUCCESS -Message "Execution report: $mdPath" -LogPath $logPath
$summary
