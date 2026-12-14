# Self-check for Organize-Stems.ps1: builds throwaway song folders with every
# input style, runs the script twice and compares the result.
#   powershell -ExecutionPolicy Bypass -File tests\Organize-Stems.Tests.ps1
$ErrorActionPreference = 'Stop'
$script = Join-Path $PSScriptRoot '..\Organize-Stems.ps1'
$lib = Join-Path ([IO.Path]::GetTempPath()) ("organize-test-" + [guid]::NewGuid())

$fixture = @{
    'raw v4' = @('20260730082437-c01cdb2216-song_all_in_ensemble_mt_11_drums-kick_[mvsep.com].mp3',
                 '20260730082437-c01cdb2216-song_all_in_ensemble_strings_[mvsep.com].mp3',
                 'Artist - Song.mp3')
    'slug v4' = @('numb_bass.mp3', 'numb_vocals-lead-v1.mp3', 'numb_wind.mp3', 'Numb.mp3', '_Odd_ name.mp3')
    'old v3'  = @('bass.mp3', 'drums\drums-kick.mp3', 'vocalsback.mp3', 'vocalslead.mp3', 'drums-kick.mp3.reapeaks')
    'v2'      = @('bass.mp3', 'guitar.mp3', 'other.mp3', 'Adele - Rolling in the Deep.mp3')
    'v1'      = @('bass.mp3', 'drums.mp3', 'other.mp3', 'vocals.mp3', 'instrum.mp3')
    'mixed'   = @('bass_v2.mp3', 'drums-kick_v4.mp3', 'guitar-model_mt_7_guitar.mp3')
}
$expected = @{
    'raw v4'  = @('Artist - Song.mp3', 'drums\drums-kick_v4.mp3', 'strings_v4.mp3')
    'slug v4' = @('Numb.mp3', '_Odd_ name.mp3', 'bass_v4.mp3', 'vocals\vocals-lead-v1_v4.mp3', 'wind_v4.mp3')
    'old v3'  = @('bass_v3.mp3', 'drums-kick.mp3.reapeaks', 'drums\drums-kick_v3.mp3',
                  'vocals\vocals-back_v3.mp3', 'vocals\vocals-lead_v3.mp3')
    'v2'      = @('Adele - Rolling in the Deep.mp3', 'bass_v2.mp3', 'guitar_v2.mp3', 'other_v2.mp3')
    'v1'      = @('bass_v1.mp3', 'drums_v1.mp3', 'instrum_v1.mp3', 'other_v1.mp3', 'vocals_v1.mp3')
    'mixed'   = @('bass_v2.mp3', 'drums\drums-kick_v4.mp3', 'guitar-model_mt_7_guitar.mp3')
}

try {
    foreach ($song in $fixture.Keys) {
        foreach ($f in $fixture[$song]) {
            $p = Join-Path (Join-Path $lib $song) $f
            [void][IO.Directory]::CreateDirectory((Split-Path -Parent $p))
            [IO.File]::WriteAllText($p, (Split-Path -Leaf $p))   # content = original name
        }
    }

    $log = @(& $script $lib -Recurse 6> $null)
    $again = @(& $script $lib -Recurse 6> $null)
    if ($again.Count) { throw "Second run moved files again: $($again.To -join ', ')" }

    $fail = 0
    foreach ($song in $expected.Keys) {
        $root = (Resolve-Path -LiteralPath (Join-Path $lib $song)).Path
        $got = @(Get-ChildItem -LiteralPath $root -File -Recurse |
                 ForEach-Object { $_.FullName.Substring($root.Length + 1) } | Sort-Object)
        $want = @($expected[$song] | Sort-Object)
        if (($got -join '|') -ne ($want -join '|')) {
            Write-Host "FAIL $song`n  got:  $($got -join ', ')`n  want: $($want -join ', ')" -ForegroundColor Red
            $fail++
        }
    }
    # The log must point every new name back at the file it came from.
    foreach ($m in $log) {
        if ([IO.File]::ReadAllText($m.To) -ne (Split-Path -Leaf $m.From)) { throw "Log mismatch: $($m.From)" }
    }
    if ($fail) { throw "$fail song folder(s) wrong" }
    Write-Host "OK: $($log.Count) files organized, second run idempotent." -ForegroundColor Green
}
finally {
    Remove-Item -LiteralPath $lib -Recurse -Force -ErrorAction SilentlyContinue
}
