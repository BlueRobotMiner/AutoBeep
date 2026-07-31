-- transcribe_vertical.lua — Vertical (word-by-word) transcription preset: 8 chars/line.
-- Run via fuscript.exe as: fuscript.exe transcribe_vertical.lua <argsPath> <resultPath>
-- args (JSON, all optional): { audioTrackIdx: int, prevSubTrackIdx: int }
--
-- For per-track transcription, isolating the audio track, disabling the previous
-- subtitle track, and triggering transcription all happen in THIS ONE fuscript
-- process — not as separate WorkflowIntegration JS calls interleaved with this
-- one. Switching connection mechanisms (WorkflowIntegration JS <-> fuscript)
-- back-to-back, multiple times per track, was hanging Resolve's scripting engine;
-- doing all three steps inside a single fuscript invocation per track avoids that.
-- When audioTrackIdx is given, targetSubTrackIdx (the just-AddTrack'd subtitle
-- track) is reported so the renderer can poll that SPECIFIC track for actual
-- clips, rather than comparing subtitle track counts — the count already goes
-- up the moment AddTrack runs, before transcription has written anything, so a
-- count-based check could report "done" before any subtitles actually exist.
-- For the whole-timeline case (no audioTrackIdx), Resolve creates its own new
-- subtitle track automatically and we don't know its index in advance, so
-- subCountBefore is reported instead for count-based detection there.
-- Either way CreateSubtitlesFromAudio triggers transcription asynchronously, so
-- the renderer still must poll after this script exits to know when it's done.

local function scriptDir()
    local src = debug.getinfo(1, "S").source
    if src:sub(1, 1) == "@" then src = src:sub(2) end
    src = src:gsub("\\", "/")
    return src:match("^(.*/)") or "./"
end
local DIR  = scriptDir()
local json = dofile(DIR .. "lualib_json.lua")
local op   = dofile(DIR .. "lualib_op.lua")
local lib  = dofile(DIR .. "lualib_resolve.lua")

local args, resultPath = op.readArgs(json)

local resolveObj, err = lib.connect()
if not resolveObj then op.finish(json, resultPath, { success = false, error = err }) end

local tl, tlErr = lib.getTimeline(resolveObj)
if not tl then op.finish(json, resultPath, { success = false, error = tlErr }) end

local subCountBefore   = tl:GetTrackCount("subtitle")
local targetSubTrackIdx = nil

if args.audioTrackIdx then
    lib.setAudioTrackSolo(tl, args.audioTrackIdx)
    if args.prevSubTrackIdx then
        -- Disabling alone doesn't stop Resolve from writing new subtitles onto
        -- this track — disable only affects mute/visibility. Locking is what
        -- actually keeps CreateSubtitlesFromAudio from targeting it.
        lib.setTrackEnable(tl, "subtitle", args.prevSubTrackIdx, false)
        lib.setTrackLock(tl, "subtitle", args.prevSubTrackIdx, true)
    end
    -- Explicitly create a fresh subtitle track for this audio track's
    -- transcription so the new subtitles land on a known, dedicated track —
    -- not wherever Resolve considers "active" when multiple subtitle tracks
    -- already exist.
    pcall(function() tl:AddTrack("subtitle") end)
    targetSubTrackIdx = tl:GetTrackCount("subtitle")
end

local ok = lib.createSubtitles(resolveObj, tl, 8)
op.finish(json, resultPath, { success = ok, subCountBefore = subCountBefore, targetSubTrackIdx = targetSubTrackIdx })
