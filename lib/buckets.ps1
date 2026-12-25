$bucketsdir = "$scoopdir\buckets"

function Find-BucketDirectory {
    <#
    .DESCRIPTION
        Return full path for bucket with given name.
        Main bucket will be returned as default.
    .PARAMETER Name
        Name of bucket.
    .PARAMETER Root
        Root folder of bucket repository will be returned instead of 'bucket' subdirectory (if exists).
    #>
    param(
        [string] $Name = 'main',
        [switch] $Root
    )

    # Handle info passing empty string as bucket ($install.bucket)
    if (($null -eq $Name) -or ($Name -eq '')) {
        $Name = 'main'
    }
    $bucket = "$bucketsdir\$Name"

    if ((Test-Path -LiteralPath "$bucket\bucket" -PathType Container) -and !$Root) {
        $bucket = "$bucket\bucket"
    }

    return $bucket
}

function bucketdir($name) {
    Show-DeprecatedWarning $MyInvocation 'Find-BucketDirectory'

    return Find-BucketDirectory $name
}

function known_bucket_repos {
    $json = "$PSScriptRoot\..\buckets.json"

    return Get-Content $json -Raw | ConvertFrom-Json -ErrorAction stop
}

function known_bucket_repo($name) {
    $buckets = known_bucket_repos
    $buckets.$name
}

function known_buckets {
    known_bucket_repos | ForEach-Object { $_.PSObject.Properties | Select-Object -Expand 'name' }
}

function apps_in_bucket($dir) {
    return (Get-ChildItem $dir -Filter '*.json' -Recurse).BaseName
}

function Get-LocalBucket {
    <#
    .SYNOPSIS
        List all local buckets.
    #>
    if (!(Test-Path -LiteralPath $bucketsdir -PathType Container)) { return @() }
    $bucketNames = [System.Collections.Generic.List[String]](Get-ChildItem -LiteralPath $bucketsdir -Directory -ErrorAction Stop).Name
    if ($null -eq $bucketNames) {
        return @() # Return a zero-length list instead of $null.
    } else {
        $knownBuckets = known_buckets
        for ($i = $knownBuckets.Count - 1; $i -ge 0 ; $i--) {
            $name = $knownBuckets[$i]
            if ($bucketNames.Contains($name)) {
                [void]$bucketNames.Remove($name)
                $bucketNames.Insert(0, $name)
            }
        }
        return $bucketNames
    }
}

function buckets {
    Show-DeprecatedWarning $MyInvocation 'Get-LocalBucket'

    return Get-LocalBucket
}

function Convert-RepositoryUri {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory, Position = 0, ValueFromPipeline = $true)]
        [AllowEmptyString()]
        [String] $Uri
    )

    process {
        # https://git-scm.com/docs/git-clone#_git_urls
        # https://regex101.com/r/xGmwRr/1
        if ($Uri -match '(?:@|/{1,3})(?:www\.|.*@)?(?<provider>[^/]+?)(?::\d+)?[:/](?<user>.+)/(?<repo>.+?)(?:\.git)?/?$') {
            $Matches.provider, $Matches.user, $Matches.repo -join '/'
        } else {
            error "$Uri is not a valid Git URL!"
            error "Please see https://git-scm.com/docs/git-clone#_git_urls for valid ones."
            return $null
        }
    }
}

function list_buckets {
    $buckets = @()
    Get-LocalBucket | ForEach-Object {
        $bucket = [Ordered]@{ Name = $_ }
        $path = Find-BucketDirectory $_ -Root
        if ((Test-Path (Join-Path $path '.git')) -and (Get-Command git -ErrorAction SilentlyContinue)) {
            $bucket.Source = Invoke-Git -Path $path -ArgumentList @('config', 'remote.origin.url')
            $bucket.Updated = Invoke-Git -Path $path -ArgumentList @('log', '--format=%aI', '-n', '1') | Get-Date
        } else {
            $bucket.Source = friendly_path $path
            $bucket.Updated = (Get-Item "$path\bucket" -ErrorAction SilentlyContinue).LastWriteTime
        }
        $bucket.Manifests = Get-ChildItem -Path "$path\bucket" -Filter "*.json" -File -Force -Recurse -ErrorAction SilentlyContinue |
                Measure-Object | Select-Object -ExpandProperty Count
        $buckets += [PSCustomObject]$bucket
    }
    ,$buckets
}

function add_bucket($name, $repo) {
    if (!(Test-GitAvailable)) {
        error "Git is required for buckets. Run 'scoop install git' and try again."
        return 1
    }

    $dir = Find-BucketDirectory $name -Root
    if (Test-Path $dir) {
        warn "The '$name' bucket already exists. To add this bucket again, first remove it by running 'scoop bucket rm $name'."
        return 2
    }

    $uni_repo = Convert-RepositoryUri -Uri $repo
    if ($null -eq $uni_repo) {
        return 1
    }
    foreach ($bucket in Get-LocalBucket) {
        if (Test-Path -Path "$bucketsdir\$bucket\.git") {
            $remote = Invoke-Git -Path "$bucketsdir\$bucket" -ArgumentList @('config', '--get', 'remote.origin.url')
            if ((Convert-RepositoryUri -Uri $remote) -eq $uni_repo) {
                warn "Bucket $bucket already exists for $repo"
                return 2
            }
        }
    }

    Write-Host 'Checking repo... ' -NoNewline
    $out = Invoke-Git -ArgumentList @('ls-remote', $repo) 2>&1
    if ($LASTEXITCODE -ne 0) {
        error "'$repo' doesn't look like a valid git repository`n`nError given:`n$out"
        return 1
    }
    ensure $bucketsdir | Out-Null
    $dir = ensure $dir
    $out = Invoke-Git -ArgumentList @('clone', $repo, $dir, '-q')
    if ($LASTEXITCODE -ne 0) {
        error "Failed to clone '$repo' to '$dir'.`n`nError given:`n$out`n`nPlease check the repository URL or network connection and try again."
        Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
        return 1
    }
    Write-Host 'OK.'
    if (get_config USE_SQLITE_CACHE) {
        info 'Updating cache...'
        Set-ScoopDB -Path (Get-ChildItem (Find-BucketDirectory $name) -Filter '*.json' -Recurse).FullName
    }
    success "The $name bucket was added successfully."
    return 0
}

function rm_bucket($name) {
    $dir = Find-BucketDirectory $name -Root
    if (!(Test-Path $dir)) {
        error "'$name' bucket not found."
        return 1
    }

    Remove-Item $dir -Recurse -Force -ErrorAction Stop
    if (get_config USE_SQLITE_CACHE) {
        info 'Updating cache...'
        Remove-ScoopDBItem -Bucket $name
    }
    success "The $name bucket was removed successfully."
    return 0
}

# Keep Git error handling identical in the serial and parallel paths.
function Invoke-BucketPull([string]$Name, [switch]$Log, [switch]$Force) {
    $path = Find-BucketDirectory $Name -Root
    $result = [pscustomobject]@{ Name = $Name; Failed = $true; Changes = @() }
    try {
        $previous = Invoke-Git -Path $path -ArgumentList @('rev-parse', 'HEAD')
        if ($LASTEXITCODE -ne 0) { return $result }
        if ($Force) {
            $branchRef = Invoke-Git -Path $path -ArgumentList @('symbolic-ref', 'HEAD')
            if ($LASTEXITCODE -ne 0) { return $result }
            $branch = $branchRef -creplace '^refs/heads/', ''
            $remote = Invoke-Git -Path $path -ArgumentList @('config', '--get', "branch.$branch.remote")
            if ($LASTEXITCODE -ne 0) { return $result }
            $remoteBranch = Invoke-Git -Path $path -ArgumentList @('config', '--get', "branch.$branch.merge")
            if ($LASTEXITCODE -ne 0) { return $result }

            # Fetch the configured upstream explicitly so a missing remote
            # branch cannot cause a reset to a stale remote-tracking ref.
            Invoke-Git -Path $path -ArgumentList @('fetch', '--force', '-q', '--', $remote, $remoteBranch) | Out-Null
            if ($LASTEXITCODE -ne 0) { return $result }
            Invoke-Git -Path $path -ArgumentList @('reset', '--hard', '-q', 'FETCH_HEAD') | Out-Null
            if ($LASTEXITCODE -ne 0) { return $result }
            Invoke-Git -Path $path -ArgumentList @('clean', '-fdq') | Out-Null
            if ($LASTEXITCODE -ne 0) { return $result }
        } else {
            Invoke-Git -Path $path -ArgumentList @('pull', '-q') | Out-Null
            if ($LASTEXITCODE -ne 0) { return $result }
        }
        $current = Invoke-Git -Path $path -ArgumentList @('rev-parse', 'HEAD')
        if ($LASTEXITCODE -ne 0) { return $result }

        if ($previous -ne $current) {
            if ($Log) {
                Invoke-GitLog -Path $path -Name $Name -CommitHash $previous | ForEach-Object { Write-Host $_ }
            }
            if (!$Force -and (get_config USE_SQLITE_CACHE)) {
                # A rename must delete the old record and index the new one.
                # Read UTF-8 paths directly: native stdout uses the console code
                # page, and changing it would affect other parallel workers.
                $diffPath = [IO.Path]::GetTempFileName()
                try {
                    Invoke-Git -Path $path -ArgumentList @(
                        '-c', 'core.quotepath=false', 'diff', '--no-renames', '--name-status',
                        "--output=$diffPath", $previous, $current, '--', (Find-BucketDirectory $Name)
                    ) | Out-Null
                    if ($LASTEXITCODE -ne 0) { return $result }
                    $result.Changes = [IO.File]::ReadAllLines($diffPath)
                } finally {
                    [IO.File]::Delete($diffPath)
                }
            }
        }
        if ($Force -or $previous -ne $current) {
            Write-Host "${Name}: Updated." -ForegroundColor Green
        } else {
            Write-Host "${Name}: Already up to date." -ForegroundColor DarkGray
        }
        $result.Failed = $false
    } catch {
        error "${Name}: $_"
    }
    return $result
}

function Sync-Bucket {
    Param (
        [String[]]$Buckets,
        [Switch]$Log,
        [Switch]$Force
    )
    $localBuckets = @(Get-LocalBucket)
    if ($Buckets.Count -gt 0) {
        $missingBuckets = @($Buckets | Where-Object { $_ -notin $localBuckets })
        if ($missingBuckets.Count -gt 0) {
            throw "Bucket(s) not found: $($missingBuckets -join ', ')"
        }
        # Resolve names against the local list to avoid concurrent pulls on
        # the same Windows directory for e.g. "main MAIN".
        $targetNames = @($localBuckets | Where-Object { $_ -in $Buckets })
    } else {
        $targetNames = $localBuckets
    }

    if ($targetNames -and !(Test-GitAvailable)) {
        throw "Git is required to update buckets. Run 'scoop install git' and try again."
    }

    $useSQLiteCache = get_config USE_SQLITE_CACHE
    if ($useSQLiteCache -and !(Get-Command Set-ScoopDB -ErrorAction Ignore)) {
        . "$PSScriptRoot\database.ps1"
    }

    if ('main' -in $targetNames) {
        $mainRoot = Find-BucketDirectory 'main' -Root
        if (!(Test-Path -LiteralPath (Join-Path $mainRoot '.git'))) {
            # ZIP installs start with a non-Git main bucket. Keep a copy of
            # any local files and restore it if the new clone fails.
            $backup = Join-Path (ensure (usermanifestsdir)) "main.$([guid]::NewGuid()).old"
            info "Converting 'main' to Git. Saving the original bucket in '$backup'."
            Move-Item -LiteralPath $mainRoot -Destination $backup -ErrorAction Stop
            try {
                if ((add_bucket 'main' (known_bucket_repo 'main')) -ne 0) {
                    throw "Failed to add remote 'main' bucket."
                }
            } finally {
                if (!(Test-Path -LiteralPath $mainRoot)) {
                    Move-Item -LiteralPath $backup -Destination $mainRoot -ErrorAction Stop
                }
            }
        }
    }

    $gitBuckets = @(foreach ($name in $targetNames) {
        $path = Find-BucketDirectory $name -Root
        if (Test-Path -LiteralPath (Join-Path $path '.git')) {
            $name
        } elseif ($Buckets.Count) {
            throw "'$name' is not a Git repository."
        } else {
            warn "'$name' is not a Git repository. Skipped."
        }
    })

    $results = if ($PSVersionTable.PSVersion.Major -ge 7 -and $gitBuckets.Count -gt 1) {
        $gitBuckets | ForEach-Object -ThrottleLimit 5 -Parallel {
            . "$using:PSScriptRoot\core.ps1"
            . "$using:PSScriptRoot\buckets.ps1"
            Invoke-BucketPull -Name $_ -Log:$using:Log -Force:$using:Force
        }
    } else {
        foreach ($name in $gitBuckets) { Invoke-BucketPull -Name $name -Log:$Log -Force:$Force }
    }

    # Merge the workers' results on the calling thread before writing SQLite.
    $updatedFiles = @()
    $removedFiles = @()
    foreach ($result in $results) {
        if ($result.Failed) { continue }
        if ($Force -and $useSQLiteCache) {
            # A reset can roll back versions or remove local files without moving HEAD.
            Set-ScoopDB -RebuildBucket $result.Name
            continue
        }
        foreach ($line in $result.Changes) {
            $status, $file = $line -split '\s+', 2
            if ($file -notmatch '\.json$') { continue }
            if ($status -eq 'D') {
                $removedFiles += [pscustomobject]@{
                    Name   = [System.IO.Path]::GetFileNameWithoutExtension($file)
                    Bucket = $result.Name
                }
            } elseif ($status -in 'A', 'M') {
                $updatedFiles += Join-Path (Find-BucketDirectory $result.Name -Root) $file
            }
        }
    }
    if ($removedFiles.Count) { $removedFiles | Remove-ScoopDBItem }
    if ($updatedFiles.Count) { Set-ScoopDB -Path $updatedFiles }

    $successful = @($results | Where-Object { !$_.Failed } | ForEach-Object { $_.Name })
    $failed = @($gitBuckets | Where-Object { $_ -notin $successful })
    if ($failed.Count) {
        throw "Failed to update bucket(s): $($failed -join ', ')"
    }
    if (!$Buckets.Count) {
        set_config LAST_UPDATE ([System.DateTime]::Now.ToString('o')) | Out-Null
    }
}

function Update-ScoopBucketsIfOutdated([switch]$Skip) {
    if (!(is_scoop_outdated)) { return }
    if ($Skip) {
        warn 'Scoop buckets are out of date.'
        return
    }

    try {
        Sync-Bucket -Log:(get_config SHOW_UPDATE_LOG $false)
    } catch {
        warn "Bucket refresh failed: $_ Using local manifests."
    }
}

function new_issue_msg($app, $bucket, $title, $body) {
    $app, $manifest, $bucket, $url = Get-Manifest "$bucket/$app"
    $url = known_bucket_repo $bucket
    $bucket_path = "$bucketsdir\$bucket"

    if ((Test-Path $bucket_path) -and (Test-GitAvailable)) {
        $remote = Invoke-Git -Path $bucket_path -ArgumentList @('config', '--get', 'remote.origin.url')
        # Support ssh and http syntax
        # git@PROVIDER:USER/REPO.git
        # https://PROVIDER/USER/REPO.git
        $remote -match '(@|:\/\/)(?<provider>.+)[:/](?<user>.*)\/(?<repo>.*)(\.git)?$' | Out-Null
        $url = "https://$($Matches.Provider)/$($Matches.User)/$($Matches.Repo)"
    }

    if (!$url) { return 'Please contact the bucket maintainer!' }

    # Print only github repositories
    if ($url -like '*github*') {
        $title = [System.Web.HttpUtility]::UrlEncode("$app@$($manifest.version): $title")
        $body = [System.Web.HttpUtility]::UrlEncode($body)
        $url = $url -replace '\.git$', ''
        $url = "$url/issues/new?title=$title"
        if ($body) {
            $url += "&body=$body"
        }
    }

    $msg = "`nPlease try again or create a new issue by using the following link and paste your console output:"
    return "$msg`n$url"
}
