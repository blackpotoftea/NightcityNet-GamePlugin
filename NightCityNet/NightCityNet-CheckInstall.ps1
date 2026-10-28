<#
NightCityNet-CheckInstall.ps1 - is NightCityNet installed whole and where the game looks for it. Checks every file
the release zip shipped (install-manifest.json beside this script) by size and sha256, where the mod folder sits
(MO2 or the game folder), and what RED4ext said about our DLL. Double-click NightCityNet-CheckInstall.bat beside it.
docs/design/install-check.md §4.

  -Root        the install root to check (default: the folder above this script's own)
  -Out         where the answer is written (default: install-check.txt beside this script)
#>
[CmdletBinding()]
param(
    [string] $Root = "",
    [string] $Out  = ""
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "NcnInstall.ps1")   # Find-Up, Read-Mo2

$lines    = New-Object System.Collections.ArrayList
$problems = 0
function Say($t, $color)  { Write-Host $t -ForegroundColor $color; [void]$lines.Add($t) }
function Good($t)         { Say "  [ok]   $t" Green }
function Bad($t)          { Say "  [FAIL] $t" Red; $script:problems++ }
function Note($t)         { Say "         $t" Gray }

if (-not $Root) { $Root = Split-Path $PSScriptRoot -Parent }
$Root = [IO.Path]::GetFullPath($Root)
if (-not $Out) { $Out = Join-Path $PSScriptRoot "install-check.txt" }

Say "NightCityNet install check, $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" Cyan
Say "  mod folder: $Root" Gray

# ---- where it sits ------------------------------------------------------------------------------------------------
$gameDir = ""
$mo2 = $null
$mo2Dir = Find-Up $Root "ModOrganizer.ini"
if ($mo2Dir) {
    $mo2 = Read-Mo2 $mo2Dir
    $gameDir = $mo2.Game
    $mods = [IO.Path]::GetFullPath($mo2.Mods).TrimEnd('\')
    $parent = (Split-Path $Root -Parent).TrimEnd('\')
    $modName = Split-Path $Root -Leaf
    if ($parent -ieq $mods) {
        Good "Mod Organizer 2: mods\$modName"
    } elseif ((Split-Path $parent -Parent).TrimEnd('\') -ieq $mods) {
        $modName = Split-Path $parent -Leaf
        Bad "one folder too deep: the files are in mods\$modName\$(Split-Path $Root -Leaf)\, MO2 looks in mods\$modName\"
        Note "fix: reinstall the zip in MO2 and set its folder so red4ext, bin, r6 and archive are at the top"
    } else {
        Bad "this folder is not inside MO2's mods folder ($mods)"
    }
    if ($mo2.Modlist) {
        $entry = @(Get-Content -LiteralPath $mo2.Modlist | Where-Object { $_.Substring([Math]::Min(1, $_.Length)) -eq $modName })
        if ($entry.Count -eq 0)            { Bad "$modName is not in the MO2 profile '$($mo2.Profile)'" }
        elseif ($entry[0].StartsWith('+')) { Good "enabled in the MO2 profile '$($mo2.Profile)'" }
        else                               { Bad "$modName is DISABLED in the MO2 profile '$($mo2.Profile)' -- tick it in MO2's left pane" }
    }
} elseif (Test-Path -LiteralPath (Join-Path $Root "bin\x64\Cyberpunk2077.exe")) {
    $gameDir = $Root
    Good "installed into the game folder"
} elseif (Test-Path -LiteralPath (Join-Path (Split-Path $Root -Parent) "bin\x64\Cyberpunk2077.exe")) {
    $gameDir = Split-Path $Root -Parent
    Bad "one folder too deep: extracted into $Root, it must go straight into $gameDir"
    Note "fix: move red4ext, bin, r6, archive, licenses and NightCityNet from $Root up into $gameDir"
} else {
    Bad "neither MO2 nor the game was found above $Root -- extract the zip into your Cyberpunk 2077 folder"
}

# ---- the files ----------------------------------------------------------------------------------------------------
$manifestAt = Join-Path $PSScriptRoot "install-manifest.json"
$m = $null
if (-not (Test-Path -LiteralPath $manifestAt)) {
    Bad "no install-manifest.json beside this script: this is not a full release zip, or NightCityNet\ is incomplete"
} else {
    try { $m = Get-Content -LiteralPath $manifestAt -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Bad "install-manifest.json is unreadable ($($_.Exception.Message)) -- reinstall the whole zip" }
}
if ($m) {
    $costs = @{}
    if ($m.kinds) { foreach ($p in $m.kinds.PSObject.Properties) { $costs[$p.Name] = $p.Value } }
    Write-Host "  checking $(@($m.files).Count) files of NightCityNet $($m.version)..." -ForegroundColor Gray
    $bad = 0
    foreach ($f in $m.files) {
        $at = Join-Path $Root $f.path
        $why = ""
        if (-not (Test-Path -LiteralPath $at -PathType Leaf)) { $why = "missing" }
        elseif ($f.exact -ne $false) {
            try {
                $len = (Get-Item -LiteralPath $at).Length
                if ($len -ne $f.size) { $why = "is $len bytes, the zip has $($f.size)" }
                elseif ($f.sha256 -and (Get-FileHash -LiteralPath $at -Algorithm SHA256).Hash.ToLower() -ne $f.sha256) {
                    $why = "is damaged (its contents differ from the zip)"
                }
            } catch { $why = "would not read ($($_.Exception.Message))" }
        }
        if ($why) {
            $bad++
            Bad "$($f.path) $why"
            if ($costs[$f.kind]) { Note $costs[$f.kind] }
        }
    }
    if ($bad -eq 0) { Good "all $(@($m.files).Count) files present and whole (NightCityNet $($m.version))" }
    else { Note "fix: reinstall the whole NightCityNet $($m.version) zip" }

    # ---- files we never shipped, in our folders: an older version's, or dropped in by hand. REPORTED, NEVER REMOVED.
    # Our folders are the manifest's, cut at the nightcitynet component. A folder shared with other mods
    # (archive\pc\mod, r6\tweaks) is never looked at. Only what the game loads is named (.reds .lua .dll): data, logs,
    # databases and the speech engine's yaml are the player's or the runtime's. A folder the zip ships empty (a .keep
    # row) is a runtime folder -- the co-save sessions\*.lua -- and nothing in it is named.
    $shipped = @{}
    foreach ($f in $m.files) { $shipped[$f.path.ToLowerInvariant()] = $true }
    $owned = [ordered]@{}
    foreach ($f in $m.files) {
        $parts = $f.path -split '\\'
        $cut = [Array]::FindIndex([string[]]$parts, [Predicate[string]]{ param($p) $p -ieq 'nightcitynet' })
        if ($cut -ge 0) { $owned[(($parts[0..$cut]) -join '\').ToLowerInvariant()] = ($parts[0..$cut]) -join '\' }
    }
    $runtime = @($m.files | Where-Object { (Split-Path $_.path -Leaf) -eq '.keep' } | ForEach-Object { (Split-Path $_.path -Parent).ToLowerInvariant() + '\' })
    $loaded = @('.reds', '.lua', '.dll')
    $stale = @()
    $unreadable = 0
    foreach ($o in $owned.Values) {
        $at = Join-Path $Root $o
        if (-not (Test-Path -LiteralPath $at -PathType Container)) { continue }
        try { $found = @(Get-ChildItem -LiteralPath $at -Recurse -File -Force -ErrorAction Stop | Where-Object { $loaded -contains $_.Extension.ToLowerInvariant() }) }
        catch {
            $unreadable++
            Bad "$o could not be listed ($($_.Exception.Message)) -- a file this version never shipped may hide there"
            continue
        }
        foreach ($f in $found) {
            $rel = $f.FullName.Substring($Root.Length).TrimStart('\')
            $low = $rel.ToLowerInvariant()
            if ($shipped[$low]) { continue }
            $inRuntime = $false
            foreach ($d in $runtime) { if ($low.StartsWith($d)) { $inRuntime = $true; break } }
            if (-not $inRuntime) { $stale += $rel }
        }
    }
    $staleCosts = if ($m.stale -and $m.stale.costs) { " -- $($m.stale.costs)" } else { "" }
    foreach ($rel in $stale) { Bad "$rel is not from NightCityNet $($m.version)$staleCosts" }
    if ($stale.Count -gt 0) {
        if ($m.stale -and $m.stale.fix) { Note "fix: $($m.stale.fix)" }
    } elseif ($unreadable -eq 0) {
        Good "nothing in our folders that this version did not ship"
    }
    # Under MO2 the game sees every enabled mod's copy of our folders merged into one, so an older NightCityNet mod
    # left enabled beside this one is what the DLL reports as not ours. Named once per mod; nothing is touched.
    if ($mo2 -and $mo2.Modlist) {
        foreach ($line in @(Get-Content -LiteralPath $mo2.Modlist)) {
            if (-not $line.StartsWith('+')) { continue }
            $other = $line.Substring(1)
            if ($other -ieq $modName) { continue }
            $n = 0
            foreach ($o in $owned.Values) {
                $at = Join-Path (Join-Path $mods $other) $o
                if (Test-Path -LiteralPath $at -PathType Container) {
                    try { $n += @(Get-ChildItem -LiteralPath $at -Recurse -File -Force -ErrorAction Stop | Where-Object { $loaded -contains $_.Extension.ToLowerInvariant() }).Count }
                    catch { $n += 1 }
                }
            }
            if ($n -gt 0) {
                Bad "the MO2 mod '$other' also carries our folders ($n of our files): an older NightCityNet left enabled beside this one, and the game loads both"
                Note "fix: disable or remove the mod '$other' in MO2's left pane yourself"
            }
        }
    }
}

# ---- what RED4ext said ----------------------------------------------------------------------------------------------
$logDirs = @()
if ($mo2)     { $logDirs += (Join-Path $mo2.Overwrite "red4ext\logs"), (Join-Path $mo2.Overwrite "Root\red4ext\logs") }
if ($gameDir) { $logDirs += (Join-Path $gameDir "red4ext\logs") }
$log = @($logDirs | Where-Object { Test-Path -LiteralPath $_ } |
         ForEach-Object { Get-ChildItem -LiteralPath $_ -Filter "red4ext*.log" -File } |
         Sort-Object LastWriteTime -Descending) | Select-Object -First 1
if (-not $log) {
    Note "no RED4ext log found -- start the game once, or RED4ext itself is not installed"
} else {
    $ours = @(Select-String -LiteralPath $log.FullName -Pattern 'nightcitynet' -SimpleMatch | ForEach-Object { $_.Line.Trim() })
    $stamp = $log.LastWriteTime.ToString('yyyy-MM-dd HH:mm')
    if ($ours.Count -eq 0) {
        Bad "RED4ext's last log ($($log.Name), $stamp) never mentions NightCityNet: it did not find our plugin"
    } elseif (@($ours | Where-Object { $_ -match 'has been loaded' }).Count -gt 0) {
        Good "RED4ext loaded NightCityNet ($($log.Name), $stamp)"
    } else {
        Bad "RED4ext did not load NightCityNet ($($log.Name), $stamp):"
        $said  = @($ours | Where-Object { $_ -match '\[(warning|error|critical)\s*\]' })
        $valid = @($said | Where-Object { $_ -match 'Script validation error' })
        foreach ($l in @($said | Where-Object { $_ -notmatch 'Script validation error' })) { Note $l }
        if ($ours -match '\b126\b') { Note "error 126: a DLL beside NightCityNet.dll is missing -- the files above name it" }
        if ($valid.Count) {
            Note "$($valid.Count) script errors follow from it: our scripts need NightCityNet.dll, so the game stops at RED4ext's error window"
        }
    }
}

# ---- the player's settings -------------------------------------------------------------------------------------------
# config.user.json holds only what the player changed (docs/design/config-user-file.md); the shipped defaults hold
# every key. A key in the user file the defaults lack is not read by this version: named here, never removed.
$defaultsAt = Join-Path $Root "bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet\data\config.defaults.json"
$userRel = "r6\config\nightcitynet\config.user.json"
$userDirs = @()
if ($mo2)     { $userDirs += (Join-Path $mo2.Overwrite $userRel) }
if ($gameDir) { $userDirs += (Join-Path $gameDir $userRel) }
$userFile = @($userDirs | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | ForEach-Object { Get-Item -LiteralPath $_ } |
             Sort-Object LastWriteTime -Descending) | Select-Object -First 1
$legacy = Join-Path $Root "bin\x64\plugins\cyber_engine_tweaks\mods\nightcitynet\data\config.json"
if (-not $userFile) {
    Note "no config.user.json yet -- the game writes it on the first start, and the panel's keys screen fills it"
    if (Test-Path -LiteralPath $legacy -PathType Leaf) { Note "data\config.json from a version before 0.2.1 is here: the next start lifts your settings out of it" }
} else {
    $secretRule = '(?i)^(.*_)?(api_?key|secret|token|password|workspace)$'
    $rulesAt = Join-Path $PSScriptRoot "report-rules.json"
    try { $secretRule = (Get-Content -LiteralPath $rulesAt -Raw -Encoding UTF8 | ConvertFrom-Json).secretKey } catch { }
    $user = $null
    try { $user = Get-Content -LiteralPath $userFile.FullName -Raw -Encoding UTF8 | ConvertFrom-Json }
    catch { Bad "$($userFile.FullName) is unreadable ($($_.Exception.Message)) -- the game runs on the defaults until it is fixed or deleted" }
    if ($user) {
        $defaults = $null
        if (Test-Path -LiteralPath $defaultsAt -PathType Leaf) {
            try { $defaults = Get-Content -LiteralPath $defaultsAt -Raw -Encoding UTF8 | ConvertFrom-Json }
            catch { Note "config.defaults.json is unreadable ($($_.Exception.Message)), so your settings cannot be checked against it" }
        }
        # The DLL's merge rule: an object recurses, a *request_overrides bag is one value, `_`-keys are help.
        $script:userLeaves = 0
        $script:orphans = @()
        function Walk-User($u, $d, $path) {
            foreach ($p in $u.PSObject.Properties) {
                if ($p.Name -like '_*') { continue }
                $here = if ($path) { "$path.$($p.Name)" } else { $p.Name }
                $dv = if ($d -is [PSCustomObject] -and $d.PSObject.Properties[$p.Name]) { $d.($p.Name) } else { $null }
                $has = $d -is [PSCustomObject] -and $null -ne $d.PSObject.Properties[$p.Name]
                # An object recurses even where the defaults have none: its leaves are the orphans, named one by
                # one so a secret inside is still masked.
                if ($p.Value -is [PSCustomObject] -and $p.Name -notmatch 'request_overrides$') {
                    Walk-User $p.Value $(if ($dv -is [PSCustomObject]) { $dv } else { $null }) $here
                } elseif ($has -or ($here -eq 'data_dir')) {
                    $script:userLeaves++
                } else {
                    $shown = if ($p.Name -match $secretRule) { '<set>' } else { ($p.Value | ConvertTo-Json -Depth 20 -Compress) }
                    $script:orphans += "$here = $shown"
                }
            }
        }
        if ($defaults) { Walk-User $user $defaults "" }
        $ver = if ($user.PSObject.Properties['_version']) { $user._version } else { '?' }
        Good "config.user.json: $($script:userLeaves) of your settings (version $ver) at $($userFile.FullName)"
        foreach ($o in $script:orphans) { Note "in your file, not read by this version: $o" }
    }
}

# ---- the answer ---------------------------------------------------------------------------------------------------
Say "" Gray
if ($problems -eq 0) { Say "Install OK" Green } else { Say "$problems problem(s) -- see above" Red }
try {
    [IO.File]::WriteAllText($Out, ($lines -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding($false)))
    Write-Host "  written to $Out" -ForegroundColor Gray
} catch {
    Write-Host "  could not write $Out : $($_.Exception.Message)" -ForegroundColor Yellow
}
exit $(if ($problems -eq 0) { 0 } else { 1 })
