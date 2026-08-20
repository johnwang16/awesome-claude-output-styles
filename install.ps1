<#
.SYNOPSIS
    Windows-native installer for smixs/awesome-claude-output-styles.

.DESCRIPTION
    PowerShell port of the repo's install.sh. Requires no Git Bash, curl, or
    python3 - only PowerShell 5.1+ (Windows PowerShell or pwsh 7).

    Installs style definitions into $env:USERPROFILE\.claude\output-styles,
    plus optionally the /style slash command, the style-maker skill, and a
    per-turn style-reminder hook.

    Run from a local checkout of the repo and it installs from the files next
    to it instead of downloading, so local edits can be tested before pushing.

.PARAMETER Style
    One or more style names to install. If exactly one is given, it is also
    made the active style in ~/.claude/settings.json.

.PARAMETER All
    Install every style, the /style command, and the style-maker skill.
    Does not activate anything - pick one afterwards via /style or /config.

.PARAMETER List
    Print available style names and exit. No files are written.

.PARAMETER Body
    Print one style's body - the file minus its YAML frontmatter - to stdout
    and exit. For agents that read plain instruction files instead of Claude
    Code output styles. Mirrors install.sh --body.

.PARAMETER Help
    Print usage and exit 0. Also available as -h.

.PARAMETER Enforce
    Also install a UserPromptSubmit hook that re-injects the active style's
    reminder every turn. Claude Code only does this natively for its built-in
    styles, so custom styles fade during long sessions without it.

.PARAMETER ClaudeDir
    Override the Claude config directory. Defaults to $env:CLAUDE_DIR, then
    ~/.claude.

.PARAMETER Repo
    owner/name of the GitHub repo to install from. Defaults to
    smixs/awesome-claude-output-styles. Setting $env:RAW to a raw base URL
    overrides repo and ref together, mirroring install.sh's RAW variable.

.PARAMETER Ref
    Git ref (branch or tag) to install from. Defaults to 'main'.

.EXAMPLE
    .\install.ps1 -All

.EXAMPLE
    .\install.ps1 eli15 -Enforce

.EXAMPLE
    .\install.ps1 -List

.EXAMPLE
    .\install.ps1 -Body eli15 > AGENTS.md

.EXAMPLE
    .\install.ps1 -All -Repo johnwang16/awesome-claude-output-styles -Ref windows-installer
#>
[CmdletBinding(DefaultParameterSetName = 'Style')]
param(
    [Parameter(ParameterSetName = 'Style', Position = 0, ValueFromRemainingArguments = $true)]
    [string[]] $Style,

    [Parameter(ParameterSetName = 'All', Mandatory = $true)]
    [switch] $All,

    [Parameter(ParameterSetName = 'List', Mandatory = $true)]
    [switch] $List,

    [Parameter(ParameterSetName = 'Body', Mandatory = $true)]
    [string] $Body,

    [Parameter(ParameterSetName = 'Help', Mandatory = $true)]
    [Alias('h')]
    [switch] $Help,

    [switch] $Enforce,

    [string] $ClaudeDir,

    [string] $Repo,

    [string] $Ref = 'main'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
# Invoke-WebRequest's progress bar costs more time than the download itself.
$ProgressPreference = 'SilentlyContinue'

# Windows PowerShell 5.1 still defaults to SSL3/TLS1.0, which GitHub rejects.
try {
    [Net.ServicePointManager]::SecurityProtocol =
        [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    Write-Warning "Could not enable TLS 1.2 ($($_.Exception.Message.Trim())). Downloads may fail with a generic SSL error on this runtime."
}

if (-not $ClaudeDir) {
    $ClaudeDir = if ($env:CLAUDE_DIR) { $env:CLAUDE_DIR } else { Join-Path $HOME '.claude' }
}

$DefaultRepo = 'smixs/awesome-claude-output-styles'

# [System.Uri] collapses '..' segments before the request is sent, so an
# unvalidated ref like '../../someone/else/main' walks out past owner/repo and
# silently installs from a different repo. Git forbids '..' in ref names
# anyway, so rejecting it costs nothing legitimate.
function Assert-SafePathPart {
    param(
        [Parameter(Mandatory = $true)][string] $Value,
        [Parameter(Mandatory = $true)][string] $What
    )
    if ($Value -match '(^|[\\/])\.\.([\\/]|$)') {
        throw "$What contains a '..' path segment ('$Value'), which would redirect the download outside the repo. Refusing."
    }
    if ($Value -match '[\\\s?#]') {
        throw "$What contains an illegal character ('$Value'). Use a plain branch or tag name."
    }
}

# Style names become both a URL segment and a filename under $ClaudeDir, so
# anything outside this alphabet - including a leading dot - is rejected.
function Test-SafeStyleName {
    param([Parameter(Mandatory = $true)][string] $Name)
    return ($Name -match '^[A-Za-z0-9][A-Za-z0-9._-]*$')
}

function ConvertTo-UrlPath {
    param([Parameter(Mandatory = $true)][string] $Value)
    return (($Value -split '/' | ForEach-Object { [Uri]::EscapeDataString($_) }) -join '/')
}

if (-not $Repo) { $Repo = $DefaultRepo }
Assert-SafePathPart -Value $Repo -What 'Repo'
if ($Repo -notmatch '^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$') {
    throw "Repo must be in owner/name form, got '$Repo'."
}
Assert-SafePathPart -Value $Ref -What 'Ref'

# $env:RAW overrides the raw base URL outright, matching install.sh. When it
# points at raw.githubusercontent.com the repo and ref are recovered from it so
# the API listing follows too; any other host means no listing, so the built-in
# style list is used instead.
$Api = $null
if ($env:RAW) {
    $Raw = $env:RAW.TrimEnd('/')
    if ($Raw -match '^https://raw\.githubusercontent\.com/([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)/(.+)$') {
        $Repo = "$($Matches[1])/$($Matches[2])"
        $Ref  = $Matches[3]
        $Api  = "https://api.github.com/repos/$Repo/contents"
    }
} else {
    $Raw = "https://raw.githubusercontent.com/$Repo/$(ConvertTo-UrlPath $Ref)"
    $Api = "https://api.github.com/repos/$Repo/contents"
}

# Run from a checkout -> install the files sitting next to this script, no
# network. $PSScriptRoot is empty when the script is piped into iex.
$SelfDir = $null
if ($PSScriptRoot -and (Test-Path -Path (Join-Path $PSScriptRoot 'output-styles\*.md'))) {
    $SelfDir = $PSScriptRoot
}

# Fallback list, mirroring install.sh's STYLES array. Used only if the GitHub
# API is unreachable or rate-limited (60 req/hr unauthenticated).
$FallbackStyles = @(
    'wait-what', 'plain-english', 'eli15', 'analogy-engine', 'feynman',
    'thing-explainer', 'ladder', 'executive', 'smart-brevity', 'coach',
    'caveman', 'adhd', 'no-slop', 'no-ai-slop', 'street', 'gen-z',
    'sportscaster', 'yoda', 'bedtime-story'
)

function Write-Step { param([string] $Message) Write-Host "  $Message" }
function Write-Ok   { param([string] $Message) Write-Host "  $Message" -ForegroundColor Green }
function Write-Warn { param([string] $Message) Write-Host "  ! $Message" -ForegroundColor Yellow }

function Show-Usage {
    Write-Host 'Usage:' -ForegroundColor Yellow
    Write-Host '  .\install.ps1 <style> [<style>...] [-Enforce]   install styles; a single style is activated'
    Write-Host '  .\install.ps1 -All [-Enforce]                   install everything, activate nothing'
    Write-Host '  .\install.ps1 -List                             show available styles'
    Write-Host '  .\install.ps1 -Body <style>                     print a style body to stdout'
    Write-Host ''
    Write-Host '  -Enforce     also install the per-turn reminder hook, so the style never fades'
    Write-Host '  -ClaudeDir   install target (default: $env:CLAUDE_DIR, else ~\.claude)'
    Write-Host '  -Repo -Ref   source repo and git ref (default: smixs/awesome-claude-output-styles, main)'
    Write-Host ''
    Write-Host '  style-maker and style-command install by name, like any style.'
    Write-Host ''
}

function Get-AvailableStyles {
    if ($SelfDir) {
        return @(Get-ChildItem -LiteralPath (Join-Path $SelfDir 'output-styles') -Filter '*.md' |
            ForEach-Object { $_.BaseName })
    }
    if (-not $Api) { return $FallbackStyles }
    try {
        $items = Invoke-RestMethod -Uri "$Api/output-styles?ref=$(ConvertTo-UrlPath $Ref)" -UseBasicParsing -Headers @{
            'User-Agent' = 'install.ps1'
            'Accept'     = 'application/vnd.github+json'
        }
        $names = @($items |
            Where-Object { $_.type -eq 'file' -and $_.name -like '*.md' } |
            ForEach-Object { $_.name -replace '\.md$', '' })
        if ($names.Count -gt 0) { return $names }
        throw 'empty listing'
    } catch {
        Write-Warn "GitHub API unavailable ($($_.Exception.Message.Trim())); using built-in style list."
        return $FallbackStyles
    }
}

function Save-RepoFile {
    param(
        [Parameter(Mandatory = $true)][string] $RemotePath,
        [Parameter(Mandatory = $true)][string] $LocalPath
    )
    $dir = Split-Path -Parent $LocalPath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    if ($SelfDir) {
        $local = Join-Path $SelfDir ($RemotePath -replace '/', '\')
        if (Test-Path -LiteralPath $local) {
            Copy-Item -LiteralPath $local -Destination $LocalPath -Force
            return
        }
    }
    # -OutFile writes the raw response bytes, preserving the file's UTF-8
    # encoding exactly. Round-tripping through a [string] would not.
    $url = "$Raw/$RemotePath"
    try {
        Invoke-WebRequest -Uri $url -OutFile $LocalPath -UseBasicParsing
    } catch {
        throw "Could not download $url - $($_.Exception.Message.Trim().TrimEnd('.')). Check -Repo/-Ref, or run -List to see what exists."
    }
}

function Write-Utf8NoBom {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][string] $Content
    )
    # Set-Content -Encoding UTF8 emits a BOM on PS 5.1, which breaks some
    # JSON parsers. Go through .NET to get BOM-less UTF-8 on every host.
    [System.IO.File]::WriteAllText($Path, $Content, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-JsonFile {
    param([Parameter(Mandatory = $true)][string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return [pscustomobject]@{} }
    $text = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    if ([string]::IsNullOrWhiteSpace($text)) { return [pscustomobject]@{} }
    try {
        return ($text | ConvertFrom-Json)
    } catch {
        # Never silently overwrite a file we could not parse - the user's whole
        # Claude config lives here.
        throw "$Path is not valid JSON, so it cannot be updated safely. Fix or remove it, then re-run. Parser said: $($_.Exception.Message)"
    }
}

function Save-JsonFile {
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)] $Object
    )
    # -Depth 100 is not optional: PS 5.1 defaults to 2 and would silently
    # replace hooks.UserPromptSubmit[].hooks[].command with a type name.
    Write-Utf8NoBom -Path $Path -Content (($Object | ConvertTo-Json -Depth 100) + "`n")
}

function Backup-Settings {
    param([Parameter(Mandatory = $true)][string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    $backup = "$Path.bak"
    if (-not (Test-Path -LiteralPath $backup)) {
        Copy-Item -LiteralPath $Path -Destination $backup
        Write-Step "backed up settings.json -> $(Split-Path -Leaf $backup)"
    }
}

# Under Set-StrictMode -Version Latest, $obj.PSObject.Properties.Name throws
# ("The property 'Name' cannot be found on this object") when the object has no
# properties at all - which is exactly the case for a fresh settings.json or a
# newly-created hooks node. Indexing the collection is safe on both hosts.
function Test-JsonProperty {
    param(
        [Parameter(Mandatory = $true)] $Object,
        [Parameter(Mandatory = $true)][string] $Name
    )
    if ($null -eq $Object) { return $false }
    return ($null -ne $Object.PSObject.Properties[$Name])
}

function Set-JsonProperty {
    param(
        [Parameter(Mandatory = $true)] $Object,
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)] $Value
    )
    $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value -Force
}

function Get-StyleDisplayName {
    param([Parameter(Mandatory = $true)][string] $Path)
    foreach ($line in (Get-Content -LiteralPath $Path -Encoding UTF8)) {
        if ($line -match '^name:\s*(.+?)\s*$') { return $Matches[1].Trim('"', "'") }
        if ($line -match '^---\s*$' -and $script:sawFence) { break }
        if ($line -match '^---\s*$') { $script:sawFence = $true }
    }
    return $null
}

function Install-Style {
    param([Parameter(Mandatory = $true)][string] $Name)
    $dest = Join-Path $ClaudeDir "output-styles\$Name.md"
    Save-RepoFile -RemotePath "output-styles/$Name.md" -LocalPath $dest
    Write-Ok "output-styles\$Name.md"
    return $dest
}

function Install-SlashCommand {
    Save-RepoFile -RemotePath 'commands/style.md' -LocalPath (Join-Path $ClaudeDir 'commands\style.md')
    Write-Ok 'commands\style.md  (switch styles with /style)'
}

function Install-StyleMaker {
    Save-RepoFile -RemotePath 'skills/style-maker/SKILL.md' -LocalPath (Join-Path $ClaudeDir 'skills\style-maker\SKILL.md')
    Write-Ok 'skills\style-maker\SKILL.md  (ask Claude to "make my output style")'
}

# Print the style file minus its YAML frontmatter, mirroring install.sh's
# print_body: everything after the second '---' fence.
function Write-StyleBody {
    param([Parameter(Mandatory = $true)][string] $Name)
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ([System.IO.Path]::GetRandomFileName() + '.md')
    try {
        Save-RepoFile -RemotePath "output-styles/$Name.md" -LocalPath $tmp
        $fences = 0
        foreach ($line in (Get-Content -LiteralPath $tmp -Encoding UTF8)) {
            if ($fences -ge 2) { Write-Output $line; continue }
            if ($line -match '^---\s*$') { $fences++ }
        }
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

# PowerShell translation of hooks/style-reminder.sh, with one fix: the upstream
# version reads only the user settings.json, so it misses a style set in a
# project's .claude/settings.local.json. This walks the real precedence chain.
$ReminderHookBody = @'
# style-reminder - UserPromptSubmit hook for smixs/awesome-claude-output-styles.
#
# Claude Code re-injects a per-turn style reminder only for its built-in styles
# (Proactive, Explanatory, Learning). A custom style is placed in the system
# prompt once and never reinforced, so its voice fades in long sessions. This
# emits the same reminder line for whichever custom style is active.
#
# Installed by install.ps1 -Enforce.

$ErrorActionPreference = 'SilentlyContinue'

function Get-OutputStyle {
    param([string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch { return $null }
    if ($null -eq $json) { return $null }
    # Indexed lookup, not .Properties.Name: member enumeration over a property
    # collection is unreliable when the JSON object is empty.
    if ($null -eq $json.PSObject.Properties['outputStyle']) { return $null }
    return $json.outputStyle
}

# Highest precedence first. Claude Code runs hooks with the project as CWD.
$claudeDir = if ($env:CLAUDE_DIR) { $env:CLAUDE_DIR } else { Join-Path $HOME '.claude' }
$candidates = @(
    (Join-Path $PWD '.claude\settings.local.json')
    (Join-Path $PWD '.claude\settings.json')
    (Join-Path $claudeDir 'settings.json')
)

$style = $null
foreach ($candidate in $candidates) {
    $style = Get-OutputStyle -Path $candidate
    if ($style) { break }
}

if (-not $style) { exit 0 }
if (@('default', 'Proactive', 'Explanatory', 'Learning') -contains $style) { exit 0 }

Write-Output "$style output style is active. Remember to follow the specific guidelines for this style."
'@

function Install-EnforceHook {
    $hookPath = Join-Path $ClaudeDir 'hooks\style-reminder.ps1'
    $hookDir = Split-Path -Parent $hookPath
    if (-not (Test-Path -LiteralPath $hookDir)) {
        New-Item -ItemType Directory -Path $hookDir -Force | Out-Null
    }
    Write-Utf8NoBom -Path $hookPath -Content $ReminderHookBody

    # powershell.exe (5.1) is present on every Windows box; pwsh may not be.
    # -ExecutionPolicy Bypass so the hook runs under a Restricted machine policy.
    $command = "powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$hookPath`""

    $settingsPath = Join-Path $ClaudeDir 'settings.json'
    Backup-Settings -Path $settingsPath
    $settings = Read-JsonFile -Path $settingsPath

    if (-not (Test-JsonProperty -Object $settings -Name 'hooks') -or $null -eq $settings.hooks) {
        Set-JsonProperty -Object $settings -Name 'hooks' -Value ([pscustomobject]@{})
    }
    if (-not (Test-JsonProperty -Object $settings.hooks -Name 'UserPromptSubmit') -or
        $null -eq $settings.hooks.UserPromptSubmit) {
        Set-JsonProperty -Object $settings.hooks -Name 'UserPromptSubmit' -Value @()
    }

    $groups = @($settings.hooks.UserPromptSubmit)
    $already = $false
    foreach ($group in $groups) {
        if (-not (Test-JsonProperty -Object $group -Name 'hooks')) { continue }
        foreach ($h in @($group.hooks)) {
            if ((Test-JsonProperty -Object $h -Name 'command') -and
                $h.command -like '*style-reminder.ps1*') { $already = $true }
        }
    }

    if ($already) {
        Write-Step 'hooks\style-reminder.ps1  (already registered, settings.json untouched)'
        return
    }

    $entry = [pscustomobject]@{
        hooks = @([pscustomobject]@{ type = 'command'; command = $command })
    }
    Set-JsonProperty -Object $settings.hooks -Name 'UserPromptSubmit' -Value (@($groups | Where-Object { $_ }) + $entry)
    Save-JsonFile -Path $settingsPath -Object $settings
    Write-Ok 'hooks\style-reminder.ps1  (registered under hooks.UserPromptSubmit)'
}

function Set-ActiveStyle {
    param([Parameter(Mandatory = $true)][string] $StylePath)

    $script:sawFence = $false
    $displayName = Get-StyleDisplayName -Path $StylePath
    if (-not $displayName) {
        Write-Warn 'no name: in frontmatter; skipping activation.'
        return
    }

    $settingsPath = Join-Path $ClaudeDir 'settings.json'
    Backup-Settings -Path $settingsPath
    $settings = Read-JsonFile -Path $settingsPath
    Set-JsonProperty -Object $settings -Name 'outputStyle' -Value $displayName
    Save-JsonFile -Path $settingsPath -Object $settings

    Write-Ok "active style: $displayName"
    Write-Step "written to $settingsPath"
}

# ---------------------------------------------------------------- main -------

# bash-style help flags arrive as bare arguments, since PowerShell only binds
# -h / -Help / -? natively. Checked before anything prints or downloads.
if ($Help -or ($Style -and $Style[0] -in @('--help', '-help', '--h', '/?'))) {
    Show-Usage
    exit 0
}

# -Body is machine-consumed: stdout carries the style body and nothing else.
if ($Body) {
    if (-not (Test-SafeStyleName -Name $Body)) {
        throw "illegal style name: $Body"
    }
    Write-StyleBody -Name $Body
    exit 0
}

Write-Host ''
Write-Host 'awesome-claude-output-styles' -ForegroundColor Cyan
Write-Host "  target: $ClaudeDir"
if ($SelfDir) {
    Write-Host "  source: $SelfDir (local checkout)"
} else {
    Write-Host "  source: $Repo@$Ref"
}
Write-Host ''

$available = @(Get-AvailableStyles | Where-Object { Test-SafeStyleName -Name $_ })

if ($List) {
    $available | Sort-Object | ForEach-Object { Write-Host "  $_" }
    Write-Host '  style-maker'
    Write-Host '  style-command'
    Write-Host ''
    exit 0
}

if ($All) {
    foreach ($name in $available) { Install-Style -Name $name | Out-Null }
    Install-StyleMaker
    Install-SlashCommand
    if ($Enforce) { Install-EnforceHook }

    Write-Host ''
    Write-Host "Installed $($available.Count) styles. Nothing activated." -ForegroundColor Cyan
    Write-Host '  Pick one with /style, or /config -> Output style.'
    Write-Host '  Takes effect after restarting Claude Code or running /clear.'
    Write-Host ''
    exit 0
}

if (-not $Style -or $Style.Count -eq 0) {
    Show-Usage
    exit 1
}

$installed = @()
foreach ($name in $Style) {
    if ($name -eq 'style-maker')   { Install-StyleMaker;   continue }
    if ($name -eq 'style-command') { Install-SlashCommand; continue }

    if ($available -notcontains $name) {
        Write-Host ''
        Write-Host "unknown style: $name" -ForegroundColor Red
        Write-Host "run with -List to see available styles." -ForegroundColor Yellow
        Write-Host ''
        exit 1
    }
    $installed += ,(Install-Style -Name $name)
}

if ($Enforce) { Install-EnforceHook }

# Exactly one real style requested -> make it active, mirroring install.sh.
if ($installed.Count -eq 1) {
    Set-ActiveStyle -StylePath $installed[0]
    Write-Host ''
    Write-Host 'Restart Claude Code or run /clear to apply.' -ForegroundColor Cyan
} elseif ($installed.Count -gt 1) {
    Write-Host ''
    Write-Host 'Pick a style: /style, or /config -> Output style.' -ForegroundColor Cyan
}
Write-Host ''
