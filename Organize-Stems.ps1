<#
.SYNOPSIS
    Brings song folders split by MVSep to one naming scheme:
    <stem>_v<N>.<ext>, drum and vocal parts in subfolders. Safe to re-run.

.DESCRIPTION
    Every stem ends up as, for example,
        bass_v4.mp3
        drums/drums-kick_v4.mp3
        vocals/vocals-lead-v1_v4.mp3
    where N says which MVSep layout the song was split with:

        v1  simple    bass, drums, other, vocals, instrum
        v2  6 stems   + guitar, piano
        v3  advanced  + drum parts (kick, snare, toms, cymbals, hh),
                        lead and back vocals
        v4  All-In    + crash, ride, strings, wind, two lead vocal takes,
                        back-instrum, other-no-vocals-bass-drums

    The version is detected from the stems that don't carry one yet. Files
    that already end in _v<N> keep it, so a newer split of the same song can
    sit next to an older one. When MVSep brings a new layout, add a rule to
    $versionRules or pass -Version.

    Recognized inputs:
        20260730082437-c01cdb2216-song_..._drums-kick_[mvsep.com].mp3   MVSep download
        numb_drums-kick.mp3                                            song-slug prefix
        drums-kick.mp3, drums/drums-kick.mp3                            organized, no version
        vocalslead.mp3, vocalsback.mp3                                  old hand-made names
    Anything else (your original track, notes, REAPER files) is left alone.

    Every file actually moved is written to the pipeline as {From, To}, so a
    run can be logged and undone:  ... | Export-Csv rename-log.csv

.EXAMPLE
    .\Organize-Stems.ps1 "D:\Songs\Artist - Song"

.EXAMPLE
    # Preview only, nothing is renamed or moved:
    .\Organize-Stems.ps1 "D:\Songs" -Recurse -WhatIf

.EXAMPLE
    # Whole library, with a log of every move:
    .\Organize-Stems.ps1 "D:\Songs" -Recurse | Export-Csv "D:\Songs\rename-log.csv" -NoTypeInformation -Encoding UTF8
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    # Song folder(s). Defaults to the current directory.
    [Parameter(Position = 0)]
    [string[]]$Path = @('.'),

    # Stem prefix(es) whose parts go into a subfolder of the same name.
    [Parameter(Position = 1)]
    [string[]]$Stem = @('drums', 'vocals'),

    # Also process sub-folders (each folder is one song).
    [switch]$Recurse,

    # Force the layout version instead of detecting it.
    [ValidateRange(1, 99)]
    [int]$Version
)

# REAPER builds "drums-kick.mp3.reapeaks" peak files: audio only, so those stay put.
$audioExt = @('.mp3', '.wav', '.flac', '.ogg', '.m4a', '.opus', '.aac', '.aif', '.aiff')

# Stem names MVSep has used. Needed only for names without the MVSep download
# marks, so that your own files are never taken for stems.
$known = @(
    'bass', 'drums', 'vocals', 'other', 'instrum', 'guitar', 'piano', 'strings', 'wind',
    'back-instrum', 'other-no-vocals-bass-drums',
    'drums-kick', 'drums-snare', 'drums-toms', 'drums-hh', 'drums-ride', 'drums-crash', 'drums-cymbals',
    'vocals-lead', 'vocals-lead-v1', 'vocals-lead-v2', 'vocals-back'
)
$alias = @{ 'vocalslead' = 'vocals-lead'; 'vocalsback' = 'vocals-back' }

# Newest layout first: the first rule with any of its stems present wins;
# no match means v1.
$versionRules = @(
    @{ V = 4; Any = 'drums-crash', 'drums-ride', 'strings', 'wind', 'back-instrum',
                    'other-no-vocals-bass-drums', 'vocals-lead-v1', 'vocals-lead-v2' }
    @{ V = 3; Any = 'drums-kick', 'drums-snare', 'drums-toms', 'drums-hh', 'drums-cymbals',
                    'vocals-lead', 'vocals-back' }
    @{ V = 2; Any = 'guitar', 'piano' }
)

# -> @{ Key = 'drums-kick'; Ver = 4 } (Ver 0 = no version yet), or $null if not a stem.
function Get-StemName([string]$Base) {
    $core = $Base -replace '\s*_?\[mvsep\.com\]\s*$', ''
    $s = $core -replace '^\d{8,}-[0-9a-fA-F]{6,}-', ''
    if ($core -ne $Base -or $s -ne $core) {
        # MVSep download: the stem is the last "_" block (song_all_in_ensemble_mt_11_drums-kick).
        return @{ Key = ($s -split '_')[-1].ToLowerInvariant(); Ver = 0 }
    }
    $ver = 0
    if ($s -match '^(.+)_v(\d+)$') { $s = $Matches[1]; $ver = [int]$Matches[2] }
    if ($s -match '^(?:[^_]+_)?([^_]+)$') {           # optional single "slug_" prefix
        $k = $Matches[1].ToLowerInvariant()
        if ($alias.ContainsKey($k)) { $k = $alias[$k] }
        if ($known -contains $k) { return @{ Key = $k; Ver = $ver } }
    }
    return $null
}

function Get-LayoutVersion([string[]]$Keys) {
    foreach ($r in $versionRules) {
        foreach ($k in $Keys) { if ($r.Any -contains $k) { return $r.V } }
    }
    return 1
}

# ---------------------------------------------------------------- plan ----

$songs = foreach ($root in $Path) {
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        Write-Warning "Not found: $root"
        continue
    }
    Get-Item -LiteralPath $root
    if ($Recurse) {
        Get-ChildItem -LiteralPath $root -Directory -Recurse | Where-Object { $Stem -notcontains $_.Name }
    }
}

$moves = New-Object System.Collections.Generic.List[object]
$leftAlone = 0

foreach ($song in $songs) {
    $dirs = @($song.FullName) + @($Stem | ForEach-Object { Join-Path $song.FullName $_ } |
                                  Where-Object { Test-Path -LiteralPath $_ -PathType Container })
    $files = @($dirs | ForEach-Object { Get-ChildItem -LiteralPath $_ -File } |
               Where-Object { $audioExt -contains $_.Extension.ToLowerInvariant() })

    $stems = @(foreach ($f in $files) {
        $n = Get-StemName $f.BaseName
        if ($n) { [pscustomobject]@{ File = $f; Key = $n.Key; Ver = $n.Ver } }
        else { $leftAlone++; Write-Verbose "Left alone: $($f.FullName)" }
    })
    if ($stems.Count -eq 0) { continue }

    $new = @($stems | Where-Object { $_.Ver -eq 0 })
    $v = if ($Version) { $Version } elseif ($new.Count) { Get-LayoutVersion $new.Key } else { 0 }

    $taken = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $files) { [void]$taken.Add($f.FullName) }

    $n = 0
    foreach ($s in $stems) {
        $sub = $Stem | Where-Object { $s.Key -like "$_-*" } | Select-Object -First 1
        $dir = if ($sub) { Join-Path $song.FullName $sub } else { $song.FullName }
        $ver = if ($s.Ver) { $s.Ver } else { $v }
        $to = Join-Path $dir ("{0}_v{1}{2}" -f $s.Key, $ver, $s.File.Extension)

        if ($to -eq $s.File.FullName) { continue }               # already in place
        if ($taken.Contains($to)) {
            Write-Warning "Already exists, skipping: $($s.File.FullName) -> $to"
            continue
        }
        [void]$taken.Remove($s.File.FullName)
        [void]$taken.Add($to)
        $moves.Add([pscustomobject]@{ From = $s.File.FullName; To = $to })
        $n++
    }
    if ($n) { Write-Host ("  v{0}  {1,3} file(s)  {2}" -f $v, $n, $song.Name) -ForegroundColor Green }
}

# ---------------------------------------------------------------- move ----

$done = 0
foreach ($m in $moves) {
    if ($PSCmdlet.ShouldProcess($m.From, "Move to '$($m.To)'")) {
        # .NET calls: literal paths (song names may hold [ ]) and never overwrite.
        [void][IO.Directory]::CreateDirectory((Split-Path -Parent $m.To))
        [IO.File]::Move($m.From, $m.To)
        $done++
        $m
    }
}

$msg = if ($WhatIfPreference) { "{0} file(s) would be moved" -f $moves.Count } else { "Moved {0} file(s)" -f $done }
Write-Host ("{0}; {1} audio file(s) left alone (not stems; -Verbose lists them)." -f $msg, $leftAlone) -ForegroundColor Cyan
