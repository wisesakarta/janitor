# janitor

Production-grade Windows janitor workspace for deep and very-deep storage operations.

## workspace layout

- `configs/`: policy, targets, and audit profile.
- `scripts/`: janitor engine and command entrypoints.
- `reports/`: JSON and markdown run outputs.
- `logs/`: operational logs for each command run.

## safety model

- dry-run by default.
- destructive cleanup requires `-Execute -Force`.
- blocked root protection for system-critical paths.
- allowlist root protection for cleanup targets.
- risk gates: `low`, `medium`, `high`.
- workspace self-protection (janitor folder cannot be targeted).
- standardized error codes in cleanup results (`JNRxxx`).

## commands

```powershell
# health and config validation
pwsh -File .\scripts\janitor-healthcheck.ps1

# run automated tests
pwsh -File .\scripts\janitor-test.ps1

# multi-drive deep analysis (no deletion)
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -Top 20

# very-deep analysis (file inventory, extensions, large files, duplicate candidates)
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -VeryDeep -Top 20

# parallel drive analysis
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -ParallelDrives -ThrottleLimit 3 -Top 20

# adaptive very-deep analysis (auto tune per-drive max files and throttle)
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -VeryDeep -ParallelDrives -ThrottleLimit 3 -Adaptive -AdaptiveSampleFiles 1200 -AdaptiveTargetSecondsPerDrive 240 -AdaptiveMinFilesPerDrive 500

# adaptive very-deep with sample timeout cap
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -VeryDeep -Adaptive -AdaptiveSampleMaxSeconds 30

# dry-run cleanup plan (low-risk enabled targets)
pwsh -File .\scripts\janitor-execute.ps1

# real cleanup (low-risk)
pwsh -File .\scripts\janitor-execute.ps1 -Execute -Force

# real cleanup (low + medium)
pwsh -File .\scripts\janitor-execute.ps1 -Execute -Force -IncludeMediumRisk

# end-to-end run (analyze -> execute -> analyze)
pwsh -File .\scripts\janitor-run.ps1 -Drives C:,D:,E: -VeryDeep -ParallelDrives -ThrottleLimit 3 -Execute -Force -IncludeMediumRisk

# end-to-end run with adaptive analysis
pwsh -File .\scripts\janitor-run.ps1 -Drives C:,D:,E: -VeryDeep -ParallelDrives -ThrottleLimit 3 -Adaptive -Execute -Force -IncludeMediumRisk
```

## tuning

Tune behavior from `configs/janitor-targets.json` under `audit_profile`:

- `max_files_per_drive`
- `large_file_threshold_mb`
- `top_large_files`
- `top_extensions`
- `top_directories`
- `duplicate_min_size_mb`
- `top_duplicate_groups`
- `exclude_paths`

Adaptive (CLI flags in `janitor-analyze.ps1` / `janitor-run.ps1`):

- `-Adaptive`
- `-AdaptiveSampleFiles`
- `-AdaptiveTargetSecondsPerDrive`
- `-AdaptiveMinFilesPerDrive`
- `-AdaptiveSampleMaxSeconds`

## operating notes

- Very-deep mode is read-only and can take longer on large drives.
- Use `-IncludeHighRisk` only with explicit validation per target.
- Reports and logs are timestamped for traceability.
