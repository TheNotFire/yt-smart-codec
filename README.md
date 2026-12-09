# yt-smart-codec

An `mpv` Lua script that smartly chooses between YouTube's **VP9** and **AV1** streams using exact byte size (`filesize`) instead of blindly trusting `tbr` bitrate metadata or codec priority.

## Why?
- YouTube frequently encodes **AV1** at ~40–45% lower bitrate than **VP9** (including `1080p Premium` `721` vs `356` and `1080p60 Premium` `721` vs `303`), which often leaves VP9 sharper in complex scenes.
- On some videos, however, YouTube *does* give AV1 comparable or higher bitrate where AV1 wins.
- `yt-dlp`'s `tbr` field also falls back to YouTube's **peak** `bitrate` whenever `averageBitrate` is omitted, which can make starved AV1 streams look larger in `kbps` than they actually are.

## What this script does
- **Zero extra `yt-dlp` calls:** Reads `ytdl_hook`'s cached JSON (`user-data/mpv/ytdl/json-subprocess-result`) right after `ytdl_hook` runs and updates the default `--edition` in `edl://`.
- **Exact `filesize` comparison:** Selects AV1 only when **both** streams report an exact `filesize` and `AV1 >= av1_vs_vp9_min_ratio * VP9` (default `0.90`). Otherwise safely defaults to VP9.
- **Avoids YouTube AI-upscaled (`-sr` / `AI-upscaled`) streams** whenever clean streams exist.
- **Respects manual overrides:** Automatically steps aside when using `--edition=`, `--ytdl-format=`, runtime Editions switching (`g-e` / `E`), or scripts like `mpv-quality-menu`.

## Requirements
- `mpv` **0.42.0+** (or `ytdl_hook-all_formats=yes` enabled)
- `yt-dlp`

## Installation
Copy `yt_smart_codec.lua` into your `mpv` scripts folder:
```bash
mkdir -p ~/.config/mpv/scripts
curl -fsSL https://raw.githubusercontent.com/<your-username>/yt-smart-codec/main/yt_smart_codec.lua \
  -o ~/.config/mpv/scripts/yt_smart_codec.lua
```
*(Optional)* Copy `script-opts/yt_smart_codec.conf` to `~/.config/mpv/script-opts/yt_smart_codec.conf` to customize options, for example, setting `max_av1_res=1440` if your GPU lacks hardware AV1 decoding and you want 4K kept on VP9.

## License
[GPL-3.0](LICENSE)
