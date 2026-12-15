# stems2reaper

Turn a song split into stems by [MVSep](https://mvsep.com) into a REAPER project that is ready to rehearse with: every stem on its own named track, a whole-number tempo, everything aligned to the grid, and a click.

![A built REAPER project: Click track, then DRUMS, Bass, MUSIC, VOX and REF folders, with check markers on the timeline](docs/img/reaper-project.png)

## Why

Cover bands often learn and rehearse songs from separated stems. The stems are easy to get these days, but the original recording was played by humans: the tempo floats, so REAPER's grid and click don't line up with the music.

The usual fix is manual:

1. Find the first kick and move everything so it lands on a bar line.
2. Add stretch markers by hand, kick by kick, and drag them onto the grid.
3. Skip the kicks that are off the beat.
4. Do it carefully on every stem so they stay in sync.

That takes an evening per song. stems2reaper does it in a minute and shows you the few places worth checking by ear.

## What you get

- **Tracks.** Stems on short-named, colored tracks, grouped into DRUMS, MUSIC, VOX and REF folders.
- **Tempo.** A whole-number project tempo (say, 108 BPM) detected from the music. The script asks you when it isn't sure.
- **Alignment.** All stems aligned to the grid with one shared set of stretch markers, so they stay phase-coherent. Pitch is preserved.
- **Free sections.** Breakdowns with no kick or snare are stretched as one piece instead of beat by beat, so the music comes back in on the bar line.
- **Click.** A REAPER Click Source track that follows the project tempo, using your metronome sounds.
- **Markers.** Red markers on the spots worth a listen, orange markers for notes.

![Close-up: the same stretch markers on every stem, each beat landing on the grid in line with the click](docs/img/stretch-markers.png)

Nothing is rendered: everything is non-destructive and undoable in one step.

## How it works, in one paragraph

A Python script (`analyze.py`) finds beats and downbeats with the [Beat This!](https://github.com/CPJKU/beat_this) neural beat tracker. It refines them against the kick and snare stems and decides the tempo. Then it computes where every beat should land on a constant-tempo grid and writes the result to `analysis.lua` in the song folder. A ReaScript (`[alver.cc] Build project.lua`) reads that file in REAPER and builds the project. A small PowerShell script (`Organize-Stems.ps1`) tidies up MVSep's file names beforehand. The details are in [docs/REFERENCE.md](docs/REFERENCE.md#how-it-works).

## Quick start

You need REAPER, Python 3.10+ and ffmpeg. The full walkthrough, including the MVSep part, is in **[docs/GUIDE.md](docs/GUIDE.md)**.

```
pip install torch torchaudio --index-url https://download.pytorch.org/whl/cpu
pip install -r requirements.txt
```

For each song, separate it on MVSep with **Ensemble All-In**, download the results into one folder, then:

```
powershell -ExecutionPolicy Bypass -File Organize-Stems.ps1 "D:\Songs\Artist - Song"
python analyze.py "D:\Songs\Artist - Song"
```

The first command renames the stems to `<stem>_v<N>` (N = which MVSep layout, from the simple 4-stem split to Ensemble All-In) and sorts drum and vocal parts into subfolders; it also brings older folders to the same scheme. The second analyzes the song.

Then in REAPER:

1. Open a new project.
2. Go to **Actions → Show action list → New action → Load ReaScript…** and pick `[alver.cc] Build project.lua`. Later, type `alver.cc` in the action list filter to find it.
3. Run it and select `analysis.lua` in the song folder.

## Documentation

- [docs/GUIDE.md](docs/GUIDE.md) — step by step, from the original song to a rehearsal-ready project.
- [docs/REFERENCE.md](docs/REFERENCE.md) — options, files, track layout, how it works, troubleshooting.

## Status

Early, but used on real songs. Developed on Windows with REAPER 7.69. macOS and Linux should work but are untested. Issues and pull requests are welcome.

## Credits

- [Beat This!](https://github.com/CPJKU/beat_this) by CPJKU (Johannes Kepler University Linz) for beat and downbeat tracking.
- [MVSep](https://mvsep.com) for stem separation.
- [REAPER](https://www.reaper.fm) and its ReaScript API.

## License

[MIT](LICENSE)
