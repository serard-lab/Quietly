---
kind: scope
scopes: **/*.c, **/*.h
facets: coding, security, testing
---
# C sources

The native PTY bridge and its tests are the only C code. Campaigns and containers: [native-pty](native-pty.md). Every-language rules: [coding](coding.md).

## Files

```text
src/Core/src/<Core module>/native/quietly-pty.c              the bridge
src/Core/test/<Core tests>/native-tests/pty-tests.c           examples
src/Core/test/<Core tests>/native-tests/pty-properties.h      properties
src/Core/test/<Core tests>/native-tests/pty-oracles.h         independent oracles
src/Core/test/<Core tests>/native-tests/pty-fuzz.c            fuzzing
```

## Build contract

`scripts/Build-PtyBridge.ps1` compiles the bridge with the pinned Zig toolchain of `build/zig.lock.json`, for an explicit target triple:

```text
-std=c11 -O2 -Wall -Wextra -Werror
-fstack-protector-strong -D_FORTIFY_SOURCE=2 -fPIE -pie -static -Wl,-z,relro,-z,now
```

- C11, and every warning is an error. Fix the warning; never disable it for one line.
- The binary is static and hardened. Do not remove a hardening flag to make a build pass.
- The campaigns also build with GCC and Clang, with ASan and UBSan: the source stays portable across the three.
- The built binary is a tracked binary resource with its notices: see [resources](resources.md) and [third-party](third-party.md).

## Rules

- Check the result of every system call and every allocation. A failure ends with a distinct exit status, never with a continued run.
- Bound every buffer and every read. No unbounded copy, no format string built from input.
- No undefined behaviour to satisfy an optimizer: UBSan runs on the test builds.
- Keep the bridge independent of the product assemblies and manifests. It knows file descriptors and bytes, not Quietly types.
- Comment the non-obvious: ownership of a descriptor, the order of `fork`, `exec` and close, signal handling.

## Tests

- An oracle is written independently of the code it checks. Never derive the expected value from the function under test.
- A fuzz finding becomes a deterministic example in `pty-tests.c`, with the input that triggered it.
- Hosted CI excludes native TTY and PTY execution. That exclusion is recorded as excluded, never as passed: see [qualification](qualification.md).

## Do not

- Install a compiler on the host implicitly. Image compilers live inside the CI images.
- Edit the built binary, or commit one that was not produced by `Build-PtyBridge.ps1`.
