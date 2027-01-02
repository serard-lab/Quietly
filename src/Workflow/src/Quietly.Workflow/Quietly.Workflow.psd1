@{
    RootModule = 'Quietly.Workflow.psm1'
    ModuleVersion = '0.1.0'
    GUID = 'd5a9fb3a-9599-489f-8e28-ad8a7df7a1c4'
    Author = 'Stéphane Erard'
    PowerShellVersion = '7.7'
    CompatiblePSEditions = @('Core')
    RequiredModules = @(@{ModuleName='Quietly'; ModuleVersion='0.2.0'})
    Description = 'Workflow as code for Quietly: a PowerShell description of tasks, lines and routes, its static validation, task states and a step runner that calls quiet.'
    FunctionsToExport = @('New-QuietWorkflowRuntime','Invoke-QuietWorkflowNative','Test-QuietWorkflow','Import-QuietWorkflow','Resolve-QuietWorkflowRoute','Get-QuietWorkflowState','Get-QuietWorkflowTaskInput','Resolve-QuietWorkflowTask','Invoke-QuietWorkflowPlan','New-QuietWorkflowConsole','New-QuietWorkflowPlainConsole','New-QuietWorkflowScriptedConsole','New-QuietWorkflowHostConsole','New-QuietWorkflowRequest','Read-QuietWorkflowAnswer','Write-QuietWorkflowNote','Request-QuietWorkflowTaskInput','Request-QuietWorkflowAuthorization','New-QuietWorkflowSpectreConsole','ConvertTo-QuietWorkflowDocument')
    AliasesToExport = @()
    CmdletsToExport = @()
    VariablesToExport = @()
    PrivateData = @{
        PSData = @{Prerelease='preview'; Tags=@('Quietly','Workflow'); LicenseUri='https://opensource.org/license/mit'; ProjectUri='https://github.com/serard-lab/Quietly'}
        Quietly = @{
            SolutionGroup = 'Workflow'
            TestsModule = 'Quietly.Workflow.Tests'
            Publishable = $false
        }
    }
}
