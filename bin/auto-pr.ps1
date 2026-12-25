<#
.SYNOPSIS
    Updates manifests and pushes them or creates pull-requests.
.DESCRIPTION
    Updates manifests and pushes them directly to the origin branch or creates pull-requests for upstream.
.PARAMETER Upstream
    Upstream repository with the target branch.
    Must be in format '<user>/<repo>:<branch>'
.PARAMETER OriginBranch
    Origin (local) branch name.
.PARAMETER App
    Manifest name to search.
    Placeholders are supported.
.PARAMETER CommitMessageFormat
    The format of the commit message.
    <app> will be replaced with the file name of manifest.
    <version> will be replaced with the version of the latest manifest.
.PARAMETER Dir
    The directory where to search for manifests.
.PARAMETER Push
    Push updates directly to 'origin branch'.
.PARAMETER Request
    Create pull-requests on 'upstream branch' for each update.
.PARAMETER Help
    Print help to console.
.PARAMETER SpecialSnowflakes
    An array of manifests, which should be updated all the time. (-ForceUpdate parameter to checkver)
.PARAMETER SkipUpdated
    Updated manifests will not be shown.
.PARAMETER ThrowError
    Throw error as exception instead of just printing it.
.EXAMPLE
    PS BUCKETROOT > .\bin\auto-pr.ps1 'someUsername/repository:branch' -Request
.EXAMPLE
    PS BUCKETROOT > .\bin\auto-pr.ps1 -Push
    Update all manifests inside 'bucket/' directory.
#>

param(
    [Parameter(Mandatory = $true)]
    [ValidateScript( {
        if (!($_ -match '^(.*)\/(.*):(.*)$')) {
            throw 'Upstream must be in this format: <user>/<repo>:<branch>'
        }
        $true
    })]
    [String] $Upstream,
    [String] $OriginBranch = 'master',
    [String] $App = '*',
    [String] $CommitMessageFormat = '<app>: Update to version <version>',
    [ValidateScript( {
        if (!(Test-Path -LiteralPath $_ -PathType Container)) {
            throw "$_ is not a directory!"
        } else {
            $true
        }
    })]
    [String] $Dir,
    [Switch] $Push,
    [Switch] $Request,
    [Switch] $Help,
    [string[]] $SpecialSnowflakes,
    [Switch] $SkipUpdated,
    [Switch] $ThrowError
)

. "$PSScriptRoot\..\lib\core.ps1"
. "$PSScriptRoot\..\lib\manifest.ps1"
. "$PSScriptRoot\..\lib\json.ps1"

if ($App -ne '*' -and (Test-Path -LiteralPath $App -PathType Leaf)) {
    $Dir = (Get-Item -LiteralPath $App -ErrorAction Stop).DirectoryName
} elseif ($Dir) {
    $Dir = Convert-Path -LiteralPath $Dir
} else {
    throw "'-Dir' parameter required if '-App' is not a filepath!"
}

if ((!$Push -and !$Request) -or $Help) {
    Write-Host @'
Usage: auto-pr.ps1 [OPTION]

Mandatory options:
  -p,  -push                       push updates directly to 'origin branch'
  -r,  -request                    create pull-requests on 'upstream branch' for each update

Optional options:
  -u,  -upstream                   upstream repository with target branch
  -o,  -originbranch               origin (local) branch name
  -h,  -help
'@
    exit 0
}

if ($IsLinux -or $IsMacOS) {
    if (!(which hub)) {
        Write-Host "Please install hub ('brew install hub' or visit: https://hub.github.com/)" -ForegroundColor Yellow
        exit 1
    }
} else {
    if (!(scoop which hub)) {
        Write-Host "Please install hub 'scoop install hub'" -ForegroundColor Yellow
        exit 1
    }
}

function Invoke-Hub([string[]] $HubArgs, [ScriptBlock] $onError) {
    Write-Host "hub $HubArgs" -ForegroundColor Green
    $output = hub @HubArgs

    if (!$? -or $LASTEXITCODE -ne 0) {
        if ($onError) { & $onError }
        abort "^^^ Error! See above ^^^ (last command: hub $HubArgs)"
    }

    return $output
}

function update_manifests([String] $app, [Switch] $force_update) {
    $completed = $false
    & "$PSScriptRoot\checkver.ps1" -App $app -Dir $Dir -Update -ForceUpdate:$force_update -SkipUpdated:$SkipUpdated -ThrowError:$ThrowError -FailedApps $failedApps -Completed ([ref]$completed)
    if (!$? -or !$completed) {
        $message = "Checking or updating '$app' did not complete."
        if ($ThrowError) { throw $message }
        abort $message
    }
}

function pull_requests($json, [String] $app, [String] $upstream, [String] $manifest, [String] $commitMessage) {
    $version = $json.version
    $homepage = $json.homepage
    $branch = "manifest/$app-$version"

    Invoke-Hub 'checkout', $OriginBranch
    Write-Host "hub rev-parse --verify $branch" -ForegroundColor Green
    hub rev-parse --verify $branch

    if ($LASTEXITCODE -eq 0) {
        Write-Host "Skipping update $app ($version) ..." -ForegroundColor Yellow
        return
    }

    Write-Host "Creating update $app ($version) ..." -ForegroundColor DarkCyan
    Invoke-Hub 'checkout', '-b', $branch
    Invoke-Hub 'add', $manifest
    Invoke-Hub 'commit', '-m', $commitMessage
    Write-Host "Pushing update $app ($version) ..." -ForegroundColor DarkCyan
    Invoke-Hub 'push', 'origin', $branch

    Start-Sleep 1
    Write-Host "Pull-Request update $app ($version) ..." -ForegroundColor DarkCyan
    Write-Host "hub pull-request -m '<msg>' -b '$upstream' -h '$branch'" -ForegroundColor Green

    $msg = @"
$commitMessage

Hello lovely humans,
a new version of [$app]($homepage) is available.

| State       | Update :rocket: |
| :---------- | :-------------- |
| New version | $version        |
"@

    hub pull-request -m "$msg" -b "$upstream" -h "$branch"
    if ($LASTEXITCODE -ne 0) {
        Invoke-Hub 'reset'
        abort "Pull Request failed! (hub pull-request -m '$commitMessage' -b '$upstream' -h '$branch')"
    }
}

Write-Host 'Updating ...' -ForegroundColor DarkCyan
if ($Push) {
    Invoke-Hub 'pull', 'origin', $OriginBranch
    Invoke-Hub 'checkout', $OriginBranch
} else {
    Invoke-Hub 'pull', 'upstream', $OriginBranch
}

$failedApps = @{}
update_manifests $App
if ($SpecialSnowflakes) {
    Write-Host "Forcing update on our special snowflakes: $($SpecialSnowflakes -join ',')" -ForegroundColor DarkCyan
    $SpecialSnowflakes -split ',' | ForEach-Object {
        update_manifests $_ -force_update
    }
}

while ($failedApps.Count -gt 0) {
    $failedManifests = @($failedApps.Keys)
    if ($ThrowError) {
        throw "Failed to check or update manifest(s): $($failedManifests -join ', ')"
    }
    Write-Host "Failed to check or update $($failedManifests.Count) manifest(s): $($failedManifests -join ', ')" -ForegroundColor DarkRed
    # A closed input stream must not cause an unattended retry loop.
    $answer = Read-Host 'Retry failed manifests? [y/N]'
    if ($answer -notin 'y', 'yes') {
        Write-Host 'Manifest update failures were not retried. No updates were pushed.' -ForegroundColor DarkRed
        exit 1
    }

    $retryApps = @($failedApps.GetEnumerator() | ForEach-Object {
        @{ Path = $_.Key; ForceUpdate = $_.Value }
    })
    foreach ($retryApp in $retryApps) {
        if (Test-Path -LiteralPath $retryApp.Path -PathType Leaf) {
            update_manifests $retryApp.Path -force_update:$retryApp.ForceUpdate
        } else {
            error "Failed manifest no longer exists: $($retryApp.Path)"
        }
    }
}

# Validate the entire diff before publishing any branch.
$changes = foreach ($manifest in (Invoke-Hub 'diff', '--name-only')) {
    if (!$manifest.EndsWith('.json')) { continue }
    $json = parse_json ([WildcardPattern]::Escape($manifest))
    if (!$json.version) {
        if ($ThrowError) { throw "Invalid manifest: $manifest" }
        abort "Invalid manifest: $manifest"
    }
    [pscustomobject]@{ Path = $manifest; Manifest = $json }
}

if (!$Push) {
    Invoke-Hub 'push', 'origin', $OriginBranch
}

foreach ($change in $changes) {
    $manifest = $change.Path
    $app = [System.IO.Path]::GetFileNameWithoutExtension($manifest)
    $json = $change.Manifest
    $version = $json.version
    $CommitMessage = $CommitMessageFormat -replace '<app>',$app -replace '<version>',$version
    if ($Push) {
        Write-Host "Creating update $app ($version) ..." -ForegroundColor DarkCyan
        Invoke-Hub 'add', $manifest

        # detect if file was staged, because it's not when only LF or CRLF have changed
        $status = Invoke-Hub 'status', '--porcelain', '-uno'
        $status = $status | Where-Object { $_ -eq "M  $manifest" }
        if ($status) {
            Invoke-Hub 'commit', '-m', $commitMessage
        } else {
            Write-Host "Skipping $app because only LF/CRLF changes were detected ..." -ForegroundColor Yellow
        }
    } else {
        pull_requests $json $app $Upstream $manifest $CommitMessage
    }
}

if ($Push) {
    Write-Host 'Rebasing local branch before push ...' -ForegroundColor DarkCyan
    Invoke-Hub 'pull', '--rebase', '--autostash', 'origin', $OriginBranch { hub rebase --abort 2>$null; hub reset --hard }
    Write-Host 'Pushing updates ...' -ForegroundColor DarkCyan
    Invoke-Hub 'push', 'origin', $OriginBranch
} else {
    Write-Host "Returning to $OriginBranch branch and removing unstaged files ..." -ForegroundColor DarkCyan
    Invoke-Hub 'checkout', '-f', $OriginBranch
}

Invoke-Hub 'reset', '--hard'
