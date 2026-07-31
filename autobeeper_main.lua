-- autobeeper_main.lua — all AutoBeeper Resolve operations except transcription
-- (transcription lives in transcribe_vertical.lua / transcribe_horizontal.lua,
-- since those are the two presets the "Apply Settings" buttons pick between).
--
-- Run via fuscript.exe as: fuscript.exe autobeeper_main.lua <argsPath> <resultPath>
-- args (JSON) always include an "action" field:
--   action = "bleepInPlace"          { audioTrackIdx, dirtyRanges:[{s,e}],
--                                       sourceChannelIdx, totalSourceChannels }
--   action = "scanSubtitleTrack"     { trackIdx, wordList, includeAbbreviations }
--   action = "extractCleanAudio"     { cleanSegments:[{startFrame,endFrame}] }
--   action = "disableSubtitleTracks" { trackIndices:[int] }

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

local function finish(t) op.finish(json, resultPath, t) end

local resolveObj, connErr = lib.connect()
if not resolveObj then finish({ success = false, error = connErr }) end

local tl, tlErr = lib.getTimeline(resolveObj)
if not tl then finish({ success = false, error = tlErr }) end

local action = args.action

-- ── bleepInPlace ─────────────────────────────────────────────────────────────
-- Cuts each dirty (curse-word) range out of an audio track without ripple delete,
-- leaving a silent gap where each word was.
--   1. GetMediaPoolItem() to keep a reference to the source clip
--   2. DeleteClips({item}, false) for EVERY dirty clip on this track first
--   3. ONE batched mediaPool:AppendToTimeline(clipInfoArray) call reconstructs
--      every clean segment across the whole track at once, instead of one call
--      per segment — closer to how Resolve documents rebuilding a track, and
--      avoids whatever per-call state drift repeated individual appends had.
local function doBleepInPlace()
    local mediaPool, mpErr = lib.getMediaPool(resolveObj)
    if not mediaPool then finish({ success = false, error = mpErr }) end

    local audioTrackIdx      = args.audioTrackIdx
    local dirtyRanges         = args.dirtyRanges or {}
    -- Optional: when the audio on this track actually came from a multi-channel
    -- source clip (e.g. a 4-channel recording where we only want channel 2 on
    -- this timeline track), sourceChannelIdx (1-based) says which channel
    -- belongs here and totalSourceChannels says how many channels the source
    -- has in total. See the scratch-track extraction in Pass 2 below for why
    -- this is needed at all.
    local sourceChannelIdx    = args.sourceChannelIdx
    local totalSourceChannels = args.totalSourceChannels or 1

    -- Timeline:GetStartFrame() is the documented, authoritative frame number at
    -- the start of the timeline — same frame-of-reference basis as
    -- TimelineItem:GetStart(). Manually parsing GetStartTimecode() and converting
    -- via fps was introducing precision drift (fps rounding, string parsing)
    -- that caused clips to land at the wrong position.
    local offset = tl:GetStartFrame()

    local items = tl:GetItemListInTrack("audio", audioTrackIdx)
    if not items or #items == 0 then
        finish({ success = false, error = "No audio clips found on Audio Track " .. tostring(audioTrackIdx) .. "." })
    end

    -- Capture every clip's position/source info BEFORE any DeleteClips/
    -- AppendToTimeline call runs. `items` is a snapshot taken once, up front —
    -- deleting and re-inserting clips on this same track mid-loop can stale-out
    -- the position data (or the item references themselves) for clips later in
    -- this same snapshot, corrupting their GetStart()/GetDuration() results.
    -- Reading everything first means nothing below this point calls a method on
    -- `item` again except the one DeleteClips for that specific clip.
    local clipInfos = {}
    for _, item in ipairs(items) do
        local iTlS = item:GetStart()
        local iTlE = iTlS + item:GetDuration() - 1
        local gokSrc, srcClip = pcall(function() return item:GetMediaPoolItem() end)
        -- GetSourceStartFrame() is the documented method for "the start frame
        -- position of the media pool clip in the timeline clip" — i.e. exactly
        -- the source-media frame that corresponds to this clip's timeline start.
        -- More reliable than inferring it from GetLeftOffset().
        local sourceStart = 0
        local sok, sval = pcall(function() return item:GetSourceStartFrame() end)
        if sok and sval then sourceStart = sval end
        clipInfos[#clipInfos + 1] = {
            item = item, iTlS = iTlS, iTlE = iTlE,
            srcClip = (gokSrc and srcClip) or nil, sourceStart = sourceStart
        }
    end

    -- Round to integer — AppendToTimeline can fail silently if given float frame
    -- values, and frame math above (offset subtraction, etc.) should already be
    -- integral, but round explicitly here as the final safety net before the API
    -- call rather than relying on every upstream computation staying exact.
    local function rnd(x) return math.floor(x + 0.5) end

    local errors = {}
    local diagnostics = {}
    local batch = {}          -- accumulated clipInfo dicts across the WHOLE track
    local processedCount = 0

    -- Pass 1: delete every dirty clip and accumulate its clean parts into the
    -- shared batch array. Nothing is appended yet.
    for _, info in ipairs(clipInfos) do
        local item, iTlS, iTlE, srcClip, sourceStart = info.item, info.iTlS, info.iTlE, info.srcClip, info.sourceStart

        local overlapping = {}
        for _, r in ipairs(dirtyRanges) do
            local s = math.max(r.s + offset, iTlS)
            local e = math.min(r.e + offset, iTlE)
            if s <= e then overlapping[#overlapping + 1] = { s = s, e = e } end
        end

        if #overlapping > 0 then
            if not srcClip then
                errors[#errors + 1] = "Cannot get source clip for audio item starting at frame " .. iTlS .. " — skipping."
            else
                local merged = lib.mergeRanges(overlapping)
                local cleanParts = {}
                local cur = iTlS
                for _, d in ipairs(merged) do
                    if cur <= d.s - 1 then cleanParts[#cleanParts + 1] = { s = cur, e = d.s - 1 } end
                    cur = d.e + 1
                end
                if cur <= iTlE then cleanParts[#cleanParts + 1] = { s = cur, e = iTlE } end

                if #cleanParts == 0 then
                    errors[#errors + 1] = "Audio Track " .. audioTrackIdx .. ": clip at frame " .. iTlS .. "-" .. iTlE ..
                        " (" .. (iTlE - iTlS + 1) .. " frames) is entirely flagged dirty — deleting with nothing to re-insert." ..
                        " If this is unexpected, check that this audio track is paired with the correct subtitle track."
                end

                local delOk = pcall(function() tl:DeleteClips({ item }, false) end)
                if not delOk then
                    errors[#errors + 1] = "DeleteClips failed at frame " .. iTlS
                else
                    processedCount = processedCount + 1
                    for _, p in ipairs(cleanParts) do
                        -- AppendToTimeline's recordFrame is relative to the timeline's own
                        -- start (frame 0 = Timeline:GetStartFrame()), while p.s is absolute
                        -- (same basis as TimelineItem:GetStart()).
                        batch[#batch + 1] = {
                            mediaPoolItem = srcClip,
                            startFrame    = rnd(sourceStart + (p.s - iTlS)),
                            endFrame      = rnd(sourceStart + (p.e - iTlS)),
                            mediaType     = 2,
                            trackIndex    = audioTrackIdx,
                            recordFrame   = rnd(p.s - offset)
                        }
                    end
                end
            end
        end
    end

    -- Verifies one batch of appended clipInfos against what Resolve actually did,
    -- shared by both the direct-append and scratch-track-relocation paths below.
    local function verifyAppended(batchArr, appendedArr, labelPrefix)
        for i, ci in ipairs(batchArr) do
            local appendedItem = appendedArr and appendedArr[i]
            local actualStart, actualSrcStart, actualSrcEnd = "?", "?", "?"
            if appendedItem then
                local gok, gval = pcall(function() return appendedItem:GetStart() end)
                if gok then actualStart = gval end
                local ssok, ssval = pcall(function() return appendedItem:GetSourceStartFrame() end)
                if ssok then actualSrcStart = ssval end
                local seok, seval = pcall(function() return appendedItem:GetSourceEndFrame() end)
                if seok then actualSrcEnd = seval end
            end

            local onTargetTrack = false
            local rok, recheck = pcall(function() return tl:GetItemListInTrack("audio", ci.trackIndex) end)
            if rok and recheck then
                for _, ri in ipairs(recheck) do
                    local rgok, rgval = pcall(function() return ri:GetStart() end)
                    if rgok and rgval == ci.recordFrame then
                        onTargetTrack = true
                        break
                    end
                end
            end

            local nok, srcName = pcall(function() return ci.mediaPoolItem:GetName() end)
            local fdOk, fileDur = pcall(function() return ci.mediaPoolItem:GetClipProperty("Duration") end)

            diagnostics[#diagnostics + 1] = labelPrefix .. "src=" .. (nok and srcName or "?") ..
                " requestedRecordFrame=" .. ci.recordFrame .. " actualStart=" .. tostring(actualStart) ..
                " posMatch=" .. tostring(actualStart == ci.recordFrame) ..
                " requestedSrc=" .. ci.startFrame .. "-" .. ci.endFrame ..
                " actualSrc=" .. tostring(actualSrcStart) .. "-" .. tostring(actualSrcEnd) ..
                " srcMatch=" .. tostring(actualSrcStart == ci.startFrame and actualSrcEnd == ci.endFrame) ..
                " onTargetTrack(A" .. ci.trackIndex .. ")=" .. tostring(onTargetTrack) ..
                " srcFileDuration=" .. tostring(fdOk and fileDur or "?")
        end
    end

    local bleepedCount = 0
    local needsChannelRemap = sourceChannelIdx ~= nil and totalSourceChannels > 1

    if #batch > 0 and not needsChannelRemap then
        -- Pass 2 (single-channel source): one call reconstructs the entire
        -- track's clean content.
        local appendOk, appended = pcall(function() return mediaPool:AppendToTimeline(batch) end)
        if not appendOk then
            errors[#errors + 1] = "Batched AppendToTimeline failed: " .. tostring(appended)
        else
            bleepedCount = processedCount
            verifyAppended(batch, appended, "")
        end

    elseif #batch > 0 and needsChannelRemap then
        -- Pass 2 (multi-channel source): AppendToTimeline has no sourceTrackIndex
        -- key, so appending a multi-channel mediaPoolItem at trackIndex N always
        -- spreads ALL of its channels across tracks N..N+totalSourceChannels-1,
        -- overwriting whatever else is on those tracks. To land only ONE channel
        -- on audioTrackIdx without touching its neighbors:
        --   1. Add disposable scratch tracks at the bottom of the timeline.
        --   2. Append the full multi-channel batch at the FIRST scratch track —
        --      the spread is now harmless because nothing else lives down there.
        --   3. Delete the channels we don't want (every scratch track except the
        --      one our wanted channel landed on).
        --   4. Re-append the surviving channel's clips — now single-channel,
        --      since each came from one already-placed TimelineItem rather than
        --      the original multi-channel master — onto the real destination.
        --   5. Delete the scratch tracks (or leave them empty if DeleteTrack
        --      isn't supported in this Resolve build).
        local origAudCount = tl:GetTrackCount("audio")
        local scratchBase  = origAudCount + 1

        for _ = 1, totalSourceChannels do
            pcall(function() tl:AddTrack("audio") end)
        end

        local scratchBatch = {}
        for i, ci in ipairs(batch) do
            scratchBatch[i] = {
                mediaPoolItem = ci.mediaPoolItem,
                startFrame    = ci.startFrame,
                endFrame      = ci.endFrame,
                mediaType     = ci.mediaType,
                trackIndex    = scratchBase,
                recordFrame   = ci.recordFrame
            }
        end

        local scratchOk, scratchAppended = pcall(function() return mediaPool:AppendToTimeline(scratchBatch) end)
        if not scratchOk then
            errors[#errors + 1] = "Scratch AppendToTimeline failed: " .. tostring(scratchAppended)
        else
            local wantedScratchTrack = scratchBase + sourceChannelIdx - 1
            for i = 0, totalSourceChannels - 1 do
                local t = scratchBase + i
                if t ~= wantedScratchTrack then
                    local jok, junk = pcall(function() return tl:GetItemListInTrack("audio", t) end)
                    if jok and junk and #junk > 0 then
                        pcall(function() tl:DeleteClips(junk, false) end)
                    end
                end
            end

            local sok2, survivors = pcall(function() return tl:GetItemListInTrack("audio", wantedScratchTrack) end)
            local moveBatch = {}
            if sok2 and survivors then
                for _, sItem in ipairs(survivors) do
                    local mgOk, mSrc   = pcall(function() return sItem:GetMediaPoolItem() end)
                    local ssOk, mStart = pcall(function() return sItem:GetSourceStartFrame() end)
                    local seOk, mEnd   = pcall(function() return sItem:GetSourceEndFrame() end)
                    local gsOk, mRec   = pcall(function() return sItem:GetStart() end)
                    if mgOk and mSrc and ssOk and seOk and gsOk then
                        moveBatch[#moveBatch + 1] = {
                            mediaPoolItem = mSrc,
                            startFrame    = rnd(mStart),
                            endFrame      = rnd(mEnd),
                            mediaType     = 2,
                            trackIndex    = audioTrackIdx,
                            recordFrame   = rnd(mRec - offset)
                        }
                    else
                        errors[#errors + 1] = "Could not read back scratch clip for relocation to Audio Track " .. audioTrackIdx .. "."
                    end
                end
                pcall(function() tl:DeleteClips(survivors, false) end)
            end

            if #moveBatch > 0 then
                local moveOk, moved = pcall(function() return mediaPool:AppendToTimeline(moveBatch) end)
                if not moveOk then
                    errors[#errors + 1] = "Relocation AppendToTimeline failed: " .. tostring(moved)
                else
                    bleepedCount = processedCount
                    verifyAppended(moveBatch, moved, "relocated-ch" .. sourceChannelIdx .. " ")
                end
            end

            -- Cleanup: delete scratch tracks highest-index first, so removing one
            -- doesn't shift the index of the ones still waiting to be removed.
            for i = totalSourceChannels, 1, -1 do
                lib.deleteTrack(tl, "audio", scratchBase + i - 1)
            end
        end
    end

    finish({ success = true, bleepedCount = bleepedCount, totalRanges = #dirtyRanges, errors = errors, diagnostics = diagnostics })
end

-- ── scanSubtitleTrack ────────────────────────────────────────────────────────
-- Reads subtitle clips on a track, locates every curse word frame-by-frame
-- (dividing each clip's duration equally across its words), inverts the dirty
-- ranges, and returns clean segments ready for subclip creation.
local function doScanSubtitleTrack()
    local trackIdx              = args.trackIdx
    local wordListStr           = args.wordList or ""
    local includeAbbreviations  = args.includeAbbreviations or false

    local fps    = tonumber(tl:GetSetting("timelineFrameRate"))
    -- Timeline:GetStartFrame() is the documented, authoritative frame number at
    -- the start of the timeline — same frame-of-reference basis as
    -- TimelineItem:GetStart(). Manually parsing GetStartTimecode() and converting
    -- via fps was introducing precision drift that caused mispositioned ranges.
    local offset = tl:GetStartFrame()

    local clips = tl:GetItemListInTrack("subtitle", trackIdx)
    if not clips or #clips == 0 then
        finish({ success = false, error = "No subtitle clips on track " .. tostring(trackIdx) .. ". Run AI Transcribe first." })
    end

    local words = {}
    for w in wordListStr:gmatch("[^,]+") do
        local trimmed = w:match("^%s*(.-)%s*$"):lower()
        if #trimmed > 0 then words[#words + 1] = trimmed end
    end

    local dirtyRanges  = {}
    local flaggedWords = {}
    -- Bound clean-segment detection to the FULL timeline range, not just the span
    -- between the first and last subtitle clip. If subtitles only cover part of
    -- the video (e.g. the middle), any audio before the first subtitle or after
    -- the last one would otherwise never be considered at all — not flagged
    -- dirty, just never evaluated — and would silently drop out of "Build Clean
    -- Timeline". Unsubtitled audio should default to clean, not be excluded.
    local totalStart = 0
    local totalEnd   = tl:GetEndFrame() - tl:GetStartFrame()

    for _, clip in ipairs(clips) do
        local text      = clip:GetName()
        local clipStart = clip:GetStart()
        local clipDur   = clip:GetDuration()

        local relStart = clipStart - offset
        local relEnd   = clipStart + clipDur - 1 - offset

        local clipWords = {}
        for w in text:gmatch("%S+") do clipWords[#clipWords + 1] = w end

        if #clipWords > 0 then
            local framesPerWord = clipDur / #clipWords
            for i, rawWord in ipairs(clipWords) do
                local clean = rawWord:lower():gsub("[^a-z0-9]", "")
                local isDirty = false
                for _, w in ipairs(words) do
                    if clean == w or (includeAbbreviations and lib.matchesAbbrev(clean, w)) then
                        isDirty = true
                        break
                    end
                end

                if isDirty then
                    local wordStart = clipStart + math.floor((i - 1) * framesPerWord) - offset
                    local wordEnd   = clipStart + math.floor(i * framesPerWord) - 1 - offset
                    local leadPad = math.floor(fps * 0.30 + 0.5)
                    local tailPad = math.floor(fps * 0.08 + 0.5)
                    local padS = math.max(relStart, wordStart - leadPad)
                    local padE = math.min(relEnd,   wordEnd   + tailPad)
                    dirtyRanges[#dirtyRanges + 1]   = { s = padS, e = padE }
                    flaggedWords[#flaggedWords + 1] = { word = rawWord, startFrame = padS, endFrame = padE }
                end
            end
        end
    end

    local cleanSegs = lib.invertRanges(dirtyRanges, totalStart, totalEnd)

    finish({
        success      = true,
        clipCount    = #clips,
        flaggedWords = flaggedWords,
        cleanSegs    = cleanSegs,
        fps          = fps,
        totalStart   = totalStart,
        totalEnd     = totalEnd
    })
end

-- ── extractCleanAudio ────────────────────────────────────────────────────────
-- Builds a new "Clean Audio Cuts" timeline containing every clean segment
-- placed sequentially, sourced from the selected master clip in the Media Pool.
local function doExtractCleanAudio()
    local cleanSegments = args.cleanSegments or {}
    if #cleanSegments == 0 then finish({ success = false, error = "No clean segments provided." }) end

    local mediaPool, mpErr = lib.getMediaPool(resolveObj)
    if not mediaPool then finish({ success = false, error = mpErr }) end

    local project, projErr = lib.getProject(resolveObj)
    if not project then finish({ success = false, error = projErr }) end

    local rootFolder = mediaPool:GetRootFolder()
    if not rootFolder then finish({ success = false, error = "Cannot access Media Pool root folder." }) end

    local masterClip = nil
    local okSel, sel = pcall(function() return mediaPool:GetSelectedClips() end)
    if okSel and sel and #sel > 0 then
        masterClip = sel[1]
    else
        local clips = rootFolder:GetClipList()
        if clips and #clips > 0 then masterClip = clips[1] end
    end
    if not masterClip then
        finish({ success = false, error = "No clip found in Media Pool. Select your source audio clip first." })
    end

    local cleanTimeline = mediaPool:CreateEmptyTimeline("Clean Audio Cuts")
    if not cleanTimeline then
        finish({ success = false, error = 'CreateEmptyTimeline returned null. A timeline named "Clean Audio Cuts" may already exist — rename or delete it first.' })
    end
    project:SetCurrentTimeline(cleanTimeline)

    local cursor = 0
    local clipInfos = {}
    for i, seg in ipairs(cleanSegments) do
        local duration = seg.endFrame - seg.startFrame
        clipInfos[i] = {
            mediaPoolItem = masterClip,
            startFrame    = seg.startFrame,
            endFrame      = seg.endFrame,
            mediaType     = 2,
            trackIndex    = 1,
            recordFrame   = cursor
        }
        cursor = cursor + duration
    end

    local appended     = mediaPool:AppendToTimeline(clipInfos)
    local successCount = appended and #appended or 0
    local failCount    = #cleanSegments - successCount

    finish({
        success      = true,
        successCount = successCount,
        failCount    = failCount,
        errors       = failCount > 0 and { failCount .. " segment(s) failed to append to timeline." } or {}
    })
end

-- ── Dispatch ──────────────────────────────────────────────────────────────────
-- Note: simple track-enable operations (muting audio tracks, disabling subtitle
-- tracks) are NOT actions here — they're called directly via WorkflowIntegration
-- JS in main.js. They take no integer-keyed settings dict, so there's no reason
-- to pay for a fuscript.exe subprocess spawn, and doing so in the per-track
-- transcribe loop risked contending with Resolve's scripting engine while it was
-- still busy from the previous track's transcription, causing the loop to hang.
if action == "bleepInPlace" then
    doBleepInPlace()
elseif action == "scanSubtitleTrack" then
    doScanSubtitleTrack()
elseif action == "extractCleanAudio" then
    doExtractCleanAudio()
else
    finish({ success = false, error = "Unknown action: " .. tostring(action) })
end
