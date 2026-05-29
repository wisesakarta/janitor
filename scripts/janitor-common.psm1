Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function New-JanitorTimestamp {
    [CmdletBinding()]
    param()
    Get-Date -Format "yyyyMMdd-HHmmss"
}

function Ensure-JanitorDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Write-JanitorLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet("INFO", "WARN", "ERROR", "SUCCESS", "DRYRUN")][string]$Level,
        [Parameter(Mandatory)][string]$Message,
        [string]$LogPath
    )

    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Level, $Message

    switch ($Level) {
        "INFO" { Write-Host $line -ForegroundColor Cyan }
        "WARN" { Write-Host $line -ForegroundColor Yellow }
        "ERROR" { Write-Host $line -ForegroundColor Red }
        "SUCCESS" { Write-Host $line -ForegroundColor Green }
        "DRYRUN" { Write-Host $line -ForegroundColor Magenta }
    }

    if ($LogPath) {
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    }
}

function New-JanitorErrorMessage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Code,
        [Parameter(Mandatory)][string]$Message
    )

    return "[{0}] {1}" -f $Code, $Message
}

function Resolve-JanitorErrorCode {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Management.Automation.ErrorRecord]$ErrorRecord
    )

    $message = [string]$ErrorRecord.Exception.Message
    if ($message -match '^\[(JNR\d{3})\]') {
        return $matches[1]
    }

    if ($ErrorRecord.Exception -is [System.UnauthorizedAccessException]) {
        return "JNR401"
    }

    if ($ErrorRecord.Exception -is [System.IO.IOException]) {
        return "JNR403"
    }

    if ($message -match '(?i)path.*not found|cannot find path|could not find') {
        return "JNR402"
    }

    return "JNR000"
}

function Resolve-JanitorPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )

    $expanded = [Environment]::ExpandEnvironmentVariables($Path)
    $candidate = if ([System.IO.Path]::IsPathRooted($expanded)) {
        $expanded
    }
    else {
        Join-Path (Get-Location) $expanded
    }

    try {
        return (Resolve-Path -LiteralPath $candidate -ErrorAction Stop).Path
    }
    catch {
        return [System.IO.Path]::GetFullPath($candidate)
    }
}

function Normalize-JanitorPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )

    $normalized = [System.IO.Path]::GetFullPath($Path)
    return $normalized.TrimEnd('\\')
}

function Test-JanitorPathUnderRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root
    )

    $pathNorm = (Normalize-JanitorPath -Path $Path).ToLowerInvariant()
    $rootNorm = (Normalize-JanitorPath -Path $Root).ToLowerInvariant()

    if ($pathNorm -eq $rootNorm) {
        return $true
    }

    $prefix = [string]::Concat($rootNorm, '\')
    return $pathNorm.StartsWith($prefix)
}

function Convert-JanitorBytesToHuman {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][double]$Bytes
    )

    if ($Bytes -ge 1TB) { return "{0:N2} TB" -f ($Bytes / 1TB) }
    if ($Bytes -ge 1GB) { return "{0:N2} GB" -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return "{0:N2} MB" -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return "{0:N2} KB" -f ($Bytes / 1KB) }
    return "{0:N0} B" -f $Bytes
}

function Resolve-JanitorDriveId {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Drive
    )

    $id = $Drive.Trim()
    if ($id.EndsWith("\\")) {
        $id = $id.Substring(0, $id.Length - 1)
    }

    if ($id -notmatch '^[a-zA-Z]:$') {
        throw (New-JanitorErrorMessage -Code "JNR101" -Message "Invalid drive identifier: $Drive")
    }

    return $id.ToUpperInvariant()
}

function Resolve-JanitorDriveRoot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Drive
    )

    $id = Resolve-JanitorDriveId -Drive $Drive
    return "{0}\\" -f $id
}

function Get-JanitorItemSizeBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return [double]0
    }

    $item = Get-Item -LiteralPath $Path -Force
    if (-not $item.PSIsContainer) {
        return [double]$item.Length
    }

    $measure = Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum

    if ($null -eq $measure -or $null -eq $measure.Sum) {
        return [double]0
    }

    return [double]$measure.Sum
}

function Test-JanitorIsAdmin {
    [CmdletBinding()]
    param()

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-JanitorDriveSnapshot {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Drive
    )

    $driveId = Resolve-JanitorDriveId -Drive $Drive
    $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$driveId'"
    if (-not $disk) {
        throw (New-JanitorErrorMessage -Code "JNR101" -Message "Drive not found: $driveId")
    }

    $used = [double]($disk.Size - $disk.FreeSpace)

    [pscustomobject]@{
        drive = $driveId
        total_bytes = [double]$disk.Size
        used_bytes = $used
        free_bytes = [double]$disk.FreeSpace
        total_gb = [math]::Round(($disk.Size / 1GB), 2)
        used_gb = [math]::Round(($used / 1GB), 2)
        free_gb = [math]::Round(($disk.FreeSpace / 1GB), 2)
        used_percent = [math]::Round(($used / $disk.Size) * 100, 2)
    }
}

function Get-JanitorTopDirectories {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Drive,
        [int]$Top = 15
    )

    $driveRoot = Resolve-JanitorDriveRoot -Drive $Drive
    $dirs = Get-ChildItem -LiteralPath $driveRoot -Directory -Force -ErrorAction SilentlyContinue
    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($dir in $dirs) {
        $bytes = Get-JanitorItemSizeBytes -Path $dir.FullName
        $results.Add([pscustomobject]@{
            name = $dir.Name
            path = $dir.FullName
            size_bytes = [double]$bytes
            size_human = Convert-JanitorBytesToHuman -Bytes $bytes
            size_gb = [math]::Round(($bytes / 1GB), 3)
        })
    }

    return @($results | Sort-Object size_bytes -Descending | Select-Object -First $Top)
}

function Get-JanitorConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ConfigPath
    )

    if (-not (Test-Path -LiteralPath $ConfigPath -PathType Leaf)) {
        throw (New-JanitorErrorMessage -Code "JNR404" -Message "Config file not found: $ConfigPath")
    }

    $raw = Get-Content -LiteralPath $ConfigPath -Raw
    $config = $raw | ConvertFrom-Json

    if (-not $config.targets) {
        throw (New-JanitorErrorMessage -Code "JNR404" -Message "Invalid config: 'targets' section is missing")
    }

    if (-not $config.blocked_roots) {
        throw (New-JanitorErrorMessage -Code "JNR404" -Message "Invalid config: 'blocked_roots' section is missing")
    }

    if (-not $config.allowed_cleanup_roots) {
        $config | Add-Member -NotePropertyName allowed_cleanup_roots -NotePropertyValue @(
            "%LOCALAPPDATA%",
            "%APPDATA%",
            "%USERPROFILE%\\.gemini",
            '{cleanup_drive}\$Recycle.Bin'
        )
    }

    return $config
}

function Resolve-JanitorAuditProfile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config
    )

    $rawProfile = $Config.audit_profile
    $defaultDrives = @()

    if ($rawProfile -and $rawProfile.default_drives) {
        $defaultDrives = @($rawProfile.default_drives | ForEach-Object { Resolve-JanitorDriveId -Drive ([string]$_) })
    }
    elseif ($Config.default_drives) {
        $defaultDrives = @($Config.default_drives | ForEach-Object { Resolve-JanitorDriveId -Drive ([string]$_) })
    }
    elseif ($Config.default_drive) {
        $defaultDrives = @(Resolve-JanitorDriveId -Drive ([string]$Config.default_drive))
    }
    else {
        $defaultDrives = @("C:", "D:", "E:") | ForEach-Object { Resolve-JanitorDriveId -Drive $_ }
    }

    $profile = [pscustomobject]@{
        default_drives = @($defaultDrives | Select-Object -Unique)
        large_file_threshold_mb = if ($rawProfile -and $rawProfile.large_file_threshold_mb) { [int]$rawProfile.large_file_threshold_mb } else { 512 }
        top_large_files = if ($rawProfile -and $rawProfile.top_large_files) { [int]$rawProfile.top_large_files } else { 100 }
        top_extensions = if ($rawProfile -and $rawProfile.top_extensions) { [int]$rawProfile.top_extensions } else { 30 }
        top_directories = if ($rawProfile -and $rawProfile.top_directories) { [int]$rawProfile.top_directories } else { 20 }
        max_files_per_drive = if ($rawProfile -and $rawProfile.max_files_per_drive) { [int]$rawProfile.max_files_per_drive } else { 300000 }
        duplicate_min_size_mb = if ($rawProfile -and $rawProfile.duplicate_min_size_mb) { [int]$rawProfile.duplicate_min_size_mb } else { 50 }
        top_duplicate_groups = if ($rawProfile -and $rawProfile.top_duplicate_groups) { [int]$rawProfile.top_duplicate_groups } else { 100 }
        adaptive_sample_files = if ($rawProfile -and $rawProfile.adaptive_sample_files) { [int]$rawProfile.adaptive_sample_files } else { 1000 }
        adaptive_target_seconds_per_drive = if ($rawProfile -and $rawProfile.adaptive_target_seconds_per_drive) { [int]$rawProfile.adaptive_target_seconds_per_drive } else { 180 }
        adaptive_min_files_per_drive = if ($rawProfile -and $rawProfile.adaptive_min_files_per_drive) { [int]$rawProfile.adaptive_min_files_per_drive } else { 1500 }
        adaptive_sample_max_seconds = if ($rawProfile -and $rawProfile.adaptive_sample_max_seconds) { [int]$rawProfile.adaptive_sample_max_seconds } else { 30 }
        adaptive_fallback_files_per_drive = if ($rawProfile -and $rawProfile.adaptive_fallback_files_per_drive) { [int]$rawProfile.adaptive_fallback_files_per_drive } else { 20000 }
        adaptive_min_files_per_second = if ($rawProfile -and $rawProfile.adaptive_min_files_per_second) { [double]$rawProfile.adaptive_min_files_per_second } else { 12.0 }
        exclude_paths = if ($rawProfile -and $rawProfile.exclude_paths) { @($rawProfile.exclude_paths | ForEach-Object { [string]$_ }) } else { @() }
    }

    return $profile
}

function Resolve-JanitorTargets {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config
    )

    $targets = [System.Collections.Generic.List[object]]::new()

    foreach ($target in $Config.targets) {
        $enabled = if ($null -eq $target.enabled) { $true } else { [bool]$target.enabled }
        $mode = if ($target.mode) { [string]$target.mode } else { "contents" }
        $risk = if ($target.risk) { ([string]$target.risk).ToLowerInvariant() } else { "low" }

        $targets.Add([pscustomobject]@{
            name = [string]$target.name
            path = [string]$target.path
            resolved_path = Resolve-JanitorPath -Path ([string]$target.path)
            mode = $mode
            risk = $risk
            enabled = $enabled
        })
    }

    return @($targets)
}

function Resolve-JanitorAllowedCleanupRoots {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [Parameter(Mandatory)][string]$CleanupDrive
    )

    $driveId = Resolve-JanitorDriveId -Drive $CleanupDrive
    $rawRoots = @($Config.allowed_cleanup_roots)
    $resolved = [System.Collections.Generic.List[string]]::new()

    foreach ($root in $rawRoots) {
        $token = [string]$root
        if ([string]::IsNullOrWhiteSpace($token)) {
            continue
        }

        $token = $token.Replace("{cleanup_drive}", $driveId)
        try {
            $path = Resolve-JanitorPath -Path $token
            $normalized = Normalize-JanitorPath -Path $path
            if (-not $resolved.Contains($normalized)) {
                $resolved.Add($normalized)
            }
        }
        catch {
            continue
        }
    }

    if ($resolved.Count -eq 0) {
        $fallbacks = @(
            [Environment]::ExpandEnvironmentVariables("%LOCALAPPDATA%"),
            [Environment]::ExpandEnvironmentVariables("%APPDATA%"),
            [Environment]::ExpandEnvironmentVariables("%USERPROFILE%\\.gemini"),
            ('{0}\$Recycle.Bin' -f $driveId)
        )

        foreach ($fallback in $fallbacks) {
            $normalized = Normalize-JanitorPath -Path (Resolve-JanitorPath -Path $fallback)
            if (-not $resolved.Contains($normalized)) {
                $resolved.Add($normalized)
            }
        }
    }

    return @($resolved)
}

function Get-JanitorFileInventory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Drive,
        [string[]]$ExcludePaths = @(),
        [int]$MaxFiles = 300000,
        [string]$LogPath,
        [int]$ProgressInterval = 20000,
        [int]$MaxDurationSeconds = 0
    )

    $driveRoot = Resolve-JanitorDriveRoot -Drive $Drive
    if (-not (Test-Path -LiteralPath $driveRoot -PathType Container)) {
        throw (New-JanitorErrorMessage -Code "JNR101" -Message "Drive root not accessible: $driveRoot")
    }

    $excludeRoots = [System.Collections.Generic.List[string]]::new()
    foreach ($exclude in @($ExcludePaths)) {
        if ([string]::IsNullOrWhiteSpace($exclude)) {
            continue
        }

        try {
            $resolvedExclude = Resolve-JanitorPath -Path $exclude
            if (Test-JanitorPathUnderRoot -Path $resolvedExclude -Root $driveRoot) {
                $excludeRoots.Add((Normalize-JanitorPath -Path $resolvedExclude))
            }
        }
        catch {
            Write-JanitorLog -Level WARN -Message ("Invalid exclude path skipped: {0}" -f $exclude) -LogPath $LogPath
        }
    }

    $isExcluded = {
        param([string]$Candidate)
        foreach ($root in $excludeRoots) {
            if (Test-JanitorPathUnderRoot -Path $Candidate -Root $root) {
                return $true
            }
        }
        return $false
    }

    $stack = [System.Collections.Generic.Stack[string]]::new()
    $stack.Push($driveRoot)

    $files = [System.Collections.Generic.List[object]]::new()
    $scannedDirectories = 0
    $scannedFiles = 0
    $skippedExcludedDirectories = 0
    $deniedDirectories = 0
    $errorDirectories = 0
    $truncated = $false
    $timedOut = $false
    $totalBytes = [double]0
    $start = Get-Date

    while ($stack.Count -gt 0) {
        if ($MaxDurationSeconds -gt 0) {
            $elapsedSeconds = ((Get-Date) - $start).TotalSeconds
            if ($elapsedSeconds -ge $MaxDurationSeconds) {
                $timedOut = $true
                Write-JanitorLog -Level WARN -Message ("Inventory timed out on {0}: max_duration_seconds reached ({1})." -f $Drive, $MaxDurationSeconds) -LogPath $LogPath
                break
            }
        }

        $current = $stack.Pop()
        $currentNorm = Normalize-JanitorPath -Path $current

        if (& $isExcluded $currentNorm) {
            $skippedExcludedDirectories++
            continue
        }

        $scannedDirectories++
        try {
            $children = Get-ChildItem -LiteralPath $current -Force -ErrorAction Stop
        }
        catch {
            if ($_.Exception -is [System.UnauthorizedAccessException]) {
                $deniedDirectories++
            }
            else {
                $errorDirectories++
            }

            Write-JanitorLog -Level WARN -Message ("Directory scan skipped: {0} ({1})" -f $current, $_.Exception.Message) -LogPath $LogPath
            continue
        }

        foreach ($child in $children) {
            if ($child.PSIsContainer) {
                $childNorm = Normalize-JanitorPath -Path $child.FullName
                if (& $isExcluded $childNorm) {
                    $skippedExcludedDirectories++
                    continue
                }

                $stack.Push($child.FullName)
                continue
            }

            $scannedFiles++
            if ($files.Count -ge $MaxFiles) {
                $truncated = $true
                break
            }

            $sizeBytes = [double]$child.Length
            $totalBytes += $sizeBytes
            $extension = if ([string]::IsNullOrWhiteSpace($child.Extension)) { "(none)" } else { $child.Extension.ToLowerInvariant() }

            $files.Add([pscustomobject]@{
                path = $child.FullName
                directory = $child.DirectoryName
                name = $child.Name
                extension = $extension
                size_bytes = $sizeBytes
                last_write_utc = [datetime]$child.LastWriteTimeUtc
                created_utc = [datetime]$child.CreationTimeUtc
            })

            if ($ProgressInterval -gt 0 -and ($scannedFiles % $ProgressInterval -eq 0)) {
                Write-JanitorLog -Level INFO -Message ("Inventory progress on {0}: {1} files" -f $Drive, $scannedFiles) -LogPath $LogPath
            }
        }

        if ($truncated) {
            Write-JanitorLog -Level WARN -Message ("Inventory truncated on {0}: max_files_per_drive reached ({1})." -f $Drive, $MaxFiles) -LogPath $LogPath
            break
        }
    }

    $durationSeconds = [math]::Round(((Get-Date) - $start).TotalSeconds, 2)

    [pscustomobject]@{
        drive = Resolve-JanitorDriveId -Drive $Drive
        root = $driveRoot
        files = @($files)
        stats = [pscustomobject]@{
            scanned_directories = $scannedDirectories
            scanned_files = $scannedFiles
            collected_files = $files.Count
            total_bytes = $totalBytes
            total_human = Convert-JanitorBytesToHuman -Bytes $totalBytes
            truncated = $truncated
            timed_out = $timedOut
            denied_directories = $deniedDirectories
            error_directories = $errorDirectories
            skipped_excluded_directories = $skippedExcludedDirectories
            duration_seconds = $durationSeconds
            max_files = $MaxFiles
            max_duration_seconds = $MaxDurationSeconds
        }
    }
}

function Get-JanitorExtensionSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$FileInventory,
        [int]$Top = 30
    )

    $groups = @($FileInventory | Group-Object -Property extension)
    $rows = [System.Collections.Generic.List[object]]::new()

    foreach ($group in $groups) {
        $bytes = ($group.Group | Measure-Object -Property size_bytes -Sum).Sum
        if ($null -eq $bytes) { $bytes = 0 }

        $rows.Add([pscustomobject]@{
            extension = [string]$group.Name
            file_count = [int]$group.Count
            size_bytes = [double]$bytes
            size_human = Convert-JanitorBytesToHuman -Bytes ([double]$bytes
            )
        })
    }

    return @($rows | Sort-Object size_bytes -Descending | Select-Object -First $Top)
}

function Get-JanitorLargeFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$FileInventory,
        [int]$Top = 100,
        [double]$ThresholdBytes = 0
    )

    $filtered = @($FileInventory | Where-Object { $_.size_bytes -ge $ThresholdBytes })
    $largest = @($filtered | Sort-Object size_bytes -Descending | Select-Object -First $Top)

    return @($largest | ForEach-Object {
        [pscustomobject]@{
            path = $_.path
            size_bytes = [double]$_.size_bytes
            size_human = Convert-JanitorBytesToHuman -Bytes ([double]$_.size_bytes)
            extension = $_.extension
            last_write_utc = $_.last_write_utc
        }
    })
}

function Get-JanitorTopDirectoriesFromInventory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Drive,
        [Parameter(Mandatory)][object[]]$FileInventory,
        [int]$Top = 20
    )

    $driveRoot = Resolve-JanitorDriveRoot -Drive $Drive
    $driveRootLength = $driveRoot.Length

    $buckets = @{}
    foreach ($file in $FileInventory) {
        $fullPath = [string]$file.path
        $relative = if ($fullPath.Length -gt $driveRootLength) { $fullPath.Substring($driveRootLength) } else { "" }

        $segment = "(drive-root)"
        if (-not [string]::IsNullOrWhiteSpace($relative)) {
            $parts = $relative.Split('\\', [System.StringSplitOptions]::RemoveEmptyEntries)
            if ($parts.Length -gt 0) {
                $segment = $parts[0]
            }
        }

        $key = $segment.ToLowerInvariant()
        if (-not $buckets.ContainsKey($key)) {
            $folderPath = if ($segment -eq "(drive-root)") { $driveRoot } else { Join-Path $driveRoot $segment }
            $buckets[$key] = [ordered]@{
                name = $segment
                path = $folderPath
                size_bytes = [double]0
                file_count = 0
            }
        }

        $buckets[$key].size_bytes += [double]$file.size_bytes
        $buckets[$key].file_count++
    }

    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($bucket in $buckets.Values) {
        $rows.Add([pscustomobject]@{
            name = $bucket.name
            path = $bucket.path
            file_count = [int]$bucket.file_count
            size_bytes = [double]$bucket.size_bytes
            size_human = Convert-JanitorBytesToHuman -Bytes ([double]$bucket.size_bytes)
            size_gb = [math]::Round(($bucket.size_bytes / 1GB), 3)
        })
    }

    return @($rows | Sort-Object size_bytes -Descending | Select-Object -First $Top)
}

function Get-JanitorDuplicateCandidates {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$FileInventory,
        [double]$MinSizeBytes = 0,
        [int]$Top = 100
    )

    $groups = @{}

    foreach ($file in $FileInventory) {
        $size = [double]$file.size_bytes
        if ($size -lt $MinSizeBytes) {
            continue
        }

        $key = "{0}|{1}" -f ([string]$file.name).ToLowerInvariant(), $size
        if (-not $groups.ContainsKey($key)) {
            $groups[$key] = [System.Collections.Generic.List[object]]::new()
        }
        $groups[$key].Add($file)
    }

    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in $groups.GetEnumerator()) {
        $items = $entry.Value
        if ($items.Count -lt 2) {
            continue
        }

        $first = $items[0]
        $size = [double]$first.size_bytes
        $copies = [int]$items.Count
        $potential = $size * ($copies - 1)

        $samplePaths = @($items | Select-Object -ExpandProperty path -First 10)

        $rows.Add([pscustomobject]@{
            name = [string]$first.name
            size_bytes = $size
            size_human = Convert-JanitorBytesToHuman -Bytes $size
            copies = $copies
            total_group_size_bytes = $size * $copies
            potential_reclaim_bytes = [double]$potential
            potential_reclaim_human = Convert-JanitorBytesToHuman -Bytes $potential
            sample_paths = $samplePaths
        })
    }

    return @($rows | Sort-Object potential_reclaim_bytes -Descending | Select-Object -First $Top)
}

function Invoke-JanitorDriveAnalysis {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Drive,
        [int]$TopDirectories = 20,
        [switch]$VeryDeep,
        [string[]]$ExcludePaths = @(),
        [int]$MaxFilesPerDrive = 300000,
        [int]$TopExtensions = 30,
        [int]$TopLargeFiles = 120,
        [double]$LargeFileThresholdBytes = 0,
        [double]$DuplicateMinSizeBytes = 0,
        [int]$TopDuplicateGroups = 120,
        [string]$LogPath
    )

    $snapshot = Get-JanitorDriveSnapshot -Drive $Drive
    $topDirectoryRows = Get-JanitorTopDirectories -Drive $Drive -Top $TopDirectories

    if (-not $VeryDeep) {
        return [pscustomobject]@{
            drive = Resolve-JanitorDriveId -Drive $Drive
            snapshot = $snapshot
            top_directories = $topDirectoryRows
            top_directories_from_inventory = @()
            inventory_stats = $null
            extension_summary = @()
            large_files = @()
            duplicate_candidates = @()
        }
    }

    $inventory = Get-JanitorFileInventory -Drive $Drive -ExcludePaths $ExcludePaths -MaxFiles $MaxFilesPerDrive -LogPath $LogPath
    $topFromInventory = Get-JanitorTopDirectoriesFromInventory -Drive $Drive -FileInventory $inventory.files -Top $TopDirectories
    $extensionSummary = Get-JanitorExtensionSummary -FileInventory $inventory.files -Top $TopExtensions
    $largeFiles = Get-JanitorLargeFiles -FileInventory $inventory.files -Top $TopLargeFiles -ThresholdBytes $LargeFileThresholdBytes
    $duplicateCandidates = Get-JanitorDuplicateCandidates -FileInventory $inventory.files -MinSizeBytes $DuplicateMinSizeBytes -Top $TopDuplicateGroups

    return [pscustomobject]@{
        drive = Resolve-JanitorDriveId -Drive $Drive
        snapshot = $snapshot
        top_directories = $topDirectoryRows
        top_directories_from_inventory = $topFromInventory
        inventory_stats = $inventory.stats
        extension_summary = $extensionSummary
        large_files = $largeFiles
        duplicate_candidates = $duplicateCandidates
    }
}

function Assert-JanitorDeleteSafety {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$TargetPath,
        [Parameter(Mandatory)][string[]]$BlockedRoots,
        [string[]]$AllowedRoots = @()
    )

    $targetNorm = Normalize-JanitorPath -Path $TargetPath

    if ($targetNorm -match '^[a-zA-Z]:$') {
        throw (New-JanitorErrorMessage -Code "JNR202" -Message "Refusing drive-root operation: $targetNorm")
    }

    foreach ($root in $BlockedRoots) {
        $blocked = Resolve-JanitorPath -Path $root
        if (Test-JanitorPathUnderRoot -Path $targetNorm -Root $blocked) {
            throw (New-JanitorErrorMessage -Code "JNR201" -Message "Target blocked by safety root '$blocked': $targetNorm")
        }
    }

    if (@($AllowedRoots).Count -gt 0) {
        $allowed = $false
        foreach ($root in $AllowedRoots) {
            $allowedRoot = Resolve-JanitorPath -Path $root
            if (Test-JanitorPathUnderRoot -Path $targetNorm -Root $allowedRoot) {
                $allowed = $true
                break
            }
        }

        if (-not $allowed) {
            throw (New-JanitorErrorMessage -Code "JNR203" -Message "Target is outside allowed cleanup roots: $targetNorm")
        }
    }
}

function Invoke-JanitorDeleteTarget {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Target,
        [Parameter(Mandatory)][string[]]$BlockedRoots,
        [string[]]$AllowedRoots = @(),
        [switch]$Execute,
        [string]$LogPath
    )

    $start = Get-Date
    $result = [ordered]@{
        name = $Target.name
        path = $Target.path
        resolved_path = $Target.resolved_path
        mode = $Target.mode
        risk = $Target.risk
        enabled = $Target.enabled
        exists = $false
        status = "unknown"
        before_bytes = [double]0
        after_bytes = [double]0
        reclaimed_bytes = [double]0
        reclaimed_human = "0 B"
        error_code = $null
        error = $null
        duration_seconds = 0
    }

    try {
        $result.exists = Test-Path -LiteralPath $Target.resolved_path
        if (-not $result.exists) {
            $result.status = "missing"
            return [pscustomobject]$result
        }

        Assert-JanitorDeleteSafety -TargetPath $Target.resolved_path -BlockedRoots $BlockedRoots -AllowedRoots $AllowedRoots

        $before = Get-JanitorItemSizeBytes -Path $Target.resolved_path
        $result.before_bytes = [double]$before

        if (-not $Execute) {
            $result.status = "planned"
            $result.reclaimed_bytes = [double]$before
            $result.reclaimed_human = Convert-JanitorBytesToHuman -Bytes $before
            Write-JanitorLog -Level DRYRUN -Message ("PLAN {0}: {1} from {2}" -f $Target.name, $result.reclaimed_human, $Target.resolved_path) -LogPath $LogPath
            return [pscustomobject]$result
        }

        if ($Target.mode -eq "contents") {
            $children = Get-ChildItem -LiteralPath $Target.resolved_path -Force -ErrorAction SilentlyContinue
            foreach ($child in $children) {
                Remove-Item -LiteralPath $child.FullName -Recurse -Force -ErrorAction Stop
            }
        }
        elseif ($Target.mode -eq "path") {
            Remove-Item -LiteralPath $Target.resolved_path -Recurse -Force -ErrorAction Stop
        }
        else {
            throw (New-JanitorErrorMessage -Code "JNR301" -Message "Unsupported target mode: $($Target.mode)")
        }

        $after = Get-JanitorItemSizeBytes -Path $Target.resolved_path
        $result.after_bytes = [double]$after
        $reclaimed = [math]::Max(0, ($before - $after))
        $result.reclaimed_bytes = [double]$reclaimed
        $result.reclaimed_human = Convert-JanitorBytesToHuman -Bytes $reclaimed
        $result.status = "executed"

        Write-JanitorLog -Level SUCCESS -Message ("DONE {0}: reclaimed {1}" -f $Target.name, $result.reclaimed_human) -LogPath $LogPath
    }
    catch {
        $result.status = "failed"
        $result.error_code = Resolve-JanitorErrorCode -ErrorRecord $_
        $result.error = $_.Exception.Message
        Write-JanitorLog -Level ERROR -Message ("FAIL {0} [{1}]: {2}" -f $Target.name, $result.error_code, $result.error) -LogPath $LogPath
    }
    finally {
        $elapsed = (Get-Date) - $start
        $result.duration_seconds = [math]::Round($elapsed.TotalSeconds, 2)
    }

    return [pscustomobject]$result
}

function Export-JanitorObjectJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$InputObject,
        [Parameter(Mandatory)][string]$Path,
        [int]$Depth = 12
    )

    $json = $InputObject | ConvertTo-Json -Depth $Depth
    Set-Content -LiteralPath $Path -Value $json -Encoding UTF8 -NoNewline
}

Export-ModuleMember -Function @(
    "New-JanitorTimestamp",
    "Ensure-JanitorDirectory",
    "Write-JanitorLog",
    "New-JanitorErrorMessage",
    "Resolve-JanitorErrorCode",
    "Resolve-JanitorPath",
    "Normalize-JanitorPath",
    "Test-JanitorPathUnderRoot",
    "Convert-JanitorBytesToHuman",
    "Resolve-JanitorDriveId",
    "Resolve-JanitorDriveRoot",
    "Get-JanitorItemSizeBytes",
    "Test-JanitorIsAdmin",
    "Get-JanitorDriveSnapshot",
    "Get-JanitorTopDirectories",
    "Get-JanitorConfig",
    "Resolve-JanitorAuditProfile",
    "Resolve-JanitorTargets",
    "Resolve-JanitorAllowedCleanupRoots",
    "Get-JanitorFileInventory",
    "Get-JanitorExtensionSummary",
    "Get-JanitorLargeFiles",
    "Get-JanitorTopDirectoriesFromInventory",
    "Get-JanitorDuplicateCandidates",
    "Invoke-JanitorDriveAnalysis",
    "Assert-JanitorDeleteSafety",
    "Invoke-JanitorDeleteTarget",
    "Export-JanitorObjectJson"
)
