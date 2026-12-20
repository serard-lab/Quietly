#requires -Version 7.7
Set-StrictMode -Version Latest
Import-Module ([IO.Path]::Combine($PSScriptRoot,'Common.psm1')) -DisableNameChecking -ErrorAction Stop

function Get-QuietContainerConfigurationDefaults {
    <#
    .SYNOPSIS
    Returns the settings that apply when no configuration file sets them: every choice is probed.
    #>
    [ordered]@{Runtime='auto';Machine='';ScriptsTests=[ordered]@{Location='auto';Image='';QuietCli='auto';ThrottleLimit=0}}
}

function Read-QuietContainerConfigurationFile {
    <#
    .SYNOPSIS
    Reads one container configuration file and returns the settings it sets, validated; a missing file sets none.
    .DESCRIPTION
    The file is strict UTF-8 YAML of at most 64 KiB: 'schema: 1', then optionally 'runtime' (auto, podman, docker or
    none), 'machine' (the Podman machine every Podman command uses, empty for Podman's default connection) and
    'scriptsTests' with 'location' (auto, host or container), 'image' (an image reference, empty for the
    default), 'quietCli' (auto, on or off) and 'throttleLimit' (test files run at once, an integer from 0 to 64,
    0 for every logical processor but two). An unknown key, a duplicate key or an invalid value fails with the
    file's name; a key the file leaves out is not returned.
    .PARAMETER WorkspaceRoot
    Checkout owning the checksum-pinned YAML reader.
    .PARAMETER Path
    The configuration file.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[Parameter(Mandatory)][string]$Path)
    $settings=[ordered]@{}
    if(![IO.File]::Exists($Path)){return $settings}
    $name=[IO.Path]::GetFileName($Path)
    $file=Get-Item -LiteralPath $Path -Force
    if($file.Length -gt 65536 -or $file.Attributes -band [IO.FileAttributes]::ReparsePoint){throw ('ContainerConfigurationFileInvalid: '+$name)}
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'Resources.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Ensure-QuietResource -WorkspaceRoot $WorkspaceRoot -RelativePath resources/yaml/YamlDotNet.dll -AssemblyType YamlDotNet.Serialization.DeserializerBuilder
    # Strict UTF-8: an invalid byte fails the read instead of decoding to U+FFFD.
    $strict=[Text.Encoding]::GetEncoding('utf-8',[Text.EncoderFallback]::ExceptionFallback,[Text.DecoderFallback]::ExceptionFallback)
    $document=try{[YamlDotNet.Serialization.DeserializerBuilder]::new().WithDuplicateKeyChecking().WithMaximumRecursion(8).Build().Deserialize([IO.File]::ReadAllText($file.FullName,$strict))}catch{throw ('ContainerConfigurationSyntaxInvalid: '+$name)}
    # PSMutant-Equivalent: -cne -> -ne: the expected schema, 1, holds no letter, so ignoring case accepts no other text.
    if($document -isnot [Collections.IDictionary] -or [string]$document['schema'] -cne '1'){throw ('ContainerConfigurationSchemaInvalid: '+$name)}
    $choice={param([string]$Key,$Value,[string[]]$Allowed)
        if($Value -isnot [string] -or $Value -cnotin $Allowed){throw ('ContainerConfigurationValueInvalid: '+$name+': '+$Key+' must be '+($Allowed -join ', '))}
        $Value}
    foreach($key in $document.Keys){
        switch -CaseSensitive ($key){
            'schema'{}
            'runtime'{$settings.Runtime=& $choice 'runtime' $document[$key] @('auto','podman','docker','none')}
            'machine'{
                # Empty keeps Podman's default connection; otherwise a Podman machine name.
                $value=$document[$key]
                if($null -eq $value){$value=''}
                # PSMutant-Equivalent: -cnotmatch -> -notmatch: the pattern lists both cases of every letter it accepts (A-Za-z), so ignoring case matches the same names.
                if($value -isnot [string] -or $value -cnotmatch '\A([A-Za-z0-9][A-Za-z0-9._-]*)?\z'){throw ('ContainerConfigurationValueInvalid: '+$name+': machine must be a Podman machine name')}
                $settings.Machine=$value
            }
            'scriptsTests'{
                $section=$document[$key]
                if($section -isnot [Collections.IDictionary]){throw ('ContainerConfigurationValueInvalid: '+$name+': scriptsTests must be a mapping')}
                $tests=[ordered]@{}
                foreach($field in $section.Keys){
                    $value=$section[$field]
                    switch -CaseSensitive ($field){
                        'location'{$tests.Location=& $choice 'scriptsTests.location' $value @('auto','host','container')}
                        'quietCli'{$tests.QuietCli=& $choice 'scriptsTests.quietCli' $value @('auto','on','off')}
                        'image'{
                            # Empty keeps the default image; otherwise a plain reference, optionally pinned by digest.
                            if($null -eq $value){$value=''}
                            if($value -isnot [string] -or $value -cnotmatch '\A([a-z0-9][a-z0-9._/:-]*(@sha256:[a-f0-9]{64})?)?\z'){throw ('ContainerConfigurationValueInvalid: '+$name+': scriptsTests.image must be an image reference')}
                            $tests.Image=$value
                        }
                        'throttleLimit'{
                            # A plain decimal integer: the YAML reader returns every scalar as text, quoted or not.
                            # PSMutant-Equivalent: -cnotmatch -> -notmatch: the pattern holds digits only, which have no case.
                            if($value -isnot [string] -or $value -cnotmatch '\A(0|[1-9][0-9]?)\z' -or [int]$value -gt 64){throw ('ContainerConfigurationValueInvalid: '+$name+': scriptsTests.throttleLimit must be an integer from 0 to 64')}
                            $tests.ThrottleLimit=[int]$value
                        }
                        default{throw ('ContainerConfigurationKeyUnknown: '+$name+': scriptsTests.'+$field)}
                    }
                }
                $settings.ScriptsTests=$tests
            }
            default{throw ('ContainerConfigurationKeyUnknown: '+$name+': '+$key)}
        }
    }
    $settings
}

function Get-QuietContainerConfiguration {
    <#
    .SYNOPSIS
    Returns the container settings of a checkout: the defaults, then .container.yaml, then .container.local.yaml.
    .DESCRIPTION
    .container.yaml is tracked and shared; .container.local.yaml is ignored by Git and overrides it key by key on one
    machine. Each setting left 'auto' is probed by the code that uses it. Returns {Runtime, Machine,
    ScriptsTestsLocation, ScriptsTestsImage, ScriptsTestsQuietCli, ScriptsTestsThrottleLimit, Sources}, Sources
    listing the files that were read.
    .PARAMETER WorkspaceRoot
    Checkout root, owning the YAML reader.
    .PARAMETER Directory
    Directory holding the two files; defaults to WorkspaceRoot.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string]$Directory)
    if(!$Directory){$Directory=$WorkspaceRoot}
    $merged=Get-QuietContainerConfigurationDefaults
    $sources=[Collections.Generic.List[string]]::new()
    foreach($name in '.container.yaml','.container.local.yaml'){
        $path=[IO.Path]::Combine($Directory,$name)
        $settings=Read-QuietContainerConfigurationFile -WorkspaceRoot $WorkspaceRoot -Path $path
        if([IO.File]::Exists($path)){$sources.Add($name)}
        if($settings.Contains('Runtime')){$merged.Runtime=$settings.Runtime}
        if($settings.Contains('Machine')){$merged.Machine=$settings.Machine}
        # A file without scriptsTests has no field to merge; strict mode refuses to read the absent key as a member.
        if($settings.Contains('ScriptsTests')){foreach($field in $settings.ScriptsTests.Keys){$merged.ScriptsTests[$field]=$settings.ScriptsTests[$field]}}
    }
    [pscustomobject]@{Runtime=$merged.Runtime;Machine=$merged.Machine;ScriptsTestsLocation=$merged.ScriptsTests.Location;ScriptsTestsImage=$merged.ScriptsTests.Image;ScriptsTestsQuietCli=$merged.ScriptsTests.QuietCli;ScriptsTestsThrottleLimit=[int]$merged.ScriptsTests.ThrottleLimit;Sources=[string[]]$sources.ToArray()}
}

function Resolve-QuietContainerRuntime {
    <#
    .SYNOPSIS
    Turns the configured runtime into the container engine to use, {Engine, Reason}: Engine is null when none is used.
    .DESCRIPTION
    'none' uses no engine. 'podman' or 'docker' requires that application on PATH. 'auto' probes as
    Resolve-QuietVirtEngine does: QUIET_CONTAINER_RUNTIME in the checkout .env, then Podman, then Docker; finding
    none is not an error, Reason then says why.
    .PARAMETER Runtime
    Configured runtime: auto, podman, docker or none, in lower case as the configuration file requires.
    .PARAMETER WorkspaceRoot
    Checkout owning .env.
    #>
    param([Parameter(Mandatory)][ValidateSet('auto','podman','docker','none',IgnoreCase=$false)][string]$Runtime,[Parameter(Mandatory)][string]$WorkspaceRoot)
    # PSMutant-Equivalent: -ceq -> -eq: the parameter accepts only the lower-case literals auto, podman, docker and none, so no value differs from none by case only.
    if($Runtime -ceq 'none'){return [pscustomobject]@{Engine=$null;Reason='runtime: none'}}
    # PSMutant-Equivalent: -cne -> -ne: the parameter accepts only the lower-case literals auto, podman, docker and none, so no value differs from auto by case only.
    if($Runtime -cne 'auto'){return [pscustomobject]@{Engine=(Resolve-QuietVirtEngine -ContainerRuntime $Runtime -Available -WorkspaceRoot $WorkspaceRoot);Reason=$null}}
    try{[pscustomobject]@{Engine=(Resolve-QuietVirtEngine -Available -WorkspaceRoot $WorkspaceRoot);Reason=$null}}
    catch{[pscustomobject]@{Engine=$null;Reason=$_.Exception.Message}}
}

function Use-QuietContainerMachine {
    <#
    .SYNOPSIS
    Points every Podman command of this process at the configured Podman machine and returns its connection name.
    .DESCRIPTION
    Reads 'machine' from the checkout configuration. Empty keeps Podman's default connection and returns $null. A named
    machine must exist (ContainerMachineMissing) and run (ContainerMachineNotRunning): it is never started here. Its
    connection, the machine name or '<name>-root' for a rootful machine, goes to CONTAINER_CONNECTION, which every
    Podman child process of this process inherits. A CONTAINER_CONNECTION already set wins and is returned unchanged,
    so the machine is checked once per process.
    .PARAMETER WorkspaceRoot
    Checkout holding the configuration files.
    .PARAMETER Podman
    Podman executable; defaults to podman on PATH.
    #>
    param([Parameter(Mandatory)][string]$WorkspaceRoot,[string]$Podman)
    if(![string]::IsNullOrEmpty($env:CONTAINER_CONNECTION)){return $env:CONTAINER_CONNECTION}
    $machine=[string](Get-QuietContainerConfiguration -WorkspaceRoot $WorkspaceRoot).Machine
    if(!$machine){return $null}
    if(!$Podman){$Podman=(Get-Command podman -CommandType Application -ErrorAction Stop|Select-Object -First 1).Source}
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'Podman.psm1')) -DisableNameChecking -ErrorAction Stop
    $found=Get-QuietPodmanMachine -Podman $Podman -Name $machine
    if($null -eq $found){throw ('ContainerMachineMissing: '+$machine+': create it with scripts/New-PodmanMachine.ps1 -Name '+$machine)}
    if(!$found.Running){throw ('ContainerMachineNotRunning: '+$machine+': start it with scripts/Start-PodmanMachine.ps1 -Name '+$machine)}
    $connection=if($found.Rootful){$machine+'-root'}else{$machine}
    $env:CONTAINER_CONNECTION=$connection
    $connection
}

function Format-QuietContainerMachineText {
    <#
    .SYNOPSIS
    Returns the text of a configuration file with its top-level 'machine' key set to a Podman machine name.
    .DESCRIPTION
    An empty or missing text becomes a new .container.local.yaml: a comment, 'schema: 1' and the key. Otherwise a
    'machine:' line at the start of a line is replaced and every other byte is kept; without one, the key is appended
    on a line of its own.
    .PARAMETER Text
    Current text of the file; empty or $null when it does not exist.
    .PARAMETER Machine
    Podman machine name.
    #>
    param([AllowNull()][AllowEmptyString()][string]$Text,[Parameter(Mandatory)][ValidatePattern('\A[A-Za-z0-9][A-Za-z0-9._-]*\z')][string]$Machine)
    $line='machine: '+$Machine
    if([string]::IsNullOrEmpty($Text)){return "# This machine's overrides of .container.yaml, key by key. Ignored by Git.`nschema: 1`n`n"+$line+"`n"}
    $pattern='(?m)^machine:[^\r\n]*'
    # The name holds no '$', so the replacement is literal.
    if([regex]::IsMatch($Text,$pattern)){return [regex]::Replace($Text,$pattern,$line)}
    if(!$Text.EndsWith("`n")){$Text+="`n"}
    $Text+$line+"`n"
}

Export-ModuleMember -Function Read-QuietContainerConfigurationFile,Get-QuietContainerConfiguration,Resolve-QuietContainerRuntime,Use-QuietContainerMachine,Format-QuietContainerMachineText
