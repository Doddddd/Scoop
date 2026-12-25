BeforeAll {
    . "$PSScriptRoot\Scoop-TestLib.ps1"
    . "$PSScriptRoot\..\lib\core.ps1"
    . "$PSScriptRoot\..\lib\system.ps1"
    . "$PSScriptRoot\..\lib\manifest.ps1"
    . "$PSScriptRoot\..\lib\install.ps1"
}

Describe 'test_version_chars' -Tag 'Scoop' {
    It 'does not allow versions to alias another directory on Windows' {
        foreach ($version in @('.', '..', '...', 'current', 'CURRENT.', '1.0.', '1/2', '')) {
            test_version_chars $version | Should -BeFalse
        }
        test_version_chars '1.0.0-rc.1+4' | Should -BeTrue
    }
}

Describe 'appname_from_url' -Tag 'Scoop' {
    It 'should extract the correct name' {
        appname_from_url 'https://example.org/directory/foobar.json' | Should -Be 'foobar'
    }
}

Describe 'install_app update switching' -Tag 'Scoop' {
    BeforeAll {
        . "$PSScriptRoot\..\lib\json.ps1"
        . "$PSScriptRoot\..\lib\download.ps1"
        . "$PSScriptRoot\..\lib\decompress.ps1"
        . "$PSScriptRoot\..\lib\shortcuts.ps1"
        . "$PSScriptRoot\..\lib\psmodules.ps1"
        . "$PSScriptRoot\..\lib\versions.ps1"
    }

    BeforeEach {
        $testDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $script:appDirectory = Join-Path $testDir 'demo'
        $oldDirectory = Join-Path $script:appDirectory '1.0'
        $installDir = Join-Path $script:appDirectory '2.0'
        New-Item $oldDirectory -ItemType Directory -Force | Out-Null
        'old payload' | Set-Content (Join-Path $oldDirectory 'payload.bin')
        '{}' | Set-Content (Join-Path $oldDirectory 'scoop-install.json')
        $script:currentTarget = $oldDirectory
        $script:installEvents = @()
        $script:newManifest = [pscustomobject]@{ version = '2.0'; url = 'https://example.org/payload.bin' }
        $script:oldManifest = [pscustomobject]@{ version = '1.0' }
        $updateContext = @{
            app              = 'demo'
            manifest         = $script:newManifest
            bucket           = 'main'
            url              = $null
            version          = '2.0'
            old_manifest     = $script:oldManifest
            old_directory    = $oldDirectory
            old_architecture = '64bit'
        }

        Mock appdir { $script:appDirectory }
        Mock versiondir { Join-Path $script:appDirectory $version }
        Mock get_config { $false }
        Mock Get-Manifest { 'demo', $script:newManifest, 'main', $null }
        Mock Invoke-ScoopDownload {
            $script:installEvents += 'download'
            'new payload' | Set-Content (Join-Path $dir 'payload.bin')
            'payload.bin'
        }
        Mock Invoke-Extraction { $script:installEvents += 'extract' }
        Mock Invoke-HookScript { $script:installEvents += $HookType }
        Mock Invoke-Installer { $script:installEvents += 'installer' }
        Mock ensure_install_dir_not_in_path {}
        Mock link_current {
            $script:installEvents += "link:$versiondir"
            $script:currentTarget = $versiondir
            $versiondir
        }
        Mock rm_shims { $script:installEvents += "remove-shims:$($manifest.version)" }
        Mock rm_startmenu_shortcuts { $script:installEvents += "remove-shortcuts:$($manifest.version)" }
        Mock uninstall_psmodule { $script:installEvents += "remove-module:$($manifest.version)" }
        Mock env_rm_path { $script:installEvents += "remove-path:$($manifest.version)" }
        Mock env_rm { $script:installEvents += "remove-env:$($manifest.version)" }
        Mock create_shims { $script:installEvents += "create-shims:$($manifest.version)" }
        Mock create_startmenu_shortcuts { $script:installEvents += "create-shortcuts:$($manifest.version)" }
        Mock install_psmodule { $script:installEvents += "create-module:$($manifest.version)" }
        Mock env_add_path { $script:installEvents += "create-path:$($manifest.version)" }
        Mock env_set { $script:installEvents += "create-env:$($manifest.version)" }
        Mock persist_data {}
        Mock persist_permission {}
        Mock save_installed_manifest { $script:newManifest | ConvertTo-Json | Set-Content (Join-Path $dir 'scoop-manifest.json') }
        Mock save_install_info { $info | ConvertTo-Json | Set-Content (Join-Path $dir 'scoop-install.json') }
        Mock abort { throw $msg }
        Mock success {}
    }

    It 'installs from the cache before switching current and keeps the old version' {
        Mock Invoke-Installer {
            $script:installEvents += 'installer'
            $script:currentTarget | Should -Be $updateContext.old_directory
            Get-Content (Join-Path $script:currentTarget 'payload.bin') | Should -Be 'old payload'
        }

        install_app 'main/demo' '64bit' $false @{} $true $true $updateContext

        $savedManifest = Get-Content (Join-Path $installDir 'scoop-manifest.json') -Raw | ConvertFrom-Json
        $savedManifest.version | Should -Be '2.0'
        Get-Content (Join-Path $installDir 'payload.bin') | Should -Be 'new payload'
        Get-Content (Join-Path $oldDirectory 'payload.bin') | Should -Be 'old payload'
        $script:currentTarget | Should -Be $installDir
        $script:installEvents.IndexOf('installer') | Should -BeLessThan $script:installEvents.IndexOf("link:$installDir")
        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter { $use_cache -and $check_hash -and $manifest -eq $script:newManifest }
        Should -Invoke Invoke-Installer -Times 0 -Exactly -ParameterFilter { $Uninstall }
        Should -Invoke Get-Manifest -Times 0 -Exactly
        Should -Invoke save_installed_manifest -Times 0 -Exactly
        Should -Invoke success -Times 1 -Exactly
    }

    It 'persists the checked URL manifest without fetching it again or saving hook mutations' {
        $updateContext.bucket = $null
        $updateContext.url = 'https://example.org/demo.json'
        Mock Invoke-Installer { $manifest.version = 'changed' }
        Mock Get-Manifest { throw 'Unexpected manifest request' }
        Mock save_installed_manifest { throw 'Unexpected manifest request' }

        install_app $updateContext.url '64bit' $false @{} $true $true $updateContext

        (parse_json (Join-Path $installDir 'scoop-manifest.json')).version | Should -Be '2.0'
        (parse_json (Join-Path $installDir 'scoop-install.json')).url | Should -Be $updateContext.url
    }

    It 'keeps the old installation active if the new manifest cannot be saved' {
        Mock Out-UTF8File { throw 'Cannot write manifest' }

        { install_app 'main/demo' '64bit' $false @{} $true $true $updateContext } | Should -Throw '*Cannot write manifest*'

        $updateContext.prepared | Should -Not -BeTrue
        Should -Invoke rm_shims -Times 0 -Exactly
        Should -Invoke link_current -Times 0 -Exactly
    }

    It 'uses the resolved nightly version even when installation crosses midnight' {
        $script:newManifest.version = 'nightly'
        $updateContext.version = 'nightly-20261218'
        Mock nightly_version { 'nightly-20261219' }

        install_app 'main/demo' '64bit' $false @{} $true $true $updateContext

        Should -Invoke nightly_version -Times 0 -Exactly
        Should -Invoke versiondir -Times 1 -Exactly -ParameterFilter { $version -eq 'nightly-20261218' }
        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter { $version -eq 'nightly-20261218' -and !$check_hash }
        Should -Invoke success -Times 1 -Exactly -ParameterFilter { $msg -like '*nightly-20261218*' }
    }

    It 'will not install a different version from the one prepared during update' {
        $script:newManifest.version = '3.0'

        { install_app 'main/demo' '64bit' $false @{} $true $true $updateContext } | Should -Throw '*changed during update*'

        Should -Invoke Invoke-ScoopDownload -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
    }

    It 'keeps current and old integration unchanged when copying cached files fails' {
        Mock Invoke-ScoopDownload { throw 'Cached download copy failed' }

        { install_app 'main/demo' '64bit' $false @{} $true $true $updateContext } | Should -Throw '*Cached download copy failed*'

        $script:currentTarget | Should -Be $oldDirectory
        Should -Invoke Invoke-Extraction -Times 0 -Exactly
        Should -Invoke link_current -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        Should -Invoke success -Times 0 -Exactly
    }

    It 'keeps current and old integration unchanged when the new installer fails' {
        Mock Invoke-Installer { throw 'New installer failed' }

        { install_app 'main/demo' '64bit' $false @{} $true $true $updateContext } | Should -Throw '*New installer failed*'

        $script:currentTarget | Should -Be $oldDirectory
        Get-Content (Join-Path $oldDirectory 'payload.bin') | Should -Be 'old payload'
        Should -Invoke link_current -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        Join-Path $installDir 'scoop-install.json' | Should -Not -Exist
    }

    It 'respects the caller error preference for an ordinary install' {
        $ErrorActionPreference = 'Continue'
        Mock Invoke-Installer { $script:installerPreference = $ErrorActionPreference }

        install_app 'main/demo' '64bit' $false @{}

        $script:installerPreference | Should -Be 'Continue'
    }

    It 'treats non-terminating installation errors as failures before switching current' {
        Mock Invoke-Installer { Write-Error 'Installer reported an error' }

        { install_app 'main/demo' '64bit' $false @{} $true $true $updateContext } | Should -Throw '*Installer reported an error*'

        $script:currentTarget | Should -Be $oldDirectory
        Should -Invoke link_current -Times 0 -Exactly
        Should -Invoke success -Times 0 -Exactly
    }

    It 'does not switch to an installation directory deleted by a hook' {
        Mock Invoke-Installer { Remove-Item -LiteralPath $Path -Recurse -Force }

        { install_app 'main/demo' '64bit' $false @{} $true $true $updateContext } | Should -Throw '*no longer exists*'

        $script:currentTarget | Should -Be $oldDirectory
        Should -Invoke link_current -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
    }
}

Describe 'find_dir_or_subdir' -Tag 'Scoop' {
    It 'allows an unset user PATH during an update' {
        $ErrorActionPreference = 'Stop'

        $fixed, $removed = find_dir_or_subdir $null 'C:\apps\demo'

        $fixed | Should -BeNullOrEmpty
        $removed | Should -BeNullOrEmpty
    }
}

Describe 'env add and remove path' -Tag 'Scoop', 'Windows' {
    BeforeAll {
        # test data
        $manifest = @{
            'env_add_path' = @('foo', 'bar', '.', '..')
        }
        $testdir = Join-Path $PSScriptRoot 'path-test-directory'
        $global = $false
    }

    It 'should concat the correct path' {
        Mock Add-Path {}
        Mock Remove-Path {}

        # adding
        env_add_path $manifest $testdir $global
        Should -Invoke -CommandName Add-Path -Times 1 -ParameterFilter { $Path -like "$testdir\foo" }
        Should -Invoke -CommandName Add-Path -Times 1 -ParameterFilter { $Path -like "$testdir\bar" }
        Should -Invoke -CommandName Add-Path -Times 1 -ParameterFilter { $Path -like $testdir }
        Should -Invoke -CommandName Add-Path -Times 0 -ParameterFilter { $Path -like $PSScriptRoot }

        env_rm_path $manifest $testdir $global
        Should -Invoke -CommandName Remove-Path -Times 1 -ParameterFilter { $Path -like "$testdir\foo" }
        Should -Invoke -CommandName Remove-Path -Times 1 -ParameterFilter { $Path -like "$testdir\bar" }
        Should -Invoke -CommandName Remove-Path -Times 1 -ParameterFilter { $Path -like $testdir }
        Should -Invoke -CommandName Remove-Path -Times 0 -ParameterFilter { $Path -like $PSScriptRoot }
    }
}

Describe 'shim_def' -Tag 'Scoop' {
    It 'should use strings correctly' {
        $target, $name, $shimArgs = shim_def 'command.exe'
        $target | Should -Be 'command.exe'
        $name | Should -Be 'command'
        $shimArgs | Should -BeNullOrEmpty
    }

    It 'should expand the array correctly' {
        $target, $name, $shimArgs = shim_def @('foo.exe', 'bar')
        $target | Should -Be 'foo.exe'
        $name | Should -Be 'bar'
        $shimArgs | Should -BeNullOrEmpty

        $target, $name, $shimArgs = shim_def @('foo.exe', 'bar', '--test')
        $target | Should -Be 'foo.exe'
        $name | Should -Be 'bar'
        $shimArgs | Should -Be '--test'
    }
}

Describe 'persist_def' -Tag 'Scoop' {
    It 'parses string correctly' {
        $source, $target = persist_def 'test'
        $source | Should -Be 'test'
        $target | Should -Be 'test'
    }

    It 'should handle sub-folder' {
        $source, $target = persist_def 'foo/bar'
        $source | Should -Be 'foo/bar'
        $target | Should -Be 'foo/bar'
    }

    It 'should handle arrays' {
        # both specified
        $source, $target = persist_def @('foo', 'bar')
        $source | Should -Be 'foo'
        $target | Should -Be 'bar'

        # only first specified
        $source, $target = persist_def @('foo')
        $source | Should -Be 'foo'
        $target | Should -Be 'foo'

        # null value specified
        $source, $target = persist_def @('foo', $null)
        $source | Should -Be 'foo'
        $target | Should -Be 'foo'
    }
}
