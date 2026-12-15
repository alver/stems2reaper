# From a song to a rehearsal-ready REAPER project

This guide walks through the whole process for one song. The one-time setup comes first; after that, each song takes a few minutes plus listening.

1. [Install the tools](#1-install-the-tools-once) (once)
2. [Separate the song on MVSep](#2-separate-the-song-on-mvsep)
3. [Tidy up the file names](#3-tidy-up-the-file-names)
4. [Analyze](#4-analyze)
5. [Build the REAPER project](#5-build-the-reaper-project)
6. [Check by ear](#6-check-by-ear)
7. [Fix what's off](#7-fix-whats-off)
8. [Rehearse with it](#8-rehearse-with-it)

---

## 1. Install the tools (once)

### REAPER

Any recent version from [reaper.fm](https://www.reaper.fm). The script uses only built-in ReaScript (Lua), so you don't need SWS or ReaPack.

### Python 3.10 or newer

- **Windows:** install from [python.org](https://www.python.org/downloads/) and tick **Add python.exe to PATH** in the installer.
- **macOS:** `brew install python`, or use the python.org installer.

Check it in a terminal:

```
python --version
```

### ffmpeg

The analyzer uses `ffmpeg` and `ffprobe` to decode audio.

- **Windows:** `winget install ffmpeg`. Alternatively, download a build from [ffmpeg.org](https://ffmpeg.org/download.html) and add its `bin` folder to `PATH`.
- **macOS:** `brew install ffmpeg`.

Check it:

```
ffmpeg -version
```

### stems2reaper

Get the code with `git clone`, or download the repository as a ZIP from GitHub and unpack it anywhere. Then install the Python packages from inside the folder:

```
pip install torch torchaudio --index-url https://download.pytorch.org/whl/cpu
pip install -r requirements.txt
```

This installs the CPU build of PyTorch, which is enough; a GPU only makes beat tracking faster. If you have an NVIDIA GPU and want to use it, install PyTorch with the selector on [pytorch.org](https://pytorch.org/get-started/locally/) instead; the analyzer picks CUDA automatically.

On the first run, the beat tracker downloads its model (about 78 MB).

---

## 2. Separate the song on MVSep

Upload the song to [mvsep.com](https://mvsep.com) and run the **Ensemble All-In** algorithm (listed as *Ensemble All-In (vocals, bass, drums, piano, guitar, lead/back vocals, other)*). One run gives everything stems2reaper uses:

- the instrumental and the vocals;
- bass, drums, guitar, piano, strings, wind and the rest;
- the drum kit split into kick, snare, toms, hi-hat, ride, crash and cymbals;
- lead and backing vocals.

MP3 output is fine. FLAC or WAV gives slightly cleaner time-stretching but takes several times the disk space.

Download all the result files into one folder per song, for example `D:\Songs\Artist - Song`. You can keep the original song file there too.

You don't need every stem. The minimum for alignment is:

- `instrum` (or `back-instrum`, or `drums`): the beat tracker runs on it;
- `drums-kick` and `drums-snare`: used to place beats precisely and to find breakdowns.

Everything else is optional. Missing stems are skipped and the build tells you which.

---

## 3. Tidy up the file names

MVSep names its downloads like this:

```
20260730082437-c01cdb2216-song_all_in_ensemble_mt_11_drums-kick_[mvsep.com].mp3
```

`Organize-Stems.ps1` (PowerShell, in the stems2reaper folder) renames these to `<stem>_v<N>`, where N is the MVSep layout the song was split with, and sorts the drum and vocal parts into subfolders:

```
powershell -ExecutionPolicy Bypass -File Organize-Stems.ps1 "D:\Songs\Artist - Song"
```

`-ExecutionPolicy Bypass` lets Windows run a script downloaded from the internet for this one call; it doesn't change any settings.

- **Preview.** Add `-WhatIf` to see what would happen without touching anything.
- **Many songs.** Pass the parent folder with `-Recurse` to tidy every song folder at once.
- **Re-runs.** The script is safe to run again: files that are already named and sorted are skipped.
- **Your own files.** Files that aren't stems, such as the original song, are left alone.
- **Older folders.** Unversioned names (`bass.mp3`, `drums/drums-kick.mp3`), song-slug prefixes (`numb_bass.mp3`) and the old `vocalslead.mp3`/`vocalsback.mp3` are brought to the same scheme.
- **Log.** Every move is written to the pipeline; add `| Export-Csv rename-log.csv -NoTypeInformation` to keep a record you can undo from.

The version is detected from the stems in the folder:

| Version | MVSep layout | Stems |
|---|---|---|
| v1 | simple | bass, drums, other, vocals, instrum |
| v2 | 6 stems | + guitar, piano |
| v3 | advanced | + drum parts (kick, snare, toms, cymbals, hh), lead and back vocals |
| v4 | Ensemble All-In | + crash, ride, strings, wind, two lead vocal takes, back-instrum, other-no-vocals-bass-drums |

Files that already carry `_v<N>` keep it, so a newer split of the same song can sit next to an older one; the analyzer and REAPER use the newest. When MVSep brings a new layout, add a rule to `$versionRules` in the script or pass `-Version 5`.

The result for a v4 split:

```
Artist - Song/
  instrum_v4.mp3
  back-instrum_v4.mp3
  vocals_v4.mp3
  bass_v4.mp3
  drums_v4.mp3
  other-no-vocals-bass-drums_v4.mp3
  guitar_v4.mp3
  piano_v4.mp3
  strings_v4.mp3
  wind_v4.mp3
  drums/
    drums-kick_v4.mp3
    drums-snare_v4.mp3
    drums-toms_v4.mp3
    drums-hh_v4.mp3
    drums-ride_v4.mp3
    drums-crash_v4.mp3
    drums-cymbals_v4.mp3
  vocals/
    vocals-lead-v1_v4.mp3      (lead take 1 of a v4 split)
    vocals-lead-v2_v4.mp3
    vocals-back_v4.mp3
```

If your stems come from elsewhere, name them like this by hand. The extension can be `.mp3`, `.flac` or `.wav`. Folder and file names may contain any characters, including spaces and non-Latin letters.

---

## 4. Analyze

Open a terminal in the stems2reaper folder and run:

```
python analyze.py "D:\Songs\Artist - Song"
```

On Windows, don't end the path with a backslash: `\"` breaks the quotes. You can pass several song folders at once, e.g. the whole library from PowerShell:

```
python analyze.py (Get-ChildItem "D:\Songs" -Directory).FullName
```

In a batch, a song that can't be analyzed (no instrumental, too few beats) is skipped and listed at the end. A song with an unsure tempo stops the batch and asks you (see below); without a console to ask in, it is skipped too. A BPM in the folder name, like `Song (124 BPM)`, is used as `--bpm`.

A typical summary looks like this:

```
stems2reaper 0.1.0

=== Artist - Song
  Loading Beat This! (PyTorch and the model; can take a minute)...
  Tracking beats (final0, cpu), loaded in 12 s...
  done in 20 s
  Beats: 361 used of 461 (extra or off-beat dropped: 0)
  Refined by kick/snare: 96% of beats, tracker offset -5.4 ms, placed from neighbours: 14
  Free section: 2:43.7-3:28.2 (90 tracker beats ignored)
  Tempo: detected 108.00 BPM, local range 107.2-108.5
  Meter from tracker: 4 beats per bar (downbeat consistency 100%)
  BPM = 108, 4/4, overall stretch -0.00%
  Grid: beats, markers: 361, glitches removed: 0, max deviation 9.0%
  First downbeat -> bar 2; song ends at bar 115
  Spots to check: 1, notes: 2
    0:23.3  Check: heavy stretch, up to 9% (bars 11-11) — tempo change or tracker error
    2:45.0  Free section, bars 75-95: no reliable beats, stretched as one piece (+0.1%)
    4:07.2  Free outro after bar 112: no reliable beats, kept at song tempo
  -> analysis.lua, analysis.json
```

The lines worth reading:

- **Refined by kick/snare.** The share of beats that snapped to a real drum hit. A high number is good.
- **Free section.** A passage with no kick or snare (a breakdown, a quiet bridge) or where the tracker lost the beat. It will be stretched as one piece; see [How it works](REFERENCE.md#how-it-works).
- **Tempo / BPM.** The detected average tempo and the whole-number BPM chosen for the project.
- **Spots to check.** Times are in the project, after alignment. The same spots become markers in REAPER.

If the analyzer isn't sure about the tempo, it asks:

```
  Not sure about the tempo:
   - tempo drifts: 104.2-112.8 BPM (slowest around 0:21.5, fastest around 2:02.9)
  BPM? [Enter = 108; options: 108, x2 = 216, /2 = 54; q = quit]
```

Press Enter to take the suggestion, or type the BPM you want. If you already know the tempo, pass it up front: `--bpm 108`.

Re-running is cheap: the beats are cached in `analysis.beats`, so trying another option takes seconds.

---

## 5. Build the REAPER project

1. Open REAPER with a new, empty project.
2. The first time only: go to **Actions → Show action list → New action → Load ReaScript…** and pick `[alver.cc] Build project.lua` from the stems2reaper folder. It stays in the action list as `Script: [alver.cc] Build project.lua` (type `alver.cc` in the filter to find it); you can also add it to a toolbar (right-click the toolbar → **Customize toolbar…** → **Add…**).
3. Run the action and select `analysis.lua` in the song folder.

You get:

- **Click** on top: a REAPER Click Source that follows the project tempo.
- **DRUMS, Bass, MUSIC, VOX**: the stems, all aligned.
- **REF** (collapsed, muted): the summed stems (`drums`, `vocals`, `instrum`…), for comparison.
- **Markers.** A blue **Start** marker on the first downbeat (bar 2; bar 1 is a count-in), red markers to check and orange markers as notes.
- **Tempo.** The project tempo and time signature, set.

A message box sums it up. Everything the script did is one undo step.

Two settings to look at once:

- **Click sounds.** A Click Source item has its own sound settings: right-click the item → **Source properties** (Ctrl+F2). Set them the way you like.
- **Project metronome.** Turn it off, or you'll hear the click twice.

Save the project. The song folder is a good place.

---

## 6. Check by ear

You don't need to listen to the whole song. Check:

1. **The start.** Solo **Kick** and **Click**. The kicks should sit on the clicks from bar 2.
2. **Every red marker.** Jump between markers with the marker list (View → Region/Marker Manager) or by clicking them on the ruler.
3. **The end of each orange "Free section".** The music should come back in on the bar line.
4. **The last bars.**

The alignment is non-destructive: stretch markers are visible on every item, and nothing is rendered until you choose to.

---

## 7. Fix what's off

| What you see or hear | What to do |
|---|---|
| The whole song is in half or double time | Re-run with `--bpm` set to the tempo you want, e.g. `--bpm 108`. |
| The grid feels too tight, the groove is gone | Re-run with `--grid bar`: only downbeats are aligned, and the feel inside each bar stays as played. |
| A breakdown was warped beat by beat | Mark it as free: `--free 2:44-3:26`, in the original song's time. |
| A free section ends a beat early or late | Adjust the `--free` range, or try `--grid bar`. |
| The tracker is plainly wrong in a section | Fix the beats in Sonic Visualiser and feed them back with `--beats` (see [REFERENCE.md](REFERENCE.md#troubleshooting)). |
| The song really changes tempo (e.g. speeds up at the end) | One project tempo can't follow it. The section is stretched to the main tempo and marked red; decide by ear whether that's acceptable. |

After re-running the analyzer, build the project again in a fresh REAPER project. Ctrl+Z also removes the whole previous build in one step.

All options are listed in [REFERENCE.md](REFERENCE.md#options-analyzepy).

---

## 8. Rehearse with it

Some ideas for what to do with the project:

- **Practice track.** Mute the parts your band plays live, keep the click if you want it, then **File → Render** the master mix to a file for rehearsals or in-ear monitors.
- **Learn a part.** Solo a stem, for example **Gtr** or **Bass**, together with the click.
- **Practice slower.** Use the playrate control in the transport bar. Right-click it to make sure pitch is preserved.
- **Loop a section.** Use bar numbers: loop bars 33–41 and practice the chorus.

For the next song, repeat steps 2–6.
