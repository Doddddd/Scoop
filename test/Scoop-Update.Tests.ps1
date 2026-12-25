BeforeAll {
    . "$PSScriptRoot\Scoop-TestLib.ps1"
    . "$PSScriptRoot\..\lib\core.ps1"
    . "$PSScriptRoot\..\lib\help.ps1"
    . "$PSScriptRoot\..\lib\buckets.ps1"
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
    $resolveUpdateFunction = $updateAst.Find({
        param($node)
        $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq 'Resolve-UpdateCommand'
    }, $true)
    . ([scriptblock]::Create($resolveUpdateFunction.Extent.Text))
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

    $optionAssignment = $assignments | Where-Object { $_.Left.Extent.Text -eq '$opt, $remaining, $err' }
    $showUpdateLogAssignment = $assignments | Where-Object { $_.Left.Extent.Text -eq '$show_update_log' }

    $script:optionAssignmentText = $optionAssignment.Extent.Text.Replace('$args', '$script:updateTestArgs')
    $script:showUpdateLogAssignmentText = $showUpdateLogAssignment.Extent.Text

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

    function Get-SelfUpdateDecision($autoUpdate, $lastScoopUpdate, $mode = 'all') {
        function get_config($name, $default) {
            switch ($name) {
                'SCOOP_AUTO_UPDATE' { if ($null -ne $autoUpdate) { return $autoUpdate }; return $default }
                'LAST_SCOOP_UPDATE' { return $lastScoopUpdate }
                default { return $default }
            }
        }

        Test-ScoopSelfUpdateDue $mode
    }
}

Describe 'scoop update script syntax' -Tag 'Scoop' {
    It 'parses the complete command without syntax errors' {
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile(
            (Join-Path $PSScriptRoot '../libexec/scoop-update.ps1'), [ref]$null, [ref]$parseErrors)

        $parseErrors | Should -BeNullOrEmpty
    }
}

Describe 'scoop update CLI subcommands and options' -Tag 'Scoop' {
    It 'parses subcommands and target names' {
        $script:updateTestArgs = @('app', 'git', '7zip', '--force')
        . ([scriptblock]::Create($script:optionAssignmentText))

        $err | Should -BeNullOrEmpty
        $opt.force | Should -BeTrue
        $spec = Resolve-UpdateCommand $remaining
        $spec.Error | Should -BeNullOrEmpty
        $spec.Mode | Should -Be 'app'
        @($spec.Targets) | Should -Be @('git', '7zip')
    }

    It 'resolves bare update, bucket targets, app targets, and explicit Scoop updates' {
        $allSpec = Resolve-UpdateCommand @()
        $allSpec.Mode | Should -Be 'all'
        @($allSpec.Targets) | Should -HaveCount 0

        $bucketAllSpec = Resolve-UpdateCommand @('bucket')
        $bucketAllSpec.Mode | Should -Be 'bucket'
        @($bucketAllSpec.Targets) | Should -HaveCount 0

        $bucketSpecificSpec = Resolve-UpdateCommand @('bucket', 'main', 'extras')
        $bucketSpecificSpec.Mode | Should -Be 'bucket'
        @($bucketSpecificSpec.Targets) | Should -Be @('main', 'extras')

        $appAllSpec = Resolve-UpdateCommand @('app')
        $appAllSpec.Mode | Should -Be 'app'
        @($appAllSpec.Targets) | Should -HaveCount 0

        $scoopSpec = Resolve-UpdateCommand @('scoop')
        $scoopSpec.Mode | Should -Be 'scoop'
        $scoopSpec.Error | Should -BeNullOrEmpty
        (Resolve-UpdateCommand @('scoop', 'main')).Error | Should -Match 'does not accept targets'

        foreach ($mode in 'repo', 'unknown') {
            (Resolve-UpdateCommand @($mode)).Error | Should -Match 'is not one of available subcommands: bucket, scoop, app'
        }

        foreach ($target in @('', '..', 'main/git', 'g*', '[abc]')) {
            (Resolve-UpdateCommand @('app', $target)).Error | Should -Match 'Invalid app target'
            (Resolve-UpdateCommand @('bucket', $target)).Error | Should -Match 'Invalid bucket target'
        }
    }

    It 'triggers Scoop self-update on scoop_auto_update or every 7 days' {
        $recent = ([System.DateTime]::Now.AddDays(-2)).ToString('o')
        $stale = ([System.DateTime]::Now.AddDays(-8)).ToString('o')

        Get-SelfUpdateDecision $true $recent | Should -BeTrue
        Get-SelfUpdateDecision $false $recent | Should -BeFalse
        Get-SelfUpdateDecision $null $recent | Should -BeFalse
        Get-SelfUpdateDecision $false $stale | Should -BeTrue
        Get-SelfUpdateDecision $false $null | Should -BeTrue
        Get-SelfUpdateDecision $false $stale 'bucket' | Should -BeFalse
        Get-SelfUpdateDecision $true $recent 'app' | Should -BeTrue
    }

    It 'finds local buckets and manifest folders under paths with brackets' {
        $bucketsdir = Join-Path $TestDrive 'scoop[dev]/buckets'
        $manifests = Join-Path $bucketsdir 'extras/bucket'
        New-Item -ItemType Directory -Path $manifests -Force | Out-Null

        Get-LocalBucket | Should -Be 'extras'
        Convert-Path -LiteralPath (Find-BucketDirectory 'extras') | Should -Be $manifests
    }

    It 'updates only specified buckets in Sync-Bucket and errors on unknown buckets' {
        $mainRoot = Join-Path $TestDrive 'buckets/main'
        $extrasRoot = Join-Path $TestDrive 'buckets/extras'
        New-Item (Join-Path $mainRoot '.git'), (Join-Path $extrasRoot '.git') -ItemType Directory -Force | Out-Null

        Mock Test-GitAvailable { $true }
        Mock Get-LocalBucket { @('main', 'extras') }
        Mock Find-BucketDirectory {
            param($Name, [switch]$Root)
            Join-Path $TestDrive "buckets/$Name"
        }
        Mock get_config { $false }
        Mock Invoke-Git {
            $global:LASTEXITCODE = 0
            return 'deadbeef'
        }
        Mock abort { throw $msg }

        Sync-Bucket -Buckets @('extras', 'EXTRAS')
        Should -Invoke Invoke-Git -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'pull' }
        Should -Invoke Invoke-Git -Times 1 -Exactly -ParameterFilter {
            $WorkingDirectory -eq $extrasRoot -and $ArgumentList[0] -eq 'pull'
        }

        { Sync-Bucket -Buckets @('missing-bucket') } | Should -Throw '*Bucket(s) not found: missing-bucket*'
    }
}

Describe 'scoop update dispatch' -Tag 'Scoop' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $scoopdir = Join-Path $root 'user'
        $globaldir = Join-Path $root 'global'
        $scoopConfig = @{ no_junction = $true }
        foreach ($isGlobal in $false, $true) {
            $dir = versiondir 'demo' '1' $isGlobal
            New-Item $dir -ItemType Directory -Force | Out-Null
            '{}' | Set-Content (Join-Path $dir 'scoop-install.json')
        }
        Mock is_admin { $true }
        Mock app_status { @{ installed = $true; version = '1' } }
        Mock Test-ScoopSelfUpdateDue { $false }
        Mock Get-LocalBucket {}
        Mock set_config {}
    }

    It 'refreshes only buckets for implicit updates, without invoking the CLI or self-update' {
        Mock is_scoop_outdated { $true }
        Mock Test-ScoopSelfUpdateDue { $true }

        Update-ScoopBucketsIfOutdated -Skip
        Should -Invoke Get-LocalBucket -Times 0 -Exactly
        Update-ScoopBucketsIfOutdated
        Should -Invoke Get-LocalBucket -Times 1 -Exactly
        Should -Invoke set_config -Times 1 -Exactly -ParameterFilter { $name -eq 'LAST_UPDATE' }
        Should -Invoke Test-ScoopSelfUpdateDue -Times 0 -Exactly
        Should -Invoke app_status -Times 0 -Exactly
    }

    It 'local changes fail only an explicit self-update (scoop update <mode>)' -TestCases @(
        @{ mode = 'scoop'; exitCode = 1; bucketUpdates = 0 }
        @{ mode = 'bucket'; exitCode = 0; bucketUpdates = 1 }
    ) {
        param($mode, $exitCode, $bucketUpdates)

        New-Item (Join-Path (versiondir 'scoop' 'current' $false) '.git') -ItemType Directory -Force | Out-Null
        Mock Test-ScoopSelfUpdateDue { $true }
        Mock Test-GitAvailable { $true }
        Mock Invoke-Git {
            $global:LASTEXITCODE = 0
            if ($ArgumentList[0] -eq 'diff') { return 'files.ps1' }
            'deadbeef'
        }
        Mock Sync-Bucket {}

        & $updateScript $mode

        $LASTEXITCODE | Should -Be $exitCode
        Should -Invoke Invoke-Git -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'diff' }
        Should -Invoke Invoke-Git -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -in 'stash', 'fetch', 'pull', 'checkout', 'reset', 'clean' }
        Should -Invoke set_config -Times 0 -Exactly
        Should -Invoke Sync-Bucket -Times $bucketUpdates -Exactly
    }

    It 'does not proceed to a repository change if stashing the current changes fails' {
        New-Item (Join-Path (versiondir 'scoop' 'current' $false) '.git') -ItemType Directory -Force | Out-Null
        $scoopConfig.autostash_on_conflict = $true
        Mock Test-GitAvailable { $true }
        Mock Invoke-Git {
            $global:LASTEXITCODE = 0
            switch ($ArgumentList[0]) {
                'rev-parse' { 'deadbeef' }
                'config' { 'old-repository' }
                'diff' { 'files.ps1' }
                'stash' { $global:LASTEXITCODE = 1 }
            }
        }

        & $updateScript 'scoop'

        $LASTEXITCODE | Should -Be 1
        Should -Invoke Invoke-Git -Times 1 -Exactly -ParameterFilter { $ArgumentList[0] -eq 'stash' }
        Should -Invoke Invoke-Git -Times 0 -Exactly -ParameterFilter { $ArgumentList[0] -in 'fetch', 'pull', 'checkout', 'reset' }
        Should -Invoke set_config -Times 0 -Exactly
        Should -Invoke Get-LocalBucket -Times 0 -Exactly
        Should -Invoke Test-ScoopSelfUpdateDue -Times 0 -Exactly
    }

    It 'does not delete an existing staging directory during Scoop self-update' {
        $staging = versiondir 'scoop' 'new' $false
        New-Item $staging -ItemType Directory -Force | Out-Null
        'saved' | Set-Content (Join-Path $staging 'data.txt')
        Mock Test-GitAvailable { $true }
        Mock Invoke-Git { $global:LASTEXITCODE = 1 }

        & $updateScript 'scoop'

        $LASTEXITCODE | Should -Be 1
        Get-Content (Join-Path $staging 'data.txt') | Should -Be 'saved'
        Should -Invoke Invoke-Git -Times 0 -Exactly
        Should -Invoke set_config -Times 0 -Exactly
    }

    It 'respects a Scoop hold even when invoking the explicit update with --force' {
        Mock Test-ScoopCoreOnHold { $true }

        & $updateScript 'scoop' '--force'

        $LASTEXITCODE | Should -Be 0
        Should -Invoke Test-ScoopCoreOnHold -Times 1 -Exactly
        Should -Invoke Test-ScoopSelfUpdateDue -Times 0 -Exactly
        Should -Invoke Get-LocalBucket -Times 0 -Exactly
        Should -Invoke set_config -Times 0 -Exactly
    }

    It 'restores a non-Git main bucket if cloning the replacement fails' {
        $bucketsdir = Join-Path $scoopdir 'buckets'
        $main = Join-Path $bucketsdir 'main'
        New-Item $main -ItemType Directory -Force | Out-Null
        'saved' | Set-Content (Join-Path $main 'data.txt')
        Mock Test-GitAvailable { $true }
        Mock Get-LocalBucket { 'main' }
        Mock add_bucket { 1 }

        & $updateScript 'bucket'

        $LASTEXITCODE | Should -Be 1
        Get-Content (Join-Path $main 'data.txt') | Should -Be 'saved'
        Should -Invoke add_bucket -Times 1 -Exactly
        Should -Invoke set_config -Times 0 -Exactly
    }

    It 'does not update apps or record a refresh after a bucket pull fails' {
        $bucketsdir = Join-Path $scoopdir 'buckets'
        New-Item (Join-Path $bucketsdir 'extras/.git') -ItemType Directory -Force | Out-Null
        Mock Test-GitAvailable { $true }
        Mock Get-LocalBucket { 'extras' }
        Mock Invoke-Git {
            $global:LASTEXITCODE = 0
            if ($ArgumentList[0] -eq 'pull') { $global:LASTEXITCODE = 1 }
            'deadbeef'
        }

        & $updateScript

        $LASTEXITCODE | Should -Be 1
        Should -Invoke set_config -Times 0 -Exactly
        Should -Invoke app_status -Times 0 -Exactly
    }

    It 'reads renamed manifest paths as UTF-8 independently of the console code page' {
        $scoopConfig.use_sqlite_cache = $true
        $script:head = 'before'
        $script:filename = [string][char]0x4e2d + [char]0x6587 + '.json'
        Mock Invoke-Git {
            $global:LASTEXITCODE = 0
            if ($ArgumentList[0] -eq 'rev-parse') { return $script:head }
            if ($ArgumentList[0] -eq 'pull') { $script:head = 'after' }
            if ('diff' -in $ArgumentList) {
                $script:diffPath = ($ArgumentList -like '--output=*')[0] -replace '^--output=', ''
                [IO.File]::WriteAllLines($script:diffPath, @("D`tbucket/demo.json", "A`tbucket/$script:filename"))
            }
        }

        $result = Invoke-BucketPull -Name 'extras'

        $result.Failed | Should -BeFalse
        $result.Changes | Should -Be @("D`tbucket/demo.json", "A`tbucket/$script:filename")
        $script:diffPath | Should -Not -Exist
        Should -Invoke Invoke-Git -Times 1 -Exactly -ParameterFilter {
            'core.quotepath=false' -in $ArgumentList -and '--no-renames' -in $ArgumentList
        }
    }

    It 'keeps the SQLite index and refresh time intact when a forced bucket update fails' {
        . "$PSScriptRoot\..\lib\database.ps1"
        $bucketsdir = Join-Path $scoopdir 'buckets'
        New-Item (Join-Path $bucketsdir 'extras/.git') -ItemType Directory -Force | Out-Null
        $scoopConfig.use_sqlite_cache = $true
        Mock Test-GitAvailable { $true }
        Mock Get-LocalBucket { 'extras' }
        Mock Invoke-BucketPull { [pscustomobject]@{ Name = 'extras'; Failed = $true; Changes = @() } }
        Mock Set-ScoopDB {}

        { Sync-Bucket -Force } | Should -Throw '*Failed to update bucket(s): extras*'

        Should -Invoke Set-ScoopDB -Times 0 -Exactly
        Should -Invoke set_config -Times 0 -Exactly
    }

    It 'applies bucket deletions without rebuilding the entire SQLite cache' {
        . "$PSScriptRoot\..\lib\database.ps1"
        $bucketsdir = Join-Path $scoopdir 'buckets'
        New-Item (Join-Path $bucketsdir 'extras/.git') -ItemType Directory -Force | Out-Null
        $scoopConfig.use_sqlite_cache = $true
        Mock Test-GitAvailable { $true }
        Mock Get-LocalBucket { 'extras' }
        Mock Invoke-BucketPull {
            [pscustomobject]@{ Name = 'extras'; Failed = $false; Changes = @("D`tbucket/demo.json", "M`tREADME.md") }
        }
        Mock Set-ScoopDB {}
        Mock Remove-ScoopDBItem {}

        Sync-Bucket -Buckets 'extras'

        Should -Invoke Remove-ScoopDBItem -Times 1 -Exactly -ParameterFilter { $Bucket -eq 'extras' -and $Name -eq 'demo' }
        Should -Invoke Set-ScoopDB -Times 0 -Exactly
        Should -Invoke set_config -Times 0 -Exactly
    }

    It 'only checks global apps with -g, including when names are omitted' {
        & $updateScript 'app' '-g'

        $LASTEXITCODE | Should -Be 0
        Should -Invoke app_status -Times 1 -Exactly -ParameterFilter { $app -eq 'demo' -and $global }
        Should -Invoke app_status -Times 0 -Exactly -ParameterFilter { !$global }
        Should -Invoke Get-LocalBucket -Times 0 -Exactly
    }

    It 'refreshes buckets and checks user apps only for a bare update' {
        & $updateScript

        $LASTEXITCODE | Should -Be 0
        Should -Invoke Get-LocalBucket -Times 1 -Exactly
        Should -Invoke set_config -Times 1 -Exactly -ParameterFilter { $name -eq 'LAST_UPDATE' }
        Should -Invoke app_status -Times 1 -Exactly -ParameterFilter { $app -eq 'demo' -and !$global }
        Should -Invoke app_status -Times 0 -Exactly -ParameterFilter { $global }
    }

    It 'selects a named app only once and does not refresh buckets' {
        & $updateScript 'app' 'demo' 'DEMO' '-q'

        $LASTEXITCODE | Should -Be 0
        Should -Invoke app_status -Times 1 -Exactly -ParameterFilter { $app -eq 'demo' -and !$global }
        Should -Invoke Get-LocalBucket -Times 0 -Exactly
    }

    It 'fails the entire request when an app is missing in the selected scope' {
        & $updateScript 'app' 'demo' 'missing'

        $LASTEXITCODE | Should -Be 1
        Should -Invoke app_status -Times 0 -Exactly
    }

    It 'reports a missing manifest as a failure, not an up-to-date app' {
        Mock app_status { @{ installed = $true; version = '1'; removed = $true } }

        $output = & $updateScript 'app' 'demo' 6>&1 | Out-String

        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'No manifest available'
        $output | Should -Not -Match 'latest version'
    }

    It 'does not report held updates as already up to date' {
        Mock app_status { @{ installed = $true; version = '1'; outdated = $true; hold = $true } }

        $output = & $updateScript 'app' 6>&1 | Out-String

        $LASTEXITCODE | Should -Be 0
        $output | Should -Match 'held to version'
        $output | Should -Not -Match 'latest version'
    }

    It 'fails when the selected app has no compatible update or is running' {
        $bucketsdir = Join-Path $scoopdir 'buckets'
        $main = Join-Path $bucketsdir 'main'
        New-Item $main -ItemType Directory -Force | Out-Null
        '{"architecture":"64bit","bucket":"main"}' | Set-Content (Join-Path (versiondir 'demo' '1' $false) 'scoop-install.json')
        '{"version":"2","architecture":{"32bit":{"url":"file.zip"}}}' | Set-Content (Join-Path $main 'demo.json')
        Mock app_status { @{ installed = $true; version = '1'; latest_version = '2'; outdated = $true } }

        $output = & $updateScript 'app' 'demo' '-q' 6>&1 | Out-String

        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'support current architecture'
        $output | Should -Not -Match 'latest version'

        # The running-app check now runs only after a successful cache verification.
        $cachedir = Join-Path $root 'cache'
        New-Item -ItemType Directory -Path $cachedir -Force | Out-Null
        $payloadUrl = 'https://example.org/demo.zip'
        $cachedFile = cache_path 'demo' '2' $payloadUrl
        [System.IO.File]::WriteAllText($cachedFile, 'cached payload')
        $hash = (Get-FileHash -LiteralPath $cachedFile -Algorithm SHA256).Hash.ToLowerInvariant()
        @{ version = '2'; url = $payloadUrl; hash = $hash } | ConvertTo-Json | Set-Content (Join-Path $main 'demo.json')
        Mock Get-Process { [pscustomobject]@{ Path = "$(Convert-Path (appdir 'demo' $false))\demo.exe" } }

        $output = & $updateScript 'app' 'demo' '-q' 6>&1 | Out-String

        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'still running'
        Get-Content -LiteralPath $cachedFile | Should -Be 'cached payload'
        $output | Should -Not -Match 'latest version'
    }

    It 'rejects app-only options on bucket or scoop and unknown options without starting an update' {
        foreach ($mode in 'bucket', 'scoop') {
            & $updateScript $mode '--force' '--quiet'
            $LASTEXITCODE | Should -Be 1
        }
        foreach ($option in '-a', '--all', '--unknown') {
            $output = & $updateScript $option 6>&1 | Out-String
            $LASTEXITCODE | Should -Be 1
            $output.Trim() | Should -Be "ERROR scoop update: Option $option not recognized."
        }

        Should -Invoke Test-ScoopSelfUpdateDue -Times 0 -Exactly
        Should -Invoke Get-LocalBucket -Times 0 -Exactly
        Should -Invoke app_status -Times 0 -Exactly
    }
}

Describe 'scoop update log default' -Tag 'Scoop' {
    It 'hides update logs by default and honors the configured value' {
        Get-ShowUpdateLogSetting $null | Should -BeFalse
        Get-ShowUpdateLogSetting $true | Should -BeTrue
        Get-ShowUpdateLogSetting $false | Should -BeFalse
    }
}

Describe 'forced repository updates' -Tag 'Scoop' -Skip:(!(Get-Command git -CommandType Application -ErrorAction Ignore)) {
    BeforeAll {
        function Invoke-TestGit {
            & git @args
            if ($LASTEXITCODE -ne 0) { throw "Git failed: $args" }
        }

        function New-DirtyCheckout($Path) {
            New-Item (Split-Path $Path) -ItemType Directory -Force | Out-Null
            Invoke-TestGit clone -q $source $Path
            'local commit' | Set-Content (Join-Path $Path 'local.txt')
            Invoke-TestGit -C $Path add local.txt
            Invoke-TestGit -C $Path -c user.name=Scoop -c user.email=scoop@example.org commit -qm local
            'staged' | Set-Content (Join-Path $Path 'bin/scoop.ps1')
            Invoke-TestGit -C $Path add bin/scoop.ps1
            'unstaged' | Set-Content (Join-Path $Path 'bin/scoop.ps1')
            'untracked' | Set-Content (Join-Path $Path 'untracked.txt')
            'ignored' | Set-Content (Join-Path $Path 'ignored.txt')
        }

        function Update-TestRemote {
            'remote update' | Set-Content (Join-Path $source 'bin/scoop.ps1')
            Invoke-TestGit -C $source add bin/scoop.ps1
            Invoke-TestGit -C $source -c user.name=Scoop -c user.email=scoop@example.org commit -qm upstream
            Invoke-TestGit -C $source rev-parse HEAD
        }
    }

    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $scoopdir = Join-Path $root 'user'
        $bucketsdir = Join-Path $scoopdir 'buckets'
        $source = Join-Path $root 'remote'
        New-Item $source, $bucketsdir -ItemType Directory -Force | Out-Null
        $scoopConfig = @{
            scoop_repo            = $source
            scoop_branch          = 'release'
            autostash_on_conflict = $true
            scoop_auto_update     = $false
        }
        Mock set_config {}
        Mock shim {}
        # Scoop uses Windows paths; use native paths when running real Git in these tests.
        $core = Join-Path $scoopdir 'apps/scoop/current'
        Mock versiondir { $core }
        Mock Find-BucketDirectory { Join-Path $bucketsdir $Name }

        Invoke-TestGit -C $source init -q
        Invoke-TestGit -C $source symbolic-ref HEAD refs/heads/release
        New-Item (Join-Path $source 'bin') -ItemType Directory | Out-Null
        'initial' | Set-Content (Join-Path $source 'bin/scoop.ps1')
        'ignored.txt' | Set-Content (Join-Path $source '.gitignore')
        Invoke-TestGit -C $source add .
        Invoke-TestGit -C $source -c user.name=Scoop -c user.email=scoop@example.org commit -qm initial
    }

    It 'resets only the selected bucket to its configured upstream' {
        $selected = Join-Path $bucketsdir 'extras'
        $untouched = Join-Path $bucketsdir 'versions'
        New-DirtyCheckout $selected
        New-DirtyCheckout $untouched
        # The local branch name need not match the remote branch name.
        Invoke-TestGit -C $selected branch -m local-release
        $remoteHead = Update-TestRemote

        & $updateScript 'bucket' 'extras' '--force'

        $LASTEXITCODE | Should -Be 0
        (Invoke-TestGit -C $selected rev-parse HEAD) | Should -Be $remoteHead
        (Invoke-TestGit -C $selected status --porcelain) | Should -BeNullOrEmpty
        Get-Content (Join-Path $selected 'ignored.txt') | Should -Be 'ignored'
        Get-Content (Join-Path $untouched 'bin/scoop.ps1') | Should -Be 'unstaged'
        Should -Invoke set_config -Exactly -Times 0
    }

    It 'rebuilds the selected SQLite index after a forced rollback and again with unchanged HEAD' {
        . "$PSScriptRoot\..\lib\database.ps1"
        $scoopConfig.use_sqlite_cache = $true
        Mock Set-ScoopDBItem {}

        '{"version":"1.0"}' | Set-Content (Join-Path $source 'demo.json')
        Invoke-TestGit -C $source add demo.json
        Invoke-TestGit -C $source -c user.name=Scoop -c user.email=scoop@example.org commit -qm initial-manifest
        $selected = Join-Path $bucketsdir 'extras'
        Invoke-TestGit clone -q $source $selected
        '{"version":"2.0"}' | Set-Content (Join-Path $selected 'demo.json')
        Invoke-TestGit -C $selected -c user.name=Scoop -c user.email=scoop@example.org commit -qam local-version

        Sync-Bucket -Buckets 'extras' -Force
        Sync-Bucket -Buckets 'extras' -Force

        Should -Invoke Set-ScoopDBItem -Times 2 -Exactly -ParameterFilter {
            $ReplaceBucket -eq 'extras' -and $InputObject.Count -eq 1 -and
            $InputObject[0].name -eq 'demo' -and $InputObject[0].version -eq '1.0'
        }
    }

    It 'clears an empty forced bucket without indexing another bucket' {
        . "$PSScriptRoot\..\lib\database.ps1"
        $scoopConfig.use_sqlite_cache = $true
        Mock Set-ScoopDBItem {}
        Invoke-TestGit clone -q $source (Join-Path $bucketsdir 'extras')
        $other = New-Item (Join-Path $bucketsdir 'versions') -ItemType Directory
        '{"version":"3.0"}' | Set-Content (Join-Path $other 'other.json')

        Sync-Bucket -Buckets 'extras' -Force

        Should -Invoke Set-ScoopDBItem -Times 1 -Exactly -ParameterFilter {
            $ReplaceBucket -eq 'extras' -and $InputObject.Count -eq 0
        }
    }

    It 'updates Scoop immediately, switches to the configured branch, and does not update buckets' {
        $bucket = Join-Path $bucketsdir 'extras'
        New-DirtyCheckout $core
        New-DirtyCheckout $bucket
        Invoke-TestGit -C $core branch -m local-release
        $remoteHead = Update-TestRemote
        $scoopConfig.last_scoop_update = (Get-Date).ToString('o')

        & $updateScript 'scoop' '-f'

        $LASTEXITCODE | Should -Be 0
        (Invoke-TestGit -C $core rev-parse HEAD) | Should -Be $remoteHead
        (Invoke-TestGit -C $core symbolic-ref --short HEAD) | Should -Be 'release'
        (Invoke-TestGit -C $core status --porcelain) | Should -BeNullOrEmpty
        (Invoke-TestGit -C $core stash list) | Should -BeNullOrEmpty
        Get-Content (Join-Path $bucket 'bin/scoop.ps1') | Should -Be 'unstaged'
        Should -Invoke shim -Exactly -Times 1
        Should -Invoke set_config -Exactly -Times 1 -ParameterFilter { $name -eq 'LAST_SCOOP_UPDATE' }
    }

    It 'updates a clean Scoop checkout without --force even when automatic updates are disabled' {
        New-Item (Split-Path $core) -ItemType Directory -Force | Out-Null
        Invoke-TestGit clone -q $source $core
        'keep me' | Set-Content (Join-Path $core 'untracked.txt')
        $remoteHead = Update-TestRemote

        & $updateScript 'scoop'

        $LASTEXITCODE | Should -Be 0
        (Invoke-TestGit -C $core rev-parse HEAD) | Should -Be $remoteHead
        Get-Content (Join-Path $core 'untracked.txt') | Should -Be 'keep me'
        Should -Invoke set_config -Exactly -Times 1 -ParameterFilter { $name -eq 'LAST_SCOOP_UPDATE' }
    }

    It 'leaves bucket files and commits intact if the remote branch no longer exists' {
        $selected = Join-Path $bucketsdir 'extras'
        New-DirtyCheckout $selected
        $localHead = Invoke-TestGit -C $selected rev-parse HEAD
        Invoke-TestGit -C $source branch -m retired

        $output = & $updateScript 'bucket' 'extras' '--force' 2>&1 6>&1 | Out-String

        $LASTEXITCODE | Should -Be 1
        $output | Should -Match 'Failed to update bucket\(s\): extras'
        (Invoke-TestGit -C $selected rev-parse HEAD) | Should -Be $localHead
        Get-Content (Join-Path $selected 'bin/scoop.ps1') | Should -Be 'unstaged'
        Get-Content (Join-Path $selected 'untracked.txt') | Should -Be 'untracked'
        Should -Invoke set_config -Exactly -Times 0
    }
}

Describe 'scoop update cache and installation' -Tag 'Scoop' {
    BeforeEach {
        $WindowsBuild = 22621
        $cachedir = Join-Path $TestDrive 'cache'
        New-Item $cachedir -ItemType Directory -Force | Out-Null
        $script:updateEvents = @()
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
            $script:updateEvents += 'cache'
            'cached' | Set-Content (Join-Path $dir 'payload.zip')
            'payload.zip'
        }
        Mock Invoke-HookScript {}
        Mock Invoke-Installer {}
        Mock rm_shims {}
        Mock unlink_current {}
        Mock uninstall_psmodule {}
        Mock env_rm_path {}
        Mock env_rm {}
        Mock install_app { $script:updateEvents += $app }
        Mock installed { $false }
        Mock Get-InstallationHelper {}
        Mock abort { throw $msg }
    }

    It 'keeps the installed app when the new manifest has no supported architecture' {
        $script:updateManifest.architecture = @{ '32bit' = @{ url = 'https://example.org/payload.zip' } }

        update 'demo' $false $false $false $true @{}

        Should -Invoke Invoke-ScoopDownload -Times 0 -Exactly
        Should -Invoke install_app -Times 0 -Exactly
        Should -Invoke unlink_current -Times 0 -Exactly
    }

    It 'rejects an invalid version before downloading or installing' {
        $script:updateManifest.version = 'invalid/version'

        { update 'demo' $false $false $false $true @{} } | Should -Throw '*invalid*'

        Should -Invoke Invoke-ScoopDownload -Times 0 -Exactly
        Should -Invoke install_app -Times 0 -Exactly
    }

    It 'validates the cache and installs the fallback architecture without uninstalling the old version' {
        update 'demo' $false $false $false $true @{}

        $script:updateEvents | Should -Be @('cache', 'main/demo')
        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter {
            $architecture -eq '64bit' -and $dir -eq $cachedir -and $check_hash
        }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $app -eq 'main/demo' -and $architecture -eq '64bit' -and $use_cache -and !$check_hash -and
            $update_context.app -eq 'demo' -and $update_context.bucket -eq 'main' -and
            $update_context.manifest -eq $script:updateManifest -and $update_context.version -eq '2.0' -and
            $update_context.old_manifest -eq $script:oldManifest -and
            $update_context.old_architecture -eq 'arm64' -and
            $update_context.old_directory -eq (Join-Path $TestDrive 'demo/1.0')
        }
        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke Invoke-HookScript -Times 0 -Exactly
        Should -Invoke unlink_current -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }

    It 'reuses the status manifest for updates from a URL' {
        $source = 'https://example.org/demo.json'
        Mock install_info { [pscustomobject]@{ architecture = '64bit'; url = $source } }
        Mock manifest { throw 'Unexpected second request' }

        update 'demo' $false $false $false $true @{} -manifest $script:updateManifest

        Should -Invoke manifest -Times 0 -Exactly
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $update_context.manifest -eq $script:updateManifest -and $update_context.url -eq $source
        }
    }

    It 'passes the resolved nightly version to installation' {
        $script:updateManifest.version = 'nightly'
        Mock nightly_version { 'nightly-20261218' }

        update 'demo' $false $false $false $true @{}

        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter {
            $version -eq 'nightly-20261218' -and !$check_hash -and $dir -eq $cachedir
        }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $app -eq 'main/demo' -and $update_context.version -eq 'nightly-20261218' -and !$check_hash
        }
    }

    It 'prepares and keeps the cache before stopping an update for a running app' {
        $script:updateFailed = $false
        Mock test_running_process {
            $script:updateEvents += 'process'
            return $true
        }
        Mock Get-Dependency {}

        update 'demo' $false $false $false $false @{}

        $script:updateEvents | Should -Be @('cache', 'process')
        $script:updateFailed | Should -BeTrue
        Get-Content -LiteralPath (Join-Path $cachedir 'payload.zip') | Should -Be 'cached'
        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter { $dir -eq $cachedir -and $check_hash }
        Should -Invoke Get-Dependency -Times 0 -Exactly
        Should -Invoke install_app -Times 0 -Exactly
        Should -Invoke unlink_current -Times 0 -Exactly
    }

    It 'keeps the installed app if cache preparation fails' {
        Mock Invoke-ScoopDownload { throw 'Cache preparation failed' }

        { update 'demo' $false $false $false $true @{} } | Should -Throw '*Cache preparation failed*'

        Should -Invoke test_running_process -Times 0 -Exactly
        Should -Invoke install_app -Times 0 -Exactly
        Should -Invoke unlink_current -Times 0 -Exactly
        Should -Invoke Invoke-Installer -Times 0 -Exactly
    }

    It 'installs missing dependencies before the app' {
        $script:updateManifest | Add-Member depends @('extras/runtime', 'extras/runtime')
        Mock Get-Manifest { 'demo', $script:updateManifest, 'main', $null } -ParameterFilter { $app -eq 'main/demo' }
        Mock Get-Manifest { 'runtime', [pscustomobject]@{ version = '1.0' }, 'extras', $null } -ParameterFilter { $app -eq 'extras/runtime' }
        Mock Get-InstallationHelper { 'helper' }
        Mock Get-InstallationHelper {} -ParameterFilter { $Manifest -ne $script:updateManifest }
        Mock Get-Manifest { 'helper', [pscustomobject]@{ version = '1.0' }, $null, $null } -ParameterFilter { $app -eq 'helper' }
        Mock installed { $script:updateEvents -contains $app }

        update 'demo' $true $false $false $false @{}

        $script:updateEvents | Should -Be @('cache', 'helper', 'extras/runtime', 'main/demo')
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $app -eq 'extras/runtime' -and $global -and $architecture -eq '64bit' -and !$update_context
        }
        Should -Invoke Get-InstallationHelper -Times 1 -Exactly -ParameterFilter {
            $Manifest -eq $script:updateManifest -and $Architecture -eq '64bit'
        }
        Should -Invoke Invoke-Installer -Times 0 -Exactly
    }

    It 'does not satisfy a global dependency with a user-only installation' {
        Mock Get-Dependency { 'extras/runtime'; 'main/demo' }
        Mock installed { !$global -or $script:updateEvents -contains $app }

        update 'demo' $true $false $false $false @{}

        $script:updateEvents | Should -Be @('cache', 'extras/runtime', 'main/demo')
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter { $app -eq 'extras/runtime' -and $global }
    }

    It 'resolves a same-name dependency from another bucket without reinstalling the root as a dependency' {
        $script:updateManifest | Add-Member depends @('extras/demo')
        $script:dependencyResolver = (Get-Command Get-Dependency).ScriptBlock
        Mock Get-Dependency { & $script:dependencyResolver @PesterBoundParameters }
        Mock Get-Manifest { 'demo', $script:updateManifest, 'main', $null } -ParameterFilter { $app -eq 'main/demo' }
        Mock Get-Manifest { 'demo', [pscustomobject]@{ version = '1.0' }, 'extras', $null } -ParameterFilter { $app -eq 'extras/demo' }
        Mock installed { $script:updateEvents -contains $app }

        update 'demo' $false $false $false $false @{}

        $script:updateEvents | Should -Be @('cache', 'extras/demo', 'main/demo')
        Should -Invoke Get-Dependency -Times 1 -Exactly -ParameterFilter { $AppName -eq 'main/demo' }
        Should -Invoke Get-Manifest -Times 1 -Exactly -ParameterFilter { $app -eq 'extras/demo' }
        Should -Invoke Get-Manifest -Times 0 -Exactly -ParameterFilter { $app -eq 'main/demo' }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter { $app -eq 'extras/demo' -and !$update_context }
        Should -Invoke install_app -Times 0 -Exactly -ParameterFilter { $app -eq 'main/demo' -and !$update_context }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter { $app -eq 'main/demo' -and $update_context }
    }

    It 'uses the remote manifest URL as the root dependency identity without installing it as a dependency' {
        $script:updateManifest | Add-Member depends @('runtime')
        $script:dependencyResolver = (Get-Command Get-Dependency).ScriptBlock
        Mock Get-Dependency { & $script:dependencyResolver @PesterBoundParameters }
        Mock install_info { [pscustomobject]@{ architecture = 'arm64'; url = 'https://example.org/demo.json' } }
        Mock Get-Manifest { 'demo', $script:updateManifest, $null, 'https://example.org/demo.json' } -ParameterFilter { $app -eq 'https://example.org/demo.json' }
        Mock Get-Manifest { 'runtime', [pscustomobject]@{ version = '1.0' }, $null, $null } -ParameterFilter { $app -eq 'runtime' }
        Mock installed { $script:updateEvents -contains $app }

        update 'demo' $false $false $false $false @{}

        $script:updateEvents | Should -Be @('cache', 'runtime', 'https://example.org/demo.json')
        Should -Invoke Get-Dependency -Times 1 -Exactly -ParameterFilter { $AppName -eq 'https://example.org/demo.json' }
        Should -Invoke Get-Manifest -Times 0 -Exactly -ParameterFilter { $app -eq 'https://example.org/demo.json' }
        Should -Invoke install_app -Times 0 -Exactly -ParameterFilter { $app -eq 'https://example.org/demo.json' -and !$update_context }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $app -eq 'https://example.org/demo.json' -and $update_context.url -eq $app -and
            $update_context.manifest -eq $script:updateManifest
        }
    }

    It 'keeps the installed app when dependency resolution fails' {
        Mock Get-Dependency { throw 'Dependency resolution failed' }

        { update 'demo' $false $false $false $false @{} } | Should -Throw '*Dependency resolution failed*'

        Should -Invoke install_app -Times 0 -Exactly
        Should -Invoke unlink_current -Times 0 -Exactly
        Should -Invoke Invoke-Installer -Times 0 -Exactly
    }

    It 'keeps the installed app when installing a missing dependency fails' {
        Mock Get-Dependency { 'extras/runtime'; 'main/demo' }
        Mock install_app { throw 'Dependency installation failed' }

        { update 'demo' $false $false $false $false @{} } | Should -Throw '*Dependency installation failed*'

        Should -Invoke install_app -Times 0 -Exactly -ParameterFilter { $update_context }
        Should -Invoke unlink_current -Times 0 -Exactly
        Should -Invoke Invoke-Installer -Times 0 -Exactly
    }

    It 'keeps the installed app when a dependency installation returns without installing it' {
        Mock Get-Dependency { 'extras/runtime'; 'main/demo' }

        { update 'demo' $false $false $false $false @{} } | Should -Throw "*Couldn't install dependency*"

        Should -Invoke install_app -Times 0 -Exactly -ParameterFilter { $update_context }
        Should -Invoke unlink_current -Times 0 -Exactly
        Should -Invoke Invoke-Installer -Times 0 -Exactly
    }

    It 'refreshes the cache only once when no-cache is requested' {
        update 'demo' $false $false $false $true @{} $false $true

        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter {
            !$use_cache -and $check_hash -and $dir -eq $cachedir
        }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter { $use_cache -and !$check_hash }
    }

    It 'preserves an explicitly skipped hash check during cache preparation and installation' {
        update 'demo' $false $false $false $true @{} $true $false

        Should -Invoke Invoke-ScoopDownload -Times 1 -Exactly -ParameterFilter { !$check_hash }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter { !$check_hash }
    }

    It 'leaves the old version directory intact after installing the new version' {
        $oldDirectory = Join-Path $TestDrive 'demo/1.0'
        New-Item $oldDirectory -ItemType Directory -Force | Out-Null
        'old payload' | Set-Content (Join-Path $oldDirectory 'payload.bin')
        Mock install_app {
            $newDirectory = Join-Path $TestDrive 'demo/2.0'
            New-Item $newDirectory -ItemType Directory -Force | Out-Null
            'new payload' | Set-Content (Join-Path $newDirectory 'payload.bin')
        }

        update 'demo' $false $false $false $true @{}

        Get-Content (Join-Path $oldDirectory 'payload.bin') | Should -Be 'old payload'
        Get-Content (Join-Path $TestDrive 'demo/2.0/payload.bin') | Should -Be 'new payload'
        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke unlink_current -Times 0 -Exactly
    }

    It 'does not remove the old version or unlink current if the new installation fails' {
        $oldDirectory = Join-Path $TestDrive 'demo/1.0'
        New-Item $oldDirectory -ItemType Directory -Force | Out-Null
        'old payload' | Set-Content (Join-Path $oldDirectory 'payload.bin')
        Mock install_app { throw 'New installation failed' }

        { update 'demo' $false $false $false $true @{} } | Should -Throw '*New installation failed*'

        Get-Content (Join-Path $oldDirectory 'payload.bin') | Should -Be 'old payload'
        Should -Invoke unlink_current -Times 0 -Exactly
        Should -Invoke Invoke-Installer -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
    }

    It 'does not unlink current or remove shims if a forced update cannot move the old version' {
        $script:updateManifest.version = '1.0'
        Mock Move-Item { throw 'Version directory locked' }

        { update 'demo' $false $true $false $true @{} } | Should -Throw '*Version directory locked*'

        Should -Invoke Move-Item -Times 1 -Exactly -ParameterFilter { $ErrorAction -eq 'Stop' }
        Should -Invoke unlink_current -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        Should -Invoke install_app -Times 0 -Exactly
    }

    It 'keeps hash verification enabled for dependencies of a nightly app' {
        $script:updateManifest.version = 'nightly'
        $script:updateManifest | Add-Member depends @('extras/runtime')
        Mock nightly_version { 'nightly-20261218' }
        Mock Get-Dependency { 'extras/runtime'; 'main/demo' }
        Mock installed { $script:updateEvents -contains $app }

        update 'demo' $false $false $false $false @{} $true $true

        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $app -eq 'extras/runtime' -and $check_hash -and !$update_context
        }
        Should -Invoke install_app -Times 1 -Exactly -ParameterFilter {
            $app -eq 'main/demo' -and $update_context -and !$check_hash
        }
    }

    It 'keeps the cached payload available when app cleanup runs before installation' {
        New-Item (Join-Path $TestDrive 'demo/1.0') -ItemType Directory -Force | Out-Null
        Mock Invoke-ScoopDownload {
            'cached' | Set-Content (Join-Path $dir 'payload.zip')
            cleanup $app $false $false
            'payload.zip'
        }
        Mock install_app {
            Get-Content (Join-Path $cachedir 'payload.zip') | Should -Be 'cached'
        }

        update 'demo' $false $false $false $true @{}

        Should -Invoke install_app -Times 1 -Exactly
        @(Get-ChildItem $TestDrive -Filter '.update-*' -Force) | Should -HaveCount 0
    }
}

Describe 'scoop update installation and switch integration' -Tag 'Scoop' {
    BeforeAll {
        . "$PSScriptRoot\..\lib\decompress.ps1"
        . "$PSScriptRoot\..\lib\shortcuts.ps1"
    }

    BeforeEach {
        $script:flowRoot = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $cachedir = Join-Path $script:flowRoot 'cache'
        $script:flowOldDirectory = Join-Path $script:flowRoot 'demo/1.0'
        $script:flowNewDirectory = Join-Path $script:flowRoot 'demo/2.0'
        New-Item $cachedir, $script:flowOldDirectory -ItemType Directory -Force | Out-Null
        'old payload' | Set-Content (Join-Path $script:flowOldDirectory 'payload.bin')
        $script:flowActiveDirectory = $script:flowOldDirectory
        $script:flowEvents = @()
        $script:flowManifest = [pscustomobject]@{ version = '2.0'; url = 'https://example.org/payload.bin' }
        Mock Select-CurrentVersion { '1.0' }
        Mock installed_manifest { [pscustomobject]@{ version = '1.0' } }
        Mock install_info { [pscustomobject]@{ architecture = '64bit'; bucket = 'main' } }
        Mock manifest { $script:flowManifest }
        Mock Get-Manifest { 'demo', $script:flowManifest, 'main', $null }
        Mock versiondir { Join-Path (Join-Path $script:flowRoot 'demo') $version }
        Mock persistdir { Join-Path $script:flowRoot 'persist/demo' }
        Mock usermanifest { Join-Path $script:flowRoot 'demo.json' }
        Mock test_running_process { $false }
        Mock get_config { $false }
        Mock Invoke-ScoopDownload {
            $script:flowEvents += $(if ($dir -eq $cachedir) { 'cache' } else { 'copy' })
            'new payload' | Set-Content (Join-Path $dir 'payload.bin')
            'payload.bin'
        }
        Mock Invoke-Extraction { $script:flowEvents += 'extract' }
        Mock Invoke-Installer {
            $script:flowActiveDirectory | Should -Be $script:flowOldDirectory
            $Uninstall | Should -BeFalse
            $script:flowEvents += 'installer'
        }
        Mock Invoke-HookScript { $script:flowEvents += $HookType }
        Mock ensure_install_dir_not_in_path {}
        Mock rm_shims { $script:flowEvents += 'retire-old' }
        Mock rm_startmenu_shortcuts {}
        Mock uninstall_psmodule {}
        Mock env_rm_path {}
        Mock env_rm {}
        Mock link_current {
            $script:flowActiveDirectory = $versiondir
            $script:flowEvents += 'switch'
            $versiondir
        }
        Mock create_shims {}
        Mock create_startmenu_shortcuts {}
        Mock install_psmodule {}
        Mock env_add_path {}
        Mock env_set {}
        Mock persist_data {}
        Mock persist_permission {}
        Mock save_installed_manifest {}
        Mock save_install_info {}
        Mock success {}
    }

    It 'prepares the cache, finishes the new installer, then switches without deleting the old payload' {
        update 'demo' $false $false $false $true @{}

        $script:flowEvents | Should -Be @('cache', 'copy', 'extract', 'pre_install', 'installer', 'retire-old', 'switch', 'post_install')
        $script:flowActiveDirectory | Should -Be $script:flowNewDirectory
        Get-Content (Join-Path $script:flowOldDirectory 'payload.bin') | Should -Be 'old payload'
        Get-Content (Join-Path $script:flowNewDirectory 'payload.bin') | Should -Be 'new payload'
        Should -Invoke Invoke-ScoopDownload -Times 2 -Exactly
        Should -Invoke Get-Manifest -Times 0 -Exactly
        $saved = Get-Content (Join-Path $script:flowNewDirectory 'scoop-manifest.json') -Raw | ConvertFrom-Json
        $saved.version | Should -Be '2.0'
        $saved.url | Should -Be $script:flowManifest.url
        Should -Invoke Invoke-Installer -Times 0 -Exactly -ParameterFilter { $Uninstall }
        @(Get-ChildItem $script:flowRoot -Filter '.update-*' -Recurse -Force) | Should -HaveCount 0
    }

    It 'restores the previous files and integration after a same-version installer failure' {
        $script:flowManifest.version = '1.0'
        Mock Invoke-Installer { throw 'Reinstall failed' }

        { update 'demo' $false $true $false $true @{} } | Should -Throw '*Reinstall failed*'

        Get-Content (Join-Path $script:flowOldDirectory 'payload.bin') | Should -Be 'old payload'
        Should -Invoke link_current -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        Should -Invoke save_install_info -Times 0 -Exactly
    }

    It 'leaves current on the old version when the new installer fails' {
        Mock Invoke-Installer { throw 'New installer failed' }

        { update 'demo' $false $false $false $true @{} } | Should -Throw '*New installer failed*'

        $script:flowActiveDirectory | Should -Be $script:flowOldDirectory
        Get-Content (Join-Path $script:flowOldDirectory 'payload.bin') | Should -Be 'old payload'
        Should -Invoke link_current -Times 0 -Exactly
        Should -Invoke rm_shims -Times 0 -Exactly
        Should -Invoke save_install_info -Times 0 -Exactly
    }
}
