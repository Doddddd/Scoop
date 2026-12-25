# Usage: scoop update [bucket [<bucket>...]|scoop|app [<app>...]] [options]
# Summary: Update buckets, apps, or Scoop itself
# Help: 'scoop update' updates all buckets and installed apps.
# 'scoop update bucket [<bucket>...]' updates all buckets, or only the specified buckets.
# 'scoop update scoop' updates only Scoop itself, without waiting for the automatic update interval.
# It still respects 'scoop hold scoop'.
# 'scoop update app [<app>...]' updates all installed apps, or only the specified apps.
#
# 'scoop_auto_update' updates Scoop itself first on every update command.
# By default, only 'scoop update' without a subcommand does so, every 7 days.
#
# Options:
#   -f, --force           Reinstall apps even without a newer version. With 'bucket' or 'scoop',
#                         discard local commits and changes and remove non-ignored untracked files.
#                         With 'bucket', also rebuild the selected SQLite indexes if caching is enabled.
#
# App update options:
#   -g, --global           Update global apps instead of user apps
#   -i, --independent      Don't install dependencies automatically
#   -k, --no-cache         Refresh cached files before installing
#   -s, --skip-hash-check  Skip hash validation (use with caution!)
#   -q, --quiet            Hide extraneous messages

. "$PSScriptRoot\..\lib\getopt.ps1"
. "$PSScriptRoot\..\lib\json.ps1" # 'save_install_info' in 'manifest.ps1' (indirectly)
. "$PSScriptRoot\..\lib\system.ps1"
. "$PSScriptRoot\..\lib\shortcuts.ps1"
. "$PSScriptRoot\..\lib\psmodules.ps1"
. "$PSScriptRoot\..\lib\decompress.ps1"
. "$PSScriptRoot\..\lib\manifest.ps1"
. "$PSScriptRoot\..\lib\versions.ps1"
. "$PSScriptRoot\..\lib\depends.ps1"
. "$PSScriptRoot\..\lib\install.ps1"
. "$PSScriptRoot\..\lib\download.ps1"
if (get_config USE_SQLITE_CACHE) {
    . "$PSScriptRoot\..\lib\database.ps1"
}

$opt, $remaining, $err = getopt $args 'gfiksq' 'global', 'force', 'independent', 'no-cache', 'skip-hash-check', 'quiet'
if ($err) { error "scoop update: $err"; exit 1 }
$global = $opt.g -or $opt.global
$force = $opt.f -or $opt.force
$check_hash = !($opt.s -or $opt.'skip-hash-check')
$use_cache = !($opt.k -or $opt.'no-cache')
$quiet = $opt.q -or $opt.quiet
$independent = $opt.i -or $opt.independent

$show_update_log = get_config SHOW_UPDATE_LOG $false

function Sync-Scoop {
    [CmdletBinding()]
    Param (
        [Switch]$Log,
        [Switch]$Force,
        [Switch]$Explicit
    )
    # Test if Scoop Core is hold
    if (Test-ScoopCoreOnHold) {
        Write-Host "Scoop: Update skipped." -ForegroundColor Yellow
        return $false
    }

    # check for git
    if (!(Test-GitAvailable)) {
        Write-Host "Scoop: Update failed." -ForegroundColor Red
        abort "Scoop uses Git to update itself. Run 'scoop install git' and try again."
    }

    $configRepo = coalesce (get_config SCOOP_REPO) 'https://github.com/ScoopInstaller/Scoop'
    $configBranch = coalesce (get_config SCOOP_BRANCH) 'master'
    $currentdir = versiondir 'scoop' 'current'
    if (!(Test-Path -LiteralPath "$currentdir\.git")) {
        $parent = Split-Path $currentdir
        $newdir = Join-Path $parent 'new'
        $olddir = Join-Path $parent 'old'
        if ((Test-Path -LiteralPath $newdir) -or (Test-Path -LiteralPath $olddir)) {
            abort "Scoop update failed. Check the existing 'new' and 'old' directories in '$parent'."
        }

        Invoke-Git -ArgumentList @('clone', '-q', $configRepo, '--branch', $configBranch, '--single-branch', $newdir) | Out-Null
        if ($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath "$newdir\bin\scoop.ps1")) {
            Remove-Item -LiteralPath $newdir -Force -Recurse -ErrorAction SilentlyContinue
            abort "Scoop download failed. If this appears several times, try removing SCOOP_REPO by 'scoop config rm SCOOP_REPO'"
        }

        try {
            Rename-Item -LiteralPath $currentdir -NewName 'old' -ErrorAction Stop
            Rename-Item -LiteralPath $newdir -NewName 'current' -ErrorAction Stop
        } catch {
            if (!(Test-Path -LiteralPath $currentdir) -and (Test-Path -LiteralPath $olddir)) {
                Rename-Item -LiteralPath $olddir -NewName 'current' -ErrorAction Stop
            }
            abort "Scoop update failed. Check the folders in '$parent': $_"
        }
        Write-Host "Scoop: Updated." -ForegroundColor Green
    } else {
        if (Test-Path -LiteralPath "$currentdir\..\old") {
            Remove-Item -LiteralPath "$currentdir\..\old" -Recurse -Force -ErrorAction SilentlyContinue
        }

        # A failed read or stash must stop the update before checkout/reset.
        function Invoke-ScoopGit([string[]]$ArgumentList) {
            $result = Invoke-Git -Path $currentdir -ArgumentList $ArgumentList
            if ($LASTEXITCODE -ne 0) { abort "Scoop: Git '$($ArgumentList[0])' failed." }
            return $result
        }
        $previousCommit = Invoke-ScoopGit @('rev-parse', 'HEAD')
        $currentRepo = Invoke-ScoopGit @('config', 'remote.origin.url')
        $currentBranch = Invoke-ScoopGit @('rev-parse', '--abbrev-ref', 'HEAD')

        $isRepoChanged = ($currentRepo -replace '\.git$') -ne ($configRepo -replace '\.git$')
        $isBranchChanged = $currentBranch -cne $configBranch

        # Stash uncommitted changes
        if (!$Force -and (Invoke-ScoopGit @('diff', 'HEAD', '--name-only'))) {
            if (get_config AUTOSTASH_ON_CONFLICT) {
                warn 'Uncommitted changes detected. Stashing...'
                Invoke-ScoopGit @('stash', 'push', '-m', "WIP at $([System.DateTime]::Now.ToString('o'))", '-u', '-q') | Out-Null
            } else {
                warn 'Uncommitted changes detected. Update aborted.'
                Write-Host "Scoop: Update aborted." -ForegroundColor Yellow
                if ($Explicit) { exit 1 }
                return $false
            }
        }

        if ($isRepoChanged) {
            Invoke-ScoopGit @('config', 'remote.origin.url', $configRepo) | Out-Null
        }

        if ($isRepoChanged -or $isBranchChanged) {
            # Reset git fetch refs, so that it can fetch all branches (GH-3368)
            Invoke-ScoopGit @('config', 'remote.origin.fetch', '+refs/heads/*:refs/remotes/origin/*') | Out-Null
        }

        if ($Force -or $isRepoChanged -or $isBranchChanged) {
            $remoteRef = "refs/remotes/origin/$configBranch"
            $fetchArgs = @('fetch', '--force', '-q')
            if ($Force) { $fetchArgs += '--tags' }
            Invoke-ScoopGit ($fetchArgs + @('origin', "refs/heads/$configBranch`:$remoteRef")) | Out-Null
            if ($isRepoChanged -or $isBranchChanged) {
                $checkoutArgs = @('checkout', '-B', $configBranch, '-t', $remoteRef, '-q')
                if ($Force) { $checkoutArgs += '--force' }
                Invoke-ScoopGit $checkoutArgs | Out-Null
            }
            Invoke-ScoopGit @('reset', '--hard', $remoteRef, '-q') | Out-Null
            if ($Force) { Invoke-ScoopGit @('clean', '-fdq') | Out-Null }
        } else {
            Invoke-ScoopGit @('pull', '--tags', '--force', '-q') | Out-Null
        }

        if ($Log) {
            # Sync-Scoop is evaluated as an if-condition by the caller; write
            # the log explicitly so that the condition does not capture it.
            Invoke-GitLog -Path $currentdir -CommitHash $previousCommit | ForEach-Object { Write-Host $_ }
        }

        $updatedCommit = Invoke-ScoopGit @('rev-parse', 'HEAD')
        if ($Force -or $previousCommit -ne $updatedCommit) {
            Write-Host "Scoop: Updated." -ForegroundColor Green
        } else {
            Write-Host "Scoop: Already up to date." -ForegroundColor DarkGray
        }
    }

    shim "$currentdir\bin\scoop.ps1" $false
    return $true
}

function update($app, $global, $force = $false, $quiet = $false, $independent, $suggested, $use_cache = $true, $check_hash = $true, $manifest = $null) {
    $old_version = Select-CurrentVersion -AppName $app -Global:$global
    $old_manifest = installed_manifest $app $old_version $global
    $install = install_info $app $old_version $global

    # re-use architecture, bucket and url from first install
    $architecture = Format-ArchitectureString $install.architecture
    $bucket = $install.bucket
    $url = $install.url

    # -f on an @version pin re-resolves against the bucket HEAD
    $pin_broken = $force -and $null -eq $bucket -and ($url -eq (usermanifest $app))
    if ($pin_broken) {
        $scanned, $bucket = Find-AppBucket $app
        if ($scanned) {
            $manifest = $scanned
            $url = $null
        }
    }
    if (!$manifest) {
        $manifest = manifest $app $bucket $url
    }
    $version = $manifest.version
    # Nightly disables hash checks for this payload only, not its dependencies.
    $dependency_check_hash = $check_hash
    $is_nightly = $version -eq 'nightly'
    if ($is_nightly) {
        $version = nightly_version $quiet
        $check_hash = $false
    }

    if (!$version) {
        error "No manifest available for '$app'."
        $script:updateFailed = $true
        return
    }
    if (!(test_version_chars $version)) {
        abort "Manifest version '$version' is invalid."
    }
    if (!$force -and ($old_version -eq $version)) {
        if (!$quiet) {
            warn "The latest version of '$app' ($version) is already installed."
        }
        return
    }
    $new_architecture = Get-SupportedArchitecture $manifest $architecture
    if ($null -eq $new_architecture) {
        error "'$app' doesn't support current architecture!"
        $script:updateFailed = $true
        return
    }

    if (!$quiet) { Write-Host "Updating '$app' ($old_version -> $version)" }

    if (!$quiet) { Write-Host 'Downloading new version' }
    # Prepare the cache first so a retry after closing the app can reuse the download.
    Invoke-ScoopDownload $app $version $manifest $bucket $new_architecture $cachedir $use_cache $check_hash | Out-Null

    if (test_running_process $app $global) {
        $script:updateFailed = $true
        return
    }

    $target_app = if ($bucket) { "$bucket/$app" } elseif ($url) { $url } else { $app }
    if (!$independent) {
        $apps = @(Get-Dependency $target_app $new_architecture -Manifest $manifest | Select-Object -Unique) -ne $target_app
        $apps | Where-Object { !(installed $_ $global) } | ForEach-Object {
            install_app $_ $new_architecture $global $suggested $use_cache $dependency_check_hash
            if (!(installed $_ $global)) {
                abort "Couldn't install dependency '$_'."
            }
        }
    }

    $dir = versiondir $app $old_version $global
    $backupDir = $null
    if ($force -and ($old_version -eq $version)) {
        # Move the old payload while its current link still points to it. A
        # failed move must leave the active installation completely untouched.
        $backupDir = Join-Path (Split-Path $dir) "_$version.old"
        if (Test-Path -LiteralPath $backupDir) {
            $i = 1
            while (Test-Path -LiteralPath "$backupDir($i)") {
                $i++
            }
            $backupDir = "$backupDir($i)"
        }
        Move-Item -LiteralPath $dir -Destination $backupDir -ErrorAction Stop
    }

    $update_context = @{
        app              = $app
        manifest         = $manifest
        bucket           = $bucket
        url              = $url
        version          = $version
        old_manifest     = $old_manifest
        old_directory    = $dir
        old_architecture = $architecture
    }
    try {
        # Cache preparation above already verified the payload. Installation
        # copies that same cache entry into the version directory without hashing it again.
        install_app $target_app $new_architecture $global $suggested $true $false $update_context
    } finally {
        # A same-version reinstall reuses the existing junction's target path.
        # Until integration starts we can restore it without rebuilding any shims.
        if ($backupDir -and !$update_context.prepared) {
            if (Test-Path -LiteralPath $dir) {
                $failedDir = Join-Path (Split-Path $dir) "_$version.failed.$([guid]::NewGuid())"
                Move-Item -LiteralPath $dir -Destination $failedDir -ErrorAction Stop
            }
            Move-Item -LiteralPath $backupDir -Destination $dir -ErrorAction Stop
        }
    }
}

function Resolve-UpdateCommand([String[]]$Arguments) {
    $spec = [pscustomobject]@{
        Mode    = 'all'
        Targets = @()
        Error   = $null
    }
    if ($Arguments.Count -eq 0) { return $spec }

    $spec.Mode = $Arguments[0]
    if ($spec.Mode -notin 'bucket', 'scoop', 'app') {
        $spec.Error = "'$($spec.Mode)' is not one of available subcommands: bucket, scoop, app"
        return $spec
    }

    $spec.Targets = @($Arguments | Select-Object -Skip 1)
    if ($spec.Mode -eq 'scoop' -and $spec.Targets.Count) {
        $spec.Error = "'scoop update scoop' does not accept targets."
        return $spec
    }
    foreach ($target in $spec.Targets) {
        $valid = if ($spec.Mode -eq 'app') {
            Test-ScoopAppTarget $target
        } else {
            $target -match '^[\w.+-]*[\w+-]\z'
        }
        if (!$valid) {
            $spec.Error = "Invalid $($spec.Mode) target: '$target'"
            break
        }
    }
    return $spec
}

$commandSpec = Resolve-UpdateCommand $remaining
if ($commandSpec.Error) {
    error $commandSpec.Error
    my_usage
    exit 1
}

if ($commandSpec.Mode -in 'bucket', 'scoop') {
    if ($opt.Keys | Where-Object { $_ -notin 'f', 'force' }) {
        error "scoop update: app options cannot be used with 'scoop update $($remaining[0])'."
        exit 1
    }
} elseif ($global -and !(is_admin)) {
    error 'You need admin rights to update global apps.'
    exit 1
}

$explicitSelfUpdate = $commandSpec.Mode -eq 'scoop'
if ($explicitSelfUpdate -or (Test-ScoopSelfUpdateDue $commandSpec.Mode)) {
    if (Sync-Scoop -Log:$show_update_log -Explicit:$explicitSelfUpdate -Force:($explicitSelfUpdate -and $force)) {
        set_config LAST_SCOOP_UPDATE ([System.DateTime]::Now.ToString('o')) | Out-Null
    }
}

if ($commandSpec.Mode -in 'all', 'bucket') {
    try {
        Sync-Bucket -Buckets $commandSpec.Targets -Log:$show_update_log -Force:($commandSpec.Mode -eq 'bucket' -and $force)
    } catch {
        abort $_.Exception.Message
    }
    if ($commandSpec.Mode -eq 'bucket') {
        success 'Repositories were updated successfully!'
    }
}

if ($commandSpec.Mode -in @('all', 'app')) {
    # Continue with the other selected apps after a per-app failure.
    $script:updateFailed = $false
    $held = $false
    $outdated = @()
    $explicitApps = $commandSpec.Targets.Count -gt 0
    $apps = Resolve-InstalledAppTargets $commandSpec.Targets -Global:$global

    if ($apps) {
        foreach ($entry in $apps) {
            $app, $isGlobal = $entry
            $status = app_status $app $isGlobal
            if (!$status.installed -or $status.failed) {
                error "'$app' isn't installed correctly."
                $script:updateFailed = $true
                continue
            }
            if ($status.removed -and !$force) {
                error "No manifest available for '$app'."
                $script:updateFailed = $true
                continue
            }
            if (!$force -and !$status.outdated) {
                if ($explicitApps -and !$quiet) {
                    Write-Host "$app`: $($status.version) (latest version)" -ForegroundColor Green
                }
                continue
            }
            if ($status.hold) {
                warn "'$app' is held to version $($status.version)"
                $held = $true
                continue
            }

            # Keep the exact manifest that was compared with the installed version.
            $outdated += , @($app, $isGlobal, $status.manifest)
            if ($quiet) { continue }
            $latest = $status.latest_version
            if ($force) {
                # A forced update of an @version pin resolves the bucket HEAD.
                $pin = install_info $app $status.version $isGlobal
                if (!$pin.bucket -and $pin.url -eq (usermanifest $app)) { $latest = 'HEAD (forced)' }
            }
            Write-Host -f yellow ("$app`: $($status.version) -> $latest{0}" -f ('', ' (global)')[$isGlobal])
        }

        if (!$quiet) {
            if ($outdated -and ((Test-Aria2Enabled) -and (get_config 'aria2-warning-enabled' $true))) {
                warn "Scoop uses 'aria2c' for multi-connection downloads."
                warn "Should it cause issues, run 'scoop config aria2-enabled false' to disable it."
                warn "To disable this warning, run 'scoop config aria2-warning-enabled false'."
            }
            if ($outdated.Length -gt 1) {
                Write-Host -f DarkCyan "Updating $($outdated.Length) outdated apps:"
            } elseif ($outdated.Length -eq 1) {
                Write-Host -f DarkCyan 'Updating one outdated app:'
            } elseif (!$explicitApps -and !$script:updateFailed -and !$held) {
                Write-Host -f Green "Latest versions for all apps are installed! For more information try 'scoop status'"
            }
        }
    }

    $suggested = @{}
    foreach ($entry in $outdated) {
        $app, $isGlobal, $manifest = $entry
        update $app $isGlobal $force $quiet $independent $suggested $use_cache $check_hash $manifest
    }
    if ($script:updateFailed) { exit 1 }
}

exit 0
