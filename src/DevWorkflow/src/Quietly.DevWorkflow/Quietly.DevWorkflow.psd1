@{
    RootModule = 'Quietly.DevWorkflow.psm1'
    ModuleVersion = '0.1.0'
    GUID = '06270dbe-2603-4db8-82e4-bc38d138a0f5'
    Author = 'Stéphane Erard'
    PowerShellVersion = '7.7'
    CompatiblePSEditions = @('Core')
    RequiredModules = @(@{ModuleName='Quietly'; ModuleVersion='0.2.0'}, @{ModuleName='Quietly.Git'; ModuleVersion='0.2.0'}, @{ModuleName='Quietly.Workflow'; ModuleVersion='0.1.0'})
    Description = 'The Quietly development flow as an executable description: tasks, their order per branch kind, and where each kind is worked on.'
    FunctionsToExport = @('Get-QuietDevWorkflowDefinition','Get-QuietDevWorkflow','Get-QuietDevWorkflowFlowData','ConvertFrom-QuietDevWorkflowGitStatus','Get-QuietDevWorkflowFact','Get-QuietDevWorkflowStatus','Format-QuietDevWorkflowStatus','Invoke-QuietDevWorkflow','Format-QuietDevWorkflowRun','Get-QuietDevWorkflowView','Invoke-QuietDevWorkflowBoard')
    AliasesToExport = @()
    CmdletsToExport = @()
    VariablesToExport = @()
    PrivateData = @{
        PSData = @{Prerelease='preview'; Tags=@('Quietly','DevWorkflow'); LicenseUri='https://opensource.org/license/mit'; ProjectUri='https://github.com/serard-lab/Quietly'}
        Quietly = @{
            SolutionGroup = 'DevWorkflow'
            TestsModule = 'Quietly.DevWorkflow.Tests'
            Publishable = $false
        }
    }
}
