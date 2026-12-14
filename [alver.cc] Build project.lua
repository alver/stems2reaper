-- [alver.cc] Build project.lua
-- Lays out MVSep stems in the current REAPER project, sets the tempo,
-- aligns all stems to the grid with one shared set of stretch markers and
-- adds a Click Source track (REAPER's metronome, follows the project tempo).
-- Reads analysis.lua written by analyze.py.
--
-- Run: Actions -> Show action list -> New action -> Load ReaScript... -> Run.
-- Everything is a single undo step.

----------------------------------------------------------------------------
-- Layout. Stems are relative to the song folder, without version and
-- extension: "drums/drums-kick" is drums/drums-kick_v4.mp3 (Organize-Stems.ps1
-- names) or an unversioned drums/drums-kick.mp3. When the folder holds
-- several MVSep versions, only the newest is laid out; wav > flac > mp3.
-- Each MVSep layout has a subset of these stems; missing ones are skipped.
-- fallback: used only when nothing else in its group was found (v1/v2
--           splits have no drum or vocal parts, so the full stem plays).
-- rest:     every audio file no entry took (your original track, older
--           versions, stems MVSep adds in future) goes here, muted.
----------------------------------------------------------------------------
local LAYOUT = {
  { folder = "DRUMS", color = {196, 92, 62}, tracks = {
      {"drums/drums-kick",    "Kick"},
      {"drums/drums-snare",   "Snare"},
      {"drums/drums-toms",    "Toms"},
      {"drums/drums-hh",      "HH"},
      {"drums/drums-ride",    "Ride"},
      {"drums/drums-crash",   "Crash"},
      {"drums/drums-cymbals", "Cym"},
      {"drums",               "Drums", fallback = true},
  }},
  { color = {70, 110, 200}, tracks = {
      {"bass", "Bass"},
  }},
  { folder = "MUSIC", color = {80, 160, 90}, tracks = {
      {"guitar",  "Gtr"},
      {"piano",   "Keys"},
      {"strings", "Str"},
      {"wind",    "Wind"},
      {"other",   "Other"},          -- v1-v3: everything not split out
  }},
  { folder = "VOX", color = {200, 160, 60}, tracks = {
      {"vocals/vocals-lead-v1", "Lead 1"},
      {"vocals/vocals-lead-v2", "Lead 2", mute = true},
      {"vocals/vocals-lead",    "Lead"},          -- v3
      {"vocals/vocals-back",    "BV"},
      {"vocals",                "Vox", fallback = true},
  }},
  { folder = "REF", color = {125, 125, 125}, collapse = true, rest = true, tracks = {
      {"drums",                      "Drums Σ",    mute = true},
      {"other-no-vocals-bass-drums", "Other Σ",    mute = true},
      {"vocals",                     "Vox Σ",      mute = true},
      {"instrum",                    "Instr Σ",    mute = true},
      {"back-instrum",               "Instr+BV Σ", mute = true},
  }},
}
local AUDIO = { wav = 1, flac = 2, mp3 = 3 }   -- preference order
local CLICK = { name = "Click", color = {230, 60, 60} }
local FLAG_COLOR  = { check = {255, 40, 40}, info = {255, 165, 0} }
local START_COLOR = {40, 120, 255}

----------------------------------------------------------------------------

local function native(rgb)
  return reaper.ColorToNative(rgb[1], rgb[2], rgb[3]) | 0x1000000
end

local SEP = "\\"

local function join(dir, rel)
  return dir .. SEP .. rel:gsub("/", SEP)
end

local function list(path, enum)
  enum(path, -1)                          -- re-read: files may have just been renamed
  local out, i = {}, 0
  while true do
    local name = enum(path, i)
    if not name then return out end
    out[#out + 1] = name
    i = i + 1
  end
end

-- Audio in the song folder and its subfolders. Returns the newest version's
-- stems by key ("drums/drums-kick"), the other files, and that version.
local function scan(dir)
  local files, top = {}, 0
  local function add(sub, name)
    local base, ext = name:match("^(.+)%.([^.]+)$")
    local rank = ext and AUDIO[ext:lower()]
    if not rank then return end
    local key, ver = base:match("^(.-)_v(%d+)$")
    key, ver = key or base, tonumber(ver) or 0
    files[#files + 1] = { key = sub and (sub .. "/" .. key) or key, ver = ver, rank = rank,
                          path = join(dir, sub and (sub .. "/" .. name) or name) }
    top = math.max(top, ver)
  end
  for _, f in ipairs(list(dir, reaper.EnumerateFiles)) do add(nil, f) end
  for _, d in ipairs(list(dir, reaper.EnumerateSubdirectories)) do
    for _, f in ipairs(list(join(dir, d), reaper.EnumerateFiles)) do add(d, f) end
  end
  local stems, rest = {}, {}
  for _, f in ipairs(files) do
    if f.ver < top then
      rest[#rest + 1] = f
    elseif not stems[f.key] or f.rank < stems[f.key].rank then
      stems[f.key] = f                    -- same stem as wav and mp3: the wav wins
    end
  end
  return stems, rest, top
end

local function new_track(name, rgb)
  local idx = reaper.CountTracks(0)
  reaper.InsertTrackAtIndex(idx, true)
  local tr = reaper.GetTrack(0, idx)
  reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", name, true)
  if rgb then reaper.SetMediaTrackInfo_Value(tr, "I_CUSTOMCOLOR", native(rgb)) end
  return tr
end

local function add_media(tr, path, pos)
  local src = reaper.PCM_Source_CreateFromFile(path)
  if not src then return nil end
  local item = reaper.AddMediaItemToTrack(tr)
  local take = reaper.AddTakeToMediaItem(item)
  reaper.SetMediaItemTake_Source(take, src)
  local len = reaper.GetMediaSourceLength(src)
  reaper.SetMediaItemInfo_Value(item, "D_POSITION", pos)
  reaper.SetMediaItemInfo_Value(item, "D_LENGTH", len)
  reaper.GetSetMediaItemTakeInfo_String(take, "P_NAME", path:match("([^\\/]+)$"), true)
  return item, take, len
end

-- The same warp map on every stem: {project time, source time} pairs.
local function apply_warp(item, take, srclen, A)
  reaper.SetMediaItemTakeInfo_Value(take, "B_PPITCH", 1)   -- preserve pitch
  -- explicit anchor at the start: the intro before the first beat runs at the
  -- song-wide ratio (analyze.py sets item_pos for that)
  reaper.SetTakeStretchMarker(take, -1, 0, 0)
  local last
  for _, m in ipairs(A.markers) do
    if m[2] <= srclen then
      reaper.SetTakeStretchMarker(take, -1, m[1] - A.item_pos, m[2])
      last = m
    end
  end
  if last then
    -- explicit anchor at the end: the tail after the last beat runs at the song-wide
    -- ratio (same as the intro before the first beat)
    local len = (last[1] - A.item_pos) + (srclen - last[2]) * (A.edge_ratio or 1)
    reaper.SetMediaItemInfo_Value(item, "D_LENGTH", len)
    reaper.SetTakeStretchMarker(take, -1, len, srclen)
    return len
  end
  return reaper.GetMediaItemInfo_Value(item, "D_LENGTH")
end

-- Click Source via the native action: it inserts onto the selected track over
-- the time selection. The new item is found by diffing items before/after.
local function add_click_track(len)
  reaper.InsertTrackAtIndex(0, true)
  local tr = reaper.GetTrack(0, 0)
  reaper.GetSetMediaTrackInfo_String(tr, "P_NAME", CLICK.name, true)
  reaper.SetMediaTrackInfo_Value(tr, "I_CUSTOMCOLOR", native(CLICK.color))

  local before = {}
  for i = 0, reaper.CountMediaItems(0) - 1 do
    before[tostring(reaper.GetMediaItem(0, i))] = true
  end
  local ts_start, ts_end = reaper.GetSet_LoopTimeRange(false, false, 0, 0, false)
  reaper.SetOnlyTrackSelected(tr)
  reaper.GetSet_LoopTimeRange(true, false, 0, len, false)
  reaper.SetEditCurPos(0, false, false)
  reaper.Main_OnCommand(40013, 0)                    -- Insert click source
  reaper.GetSet_LoopTimeRange(true, false, ts_start, ts_end, false)

  for i = 0, reaper.CountMediaItems(0) - 1 do
    local item = reaper.GetMediaItem(0, i)
    if not before[tostring(item)] then
      if reaper.GetMediaItem_Track(item) ~= tr then
        reaper.MoveMediaItemToTrack(item, tr)
      end
      reaper.SetMediaItemInfo_Value(item, "D_POSITION", 0)
      reaper.SetMediaItemInfo_Value(item, "D_LENGTH", len)
      return true
    end
  end
  return false
end

----------------------------------------------------------------------------

local function main()
  local ok, path = reaper.GetUserFileNameForRead("", "Select analysis.lua in the song folder", "lua")
  if not ok then return end
  local dir = path:match("^(.*)[\\/][^\\/]+$")
  SEP = path:find("\\", 1, true) and "\\" or "/"

  local loaded, A = pcall(dofile, path)
  if not loaded or type(A) ~= "table" or not A.markers then
    reaper.ShowMessageBox("Could not read " .. path .. "\n\n" .. tostring(A),
      "Stems", 0)
    return
  end

  if reaper.CountTracks(0) > 0 then
    if reaper.ShowMessageBox("The project already has tracks. Add to them?",
        "Stems", 4) ~= 6 then return end
  end

  reaper.Undo_BeginBlock()
  reaper.PreventUIRefresh(1)

  -- Tempo and meter: a single marker at the project start
  for i = reaper.CountTempoTimeSigMarkers(0) - 1, 0, -1 do
    reaper.DeleteTempoTimeSigMarker(0, i)
  end
  reaper.SetCurrentBPM(0, A.bpm, false)
  reaper.SetTempoTimeSigMarker(0, -1, 0, -1, -1, A.bpm, A.beats_per_bar, 4, false)
  reaper.UpdateTimeline()

  local stems, rest, top = scan(dir)
  local used, extra = {}, {}
  local n_tracks, song_end = 0, 0
  for _, group in ipairs(LAYOUT) do
    local found = {}
    for _, t in ipairs(group.tracks) do
      local s = stems[t[1]]
      if s and not used[t[1]] and not (t.fallback and #found > 0) then
        found[#found + 1] = {p = s.path, name = t[2], mute = t.mute}
        used[t[1]] = true
      end
    end
    if group.rest then
      for key, s in pairs(stems) do
        if not used[key] then rest[#rest + 1] = s end
      end
      table.sort(rest, function(a, b) return a.path < b.path end)
      for _, s in ipairs(rest) do
        local name = s.path:match("([^\\/]+)%.[^.]+$")
        found[#found + 1] = {p = s.path, name = name, mute = true}
        extra[#extra + 1] = name
      end
    end
    if #found > 0 then
      local parent
      if group.folder then
        parent = new_track(group.folder, group.color)
        reaper.SetMediaTrackInfo_Value(parent, "I_FOLDERDEPTH", 1)
        if group.collapse then
          reaper.SetMediaTrackInfo_Value(parent, "I_FOLDERCOMPACT", 2)
        end
      end
      local tr
      for _, f in ipairs(found) do
        tr = new_track(f.name, group.color)
        if f.mute then reaper.SetMediaTrackInfo_Value(tr, "B_MUTE", 1) end
        local item, take, len = add_media(tr, f.p, A.item_pos)
        if item then
          song_end = math.max(song_end, A.item_pos + apply_warp(item, take, len, A))
        end
        n_tracks = n_tracks + 1
      end
      if parent then reaper.SetMediaTrackInfo_Value(tr, "I_FOLDERDEPTH", -1) end
    end
  end

  local click_ok = add_click_track(song_end)

  -- Markers: song start and the spots worth checking by ear
  reaper.AddProjectMarker2(0, false, A.anchor_time, 0, "Start", -1, native(START_COLOR))
  local n_check = 0
  for _, f in ipairs(A.flags or {}) do
    local kind = f[3] or "check"
    if kind == "check" then n_check = n_check + 1 end
    reaper.AddProjectMarker2(0, false, f[1], 0, f[2], -1,
      native(FLAG_COLOR[kind] or FLAG_COLOR.check))
  end

  reaper.PreventUIRefresh(-1)
  reaper.TrackList_AdjustWindows(false)
  reaper.UpdateArrange()
  reaper.Main_OnCommand(40047, 0)          -- Peaks: Build any missing peaks
  reaper.Undo_EndBlock("Stems: " .. (A.song or "song"), -1)

  local msg = string.format(
    "%s\n\nStems: %s\nBPM: %d (detected %.2f), %d/4\nGrid: %s, stretch markers: %d\n" ..
    "Stem tracks: %d\nFirst downbeat: bar %d\nSpots to check: %d (red markers)\n" ..
    "Notes: %d (orange markers)",
    A.song or "", top > 0 and ("MVSep v" .. top) or "unversioned names",
    A.bpm, A.bpm_detected or 0, A.beats_per_bar,
    A.grid == "bar" and "bars" or "beats", #A.markers,
    n_tracks, A.anchor_bar, n_check, #(A.flags or {}) - n_check)
  if not click_ok then
    msg = msg .. "\n\nCould not insert Click Source — add it manually on the Click track."
  end
  if #extra > 0 then
    msg = msg .. "\n\nOther audio, muted in REF:\n" .. table.concat(extra, "\n")
  end
  reaper.ShowMessageBox(msg, "Stems", 0)
end

main()
