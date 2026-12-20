# Security and software audit regressions

From the QuietCli2 workspace, to check the fixes with synthetic data and a visible monitor:

```powershell
./src/Core/test/Quietly.Tests/audit/Invoke-Audit.ps1
```

The Windows launcher builds the fixtures, then opens the shared monitor. The fixtures, the SQLite database and the evidence stay under `artifacts/audit/<run>`. The Core suite also calls this worker under its own monitor and keeps its evidence under `artifacts/security-regressions/<run>`. No real secret, user repository, remote, system service or product source is modified. The simulated loss of a launch acknowledgement replaces a function only inside the test process and restores its definition.

`summary.json` gives `Resolved`, `Unresolved` and every expected invariant. A single unmet invariant now fails the worker. The reports of the initial audit stay historical: their counts of confirmed findings are not passed checks.

The small synthetic packages check that nothing is imported implicitly, and they check module boundaries, case-only duplicates, path traversal and quotas. Any canary file created is a failure. The positive control checks data without running the modules. The isolated bootstrap must reject a 16 MiB line without accumulating it. The private permissions of the artifacts are checked on Unix.

The companion's C# assertions separately check end of stream, cancelled draining, SQLite paging and the projection of old metadata. They use fake channels that are independent of the real transport. The scrub touches only a dedicated synthetic database: no automatic cleanup of the user's history is ever started.
