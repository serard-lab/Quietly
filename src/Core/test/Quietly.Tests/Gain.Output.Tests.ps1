#requires -Version 7.7
Set-StrictMode -Version Latest
function Test-QuietGainOutput {
    <#
    .SYNOPSIS
    Checks report formats, generated filter inputs, invalid options and read-only telemetry.
    .DESCRIPTION
    Runs against the real metadata engine in the launcher's private database.
    #>
    param()
    & (Get-Module Quietly) {
        $send=Get-Command Send-QuietRequest -CommandType Cmdlet
        $script:gainTestWrites=0
        $script:gainTestSelection=$null
        function Send-QuietRequest {
            <#
            .SYNOPSIS
            Observes telemetry writes and report filters without changing engine responses.
            .PARAMETER Request
            Closed engine metadata request.
            #>
            param($Request)
            if($Request.Action -eq 'save'){$script:gainTestWrites++}
            if($Request.Action -eq 'gain'){$script:gainTestSelection=$Request.Clone()}
            & $send $Request
        }
        $context='gain-output-'+[guid]::NewGuid().ToString('N')
        $null=& $send @{Action='save';Kind='invocation';Metadata=@{InvocationId=$context;Context=$context;Command='gain-fixture';Role='Business';Outcome='Success'}}
        $null=& $send @{Action='save';Kind='delivery';Metadata=@{InvocationId=$context;DeliveryId=$context+'-delivery';Context=$context;Command='gain-fixture';Role='Business';Outcome='Success';OutputBytes=17L}}
        $from=[DateTimeOffset]::UtcNow.AddMinutes(-1);$to=$from.AddMinutes(2)
        $check={
            $options=@{Context=$context;From=$from;To=$to}
            foreach($bounds in @(@{},@{From=$null;To=$null})){
                $all=Get-QuietCliGain -C $context @bounds
                if($all.GetType().FullName -ne 'System.Management.Automation.PSCustomObject'){throw 'GainDefaultObjectInvariant'}
                if($null -ne $all.From -or $null -ne $all.To -or $all.Invocations -ne 1 -or $script:gainTestSelection.From -ne -62135596800000L -or $script:gainTestSelection.To -ne 253402300799999L){throw 'GainUnboundedTimeInvariant'}
            }
            $since=Get-QuietCliGain -C $context -From $from
            if($since.From -ne $from -or $null -ne $since.To){throw 'GainLowerBoundInvariant'}
            $until=Get-QuietCliGain -C $context -To $to
            if($null -ne $until.From -or $until.To -ne $to){throw 'GainUpperBoundInvariant'}
            foreach($days in @(1,7,30,365)){
                $window=Get-QuietCliGain -C $context -Days $days -To $to
                if($window.From -ne $to.AddDays(-$days) -or $window.To -ne $to){throw 'GainExplicitDaysInvariant'}
            }
            $overridden=Get-QuietCliGain @options -Days 7
            if($overridden.From -ne $from){throw 'GainFromOverridesDaysInvariant'}
            $rejected=$false
            try{$null=Get-QuietCliGain -From $to -To $from}catch{$rejected=$_.Exception.Message -eq 'InvalidTimeRange'}
            if(!$rejected){throw 'GainReversedRangeAccepted'}
            $object=Get-QuietCliGain @options
            if($object.GetType().FullName -ne 'System.Management.Automation.PSCustomObject' -or $object.Invocations -ne 1 -or $object.RootDeliveries -ne 1 -or $object.RootDeliveryBytes -ne 17){throw 'GainDefaultObjectInvariant'}
            foreach($groupBy in @('Context','Command','Session','Module','Role','Outcome')){
                $report=Get-QuietCliGain @options -GroupBy $groupBy
                if($report.Invocations -ne 1 -or !$report.Complete){throw 'GainFilterProperty'}
            }
            $json=Get-QuietCliGain @options -AsJson
            $compact=Get-QuietCliGain @options -AsJson -Compress
            if($json -notmatch '\r?\n' -or $compact -match '\r?\n'){throw 'GainJsonWhitespaceInvariant'}
            if(($json|ConvertFrom-Json).Invocations -ne 1 -or ($compact|ConvertFrom-Json).RootDeliveries -ne 1){throw 'GainJsonCountersInvariant'}
            $yaml=Get-QuietCliGain @options -AsYaml
            if($yaml -notmatch '(?m)^Invocations: 1$' -or $yaml -notmatch '(?m)^Groups:' -or $yaml -match '^\s*\{' -or $yaml.Contains("`r")){throw 'GainYamlMappingInvariant'}
            foreach($invalid in @(@{Compress=$true},@{AsYaml=$true;Compress=$true},@{AsYaml=$true;AsJson=$true},@{AsObject=$true;AsJson=$true},@{AsObject=$true;AsYaml=$true},@{Compress=$false})){
                $rejected=$false
                try{$null=Get-QuietCliGain @options @invalid}catch{$rejected=$_.Exception.Message -in @('CompressRequiresAsJson','OutputFormatsAreExclusive')}
                if(!$rejected){throw 'GainInvalidFormatsAccepted'}
            }
            $random=[Random]::new(68131)
            foreach($index in 1..16){
                $absent=$context+'-é-'+$random.Next()
                $empty=Get-QuietCliGain -C $absent -MaxEvents ($random.Next(1,1000))
                if($empty.GetType().FullName -ne 'System.Management.Automation.PSCustomObject' -or $empty.Invocations -ne 0 -or $empty.Groups.Count -ne 0){throw 'GainEmptyFilterProperty'}
            }
            $after=Get-QuietCliGain @options -AsObject
            if($after.Invocations -ne 1 -or $after.RootDeliveries -ne 1 -or $after.RootDeliveryBytes -ne 17 -or $script:gainTestWrites -ne 0){throw 'GainReportRecordedTelemetry'}
        }
        try{
            & $check
            # The command is compiled: its mutants live in the C# configuration/delivery catalogue (GainCmdletCases).
            [pscustomobject]@{Seed=68131;GeneratedFilters=16;InvalidFormats=6;TimeBoundaryCases=10;State='Success'}
        }finally{
            Remove-Item Function:Send-QuietRequest -ErrorAction SilentlyContinue
            Remove-Variable gainTestWrites -Scope Script
            Remove-Variable gainTestSelection -Scope Script
        }
    }
}
