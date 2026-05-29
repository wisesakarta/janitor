[CmdletBinding()]
param(
    [string[]]$Drives = @(),
    [string]$CleanupDrive = "",
    [int]$Top = 15,
    [switch]$VeryDeep,
    [switch]$ParallelDrives,
    [int]$ThrottleLimit = 2,
    [switch]$Adaptive,
    [int]$AdaptiveSampleFiles = -1,
    [int]$AdaptiveTargetSecondsPerDrive = -1,
    [int]$AdaptiveMinFilesPerDrive = -1,
    [int]$AdaptiveSampleMaxSeconds = -1,
    [int]$LargeFileThresholdMb = -1,
    [int]$TopLargeFiles = -1,
    [int]$TopExtensions = -1,
    [int]$TopDuplicateGroups = -1,
    [int]$MaxFilesPerDrive = -1,
    [double]$DuplicateMinSizeMb = -1,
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

$config = Get-JanitorConfig -ConfigPath $ConfigPath
$auditProfile = Resolve-JanitorAuditProfile -Config $config

$rawDriveTokens = [System.Collections.Generic.List[string]]::new()
foreach ($token in @($Drives)) {
    foreach ($part in @(([string]$token) -split '[,;\\s]+')) {
        if (-not [string]::IsNullOrWhiteSpace($part)) {
            $rawDriveTokens.Add($part)
        }
    }
}

$effectiveDrives = if ($rawDriveTokens.Count -gt 0) {
    @($rawDriveTokens | ForEach-Object { Resolve-JanitorDriveId -Drive ([string]$_) } | Select-Object -Unique)
}
else {
    @($auditProfile.default_drives)
}

if (@($effectiveDrives).Count -eq 0) {
    throw (New-JanitorErrorMessage -Code "JNR404" -Message "No drives configured for run.")
}

if ([string]::IsNullOrWhiteSpace($CleanupDrive)) {
    if ($config.default_drive) {
        $CleanupDrive = Resolve-JanitorDriveId -Drive ([string]$config.default_drive)
    }
    else {
        $CleanupDrive = $effectiveDrives[0]
    }
}
else {
    $CleanupDrive = Resolve-JanitorDriveId -Drive $CleanupDrive
}

if (-not ($effectiveDrives -contains $CleanupDrive)) {
    $effectiveDrives += $CleanupDrive
}

$runId = New-JanitorTimestamp
$logPath = Join-Path $logsDir ("janitor-run-{0}.log" -f $runId)

Write-JanitorLog -Level INFO -Message "Phase 1/3: pre-analysis" -LogPath $logPath
$preAnalysis = & (Join-Path $PSScriptRoot "janitor-analyze.ps1") -Drives $effectiveDrives -Top $Top -VeryDeep:$VeryDeep -ParallelDrives:$ParallelDrives -ThrottleLimit $ThrottleLimit -Adaptive:$Adaptive -AdaptiveSampleFiles $AdaptiveSampleFiles -AdaptiveTargetSecondsPerDrive $AdaptiveTargetSecondsPerDrive -AdaptiveMinFilesPerDrive $AdaptiveMinFilesPerDrive -AdaptiveSampleMaxSeconds $AdaptiveSampleMaxSeconds -LargeFileThresholdMb $LargeFileThresholdMb -TopLargeFiles $TopLargeFiles -TopExtensions $TopExtensions -TopDuplicateGroups $TopDuplicateGroups -MaxFilesPerDrive $MaxFilesPerDrive -DuplicateMinSizeMb $DuplicateMinSizeMb -ConfigPath $ConfigPath

Write-JanitorLog -Level INFO -Message "Phase 2/3: cleanup execution" -LogPath $logPath
$executeSummary = & (Join-Path $PSScriptRoot "janitor-execute.ps1") -CleanupDrive $CleanupDrive -SnapshotDrives $effectiveDrives -ConfigPath $ConfigPath -Execute:$Execute -Force:$Force -IncludeMediumRisk:$IncludeMediumRisk -IncludeHighRisk:$IncludeHighRisk -IncludeDisabledTargets:$IncludeDisabledTargets -TargetFreeGb $TargetFreeGb

Write-JanitorLog -Level INFO -Message "Phase 3/3: post-analysis" -LogPath $logPath
$postAnalysis = & (Join-Path $PSScriptRoot "janitor-analyze.ps1") -Drives $effectiveDrives -Top $Top -VeryDeep:$VeryDeep -ParallelDrives:$ParallelDrives -ThrottleLimit $ThrottleLimit -Adaptive:$Adaptive -AdaptiveSampleFiles $AdaptiveSampleFiles -AdaptiveTargetSecondsPerDrive $AdaptiveTargetSecondsPerDrive -AdaptiveMinFilesPerDrive $AdaptiveMinFilesPerDrive -AdaptiveSampleMaxSeconds $AdaptiveSampleMaxSeconds -LargeFileThresholdMb $LargeFileThresholdMb -TopLargeFiles $TopLargeFiles -TopExtensions $TopExtensions -TopDuplicateGroups $TopDuplicateGroups -MaxFilesPerDrive $MaxFilesPerDrive -DuplicateMinSizeMb $DuplicateMinSizeMb -ConfigPath $ConfigPath

$preCleanup = @($preAnalysis.drive_snapshots | Where-Object { $_.drive -eq $CleanupDrive })[0]
$postCleanup = @($postAnalysis.drive_snapshots | Where-Object { $_.drive -eq $CleanupDrive })[0]
$deltaFreeGb = [math]::Round(($postCleanup.free_gb - $preCleanup.free_gb), 2)

$runSummary = [pscustomobject]@{
    run_id = $runId
    generated_at = Get-Date
    drives = $effectiveDrives
    cleanup_drive = $CleanupDrive
    pre = $preAnalysis
    execute = $executeSummary
    post = $postAnalysis
    delta_free_gb = $deltaFreeGb
}

$jsonPath = Join-Path $reportsDir ("janitor-run-{0}.json" -f $runId)
$mdPath = Join-Path $reportsDir ("janitor-run-{0}.md" -f $runId)
Export-JanitorObjectJson -InputObject $runSummary -Path $jsonPath -Depth 16

$snapshotRows = ($postAnalysis.drive_snapshots | ForEach-Object { "| $($_.drive) | $($_.used_gb) GB | $($_.free_gb) GB | $($_.used_percent)% |" }) -join "`n"

$md = @"
# janitor end-to-end run

generated: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")
run-id: $runId

## cleanup drive delta

- cleanup drive: $CleanupDrive
- before free: $($preCleanup.free_gb) GB
- after free: $($postCleanup.free_gb) GB
- delta free: $deltaFreeGb GB

## execution mode

- mode: $($executeSummary.mode)
- target achieved: $($executeSummary.target_achieved)
- reclaimed: $($executeSummary.reclaimed_total_human)

## drive snapshots after run

| drive | used | free | used% |
|---|---:|---:|---:|
$snapshotRows
"@

Set-Content -LiteralPath $mdPath -Value $md -Encoding UTF8 -NoNewline
Write-JanitorLog -Level SUCCESS -Message "End-to-end run completed. Report: $mdPath" -LogPath $logPath
$runSummary
