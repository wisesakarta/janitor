Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$workspaceRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$modulePath = Join-Path $PSScriptRoot "janitor-common.psm1"
$configPath = Join-Path $workspaceRoot "configs\janitor-targets.json"

Import-Module $modulePath -Force -DisableNameChecking

Ensure-JanitorDirectory -Path (Join-Path $workspaceRoot "logs")
Ensure-JanitorDirectory -Path (Join-Path $workspaceRoot "reports")

$logPath = Join-Path $workspaceRoot ("logs\janitor-healthcheck-{0}.log" -f (New-JanitorTimestamp))
Write-JanitorLog -Level INFO -Message "Starting janitor healthcheck." -LogPath $logPath

$config = Get-JanitorConfig -ConfigPath $configPath
$auditProfile = Resolve-JanitorAuditProfile -Config $config
$targets = Resolve-JanitorTargets -Config $config
$cleanupDrive = if ($config.default_drive) { Resolve-JanitorDriveId -Drive ([string]$config.default_drive) } else { $auditProfile.default_drives[0] }
$allowedCleanupRoots = Resolve-JanitorAllowedCleanupRoots -Config $config -CleanupDrive $cleanupDrive

$targetCount = @($targets).Count
$enabledCount = @($targets | Where-Object { $_.enabled }).Count
$highRiskEnabledCount = @($targets | Where-Object { $_.enabled -and $_.risk -eq "high" }).Count

$driveChecks = foreach ($drive in @($auditProfile.default_drives)) {
    $root = Resolve-JanitorDriveRoot -Drive $drive
    [pscustomobject]@{
        drive = $drive
        root = $root
        accessible = (Test-Path -LiteralPath $root -PathType Container)
    }
}

$blockedRootChecks = foreach ($blocked in @($config.blocked_roots)) {
    $resolved = Resolve-JanitorPath -Path ([string]$blocked)
    [pscustomobject]@{
        blocked_root = [string]$blocked
        resolved_path = $resolved
        exists = (Test-Path -LiteralPath $resolved)
    }
}

$summary = [pscustomobject]@{
    workspace_root = $workspaceRoot.Path
    module_path = $modulePath
    config_path = $configPath
    is_admin = Test-JanitorIsAdmin
    target_count = $targetCount
    enabled_count = $enabledCount
    high_risk_enabled_count = $highRiskEnabledCount
    cleanup_drive = $cleanupDrive
    allowed_cleanup_roots = @($allowedCleanupRoots)
    default_drives = @($auditProfile.default_drives)
    drive_checks = @($driveChecks)
    blocked_root_checks = @($blockedRootChecks)
    audit_profile = [pscustomobject]@{
        large_file_threshold_mb = $auditProfile.large_file_threshold_mb
        top_large_files = $auditProfile.top_large_files
        top_extensions = $auditProfile.top_extensions
        top_directories = $auditProfile.top_directories
        max_files_per_drive = $auditProfile.max_files_per_drive
        duplicate_min_size_mb = $auditProfile.duplicate_min_size_mb
        top_duplicate_groups = $auditProfile.top_duplicate_groups
        adaptive_sample_files = $auditProfile.adaptive_sample_files
        adaptive_target_seconds_per_drive = $auditProfile.adaptive_target_seconds_per_drive
        adaptive_min_files_per_drive = $auditProfile.adaptive_min_files_per_drive
        adaptive_sample_max_seconds = $auditProfile.adaptive_sample_max_seconds
        adaptive_fallback_files_per_drive = $auditProfile.adaptive_fallback_files_per_drive
        adaptive_min_files_per_second = $auditProfile.adaptive_min_files_per_second
    }
}

$summary | Format-List

$inaccessibleDrives = @($driveChecks | Where-Object { -not $_.accessible })
if (@($inaccessibleDrives).Count -gt 0) {
    $driveList = ($inaccessibleDrives | Select-Object -ExpandProperty drive) -join ", "
    Write-JanitorLog -Level WARN -Message ("Some configured drives are not accessible: {0}" -f $driveList) -LogPath $logPath
}

Write-JanitorLog -Level SUCCESS -Message "Healthcheck completed." -LogPath $logPath
$summary
