#!/usr/bin/env python3
"""Fetch and cache word/syllable-synced lyrics for Bongo Cursor.

Priority:
  1. Official Spicy Lyrics API (https://api.spicylyrics.org/v1/lyrics/{trackId})
     when a developer key is configured in config.json ("spicyLyricsApiKey") or
     SPICY_LYRICS_API_KEY env var and a Spotify track ID is available.
     Supports true Syllable-level and Line-level sync.
  2. LRCLIB (https://lrclib.net/api) — free, zero-key fallback with smart
     character-weighted word pacing so the karaoke glow still glides smoothly.

Zero third-party dependencies — Python 3 stdlib only. Always exits 0 with JSON.
"""

from __future__ import annotations

import argparse
import hashlib
import html
import json
import os
import re
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any

USER_AGENT = "BongoCursor/2.1 (https://github.com/local/bongo-cursor)"
LRCLIB_API = "https://lrclib.net/api"
SPICY_API = "https://api.spicylyrics.org/v1/lyrics"
LYRICSPLUS_HOSTS = (
    "https://lyricsplus.binimum.org",
    "https://lyricsplus.atomix.one",
)
LYRICSPLUS_SOURCES = "apple,lyricsplus,musixmatch-word,spotify,musixmatch"
SCRIPT_DIR = Path(__file__).resolve().parent
CONFIG_PATH = SCRIPT_DIR / "config.json"
CACHE_DIR = Path(os.environ.get("XDG_CACHE_HOME", Path.home() / ".cache")) / "bongo-cursor" / "lyrics_v4"
NEGATIVE_TTL_SECS = 60 * 60 * 12  # Re-try misses after 12 hours

LRC_TAG_RE = re.compile(r"\[(\d{1,3}):(\d{2})(?:\.(\d{1,3}))?\]")
SPOTIFY_ID_RE = re.compile(r"(?:spotify[:/]track[:/]|open\.spotify\.com/track/)([A-Za-z0-9]{22})")
URL_PREFIX_RE = re.compile(r"^https?://", re.IGNORECASE)
NON_MUSIC_DOMAINS = (
    "chatgpt.com",
    "chat.openai.com",
    "claude.ai",
    "gemini.google.com",
    "perplexity.ai",
    "grok.com",
    "poe.com",
    "character.ai",
    "copilot.microsoft.com",
    "aistudio.google.com",
    "meet.google.com",
    "zoom.us",
    "teams.microsoft.com",
    "discord.com",
    "slack.com",
    "web.whatsapp.com",
    "web.telegram.org",
    "messenger.com",
    "x.com",
    "twitter.com",
    "reddit.com",
    "facebook.com",
    "instagram.com",
    "linkedin.com",
    "github.com",
    "mail.google.com",
    "docs.google.com",
    "notion.so",
)
ALLOWED_WEB_MUSIC_DOMAINS = (
    "youtube.com",
    "youtu.be",
    "music.youtube.com",
    "soundcloud.com",
    "bandcamp.com",
    "spotify.com",
    "tidal.com",
    "deezer.com",
    "music.apple.com",
    "jiosaavn.com",
    "gaana.com",
    "wynk.in",
    "bilibili.com",
)


def is_non_music_source(title: str, artist: str, album: str, duration: float, track_url: str) -> bool:
    haystack = f"{track_url} {album}".lower()
    if any(dom in haystack for dom in NON_MUSIC_DOMAINS):
        return True

    raw_artist = clean_artist(artist)
    raw_album = clean_text(album)
    c_title = clean_title(title)

    # Browser tab exposing a site URL as album with no artist (e.g. voice bots, docs, web apps)
    if not raw_artist and (URL_PREFIX_RE.match(raw_album) or URL_PREFIX_RE.match(track_url.strip())):
        if not any(dom in haystack for dom in ALLOWED_WEB_MUSIC_DOMAINS):
            return True

    # Short UI/TTS clip or live voice stream without artist metadata
    if not raw_artist and duration <= 20:
        return True

    # Single generic word with no artist (e.g. "Settings", "Home", "ChatGPT")
    if not raw_artist and len(c_title.split()) < 2:
        return True

    return False
NOISE_BRACKETS_RE = re.compile(
    r"\s*[\(\[](?:official\s*(?:music\s*)?video|official\s*audio|lyric\s*video|lyrics|"
    r"hd|4k|hq|mv|full\s*video|full\s*song|audio|from\s+[\"'].*?[\"']|feat\.?.*?|"
    r"ft\.?.*?|remaster(?:ed)?(?:\s*\d{4})?)[\)\]]",
    re.IGNORECASE,
)
PIPE_SUFFIX_RE = re.compile(r"\s*[\|｜].*$")
TOPIC_SUFFIX_RE = re.compile(r"\s*-\s*Topic$", re.IGNORECASE)
WHITESPACE_RE = re.compile(r"\s+")


def clean_text(value: str) -> str:
    return WHITESPACE_RE.sub(" ", html.unescape(value or "")).strip()


def clean_title(title: str) -> str:
    s = clean_text(title)
    s = PIPE_SUFFIX_RE.sub("", s)
    s = NOISE_BRACKETS_RE.sub("", s)
    return WHITESPACE_RE.sub(" ", s).strip(" -–—")


def clean_artist(artist: str) -> str:
    s = clean_text(artist)
    s = TOPIC_SUFFIX_RE.sub("", s)
    return s.strip()


def extract_spotify_id(track_id: str, track_url: str) -> str | None:
    for candidate in (track_id, track_url):
        if not candidate:
            continue
        m = SPOTIFY_ID_RE.search(candidate)
        if m:
            return m.group(1)
    return None


def load_spicy_api_key() -> str:
    env_key = os.environ.get("SPICY_LYRICS_API_KEY", "").strip()
    if env_key:
        return env_key
    if CONFIG_PATH.exists():
        try:
            cfg = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
            return str(cfg.get("spicyLyricsApiKey") or "").strip()
        except (OSError, json.JSONDecodeError):
            pass
    return ""


def http_get_json(
    url: str,
    headers: dict[str, str] | None = None,
    timeout: float = 6.0,
) -> Any:
    req_headers = {"User-Agent": USER_AGENT}
    if headers:
        req_headers.update(headers)
    req = urllib.request.Request(url, headers=req_headers)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            if resp.status != 200:
                return None
            return json.loads(resp.read().decode("utf-8", errors="replace"))
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError):
        return None


def interpolate_words(text: str, start: float, end: float) -> list[list[dict[str, Any]]]:
    """Distribute word timestamps proportionally by character weight across a line."""
    raw_words = [w for w in text.split(" ") if w]
    if not raw_words:
        return []

    raw_dur = max(0.35, end - start)
    # Cap active singing span so a short line before a long musical break doesn't crawl
    max_natural = max(1.6, len(raw_words) * 0.58 + 0.6)
    span = min(raw_dur * 0.92, max_natural)

    weights = [max(1, len(w)) for w in raw_words]
    total_w = sum(weights)

    words: list[list[dict[str, Any]]] = []
    cursor = start
    for w, weight in zip(raw_words, weights):
        dur = max(0.08, span * (weight / total_w))
        w_end = round(cursor + dur, 3)
        words.append([{"text": w, "t": round(cursor, 3), "end": w_end}])
        cursor = w_end
    return words


def finalize_lines(lines: list[dict[str, Any]], duration: float) -> list[dict[str, Any]]:
    """Ensure end times, word arrays, and instrumental markers are well-formed."""
    if not lines:
        return []
    lines.sort(key=lambda item: item["t"])
    out: list[dict[str, Any]] = []
    n = len(lines)

    for i, item in enumerate(lines):
        t = round(float(item["t"]), 3)
        next_t = float(lines[i + 1]["t"]) if i + 1 < n else (duration if duration > t else t + 4.5)
        end = float(item.get("end") or 0.0)
        if end <= t:
            end = next_t if next_t > t else t + 4.0
        end = round(end, 3)

        text = clean_text(item.get("text", ""))
        instrumental = bool(item.get("instrumental")) or not text
        words = item.get("words")

        if instrumental:
            words = []
        elif not words:
            words = interpolate_words(text, t, end)

        out.append(
            {
                "t": t,
                "end": end,
                "instrumental": instrumental,
                "text": text,
                "words": words,
            }
        )
    return out


# ── Provider 1: Spicy Lyrics API ─────────────────────────────────────────────

def _detect_time_scale(timestamps: list[float], duration: float) -> float:
    if not timestamps:
        return 1.0
    max_ts = max(timestamps)
    if duration > 0 and max_ts > duration * 2.5:
        return 0.001
    if duration <= 0 and max_ts > 3600:
        return 0.001
    return 1.0


def parse_spicy_response(payload: dict[str, Any], duration: float) -> dict[str, Any] | None:
    body = payload.get("Body") if isinstance(payload.get("Body"), dict) else payload
    if not isinstance(body, dict):
        return None

    lyric_type = str(body.get("Type") or "")
    content = body.get("Content")
    if not isinstance(content, list) or not content:
        return None

    # Collect raw timestamps to detect seconds vs milliseconds automatically
    raw_times: list[float] = []
    for k in ("StartTime", "EndTime"):
        if isinstance(body.get(k), (int, float)):
            raw_times.append(float(body[k]))
    for item in content:
        if not isinstance(item, dict):
            continue
        for k in ("StartTime", "EndTime"):
            if isinstance(item.get(k), (int, float)):
                raw_times.append(float(item[k]))
        lead = item.get("Lead")
        if isinstance(lead, dict):
            for k in ("StartTime", "EndTime"):
                if isinstance(lead.get(k), (int, float)):
                    raw_times.append(float(lead[k]))
            for syl in lead.get("Syllables") or []:
                if isinstance(syl, dict) and isinstance(syl.get("EndTime"), (int, float)):
                    raw_times.append(float(syl["EndTime"]))

    scale = _detect_time_scale(raw_times, duration)
    parsed: list[dict[str, Any]] = []

    if lyric_type == "Syllable":
        for item in content:
            if not isinstance(item, dict):
                continue
            lead = item.get("Lead") if isinstance(item.get("Lead"), dict) else item
            syllables = lead.get("Syllables")
            if not isinstance(syllables, list) or not syllables:
                # Could be an explicit instrumental marker
                st = item.get("StartTime")
                et = item.get("EndTime")
                if isinstance(st, (int, float)):
                    parsed.append(
                        {
                            "t": float(st) * scale,
                            "end": float(et) * scale if isinstance(et, (int, float)) else 0.0,
                            "instrumental": True,
                            "text": "",
                            "words": [],
                        }
                    )
                continue

            words: list[list[dict[str, Any]]] = []
            current_word: list[dict[str, Any]] = []
            text_parts: list[str] = []

            for syl in syllables:
                if not isinstance(syl, dict):
                    continue
                s_text = str(syl.get("Text") or "")
                if not s_text:
                    continue
                s_start = round(float(syl.get("StartTime", 0)) * scale, 3)
                s_end = round(float(syl.get("EndTime", s_start + 0.15)) * scale, 3)
                if s_end <= s_start:
                    s_end = round(s_start + 0.12, 3)

                is_part = bool(syl.get("IsPartOfWord", False))
                current_word.append({"text": s_text, "t": s_start, "end": s_end})
                text_parts.append(s_text)

                if not is_part:
                    words.append(current_word)
                    current_word = []
                    text_parts.append(" ")

            if current_word:
                words.append(current_word)

            if not words:
                continue

            line_start = lead.get("StartTime")
            line_end = lead.get("EndTime")
            t_val = float(line_start) * scale if isinstance(line_start, (int, float)) else words[0][0]["t"]
            end_val = float(line_end) * scale if isinstance(line_end, (int, float)) else words[-1][-1]["end"]

            parsed.append(
                {
                    "t": t_val,
                    "end": end_val,
                    "instrumental": False,
                    "text": "".join(text_parts).strip(),
                    "words": words,
                }
            )

        if parsed:
            return {
                "synced": True,
                "source": "spicy_lyrics",
                "precision": "syllable",
                "lines": finalize_lines(parsed, duration),
            }

    elif lyric_type == "Line":
        for item in content:
            if not isinstance(item, dict):
                continue
            st = item.get("StartTime")
            et = item.get("EndTime")
            txt = clean_text(str(item.get("Text") or ""))
            if not isinstance(st, (int, float)):
                continue
            parsed.append(
                {
                    "t": float(st) * scale,
                    "end": float(et) * scale if isinstance(et, (int, float)) else 0.0,
                    "instrumental": not txt,
                    "text": txt,
                }
            )

        if parsed:
            return {
                "synced": True,
                "source": "spicy_lyrics",
                "precision": "line",
                "lines": finalize_lines(parsed, duration),
            }

    return None


def fetch_from_spicy(spotify_id: str, api_key: str, duration: float) -> dict[str, Any] | None:
    if not spotify_id or not api_key:
        return None
    url = f"{SPICY_API}/{urllib.parse.quote(spotify_id)}"
    data = http_get_json(url, headers={"Authorization": f"Bearer {api_key}"})
    if not isinstance(data, dict):
        return None
    return parse_spicy_response(data, duration)


# ── Provider 2: LyricsPlus (Apple Music / Musixmatch / Spotify, zero-key) ────

def parse_lyricsplus_response(payload: dict[str, Any], duration: float) -> dict[str, Any] | None:
    items = payload.get("lyrics")
    if not isinstance(items, list) or not items:
        return None

    lyric_type = str(payload.get("type") or "").lower()
    has_syllables = False
    parsed: list[dict[str, Any]] = []

    for item in items:
        if not isinstance(item, dict):
            continue
        raw_t = item.get("time")
        if not isinstance(raw_t, (int, float)):
            continue
        t_sec = float(raw_t) / 1000.0
        raw_dur = item.get("duration")
        end_sec = t_sec + (float(raw_dur) / 1000.0) if isinstance(raw_dur, (int, float)) and raw_dur > 0 else 0.0

        syllabus = item.get("syllabus")
        if isinstance(syllabus, list) and syllabus:
            words: list[list[dict[str, Any]]] = []
            current_word: list[dict[str, Any]] = []
            text_parts: list[str] = []

            for syl in syllabus:
                if not isinstance(syl, dict):
                    continue
                s_raw = str(syl.get("text") or "")
                if not s_raw:
                    continue
                ends_word = s_raw.endswith((" ", "\t"))
                s_clean = s_raw.strip()
                if not s_clean:
                    if current_word:
                        words.append(current_word)
                        current_word = []
                    continue

                st = round(float(syl.get("time", raw_t)) / 1000.0, 3)
                sd = float(syl.get("duration") or 0) / 1000.0
                se = round(st + max(0.06, sd), 3)

                current_word.append({"text": s_clean, "t": st, "end": se})
                text_parts.append(s_clean)
                if ends_word:
                    words.append(current_word)
                    current_word = []
                    text_parts.append(" ")

            if current_word:
                words.append(current_word)

            if words:
                has_syllables = True
                parsed.append(
                    {
                        "t": t_sec,
                        "end": max(end_sec, words[-1][-1]["end"]),
                        "instrumental": False,
                        "text": clean_text("".join(text_parts)),
                        "words": words,
                    }
                )
                continue

        txt = clean_text(str(item.get("text") or ""))
        parsed.append(
            {
                "t": t_sec,
                "end": end_sec,
                "instrumental": not txt,
                "text": txt,
            }
        )

    if not parsed:
        return None

    return {
        "synced": True,
        "source": "lyricsplus",
        "precision": "syllable" if (has_syllables or lyric_type in ("word", "syllable")) else "line",
        "lines": finalize_lines(parsed, duration),
    }


def fetch_from_lyricsplus(title: str, artist: str, album: str, duration: float) -> dict[str, Any] | None:
    raw_title = clean_text(title)
    raw_artist = clean_artist(artist)
    raw_album = clean_text(album)
    c_title = clean_title(title)

    if not raw_title:
        return None

    dur_int = int(round(duration)) if duration > 0 else None

    attempts = [
        {"title": raw_title, "artist": raw_artist, "album": raw_album, "duration": dur_int, "source": LYRICSPLUS_SOURCES},
    ]
    if c_title and c_title != raw_title:
        attempts.append({"title": c_title, "artist": raw_artist, "duration": dur_int, "source": LYRICSPLUS_SOURCES})

    for params in attempts:
        filtered = {k: v for k, v in params.items() if v is not None and str(v).strip() != ""}
        qs = urllib.parse.urlencode(filtered)
        for host in LYRICSPLUS_HOSTS:
            data = http_get_json(f"{host}/v2/lyrics/get?{qs}", timeout=7.0)
            if isinstance(data, dict) and data.get("lyrics"):
                parsed = parse_lyricsplus_response(data, duration)
                if parsed:
                    return parsed
    return None


# ── Provider 3: LRCLIB Fallback ──────────────────────────────────────────────

def lrclib_get(endpoint: str, params: dict[str, Any]) -> Any:
    filtered = {k: v for k, v in params.items() if v is not None and str(v).strip() != ""}
    url = f"{LRCLIB_API}/{endpoint}?{urllib.parse.urlencode(filtered)}"
    return http_get_json(url)


def parse_lrc(lrc_text: str, duration: float) -> list[dict[str, Any]]:
    raw: list[dict[str, Any]] = []
    for raw_line in lrc_text.splitlines():
        matches = list(LRC_TAG_RE.finditer(raw_line))
        if not matches:
            continue
        lyric_text = LRC_TAG_RE.sub("", raw_line).strip()
        for m in matches:
            minutes = int(m.group(1))
            seconds = int(m.group(2))
            frac = m.group(3) or "0"
            millis = int(frac.ljust(3, "0")[:3])
            timestamp = round(minutes * 60 + seconds + millis / 1000.0, 3)
            raw.append({"t": timestamp, "text": lyric_text, "instrumental": not lyric_text})
    return finalize_lines(raw, duration)


def pick_best_lrclib(candidates: list[dict[str, Any]], duration: float) -> str | None:
    synced = [c for c in candidates if isinstance(c, dict) and c.get("syncedLyrics")]
    if not synced:
        return None
    if duration > 0:
        synced.sort(key=lambda c: abs(float(c.get("duration") or 0) - duration))
        if abs(float(synced[0].get("duration") or 0) - duration) > 30:
            return None
    return synced[0]["syncedLyrics"]


def fetch_from_lrclib(title: str, artist: str, album: str, duration: float) -> dict[str, Any] | None:
    raw_title = clean_text(title)
    raw_artist = clean_artist(artist)
    raw_album = clean_text(album)
    c_title = clean_title(title)

    if not raw_title:
        return None

    dur_int = int(round(duration)) if duration > 0 else None
    lrc_text: str | None = None

    if raw_artist:
        data = lrclib_get(
            "get",
            {
                "track_name": raw_title,
                "artist_name": raw_artist,
                "album_name": raw_album,
                "duration": dur_int,
            },
        )
        if isinstance(data, dict) and data.get("syncedLyrics"):
            lrc_text = data["syncedLyrics"]

        if not lrc_text and (raw_album or c_title != raw_title):
            data = lrclib_get(
                "get",
                {
                    "track_name": c_title or raw_title,
                    "artist_name": raw_artist,
                    "duration": dur_int,
                },
            )
            if isinstance(data, dict) and data.get("syncedLyrics"):
                lrc_text = data["syncedLyrics"]

    if not lrc_text:
        queries = []
        if raw_artist and c_title:
            queries.append(f"{c_title} {raw_artist}")
        if c_title:
            queries.append(c_title)
        seen: set[str] = set()
        for q in queries:
            if q in seen:
                continue
            seen.add(q)
            results = lrclib_get("search", {"q": q})
            if isinstance(results, list) and results:
                lrc_text = pick_best_lrclib(results, duration)
                if lrc_text:
                    break

    if not lrc_text:
        return None

    lines = parse_lrc(lrc_text, duration)
    if not lines:
        return None

    return {
        "synced": True,
        "source": "lrclib",
        "precision": "line",
        "lines": lines,
    }


# ── Caching & Entrypoint ─────────────────────────────────────────────────────

def cache_path_for(title: str, artist: str, duration: float, spotify_id: str | None, has_spicy_key: bool) -> Path:
    mode = "spicy" if (spotify_id and has_spicy_key) else "lrc"
    key = f"{mode}||{spotify_id or ''}||{clean_title(title).lower()}||{clean_artist(artist).lower()}||{int(round(duration))}"
    digest = hashlib.sha256(key.encode("utf-8")).hexdigest()[:24]
    return CACHE_DIR / f"{digest}.json"


def load_cache(path: Path) -> dict[str, Any] | None:
    if not path.exists():
        return None
    try:
        payload = json.loads(path.read_text(encoding="utf-8"))
        if payload.get("synced"):
            return payload
        if time.time() - float(payload.get("cached_at", 0)) < NEGATIVE_TTL_SECS:
            return payload
    except (OSError, json.JSONDecodeError, ValueError):
        return None
    return None


def save_cache(path: Path, payload: dict[str, Any]) -> None:
    try:
        CACHE_DIR.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
    except OSError:
        pass


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--title", default="")
    parser.add_argument("--artist", default="")
    parser.add_argument("--album", default="")
    parser.add_argument("--duration", type=float, default=0.0)
    parser.add_argument("--track-id", default="")
    parser.add_argument("--track-url", default="")
    args = parser.parse_args()

    if is_non_music_source(args.title, args.artist, args.album, args.duration, args.track_url):
        print(json.dumps({"synced": False, "source": "", "precision": "", "lines": []}))
        return

    api_key = load_spicy_api_key()
    spotify_id = extract_spotify_id(args.track_id, args.track_url)

    c_path = cache_path_for(args.title, args.artist, args.duration, spotify_id, bool(api_key))
    cached = load_cache(c_path)
    if cached is not None:
        print(
            json.dumps(
                {
                    "synced": bool(cached.get("synced")),
                    "source": cached.get("source", ""),
                    "precision": cached.get("precision", ""),
                    "lines": cached.get("lines", []),
                },
                ensure_ascii=False,
            )
        )
        return

    result = fetch_from_spicy(spotify_id or "", api_key, args.duration)
    if result is None:
        # Prefer LRCLIB for Spotify-matched timestamps; fall back to LyricsPlus (Apple/Musixmatch/Spotify)
        # for regional or missing tracks where LRCLIB has no entry.
        result = fetch_from_lrclib(args.title, args.artist, args.album, args.duration)
    if result is None:
        result = fetch_from_lyricsplus(args.title, args.artist, args.album, args.duration)

    if result is None:
        result = {"synced": False, "source": "", "precision": "", "lines": []}

    payload = {**result, "cached_at": int(time.time())}
    save_cache(c_path, payload)
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
