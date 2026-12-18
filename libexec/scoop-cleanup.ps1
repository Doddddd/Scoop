# Usage: scoop cleanup <app>|cache [options]
# Summary: Cleanup apps by removing old versions
# Help: 'scoop cleanup' cleans Scoop apps by removing old versions.
# 'scoop cleanup <app>' cleans up the old versions of that app if said versions exist.
# 'scoop cleanup cache' removes invalid cache files and all but the newest app version.
#
# You can use '*' in place of <app> or `-a`/`--all` switch to cleanup all apps.
#
# Options:
#   -a, --all          Cleanup all apps (alternative to '*')
#   -g, --global       Cleanup a globally installed app
#   -k, --cache        Remove outdated download cache
#       --dry-run      Show cache files that would be removed

. "$PSScriptRoot\..\lib\getopt.ps1"
. "$PSScriptRoot\..\lib\manifest.ps1" # 'Select-CurrentVersion' (indirectly)
. "$PSScriptRoot\..\lib\versions.ps1" # 'Select-CurrentVersion'
. "$PSScriptRoot\..\lib\install.ps1" # persist related

$opt, $apps, $err = getopt $args 'agk' 'all', 'global', 'cache', 'dry-run'
if ($err) { error "scoop cleanup: $err"; exit 1 }
$global = $opt.g -or $opt.global
$cache = $opt.k -or $opt.cache
$all = $opt.a -or $opt.all
$dry_run = $opt.'dry-run'

function scoop_cache($dry_run) {
    if (!(Test-Path $cachedir -PathType Container)) {
        info 'Cache directory does not exist.'
        return
    }

    $filesByApp = @{}
    $invalidFiles = @()
    $files = Get-ChildItem -LiteralPath $cachedir -File -ErrorAction SilentlyContinue
    foreach ($file in $files) {
        if ($file.Extension -in '.download', '.aria2' -or
            (Test-Path -LiteralPath "$($file.FullName).aria2") -or
            $file.Name -notmatch '^([^#]+)#([^#]+)#([^#]+)$') {
            $invalidFiles += $file
            continue
        }

        $record = [PSCustomObject]@{
            File    = $file
            App     = $Matches[1]
            Version = $Matches[2]
        }
        if (!$filesByApp.ContainsKey($record.App)) {
            $filesByApp[$record.App] = @()
        }
        $filesByApp[$record.App] += $record
    }

    foreach ($file in $invalidFiles) {
        Write-Host "Removing invalid cache file '$($file.Name)'..."
        if (!$dry_run) {
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop
        }
    }

    foreach ($app in $filesByApp.Keys) {
        $records = @($filesByApp[$app])
        $latest = $records[0].Version
        foreach ($record in $records | Select-Object -Skip 1) {
            try {
                if ($latest -like 'nightly-*' -and $record.Version -like 'nightly-*') {
                    $isNewer = (Compare-Version -ReferenceVersion $latest.Substring(8) -DifferenceVersion $record.Version.Substring(8)) -gt 0
                } else {
                    $isNewer = (Compare-Version -ReferenceVersion $latest -DifferenceVersion $record.Version) -gt 0
                }
            } catch {
                $isNewer = [String]::CompareOrdinal($record.Version, $latest) -gt 0
            }
            if ($isNewer) {
                $latest = $record.Version
            }
        }

        $records | Where-Object { $_.Version -ne $latest } | ForEach-Object {
            Write-Host "Removing old cache file '$($_.File.Name)'..."
            if (!$dry_run) {
                Remove-Item -LiteralPath $_.File.FullName -Force -ErrorAction Stop
            }
        }
    }

}

$cache_command = @($apps).Count -eq 1 -and $apps[0] -eq 'cache'
if ($cache_command) {
    if ($global -or $all -or $cache) {
        error 'scoop cleanup cache cannot be combined with --all, --global, or --cache.'
        exit 1
    }
    scoop_cache $dry_run
    exit 0
}

if ($dry_run) {
    error '--dry-run can only be used with scoop cleanup cache.'
    exit 1
}

if (!$apps -and !$all) { error '<app> missing'; my_usage; exit 1 }

if ($global -and !(is_admin)) {
    error 'you need admin rights to cleanup global apps'; exit 1
}

function cleanup($app, $global, $verbose, $cache) {
    $current_version = Select-CurrentVersion -AppName $app -Global:$global
    if ($cache) {
        Remove-Item "$cachedir\$app#*" -Exclude "$app#$current_version#*"
    }
    $appDir = appdir $app $global
    $versions = Get-ChildItem $appDir -Name
    $versions = $versions | Where-Object { $current_version -ne $_ -and $_ -ne 'current' }
    if (!$versions) {
        if ($verbose) { success "$app is already clean" }
        return
    }

    Write-Host -f yellow "Removing $app`:" -NoNewline
    $versions | ForEach-Object {
        $version = $_
        Write-Host " $version" -NoNewline
        $dir = versiondir $app $version $global
        # unlink all potential old link before doing recursive Remove-Item
        unlink_persist_data (installed_manifest $app $version $global) $dir
        Remove-Item $dir -ErrorAction Stop -Recurse -Force
    }
    $leftVersions = Get-ChildItem $appDir
    if ($leftVersions.Length -eq 1 -and $leftVersions.Name -eq 'current' -and $leftVersions.LinkType) {
        attrib $leftVersions.FullName -R /L
        Remove-Item $leftVersions.FullName -ErrorAction Stop -Force
        $leftVersions = $null
    }
    if (!$leftVersions) {
        Remove-Item $appDir -ErrorAction Stop -Force
    }
    Write-Host ''
}

if ($apps -or $all) {
    if ($apps -eq '*' -or $all) {
        $verbose = $false
        $apps = applist (installed_apps $false) $false
        if ($global) {
            $apps += applist (installed_apps $true) $true
        }
    } else {
        $verbose = $true
        $apps = Confirm-InstallationStatus $apps -Global:$global
    }

    # $apps is now a list of ($app, $global) tuples
    $apps | ForEach-Object { cleanup @_ $verbose $cache }

    if ($cache) {
        Remove-Item "$cachedir\*.download" -ErrorAction Ignore
    }

    if (!$verbose) {
        success 'Everything is shiny now!'
    }
}

exit 0
