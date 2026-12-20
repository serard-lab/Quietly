#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'GitHubRelease'
    $script:tag='Quietly.Box/v1.2.3-preview1'
    $script:revision='c'*40
    $script:api='https://api.github.com/repos/FrenchExDev2/Quietly'
    $script:notFound={[Microsoft.PowerShell.Commands.HttpResponseException]::new('Not Found',[Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::NotFound))}
}

Describe 'Publish-QuietGitHubRelease' {
    BeforeEach {
        $directory=[IO.Path]::Combine($TestDrive,'assets-'+[guid]::NewGuid().ToString('N'))
        $package=New-QuietTestFile ([IO.Path]::Combine($directory,'Box.1.2.3-preview1.nupkg')) 'package bytes'
        $receipt=New-QuietTestFile ([IO.Path]::Combine($directory,'package-set.json')) '{}'
        $script:digests=@{}
        foreach($file in $package,$receipt){$script:digests[[IO.Path]::GetFileName($file)]='sha256:'+(Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()}
        $script:requests=[Collections.Generic.List[object]]::new()
        $script:tagObject=[pscustomobject]@{object=[pscustomobject]@{type='tag';sha=('d'*40)}}
        $script:commitObject=[pscustomobject]@{object=[pscustomobject]@{type='commit';sha=$script:revision}}
        $script:existing=$null
        $script:draft=[pscustomobject]@{id=[long]42;draft=$true;tag_name=$script:tag}
        $script:assetOverride=@{}
        $script:published=[pscustomobject]@{draft=$false;tag_name=$script:tag;prerelease=$true;html_url='https://github.com/FrenchExDev2/Quietly/releases/tag/x'}
        Mock Send-QuietGitHubReleaseRequest -ModuleName GitHubRelease {
            $script:requests.Add([pscustomobject]@{Method=$Method;Uri=$Uri;Body=$Body;InFile=$InFile})
            if($Method -ceq 'GET' -and $Uri -like '*/git/ref/tags/*'){return $script:tagObject}
            if($Method -ceq 'GET' -and $Uri -like '*/git/tags/*'){return $script:commitObject}
            if($Method -ceq 'GET' -and $Uri -like '*/releases/tags/*'){if($script:existing){return $script:existing};throw (& $script:notFound)}
            if($Method -ceq 'POST' -and $Uri -ceq "$($script:api)/releases"){return $script:draft}
            if($Method -ceq 'POST' -and $Uri -like 'https://uploads.github.com/*'){
                $name=[IO.Path]::GetFileName($InFile)
                $asset=[pscustomobject]@{name=$name;state='uploaded';size=([IO.FileInfo]::new($InFile)).Length;digest=$script:digests[$name]}
                foreach($key in $script:assetOverride.Keys){$asset.$key=$script:assetOverride[$key]}
                return $asset
            }
            if($Method -ceq 'PATCH'){return $script:published}
            throw "unexpected request $Method $Uri"
        }
    }

    It 'uploads verified assets to a draft before publishing it' {
        $result=Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package,$receipt) -Version '1.2.3-preview1' -Confirm:$false
        $result.State|Should -BeExactly 'Published'
        $result.Assets|Should -Be @('Box.1.2.3-preview1.nupkg','package-set.json')
        $escaped=[Uri]::EscapeDataString($script:tag)
        @($script:requests|ForEach-Object {$_.Method+' '+$_.Uri})|Should -Be @(
            "GET $($script:api)/git/ref/tags/$escaped"
            "GET $($script:api)/git/tags/$('d'*40)"
            "GET $($script:api)/releases/tags/$escaped"
            "POST $($script:api)/releases"
            'POST https://uploads.github.com/repos/FrenchExDev2/Quietly/releases/42/assets?name=Box.1.2.3-preview1.nupkg'
            'POST https://uploads.github.com/repos/FrenchExDev2/Quietly/releases/42/assets?name=package-set.json'
            "PATCH $($script:api)/releases/42")
        $create=$script:requests[3].Body
        $create.draft|Should -BeTrue
        $create.prerelease|Should -BeTrue
        $create.target_commitish|Should -BeExactly $script:revision
        $create.make_latest|Should -BeExactly 'false'
        $script:requests[6].Body.draft|Should -BeFalse
        $script:requests[6].Body.make_latest|Should -BeExactly 'false'
    }

    It 'accepts the smallest positive draft id' {
        $script:draft.id=[long]1
        $null=Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false
        @($script:requests|ForEach-Object {$_.Uri})|Should -Contain 'https://uploads.github.com/repos/FrenchExDev2/Quietly/releases/1/assets?name=Box.1.2.3-preview1.nupkg'
        $script:requests[-1].Uri|Should -BeExactly "$($script:api)/releases/1"
    }

    It 'publishes a stable version as a full release' {
        $tag='Quietly.Box/v2.0.0'
        $script:draft.tag_name=$tag;$script:published.tag_name=$tag;$script:published.prerelease=$false
        $script:tagObject=$script:commitObject
        $null=Publish-QuietGitHubRelease -Tag $tag -Revision $script:revision -Assets @($package) -Version '2.0.0' -Confirm:$false
        $script:requests[2].Body.prerelease|Should -BeFalse
        @($script:requests|Where-Object Uri -like '*/git/tags/*')|Should -HaveCount 0
    }

    It 'rejects <Label> before any request' -ForEach @(
        @{Label='a tag of another version';Tag='Quietly.Box/v1.2.4';Version='1.2.3';Error='GitHubReleaseTagVersionMismatch'}
        @{Label='a tag outside the module namespace';Tag='v1.2.3';Version='1.2.3';Error='GitHubReleaseTagVersionMismatch'}
        @{Label='an invalid semantic version';Tag='Quietly.Box/vone';Version='one';Error='*'}
        @{Label='a namespace in another case';Tag='quietly.Box/v1.2.3';Version='1.2.3';Error='GitHubReleaseTagVersionMismatch'}
        @{Label='a tag version in another case';Tag='Quietly.Box/v1.2.3-PREVIEW1';Version='1.2.3-preview1';Error='GitHubReleaseTagVersionMismatch'}
    ) {
        {Publish-QuietGitHubRelease -Tag $Tag -Revision $script:revision -Assets @($package) -Version $Version -Confirm:$false}|Should -Throw -ExpectedMessage $Error
        $script:requests.Count|Should -Be 0
    }

    It 'rejects <Label> before any request' -ForEach @(
        @{Label='a directory asset';Assets={@($directory)}}
        @{Label='two assets with one name';Assets={$other=New-QuietTestFile ([IO.Path]::Combine($directory,'x','PACKAGE-SET.json')) '{}';@($receipt,$other)}}
        @{Label='more than ten assets';Assets={@(1..11|ForEach-Object {New-QuietTestFile ([IO.Path]::Combine($directory,"a$_.txt")) 'x'})}}
    ) {
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets (& $Assets) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseAssetsInvalid'
        $script:requests.Count|Should -Be 0
    }

    It 'accepts exactly ten assets' {
        $assets=@(1..10|ForEach-Object {New-QuietTestFile ([IO.Path]::Combine($directory,"a$_.txt")) 'x'})
        Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets $assets -Version '1.2.3-preview1' -WhatIf|Should -BeNullOrEmpty
        $script:requests.Count|Should -Be 0
    }

    It 'refuses an asset of 2 GiB and accepts one byte less' {
        Mock Get-Item -ModuleName GitHubRelease -ParameterFilter {$LiteralPath -ceq 'huge.nupkg'} {
            [pscustomobject]@{PSIsContainer=$false;Attributes=[IO.FileAttributes]::Normal;Length=$script:hugeLength;Name='huge.nupkg';FullName='huge.nupkg'}
        }
        Mock Get-FileHash -ModuleName GitHubRelease -ParameterFilter {$LiteralPath -ceq 'huge.nupkg'} {[pscustomobject]@{Hash='AB'}}
        $script:hugeLength=[long]2GB
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @('huge.nupkg') -Version '1.2.3-preview1' -WhatIf}|Should -Throw -ExpectedMessage 'GitHubReleaseAssetsInvalid'
        $script:hugeLength=[long]2GB-1
        Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @('huge.nupkg') -Version '1.2.3-preview1' -WhatIf|Should -BeNullOrEmpty
        $script:requests.Count|Should -Be 0
    }

    It 'rejects a missing asset and a short revision' {
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @([IO.Path]::Combine($directory,'missing')) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision 'abc' -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw
        $script:requests.Count|Should -Be 0
    }

    It 'requires the remote tag to peel to the qualified revision' {
        $script:commitObject.object.sha='e'*40
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseRevisionMismatch'
        $script:commitObject.object.sha=$script:revision;$script:commitObject.object.type='tree'
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseRevisionMismatch'
        @($script:requests|Where-Object Method -ceq 'POST')|Should -HaveCount 0
    }

    It 'rejects a malformed annotated tag object: <Sha>' -ForEach @(@{Sha='not-a-sha'},@{Sha=('D'*40)}) {
        $script:tagObject.object.sha=$Sha
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseTagInvalid'
    }

    It 'compares the peeled object type and revision case-sensitively: <Field>' -ForEach @(@{Field='type';Value='Commit'},@{Field='sha';Value=('C'*40)}) {
        $script:commitObject.object.$Field=$Value
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseRevisionMismatch'
        @($script:requests|Where-Object Method -ceq 'POST')|Should -HaveCount 0
    }

    It 'stops following nested tags after four levels' {
        $script:commitObject=$script:tagObject
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseRevisionMismatch'
        @($script:requests|Where-Object Uri -like '*/git/tags/*')|Should -HaveCount 4
    }

    It 'never replaces an existing release' {
        $script:existing=[pscustomobject]@{id=1}
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseAlreadyExists'
        @($script:requests|Where-Object Method -ceq 'POST')|Should -HaveCount 0
    }

    It 'propagates a release lookup failure other than 404' {
        Mock Send-QuietGitHubReleaseRequest -ModuleName GitHubRelease -ParameterFilter {$Uri -like '*/releases/tags/*'} {
            throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Forbidden',[Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::Forbidden))
        }
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'Forbidden'
    }

    It 'rejects an invalid draft: <Label>' -ForEach @(
        @{Label='a textual id';Field='id';Value='42'}
        @{Label='a zero id';Field='id';Value=0}
        @{Label='a published release';Field='draft';Value=$false}
        @{Label='another tag';Field='tag_name';Value='Quietly.Box/v9.9.9'}
        @{Label='the tag in another case';Field='tag_name';Value='QUIETLY.BOX/V1.2.3-PREVIEW1'}
    ) {
        $script:draft.$Field=$Value
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseDraftInvalid'
        @($script:requests|Where-Object Uri -like 'https://uploads.github.com/*')|Should -HaveCount 0
    }

    It 'keeps the draft unpublished when an uploaded asset differs: <Field>' -ForEach @(
        @{Field='name';Value='other.nupkg'}
        @{Field='state';Value='starter'}
        @{Field='size';Value=1}
        @{Field='digest';Value=('sha256:'+('0'*64))}
    ) {
        $script:assetOverride=@{$Field=$Value}
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseAssetMismatch'
        @($script:requests|Where-Object Method -ceq 'PATCH')|Should -HaveCount 0
    }

    It 'compares uploaded asset names, states and digests case-sensitively: <Field>' -ForEach @(@{Field='name'},@{Field='state'},@{Field='digest'}) {
        $name=[IO.Path]::GetFileName($package)
        $script:assetOverride=@{$Field=$(switch($Field){'name'{$name.ToUpperInvariant()}'state'{'Uploaded'}default{$script:digests[$name].ToUpperInvariant()}})}
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleaseAssetMismatch'
        @($script:requests|Where-Object Method -ceq 'PATCH')|Should -HaveCount 0
    }

    It 'verifies the published release: <Label>' -ForEach @(
        @{Label='still a draft';Field='draft';Value=$true}
        @{Label='another tag';Field='tag_name';Value='Quietly.Box/v9.9.9'}
        @{Label='the tag in another case';Field='tag_name';Value='QUIETLY.BOX/V1.2.3-PREVIEW1'}
        @{Label='a stable release for a preview';Field='prerelease';Value=$false}
    ) {
        $script:published.$Field=$Value
        {Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -Confirm:$false}|Should -Throw -ExpectedMessage 'GitHubReleasePublicationMismatch'
    }

    It 'sends nothing under WhatIf and names the tag and the operation' {
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$output=Publish-QuietGitHubRelease -Tag $script:tag -Revision $script:revision -Assets @($package) -Version '1.2.3-preview1' -WhatIf}finally{$null=Stop-Transcript}
        $output|Should -BeNullOrEmpty
        $script:requests.Count|Should -Be 0
        [IO.File]::ReadAllText($transcript)|Should -Match ([regex]::Escape('"Create GitHub release with verified Gallery assets" on target "'+$script:tag+'"'))
    }
}

Describe 'GitHub release requests' {
    BeforeEach {
        $saved=$env:GH_TOKEN
        $env:GH_TOKEN='placeholder-not-a-token'
        Mock Invoke-RestMethod -ModuleName GitHubRelease {[pscustomobject]@{ok=$true}}
    }
    AfterEach {
        $env:GH_TOKEN=$saved
    }

    It 'sends JSON bodies with authentication and no retry' {
        $null=& $script:module {Send-QuietGitHubReleaseRequest -Method POST -Uri 'https://api.github.com/x' -Body @{name='é'}}
        Should -Invoke Invoke-RestMethod -ModuleName GitHubRelease -Exactly 1 -ParameterFilter {
            $Headers.Authorization -ceq 'Bearer placeholder-not-a-token' -and $Headers.'X-GitHub-Api-Version' -ceq '2022-11-28' -and $Headers.Accept -ceq 'application/vnd.github+json' -and $MaximumRetryCount -eq 0 -and $TimeoutSec -eq 300 -and
                $ContentType -ceq 'application/json; charset=utf-8' -and [Text.Encoding]::UTF8.GetString($Body) -ceq '{"name":"é"}' -and !$InFile
        }
    }

    It 'serializes a JSON body eight levels deep' {
        $body='leaf';foreach($level in 10..1){$body=[ordered]@{("l$level")=$body}}
        $null=& $script:module {param($value) $WarningPreference='SilentlyContinue';Send-QuietGitHubReleaseRequest -Method POST -Uri 'https://api.github.com/x' -Body $value} $body
        Should -Invoke Invoke-RestMethod -ModuleName GitHubRelease -Exactly 1 -ParameterFilter {
            [Text.Encoding]::UTF8.GetString($Body) -ceq '{"l1":{"l2":{"l3":{"l4":{"l5":{"l6":{"l7":{"l8":{"l9":"System.Collections.Specialized.OrderedDictionary"}}}}}}}}}'
        }
    }

    It 'streams an asset file as binary content' {
        $file=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'asset.bin')) 'x'
        $null=& $script:module {param($path) Send-QuietGitHubReleaseRequest -Method POST -Uri 'https://uploads.github.com/x' -Body @{ignored=1} -InFile $path} $file
        Should -Invoke Invoke-RestMethod -ModuleName GitHubRelease -Exactly 1 -ParameterFilter {$InFile -ceq $file -and $ContentType -ceq 'application/octet-stream' -and $null -eq $Body}
    }

    It 'sends a GET without body' {
        $null=& $script:module {Send-QuietGitHubReleaseRequest -Method GET -Uri 'https://api.github.com/x'}
        Should -Invoke Invoke-RestMethod -ModuleName GitHubRelease -Exactly 1 -ParameterFilter {$Method -eq 'GET' -and $null -eq $Body -and !$ContentType}
    }

    It 'requires a token without sending anything' {
        $env:GH_TOKEN=' '
        {& $script:module {Send-QuietGitHubReleaseRequest -Method GET -Uri 'https://api.github.com/x'}}|Should -Throw -ExpectedMessage 'GitHubReleaseTokenRequired'
        Should -Invoke Invoke-RestMethod -ModuleName GitHubRelease -Exactly 0
    }
}

Describe 'Assert-QuietGitHubReleaseContext' {
    BeforeEach {
        $script:context=@{GITHUB_REPOSITORY='FrenchExDev2/Quietly';GITHUB_EVENT_NAME='push';GITHUB_REF='refs/tags/'+$script:tag;GITHUB_SHA=$script:revision}
    }

    It 'accepts the tag push of the canonical repository at the qualified revision' {
        {Assert-QuietGitHubReleaseContext -TriggerTag $script:tag -Revision $script:revision -Environment $script:context}|Should -Not -Throw
    }

    It 'refuses a run whose <Name> differs' -ForEach @(
        @{Name='GITHUB_REPOSITORY';Value='fork/Quietly'}
        @{Name='GITHUB_EVENT_NAME';Value='workflow_dispatch'}
        @{Name='GITHUB_REF';Value='refs/heads/develop'}
        @{Name='GITHUB_SHA';Value=('d'*40)}
    ) {
        $script:context[$Name]=$Value
        {Assert-QuietGitHubReleaseContext -TriggerTag $script:tag -Revision $script:revision -Environment $script:context}|Should -Throw -ExpectedMessage 'GitHubReleaseWorkflowContextRequired'
    }

    It 'compares <Name> case-sensitively' -ForEach @(@{Name='GITHUB_REPOSITORY'},@{Name='GITHUB_EVENT_NAME'},@{Name='GITHUB_REF'},@{Name='GITHUB_SHA'}) {
        $script:context[$Name]=$script:context[$Name].ToUpperInvariant()
        {Assert-QuietGitHubReleaseContext -TriggerTag $script:tag -Revision $script:revision -Environment $script:context}|Should -Throw -ExpectedMessage 'GitHubReleaseWorkflowContextRequired'
    }

    It 'reads the process environment by default' {
        $saved=$env:GITHUB_REPOSITORY
        try{
            $env:GITHUB_REPOSITORY='fork/Quietly'
            {Assert-QuietGitHubReleaseContext -TriggerTag $script:tag -Revision $script:revision}|Should -Throw -ExpectedMessage 'GitHubReleaseWorkflowContextRequired'
        }finally{$env:GITHUB_REPOSITORY=$saved}
    }
}

Describe 'Assert-QuietGalleryPublicationReceipt' {
    BeforeAll {
        $script:receiptHash='D'*64
        $script:writeReceipt={param([hashtable]$Change=@{},[string]$Name='publication.json')
            $receipt=[ordered]@{SchemaVersion=1;Repository='PSGallery';State='Published';Version='1.2.3-preview1';Modules=@([ordered]@{Module='Quietly.Box';State='Published';SHA256=$script:receiptHash})}
            foreach($key in $Change.Keys){if($key -clike 'Module.*'){$receipt.Modules[0][$key.Substring(7)]=$Change[$key]}else{$receipt[$key]=$Change[$key]}}
            New-QuietTestFile ([IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'),$Name)) ($receipt|ConvertTo-Json -Depth 4)
        }
        $script:assertReceipt={param([string]$Path)Assert-QuietGalleryPublicationReceipt -Path $Path -Module 'Quietly.Box' -Version '1.2.3-preview1' -SHA256 $script:receiptHash}
    }

    It 'accepts the receipt of the published package' {
        {& $script:assertReceipt (& $script:writeReceipt)}|Should -Not -Throw
    }

    It 'refuses a receipt whose <Label>' -ForEach @(
        @{Label='schema is unknown';Change=@{SchemaVersion=2}}
        @{Label='repository is another feed';Change=@{Repository='Internal'}}
        @{Label='batch failed';Change=@{State='Failed'}}
        @{Label='version differs';Change=@{Version='1.2.3'}}
        @{Label='module differs';Change=@{'Module.Module'='Quietly.Other'}}
        @{Label='module failed';Change=@{'Module.State'='Failed'}}
        @{Label='package hash differs';Change=@{'Module.SHA256'=('E'*64)}}
        @{Label='hash differs only in case';Change=@{'Module.SHA256'=('d'*64)}}
        @{Label='repository differs only in case';Change=@{Repository='psgallery'}}
        @{Label='batch state differs only in case';Change=@{State='published'}}
        @{Label='version differs only in case';Change=@{Version='1.2.3-PREVIEW1'}}
        @{Label='module differs only in case';Change=@{'Module.Module'='quietly.box'}}
        @{Label='module state differs only in case';Change=@{'Module.State'='published'}}
        @{Label='lists two modules';Change=@{Modules=@(@{Module='Quietly.Box';State='Published';SHA256=('D'*64)},@{Module='Quietly.Box';State='Published';SHA256=('D'*64)})}}
        @{Label='lists no module';Change=@{Modules=@()}}
    ) {
        {& $script:assertReceipt (& $script:writeReceipt $Change)}|Should -Throw -ExpectedMessage 'GitHubReleasePublicationReceiptInvalid'
    }

    It 'refuses a receipt of 32 KiB and one byte before reading it' {
        $path=& $script:writeReceipt
        [IO.File]::AppendAllText($path,(' '*(32769-(Get-Item -LiteralPath $path).Length)))
        {& $script:assertReceipt $path}|Should -Throw -ExpectedMessage 'GitHubReleasePublicationReceiptInvalid'
    }

    It 'accepts a receipt of exactly 32 KiB' {
        $path=& $script:writeReceipt
        [IO.File]::AppendAllText($path,(' '*(32768-(Get-Item -LiteralPath $path).Length)))
        {& $script:assertReceipt $path}|Should -Not -Throw
    }

    It 'refuses a receipt that is a link' {
        $target=& $script:writeReceipt
        $link=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N')+'.json')
        try{$null=[IO.File]::CreateSymbolicLink($link,$target)}catch{Set-ItResult -Skipped -Because ('this account cannot create symbolic links: '+$_.Exception.Message);return}
        {& $script:assertReceipt $link}|Should -Throw -ExpectedMessage 'GitHubReleasePublicationReceiptInvalid'
    }
}
