#requires -Version 7.7
Set-StrictMode -Version Latest
function ConvertTo-QuietGitTestCanonical {
    <#
    .SYNOPSIS
    Normalizes fixture maps and DTOs for migration comparisons, never a Quietly result envelope.
    .PARAMETER Value
    Explicit fixture binding or parser-owned business graph.
    #>
    param([AllowNull()]$Value)
    if($null -eq $Value -or $Value -is [string] -or $Value -is [ValueType]){return $Value}
    if($Value -is [Collections.IDictionary]){
        $map=[ordered]@{};foreach($key in @($Value.Keys|Sort-Object -CaseSensitive)){$map[$key]=ConvertTo-QuietGitTestCanonical $Value[$key]};return $map
    }
    if($Value -is [Collections.IEnumerable]){$items=[Collections.Generic.List[object]]::new();foreach($item in $Value){$items.Add((ConvertTo-QuietGitTestCanonical $item))};return ,$items.ToArray()}
    $map=[ordered]@{};foreach($property in @($Value.PSObject.Properties|Sort-Object Name -CaseSensitive)){$map[$property.Name]=ConvertTo-QuietGitTestCanonical $property.Value};return $map
}
function Measure-QuietGitMigration {
    <#
    .SYNOPSIS
    Compares existing PowerShell bindings/parsers with the local C# companion using authored fixture vectors.
    .PARAMETER RunDirectory
    Owned directory for the parser slot-routing fixtures.
    #>
    param([Parameter(Mandatory)][string]$RunDirectory)
    $canonical=Get-Command ConvertTo-QuietGitTestCanonical
    & (Get-Module Quietly.Git) {
        param($baseline,$canonical,$fixture)
        . $baseline
        Import-QuietGitParser
        # The loaded parser comes from the directory the routing selects for this host.
        $selected=[IO.Path]::GetFullPath([IO.Path]::Combine($script:GitRoot,(Resolve-QuietGitParserDirectory)))
        if([IO.Path]::GetDirectoryName([Quietly.Git.GitArguments].Assembly.Location) -cne $selected){throw 'GitParserLoadedOutsideSelectedSlot'}
        # Property: a host RID routes to its precompiled slot exactly when the portable build names it.
        $rids=@('win-x64','win-arm64','linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64')
        $portable=[IO.Path]::Combine($fixture,'lib/parser/net11.0')
        foreach($rid in $rids){
            [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($portable,$rid))
            [IO.File]::WriteAllText([IO.Path]::Combine($portable,$rid,'build-manifest.json'),(@{RuntimeIdentifier=$rid;ReadyToRun=$true}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
        }
        foreach($mask in 0..63){
            $named=@(for($i=0;$i -lt 6;$i++){if($mask -band (1 -shl $i)){$rids[$i]}})
            [IO.File]::WriteAllText([IO.Path]::Combine($portable,'build-manifest.json'),(@{ReadyToRunTargets=$named}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
            foreach($rid in $rids){
                $expected=if($rid -cin $named){'lib/parser/net11.0/'+$rid}else{'lib/parser/net11.0'}
                if((Resolve-QuietGitParserDirectory -ModuleRoot $fixture -Framework 'net11.0' -RuntimeIdentifier $rid) -cne $expected){throw ('GitParserRoutingPropertyFailed: '+$rid+' mask='+$mask)}
            }
        }
        [IO.File]::WriteAllText([IO.Path]::Combine($portable,'build-manifest.json'),'{"Binaries":[]}',[Text.UTF8Encoding]::new($false))
        if((Resolve-QuietGitParserDirectory -ModuleRoot $fixture -Framework 'net11.0' -RuntimeIdentifier 'win-x64') -cne 'lib/parser/net11.0'){throw 'GitParserRoutedWithoutTargets'}
        # A named slot whose own manifest is IL, for another RID, or the RID itself malformed, is refused instead of loaded.
        $refusals=@(
            @{Targets=@('win-x64');Rid='win-x64';Slot=@{RuntimeIdentifier='win-x64';ReadyToRun=$false};Code='GitParserReadyToRunTargetMismatch'}
            @{Targets=@('win-x64');Rid='win-x64';Slot=@{RuntimeIdentifier='linux-x64';ReadyToRun=$true};Code='GitParserReadyToRunTargetMismatch'}
            @{Targets=@('win-x64');Rid='win-x64';Slot=@{RuntimeIdentifier='win-x64'};Code='GitParserReadyToRunTargetMismatch'}
            @{Targets=@('../escape');Rid='../escape';Slot=$null;Code='GitParserRuntimeIdentifierInvalid'}
        )
        foreach($refusal in $refusals){
            [IO.File]::WriteAllText([IO.Path]::Combine($portable,'build-manifest.json'),(@{ReadyToRunTargets=$refusal.Targets}|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
            if($refusal.Slot){[IO.File]::WriteAllText([IO.Path]::Combine($portable,$refusal.Rid,'build-manifest.json'),($refusal.Slot|ConvertTo-Json),[Text.UTF8Encoding]::new($false))}
            $observed=$null;try{$null=Resolve-QuietGitParserDirectory -ModuleRoot $fixture -Framework 'net11.0' -RuntimeIdentifier $refusal.Rid}catch{$observed=$_.Exception.Message}
            if($observed -cne $refusal.Code){throw ('GitParserRoutingRefusalChanged: expected '+$refusal.Code+', observed '+$observed)}
        }
        foreach($major in @(11,12)){
            if((Resolve-QuietGitParserTarget -RuntimeMajor $major) -cne 'net11.0'){throw 'GitParserTargetSelectionChanged'}
        }
        foreach($major in @(9,10)){
            $refusal=$null;try{$null=Resolve-QuietGitParserTarget -RuntimeMajor $major}catch{$refusal=$_.Exception.Message}
            if($refusal -cne 'GitParserRequiresNet11OrLater'){throw ('GitParserAcceptedIncompatibleClr: CLR '+$major)}
        }
        $framework=[Quietly.Git.GitArguments].Assembly.GetCustomAttributes([System.Runtime.Versioning.TargetFrameworkAttribute],$false)[0].FrameworkName
        if($framework -cne '.NETCoreApp,Version=v11.0'){throw 'GitParserLoadedWrongFramework'}
        $schema=Get-GitArgumentSchema
        $vectors=@(
            @{Command='status';Argv=@('-sb','--untracked-files','--','-path')},
            @{Command='log';Argv=@('--author','--all','-n2','--grep=','--','é file')},
            @{Command='commit';Argv=@('-am','--looks-like-flag')},
            @{Command='diff';Argv=@('--unknown','--','-p')},
            @{Command='stash';Argv=@('push','-m','--all','--','file')},
            @{Command='worktree';Argv=@('list','--porcelain','-z')},
            @{Command='update-index';Argv=@('--cacheinfo','100644',('a'*40),'path')},
            @{Command='log';Argv=@('--format=','--','')},
            @{Command='no-curated-command';Argv=@('x','--all')}
        )
        foreach($vector in $vectors){
            $expected=Get-GitArgumentTokenBaseline -Command $vector.Command -ArgumentList $vector.Argv -Version '2.56.0' -Schema $schema
            $actual=Get-GitArgumentToken -Command $vector.Command -ArgumentList $vector.Argv -Version '2.56.0' -Schema $schema
            $left=ConvertTo-Json -InputObject (& $canonical $expected) -Depth 40 -Compress
            $right=ConvertTo-Json -InputObject (& $canonical $actual) -Depth 40 -Compress
            if($left -cne $right){
                $position=0;while($position -lt [Math]::Min($left.Length,$right.Length) -and $left[$position] -ceq $right[$position]){$position++}
                $start=[Math]::Max(0,$position-50)
                throw ('GitBindingMigrationChanged: '+$vector.Command+' index='+$position+' expected='+$left.Substring($start,[Math]::Min(180,$left.Length-$start))+' actual='+$right.Substring($start,[Math]::Min(180,$right.Length-$start)))
            }
        }
        $id='a'*40;$record=[Text.Encoding]::UTF8.GetBytes("1 M. N... 100644 100644 100644 $id $id é file")
        $line=[Text.Encoding]::UTF8.GetBytes('+é content')
        foreach($operation in @('Status','Patch','Binding')){
            foreach($iteration in 1..3){
                foreach($implementation in $(if($iteration%2){@('PowerShell','CSharp')}else{@('CSharp','PowerShell')})){
                    if($operation -eq 'Status'){$data=@{Pending=$null;Counts=@{Changed=0L;Staged=0L;Unstaged=0L;Untracked=0L;Conflicted=0L;Renamed=0L;Ignored=0L};Entries=[Collections.Generic.List[object]]::new()};$calls=2000}
                    elseif($operation -eq 'Patch'){
                        $data=New-QuietGitPatch diff '2.56.0';$calls=2000
                        foreach($text in @('diff --git a/f b/f','--- a/f','+++ b/f','@@ -1 +1 @@')){[Quietly.Git.GitRecords]::Patch([Text.Encoding]::UTF8.GetBytes($text),$data)}
                    }else{$calls=100}
                    $watch=[Diagnostics.Stopwatch]::StartNew()
                    foreach($call in 1..$calls){
                        switch($operation){
                            Status {if($implementation -eq 'PowerShell'){Receive-QuietGitStatusRecordBaseline $record $data}else{[Quietly.Git.GitRecords]::Status($record,$data)}}
                            Patch {if($implementation -eq 'PowerShell'){Receive-QuietGitPatchRecordBaseline $line $data}else{[Quietly.Git.GitRecords]::Patch($line,$data)}}
                            Binding {$binding=if($implementation -eq 'PowerShell'){Get-GitArgumentTokenBaseline -Command log -ArgumentList @('--author','--all','-n2','--','path') -Version '2.56.0' -Schema $schema}else{Get-GitArgumentToken -Command log -ArgumentList @('--author','--all','-n2','--','path') -Version '2.56.0' -Schema $schema}}
                        }
                    }
                    $watch.Stop()
                    if($operation -eq 'Status' -and ($data.Counts.Changed -ne $calls -or $data.Counts.Staged -ne $calls -or $data.Entries.Count -ne $calls)){throw 'GitStatusBenchmarkCounterMismatch'}
                    if($operation -eq 'Patch' -and ($data.Files.Count -ne 1 -or $data.Files[0].Hunks[0].Lines.Count -ne $calls)){throw 'GitPatchBenchmarkCounterMismatch'}
                    if($operation -eq 'Binding' -and (!$binding.Complete -or $binding.Options.Count -ne 2 -or $binding.Operands[0] -cne 'path')){throw 'GitBindingBenchmarkCounterMismatch'}
                    @{Kind='GitLocalParser';Operation=$operation;Implementation=$implementation;Iteration=$iteration;Calls=$calls;ElapsedMs=$watch.Elapsed.TotalMilliseconds;ProtocolBytes=0L;Scope='Same authored Git records or argv; local parsing/policy construction only, no Git process, engine IPC or native startup.'}
                }
            }
        }
    } ([IO.Path]::Combine($PSScriptRoot,'Migration.Baseline.ps1')) $canonical ([IO.Path]::Combine($RunDirectory,'parser-routing'))
}
