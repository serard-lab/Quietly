---
kind: scope
scopes: src/Core/test/Quietly.Tests/native-tests/**, src/Core/src/Quietly/native/**
facets: testing, qualification
---
# Native PTY bridge: properties, fuzzing and mutation

Background: [native PTY and LLVM fuzzing](../docs/README-native-pty-and-llvm-fuzzing.md).

## Full local native qualification

| Phase | Required result |
| --- | --- |
| compilation and unit/process properties | 43 assertions, including six generated property groups |
| coverage-guided fuzzing | 20,000 libFuzzer executions with ASan and UBSan |
| mutation | all 31 source-checked targeted mutants detected |

- A missing, skipped, failed, timed-out or incomplete phase blocks full native qualification.
- `scripts/lib/Assert-PtyQualification.psm1` enforces this independently of the product.
- The phases need only source files, PowerShell, GCC or Clang (or Zig for the C bridge build) and native system libraries. No Core manifest, engine assembly or built test fixture is required.

## Mutation

```powershell
# local: visible monitor
pwsh -File src/Core/test/Quietly.Tests/native-tests/Invoke-PtyMutation.ps1
# CI: existing compiler, headless
pwsh -NoProfile -File src/Core/test/Quietly.Tests/native-tests/Invoke-PtyMutation.ps1 -CompilerPath gcc -Headless
# Linux matrix target
pwsh -NoProfile -File scripts/Invoke-ContainerCi.ps1 -Suite Mutation -ExpectedRuntimeIdentifier <rid>
```

- The existing compiler is required; no installation is implicit. Image compilers are installed inside the CI images, never on the host.
- The unmodified 43-assertion baseline must pass before the 31 mutations are evaluated.
- Reject survivors, invalid mutants, timeouts and infrastructure errors. Every Linux matrix target must succeed.
- This catalogue does not establish exhaustive mutation coverage.
- Preserve the `artifacts/pty-mutation` reports. Distinguish killed, survived, invalid, timed-out and infrastructure-failed mutants. Upload the reports even when the gate fails.
- Windows uses the separate C# ConPTY implementation.

## Containers

- Native mutation containers have a 1 GiB cgroup memory limit.
- On musl the fuzzer requires that external limit before disabling its defective internal RSS-monitor thread. ASan, UBSan and LeakSanitizer stay enabled.
- The delivery guard requires at least 20,000 executed fuzz inputs, all process properties and all 31 targeted mutants.
- Runtime-leak reproducers are retained for the separate future libFuzzer patch.

## Independence

- Native staging copies only C sources, C-only test drivers and C transport resources. It never requests compiled .NET build manifests.
- `Probe-Independent.ps1` rejects product assemblies and manifests, and traps accidental AI command calls.
- Its independence receipt and the real guest exit code are required for CI success.

## Hosted scope

- GitHub workflows exclude native TTY/PTY execution and the standalone properties, fuzzing and mutation matrix, to limit duration.
- Pass `-SkipTty` through the Windows, container and packaging test launchers.
- Record TTY as excluded, never as successful. Local defaults and standalone campaign scripts stay available.
- The GitHub gate expects native mutation to be skipped under `-SkipTty` and records the exclusion. The local default gate still requires native mutation for Core and All: see [qualification](qualification.md).
