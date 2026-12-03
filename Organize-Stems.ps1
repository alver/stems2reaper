<#
.SYNOPSIS
    Organizes song project folders: renames MVSep exports, then sorts
    separated stems into subfolders. Safe to re-run at any stage.

.DESCRIPTION
    Two passes over every processed folder. Each pass checks what actually
    needs doing and skips the rest, so folders that are already fully or
    partially organized are fine.

    Pass 1 - rename. MVSep export names are shortened to just the stem name:
        20260730082437-c01cdb2216-song_all_in_ensemble_mt_11_drums-kick_[mvsep.com].mp3
    becomes
        drums-kick.mp3
    Only files that look like an MVSep export are touched: they must either
    end with "_[mvsep.com]" or start with a "<timestamp>-<hash>-" prefix.
    Your own source track (e.g. "Blink-182 - Whats My Age Again.mp3") is left
    alone. If two exports would land on the same short name, the second one
    keeps its model block, e.g. "guitar-model_mt_7_guitar.mp3".

    Pass 2 - move. Files named "<stem>-*" (drums-kick.mp3, vocals-back.mp3,
    ...) are moved into a subfolder named after the stem ("drums", "vocals").
    The subfolder is created if needed. The full stem mix is left alone
    ("drums.mp3" has no "drums-" prefix), and so are files that merely
    mention the stem elsewhere in the name ("other-no-vocals-bass-drums.mp3").
    Files already inside a matching stem folder are skipped.

    With -WhatIf the move preview already uses the post-rename names, so it
    shows exactly what a real run would do.

    Only audio files are looked at. Everything else in the folders (REAPER
    peak files, projects, notes) is left where it is.

.EXAMPLE
    .\Organize-Stems.ps1 "D:\Songs\Artist - Song"

.EXAMPLE
    # Preview only, nothing is renamed or moved:
    .\Organize-Stems.ps1 "D:\Songs" -Recurse -WhatIf

.EXAMPLE
    # Every song folder at once:
    .\Organize-Stems.ps1 "D:\Songs" -Recurse
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    # Folder(s) to process. Defaults to the current directory.
    [Parameter(Position = 0)]
    [string[]]$Path = @('.'),

    # Stem prefix(es) to sort into subfolders of the same name.
    [Parameter(Position = 1)]
    [string[]]$Stem = @('drums', 'vocals'),

    # Also process sub-folders.
    [switch]$Recurse
)

# ---------------------------------------------------------------- scan ----

# One record per file; FinalName is updated by the rename pass so the move
# pass always works with post-rename names, even under -WhatIf.
$records = New-Object System.Collections.Generic.List[object]

# Audio only: REAPER builds "drums-kick.mp3.reapeaks" peak files, which must
# be neither renamed nor moved into a stem folder.
$audioExt = @('.mp3', '.wav', '.flac', '.ogg', '.m4a', '.opus', '.aac', '.aif', '.aiff')

foreach ($root in $Path) {
    if (-not (Test-Path -LiteralPath $root)) {
        Write-Warning "Not found: $root"
        continue
    }
    foreach ($f in (Get-ChildItem -LiteralPath $root -File -Recurse:$Recurse |
                    Where-Object { $audioExt -contains $_.Extension.ToLowerInvariant() })) {
        $records.Add([pscustomobject]@{
            Dir       = $f.DirectoryName
            Name      = $f.Name
            FinalName = $f.Name
        })
    }
}

if ($records.Count -eq 0) {
    Write-Host "No audio files found." -ForegroundColor Yellow
    return
}

# ------------------------------------------- pass 1: rename MVSep exports ----

$markerRx = '\s*_?\[mvsep\.com\]\s*$'
$prefixRx = '^\d{8,}-[0-9a-fA-F]{6,}-'

# Segments that are only noise on their own, so a disambiguated name never
# starts with them ("7_guitar" is useless, "guitar-model_mt_7_guitar" is not).
$noiseRx = '^(?:\d+|mt|v)$'

function Get-NameCandidates {
    param([string[]]$Segments)

    $out = New-Object System.Collections.Generic.List[string]
    $n = $Segments.Count

    for ($take = 1; $take -le $n; $take++) {
        $slice = $Segments[($n - $take)..($n - 1)]
        # Skip candidates that would begin with a noise segment.
        if ($take -gt 1 -and $slice[0] -match $noiseRx) { continue }
        $out.Add(($slice -join '_'))
    }
    return $out
}

$renamePlan = New-Object System.Collections.Generic.List[object]

foreach ($group in ($records | Group-Object Dir)) {

    # Names already in use in this folder (case-insensitive).
    $taken = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $group.Group) { [void]$taken.Add($r.Name) }

    foreach ($rec in ($group.Group | Sort-Object Name)) {

        $base = [IO.Path]::GetFileNameWithoutExtension($rec.Name)
        $ext  = [IO.Path]::GetExtension($rec.Name)

        $core = $base -replace $markerRx, ''
        $hadMarker = ($core -ne $base)

        $stripped = $core -replace $prefixRx, ''
        $hadPrefix = ($stripped -ne $core)

        if (-not ($hadMarker -or $hadPrefix)) { continue }   # not an MVSep export

        $segments = @($stripped -split '_' | Where-Object { $_ -ne '' })
        if ($segments.Count -eq 0) { continue }

        # Pick the shortest candidate that is not already taken.
        $newName = $null
        foreach ($cand in (Get-NameCandidates -Segments $segments)) {
            $try = "$cand$ext"
            if ($try -eq $rec.Name) { $newName = $try; break }   # already correct
            if (-not $taken.Contains($try)) { $newName = $try; break }
        }

        # Everything collided: fall back to the full name plus a counter.
        if (-not $newName) {
            $full = ($segments -join '_')
            $i = 2
            do { $newName = "$full-$i$ext"; $i++ } while ($taken.Contains($newName))
        }

        if ($newName -eq $rec.Name) { continue }

        [void]$taken.Remove($rec.Name)
        [void]$taken.Add($newName)

        $rec.FinalName = $newName
        $renamePlan.Add($rec)
    }
}

if ($renamePlan.Count -eq 0) {
    Write-Host "Rename: nothing to do." -ForegroundColor Yellow
} else {
    foreach ($item in $renamePlan) {
        $full = Join-Path $item.Dir $item.Name
        if ($PSCmdlet.ShouldProcess($full, "Rename to '$($item.FinalName)'")) {
            Rename-Item -LiteralPath $full -NewName $item.FinalName -ErrorAction Stop
            Write-Host ("  {0}" -f $item.FinalName) -ForegroundColor Green
        }
    }
    Write-Host ("Rename: {0} file(s)." -f $renamePlan.Count) -ForegroundColor Cyan
}

# ------------------------------------------- pass 2: move stems ----

$movePlan = New-Object System.Collections.Generic.List[object]

# NB: don't call the loop variable "$stem" - PowerShell variable names are
# case-insensitive, so it would clobber the $Stem parameter.
foreach ($stemName in $Stem) {
    foreach ($rec in ($records | Where-Object { $_.FinalName -like "$stemName-*" })) {

        # Already sorted into its stem folder.
        if ((Split-Path -Leaf $rec.Dir) -ieq $stemName) { continue }

        $dest = Join-Path $rec.Dir $stemName

        if (Test-Path -LiteralPath (Join-Path $dest $rec.FinalName)) {
            Write-Warning "Already exists, skipping: $(Join-Path $dest $rec.FinalName)"
            continue
        }

        $movePlan.Add([pscustomobject]@{
            Full = (Join-Path $rec.Dir $rec.FinalName)
            Dest = $dest
            Name = $rec.FinalName
            Stem = $stemName
        })
    }
}

if ($movePlan.Count -eq 0) {
    Write-Host "Move: nothing to do." -ForegroundColor Yellow
    return
}

foreach ($item in $movePlan) {
    if ($PSCmdlet.ShouldProcess($item.Full, "Move to '$($item.Dest)'")) {
        if (-not (Test-Path -LiteralPath $item.Dest)) {
            New-Item -ItemType Directory -Path $item.Dest | Out-Null
        }
        Move-Item -LiteralPath $item.Full -Destination $item.Dest -ErrorAction Stop
        Write-Host ("  {0}  ->  {1}\" -f $item.Name, $item.Stem) -ForegroundColor Green
    }
}

Write-Host ("Move: {0} file(s)." -f $movePlan.Count) -ForegroundColor Cyan
