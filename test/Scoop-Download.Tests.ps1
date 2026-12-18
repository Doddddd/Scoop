BeforeAll {
    . "$PSScriptRoot\Scoop-TestLib.ps1"
    . "$PSScriptRoot\..\lib\core.ps1"
    . "$PSScriptRoot\..\lib\manifest.ps1"
    . "$PSScriptRoot\..\lib\download.ps1"
    # The downloader resolves script:url explicitly; Pester's BeforeAll functions are local.
    $script:originalDownloadUrl = Get-Item Function:script:url -ErrorAction SilentlyContinue
    Set-Item Function:script:url ${function:url}
}

AfterAll {
    if ($script:originalDownloadUrl) {
        Set-Item Function:script:url $script:originalDownloadUrl.ScriptBlock
    } else {
        Remove-Item Function:script:url -ErrorAction SilentlyContinue
    }
}

Describe 'Test-Aria2Enabled' -Tag 'Scoop' {
    It 'should return true if aria2 is installed' {
        Mock Test-HelperInstalled { $true }
        Mock get_config { $true }
        Test-Aria2Enabled | Should -BeTrue
    }

    It 'should return false if aria2 is not installed' {
        Mock Test-HelperInstalled { $false }
        Mock get_config { $false }
        Test-Aria2Enabled | Should -BeFalse

        Mock Test-HelperInstalled { $false }
        Mock get_config { $true }
        Test-Aria2Enabled | Should -BeFalse

        Mock Test-HelperInstalled { $true }
        Mock get_config { $false }
        Test-Aria2Enabled | Should -BeFalse
    }
}

Describe 'url_filename' -Tag 'Scoop' {
    It 'should extract the real filename from an url' {
        url_filename 'http://example.org/foo.txt' | Should -Be 'foo.txt'
        url_filename 'http://example.org/foo.txt?var=123' | Should -Be 'foo.txt'
    }

    It 'can be tricked with a hash to override the real filename' {
        url_filename 'http://example.org/foo-v2.zip#/foo.zip' | Should -Be 'foo.zip'
    }
}

Describe 'url_remote_filename' -Tag 'Scoop' {
    It 'should extract the real filename from an url' {
        url_remote_filename 'http://example.org/foo.txt' | Should -Be 'foo.txt'
        url_remote_filename 'http://example.org/foo.txt?var=123' | Should -Be 'foo.txt'
    }

    It 'can not be tricked with a hash to override the real filename' {
        url_remote_filename 'http://example.org/foo-v2.zip#/foo.zip' | Should -Be 'foo-v2.zip'
    }
}

Describe 'check_hash' -Tag 'Scoop' {
    It 'removes only the literal destination when its name contains wildcard characters' {
        $source = Join-Path $TestDrive 'source.bin'
        $target = Join-Path $TestDrive 'payload[12].bin'
        $other = Join-Path $TestDrive 'payload1.bin'
        [System.IO.File]::WriteAllText($source, 'download')
        [System.IO.File]::WriteAllText($other, 'unrelated file')
        $url = 'https://example.org/payload.bin'

        $ok, $err = check_hash $source ('0' * 64) 'test app' $target

        $ok | Should -BeFalse
        $err | Should -Match 'Hash check failed'
        Test-Path -LiteralPath $target | Should -BeFalse
        Get-Content -LiteralPath $other | Should -Be 'unrelated file'
    }

    It 'preserves an existing destination when the source cannot be opened' {
        $source = Join-Path $TestDrive 'missing-source.bin'
        $target = Join-Path $TestDrive 'existing-target.bin'
        'existing download' | Set-Content $target
        $url = 'https://example.org/source.bin'

        { check_hash $source ('0' * 64) 'test app' $target } | Should -Throw

        Get-Content $target | Should -Be 'existing download'
    }

    It 'should validate a file while copying it to the install directory' {
        $testDir = Join-Path ([System.IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $testDir | Out-Null
        try {
            $source = Join-Path $testDir 'source.bin'
            $target = Join-Path $testDir 'target.bin'
            $url = 'https://example.org/source.bin'
            [System.IO.File]::WriteAllBytes($source, [byte[]](0..255))
            $expected = (Get-FileHash $source -Algorithm SHA256).Hash.ToLowerInvariant()

            $ok, $err = check_hash $source $expected 'test app' $target

            $ok | Should -BeTrue
            $err | Should -BeNullOrEmpty
            (Get-FileHash $target -Algorithm SHA256).Hash.ToLowerInvariant() | Should -Be $expected

            $ok, $err = check_hash $source ('sha256:' + ('0' * 64)) 'test app' $target

            $ok | Should -BeFalse
            $err | Should -Match 'Hash check failed'
            Test-Path $target | Should -BeFalse
        } finally {
            Remove-Item $testDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Invoke-ScoopDownload preparation failures' -Tag 'Scoop' {
    BeforeAll {
        . "$PSScriptRoot\..\lib\buckets.ps1"
    }

    It 'removes only the literal no-cache download after a hash failure' {
        $cachedir = Join-Path $TestDrive 'no-cache'
        $downloadDir = Join-Path $TestDrive 'downloads'
        New-Item $downloadDir -ItemType Directory | Out-Null
        $manifest = [pscustomobject]@{ url = 'https://example.org/payload.bin#/payload[12].bin'; hash = '0' * 64 }
        $target = Join-Path $downloadDir 'payload[12].bin'
        $other = Join-Path $downloadDir 'payload1.bin'
        [System.IO.File]::WriteAllText($target, 'invalid download')
        [System.IO.File]::WriteAllText($other, 'unrelated file')
        Mock Test-Aria2Enabled { $false }
        Mock Invoke-CachedDownload {}
        Mock check_hash { return $false, 'Hash check failed' }
        Mock new_issue_msg { return 'hash check failed' }
        Mock abort { throw $msg }

        { Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $downloadDir $false $true } | Should -Throw '*hash check failed*'

        Should -Invoke Invoke-CachedDownload -Times 1 -Exactly -ParameterFilter { $to -eq $target -and !$use_cache }
        Should -Invoke check_hash -Times 1 -Exactly -ParameterFilter { $file -eq $target }
        Test-Path -LiteralPath $target | Should -BeFalse
        Get-Content -LiteralPath $other | Should -Be 'unrelated file'
    }

    It 'throws when an unchecked cached download cannot be copied to the target' {
        $ErrorActionPreference = 'Continue'
        $cachedir = Join-Path $TestDrive 'cache'
        New-Item $cachedir -ItemType Directory | Out-Null
        $manifest = [pscustomobject]@{ url = 'https://example.org/payload.bin' }
        $cached = cache_path 'demo' '2.0' $manifest.url
        'download' | Set-Content $cached
        $missingDir = Join-Path $TestDrive 'missing/target'
        Mock Test-Aria2Enabled { $false }
        Mock Copy-Item { throw 'Copy to install directory failed.' }

        { Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $missingDir $true $false } | Should -Throw '*Copy to install directory failed*'

        Should -Invoke Copy-Item -Times 1 -Exactly -ParameterFilter {
            $Path -eq $cached -and $Destination -eq (Join-Path $missingDir 'payload.bin') -and $ErrorAction -eq 'Stop'
        }
    }
}
