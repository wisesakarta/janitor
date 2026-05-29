[CmdletBinding()]
param(
    [string[]]$Drives = @(),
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
    [switch]$SkipTargetInventory,
    [string]$ConfigPath = (Join-Path $PSScriptRoot "..\configs\janitor-targets.json")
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
$logPath = Join-Path $logsDir ("janitor-analyze-{0}.log" -f $runId)

$config = Get-JanitorConfig -ConfigPath $ConfigPath
$auditProfile = Resolve-JanitorAuditProfile -Config $config

$rawDriveTokens = [System.Collections.Generic.List[string]]::new()
foreach ($token in @($Drives)) {
    foreach ($part in @(([string]$token) -split '[,;\s]+')) {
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
    throw (New-JanitorErrorMessage -Code "JNR404" -Message "No drives configured for analysis.")
}

$effectiveTopDirectories = if ($Top -gt 0) { $Top } else { [int]$auditProfile.top_directories }
$effectiveLargeFileThresholdMb = if ($LargeFileThresholdMb -ge 0) { $LargeFileThresholdMb } else { [int]$auditProfile.large_file_threshold_mb }
$effectiveTopLargeFiles = if ($TopLargeFiles -gt 0) { $TopLargeFiles } else { [int]$auditProfile.top_large_files }
$effectiveTopExtensions = if ($TopExtensions -gt 0) { $TopExtensions } else { [int]$auditProfile.top_extensions }
$effectiveTopDuplicateGroups = if ($TopDuplicateGroups -gt 0) { $TopDuplicateGroups } else { [int]$auditProfile.top_duplicate_groups }
$effectiveMaxFilesPerDrive = if ($MaxFilesPerDrive -gt 0) { $MaxFilesPerDrive } else { [int]$auditProfile.max_files_per_drive }
$effectiveDuplicateMinSizeMb = if ($DuplicateMinSizeMb -ge 0) { $DuplicateMinSizeMb } else { [double]$auditProfile.duplicate_min_size_mb }
$effectiveThrottleLimit = if ($ThrottleLimit -gt 0) { $ThrottleLimit } else { 1 }

$effectiveAdaptiveSampleFiles = if ($AdaptiveSampleFiles -gt 0) { $AdaptiveSampleFiles } else { [int]$auditProfile.adaptive_sample_files }
$effectiveAdaptiveTargetSecondsPerDrive = if ($AdaptiveTargetSecondsPerDrive -gt 0) { $AdaptiveTargetSecondsPerDrive } else { [int]$auditProfile.adaptive_target_seconds_per_drive }
$effectiveAdaptiveMinFilesPerDrive = if ($AdaptiveMinFilesPerDrive -gt 0) { $AdaptiveMinFilesPerDrive } else { [int]$auditProfile.adaptive_min_files_per_drive }
$effectiveAdaptiveSampleMaxSeconds = if ($AdaptiveSampleMaxSeconds -gt 0) { $AdaptiveSampleMaxSeconds } else { [int]$auditProfile.adaptive_sample_max_seconds }
$effectiveAdaptiveFallbackFilesPerDrive = if ([int]$auditProfile.adaptive_fallback_files_per_drive -gt 0) { [int]$auditProfile.adaptive_fallback_files_per_drive } else { 20000 }
$effectiveAdaptiveMinFilesPerSecond = if ([double]$auditProfile.adaptive_min_files_per_second -gt 0) { [double]$auditProfile.adaptive_min_files_per_second } else { 12.0 }

$largeFileThresholdBytes = [double]($effectiveLargeFileThresholdMb * 1MB)
$duplicateMinSizeBytes = [double]($effectiveDuplicateMinSizeMb * 1MB)
$excludePaths = @($auditProfile.exclude_paths)

Write-JanitorLog -Level INFO -Message ("Analyze started. drives={0} mode={1}" -f ($effectiveDrives -join ","), $(if ($VeryDeep) { "very-deep" } else { "deep" })) -LogPath $logPath

$driveAnalysis = @()
$useParallel = $ParallelDrives -and (@($effectiveDrives).Count -gt 1)
$driveMaxFilesByDrive = @{}
foreach ($drive in $effectiveDrives) {
    $driveMaxFilesByDrive[$drive] = [int]$effectiveMaxFilesPerDrive
}

$adaptiveSummary = [pscustomobject]@{
    enabled = $false
    sample_files = $null
    target_seconds_per_drive = $null
    min_files_per_drive = $null
    sample_max_seconds = $null
    fallback_files_per_drive = $null
    min_files_per_second = $null
    average_files_per_second = $null
    throttle_limit_before = $ThrottleLimit
    throttle_limit_after = $effectiveThrottleLimit
    drive_plans = @()
}

if ($VeryDeep -and $Adaptive) {
    Write-JanitorLog -Level INFO -Message ("Adaptive mode enabled. sample_files={0} target_seconds={1} min_files={2} sample_timeout={3}s" -f $effectiveAdaptiveSampleFiles, $effectiveAdaptiveTargetSecondsPerDrive, $effectiveAdaptiveMinFilesPerDrive, $effectiveAdaptiveSampleMaxSeconds) -LogPath $logPath

    $adaptivePlans = [System.Collections.Generic.List[object]]::new()
    foreach ($drive in $effectiveDrives) {
        Write-JanitorLog -Level INFO -Message ("Adaptive sampling on {0}" -f $drive) -LogPath $logPath
        $sampleInventory = Get-JanitorFileInventory -Drive $drive -ExcludePaths $excludePaths -MaxFiles $effectiveAdaptiveSampleFiles -LogPath $logPath -ProgressInterval 0 -MaxDurationSeconds $effectiveAdaptiveSampleMaxSeconds

        $sampleFiles = [int]$sampleInventory.stats.collected_files
        $sampleSeconds = [double]$sampleInventory.stats.duration_seconds
        if ($sampleSeconds -le 0) {
            $sampleSeconds = 0.01
        }

        $filesPerSecond = [math]::Round(($sampleFiles / $sampleSeconds), 2)
        $estimatedRaw = [int][math]::Floor(($sampleFiles / $sampleSeconds) * $effectiveAdaptiveTargetSecondsPerDrive)
        $estimatedFiles = $estimatedRaw
        $selectionReason = "estimated"

        $fallbackFiles = $effectiveAdaptiveFallbackFilesPerDrive
        if ($fallbackFiles -lt $effectiveAdaptiveMinFilesPerDrive) {
            $fallbackFiles = $effectiveAdaptiveMinFilesPerDrive
        }
        if ($fallbackFiles -gt $effectiveMaxFilesPerDrive) {
            $fallbackFiles = $effectiveMaxFilesPerDrive
        }

        if ($sampleFiles -eq 0) {
            $estimatedFiles = $fallbackFiles
            $selectionReason = "fallback-empty-sample"
        }
        elseif ([bool]$sampleInventory.stats.timed_out -or [bool]$sampleInventory.stats.truncated) {
            if ($sampleFiles -lt $effectiveAdaptiveMinFilesPerDrive) {
                $estimatedFiles = $fallbackFiles
                $selectionReason = "fallback-sample-cutoff"
            }
        }

        if ($filesPerSecond -lt $effectiveAdaptiveMinFilesPerSecond) {
            $estimatedFiles = $fallbackFiles
            $selectionReason = "fallback-low-throughput"
        }

        if ($estimatedFiles -lt $effectiveAdaptiveMinFilesPerDrive) {
            $estimatedFiles = $effectiveAdaptiveMinFilesPerDrive
        }
        if ($estimatedFiles -lt $sampleFiles) {
            $estimatedFiles = $sampleFiles
        }
        if ($estimatedFiles -gt $effectiveMaxFilesPerDrive) {
            $estimatedFiles = $effectiveMaxFilesPerDrive
        }

        $driveMaxFilesByDrive[$drive] = [int]$estimatedFiles

        $adaptivePlans.Add([pscustomobject]@{
                drive = $drive
                sample_collected_files = $sampleFiles
                sample_duration_seconds = [math]::Round($sampleSeconds, 2)
                sample_truncated = [bool]$sampleInventory.stats.truncated
                sample_timed_out = [bool]$sampleInventory.stats.timed_out
                files_per_second = $filesPerSecond
                estimated_files_for_target_seconds = $estimatedRaw
                recommended_max_files_per_drive = [int]$estimatedFiles
                selection_reason = $selectionReason
            })

        Write-JanitorLog -Level INFO -Message ("Adaptive plan {0}: files_per_second={1}; max_files_per_drive={2}; reason={3}" -f $drive, $filesPerSecond, $estimatedFiles, $selectionReason) -LogPath $logPath
    }

    $rateRows = @($adaptivePlans | Where-Object { $_.files_per_second -gt 0 })
    $averageFilesPerSecond = if (@($rateRows).Count -gt 0) {
        [math]::Round((($rateRows | Measure-Object -Property files_per_second -Average).Average), 2)
    }
    else {
        0
    }

    if ($useParallel) {
        if ($averageFilesPerSecond -lt 200) {
            $effectiveThrottleLimit = 1
        }
        elseif ($averageFilesPerSecond -lt 600 -and $effectiveThrottleLimit -gt 2) {
            $effectiveThrottleLimit = 2
        }
    }

    $adaptiveSummary = [pscustomobject]@{
        enabled = $true
        sample_files = $effectiveAdaptiveSampleFiles
        target_seconds_per_drive = $effectiveAdaptiveTargetSecondsPerDrive
        min_files_per_drive = $effectiveAdaptiveMinFilesPerDrive
        sample_max_seconds = $effectiveAdaptiveSampleMaxSeconds
        fallback_files_per_drive = $effectiveAdaptiveFallbackFilesPerDrive
        min_files_per_second = $effectiveAdaptiveMinFilesPerSecond
        average_files_per_second = $averageFilesPerSecond
        throttle_limit_before = $ThrottleLimit
        throttle_limit_after = $effectiveThrottleLimit
        drive_plans = @($adaptivePlans)
    }
}

if ($useParallel) {
    Write-JanitorLog -Level INFO -Message ("Parallel drive scan enabled. throttle={0}" -f $effectiveThrottleLimit) -LogPath $logPath
    try {
        $parallelResult = $effectiveDrives | ForEach-Object -Parallel {
            Import-Module $using:modulePath -Force -DisableNameChecking
            $driveId = Resolve-JanitorDriveId -Drive ([string]$_)
            $maxMap = $using:driveMaxFilesByDrive
            $defaultMaxFiles = [int]$using:effectiveMaxFilesPerDrive
            $maxFiles = if ($maxMap.ContainsKey($driveId)) { [int]$maxMap[$driveId] } else { $defaultMaxFiles }
            Invoke-JanitorDriveAnalysis -Drive $driveId -TopDirectories $using:effectiveTopDirectories -VeryDeep:$using:VeryDeep -ExcludePaths $using:excludePaths -MaxFilesPerDrive $maxFiles -TopExtensions $using:effectiveTopExtensions -TopLargeFiles $using:effectiveTopLargeFiles -LargeFileThresholdBytes $using:largeFileThresholdBytes -DuplicateMinSizeBytes $using:duplicateMinSizeBytes -TopDuplicateGroups $using:effectiveTopDuplicateGroups -LogPath $using:logPath
        } -ThrottleLimit $effectiveThrottleLimit

        $driveAnalysis = @($parallelResult)
    }
    catch {
        Write-JanitorLog -Level WARN -Message ("Parallel mode failed, fallback to sequential scan: {0}" -f $_.Exception.Message) -LogPath $logPath
        $useParallel = $false
    }
}

if (-not $useParallel) {
    $sequential = [System.Collections.Generic.List[object]]::new()
    foreach ($drive in $effectiveDrives) {
        $maxFilesForDrive = if ($driveMaxFilesByDrive.ContainsKey($drive)) { [int]$driveMaxFilesByDrive[$drive] } else { [int]$effectiveMaxFilesPerDrive }
        Write-JanitorLog -Level INFO -Message ("Scanning drive {0}" -f $drive) -LogPath $logPath
        $entry = Invoke-JanitorDriveAnalysis -Drive $drive -TopDirectories $effectiveTopDirectories -VeryDeep:$VeryDeep -ExcludePaths $excludePaths -MaxFilesPerDrive $maxFilesForDrive -TopExtensions $effectiveTopExtensions -TopLargeFiles $effectiveTopLargeFiles -LargeFileThresholdBytes $largeFileThresholdBytes -DuplicateMinSizeBytes $duplicateMinSizeBytes -TopDuplicateGroups $effectiveTopDuplicateGroups -LogPath $logPath
        $sequential.Add($entry)
    }
    $driveAnalysis = @($sequential)
}

$orderedDriveAnalysis = [System.Collections.Generic.List[object]]::new()
foreach ($drive in $effectiveDrives) {
    $match = @($driveAnalysis | Where-Object { $_.drive -eq $drive })
    if (@($match).Count -gt 0) {
        $orderedDriveAnalysis.Add($match[0])
    }
}

$driveAnalysis = @($orderedDriveAnalysis)
$driveSnapshots = @($driveAnalysis | ForEach-Object { $_.snapshot })

$targetInventory = @()
$totalCandidateBytes = [double]0

if (-not $SkipTargetInventory) {
    $targets = Resolve-JanitorTargets -Config $config

    $targetInventory = foreach ($target in $targets) {
        $exists = Test-Path -LiteralPath $target.resolved_path
        $sizeBytes = if ($exists) { Get-JanitorItemSizeBytes -Path $target.resolved_path } else { [double]0 }

        [pscustomobject]@{
            name = $target.name
            risk = $target.risk
            enabled = $target.enabled
            mode = $target.mode
            path = $target.path
            resolved_path = $target.resolved_path
            exists = $exists
            size_bytes = [double]$sizeBytes
            size_human = Convert-JanitorBytesToHuman -Bytes $sizeBytes
        }
    }

    $sum = ($targetInventory | Measure-Object -Property size_bytes -Sum).Sum
    if ($null -ne $sum) {
        $totalCandidateBytes = [double]$sum
    }
}

$summary = [pscustomobject]@{
    run_id = $runId
    generated_at = Get-Date
    mode = if ($VeryDeep) { "very-deep" } else { "deep" }
    parallel = $useParallel
    drives = $effectiveDrives
    drive_snapshot = if (@($driveSnapshots).Count -gt 0) { $driveSnapshots[0] } else { $null }
    drive_snapshots = @($driveSnapshots)
    drive_analysis = @($driveAnalysis)
    target_inventory = @($targetInventory)
    candidate_total_bytes = [double]$totalCandidateBytes
    candidate_total_human = Convert-JanitorBytesToHuman -Bytes $totalCandidateBytes
    parameters = [pscustomobject]@{
        top_directories = $effectiveTopDirectories
        large_file_threshold_mb = $effectiveLargeFileThresholdMb
        top_large_files = $effectiveTopLargeFiles
        top_extensions = $effectiveTopExtensions
        top_duplicate_groups = $effectiveTopDuplicateGroups
        max_files_per_drive = $effectiveMaxFilesPerDrive
        duplicate_min_size_mb = $effectiveDuplicateMinSizeMb
        parallel_drives = $useParallel
        throttle_limit = $effectiveThrottleLimit
        adaptive = $adaptiveSummary
    }
}

$jsonPath = Join-Path $reportsDir ("janitor-analysis-{0}.json" -f $runId)
$mdPath = Join-Path $reportsDir ("janitor-analysis-{0}.md" -f $runId)
Export-JanitorObjectJson -InputObject $summary -Path $jsonPath -Depth 16

$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add("# janitor analysis report") | Out-Null
$lines.Add("") | Out-Null
$lines.Add("generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')") | Out-Null
$lines.Add("run-id: $runId") | Out-Null
$lines.Add("mode: $($summary.mode)") | Out-Null
$lines.Add("parallel: $useParallel") | Out-Null
$lines.Add("drives: $($effectiveDrives -join ', ')") | Out-Null
$lines.Add("adaptive: $($adaptiveSummary.enabled)") | Out-Null
$lines.Add("") | Out-Null

$lines.Add("## execution parameters") | Out-Null
$lines.Add("") | Out-Null
$lines.Add("- top-directories: $effectiveTopDirectories") | Out-Null
$lines.Add("- max-files-per-drive(default): $effectiveMaxFilesPerDrive") | Out-Null
$lines.Add("- throttle-limit: $effectiveThrottleLimit") | Out-Null
if ($adaptiveSummary.enabled) {
    $lines.Add("- adaptive-sample-files: $($adaptiveSummary.sample_files)") | Out-Null
    $lines.Add("- adaptive-target-seconds-per-drive: $($adaptiveSummary.target_seconds_per_drive)") | Out-Null
    $lines.Add("- adaptive-min-files-per-drive: $($adaptiveSummary.min_files_per_drive)") | Out-Null
    $lines.Add("- adaptive-sample-max-seconds: $($adaptiveSummary.sample_max_seconds)") | Out-Null
    $lines.Add("- adaptive-fallback-files-per-drive: $($adaptiveSummary.fallback_files_per_drive)") | Out-Null
    $lines.Add("- adaptive-min-files-per-second: $($adaptiveSummary.min_files_per_second)") | Out-Null
    $lines.Add("- adaptive-average-files-per-second: $($adaptiveSummary.average_files_per_second)") | Out-Null
}
$lines.Add("") | Out-Null

if ($adaptiveSummary.enabled) {
    $lines.Add("## adaptive drive plan") | Out-Null
    $lines.Add("") | Out-Null
    $lines.Add("| drive | sample-files | sample-sec | files/sec | recommended-max-files | sample-truncated | sample-timed-out | reason |") | Out-Null
    $lines.Add("|---|---:|---:|---:|---:|---|---|---|") | Out-Null
    foreach ($plan in @($adaptiveSummary.drive_plans)) {
        $lines.Add("| $($plan.drive) | $($plan.sample_collected_files) | $($plan.sample_duration_seconds) | $($plan.files_per_second) | $($plan.recommended_max_files_per_drive) | $($plan.sample_truncated) | $($plan.sample_timed_out) | $($plan.selection_reason) |") | Out-Null
    }
    $lines.Add("") | Out-Null
}

$lines.Add("## drive snapshots") | Out-Null
$lines.Add("") | Out-Null
$lines.Add("| drive | used | free | total | used% |") | Out-Null
$lines.Add("|---|---:|---:|---:|---:|") | Out-Null
foreach ($snap in $driveSnapshots) {
    $lines.Add("| $($snap.drive) | $($snap.used_gb) GB | $($snap.free_gb) GB | $($snap.total_gb) GB | $($snap.used_percent)% |") | Out-Null
}
$lines.Add("") | Out-Null

foreach ($entry in $driveAnalysis) {
    $lines.Add("## drive $($entry.drive)") | Out-Null
    $lines.Add("") | Out-Null
    $lines.Add("### top directories") | Out-Null
    $lines.Add("") | Out-Null
    $lines.Add("| name | size | path |") | Out-Null
    $lines.Add("|---|---:|---|") | Out-Null
    foreach ($row in @($entry.top_directories)) {
        $lines.Add("| $($row.name) | $($row.size_human) | $($row.path) |") | Out-Null
    }
    $lines.Add("") | Out-Null

    if ($VeryDeep) {
        $stats = $entry.inventory_stats
        $lines.Add("### very-deep inventory stats") | Out-Null
        $lines.Add("") | Out-Null
        $lines.Add("- files collected: $($stats.collected_files)") | Out-Null
        $lines.Add("- bytes collected: $($stats.total_human)") | Out-Null
        $lines.Add("- directories scanned: $($stats.scanned_directories)") | Out-Null
        $lines.Add("- denied directories: $($stats.denied_directories)") | Out-Null
        $lines.Add("- truncated: $($stats.truncated)") | Out-Null
        $lines.Add("- timed-out: $($stats.timed_out)") | Out-Null
        $lines.Add("- max-files-cap: $($stats.max_files)") | Out-Null
        $lines.Add("- max-duration-cap: $($stats.max_duration_seconds) sec") | Out-Null
        $lines.Add("- duration: $($stats.duration_seconds) sec") | Out-Null
        $lines.Add("") | Out-Null

        $lines.Add("### top extensions") | Out-Null
        $lines.Add("") | Out-Null
        $lines.Add("| extension | files | size |") | Out-Null
        $lines.Add("|---|---:|---:|") | Out-Null
        foreach ($row in @($entry.extension_summary)) {
            $lines.Add("| $($row.extension) | $($row.file_count) | $($row.size_human) |") | Out-Null
        }
        $lines.Add("") | Out-Null

        $lines.Add("### largest files") | Out-Null
        $lines.Add("") | Out-Null
        $lines.Add("| size | extension | path |") | Out-Null
        $lines.Add("|---:|---|---|") | Out-Null
        foreach ($row in @($entry.large_files)) {
            $lines.Add("| $($row.size_human) | $($row.extension) | $($row.path) |") | Out-Null
        }
        $lines.Add("") | Out-Null

        $lines.Add("### duplicate candidates (name+size)") | Out-Null
        $lines.Add("") | Out-Null
        $lines.Add("| name | size | copies | potential reclaim |") | Out-Null
        $lines.Add("|---|---:|---:|---:|") | Out-Null
        foreach ($row in @($entry.duplicate_candidates)) {
            $lines.Add("| $($row.name) | $($row.size_human) | $($row.copies) | $($row.potential_reclaim_human) |") | Out-Null
        }
        $lines.Add("") | Out-Null
    }
}

if (-not $SkipTargetInventory) {
    $lines.Add("## configured cleanup targets") | Out-Null
    $lines.Add("") | Out-Null
    $lines.Add("| target | risk | enabled | size | resolved-path |") | Out-Null
    $lines.Add("|---|---|---|---:|---|") | Out-Null
    foreach ($row in @($targetInventory)) {
        $lines.Add("| $($row.name) | $($row.risk) | $($row.enabled) | $($row.size_human) | $($row.resolved_path) |") | Out-Null
    }
    $lines.Add("") | Out-Null
    $lines.Add("- total configured candidate size: $($summary.candidate_total_human)") | Out-Null
}

$lines.Add("") | Out-Null
$lines.Add("- json output: $jsonPath") | Out-Null

Set-Content -LiteralPath $mdPath -Value ($lines -join "`r`n") -Encoding UTF8 -NoNewline
Write-JanitorLog -Level SUCCESS -Message "Analyze completed. Report: $mdPath" -LogPath $logPath

$summary
