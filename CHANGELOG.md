# changelog

All notable changes to this project are documented in this file.

## [0.1.0] - 2026-05-29

### added

- Initial janitor runtime scripts:
  - `janitor-healthcheck.ps1`
  - `janitor-analyze.ps1`
  - `janitor-execute.ps1`
  - `janitor-run.ps1`
  - `janitor-test.ps1`
- Core module `janitor-common.psm1` with:
  - disk snapshot and sizing primitives
  - deep and very-deep file inventory
  - duplicate candidate analysis
  - cleanup safety assertions and target execution
- Adaptive audit controls:
  - sample-based scan planning
  - fallback file-budget strategy
  - sample timeout guard
  - throttle behavior controls for parallel analysis
- Safety policy model:
  - blocked roots
  - allowed cleanup roots
  - risk-banded execution gates
  - standardized `JNRxxx` error codes
- Automated Pester test suite under `tests/`.
- Documentation baseline:
  - `README.md`
  - `docs/operations-runbook.md`
  - `LICENSE` (PolyForm Noncommercial 1.0.0)

### changed

- Repository hygiene:
  - `logs/` and `reports/` preserved as empty tracked directories (`.gitkeep`).
  - `.gitignore` updated to keep generated artifacts out of version control while retaining directory structure.