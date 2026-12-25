# Usage: scoop cleanup [app [<app>...]|cache] [options]
# Summary: Cleanup apps and download cache
# Help: 'scoop cleanup' removes old app versions and cleans the download cache.
# 'scoop cleanup app [<app>...]' removes old versions for all installed apps, or only the specified apps.
# 'scoop cleanup cache' removes temporary/invalid cache files, keeps only the active version cache for installed apps,
# and keeps only the newest version cache for uninstalled apps.
#
# Options (app cleanup only):
#   -g, --global       Clean up only globally installed apps

. "$PSScriptRoot\..\lib\getopt.ps1"
. "$PSScriptRoot\..\lib\manifest.ps1" # 'Select-CurrentVersion' (indirectly)
. "$PSScriptRoot\..\lib\versions.ps1" # 'Select-CurrentVersion'
. "$PSScriptRoot\..\lib\install.ps1" # 'test_version_chars'

$opt, $remaining, $err = getopt $args 'g' 'global'
if ($err) { error "scoop cleanup: $err"; exit 1 }
$global = $opt.g -or $opt.global

function scoop_cache {
    if (!(Test-Path -LiteralPath $cachedir -PathType Container)) {
        info 'Cache directory does not exist.'
        return
    }

    $filesByApp = @{}
    $files = Get-ChildItem -LiteralPath $cachedir -File -Force -ErrorAction Stop
    # Index controls before deleting anything, regardless of directory enumeration order.
    $incomplete = @{}
    foreach ($file in $files) {
        if ($file.Extension -in '.aria2', '.aria2__temp') {
            $incomplete[$file.BaseName] = $true
        }
    }
    foreach ($file in $files) {
        if ($file.Extension -in '.download', '.aria2', '.aria2__temp' -or
            $incomplete.ContainsKey($file.Name) -or
            $file.Name -notmatch '^([\w.+-]*[\w+-])#([^#]+)#[0-9a-f]{7}(?:\.[^.#]+)?\z' -or
            !(test_version_chars $Matches[2])) {
            Write-Host "Removing invalid cache file '$($file.Name)'..."
            Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop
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

    foreach ($app in $filesByApp.Keys) {
        $records = @($filesByApp[$app])
        $activeVersions = @()
        foreach ($isGlobal in @($false, $true)) {
            $currentVersion = Select-CurrentVersion -AppName $app -Global:$isGlobal
            if ((test_version_chars $currentVersion) -and
                (Test-Path -LiteralPath (versiondir $app $currentVersion $isGlobal) -PathType Container)) {
                $activeVersions += $currentVersion
            }
        }

        if (!$activeVersions) {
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
            $activeVersions = @($latest)
        }

        $records | Where-Object { $_.Version -notin $activeVersions } | ForEach-Object {
            Write-Host "Removing old cache file '$($_.File.Name)'..."
            Remove-Item -LiteralPath $_.File.FullName -Force -ErrorAction Stop
        }
    }
}

function Remove-CleanupJunctions([System.IO.DirectoryInfo]$Directory) {
    # Windows PowerShell can follow junctions; PowerShell 7 may fail on read-only ones.
    # Inspect only direct children and unlink the entry, never its target.
    $ErrorActionPreference = 'Stop'
    foreach ($child in $Directory.EnumerateDirectories()) {
        if ($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) {
            if ($child.Attributes -band [System.IO.FileAttributes]::ReadOnly) {
                attrib -R /L $child.FullName
            }
            $child.Delete()
        } else {
            Remove-CleanupJunctions $child
        }
    }
}

function cleanup($app, $global, $verbose) {
    $appDir = appdir $app $global
    if ((Get-Item -LiteralPath $appDir -Force -ErrorAction Stop).Attributes -band [IO.FileAttributes]::ReparsePoint) {
        warn "Skipping linked app directory '$appDir'."
        return
    }
    $current_version = Select-CurrentVersion -AppName $app -Global:$global
    # Require an actual version directory, not a path or a junction from a broken manifest.
    $directories = @(Get-ChildItem -LiteralPath $appDir -Directory -Attributes !ReparsePoint -Name -ErrorAction Stop)
    if (!$current_version -or $current_version -eq 'current' -or $current_version -notin $directories) {
        warn "Cannot determine the active version of '$app'; skipping cleanup."
        return
    }

    $installedVersions = Get-InstalledVersion -AppName $app -Global:$global
    $versions = $directories | Where-Object {
        if ($_ -in $current_version, 'current') { return $false }
        # A forced reinstall can leave backups and failed attempts without install metadata.
        if ($_ -match '^_[\w.+-]+\.(?:old(?:\(\d+\))?|failed\.[\da-f-]{36})$') { return $true }
        if (!(test_version_chars $_)) { return $false }
        if ($_ -in $installedVersions -or (Test-Path -LiteralPath "$appDir\$_\scoop-manifest.json" -PathType Leaf)) { return $true }
        # Untracked directories may contain user data. Only remove empty version folders.
        $_ -match '^v?\d[\w.+-]*$' -and !(Get-ChildItem -LiteralPath "$appDir\$_" -Force -ErrorAction Stop | Select-Object -First 1)
    }
    if (!$versions) {
        if ($verbose) { success "$app is already clean" }
        return
    }

    Write-Host -f yellow "Removing $app`:" -NoNewline
    $versions | ForEach-Object {
        $version = $_
        Write-Host " $version" -NoNewline
        $dir = Get-Item -LiteralPath (versiondir $app $version $global) -Force -ErrorAction Stop
        if ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) { return }
        Remove-CleanupJunctions $dir
        Remove-Item -LiteralPath $dir.FullName -ErrorAction Stop -Recurse -Force
    }
    Write-Host ''
}

function Resolve-CleanupCommand([String[]]$Arguments) {
    $spec = [pscustomobject]@{
        Mode    = 'all'
        Targets = @()
        Error   = $null
    }
    if ($Arguments.Count -eq 0) { return $spec }

    $spec.Mode = $Arguments[0]
    $spec.Targets = @($Arguments | Select-Object -Skip 1)
    if ($spec.Mode -notin 'app', 'cache') {
        $spec.Error = "'$($spec.Mode)' is not one of available subcommands: app, cache"
    } elseif ($spec.Mode -eq 'cache' -and $spec.Targets.Count -gt 0) {
        $spec.Error = 'scoop cleanup cache does not accept app names.'
    } else {
        foreach ($target in $spec.Targets) {
            if (!(Test-ScoopAppTarget $target)) {
                $spec.Error = "Invalid app target: '$target'"
                break
            }
        }
    }
    return $spec
}

$commandSpec = Resolve-CleanupCommand $remaining
if ($commandSpec.Error) {
    error $commandSpec.Error
    my_usage
    exit 1
}

if ($commandSpec.Mode -eq 'cache') {
    if ($global) {
        error 'scoop cleanup cache cannot be combined with --global.'
        exit 1
    }
    scoop_cache
    success 'Everything is shiny now!'
    exit 0
}

if ($global -and !(is_admin)) {
    error 'you need admin rights to cleanup global apps'
    exit 1
}

$explicitApps = $commandSpec.Targets.Count -gt 0
$apps = Resolve-InstalledAppTargets $commandSpec.Targets -Global:$global
foreach ($app in $apps) { cleanup @app $explicitApps }

if ($commandSpec.Mode -eq 'all') {
    scoop_cache
}

if (!$explicitApps) {
    success 'Everything is shiny now!'
}

exit 0
