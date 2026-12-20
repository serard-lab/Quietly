#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name 'TestConfiguration'
}

Describe 'Initialize-QuietTestConfiguration' {
    BeforeEach {
        $previous=$env:QUIETCLI_CONFIG_DIRECTORY
        $database=[IO.Path]::Combine($TestDrive,'run-'+[guid]::NewGuid().ToString('N'),'worker 1.db')
    }
    AfterEach {$env:QUIETCLI_CONFIG_DIRECTORY=$previous}

    It 'writes a worker-owned configuration beside the database and selects it' {
        Initialize-QuietTestConfiguration -DatabasePath $database
        $directory=[IO.Path]::Combine((Split-Path $database -Parent),'config-worker 1')
        $env:QUIETCLI_CONFIG_DIRECTORY|Should -BeExactly $directory
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($directory,'config.yaml'))
        $text|Should -BeExactly ("schemaVersion: 1`ntelemetry:`n  database: "+(ConvertTo-Json -InputObject $database -Compress)+"`n  enabled: true`nengine:`n  hosting: Auto`n")
    }

    It 'writes the hosting mode and a disabled telemetry flag' {
        Initialize-QuietTestConfiguration -DatabasePath $database -Hosting Process -Enabled $false
        $text=[IO.File]::ReadAllText([IO.Path]::Combine($env:QUIETCLI_CONFIG_DIRECTORY,'config.yaml'))
        $text|Should -Match '(?m)^  enabled: false$'
        $text|Should -Match '(?m)^  hosting: Process$'
    }

    It 'quotes a database path as a JSON string so YAML reads it literally' {
        $odd=[IO.Path]::Combine($TestDrive,"q-$([guid]::NewGuid().ToString('N'))","it's #db.db")
        Initialize-QuietTestConfiguration -DatabasePath $odd
        $line=([IO.File]::ReadAllText([IO.Path]::Combine($env:QUIETCLI_CONFIG_DIRECTORY,'config.yaml')) -split "`n")[2]
        ($line -replace '^  database: ','')|ConvertFrom-Json|Should -BeExactly ([IO.Path]::GetFullPath($odd))
    }

    It 'defines the companion snapshot accessor' {
        Initialize-QuietTestConfiguration -DatabasePath $database
        Get-Command Get-QuietTestConfiguration -ErrorAction SilentlyContinue|Should -Not -BeNullOrEmpty
    }
}
