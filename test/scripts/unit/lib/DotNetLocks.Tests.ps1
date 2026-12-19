#requires -Version 7.6
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $script:locks=Import-QuietTestLibrary -Name 'DotNetLocks'
    $script:indexBody=([ordered]@{schemaVersion=2;manifests=@(
        @{digest='sha256:'+('1'*64);platform=@{os='linux';architecture='amd64'}}
        @{digest='sha256:'+('2'*64);platform=@{os='linux';architecture='arm64'}}
        @{digest='sha256:'+('3'*64)}
    )}|ConvertTo-Json -Depth 5 -Compress)
    $script:bodyDigest={param([string]$Body) 'sha256:'+[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($Body))).ToLowerInvariant()}
    $script:sdkRelease={
        param([string]$Version='11.0.100')
        $files=foreach($rid in 'linux-x64','linux-arm64','linux-musl-x64','linux-musl-arm64','win-x64','win-arm64'){
            $extension=if($rid.StartsWith('win-')){'zip'}else{'tar.gz'}
            [pscustomobject]@{rid=$rid;name="dotnet-sdk-$rid.$extension";url="https://builds.dotnet.microsoft.com/dotnet/Sdk/$Version/dotnet-sdk-$Version-$rid.$extension";hash=('A'*128)}
        }
        [pscustomobject]@{Version=$Version;RuntimeVersion='11.0.0';Files=@($files)}
    }
    $script:runtimeRelease={
        param([string]$Version)
        [pscustomobject]@{Version=$Version;Files=@(foreach($rid in 'linux-musl-x64','linux-musl-arm64'){
            [pscustomobject]@{rid=$rid;name="dotnet-runtime-$rid.tar.gz";url="https://builds.dotnet.microsoft.com/dotnet/Runtime/$Version/dotnet-runtime-$Version-$rid.tar.gz";hash=('b'*128)}
        })}
    }
    # The checkout two levels above the loaded module: the default WorkspaceRoot of every entry point.
    $script:defaultRoot=[IO.Path]::GetFullPath([IO.Path]::Combine([IO.Path]::GetDirectoryName($script:locks.Path),'..','..'))
    $script:whatIfText={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)
    }
    $script:declined={$PesterBoundParameters.ContainsKey('Confirm') -and !$PesterBoundParameters['Confirm']}
}

Describe 'Resolve-DotNetBaseImage' {
    BeforeEach {
        $script:requests=[Collections.Generic.List[object]]::new()
        $script:index=@{Body=$script:indexBody;Digest=(& $script:bodyDigest $script:indexBody)}
        $script:token='{"token":"anonymous"}'
        Mock Invoke-DotNetRegistryHttp -ModuleName DotNetLocks {
            param($Uri,$Bearer)
            $script:requests.Add([pscustomobject]@{Uri=[string]$Uri;Bearer=$Bearer})
            if(([uri]$Uri).Host -ceq 'auth.docker.io'){return [pscustomobject]@{Body=$script:token;Digest=$null;BodySha256=$null}}
            $bodySha256=if($script:index.ContainsKey('BodySha256')){$script:index.BodySha256}else{& $script:bodyDigest $script:index.Body}
            [pscustomobject]@{Body=$script:index.Body;Digest=$script:index.Digest;BodySha256=$bodySha256}
        }
    }

    It 'requires both Linux architectures by default' {
        $body=([ordered]@{schemaVersion=2;manifests=@(@{platform=@{os='linux';architecture='amd64'}})}|ConvertTo-Json -Depth 5 -Compress)
        $script:index=@{Body=$body;Digest=(& $script:bodyDigest $body)}
        {Resolve-DotNetBaseImage -Image debian -Tag 'bookworm' -Confirm:$false}|Should -Throw -ExpectedMessage 'Base image lacks required platforms: linux/arm64'
    }

    It 'rejects a malformed digest even when it equals the reported body hash' {
        $script:index.Digest='sha256:abc';$script:index.BodySha256='sha256:abc'
        {Resolve-DotNetBaseImage -Image debian -Tag 'bookworm' -Confirm:$false}|Should -Throw -ExpectedMessage 'Registry index digest does not match the received bytes.'
    }

    It 'names the image reference and the operation under WhatIf' {
        $text=& $script:whatIfText {Resolve-DotNetBaseImage -Image alpine -Tag '3.23' -WhatIf}
        $text|Should -Match ([regex]::Escape('"Resolve registry index digest and platform availability without pulling layers" on target "docker.io/library/alpine:3.23"'))
    }

    It 'pins the tag to the index digest that matches the received bytes' {
        $image=Resolve-DotNetBaseImage -Image debian -Tag 'bookworm-slim' -Confirm:$false
        $image.Digest|Should -BeExactly $script:index.Digest
        $image.Reference|Should -BeExactly ('docker.io/library/debian:bookworm-slim@'+$script:index.Digest)
        $image.Platforms|Should -Be @('linux/amd64','linux/arm64')
        $script:requests[0].Uri|Should -BeExactly 'https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/debian:pull'
        $script:requests[0].Bearer|Should -BeNullOrEmpty
        $script:requests[1].Uri|Should -BeExactly 'https://registry-1.docker.io/v2/library/debian/manifests/bookworm-slim'
        $script:requests[1].Bearer|Should -BeExactly 'anonymous'
    }

    It 'sends no request under WhatIf' {
        Resolve-DotNetBaseImage -Image alpine -Tag '3.23' -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Invoke-DotNetRegistryHttp -ModuleName DotNetLocks -Exactly 0
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a missing anonymous token';Error='Anonymous registry token was not returned.';Edit={$script:token='{}'}}
        @{Case='a digest that differs from the received bytes';Error='Registry index digest does not match the received bytes.';Edit={$script:index.Digest='sha256:'+('f'*64)}}
        @{Case='an uppercase digest';Error='Registry index digest does not match the received bytes.';Edit={$script:index.Digest=$script:index.Digest.ToUpperInvariant()}}
        @{Case='matching uppercase digests';Error='Registry index digest does not match the received bytes.';Edit={$script:index.Digest='sha256:'+('A'*64);$script:index.BodySha256=$script:index.Digest}}
        @{Case='a case-only body hash difference';Error='Registry index digest does not match the received bytes.';Edit={$script:index.BodySha256=$script:index.Digest.ToUpperInvariant()}}
        @{Case='a single-platform manifest';Error='A multi-platform registry index is required.';Edit={$body='{"schemaVersion":2,"layers":[]}';$script:index=@{Body=$body;Digest=(& $script:bodyDigest $body)}}}
        @{Case='a schema 1 index';Error='A multi-platform registry index is required.';Edit={$body='{"schemaVersion":1,"manifests":[{}]}';$script:index=@{Body=$body;Digest=(& $script:bodyDigest $body)}}}
    ) {
        & $Edit
        {Resolve-DotNetBaseImage -Image debian -Tag 'bookworm' -Confirm:$false}|Should -Throw -ExpectedMessage $Error
    }

    It 'accepts 64 nested JSON containers in an index and rejects the 65th' {
        foreach($depth in 64,65){
            $nested=('['*($depth-1))+'0'+(']'*($depth-1))
            $body='{"extra":'+$nested+','+$script:indexBody.Substring(1)
            $script:index=@{Body=$body;Digest=(& $script:bodyDigest $body)}
            $resolve={Resolve-DotNetBaseImage -Image debian -Tag 'bookworm' -Confirm:$false -ErrorAction Stop}
            if($depth -eq 64){(& $resolve).Digest|Should -BeExactly $script:index.Digest}
            else{$resolve|Should -Throw -ExpectedMessage '*MaxDepth*'}
        }
    }

    It 'requires every requested platform' {
        {Resolve-DotNetBaseImage -Image debian -Tag 'bookworm' -Platform 'linux/amd64','linux/riscv64','linux/s390x' -Confirm:$false}|Should -Throw -ExpectedMessage 'Base image lacks required platforms: linux/riscv64, linux/s390x'
    }

    It 'rejects a tag that is not a registry tag before any request' -ForEach @(@{Tag='-bad'},@{Tag='a/b'},@{Tag='a'*129}) {
        {Resolve-DotNetBaseImage -Image debian -Tag $Tag -Confirm:$false}|Should -Throw
        Should -Invoke Invoke-DotNetRegistryHttp -ModuleName DotNetLocks -Exactly 0
    }
}

Describe 'Get-DotNetBaseImageTags' {
    BeforeEach {
        $script:listing=[ordered]@{next='https://hub.docker.com/next';results=@(
            @{name='3.23';digest='sha256:'+('a'*64);last_updated='2026-12-01T00:00:00Z';images=@(@{os='linux';architecture='amd64'},@{os='linux';architecture='arm64'})}
            @{name='3.23.1';last_updated='2026-11-01T00:00:00Z';images=@(@{os='linux';architecture='amd64'})}
        )}
        Mock Invoke-DotNetRegistryHttp -ModuleName DotNetLocks {[pscustomobject]@{Body=($script:listing|ConvertTo-Json -Depth 6);Digest=$null;BodySha256=$null}}
    }

    It 'maps each listed tag with its platforms and the continuation flag' {
        $tags=@(Get-DotNetBaseImageTags -Image alpine -Name '3.23' -Limit 5 -Confirm:$false)
        $tags|Should -HaveCount 2
        $tags[0].Tag|Should -BeExactly '3.23'
        $tags[0].Platforms|Should -Be @('linux/amd64','linux/arm64')
        $tags[0].HasMore|Should -BeTrue
        $tags[0].Digest|Should -BeExactly ('sha256:'+('a'*64))
        ([datetime]$tags[0].UpdatedUtc).ToUniversalTime()|Should -Be ([datetime]::new(2026,12,1,0,0,0,[DateTimeKind]::Utc))
        ([datetime]$tags[1].UpdatedUtc).ToUniversalTime()|Should -Be ([datetime]::new(2026,11,1,0,0,0,[DateTimeKind]::Utc))
        $tags[1].Digest|Should -BeNullOrEmpty
        Should -Invoke Invoke-DotNetRegistryHttp -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {[string]$Uri -ceq 'https://hub.docker.com/v2/repositories/library/alpine/tags?page_size=5&ordering=last_updated&name=3.23'}
    }

    It 'escapes the name filter and never returns more than the limit' {
        $null=Get-DotNetBaseImageTags -Name 'a&b c' -Limit 1 -Confirm:$false
        Should -Invoke Invoke-DotNetRegistryHttp -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Uri.OriginalString -cmatch 'library/debian/tags\?page_size=1&ordering=last_updated&name=a%26b%20c$'}
        @(Get-DotNetBaseImageTags -Limit 1 -Confirm:$false)|Should -HaveCount 1
    }

    It 'sends no name filter when none is given' {
        $null=Get-DotNetBaseImageTags -Confirm:$false
        Should -Invoke Invoke-DotNetRegistryHttp -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {[string]$Uri -ceq 'https://hub.docker.com/v2/repositories/library/debian/tags?page_size=20&ordering=last_updated'}
    }

    It 'names the repository and the operation under WhatIf' {
        $text=& $script:whatIfText {Get-DotNetBaseImageTags -Image alpine -WhatIf}
        $text|Should -Match ([regex]::Escape('"List available tag metadata without pulling images" on target "docker.io/library/alpine"'))
    }

    It 'reports no continuation on the last page' {
        $script:listing.next=$null
        (Get-DotNetBaseImageTags -Confirm:$false)[0].HasMore|Should -BeFalse
    }

    It 'rejects a listing without a results array' {
        $script:listing=@{results='none'}
        {Get-DotNetBaseImageTags -Confirm:$false}|Should -Throw -ExpectedMessage 'Invalid Docker Hub tag listing.'
    }

    It 'sends no request under WhatIf and bounds the limit' {
        Get-DotNetBaseImageTags -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Invoke-DotNetRegistryHttp -ModuleName DotNetLocks -Exactly 0
        {Get-DotNetBaseImageTags -Limit 0 -Confirm:$false}|Should -Throw
        {Get-DotNetBaseImageTags -Limit 101 -Confirm:$false}|Should -Throw
    }
}

Describe 'Invoke-DotNetRegistryHttp' {
    It 'refuses a URL outside the official registry hosts before any connection' -ForEach @(
        @{Uri='http://registry-1.docker.io/v2/'},@{Uri='https://evil.example/v2/'},@{Uri='https://registry-1.docker.io.evil.example/v2/'}
    ) {
        {& $script:locks {param($u) Invoke-DotNetRegistryHttp -Uri $u} $Uri}|Should -Throw -ExpectedMessage 'Untrusted registry metadata URL.'
    }

    It 'forwards the official address of <Registry> and its bearer to the transport' -ForEach @(
        @{Registry='auth.docker.io'},@{Registry='registry-1.docker.io'},@{Registry='hub.docker.com'}
    ) {
        Mock Send-DotNetRegistryRequest -ModuleName DotNetLocks {[pscustomobject]@{Body='{}'}}
        $address="https://$Registry/v2/"
        (& $script:locks {param($u) Invoke-DotNetRegistryHttp -Uri $u -Bearer 'token'} $address).Body|Should -BeExactly '{}'
        Should -Invoke Send-DotNetRegistryRequest -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Uri.AbsoluteUri -ceq $address -and $Bearer -ceq 'token'}
    }
}

Describe 'Send-DotNetRegistryRequest' {
    It 'bounds registry requests to 20 seconds and 8 MiB' {
        $client=& $script:locks {New-DotNetRegistryClient}
        try{
            $client.Timeout|Should -Be ([TimeSpan]::FromSeconds(20))
            $client.MaxResponseContentBufferSize|Should -Be 8388608
        }finally{$client.Dispose()}
    }

    It 'returns the body, its digest header and its hash from a loopback registry' {
        $body=[Text.Encoding]::UTF8.GetBytes('{"a":1}')
        $responder=Start-QuietTestHttpResponder -Body $body -Headers @{'Docker-Content-Digest'='sha256:'+('f'*64)}
        try{$result=& $script:locks {param($u) Send-DotNetRegistryRequest -Uri $u -Bearer 'token'} $responder.Uri}finally{Stop-QuietTestHttpResponder $responder}
        $result.Body|Should -BeExactly '{"a":1}'
        $result.Digest|Should -BeExactly ('sha256:'+('f'*64))
        $result.BodySha256|Should -BeExactly (& $script:bodyDigest '{"a":1}')
        $lines=$responder.Received.ToArray()[0].Split([char]10)
        ($lines -match '^Accept:')|Should -BeExactly 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/json'
        ($lines -match '^Authorization:')|Should -BeExactly 'Authorization: Bearer token'
    }

    It 'takes the first digest in wire order when two headers are returned' {
        $headers=[Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $headers['Docker-Content-Digest']='sha256:'+('a'*64)
        $headers['docker-content-digest']='sha256:'+('b'*64)
        $responder=Start-QuietTestHttpResponder -Headers $headers
        try{$result=& $script:locks {param($u) Send-DotNetRegistryRequest -Uri $u} $responder.Uri}finally{Stop-QuietTestHttpResponder $responder}
        $result.Digest|Should -BeExactly $headers['Docker-Content-Digest']
    }

    It 'returns no digest when the registry sends none' {
        $responder=Start-QuietTestHttpResponder -Body ([Text.Encoding]::UTF8.GetBytes('{}'))
        try{$result=& $script:locks {param($u) Send-DotNetRegistryRequest -Uri $u} $responder.Uri}finally{Stop-QuietTestHttpResponder $responder}
        $result.Digest|Should -BeNullOrEmpty
        $responder.Received.ToArray()[0]|Should -Not -Match '(?m)^Authorization:'
        $result.Body|Should -BeExactly '{}'
    }

    It 'refuses a redirect to another host' {
        $final=Start-QuietTestHttpResponder -Body ([Text.Encoding]::UTF8.GetBytes('{}'))
        try{
            $first=Start-QuietTestHttpResponder -StatusCode 302 -Headers @{Location=$final.Uri.Replace('127.0.0.1','localhost')}
            try{$failure=try{& $script:locks {param($u) Send-DotNetRegistryRequest -Uri $u} $first.Uri;$null}catch{$_}}finally{Stop-QuietTestHttpResponder $first}
        }finally{Stop-QuietTestHttpResponder $final}
        $failure.Exception.Message|Should -BeExactly 'Registry metadata redirected to a different host.'
    }

    It 'refuses a status other than 200' {
        $responder=Start-QuietTestHttpResponder -StatusCode 404
        try{$failure=try{& $script:locks {param($u) Send-DotNetRegistryRequest -Uri $u} $responder.Uri;$null}catch{$_}}finally{Stop-QuietTestHttpResponder $responder}
        $failure.Exception.Message|Should -BeExactly 'Registry metadata returned HTTP 404 from 127.0.0.1.'
    }
}

Describe 'DotNetLocks file guards' {
    It 'refuses a lock file link' {
        Mock Get-Item -ModuleName DotNetLocks {[pscustomobject]@{Attributes=[IO.FileAttributes]::ReparsePoint}}
        {& $script:locks {Read-DotNetLockJson -Path 'C:/lock.json'}}|Should -Throw -ExpectedMessage 'Lock-file links are not followed.'
    }

    It 'refuses a lock document that is not a JSON object' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'array-'+[guid]::NewGuid().ToString('N')+'.json')) '[1]'
        {& $script:locks {param($p) Read-DotNetLockJson -Path $p} $path}|Should -Throw -ExpectedMessage 'A lock document must be a JSON object.'
    }

    It 'strips the UTF-8 byte order mark before parsing a lock' {
        $path=[IO.Path]::Combine($TestDrive,'bom.json')
        [IO.File]::WriteAllText($path,'{"a":1}',[Text.UTF8Encoding]::new($true))
        $lock=& $script:locks {param($p) Read-DotNetLockJson -Path $p} $path
        $lock.Text|Should -BeExactly '{"a":1}'
        $lock.Data.a|Should -Be 1
    }

    It 'rejects duplicate keys in an object inside a lock array' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'duplicate.json')) '{"a":[{"b":1,"b":2}]}'
        {& $script:locks {param($p) Read-DotNetLockJson -Path $p} $path}|Should -Throw -ExpectedMessage 'Duplicate lock JSON property.'
    }

    It 'refuses a plan with a case-only hash difference before backing up' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'case','lock.json')) '{}'
        $hash=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash.ToLowerInvariant()
        $plan=[pscustomobject]@{Path=$path;Hash=$hash;Changed=$true;Text='{"a":1}'}
        {& $script:locks {param($p) Write-DotNetLockPlans -Plans @($p)} $plan}|Should -Throw -ExpectedMessage 'Source changed after planning:*'
        @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($path))).Name|Should -BeExactly 'lock.json'
    }

    It 'refuses a source changed between the backup and the replacement and removes the temporary file' {
        $path=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'race-'+[guid]::NewGuid().ToString('N'),'lock.json')) '{}'
        $script:raceHash=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
        $script:hashCalls=0
        Mock Get-FileHash -ModuleName DotNetLocks {
            param($LiteralPath)
            $script:hashCalls++
            if($script:hashCalls -eq 1){return [pscustomobject]@{Hash=$script:raceHash}}
            $script:beforeMove=@(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($LiteralPath[0])) -File).Name
            [pscustomobject]@{Hash=$script:raceHash.ToLowerInvariant()}
        }
        $plan=[pscustomobject]@{Path=$path;Hash=$script:raceHash;Changed=$true;Text="{`"a`":1}`n"}
        {& $script:locks {param($p) Write-DotNetLockPlans -Plans @($p)} $plan}|Should -Throw -ExpectedMessage 'Source changed before replacement.'
        @($script:beforeMove -cmatch '\Alock\.json\.writing-[0-9a-f]{32}\z')|Should -HaveCount 1
        @($script:beforeMove -cmatch '\Alock\.json\.bak-[0-9a-f]{32}\z')|Should -HaveCount 1
        [IO.File]::ReadAllText($path)|Should -BeExactly '{}'
        @([IO.Directory]::GetFiles([IO.Path]::GetDirectoryName($path),'*.writing-*'))|Should -HaveCount 0
    }
}

Describe 'Update-DotNetCiLock' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'locks-'+[guid]::NewGuid().ToString('N'))
        $script:global=@{sdk=@{version='11.0.100'}}
        $script:ci=[ordered]@{SchemaVersion=2;SDK='11.0.099';AlpineRuntime='10.0.5';Platforms=@(
            [ordered]@{Rid='linux-x64';Platform='debian';Architecture='x64';Base='docker.io/library/debian:bookworm-slim@sha256:'+('d'*64);SDK_SHA512='0'*128}
            [ordered]@{Rid='linux-arm64';Platform='debian';Architecture='arm64';Base='docker.io/library/debian:bookworm-slim@sha256:'+('d'*64);SDK_SHA512='0'*128}
            [ordered]@{Rid='linux-musl-x64';Platform='alpine';Architecture='x64';Base='docker.io/library/alpine:3.23@sha256:'+('e'*64);SDK_SHA512='0'*128;Runtime_SHA512='0'*128}
            [ordered]@{Rid='linux-musl-arm64';Platform='alpine';Architecture='arm64';Base='docker.io/library/alpine:3.23@sha256:'+('e'*64);SDK_SHA512='0'*128;Runtime_SHA512='0'*128}
        )}
        $script:dev=[ordered]@{SchemaVersion=1;SdkVersion='11.0.099';Other='kept';WindowsSdks=@([ordered]@{Rid='win-x64';SHA512='0'*128},[ordered]@{Rid='win-arm64';SHA512='0'*128})}
        $script:write={
            $null=New-QuietTestFile ([IO.Path]::Combine($root,'global.json')) ($script:global|ConvertTo-Json -Depth 5)
            $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','ci-images.lock.json')) ($script:ci|ConvertTo-Json -Depth 8)
            $null=New-QuietTestFile ([IO.Path]::Combine($root,'build','development-workstation.lock.json')) ($script:dev|ConvertTo-Json -Depth 8)
        }
        $script:release=& $script:sdkRelease
        Mock Get-DotNetSdkRelease -ModuleName DotNetLocks {$script:release}
        Mock Get-DotNetRuntimeRelease -ModuleName DotNetLocks {param($Version) & $script:runtimeRelease $Version}
        Mock Resolve-DotNetBaseImage -ModuleName DotNetLocks {param($Image,$Tag) [pscustomobject]@{Reference="docker.io/library/${Image}:${Tag}@sha256:"+('9'*64)}}
        $script:read={param([string]$Name) [IO.File]::ReadAllText([IO.Path]::Combine($root,'build',$Name))|ConvertFrom-Json -AsHashtable}
    }

    It 'plans the exact SDK and lowercase archive hashes without writing under PlanOnly' {
        & $script:write
        $before=[IO.File]::ReadAllText([IO.Path]::Combine($root,'build','ci-images.lock.json'))
        $plans=@(Update-DotNetCiLock -WorkspaceRoot $root -PlanOnly -Confirm:$false)
        $plans|Should -HaveCount 1
        $plans[0].Changed|Should -BeTrue
        $planned=$plans[0].Text|ConvertFrom-Json -AsHashtable
        $planned.SDK|Should -BeExactly '11.0.100'
        $planned.Platforms[0].SDK_SHA512|Should -BeExactly ('a'*128)
        $planned.Platforms[2].Runtime_SHA512|Should -BeExactly ('b'*128)
        $planned.Platforms[0].Base|Should -BeExactly $script:ci.Platforms[0].Base -Because 'base images are refreshed only on request'
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'build','ci-images.lock.json'))|Should -BeExactly $before
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Channel -ceq '11.0' -and $Version -ceq '11.0.100'}
        Should -Invoke Get-DotNetRuntimeRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Version -ceq '10.0.5'}
        Should -Invoke Resolve-DotNetBaseImage -ModuleName DotNetLocks -Exactly 0
    }

    It 'writes the lock in UTF-8/LF after backing up the original bytes' {
        & $script:write
        $path=[IO.Path]::Combine($root,'build','ci-images.lock.json')
        $original=[IO.File]::ReadAllBytes($path)
        $result=@(Update-DotNetCiLock -WorkspaceRoot $root -Confirm:$false -ErrorAction Stop)
        $result[0].Status|Should -BeExactly 'Updated'
        $result[0].BackupPath|Should -MatchExactly '\.bak-[0-9a-f]{32}\z'
        [IO.File]::ReadAllBytes($path)[0]|Should -Be 0x7B
        [IO.File]::ReadAllBytes($result[0].BackupPath)|Should -Be $original
        $text=[IO.File]::ReadAllText($path)
        $text|Should -Not -Match "`r"
        $text|Should -Match "`n\z"
        (& $script:read 'ci-images.lock.json').SDK|Should -BeExactly '11.0.100'
        @(Update-DotNetCiLock -WorkspaceRoot $root -Confirm:$false)[0].Status|Should -BeExactly 'Unchanged'
    }

    It 'makes no metadata request under WhatIf' {
        & $script:write
        Update-DotNetCiLock -WorkspaceRoot $root -WhatIf|Should -BeNullOrEmpty
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetLocks -Exactly 0
    }

    It 'previews the operation on the checkout above the module by default' {
        $text=& $script:whatIfText {Update-DotNetCiLock -WhatIf}
        $text|Should -Match ([regex]::Escape('"Resolve official SDK/runtime metadata and requested base digests; update selected locks with backups" on target "'+$script:defaultRoot+'"'))
    }

    It 'forwards a declined confirmation to every metadata query' {
        & $script:write
        $null=Update-DotNetCiLock -WorkspaceRoot $root -RefreshBaseImages -PlanOnly -Confirm:$false
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter $script:declined
        Should -Invoke Get-DotNetRuntimeRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter $script:declined
        Should -Invoke Resolve-DotNetBaseImage -ModuleName DotNetLocks -Exactly 2 -ParameterFilter $script:declined
    }

    It 'applies an explicit Alpine tag only to the Alpine repository' {
        & $script:write
        $planned=(@(Update-DotNetCiLock -WorkspaceRoot $root -AlpineTag '3.24' -PlanOnly -Confirm:$false)[0].Text|ConvertFrom-Json -AsHashtable)
        $planned.Platforms[2].Base|Should -BeExactly ('docker.io/library/alpine:3.24@sha256:'+('9'*64))
        $planned.Platforms[3].Base|Should -BeExactly ('docker.io/library/alpine:3.24@sha256:'+('9'*64))
        $planned.Platforms[0].Base|Should -BeExactly $script:ci.Platforms[0].Base
        Should -Invoke Resolve-DotNetBaseImage -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Image -ceq 'alpine' -and $Tag -ceq '3.24'}
    }

    It 'rewrites both locks once and then reports them unchanged' {
        & $script:write
        $first=@(Update-DotNetCiLock -WorkspaceRoot $root -IncludeDevelopmentLock -Confirm:$false)
        $first.Status|Should -Be @('Updated','Updated')
        [IO.File]::ReadAllText([IO.Path]::Combine($root,'build','development-workstation.lock.json'))|Should -Match "\}`n\z"
        $second=@(Update-DotNetCiLock -WorkspaceRoot $root -IncludeDevelopmentLock -Confirm:$false)
        $second.Status|Should -Be @('Unchanged','Unchanged')
    }

    It 'resolves each refreshed base image once per repository and tag' {
        & $script:write
        $planned=(@(Update-DotNetCiLock -WorkspaceRoot $root -RefreshBaseImages -PlanOnly -Confirm:$false)[0].Text|ConvertFrom-Json -AsHashtable)
        Should -Invoke Resolve-DotNetBaseImage -ModuleName DotNetLocks -Exactly 2
        Should -Invoke Resolve-DotNetBaseImage -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Image -ceq 'debian' -and $Tag -ceq 'bookworm-slim'}
        $planned.Platforms[3].Base|Should -BeExactly ('docker.io/library/alpine:3.23@sha256:'+('9'*64))
    }

    It 'applies an explicit distribution tag only to its repository' {
        & $script:write
        $planned=(@(Update-DotNetCiLock -WorkspaceRoot $root -DebianTag 'trixie-slim' -PlanOnly -Confirm:$false)[0].Text|ConvertFrom-Json -AsHashtable)
        $planned.Platforms[0].Base|Should -BeExactly ('docker.io/library/debian:trixie-slim@sha256:'+('9'*64))
        $planned.Platforms[2].Base|Should -BeExactly $script:ci.Platforms[2].Base
    }

    It 'pins an explicit Alpine runtime' {
        & $script:write
        $planned=(@(Update-DotNetCiLock -WorkspaceRoot $root -AlpineRuntimeVersion '10.0.7' -PlanOnly -Confirm:$false)[0].Text|ConvertFrom-Json -AsHashtable)
        $planned.AlpineRuntime|Should -BeExactly '10.0.7'
        Should -Invoke Get-DotNetRuntimeRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Version -ceq '10.0.7'}
    }

    It 'updates the Windows SDK ZIP hashes and keeps unrelated values with IncludeDevelopmentLock' {
        & $script:write
        $plans=@(Update-DotNetCiLock -WorkspaceRoot $root -IncludeDevelopmentLock -PlanOnly -Confirm:$false)
        $plans|Should -HaveCount 2
        $plans[1].Changed|Should -BeTrue
        $plans[1].Text.EndsWith("}`n")|Should -BeTrue
        $dev=$plans[1].Text|ConvertFrom-Json -AsHashtable
        $dev.SdkVersion|Should -BeExactly '11.0.100'
        $dev.WindowsSdks[1].SHA512|Should -BeExactly ('a'*128)
        $dev.Other|Should -BeExactly 'kept'
    }

    It 'selects the tar archive even when the RID also has a ZIP' {
        $script:release.Files+=[pscustomobject]@{rid='linux-x64';name='dotnet-sdk-linux-x64.zip';hash='f'*128}
        & $script:write
        $plan=Update-DotNetCiLock -WorkspaceRoot $root -PlanOnly -Confirm:$false
        ($plan.Text|ConvertFrom-Json).Platforms[0].SDK_SHA512|Should -BeExactly ('a'*128)
    }

    It 'plans lowercase hashes even when only their case changes in both locks' {
        $script:ci.SDK=$script:dev.SdkVersion='11.0.100'
        foreach($row in $script:ci.Platforms){
            $row.SDK_SHA512='A'*128
            if($row.Platform -ceq 'alpine'){$row.Runtime_SHA512='b'*128}
        }
        foreach($row in $script:dev.WindowsSdks){$row.SHA512='A'*128}
        & $script:write
        $plans=@(Update-DotNetCiLock -WorkspaceRoot $root -IncludeDevelopmentLock -PlanOnly -Confirm:$false)
        $plans.Changed|Should -Be @($true,$true)
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='metadata for another SDK';Error='SDK metadata did not resolve the exact global.json pin.';Edit={$script:release=& $script:sdkRelease '11.0.101'}}
        @{Case='a case-only SDK version difference';Error='SDK metadata did not resolve the exact global.json pin.';Edit={$script:global.sdk.version='11.0.100-rc.1';$script:release=& $script:sdkRelease '11.0.100-RC.1'}}
        @{Case='a mixed-case platform';Error='CI platform/RID mismatch.';Edit={$script:ci.Platforms[0].Platform='Debian'}}
        @{Case='an uppercase architecture';Error='CI platform/RID mismatch.';Edit={$script:ci.Platforms[0].Architecture='X64'}}
        @{Case='an uppercase base digest';Error='Invalid pinned base-image reference.';Edit={$script:ci.Platforms[0].Base='docker.io/library/debian:bookworm-slim@sha256:'+('D'*64)}}
        @{Case='an uppercase archive URL';Error='Archive metadata URL does not match the CI consumer: linux-x64';Edit={$script:release.Files[0].url=$script:release.Files[0].url.ToUpperInvariant()}}
        @{Case='an unknown CI lock schema';Error='Invalid CI image lock schema.';Edit={$script:ci.SchemaVersion=1}}
        @{Case='a non-.NET 10 Alpine runtime';Error='Alpine PowerShell runtime must remain an explicit .NET 10 patch.';Edit={$script:ci.AlpineRuntime='11.0.0'}}
        @{Case='a duplicate RID';Error='Unsupported or duplicate CI RID.';Edit={$script:ci.Platforms[1].Rid='linux-x64'}}
        @{Case='an unsupported RID';Error='Unsupported or duplicate CI RID.';Edit={$script:ci.Platforms[1].Rid='linux-riscv64'}}
        @{Case='a platform that does not match its RID';Error='CI platform/RID mismatch.';Edit={$script:ci.Platforms[1].Architecture='x64'}}
        @{Case='a missing RID';Error='The CI lock must retain all four supported Linux RIDs.';Edit={$script:ci.Platforms=@($script:ci.Platforms|Select-Object -First 3)}}
        @{Case='an unpinned base image';Error='Invalid pinned base-image reference.';Edit={$script:ci.Platforms[0].Base='docker.io/library/debian:bookworm'}}
        @{Case='a base image from another repository';Error='CI base-image repository does not match its platform.';Edit={$script:ci.Platforms[0].Base='docker.io/library/alpine:3.23@sha256:'+('e'*64)}}
        @{Case='an archive URL that is not the canonical one';Error='Archive metadata URL does not match the CI consumer: linux-x64';Edit={$script:release.Files[0].url='https://example.com/sdk.tar.gz'}}
        @{Case='an archive without a SHA-512 hash';Error='No unique valid Sdk archive hash for linux-arm64.';Edit={$script:release.Files[1].hash='abc'}}
        @{Case='two archives for one RID';Error='No unique valid Sdk archive hash for linux-x64.';Edit={$script:release.Files+=$script:release.Files[0]}}
    ) {
        & $Edit
        & $script:write
        {Update-DotNetCiLock -WorkspaceRoot $root -PlanOnly -Confirm:$false}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects <Case> in the development lock' -ForEach @(
        @{Case='an unknown schema';Error='Invalid development lock schema.';Edit={$script:dev.SchemaVersion=2}}
        @{Case='a duplicate Windows RID';Error='Unsupported or duplicate Windows SDK RID.';Edit={$script:dev.WindowsSdks[1].Rid='win-x64'}}
        @{Case='a missing Windows architecture';Error='Both Windows SDK architectures are required.';Edit={$script:dev.WindowsSdks=@($script:dev.WindowsSdks[0])}}
    ) {
        & $Edit
        & $script:write
        {Update-DotNetCiLock -WorkspaceRoot $root -IncludeDevelopmentLock -PlanOnly -Confirm:$false}|Should -Throw -ExpectedMessage $Error
    }

    It 'rejects a lock with a duplicate JSON property instead of losing one' {
        & $script:write
        $path=[IO.Path]::Combine($root,'build','ci-images.lock.json')
        [IO.File]::WriteAllText($path,[IO.File]::ReadAllText($path).Replace('"SchemaVersion": 2,','"SchemaVersion": 2, "SchemaVersion": 2,'))
        {Update-DotNetCiLock -WorkspaceRoot $root -PlanOnly -Confirm:$false}|Should -Throw -ExpectedMessage 'Duplicate lock JSON property.'
    }

    It 'refuses to replace a lock changed after planning' {
        & $script:write
        $plans=@(Update-DotNetCiLock -WorkspaceRoot $root -PlanOnly -Confirm:$false)
        [IO.File]::AppendAllText($plans[0].Path,' ')
        {& $script:locks {param($p) Write-DotNetLockPlans -Plans $p} $plans}|Should -Throw -ExpectedMessage 'Source changed after planning:*'
        @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($root,'build')) -Filter '*.bak-*')|Should -HaveCount 0
    }
}

Describe 'Get-DotNetRuntimeFrameworkPlan' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'rt-'+[guid]::NewGuid().ToString('N'))
        $script:project={param([string]$Relative,[string]$Xml) New-QuietTestFile ([IO.Path]::Combine($root,$Relative)) $Xml}
    }

    It 'compares an explicit target with the checkout ordinally on Linux' {
        $path=& $script:project 'src/L/L.csproj' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup></Project>'
        $plan=Invoke-QuietTestAsPlatform -Module $script:locks -Platform Linux -ScriptBlock {@(Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2' -Path $path)}
        {Invoke-QuietTestAsPlatform -Module $script:locks -Platform Linux -ScriptBlock {
            Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root.ToUpperInvariant() -Version '11.0.2' -Path $path
        }}|Should -Throw -ExpectedMessage 'Project target is outside the selected checkout.'
        @($plan)|Should -HaveCount 1
        $plan[0].Path|Should -BeExactly $path
    }

    It 'updates the pin of a single-target project and keeps the surrounding XML' {
        $path=& $script:project 'src/A/A.csproj' "<Project>`n  <!-- keep -->`n  <PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup>`n</Project>`n"
        $plan=@(Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2')
        $plan|Should -HaveCount 1
        $plan[0].Path|Should -BeExactly $path
        $plan[0].Changed|Should -BeTrue
        $plan[0].Text|Should -BeExactly "<Project>`n  <!-- keep -->`n  <PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.2</RuntimeFrameworkVersion></PropertyGroup>`n</Project>`n"
        $plan[0].Edits[0].Previous|Should -BeExactly '11.0.0'
    }

    It 'updates only the conditional pin of the selected framework in a multi-target project' {
        $xml="<Project><PropertyGroup><TargetFrameworks>net10.0;net11.0</TargetFrameworks></PropertyGroup><PropertyGroup Condition=`"'`$(TargetFramework)' == 'net10.0'`"><RuntimeFrameworkVersion>10.0.1</RuntimeFrameworkVersion></PropertyGroup><RuntimeFrameworkVersion Condition=`"'`$(TargetFramework)'=='net11.0'`">11.0.0</RuntimeFrameworkVersion></Project>"
        $null=& $script:project 'src/B/B.csproj' $xml
        $plan=@(Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.3')
        $plan[0].Text|Should -BeExactly $xml.Replace('>11.0.0<','>11.0.3<')
        $plan[0].Text|Should -Match '>10\.0\.1<'
    }

    It 'skips projects without a matching pin, build outputs and other frameworks' {
        $null=& $script:project 'src/C/C.csproj' '<Project><PropertyGroup><TargetFramework>net10.0</TargetFramework><RuntimeFrameworkVersion>10.0.1</RuntimeFrameworkVersion></PropertyGroup></Project>'
        $null=& $script:project 'src/C/obj/Generated.props' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup></Project>'
        $null=& $script:project 'src/C/bin/Copy.csproj' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup></Project>'
        $null=& $script:project 'src/C/notes.xml' '<Project><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></Project>'
        @(Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2')|Should -HaveCount 0
    }

    It 'skips every excluded tool or output directory' {
        foreach($name in '.git','.dotnet','bin','obj','lib','artifacts','.cache','.vs','.profilers'){
            $null=& $script:project "src/$name/P.csproj" '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup></Project>'
        }
        $kept=& $script:project 'src/kept/P.csproj' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup></Project>'
        @(Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2').Path|Should -Be @($kept)
    }

    It 'refuses a directory link met during discovery' {
        $null=& $script:project 'src/A.csproj' '<Project/>'
        $real=[IO.Path]::Combine($TestDrive,'real-'+[guid]::NewGuid().ToString('N'))
        $null=New-Item -ItemType Directory -Path $real
        $null=New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path ([IO.Path]::Combine($root,'src','Link')) -Target $real
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2'}|Should -Throw -ExpectedMessage 'Source project links are not followed.'
    }

    It 'refuses an explicit target that is a link' {
        $real=[IO.Path]::Combine($TestDrive,'real-'+[guid]::NewGuid().ToString('N'))
        $null=New-Item -ItemType Directory -Path $real
        $null=New-Item -ItemType Directory -Path $root
        $link=[IO.Path]::Combine($root,'J.csproj')
        $null=New-Item -ItemType $(if ($IsWindows) { 'Junction' } else { 'SymbolicLink' }) -Path $link -Target $real
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2' -Path $link}|Should -Throw -ExpectedMessage 'Source project links are not followed.'
    }

    It 'compares the checkout prefix without case on Windows' {
        $path=& $script:project 'K.csproj' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup></Project>'
        $plan=Invoke-QuietTestAsPlatform -Module $script:locks -Platform Windows -ScriptBlock {
            Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root.ToUpperInvariant() -Version '11.0.2' -Path $path
        }
        $plan.Path|Should -BeExactly $path
    }

    It 'strips a byte order mark and records a case-only prerelease edit' {
        $xml='<Project><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0-RC.1</RuntimeFrameworkVersion></Project>'
        $path=& $script:project 'Marked.csproj' $xml
        [IO.File]::WriteAllText($path,$xml,[Text.UTF8Encoding]::new($true))
        $plan=Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.0-rc.1' -Preleases
        $plan.Changed|Should -BeTrue
        $plan.Text|Should -BeExactly $xml.Replace('RC.1','rc.1')
    }

    It 'rejects a project that is not valid UTF-8' {
        $path=& $script:project 'U.csproj' '<Project/>'
        [IO.File]::WriteAllBytes($path,[byte[]](@([Text.Encoding]::ASCII.GetBytes('<Project>'))+@(0xFF)+@([Text.Encoding]::ASCII.GetBytes('</Project>'))))
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2'}|Should -Throw -ExpectedMessage '*Unable to translate bytes*'
    }

    It 'resolves explicit targets against the checkout above the module by default' {
        $absent=[IO.Path]::Combine($script:defaultRoot,'absent-'+[guid]::NewGuid().ToString('N')+'.props')
        $message=try{$null=Get-DotNetRuntimeFrameworkPlan -Version '11.0.2' -Path $absent -ErrorAction Stop;'no error'}catch{$_.Exception.Message}
        $message|Should -Not -BeLike 'Project target is outside*'
        $message|Should -Not -BeExactly 'no error'
    }

    It 'reports an unchanged plan for the current version' {
        $null=& $script:project 'D.props' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.2</RuntimeFrameworkVersion></PropertyGroup></Project>'
        $plan=@(Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2')
        $plan|Should -HaveCount 1
        $plan[0].Changed|Should -BeFalse
    }

    It 'requires AllowDowngrade to lower a pin' {
        $null=& $script:project 'E.csproj' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.5</RuntimeFrameworkVersion></PropertyGroup></Project>'
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2'}|Should -Throw -ExpectedMessage 'Runtime downgrade requires -AllowDowngrade.'
        (Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2' -AllowDowngrade).Text|Should -Match '>11\.0\.2<'
    }

    It 'rejects <Case>' -ForEach @(
        @{Case='a version of another framework';Version='10.0.2';Xml='<Project/>';Error='Runtime version/framework/prerelease policy mismatch.'}
        @{Case='an unconditional pin with a case-only framework mismatch';Version='11.0.2';Xml='<Project><TargetFramework>NET11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></Project>';Error='An unconditional runtime pin in a multi-target project is ambiguous.'}
        @{Case='a prerelease without Preleases';Version='11.0.0-rc.1';Xml='<Project/>';Error='Runtime version/framework/prerelease policy mismatch.'}
        @{Case='a condition with a trailing clause';Version='11.0.2';Xml="<Project><RuntimeFrameworkVersion Condition=`"'`$(TargetFramework)'=='net11.0' and 'a'=='b'`">11.0.0</RuntimeFrameworkVersion></Project>";Error='Ambiguous runtime property condition requires manual review.'}
        @{Case='an ambiguous condition';Version='11.0.2';Xml="<Project><RuntimeFrameworkVersion Condition=`"'`$(TargetFramework)' != 'net11.0'`">11.0.0</RuntimeFrameworkVersion></Project>";Error='Ambiguous runtime property condition requires manual review.'}
        @{Case='an unconditional pin in a multi-target project';Version='11.0.2';Xml='<Project><PropertyGroup><TargetFrameworks>net10.0;net11.0</TargetFrameworks><RuntimeFrameworkVersion>11.0.0</RuntimeFrameworkVersion></PropertyGroup></Project>';Error='An unconditional runtime pin in a multi-target project is ambiguous.'}
        @{Case='a self-closing pin';Version='11.0.2';Xml='<Project><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion /></Project>';Error='Runtime property XML form cannot be safely edited.'}
        @{Case='a DTD';Version='11.0.2';Xml='<!DOCTYPE Project [<!ENTITY v "11.0.0">]><Project><RuntimeFrameworkVersion>&v;</RuntimeFrameworkVersion></Project>';Error='*DTD*'}
    ) {
        $null=& $script:project 'F.csproj' $Xml
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version $Version}|Should -Throw -ExpectedMessage $Error
    }

    It 'accepts a prerelease with Preleases' {
        $null=& $script:project 'G.csproj' '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0-preview.7</RuntimeFrameworkVersion></PropertyGroup></Project>'
        (Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.0-rc.1' -Preleases).Text|Should -Match '>11\.0\.0-rc\.1<'
    }

    It 'rejects explicit targets outside the checkout or of another type' {
        $null=& $script:project 'H.csproj' '<Project/>'
        $outside=New-QuietTestFile ([IO.Path]::Combine($TestDrive,'outside-'+[guid]::NewGuid().ToString('N'),'X.csproj')) '<Project/>'
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2' -Path $outside}|Should -Throw -ExpectedMessage 'Project target is outside the selected checkout.'
        $sibling=New-QuietTestFile ($root+'-sibling'+[IO.Path]::DirectorySeparatorChar+'Y.csproj') '<Project/>'
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2' -Path $sibling}|Should -Throw -ExpectedMessage 'Project target is outside the selected checkout.'
        $other=& $script:project 'Z.targets' '<Project/>'
        {Get-DotNetRuntimeFrameworkPlan -WorkspaceRoot $root -Version '11.0.2' -Path $other}|Should -Throw -ExpectedMessage 'Runtime targets must be .csproj or .props files.'
    }
}

Describe 'Update-DotNetRuntimeFrameworkVersion' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'urt-'+[guid]::NewGuid().ToString('N'))
        $null=New-QuietTestFile ([IO.Path]::Combine($root,'global.json')) '{"sdk":{"version":"11.0.100"}}'
        $project=New-QuietTestFile ([IO.Path]::Combine($root,'src','A.csproj')) '<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>10.9.9</RuntimeFrameworkVersion></PropertyGroup></Project>'
        [IO.File]::WriteAllText($project,'<Project><PropertyGroup><TargetFramework>net11.0</TargetFramework><RuntimeFrameworkVersion>11.0.0-rc.2</RuntimeFrameworkVersion></PropertyGroup></Project>')
        Mock Get-DotNetSdkRelease -ModuleName DotNetLocks {[pscustomobject]@{Version='11.0.100';RuntimeVersion='11.0.0'}}
        Mock Get-DotNetRuntimeRelease -ModuleName DotNetLocks {param($Version) [pscustomobject]@{Version=$Version}}
    }

    It 'resolves the runtime paired with the global.json SDK when no version is given' {
        $plan=Update-DotNetRuntimeFrameworkVersion -WorkspaceRoot $root -PlanOnly -Confirm:$false
        $plan.Text|Should -Match '>11\.0\.0<'
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter {$Channel -ceq '11.0' -and $Version -ceq '11.0.100'}
        Should -Invoke Get-DotNetSdkRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter $script:declined
        Should -Invoke Get-DotNetRuntimeRelease -ModuleName DotNetLocks -Exactly 0
    }

    It 'previews the operation on the checkout above the module by default' {
        $text=& $script:whatIfText {Update-DotNetRuntimeFrameworkVersion -Version '11.0.2' -WhatIf}
        $text|Should -Match ([regex]::Escape('"Resolve and update net11.0 runtime properties with backups" on target "'+$script:defaultRoot+'"'))
    }

    It 'requires published metadata for an explicit runtime version' {
        Mock Get-DotNetRuntimeRelease -ModuleName DotNetLocks {[pscustomobject]@{Version='11.0.1'}}
        {Update-DotNetRuntimeFrameworkVersion -WorkspaceRoot $root -Version '11.0.2' -PlanOnly -Confirm:$false}|Should -Throw -ExpectedMessage 'Runtime metadata did not resolve the exact requested version.'
    }

    It 'rejects a published prerelease differing only in case' {
        Mock Get-DotNetRuntimeRelease -ModuleName DotNetLocks {[pscustomobject]@{Version='11.0.0-RC.3'}}
        {Update-DotNetRuntimeFrameworkVersion -WorkspaceRoot $root -Version '11.0.0-rc.3' -Preleases -PlanOnly -Confirm:$false}|Should -Throw -ExpectedMessage 'Runtime metadata did not resolve the exact requested version.'
    }

    It 'writes the pin with a backup of the original bytes' {
        $original=[IO.File]::ReadAllBytes($project)
        $result=Update-DotNetRuntimeFrameworkVersion -WorkspaceRoot $root -Version '11.0.2' -Confirm:$false
        $result.Status|Should -BeExactly 'Updated'
        Should -Invoke Get-DotNetRuntimeRelease -ModuleName DotNetLocks -Exactly 1 -ParameterFilter $script:declined
        [IO.File]::ReadAllText($project)|Should -Match '>11\.0\.2<'
        [IO.File]::ReadAllBytes($result.BackupPath)|Should -Be $original
    }

    It 'fails when no unambiguous pin matches' {
        {Update-DotNetRuntimeFrameworkVersion -WorkspaceRoot $root -Framework 'net12.0' -Version '12.0.0' -PlanOnly -Confirm:$false}|Should -Throw -ExpectedMessage 'No unambiguous matching runtime property was found.'
    }

    It 'changes nothing and queries nothing under WhatIf' {
        $before=[IO.File]::ReadAllText($project)
        Update-DotNetRuntimeFrameworkVersion -WorkspaceRoot $root -Version '11.0.2' -WhatIf|Should -BeNullOrEmpty
        [IO.File]::ReadAllText($project)|Should -BeExactly $before
        Should -Invoke Get-DotNetRuntimeRelease -ModuleName DotNetLocks -Exactly 0
    }
}
