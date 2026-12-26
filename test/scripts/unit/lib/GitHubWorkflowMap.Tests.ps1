#requires -Version 7.7
Set-StrictMode -Version Latest
BeforeAll {
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','TestWorkspace.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Generators.psm1')) -DisableNameChecking -ErrorAction Stop
    Import-Module ([IO.Path]::Combine($PSScriptRoot,'..','..','support','Property.psm1')) -DisableNameChecking -ErrorAction Stop
    # GitHubWorkflowMap reuses the WorkflowDocumentation already loaded, so the doubles of the tests bind to the copy it calls.
    $documentationModule = Import-QuietTestLibrary -Name WorkflowDocumentation
    $mapModule = Import-QuietTestLibrary -Name GitHubWorkflowMap
}

Describe 'GitHub workflow map links' {
    It 'resolves local references case-sensitively and ignores external and missing paths' {
        $catalogue = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $catalogue.Add('.github/workflows/ci.yml','local')
        (& $mapModule { param($items) Get-QuietWorkflowMapTarget './.github/workflows/ci.yml' $items } $catalogue) | Should -BeExactly 'local'
        foreach ($reference in @('owner/repo/.github/workflows/ci.yml@main','./.github/workflows/CI.yml','./missing','')) {
            (& $mapModule { param($ref,$items) Get-QuietWorkflowMapTarget $ref $items } $reference $catalogue) | Should -BeNullOrEmpty
        }
    }

    It 'escapes labels for both Mermaid and Markdown' {
        (& $mapModule { Format-QuietWorkflowMapText '"<>#&;' -Mermaid }) | Should -BeExactly '#34;#60;#62;#35;#38;#59;'
        (& $mapModule { Format-QuietWorkflowMapText "élan|[vue]`r`nétape" }) | Should -BeExactly 'élan&#124;&#91;vue&#93; étape'
        (& $mapModule { Format-QuietWorkflowMapText 'plain' }) | Should -BeExactly 'plain'
    }

    It 'generates Mermaid hyperlinks with local fragments and rejects invalid node IDs and destinations' {
        (& $mapModule { Format-QuietWorkflowMapClick 'j42' 'workflow-ci-yml-4-job-j42' }) |
            Should -BeExactly '    click j42 href "#workflow-ci-yml-4-job-j42" "Open section" _self'
        { & $mapModule { Format-QuietWorkflowMapClick 'j 42' 'workflow-ci' } } | Should -Throw
        { & $mapModule { Format-QuietWorkflowMapClick 'j42' 'https://example.com/' } } | Should -Throw
    }
}

Describe 'Get-QuietWorkflowScriptPaths' {
    It 'retains literal scripts in first-seen order and normalizes slash direction' {
        $actual = @(Get-QuietWorkflowScriptPaths 'pwsh ./scripts/B.ps1; Import-Module scripts\lib\A.psm1; ./scripts/B.ps1')
        $actual -join '|' | Should -BeExactly 'scripts/B.ps1|scripts/lib/A.psm1'
    }

    It 'recognizes seeded valid names and ignores traversal and malformed script lookalikes' {
        $null = Invoke-QuietProperty -Name 'literal workflow script paths' -Seed (Get-QuietTestSeed) -Count 50 -Generator {
            param($random)
            'Build-'+$random.Next(1,10000)+'.ps1'
        } -Property {
            param($name)
            $literal = 'scripts/'+$name
            @(Get-QuietWorkflowScriptPaths "./$literal ; ./scripts/sub/../$name ; ./$literal.bak ; otherscripts/$name ; ./$literal") -join '|' | Should -BeExactly $literal
        }
    }

}

Describe 'Format-QuietWorkflowLiteral' {
    It 'encodes math and Markdown delimiters before parsing while preserving literal display' {
        $value = '${{ a_b && (x || y) && g(''https://test.invalid/[path]*~''<`>\@) }}'
        $encoded = Format-QuietWorkflowLiteral $value
        $encoded | Should -BeExactly '<code>&#36;{{ a&#95;b &#38;&#38; (x &#124;&#124; y) &#38;&#38; g(''https&#58;//test.invalid/&#91;path&#93;&#42;&#126;''&#60;&#96;&#62;&#92;&#64;) }}</code>'
        $html = (ConvertFrom-Markdown -InputObject $encoded).Html
        $html | Should -Match '<code>\$\{\{ a_b &amp;&amp; \(x \|\| y\)'
    }

    It 'leaves missing values empty and folds only line breaks' {
        (Format-QuietWorkflowLiteral '') | Should -BeExactly ''
        (Format-QuietWorkflowLiteral '  ') | Should -BeExactly ''
        (Format-QuietWorkflowLiteral "a  b`r`nc`rd`ne") | Should -BeExactly '<code>a  b c d e</code>'
    }
}

Describe 'GitHub workflow map helpers' {
    It 'keeps rooted links absolute and escapes each segment of a relative link' {
        $target = [IO.Path]::Combine($TestDrive, 'two words', 'a#b.md')
        (& $mapModule { param($p) ConvertTo-QuietWorkflowMapUri -Path $p } $target) | Should -BeExactly ([uri]::new($target)).AbsoluteUri
        (& $mapModule { param($d,$p) Format-QuietWorkflowMapLink $d $p } $TestDrive $target) | Should -BeExactly 'two%20words/a%23b.md'
    }

    It 'treats a backslash as a path separator only on Windows' {
        $relative = [IO.Path]::Combine('a\b', 'c')
        $expected = if ($IsWindows) { 'a/b/c' } else { 'a%5Cb/c' }
        (& $mapModule { param($p) ConvertTo-QuietWorkflowMapUri -Path $p } $relative) | Should -BeExactly $expected
    }

    It 'links a target on another volume by its absolute URI' -Skip:(!$IsWindows) {
        (& $mapModule { Format-QuietWorkflowMapLink 'C:\reports' 'D:\checkout\README.md' }) | Should -BeExactly 'file:///D:/checkout/README.md'
    }

    It 'labels a local reference outside the catalogue' {
        $catalogue = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        (& $mapModule { param($items) Format-QuietWorkflowMapReference './.github/actions/missing' $items } $catalogue) | Should -BeExactly './.github/actions/missing (local path outside the catalogue or missing)'
    }

    It 'links a script to its documentation, else to its source, and skips a missing one' {
        $root = [IO.Path]::Combine($TestDrive, 'steps-' + [guid]::NewGuid().ToString('N'))
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'docs', 'scripts', 'Doc.md')) '# Doc'
        $null = New-QuietTestFile ([IO.Path]::Combine($root, 'scripts', 'Source.ps1')) '# Source'
        $catalogue = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        $steps = @(@{ name = 'one'; run = './scripts/Doc.ps1; ./scripts/Source.ps1' }, @{ name = 'two'; run = './scripts/Missing.ps1' })
        $rows = @(& $mapModule { param($s, $c, $r) Get-QuietWorkflowMapStepRows -Steps $s -Entries $c -Root $r -Directory $r } $steps $catalogue $root)
        $rows[0] | Should -BeExactly '| 1 | one | [scripts/Doc.ps1](docs/scripts/Doc.md), [scripts/Source.ps1](scripts/Source.ps1) |  |'
        $rows[1] | Should -BeExactly '| 2 | two | `run` |  |'
    }

    It 'refuses a step that is not a mapping' {
        $catalogue = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        { & $mapModule { param($c) Get-QuietWorkflowMapStepRows -Steps @('run: x') -Entries $c -Root $TestDrive -Directory $TestDrive } $catalogue } | Should -Throw -ExpectedMessage 'WorkflowMapInvalidStep'
    }
}

Describe 'New-QuietGitHubWorkflowMap' {
    BeforeAll {
        # The pinned parser lives in the Core resources of the checkout, which a mutation sandbox does not copy: the
        # resource is resolved against the workspace the runner names, by the real function behind the alias.
        $script:realEnsure = & $documentationModule { (Import-Module ([IO.Path]::Combine((Split-Path $ExecutionContext.SessionState.Module.Path -Parent), 'Resources.psm1')) -DisableNameChecking -ErrorAction Stop -PassThru).ExportedFunctions['Assert-QuietResource'] }
        $script:resourceRoot = Get-QuietTestWorkspaceRoot
        Mock Ensure-QuietResource -ModuleName WorkflowDocumentation { & $script:realEnsure -WorkspaceRoot $script:resourceRoot @PesterBoundParameters }
    }

    BeforeEach {
        $script:root = [IO.Path]::Combine($TestDrive, 'map-' + [guid]::NewGuid().ToString('N'))
        $script:write = { param([string]$Relative, [string]$Text) $null = New-QuietTestFile ([IO.Path]::Combine($root, $Relative)) $Text }
        $script:output = [IO.Path]::Combine($root, 'docs', 'map.md')
        & $write '.github/workflows/ci.yml' "on: push`njobs:`n  build:`n    runs-on: ubuntu-latest`n    steps:`n      - uses: ./.github/actions/node`n"
    }

    It 'passes along only an explicit confirmation preference when resolving the parser' {
        Mock Get-QuietWorkflowYamlParser -ModuleName GitHubWorkflowMap { throw 'ParserRequested' }
        { New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -WhatIf } | Should -Throw -ExpectedMessage 'ParserRequested'
        { New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false } | Should -Throw -ExpectedMessage 'ParserRequested'
        { New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$true } | Should -Throw -ExpectedMessage 'ParserRequested'
        Should -Invoke Get-QuietWorkflowYamlParser -ModuleName GitHubWorkflowMap -Exactly 1 -ParameterFilter {
            !$Preview -and $PesterBoundParameters.ContainsKey('ConfirmRestore') -and $ConfirmRestore
        }
        Should -Invoke Get-QuietWorkflowYamlParser -ModuleName GitHubWorkflowMap -Exactly 1 -ParameterFilter {
            $Preview -and !$PesterBoundParameters.ContainsKey('ConfirmRestore')
        }
        Should -Invoke Get-QuietWorkflowYamlParser -ModuleName GitHubWorkflowMap -Exactly 1 -ParameterFilter {
            !$Preview -and $PesterBoundParameters.ContainsKey('ConfirmRestore') -and !$ConfirmRestore
        }
    }

    It 'rejects malformed UTF-8 even in a YAML comment' {
        $path = [IO.Path]::Combine($root,'.github','workflows','ci.yml')
        [IO.File]::WriteAllBytes($path, [byte[]]([Text.Encoding]::UTF8.GetBytes("jobs: {}`n#") + 0xff))
        $failure = try { New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false } catch { $_.Exception.GetBaseException() }
        $failure | Should -BeOfType ([Text.DecoderFallbackException])
    }

    It 'serializes filters and matrices through depth 30 and warns at the next level' {
        foreach ($depth in 30,31) {
            $nested = ('{x: ' * $depth) + '{x: value}' + ('}' * $depth)
            & $write '.github/workflows/ci.yml' "on:`n  push: $nested`njobs:`n  run:`n    strategy:`n      matrix: $nested"
            $warnings = @()
            $map = New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false -WarningAction SilentlyContinue -WarningVariable warnings
            if ($depth -eq 30) {
                $warnings | Should -BeNullOrEmpty
                $map.Markdown.Split("`n") -match 'value' | Should -HaveCount 2
            } else {
                $warnings | Should -HaveCount 2
            }
        }
    }

    It 'renders the complete navigation, dependency graph and step tables in declaration order' {
        & $write 'docs/ci/github/script-ci.md' '# CI'
        & $write '.github/workflows/ci.yml' @'
on:
  push:
    branches: [main]
  workflow_dispatch:
    inputs: { version: {} }
jobs:
  build:
    if: success()
    strategy:
      matrix: { os: [linux, windows] }
    steps:
      - name: First
        uses: ./.github/actions/team/build
        if: always()
      - id: again
        uses: ./.github/actions/team/build
  verify:
    needs: build
    steps:
      - uses: ./.github/actions/team/build
      - run: echo ok
  reuse:
    needs: [build, verify]
    uses: ./.github/workflows/test.yml
  external:
    uses: owner/repo/.github/workflows/run.yml@main
'@
        & $write '.github/workflows/test.yml' @'
on: [push, workflow_call]
jobs:
  test:
    steps:
      - uses: actions/checkout@v4
'@
        & $write '.github/actions/team/build/action.yml' @'
runs:
  using: composite
  steps:
    - name: Build
      run: echo build
    - uses: actions/checkout@v4
    - id: final
      run: echo done
    - run: echo done
'@
        $map = New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false
        $map.Workflows | Should -Be 2
        $map.Actions | Should -Be 1
        [IO.File]::Exists($output) | Should -BeFalse
        $expected = @'
# GitHub Actions workflow map

<!-- Generated by scripts/Export-GitHubWorkflowMap.ps1. -->

<a name="table-of-contents"></a>

## Table of contents

- [Triggers and calls between workflows](#workflow-triggers)
- Workflows
  - [ci.yml](#workflow-ci-yml-1)
  - [test.yml](#workflow-test-yml-2)
- Local actions
  - [team/build](#action-team-build-0)

<a name="workflow-triggers"></a>

## Triggers and calls between workflows

Diagram nodes link to their sections in the document. If your viewer blocks Mermaid links, use the table of contents or the lists below the diagrams.
Read each arrow from its source to its target. An event `triggers` a workflow, a workflow `declares` a job, and a job `calls` a reusable workflow or `uses` a local action. A job `depends on` each prerequisite listed in its `needs`.
Filters, `if` conditions, and matrices can limit when jobs run. The map covers calls declared in YAML. Calls made from code and the contents of external dependencies are outside its scope.

~~~mermaid
flowchart LR
    n1["ci.yml"]
    click n1 href "#workflow-ci-yml-1" "Open section" _self
    e0(["push"])
    click e0 href "#event-push-e0" "Open section" _self
    e0 -->|triggers| n1
    e1(["workflow_dispatch"])
    click e1 href "#event-workflow-dispatch-e1" "Open section" _self
    e1 -->|triggers| n1
    n1 -. calls .-> n2
    n2["test.yml"]
    click n2 href "#workflow-test-yml-2" "Open section" _self
    e0 -->|triggers| n2
~~~

Events · [push](#event-push-e0) · [workflow&#95;dispatch](#event-workflow-dispatch-e1)

<a name="event-push-e0"></a>

### push

[ci.yml](#workflow-ci-yml-1) · [test.yml](#workflow-test-yml-2)

<a name="event-workflow-dispatch-e1"></a>

### workflow&#95;dispatch

[ci.yml](#workflow-ci-yml-1)

<a name="workflow-ci-yml-1"></a>

## ci.yml

[YAML source](../.github/workflows/ci.yml) · [Table of contents](#table-of-contents) · [Workflow documentation](ci/github/script-ci.md)

| Trigger | Declared filters |
| --- | --- |
| push | <code>{"branches"&#58;&#91;"main"&#93;}</code> |
| workflow_dispatch |  |

~~~mermaid
flowchart TD
    entry(["ci.yml"])
    click entry href "#workflow-ci-yml-1" "Open section" _self
    j0["build"]
    click j0 href "#workflow-ci-yml-1-job-j0" "Open section" _self
    entry -->|declares| j0
    j1["verify"]
    click j1 href "#workflow-ci-yml-1-job-j1" "Open section" _self
    entry -->|declares| j1
    j2["reuse"]
    click j2 href "#workflow-ci-yml-1-job-j2" "Open section" _self
    entry -->|declares| j2
    j3["external"]
    click j3 href "#workflow-ci-yml-1-job-j3" "Open section" _self
    entry -->|declares| j3
    n0["team/build"]
    click n0 href "#action-team-build-0" "Open section" _self
    j0 -. uses .-> n0
    j1 -. depends on .-> j0
    j1 -. uses .-> n0
    j2 -. depends on .-> j0
    j2 -. depends on .-> j1
    j2 -. calls .-> cj2["./.github/workflows/test.yml"]
    click cj2 href "#workflow-test-yml-2" "Open section" _self
    j3 -. calls .-> cj3["owner/repo/.github/workflows/run.yml@main"]
    click cj3 href "#workflow-ci-yml-1-job-j3" "Open section" _self
~~~

Jobs · [build](#workflow-ci-yml-1-job-j0) · [verify](#workflow-ci-yml-1-job-j1) · [reuse](#workflow-ci-yml-1-job-j2) · [external](#workflow-ci-yml-1-job-j3)

<a name="workflow-ci-yml-1-job-j0"></a>

### build

Condition · <code>success()</code>

Declared matrix · <code>{"os"&#58;&#91;"linux","windows"&#93;}</code>

| Order | Step | Action or script | Condition |
| ---: | --- | --- | --- |
| 1 | First | [./.github/actions/team/build](#action-team-build-0) | <code>always()</code> |
| 2 | again | [./.github/actions/team/build](#action-team-build-0) |  |

<a name="workflow-ci-yml-1-job-j1"></a>

### verify

| Order | Step | Action or script | Condition |
| ---: | --- | --- | --- |
| 1 |  | [./.github/actions/team/build](#action-team-build-0) |  |
| 2 |  | `run` |  |

<a name="workflow-ci-yml-1-job-j2"></a>

### reuse

Calls [./.github/workflows/test.yml](#workflow-test-yml-2).

<a name="workflow-ci-yml-1-job-j3"></a>

### external

Calls owner/repo/.github/workflows/run.yml@main.

<a name="workflow-test-yml-2"></a>

## test.yml

[YAML source](../.github/workflows/test.yml) · [Table of contents](#table-of-contents)

| Trigger | Declared filters |
| --- | --- |
| push |  |
| workflow_call |  |

~~~mermaid
flowchart TD
    entry(["test.yml"])
    click entry href "#workflow-test-yml-2" "Open section" _self
    j0["test"]
    click j0 href "#workflow-test-yml-2-job-j0" "Open section" _self
    entry -->|declares| j0
~~~

Jobs · [test](#workflow-test-yml-2-job-j0)

<a name="workflow-test-yml-2-job-j0"></a>

### test

| Order | Step | Action or script | Condition |
| ---: | --- | --- | --- |
| 1 |  | actions/checkout@v4 |  |

<a name="action-team-build-0"></a>

## Local action · team/build

[YAML source](../.github/actions/team/build/action.yml) · [Table of contents](#table-of-contents)

~~~mermaid
sequenceDiagram
    participant A as team/build
    A->>A: runs · Build
    A->>A: uses · actions/checkout@v4
    A->>A: runs · final
    A->>A: runs · run
~~~

| Order | Step | Action or script | Condition |
| ---: | --- | --- | --- |
| 1 | Build | `run` |  |
| 2 |  | actions/checkout@v4 |  |
| 3 | final | `run` |  |
| 4 |  | `run` |  |

'@
        $map.Markdown | Should -BeExactly $expected
    }

    It 'omits empty event, trigger and local action sections' {
        & $write '.github/workflows/ci.yml' 'jobs: { demo: { runs-on: x } }'
        $map = New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false
        $map.Actions | Should -Be 0
        $map.Markdown | Should -Not -Match 'Events ·|Declared filters|Local actions'
    }

    It 'keeps case variants of reserved names distinct' {
        & $write '.github/workflows/ci.yml' @'
on:
  WORKFLOW_CALL: { custom: value }
  workflow_call: { inputs: {} }
jobs:
  build:
    strategy: { MATRIX: ignored }
  check:
    strategy: { matrix: expression }
'@
        & $write '.github/actions/node/action.yml' 'runs: { using: Composite }'
        $lines = (New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false).Markdown.Split("`n")
        ($lines -match ' -->\|triggers\| ') | Should -BeExactly '    e0 -->|triggers| n1'
        ($lines -cmatch '^\| WORKFLOW_CALL ') | Should -BeExactly '| WORKFLOW_CALL | <code>{"custom"&#58;"value"}</code> |'
        ($lines -cmatch '^\| workflow_call ') | Should -BeExactly '| workflow_call |  |'
        ($lines -match '^Declared matrix') | Should -BeExactly 'Declared matrix · <code>expression</code>'
        ($lines -match '^Type ·') | Should -BeExactly 'Type · Composite'
    }

    It 'deduplicates workflow calls and keeps action and workflow nodes distinct' {
        & $write '.github/actions/node/action.yml' "on: [push, push]`nruns: { using: node20 }"
        & $write '.github/workflows/test.yml' 'jobs: {}'
        & $write '.github/workflows/ci.yml' @'
on: workflow_call
jobs:
  a: { uses: ./.github/workflows/test.yml }
  b: { uses: ./.github/workflows/test.yml }
  c: { uses: ./.github/actions/node }
  d:
    steps:
      - uses: ./.github/workflows/test.yml
'@
        $lines = (New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false).Markdown.Split("`n")
        ($lines -match '^    n\d+ -\. calls') | Should -BeExactly '    n1 -. calls .-> n2'
        ($lines -match '^    click cj2 ') | Should -BeExactly '    click cj2 href "#workflow-ci-yml-1-job-j2" "Open section" _self'
        ($lines -match ' -\. uses |^Events ·') | Should -BeNullOrEmpty
    }

    It 'refuses a checkout without workflows' {
        $empty = [IO.Path]::Combine($TestDrive, 'empty-' + [guid]::NewGuid().ToString('N'))
        [void][IO.Directory]::CreateDirectory($empty)
        { New-QuietGitHubWorkflowMap -WorkspaceRoot $empty -OutputPath ([IO.Path]::Combine($empty, 'map.md')) } | Should -Throw -ExpectedMessage 'WorkflowMapNoWorkflows'
    }

    It 'describes a non-composite action by its type and appends the credits link' {
        & $write '.github/actions/node/action.yml' "name: node`nruns:`n  using: node20`n  main: index.js`n"
        & $write 'CREDITS.md' '# Credits'
        $markdown = (New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false).Markdown
        $markdown | Should -Match 'Type · node20'
        $markdown | Should -Match ([regex]::Escape('../CREDITS.md'))
    }

    It 'refuses <Case>' -ForEach @(
        @{ Case = 'two action files in one directory'; Files = @(@('.github/actions/node/action.yml', "runs:`n  using: composite`n  steps: []`n"), @('.github/actions/node/action.yaml', "runs:`n  using: composite`n  steps: []`n")); Code = 'WorkflowMapDuplicateLocalPath: .github/actions/node' }
        @{ Case = 'a workflow without jobs'; Files = @(, @('.github/workflows/bad.yml', "on: push`n")); Code = 'WorkflowMapInvalidYaml: .github/workflows/bad.yml' }
        @{ Case = 'a dependency on an unknown job'; Files = @(, @('.github/workflows/needs.yml', "on: push`njobs:`n  a:`n    runs-on: x`n    needs: ghost`n")); Code = 'WorkflowMapUnknownJob: needs.yml/a needs ghost' }
        @{ Case = 'an action without runs'; Files = @(, @('.github/actions/node/action.yml', "name: node`n")); Code = 'WorkflowMapInvalidAction: node' }
    ) {
        foreach ($file in $Files) { & $write $file[0] $file[1] }
        { New-QuietGitHubWorkflowMap -WorkspaceRoot $root -OutputPath $output -Confirm:$false } | Should -Throw -ExpectedMessage $Code
    }
}
