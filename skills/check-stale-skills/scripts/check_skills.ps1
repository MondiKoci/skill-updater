param(
    [int]$StaleDays = 30,
    [string]$WorkspacePath = "",
    [switch]$Json,
    [switch]$NoNetwork
)

$ErrorActionPreference = "SilentlyContinue"
$now = [DateTimeOffset]::UtcNow
$results = New-Object System.Collections.Generic.List[object]

function Test-FrontmatterAndLinks {
    param([string]$SkillMdPath)
    $issues = @()
    if (-not (Test-Path -LiteralPath $SkillMdPath)) {
        return @("Missing SKILL.md")
    }
    $content = Get-Content -LiteralPath $SkillMdPath -Raw
    if ($content -notmatch '(?s)^---\r?\n(.*?)\r?\n---') {
        $issues += "Missing YAML frontmatter"
    } else {
        $fm = $Matches[1]
        if ($fm -notmatch '(?m)^name:\s*\S+') { $issues += "Missing frontmatter 'name'" }
        if ($fm -notmatch '(?m)^description:\s*\S+') { $issues += "Missing frontmatter 'description'" }
    }

    # Strip fenced code blocks so example links inside code samples are not checked
    $contentNoCode = [regex]::Replace($content, '(?s)```.*?```', '')
    $skillDir = Split-Path -Parent $SkillMdPath
    $linkMatches = [regex]::Matches($contentNoCode, '\[[^\]]+\]\((?!https?://|mailto:|#|file://|customization://|conversation://)([^)#\s]+)')
    foreach ($m in $linkMatches) {
        $rel = $m.Groups[1].Value
        $target = Join-Path $skillDir $rel
        if (-not (Test-Path -LiteralPath $target)) {
            $issues += "Broken relative link: $rel"
        }
    }
    return $issues
}

function Get-GitUpdateInfo {
    param([string]$DirPath)
    $gitDir = Join-Path $DirPath ".git"
    if (-not (Test-Path -LiteralPath $gitDir)) { return $null }
    $head = (git -C $DirPath rev-parse HEAD 2>$null)
    $remoteUrl = (git -C $DirPath remote get-url origin 2>$null)
    if (-not $head -or -not $remoteUrl) { return $null }
    $remoteHash = ""
    if (-not $NoNetwork) {
        $remoteHeadLine = (git -C $DirPath ls-remote origin HEAD 2>$null | Select-Object -First 1)
        if ($remoteHeadLine) { $remoteHash = ($remoteHeadLine -split '\s+')[0] }
    }
    return [PSCustomObject]@{
        LocalHash       = $head.Substring(0, [Math]::Min(8, $head.Length))
        RemoteHash      = if ($remoteHash) { $remoteHash.Substring(0, [Math]::Min(8, $remoteHash.Length)) } else { "offline" }
        UpdateAvailable = [bool]($remoteHash -and ($remoteHash -ne $head))
        RemoteUrl       = $remoteUrl
    }
}

# 1. Check skills.sh (.skill-lock.json & ~/.agents/skills)
$lockFile = Join-Path $HOME ".agents\.skill-lock.json"
$lockedSkills = @{}
if (Test-Path -LiteralPath $lockFile) {
    $lockData = Get-Content -LiteralPath $lockFile -Raw | ConvertFrom-Json
    if ($lockData.skills) {
        foreach ($prop in $lockData.skills.PSObject.Properties) {
            $sName = $prop.Name
            $sInfo = $prop.Value
            $lockedSkills[$sName] = $sInfo

            $skillDir = Join-Path $HOME ".agents\skills\$sName"
            $skillMd = Join-Path $skillDir "SKILL.md"
            $updatedAt = if ($sInfo.updatedAt) { [DateTimeOffset]::Parse($sInfo.updatedAt) } elseif (Test-Path -LiteralPath $skillMd) { [DateTimeOffset](Get-Item -LiteralPath $skillMd).LastWriteTimeUtc } else { $now }
            $ageDays = [Math]::Round(($now - $updatedAt).TotalDays, 1)

            $upstreamStatus = if ($NoNetwork) { "Offline (skipped)" } else { "unchecked" }
            $updateAvailable = $false

            if (-not $NoNetwork -and $sInfo.sourceType -eq "github" -and $sInfo.source) {
                $skillFolder = ($sInfo.skillPath -replace '/SKILL\.md$', '')
                $apiUrl = "https://api.github.com/repos/$($sInfo.source)/commits?path=$skillFolder&per_page=1"
                try {
                    $commits = Invoke-RestMethod -Uri $apiUrl -Headers @{ "User-Agent" = "Antigravity-Skill-Updater" } -TimeoutSec 5
                    if ($commits -and $commits.Count -gt 0) {
                        $latestCommitDate = [DateTimeOffset]::Parse($commits[0].commit.committer.date)
                        $commitSha = $commits[0].sha.Substring(0, 8)
                        if ($latestCommitDate -gt $updatedAt.AddMinutes(1)) {
                            $updateAvailable = $true
                            $upstreamStatus = "Newer commit $commitSha ($($latestCommitDate.ToString('yyyy-MM-dd')))"
                        } else {
                            $upstreamStatus = "Up to date ($commitSha)"
                        }
                    }
                } catch {
                    $upstreamStatus = "GitHub check skipped/rate-limited"
                }
            }

            $issues = Test-FrontmatterAndLinks -SkillMdPath $skillMd
            $status = if ($updateAvailable) { "UPDATE_AVAILABLE" }
                      elseif ($issues.Count -gt 0) { "BROKEN_LINKS" }
                      elseif ($ageDays -ge $StaleDays -and $upstreamStatus -notlike "Up to date*") { "STALE" }
                      else { "UP_TO_DATE" }

            $results.Add([PSCustomObject]@{
                Skill          = $sName
                Source         = "skills.sh ($($sInfo.source))"
                Location       = $skillDir
                VersionOrHash  = if ($sInfo.skillFolderHash) { $sInfo.skillFolderHash.Substring(0, [Math]::Min(8, $sInfo.skillFolderHash.Length)) } else { "n/a" }
                AgeDays        = $ageDays
                Status         = $status
                UpstreamInfo   = $upstreamStatus
                Issues         = ($issues -join "; ")
                UpdateCommand  = "npx skills add $($sInfo.source)@$sName -g -y"
            })
        }
    }
}

# Check any unlocked skills in ~/.agents/skills
$agentsSkillsDir = Join-Path $HOME ".agents\skills"
if (Test-Path -LiteralPath $agentsSkillsDir) {
    Get-ChildItem -LiteralPath $agentsSkillsDir -Directory | ForEach-Object {
        if (-not $lockedSkills.ContainsKey($_.Name)) {
            $skillMd = Join-Path $_.FullName "SKILL.md"
            $lastMod = if (Test-Path -LiteralPath $skillMd) { [DateTimeOffset](Get-Item -LiteralPath $skillMd).LastWriteTimeUtc } else { [DateTimeOffset]$_.LastWriteTimeUtc }
            $ageDays = [Math]::Round(($now - $lastMod).TotalDays, 1)
            $gitInfo = Get-GitUpdateInfo -DirPath $_.FullName
            $issues = Test-FrontmatterAndLinks -SkillMdPath $skillMd
            $status = if ($gitInfo -and $gitInfo.UpdateAvailable) { "UPDATE_AVAILABLE" }
                      elseif ($issues.Count -gt 0) { "BROKEN_LINKS" }
                      elseif ($ageDays -ge $StaleDays) { "STALE" }
                      else { "UP_TO_DATE" }

            $results.Add([PSCustomObject]@{
                Skill          = $_.Name
                Source         = "global (.agents/skills)"
                Location       = $_.FullName
                VersionOrHash  = if ($gitInfo) { $gitInfo.LocalHash } else { "local" }
                AgeDays        = $ageDays
                Status         = $status
                UpstreamInfo   = if ($gitInfo) { "Remote: $($gitInfo.RemoteHash)" } else { "No lockfile or git remote" }
                Issues         = ($issues -join "; ")
                UpdateCommand  = if ($gitInfo) { "git -C `"$($_.FullName)`" pull" } else { "npx skills update" }
            })
        }
    }
}

# 2. Check Standalone Global & Workspace Skills
$standaloneRoots = @(
    @{ Label = "global (.gemini/config/skills)"; Path = (Join-Path $HOME ".gemini\config\skills") }
)
if ($WorkspacePath -and (Test-Path -LiteralPath $WorkspacePath)) {
    foreach ($sub in @(".agents\skills", ".agent\skills", "_agents\skills", "_agent\skills")) {
        $p = Join-Path $WorkspacePath $sub
        if (Test-Path -LiteralPath $p) {
            $standaloneRoots += @{ Label = "workspace ($sub)"; Path = $p }
        }
    }
}

foreach ($root in $standaloneRoots) {
    if (Test-Path -LiteralPath $root.Path) {
        Get-ChildItem -LiteralPath $root.Path -Directory | ForEach-Object {
            $skillMd = Join-Path $_.FullName "SKILL.md"
            $lastMod = if (Test-Path -LiteralPath $skillMd) { [DateTimeOffset](Get-Item -LiteralPath $skillMd).LastWriteTimeUtc } else { [DateTimeOffset]$_.LastWriteTimeUtc }
            $ageDays = [Math]::Round(($now - $lastMod).TotalDays, 1)
            $gitInfo = Get-GitUpdateInfo -DirPath $_.FullName
            $issues = Test-FrontmatterAndLinks -SkillMdPath $skillMd
            $status = if ($gitInfo -and $gitInfo.UpdateAvailable) { "UPDATE_AVAILABLE" }
                      elseif ($issues.Count -gt 0) { "BROKEN_LINKS" }
                      elseif ($ageDays -ge $StaleDays) { "STALE" }
                      else { "UP_TO_DATE" }

            $results.Add([PSCustomObject]@{
                Skill          = $_.Name
                Source         = $root.Label
                Location       = $_.FullName
                VersionOrHash  = if ($gitInfo) { $gitInfo.LocalHash } else { "local" }
                AgeDays        = $ageDays
                Status         = $status
                UpstreamInfo   = if ($gitInfo) { "Remote: $($gitInfo.RemoteHash)" } else { "Local skill" }
                Issues         = ($issues -join "; ")
                UpdateCommand  = if ($gitInfo) { "git -C `"$($_.FullName)`" pull" } else { "Manual review of SKILL.md" }
            })
        }
    }
}

# 3. Check Plugin-Bundled Skills (~/.gemini/config/plugins/*)
$lsPlugins = @{}
if ($env:ANTIGRAVITY_CSRF_TOKEN) {
    $addr = if ($env:ANTIGRAVITY_LS_ADDRESS) { $env:ANTIGRAVITY_LS_ADDRESS } else { "localhost:5387" }
    try {
        $resp = Invoke-RestMethod -Uri "http://$addr/exa.language_server_pb.LanguageServerService/GetAllPlugins" `
            -Method Post `
            -Headers @{ "Content-Type" = "application/json"; "x-codeium-csrf-token" = $env:ANTIGRAVITY_CSRF_TOKEN } `
            -Body '{}' -TimeoutSec 4
        foreach ($p in $resp.plugins) {
            $dirName = ($p.path -split '[/\\]')[-1]
            $lsPlugins[$dirName] = $p
        }
    } catch {}
}

$pluginsRoot = Join-Path $HOME ".gemini\config\plugins"
if (Test-Path -LiteralPath $pluginsRoot) {
    Get-ChildItem -LiteralPath $pluginsRoot -Directory | ForEach-Object {
        $pDir = $_.FullName
        $pName = $_.Name
        $pjPath = Join-Path $pDir "plugin.json"
        $ivPath = Join-Path $pDir "installed_version.json"
        $pj = if (Test-Path -LiteralPath $pjPath) { Get-Content -LiteralPath $pjPath -Raw | ConvertFrom-Json } else { $null }
        $iv = if (Test-Path -LiteralPath $ivPath) { Get-Content -LiteralPath $ivPath -Raw | ConvertFrom-Json } else { $null }
        $lsInfo = $lsPlugins[$pName]

        $version = if ($pj.version) { $pj.version } elseif ($iv.version) { $iv.version } else { "unversioned" }
        $gitInfo = Get-GitUpdateInfo -DirPath $pDir
        $marketplaceId = if ($lsInfo -and $lsInfo.installedFrom -and $lsInfo.installedFrom.id) { $lsInfo.installedFrom.id } else { "" }

        $versionMismatch = ($pj.version -and $iv.version -and ($pj.version -ne $iv.version))

        $skillsFolder = Join-Path $pDir "skills"
        $skillFiles = @()
        if (Test-Path -LiteralPath $skillsFolder) {
            $skillFiles = Get-ChildItem -LiteralPath $skillsFolder -Filter "SKILL.md" -Recurse
        }

        foreach ($sf in $skillFiles) {
            $sDir = $sf.Directory.FullName
            $sName = if ($sf.Directory.FullName -eq $skillsFolder) { $pName } else { $sf.Directory.Name }
            $lastMod = [DateTimeOffset]$sf.LastWriteTimeUtc
            $ageDays = [Math]::Round(($now - $lastMod).TotalDays, 1)
            $issues = Test-FrontmatterAndLinks -SkillMdPath $sf.FullName

            $status = if (($gitInfo -and $gitInfo.UpdateAvailable) -or $versionMismatch) { "UPDATE_AVAILABLE" }
                      elseif ($issues.Count -gt 0) { "BROKEN_LINKS" }
                      elseif ($ageDays -ge $StaleDays) { "STALE" }
                      else { "UP_TO_DATE" }

            $upCmd = if ($marketplaceId) { "Reinstall Marketplace ID: $marketplaceId" }
                     elseif ($gitInfo) { "git -C `"$pDir`" pull" }
                     else { "Manual update ($pName)" }

            $results.Add([PSCustomObject]@{
                Skill          = $sName
                Source         = "plugin:$pName"
                Location       = $sDir
                VersionOrHash  = $version
                AgeDays        = $ageDays
                Status         = $status
                UpstreamInfo   = if ($marketplaceId) { "Marketplace ($marketplaceId)" } elseif ($gitInfo) { "Git ($($gitInfo.RemoteHash))" } else { "Local plugin" }
                Issues         = ($issues -join "; ")
                UpdateCommand  = $upCmd
            })
        }
    }
}

if ($Json) {
    $results | ConvertTo-Json -Depth 4
} else {
    Write-Output "=== Antigravity Installed Skills Freshness & Update Report ==="
    Write-Output ("Checked at: {0} | Staleness Threshold: {1} days | Total Skills Audited: {2}" -f $now.ToString("yyyy-MM-dd HH:mm:ss 'UTC'"), $StaleDays, $results.Count)
    Write-Output ""
    $results | Sort-Object Status, AgeDays -Descending | Format-Table Skill, Source, VersionOrHash, AgeDays, Status, UpstreamInfo, Issues -AutoSize
}
