#requires -Version 7.7
# Runs the real entry point in a child pwsh against the checkout's manifests. No run reaches GitHub: each one stops at
# the preview or at the workflow-context guard, before any package is read or any request is sent.
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    $null=Import-QuietTestLibrary -Name GalleryRelease
    $entry=[IO.Path]::Combine((Get-QuietTestScriptsRoot),'Publish-QuietGitHubRelease.ps1')
    $workspace=Get-QuietTestWorkspaceRoot
    $target=@(Select-QuietGalleryReleaseTargets $workspace -Module Core)[0]
    $tag=$target.Module+'/v'+$target.Version
    $clean=@{GITHUB_REPOSITORY='';GITHUB_EVENT_NAME='';GITHUB_REF='';GITHUB_SHA='';GH_TOKEN=''}
    $publish={param([string[]]$Extra,[hashtable]$Environment=$clean)
        $packages=[IO.Path]::Combine($TestDrive,[guid]::NewGuid().ToString('N'))
        $result=Invoke-QuietTestScript -ScriptPath $entry -ArgumentList (@('-TriggerTag',$tag,'-Revision',('a'*40),'-PackageDirectory',$packages,'-WorkspaceRoot',$workspace)+$Extra) -Environment $Environment
        $result|Add-Member -NotePropertyName Packages -NotePropertyValue $packages -PassThru
    }
}

Describe 'Publish-QuietGitHubRelease' {
    It 'previews the release of the trigger tag and writes nothing' {
        $result=& $publish @('-WhatIf')
        $result.ExitCode|Should -Be 0 -Because $result.Error
        $result.Output|Should -Match ([regex]::Escape($tag))
        Test-Path -LiteralPath $result.Packages|Should -BeFalse
    }

    It 'refuses to run outside the tag push of the canonical repository' {
        $result=& $publish @('-Confirm:$false')
        $result.ExitCode|Should -Not -Be 0
        $result.Error+$result.Output|Should -Match 'GitHubReleaseWorkflowContextRequired'
        Test-Path -LiteralPath $result.Packages|Should -BeFalse
    }

    It 'refuses a malformed release batch before anything else' {
        $result=& $publish @('-ReleaseTagsJson','not-json','-Confirm:$false')
        $result.ExitCode|Should -Not -Be 0
        $result.Error+$result.Output|Should -Match 'GalleryReleaseBatchInvalid'
    }
}
