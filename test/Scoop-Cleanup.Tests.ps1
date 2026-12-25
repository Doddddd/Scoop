BeforeAll {
    . "$PSScriptRoot\..\lib\core.ps1"
    . "$PSScriptRoot\..\lib\help.ps1"
    $cleanupScript = (Resolve-Path (Join-Path $PSScriptRoot '../libexec/scoop-cleanup.ps1')).Path

    function is_admin { return $true }

    function New-TestApp($app, $version, $global = $false) {
        $dir = versiondir $app $version $global
        New-Item $dir -ItemType Directory -Force | Out-Null
        '{}' | Set-Content (Join-Path $dir 'scoop-install.json')
    }
}

Describe 'scoop cleanup' -Tag 'Scoop' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $scoopdir = Join-Path $root 'user'
        $globaldir = Join-Path $root 'global'
        $cachedir = Join-Path $root 'cache'
        $scoopConfig = @{ no_junction = $true }
        New-Item $cachedir -ItemType Directory -Force | Out-Null
    }

    It 'parses the complete command without syntax errors' {
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile(
            $cleanupScript, [ref]$null, [ref]$parseErrors)

        $parseErrors | Should -BeNullOrEmpty
    }

    It 'rejects unknown options and invalid subcommands before cleaning' {
        'partial' | Set-Content (Join-Path $cachedir 'demo.download')
        & $cleanupScript 'cache' 'git'
        $LASTEXITCODE | Should -Be 1
        & $cleanupScript 'cache' '--global'
        $LASTEXITCODE | Should -Be 1
        & $cleanupScript 'unknown'
        $LASTEXITCODE | Should -Be 1
        foreach ($option in @('-a', '--all', '-k', '--cache', '--unknown')) {
            $output = & $cleanupScript $option 6>&1 | Out-String
            $LASTEXITCODE | Should -Be 1
            $output.Trim() | Should -Be "ERROR scoop cleanup: Option $option not recognized."
        }

        Join-Path $cachedir 'demo.download' | Should -Exist
    }

    It 'rejects invalid app names before cleaning any named app' {
        New-TestApp 'git' '2.0'
        New-Item (versiondir 'git' '1.0' $false) -ItemType Directory | Out-Null
        foreach ($target in @('*', 'g*', 'g?t', '[g]it', '..', 'main/..', 'main/git', 'git@1.0', 'scoop')) {
            & $cleanupScript 'app' 'git' $target
            $LASTEXITCODE | Should -Be 1
        }

        versiondir 'git' '1.0' $false | Should -Exist
    }

    It 'does not start cleaning when a named app is missing from the selected scope' {
        New-TestApp 'git' '2.0'
        New-Item (versiondir 'git' '1.0' $false) -ItemType Directory | Out-Null
        New-TestApp 'other' '2.0' $true

        & $cleanupScript 'app' 'git' 'other'
        $LASTEXITCODE | Should -Be 1
        & $cleanupScript 'app' 'git' 'missing'
        $LASTEXITCODE | Should -Be 1

        versiondir 'git' '1.0' $false | Should -Exist
    }

    It 'cleans only the named apps in the specified scope, leaving cache untouched' {
        foreach ($app in @('git', '7zip', 'other')) {
            New-TestApp $app '2.0' $true
            New-Item (versiondir $app '1.0' $true) -ItemType Directory | Out-Null
        }
        New-TestApp 'git' '2.0'
        New-Item (versiondir 'git' '1.0' $false) -ItemType Directory | Out-Null
        'partial' | Set-Content (Join-Path $cachedir 'demo.download')

        & $cleanupScript 'app' 'git' '7zip' '--global'

        $LASTEXITCODE | Should -Be 0
        versiondir 'git' '1.0' $true | Should -Not -Exist
        versiondir '7zip' '1.0' $true | Should -Not -Exist
        versiondir 'git' '2.0' $true | Should -Exist
        versiondir 'other' '1.0' $true | Should -Exist
        versiondir 'git' '1.0' $false | Should -Exist
        Join-Path $cachedir 'demo.download' | Should -Exist
    }

    It 'uses only the selected scope when cleaning all apps and shares the cache across both scopes' {
        New-TestApp 'demo' '2.0'
        New-TestApp 'demo' '3.0' $true
        foreach ($scope in @($false, $true)) {
            New-Item (versiondir 'demo' '1.0' $scope) -ItemType Directory | Out-Null
        }
        foreach ($version in '1.0', '2.0', '3.0') {
            'cached' | Set-Content (Join-Path $cachedir "demo#$version#abc0001.zip")
        }

        & $cleanupScript 'app' '-g'

        $LASTEXITCODE | Should -Be 0
        versiondir 'demo' '1.0' $false | Should -Exist
        versiondir 'demo' '1.0' $true | Should -Not -Exist
        Join-Path $cachedir 'demo#1.0#abc0001.zip' | Should -Exist

        New-Item (versiondir 'demo' '1.0' $true) -ItemType Directory | Out-Null
        & $cleanupScript '-g'

        $LASTEXITCODE | Should -Be 0
        versiondir 'demo' '1.0' $false | Should -Exist
        versiondir 'demo' '1.0' $true | Should -Not -Exist
        Join-Path $cachedir 'demo#1.0#abc0001.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#2.0#abc0001.zip' | Should -Exist
        Join-Path $cachedir 'demo#3.0#abc0001.zip' | Should -Exist
    }

    It 'does not treat an empty global app list as a request to remove the apps directory' {
        New-Item (versiondir 'scoop' 'current' $false) -ItemType Directory -Force | Out-Null

        & $cleanupScript 'app' '-g'

        $LASTEXITCODE | Should -Be 0
        versiondir 'scoop' 'current' $false | Should -Exist
    }

    It 'cleans old versions and cache by default but skips apps with no identifiable current version' {
        New-TestApp 'demo' '2.0'
        New-Item (versiondir 'demo' '1.0' $false) -ItemType Directory | Out-Null
        New-Item (versiondir 'demo' '_2.0.old(1)' $false) -ItemType Directory | Out-Null
        New-Item (Join-Path (appdir 'demo' $false) 'user data') -ItemType Directory | Out-Null
        New-Item (versiondir 'broken' '1.0' $false) -ItemType Directory -Force | Out-Null
        'notes' | Set-Content (Join-Path (appdir 'demo' $false) 'notes.txt')
        'partial' | Set-Content (Join-Path $cachedir 'demo.download')

        & $cleanupScript

        $LASTEXITCODE | Should -Be 0
        versiondir 'demo' '1.0' $false | Should -Not -Exist
        versiondir 'demo' '_2.0.old(1)' $false | Should -Not -Exist
        versiondir 'demo' '2.0' $false | Should -Exist
        versiondir 'broken' '1.0' $false | Should -Exist
        Join-Path (appdir 'demo' $false) 'user data' | Should -Exist
        Join-Path (appdir 'demo' $false) 'notes.txt' | Should -Exist
        Join-Path $cachedir 'demo.download' | Should -Not -Exist
    }

    It 'cleans marked versions and failed reinstalls without deleting untracked user files' {
        New-TestApp 'demo' 'stable'
        (Get-Item (Join-Path (versiondir 'demo' 'stable' $false) 'scoop-install.json')).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-1)
        New-TestApp 'demo' '2.0'
        $failed = "_2.0.failed.$([guid]::NewGuid())"
        foreach ($folder in 'beta', $failed, 'data', '2025-notes') {
            $dir = versiondir 'demo' $folder $false
            New-Item $dir -ItemType Directory | Out-Null
            'file' | Set-Content (Join-Path $dir 'file.txt')
        }
        '{}' | Set-Content (Join-Path (versiondir 'demo' 'beta' $false) 'scoop-manifest.json')
        $settings = Join-Path (versiondir 'demo' 'data' $false) 'install.json'
        'app settings' | Set-Content $settings
        (Get-Item $settings).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-3)

        & $cleanupScript 'app'

        $LASTEXITCODE | Should -Be 0
        versiondir 'demo' 'stable' $false | Should -Not -Exist
        versiondir 'demo' 'beta' $false | Should -Not -Exist
        versiondir 'demo' $failed $false | Should -Not -Exist
        Join-Path (versiondir 'demo' 'data' $false) 'file.txt' | Should -Exist
        Get-Content $settings | Should -Be 'app settings'
        Join-Path (versiondir 'demo' '2025-notes' $false) 'file.txt' | Should -Exist
    }

    It 'does not cross scopes via a linked app directory' -Skip:($env:OS -ne 'Windows_NT') {
        New-TestApp 'demo' '2.0' $true
        $old = versiondir 'demo' '1.0' $true
        New-Item $old, (appsdir $false) -ItemType Directory -Force | Out-Null
        $link = appdir 'demo' $false
        New-Item $link -ItemType Junction -Value (appdir 'demo' $true) | Out-Null
        try {
            & $cleanupScript 'app' 'demo'
            $LASTEXITCODE | Should -Be 0
            $old | Should -Exist
        } finally {
            [IO.Directory]::Delete($link)
        }
    }

    It 'preserves a version activated by reset without junctions (app install.json: <HasOwnFile>)' -ForEach @(
        @{ HasOwnFile = $false }
        @{ HasOwnFile = $true }
    ) {
        foreach ($version in '1.0', '2.0') {
            New-TestApp 'demo' $version
            $dir = versiondir 'demo' $version $false
            @{ version = $version } | ConvertTo-Json | Set-Content (Join-Path $dir 'scoop-manifest.json')
            (Get-Item (Join-Path $dir 'scoop-install.json')).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays([int]$version - 3)
        }

        if ($HasOwnFile) {
            $appFile = Join-Path (versiondir 'demo' '1.0' $false) 'install.json'
            'app settings' | Set-Content $appFile
            (Get-Item $appFile).LastWriteTimeUtc = [DateTime]::UtcNow.AddDays(-5)
        }

        & "$PSScriptRoot\..\libexec\scoop-reset.ps1" 'demo@1.0'
        $LASTEXITCODE | Should -Be 0
        & $cleanupScript 'app' 'demo'

        $LASTEXITCODE | Should -Be 0
        versiondir 'demo' '1.0' $false | Should -Exist
        versiondir 'demo' '2.0' $false | Should -Not -Exist
        if ($HasOwnFile) { Get-Content $appFile | Should -Be 'app settings' }
    }

    It 'unlinks nested junctions without removing the files they point to' -Skip:($env:OS -ne 'Windows_NT') {
        New-TestApp 'demo' '2.0'
        $old = versiondir 'demo' '1.0' $false
        $data = Join-Path $root 'persist'
        New-Item $data, (Join-Path $old 'nested') -ItemType Directory -Force | Out-Null
        '{}' | Set-Content (Join-Path $old 'scoop-manifest.json')
        'saved' | Set-Content (Join-Path $data 'save.txt')
        $link = Join-Path $old 'nested/data'
        New-Item -Path $link -ItemType Junction -Value $data | Out-Null
        attrib +R /L $link

        & $cleanupScript 'app'

        $LASTEXITCODE | Should -Be 0
        $old | Should -Not -Exist
        Join-Path $data 'save.txt' | Should -Exist
    }

    It 'skips an app if the manifest version points outside the version directories' {
        $scoopConfig.no_junction = $false
        New-TestApp 'demo' '2.0'
        $current = versiondir 'demo' 'current' $false
        New-Item $current -ItemType Directory | Out-Null
        '{"version":".."}' | Set-Content (Join-Path $current 'scoop-manifest.json')
        'cached' | Set-Content (Join-Path $cachedir 'demo#2.0#abc0001.zip')

        & $cleanupScript

        $LASTEXITCODE | Should -Be 0
        versiondir 'demo' '2.0' $false | Should -Exist
        Join-Path $cachedir 'demo#2.0#abc0001.zip' | Should -Exist
    }

    It 'keeps the latest version for uninstalled apps and removes invalid files' {
        'old' | Set-Content (Join-Path $cachedir 'demo#1.0.0#abc0004.zip')
        'new' | Set-Content (Join-Path $cachedir 'demo#2.0.0#abc0005.zip')
        'new alternative' | Set-Content (Join-Path $cachedir 'demo#2.0.0#abc0006.zip')
        'older' | Set-Content (Join-Path $cachedir 'numbered#1.9.0#abc0002.zip')
        'newer' | Set-Content (Join-Path $cachedir 'numbered#1.10.0#abc0003.zip')
        'invalid version' | Set-Content (Join-Path $cachedir 'demo#9 bad#abc0001.zip')
        'reserved version' | Set-Content (Join-Path $cachedir 'demo#current#abc0001.zip')
        'invalid app' | Set-Content (Join-Path $cachedir '..#1.0#abc0001.zip')
        'scoop' | Set-Content (Join-Path $cachedir 'scoop#1.0#abc0001.zip')
        'invalid' | Set-Content (Join-Path $cachedir 'invalid')
        'partial old version' | Set-Content (Join-Path $cachedir 'demo#1.0.0#abc0008.zip.download')

        & $cleanupScript 'cache'
        $LASTEXITCODE | Should -Be 0

        Join-Path $cachedir 'demo#1.0.0#abc0004.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#2.0.0#abc0005.zip' | Should -Exist
        Join-Path $cachedir 'demo#2.0.0#abc0006.zip' | Should -Exist
        Join-Path $cachedir 'numbered#1.9.0#abc0002.zip' | Should -Not -Exist
        Join-Path $cachedir 'numbered#1.10.0#abc0003.zip' | Should -Exist
        Join-Path $cachedir 'demo#9 bad#abc0001.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#current#abc0001.zip' | Should -Not -Exist
        Join-Path $cachedir '..#1.0#abc0001.zip' | Should -Not -Exist
        Join-Path $cachedir 'scoop#1.0#abc0001.zip' | Should -Exist
        Join-Path $cachedir 'invalid' | Should -Not -Exist
        Join-Path $cachedir 'demo#1.0.0#abc0008.zip.download' | Should -Not -Exist
    }

    It 'keeps only active installed version caches for installed apps across user and global scopes' {
        'older' | Set-Content (Join-Path $cachedir 'single#0.9.0#abc0001.zip')
        'active' | Set-Content (Join-Path $cachedir 'single#1.0.0#abc0001.zip')
        'newer' | Set-Content (Join-Path $cachedir 'single#2.0.0#abc0001.zip')
        'dual-old' | Set-Content (Join-Path $cachedir 'dual#0.9.0#abc0001.zip')
        'dual-user' | Set-Content (Join-Path $cachedir 'dual#1.0.0#abc0001.zip')
        'dual-global' | Set-Content (Join-Path $cachedir 'dual#2.0.0#abc0001.zip')
        'dual-newer' | Set-Content (Join-Path $cachedir 'dual#3.0.0#abc0001.zip')

        New-TestApp 'single' '1.0.0'
        New-TestApp 'dual' '1.0.0'
        New-TestApp 'dual' '2.0.0' $true

        & $cleanupScript 'cache'
        $LASTEXITCODE | Should -Be 0

        Join-Path $cachedir 'single#0.9.0#abc0001.zip' | Should -Not -Exist
        Join-Path $cachedir 'single#1.0.0#abc0001.zip' | Should -Exist
        Join-Path $cachedir 'single#2.0.0#abc0001.zip' | Should -Not -Exist
        Join-Path $cachedir 'dual#0.9.0#abc0001.zip' | Should -Not -Exist
        Join-Path $cachedir 'dual#1.0.0#abc0001.zip' | Should -Exist
        Join-Path $cachedir 'dual#2.0.0#abc0001.zip' | Should -Exist
        Join-Path $cachedir 'dual#3.0.0#abc0001.zip' | Should -Not -Exist
    }

    It 'keeps valid cache files for extensionless download URLs' {
        'new' | Set-Content (Join-Path $cachedir 'demo#2.0.0#abcdef0')
        'old' | Set-Content (Join-Path $cachedir 'demo#1.0.0#1234567')

        & $cleanupScript 'cache'
        $LASTEXITCODE | Should -Be 0

        Join-Path $cachedir 'demo#2.0.0#abcdef0' | Should -Exist
        Join-Path $cachedir 'demo#1.0.0#1234567' | Should -Not -Exist
    }

    It 'does not let an invalid filename displace a reusable download' {
        $cached = cache_path 'demo' '1' 'https://example.org/payload.zip'
        $invalid = Join-Path $cachedir 'demo#2#https_example.org_payload.zip'
        'valid' | Set-Content $cached
        'invalid' | Set-Content $invalid

        & $cleanupScript 'cache'

        $LASTEXITCODE | Should -Be 0
        $cached | Should -Exist
        $invalid | Should -Not -Exist
    }

    It 'removes incomplete downloads without replacing the latest complete version' {
        'complete' | Set-Content (Join-Path $cachedir 'demo#1.0.0#abc0007.zip')
        'partial' | Set-Content (Join-Path $cachedir 'demo#2.0.0#abc0008.zip.download')
        'partial aria2 payload' | Set-Content (Join-Path $cachedir 'demo#3.0.0#abc0008.zip')
        'aria2 control' | Set-Content (Join-Path $cachedir 'demo#3.0.0#abc0008.zip.aria2')
        'aria2 temporary control' | Set-Content (Join-Path $cachedir 'demo#4.0.0#abc0008.zip.aria2__temp')
        'partial payload' | Set-Content (Join-Path $cachedir 'demo#4.0.0#abc0008.zip')

        & $cleanupScript 'cache'
        $LASTEXITCODE | Should -Be 0

        Join-Path $cachedir 'demo#1.0.0#abc0007.zip' | Should -Exist
        Join-Path $cachedir 'demo#2.0.0#abc0008.zip.download' | Should -Not -Exist
        Join-Path $cachedir 'demo#3.0.0#abc0008.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#3.0.0#abc0008.zip.aria2' | Should -Not -Exist
        Join-Path $cachedir 'demo#4.0.0#abc0008.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#4.0.0#abc0008.zip.aria2__temp' | Should -Not -Exist
    }

    It 'keeps the newest nightly cache even when nightly updates are disabled' {
        'old' | Set-Content (Join-Path $cachedir 'demo#nightly-20260101#abc0004.zip')
        'new' | Set-Content (Join-Path $cachedir 'demo#nightly-20261216#abc0005.zip')

        & $cleanupScript 'cache'
        $LASTEXITCODE | Should -Be 0

        Join-Path $cachedir 'demo#nightly-20260101#abc0004.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#nightly-20261216#abc0005.zip' | Should -Exist
    }
}
