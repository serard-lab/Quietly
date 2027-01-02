@{
    RootModule = 'Quietly.Workflow.Tests.psm1'
    ModuleVersion = '0.1.0'
    GUID = '579aae79-5778-42c2-a6fe-3f468712dd96'
    Author = 'Stéphane Erard'
    PowerShellVersion = '7.7'
    CompatiblePSEditions = @('Core')
    RequiredModules = @(@{ModuleName='Quietly.Workflow'; ModuleVersion='0.1.0'})
    FunctionsToExport = @('Invoke-QuietWorkflowTests')
    AliasesToExport = @()
    CmdletsToExport = @()
    VariablesToExport = @()
    PrivateData = @{Quietly=@{
        SolutionGroup = 'Workflow'
        TestCatalogue = @{Runner='Invoke-QuietWorkflowTests'; Sources=@()}
        TestExecution = @{
            SchemaVersion = 1
            DefaultMode = 'Ordered'
            DefaultReason = 'Inspect the local modules loaded in the test worker.'
            MaxParallelCases = 1
            Cases = @{}
        }
    }}
}
