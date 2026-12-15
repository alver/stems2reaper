# Reference

- [Organizing MVSep downloads (`Organize-Stems.ps1`)](#organizing-mvsep-downloads-organize-stemsps1)
- [Files in the song folder](#files-in-the-song-folder)
- [Options (`analyze.py`)](#options-analyzepy)
- [How it works](#how-it-works)
- [Track layout](#track-layout)
- [Click track](#click-track)
- [Troubleshooting](#troubleshooting)
- [Known limitations](#known-limitations)

---

## Organizing MVSep downloads (`Organize-Stems.ps1`)

```
powershell -ExecutionPolicy Bypass -File Organize-Stems.ps1 [-Path] <folder>... [-Stem drums,vocals] [-Recurse] [-Version N] [-WhatIf]
```

Every stem becomes `<stem>_v<N>.<ext>`, with parts named `<stem>-…` in a subfolder named after the stem: `drums-kick_v4.mp3` in `drums/`, `vocals-back_v4.mp3` in `vocals/`. The full mixes `drums_v4.mp3` and `vocals_v4.mp3` stay in the song folder, and so does `other-no-vocals-bass-drums_v4.mp3`. Files already in place are skipped, so the script can be re-run at any stage.

- **Recognized names.** MVSep downloads (ending in `_[mvsep.com]` or starting with a `<timestamp>-<hash>-` prefix: the stem is the last `_` block), and known stem names, optionally behind one `slug_` prefix (`numb_drums-kick.mp3`). Anything else is left alone.
- **Version.** Detected from the stems without a version yet (see the table in the [guide](GUIDE.md#3-tidy-up-the-file-names)). Stems that already have one keep it.
- **Collisions.** A file whose new name is taken is skipped with a warning.

| Option | Default | Meaning |
|---|---|---|
| `-Path` | current folder | Song folder(s) to process. |
| `-Stem` | `drums, vocals` | Stem prefixes to sort into subfolders. |
| `-Recurse` | off | Also process subfolders, e.g. pass the folder that holds all your songs. |
| `-Version` | detected | Force the layout version, e.g. for a new MVSep layout the script doesn't know yet. |
| `-WhatIf` | off | Show what would be renamed and moved, change nothing. |

Every move is written to the pipeline as `From`, `To`: `… | Export-Csv rename-log.csv -NoTypeInformation`. Only audio files are considered; REAPER peak files, projects and anything else are left alone. The analyzer and the REAPER script read only `.wav`, `.flac` and `.mp3`, so convert stems in other formats first. Full help: `Get-Help .\Organize-Stems.ps1 -Full`. Self-check: `tests\Organize-Stems.Tests.ps1`.

---

## Files in the song folder

| Path | What it is |
|---|---|
| `analysis.beats` | Beat-tracker cache: `time<TAB>beat number` per line, where 1 marks a downbeat. Compatible with Sonic Visualiser. Reused on later runs unless you pass `--retrack`. |
| `analysis.lua` | Tempo, meter, warp map and flags for `[alver.cc] Build project.lua`. Generated; don't edit it by hand. |
| `analysis.json` | The same data as JSON, for other tools. |

The stems themselves are only read, never modified or copied. REAPER plays the original files.

---

## Options (`analyze.py`)

| Option | Default | Meaning |
|---|---|---|
| `--bpm N` | auto | Force the project tempo. Double or half the detected tempo is handled correctly (for example, 216 when the tracker found about 108). |
| `--grid beat\|bar` | `beat` | `beat` puts a stretch marker on every beat (tight, click-like). `bar` uses downbeats only: the grid stays even and the groove inside each bar stays human. |
| `--anchor-bar N` | `2` | Bar for the first downbeat. If the intro before it is longer than the bars available, it moves later automatically and the summary says so. |
| `--meter N` | from tracker | Beats per bar, if the tracker gets the meter wrong. |
| `--max-stretch X` | `0.08` (beat) / `0.05` (bar) | How far a segment's stretch may deviate from the song average before it is treated as a glitch or flagged. |
| `--max-spread X` | `0.04` | Allowed spread of local tempo (5th–95th percentile) before the script asks about the BPM. |
| `--retrack` | off | Ignore `analysis.beats` and run the tracker again. |
| `--beats FILE` | — | Use beats from a `.beats` file instead of the tracker, for example after fixing them in Sonic Visualiser. |
| `--model NAME` | `final0` | Beat This! checkpoint (`small0` is smaller and faster). |
| `--free FROM-TO` | — | Treat this part of the original as a free section, e.g. `--free 2:44-3:26` (mm:ss or seconds). Repeatable. |
| `--no-auto-free` | off | Don't turn long runs without kick/snare into free sections. Double-time tracker bursts and `--free` ranges still become free sections. |

Re-running with different `--bpm`, `--grid` and similar options is fast because the beats are cached. Self-check of the stem lookup: `python tests/test_analyze.py`.

---

## How it works

1. **Beats and downbeats.** Beat This! runs on the instrumental, so beats are found even where the kick is missing.
2. **Indexing.** Within each stretch between free sections, every beat is numbered by its distance to the previous one, measured in the song's beat period rather than by simple counting.
   - **Gaps.** A spurious extra beat is dropped, and a missed beat becomes a gap, so neither shifts the rest of the song. If the tracker switches to half time for a while, each of its beats simply counts as two.
   - **Ambiguous gaps.** When a gap falls between two whole numbers of beats, the comparison is done on ratios (stretching by 1.4x is as bad as squeezing by 1.4x), with a slight lean towards more beats: stretching a passage sounds better than squeezing it.
   - **Off-beat beats.** A beat that sits more than a quarter of a beat off the line through its neighbours (the tracker caught a syncopation) is dropped, and the stretch is re-indexed.
3. **Free sections.** Some passages have no kick or snare to anchor to (a breakdown, a quiet bridge), or the tracker suddenly runs in double time.
   - A beat is unreliable if it has no kick/snare attack within ±40 ms, or if its neighbour is closer than 0.7 of the beat period.
   - A run of 8 or more unreliable beats (2 bars) becomes a free section. Free sections with fewer than 16 reliable beats between them merge into one.
   - Inside a free section the tracker's beats are ignored. Only the last reliable beat before it and the first after it get stretch markers, so the whole passage is stretched as one piece.
   - The beat count across the section is its length at the song's own tempo. It may be nudged by a beat or two, at most 4%, but only if that clearly puts the downbeats after the section on bar lines. Ties go to more beats.
   - A free section at the very start or end (intro, outro) has no beat after or before it, so it plays at the song-wide stretch ratio.
4. **Refinement.** The tracker works in 20 ms frames. Each beat is snapped to the strongest kick or snare attack within ±40 ms. A beat with no attack (a skipped or off-beat kick) is placed by a line fitted through its refined neighbours.
5. **Tempo.** A robust linear fit of beat time against beat number gives the average tempo, which is rounded to an integer. Local tempo is measured in 16-beat windows. The BPM is accepted automatically only if all of these hold:
   - the tempo is between 70 and 200;
   - the local tempo spread is within `--max-spread`;
   - at least 85% of downbeats fall consistently.
6. **Warp map.** Every beat (or every downbeat, with `--grid bar`) gets a target position on the constant-tempo grid.
   - Isolated glitch markers are removed.
   - Remaining segments that stretch unusually hard are flagged as possible tempo changes or tracker errors. Shifts under 35 ms are not flagged: at fast tempos they are just timing feel.
   - The same map goes onto every stem, so the stems stay phase-coherent.
7. **REAPER.** Stretch markers are placed at `{project time, source time}` pairs, with "preserve pitch" enabled on every take. Extra markers at the item start and end make the intro and the tail play at the song-wide ratio (detected BPM to project BPM).

---

## Track layout

The layout is the `LAYOUT` table at the top of `[alver.cc] Build project.lua`. Each entry is a stem path relative to the song folder (no version, no extension), a short track name, and optional `mute = true` or `fallback = true`.

| Folder | Tracks |
|---|---|
| *(top)* | Click |
| DRUMS | Kick, Snare, Toms, HH, Ride, Crash, Cym; or Drums when there are no drum parts (v1, v2) |
| *(none)* | Bass |
| MUSIC | Gtr, Keys, Str, Wind, Other (v1–v3) |
| VOX | Lead 1, Lead 2 *(muted)* (v4) or Lead (v3), BV; or Vox when there are no vocal parts (v1, v2) |
| REF *(collapsed)* | Drums Σ, Other Σ, Vox Σ, Instr Σ, Instr+BV Σ *(all muted: these are sums)*, then every other `.wav`, `.flac` or `.mp3` file, muted |

The script lists the `.wav`, `.flac` and `.mp3` files in the song folder and its subfolders. Only the newest version (`_v<N>`) is laid out; unversioned names count as version 0. For the same stem, `.wav` beats `.flac` beats `.mp3`. Each layout has only some of the stems, and missing ones are skipped. Whatever no entry takes (your original track, an older split, a stem MVSep adds later) goes into REF, muted, and is listed in the closing message. Add it to `LAYOUT` to give it a proper place.

---

## Click track

The click is REAPER's own **Click Source**, inserted with the action *Insert click source* (40013). It follows the project tempo map.

- **Settings.** A Click Source item has its own sound settings in **Source properties** (right-click the item, or Ctrl+F2). Check that it plays your sounds; if it doesn't, set them once there.
- **Double click.** Turn off the project metronome, or you will hear the click twice.

---

## Troubleshooting

**"Skipped: unsure tempo (detected …): re-run with --bpm N"**
The script was unsure about the tempo and had no console to ask in. Re-run it with `--bpm`, or from a terminal to answer the question.

**The first downbeat landed on bar 3 or later**
The intro before the first downbeat (pickup plus leading silence) doesn't fit into the count-in bar. This is expected, and the summary reports it.

**The tracker picked half or double tempo**
Pass `--bpm` with the tempo you want; the beat mapping adapts.

**Red marker: "Check: heavy stretch"**
Either the song really changes tempo there (an accelerating finale, for example) or the tracker made a mistake. The script still forces the whole song to one tempo. Listen to the spot, and if the tracker is wrong, fix the beats as described next.

**Wrong beats in a section**
1. Open the instrumental in Sonic Visualiser.
2. Import `analysis.beats` as a time-instants layer and fix the beats.
3. Export the layer.
4. Re-run with `--beats fixed.beats`.

**A breakdown got warped beat by beat, or a free section was not detected**
Mark it by hand: `--free 2:44-3:26`, in the original's time. The range doesn't have to be exact: the section extends to the nearest reliable beats on both sides.

**Red marker: "Free section ... beat count unsure"**
The free section's length doesn't match a whole number of beats well, so the section may end up a beat off. Listen to where the music comes back in. If it's wrong, move the `--free` range or set `--grid bar`.

**"Check: downbeat out of place"**
The downbeat phase changes there. Typical causes are an edit splice in a "short" version, a genuinely odd bar, or a tracker error.

**Every stem is a little early or late against the click, by the same amount everywhere**
The analyzer decodes MP3 with ffmpeg, which removes the encoder delay at the start of the file (about 25 ms for LAME). REAPER does the same, so the two agree. If your REAPER or a different encoder disagrees, convert the stems to WAV or FLAC once (`ffmpeg -i x.mp3 x.flac`) and analyze those: lossless files have no encoder delay.

**The analyzer seems to hang**
It always says what it is doing. "Loading Beat This!" can take a minute: PyTorch is large, and the first run also downloads the model (about 78 MB). If it stays there for several minutes, press Ctrl+C: Python prints where it stopped. Please include that output in an issue.

**Stem length warning**
One stem differs in length from the instrumental. It may not line up with the others after warping; re-download it from MVSep.

**`[alver.cc] Build project.lua` can't read `analysis.lua`**
The error dialog shows the reason. Non-ASCII paths (for example, Cyrillic) are known to work. If you hit a path problem anyway, please open an issue.

---

## Known limitations

- **One constant tempo per song.** Intentional tempo changes with drums playing are stretched and flagged, not turned into tempo markers. Passages without drums become free sections and keep their own timing inside.
- **Stem quality.** Separated stems can have smeared attacks, which limits refinement. Rubato and irregular meters may need manual beats via `--beats`.
- **Platforms.** Developed on Windows with REAPER 7.69. macOS and Linux should work but are untested.
