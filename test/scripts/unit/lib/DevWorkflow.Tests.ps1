#requires -Version 7.7
Set-StrictMode -Version Latest
# The library of the development flow entry point: the Name=Value words of a task, the verdict of a run, and the console.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name DevWorkflow
    $seed=Get-QuietTestSeed
    $describe={param($values)@($values.Keys|ForEach-Object {$_+'<'+(@($values[$_]) -join '|')+'>'+@($values[$_]).Count}) -join ' '}
    $step={param($index,$target,$state)[pscustomobject]@{Index=$index;Target=$target;State=$state}}
}

Describe 'ConvertTo-QuietDevWorkflowArgument' {
    It 'reads <Words> as <Expected>' -ForEach @(
        @{Words=@();Expected=''}
        @{Words=@('Message=Read keys');Expected='Message<Read keys>1'}
        @{Words=@('Message=a=b=c');Expected='Message<a=b=c>1'}
        @{Words=@('Message=');Expected='Message<>1'}
        @{Words=@('Message= padded ');Expected='Message< padded >1'}
        @{Words=@('Message=-Fast');Expected='Message<-Fast>1'}
        @{Words=@('Kind=fix','Name=dotenv');Expected='Kind<fix>1 Name<dotenv>1'}
        @{Words=@('Name=dotenv','Kind=fix');Expected='Name<dotenv>1 Kind<fix>1'}
        @{Words=@('Module=Quietly','Version=1.0','Module=Quietly.Git','module=Quietly.Vagrant');Expected='Module<Quietly|Quietly.Git|Quietly.Vagrant>3 Version<1.0>1'}
        @{Words=@('A1=x','a1=y');Expected='A1<x|y>2'}
        @{Words=@("Message=two`nlines");Expected="Message<two`nlines>1"}
    ) {
        & $describe (ConvertTo-QuietDevWorkflowArgument -Argument $Words)|Should -BeExactly $Expected
    }

    It 'returns an ordered table, empty without words' {
        $values=ConvertTo-QuietDevWorkflowArgument
        $values|Should -BeOfType ([Collections.Specialized.OrderedDictionary])
        $values.Count|Should -Be 0
        (ConvertTo-QuietDevWorkflowArgument -Argument $null).Count|Should -Be 0
        $single=ConvertTo-QuietDevWorkflowArgument -Argument 'Message=one'
        $single['Message']|Should -BeOfType ([string])
        ,(ConvertTo-QuietDevWorkflowArgument -Argument 'M=1','M=2')['M']|Should -BeOfType ([object[]])
    }

    It 'refuses <Word> with DevWorkflowArgumentInvalid' -ForEach @(
        @{Word='Message'}
        @{Word=''}
        @{Word='=value'}
        @{Word=' Message=value'}
        @{Word='-Message=value'}
        @{Word='1Message=value'}
        @{Word='Mes sage=value'}
        @{Word='Mes-sage=value'}
        @{Word='Message:value'}
        @{Word="Mes`nsage=value"}
        # The Kelvin sign equals the letter K when case is ignored; it is not an ASCII letter.
        @{Word=[string][char]0x212A+'ind=value'}
    ) {
        {ConvertTo-QuietDevWorkflowArgument -Argument 'Kind=fix',$Word}|Should -Throw -ExpectedMessage ('DevWorkflowArgumentInvalid: <'+$Word+'> is not Name=Value.')
    }

    It 'bounds the word that a refusal shows' {
        $message=$null
        try{$null=ConvertTo-QuietDevWorkflowArgument -Argument ('x'*500)}catch{$message=$_.Exception.Message}
        $message|Should -BeExactly ('DevWorkflowArgumentInvalid: <'+('x'*60)+'...> is not Name=Value.')
        {ConvertTo-QuietDevWorkflowArgument -Argument ('a'+('y'*59)+'z')}|Should -Throw -ExpectedMessage ('DevWorkflowArgumentInvalid: <a'+('y'*59)+'...> is not Name=Value.')
        {ConvertTo-QuietDevWorkflowArgument -Argument ('y'*60)}|Should -Throw -ExpectedMessage ('DevWorkflowArgumentInvalid: <'+('y'*60)+'> is not Name=Value.')
    }

    It 'gives back every value written as words, in order, whatever the values hold (property)' {
        $null=Invoke-QuietProperty -Name 'dev-workflow-arguments' -Seed $seed -Count 200 -Generator {param($random)
            $names=@('Message','Kind','Name','Module','Version','X9')
            [object[]]@(foreach($index in 0..($random.Next(0,6))){
                @{Name=(Get-QuietRandomItem $random $names);Value=(New-QuietRandomString $random -Alphabet ('ab =-:''"$`{}|,;'+[char]0xE9+"`n") -MinLength 0 -MaxLength 12)}
            })
        } -Property {param($case)
            $values=ConvertTo-QuietDevWorkflowArgument -Argument ([string[]]@($case|ForEach-Object {$_.Name+'='+$_.Value}))
            $expected=[ordered]@{}
            foreach($pair in $case){if($expected.Contains($pair.Name)){$expected[$pair.Name]=@($expected[$pair.Name])+$pair.Value}else{$expected[$pair.Name]=$pair.Value}}
            if((& $describe $values) -cne (& $describe $expected)){throw ('read '+(& $describe $values)+', expected '+(& $describe $expected))}
        }
    }

    It 'either reads a word or refuses it under its code (fuzz)' {
        $null=Invoke-QuietProperty -Name 'dev-workflow-argument-fuzz' -Seed $seed -Count 300 -Generator {param($random)
            New-QuietRandomString $random -Alphabet ('aB9= -:_'+[char]0xE9) -MinLength 0 -MaxLength 10
        } -Property {param($case)
            $wellFormed=$case -cmatch '\A[A-Za-z][A-Za-z0-9]*='
            try{$values=ConvertTo-QuietDevWorkflowArgument -Argument $case}catch{
                if($wellFormed -or $_.Exception.Message -cne ('DevWorkflowArgumentInvalid: <'+$case+'> is not Name=Value.')){throw}
                return
            }
            if(!$wellFormed){throw 'a malformed word was read'}
            $name=$case.Substring(0,$case.IndexOf('='))
            if($values.Count -ne 1 -or $values[$name] -cne $case.Substring($name.Length+1)){throw 'the word was read as something else'}
        }
    }
}

Describe 'Assert-QuietDevWorkflowRun' {
    It 'passes a result whose run is <State>' -ForEach @(
        @{State='Succeeded'}
        @{State='Planned'}
    ) {
        {Assert-QuietDevWorkflowRun -Result ([pscustomobject]@{Task='check';Run=[pscustomobject]@{State=$State;Steps=@((& $step 1 'a.ps1' 'Failed'))}})}|Should -Not -Throw
    }

    It 'passes a result without a run, and returns nothing' {
        Assert-QuietDevWorkflowRun -Result ([pscustomobject]@{Task='status';Run=$null})|Should -BeNullOrEmpty
        Assert-QuietDevWorkflowRun -Result ([pscustomobject]@{Task='status'})|Should -BeNullOrEmpty
        Assert-QuietDevWorkflowRun -Result ([pscustomobject]@{Task='check';Run=[pscustomobject]@{State='Succeeded';Steps=@()}})|Should -BeNullOrEmpty
    }

    It 'stops a run that is <State> with <Expected>' -ForEach @(
        @{State='Failed';Steps=@(@(1,'a.ps1','Succeeded'),@(2,'b.ps1','Failed'),@(3,'c.ps1','NotRun'));Expected='DevWorkflowTaskFailed: prepare: step 2, b.ps1, is Failed.'}
        @{State='Failed';Steps=@(@(1,'git','Failed'),@(2,'b.ps1','Failed'));Expected='DevWorkflowTaskFailed: prepare: step 1, git, is Failed.'}
        @{State='Failed';Steps=@(,@(1,'a.ps1','Succeeded'));Expected='DevWorkflowTaskFailed: prepare: state <Failed>.'}
        @{State='Failed';Steps=@();Expected='DevWorkflowTaskFailed: prepare: state <Failed>.'}
        @{State='Failed';Steps=@(@(1,'a.ps1','succeeded'),@(2,'b.ps1','Failed'));Expected='DevWorkflowTaskFailed: prepare: step 1, a.ps1, is succeeded.'}
        @{State='declined';Steps=@();Expected='DevWorkflowTaskFailed: prepare: state <declined>.'}
        @{State='Running';Steps=@(,@(1,'a.ps1','Running'));Expected='DevWorkflowTaskFailed: prepare: step 1, a.ps1, is Running.'}
        @{State='succeeded';Steps=@();Expected='DevWorkflowTaskFailed: prepare: state <succeeded>.'}
        @{State='planned';Steps=@();Expected='DevWorkflowTaskFailed: prepare: state <planned>.'}
        @{State='';Steps=@();Expected='DevWorkflowTaskFailed: prepare: state <>.'}
        @{State=$null;Steps=@();Expected='DevWorkflowTaskFailed: prepare: state <>.'}
        @{State='Declined';Steps=@(,@(1,'a.ps1','Declined'));Expected='DevWorkflowTaskDeclined: prepare'}
    ) {
        $reports=@($Steps|ForEach-Object {& $step $_[0] $_[1] $_[2]})
        {Assert-QuietDevWorkflowRun -Result ([pscustomobject]@{Task='prepare';Run=[pscustomobject]@{State=$State;Steps=$reports}})}|Should -Throw -ExpectedMessage $Expected
    }

    It 'stops a run that states nothing' {
        {Assert-QuietDevWorkflowRun -Result ([pscustomobject]@{Task='prepare';Run=[pscustomobject]@{Other=1}})}|Should -Throw -ExpectedMessage 'DevWorkflowTaskFailed: prepare: state <>.'
        {Assert-QuietDevWorkflowRun -Result ([pscustomobject]@{Run=[pscustomobject]@{State='Failed'}})}|Should -Throw -ExpectedMessage 'DevWorkflowTaskFailed: : state <Failed>.'
    }

    It 'passes only the two states that are not a failure, whatever the steps (property)' {
        $null=Invoke-QuietProperty -Name 'dev-workflow-verdict' -Seed $seed -Count 200 -Generator {param($random)
            $states=@('Succeeded','Planned','Failed','Declined','NotRun','Running','','succeeded')
            @{State=(Get-QuietRandomItem $random $states);Steps=[object[]]@(foreach($index in 1..($random.Next(1,5))){@{Index=$index;Target='s'+$index;State=(Get-QuietRandomItem $random $states)}})}
        } -Property {param($case)
            $result=[pscustomobject]@{Task='t';Run=[pscustomobject]@{State=$case.State;Steps=@($case.Steps|ForEach-Object {[pscustomobject]$_})}}
            $message=$null
            try{Assert-QuietDevWorkflowRun -Result $result}catch{$message=$_.Exception.Message}
            $passes=$case.State -cin @('Succeeded','Planned')
            if($passes -ne ($null -eq $message)){throw ('state '+$case.State+' gave <'+$message+'>')}
            if(!$passes -and $message -cnotmatch '\ADevWorkflowTask(?:Failed|Declined): t'){throw ('no code in <'+$message+'>')}
        }
    }
}

Describe 'Resolve-QuietDevWorkflowConsole' {
    It 'chooses <Name> for <Console>, board <Board>, when interactive is <Interactive> and a task is given is <TaskGiven>' -ForEach @(
        @{Console='Auto';Interactive=$true;TaskGiven=$false;Name='Host';Board=$true}
        @{Console='Auto';Interactive=$true;TaskGiven=$true;Name='Host';Board=$false}
        @{Console='Auto';Interactive=$false;TaskGiven=$false;Name='Plain';Board=$false}
        @{Console='Auto';Interactive=$false;TaskGiven=$true;Name='Plain';Board=$false}
        @{Console='Host';Interactive=$true;TaskGiven=$false;Name='Host';Board=$true}
        @{Console='Host';Interactive=$true;TaskGiven=$true;Name='Host';Board=$false}
        @{Console='Host';Interactive=$false;TaskGiven=$false;Name='Host';Board=$true}
        @{Console='Host';Interactive=$false;TaskGiven=$true;Name='Host';Board=$false}
        @{Console='Plain';Interactive=$true;TaskGiven=$false;Name='Plain';Board=$false}
        @{Console='Plain';Interactive=$true;TaskGiven=$true;Name='Plain';Board=$false}
        @{Console='Plain';Interactive=$false;TaskGiven=$false;Name='Plain';Board=$false}
        @{Console='Plain';Interactive=$false;TaskGiven=$true;Name='Plain';Board=$false}
        @{Console='Spectre';Interactive=$true;TaskGiven=$false;Name='Spectre';Board=$true}
        @{Console='Spectre';Interactive=$true;TaskGiven=$true;Name='Spectre';Board=$false}
        @{Console='Spectre';Interactive=$false;TaskGiven=$false;Name='Spectre';Board=$true}
        @{Console='Spectre';Interactive=$false;TaskGiven=$true;Name='Spectre';Board=$false}
        @{Console='spectre';Interactive=$false;TaskGiven=$true;Name='Spectre';Board=$false}
        @{Console='host';Interactive=$false;TaskGiven=$false;Name='Host';Board=$true}
        @{Console='auto';Interactive=$true;TaskGiven=$false;Name='Host';Board=$true}
    ) {
        $choice=Resolve-QuietDevWorkflowConsole -Console $Console -Interactive $Interactive -TaskGiven $TaskGiven
        $choice.Name|Should -BeExactly $Name
        $choice.Board|Should -BeExactly $Board
        @($choice.PSObject.Properties.Name)|Should -BeExactly @('Name','Board')
    }

    It 'never asks by default: nobody at the keyboard, no task named' {
        $choice=Resolve-QuietDevWorkflowConsole
        $choice.Name|Should -BeExactly 'Plain'
        $choice.Board|Should -BeFalse
    }

    It 'takes Auto when no console is named: the host for a person at the keyboard' {
        $choice=Resolve-QuietDevWorkflowConsole -Interactive $true
        $choice.Name|Should -BeExactly 'Host'
        $choice.Board|Should -BeTrue
    }

    It 'refuses a console it does not know' {
        {Resolve-QuietDevWorkflowConsole -Console Curses}|Should -Throw
    }
}
