-- lualib_resolve.lua — shared DaVinci Resolve scripting helpers for AutoBeeper's
-- Lua operation scripts (run via fuscript.exe, so they connect through
-- bmd.scriptapp("Resolve") rather than the WorkflowIntegration JS bridge).
local M = {}

function M.connect()
    local resolveObj = bmd.scriptapp("Resolve")
    if not resolveObj then return nil, "Could not connect to Resolve." end
    return resolveObj
end

function M.getTimeline(resolveObj)
    local pm      = resolveObj:GetProjectManager()
    local project = pm and pm:GetCurrentProject()
    local tl      = project and project:GetCurrentTimeline()
    if not tl then return nil, "No current timeline." end
    return tl
end

function M.getMediaPool(resolveObj)
    local pm      = resolveObj:GetProjectManager()
    local project = pm and pm:GetCurrentProject()
    local mp      = project and project:GetMediaPool()
    if not mp then return nil, "No media pool." end
    return mp
end

function M.getProject(resolveObj)
    local pm = resolveObj:GetProjectManager()
    local project = pm and pm:GetCurrentProject()
    if not project then return nil, "No current project." end
    return project
end

-- ranges = array of {s=, e=}; merges overlapping/adjacent ranges, sorted ascending.
function M.mergeRanges(ranges)
    if #ranges == 0 then return {} end
    local sorted = {}
    for i, r in ipairs(ranges) do sorted[i] = { s = r.s, e = r.e } end
    table.sort(sorted, function(a, b) return a.s < b.s end)
    local merged = { { s = sorted[1].s, e = sorted[1].e } }
    for i = 2, #sorted do
        local last = merged[#merged]
        if sorted[i].s <= last.e + 1 then
            last.e = math.max(last.e, sorted[i].e)
        else
            merged[#merged + 1] = { s = sorted[i].s, e = sorted[i].e }
        end
    end
    return merged
end

function M.invertRanges(dirty, totalStart, totalEnd)
    local merged = M.mergeRanges(dirty)
    local clean  = {}
    local cursor = totalStart
    for _, d in ipairs(merged) do
        if cursor < d.s then clean[#clean + 1] = { s = cursor, e = d.s - 1 } end
        cursor = d.e + 1
    end
    if cursor <= totalEnd then clean[#clean + 1] = { s = cursor, e = totalEnd } end
    local out = {}
    for i, seg in ipairs(clean) do
        out[i] = { startFrame = seg.s, endFrame = seg.e, clipName = string.format("Clean_Segment_%03d", i) }
    end
    return out
end

local ABBREV_SUFFIXES  = { s=true, es=true, ed=true, ing=true, er=true, ers=true, ["in"]=true, y=true, ly=true, ily=true }
local DOUBLED_SUFFIXES = { ting=true, ted=true, ter=true, ters=true, ty=true, dy=true }

function M.matchesAbbrev(clean, w)
    if clean:sub(1, #w) ~= w then return false end
    local rest = clean:sub(#w + 1)
    if ABBREV_SUFFIXES[rest] then return true end
    local last = w:sub(-1)
    if #rest > 0 and rest:sub(1, 1) == last and DOUBLED_SUFFIXES[rest:sub(2)] then return true end
    return false
end

-- Deletes a track. Used to remove scratch/temp tracks created during multi-
-- channel source extraction. Returns false (instead of erroring) if this
-- Resolve build doesn't support DeleteTrack — callers should fall back to
-- leaving the (by then empty) track in place.
function M.deleteTrack(tl, trackType, idx)
    if tl.DeleteTrack then
        local ok = pcall(function() tl:DeleteTrack(trackType, idx) end)
        if ok then return true end
    end
    return false
end

-- API method name varies across Resolve builds: docs show SetTrackEnable (no 'd'),
-- some builds expose SetTrackEnabled. Try both.
function M.setTrackEnable(tl, trackType, idx, enabled)
    for _, fn in ipairs({ "SetTrackEnable", "SetTrackEnabled" }) do
        if tl[fn] then
            local ok = pcall(function() tl[fn](tl, trackType, idx, enabled) end)
            if ok then return true end
        end
    end
    return false
end

-- Locks/unlocks a track. SetTrackEnable only controls mute/visibility — a
-- disabled-but-unlocked track is still editable, and CreateSubtitlesFromAudio
-- will still write new subtitles onto it. Locking is what actually prevents
-- Resolve from targeting that track for new content.
function M.setTrackLock(tl, trackType, idx, locked)
    if tl.SetTrackLock then
        local ok = pcall(function() tl:SetTrackLock(trackType, idx, locked) end)
        if ok then return true end
    end
    return false
end

-- Builds the integer-keyed autoCaptionSettings table (Lua tables keep integer
-- keys natively — this is the whole reason transcription runs through Lua/fuscript
-- instead of the WorkflowIntegration JS bridge, which stringifies all object keys).
function M.createSubtitles(resolveObj, tl, charLimit)
    local settings = {
        [resolveObj.SUBTITLE_CAPTION_PRESET] = resolveObj.AUTO_CAPTION_SUBTITLE_DEFAULT,
        [resolveObj.SUBTITLE_CHARS_PER_LINE] = charLimit,
        [resolveObj.SUBTITLE_LINE_BREAK]     = resolveObj.AUTO_CAPTION_LINE_SINGLE,
        [resolveObj.SUBTITLE_GAP]            = 0
    }
    -- CreateSubtitlesFromAudio triggers transcription asynchronously inside Resolve,
    -- so its own boolean return value is not reliable. Success here means the call
    -- itself didn't error, not that subtitles have finished generating.
    local ok = pcall(function() tl:CreateSubtitlesFromAudio(settings) end)
    return ok
end

-- Enables exactly one audio track and disables every other audio track.
-- audioTrackIdx == nil means "enable all" (used to restore the timeline after a
-- per-track transcription cycle finishes).
function M.setAudioTrackSolo(tl, audioTrackIdx)
    local audCount = tl:GetTrackCount("audio")
    for i = 1, audCount do
        local enable = (audioTrackIdx == nil) or (i == audioTrackIdx)
        M.setTrackEnable(tl, "audio", i, enable)
    end
    return true
end

return M
