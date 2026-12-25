<#
.SYNOPSIS
    Check manifest for a newer version.
.DESCRIPTION
    Checks websites for newer versions using an (optional) regular expression defined in the manifest.
.PARAMETER App
    Manifest name to search.
    Placeholders are supported.
.PARAMETER Dir
    Where to search for manifest(s).
.PARAMETER Update
    Update given manifest
.PARAMETER ForceUpdate
    Update given manifest(s) even when there is no new version.
    Useful for hash updates.
.PARAMETER SkipUpdated
    Updated manifests will not be shown.
.PARAMETER Version
    Update manifest to specific version.
.PARAMETER ThrowError
    Throw error as exception instead of just printing it.
.PARAMETER FailedApps
    Optional table mapping failed manifest paths to their ForceUpdate setting (internal use).
.PARAMETER Completed
    Optional reference set to true only after all checks complete (internal use).
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1
    Check all manifest inside default directory.
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 -SkipUpdated
    Check all manifest inside default directory (list only outdated manifests).
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 -Update
    Check all manifests and update All outdated manifests.
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 APP
    Check manifest APP.json inside default directory.
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 APP -Update
    Check manifest APP.json and update, if there is newer version.
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 APP -ForceUpdate
    Check manifest APP.json and update, even if there is no new version.
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 APP -Update -Version VER
    Check manifest APP.json and update, using version VER
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 APP DIR
    Check manifest APP.json inside ./DIR directory.
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 -Dir DIR
    Check all manifests inside ./DIR directory.
.EXAMPLE
    PS BUCKETROOT > .\bin\checkver.ps1 APP DIR -Update
    Check manifest APP.json inside ./DIR directory and update if there is newer version.
#>
param(
    [String] $App = '*',
    [ValidateScript( {
        if (!(Test-Path -LiteralPath $_ -PathType Container)) {
            throw "$_ is not a directory!"
        } else {
            $true
        }
    })]
    [String] $Dir,
    [Switch] $Update,
    [Switch] $ForceUpdate,
    [Switch] $SkipUpdated,
    [String] $Version = '',
    [Switch] $ThrowError,
    [hashtable] $FailedApps,
    [ref] $Completed
)

if ($Completed) { $Completed.Value = $false }

. "$PSScriptRoot\..\lib\core.ps1"
. "$PSScriptRoot\..\lib\autoupdate.ps1"
. "$PSScriptRoot\..\lib\manifest.ps1"
. "$PSScriptRoot\..\lib\buckets.ps1"
. "$PSScriptRoot\..\lib\json.ps1"
. "$PSScriptRoot\..\lib\versions.ps1"
. "$PSScriptRoot\..\lib\download.ps1"
. "$PSScriptRoot\..\lib\install.ps1" # 'test_version_chars'

if ($App -ne '*' -and (Test-Path -LiteralPath $App -PathType Leaf)) {
    $files = Get-Item -LiteralPath $App -ErrorAction Stop
    $Dir = $files.DirectoryName
} elseif ($Dir) {
    $Dir = Convert-Path -LiteralPath $Dir
    $files = @(Get-ChildItem -LiteralPath $Dir -File -Filter "$App.json" -Recurse -ErrorAction Stop)
} else {
    throw "'-Dir' parameter required if '-App' is not a filepath!"
}

if (!$files -and $Completed -and $App -ne '*') {
    error "No manifests found for '$App' in '$Dir'."
    return
}

$GitHubToken = Get-GitHubToken

# don't use $Version with $App = '*'
if ($App -eq '*' -and $Version -ne '') {
    throw "Don't use '-Version' with '-App *'!"
}

# get apps to check
$Queue = @()
$json = ''
$files | ForEach-Object {
    $file = $_.FullName
    if ($FailedApps) { [void]$FailedApps.Remove($file) }
    $json = parse_json ([WildcardPattern]::Escape($file))
    if (!$json) {
        if ($FailedApps) { $FailedApps[$file] = [bool]$ForceUpdate }
        return
    }
    if ($json.checkver) {
        $Queue += , @($_.BaseName, $json, $file)
    }
}

function Start-VersionCheck($entry) {
    $name, $json, $file = $entry
    $wc = $null

    try {
        $substitutions = Get-VersionSubstitution $json.version # 'autoupdate.ps1'

        $wc = New-Object Net.Webclient
        if ($json.checkver.useragent) {
            $wc.Headers.Add('User-Agent', (substitute $json.checkver.useragent $substitutions))
        } else {
            $wc.Headers.Add('User-Agent', (Get-UserAgent))
        }

        # Not Specified
        $url = $json.homepage
        $regex = ''
        $jsonpath = ''
        $xpath = ''
        $replace = ''

        if ($json.checkver.url) {
            $url = $json.checkver.url
        }

        if ($json.checkver.re) {
            $regex = $json.checkver.re
        } elseif ($json.checkver.regex) {
            $regex = $json.checkver.regex
        }

        ## GitHub
        #
        # ```json
        # "homepage": "<valid-repository-url>",
        # "checkver": "github"
        # ```
        #
        # or
        #
        # ```json
        # "checkver": {
        #     "github": "<valid-repository-url-or-repository-api-url>"
        # }
        # ```
        if (($json.checkver -eq 'github') -or $json.checkver.github) {
            $githubUrlPattern = '^https://((www\.)?github\.com/[\w.-]+/[\w.-]+/?|api\.github\.com/repos/[\w.-]+/[\w.-]+/.+)$'

            $inputGithubUrl = $json.homepage
            $fieldUsed = 'homepage'
            if ($json.checkver.github) {
                $inputGithubUrl = $json.checkver.github
                $fieldUsed = 'checkver.github'
            }

            if ($inputGithubUrl -notmatch $githubUrlPattern) {
                error "$name checkver expects $fieldUsed to be a valid GitHub repository URL"
                if ($FailedApps) { $FailedApps[$file] = [bool]$ForceUpdate }
                return
            }

            $url = $inputGithubUrl.TrimEnd('/')
            if ($url -notlike 'https://api.github.com*') {
                $url = $url + '/releases/latest'
            }

            if ($GitHubToken) {
                $url = $url -replace '//(www\.)?github\.com/', '//api.github.com/repos/'
                $wc.Headers.Add('Authorization', "token $GitHubToken")
            }

            if ($url -like 'https://api.github.com*') {
                # Default jsonpath/regex in GitHub API mode
                if (-not $json.checkver.script) {
                    $jsonpath = '$.tag_name'
                }
                if (-not $regex) {
                    $regex = '(?:v|V)?([\d.-]+)'
                }
            } elseif (-not $regex) {
                # Default regex in GitHub HTML mode
                $regex = '/releases/tag/(?:v|V)?([\d.-]+)'
            }
        }

        # SourceForge
        if ($regex) {
            $sourceforgeRegex = $regex
        } else {
            $sourceforgeRegex = '(?!\.)([\d.]+)(?<=\d)'
        }
        if ($json.checkver -eq 'sourceforge') {
            if ($json.homepage -match '//(sourceforge|sf)\.net/projects/(?<project>[^/]+)(/files/(?<path>[^/]+))?|//(?<project>[^.]+)\.(sourceforge\.(net|io)|sf\.net)') {
                $project = $Matches['project']
                $path = $Matches['path']
            } else {
                $project = strip_ext $name
            }
            $url = "https://sourceforge.net/projects/$project/rss"
            if ($path) {
                $url = $url + '?path=/' + $path.TrimStart('/')
            }
            $regex = "CDATA\[/$path/.*?$sourceforgeRegex.*?\]".Replace('//', '/')
        }
        if ($json.checkver.sourceforge) {
            if ($json.checkver.sourceforge -is [System.String] -and $json.checkver.sourceforge -match '(?<project>[\w-]*)(/(?<path>.*))?') {
                $project = $Matches['project']
                $path = $Matches['path']
            } else {
                $project = $json.checkver.sourceforge.project
                $path = $json.checkver.sourceforge.path
            }
            $url = "https://sourceforge.net/projects/$project/rss"
            if ($path) {
                $url = $url + '?path=/' + $path.TrimStart('/')
            }
            $regex = "CDATA\[/$path/.*?$sourceforgeRegex.*?\]".Replace('//', '/')
        }

        if ($json.checkver.jp) {
            $jsonpath = $json.checkver.jp
        }
        if ($json.checkver.jsonpath) {
            $jsonpath = $json.checkver.jsonpath
        }
        if ($json.checkver.xpath) {
            $xpath = $json.checkver.xpath
        }

        if ($json.checkver.replace -is [System.String]) { # If `checkver` is [System.String], it has a method called `Replace`
            $replace = $json.checkver.replace
        }

        if (!$jsonpath -and !$regex -and !$xpath) {
            $regex = $json.checkver
        }

        $reverse = $json.checkver.reverse -and $json.checkver.reverse -eq 'true'

        $url = substitute $url $substitutions

        $state = New-Object psobject @{
            client   = $wc
            app      = $name
            file     = $file
            url      = $url
            regex    = $regex
            json     = $json
            jsonpath = $jsonpath
            xpath    = $xpath
            reverse  = $reverse
            replace  = $replace
        }

        get_config PRIVATE_HOSTS | Where-Object { $_ -ne $null -and $url -match $_.match } | ForEach-Object {
            (ConvertFrom-StringData -StringData $_.Headers).GetEnumerator() | ForEach-Object {
                $wc.Headers[$_.Key] = $_.Value
            }
        }

        $wc.Headers.Add('Referer', (strip_filename $url))
        $task = $wc.DownloadDataTaskAsync($url)
        $pending[$task] = $state
        $wc = $null # ownership transferred to the pending check
    } catch {
        if ($FailedApps) { $FailedApps[$file] = [bool]$ForceUpdate }
        if ($ThrowError) { throw $_ }
        error "$name $($_.Exception.Message)"
    } finally {
        if ($wc) { $wc.Dispose() }
    }
}

function next($er) {
    if ($FailedApps) { $FailedApps[$file] = [bool]$ForceUpdate }
    Write-Host "$app`: " -NoNewline
    Write-Host $er -ForegroundColor DarkRed
}

function Complete-VersionCheck($state, $task) {
    $wc = $state.client
    $app = $state.app
    $file = $state.file
    $json = $state.json
    $url = $state.url
    $regexp = $state.regex
    $jsonpath = $state.jsonpath
    $xpath = $state.xpath
    $script = $json.checkver.script
    $reverse = $state.reverse
    $replace = $state.replace
    $expected_ver = $json.version
    $ver = $Version

    $matchesHashtable = @{}

    try {
        if (!$ver) {
            if (!$regexp -and $replace) {
                next "'replace' requires 're' or 'regex'"
                return
            }
            $err = $task.Exception.InnerException
            if ($err) {
                if (!$script) {
                    next "$($err.message)`r`nURL $url is not valid"
                    return
                } else {
                    # Run script despite URL download failure
                    Write-Host "$($err.message)`r`nURL $url is not valid. Falling back to checkver.script ..."
                }
            }

            $page = $null
            $source = $url

            if ($url -and !$err) {
                $result = $task.GetAwaiter().GetResult()
                $ms = New-Object System.IO.MemoryStream
                $ms.Write($result, 0, $result.Length)
                $ms.Seek(0, 0) | Out-Null
                if ($result[0] -eq 0x1F -and $result[1] -eq 0x8B) {
                    $ms = New-Object System.IO.Compression.GZipStream($ms, [System.IO.Compression.CompressionMode]::Decompress)
                }
                $page = (New-Object System.IO.StreamReader($ms, (Get-Encoding $wc))).ReadToEnd()
            }

            if ($script) {
                $page = Invoke-Command {
                    $ErrorActionPreference = 'Stop'
                    & ([scriptblock]::Create($script -join "`r`n"))
                }
                $source = 'the output of script'
            }

            if ($null -eq $page) {
                next "couldn't retrieve content from $source"
                return
            }

            if ($jsonpath) {
                # Return only a single value if regex is absent
                $noregex = [String]::IsNullOrEmpty($regexp)
                # If reverse is ON and regex is ON,
                # Then reverse would have no effect because regex handles reverse
                # on its own
                # So in this case we have to disable reverse
                $ver = json_path $page $jsonpath $null ($reverse -and $noregex) $noregex
                if (!$ver) {
                    $ver = json_path_legacy $page $jsonpath
                }
                if (!$ver) {
                    next "couldn't find '$jsonpath' in $source"
                    return
                }
            }

            if ($xpath) {
                $xml = [xml]$page
                # Find all `significant namespace declarations` from the XML file
                $nsList = $xml.SelectNodes("//namespace::*[not(. = ../../namespace::*)]")
                # Then add them into the NamespaceManager
                $nsmgr = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
                $nsList | ForEach-Object {
                    if ($_.LocalName -eq 'xmlns') {
                        $nsmgr.AddNamespace('ns', $_.Value)
                        $xpath = $xpath -replace '/([^:/]+)((?=/)|(?=$))', '/ns:$1'
                    } else {
                        $nsmgr.AddNamespace($_.LocalName, $_.Value)
                    }
                }
                # Getting version from XML, using XPath
                $ver = $xml.SelectSingleNode($xpath, $nsmgr).'#text'
                if (!$ver) {
                    next "couldn't find '$($xpath -replace 'ns:', '')' in $source"
                    return
                }
            }

            if ($jsonpath -and $regexp) {
                $page = $ver
                $ver = ''
            }

            if ($xpath -and $regexp) {
                $page = $ver
                $ver = ''
            }

            if ($regexp) {
                $re = New-Object System.Text.RegularExpressions.Regex($regexp)
                if ($reverse) {
                    $match = $re.Matches($page) | Select-Object -Last 1
                } else {
                    $match = $re.Matches($page) | Select-Object -First 1
                }

                if ($match -and $match.Success) {
                    $re.GetGroupNames() | ForEach-Object { $matchesHashtable.Add($_, $match.Groups[$_].Value) }
                    $ver = $matchesHashtable['1']
                    if ($replace) {
                        $ver = $re.Replace($match.Value, $replace)
                    }
                    if (!$ver) {
                        $ver = $matchesHashtable['version']
                    }
                } else {
                    next "couldn't match '$regexp' in $source"
                    return
                }
            }

            if (!$ver) {
                next "couldn't find new version in $source"
                return
            }
        }

        # Don't let an invalid version reach the manifest
        if (!(test_version_chars $ver)) {
            next "invalid version '$ver'"
            return
        }

        # Skip actual only if versions are same and there is no -f
        if (($ver -eq $expected_ver) -and !$ForceUpdate -and $SkipUpdated) { return }

        Write-Host "$app`: " -NoNewline

        # version hasn't changed (step over if forced update)
        if ($ver -eq $expected_ver -and !$ForceUpdate) {
            Write-Host $ver -ForegroundColor DarkGreen
            return
        }

        Write-Host $ver -ForegroundColor DarkRed -NoNewline
        Write-Host " (scoop version is $expected_ver)" -NoNewline
        $update_available = (Compare-Version -ReferenceVersion $ver -DifferenceVersion $expected_ver) -ne 0

        if ($json.autoupdate -and $update_available) {
            Write-Host ' autoupdate available' -ForegroundColor Cyan
        } else {
            Write-Host ''
        }

        # forcing an update implies updating, right?
        if ($ForceUpdate) { $Update = $true }

        if ($Update -and $json.autoupdate) {
            if ($ForceUpdate) {
                Write-Host 'Forcing autoupdate!' -ForegroundColor DarkMagenta
            }
            Invoke-AutoUpdate $app $file $json $ver $matchesHashtable # 'autoupdate.ps1'
        }
    } catch {
        next $_.Exception.Message
        if ($ThrowError) { throw }
    }
}

# Keep downloads parallel without registering or consuming session-wide events.
$pending = @{}
try {
    foreach ($entry in $Queue) { Start-VersionCheck $entry }
    while ($pending.Count) {
        $tasks = [System.Threading.Tasks.Task[]]$pending.Keys
        $index = [System.Threading.Tasks.Task]::WaitAny($tasks, 1000)
        if ($index -lt 0) { continue }
        $task = $tasks[$index]
        $state = $pending[$task]
        $pending.Remove($task)
        try {
            Complete-VersionCheck $state $task
        } finally {
            $state.client.Dispose()
        }
    }
} finally {
    foreach ($state in $pending.Values) {
        $state.client.CancelAsync()
        $state.client.Dispose()
    }
}

if ($Completed) { $Completed.Value = $true }
