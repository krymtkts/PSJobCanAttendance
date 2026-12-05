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
$ModuleManifestPath = Join-Path $ModuleSrcPath 'PSJobCanAttendance.psd1'
$ModuleScriptPath = Join-Path $ModuleSrcPath 'PSJobCanAttendance.psm1'
$ModulePublishPath = Join-Path $PSScriptRoot 'publish/PSJobCanAttendance'
$PublishModuleManifest = Join-Path $ModulePublishPath 'PSJobCanAttendance.psd1'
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

function Invoke-TestTask {
    param (
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]
        $ManifestPath
    )

    $container = New-PesterContainer -Path $TestsPath -Data @{ ModuleManifestPath = $ManifestPath }
    $result = Invoke-Pester -Container $container -PassThru
    if ($result.Result -ne 'Passed' -or $result.TotalCount -eq 0) {
        throw 'Pester did not run and pass any tests, or the test run failed.'
    }
}

Task Test {
    Invoke-TestTask -ManifestPath $ModuleManifestPath
}

Task Stage {
    if (Test-Path -LiteralPath $ModulePublishPath) {
        $existingPath = (Resolve-Path -LiteralPath $ModulePublishPath).Path
        if ($existingPath -ne [IO.Path]::GetFullPath($ModulePublishPath)) {
            throw "Unexpected staging path: $existingPath"
        }
        Remove-Item -LiteralPath $existingPath -Recurse -Force
    }
    New-Item -ItemType Directory -Path $ModulePublishPath -Force | Out-Null
    Copy-Item -LiteralPath $ModuleManifestPath, $ModuleScriptPath -Destination $ModulePublishPath
}

Task Import Stage, {
    Test-ModuleManifest -Path $PublishModuleManifest | Out-Null
    Import-Module -Name $PublishModuleManifest -Force
}

Task ReleaseTestAll Import, {
    Invoke-TestTask -ManifestPath $PublishModuleManifest
}
