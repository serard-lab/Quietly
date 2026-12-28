#requires -Version 7.7
Set-StrictMode -Version Latest
# Runs the real entry point in a child pwsh: it emits qualified_sha only for an All receipt of this revision, run and
# attempt, and leaves the GitHub output file untouched otherwise.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Assert-QualificationReceipt.ps1')
    $revision='a'*40
    $receipt=[ordered]@{Ready=$true;Revision=$revision;Suite='All';Windows='success';Linux='success';Performance='success';PerformanceRequired=$true;Mutation='skipped';MutationRequired=$false;TtyQualification='Excluded';RunId='42';RunAttempt='2';ReusedResults=@()}
    $validate={param([string]$Text,[string[]]$Extra=@())
        $directory=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $path=New-QuietTestFile ([IO.Path]::Combine($directory,'receipt.json')) $Text
        $output=New-QuietTestFile ([IO.Path]::Combine($directory,'outputs.txt')) "previous=1`n"
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-ReceiptPath',$path,'-Revision',$revision,'-RunId','42','-RunAttempt','2','-OutputPath',$output)+$Extra)
        $result|Add-Member -NotePropertyName Written -NotePropertyValue ([IO.File]::ReadAllText($output)) -PassThru
    }
    $change={param([string]$Field,$Value)
        $copy=[ordered]@{};foreach($key in $receipt.Keys){$copy[$key]=$receipt[$key]}
        if($null -eq $Value){$copy.Remove($Field)}else{$copy[$Field]=$Value}
        $copy|ConvertTo-Json
    }
}

Describe 'Assert-QualificationReceipt' {
    It 'appends the qualified revision for the receipt of this run' {
        $result=& $validate ($receipt|ConvertTo-Json)
        $result.ExitCode|Should -Be 0 -Because $result.Error
        $result.Written|Should -BeExactly "previous=1`nqualified_sha=$revision`n"
    }

    It 'refuses a receipt whose <Field> is <Shown> and writes nothing' -ForEach @(
        @{Field='Ready';Value=$false;Shown='false'}
        @{Field='Ready';Value='true';Shown='a string'}
        @{Field='Revision';Value=('b'*40);Shown='another revision'}
        @{Field='Suite';Value='Core';Shown='a single suite'}
        @{Field='Windows';Value='failure';Shown='failure'}
        @{Field='Linux';Value='skipped';Shown='skipped'}
        @{Field='Performance';Value='failure';Shown='failure'}
        @{Field='Performance';Value=$null;Shown='missing'}
        @{Field='PerformanceRequired';Value=$false;Shown='false'}
        @{Field='PerformanceRequired';Value=$null;Shown='missing'}
        @{Field='Mutation';Value='success';Shown='run'}
        @{Field='MutationRequired';Value=$true;Shown='true'}
        @{Field='MutationRequired';Value='false';Shown='a string'}
        @{Field='TtyQualification';Value='Included';Shown='included'}
        @{Field='RunId';Value='43';Shown='another run'}
        @{Field='RunAttempt';Value='3';Shown='another attempt'}
        @{Field='ReusedResults';Value=$null;Shown='missing'}
        @{Field='ReusedResults';Value='';Shown='a string'}
        @{Field='ReusedResults';Value=@([ordered]@{Job='windows';Subject='Git'});Shown='one reused result'}
    ) {
        $result=& $validate (& $change $Field $Value)
        $result.ExitCode|Should -Not -Be 0
        $result.Error+$result.Output|Should -Match 'QualificationReceiptRejected'
        $result.Written|Should -BeExactly "previous=1`n"
    }

    It 'refuses <Label> and writes nothing' -ForEach @(
        @{Label='a JSON null';Text='null';Code='QualificationReceiptInvalid'}
        @{Label='a JSON array';Text='[]';Code='QualificationReceiptInvalid'}
        @{Label='a duplicated field';Text='{"Ready":true,"ready":false}';Code='QualificationReceiptDuplicateField'}
        @{Label='truncated JSON';Text='{';Code='.'}
    ) {
        $result=& $validate $Text
        $result.ExitCode|Should -Not -Be 0
        $result.Error+$result.Output|Should -Match $Code
        $result.Written|Should -BeExactly "previous=1`n"
    }

    It 'refuses a receipt larger than 16 KiB' {
        $result=& $validate (($receipt|ConvertTo-Json)+(' '*16384))
        $result.ExitCode|Should -Not -Be 0
        $result.Error+$result.Output|Should -Match 'QualificationReceiptInvalid'
        $result.Written|Should -BeExactly "previous=1`n"
    }

    It 'reads nothing and writes nothing under WhatIf' {
        $output=[IO.Path]::Combine($TestDrive,'preview-outputs.txt')
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList @('-ReceiptPath',[IO.Path]::Combine($TestDrive,'absent.json'),'-Revision',$revision,'-RunId','42','-RunAttempt','2','-OutputPath',$output,'-WhatIf')
        $result.ExitCode|Should -Be 0 -Because $result.Error
        Test-Path -LiteralPath $output|Should -BeFalse
    }
}
