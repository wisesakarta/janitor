# janitor

janitor is a professional Windows disk-audit and cleanup system for operators and AI agents.

It is designed for high-trust environments where cleanup actions must be measurable, reproducible, and safety-gated.

## mission

- Provide deep and very-deep storage visibility across `C:`, `D:`, and `E:`.
- Enforce cleanup safety by policy, not by operator memory.
- Keep execution deterministic with logs, reports, tests, and explicit risk gates.

## core capabilities

- Multi-drive audit (`deep` / `very-deep`) with optional parallel scanning.
- Adaptive scan strategy for large disks (sample, estimate, fallback, throttle).
- Risk-banded cleanup execution (`low`, optional `medium`, optional `high`).
- Structured outputs: JSON + Markdown reports for each run.
- Standardized error codes (`JNRxxx`) for incident triage.

## repository structure

- `configs/`: system policy and target definitions.
- `scripts/`: runtime commands and core module.
- `tests/`: automated Pester tests.
- `docs/`: operations guidance.
- `logs/`: runtime logs (git-kept as empty directory).
- `reports/`: generated reports (git-kept as empty directory).

## prerequisites

- Windows PowerShell / PowerShell with `pwsh` available.
- Administrator shell for real cleanup (`-Execute`).
- Pester installed for automated tests.

## quick start

```powershell
# 1) health + policy check
pwsh -File .\scripts\janitor-healthcheck.ps1

# 2) run test suite
pwsh -File .\scripts\janitor-test.ps1

# 3) deep audit (no deletion)
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -Top 20

# 4) very-deep adaptive audit (no deletion)
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -VeryDeep -Adaptive

# 5) dry-run cleanup plan
pwsh -File .\scripts\janitor-execute.ps1
```

## command reference

| command | purpose | destructive |
|---|---|---|
| `janitor-healthcheck.ps1` | Validate config, drive access, and safety policy resolution | no |
| `janitor-test.ps1` | Run automated tests | no |
| `janitor-analyze.ps1` | Generate audit reports | no |
| `janitor-execute.ps1` | Plan/execute cleanup targets | dry-run default |
| `janitor-run.ps1` | End-to-end orchestration (`analyze -> execute -> analyze`) | dry-run default |

## safety controls

janitor cleanup is constrained by layered controls:

- Dry-run default; real deletion requires `-Execute -Force`.
- Admin requirement for destructive mode.
- Blocked roots policy (`blocked_roots`).
- Allowed cleanup roots policy (`allowed_cleanup_roots`).
- Risk-level gates (`low`, `medium`, `high`).
- Workspace self-protection.
- Structured failures with `JNRxxx` codes.

## configuration guide

Primary config file: `configs/janitor-targets.json`

### top-level policy

- `default_drive`, `default_drives`: drive scope defaults.
- `target_free_gb`: target free space threshold.
- `blocked_roots`: deny-list (never cleaned).
- `allowed_cleanup_roots`: allow-list (cleanup boundary).
- `targets[]`: cleanup targets with `mode`, `risk`, `enabled`.

### audit profile

- `large_file_threshold_mb`
- `top_large_files`
- `top_extensions`
- `top_directories`
- `max_files_per_drive`
- `duplicate_min_size_mb`
- `top_duplicate_groups`
- `exclude_paths`
- `adaptive_sample_files`
- `adaptive_target_seconds_per_drive`
- `adaptive_min_files_per_drive`
- `adaptive_sample_max_seconds`
- `adaptive_fallback_files_per_drive`
- `adaptive_min_files_per_second`

## operational guidance

See detailed SOP in [docs/operations-runbook.md](docs/operations-runbook.md).

Recommended operator rhythm:

1. `healthcheck`
2. `test`
3. `analyze` (deep/very-deep)
4. `execute` dry-run
5. `execute -Execute -Force` only after verification
6. post-run validation

## testing and quality

- Run `pwsh -File .\scripts\janitor-test.ps1` before release.
- Keep `logs/` and `reports/` clean in git; artifacts are runtime outputs.
- Track behavior changes in [CHANGELOG.md](CHANGELOG.md).

## license and usage

This project is distributed under **PolyForm Noncommercial License 1.0.0**.

Commercial use is not permitted, including by individuals acting for commercial advantage or compensation.

See full terms in [LICENSE](LICENSE).