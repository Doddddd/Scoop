BeforeAll {
    $cleanupScript = (Resolve-Path (Join-Path $PSScriptRoot '../libexec/scoop-cleanup.ps1')).Path
    $cleanupAst = [System.Management.Automation.Language.Parser]::ParseFile($cleanupScript, [ref]$null, [ref]$null)
    $cacheFunction = $cleanupAst.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'scoop_cache'
    }, $true)
    . ([scriptblock]::Create($cacheFunction.Extent.Text))
    . "$PSScriptRoot\..\lib\versions.ps1"

    function info($message) { Write-Host $message }
    function get_config($name, $default) { return $default }
}

Describe 'scoop cleanup cache' -Tag 'Scoop' {
    It 'keeps the latest version and removes invalid files' {
        $cachedir = Join-Path $TestDrive 'cache'
        New-Item $cachedir -ItemType Directory | Out-Null
        'old' | Set-Content (Join-Path $cachedir 'demo#1.0.0#old.zip')
        'new' | Set-Content (Join-Path $cachedir 'demo#2.0.0#new.zip')
        'new alternative' | Set-Content (Join-Path $cachedir 'demo#2.0.0#new-alternative.zip')
        'older' | Set-Content (Join-Path $cachedir 'numbered#1.9.0#older.zip')
        'newer' | Set-Content (Join-Path $cachedir 'numbered#1.10.0#newer.zip')
        'invalid' | Set-Content (Join-Path $cachedir 'invalid')
        'partial old version' | Set-Content (Join-Path $cachedir 'demo#1.0.0#partial.zip.download')

        scoop_cache $false

        Join-Path $cachedir 'demo#1.0.0#old.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#2.0.0#new.zip' | Should -Exist
        Join-Path $cachedir 'demo#2.0.0#new-alternative.zip' | Should -Exist
        Join-Path $cachedir 'numbered#1.9.0#older.zip' | Should -Not -Exist
        Join-Path $cachedir 'numbered#1.10.0#newer.zip' | Should -Exist
        Join-Path $cachedir 'invalid' | Should -Not -Exist
        Join-Path $cachedir 'demo#1.0.0#partial.zip.download' | Should -Not -Exist
    }

    It 'does not remove files during a dry run' {
        $cachedir = Join-Path $TestDrive 'dry-run-cache'
        New-Item $cachedir -ItemType Directory | Out-Null
        'old' | Set-Content (Join-Path $cachedir 'demo#1.0.0#old.zip')
        'new' | Set-Content (Join-Path $cachedir 'demo#2.0.0#new.zip')

        scoop_cache $true

        Join-Path $cachedir 'demo#1.0.0#old.zip' | Should -Exist
        Join-Path $cachedir 'demo#2.0.0#new.zip' | Should -Exist
    }

    It 'keeps valid cache files for extensionless download URLs' {
        $cachedir = Join-Path $TestDrive 'extensionless-cache'
        New-Item $cachedir -ItemType Directory | Out-Null
        'new' | Set-Content (Join-Path $cachedir 'demo#2.0.0#abcdef0')
        'old' | Set-Content (Join-Path $cachedir 'demo#1.0.0#1234567')

        scoop_cache $false

        Join-Path $cachedir 'demo#2.0.0#abcdef0' | Should -Exist
        Join-Path $cachedir 'demo#1.0.0#1234567' | Should -Not -Exist
    }

    It 'removes incomplete downloads without replacing the latest complete version' {
        $cachedir = Join-Path $TestDrive 'incomplete-cache'
        New-Item $cachedir -ItemType Directory | Out-Null
        'complete' | Set-Content (Join-Path $cachedir 'demo#1.0.0#complete.zip')
        'partial' | Set-Content (Join-Path $cachedir 'demo#2.0.0#partial.zip.download')
        'partial aria2 payload' | Set-Content (Join-Path $cachedir 'demo#3.0.0#partial.zip')
        'aria2 control' | Set-Content (Join-Path $cachedir 'demo#3.0.0#partial.zip.aria2')

        scoop_cache $false

        Join-Path $cachedir 'demo#1.0.0#complete.zip' | Should -Exist
        Join-Path $cachedir 'demo#2.0.0#partial.zip.download' | Should -Not -Exist
        Join-Path $cachedir 'demo#3.0.0#partial.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#3.0.0#partial.zip.aria2' | Should -Not -Exist
    }

    It 'keeps the newest nightly cache even when nightly updates are disabled' {
        $cachedir = Join-Path $TestDrive 'nightly-cache'
        New-Item $cachedir -ItemType Directory | Out-Null
        'old' | Set-Content (Join-Path $cachedir 'demo#nightly-20260101#old.zip')
        'new' | Set-Content (Join-Path $cachedir 'demo#nightly-20261216#new.zip')

        scoop_cache $false

        Join-Path $cachedir 'demo#nightly-20260101#old.zip' | Should -Not -Exist
        Join-Path $cachedir 'demo#nightly-20261216#new.zip' | Should -Exist
    }
}
