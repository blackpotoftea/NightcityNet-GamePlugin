<#
NightCityNet-CrashReport.ps1 - after a crash, collect NightCityNet's logs, the framework logs and the
game's crash report into one zip on the Desktop, with API keys and the Windows user folder removed.
Double-click NightCityNet-CrashReport.bat beside it. What it takes, and why, is $Rules below.

  -Crashes N              newest N crash reports, none older than -MaxAgeDays (defaults: report-rules.json)
  -IncludeConversations   also take every prompt and reply; asked for when run interactively
  -GameDir / -Mo2Dir      when neither can be found from where this file sits
  -OutDir                 where the zip goes (default: the Desktop)
  -Unattended             ask nothing, open nothing
#>
[CmdletBinding()]
param(
    [int]    $Crashes     = 2,
    [int]    $MaxAgeDays  = 7,
    [switch] $IncludeConversations,
    [string] $GameDir     = "",
    [string] $Mo2Dir      = "",
    [string] $ReportQueue = "",
    [string] $OutDir      = "",
    [switch] $Unattended
)

$ErrorActionPreference = "Stop"

function Good($t) { Write-Host "  [ok]   $t" -ForegroundColor Green }
function Skip($t) { Write-Host "  [--]   $t" -ForegroundColor DarkGray }
function Warn($t) { Write-Host "  [warn] $t" -ForegroundColor Yellow }
function Fail($t) { Write-Host "  [FAIL] $t" -ForegroundColor Red }

$cet = "bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet"

# What we take and what we mask, shared with the panel's Report pane and make_dist.ps1's secrets gate.
$rulesPath = Join-Path $PSScriptRoot "report-rules.json"
if (-not (Test-Path -LiteralPath $rulesPath)) {
    Fail "report-rules.json is missing beside this script - reinstall the whole NightCityNet zip"
    exit 1
}
$ReportRules = Get-Content -LiteralPath $rulesPath -Raw -Encoding UTF8 | ConvertFrom-Json
$Rules         = @($ReportRules.rules)
$SecretKeyRule = $ReportRules.secretKey
$MinSecretLength = [int]$ReportRules.minSecretLength
if (-not $PSBoundParameters.ContainsKey('Crashes'))    { $Crashes    = [int]$ReportRules.crashes }
if (-not $PSBoundParameters.ContainsKey('MaxAgeDays')) { $MaxAgeDays = [int]$ReportRules.maxAgeDays }

# A log's last write can land just after the crash report's folder name was stamped.
$SessionGraceSeconds = [int]$ReportRules.sessionGraceSeconds

# Bytes <-> chars one to one, so a scrub can edit a binary dump without moving a byte.
$latin1 = [Text.Encoding]::GetEncoding(28591)

. (Join-Path $PSScriptRoot "NcnInstall.ps1")   # Find-Up, Read-Mo2

# Opened with ReadWrite sharing, so a log the game still holds is copied rather than refused.
function Copy-Shared($src, $dst) {
    New-Item -ItemType Directory -Force (Split-Path $dst -Parent) | Out-Null
    $in = [IO.File]::Open($src, 'Open', 'Read', 'ReadWrite, Delete')
    try {
        $out = [IO.File]::Create($dst)
        try { $in.CopyTo($out) } finally { $out.Dispose() }
    } finally { $in.Dispose() }
    [IO.File]::SetLastWriteTimeUtc($dst, [IO.File]::GetLastWriteTimeUtc($src))
}

# One candidate per relative path: the newer of the MO2 overwrite and game folder copies.
function Get-Candidates($rule) {
    $byRel = @{}
    foreach ($r in $roots) {
        $dir = Join-Path $r.Dir $rule.Dir
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -File -Force -Filter $rule.Leaf |
                         Where-Object { $_.Name -like $rule.Leaf })) {
            $rel = Join-Path $rule.Dir $f.Name
            $cur = $byRel[$rel]
            if (-not $cur -or $f.LastWriteTimeUtc -gt $cur.File.LastWriteTimeUtc) {
                $byRel[$rel] = @{ File = $f; Root = $r.Label; Rel = $rel; What = $rule.What }
            }
        }
    }
    return @($byRel.Values | Sort-Object { $_.File.LastWriteTimeUtc } -Descending)
}

function Get-CrashTime($dir) {
    if ($dir.Name -match '^Cyberpunk2077-(\d{8}-\d{6})') {
        return [datetime]::ParseExact($matches[1], 'yyyyMMdd-HHmmss', [Globalization.CultureInfo]::InvariantCulture)
    }
    return $dir.LastWriteTime
}

# Blanks every string value whose key names a credential; returns the text and the values it blanked.
function Redact-Json($text) {
    $found = New-Object System.Collections.ArrayList
    $out = [regex]::Replace($text, '"((?:[^"\\]|\\.)*)"(\s*:\s*)"((?:[^"\\]|\\.)*)"',
        [Text.RegularExpressions.MatchEvaluator]{
            param($m)
            $key = $m.Groups[1].Value; $val = $m.Groups[3].Value
            if ($key -like '_comment*' -or $val -eq '' -or $val -eq '<redacted>' -or $key -notmatch $SecretKeyRule) {
                return $m.Value
            }
            [void]$found.Add(($val -replace '\\(.)', '$1'))
            return '"' + $key + '"' + $m.Groups[2].Value + '"<redacted>"'
        })
    return @{ Text = $out; Secrets = @($found) }
}

Write-Host "`nNightCityNet crash report" -ForegroundColor Cyan

if (-not $Mo2Dir) { $Mo2Dir = Find-Up $PSScriptRoot "ModOrganizer.ini" }
$mo2 = $null
if ($Mo2Dir) {
    $mo2 = Read-Mo2 $Mo2Dir
    if (-not $GameDir) { $GameDir = $mo2.Game }
}
if (-not $GameDir) { $GameDir = Find-Up $PSScriptRoot "bin\x64\Cyberpunk2077.exe" }
if (-not $GameDir -and -not $mo2 -and -not $Unattended) {
    $p = (Read-Host "  Could not find the game. Paste your Cyberpunk 2077 or Mod Organizer 2 folder (Enter to skip)").Trim().Trim('"')
    if ($p -and (Test-Path -LiteralPath (Join-Path $p "ModOrganizer.ini"))) {
        $mo2 = Read-Mo2 $p
        $GameDir = $mo2.Game
    } elseif ($p -and (Test-Path -LiteralPath (Join-Path $p "bin\x64\Cyberpunk2077.exe"))) {
        $GameDir = $p
    }
}
if ($GameDir -and -not (Test-Path -LiteralPath $GameDir -PathType Container)) {
    Warn "game folder $GameDir does not exist"
    $GameDir = ""
}

$roots = New-Object System.Collections.ArrayList
if ($mo2)     { [void]$roots.Add(@{ Label = "MO2 overwrite"; Dir = $mo2.Overwrite }) }
# Root Builder files a game-root write (red4ext\logs) under overwrite\Root\.
if ($mo2)     { [void]$roots.Add(@{ Label = "MO2 overwrite (Root Builder)"; Dir = (Join-Path $mo2.Overwrite "Root") }) }
if ($GameDir) { [void]$roots.Add(@{ Label = "game folder"; Dir = $GameDir }) }

if ($mo2)     { Good ("Mod Organizer 2: " + $mo2.Dir + $(if ($mo2.Profile) { "  (profile " + $mo2.Profile + ")" } else { "" })) }
if ($GameDir) { Good "game: $GameDir" } else { Warn "game folder not found - only the crash reports can be collected" }
if (@(Get-Process -Name Cyberpunk2077 -ErrorAction SilentlyContinue).Count -gt 0) {
    Warn "Cyberpunk 2077 is still running - its logs may be incomplete"
}

if (-not $ReportQueue) { $ReportQueue = Join-Path $env:LOCALAPPDATA "REDEngine\ReportQueue" }
$crashDirs = @()
$crashTotal = 0
if (Test-Path -LiteralPath $ReportQueue -PathType Container) {
    $all = @(Get-ChildItem -LiteralPath $ReportQueue -Directory | Where-Object { $_.Name -like 'Cyberpunk2077-*' })
    $crashTotal = $all.Count
    $cutoff = (Get-Date).AddDays(-$MaxAgeDays)
    $crashDirs = @($all | Where-Object { $_.LastWriteTime -ge $cutoff } | Sort-Object LastWriteTime -Descending |
                   Select-Object -First ([Math]::Max(0, $Crashes)))
}
$crashTimes = @($crashDirs | ForEach-Object { Get-CrashTime $_ })

$picked = @{}
$redacted = @()   # the staged copies of every `redact` rule: blanked, and never zipped with a secret left in
$notFound = @()
$leftOut = @()
$secrets = New-Object System.Collections.ArrayList
foreach ($rule in $Rules) {
    $cands = Get-Candidates $rule
    if ($cands.Count -eq 0) { $notFound += (Join-Path $rule.Dir $rule.Leaf); continue }
    if ($rule.redact) {
        # Every copy, not only the one taken: a lifted pre-0.2.1 config can hold an older key an older log saw.
        foreach ($c in $cands) {
            try { foreach ($s in (Redact-Json ([IO.File]::ReadAllText($c.File.FullName))).Secrets) { [void]$secrets.Add($s) } }
            catch { Warn ("could not read " + $c.Rel + " for secrets: " + $_.Exception.Message) }
        }
    }
    if ($rule.Private -and -not $IncludeConversations) { $leftOut += $cands[0]; continue }
    $take = @($cands | Select-Object -First $rule.Keep)
    if ($rule.Session) {
        foreach ($t in $crashTimes) {
            $take += @($cands | Where-Object { $_.File.LastWriteTime -le $t.AddSeconds($SessionGraceSeconds) } |
                       Select-Object -First 1)
        }
    }
    foreach ($c in $take) {
        $picked[$c.Rel] = $c
        if ($rule.redact) { $redacted += (Join-Path "game" $c.Rel) }
    }
}

if ($leftOut.Count -gt 0 -and -not $Unattended) {
    Write-Host ""
    Write-Host "  Also include your conversation logs? They hold every prompt and reply - your chats with NPCs."
    Write-Host "  They help with 'an NPC said something wrong', not with crashes."
    if ((Read-Host "  Include them? [y/N]") -match '^\s*y') {
        foreach ($c in $leftOut) { $picked[$c.Rel] = $c }
        $leftOut = @()
    }
}

$stamp = Get-Date -Format "yyyyMMdd-HHmmss"
$name  = "NightCityNet-CrashReport-$stamp"
$stage = Join-Path ([IO.Path]::GetTempPath()) $name
if (-not $OutDir) { $OutDir = [Environment]::GetFolderPath('Desktop') }
if (-not $OutDir) { $OutDir = $PSScriptRoot }
$zip = Join-Path $OutDir "$name.zip"

$exitCode = 0
try {
    Write-Host ""
    $taken = @()
    $unreadable = @()
    foreach ($c in @($picked.Values | Sort-Object { $_.Rel })) {
        $zipRel = Join-Path "game" $c.Rel
        try {
            Copy-Shared $c.File.FullName (Join-Path $stage $zipRel)
            $taken += @{ Zip = $zipRel; Size = $c.File.Length; Time = $c.File.LastWriteTime; Root = $c.Root; What = $c.What }
            Good ("{0,-42} {1,9:N0} KB  {2}" -f $c.File.Name, [Math]::Ceiling($c.File.Length / 1KB), $c.Root)
        } catch {
            $unreadable += ($c.Rel + "  (" + $_.Exception.Message + ")")
            Warn ("could not read " + $c.Rel + ": " + $_.Exception.Message)
        }
    }
    foreach ($n in $notFound) { Skip "not found: $n" }

    foreach ($cfgRel in $redacted) {
        $cfgStaged = Join-Path $stage $cfgRel
        if (Test-Path -LiteralPath $cfgStaged) {
            $r = Redact-Json ([IO.File]::ReadAllText($cfgStaged))
            [IO.File]::WriteAllText($cfgStaged, $r.Text, (New-Object Text.UTF8Encoding($false)))
        }
    }

    $crashLines = @()
    foreach ($d in $crashDirs) {
        foreach ($f in @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -Force)) {
            $rel = Join-Path "crashes\$($d.Name)" $f.FullName.Substring($d.FullName.Length + 1)
            try { Copy-Shared $f.FullName (Join-Path $stage $rel) }
            catch {
                $unreadable += ($rel + "  (" + $_.Exception.Message + ")")
                Warn ("could not read " + $rel + ": " + $_.Exception.Message)
            }
        }
        $rpt = Join-Path $d.FullName "report.txt"
        $ours = "unknown (no report.txt)"
        if (Test-Path -LiteralPath $rpt) {
            $ours = $(if (Select-String -LiteralPath $rpt -Pattern 'NightCityNet.dll' -SimpleMatch -Quiet) { "yes" } else { "no" })
        }
        $crashLines += ("  {0}   NightCityNet.dll loaded: {1}" -f $d.Name, $ours)
        Good ("crash {0}  (NightCityNet loaded: {1})" -f $d.Name, $ours)
    }
    if ($crashDirs.Count -eq 0) { Skip "no crash report from the last $MaxAgeDays day(s) in $ReportQueue" }

    if ($mo2 -and $mo2.Modlist) {
        Copy-Shared $mo2.Modlist (Join-Path $stage "mo2\modlist.txt")
        Good "modlist.txt  (MO2 load order)"
    }
    $installCheck = Join-Path $PSScriptRoot "install-check.txt"
    if (Test-Path -LiteralPath $installCheck) {
        Copy-Shared $installCheck (Join-Path $stage "install-check.txt")
        Good "install-check.txt  (the last NightCityNet-CheckInstall.bat answer)"
    }

    $gameVer = "unknown"
    $exe = $(if ($GameDir) { Join-Path $GameDir "bin\x64\Cyberpunk2077.exe" } else { "" })
    if ($exe -and (Test-Path -LiteralPath $exe)) {
        $v = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion
        if ($v) { $gameVer = $v }
    }
    $dllLine = "not found"
    # PARENT of the script, not the script's own dir: this file ships inside NightCityNet\, one level
    # under the root that holds red4ext\.
    $dll = @(@((Split-Path $PSScriptRoot -Parent), $GameDir) | Where-Object { $_ } |
             ForEach-Object { Join-Path $_ "red4ext\plugins\nightcitynet\NightCityNet.dll" } |
             Where-Object { Test-Path -LiteralPath $_ }) | Select-Object -First 1
    if ($dll) {
        $di = Get-Item -LiteralPath $dll
        # Off the file's own version resource, generated from VERSION. A DLL built before it had one says so.
        $dv = $di.VersionInfo.ProductVersion
        $dllLine = "{0}  {1:yyyy-MM-dd HH:mm}  sha256 {2}" -f $(if ($dv) { $dv } else { "no version resource" }), $di.LastWriteTime, (Get-FileHash -LiteralPath $dll -Algorithm SHA256).Hash.ToLower()
    }

    $man = New-Object System.Collections.ArrayList
    [void]$man.Add("NightCityNet crash report, " + (Get-Date -Format "yyyy-MM-dd HH:mm:ss zzz"))
    [void]$man.Add("")
    [void]$man.Add("made by       : NightCityNet-CrashReport.bat")
    [void]$man.Add("game          : " +$(if ($GameDir) { "$GameDir  (Cyberpunk2077.exe $gameVer)" } else { "not found" }))
    [void]$man.Add("mod organizer : " + $(if ($mo2) { $mo2.Dir + "  profile " + $mo2.Profile } else { "not used" }))
    [void]$man.Add("dll           : " + $dllLine)
    [void]$man.Add("conversations : " + $(if ($leftOut.Count -gt 0) { "left out (private)" } else { "included, or none found" }))
    [void]$man.Add("")
    [void]$man.Add("files (game\ mirrors the game folder)")
    foreach ($t in $taken) {
        [void]$man.Add(("  {0}`r`n      {1:N0} bytes, {2:yyyy-MM-dd HH:mm:ss}, from {3}: {4}" -f $t.Zip, $t.Size, $t.Time, $t.Root, $t.What))
    }
    [void]$man.Add("")
    [void]$man.Add("crashes (" + $crashDirs.Count + " of " + $crashTotal + " in the game's report folder)")
    foreach ($l in $crashLines) { [void]$man.Add($l) }
    [void]$man.Add("")
    [void]$man.Add("not found")
    foreach ($n in $notFound) { [void]$man.Add("  $n") }
    foreach ($u in $unreadable) { [void]$man.Add("  could not read: $u") }
    $manPath = Join-Path $stage "MANIFEST.txt"
    [IO.File]::WriteAllText($manPath, ($man -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding($false)))

    # Masks keep the byte length, so a dump's offsets still line up after a key is taken out of it.
    $masks = @()
    foreach ($s in @($secrets | Where-Object { $_.Length -ge $MinSecretLength })) {
        $u8  = $latin1.GetString([Text.Encoding]::UTF8.GetBytes($s))
        $u16 = $latin1.GetString([Text.Encoding]::Unicode.GetBytes($s))
        $masks += @{ Find = $u8;  Mask = ('*' * $u8.Length) }
        $masks += @{ Find = $u16; Mask = $latin1.GetString([Text.Encoding]::Unicode.GetBytes('*' * $s.Length)) }
    }
    $profileRe = $null
    if ($env:USERPROFILE) {
        $up = $env:USERPROFILE.TrimEnd('\')
        $forms = @($up, $up.Replace('\', '\\'), $up.Replace('\', '/')) |
                 ForEach-Object { [regex]::Escape($latin1.GetString([Text.Encoding]::UTF8.GetBytes($_))) }
        $profileRe = [regex]::new('(' + ($forms -join '|') + ')(?![A-Za-z0-9_.-])',
                                  [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    $secretFiles = 0; $profileFiles = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $stage -Recurse -File)) {
        $s = $latin1.GetString([IO.File]::ReadAllBytes($f.FullName))
        $hitS = $false; $hitP = $false
        foreach ($m in $masks) {
            if ($s.Contains($m.Find)) { $s = $s.Replace($m.Find, $m.Mask); $hitS = $true }
        }
        # Not the dump: a path there is a memory image, and resizing it would break every offset.
        if ($profileRe -and $f.Extension -ne '.dmp' -and $profileRe.IsMatch($s)) {
            $s = $profileRe.Replace($s, '%USERPROFILE%'); $hitP = $true
        }
        if ($hitS -or $hitP) { [IO.File]::WriteAllBytes($f.FullName, $latin1.GetBytes($s)) }
        if ($hitS) { $secretFiles++ }
        if ($hitP) { $profileFiles++ }
    }

    # The write-back is what this checks: a secret that survived must stop the zip, not ride in it.
    $leaks = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $stage -Recurse -File)) {
        $s = $latin1.GetString([IO.File]::ReadAllBytes($f.FullName))
        foreach ($m in $masks) { if ($s.Contains($m.Find)) { $leaks += $f.FullName.Substring($stage.Length + 1); break } }
    }
    foreach ($cfgRel in $redacted) {
        $cfgStaged = Join-Path $stage $cfgRel
        if ((Test-Path -LiteralPath $cfgStaged) -and (Redact-Json ([IO.File]::ReadAllText($cfgStaged))).Secrets.Count -gt 0) {
            $leaks += $cfgRel
        }
    }
    if ($leaks.Count -gt 0) {
        foreach ($l in $leaks) { Fail "a secret survived the scrub in $l" }
        Fail "refusing to write the zip"
        $exitCode = 1
    } else {
        [IO.File]::AppendAllText($manPath, ("`r`nscrubbed: {0} secret value(s) masked in {1} file(s); user folder path replaced in {2} file(s)`r`n" -f
                                            ($masks.Count / 2), $secretFiles, $profileFiles))

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        New-Item -ItemType Directory -Force $OutDir | Out-Null
        if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
        [IO.Compression.ZipFile]::CreateFromDirectory($stage, $zip, [IO.Compression.CompressionLevel]::Optimal, $false)

        Write-Host ""
        Write-Host ("  Written: {0}  ({1:N1} MB)" -f $zip, ((Get-Item -LiteralPath $zip).Length / 1MB)) -ForegroundColor Green
        Write-Host "  API keys and your Windows user folder were removed. Attach this zip to your bug report."
        Write-Host "  The crash dump inside is a snapshot of the game's memory: send it to the NightCityNet"
        Write-Host "  developers rather than posting it in public."
        if (-not $Unattended) { Start-Process explorer.exe "/select,`"$zip`"" }
    }
} finally {
    if (Test-Path -LiteralPath $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
}
exit $exitCode
