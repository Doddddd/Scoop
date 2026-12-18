BeforeAll {
    . "$PSScriptRoot\Scoop-TestLib.ps1"
    . "$PSScriptRoot\..\lib\core.ps1"
    . "$PSScriptRoot\..\lib\getopt.ps1"
    . "$PSScriptRoot\..\lib\json.ps1"
    . "$PSScriptRoot\..\lib\manifest.ps1"
    . "$PSScriptRoot\..\lib\depends.ps1"
    . "$PSScriptRoot\..\lib\install.ps1"
    . "$PSScriptRoot\..\lib\download.ps1"
    . "$PSScriptRoot\..\lib\psmodules.ps1"
    . "$PSScriptRoot\..\lib\versions.ps1"

    $updateScript = (Resolve-Path (Join-Path $PSScriptRoot '../libexec/scoop-update.ps1')).Path
    $updateAst = [System.Management.Automation.Language.Parser]::ParseFile($updateScript, [ref]$null, [ref]$null)
    $updateFunction = $updateAst.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'update'
    }, $true)
    . ([scriptblock]::Create($updateFunction.Extent.Text))
    $cleanupScript = (Resolve-Path (Join-Path $PSScriptRoot '../libexec/scoop-cleanup.ps1')).Path
    $cleanupAst = [System.Management.Automation.Language.Parser]::ParseFile($cleanupScript, [ref]$null, [ref]$null)
    $cleanupFunction = $cleanupAst.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'cleanup'
    }, $true)
    . ([scriptblock]::Create($cleanupFunction.Extent.Text))
    $assignments = $updateAst.FindAll({
        param($node)
        $node -is [System.Management.Automation.Language.AssignmentStatementAst]
    }, $true)

    $optionAssignment = $assignments | Where-Object { $_.Left.Extent.Text -eq '$opt, $apps, $err' }
    $skipUpdateAssignment = $assignments | Where-Object { $_.Left.Extent.Text -eq '$skip_update_repo' }
    $showUpdateLogAssignment = $assignments | Where-Object { $_.Left.Extent.Text -eq '$show_update_log' }
    $updateScoopAssignment = $assignments | Where-Object { $_.Left.Extent.Text -eq '$updateScoop' }

    $script:optionAssignmentText = $optionAssignment.Extent.Text.Replace('$args', '$script:updateTestArgs')
    $script:skipUpdateAssignmentText = $skipUpdateAssignment.Extent.Text
    $script:showUpdateLogAssignmentText = $showUpdateLogAssignment.Extent.Text
    $script:updateScoopAssignmentText = $updateScoopAssignment.Extent.Text

    function Get-ShowUpdateLogSetting($configuredValue) {
        function get_config($name, $default) {
            if ($name -eq 'SHOW_UPDATE_LOG' -and $null -ne $configuredValue) {
                return $configuredValue
            }
            return $default
        }

        . ([scriptblock]::Create($script:showUpdateLogAssignmentText))
        return $show_update_log
    }

    function Get-UpdateScoopDecision($apps, $skipUpdateRepo) {
        $script:isScoopOutdatedCallCount = 0
        function is_scoop_outdated {
            $script:isScoopOutdatedCallCount++
            return $true
        }

        $skip_update_repo = $skipUpdateRepo
        . ([scriptblock]::Create($script:updateScoopAssignmentText))
        return [pscustomobject]@{
            ShouldUpdateRepo = $updateScoop
            StaleCheckCount  = $script:isScoopOutdatedCallCount
            Apps             = @($apps)
        }
    }
}

Describe 'scoop update repository options' -Tag 'Scoop' {
    It 'parses --skip-update-repo and keeps the app in the remaining arguments' {
        $script:updateTestArgs = @('--skip-update-repo', 'sample-app')
        . ([scriptblock]::Create($script:optionAssignmentText))
        . ([scriptblock]::Create($script:skipUpdateAssignmentText))

        $err | Should -BeNullOrEmpty
        $skip_update_repo | Should -BeTrue
        @($apps) | Should -Be @('sample-app')
    }

    It 'skips the stale-repository check while leaving app updates enabled' {
        $decision = Get-UpdateScoopDecision -Apps @('sample-app') -SkipUpdateRepo $true

        $decision.ShouldUpdateRepo | Should -BeFalse
        $decision.StaleCheckCount | Should -Be 0
        $decision.Apps | Should -Be @('sample-app')
    }

    It 'still checks stale repositories by default and updates Scoop explicitly' {
        $stale = Get-UpdateScoopDecision -Apps @('sample-app') -SkipUpdateRepo $false
        $explicit = Get-UpdateScoopDecision -Apps @('scoop', 'sample-app') -SkipUpdateRepo $true

        $stale.ShouldUpdateRepo | Should -BeTrue
        $stale.StaleCheckCount | Should -Be 1
        $explicit.ShouldUpdateRepo | Should -BeTrue
        $explicit.StaleCheckCount | Should -Be 0
    }
}

Describe 'scoop update log default' -Tag 'Scoop' {
    It 'hides update logs by default and honors the configured value' {
        Get-ShowUpdateLogSetting $null | Should -BeFalse
        Get-ShowUpdateLogSetting $true | Should -BeTrue
        Get-ShowUpdateLogSetting $false | Should -BeFalse
    }
}

Describe 'scoop update download preparation' -Tag 'Scoop' {
    BeforeEach {
        $WindowsBuild = 22621
        $script:updateManifest = [pscustomobject]@{
            version      = '2.0'
            architecture = @{ '64bit' = @{ url = 'https://example.org/payload.zip' } }
        }
        $script:oldManifest = [pscustomobject]@{ version = '1.0' }
        Mock Select-CurrentVersion { '1.0' }
        Mock installed_manifest { $script:oldManifest }
        Mock install_info { [pscustomobject]@{ architecture = 'arm64'; bucket = 'main' } }
        Mock manifest { $script:updateManifest }
        Mock usermanifest { 'pinned-manifest.json' }
        Mock test_running_process { $false }
        Mock basedir { $TestDrive }
        Mock appdir { Join-Path $TestDrive 'demo' }
        Mock versiondir { Join-Path (Join-Path $TestDrive 'demo') $version }
        Mock persistdir { Join-Path $TestDrive 'persist/demo' }
        Mock Invoke-ScoopDownload {
            'prepared' | Set-Content (Join-Path $dir 'payload.zip')
            'payload.zip'
        }
        Mock Invoke-HookScript {}
        Mock Invoke-Installer {}
        Mock rm_shims {}
        Mock unlink_current { Join-Path $TestDrive 'demo/1.0' }
        Mock uninstall_psmodule {}
        Mock env_rm_path {}
        Mock env_rm {}
        Mock install_app {}
        Mock installed { $false }
        Mock Get-InstallationHelper {}
        Mock abort { throw $msg }
    }

    It 'keeps the installed app when the new manifest has no supported architecture' {
        $script:updateManifest.architecture = @{ '32bit' = @{ url = 'https://example.org/payload.zip' } }

        update 'demo' $false $false $false $true @{}

        Should -Invoke Invoke-ScoopDownload -Times 0 -Exactly
        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
    }

    It 'rejects an invalid version before downloading or uninstalling' {
        $script:updateManifest.version = 'invalid/version'

        { update 'demo' $false $false $false $true @{} } | Should -Throw '*invalid*'

        Should -Invoke Invoke-ScoopDownload -Times 0 -Exactly
        Should -Invoke Invoke-Installer -Times 0 -Exactly
    }

    It 'downloads and installs the supported fallback architecture while uninstalling the original architecture' {
        update 'demo' $false $false $false $true @{}

        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter { $architecture -eq '64bit' }
        Should -Invoke Invoke-Installer -Times 1 -Exactly -ParameterFilter { $Uninstall -and $ProcessorArchitecture -eq 'arm64' }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $architecture -eq '64bit' -and $prepared_download.manifest -eq $script:updateManifest -and
            $prepared_download.names[0] -eq 'payload.zip'
        }
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }

    It 'passes the resolved nightly version with the prepared payload' {
        $script:updateManifest.version = 'nightly'
        Mock nightly_version { 'nightly-20261218' }

        update 'demo' $false $false $false $true @{}

        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter {
            $version -eq 'nightly-20261218' -and !$check_hash
        }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $prepared_download.version -eq 'nightly-20261218' -and $prepared_download.manifest.version -eq 'nightly'
        }
    }

    It 'keeps the installed app and removes staging files if preparation fails' {
        Mock Invoke-ScoopDownload {
            'partial' | Set-Content (Join-Path $dir 'payload.zip')
            throw 'Download preparation failed'
        }

        { update 'demo' $false $false $false $true @{} } | Should -Throw '*Download preparation failed*'

        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }

    It 'installs snapshot dependencies before uninstalling without fetching the root manifest again' {
        $script:updateManifest | Add-Member depends @('extras/runtime', 'extras/runtime')
        $script:updateEvents = @()
        Mock Get-Manifest { throw 'The root manifest is no longer available.' }
        Mock Get-Manifest { 'runtime', [pscustomobject]@{ version = '1.0' }, 'extras', $null } -ParameterFilter { $app -eq 'extras/runtime' }
        Mock Get-InstallationHelper { 'helper' }
        Mock Get-InstallationHelper {} -ParameterFilter { $Manifest -ne $script:updateManifest }
        Mock Get-Manifest { 'helper', [pscustomobject]@{ version = '1.0' }, $null, $null } -ParameterFilter { $app -eq 'helper' }
        Mock Invoke-Installer { $script:updateEvents += 'uninstall' }
        Mock install_app { $script:updateEvents += $app }
        Mock installed { $script:updateEvents -contains $app }

        update 'demo' $true $false $false $false @{}

        $script:updateEvents | Should -Be @('helper', 'extras/runtime', 'uninstall', 'demo')
        Should -Invoke Get-Manifest -Times 0 -Exactly -ParameterFilter { $app -eq 'demo' }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $app -eq 'extras/runtime' -and $global -and $architecture -eq '64bit' -and !$prepared_download
        }
        Should -Invoke Get-InstallationHelper -Times 1 -Exactly -ParameterFilter {
            $Manifest -eq $script:updateManifest -and $Architecture -eq '64bit'
        }
    }

    It 'keeps the installed app when dependency resolution fails' {
        Mock Get-Dependency { throw 'Dependency resolution failed' }

        { update 'demo' $false $false $false $false @{} } | Should -Throw '*Dependency resolution failed*'

        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        Should -Invoke install_app -Times 0 -Exactly
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }

    It 'keeps the installed app when installing a missing dependency fails' {
        Mock Get-Dependency { 'extras/runtime'; 'demo' }
        Mock install_app { throw 'Dependency installation failed' }

        { update 'demo' $false $false $false $false @{} } | Should -Throw '*Dependency installation failed*'

        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }

    It 'keeps the installed app when a dependency installation returns without installing it' {
        Mock Get-Dependency { 'extras/runtime'; 'demo' }

        { update 'demo' $false $false $false $false @{} } | Should -Throw "*Couldn't install dependency*"

        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }

    It 'keeps prepared files available when app cleanup runs during the update' {
        New-Item (Join-Path $TestDrive 'demo/1.0') -ItemType Directory -Force | Out-Null
        # Windows enumerates directories beginning with a dot during cleanup.
        Mock Get-ChildItem {
            Get-Item -Path (Join-Path $Path '*') -Force | ForEach-Object {
                if ($Name) { $_.Name } else { $_ }
            }
        } -ParameterFilter { $Path -eq (Join-Path $TestDrive 'demo') }
        Mock Invoke-ScoopDownload {
            'prepared' | Set-Content (Join-Path $dir 'payload.zip')
            cleanup $app $false $false $false
            'payload.zip'
        }
        Mock install_app {
            Join-Path $prepared_download.directory 'payload.zip' | Should -Exist
        }

        update 'demo' $false $false $false $true @{}

        Should -Invoke install_app -Times 1 -Exactly
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }
}
