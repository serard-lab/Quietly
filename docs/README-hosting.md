# Hosting and native transports

[Back to the QuietCli overview](../README.md)

How the engine is hosted and how it talks to native processes. Related: [performance and hosting](README-performance-and-hosting.md), [PowerShell/C# responsibilities](README-powershell-csharp-boundaries.md), [package installation](README-PSGallery.md).

`Auto` hosting selects the integrated `net11.0` C# build when the actual PowerShell CLR is .NET 11 or later, and refuses an older CLR with `ManagedEngineRequiresNet11OrLater`. Business callbacks, data, decoding and framing stay caller-local. Integrated native reads and lifecycle controls use direct C# calls rather than pipe IPC.

Set YAML `engine.hosting: Process` explicitly for the isolated engine, which requires a .NET 11.0 runtime, 11.0.0 or any later 11.0 patch, for the PowerShell process architecture. It starts on the latest installed 11.0 patch and never on another minor or major version. `InProcess` explicitly selects direct hosting. Set the mode before the first engine call, or use `Stop-QuietEngine` before changing it. `Get-QuietEngine` reports the actual mode, runtime, process identity and transport counters.

Distributions target Windows x64/ARM64 and Linux glibc/musl x64/ARM64. The facade selects the actual host RID and verifies packaged resources. Pipes preserve separate stdout/stderr; PTY merges output into `TerminalBytesRead`, leaving separate stream counts unknown. Windows uses ConPTY; Linux uses verified native bridges.

Integrated hosting shares PowerShell's failure boundary. Process isolation provides a separate engine boundary. A timeout stops the owned native process, but cannot forcibly interrupt an arbitrary blocked PowerShell callback. Callbacks must cooperate with cancellation. `-DrainTimeoutSeconds` bounds waiting for EOF after native exit; interrupted drainage is explicitly incomplete. Communication failures never trigger automatic command retries and can leave a mutation's effect unknown.

A lost isolated engine raises `EngineCommunicationFailed: <exception type>`. When the engine ended by itself, `; exit=<code>` follows: decimal from 0 to 255, hexadecimal otherwise. `; stderr=<text>` then gives the end of the engine's own standard error, at most 4 KiB on one line. A deadline reports no exit code, because the caller stops the engine itself. Native commands have their own pipes, so their output never appears there. For example, a machine without a .NET 11.0 runtime reports `exit=0x80008096` and the framework that the .NET host looked for.

See [hosting and performance](README-performance-and-hosting.md) and [PowerShell/C# responsibilities](README-powershell-csharp-boundaries.md).

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have QuietCli companions
<!-- credits:end -->
