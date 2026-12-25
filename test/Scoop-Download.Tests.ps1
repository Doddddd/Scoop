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

    It 'supports streaming copies with <algorithm> hashes' -TestCases @(
        @{ algorithm = 'md5' }
        @{ algorithm = 'sha1' }
        @{ algorithm = 'sha256' }
        @{ algorithm = 'sha512' }
    ) {
        param($algorithm)

        $source = Join-Path $TestDrive 'hash-source.bin'
        $target = Join-Path $TestDrive 'hash-target.bin'
        $url = 'https://example.org/hash-source.bin'
        [System.IO.File]::WriteAllBytes($source, [byte[]](0..255))
        $expected = (Get-FileHash -LiteralPath $source -Algorithm $algorithm).Hash.ToLowerInvariant()

        $ok, $err = check_hash $source ($algorithm + ':' + $expected) 'test app' $target

        $ok | Should -BeTrue
        $err | Should -BeNullOrEmpty
        (Get-FileHash -LiteralPath $target -Algorithm $algorithm).Hash.ToLowerInvariant() | Should -Be $expected
    }

    It 'copies and reports SHA256 when the manifest has no hash' {
        $source = Join-Path $TestDrive 'unhashed-source.bin'
        $target = Join-Path $TestDrive 'unhashed-target.bin'
        $url = 'https://example.org/unhashed-source.bin'
        [System.IO.File]::WriteAllText($source, 'unhashed payload')
        $expected = (Get-FileHash -LiteralPath $source -Algorithm SHA256).Hash.ToLowerInvariant()
        Mock warn {}

        $ok, $err = check_hash $source $null 'test app' $target

        $ok | Should -BeTrue
        $err | Should -BeNullOrEmpty
        Get-Content -LiteralPath $target | Should -Be 'unhashed payload'
        Should -Invoke warn -Times 1 -Exactly -ParameterFilter { $msg -match $expected }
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
        # A wildcard lookup would incorrectly validate the unrelated payload.
        $manifest.hash = (Get-FileHash -LiteralPath $other).Hash
        Mock Test-Aria2Enabled { $false }
        Mock Invoke-CachedDownload {}
        Mock new_issue_msg { return 'hash check failed' }
        Mock abort { throw $msg }

        { Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $downloadDir $false $true } | Should -Throw '*hash check failed*'

        Should -Invoke Invoke-CachedDownload -Times 1 -Exactly -ParameterFilter { $to -eq $target -and !$use_cache }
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
            $LiteralPath -eq $cached -and $Destination -eq (Join-Path $missingDir 'payload.bin') -and $ErrorAction -eq 'Stop'
        }
    }
}

Describe 'Invoke-ScoopDownload cache preparation' -Tag 'Scoop' {
    BeforeAll {
        . "$PSScriptRoot\..\lib\buckets.ps1"
    }

    BeforeEach {
        $cachedir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $installDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item $cachedir, $installDir -ItemType Directory | Out-Null
        $script:cachePayload = 'new payload'
        $hashSource = Join-Path $TestDrive 'expected-payload.bin'
        [System.IO.File]::WriteAllText($hashSource, $script:cachePayload)
        $manifest = [pscustomobject]@{
            url = 'https://example.org/payload.bin'
            hash = (Get-FileHash -LiteralPath $hashSource -Algorithm SHA256).Hash.ToLowerInvariant()
        }
        $script:preparedCache = cache_path 'demo' '2.0' $manifest.url
        Mock Start-Download {
            [System.IO.File]::WriteAllText($to, $script:cachePayload)
        }
    }

    It 'does not reuse an unfinished aria2 payload with the default downloader' {
        Mock Test-Aria2Enabled { $false }
        [System.IO.File]::WriteAllText($script:preparedCache, 'partial')
        [System.IO.File]::WriteAllText("$script:preparedCache.aria2__temp", 'partial')

        Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $installDir $true $false | Should -Be 'payload.bin'

        Should -Invoke Start-Download -Times 1 -Exactly
        Get-Content -LiteralPath (Join-Path $installDir 'payload.bin') | Should -Be $script:cachePayload
        Test-Path -LiteralPath "$script:preparedCache.aria2__temp" | Should -BeFalse
    }

    It 'prepares and reuses the standard cache without a second default download (UseCache = <useCache>)' -TestCases @(
        @{ useCache = $true }
        @{ useCache = $false }
    ) {
        param($useCache)

        Mock Test-Aria2Enabled { $false }
        $initialPayload = if ($useCache) { $script:cachePayload } else { 'old payload' }
        [System.IO.File]::WriteAllText($script:preparedCache, $initialPayload)

        $names = @(Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $cachedir $useCache $true)

        $names | Should -Be @('payload.bin')
        Get-Content -LiteralPath $script:preparedCache | Should -Be $script:cachePayload
        Join-Path $cachedir 'payload.bin' | Should -Not -Exist

        Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $installDir $true $true | Should -Be 'payload.bin'

        Get-Content -LiteralPath (Join-Path $installDir 'payload.bin') | Should -Be $script:cachePayload
        $script:preparedCache | Should -Exist
        $expectedDownloads = if ($useCache) { 0 } else { 1 }
        Should -Invoke Start-Download -Times $expectedDownloads -Exactly
    }

    It 'prepares and reuses the standard cache without a second aria2 download (UseCache = <useCache>)' -TestCases @(
        @{ useCache = $true }
        @{ useCache = $false }
    ) {
        param($useCache)

        Mock Test-Aria2Enabled { $true }
        Mock get_config {
            if ($name -eq 'PROXY') { return 'none' }
            return $default
        }
        Mock Get-HelperPath { 'aria2c' }
        Mock get_filename_from_metalink { $null }
        Mock Invoke-Command {
            [System.IO.File]::WriteAllText($script:preparedCache, $script:cachePayload)
            $global:LASTEXITCODE = 0
        }
        $initialPayload = if ($useCache) { $script:cachePayload } else { 'old payload' }
        [System.IO.File]::WriteAllText($script:preparedCache, $initialPayload)

        $names = @(Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $cachedir $useCache $true)

        $names | Should -Be @('payload.bin')
        Get-Content -LiteralPath $script:preparedCache | Should -Be $script:cachePayload
        Join-Path $cachedir 'payload.bin' | Should -Not -Exist

        Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $installDir $true $true | Should -Be 'payload.bin'

        Get-Content -LiteralPath (Join-Path $installDir 'payload.bin') | Should -Be $script:cachePayload
        $script:preparedCache | Should -Exist
        $expectedDownloads = if ($useCache) { 0 } else { 1 }
        Should -Invoke Invoke-Command -Times $expectedDownloads -Exactly
        Should -Invoke Start-Download -Times 0 -Exactly
    }


    It 'redownloads partial aria2 payloads on fallback without discarding completed cache entries (CheckHash = <checkHash>)' -TestCases @(
        @{ checkHash = $true }
        @{ checkHash = $false }
    ) {
        param($checkHash)

        $secondUrl = 'https://example.org/other.bin'
        $secondCache = cache_path 'demo' '2.0' $secondUrl
        $manifest.url = @($manifest.url, $secondUrl)
        $manifest.hash = @($manifest.hash, $manifest.hash)
        [System.IO.File]::WriteAllText($secondCache, $script:cachePayload)
        $control = "$script:preparedCache.aria2"
        $neighbor = "$script:preparedCache.aria2.backup"
        [System.IO.File]::WriteAllText($neighbor, 'unrelated control backup')
        Mock Test-Aria2Enabled { $true }
        Mock get_config {
            if ($name -eq 'PROXY') { return 'none' }
            return $default
        }
        Mock Get-HelperPath { 'aria2c' }
        Mock get_filename_from_metalink { $null }
        Mock Invoke-Command {
            [System.IO.File]::WriteAllText($script:preparedCache, 'partial payload')
            [System.IO.File]::WriteAllText($control, 'partial control')
            $global:LASTEXITCODE = 1
        }

        $names = @(Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $installDir $true $checkHash)

        $names | Should -Be @('payload.bin', 'other.bin')
        Get-Content -LiteralPath (Join-Path $installDir 'payload.bin') | Should -Be $script:cachePayload
        Get-Content -LiteralPath (Join-Path $installDir 'other.bin') | Should -Be $script:cachePayload
        Get-Content -LiteralPath $secondCache | Should -Be $script:cachePayload
        Test-Path -LiteralPath $control | Should -BeFalse
        Get-Content -LiteralPath $neighbor | Should -Be 'unrelated control backup'
        Should -Invoke Invoke-Command -Times 1 -Exactly
        Should -Invoke Start-Download -Times 1 -Exactly -ParameterFilter { $url -eq 'https://example.org/payload.bin' }
        Should -Invoke Start-Download -Times 0 -Exactly -ParameterFilter { $url -eq $secondUrl }
    }

    It 'removes an existing aria2 payload and its exact control file before a forced refresh' {
        $control = "$script:preparedCache.aria2"
        $neighbor = "$script:preparedCache.unrelated"
        [System.IO.File]::WriteAllText($script:preparedCache, 'old payload')
        [System.IO.File]::WriteAllText($control, 'old control')
        [System.IO.File]::WriteAllText($neighbor, 'unrelated file')
        Mock Test-Aria2Enabled { $true }
        Mock get_config {
            if ($name -eq 'PROXY') { return 'none' }
            return $default
        }
        Mock Get-HelperPath { 'aria2c' }
        Mock get_filename_from_metalink { $null }
        Mock Invoke-Command {
            Test-Path -LiteralPath $script:preparedCache | Should -BeFalse
            Test-Path -LiteralPath $control | Should -BeFalse
            Get-Content -LiteralPath $neighbor | Should -Be 'unrelated file'
            [System.IO.File]::WriteAllText($script:preparedCache, $script:cachePayload)
            $global:LASTEXITCODE = 0
        }

        Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $cachedir $false $true | Should -Be 'payload.bin'

        Get-Content -LiteralPath $script:preparedCache | Should -Be $script:cachePayload
        Get-Content -LiteralPath $neighbor | Should -Be 'unrelated file'
        Should -Invoke Invoke-Command -Times 1 -Exactly
        Should -Invoke Start-Download -Times 0 -Exactly
    }

    It 'preserves similarly named files when an aria2 cache entry fails verification' {
        $neighbor = "$script:preparedCache.aria2.backup"
        [System.IO.File]::WriteAllText($neighbor, 'unrelated backup')
        [System.IO.File]::WriteAllText($script:preparedCache, 'invalid payload')
        Mock Test-Aria2Enabled { $true }
        Mock get_config { 'none' } -ParameterFilter { $name -eq 'PROXY' }
        Mock new_issue_msg { 'hash check failed' }
        Mock abort { throw $msg }

        { Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $cachedir $true $true } | Should -Throw '*hash check failed*'

        $script:preparedCache | Should -Not -Exist
        Get-Content -LiteralPath $neighbor | Should -Be 'unrelated backup'
    }

    It 'stops an aria2 refresh when the old cache cannot be removed' {
        [System.IO.File]::WriteAllText($script:preparedCache, 'old payload')
        Mock Test-Aria2Enabled { $true }
        Mock get_config {
            if ($name -eq 'PROXY') { return 'none' }
            return $default
        }
        Mock Get-HelperPath { 'aria2c' }
        Mock Remove-Item { throw 'Cache is locked.' } -ParameterFilter { $LiteralPath -eq $script:preparedCache }
        Mock Invoke-Command { throw 'aria2 must not run with the old cache.' }

        { Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $cachedir $false $true } | Should -Throw '*Cache is locked*'

        Get-Content -LiteralPath $script:preparedCache | Should -Be 'old payload'
        Should -Invoke Remove-Item -Times 1 -Exactly -ParameterFilter {
            $LiteralPath -eq $script:preparedCache -and $Force -and $ErrorAction -eq 'Stop'
        }
        Should -Invoke Invoke-Command -Times 0 -Exactly
    }

    It 'does not remove an unrelated filename from cache when a refresh hash check fails' {
        $other = Join-Path $cachedir 'payload.bin'
        [System.IO.File]::WriteAllText($other, 'unrelated cache file')
        $manifest.hash = '0' * 64
        Mock Test-Aria2Enabled { $false }
        Mock new_issue_msg { 'hash check failed' }
        Mock abort { throw $msg }

        { Invoke-ScoopDownload 'demo' '2.0' $manifest 'main' '64bit' $cachedir $false $true } | Should -Throw '*hash check failed*'

        $script:preparedCache | Should -Not -Exist
        Get-Content -LiteralPath $other | Should -Be 'unrelated cache file'
        Should -Invoke Start-Download -Times 1 -Exactly
    }
}
