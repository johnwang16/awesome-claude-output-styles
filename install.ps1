<#
.SYNOPSIS
    Windows-native installer for smixs/awesome-claude-output-styles.

.DESCRIPTION
    PowerShell port of the repo's install.sh. Requires no Git Bash, curl, or
    python3 - only PowerShell 5.1+ (Windows PowerShell or pwsh 7).

    Installs style definitions into $env:USERPROFILE\.claude\output-styles,
    plus optionally the /style slash command, the style-maker skill, and a
    per-turn style-reminder hook.

.PARAMETER Style
    One or more style names to install. If exactly one is given, it is also
    made the active style in ~/.claude/settings.json.

.PARAMETER All
    Install every style, the /style command, and the style-maker skill.
    Does not activate anything - pick one afterwards via /style or /config.

.PARAMETER List
    Print available style names and exit. No files are written.

.PARAMETER Enforce
    Also install a UserPromptSubmit hook that re-injects the active style's
    reminder every turn. Claude Code only does this natively for its built-in
    styles, so custom styles fade during long sessions without it.

.PARAMETER ClaudeDir
    Override the Claude config directory. Defaults to $env:CLAUDE_DIR, then
    ~/.claude.

.PARAMETER Ref
    Git ref (branch or tag) to install from. Defaults to 'main'.

.EXAMPLE
    .\install-output-styles.ps1 -All

.EXAMPLE
    .\install-output-styles.ps1 eli15 -Enforce

.EXAMPLE
    .\install-output-styles.ps1 -List
#>
[CmdletBinding(DefaultParameterSetName = 'Style')]
param(
    [Parameter(ParameterSetName = 'Style', Position = 0, ValueFromRemainingArguments = $true)]
    [string[]] $Style,

    [Parameter(ParameterSetName = 'All', Mandatory = $true)]
    [switch] $All,

    [Parameter(ParameterSetName = 'List', Mandatory = $true)]
    [switch] $List,

    [switch] $Enforce,

    [string] $ClaudeDir,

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
} catch { }

if (-not $ClaudeDir) {
    $ClaudeDir = if ($env:CLAUDE_DIR) { $env:CLAUDE_DIR } else { Join-Path $HOME '.claude' }
}

$Repo = 'smixs/awesome-claude-output-styles'
$Raw  = "https://raw.githubusercontent.com/$Repo/$Ref"
$Api  = "https://api.github.com/repos/$Repo/contents"

# Fallback list, mirroring install.sh's STYLES array. Used only if the GitHub
# API is unreachable or rate-limited (60 req/hr unauthenticated).
$FallbackStyles = @(
    'wait-what', 'plain-english', 'eli15', 'analogy-engine', 'feynman',
    'thing-explainer', 'ladder', 'executive', 'smart-brevity', 'coach',
    'caveman', 'adhd', 'no-slop', 'no-ai-slop', 'street', 'gen-z',
    'sportscaster', 'yoda', 'bedtime-story'
)

# Claude Code injects its own per-turn reminder for these, so the hook skips them.
$BuiltInStyles = @('default', 'Proactive', 'Explanatory', 'Learning')

function Write-Step { param([string] $Message) Write-Host "  $Message" }
function Write-Ok   { param([string] $Message) Write-Host "  $Message" -ForegroundColor Green }
function Write-Warn { param([string] $Message) Write-Host "  ! $Message" -ForegroundColor Yellow }

function Get-AvailableStyles {
    try {
        $items = Invoke-RestMethod -Uri "$Api/output-styles?ref=$Ref" -UseBasicParsing -Headers @{
            'User-Agent' = 'install-output-styles.ps1'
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
    # -OutFile writes the raw response bytes, preserving the file's UTF-8
    # encoding exactly. Round-tripping through a [string] would not.
    Invoke-WebRequest -Uri "$Raw/$RemotePath" -OutFile $LocalPath -UseBasicParsing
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
# Installed by install-output-styles.ps1 -Enforce.

$ErrorActionPreference = 'SilentlyContinue'

function Get-OutputStyle {
    param([string] $Path)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch { return $null }
    if ($null -eq $json) { return $null }
    if ($json.PSObject.Properties.Name -notcontains 'outputStyle') { return $null }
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

    if ($settings.PSObject.Properties.Name -notcontains 'hooks' -or $null -eq $settings.hooks) {
        Set-JsonProperty -Object $settings -Name 'hooks' -Value ([pscustomobject]@{})
    }
    if ($settings.hooks.PSObject.Properties.Name -notcontains 'UserPromptSubmit' -or
        $null -eq $settings.hooks.UserPromptSubmit) {
        Set-JsonProperty -Object $settings.hooks -Name 'UserPromptSubmit' -Value @()
    }

    $groups = @($settings.hooks.UserPromptSubmit)
    $already = $false
    foreach ($group in $groups) {
        if ($null -eq $group -or $group.PSObject.Properties.Name -notcontains 'hooks') { continue }
        foreach ($h in @($group.hooks)) {
            if ($null -ne $h -and
                $h.PSObject.Properties.Name -contains 'command' -and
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

Write-Host ''
Write-Host 'awesome-claude-output-styles' -ForegroundColor Cyan
Write-Host "  target: $ClaudeDir"
Write-Host ''

$available = Get-AvailableStyles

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
    Write-Host 'Usage:' -ForegroundColor Yellow
    Write-Host '  .\install-output-styles.ps1 -All [-Enforce]      install everything'
    Write-Host '  .\install-output-styles.ps1 <style> [-Enforce]   install one and activate it'
    Write-Host '  .\install-output-styles.ps1 -List                show available styles'
    Write-Host ''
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
