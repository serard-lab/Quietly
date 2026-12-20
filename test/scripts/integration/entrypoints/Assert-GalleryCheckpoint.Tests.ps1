#requires -Version 7.7
# The publication checkpoint: a prepared preview stays publishable when the branch moves on, because only the qualified
# revision and the version recorded with the packages are compared. Damaged or malformed metadata is refused.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -Force -DisableNameChecking -ErrorAction Stop
    $script:entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Assert-GalleryCheckpoint.ps1')
    $script:revision='a'*40
    $script:version='0.2.0-preview00000042a0001'
    $script:newCase={
        param([hashtable]$Preview=@{SourceRevision=$script:revision;QualifiedRevision=$script:revision;Version=$script:version},[string]$PreviewText)
        $directory=[IO.Path]::Combine($TestDrive,'c-'+[guid]::NewGuid().ToString('N'))
        if(!$PreviewText){$PreviewText=ConvertTo-Json -InputObject $Preview -Compress}
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'preview.json')) $PreviewText
        $null=New-QuietTestFile ([IO.Path]::Combine($directory,'package-set.json')) (ConvertTo-Json -InputObject @{Version=$script:version} -Compress)
        $directory
    }
}

Describe 'Assert-GalleryCheckpoint.ps1' {
    It 'validates the checkpoint whatever the current branch head <Head>' -ForEach @(@{Head='0'*40},@{Head='b'*40},@{Head=''}) {
        $directory=& $script:newCase
        $saved=$env:GITHUB_SHA
        try{
            $env:GITHUB_SHA=$Head
            $result=& $script:entry -PackageDirectory $directory -QualifiedRevision $script:revision -Version $script:version
        }finally{$env:GITHUB_SHA=$saved}
        $result.State|Should -BeExactly 'CheckpointValidated'
        $result.QualifiedRevision|Should -BeExactly $script:revision
        $result.BranchHeadQueried|Should -BeFalse
        $result.Published|Should -BeFalse
    }

    It 'refuses a preview whose <Field> does not match' -ForEach @(
        @{Field='SourceRevision';Error='GalleryCheckpointRevisionMismatch'}
        @{Field='QualifiedRevision';Error='GalleryCheckpointRevisionMismatch'}
        @{Field='Version';Error='GalleryCheckpointVersionMismatch'}
    ) {
        $preview=@{SourceRevision=$script:revision;QualifiedRevision=$script:revision;Version=$script:version}
        $preview[$Field]='mismatch'
        $directory=& $script:newCase $preview
        {& $script:entry -PackageDirectory $directory -QualifiedRevision $script:revision -Version $script:version}|Should -Throw -ExpectedMessage $Error
    }

    It 'refuses the malformed preview <Text>' -ForEach @(@{Text='[]'},@{Text='[{},{}]'},@{Text='null'},@{Text='{"broken":'},@{Text='{"SourceRevision":1,"QualifiedRevision":1,"Version":1}'}) {
        $directory=& $script:newCase -PreviewText $Text
        {& $script:entry -PackageDirectory $directory -QualifiedRevision $script:revision -Version $script:version}|Should -Throw
    }

    It 'refuses missing or oversized metadata' {
        $directory=& $script:newCase
        [IO.File]::WriteAllText([IO.Path]::Combine($directory,'preview.json'),'{"x":"'+('y'*131072)+'"}')
        {& $script:entry -PackageDirectory $directory -QualifiedRevision $script:revision -Version $script:version}|Should -Throw -ExpectedMessage 'GalleryCheckpointMetadataMissingOrOversized'
        Remove-Item -LiteralPath ([IO.Path]::Combine($directory,'package-set.json'))
        {& $script:entry -PackageDirectory $directory -QualifiedRevision $script:revision -Version $script:version}|Should -Throw -ExpectedMessage 'GalleryCheckpointMetadataMissingOrOversized'
    }
}
