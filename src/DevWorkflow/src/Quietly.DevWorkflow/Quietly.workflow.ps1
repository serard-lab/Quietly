#requires -Version 7.7
Set-StrictMode -Version Latest

# The Quietly development flow. This file declares and does nothing else: Get-QuietDevWorkflow loads it
# into a model, after Test-QuietWorkflow has checked it on its syntax tree.
Flow Quietly -Remote origin -Delivery develop -WorktreeRoot '../QuietCli.PoSh.worktrees' {

    Task start -Authorize SwitchBranch -Help 'Start a work branch from the fetched delivery branch.' {
        param([Parameter(Mandatory)][string]$Kind, [Parameter(Mandatory)][string]$Name, [string]$Root)
        Ask Kind -Choose { $Flow.Kinds } -Title 'Kind of work'
        Ask Name -Text 'Branch name, after the kind' -Example 'dotenv-duplicates'
        Ask Workspace -Choose { 'checkout', 'worktree' } -Default { $Flow.Workspaces[$Kind] }
        In checkout { Run Start-QuietWorkBranch.ps1 -Kind $Kind -Name $Name }
        In worktree {
            Ask Root -Text 'Worktree folder' -Default { "$($Flow.WorktreeRoot)/$Name" }
            Git fetch --no-tags $Flow.Remote $Flow.Delivery
            Git worktree add --no-track -b "$Kind/$Name" $Root "$($Flow.Remote)/$($Flow.Delivery)"
        }
    }

    Task prepare -When { !$Fact.Prepared } -Help 'Restore resources, test tools and binaries.' {
        Run Initialize-Workspace.ps1 -Restore
        Run Initialize-TestTools.ps1
        Run Build-Workspace.ps1
    }

    Task check -Help 'Run the gates that a commit runs.' {
        Run Invoke-WorkspaceChecks.ps1
    }

    Task commit -When { $Fact.Dirty -and !$Fact.Conflicted } -Help 'Commit the checkpoint, after its checks.' {
        param([Parameter(Mandatory)][string]$Message, [string]$CoAuthoredBy)
        Show Pending
        Ask Message -Text 'Commit message: the resulting behaviour'
        Run Commit-Workspace.ps1 -Message $Message -CoAuthoredBy $CoAuthoredBy
    }

    Task plan -When { $Fact.Ahead } -Help 'Write the CI plan of the commits ahead.' {
        Run New-CiImpactPlan.ps1 -Base $Fact.Base -Revision $Fact.Head -MarkdownPath 'artifacts/ci-plan/impact.md'
    }

    Task push -When { $Fact.Ahead } -Authorize Push -Help 'Push the branch, with an optional pull request comment.' {
        param([string]$CommentFile)
        Show Commits
        Ask CommentFile -File 'artifacts/*.md' -Optional
        Run Push-Workspace.ps1 -Branch $Fact.Branch -PrCommentBodyFile $CommentFile
    }

    Task open -When { !$Fact.PullRequest } -Authorize OpenPullRequest -Help 'Open the pull request of the branch.' {
        param([Parameter(Mandatory)][string]$Title, [Parameter(Mandatory)][string]$BodyFile)
        Ask Title -Text 'Pull request title'
        Ask BodyFile -File 'artifacts/*.md'
        Run New-PullRequest.ps1 -Title $Title -BodyFile $BodyFile
    }

    Task watch -When { $Fact.Checks -ceq 'Pending' } -Authorize FollowCi -Help 'Follow the hosted run of the pull request head.' {
        param([string]$RunId)
        Ask RunId -Text 'Run id' -Default { $Fact.RunId }
        Run Watch-GitHubRun.ps1 -RunId $RunId
    }

    Task merge -When { $Fact.Checks -ceq 'Green' } -Authorize Merge -Typed { $Fact.PullRequest.Number } -From main -Help 'Merge the pull request at the head that was checked.' {
        Show Checks
        Run Merge-PullRequest.ps1 -PullRequest $Fact.PullRequest.Number -ExpectedHead $Fact.PullRequest.Head
    }

    Task finish -When { $Fact.InWorktree } -Authorize DeleteWorktree -From main -Help 'Remove the worktree of a merged branch.' {
        Git worktree remove $Fact.WorktreeRoot
    }

    Task release -Authorize Release -Typed { $Version } -Help 'Release one or more modules.' {
        param([Parameter(Mandatory)][string[]]$Module, [Parameter(Mandatory)][string]$Version)
        Ask Module -ChooseMany { $Fact.Modules }
        Ask Version -Text 'Version' -Default { $Fact.NextVersion }
        Show ReleasePlan
        Run Invoke-QuietRelease.ps1 -Module $Module -Version $Version -NextPreview -Merge
    }

    Task tag -Authorize Tag -Typed { $Version } -Help 'Tag a preview on the delivery branch.' {
        param([Parameter(Mandatory)][string]$Version)
        Ask Version -Text 'Version'
        Run New-QuietPreviewTag.ps1 -Version $Version
    }

    Line work start, prepare, check, commit, plan, push, open, watch, merge, finish
    Line delivery start, release, tag
    Line observe check

    Ref feature, companion -Line work -Workspace worktree
    Ref fix, chore, doc -Line work -Workspace checkout
    Ref release -OwnedBy Invoke-QuietRelease.ps1
    Ref -Branch develop -Line delivery
    Ref -Tag '*/v*' -Line observe
}
