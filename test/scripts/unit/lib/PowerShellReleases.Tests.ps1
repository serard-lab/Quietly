#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:module=Import-QuietTestLibrary -Name 'PowerShellReleases'
    $script:sha='0123456789abcdef'*4
    $script:download='https://github.com/PowerShell/PowerShell/releases/download'
    $script:json={param($Value,[int]$Status=200) [pscustomobject]@{Status=$Status;Bytes=[Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 10));Length=$null}}
    # The source archive of the fixture release is the ASCII text 'source'; its SHA-512 was computed outside the library.
    $script:source='https://github.com/PowerShell/PowerShell/archive/refs/tags/v7.7.9.tar.gz'
    $script:sourceSha='81c090b90e512891ed8a837c5115b058aae02ad0e07af63a96064ef0b60348a715266d024fd360dbd53cb29d3b925d0e5992925a7aed681c4b4a51a918e718a9'
    $script:nativeSha='ab'*64
    $script:whatIfText={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)
    }
    $script:stableAsset={param([string]$Name) @{name=$Name;digest="sha256:$($script:sha)";browser_download_url="$($script:download)/v7.7.9/$Name"}}
    $script:stableNames=@('PowerShell-7.7.9-win-x64.zip','PowerShell-7.7.9-win-arm64.zip','powershell-7.7.9-linux-x64.tar.gz','powershell-7.7.9-linux-arm64.tar.gz','powershell-7.7.9-linux-musl-x64.tar.gz','powershell-7.7.9-linux-musl-arm64.tar.gz')
    $script:newResponses={
        $responses=@{}
        $responses['GET https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json']=& $script:json @{StableReleaseTag='v7.7.9';NextReleaseTag='v7.8.0-preview.9'}
        $responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases/latest']=& $script:json @{draft=$false;prerelease=$false;tag_name='v7.7.9';published_at='2026-10-01T00:00:00Z';html_url='https://github.com/PowerShell/PowerShell/releases/tag/v7.7.9';assets=@($script:stableNames|Select-Object -First 5|ForEach-Object {& $script:stableAsset $_})}
        $responses['GET https://raw.githubusercontent.com/PowerShell/PowerShell/v7.7.9/global.json']=& $script:json @{sdk=@{version='11.0.100'}}
        $responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50']=& $script:json @(
            @{draft=$false;prerelease=$true;tag_name='v7.8.0-preview.1'}
            @{draft=$false;prerelease=$true;tag_name='v7.8.0-preview.2'}
            @{draft=$true;prerelease=$true;tag_name='v7.8.0-preview.3'}
            @{draft=$false;prerelease=$true;tag_name='v7.7.0-rc.1'}
            @{draft=$false;prerelease=$false;tag_name='v7.7.9'}
        )
        $responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v7.8.0-preview.2']=& $script:json @{draft=$false;prerelease=$true;tag_name='v7.8.0-preview.2';assets=@(
            foreach($rid in 'win-x64','win-arm64'){@{name="PowerShell-7.8.0-preview.2-$rid.zip";digest="sha256:$($script:sha)";browser_download_url="$($script:download)/v7.8.0-preview.2/PowerShell-7.8.0-preview.2-$rid.zip"}}
        )}
        $responses['GET https://raw.githubusercontent.com/PowerShell/PowerShell/v7.8.0-preview.2/global.json']=& $script:json @{sdk=@{version='12.0.100-preview.1'}}
        $responses['GET '+$script:source]=[pscustomobject]@{Status=200;Bytes=[Text.Encoding]::ASCII.GetBytes('source');Length=6}
        $responses
    }
    # Every archive but linux-musl-arm64, which is never published, as the resolution reports it.
    $script:availability={
        $assets=@(foreach($name in $script:stableNames|Select-Object -First 5){[pscustomobject]@{Name=$name;Available=$true;Status=200;SHA256=$script:sha;Url="$($script:download)/v7.7.9/$name"}})
        [pscustomobject]@{
            Stable='7.7.9';RuntimeMajor=11;Assets=$assets
            Source=@{Url=$script:source;SHA512=$script:sourceSha}
            AutomationPackage=@{Version='7.7.9';Available=$true;Status=200}
            NextPreview=@{Version='7.8.0-preview.2';RuntimeMajor=12;Available=$true;Release=[pscustomobject]@{assets=@(
                foreach($rid in 'win-x64','win-arm64'){[pscustomobject]@{name="PowerShell-7.8.0-preview.2-$rid.zip";digest="sha256:$($script:sha)";browser_download_url="$($script:download)/v7.8.0-preview.2/PowerShell-7.8.0-preview.2-$rid.zip"}}
            )}}
        }
    }
    $script:imageLock={
        [pscustomobject]@{
            SchemaVersion=3;Unrelated='kept'
            Platforms=@(
                [pscustomobject]@{Rid='linux-x64';PowerShell='7.7.8';PowerShell_SHA256='old';Sdk='11.0.100'}
                [pscustomobject]@{Rid='linux-arm64';PowerShell='7.7.8';PowerShell_SHA256='old';Sdk='11.0.100'}
                [pscustomobject]@{Rid='linux-musl-x64';Sdk='11.0.100'}
                [pscustomobject]@{Rid='linux-musl-arm64';PowerShell='7.7.8';PowerShell_SHA256='old';PowerShellNative='700.0.1';PowerShellNative_SHA512=$script:nativeSha;Sdk='11.0.100'}
            )
        }
    }
}

Describe 'PowerShell release HTTP boundary' {
    It 'refuses <Uri> before sending anything' -ForEach @(
        @{Uri='http://api.github.com/repos'}
        @{Uri='https://example.com/powershell.zip'}
        @{Uri='https://github.com.evil/x'}
        @{Uri='file:///C:/x'}
        @{Uri='https://dl-cdn.alpinelinux.org/alpine/v3.24/community/x86_64/APKINDEX.tar.gz'}
    ) {
        {& $script:module {param($value) Invoke-QuietPowerShellReleaseHttp $value} $Uri}|Should -Throw -ExpectedMessage 'PowerShellReleaseSourceUntrusted'
    }

    It 'trusts the official host <Source>' -ForEach @(@{Source='api.github.com'},@{Source='github.com'},@{Source='raw.githubusercontent.com'},@{Source='api.nuget.org'}) {
        Mock Send-QuietPowerShellReleaseRequest -ModuleName PowerShellReleases {[string]$Uri}
        & $script:module {param($value) Invoke-QuietPowerShellReleaseHttp $value} ('https://'+$Source+'/resource')|Should -BeExactly ('https://'+$Source+'/resource')
    }

    It 'sends a trusted <Method> request through the transport' -ForEach @(@{Method='GET'},@{Method='HEAD'}) {
        Mock Send-QuietPowerShellReleaseRequest -ModuleName PowerShellReleases {[pscustomobject]@{Uri=[string]$Uri;Method=$Method}}
        $sent=& $script:module {param($value) Invoke-QuietPowerShellReleaseHttp 'https://api.nuget.org/v3/index.json' $value} $Method
        $sent.Uri|Should -BeExactly 'https://api.nuget.org/v3/index.json'
        $sent.Method|Should -BeExactly $Method
    }

    It 'defaults to GET' {
        Mock Send-QuietPowerShellReleaseRequest -ModuleName PowerShellReleases {$Method}
        & $script:module {Invoke-QuietPowerShellReleaseHttp 'https://github.com/PowerShell/PowerShell'}|Should -BeExactly 'GET'
    }
}

Describe 'Send-QuietPowerShellReleaseRequest' {
    It 'limits each request to 30 seconds and 32 MiB' {
        $client=& $script:module {New-QuietPowerShellReleaseClient}
        try{
            $client.Timeout|Should -Be ([timespan]::FromSeconds(30))
            $client.MaxResponseContentBufferSize|Should -Be 33554432
        }finally{$client.Dispose()}
    }

    It 'reads content only for the exact GET method, even if a transport supplies a body for <Verb>' -ForEach @(
        @{Verb='HEAD'},@{Verb='get'}
    ) {
        Mock New-QuietPowerShellReleaseClient -ModuleName PowerShellReleases {
            $client=[pscustomobject]@{}
            $client|Add-Member -MemberType ScriptMethod -Name SendAsync -Value {
                param($request)
                $response=[Net.Http.HttpResponseMessage]::new([Net.HttpStatusCode]::OK)
                $response.Content=[Net.Http.StringContent]::new('payload')
                [Threading.Tasks.Task]::FromResult($response)
            }
            $client|Add-Member -MemberType ScriptMethod -Name Dispose -Value {}
            $client
        }
        $response=& $script:module {param($m) Send-QuietPowerShellReleaseRequest -Uri 'https://example.invalid/' -Method $m} $Verb
        $response.Length|Should -Be 7
        $response.Bytes|Should -BeNullOrEmpty
    }

    It 'returns the status, body and length of a GET' {
        $responder=Start-QuietTestHttpResponder -StatusCode 200 -Body ([Text.Encoding]::ASCII.GetBytes('evidence'))
        try{$response=& $script:module {param($value) Send-QuietPowerShellReleaseRequest -Uri $value -Method GET} ($responder.Uri+'index')}
        finally{Stop-QuietTestHttpResponder $responder}
        $response.Status|Should -Be 200
        [Text.Encoding]::ASCII.GetString($response.Bytes)|Should -BeExactly 'evidence'
        $response.Length|Should -Be 8
        $head=$null
        $null=$responder.Received.TryDequeue([ref]$head)
        ($head -split "`n")[0]|Should -BeExactly 'GET /index HTTP/1.1'
        ($head -split "`n")|Should -Contain 'User-Agent: QuietCli-PowerShell-Release-Readiness'
    }

    It 'reports the connection failure itself when no answer arrives' {
        $responder=Start-QuietTestHttpResponder
        Stop-QuietTestHttpResponder $responder
        $failure=$null
        try{$null=& $script:module {param($value) Send-QuietPowerShellReleaseRequest -Uri $value -Method GET} ($responder.Uri+'index')}catch{$failure=$_}
        $failure|Should -Not -BeNullOrEmpty
        $failure.Exception.ToString()|Should -Match 'HttpRequestException' -Because 'the cleanup of a request that never got a response must not replace its error'
    }

    It 'reads no body for a HEAD' {
        $responder=Start-QuietTestHttpResponder -StatusCode 404
        try{$response=& $script:module {param($value) Send-QuietPowerShellReleaseRequest -Uri $value -Method HEAD} ($responder.Uri+'missing')}
        finally{Stop-QuietTestHttpResponder $responder}
        $response.Status|Should -Be 404
        @($response.Bytes).Count|Should -Be 0
    }
}

Describe 'PowerShell release resolution' {
    BeforeEach {
        $script:responses=& $script:newResponses
        $script:requested=[Collections.Generic.List[string]]::new()
        Mock Invoke-QuietPowerShellReleaseHttp -ModuleName PowerShellReleases {
            $text=if($Uri -is [uri]){$Uri.OriginalString}else{[string]$Uri}
            # A double does not receive the GET default of the real signature.
            $verb=if($Method){$Method}else{'GET'}
            $key="$verb $text"
            $script:requested.Add($key)
            if($script:responses.ContainsKey($key)){return $script:responses[$key]}
            if($verb -ceq 'HEAD'){return [pscustomobject]@{Status=200;Bytes=[byte[]]@();Length=1}}
            throw "unexpected request $key"
        }
    }

    Context 'Get-QuietPowerShellReleaseResources' {
        It 'resolves stable assets, the next published preview and the hash of the source archive' {
            $resources=Get-QuietPowerShellReleaseResources -Confirm:$false
            $resources.Stable|Should -BeExactly '7.7.9'
            $resources.RuntimeMajor|Should -Be 11
            @($resources.Assets|Where-Object Available).Count|Should -Be 5
            $missing=@($resources.Assets|Where-Object {!$_.Available})
            $missing.Name|Should -BeExactly 'powershell-7.7.9-linux-musl-arm64.tar.gz'
            $missing.Status|Should -BeExactly 'NotPublished'
            $resources.Assets[0].SHA256|Should -BeExactly $script:sha
            $resources.NextPreview.Version|Should -BeExactly '7.8.0-preview.2'
            $resources.NextPreview.RuntimeMajor|Should -Be 12
            $resources.NextPreview.Available|Should -BeTrue
            $resources.Source.Url|Should -BeExactly $script:source
            $resources.Source.SHA512|Should -BeExactly $script:sourceSha
            $resources.AutomationPackage.Available|Should -BeTrue
            $script:requested|Should -Contain 'HEAD https://api.nuget.org/v3-flatcontainer/system.management.automation/7.7.9/system.management.automation.7.7.9.nupkg'
            $resources.MetadataSource|Should -BeExactly 'https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json'
        }

        It 'ignores a newer published prerelease that is neither a preview nor a release candidate' {
            $listing=[Text.Encoding]::UTF8.GetString($script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50'].Bytes)|ConvertFrom-Json
            $script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50']=& $script:json (@($listing)+@([pscustomobject]@{draft=$false;prerelease=$true;tag_name='v7.10.0-beta.1'}))
            (Get-QuietPowerShellReleaseResources -Confirm:$false).NextPreview.Version|Should -BeExactly '7.8.0-preview.2'
        }

        It 'ignores an uppercase preview label when choosing the most recent published tag' {
            $key='GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50'
            $script:responses[$key]=& $script:json @(
                @{draft=$false;prerelease=$true;tag_name='v7.8.0-preview.2'}
                # Newer than preview.2 whatever the case of its label, so only the case-sensitive grammar rejects it.
                @{draft=$false;prerelease=$true;tag_name='v7.9.0-PREVIEW.1'}
            )
            (Get-QuietPowerShellReleaseResources -Confirm:$false).NextPreview.Version|Should -BeExactly '7.8.0-preview.2'
        }

        It 'rejects a case-only mismatch in <Field>' -ForEach @(
            @{Field='stable metadata';Error='PowerShellStableReleaseInvalid'}
            @{Field='stable tag prefix';Error='PowerShellStableReleaseInvalid'}
            @{Field='stable archive URL';Error='PowerShellReleaseAssetUrlInvalid'}
            @{Field='declared preview';Error='PowerShellNextPreviewInvalid'}
            @{Field='preview tag';Error='PowerShellNextPreviewReleaseInvalid'}
            @{Field='preview archive URL';Error='PowerShellPreviewAssetUnavailable'}
        ) {
            $meta='GET https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json'
            $latest='GET https://api.github.com/repos/PowerShell/PowerShell/releases/latest'
            $preview='GET https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v7.8.0-preview.2'
            $stable=[Text.Encoding]::UTF8.GetString($script:responses[$latest].Bytes)|ConvertFrom-Json
            $next=[Text.Encoding]::UTF8.GetString($script:responses[$preview].Bytes)|ConvertFrom-Json
            switch($Field){
                'stable metadata' {$script:responses[$meta]=& $script:json @{StableReleaseTag='V7.7.9'}}
                'stable tag prefix' {$stable.tag_name='V7.7.9';$script:responses[$meta]=& $script:json @{StableReleaseTag='V7.7.9'}}
                'stable archive URL' {$stable.assets[0].browser_download_url=$stable.assets[0].browser_download_url.ToUpperInvariant()}
                'declared preview' {
                    $script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50']=& $script:json @()
                    $script:responses[$meta]=& $script:json @{StableReleaseTag='v7.7.9';NextReleaseTag='v7.8.0-PREVIEW.2'}
                }
                'preview tag' {$next.tag_name='v7.8.0-PREVIEW.2'}
                'preview archive URL' {$next.assets[0].browser_download_url=$next.assets[0].browser_download_url.ToUpperInvariant()}
            }
            $script:responses[$latest]=& $script:json $stable
            $script:responses[$preview]=& $script:json $next
            {Get-QuietPowerShellReleaseResources -Confirm:$false}|Should -Throw -ExpectedMessage $Error
        }

        It 'rejects a declared next tag that is not a preview' {
            $script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50']=& $script:json @()
            $script:responses['GET https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json']=& $script:json @{StableReleaseTag='v7.7.9';NextReleaseTag='v7.9.0'}
            {Get-QuietPowerShellReleaseResources -Confirm:$false}|Should -Throw -ExpectedMessage 'PowerShellNextPreviewInvalid'
        }

        It 'rejects a preview whose Windows archive is <Case>' -ForEach @(
            @{Case='missing';Assets={@(@{name='PowerShell-7.8.0-preview.2-win-x64.zip';digest="sha256:$($script:sha)";browser_download_url="$($script:download)/v7.8.0-preview.2/PowerShell-7.8.0-preview.2-win-x64.zip"})}}
            @{Case='published elsewhere';Assets={@(foreach($rid in 'win-x64','win-arm64'){@{name="PowerShell-7.8.0-preview.2-$rid.zip";digest="sha256:$($script:sha)";browser_download_url="https://github.com/fork/PowerShell/releases/download/v7.8.0-preview.2/PowerShell-7.8.0-preview.2-$rid.zip"}})}}
        ) {
            $script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v7.8.0-preview.2']=& $script:json @{draft=$false;prerelease=$true;tag_name='v7.8.0-preview.2';assets=(& $Assets)}
            {Get-QuietPowerShellReleaseResources -Confirm:$false}|Should -Throw -ExpectedMessage 'PowerShellPreviewAssetUnavailable'
        }

        It 'names the operation under WhatIf' {
            $text=& $script:whatIfText {Get-QuietPowerShellReleaseResources -WhatIf}
            $text|Should -Match ([regex]::Escape('"Read release metadata, probe archive availability and hash the source archive" on target "Official PowerShell resources"'))
        }

        It 'falls back to the declared next tag and reports an unpublished preview' {
            $script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50']=& $script:json @(@{draft=$false;prerelease=$false;tag_name='v7.7.9'})
            $script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v7.8.0-preview.9']=& $script:json @{message='Not Found'} 404
            $resources=Get-QuietPowerShellReleaseResources -Confirm:$false
            $resources.NextPreview.Version|Should -BeExactly '7.8.0-preview.9'
            $resources.NextPreview.Available|Should -BeFalse
            $resources.NextPreview.RuntimeMajor|Should -BeNullOrEmpty
        }

        It 'rejects <Label>' -ForEach @(
            @{Label='unavailable metadata';Key='GET https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json';Value={& $script:json @{} 500};Error='PowerShellReleaseMetadataUnavailable'}
            @{Label='a latest release that is not the declared stable';Key='GET https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json';Value={& $script:json @{StableReleaseTag='v7.7.8';NextReleaseTag='v7.8.0-preview.9'}};Error='PowerShellStableReleaseInvalid'}
            @{Label='a prerelease latest release';Key='GET https://api.github.com/repos/PowerShell/PowerShell/releases/latest';Value={& $script:json @{draft=$false;prerelease=$true;tag_name='v7.7.9';assets=@()}};Error='PowerShellStableReleaseInvalid'}
            @{Label='an unavailable SDK identity';Key='GET https://raw.githubusercontent.com/PowerShell/PowerShell/v7.7.9/global.json';Value={& $script:json @{} 404};Error='PowerShellReleaseSdkIdentityUnavailable'}
            @{Label='an asset digest in another format';Key='GET https://api.github.com/repos/PowerShell/PowerShell/releases/latest';Value={& $script:json @{draft=$false;prerelease=$false;tag_name='v7.7.9';assets=@(@{name='PowerShell-7.7.9-win-x64.zip';digest=('sha256:'+$script:sha.ToUpperInvariant());browser_download_url="$($script:download)/v7.7.9/PowerShell-7.7.9-win-x64.zip"})}};Error='PowerShellReleaseDigestInvalid'}
            @{Label='an asset from another location';Key='GET https://api.github.com/repos/PowerShell/PowerShell/releases/latest';Value={& $script:json @{draft=$false;prerelease=$false;tag_name='v7.7.9';assets=@(@{name='PowerShell-7.7.9-win-x64.zip';digest="sha256:$($script:sha)";browser_download_url='https://github.com/fork/PowerShell/releases/download/v7.7.9/PowerShell-7.7.9-win-x64.zip'})}};Error='PowerShellReleaseAssetUrlInvalid'}
            @{Label='an unavailable release listing';Key='GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50';Value={& $script:json @() 403};Error='PowerShellPreviewListingUnavailable'}
            @{Label='an unknown preview availability';Key='GET https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v7.8.0-preview.2';Value={& $script:json @{} 500};Error='PowerShellNextPreviewAvailabilityUnknown'}
            @{Label='a preview release marked stable';Key='GET https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v7.8.0-preview.2';Value={& $script:json @{draft=$false;prerelease=$false;tag_name='v7.8.0-preview.2';assets=@()}};Error='PowerShellNextPreviewReleaseInvalid'}
            @{Label='an unavailable preview SDK identity';Key='GET https://raw.githubusercontent.com/PowerShell/PowerShell/v7.8.0-preview.2/global.json';Value={& $script:json @{} 404};Error='PowerShellPreviewSdkIdentityUnavailable'}
            @{Label='an unavailable preview archive';Key='HEAD https://github.com/PowerShell/PowerShell/releases/download/v7.8.0-preview.2/PowerShell-7.8.0-preview.2-win-arm64.zip';Value={[pscustomobject]@{Status=404;Bytes=[byte[]]@();Length=0}};Error='PowerShellPreviewAssetUnavailable'}
            @{Label='an unavailable source archive';Key='GET https://github.com/PowerShell/PowerShell/archive/refs/tags/v7.7.9.tar.gz';Value={[pscustomobject]@{Status=404;Bytes=[byte[]]@();Length=0}};Error='PowerShellReleaseSourceUnavailable'}
        ) {
            $script:responses[$Key]=& $Value
            {Get-QuietPowerShellReleaseResources -Confirm:$false}|Should -Throw -ExpectedMessage $Error
        }

        It 'rejects a declared next tag that is not newer than stable' {
            $script:responses['GET https://api.github.com/repos/PowerShell/PowerShell/releases?per_page=50']=& $script:json @()
            $script:responses['GET https://raw.githubusercontent.com/PowerShell/PowerShell/master/tools/metadata.json']=& $script:json @{StableReleaseTag='v7.7.9';NextReleaseTag='v7.7.9-rc.1'}
            {Get-QuietPowerShellReleaseResources -Confirm:$false}|Should -Throw -ExpectedMessage 'PowerShellNextPreviewInvalid'
        }

        It 'sends no request under WhatIf' {
            Get-QuietPowerShellReleaseResources -WhatIf|Should -BeNullOrEmpty
            $script:requested.Count|Should -Be 0
        }
    }
}

Describe 'New-QuietPowerShellResourcePlan' {
    It 'locks GA hosts, the published preview, the musl x64 archive and the musl arm64 source build' {
        $plan=New-QuietPowerShellResourcePlan -Availability (& $script:availability) -ImageLock (& $script:imageLock)
        $plan.Stable|Should -BeExactly '7.7.9'
        $plan.PreviewAvailable|Should -BeTrue
        $plan.SourceBuilt.GetType()|Should -Be ([string[]])
        $plan.SourceBuilt|Should -BeExactly 'linux-musl-arm64'
        @($plan.HostLock.Hosts|ForEach-Object {$_.Channel+'/'+$_.Rid})|Should -Be @('stable/win-x64','stable/win-arm64','stable/linux-x64','stable/linux-arm64','preview/win-x64','preview/win-arm64')
        @($plan.HostLock.Hosts|ForEach-Object {$_.SHA256}|Sort-Object -Unique)|Should -Be @($script:sha.ToUpperInvariant())
        $plan.HostLock.Preview.Version|Should -BeExactly '7.8.0-preview.2'
        $platforms=@($plan.ImageLock.Platforms)
        @($platforms|ForEach-Object {$_['PowerShell']})|Should -Be @('7.7.9','7.7.9','7.7.9','7.7.9')
        @($platforms|Select-Object -First 3|ForEach-Object {$_['PowerShell_SHA256']})|Should -Be @($script:sha,$script:sha,$script:sha)
        $platforms[0]['Sdk']|Should -BeExactly '11.0.100'
        $platforms[3].Contains('PowerShell_SHA256')|Should -BeFalse
        $platforms[3]['PowerShellSource_SHA512']|Should -BeExactly $script:sourceSha
        $platforms[3]['PowerShellNative']|Should -BeExactly '700.0.1'
        $platforms[3]['PowerShellNative_SHA512']|Should -BeExactly $script:nativeSha
        $plan.ImageLock['SchemaVersion']|Should -Be 3
        $plan.ImageLock['Unrelated']|Should -BeExactly 'kept'
    }

    It 'takes the published musl arm64 archive and drops the source pins' {
        $availability=& $script:availability
        $availability.Assets+=[pscustomobject]@{Name='powershell-7.7.9-linux-musl-arm64.tar.gz';Available=$true;Status=200;SHA256=$script:sha;Url="$($script:download)/v7.7.9/powershell-7.7.9-linux-musl-arm64.tar.gz"}
        $image=& $script:imageLock
        $image.Platforms[3]|Add-Member -NotePropertyName PowerShellSource_SHA512 -NotePropertyValue $script:sourceSha
        $plan=New-QuietPowerShellResourcePlan -Availability $availability -ImageLock $image
        @($plan.SourceBuilt)|Should -HaveCount 0
        $target=@($plan.ImageLock.Platforms)[3]
        $target['PowerShell_SHA256']|Should -BeExactly $script:sha
        foreach($key in 'PowerShellSource_SHA512','PowerShellNative','PowerShellNative_SHA512'){$target.Contains($key)|Should -BeFalse -Because $key}
    }

    It 'omits preview hosts while the preview is unpublished' {
        $availability=& $script:availability
        $availability.NextPreview.Available=$false
        $plan=New-QuietPowerShellResourcePlan -Availability $availability -ImageLock (& $script:imageLock)
        @($plan.HostLock.Hosts)|Should -HaveCount 4
        $plan.HostLock.Preview.Available|Should -BeFalse
    }

    It 'rejects <Label>' -ForEach @(
        @{Label='a prerelease stable';Change={param($a,$i) $a.Stable='7.7.9-rc.1'};Error='PowerShellProductionResourcesUnavailable'}
        @{Label='an uppercase stable archive hash';Change={param($a,$i) $a.Assets[0].SHA256=$script:sha.ToUpperInvariant()};Error='PowerShellProductionAssetUnavailable: PowerShell-7.7.9-win-x64.zip'}
        @{Label='an uppercase stable archive URL';Change={param($a,$i) $a.Assets[0].Url=$a.Assets[0].Url.ToUpperInvariant()};Error='PowerShellProductionAssetUnavailable: PowerShell-7.7.9-win-x64.zip'}
        @{Label='an uppercase preview label';Change={param($a,$i) $a.NextPreview.Version='7.8.0-PREVIEW.2'};Error='PowerShellNextPreviewInvalid'}
        @{Label='an uppercase preview URL';Change={param($a,$i) $asset=$a.NextPreview.Release.assets[0];$asset.browser_download_url=$asset.browser_download_url.ToUpperInvariant()};Error='PowerShellPreviewAssetUnavailable'}
        @{Label='an uppercase preview digest';Change={param($a,$i) $a.NextPreview.Release.assets[0].digest='sha256:'+$script:sha.ToUpperInvariant()};Error='PowerShellPreviewAssetUnavailable'}
        @{Label='a missing automation package';Change={param($a,$i) $a.AutomationPackage.Available=$false};Error='PowerShellProductionResourcesUnavailable'}
        @{Label='an automation package of another version';Change={param($a,$i) $a.AutomationPackage.Version='7.7.8'};Error='PowerShellProductionResourcesUnavailable'}
        @{Label='an old runtime';Change={param($a,$i) $a.RuntimeMajor=10};Error='PowerShellProductionResourcesUnavailable'}
        @{Label='an unavailable production archive';Change={param($a,$i) $a.Assets[3].Available=$false};Error='PowerShellProductionAssetUnavailable: powershell-7.7.9-linux-arm64.tar.gz'}
        # The image loop checks the Linux archives again: only a Windows archive isolates each condition of the host loop.
        @{Label='a missing Windows archive';Change={param($a,$i) $a.Assets=@($a.Assets|Select-Object -Skip 1)};Error='PowerShellProductionAssetUnavailable: PowerShell-7.7.9-win-x64.zip'}
        @{Label='an unavailable Windows archive';Change={param($a,$i) $a.Assets[1].Available=$false};Error='PowerShellProductionAssetUnavailable: PowerShell-7.7.9-win-arm64.zip'}
        @{Label='a Windows archive that does not answer 200';Change={param($a,$i) $a.Assets[1].Status=302};Error='PowerShellProductionAssetUnavailable: PowerShell-7.7.9-win-arm64.zip'}
        @{Label='an unverified production archive';Change={param($a,$i) $a.Assets[0].SHA256='x'};Error='PowerShellProductionAssetUnavailable: PowerShell-7.7.9-win-x64.zip'}
        @{Label='a production archive from another release';Change={param($a,$i) $a.Assets[1].Url='https://github.com/PowerShell/PowerShell/releases/download/v7.7.8/PowerShell-7.7.9-win-arm64.zip'};Error='PowerShellProductionAssetUnavailable: PowerShell-7.7.9-win-arm64.zip'}
        @{Label='an older preview';Change={param($a,$i) $a.NextPreview.Version='7.7.9-rc.2'};Error='PowerShellNextPreviewInvalid'}
        @{Label='an unverified preview archive';Change={param($a,$i) $a.NextPreview.Release.assets[1].digest='md5:x'};Error='PowerShellPreviewAssetUnavailable'}
        @{Label='an old preview runtime';Change={param($a,$i) $a.NextPreview.RuntimeMajor=10};Error='PowerShellPreviewRuntimeInvalid'}
        @{Label='a missing image platform';Change={param($a,$i) $i.Platforms=@($i.Platforms[0])};Error='PowerShellImageTargetInvalid'}
        @{Label='a mixed-case image platform';Change={param($a,$i) $i.Platforms[3].Rid='linux-MUSL-arm64'};Error='PowerShellImageTargetInvalid'}
        @{Label='a stable tag instead of a version';Change={param($a,$i) $a.Stable='v7.7.9'};Error='PowerShellProductionResourcesUnavailable'}
        @{Label='a stable of another major with a matching automation package';Change={param($a,$i) $a.Stable='8.0.0';$a.AutomationPackage.Version='8.0.0'};Error='PowerShellProductionResourcesUnavailable'}
        @{Label='a next version that is not a preview';Change={param($a,$i) $a.NextPreview.Version='7.9.0'};Error='PowerShellNextPreviewInvalid'}
        @{Label='a missing preview archive';Change={param($a,$i) $a.NextPreview.Release.assets=@($a.NextPreview.Release.assets[0])};Error='PowerShellPreviewAssetUnavailable'}
        @{Label='a preview archive published elsewhere';Change={param($a,$i) $a.NextPreview.Release.assets[1].browser_download_url='https://github.com/fork/PowerShell/releases/download/v7.8.0-preview.2/PowerShell-7.8.0-preview.2-win-arm64.zip'};Error='PowerShellPreviewAssetUnavailable'}
        @{Label='an image lock of schema 2';Change={param($a,$i) $i.SchemaVersion=2};Error='PowerShellImageLockSchemaInvalid'}
        @{Label='an image lock without schema';Change={param($a,$i) $i.PSObject.Properties.Remove('SchemaVersion')};Error='PowerShellImageLockSchemaInvalid'}
        @{Label='an unpublished musl x64 archive';Change={param($a,$i) $a.Assets=@($a.Assets|Select-Object -First 4)};Error='PowerShellProductionAssetUnavailable: powershell-7.7.9-linux-musl-x64.tar.gz'}
        @{Label='a musl x64 archive listed twice';Change={param($a,$i) $a.Assets+=$a.Assets[4]};Error='PowerShellProductionAssetUnavailable: powershell-7.7.9-linux-musl-x64.tar.gz'}
        @{Label='an unavailable musl x64 archive';Change={param($a,$i) $a.Assets[4].Available=$false};Error='PowerShellProductionAssetUnavailable: powershell-7.7.9-linux-musl-x64.tar.gz'}
        @{Label='a musl x64 archive that does not answer 200';Change={param($a,$i) $a.Assets[4].Status=302};Error='PowerShellProductionAssetUnavailable: powershell-7.7.9-linux-musl-x64.tar.gz'}
        @{Label='an uppercase musl x64 archive hash';Change={param($a,$i) $a.Assets[4].SHA256=$script:sha.ToUpperInvariant()};Error='PowerShellProductionAssetUnavailable: powershell-7.7.9-linux-musl-x64.tar.gz'}
        @{Label='an uppercase musl x64 archive URL';Change={param($a,$i) $a.Assets[4].Url=$a.Assets[4].Url.ToUpperInvariant()};Error='PowerShellProductionAssetUnavailable: powershell-7.7.9-linux-musl-x64.tar.gz'}
        @{Label='an unverified source archive';Change={param($a,$i) $a.Source.SHA512='x'};Error='PowerShellReleaseSourceUnavailable'}
        @{Label='an uppercase source archive hash';Change={param($a,$i) $a.Source.SHA512=$script:sourceSha.ToUpperInvariant()};Error='PowerShellReleaseSourceUnavailable'}
        @{Label='a missing native version';Change={param($a,$i) $i.Platforms[3].PSObject.Properties.Remove('PowerShellNative')};Error='PowerShellNativeSourceUnpinned'}
        @{Label='a native version with a label';Change={param($a,$i) $i.Platforms[3].PowerShellNative='700.0.1-preview.1'};Error='PowerShellNativeSourceUnpinned'}
        @{Label='a native version with a tag prefix';Change={param($a,$i) $i.Platforms[3].PowerShellNative='v700.0.1'};Error='PowerShellNativeSourceUnpinned'}
        @{Label='a missing native hash';Change={param($a,$i) $i.Platforms[3].PSObject.Properties.Remove('PowerShellNative_SHA512')};Error='PowerShellNativeSourceUnpinned'}
        @{Label='an uppercase native hash';Change={param($a,$i) $i.Platforms[3].PowerShellNative_SHA512=$script:nativeSha.ToUpperInvariant()};Error='PowerShellNativeSourceUnpinned'}
        @{Label='a native hash of another length';Change={param($a,$i) $i.Platforms[3].PowerShellNative_SHA512='ab'*63};Error='PowerShellNativeSourceUnpinned'}
    ) {
        $availability=& $script:availability;$image=& $script:imageLock
        & $Change $availability $image
        {New-QuietPowerShellResourcePlan -Availability $availability -ImageLock $image}|Should -Throw -ExpectedMessage $Error
    }

    It 'produces a host lock that the Windows matrix accepts, with preview still opt-in' {
        $null=Import-QuietTestLibrary -Name 'GitHubCi'
        $plan=New-QuietPowerShellResourcePlan -Availability (& $script:availability) -ImageLock (& $script:imageLock)
        $production=Get-GitHubCiWindowsMatrix -HostLock $plan.HostLock
        $production.WindowsTargets|Should -Be 4
        $production.ExpectedReports|Should -Be 8
        @($production.Matrix.include|ForEach-Object {$_.host_version}|Sort-Object -Unique)|Should -Be @('7.7.9')
        $selected=Get-GitHubCiWindowsMatrix -HostLock $plan.HostLock -IncludePreview $true
        $selected.WindowsTargets|Should -Be 6
        @($selected.Matrix.include|Where-Object channel -ceq 'preview'|ForEach-Object {$_.mode+'/'+$_.host_version})|Should -Be @('InProcess/7.8.0-preview.2','InProcess/7.8.0-preview.2')
        $availability=& $script:availability
        $availability.NextPreview.Available=$false
        $unpublished=New-QuietPowerShellResourcePlan -Availability $availability -ImageLock (& $script:imageLock)
        (Get-GitHubCiWindowsMatrix -HostLock $unpublished.HostLock).WindowsTargets|Should -Be 4
        {Get-GitHubCiWindowsMatrix -HostLock $unpublished.HostLock -IncludePreview $true}|Should -Throw -ExpectedMessage 'PowerShellPreviewNotPublished*'
    }

    It 'records the source and accepts a preview on runtime 11' {
        $availability=& $script:availability
        $availability.NextPreview.RuntimeMajor=11
        $plan=New-QuietPowerShellResourcePlan -Availability $availability -ImageLock (& $script:imageLock)
        $plan.HostLock.Source|Should -BeExactly 'https://github.com/PowerShell/PowerShell/releases'
        @($plan.HostLock.Hosts|Where-Object Channel -ceq 'preview').RuntimeMajor|Should -Be @(11,11)
    }

    It 'retains image lock fields through depth 20 and warns at depth 21' {
        foreach($depth in 20,21){
            $image=& $script:imageLock
            $image.Unrelated='value'
            foreach($level in 1..$depth){$image.Unrelated=@{Nested=$image.Unrelated}}
            $output=@(New-QuietPowerShellResourcePlan -Availability (& $script:availability) -ImageLock $image 3>&1)
            $warnings=@($output|Where-Object {$_ -is [Management.Automation.WarningRecord]})
            if($depth -eq 20){
                $warnings|Should -HaveCount 0
                $field=$output[0].ImageLock.Unrelated
                foreach($level in 1..$depth){$field=$field.Nested}
                $field|Should -BeExactly 'value'
            }else{$warnings|Should -HaveCount 1}
        }
    }
}

Describe 'Update-QuietPowerShellCiLock' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $imagePath=New-QuietTestFile ([IO.Path]::Combine($root,'build','ci-images.lock.json')) ((& $script:imageLock|ConvertTo-Json -Depth 20)+"`n")
        $hostPath=New-QuietTestFile ([IO.Path]::Combine($root,'build','powershell-hosts.lock.json')) "{}`n"
        Mock Get-QuietPowerShellReleaseResources -ModuleName PowerShellReleases {& $script:availability}
        $backups={@(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'build')) -Filter '*.bak-*').Count}
    }

    It 'returns the plan without writing in plan-only mode' {
        $before=[IO.File]::ReadAllText($imagePath)
        $plan=Update-QuietPowerShellCiLock -WorkspaceRoot $root -PlanOnly -Confirm:$false
        $plan.Stable|Should -BeExactly '7.7.9'
        [IO.File]::ReadAllText($imagePath)|Should -BeExactly $before
        & $backups|Should -Be 0
    }

    It 'writes changed locks with version-bound backups and is idempotent' {
        $result=Update-QuietPowerShellCiLock -WorkspaceRoot $root -Confirm:$false
        $result.Updated|Should -BeTrue
        $result.Stable|Should -BeExactly '7.7.9'
        $result.PreviewAvailable|Should -BeTrue
        $result.SourceBuilt|Should -BeExactly 'linux-musl-arm64'
        & $backups|Should -Be 2
        $hosts=Get-Content -LiteralPath $hostPath -Raw|ConvertFrom-Json
        $hosts.StableVersion|Should -BeExactly '7.7.9'
        @($hosts.Hosts)|Should -HaveCount 6
        [IO.File]::ReadAllText($hostPath)|Should -Not -Match "`r"
        [IO.File]::ReadAllBytes($hostPath)[0]|Should -Be ([byte][char]'{')
        $image=Get-Content -LiteralPath $imagePath -Raw|ConvertFrom-Json
        $image.Unrelated|Should -BeExactly 'kept'
        $image.Platforms[3].PowerShellSource_SHA512|Should -BeExactly $script:sourceSha
        $null=Update-QuietPowerShellCiLock -WorkspaceRoot $root -Confirm:$false
        & $backups|Should -Be 2
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'build')) -Filter '*.tmp-*')|Should -HaveCount 0
    }

    It 'writes nothing when the plan is rejected' {
        Mock Get-QuietPowerShellReleaseResources -ModuleName PowerShellReleases {$a=& $script:availability;$a.RuntimeMajor=10;$a}
        {Update-QuietPowerShellCiLock -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'PowerShellProductionResourcesUnavailable'
        & $backups|Should -Be 0
        [IO.File]::ReadAllText($hostPath)|Should -BeExactly "{}`n"
    }

    It 'declines confirmation for the resource query and ends each lock with LF' {
        $null=Update-QuietPowerShellCiLock -WorkspaceRoot $root -Confirm:$false
        Should -Invoke Get-QuietPowerShellReleaseResources -ModuleName PowerShellReleases -Exactly 1 -ParameterFilter {$PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm']}
        [IO.File]::ReadAllBytes($hostPath)[-1]|Should -Be 0x0A
        [IO.File]::ReadAllBytes($imagePath)[-1]|Should -Be 0x0A
        [IO.File]::ReadAllText($hostPath).EndsWith("}`n")|Should -BeTrue
    }

    It 'replaces each lock through a uniquely named temporary file' {
        # A unique source identifier and queued events: no action job whose subscription another runspace could remove.
        $created=[Collections.Generic.List[string]]::new()
        $watcher=[IO.FileSystemWatcher]::new([IO.Path]::Combine($root,'build'))
        $source='locks-'+[guid]::NewGuid().ToString('N')
        $null=Register-ObjectEvent -InputObject $watcher -EventName Created -SourceIdentifier $source
        $watcher.EnableRaisingEvents=$true
        try{
            $null=Update-QuietPowerShellCiLock -WorkspaceRoot $root -Confirm:$false
            while($raised=Wait-Event -SourceIdentifier $source -Timeout 2){$created.Add($raised.SourceEventArgs.Name);Remove-Event -EventIdentifier $raised.EventIdentifier}
        }finally{Unregister-Event -SourceIdentifier $source;$watcher.Dispose()}
        $temporaries=@($created|Where-Object {$_ -clike '*.tmp-*'})
        $temporaries|Should -HaveCount 2
        foreach($name in $temporaries){$name|Should -Match '^(powershell-hosts|ci-images)\.lock\.json\.tmp-[0-9a-f]{32}$'}
    }

    It 'removes its temporary file when a lock cannot be replaced' -Skip:(!$IsWindows) {
        [IO.File]::SetAttributes($hostPath,[IO.FileAttributes]::ReadOnly)
        try{{Update-QuietPowerShellCiLock -WorkspaceRoot $root -Confirm:$false}|Should -Throw}
        finally{[IO.File]::SetAttributes($hostPath,[IO.FileAttributes]::Normal)}
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'build')) -Filter '*.tmp-*')|Should -HaveCount 0
    }

    It 'names the checkout under WhatIf' {
        $text=& $script:whatIfText {Update-QuietPowerShellCiLock -WorkspaceRoot $root -WhatIf}
        $text|Should -Match ([regex]::Escape("`"Verify published PowerShell resources and update selected locks`" on target `"$root`""))
    }

    It 'queries and writes nothing under WhatIf' {
        Update-QuietPowerShellCiLock -WorkspaceRoot $root -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Get-QuietPowerShellReleaseResources -ModuleName PowerShellReleases -Exactly 0
        & $backups|Should -Be 0
    }
}
