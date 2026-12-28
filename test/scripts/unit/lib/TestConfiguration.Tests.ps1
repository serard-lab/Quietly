#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'TestConfiguration'
    # A mutation sandbox holds the scripts and their tests only, so the support script is read from the checkout.
    $script:support=[IO.Path]::Combine((Get-QuietTestWorkspaceRoot),'src/Core/test/Quietly.Tests/Configuration.TestSupport.ps1')
}

Describe 'Initialize-QuietTestConfiguration' {
    BeforeEach {
        $previous=$env:QUIETLY_CONFIG_DIRECTORY
        $database=[IO.Path]::Combine($TestDrive,'run-'+[guid]::NewGuid().ToString('N'),'worker 1.db')
    }
    AfterEach {$env:QUIETLY_CONFIG_DIRECTORY=$previous}

    It 'writes a worker-owned configuration beside the database and selects it' {
        Initialize-QuietTestConfiguration -SupportPath $support -DatabasePath $database
        $directory=[IO.Path]::Combine((Split-Path $database -Parent),'config-worker 1')
        $env:QUIETLY_CONFIG_DIRECTORY|Should -BeExactly $directory
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'config.yaml'))
        $text|Should -BeExactly ("schemaVersion: 1`ntelemetry:`n  database: "+(ConvertTo-Json -InputObject $database -Compress)+"`n  enabled: true`nengine:`n  hosting: Auto`n")
    }

    It 'writes the hosting mode and a disabled telemetry flag' {
        Initialize-QuietTestConfiguration -SupportPath $support -DatabasePath $database -Hosting Process -Enabled $false
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($env:QUIETLY_CONFIG_DIRECTORY,'config.yaml'))
        $text|Should -Match '(?m)^  enabled: false$'
        $text|Should -Match '(?m)^  hosting: Process$'
    }

    It 'quotes a database path as a JSON string so YAML reads it literally' {
        $odd=[IO.Path]::Combine($TestDrive,"q-$([guid]::NewGuid().ToString('N'))","it's #db.db")
        Initialize-QuietTestConfiguration -SupportPath $support -DatabasePath $odd
        $line=([IO.File]::ReadAllText([IO.Path]::Combine($env:QUIETLY_CONFIG_DIRECTORY,'config.yaml')) -split "`n")[2]
        ($line -replace '^  database: ','')|ConvertFrom-Json|Should -BeExactly ([IO.Path]::GetFullPath($odd))
    }

    It 'writes the configuration without a byte order mark' {
        Initialize-QuietTestConfiguration -SupportPath $support -DatabasePath $database
        [IO.File]::ReadAllBytes([IO.Path]::Combine($env:QUIETLY_CONFIG_DIRECTORY,'config.yaml'))[0]|Should -Be ([byte][char]'s')
    }

    It 'defines the companion snapshot accessor' {
        $null=Remove-Item -LiteralPath Function:Get-QuietTestConfiguration -ErrorAction Ignore
        Initialize-QuietTestConfiguration -SupportPath $support -DatabasePath $database
        Get-Command Get-QuietTestConfiguration -ErrorAction SilentlyContinue|Should -Not -BeNullOrEmpty
    }

    It 'loads the support script of its own checkout by default' {
        $checkout=[IO.Path]::Combine($TestDrive,'checkout-'+[guid]::NewGuid().ToString('N'))
        $library=New-QuietTestFile ([IO.Path]::Combine($checkout,'scripts','lib','TestConfiguration.psm1')) ([IO.File]::ReadAllText((Get-Module TestConfiguration).Path))
        $supportDirectory=[IO.Path]::Combine($checkout,'src','Core','test','Quietly.Tests')
        $null=New-QuietTestFile ([IO.Path]::Combine($supportDirectory,'Configuration.TestSupport.ps1')) '[IO.File]::WriteAllText([IO.Path]::Combine($PSScriptRoot,"loaded.txt"),"loaded")'
        $copy=Import-Module $library -PassThru -Prefix Copied -DisableNameChecking -ErrorAction Stop
        try{
            Initialize-CopiedQuietTestConfiguration -DatabasePath $database
            [IO.Path]::Combine($supportDirectory,'loaded.txt')|Should -Exist
        }finally{Remove-Module -ModuleInfo $copy}
    }
}
