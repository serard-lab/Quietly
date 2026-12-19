# Plan for `quiet -HandlerArguments`

## Contract

Pass one arbitrary PowerShell value to the invocation. A handler can read it through `$runtime.HandlerArguments`. The same property is available to listeners, `-Output`, `-StdOut`, `-StdErr` and `-Complete`.

```powershell
quiet -HandlerArguments @("first", "argument") my-bin
quiet -HandlerArguments @{ Limit = 10 } my-bin status --short
```

The first call supplies an array to the handler and zero arguments to the executable. The second supplies a hashtable to the handler and only `status` and `--short` to the executable. Preserve identity for mutable values, including generic dictionaries. Strings stay strings. Omission yields `$null`.

## Implementation and verification

1. Recognize the option before the executable in [ArgumentCommands.cs](../src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/engine/Cmdlets/ArgumentCommands.cs). Reuse normal value parsing. Leave script export and offline replay unsupported.
2. Expose a nullable object on [QuietRuntime](../src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/engine/Cmdlets/RuntimeCommands.cs). In [InvocationCommands.cs](../src/Core/src/FrenchExDev2.QuietCli.Core.PoSh/engine/Cmdlets/InvocationCommands.cs), keep it out of the retained request and handler resolution. Supply the original value to direct callbacks, the selected handler and its main callback plan. Each nested `quiet` call supplies its own value. Watch cycles reuse the caller's value.
3. Exercise both handler styles and direct callbacks in [Core tests](../src/Core/test/FrenchExDev2.QuietCli.Core.Tests.PoSh/Emit.Tests.ps1). Check reference identity, omitted and empty values, native argument separation and isolation from probes and results.
4. Keep help, the Core README, [streaming examples](../docs/README-streaming.md#pass-a-value-to-handlers-and-callbacks) and distributed instructions aligned.
