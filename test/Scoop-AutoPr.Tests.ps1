BeforeAll {
    $autoPrScript = (Resolve-Path "$PSScriptRoot/../bin/auto-pr.ps1").Path
}

Describe 'auto-pr failure handling' -Tag 'Scoop' {
    BeforeEach {
        $manifestDir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item $manifestDir -ItemType Directory | Out-Null
        $global:scoopAutoPrTestCommands = [System.Collections.Generic.List[string]]::new()
        function which { 'hub' }
        function scoop { 'hub' }
        function hub {
            $global:scoopAutoPrTestCommands.Add($args -join ' ')
            $global:LASTEXITCODE = 0
        }
        Mock Read-Host { throw 'Unexpected retry prompt' }
    }

    AfterEach {
        Remove-Variable scoopAutoPrTestCommands -Scope Global
    }

    It 'propagates manifest update exceptions when ThrowError is set' {
        $page = Join-Path $manifestDir 'version.txt'
        Set-Content $page '2.0.0'
        @{
            version    = '1.0.0'
            homepage   = ([uri]::new($page, [UriKind]::Absolute)).AbsoluteUri
            checkver   = @{ regex = '([\d.]+)'; script = "throw 'Manifest update failed'" }
            autoupdate = @{ url = 'https://example.org/demo.exe' }
        } | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $manifestDir 'demo.json')

        { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push -ThrowError } |
            Should -Throw 'Manifest update failed'

        Should -Invoke Read-Host -Times 0
        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' }) | Should -HaveCount 0
    }

    It 'throws tracked check failures before prompting when ThrowError is set' {
        Set-Content (Join-Path $manifestDir 'demo.json') '{invalid JSON'

        { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push -ThrowError } |
            Should -Throw 'Failed to check or update manifest(s)*'

        Should -Invoke Read-Host -Times 0
        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' }) | Should -HaveCount 0
    }

    It 'does not publish after a non-terminating checkver script error (ThrowError = <throwError>)' -TestCases @(
        @{ throwError = $true }
        @{ throwError = $false }
    ) {
        param($throwError)

        $page = Join-Path $manifestDir 'version.txt'
        Set-Content $page '2.0.0'
        @{
            version  = '1.0.0'
            homepage = ([uri]::new($page, [UriKind]::Absolute)).AbsoluteUri
            checkver = @{ regex = '([\d.]+)'; script = "Write-Error 'Version check failed'; '2.0.0'" }
        } | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $manifestDir 'demo.json')
        Mock Read-Host { 'n' }

        if ($throwError) {
            { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push -ThrowError } |
                Should -Throw '*Version check failed*'
            Should -Invoke Read-Host -Times 0
        } else {
            & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push
            $LASTEXITCODE | Should -Be 1
            Should -Invoke Read-Host -Times 1
        }

        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' -or $_ -eq 'reset --hard' }) | Should -HaveCount 0
    }

    It 'tracks errors while preparing a version check (ThrowError = <throwError>)' -TestCases @(
        @{ throwError = $true }
        @{ throwError = $false }
    ) {
        param($throwError)

        @{
            version  = '1.0.0'
            homepage = 'https://example.org/'
            checkver = @{ regex = '([\d.]+)'; useragent = "invalid`nheader" }
        } | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $manifestDir 'demo.json')

        Mock Read-Host { 'n' }
        if ($throwError) {
            { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push -ThrowError } | Should -Throw
            Should -Invoke Read-Host -Times 0
        } else {
            & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push
            $LASTEXITCODE | Should -Be 1
            Should -Invoke Read-Host -Times 1
        }
        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' }) | Should -HaveCount 0
    }

    It 'stops publishing when a checkver script exits before completion (ThrowError = <throwError>, ExitCode = <exitCode>)' -TestCases @(
        @{ throwError = $true; exitCode = 0 }
        @{ throwError = $false; exitCode = 0 }
        @{ throwError = $true; exitCode = 1 }
        @{ throwError = $false; exitCode = 1 }
    ) {
        param($throwError, $exitCode)

        $page = Join-Path $manifestDir 'version.txt'
        Set-Content $page '2.0.0'
        @{
            version  = '1.0.0'
            homepage = ([uri]::new($page, [UriKind]::Absolute)).AbsoluteUri
            checkver = @{ regex = '([\d.]+)'; script = "exit $exitCode" }
        } | ConvertTo-Json -Depth 8 | Set-Content (Join-Path $manifestDir 'demo.json')

        if ($throwError) {
            { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push -ThrowError } |
                Should -Throw "Checking or updating '*' did not complete."
        } else {
            { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push } | Should -Not -Throw
            $LASTEXITCODE | Should -Be 1
        }

        Should -Invoke Read-Host -Times 0
        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' -or $_ -eq 'reset --hard' }) | Should -HaveCount 0
    }

    It 'does not retry or publish when the retry prompt receives no input' {
        Set-Content (Join-Path $manifestDir 'demo.json') '{invalid JSON'
        Mock Read-Host { $null }

        & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request

        $LASTEXITCODE | Should -Be 1
        Should -Invoke Read-Host -Times 1 -Exactly
        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' -or $_ -eq 'reset --hard' }) | Should -HaveCount 0
    }

    It 'does not publish if a requested manifest was not found' {
        { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -App missing -Push -ThrowError } |
            Should -Throw "Checking or updating 'missing' did not complete."

        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' }) | Should -HaveCount 0
    }

    It 'does not substitute a similarly named file when checking a literal manifest path' {
        $manifest = Join-Path $manifestDir 'demo[12].json'
        Set-Content -LiteralPath $manifest '{invalid JSON'
        Set-Content (Join-Path $manifestDir 'demo1.json') '{"version": "1.0.0"}'

        { & $autoPrScript -Upstream 'test/repo:master' -App $manifest -Request -ThrowError } |
            Should -Throw 'Failed to check or update manifest(s)*'

        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' }) | Should -HaveCount 0
    }

    It 'retries failed manifests before publishing' {
        $page = Join-Path $manifestDir 'version.txt'
        Set-Content $page '1.0.0'
        $manifest = Join-Path $manifestDir 'demo.json'
        Set-Content $manifest '{invalid JSON'
        Mock Read-Host {
            @{
                version  = '1.0.0'
                homepage = ([uri]::new($page, [UriKind]::Absolute)).AbsoluteUri
                checkver = '([\d.]+)'
            } | ConvertTo-Json -Depth 8 | Set-Content $manifest
            'y'
        }

        & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request

        Should -Invoke Read-Host -Times 1
        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' }) | Should -HaveCount 1
        $global:scoopAutoPrTestCommands[-1] | Should -Be 'reset --hard'
    }

    It 'does not forget a failed manifest that disappears before retrying' {
        $manifest = Join-Path $manifestDir 'demo.json'
        Set-Content $manifest '{invalid JSON'
        Mock Read-Host {
            if (Test-Path $manifest) {
                Remove-Item $manifest
                'y'
            } else {
                'n'
            }
        }

        & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request

        $LASTEXITCODE | Should -Be 1
        Should -Invoke Read-Host -Times 2
        @($global:scoopAutoPrTestCommands | Where-Object { $_ -like 'push *' -or $_ -eq 'reset --hard' }) | Should -HaveCount 0
    }

    It 'leaves unrelated session events and subscriptions intact across failed downloads and retries' {
        $eventName = "auto-pr-test-$([guid]::NewGuid())"
        $timer = [System.Timers.Timer]::new()
        Register-ObjectEvent $timer Elapsed -SourceIdentifier $eventName | Out-Null
        try {
            $event = New-Event -SourceIdentifier $eventName
            $page = Join-Path $manifestDir 'missing.txt'
            $otherPage = Join-Path $manifestDir 'present.txt'
            Set-Content $otherPage '1.0.0'
            foreach ($path in @($page, $otherPage)) {
                @{
                    version  = '1.0.0'
                    homepage = ([uri]::new($path, [UriKind]::Absolute)).AbsoluteUri
                    checkver = '([\d.]+)'
                } | ConvertTo-Json | Set-Content "$path.json"
            }
            Mock Read-Host {
                if (Test-Path $page) { return 'n' }
                Set-Content $page '1.0.0'
                'y'
            }

            & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Push

            Should -Invoke Read-Host -Times 1 -Exactly
            $global:scoopAutoPrTestCommands | Should -Contain 'push origin master'
            Get-Event -SourceIdentifier $eventName | Should -Be $event
            Get-EventSubscriber -SourceIdentifier $eventName | Should -Not -BeNullOrEmpty
        } finally {
            Unregister-Event -SourceIdentifier $eventName -ErrorAction SilentlyContinue
            Remove-Event -SourceIdentifier $eventName -ErrorAction SilentlyContinue
            $timer.Dispose()
        }
    }

    It 'checks the entire diff before publishing any changed manifest' {
        Set-Content (Join-Path $manifestDir 'demo.json') '{"version":"1.0.0"}'
        Set-Content (Join-Path $manifestDir 'invalid.json') '{}'
        function hub {
            $global:scoopAutoPrTestCommands.Add($args -join ' ')
            $global:LASTEXITCODE = 0
            if ($args[0] -eq 'diff') {
                Join-Path $manifestDir 'demo.json'
                Join-Path $manifestDir 'invalid.json'
            }
        }

        & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request

        $LASTEXITCODE | Should -Be 1
        $global:scoopAutoPrTestCommands[-1] | Should -Be 'diff --name-only'
    }

    It 'does not publish or reset the working tree after a failed diff' {
        Set-Content (Join-Path $manifestDir 'demo.json') '{"version":"1.0.0"}'
        function hub {
            $global:scoopAutoPrTestCommands.Add($args -join ' ')
            $global:LASTEXITCODE = if ($args[0] -eq 'diff') { 1 } else { 0 }
        }

        & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request

        $LASTEXITCODE | Should -Be 1
        $global:scoopAutoPrTestCommands | Should -Be @('pull upstream master', 'diff --name-only')
    }

    It 'passes the entire request commit message as a single argument before pushing' {
        Set-Content (Join-Path $manifestDir 'demo.json') '{"version":"1.0.0"}'
        Mock Start-Sleep {}
        function hub {
            $global:scoopAutoPrTestCommands.Add($args -join ' ')
            $global:LASTEXITCODE = 0
            switch ($args[0]) {
                'diff' { Join-Path $manifestDir 'demo.json' }
                'rev-parse' { $global:LASTEXITCODE = 1 }
                'commit' { $args | Should -Be @('commit', '-m', "demo's version: 1.0.0") }
            }
        }

        & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request -CommitMessageFormat "<app>'s version: <version>"

        $global:scoopAutoPrTestCommands | Should -Contain "commit -m demo's version: 1.0.0"
        $global:scoopAutoPrTestCommands | Should -Contain 'push origin manifest/demo-1.0.0'
    }

    It 'aborts on git errors after checkver returns from its own scope' {
        $page = Join-Path $manifestDir 'version.txt'
        Set-Content $page '1.0.0'
        @{
            version  = '1.0.0'
            homepage = ([uri]::new($page, [UriKind]::Absolute)).AbsoluteUri
            checkver = '([\d.]+)'
        } | ConvertTo-Json | Set-Content (Join-Path $manifestDir 'demo.json')
        function hub {
            $global:scoopAutoPrTestCommands.Add($args -join ' ')
            $global:LASTEXITCODE = if ($args[0] -eq 'push') { 1 } else { 0 }
        }

        { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request } | Should -Not -Throw

        $LASTEXITCODE | Should -Be 1
        $global:scoopAutoPrTestCommands[-1] | Should -Be 'push origin master'
    }
}
