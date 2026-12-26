#requires -Version 7.7
Set-StrictMode -Version Latest
#ScriptsImpact: AllScripts
# Repository text is UTF-8 with LF. .gitattributes normalizes what Git detects as text, but a file holding a lone
# carriage return is not detected as text and keeps it, so this reads every tracked file of the working tree. A file
# with a NUL byte, or that is not valid UTF-8, is binary and is not read as text.
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:root=Get-QuietTestWorkspaceRoot
    $listed=& git -C $script:root ls-files -z --cached
    if($LASTEXITCODE){throw 'LineEndingsGitListFailed'}
    $script:tracked=@(($listed -join '').Split([char]0,[StringSplitOptions]::RemoveEmptyEntries))
}

Describe 'Repository line endings' {
    It 'lists the tracked files of the checkout' {
        $script:tracked.Count|Should -BeGreaterThan 100
    }

    It 'keeps every tracked text file free of carriage returns' {
        $strict=[Text.UTF8Encoding]::new($false,$true)
        $offenders=[Collections.Generic.List[string]]::new()
        foreach($relative in $script:tracked){
            $path=[IO.Path]::Combine($script:root,$relative)
            if(![IO.File]::Exists($path)){continue}
            $bytes=[IO.File]::ReadAllBytes($path)
            if([Array]::IndexOf($bytes,[byte]0) -ge 0 -or [Array]::IndexOf($bytes,[byte]13) -lt 0){continue}
            try{$null=$strict.GetString($bytes)}catch [Text.DecoderFallbackException]{continue}
            $offenders.Add($relative)
        }
        $offenders|Should -BeNullOrEmpty -Because 'repository text uses LF; write a carriage return in a string as an escape'
    }
}
