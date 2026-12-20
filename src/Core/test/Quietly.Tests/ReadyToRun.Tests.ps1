#requires -Version 7.7
function Test-QuietReadyToRunRouting {
    <#
    .SYNOPSIS
    Verifies RID/CLR routing to precompiled slots, malformed manifests and the portable fallback of the built Core.
    .PARAMETER WorkspaceRoot
    Source workspace under test.
    .PARAMETER RunDirectory
    Owned evidence and fixture directory.
    #>
    param([string]$WorkspaceRoot,[string]$RunDirectory)
    Import-Module ([IO.Path]::Combine($WorkspaceRoot,'scripts/lib/Common.psm1')) -DisableNameChecking -ErrorAction Stop
    . ([IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/src/Protocol.ps1'))
    $rids=@((Get-QuietRuntimeTargets $WorkspaceRoot).Rid)
    $fixture=[IO.Path]::Combine($RunDirectory,'readytorun-policy')
    [void][IO.Directory]::CreateDirectory($fixture)
    $properties=0;$malformed=0
    foreach($major in @(10,11,12)){
        $base=if($major -eq 10){'lib/inprocess'}else{'lib/engine'}
        foreach($rid in $rids){
            $slot=[IO.Path]::Combine($fixture,$base+'/'+$rid)
            [void][IO.Directory]::CreateDirectory($slot)
            Write-WorkspaceJson ([IO.Path]::Combine($slot,'build-manifest.json')) @{RuntimeIdentifier=$rid;ReadyToRun=$true}
        }
        foreach($mask in 0..63){
            $selected=@(for($i=0;$i -lt 6;$i++){if($mask -band (1 -shl $i)){$rids[$i]}})
            Write-WorkspaceJson ([IO.Path]::Combine($fixture,$base+'/build-manifest.json')) @{ReadyToRunTargets=$selected}
            foreach($rid in $rids){
                $actual=Resolve-QuietManagedTarget -RuntimeMajor $major -ModuleRoot $fixture -RuntimeIdentifier $rid
                $expected=if($rid -cin $selected){$base+'/'+$rid}else{$base}
                if($actual.Directory -cne $expected -or $actual.Framework -cne $(if($major -eq 10){'net10.0'}else{'net11.0'})){throw 'ReadyToRunRoutingPropertyFailed'}
                $properties++
            }
        }
    }
    foreach($bad in @('{','{"ReadyToRunTargets":null}','{"ReadyToRunTargets":["../escape"]}')){
        Write-WorkspaceJson ([IO.Path]::Combine($fixture,'lib/inprocess/win-x64/build-manifest.json')) @{RuntimeIdentifier='linux-x64';ReadyToRun=$true}
        [void][IO.File]::WriteAllTextAsync([IO.Path]::Combine($fixture,'lib/inprocess/build-manifest.json'),$bad,[Text.UTF8Encoding]::new($false)).GetAwaiter().GetResult()
        $rejected=$false
        try{$null=Resolve-QuietManagedTarget 10 $fixture $(if($bad.Contains('escape')){'../escape'}else{'win-x64'})}catch{$rejected=$true}
        if(!$rejected){throw 'ReadyToRunMalformedManifestAccepted'};$malformed++
    }
    Write-WorkspaceJson ([IO.Path]::Combine($fixture,'lib/inprocess/build-manifest.json')) @{ReadyToRunTargets=@('win-x64')}
    foreach($bad in @(@{RuntimeIdentifier='linux-x64';ReadyToRun=$true},@{RuntimeIdentifier='win-x64';ReadyToRun=$false})){
        Write-WorkspaceJson ([IO.Path]::Combine($fixture,'lib/inprocess/win-x64/build-manifest.json')) $bad
        $rejected=$false;try{$null=Resolve-QuietManagedTarget 10 $fixture win-x64}catch{$rejected=$true}
        if(!$rejected){throw 'ReadyToRunMismatchedSlotAccepted'};$malformed++
    }
    Write-WorkspaceJson ([IO.Path]::Combine($fixture,'lib/inprocess/win-x64/build-manifest.json')) @{RuntimeIdentifier='win-x64';ReadyToRun=$true}
    $source=(Get-Command Resolve-QuietManagedTarget).ScriptBlock.ToString()
    $mutants=@($source.Replace('if(!$selected){return $target}','if($true){return $target}'),$source.Replace('$target.Directory=$directory','$target.Directory=''lib/engine/win-x64'''))
    foreach($mutant in $mutants){
        $actual=& ([scriptblock]::Create($mutant)) -RuntimeMajor 10 -ModuleRoot $fixture -RuntimeIdentifier win-x64
        if($actual.Directory -ceq 'lib/inprocess/win-x64'){throw 'ReadyToRunRoutingMutantSurvived'}
    }
    $portable=[IO.Path]::Combine($WorkspaceRoot,'src/Core/src/Quietly/lib/inprocess/QuietCli.Engine.dll')
    if(Test-QuietReadyToRunImage $portable){throw 'ReadyToRunPortableFallbackContaminated'}
    Write-WorkspaceJson ([IO.Path]::Combine($RunDirectory,'readytorun-routing.json')) @{RoutingProperties=$properties;MalformedManifests=$malformed;MutantsKilled=2}
}
Set-StrictMode -Version Latest
