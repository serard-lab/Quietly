#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'WorkspacePublication'
    # ShouldProcess writes its preview to the host only: a transcript keeps the text.
    $script:whatIfText={
        param([scriptblock]$Action)
        $transcript=[IO.Path]::Combine($TestDrive,'whatif-'+[guid]::NewGuid().ToString('N')+'.txt')
        $null=Start-Transcript -LiteralPath $transcript
        try{$null=& $Action}finally{$null=Stop-Transcript}
        [IO.File]::ReadAllText($transcript)
    }
}

Describe 'Invoke-WorkspacePublication' {
    BeforeEach {
        $root=[IO.Path]::Combine($TestDrive,'ws-'+[guid]::NewGuid().ToString('N'))
        $output=[IO.Path]::Combine($root,'lib','engine')
        $null=New-QuietTestFile ([IO.Path]::Combine($output,'Engine.dll')) 'old engine'
        $null=New-QuietTestFile ([IO.Path]::Combine($output,'win-x64','Engine.dll')) 'other RID slot'
        $script:published=[ordered]@{'Engine.dll'='new engine';'Engine.deps.json'='deps';'runtimes/linux-x64/native.so'='native'}
        $script:nativeCalls=[Collections.Generic.List[object]]::new()
        Mock Invoke-WorkspaceNative -ModuleName WorkspacePublication {
            param($FilePath,$Arguments,$WorkingDirectory)
            $script:nativeCalls.Add([pscustomobject]@{FilePath=$FilePath;Arguments=@($Arguments);WorkingDirectory=$WorkingDirectory})
            $staging=$Arguments[[Array]::IndexOf($Arguments,'-o')+1]
            foreach($entry in $script:published.GetEnumerator()){
                $path=[IO.Path]::Combine($staging,$entry.Key)
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                [IO.File]::WriteAllText($path,$entry.Value)
            }
            [pscustomobject]@{ExitCode=0}
        }
        $script:arguments={param([string]$Output=$output) @('publish','src/Engine.csproj','-c','Release','-o',$Output,'--no-build')}
        $script:read={param([string]$Relative) [IO.File]::ReadAllText([IO.Path]::Combine($output,$Relative))}
    }

    It 'publishes into a fresh directory, then replaces only the published files' {
        $result=Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false
        $result.ExitCode|Should -Be 0
        & $script:read 'Engine.dll'|Should -BeExactly 'new engine'
        & $script:read 'runtimes/linux-x64/native.so'|Should -BeExactly 'native'
        & $script:read 'win-x64/Engine.dll'|Should -BeExactly 'other RID slot'
        @(Get-ChildItem -LiteralPath $output -Force -Directory|Where-Object Name -like '.quiet-*')|Should -HaveCount 0
        $call=$script:nativeCalls[0]
        $call.FilePath|Should -BeExactly 'dotnet'
        $call.WorkingDirectory|Should -BeExactly $root
        $call.Arguments[5]|Should -Match '[\\/]\.quiet-publish-[0-9a-f]{32}$'
        $call.Arguments[0..4]|Should -Be @('publish','src/Engine.csproj','-c','Release','-o')
    }

    It 'replaces a file inside a nested directory that already exists, and keeps its neighbours' {
        $null=New-QuietTestFile ([IO.Path]::Combine($output,'runtimes','linux-x64','native.so')) 'old native'
        $null=New-QuietTestFile ([IO.Path]::Combine($output,'runtimes','linux-x64','other.so')) 'unrelated'
        $null=Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false
        & $script:read 'runtimes/linux-x64/native.so'|Should -BeExactly 'native'
        & $script:read 'runtimes/linux-x64/other.so'|Should -BeExactly 'unrelated'
    }

    It 'replaces a file another process maps, which keeps reading the previous bytes' {
        # Windows lets a loaded image be renamed or deleted but never overwritten: model it with Read and Delete sharing.
        $path=[IO.Path]::Combine($output,'Engine.dll')
        $handle=[IO.File]::Open($path,[IO.FileMode]::Open,[IO.FileAccess]::Read,([IO.FileShare]::Read -bor [IO.FileShare]::Delete))
        try{
            $null=Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false -WarningAction SilentlyContinue
            & $script:read 'Engine.dll'|Should -BeExactly 'new engine'
            $reader=[IO.StreamReader]::new($handle,[Text.Encoding]::UTF8,$false,1024,$true)
            try{$reader.ReadToEnd()|Should -BeExactly 'old engine'}finally{$reader.Dispose()}
        }finally{$handle.Dispose()}
    }

    It 'restores every previous file when a replacement fails' {
        # A directory where a published file must go makes its move fail after earlier files were installed.
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($output,'runtimes','linux-x64','native.so'))
        {Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false}|Should -Throw
        & $script:read 'Engine.dll'|Should -BeExactly 'old engine'
        Test-Path -LiteralPath ([IO.Path]::Combine($output,'Engine.deps.json'))|Should -BeFalse
        @(Get-ChildItem -LiteralPath $output -Force -Directory|Where-Object Name -like '.quiet-*')|Should -HaveCount 0
    }

    It 'keeps the current distribution when the native publication fails or publishes nothing' {
        Mock Invoke-WorkspaceNative -ModuleName WorkspacePublication {throw 'WorkspaceNativeFailed: dotnet'}
        {Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'WorkspaceNativeFailed: dotnet'
        & $script:read 'Engine.dll'|Should -BeExactly 'old engine'
        $script:published=[ordered]@{}
        Mock Invoke-WorkspaceNative -ModuleName WorkspacePublication {[pscustomobject]@{ExitCode=0}}
        {Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'WorkspacePublicationEmpty'
        & $script:read 'Engine.dll'|Should -BeExactly 'old engine'
        @(Get-ChildItem -LiteralPath $output -Force -Directory|Where-Object Name -like '.quiet-*')|Should -HaveCount 0
    }

    It 'rejects <Case> before any effect' -ForEach @(
        @{Case='another dotnet verb';Arguments={@('build','-o',$output)};Error='WorkspacePublicationArgumentsInvalid'}
        @{Case='the verb in another case';Arguments={@('Publish','-o',$output)};Error='WorkspacePublicationArgumentsInvalid'}
        @{Case='the parent of the workspace';Arguments={@('publish','-o',[IO.Path]::GetDirectoryName($root))};Error='WorkspacePublicationOutsideWorkspace'}
        @{Case='a missing output';Arguments={@('publish','x.csproj')};Error='WorkspacePublicationArgumentsInvalid'}
        @{Case='an output option without value';Arguments={@('publish','-o')};Error='WorkspacePublicationArgumentsInvalid'}
        @{Case='two outputs';Arguments={@('publish','-o',$output,'-o',$output)};Error='WorkspacePublicationArgumentsInvalid'}
        @{Case='a relative output';Arguments={@('publish','-o','lib/engine')};Error='WorkspacePublicationOutputNotAbsolute'}
        @{Case='the workspace itself';Arguments={@('publish','-o',$root)};Error='WorkspacePublicationOutsideWorkspace'}
        @{Case='a sibling directory';Arguments={@('publish','-o',($root+'-other'))};Error='WorkspacePublicationOutsideWorkspace'}
        @{Case='an escaping output';Arguments={@('publish','-o',[IO.Path]::Combine($root,'..','elsewhere'))};Error='WorkspacePublicationOutsideWorkspace'}
    ) {
        {Invoke-WorkspacePublication -Arguments (& $Arguments) -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage $Error
        Should -Invoke Invoke-WorkspaceNative -ModuleName WorkspacePublication -Exactly 0
    }

    It 'passes another option that differs from the output option by case only' {
        $null=Invoke-WorkspacePublication -Arguments @('publish','-O','other','-o',$output) -WorkspaceRoot $root -Confirm:$false
        $script:nativeCalls[0].Arguments[0..3]|Should -Be @('publish','-O','other','-o')
        & $script:read 'Engine.dll'|Should -BeExactly 'new engine'
    }

    It 'keeps the error of a native publication that removed its own output, without any warning' {
        Mock Invoke-WorkspaceNative -ModuleName WorkspacePublication {
            param($FilePath,$Arguments,$WorkingDirectory)
            [IO.Directory]::Delete($Arguments[[Array]::IndexOf($Arguments,'-o')+1],$true)
            throw 'WorkspaceNativeFailed: dotnet'
        }
        $failure=$null
        try{$null=Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue}catch{$failure=$_}
        $failure.Exception.Message|Should -BeExactly 'WorkspaceNativeFailed: dotnet'
        @($warnings)|Should -HaveCount 0
        & $script:read 'Engine.dll'|Should -BeExactly 'old engine'
    }

    It 'names the backup it keeps when a previous file cannot be put back' {
        # The path of the second file is read after the first one was replaced: reading it takes the backup away.
        Mock Get-ChildItem -ModuleName WorkspacePublication {
            $staging=[string]$LiteralPath
            $backup=[IO.Path]::Combine([IO.Path]::GetDirectoryName($staging),[IO.Path]::GetFileName($staging).Replace('.quiet-publish-','.quiet-previous-'))
            [pscustomobject]@{FullName=[IO.Path]::Combine($staging,'Engine.dll')}
            [pscustomobject]@{Source=[IO.Path]::Combine($staging,'runtimes/linux-x64/native.so');Previous=[IO.Path]::Combine($backup,'Engine.dll')}|
                Add-Member -MemberType ScriptProperty -Name FullName -Value {if([IO.File]::Exists($this.Previous)){[IO.File]::Delete($this.Previous)};$this.Source} -PassThru
        }
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($output,'runtimes','linux-x64','native.so'))
        $failure=$null
        try{$null=Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue}catch{$failure=$_}
        $backup=@([IO.Directory]::GetDirectories($output,'.quiet-previous-*'))
        $backup|Should -HaveCount 1
        $failure.Exception.Message|Should -BeLike ('WorkspacePublicationRollbackFailed: previous files retained at '+$backup[0]+'; ?*')
        @($warnings)|Should -HaveCount 0
        @([IO.Directory]::GetDirectories($output,'.quiet-publish-*'))|Should -HaveCount 0
    }

    It 'refuses an output reached through a directory link' {
        $target=[IO.Path]::Combine($TestDrive,'target-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($target)
        $null=New-Item -ItemType $(if($IsWindows){'Junction'}else{'SymbolicLink'}) -Path ([IO.Path]::Combine($root,'linked')) -Target $target
        {Invoke-WorkspacePublication -Arguments (& $script:arguments ([IO.Path]::Combine($root,'linked','engine'))) -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'WorkspacePublicationLinkedDirectory'
        Should -Invoke Invoke-WorkspaceNative -ModuleName WorkspacePublication -Exactly 0
    }

    It 'refuses a published file below a linked directory of the output and restores the earlier files' {
        $target=[IO.Path]::Combine($TestDrive,'runtimes-'+[guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($target)
        $link=[IO.Path]::Combine($output,'runtimes')
        if($IsWindows){$null=New-Item -ItemType Junction -Path $link -Target $target}else{$null=New-Item -ItemType SymbolicLink -Path $link -Target $target}
        {Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'WorkspacePublicationLinkedDirectory'
        & $script:read 'Engine.dll'|Should -BeExactly 'old engine'
        @([IO.Directory]::GetFileSystemEntries($target))|Should -HaveCount 0
    }

    It 'reports a rollback that cannot remove an installed file and keeps the backup' -Skip:(!$IsWindows) {
        # A read-only installed file cannot be deleted on Windows, so the rollback after the failing move stops.
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($output,'runtimes','linux-x64','native.so'))
        $installed=[IO.Path]::Combine($output,'Engine.dll')
        Mock Invoke-WorkspaceNative -ModuleName WorkspacePublication {
            param($FilePath,$Arguments,$WorkingDirectory)
            $staging=$Arguments[[Array]::IndexOf($Arguments,'-o')+1]
            foreach($entry in $script:published.GetEnumerator()){
                $path=[IO.Path]::Combine($staging,$entry.Key)
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                [IO.File]::WriteAllText($path,$entry.Value)
            }
            [IO.File]::SetAttributes([IO.Path]::Combine($staging,'Engine.dll'),[IO.FileAttributes]::ReadOnly)
            [pscustomobject]@{ExitCode=0}
        }
        try{
            {Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false}|Should -Throw -ExpectedMessage 'WorkspacePublicationRollbackFailed: previous files retained at *'
            $backup=@(Get-ChildItem -LiteralPath $output -Force -Directory|Where-Object Name -like '.quiet-previous-*')
            $backup|Should -HaveCount 1
            [IO.File]::ReadAllText([IO.Path]::Combine($backup[0].FullName,'Engine.dll'))|Should -BeExactly 'old engine'
        }finally{[IO.File]::SetAttributes($installed,[IO.FileAttributes]::Normal)}
    }

    It 'warns and keeps the backup when a previous file cannot be removed after publishing' -Skip:(!$IsWindows) {
        # A read-only previous file stands for an assembly still mapped by a running session.
        $previous=[IO.Path]::Combine($output,'Engine.dll')
        [IO.File]::SetAttributes($previous,[IO.FileAttributes]::ReadOnly)
        try{
            $null=Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue
            & $script:read 'Engine.dll'|Should -BeExactly 'new engine'
            @($warnings)|Should -HaveCount 1
            [string]$warnings[0]|Should -BeLike 'Published distribution; previous files still in use are retained at *.quiet-previous-*'
        }finally{
            foreach($file in Get-ChildItem -LiteralPath $output -Force -Recurse -File){[IO.File]::SetAttributes($file.FullName,[IO.FileAttributes]::Normal)}
        }
    }

    It 'warns with the restored state when a previous file cannot be removed after a rollback' -Skip:(!$IsWindows) {
        # The rollback moves the read-only previous file back; a second read-only file stays in the backup.
        [void][IO.Directory]::CreateDirectory([IO.Path]::Combine($output,'runtimes','linux-x64','native.so'))
        $null=New-QuietTestFile ([IO.Path]::Combine($output,'Engine.deps.json')) 'old deps'
        Mock Invoke-WorkspaceNative -ModuleName WorkspacePublication {
            param($FilePath,$Arguments,$WorkingDirectory)
            $staging=$Arguments[[Array]::IndexOf($Arguments,'-o')+1]
            foreach($entry in $script:published.GetEnumerator()){
                $path=[IO.Path]::Combine($staging,$entry.Key)
                [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
                [IO.File]::WriteAllText($path,$entry.Value)
            }
            # A leftover the rollback does not own keeps the backup directory busy.
            $backup=[IO.Path]::Combine([IO.Path]::GetDirectoryName($staging),'.quiet-previous-'+([IO.Path]::GetFileName($staging)).Substring(15))
            $null=New-Item -ItemType Directory -Path $backup -Force
            $held=[IO.Path]::Combine($backup,'held.txt');[IO.File]::WriteAllText($held,'held')
            [IO.File]::SetAttributes($held,[IO.FileAttributes]::ReadOnly)
            [pscustomobject]@{ExitCode=0}
        }
        try{
            $failure=$null
            try{$null=Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -Confirm:$false -WarningVariable warnings -WarningAction SilentlyContinue}catch{$failure=$_}
            $failure|Should -Not -BeNullOrEmpty
            & $script:read 'Engine.dll'|Should -BeExactly 'old engine'
            @($warnings)|Should -HaveCount 1
            [string]$warnings[0]|Should -BeLike 'Restored distribution; previous files still in use are retained at *'
        }finally{
            foreach($file in Get-ChildItem -LiteralPath $output -Force -Recurse -File){[IO.File]::SetAttributes($file.FullName,[IO.FileAttributes]::Normal)}
        }
    }

    It 'publishes nothing under WhatIf' {
        & $script:whatIfText {Invoke-WorkspacePublication -Arguments (& $script:arguments) -WorkspaceRoot $root -WhatIf}|Should -Match 'Prepare and replace compiled distribution files'
        Should -Invoke Invoke-WorkspaceNative -ModuleName WorkspacePublication -Exactly 0
        & $script:read 'Engine.dll'|Should -BeExactly 'old engine'
        @(Get-ChildItem -LiteralPath $output -Force -Directory|Where-Object Name -like '.quiet-*')|Should -HaveCount 0
    }
}
