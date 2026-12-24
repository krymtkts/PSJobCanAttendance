param (
    [string] $ModuleManifestPath = (Join-Path $PSScriptRoot '../PSJobCanAttendance/PSJobCanAttendance.psd1')
)

BeforeAll {
    $module = Import-Module $ModuleManifestPath -Force -PassThru -ErrorAction Stop
}

Describe 'Module layout' {
    It 'exports the existing public commands' {
        $expected = @(
            'Clear-JobCanAuthentication'
            'Clear-JobCanOtpProvider'
            'Edit-JobCanAttendance'
            'Get-DaysInMonth'
            'Get-JobCanAttendance'
            'New-JobCanAttendanceRecord'
            'Remove-JobCanAttendance'
            'Send-JobCanBeginningWork'
            'Send-JobCanFinishingWork'
            'Set-JobCanAuthentication'
            'Set-JobCanOtpProvider'
        )
        ($module.ExportedCommands.Keys | Sort-Object) -join ',' | Should -BeExactly ($expected -join ',')
    }

    It 'loads the module and its functions from the requested directory' {
        $base = Split-Path -Parent (Resolve-Path -LiteralPath $ModuleManifestPath).ProviderPath
        $module.ModuleBase | Should -Be $base
        $prefix = $base + [IO.Path]::DirectorySeparatorChar
        $module.ExportedFunctions.Values | ForEach-Object {
            $_.ScriptBlock.File.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase) | Should -BeTrue
        }
    }
}
