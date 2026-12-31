#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
  Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
  Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
  Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
  $versionLibrary = Import-QuietTestLibrary -Name ModuleVersion
  $seed = Get-QuietTestSeed
  $root = [IO.Path]::Combine($TestDrive,'workspace')
  $core = [IO.Path]::Combine($root,'Quietly','Quietly.psd1')
  $git = [IO.Path]::Combine($root,'Quietly.Git','Quietly.Git.psd1')
  $coreText = "@{ModuleVersion='1.2.3'; PrivateData=@{PSData=@{Prerelease='preview3'}}}"
  $gitText = "@{ModuleVersion='4.5.6'; RequiredModules=@('Quietly')}"
}
Describe 'Invoke-QuietScriptNewVersion' {
  BeforeEach {
    $null = New-QuietTestFile -Path $core -Text $coreText
    $null = New-QuietTestFile -Path $git -Text $gitText
  }
  It 'plans each current version independently without changing any bytes' {
    $before = (Get-FileHash -LiteralPath $core,$git).Hash
    $plan = @(Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Bump patch -WhatIf)
    $plan.PreviousVersion | Should -BeExactly @('1.2.3-preview3','4.5.6')
    $plan.Version | Should -BeExactly @('1.2.4','4.5.7')
    $plan.Changed | Should -Be @($true,$true)
    $plan.Updated | Should -Be @($false,$false)
    (Get-FileHash -LiteralPath $core,$git).Hash | Should -BeExactly $before
    @(Get-ChildItem -LiteralPath $root -Recurse -File).Count | Should -Be 2
  }
  It 'asks for the version when neither a version nor a bump is given, and changes no byte' {
    $before = (Get-FileHash -LiteralPath $core,$git).Hash
    { Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Confirm:$false } | Should -Throw -ErrorId 'MissingMandatoryParameter,Invoke-QuietScriptNewVersion'
    (Get-FileHash -LiteralPath $core,$git).Hash | Should -BeExactly $before
  }
  It 'deduplicates aliases and full names and applies only the selected version' {
    $plan = @(Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Version 2.0.0-preview3 -Module core,Quietly)
    $plan.Count | Should -Be 1
    $plan[0].Module | Should -BeExactly 'Quietly'
    $plan[0].ManifestPath | Should -BeExactly $core
    $plan[0].Changed | Should -BeTrue
    $plan[0].Updated | Should -BeTrue
    $manifest = Import-PowerShellDataFile -LiteralPath $core
    $manifest.ModuleVersion | Should -BeExactly '2.0.0'
    $manifest.PrivateData.PSData.Prerelease | Should -BeExactly 'preview3'
    [IO.File]::ReadAllText($git,[Text.Encoding]::UTF8) | Should -BeExactly $gitText
  }
  It 'leaves an exact version byte-for-byte intact without invoking the file updater' {
    Mock -ModuleName ModuleVersion -CommandName Update-QuietModuleVersionFiles -MockWith {
      throw 'ModuleVersionUnexpectedEmptyUpdate'
    }
    $plan = Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Version 1.2.3-preview3 -Module Core
    $plan.Changed | Should -BeFalse
    $plan.Updated | Should -BeFalse
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $coreText
  }
  It 'accepts patch zero and selects a case-insensitive full name by itself' {
    $null = New-QuietTestFile -Path $git -Text ($gitText.Replace('4.5.6','4.5.0'))
    $result = Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Bump PATCH -Module 'quietly.git'
    $result.Module | Should -BeExactly 'Quietly.Git'
    $result.Version | Should -BeExactly '4.5.1'
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $coreText
    [Convert]::ToHexString([IO.File]::ReadAllBytes($git)) |
      Should -BeExactly ([Convert]::ToHexString([Text.Encoding]::UTF8.GetBytes($gitText.Replace('4.5.6','4.5.1'))))
  }
  It 'selects all modules or one alias regardless of case' {
    @(Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module ALL -Bump patch -WhatIf).Count | Should -Be 2
    (Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module CORE -Bump patch -WhatIf).Module | Should -BeExactly 'Quietly'
  }

  It 'counts a prerelease case change as a manifest change' {
    $null = New-QuietTestFile -Path $core -Text ($coreText.Replace('preview3','PREVIEW3'))
    (Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module Core -Version 1.2.3-preview3 -WhatIf).Changed | Should -BeTrue
  }

  It 'starts or increments the preview counter for <Label>' -ForEach @(
    @{ Label = ''; Next = 'preview1' }
    @{ Label = 'preview'; Next = 'preview1' }
    @{ Label = 'PREVIEW'; Next = 'preview1' }
    @{ Label = 'preview3'; Next = 'preview4' }
    @{ Label = 'PREVIEW9'; Next = 'preview10' }
    @{ Label = 'preview2147483646'; Next = 'preview2147483647' }
  ) {
    $null = New-QuietTestFile -Path $core -Text ($coreText.Replace('preview3',$Label))
    $result = Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module Core -Bump preview
    $result.Version | Should -BeExactly "1.2.3-$Next"
    $result.Updated | Should -BeTrue
    $manifest = Import-PowerShellDataFile -LiteralPath $core
    $manifest.ModuleVersion | Should -BeExactly '1.2.3'
    $manifest.PrivateData.PSData.Prerelease | Should -BeExactly $Next
  }
  It 'increments preview counters independently and handles missing metadata' {
    $plan = @(Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Bump preview)
    $plan.Version | Should -BeExactly @('1.2.3-preview4','4.5.6-preview1')
    $data = Import-PowerShellDataFile -LiteralPath $git
    $data.ModuleVersion | Should -BeExactly '4.5.6'
    $data.PrivateData.PSData.Prerelease | Should -BeExactly 'preview1'
  }
  It 'rejects an invalid preview bump from <Label>' -ForEach @(
    @{ Label = 'rc1'; ErrorPrefix = 'ModuleVersionExpectedPreview' }
    @{ Label = 'preview-1'; ErrorPrefix = 'ModuleVersionExpectedPreview' }
    @{ Label = 'preview2147483647'; ErrorPrefix = 'ModuleVersionBumpOverflow' }
    @{ Label = 'preview2147483648'; ErrorPrefix = 'ModuleVersionBumpOverflow' }
  ) {
    $before = $coreText.Replace('preview3',$Label)
    $null = New-QuietTestFile -Path $core -Text $before
    { Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module Core -Bump preview } |
      Should -Throw -ExpectedMessage "${ErrorPrefix}:*"
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $before
  }
  It 'reports an unknown module even when All was also passed' {
    { Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Version 2.0.0 -Module All,Unknown } |
      Should -Throw -ExpectedMessage 'ModuleVersionUnknownModule: Unknown'
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $coreText
  }
  It 'rejects a workspace containing only test modules' {
    $testRoot = [IO.Path]::Combine($TestDrive,'test-only')
    $null = New-QuietTestFile -Path ([IO.Path]::Combine($testRoot,'Quietly.Tests','Quietly.Tests.psd1')) -Text $coreText
    { Invoke-QuietScriptNewVersion -WorkspaceRoot $testRoot -Version 2.0.0 } |
      Should -Throw -ExpectedMessage 'ModuleVersionNoBusinessModules'
  }
  It 'validates the full batch before editing the first manifest' -ForEach @(
    @{ Version = '4.5.2147483647'; ErrorPrefix = 'ModuleVersionBumpOverflow' }
    @{ Version = '4.5'; ErrorPrefix = 'ModuleVersionBumpRequiresThreeParts' }
    @{ Version = '4.5.6.0'; ErrorPrefix = 'ModuleVersionBumpRequiresThreeParts' }
    @{ Version = 'bad'; ErrorPrefix = 'ModuleVersionBumpRequiresThreeParts' }
  ) {
    $before = $gitText.Replace('4.5.6',$Version)
    $null = New-QuietTestFile -Path $git -Text $before
    { Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Bump patch } |
      Should -Throw -ExpectedMessage "${ErrorPrefix}:*"
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $coreText
    [IO.File]::ReadAllText($git,[Text.Encoding]::UTF8) | Should -BeExactly $before
  }
  It 'detects a case-only edit during manifest import' {
    Mock -ModuleName ModuleVersion -CommandName Import-PowerShellDataFile -MockWith {
      param($LiteralPath)
      $data = Microsoft.PowerShell.Utility\Import-PowerShellDataFile -LiteralPath $LiteralPath
      [IO.File]::WriteAllText($LiteralPath,[IO.File]::ReadAllText($LiteralPath).ToUpperInvariant())
      $data
    }
    { Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module Git -Bump patch -WhatIf } | Should -Throw -ExpectedMessage 'ModuleVersionManifestChanged:*'
  }

  It 'reports a manifest changed while its version is being read' {
    Mock -ModuleName ModuleVersion -CommandName Import-PowerShellDataFile -MockWith {
      param($LiteralPath)
      $data = Microsoft.PowerShell.Utility\Import-PowerShellDataFile -LiteralPath $LiteralPath
      [IO.File]::AppendAllText($LiteralPath,"`n# concurrent edit",[Text.UTF8Encoding]::new($false))
      $data
    }
    { Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module Git -Bump patch -WhatIf } |
      Should -Throw -ExpectedMessage 'ModuleVersionManifestChanged:*'
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $coreText
    [IO.File]::ReadAllText($git,[Text.Encoding]::UTF8) | Should -BeExactly "$gitText`n# concurrent edit"
  }
  It 'rejects invalid UTF-8 even inside a manifest comment' {
    $utf8 = [Text.UTF8Encoding]::new($false)
    $bytes = [System.Collections.Generic.List[byte]]::new()
    $bytes.AddRange($utf8.GetBytes("$gitText`n# invalid byte: "))
    $bytes.Add([byte]0xFF)
    $bytes.AddRange($utf8.GetBytes("`n"))
    $invalidBytes = $bytes.ToArray()

    [IO.File]::WriteAllBytes($git,$invalidBytes)

    Mock -ModuleName ModuleVersion -CommandName Get-QuietWorkspaceProjects -MockWith {
      param($WorkspaceRoot)

      [pscustomobject]@{
        IsTest = $false
        Suite = 'Git'
        Name = 'Quietly.Git'
        ManifestPath = [IO.Path]::Combine(
          $WorkspaceRoot,
          'Quietly.Git',
          'Quietly.Git.psd1'
        )
      }
    }

    Mock -ModuleName ModuleVersion -CommandName Import-PowerShellDataFile -MockWith {
      @{
        ModuleVersion = '4.5.6'
        RequiredModules = @('Quietly')
      }
    }

    $exception = $null
    try {
      Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module Git -Bump patch -WhatIf
    }
    catch {
      $exception = $_.Exception
    }

    $exception | Should -BeOfType ([System.Management.Automation.MethodInvocationException])
    $exception.InnerException | Should -BeOfType ([Text.DecoderFallbackException])
    [IO.File]::ReadAllBytes($git) | Should -BeExactly $invalidBytes
  }
  It 'increments the selected component and resets less significant components for generated versions' {
    $null = Invoke-QuietProperty -Name 'module-version-bump' -Seed $seed -Count 45 -Generator { param($random)
      @{ Major = $random.Next(0,100); Minor = $random.Next(1,100); Patch = $random.Next(1,100); Preview = $random.Next(1,10000) }
    } -Property { param($case)
      $numeric = "$($case.Major).$($case.Minor).$($case.Patch)"
      $label = "preview$($case.Preview)"
      $expected = @{
        Major = "$($case.Major + 1).0.0"
        Minor = "$($case.Major).$($case.Minor + 1).0"
        Patch = "$($case.Major).$($case.Minor).$($case.Patch + 1)"
        Preview = "$numeric-preview$($case.Preview + 1)"
      }
      foreach ($bump in $expected.Keys) {
        $result = & $versionLibrary {
          param($numeric,$label,$bump)
          Get-QuietBumpedModuleVersion -Version $numeric -Prerelease $label -Bump $bump
        } $numeric $label $bump
        if ($result -cne $expected[$bump]) { return $false }
      }
      return $true
    }
  }
  It 'rolls back an earlier replacement when Windows refuses a later one' -Skip:(!$IsWindows) {
    $lock = [IO.File]::Open($git,[IO.FileMode]::Open,[IO.FileAccess]::Read,[IO.FileShare]::Read)
    try {
      { Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Bump patch } | Should -Throw
    } finally { $lock.Dispose() }
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $coreText
    [IO.File]::ReadAllText($git,[Text.Encoding]::UTF8) | Should -BeExactly $gitText
    @(Get-ChildItem -LiteralPath $root -Recurse -File).Count | Should -Be 2
  }

  It 'uses the module repository root fallback when the workspace environment variable is absent' {
    $oldWorkspaceRoot = $env:QUIETLY_WORKSPACE_ROOT
    try {
      Remove-Item Env:QUIETLY_WORKSPACE_ROOT -ErrorAction SilentlyContinue
      # Two levels above the imported scripts/lib module: the checkout, or the copy a mutation slot imports from.
      $expectedRoot = [IO.Path]::GetFullPath([IO.Path]::Combine((Split-Path -Parent (Get-Module -Name ModuleVersion).Path), '..', '..'))
      Mock -ModuleName ModuleVersion -CommandName Get-QuietWorkspaceProjects -MockWith {
        param($WorkspaceRoot)
        throw "ObservedWorkspaceRoot=$WorkspaceRoot"
      }
      {
        Invoke-QuietScriptNewVersion -Module Core -Bump patch -WhatIf
      } | Should -Throw -ExpectedMessage "ObservedWorkspaceRoot=$expectedRoot"
    } finally {
      if ($null -eq $oldWorkspaceRoot) {
        Remove-Item Env:QUIETLY_WORKSPACE_ROOT -ErrorAction SilentlyContinue
      } else {
        $env:QUIETLY_WORKSPACE_ROOT = $oldWorkspaceRoot
      }
    }
  }

  It 'uses the workspace environment variable as the default root' {
    $oldWorkspaceRoot = $env:QUIETLY_WORKSPACE_ROOT
    try {
      $env:QUIETLY_WORKSPACE_ROOT = $root
      (@(Invoke-QuietScriptNewVersion -Module Core -Bump patch -WhatIf)).Module | Should -BeExactly @('Quietly')
    } finally {
      if ($null -eq $oldWorkspaceRoot) { Remove-Item Env:QUIETLY_WORKSPACE_ROOT -ErrorAction SilentlyContinue } else { $env:QUIETLY_WORKSPACE_ROOT = $oldWorkspaceRoot }
    }
  }

  It 'returns the exact planned module names and versions in WhatIf mode' {
    $plan = @(Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Bump patch -WhatIf)
    $plan.Module | Should -BeExactly @('Quietly','Quietly.Git')
    $plan.PreviousVersion | Should -BeExactly @('1.2.3-preview3','4.5.6')
    $plan.Version | Should -BeExactly @('1.2.4','4.5.7')
    $plan.Changed | Should -Be @($true,$true)
    $plan.Updated | Should -Be @($false,$false)
    [IO.File]::ReadAllText($core,[Text.Encoding]::UTF8) | Should -BeExactly $coreText
    [IO.File]::ReadAllText($git,[Text.Encoding]::UTF8) | Should -BeExactly $gitText
  }

  It 'asks to update the modules by naming every planned change' {
    # The WhatIf line goes to the host, so a child process prints it on its standard output.
    $command = "Import-Module '" + $versionLibrary.Path.Replace("'","''") + "' -DisableNameChecking -ErrorAction Stop; `$null = Invoke-QuietScriptNewVersion -WorkspaceRoot '" + $root.Replace("'","''") + "' -Bump patch -WhatIf"
    $output = @(& (Get-Process -Id $PID).Path -NoProfile -NonInteractive -Command $command)
    $LASTEXITCODE | Should -Be 0
    ($output -join "`n") | Should -BeExactly ('What if: Performing the operation "Update module versions (Quietly 1.2.3-preview3 -> 1.2.4, Quietly.Git 4.5.6 -> 4.5.7)" on target "' + $root + '".')
  }

  It 'stops at the manifest that cannot be parsed, which Import-PowerShellDataFile reports without throwing' {
    # Without the function's Stop preference the read would go on with no manifest and fail later, for another reason.
    # Discovery would reject the file first, under its own Stop preference: it returns the project as if the file had
    # changed after it was read, so the function's own read is the one that meets it.
    $null = New-QuietTestFile -Path $git -Text "@{ModuleVersion='4.5.6'"
    Mock -ModuleName ModuleVersion -CommandName Get-QuietWorkspaceProjects -MockWith {
      [pscustomobject]@{IsTest=$false;Suite='Git';Name='Quietly.Git';ManifestPath=$git}
    }
    $thrown = $null
    try { $null = Invoke-QuietScriptNewVersion -WorkspaceRoot $root -Module Git -Bump patch -WhatIf } catch { $thrown = $_ }
    $thrown | Should -Not -BeNullOrEmpty
    $thrown.FullyQualifiedErrorId | Should -BeLike 'CouldNotParseAsPowerShellDataFile,*'
    $thrown.ScriptStackTrace | Should -BeLike 'at Invoke-QuietScriptNewVersion,*'
    [IO.File]::ReadAllText($git,[Text.Encoding]::UTF8) | Should -BeExactly "@{ModuleVersion='4.5.6'"
  }
  It 'propagates a terminating error during workspace filtering' {
    Mock -ModuleName ModuleVersion -CommandName Get-QuietWorkspaceProjects -MockWith {
      [pscustomobject]@{
        IsTest = $false
        Suite = 'Git'
        Name = 'Quietly.Git'
        ManifestPath = $git
      }
    }

    Mock -ModuleName ModuleVersion -CommandName Where-Object -MockWith {
      throw "ModuleVersionFilteringFailure"
    }

    {
      Invoke-QuietScriptNewVersion `
        -WorkspaceRoot $root `
        -Module Git `
        -Bump patch `
        -WhatIf
    } | Should -Throw -ExpectedMessage '*ModuleVersionFilteringFailure*'
  }
}

Describe 'Get-QuietCoreDependencyPlan and Update-QuietCoreDependency' {
  BeforeEach {
    $tests = [IO.Path]::Combine($root,'Quietly.Tests','Quietly.Tests.psd1')
    $declared = "@{ModuleVersion='1.2.3'; REQUIREDMODULES=@('Other',@{ModuleName='Elsewhere';ModuleVersion='1.2.3'},@{modulename='QUIETLY';moduleversion=`"1.0.0`"}) # é`n}"
    $null = New-QuietTestFile -Path $core -Text $coreText
    $null = New-QuietTestFile -Path $git -Text $declared
    $null = New-QuietTestFile -Path $tests -Text "@{ModuleVersion='0.1.0';RequiredModules=@{ModuleName='Quietly';ModuleVersion='0.1.0'}}"
  }
  AfterEach { Remove-Item -LiteralPath $tests }

  It 'replaces only the Core minimum of the module selected as <Module>' -ForEach @(
    @{ Module = 'git' }
    @{ Module = 'quietly.git' }
  ) {
    $others = (Get-FileHash -LiteralPath $core,$tests).Hash
    $plan = Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module $Module -CoreVersion 1.2.3
    $plan.Module | Should -BeExactly 'Quietly.Git'
    $plan.ManifestPath | Should -BeExactly $git
    $plan.Requirement | Should -BeExactly 'Quietly 1.2.3'
    $plan.Changed | Should -BeTrue
    [IO.File]::ReadAllText($git) | Should -BeExactly $declared
    Update-QuietCoreDependency -Plan $plan
    [IO.File]::ReadAllText($git) | Should -BeExactly $declared.Replace('"1.0.0"',"'1.2.3'")
    (Get-FileHash -LiteralPath $core,$tests).Hash | Should -BeExactly $others
    @(Get-ChildItem -LiteralPath $root -Recurse -File).Count | Should -Be 3
  }

  It 'accepts a test companion by its full name and a version of zeros' {
    Update-QuietCoreDependency -Plan (Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Quietly.Tests -CoreVersion 0.0.0)
    [IO.File]::ReadAllText($tests) | Should -BeExactly "@{ModuleVersion='0.1.0';RequiredModules=@{ModuleName='Quietly';ModuleVersion='0.0.0'}}"
  }

  It 'plans no change for the minimum already declared' {
    (Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Quietly.Tests -CoreVersion 0.1.0).Changed | Should -BeFalse
  }

  It 'refuses to write over a manifest that changed after its plan' {
    $plan = Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Git -CoreVersion 1.2.0
    [IO.File]::AppendAllText($git,'# concurrent')
    { Update-QuietCoreDependency -Plan $plan } | Should -Throw -ExpectedMessage "ModuleVersionManifestChanged: $git"
    [IO.File]::ReadAllText($git) | Should -BeExactly ($declared + '# concurrent')
  }

  It 'refuses a manifest that is not valid UTF-8, when planned and when written' {
    $project = [pscustomobject]@{ Name = 'Quietly.Git'; Suite = 'Git'; ManifestPath = $git }
    $plan = Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Git -CoreVersion 1.2.0
    [IO.File]::WriteAllBytes($git,[byte[]](0x40,0x7B,0xC3,0x28,0x7D))
    { Update-QuietCoreDependency -Plan $plan } | Should -Throw -ExceptionType ([Management.Automation.MethodInvocationException])
    Mock Get-QuietWorkspaceProjects -ModuleName ModuleVersion { [pscustomobject]@{ Name = 'Quietly'; Suite = 'Core'; Manifest = @{ ModuleVersion = '1.2.3' } }; $project }
    { Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Git -CoreVersion 1.2.0 } | Should -Throw -ExceptionType ([Management.Automation.MethodInvocationException])
  }

  It 'rejects the version <Version>' -ForEach @(
    @{ Version = '1.2' }
    @{ Version = '1.2.3.4' }
    @{ Version = '1.2.3-preview1' }
    @{ Version = '01.2.3' }
    @{ Version = '1.2.2147483648' }
    @{ Version = "1.2.3`n" }
  ) {
    { Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Git -CoreVersion $Version } | Should -Throw -ExpectedMessage 'CoreDependencyVersionInvalid: *'
    [IO.File]::ReadAllText($git) | Should -BeExactly $declared
  }

  It 'refuses a minimum that the checkout itself does not reach' {
    { Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Git -CoreVersion 1.2.4 } | Should -Throw -ExpectedMessage 'CoreDependencyAboveCore: 1.2.4, Quietly is 1.2.3'
  }

  It 'refuses <Module>, which is not a module that depends on Core' -ForEach @(@{ Module = 'Core' }, @{ Module = 'Quietly' }, @{ Module = 'Unknown' }) {
    { Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module $Module -CoreVersion 1.0.0 } | Should -Throw -ExpectedMessage "CoreDependencyUnknownModule: $Module"
  }

  It 'refuses a workspace without Core' {
    $partial = [IO.Path]::Combine($TestDrive,'without-core')
    $null = New-QuietTestFile -Path ([IO.Path]::Combine($partial,'Quietly.Git','Quietly.Git.psd1')) -Text $declared
    { Get-QuietCoreDependencyPlan -WorkspaceRoot $partial -Module Git -CoreVersion 1.0.0 } | Should -Throw -ExpectedMessage 'CoreDependencyCoreMissing'
  }

  It 'refuses a manifest with <Case>' -ForEach @(
    @{ Case = 'no requirement'; Required = '' }
    @{ Case = 'a bare name'; Required = "RequiredModules=@('Quietly')" }
    @{ Case = 'an exact version'; Required = "RequiredModules=@(@{ModuleName='Quietly';RequiredVersion='1.0.0'})" }
    @{ Case = 'two minimums'; Required = "RequiredModules=@(@{ModuleName='Quietly';ModuleVersion='1.0.0'},@{ModuleName='Quietly';ModuleVersion='1.1.0'})" }
  ) {
    $text = "@{ModuleVersion='4.5.6';$Required}"
    $null = New-QuietTestFile -Path $git -Text $text
    { Get-QuietCoreDependencyPlan -WorkspaceRoot $root -Module Git -CoreVersion 1.2.0 } | Should -Throw -ExpectedMessage 'CoreDependencyNotDeclared: Quietly'
    [IO.File]::ReadAllText($git) | Should -BeExactly $text
  }

  It 'refuses the text <Text>, which is no manifest' -ForEach @(@{ Text = '' }, @{ Text = "'text'" }, @{ Text = "@{ModuleVersion='1.0.0'" }) {
    { & $versionLibrary { param($text) Get-QuietDependencyManifestText -Text $text -Name Quietly -Version 1.0.0 } $Text } | Should -Throw -ExpectedMessage 'CoreDependencyManifestInvalid'
  }

  It 'keeps every other character for generated manifests' {
    $null = Invoke-QuietProperty -Name 'core-dependency-edit' -Seed $seed -Count 60 -Generator { param($random)
      @{ Old = "$($random.Next(0,50)).$($random.Next(0,50)).$($random.Next(0,50))"; New = "$($random.Next(0,50)).$($random.Next(0,50)).$($random.Next(0,50))"; Pad = ' ' * $random.Next(0,5); Quote = @("'",'"')[$random.Next(0,2)] }
    } -Property { param($case)
      $before = "@{$($case.Pad)ModuleVersion='$($case.Old)';RequiredModules=@($($case.Pad)@{ModuleName='Quietly';ModuleVersion="
      $after = "$($case.Pad)});Description='$($case.Old)'}"
      $result = & $versionLibrary { param($text,$version) Get-QuietDependencyManifestText -Text $text -Name Quietly -Version $version } ($before + $case.Quote + $case.Old + $case.Quote + $after) $case.New
      $result -ceq ($before + "'" + $case.New + "'" + $after)
    }
  }
}

Describe 'Update-QuietModuleVersionFiles' {
  BeforeEach {
    $directory = [IO.Path]::Combine($TestDrive,'files-'+[guid]::NewGuid().ToString('N'))
    $first = New-QuietTestFile -Path ([IO.Path]::Combine($directory,'First.psd1')) -Text 'X'
    $second = New-QuietTestFile -Path ([IO.Path]::Combine($directory,'Second.psd1')) -Text 'S'
    $encoding = [Text.UTF8Encoding]::new($false,$true)
    $update = {param([object[]]$Changes) & $versionLibrary {param($c,$e) Update-QuietModuleVersionFiles -Changes $c -Encoding $e} $Changes $encoding}
    $change = {param($Path,$Original,$Updated) [pscustomobject]@{ManifestPath=$Path;OriginalText=$Original;UpdatedText=$Updated}}
  }

  It 'pairs unique temporary and recovery paths and removes both after commit' {
    $item = & $change $first 'X' 'Y'
    $stage = & $versionLibrary {param($c) New-QuietModuleVersionStage -Change $c} $item
    $stage.Temporary | Should -MatchExactly ('^'+[regex]::Escape($first)+'\.[0-9a-f]{32}\.tmp$')
    $stage.Backup | Should -BeExactly ([IO.Path]::ChangeExtension($stage.Temporary,'.bak'))
    & $update @($item)
    [IO.File]::ReadAllText($first) | Should -BeExactly 'Y'
    @([IO.Directory]::GetFiles($directory)).Count | Should -Be 2
  }

  It 'retains both originals with distinct paths if two rollbacks conflict' {
    $failure = { & $update @((& $change $first 'X' 'Y'), (& $change $first 'Y' 'Z'), (& $change $first 'Z' 'W'), (& $change $second 'other' 'T')) } | Should -Throw -PassThru
    $paths = ($failure.Exception.Message -split 'Original backups: ')[-1] -split ', '
    $paths | Should -HaveCount 2
    [IO.File]::ReadAllText($paths[0]) | Should -BeExactly 'X'
    [IO.File]::ReadAllText($paths[1]) | Should -BeExactly 'Y'
  }

  It 'refuses a manifest that no longer holds its planned original text' {
    { & $update @((& $change $first 'x' 'Y')) } | Should -Throw -ExpectedMessage "ModuleVersionManifestChanged: $first"
    [IO.File]::ReadAllText($first) | Should -BeExactly 'X'
    @([IO.Directory]::GetFiles($directory)).Count | Should -Be 2
  }

  It 'keeps the original backup of a replaced manifest that changed again before the rollback' {
    # The second change of First replaces the first one's text, so restoring the first change finds other bytes.
    $failure = { & $update @((& $change $first 'X' 'Y'), (& $change $first 'Y' 'y'), (& $change $second 'other' 'T')) } | Should -Throw -PassThru
    $failure.Exception.Message | Should -BeLike "ModuleVersionRollbackIncomplete: ModuleVersionManifestChanged: $second | Original backups: *First.psd1.*.bak"
    [IO.File]::ReadAllText($first) | Should -BeExactly 'Y'
    [IO.File]::ReadAllText($second) | Should -BeExactly 'S'
  }

  It 'uses the default permissions of a new file under the Windows policy' {
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($first,[IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserExecute) }
    Invoke-QuietTestAsPlatform -Module $versionLibrary -Platform Windows -ScriptBlock { & $update @((& $change $first 'X' 'Y')) }
    if (!$IsWindows) { ([IO.File]::GetUnixFileMode($first) -band [IO.UnixFileMode]::UserExecute) | Should -Be 0 }
    [IO.File]::ReadAllText($first) | Should -BeExactly 'Y'
  }

  It 'copies the manifest mode to the staged file on a Unix host' {
    if (!$IsWindows) { [IO.File]::SetUnixFileMode($first,[IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserExecute) }
    $failure = Invoke-QuietTestAsPlatform -Module $versionLibrary -Platform Linux -ScriptBlock {
      try { & $update @((& $change $first 'X' 'Y')); $null } catch { $_ }
    }
    if ($IsWindows) {
      $failure.Exception.GetBaseException() | Should -BeOfType ([PlatformNotSupportedException])
      [IO.File]::ReadAllText($first) | Should -BeExactly 'X'
      @([IO.Directory]::GetFiles($directory)).Count | Should -Be 2
    }
    else {
      $failure | Should -BeNullOrEmpty
      [IO.File]::GetUnixFileMode($first) | Should -Be ([IO.UnixFileMode]::UserRead -bor [IO.UnixFileMode]::UserExecute)
      [IO.File]::ReadAllText($first) | Should -BeExactly 'Y'
    }
  }
}

Describe 'Invoke-QuietModuleVersionFileRetry' {
  BeforeEach {
    $retry = {param([scriptblock]$Operation,[int]$Attempts) & $versionLibrary {param($o,$a) Invoke-QuietModuleVersionFileRetry -Operation $o -Attempts $a -DelayMilliseconds 0} $Operation $Attempts}
    $state = @{Runs = 0}
  }

  It 'waits once and twice the configured interval before a third attempt' {
    $script:waits = [Collections.Generic.List[int]]::new()
    Mock Start-Sleep -ModuleName ModuleVersion { $script:waits.Add($Milliseconds) }
    $operation = { $state.Runs++; if ($state.Runs -lt 3) { throw [IO.IOException]::new('held') }; 'done' }
    & $versionLibrary {param($o) Invoke-QuietModuleVersionFileRetry -Operation $o -Attempts 3 -DelayMilliseconds 20} $operation | Should -BeExactly 'done'
    $script:waits | Should -Be @(20,40)
  }

  It 'runs a held file operation again until it succeeds and returns its result' {
    $operation = { $state.Runs++; if ($state.Runs -lt 3) { [IO.File]::Open([IO.Path]::Combine($TestDrive,'missing','file.txt'),[IO.FileMode]::Open) }; 'done' }
    & $retry $operation 3 | Should -BeExactly 'done'
    $state.Runs | Should -Be 3
  }

  It 'retries a refused access like a held file' {
    $operation = { $state.Runs++; if ($state.Runs -lt 2) { throw [UnauthorizedAccessException]::new('held') }; 'done' }
    & $retry $operation 2 | Should -BeExactly 'done'
    $state.Runs | Should -Be 2
  }

  It 'raises the last file error once every attempt failed' {
    $operation = { $state.Runs++; throw [IO.IOException]::new('held ' + $state.Runs) }
    { & $retry $operation 3 } | Should -Throw -ExpectedMessage 'held 3'
    $state.Runs | Should -Be 3
  }

  It 'raises any other error at once' {
    $operation = { $state.Runs++; throw [InvalidOperationException]::new('broken') }
    { & $retry $operation 3 } | Should -Throw -ExpectedMessage 'broken'
    $state.Runs | Should -Be 1
  }
}
