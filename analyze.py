#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
analyze.py — analyzes a song folder separated by MVSep, for [alver.cc] Build project.lua.

Steps:
  1. Finds beats and downbeats (Beat This!) in the instrumental and refines
     them using kick/snare attacks.
  2. Computes an integer BPM; asks in the console when unsure.
  3. Builds the warp map: beat (or bar) -> position on the grid.
  4. Writes analysis.lua for [alver.cc] Build project.lua (REAPER adds the click itself
     via Click Source) and the same data as analysis.json.

Stems are named <stem>_v<N>.<ext> by Organize-Stems.ps1; the newest version
in the folder is used. Unversioned names (drums/drums-kick.mp3) still work.
A BPM in the folder name, "Song (124 BPM)", is used like --bpm.

The stems are only read; nothing is converted or written next to them except
analysis.lua, analysis.json and the beat cache.

Examples:
  python analyze.py "D:\\Songs\\Artist - Song"
  python analyze.py "D:\\Songs\\all"\\*        (every song; one failing song doesn't stop the rest)
  python analyze.py "D:\\Songs\\Artist - Song" --bpm 108 --grid bar
  python analyze.py "D:\\Songs\\Artist - Song" --retrack        (run Beat This! again)
  python analyze.py "D:\\Songs\\Artist - Song" --beats fixed.beats  (beats from Sonic Visualiser)
"""

import argparse
import json
import math
import re
import shutil
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

import numpy as np

VERSION = "0.1.0"
SR = 44100
AUDIO_EXTS = (".wav", ".flac", ".mp3")           # lossless first when both exist
TRACK_SOURCES = ["instrum", "back-instrum", "drums"]        # in priority order
REFINE_SOURCES = ["drums/drums-kick", "drums/drums-snare"]
BEATS_CACHE = "analysis.beats"
FREE_MIN_BEATS = 8      # a run of unanchored beats this long becomes a free section (2 bars)
FREE_MERGE_BEATS = 16   # free sections with fewer reliable beats between them are merged
DENSE = 0.7             # beat interval below this share of the period: tracker in double time
STRETCH_BIAS = 0.05     # between n and n+1 beats, lean towards n+1: stretching sounds better than squeezing
OUTLIER = 0.25          # a beat this far (share of a beat) off the line through its neighbours is dropped
MIN_FLAG_S = 0.035      # don't flag a stretch that moves the audio by less than this
OUT_FILE = "analysis.lua"
JSON_FILE = "analysis.json"
VERSIONED = re.compile(r"^(.*?)(?:_v(\d+))?$")    # "drums-kick_v4" -> ("drums-kick", "4")
FOLDER_BPM = re.compile(r"\((\d{2,3}) ?BPM\)", re.I)


class SkipSong(Exception):
    """This song can't be analyzed now; the others go on."""


def log(msg=""):
    print(msg, flush=True)


# ---------------------------------------------------------------- files, audio

def find_stem(folder, rel):
    """<rel>_v<N> with the highest N, else plain <rel>; lossless first."""
    d, name = (folder / rel).parent, Path(rel).name
    if not d.is_dir():
        return None
    cands = []
    for p in d.iterdir():
        ext = p.suffix.lower()
        m = VERSIONED.match(p.stem)
        if ext in AUDIO_EXTS and m[1] == name:
            cands.append((-int(m[2] or 0), AUDIO_EXTS.index(ext), p.name, p))
    return min(cands)[-1] if cands else None


def decode(path, sr=SR):
    cmd = ["ffmpeg", "-v", "error", "-i", str(path),
           "-f", "f32le", "-ac", "1", "-ar", str(sr), "-"]
    out = subprocess.run(cmd, capture_output=True, check=True).stdout
    return np.frombuffer(out, dtype=np.float32)


def duration(path):
    r = subprocess.run(["ffprobe", "-v", "error", "-show_entries",
                        "format=duration", "-of", "default=nw=1:nk=1", str(path)],
                       capture_output=True, text=True)
    try:
        return float(r.stdout.strip())
    except ValueError:
        return None


def check_lengths(folder, ref_len):
    bad = []
    for p in sorted(folder.rglob("*")):
        if p.suffix.lower() not in AUDIO_EXTS:
            continue
        d = duration(p)
        if d is not None and abs(d - ref_len) > 0.1:
            bad.append(f"{p.relative_to(folder)}: {d:.2f} s")
    if bad:
        log(f"  WARNING: stem length differs from the reference ({ref_len:.2f} s):")
        for b in bad:
            log(f"    {b}")
        log("  These stems may not line up with the others after warping.")


# ---------------------------------------------------------------- beats

def run_beat_this(signal, sr, model):
    # Importing PyTorch and loading the model can take a while, especially the
    # first time (the model is downloaded then), so say so before it starts.
    log("  Loading Beat This! (PyTorch and the model; can take a minute)...")
    t0 = time.time()
    try:
        import torch
        from beat_this.inference import Audio2Beats
    except ImportError:
        sys.exit("beat-this not found. Install (CPU):\n"
                 "  pip install torch torchaudio --index-url "
                 "https://download.pytorch.org/whl/cpu\n"
                 "  pip install beat-this")
    device = "cuda" if torch.cuda.is_available() else "cpu"
    a2b = Audio2Beats(checkpoint_path=model, device=device, dbn=False)
    t1 = time.time()
    log(f"  Tracking beats ({model}, {device}), loaded in {t1 - t0:.0f} s...")
    beats, downbeats = a2b(signal, sr)
    log(f"  done in {time.time() - t1:.0f} s")
    return np.asarray(beats, float), np.asarray(downbeats, float)


def read_beats(path):
    beats, downs = [], []
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        parts = line.split()
        if not parts:
            continue
        t = float(parts[0])
        beats.append(t)
        if len(parts) > 1 and float(parts[1]) == 1:
            downs.append(t)
    return np.array(beats), np.array(downs)


def write_beats(path, beats, downs):
    dset = {round(float(d), 3) for d in downs}
    n, lines = 0, []
    for t in beats:
        if round(float(t), 3) in dset:
            n = 1
        elif n:
            n += 1
        lines.append(f"{t:.4f}\t{n}")
    Path(path).write_text("\n".join(lines) + "\n", encoding="utf-8")


def rolling_median(x, w):
    h = w // 2
    return np.array([np.median(x[max(0, i - h):i + h + 1]) for i in range(len(x))])


def beats_between(gap, T):
    """Whole number of beats in a gap. Compared in the log domain (stretching
    by x is as bad as squeezing by x), with a lean towards more beats."""
    r = gap / T
    if r < DENSE:
        return 0
    lo = max(1, math.floor(r))
    hi = lo + 1
    return hi if math.log(r / lo) >= math.log(hi / r) - STRETCH_BIAS else lo


def index_segment(t, T):
    """Numbers each beat by its distance to the previous one in units of the
    song's beat period, so half-time stretches of the tracker count 2 per beat,
    a spurious extra beat is dropped and a missed beat makes the index jump.
    Then beats that sit off the line through their neighbours (the tracker
    caught a syncopation) are dropped one by one, re-indexing each time."""
    keep = np.ones(len(t), bool)
    outliers = 0
    while True:
        idx = np.flatnonzero(keep)
        kept, kk, dropped, gaps = [int(idx[0])], [0], 0, []
        for i in idx[1:]:
            step = beats_between(t[i] - t[kept[-1]], T)
            if step < 1:
                dropped += 1
                continue
            if step > 1:
                gaps.append((kk[-1], step))
            kept.append(int(i))
            kk.append(kk[-1] + step)
        kept, kk = np.array(kept), np.array(kk)
        tk = t[kept]
        worst, wres = None, OUTLIER * T
        for j in range(len(kept)):
            near = np.abs(kk - kk[j]) <= 6
            near[j] = False
            if (near & (kk < kk[j])).sum() < 2 or (near & (kk > kk[j])).sum() < 2:
                continue
            a, b = np.polyfit(kk[near], tk[near], 1)
            res = abs(tk[j] - (a * kk[j] + b))
            if res > wres:
                worst, wres = j, res
        if worst is None:
            return kept, kk, dropped, gaps, outliers
        keep[kept[worst]] = False
        outliers += 1


def parse_time(x):
    x = x.strip()
    if ":" in x:
        m, sec = x.split(":", 1)
        return int(m) * 60 + float(sec)
    return float(x)


def parse_ranges(items):
    out = []
    for it in items or []:
        a, b = it.split("-", 1)
        out.append((parse_time(a), parse_time(b)))
    return out


def find_free_regions(unrel, forced):
    """Runs of beats without a reliable anchor that are long enough (or forced
    with --free) become free sections. Close ones are merged into one."""
    regions, i, n = [], 0, len(unrel)
    while i < n:
        if not unrel[i]:
            i += 1
            continue
        j = i
        while j + 1 < n and unrel[j + 1]:
            j += 1
        if j - i + 1 >= FREE_MIN_BEATS or forced[i:j + 1].any():
            if regions and i - regions[-1][1] - 1 < FREE_MERGE_BEATS:
                regions[-1][1] = j
            else:
                regions.append([i, j])
        i = j + 1
    return regions


def build_index(t, is_db, regions, forced_meter):
    """Indexes the beats segment by segment, leaving free sections out, then
    joins the segments. The beat count across a free section is its length at
    the song tempo, nudged by a beat or two so the downbeats after it land on
    bar lines."""
    n = len(t)
    T0 = float(np.median(np.diff(t)))
    bounds, start = [], 0
    for a, b in regions:
        if a > start:
            bounds.append((start, a - 1))
        start = b + 1
    if start < n:
        bounds.append((start, n - 1))
    segs = []
    for a, b in bounds:
        kept, kl, dr, gp, ol = index_segment(t[a:b + 1], T0)
        segs.append({"raw": a + kept, "k": kl, "dropped": dr, "gaps": gp, "outliers": ol})

    steps = [np.diff(t[sg["raw"]]) / np.diff(sg["k"]) for sg in segs if len(sg["raw"]) > 1]
    T_song = float(np.median(np.concatenate(steps))) if steps else T0
    diffs = [np.diff(sg["k"][is_db[sg["raw"]]]) for sg in segs]
    diffs = np.concatenate(diffs) if diffs else np.array([], int)
    if forced_meter:
        bpb = forced_meter
    elif len(diffs):
        vals, cnt = np.unique(diffs, return_counts=True)
        bpb = int(vals[np.argmax(cnt)])
    else:
        bpb = 4
    if not 2 <= bpb <= 7:
        bpb = 4

    phase, joins, raw_all, k_all, gaps, dropped, outliers = None, [], [], [], [], 0, 0
    for sg in segs:
        dbk = sg["k"][is_db[sg["raw"]]]
        if not raw_all:
            off = 0
        else:
            prev_k = k_all[-1]
            gap = t[sg["raw"][0]] - t[raw_all[-1]]
            est = gap / T_song
            nn = max(1, beats_between(gap, T_song))
            if phase is not None and len(dbk) >= 2:
                # A beat or so more or less, within 4%, if that clearly puts the
                # downbeats after the section on bar lines. Ties: more beats.
                def score(m):
                    return float(np.mean((prev_k + m + dbk) % bpb == phase))
                cands = [m for m in range(nn - 2, nn + 3) if m >= 1 and abs(m / est - 1) <= 0.04]
                best = max(cands, key=lambda m: (score(m), m)) if cands else nn
                if score(best) >= 0.75 and score(best) > score(nn):
                    nn = best
            off = prev_k + nn
            joins.append((int(raw_all[-1]), int(sg["raw"][0]), nn, est))
        if phase is None and len(dbk) >= 2:
            pv, pc = np.unique((off + dbk) % bpb, return_counts=True)
            phase = int(pv[np.argmax(pc)])
        raw_all += [int(r) for r in sg["raw"]]
        k_all += [int(off + x) for x in sg["k"]]
        gaps += [(off + kg, st) for kg, st in sg["gaps"]]
        dropped += sg["dropped"]
        outliers += sg["outliers"]
    k_all = np.array(k_all)
    if phase is None:
        phase = int(k_all[0]) % bpb
    return np.array(raw_all), k_all, bpb, phase, T_song, joins, dropped + outliers, gaps


def onset_envelope(x, sr=SR, win=256, hop=64):
    n = (len(x) - win) // hop + 1
    cs = np.concatenate([[0.0], np.cumsum(x.astype(np.float64) ** 2)])
    starts = np.arange(n) * hop
    e = (cs[starts + win] - cs[starts]) / win
    le = 10 * np.log10(e + 1e-12)
    le = np.maximum(le, le.max() - 50)            # noise floor: no false attacks in silence
    flux = np.maximum(0.0, np.diff(le, prepend=le[0]))
    nz = flux[flux > 0]
    ref = np.percentile(nz, 99.5) if len(nz) else 1.0
    times = (starts + win - hop / 2) / sr         # the attack enters at the window's right edge
    return times, flux / ref


def refine(t, folder, window=0.04, thr=0.3):
    envs = []
    for rel in REFINE_SOURCES:
        p = find_stem(folder, rel)
        if p:
            envs.append(onset_envelope(decode(p)))
    if not envs:
        return t.copy(), np.zeros(len(t), bool), 0.0, False
    n = min(len(e[0]) for e in envs)
    times = envs[0][0][:n]
    env = np.max([e[1][:n] for e in envs], axis=0)
    out, hit = t.copy(), np.zeros(len(t), bool)
    for i, b in enumerate(t):
        lo, hi = np.searchsorted(times, [b - window, b + window])
        if hi <= lo:
            continue
        j = lo + int(np.argmax(env[lo:hi]))
        if env[j] >= thr:
            out[i], hit[i] = times[j], True
    shift = float(np.median(out[hit] - t[hit])) if hit.sum() >= 8 else 0.0
    out[~hit] += shift
    return out, hit, shift, True


def repair_unanchored(t, k, hit, reach=3):
    """A beat with no kick/snare attack (skipped or off-beat kick) gets its time
    from a line fitted through the refined neighbouring beats instead of the
    tracker's coarse estimate (20 ms frames)."""
    out = t.copy()
    kh, th = k[hit], t[hit]
    repaired = 0
    for i in np.flatnonzero(~hit):
        sel = np.abs(kh - k[i]) <= reach
        if (kh[sel] < k[i]).any() and (kh[sel] > k[i]).any():
            a, b = np.polyfit(kh[sel], th[sel], 1)
            out[i] = a * k[i] + b
            repaired += 1
    return out, repaired


# ---------------------------------------------------------------- tempo

def robust_fit(k, t, iters=5):
    mask = np.ones(len(k), bool)
    for _ in range(iters):
        a, b = np.polyfit(k[mask], t[mask], 1)
        res = t - (a * k + b)
        mad = np.median(np.abs(res[mask] - np.median(res[mask])))
        new = np.abs(res) < max(0.015, 4 * 1.4826 * mad)
        if new.sum() < 8 or (new == mask).all():
            break
        mask = new
    return a


def local_tempo(k, t, win=16, step=4):
    out = []
    for s in range(int(k[0]), int(k[-1]) - win + 2, step):
        sel = (k >= s) & (k < s + win)
        if sel.sum() >= win * 0.75:
            a, _ = np.polyfit(k[sel], t[sel], 1)
            out.append((t[sel][0], 60.0 / a))
    return np.array(out).reshape(-1, 2)


def mmss(x):
    return f"{int(x // 60)}:{x % 60:04.1f}"


def decide_bpm(args, forced, bpm_raw, lt, consistency):
    sugg = int(round(bpm_raw))
    if forced:
        return forced
    lo, hi = (np.percentile(lt[:, 1], [5, 95]) if len(lt) else (bpm_raw, bpm_raw))
    issues = []
    if not 70 <= bpm_raw <= 200:
        issues.append(f"tempo {bpm_raw:.1f} is outside the usual range — "
                      "the tracker may have picked half or double time")
    if (hi - lo) / bpm_raw > args.max_spread:
        i_lo, i_hi = int(np.argmin(lt[:, 1])), int(np.argmax(lt[:, 1]))
        issues.append(f"tempo drifts: {lo:.1f}-{hi:.1f} BPM "
                      f"(slowest around {mmss(lt[i_lo, 0])}, "
                      f"fastest around {mmss(lt[i_hi, 0])})")
    if consistency < 0.85:
        issues.append(f"downbeats are irregular (consistency {consistency * 100:.0f}%)"
                      " — an edit splice, an odd bar or a tracker error")
    if not issues:
        return sugg
    log("  Not sure about the tempo:")
    for s in issues:
        log(f"   - {s}")
    unsure = SkipSong(f"unsure tempo (detected {bpm_raw:.2f}): re-run with --bpm N "
                      "or from a console to answer the question")
    if not sys.stdin.isatty():
        raise unsure
    opts = f"{sugg}, x2 = {round(bpm_raw * 2)}, /2 = {round(bpm_raw / 2)}"
    while True:
        try:        # some terminals claim a tty but give no input
            ans = input(f"  BPM? [Enter = {sugg}; options: {opts}; q = quit] ").strip()
        except EOFError:
            raise unsure from None
        if ans.lower() == "q":
            sys.exit(1)
        if not ans:
            return sugg
        if ans.isdigit() and 30 <= int(ans) <= 300:
            return int(ans)


# ---------------------------------------------------------------- warp map

def clean_markers(g, s, cand, max_dev, free_after, protected):
    """Removes isolated glitch markers: the two adjacent segments deviate in
    opposite directions while everything around them is steady. Deviation is
    measured against the song's overall stretch ratio, so BPM rounding does
    not count as a deviation. Free sections and their borders are left alone."""
    keep = cand.copy()
    removed = []
    while True:
        idx = np.flatnonzero(keep)
        if len(idx) < 4:
            return keep, removed
        ratio = np.diff(g[idx]) / np.diff(s[idx])
        r = ratio / np.median(ratio) - 1
        bad = (np.abs(r) > max_dev) & ~free_after[idx[:-1]]
        best, score = None, 0.0
        for j in range(len(idx)):
            if protected[idx[j]]:
                continue
            left = bad[j - 1] if j >= 1 else None
            right = bad[j] if j < len(bad) else None
            if j == 0:
                ok = right and not bad[1]
            elif j == len(idx) - 1:
                ok = left and not bad[j - 2]
            else:
                ok = (left and right and r[j - 1] * r[j] < 0
                      and (j < 2 or not bad[j - 2])
                      and (j + 1 >= len(bad) or not bad[j + 1]))
            if ok:
                sc = (abs(r[j - 1]) if j >= 1 else 0) + (abs(r[j]) if j < len(r) else 0)
                if sc > score:
                    best, score = j, sc
        if best is None:
            return keep, removed
        keep[idx[best]] = False
        removed.append(int(idx[best]))


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", " ") + '"'


def write_lua(path, d):
    L = [f"-- Generated by analyze.py {datetime.now():%Y-%m-%d %H:%M}. Do not edit by hand.",
         "return {", "  version = 1,"]
    for key in ("song", "grid"):
        L.append(f"  {key} = {lua_str(d[key])},")
    for key in ("bpm", "beats_per_bar", "anchor_bar"):
        L.append(f"  {key} = {d[key]},")
    for key in ("bpm_detected", "anchor_time", "item_pos", "edge_ratio"):
        L.append(f"  {key} = {d[key]:.6f},")
    L.append("  markers = {  -- {project time, source time}")
    L += [f"    {{{g:.6f}, {s:.6f}}}," for g, s in d["markers"]]
    L.append("  },")
    L.append("  flags = {")
    L += [f"    {{{g:.6f}, {lua_str(txt)}, {lua_str(kind)}}}," for g, txt, kind in d["flags"]]
    L.append("  },")
    L.append("}")
    Path(path).write_text("\n".join(L) + "\n", encoding="utf-8")


def write_json(path, d):
    Path(path).write_text(json.dumps(d, ensure_ascii=False, indent=1, default=float) + "\n",
                          encoding="utf-8")


# ---------------------------------------------------------------- main flow

def analyze(folder, args):
    log(f"\n=== {folder.name}")
    src = next((p for p in (find_stem(folder, r) for r in TRACK_SOURCES) if p), None)
    if not src:
        raise SkipSong("no instrum/back-instrum/drums stem")
    m = FOLDER_BPM.search(folder.name)
    forced_bpm = args.bpm or (int(m[1]) if m else None)
    sig = decode(src)
    src_len = len(sig) / SR
    check_lengths(folder, duration(src) or src_len)   # same measure for every file

    cache = folder / BEATS_CACHE
    if args.beats:
        beats, downs = read_beats(args.beats)
        log(f"  Beats from file {args.beats}")
    elif cache.exists() and not args.retrack and cache.stat().st_mtime >= src.stat().st_mtime:
        beats, downs = read_beats(cache)
        log(f"  Beats from cache {cache.name} (use --retrack to recompute)")
    else:
        beats, downs = run_beat_this(sig, SR, args.model)
        write_beats(cache, beats, downs)
    if len(beats) < 16:
        raise SkipSong("too few beats")

    beats = np.sort(beats)
    is_db = np.array([len(downs) > 0 and np.abs(downs - b).min() < 0.06 for b in beats])
    t_ref, hit_raw, shift, have_drums = refine(beats, folder)

    # Beats we can't rely on: no kick/snare attack, or the tracker running in
    # double time. Long runs of them become free sections.
    T0 = float(np.median(np.diff(beats)))
    dense = np.zeros(len(beats), bool)
    dense[1:] |= np.diff(beats) < DENSE * T0
    dense[:-1] |= np.diff(beats) < DENSE * T0
    forced = np.zeros(len(beats), bool)
    for a, b in parse_ranges(args.free):
        forced |= (beats >= a) & (beats <= b)
    unrel = forced | dense
    if have_drums and not args.no_auto_free:
        unrel |= ~hit_raw
    regions = find_free_regions(unrel, forced)

    raw, k, bpb, phase, T_song, joins, dropped, gaps = build_index(t_ref, is_db, regions, args.meter)
    t, hit, db_kept = t_ref[raw], hit_raw[raw], is_db[raw]
    t, repaired = repair_unanchored(t, k, hit)
    dbk = k[db_kept]
    consistency = float(np.mean(dbk % bpb == phase)) if len(dbk) else 0.0
    off_k = list(dbk[dbk % bpb != phase])
    a_fit = robust_fit(k, t)
    bpm_raw = 60.0 / a_fit
    lt = local_tempo(k, t)
    log(f"  Beats: {len(t)} used of {len(beats)} (extra or off-beat dropped: {dropped})")
    if have_drums:
        log(f"  Refined by kick/snare: {hit.mean() * 100:.0f}% of beats, "
            f"tracker offset {shift * 1000:+.1f} ms, placed from neighbours: {repaired}")
    else:
        log("  No kick/snare stems: beats are not refined")
    for a, b in regions:
        log(f"  Free section: {mmss(beats[a])}-{mmss(beats[b])} ({b - a + 1} tracker beats ignored)")
    if len(lt):
        log(f"  Tempo: detected {bpm_raw:.2f} BPM, local range "
            f"{lt[:, 1].min():.1f}-{lt[:, 1].max():.1f}")
    log(f"  Meter from tracker: {bpb} beats per bar "
        f"(downbeat consistency {consistency * 100:.0f}%)")

    if forced_bpm and not args.bpm:
        log(f"  BPM {forced_bpm} from the folder name")
    bpm = decide_bpm(args, forced_bpm, bpm_raw, lt, consistency)
    mult = min((0.5, 1.0, 2.0), key=lambda m: abs(math.log(bpm / (bpm_raw * m))))
    meter = args.meter or (bpb if mult == 1.0 else 4)
    T = 60.0 / bpm
    bar_len = meter * T
    edge_ratio = mult * T / a_fit          # project seconds per source second, song-wide
    log(f"  BPM = {bpm}, {meter}/4"
        + (f" (one tracker beat = {mult:g} grid beats)" if mult != 1.0 else "")
        + f", overall stretch {(edge_ratio - 1) * 100:+.2f}%")
    if abs(edge_ratio - 1) > 0.03:
        log("  WARNING: the chosen BPM differs noticeably from the detected one.")

    pos = {int(r): i for i, r in enumerate(raw)}
    free_after = np.zeros(len(t), bool)
    protected = np.zeros(len(t), bool)
    for ra, rb, _, _ in joins:
        free_after[pos[ra]] = True
        protected[pos[ra]] = protected[pos[rb]] = True

    k0 = int(k[0] + ((phase - k[0]) % bpb))          # first downbeat
    beat_pos = (k - k0) * mult                        # in grid beats from it
    if args.grid == "beat":
        cand = np.isclose(beat_pos, np.round(beat_pos))
    else:
        cand = np.isclose(np.mod(beat_pos, meter), 0) | np.isclose(np.mod(beat_pos, meter), meter)
    cand |= protected
    max_dev = args.max_stretch or (0.08 if args.grid == "beat" else 0.05)
    g0 = beat_pos * T
    keep, removed = clean_markers(g0, t, cand, max_dev, free_after, protected)

    anchor_bar = args.anchor_bar
    first = int(np.flatnonzero(keep)[0])
    item_pos = (anchor_bar - 1) * bar_len + g0[first] - t[first] * edge_ratio
    if item_pos < 0:
        add = math.ceil(-item_pos / bar_len)
        anchor_bar += add
        item_pos += add * bar_len
        log(f"  The intro before the first downbeat does not fit the count-in bar — "
            f"first downbeat moved to bar {anchor_bar}")
    anchor_time = (anchor_bar - 1) * bar_len
    g = anchor_time + g0

    def bar(x):
        return int(x // bar_len) + 1

    flags = []
    idx = np.flatnonzero(keep)
    ratio = np.diff(g[idx]) / np.diff(t[idx])
    r = ratio / np.median(ratio) - 1
    r[free_after[idx[:-1]]] = 0.0
    max_dev_seen = float(np.abs(r).max()) if len(r) else 0.0
    r[np.abs(r) * np.diff(g[idx]) < MIN_FLAG_S] = 0.0   # tiny shifts are just timing feel
    runs = []
    for j in np.flatnonzero(np.abs(r) > max_dev):   # nearby problem segments -> one flag
        if runs and j - runs[-1][1] <= 4:
            runs[-1][1] = j
        else:
            runs.append([j, j])
    for j, e in runs:
        w = np.abs(r[j:e + 1]).max()
        a, b = g[idx[j]], g[idx[e + 1]]
        flags.append((a, f"Check: heavy stretch, up to {w * 100:.0f}% (bars {bar(a)}-{bar(b)})"
                         " — tempo change or tracker error", "check"))
    for ra, rb, nn, est in joins:
        A, B = pos[ra], pos[rb]
        a, b = g[A], g[B]
        stretch = nn * a_fit / (t[B] - t[A]) - 1
        text = (f"Free section, bars {bar(a)}-{bar(b)}: no reliable beats, "
                f"stretched as one piece ({stretch * 100:+.1f}%)")
        if abs(nn - est) > 0.75:
            flags.append((a, text + f"; beat count unsure ({est:.1f} measured, {nn} used)", "check"))
        else:
            flags.append((a, text, "info"))
    if regions and regions[0][0] == 0:
        flags.append((g[idx[0]], f"Free intro before bar {bar(g[idx[0]])}: "
                                 "no reliable beats, kept at song tempo", "info"))
    if regions and regions[-1][1] == len(beats) - 1:
        flags.append((g[idx[-1]], f"Free outro after bar {bar(g[idx[-1]])}: "
                                  "no reliable beats, kept at song tempo", "info"))
    last_flag = -1e9
    for kd in off_k:
        x = anchor_time + (kd - k0) * mult * T
        if x - last_flag > 4 * bar_len:
            flags.append((x, f"Check: downbeat out of place (bar {bar(x)})"
                             " — edit splice, odd bar or tracker error", "check"))
            last_flag = x
    for kg, step in gaps:
        if step >= 3:
            x = anchor_time + (kg - k0) * mult * T
            flags.append((x, f"Break: {step - 1} beats with no anchor (bar {bar(x)})", "info"))
    flags.sort()

    last = int(idx[-1])
    end_proj = g[last] + (src_len - t[last]) * edge_ratio

    result = {
        "song": folder.name, "grid": args.grid,
        "bpm": bpm, "beats_per_bar": meter, "anchor_bar": anchor_bar,
        "bpm_detected": bpm_raw, "anchor_time": anchor_time, "item_pos": item_pos,
        "edge_ratio": edge_ratio,
        "markers": [(g[i], t[i]) for i in idx],
        "flags": flags,
    }
    write_lua(folder / OUT_FILE, result)
    write_json(folder / JSON_FILE, result)
    log(f"  Grid: {'beats' if args.grid == 'beat' else 'bars'}, markers: {len(idx)}, "
        f"glitches removed: {len(removed)}, max deviation {max_dev_seen * 100:.1f}%")
    log(f"  First downbeat -> bar {anchor_bar}; song ends at bar {bar(end_proj)}")
    n_check = sum(1 for f in flags if f[2] == "check")
    log(f"  Spots to check: {n_check}, notes: {len(flags) - n_check}")
    for x, txt, kind in flags:
        log(f"    {mmss(x)}  {txt}")
    log(f"  -> {OUT_FILE}, {JSON_FILE}")


def main():
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser(description="Analyze MVSep stems for REAPER")
    ap.add_argument("--version", action="version", version=f"stems2reaper {VERSION}")
    ap.add_argument("folders", nargs="+", help="song folders")
    ap.add_argument("--bpm", type=int, help="force the project BPM")
    ap.add_argument("--meter", type=int, help="beats per bar (default: from the tracker)")
    ap.add_argument("--grid", choices=["beat", "bar"], default="beat",
                    help="stretch markers on every beat or on downbeats only")
    ap.add_argument("--anchor-bar", type=int, default=2,
                    help="bar for the first downbeat (default 2)")
    ap.add_argument("--max-stretch", type=float,
                    help="segment deviation threshold (default 0.08 beat / 0.05 bar)")
    ap.add_argument("--max-spread", type=float, default=0.04,
                    help="local tempo spread accepted without asking")
    ap.add_argument("--beats", help="use beats from a .beats file instead of Beat This!")
    ap.add_argument("--retrack", action="store_true", help="ignore the beat cache")
    ap.add_argument("--model", default="final0", help="Beat This! model")
    ap.add_argument("--free", action="append", metavar="FROM-TO",
                    help="treat this part of the original as a free section, e.g. 2:44-3:26 "
                         "(repeatable)")
    ap.add_argument("--no-auto-free", action="store_true",
                    help="do not turn long runs without kick/snare into free sections "
                         "(double-time tracker bursts and --free ranges still are)")
    args = ap.parse_args()
    log(f"stems2reaper {VERSION}")
    if not (shutil.which("ffmpeg") and shutil.which("ffprobe")):
        sys.exit("ffmpeg/ffprobe not found on PATH (see docs/GUIDE.md).")
    done, skipped = 0, []
    for f in args.folders:
        folder = Path(f.strip().strip('"'))
        if not folder.is_dir():
            log(f"No such folder: {folder}")
            continue
        try:
            analyze(folder, args)
            done += 1
        except SkipSong as e:
            log(f"  Skipped: {e}")
            skipped.append((folder.name, str(e)))
        except Exception as e:      # a broken file or an odd song must not stop a batch
            log(f"  FAILED: {e!r}")
            skipped.append((folder.name, f"error: {e!r}"))
    if len(args.folders) > 1:
        log(f"\nAnalyzed {done}, skipped {len(skipped)}")
        for name, why in skipped:
            log(f"  {name}: {why}")


if __name__ == "__main__":
    main()
