# operations runbook

This runbook defines the standard operating procedure for janitor.

## scope

- Platform: Windows hosts.
- Primary drives: `C:`, `D:`, `E:`.
- Target outcome: controlled space recovery with traceable decision flow.

## operating principles

- Never execute cleanup before a fresh audit.
- Treat `dry-run` as mandatory, not optional.
- Apply least-risk-first strategy (`low` before `medium`/`high`).
- Preserve repeatability: same inputs should produce equivalent decisions.

## pre-flight checklist

Run these checks before every cleanup session:

```powershell
pwsh -File .\scripts\janitor-healthcheck.ps1
pwsh -File .\scripts\janitor-test.ps1
```

Verify:

- Config loads without error.
- All intended drives are accessible.
- `allowed_cleanup_roots` and `blocked_roots` resolve correctly.
- Test suite passes with zero failures.

## audit phase

### deep audit (fast baseline)

```powershell
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -Top 20
```

### very-deep adaptive audit (for heavy environments)

```powershell
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -VeryDeep -Adaptive
```

Optional controls:

- `-ParallelDrives -ThrottleLimit <n>` for concurrency.
- `-AdaptiveSampleMaxSeconds <n>` for sample-time hard cap.
- `-MaxFilesPerDrive <n>` to bound scan depth.

Review generated reports in `reports/` before any execution.

## cleanup decision model

1. Start with `low` risk targets only.
2. Expand to `medium` only after validating impact.
3. Enable `high` only when explicitly approved and justified.

Questions to answer before execution:

- Is target path inside `allowed_cleanup_roots`?
- Is target path outside all `blocked_roots`?
- Is there clear reclaim value from dry-run report?
- Is operator ready for possible session/cache resets?

## execution phase

### mandatory dry-run

```powershell
pwsh -File .\scripts\janitor-execute.ps1
```

### low-risk execution

```powershell
pwsh -File .\scripts\janitor-execute.ps1 -Execute -Force
```

### low + medium execution

```powershell
pwsh -File .\scripts\janitor-execute.ps1 -Execute -Force -IncludeMediumRisk
```

Do not use `-IncludeHighRisk` unless a separate approval is documented.

## post-execution validation

Run post-checks immediately:

```powershell
pwsh -File .\scripts\janitor-analyze.ps1 -Drives C:,D:,E: -Top 20
```

Validate:

- Free-space delta aligns with execution report.
- No unexpected target failures.
- No operational regressions in applications tied to cleaned caches.

## incident response

If cleanup result is abnormal:

1. Stop further destructive commands.
2. Capture latest logs/reports.
3. Identify `JNRxxx` error codes and failing targets.
4. Roll back by restoring affected app state manually if required.
5. Update target policy before next run.

## end-of-session hygiene

To keep repository clean:

- Keep runtime artifacts out of git (`logs/`, `reports/`).
- Clear generated files after session if not needed for audit retention.

## release discipline

Before pushing changes to `main`:

1. `healthcheck` pass.
2. `janitor-test` pass.
3. Run at least one `analyze` smoke test.
4. Update `CHANGELOG.md` with operator-visible changes.