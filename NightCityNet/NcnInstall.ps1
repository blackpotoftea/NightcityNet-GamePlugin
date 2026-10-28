<#
NcnInstall.ps1 - finding the install, shared by NightCityNet-CrashReport.ps1 and NightCityNet-CheckInstall.ps1.
Dot-sourced; defines functions only.
#>

# The nearest folder at or above $start that holds $leaf; $null when none does.
function Find-Up($start, $leaf) {
    $d = $start
    while ($d) {
        if (Test-Path -LiteralPath (Join-Path $d $leaf)) { return $d }
        $up = Split-Path $d -Parent
        if ($up -eq $d) { break }
        $d = $up
    }
    return $null
}

function Read-Mo2($dir) {
    $ini = @{}
    foreach ($line in [IO.File]::ReadAllLines((Join-Path $dir "ModOrganizer.ini"))) {
        if ($line -notmatch '^\s*([A-Za-z_]+)\s*=\s*(.*)$') { continue }
        $key = $matches[1]; $val = $matches[2]
        if ($ini.ContainsKey($key)) { continue }
        if ($val -match '^@ByteArray\((.*)\)$') { $val = $matches[1] }
        $ini[$key] = $val.Replace('\\', '\')
    }
    $base = $dir
    if ($ini['base_directory']) { $base = $ini['base_directory'] }
    $at = {
        param($key, $default)
        if ($ini[$key]) { return $ini[$key].Replace('%BASE_DIR%', $base) }
        return (Join-Path $base $default)
    }
    $prof    = $ini['selected_profile']
    $modlist = $null
    if ($prof) {
        $modlist = Join-Path (& $at 'profiles_directory' 'profiles') "$prof\modlist.txt"
        if (-not (Test-Path -LiteralPath $modlist)) { $modlist = $null }
    }
    return @{
        Dir = $dir; Game = $ini['gamePath']; Profile = $prof; Modlist = $modlist
        Overwrite = (& $at 'overwrite_directory' 'overwrite')
        Mods = (& $at 'mod_directory' 'mods')
    }
}
