# Create a Quietly Git handler

This example takes one form from the [Git companion](../src/Git/src/Quietly.Git/Quietly.Git.psm1), `git version`. The production handler also handles build information. The example returns only the version and registers under its own identity, so it can coexist with the installed companion.

## Register one form and verify its result

In PowerShell with Quietly Core and Git installed, run the block below in one session. It reads the installed Git version. The supported stable version range is the same as the existing Git companion.

<!-- git-example:version -->
```powershell
Import-Module Quietly -ErrorAction Stop

$readVersion = {
    param($parent, $role, $form)
    $child = quiet -AsObject -Role $role -WorkingDirectory $parent.Request.WorkingDirectory `
        -Environment $parent.Request.Environment -TimeoutSeconds $parent.Request.TimeoutSeconds `
        -FilePath $parent.Request.FilePath -ArgumentList @($form) `
        -RecordDelimiter LF -MaxRecordBytes 1024 -Data @{ Version = $null } -OnStdOut {
            param($event, $runtime)
            if ($null -ne $runtime.Data.Version -or $event.Text -cnotmatch '^git version (\S+)$') {
                throw 'Unexpected Git version record'
            }
            $runtime.Data.Version = $Matches[1]
        }
    [void]$child.OnFailure({ throw 'Git version observation failed' })
    if (!$child.Data.Version) { throw 'Git version observation failed' }
    $child.Data.Version
}

$id = 'Example.Git.Version'
Register-QuietHandler -Id $id -Definition @{
    Binary = 'git'
    VersionRange = 'stable >=2.40.0 <2.57.0, including .windows.N'
    SupportedForms = @('version')
    Qualification = 'Example'
    Documentation = @('https://git-scm.com/docs/git-version')
    Probe = {
        param($runtime)
        & $readVersion $runtime Probe '--version'
    }.GetNewClosure()
    TestVersion = {
        param($version)
        if ($version -cnotmatch '^([0-9]+\.[0-9]+\.[0-9]+)(?:\.windows\.[0-9]+)?$') { return $false }
        $number = [version]$Matches[1]
        $number -ge [version]'2.40.0' -and $number -lt [version]'2.57.0'
    }
    Match = {
        param($request, $version)
        $request.ArgumentList.Count -eq 1 -and $request.ArgumentList[0] -ceq 'version'
    }
    Execute = {
        param($runtime)
        [ordered]@{ Command = 'version'; Version = (& $readVersion $runtime Business 'version') }
    }.GetNewClosure()
}

try {
    $result = quiet -AsObject -HandlerId $id -FilePath git -ArgumentList @('version')
    $checked = $result.AsSuccessWhen({
        param($r)
        $r.Outcome -eq 'Success' -and $r.Completeness.Source -and
            $r.Completeness.Analysis -and $r.Error.Count -eq 0
    }).OnSuccess({
        param($r)
        $control = quiet -AsObject -FilePath git -ArgumentList @('--version') `
            -RecordDelimiter LF -MaxRecordBytes 1024 -Data @{ Line = $null } -OnStdOut {
                param($event, $runtime)
                $runtime.Data.Line = $event.Text.Trim()
            }
        [void]$control.OnFailure({ throw 'The Git control invocation failed' })
        if ($r.Data.Command -cne 'version' -or ('git version ' + $r.Data.Version) -cne $control.Data.Line) {
            throw 'The handler result disagrees with Git'
        }
    }).OnFailure({
        throw 'The registered handler failed'
    })
    $checked.Data
} finally {
    Unregister-QuietHandler -Id $id
}
```

`Probe` returns one version value and the registry caches it for this handler and executable context. `TestVersion` and `Match` each return one Boolean. `Execute` makes one business call and returns one object. The explicit stdout callback tells the nested call how to read the output, so the nested call uses direct analysis. `-HandlerId` selects the example explicitly when the Git companion is already loaded.

`AsSuccessWhen` returns the same result for chaining and registers a Boolean predicate. The predicate here spells out the default rules. When it returns true, `OnSuccess` reads `git --version` with a separate callback and compares its literal record to the projected version. When it returns false, `OnFailure` throws before the independent check runs. See [fluent result handling](README-streaming.md#handle-success-and-failure), the [runtime registry](../src/Core/src/Quietly/engine/Cmdlets/HandlerCommands.cs) and the [Git version projection](../src/Git/src/Quietly.Git/src/Queries.ps1).

To pass a setting to this handler, add `-HandlerArguments @{ Label = 'Git' }` before `-FilePath` and read `$runtime.HandlerArguments.Label` in `Execute`. A nested `quiet` call receives its own value only when you supply one. See [handler arguments](README-streaming.md#pass-a-value-to-handlers-and-callbacks).

A caller can put `-Listeners`, `-LogFile`, `-Redact` and other options in front of a call this handler serves. Core applies them without any code in the handler: under `-Redact` the nested call above reads lines that Core already masked. Where the tool writes a value in a form of its own, register an [output handler](README-streaming.md#decode-output-before-it-is-read) that decodes the record first, as the Git companion does for the paths Git quotes; never decode in the parser, after the mask. Pass on from `$runtime.Request` the options that suit the tool, such as `-TimeoutSeconds`, and refuse under `$runtime.IsRedacted` a form that would copy native bytes to a file of your own. Read the tool whole: a handler sets no limit on what the tool writes. If the handler summarizes its answer, list everything when `$runtime.NoBudget` is true: the caller lifted the [output budgets](README-streaming.md#output-budgets). See [caller options on a handler-served call](README-streaming.md#caller-options-on-a-handler-served-call).

## Load the handler from a standalone module

Use this path for a companion owned by your project. Open PowerShell in that project with Core and Git installed. Generate the two modules in a new destination.

```powershell
Import-Module Quietly -ErrorAction Stop

$name = 'Example.GitVersion.PoSh'
$destination = [IO.Path]::Combine($PWD.Path, 'modules')
$scaffold = New-QuietModule -Name $name -Binary git -OutputPath $destination
$handlerPath = [IO.Path]::Combine($scaffold.Module, 'src', 'Handler.ps1')
$manifestPath = [IO.Path]::Combine($scaffold.Module, "$name.psd1")
```

1. Replace the contents of `$handlerPath` with the code above from the `$readVersion` definition through the closing brace of the `Register-QuietHandler` definition. Set `$id = 'Example.GitVersion.PoSh'` so registration and cleanup use the same ID.
2. The generated root module already loads `src/Handler.ps1` and unregisters the handler when removed. If [adding it to the monorepo](README-add-companion.md) instead, put the same registration file in the generated product module and add this wiring to its root `.psm1` before the export declaration. Use the actual registration ID in `OnRemove`.

   ```powershell
   . ([IO.Path]::Combine($PSScriptRoot, 'src', 'Handler.ps1'))
   $ExecutionContext.SessionState.Module.OnRemove = {
       Unregister-QuietHandler -Id 'Example.GitVersion.PoSh'
   }
   ```

3. From the same session, verify that importing the manifest registers the handler and that a call through it returns a structured version.

   ```powershell
   $companion = Import-Module -Name $manifestPath -PassThru -ErrorAction Stop
   try {
       $registered = Get-QuietHandler -Binary git | Where-Object Id -CEQ $name
       if (!$registered) { throw "Handler not registered: $name" }

       $result = quiet -AsObject -HandlerId $name -WorkingDirectory $PWD.Path `
           -FilePath git -ArgumentList @('version')
       [void]$result.OnFailure({ throw 'Could not read the Git version through the module.' })
       if ($result.Data.Command -cne 'version' -or !$result.Data.Version) {
           throw 'Could not read the Git version through the module.'
       }
       $result.Data
   } finally {
       Remove-Module -ModuleInfo $companion
   }
   ```

Use the business call and independent `git --version` assertion from the first example inside `Invoke-ModuleTests` in the test module under `$scaffold.Tests`. Set the ID to `Example.GitVersion.PoSh` and let the product module own registration and cleanup. The generated test manifest references the repository's private Core test companion for shared assertions. If your standalone tests use only the PowerShell checks from this example, remove that dependency from the test manifest and keep the dependency on your product module. With the product imported, load the test manifest and invoke `Invoke-ModuleTests`.

See [handler selection and diagnostics](README-companion-handler-selection.md) if the inventory shows the ID but the call is rejected. For a monorepo runner, follow the [Vagrant test walkthrough](README-add-companion-tests.md).

## Show live updates using the Vagrant pattern

The [Vagrant handler](../src/Vagrant/src/Quietly.Vagrant/src/Commands.ps1#L91) parses each machine-readable stdout line in a nested call. It sends events and renders UI through the **parent** runtime, which owns the caller's listeners and dashboard. This is the event and UI portion of its output callback.

```powershell
param($event, $childRuntime)
if ($event.Stream -ne 'stdout') { return }
$parsed = ConvertFrom-QuietVagrantMachineReadableLine $event.Text
if ($null -eq $parsed) { return }

$Runtime.Emit($parsed.Type, $parsed)
if ($Runtime.Ui -and $parsed.Machine) {
    $Runtime.Ui.Write($parsed, $parsed.Machine)
}
```

Set a static header once with `$Runtime.Ui.SetHeader([string[]]$header)` when the dashboard exists. Use a stable lane key such as `Machine` to keep simultaneous updates separate. `Emit` supplies structured listener data. `Ui.Write` selects what the dashboard displays. Callers can use either independently and opt into event retention with `-CollectEvents`. [Try the Vagrant UI and listener examples](../src/Vagrant/src/Quietly.Vagrant/README.md#event-contract).

<!-- credits:begin -->
## Credits

This document is covered by the mandatory [CREDITS.md](../CREDITS.md), which records the licenses of all softwares which have Quietly companions
<!-- credits:end -->
