[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingCmdletAliases', 'Task',
    Justification = 'Task is the Invoke-Build alias for declaring build tasks.')]
[CmdletBinding(DefaultParameterSetName = 'Default')]
param (
    [Parameter(Position = 0, ParameterSetName = 'Default')]
    [Parameter(Position = 0, ParameterSetName = 'Publish')]
    [string[]]
    $Tasks = @('TestAll'),

    [Parameter(Mandatory, ParameterSetName = 'Publish')]
    [switch]
    $PushToGallery,

    [Parameter(Mandatory, ParameterSetName = 'Publish')]
    [ValidateNotNull()]
    [securestring]
    $ApiKey,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]
    $ReleaseTag
)

if ($MyInvocation.InvocationName -ne '.') {
    try {
        $invokeBuildArguments = @($Tasks, $PSCommandPath)
        if ($PSBoundParameters.ContainsKey('ReleaseTag')) {
            $invokeBuildArguments += '-ReleaseTag', $ReleaseTag
        }
        if ($PushToGallery) {
            $invokeBuildArguments += '-PushToGallery', '-ApiKey', $ApiKey
        }
        Invoke-PSLResource -Path $PSScriptRoot -CommandName 'Invoke-Build' -ArgumentTokens $invokeBuildArguments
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
$ChangelogPath = Join-Path $PSScriptRoot 'CHANGELOG.md'
$FullChangelogUrl = 'https://github.com/krymtkts/PSJobCanAttendance/blob/main/CHANGELOG.md'
$ModuleScriptPath = Join-Path $ModuleSrcPath 'PSJobCanAttendance.psm1'
$ModulePublishPath = Join-Path $PSScriptRoot 'publish/PSJobCanAttendance'
$PublishModuleManifest = Join-Path $ModulePublishPath 'PSJobCanAttendance.psd1'
$ScriptAnalyzerSettingsPath = Join-Path $PSScriptRoot 'PSScriptAnalyzerSettings.psd1'
$TestsPath = Join-Path $PSScriptRoot 'tests'

Task . TestAll

Task TestAll Lint, ReleaseTestAll

Task Lint {
    $ModuleSrcPath, $PSCommandPath | ForEach-Object {
        Write-Host "Linting ${_}..."
        $warnings = Invoke-ScriptAnalyzer -Path $_ -Recurse:($_ -eq $ModuleSrcPath) -Settings $ScriptAnalyzerSettingsPath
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
    $configuration = New-PesterConfiguration
    $configuration.Run.Container = $container
    $configuration.Run.PassThru = $true
    # NOTE: This suite does not use TestRegistry, so the HKCU setup is unnecessary.
    $configuration.TestRegistry.Enabled = $false
    $result = Invoke-Pester -Configuration $configuration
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
    'Private', 'Public' | ForEach-Object {
        Copy-Item -LiteralPath (Join-Path $ModuleSrcPath $_) -Destination $ModulePublishPath -Recurse
    }
}

Task Import Stage, {
    Test-ModuleManifest -Path $PublishModuleManifest | Out-Null
    Import-Module -Name $PublishModuleManifest -Force
}

Task ReleaseTestAll Import, {
    Invoke-TestTask -ManifestPath $PublishModuleManifest
}

Task ReleaseNotes {
    $version = (Import-PowerShellDataFile -LiteralPath $ModuleManifestPath).ModuleVersion
    $releaseNotes = Get-KeepAChangelogManifestReleaseNotes -Path $ChangelogPath -Version $version -FullChangelogUrl $FullChangelogUrl
    Set-KeepAChangelogManifestReleaseNotes -ManifestPath $ModuleManifestPath -ReleaseNotes $releaseNotes
}

Task ValidateReleaseMetadata {
    $metadata = @{
        Path = $ChangelogPath
        Version = (Import-PowerShellDataFile -LiteralPath $ModuleManifestPath).ModuleVersion
    }
    if ($ReleaseTag) {
        if ([string]::IsNullOrWhiteSpace($ReleaseTag)) {
            throw '-ReleaseTag must contain a tag name.'
        }
        $metadata.ReleaseTag = $ReleaseTag
    }
    elseif ($PushToGallery) {
        throw '-ReleaseTag is required when -PushToGallery is specified.'
    }
    Assert-KeepAChangelogReleaseMetadata @metadata
}

Task ReleaseTag ValidateReleaseMetadata, {
    if ([string]::IsNullOrWhiteSpace($ReleaseTag)) {
        throw '-ReleaseTag is required.'
    }

    $gitReleaseTag = ($ReleaseTag -replace '^refs/tags/', '').Trim()
    $changes = git -C $PSScriptRoot status --porcelain=v1 --untracked-files=all
    if ($LASTEXITCODE -ne 0) {
        throw 'Failed to inspect Git working tree status.'
    }
    if ($changes) {
        throw "Git working tree must be clean before release tagging. Remaining changes: $($changes -join '; ')"
    }

    $existingTag = git -C $PSScriptRoot tag --list $gitReleaseTag
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to inspect local release tag '$gitReleaseTag'."
    }
    if ($existingTag) {
        throw "Local release tag '$gitReleaseTag' already exists."
    }

    $releaseNotes = Get-KeepAChangelogEntry -Path $ChangelogPath -ReleaseTag $ReleaseTag
    if (!$releaseNotes.EndsWith("`n")) {
        $releaseNotes += "`n"
    }
    git -C $PSScriptRoot tag --sign --cleanup=verbatim $gitReleaseTag --message $releaseNotes
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to create signed release tag '$gitReleaseTag'."
    }
    Write-Host "Created local signed release tag '$gitReleaseTag'." -ForegroundColor Green
}

Task Release ValidateReleaseMetadata, ReleaseTestAll, {
    Get-PSResourceRepository -Name PSGallery | Out-Null
    $publishParameters = @{
        Path = $ModulePublishPath
        Repository = 'PSGallery'
        WhatIf = -not $PushToGallery
    }
    if ($PushToGallery) {
        Set-PSResourceRepository -Name PSGallery -Trusted -ApiVersion V2
        $publishParameters.ApiKey = [pscredential]::new('PSGallery', $ApiKey).GetNetworkCredential().Password
    }
    Publish-PSResource @publishParameters
}
