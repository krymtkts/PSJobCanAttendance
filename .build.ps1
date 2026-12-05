[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingCmdletAliases', 'Task',
    Justification = 'Task is the Invoke-Build alias for declaring build tasks.')]
param (
    [Parameter(Position = 0)]
    [string[]]
    $Tasks = @('TestAll')
)

if ($MyInvocation.InvocationName -ne '.') {
    try {
        Invoke-PSLResource -Path $PSScriptRoot -CommandName 'Invoke-Build' -ArgumentTokens @($Tasks, $PSCommandPath)
        exit 0
    }
    catch {
        Write-Error -ErrorRecord $_ -ErrorAction Continue
        exit 1
    }
}

$ErrorActionPreference = 'Stop'
$ModuleSrcPath = Join-Path $PSScriptRoot 'PSJobCanAttendance'
$ScriptAnalyzerSettingsPath = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
$TestsPath = Join-Path $PSScriptRoot 'tests'

Task . TestAll

Task TestAll Lint, Test

Task Lint {
    $ModuleSrcPath, $PSCommandPath | ForEach-Object {
        Write-Host "Linting ${_}..."
        $warnings = Invoke-ScriptAnalyzer -Path $_ -Settings $ScriptAnalyzerSettingsPath
        if ($warnings) {
            $warnings
            throw "Invoke-ScriptAnalyzer for ${_} failed."
        }
    }
}

Task Test {
    $result = Invoke-Pester -Path $TestsPath -PassThru
    if ($result.Result -ne 'Passed' -or $result.TotalCount -eq 0) {
        throw 'Pester did not run and pass any tests, or the test run failed.'
    }
}
