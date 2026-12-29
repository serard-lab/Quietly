#requires -Version 7.7
Set-StrictMode -Version Latest
function Get-QuietGitRedactionCases {
    <#
    .SYNOPSIS
    Creates workflows that read a repository under -Redact: Core masks the registered values before a Git parser reads them.
    .PARAMETER RootDirectory
    Owned disposable fixture root.
    .PARAMETER Environment
    Isolated Git configuration.
    #>
    param([string]$RootDirectory,[hashtable]$Environment)
    $factory=Get-Command New-QuietGitRepositoryFixture;$prepare=Get-Command Invoke-GitFixture
    $success=Get-Command Assert-QuietGitSuccess;$assert=Get-Command Assert-QuietEqual
    $utf8=[Text.UTF8Encoding]::new($false)
    # What a caller reads of a successful result, as one text to search. The data of a failed handler is not read this way: it can hold the handler's own state.
    $read={param($result) [pscustomobject]@{Data=$result.Data;Error=$result.Error;Summary=$result.Summary}|ConvertTo-Json -Depth 12 -Compress}
    $cases=[ordered]@{}
    $cases['redaction masks a file name and an author in status log diff and blame before a Git parser reads them']={
        $author='Zoe Kanary';$plain='k4nar1-file.txt';$accent='été k4nar1.txt'
        $environment=$Environment.Clone();$environment.GIT_AUTHOR_NAME=$author
        $path=& $factory $RootDirectory $environment
        foreach($name in $plain,$accent){[IO.File]::WriteAllText([IO.Path]::Combine($path,$name),"one`n",$utf8)}
        & $prepare $path @('add','--',$plain,$accent) $environment;& $prepare $path @('commit','-m','two named files') $environment
        foreach($name in $plain,$accent){[IO.File]::WriteAllText([IO.Path]::Combine($path,$name),"one`ntwo`n",$utf8)}
        $values=[ordered]@{$plain='file';$accent='accent';$author='author'}
        $register={param($event,$runtime) if($event.Stream -ceq 'command'){foreach($value in $values.Keys){$runtime.Redact($value,$values[$value])}}}.GetNewClosure()
        $hidden={
            param([string]$Where,[string]$Text)
            foreach($value in $values.Keys){if($Text.Contains($value,[StringComparison]::Ordinal)){throw "The redacted $($values[$value]) is shown in $Where."}}
            # Quoted in octal, the accented name is another form of the value, which a parser would decode back.
            if($Text.Contains('\303',[StringComparison]::Ordinal)){throw "A quoted form of the redacted path is shown in $Where."}
        }.GetNewClosure()
        $log=[IO.Path]::Combine($RootDirectory,'redaction-'+[guid]::NewGuid().ToString('N').Substring(0,8)+'.log')
        $status=quiet -AsObject -Redact $register -LogFile $log -WorkingDirectory $path -Environment $environment git status
        & $success $status;& $hidden 'git status' (& $read $status)
        & $assert (@($status.Data.Entries.Path|Sort-Object) -join ',') '[REDACTED:accent],[REDACTED:file]'
        # The log holds the machine format the handler asked Git for, masked the same way.
        $logged=[IO.File]::ReadAllText($log)
        & $hidden 'the log of git status' $logged
        if(!$logged.Contains('[REDACTED:file]',[StringComparison]::Ordinal)){throw 'The log of a redacted git status holds no masked path.'}
        $history=quiet -AsObject -Redact $register -WorkingDirectory $path -Environment $environment git log -n 1
        & $success $history;& $hidden 'git log' (& $read $history)
        & $assert $history.Data.Commits[0].Author.Name '[REDACTED:author]'
        & $assert $history.Redaction.Labels['author'] 1
        # Core frames the byte records the handler asked for, so the callback reads each field of the history:
        # a value it meets there, and knew nothing of on the command line, is masked before the parser reads the field.
        $met={param($event,$runtime) if($event.Stream -ceq 'stdout' -and $event.Text -ceq $author){$runtime.Redact($author,'met')}}.GetNewClosure()
        $fields=quiet -AsObject -Redact $met -WorkingDirectory $path -Environment $environment git log -n 1
        & $success $fields
        & $assert $fields.Data.Commits[0].Author.Name '[REDACTED:met]'
        if($fields.Redaction.Records -lt 3){throw "The redaction callback read $($fields.Redaction.Records) records of a history: it must read the command line and each field."}
        $patch=quiet -AsObject -Redact $register -WorkingDirectory $path -Environment $environment git diff
        & $success $patch;& $hidden 'git diff' (& $read $patch)
        # Git ends the label of a name that holds a space with a tab, which the handler keeps.
        & $assert (@($patch.Data.Files.NewLabel|ForEach-Object {$_.TrimEnd("`t")}|Sort-Object) -join ',') 'b/[REDACTED:accent],b/[REDACTED:file]'
        foreach($name in $plain,$accent){
            $blame=quiet -AsObject -Redact $register -WorkingDirectory $path -Environment $environment git blame -- $name
            & $success $blame;& $hidden "git blame of the $($values[$name])" (& $read $blame)
            & $assert $blame.Data.Lines[0].Path ('[REDACTED:'+$values[$name]+']')
            & $assert $blame.Data.Lines[0].Metadata.author '[REDACTED:author]'
        }
        # Without a redaction the same handler shows the names: the masks above come from the redaction alone.
        $shown=quiet -AsObject -WorkingDirectory $path -Environment $environment git status
        & $success $shown
        & $assert (@($shown.Data.Entries.Path|Sort-Object) -join ',') (@($plain,$accent|Sort-Object) -join ',')
    }.GetNewClosure()
    $cases['redaction refuses an exact copy of a blob and a mask inside an object ID fails the parse']={
        $path=& $factory $RootDirectory $Environment
        $register={param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact('base','content')}}
        $refused=quiet -AsObject -Redact $register -WorkingDirectory $path -Environment $Environment git show HEAD:file.txt
        & $assert $refused.Outcome Failed
        & $assert (@($refused.Error|ForEach-Object {$_.Code+':'+$_.Message}) -join '; ') 'InvocationFailed:BlobArtifactRefusedUnderRedact: an exact copy of a blob cannot be redacted. Run git show without -Redact, or read the blob with -OnOutput.'
        if($null -ne $refused.Data){throw 'A refused copy of a blob returned data.'}
        # A callback of the caller takes the direct path and reads the blob redacted.
        $direct=quiet -AsObject -Redact $register -Data ([Collections.Generic.List[string]]::new()) -OnOutput {param($event,$runtime) if($event.Stream -ceq 'stdout'){$runtime.Data.Add($event.Text)}} -OnComplete {param($runtime) ,$runtime.Data.ToArray()} -WorkingDirectory $path -Environment $Environment git show HEAD:file.txt
        & $assert $direct.Outcome Success;& $assert (@($direct.Data) -join '|') '[REDACTED:content]'
        # Without a redaction the handler still writes the exact copy.
        $exact=quiet -AsObject -WorkingDirectory $path -Environment $Environment git show HEAD:file.txt
        & $success $exact
        try{& $assert ([IO.File]::ReadAllText($exact.Data.Artifact.Path)) "base`n"}finally{Remove-QuietGitArtifact -Artifact $exact.Data.Artifact}
        # A value that is part of an object ID is masked there too: the parser refuses the record, and the call fails where a wrong ID would mislead.
        $short=([string](quiet -AsObject -WorkingDirectory $path -Environment $Environment git rev-parse HEAD).Data.Records[0]).Substring(0,9)
        $inside={param($event,$runtime) if($event.Stream -ceq 'command'){$runtime.Redact($short,'id')}}.GetNewClosure()
        $masked=quiet -AsObject -Redact $inside -WorkingDirectory $path -Environment $Environment git log -n 1
        & $assert $masked.Outcome Failed;& $assert $masked.Completeness.Analysis $false
        $told=[pscustomobject]@{Error=$masked.Error;Issues=$masked.Execution.Issues}|ConvertTo-Json -Depth 6 -Compress
        if(!$told.Contains('MalformedLogObjectId',[StringComparison]::Ordinal) -or $told.Contains($short,[StringComparison]::Ordinal)){throw "A mask inside an object ID: $told"}
    }.GetNewClosure()
    $cases
}
