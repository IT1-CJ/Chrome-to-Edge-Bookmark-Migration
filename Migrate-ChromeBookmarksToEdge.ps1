<#
.SYNOPSIS
    Migrates Google Chrome bookmarks to Microsoft Edge and exports a backup to the Desktop.

.DESCRIPTION
    Designed for RMM deployment during a Google Workspace → M365 migration.

    What this script does:
      1. Locates the Chrome bookmarks file for the current user
      2. Saves a raw JSON copy to the Desktop (timestamped, for archival/recovery)
      3. Generates a portable HTML export to the Desktop (importable by any browser)
      4. Closes Microsoft Edge if it is running
      5. Backs up any existing Edge bookmarks in-place
      6. Copies Chrome bookmarks directly into Edge's profile

.NOTES
    ─ Run in the context of the logged-in user (NOT as SYSTEM) so profile paths resolve correctly.
    ─ Edge is force-closed before import; the user should relaunch it manually afterward.
    ─ Existing Edge bookmarks are preserved as a .PreMigration_<timestamp> file alongside
      the Edge bookmarks file — not deleted.

    Exit codes
      0  Success — bookmarks backed up and imported into Edge
      1  Chrome bookmarks file not found
      2  Failed to parse Chrome bookmarks JSON
      3  Failed to write Desktop backup files
      4  Failed to import bookmarks into Edge  (desktop backups still available)
#>

#Requires -Version 5.1
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# ── Logging ───────────────────────────────────────────────────────────────────

function Write-Log {
    param(
        [string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR')]
        [string]$Level = 'INFO'
    )
    Write-Host "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')][$Level] $Message"
}

# ── HTML helpers ──────────────────────────────────────────────────────────────

function Escape-Html {
    param([string]$Text)
    $Text `
        -replace '&',  '&amp;'  `
        -replace '"',  '&quot;' `
        -replace '<',  '&lt;'   `
        -replace '>',  '&gt;'
}

function ConvertFrom-ChromeTimestamp {
    # Chrome stores timestamps as microseconds since 1601-01-01 (Windows FILETIME epoch).
    # Convert to Unix seconds (since 1970-01-01) for the HTML ADD_DATE attribute.
    param([long]$Microseconds)
    if ($Microseconds -le 0) { return 0 }
    return [long](($Microseconds / 1000000) - 11644473600)
}

function Build-HtmlNode {
    param(
        [PSObject]$Node,
        [int]$Depth = 0
    )

    $indent = '    ' * $Depth
    $sb     = [System.Text.StringBuilder]::new()

    if ($Node.type -eq 'url') {
        $title   = Escape-Html $Node.name
        $url     = Escape-Html $Node.url
        $addDate = ConvertFrom-ChromeTimestamp ([long]$Node.date_added)
        [void]$sb.AppendLine("$indent<DT><A HREF=""$url"" ADD_DATE=""$addDate"">$title</A>")
    }
    elseif ($Node.type -eq 'folder') {
        $title   = Escape-Html $Node.name
        $addDate = ConvertFrom-ChromeTimestamp ([long]$Node.date_added)
        [void]$sb.AppendLine("$indent<DT><H3 ADD_DATE=""$addDate"">$title</H3>")
        [void]$sb.AppendLine("$indent<DL><p>")
        if ($Node.children) {
            foreach ($child in $Node.children) {
                [void]$sb.Append((Build-HtmlNode -Node $child -Depth ($Depth + 1)))
            }
        }
        [void]$sb.AppendLine("$indent</DL><p>")
    }

    return $sb.ToString()
}

function Export-BookmarksAsHtml {
    param(
        [PSObject]$BookmarksData,
        [string]$OutputPath
    )

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('<!DOCTYPE NETSCAPE-Bookmark-file-1>')
    [void]$sb.AppendLine('<!-- Exported by Chrome→Edge migration script -->')
    [void]$sb.AppendLine('<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">')
    [void]$sb.AppendLine('<TITLE>Bookmarks</TITLE>')
    [void]$sb.AppendLine('<H1>Bookmarks</H1>')
    [void]$sb.AppendLine('<DL><p>')

    # Bookmarks bar
    $bar = $BookmarksData.roots.bookmark_bar
    if ($bar -and $bar.children) {
        [void]$sb.AppendLine('    <DT><H3 PERSONAL_TOOLBAR_FOLDER="true">Bookmarks bar</H3>')
        [void]$sb.AppendLine('    <DL><p>')
        foreach ($child in $bar.children) {
            [void]$sb.Append((Build-HtmlNode -Node $child -Depth 2))
        }
        [void]$sb.AppendLine('    </DL><p>')
    }

    # Other bookmarks
    $other = $BookmarksData.roots.other
    if ($other -and $other.children -and $other.children.Count -gt 0) {
        [void]$sb.AppendLine('    <DT><H3>Other bookmarks</H3>')
        [void]$sb.AppendLine('    <DL><p>')
        foreach ($child in $other.children) {
            [void]$sb.Append((Build-HtmlNode -Node $child -Depth 2))
        }
        [void]$sb.AppendLine('    </DL><p>')
    }

    # Mobile / synced bookmarks
    $synced = $BookmarksData.roots.synced
    if ($synced -and $synced.children -and $synced.children.Count -gt 0) {
        [void]$sb.AppendLine('    <DT><H3>Mobile bookmarks</H3>')
        [void]$sb.AppendLine('    <DL><p>')
        foreach ($child in $synced.children) {
            [void]$sb.Append((Build-HtmlNode -Node $child -Depth 2))
        }
        [void]$sb.AppendLine('    </DL><p>')
    }

    [void]$sb.AppendLine('</DL><p>')

    [System.IO.File]::WriteAllText($OutputPath, $sb.ToString(), [System.Text.Encoding]::UTF8)
}

# ── Bookmark counter ──────────────────────────────────────────────────────────

function Get-BookmarkCount {
    param([PSObject]$Node)
    $count = 0
    if ($Node.type -eq 'url') { $count++ }
    if ($Node.children) {
        foreach ($child in $Node.children) {
            $count += Get-BookmarkCount -Node $child
        }
    }
    return $count
}

# ── Main ──────────────────────────────────────────────────────────────────────

Write-Log "Chrome → Edge Bookmark Migration starting"
Write-Log "User: $env:USERNAME | Machine: $env:COMPUTERNAME"

# ── Step 1: Locate Chrome bookmarks ──────────────────────────────────────────

$chromeProfileRoot = "$env:LOCALAPPDATA\Google\Chrome\User Data"
$chromeBookmarksPath = $null

$profilesToCheck = @('Default') + (1..9 | ForEach-Object { "Profile $_" })

foreach ($profile in $profilesToCheck) {
    $candidate = Join-Path $chromeProfileRoot "$profile\Bookmarks"
    if (Test-Path $candidate) {
        $chromeBookmarksPath = $candidate
        Write-Log "Chrome bookmarks found: $candidate"
        break
    }
}

if (-not $chromeBookmarksPath) {
    Write-Log "No Chrome bookmarks file found under: $chromeProfileRoot" -Level ERROR
    exit 1
}

# ── Step 2: Parse JSON ────────────────────────────────────────────────────────

try {
    $rawJson       = Get-Content $chromeBookmarksPath -Raw -Encoding UTF8
    $bookmarksData = $rawJson | ConvertFrom-Json
}
catch {
    Write-Log "Failed to parse Chrome bookmarks JSON: $_" -Level ERROR
    exit 2
}

$totalCount = 0
foreach ($rootKey in @('bookmark_bar', 'other', 'synced')) {
    $rootNode = $bookmarksData.roots.$rootKey
    if ($rootNode) {
        $totalCount += Get-BookmarkCount -Node $rootNode
    }
}
Write-Log "Total bookmarks found: $totalCount"

# ── Step 3: Desktop backup (JSON + HTML) ──────────────────────────────────────

$desktop   = [Environment]::GetFolderPath('Desktop')
$timestamp = Get-Date -Format 'yyyy-MM-dd_HHmm'

$jsonBackupPath = Join-Path $desktop "Chrome_Bookmarks_$timestamp.json"
$htmlExportPath = Join-Path $desktop "Chrome_Bookmarks_$timestamp.html"

try {
    Copy-Item $chromeBookmarksPath $jsonBackupPath -Force
    Write-Log "JSON backup saved:  $jsonBackupPath"
}
catch {
    Write-Log "Failed to save JSON backup to Desktop: $_" -Level ERROR
    exit 3
}

try {
    Export-BookmarksAsHtml -BookmarksData $bookmarksData -OutputPath $htmlExportPath
    Write-Log "HTML export saved:  $htmlExportPath"
}
catch {
    # HTML export is a convenience feature; log but continue
    Write-Log "HTML export failed (non-fatal): $_" -Level WARN
    $htmlExportPath = $null
}

# ── Step 4: Close Edge ────────────────────────────────────────────────────────

$edgeProcs = Get-Process -Name 'msedge' -ErrorAction SilentlyContinue
if ($edgeProcs) {
    Write-Log "Closing Microsoft Edge ($(@($edgeProcs).Count) process(es))..."
    $edgeProcs | Stop-Process -Force
    Start-Sleep -Seconds 3
    Write-Log "Edge closed."
}
else {
    Write-Log "Microsoft Edge is not running."
}

# ── Step 5: Import into Edge ──────────────────────────────────────────────────

$edgeBookmarksPath = "$env:LOCALAPPDATA\Microsoft\Edge\User Data\Default\Bookmarks"
$edgeProfileDir    = Split-Path $edgeBookmarksPath

try {
    if (-not (Test-Path $edgeProfileDir)) {
        # Edge may never have been launched — create the directory
        Write-Log "Edge Default profile directory missing; creating it." -Level WARN
        New-Item -ItemType Directory -Path $edgeProfileDir -Force | Out-Null
    }

    if (Test-Path $edgeBookmarksPath) {
        $edgeBackup = "$edgeBookmarksPath.PreMigration_$timestamp"
        Copy-Item $edgeBookmarksPath $edgeBackup -Force
        Write-Log "Existing Edge bookmarks backed up: $edgeBackup"
    }

    Copy-Item $chromeBookmarksPath $edgeBookmarksPath -Force
    Write-Log "Chrome bookmarks imported into Edge."
}
catch {
    Write-Log "Failed to import bookmarks into Edge: $_" -Level ERROR
    Write-Log "Desktop backup still available: $jsonBackupPath" -Level WARN
    exit 4
}

# ── Summary ───────────────────────────────────────────────────────────────────

Write-Log "─────────────────────────────────────────────"
Write-Log "Migration complete."
Write-Log "  Bookmarks migrated : $totalCount"
Write-Log "  JSON backup        : $jsonBackupPath"
if ($htmlExportPath) {
    Write-Log "  HTML export        : $htmlExportPath"
}
Write-Log "  Edge will load the imported bookmarks on next launch."
Write-Log "─────────────────────────────────────────────"

exit 0
