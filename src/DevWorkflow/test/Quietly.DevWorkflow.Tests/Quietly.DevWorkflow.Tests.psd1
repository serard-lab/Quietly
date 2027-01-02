@{
    RootModule = 'Quietly.DevWorkflow.Tests.psm1'
    ModuleVersion = '0.1.0'
    GUID = 'a32939d9-c10f-4b6f-b93f-5712d15e1369'
    Author = 'Stéphane Erard'
    PowerShellVersion = '7.7'
    CompatiblePSEditions = @('Core')
    RequiredModules = @(@{ModuleName='Quietly.DevWorkflow'; ModuleVersion='0.1.0'})
    FunctionsToExport = @('Invoke-QuietDevWorkflowTests')
    AliasesToExport = @()
    CmdletsToExport = @()
    VariablesToExport = @()
    PrivateData = @{Quietly=@{
        SolutionGroup = 'DevWorkflow'
        TestCatalogue = @{Runner='Invoke-QuietDevWorkflowTests'; Sources=@('DevWorkflow.Tests.ps1')}
        TestExecution = @{
            SchemaVersion = 1
            DefaultMode = 'Ordered'
            DefaultReason = 'The cases share the module state of the test worker and one fixture directory.'
            MaxParallelCases = 1
            Cases = @{}
        }
    }}
}
