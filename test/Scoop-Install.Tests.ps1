BeforeAll {
    . "$PSScriptRoot\Scoop-TestLib.ps1"
    . "$PSScriptRoot\..\lib\core.ps1"
    . "$PSScriptRoot\..\lib\system.ps1"
    . "$PSScriptRoot\..\lib\manifest.ps1"
    . "$PSScriptRoot\..\lib\install.ps1"
}

Describe 'appname_from_url' -Tag 'Scoop' {
    It 'should extract the correct name' {
        appname_from_url 'https://example.org/directory/foobar.json' | Should -Be 'foobar'
    }
}

Describe 'install_app with prepared downloads' -Tag 'Scoop' {
    BeforeAll {
        . "$PSScriptRoot\..\lib\json.ps1"
        . "$PSScriptRoot\..\lib\decompress.ps1"
        . "$PSScriptRoot\..\lib\shortcuts.ps1"
        . "$PSScriptRoot\..\lib\psmodules.ps1"
    }

    BeforeEach {
        $testDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $installDir = Join-Path $testDir 'installed'
        $downloadDir = Join-Path $testDir 'prepared'
        New-Item $downloadDir -ItemType Directory -Force | Out-Null
        $prepared = @{
            app       = 'demo'
            manifest  = [pscustomobject]@{ version = '2.0'; url = 'https://example.org/payload.bin'; hash = 'snapshot-hash' }
            bucket    = $null
            url       = 'https://example.invalid/demo.json'
            directory = $downloadDir
            names     = @('payload.bin')
        }

        Mock versiondir { $installDir }
        Mock get_config { $false }
        Mock ensure_install_dir_not_in_path {}
        Mock link_current { param($versiondir) $versiondir }
        Mock Invoke-Extraction {}
        Mock save_installed_manifest { throw 'The prepared manifest must be used without fetching it again.' }
        Mock save_install_info {}
        Mock success {}
    }

    It 'stores the manifest used to prepare the payload without fetching it again' {
        'prepared payload' | Set-Content (Join-Path $downloadDir 'payload.bin')

        install_app 'demo' '64bit' $false @{} $true $true $prepared

        $savedManifest = Get-Content (Join-Path $installDir 'scoop-manifest.json') -Raw | ConvertFrom-Json
        $savedManifest.version | Should -Be '2.0'
        $savedManifest.hash | Should -Be 'snapshot-hash'
        Get-Content (Join-Path $installDir 'payload.bin') | Should -Be 'prepared payload'
        Should -Invoke save_installed_manifest -Times 0
        Should -Invoke success -Times 1
    }

    It 'keeps the prepared nightly version when installation crosses midnight' {
        $prepared.manifest.version = 'nightly'
        $prepared.version = 'nightly-20261218'
        'prepared payload' | Set-Content (Join-Path $downloadDir 'payload.bin')
        Mock nightly_version { 'nightly-20261219' }

        install_app 'demo' '64bit' $false @{} $true $true $prepared

        Should -Invoke nightly_version -Times 0 -Exactly
        Should -Invoke versiondir -Times 1 -Exactly -ParameterFilter { $version -eq 'nightly-20261218' }
        Should -Invoke success -Times 1 -Exactly -ParameterFilter { $msg -like '*nightly-20261218*' }
    }

    It 'stops before extraction and success when a prepared file cannot be moved' {
        $ErrorActionPreference = 'Continue'

        { install_app 'demo' '64bit' $false @{} $true $true $prepared } | Should -Throw

        Should -Invoke Invoke-Extraction -Times 0
        Should -Invoke success -Times 0
        Join-Path $installDir 'scoop-manifest.json' | Should -Not -Exist
    }

    It 'moves a shared download filename once while preserving extraction names' {
        $prepared.names = @('payload.bin', 'payload.bin')
        'prepared payload' | Set-Content (Join-Path $downloadDir 'payload.bin')

        install_app 'demo' '64bit' $false @{} $true $true $prepared

        Get-Content (Join-Path $installDir 'payload.bin') | Should -Be 'prepared payload'
        Should -Invoke Invoke-Extraction -Times 1 -Exactly -ParameterFilter { $Name.Count -eq 2 }
        Should -Invoke success -Times 1 -Exactly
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
