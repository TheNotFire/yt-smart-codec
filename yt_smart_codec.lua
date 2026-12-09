-- ~/.config/mpv/scripts/yt_smart_codec.lua
-- Smart YouTube video codec selector for mpv (runs right after ytdl_hook).
-- Excludes YouTube Super Resolution (AI-upscaled / -sr) formats when clean ones exist.
-- At every resolution tier, picks AV1 over VP9 only when both have exact filesize
-- and AV1 >= av1_vs_vp9_min_ratio * VP9 (otherwise defaults to VP9).

local utils = require 'mp.utils'
local msg = require 'mp.msg'
local options = require 'mp.options'

local o = {
    av1_vs_vp9_min_ratio = 0.90, -- Pick AV1 if exact filesize >= 90% of VP9
    max_res = 0,                 -- Max video resolution (0 = unlimited, or obeys height<=N in ytdl-format)
    min_av1_res = 0,             -- Optional: disallow AV1 below this tier (0 = all resolutions)
    max_av1_res = 0,             -- Optional: disallow AV1 above this tier (0 = all resolutions; set 1440 to keep 4K on NVDEC VP9)
    prefer_sdr = false,          -- Set yes to prefer SDR over HDR
    osd_notify = false,          -- Show selection on OSD when playback starts
}
options.read_options(o, "yt_smart_codec")

local pending_osd = nil
local startup_ytdl_format = mp.get_property("options/ytdl-format", "")

local function codec_family(vcodec)
    local v = (vcodec or ""):lower()
    if v:find("^av01") or v:find("av1", 1, true) then
        return "av1"
    elseif v:find("^vp9") or v:find("^vp09") then
        return "vp9"
    elseif v:find("^avc") or v:find("h264", 1, true) then
        return "h264"
    end
    return "other"
end

local function is_ai_upscaled(f)
    local note = (f.format_note or ""):lower()
    local fid = tostring(f.format_id or ""):lower()
    return note:find("ai-upscaled", 1, true) ~= nil
        or fid:find("-sr", 1, true) ~= nil
end

local function parse_res_tier(f, short_side)
    local note_res = tonumber((f.format_note or ""):match("(%d+)p"))
    if note_res and note_res > 0 then
        return note_res
    end
    return short_side
end

local function av1_allowed(res)
    local min_r = tonumber(o.min_av1_res) or 0
    local max_r = tonumber(o.max_av1_res) or 0
    if min_r > 0 and res < min_r then return false end
    if max_r > 0 and res > max_r then return false end
    return true
end

local function av1_range_desc()
    local min_r = tonumber(o.min_av1_res) or 0
    local max_r = tonumber(o.max_av1_res) or 0
    if min_r > 0 and max_r > 0 then
        return string.format("%d-%dp", min_r, max_r)
    elseif max_r > 0 then
        return string.format("<=%dp", max_r)
    elseif min_r > 0 then
        return string.format(">=%dp", min_r)
    end
    return "all"
end

local function hdr_rank(dynamic_range)
    local dr = (dynamic_range or "SDR"):upper()
    if o.prefer_sdr then
        if dr == "SDR" or dr == "" then return 3 end
        if dr:find("DV", 1, true) then return 1 end
        return 2
    else
        if dr:find("DV", 1, true) then return 1 end
        if dr ~= "SDR" and dr ~= "" then return 3 end
        return 2
    end
end

local function is_premium(f)
    local note = (f.format_note or ""):lower()
    local fid = tostring(f.format_id or "")
    return note:find("premium", 1, true) ~= nil
        or fid == "356" or fid == "616" or fid == "721"
end

local function exact_size(f)
    if type(f.filesize) == "number" and f.filesize > 0 then
        return f.filesize
    end
    return 0
end

local function approx_rate(f)
    if type(f.filesize_approx) == "number" and f.filesize_approx > 0 then
        return f.filesize_approx
    end
    if type(f.tbr) == "number" and f.tbr > 0 then
        return f.tbr
    end
    if type(f.vbr) == "number" and f.vbr > 0 then
        return f.vbr
    end
    return 0
end

local function tuple_gt(a, b)
    for i = 1, #a do
        if a[i] ~= b[i] then
            return a[i] > b[i]
        end
    end
    return false
end

local function score_within_family(f)
    return {
        is_premium(f) and 1 or 0,
        exact_size(f) > 0 and 1 or 0,
        exact_size(f),
        approx_rate(f),
    }
end

local function effective_max_res()
    local cap = tonumber(o.max_res) or 0
    if cap > 0 then
        return cap
    end
    local yfmt = mp.get_property("options/ytdl-format", "")
    local hcap = yfmt:match("height%s*<=%s*(%d+)")
    return tonumber(hcap) or 0
end

local function choose_best_format(formats)
    local max_res = effective_max_res()

    local clean_all = {}
    local clean_hw_safe = {}
    local fallback_all = {}

    for idx, f in ipairs(formats) do
        local vc = f.vcodec
        if vc and vc ~= "none" and (f.url or f.fragments) then
            local w = tonumber(f.width) or 0
            local h = tonumber(f.height) or 0
            if h > 0 then
                local short_side = (w > 0) and math.min(w, h) or h
                local res_tier = parse_res_tier(f, short_side)
                if max_res <= 0 or res_tier <= max_res then
                    local area = (w > 0) and (w * h) or (h * h)
                    local fps = math.floor((tonumber(f.fps) or 0) + 0.5)
                    local fam = codec_family(vc)
                    local item = {
                        idx = idx,
                        f = f,
                        res_tier = res_tier,
                        fps = fps,
                        fam = fam,
                        tier = { res_tier, area, fps, hdr_rank(f.dynamic_range) },
                    }
                    fallback_all[#fallback_all + 1] = item
                    if not is_ai_upscaled(f) then
                        clean_all[#clean_all + 1] = item
                        if av1_allowed(res_tier) or fam ~= "av1" then
                            clean_hw_safe[#clean_hw_safe + 1] = item
                        end
                    end
                end
            end
        end
    end

    local candidates = (#clean_hw_safe > 0 and clean_hw_safe)
        or (#clean_all > 0 and clean_all)
        or fallback_all

    if #candidates == 0 then
        return nil
    end

    local best_tier = candidates[1].tier
    for i = 2, #candidates do
        if tuple_gt(candidates[i].tier, best_tier) then
            best_tier = candidates[i].tier
        end
    end

    local tier_items = {}
    local non_h264 = {}
    for _, item in ipairs(candidates) do
        local t = item.tier
        if t[1] == best_tier[1] and t[2] == best_tier[2]
           and t[3] == best_tier[3] and t[4] == best_tier[4] then
            tier_items[#tier_items + 1] = item
            if item.fam ~= "h264" then
                non_h264[#non_h264 + 1] = item
            end
        end
    end

    local pool = (#non_h264 > 0) and non_h264 or tier_items
    local best_vp9, best_av1

    for _, item in ipairs(pool) do
        if item.fam == "vp9" then
            if not best_vp9 or tuple_gt(score_within_family(item.f), score_within_family(best_vp9.f)) then
                best_vp9 = item
            end
        elseif item.fam == "av1" then
            if not best_av1 or tuple_gt(score_within_family(item.f), score_within_family(best_av1.f)) then
                best_av1 = item
            end
        end
    end

    local chosen, reason
    if best_vp9 and best_av1 then
        local v_sz = exact_size(best_vp9.f)
        local a_sz = exact_size(best_av1.f)
        local ratio = tonumber(o.av1_vs_vp9_min_ratio) or 0.90
        if v_sz > 0 and a_sz > 0 then
            if a_sz >= ratio * v_sz then
                chosen = best_av1
                reason = string.format("AV1 %.1f MiB >= %.2f * VP9 %.1f MiB",
                    a_sz / 1048576, ratio, v_sz / 1048576)
            else
                chosen = best_vp9
                reason = string.format("AV1 %.1f MiB < %.2f * VP9 %.1f MiB",
                    a_sz / 1048576, ratio, v_sz / 1048576)
            end
        else
            local v_prem = is_premium(best_vp9.f) and 1 or 0
            local a_prem = is_premium(best_av1.f) and 1 or 0
            if a_prem ~= v_prem then
                chosen = (a_prem > v_prem) and best_av1 or best_vp9
                reason = "missing exact filesize; picked Premium tier"
            else
                chosen = best_vp9
                reason = "missing exact filesize; safely defaulted to VP9"
            end
        end
    elseif best_vp9 then
        chosen = best_vp9
        reason = not av1_allowed(best_vp9.res_tier)
            and ("NVDEC VP9 (AV1 limited to " .. av1_range_desc() .. ")")
            or "only VP9 in tier"
    elseif best_av1 then
        chosen = best_av1
        reason = "only AV1 in tier"
    else
        for _, item in ipairs(pool) do
            if not chosen or tuple_gt(score_within_family(item.f), score_within_family(chosen.f)) then
                chosen = item
            end
        end
        reason = "fallback codec"
    end

    return chosen, reason
end

-- %len%-safe EDL parser/rewriter that swaps flags=default only on program_id tracks
local function rewrite_edl_default(stream_url, chosen)
    if not stream_url or stream_url:sub(1, 6) ~= "edl://" then
        return nil
    end

    local body = stream_url:sub(7)
    local n = #body
    local pos = 1
    local current_media_type = nil
    local track_metas = {}

    while pos <= n do
        while pos <= n do
            local c = body:sub(pos, pos)
            if c ~= ";" and c ~= "\n" then break end
            pos = pos + 1
        end
        if pos > n then break end

        local entry_start = pos
        local is_header = false
        if body:sub(pos, pos) == "!" then
            is_header = true
            pos = pos + 1
        end

        local params = {}
        while true do
            local param_start = pos
            local scan = pos
            while scan <= n do
                local ch = body:sub(scan, scan)
                if ch == "=" or ch == "%" or ch == "," or ch == ";" or ch == "\n" then
                    break
                end
                scan = scan + 1
            end

            local name
            if scan > pos and scan <= n and body:sub(scan, scan) == "=" then
                name = body:sub(pos, scan - 1)
                pos = scan + 1
            else
                name = (is_header and #params == 0) and "type" or nil
            end

            local val
            if pos <= n and body:sub(pos, pos) == "%" then
                local pct2 = body:find("%", pos + 1, true)
                if not pct2 then return nil end
                local len = tonumber(body:sub(pos + 1, pct2 - 1))
                if not len then return nil end
                local val_start = pct2 + 1
                local val_end = val_start + len - 1
                if val_end > n then return nil end
                val = body:sub(val_start, val_end)
                pos = val_end + 1
            else
                local endp = pos
                while endp <= n do
                    local ch = body:sub(endp, endp)
                    if ch == "," or ch == ";" or ch == "\n" then break end
                    endp = endp + 1
                end
                val = body:sub(pos, endp - 1)
                pos = endp
            end

            local param_end = pos - 1
            params[#params + 1] = {
                name = name,
                val = val,
                raw = body:sub(param_start, param_end),
            }

            if pos <= n and body:sub(pos, pos) == "," then
                pos = pos + 1
            else
                break
            end
        end

        local entry_end = pos - 1
        if is_header and #params > 0 then
            local htype = params[1].val
            if htype == "new_stream" then
                current_media_type = nil
            elseif htype == "delay_open" then
                for _, p in ipairs(params) do
                    if p.name == "media_type" then
                        current_media_type = p.val
                    end
                end
            elseif htype == "track_meta" then
                local title_val, pid_val
                for _, p in ipairs(params) do
                    if p.name == "title" then
                        title_val = p.val
                    elseif p.name == "program_id" then
                        pid_val = p.val
                    end
                end
                if pid_val ~= nil then
                    track_metas[#track_metas + 1] = {
                        start_pos = entry_start,
                        end_pos = entry_end,
                        params = params,
                        media_type = current_media_type,
                        title = title_val,
                        pid = pid_val,
                    }
                end
            end
        end
    end

    if #track_metas == 0 then
        return nil
    end

    local base_title = chosen.f.format or chosen.f.format_note or ""
    local muxed_title = (base_title ~= "" and (base_title .. " ") or "") .. "muxed-" .. chosen.idx
    local fid_prefix = tostring(chosen.f.format_id or "") .. " - "

    local target_pid = nil
    for _, tm in ipairs(track_metas) do
        if tm.media_type == "video" and (tm.title == base_title or tm.title == muxed_title) then
            target_pid = tm.pid
            break
        end
    end
    if not target_pid and fid_prefix ~= " - " then
        for _, tm in ipairs(track_metas) do
            if tm.media_type == "video" and tm.title and tm.title:sub(1, #fid_prefix) == fid_prefix then
                target_pid = tm.pid
                break
            end
        end
    end
    if not target_pid then
        return nil
    end

    local out = {}
    local cursor = 1
    for _, tm in ipairs(track_metas) do
        out[#out + 1] = body:sub(cursor, tm.start_pos - 1)
        local want_default = (tm.pid == target_pid)
        local new_params = {}
        local had_flags = false

        for _, p in ipairs(tm.params) do
            if p.name == "flags" then
                had_flags = true
                local kept = {}
                for fl in p.val:gmatch("[^+]+") do
                    if fl ~= "default" then
                        kept[#kept + 1] = fl
                    end
                end
                if want_default then
                    kept[#kept + 1] = "default"
                end
                if #kept > 0 then
                    new_params[#new_params + 1] = "flags=" .. table.concat(kept, "+")
                end
            else
                new_params[#new_params + 1] = p.raw
            end
        end

        if want_default and not had_flags then
            new_params[#new_params + 1] = "flags=default"
        end

        out[#out + 1] = "!" .. table.concat(new_params, ",")
        cursor = tm.end_pos + 1
    end
    out[#out + 1] = body:sub(cursor)

    return "edl://" .. table.concat(out)
end

local function on_post_ytdl()
    pending_osd = nil

-- Respect CLI, file-local (e.g. quality-menu), or runtime edition/ytdl-format changes
    if mp.get_property("edition", "auto") ~= "auto"
       or mp.get_property_bool("option-info/edition/set-from-commandline", false)
       or mp.get_property_bool("option-info/edition/set-locally", false)
       or mp.get_property_bool("option-info/ytdl-format/set-from-commandline", false)
       or mp.get_property_bool("option-info/ytdl-format/set-locally", false)
       or mp.get_property("options/ytdl-format", "") ~= startup_ytdl_format then
        msg.verbose("Manual edition or ytdl-format override detected; skipping smart selection")
        return
    end

    local stream_url = mp.get_property("stream-open-filename", "")
    if stream_url:sub(1, 6) ~= "edl://" then
        return
    end

    local ytdl_res = mp.get_property_native("user-data/mpv/ytdl/json-subprocess-result")
    if not ytdl_res or ytdl_res.status ~= 0 or not ytdl_res.stdout or ytdl_res.stdout == "" then
        return
    end

    local json = utils.parse_json(ytdl_res.stdout)
    if not json then return end

    if json._type == "playlist" and json.entries and #json.entries == 1 then
        json = json.entries[1]
    elseif json._type == "playlist" then
        return
    end

    local ext = (json.extractor_key or json.extractor or ""):lower()
    if not ext:find("youtube", 1, true) or json.is_live or not json.formats then
        return
    end

    local chosen, reason = choose_best_format(json.formats)
    if not chosen then
        return
    end

    local updated_edl = rewrite_edl_default(stream_url, chosen)
    if not updated_edl then
        return
    end

    mp.set_property("stream-open-filename", updated_edl)

    local summary = string.format("%s (%s, %dp%s): %s",
        tostring(chosen.f.format_id),
        chosen.fam,
        chosen.res_tier,
        chosen.fps > 0 and (" " .. chosen.fps .. "fps") or "",
        reason)

    msg.info("Selected " .. summary)
    if o.osd_notify then
        pending_osd = "yt_smart_codec: " .. summary
    end
end

mp.add_hook("on_load", 15, on_post_ytdl)
mp.add_hook("on_load_fail", 15, on_post_ytdl)

mp.register_event("file-loaded", function()
    if pending_osd then
        mp.osd_message(pending_osd, 4)
        pending_osd = nil
    end
end)
