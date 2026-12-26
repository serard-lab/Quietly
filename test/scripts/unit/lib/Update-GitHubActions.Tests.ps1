#requires -Version 7.7
Set-StrictMode -Version Latest
# Drives the orchestrator in-process against fixture checkouts, offline: releases come from a catalog.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:library = Import-QuietTestLibrary -Name Update-GitHubActions
    $old='0057852bfaa89a56745cba8c7296529d2fc39830'
    $new='55cc8345863c7cc4c66a329aec7e433d2d1c52a9'
    $checkout='3d3c42e5aac5ba805825da76410c181273ba90b1'
    $catalogText=(@{
        'actions/cache'=@{Tag='v6.1.0';Sha=$new}
        'actions/checkout'=@{Tag='v7.0.1';Sha=$checkout}
    }|ConvertTo-Json -Depth 4)
    $hashOf={param([string]$Path)[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([IO.File]::ReadAllBytes($Path)))}
    # Checkout with one workflow (cache/restore commit pin, checkout version tag), its document and a catalog.
    $newCheckout={param([string]$Workflow,[switch]$NoDocument)
        $root=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $text=if($PSBoundParameters.ContainsKey('Workflow')){$Workflow}else{"jobs:`n  b:`n    steps:`n      - uses: actions/cache/restore@$old # v4.3.0`n      - uses: actions/checkout@v4`n"}
        $path=New-QuietTestFile ([IO.Path]::Combine($root,'.github','workflows','ci.yml')) $text
        $document=$null
        if(!$NoDocument){$document=New-QuietTestFile ([IO.Path]::Combine($root,'docs','ci','github','script-ci.md')) ("# ci`n`n<!-- workflow-source-sha256: "+(& $hashOf $path)+" -->`n")}
        [pscustomobject]@{Root=$root;Workflow=$path;Document=$document;Catalog=(New-QuietTestFile ([IO.Path]::Combine($root,'catalog.json')) $catalogText)}
    }
    $invoke={param($Fixture,[hashtable]$Extra=@{})
        Invoke-QuietScriptUpdateGitHubActions -WorkspaceRoot $Fixture.Root -ReleaseCatalogPath $Fixture.Catalog @Extra
    }
}

Describe 'GitHub action source bytes and paths' {
    It 'round-trips <Case> without discarding a content character' -ForEach @(
        @{Case='an empty source';Text='';Bom=$false}
        @{Case='a one-byte source';Text='x';Bom=$false}
        @{Case='a two-byte source';Text='é';Bom=$false}
        @{Case='only a UTF-8 preamble';Text='';Bom=$true}
        @{Case='a UTF-8 preamble before U+FEFF';Text=([string][char]0xFEFF+'abc');Bom=$true}
        @{Case='a similar three-byte character';Text=([string][char]0xFEFE+'abc');Bom=$false}
        @{Case='U+FEFF in the middle';Text=('a'+[char]0xFEFF+'b');Bom=$false}
    ) {
        $path=[IO.Path]::Combine($TestDrive,'fixture.yml')
        [IO.File]::WriteAllText($path,$Text,[Text.UTF8Encoding]::new($Bom))
        $source=& $script:library {param($Path) Read-QuietGitHubActionSource -FullPath $Path} $path
        $source.Bom|Should -Be $Bom
        $source.Text|Should -BeExactly $Text
        $source.Text.Length|Should -Be $Text.Length
        $source.Sha256|Should -BeExactly (& $hashOf $path)
        $encoded=[byte[]]@(& $script:library {param($Data) ConvertTo-QuietGitHubActionBytes -Text $Data.Text -Bom $Data.Bom} $source)
        [Convert]::ToHexString($encoded)|Should -BeExactly ([Convert]::ToHexString([IO.File]::ReadAllBytes($path)))
    }

    It 'rejects unpaired surrogates instead of emitting a replacement character' {
        {& $script:library {ConvertTo-QuietGitHubActionBytes -Text ([string][char]0xD800) -Bom $false}}|Should -Throw
    }

    It 'checks the exact stored hash before replacement' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'hash.yml')) 'jobs: {}'
        $source=[pscustomobject]@{FullPath=$path;Sha256=(& $hashOf $path).ToLowerInvariant()}
        {& $script:library {param($Data) Assert-QuietGitHubActionSourceCurrent $Data} $source}|Should -Throw -ExpectedMessage 'GitHubActionSourceChanged: *'
    }

    It 'uses a unique temporary sibling with a compact GUID' {
        $path=[IO.Path]::Combine($TestDrive,'workflow.yml')
        $paths=@(1..2|ForEach-Object {& $script:library {param($Path) New-QuietGitHubActionTemporaryPath $Path} $path})
        $paths[0]|Should -MatchExactly ('^'+[regex]::Escape($path)+'\.[a-f0-9]{32}\.tmp$')
        $paths[0]|Should -Not -BeExactly $paths[1]
    }

    It 'retains a full uppercase ref and returns a boolean for exclusions' {
        (& $script:library { Format-QuietGitHubActionRef ('A'*40) })|Should -BeExactly ('A'*40)
        $selected=& $script:library { Test-QuietGitHubActionSelected 'owner/name' -Exclude @('owner/*') }
        $selected|Should -BeOfType [bool]
        $selected|Should -BeFalse
    }
}

Describe 'Invoke-QuietScriptUpdateGitHubActions' {
    BeforeEach {Mock Write-Host {} -ModuleName Update-GitHubActions}

    It 'stops on a non-terminating failure while listing the checkout' {
        $fixture=& $newCheckout
        {Use-QuietTestNonTerminatingError -Module $script:library -Command Get-QuietGitHubActionFiles -Action {& $invoke $fixture}}|Should -Throw -ExpectedMessage '*QuietTestNonTerminatingError*'
    }

    It 'resolves a repeated action once from the supplied catalog and keeps case-distinct rows' {
        $fixture=& $newCheckout -Workflow "  - uses: actions/checkout@main # Keep`n  - uses: actions/checkout@main # keep`n  - uses: actions/checkout@main # Keep`n"
        Mock Resolve-QuietGitHubActionReleases -ModuleName Update-GitHubActions { $Catalog }
        $result=& $invoke $fixture
        Should -Invoke Resolve-QuietGitHubActionReleases -ModuleName Update-GitHubActions -Times 1 -Exactly -ParameterFilter {$null -ne $Catalog -and $Actions.Count -eq 1 -and $Actions[0] -ceq 'actions/checkout'}
        $result.Skipped|Should -Be 3
        $result.Rows.Count|Should -Be 2
        @($result.Rows|ForEach-Object {$_.Count}|Sort-Object)|Should -Be @(1,2)
        foreach($row in $result.Rows){
            $row.To|Should -BeExactly ''
            # A row describes its group by the first decision only, whatever the group's size.
            $row.Action|Should -BeExactly 'actions/checkout'
            @($row.Status).Count|Should -Be 1
        }
        Should -Invoke Write-Host -ModuleName Update-GitHubActions -ParameterFilter {"$Object" -like 'Nothing written*'} -Times 0 -Exactly
    }

    It 'selects the exact Remote kind only' {
        $fixture=& $newCheckout
        Mock ConvertFrom-QuietGitHubActionUses -ModuleName Update-GitHubActions { [pscustomobject]@{Kind='remote';Action='actions/checkout'} }
        (& $invoke $fixture).References|Should -Be 0
    }

    It 'plans only exact Update decisions for the exact path in <Case>' -ForEach @(
        @{Case='a lowercase decision';Status='update';File='.github/workflows/ci.yml'}
        @{Case='a different file name';Status='Update';File='.github/workflows/CI.yml'}
    ) {
        $fixture=& $newCheckout -Workflow '  - uses: actions/checkout@v4'
        $script:decisionStatus=$Status
        $script:decisionFile=$File
        Mock Get-QuietGitHubActionUpdate -ModuleName Update-GitHubActions {
            $Reference.Path=$script:decisionFile
            [pscustomobject]@{Reference=$Reference;Status=$script:decisionStatus;Ref='v7';Comment='';Reason='test';NewLine='  - uses: actions/checkout@v7'}
        }
        $result=& $invoke $fixture
        $result.PlannedFiles.Count|Should -Be 0
        if($Status -ceq 'update'){$result.Rows[0].To|Should -BeExactly ''}
    }

    It 'reports the plan without writing when -Apply is absent' {
        $fixture=& $newCheckout
        $before=& $hashOf $fixture.Workflow
        $result=& $invoke $fixture
        $result.Check|Should -BeExactly 'GitHubActions'
        $result.Files|Should -Be 1
        $result.References|Should -Be 2
        $result.Updates|Should -Be 2
        $result.PlannedFiles|Should -BeExactly @('.github/workflows/ci.yml')
        $result.WrittenFiles.Count|Should -Be 0
        $result.Applied|Should -BeFalse
        & $hashOf $fixture.Workflow|Should -BeExactly $before
        Should -Invoke Write-Host -ModuleName Update-GitHubActions -ParameterFilter {"$Object" -like 'Nothing written: run with -Apply*'} -Times 1 -Exactly
        Should -Invoke Write-Host -ModuleName Update-GitHubActions -Times 1 -Exactly -ParameterFilter {"$Object" -like '*actions/cache/restore*actions/checkout*'}
    }

    It 'resolves releases without a catalog when none is given' {
        $fixture=& $newCheckout
        $script:knownReleases=& ($script:library) {param($p) Read-QuietGitHubActionReleaseCatalog -Path $p} $fixture.Catalog
        Mock Resolve-QuietGitHubActionReleases -ModuleName Update-GitHubActions {$script:knownReleases}
        (Invoke-QuietScriptUpdateGitHubActions -WorkspaceRoot $fixture.Root).Updates|Should -Be 2
        Should -Invoke Resolve-QuietGitHubActionReleases -ModuleName Update-GitHubActions -Times 1 -Exactly -ParameterFilter {$null -eq $Catalog -and ($Actions -join ',') -ceq 'actions/cache,actions/checkout'}
    }

    It 'removes its temporary file when the replacement fails' {
        $target=[IO.Path]::Combine($TestDrive,'replace-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($target)
        Mock Assert-QuietGitHubActionSourceCurrent -ModuleName Update-GitHubActions {}
        {& ($script:library) {param($p) Write-QuietGitHubActionSource -Source ([pscustomobject]@{FullPath=$p;Sha256='x'}) -Bytes ([byte[]](1,2))} $target}|Should -Throw
        @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($target),([IO.Path]::GetFileName($target)+'.*.tmp'))).Count|Should -Be 0
    }

    It 'reports one row per distinct reference, with the sub path and short commit ids' {
        $rows=(& $invoke (& $newCheckout)).Rows
        $rows.Count|Should -Be 2
        $rows[0].Action|Should -BeExactly 'actions/cache/restore'
        $rows[0].From|Should -BeExactly '0057852bfaa8 (v4.3.0)'
        $rows[0].To|Should -BeExactly '55cc8345863c (v6.1.0)'
        $rows[1].Action|Should -BeExactly 'actions/checkout'
        $rows[1].From|Should -BeExactly 'v4'
        $rows[1].To|Should -BeExactly 'v7.0.1'
    }

    It 'writes nothing under -Apply -WhatIf' {
        $fixture=& $newCheckout
        $before=(& $hashOf $fixture.Workflow)+(& $hashOf $fixture.Document)
        $transcript=[IO.Path]::Combine($TestDrive,'action-preview.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$result=& $invoke $fixture @{Apply=$true;RefreshWorkflowReceipts=$true;WhatIf=$true}}finally{$null=Stop-Transcript}
        $preview=[IO.File]::ReadAllText($transcript)
        $preview|Should -BeLike '*Update 2 GitHub action reference(s) to their latest release*'
        $preview|Should -BeLike '*.github/workflows/ci.yml and docs/ci/github/script-ci.md*'
        $result.Applied|Should -BeFalse
        $result.WrittenFiles.Count|Should -Be 0
        $result.RefreshedReceipts.Count|Should -Be 0
        (& $hashOf $fixture.Workflow)+(& $hashOf $fixture.Document)|Should -BeExactly $before
    }

    It 'writes the updates and moves the receipt under -Apply -RefreshWorkflowReceipts' {
        $fixture=& $newCheckout
        $result=& $invoke $fixture @{Apply=$true;RefreshWorkflowReceipts=$true;Confirm=$false}
        $result.Applied|Should -BeTrue
        Should -Invoke Write-Host -ModuleName Update-GitHubActions -ParameterFilter {"$Object" -like 'Nothing written*'} -Times 0 -Exactly
        $result.WrittenFiles|Should -BeExactly @('.github/workflows/ci.yml')
        $result.RefreshedReceipts|Should -BeExactly @('docs/ci/github/script-ci.md')
        [IO.File]::ReadAllText($fixture.Workflow)|Should -BeExactly "jobs:`n  b:`n    steps:`n      - uses: actions/cache/restore@$new # v6.1.0`n      - uses: actions/checkout@v7.0.1`n"
        [IO.File]::ReadAllText($fixture.Document)|Should -BeExactly ("# ci`n`n<!-- workflow-source-sha256: "+(& $hashOf $fixture.Workflow)+" -->`n")
    }

    It 'leaves the receipt alone without -RefreshWorkflowReceipts' {
        $fixture=& $newCheckout
        $document=& $hashOf $fixture.Document
        $result=& $invoke $fixture @{Apply=$true;Confirm=$false}
        $result.RefreshedReceipts.Count|Should -Be 0
        & $hashOf $fixture.Document|Should -BeExactly $document
    }

    It 'writes a workflow without document and refreshes no receipt' {
        $fixture=& $newCheckout -NoDocument
        $result=& $invoke $fixture @{Apply=$true;RefreshWorkflowReceipts=$true;Confirm=$false}
        $result.WrittenFiles|Should -BeExactly @('.github/workflows/ci.yml')
        $result.RefreshedReceipts.Count|Should -Be 0
    }

    It 'keeps a UTF-8 BOM and CRLF line endings' {
        $fixture=& $newCheckout -NoDocument
        # Written as raw bytes: New-QuietTestFile normalizes line endings.
        [IO.File]::WriteAllBytes($fixture.Workflow,[byte[]](@(0xEF,0xBB,0xBF)+[Text.Encoding]::UTF8.GetBytes("jobs:`r`n  b:`r`n    steps:`r`n      - uses: actions/checkout@v4`r`n")))
        $null=& $invoke $fixture @{Apply=$true;Confirm=$false}
        $bytes=[IO.File]::ReadAllBytes($fixture.Workflow)
        $bytes[0..2]|Should -Be @(0xEF,0xBB,0xBF)
        [Text.Encoding]::UTF8.GetString($bytes,3,$bytes.Length-3)|Should -BeExactly "jobs:`r`n  b:`r`n    steps:`r`n      - uses: actions/checkout@v7.0.1`r`n"
    }

    It 'selects actions with -Include and removes them with -Exclude' -ForEach @(
        @{Include=@('actions/check*');Exclude=@();Updated=@('actions/checkout')}
        @{Include=@('*');Exclude=@('actions/checkout');Updated=@('actions/cache')}
        @{Include=@('actions/*');Exclude=@('*');Updated=@()}
        @{Include=@('octo/*');Exclude=@();Updated=@()}
    ) {
        $result=& $invoke (& $newCheckout) @{Include=$Include;Exclude=$Exclude}
        $result.References|Should -Be $Updated.Count
        (@($result.Rows|ForEach-Object {$_.Action -replace '/restore\z',''}) -join ',')|Should -BeExactly ($Updated -join ',')
    }

    It 'converges: a second run finds every reference up to date' {
        $fixture=& $newCheckout
        $null=& $invoke $fixture @{Apply=$true;Confirm=$false}
        $again=& $invoke $fixture @{Apply=$true;Confirm=$false}
        $again.Updates|Should -Be 0
        $again.UpToDate|Should -Be 2
        $again.PlannedFiles.Count|Should -Be 0
        $again.Applied|Should -BeFalse
    }

    It 'returns an empty report for a checkout without workflows' {
        $root=[IO.Path]::Combine($TestDrive,'empty')
        $catalog=New-QuietTestFile ([IO.Path]::Combine($root,'catalog.json')) '{}'
        $result=Invoke-QuietScriptUpdateGitHubActions -WorkspaceRoot $root -ReleaseCatalogPath $catalog -Apply -Confirm:$false
        $result.Files|Should -Be 0
        Should -Invoke Write-Host -ModuleName Update-GitHubActions -Times 1 -Exactly
        $result.References|Should -Be 0
        $result.Rows.Count|Should -Be 0
        $result.Applied|Should -BeFalse
    }

    It 'refuses a workflow that is not UTF-8' {
        $fixture=& $newCheckout -NoDocument
        [IO.File]::WriteAllBytes($fixture.Workflow,[byte[]]@(0x6A,0xFF,0xFE,0x0A))
        {& $invoke $fixture}|Should -Throw -ExpectedMessage 'GitHubActionFileNotUtf8: *ci.yml'
    }

    It 'refuses a stale receipt before writing anything' {
        $fixture=& $newCheckout
        $null=New-QuietTestFile $fixture.Document ("# ci`n`n<!-- workflow-source-sha256: "+('D'*64)+" -->`n")
        $before=& $hashOf $fixture.Workflow
        {& $invoke $fixture @{Apply=$true;RefreshWorkflowReceipts=$true;Confirm=$false}}|Should -Throw -ExpectedMessage 'GitHubActionReceiptNotCurrent: docs/ci/github/script-ci.md does not record the current .github/workflows/ci.yml; review it first'
        & $hashOf $fixture.Workflow|Should -BeExactly $before
    }

    It 'leaves a file edited after it was read untouched and leaves no temporary file' {
        $fixture=& $newCheckout -NoDocument
        $concurrent="jobs: {}`n"
        Mock Get-QuietGitHubActionRewrittenText -ModuleName Update-GitHubActions {
            [IO.File]::WriteAllText($fixture.Workflow,$concurrent)
            'rewritten'
        }
        {& $invoke $fixture @{Apply=$true;Confirm=$false}}|Should -Throw -ExpectedMessage 'GitHubActionSourceChanged: *ci.yml changed since it was read'
        [IO.File]::ReadAllText($fixture.Workflow)|Should -BeExactly $concurrent
        @(Get-ChildItem -LiteralPath $fixture.Root -Recurse -Filter '*.tmp').Count|Should -Be 0
    }

    It 'checks a concurrently edited receipt before writing its workflow' {
        $fixture=& $newCheckout
        $before=& $hashOf $fixture.Workflow
        $module=$script:library
        Mock Get-QuietGitHubActionReceiptText -ModuleName $module.Name {
            [IO.File]::AppendAllText($fixture.Document,"edited`n",[Text.UTF8Encoding]::new($false))
            $Text.Replace($PreviousSha256,$NewSha256)
        }
        {& $invoke $fixture @{Apply=$true;RefreshWorkflowReceipts=$true;Confirm=$false}}|Should -Throw -ExpectedMessage 'GitHubActionSourceChanged: *script-ci.md changed since it was read'
        & $hashOf $fixture.Workflow|Should -BeExactly $before
        [IO.File]::ReadAllText($fixture.Document,[Text.Encoding]::UTF8)|Should -BeLike '*edited*'
    }
}
