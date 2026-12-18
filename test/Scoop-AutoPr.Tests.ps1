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
        Get-EventSubscriber | Unregister-Event
        Get-Event | Remove-Event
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

    It 'aborts on git errors after checkver returns from its own scope' {
        function hub {
            $global:scoopAutoPrTestCommands.Add($args -join ' ')
            $global:LASTEXITCODE = if ($args[0] -eq 'push') { 1 } else { 0 }
        }

        { & $autoPrScript -Upstream 'test/repo:master' -Dir $manifestDir -Request } | Should -Not -Throw

        $LASTEXITCODE | Should -Be 1
        $global:scoopAutoPrTestCommands[-1] | Should -Be 'push origin master'
    }
}
