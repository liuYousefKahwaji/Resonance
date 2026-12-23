# android/app/src/main/python/ytdlp_bridge.py
#
# Chaquopy Python bridge for yt-dlp on Android.
#
# get_stream_url() fix:
#   Previously returned a raw CDN chunk URL. Raw CDN URLs for YouTube
#   typically require cookies/headers and don't support HTTP range requests
#   the way just_audio expects for seeking. The fix is to return an HLS
#   (.m3u8) manifest URL instead, which just_audio (via ExoPlayer on Android)
#   handles natively with full seek support.
#   Format selector: "hls/bestaudio[ext=m4a]/bestaudio/best"
#   - hls: prefers HLS manifest (ExoPlayer handles seeking transparently)
#   - bestaudio[ext=m4a]: direct m4a CDN fallback (single stream, seekable)
#   - bestaudio/best: last resort

import base64
import json
import os
import http.cookiejar
import re
import time
import copy
import hashlib
import threading
import yt_dlp


# ── Shared yt-dlp options ──────────────────────────────────────────────────────

_BASE_OPTS = {
    "quiet": True,
    # Interactive search and playback must fail promptly. Downloads override
    # these limits below because a long transfer can tolerate retries.
    "extractor_retries": 1,
    "socket_timeout": 12,
}

_MAX_DIAGNOSTIC_CHARS = 4096
_QUICKJS_PATH = None
_AUDIO_INFO = {}
_AUDIO_INFO_LOCK = threading.Lock()


def _audio_scope(url, cookie_file):
    # Kotlin gives each call a different temporary cookie path. Scope by its
    # contents instead; no credentials or digest leave this process.
    try:
        with open(cookie_file, 'rb') as cookie:
            identity = hashlib.sha256(cookie.read()).digest()
    except (OSError, TypeError):
        identity = None
    return url, identity


def _remember_audio_info(url, cookie_file, info, payload):
    from urllib.parse import urlparse, parse_qs
    expected = parse_qs(urlparse(url).query).get('v', [None])[0]
    # Keep only single progressive audio for download reuse. A fragment
    # playlist has its own leases, which can expire independently of its URL.
    if (not expected or info.get('id') != expected or info.get('vcodec') != 'none'
            or info.get('is_live') or info.get('protocol') not in (None, 'http', 'https')):
        return
    value = copy.deepcopy(info)
    value['http_headers'] = dict(payload['headers'])
    with _AUDIO_INFO_LOCK:
        _AUDIO_INFO[_audio_scope(url, cookie_file)] = (time.monotonic(), value)
        while len(_AUDIO_INFO) > 12:
            _AUDIO_INFO.pop(next(iter(_AUDIO_INFO)))


def _take_audio_info(url, cookie_file):
    from urllib.parse import urlparse, parse_qs
    key = _audio_scope(url, cookie_file)
    with _AUDIO_INFO_LOCK:
        cached = _AUDIO_INFO.pop(key, None)
    if not cached or time.monotonic() - cached[0] > 300:
        return None
    info = cached[1]
    media = urlparse(info.get('url') or '')
    expiry_values = parse_qs(media.query, keep_blank_values=True).get('expire', [])
    segments = media.path.split('/')
    expiry_values += [segments[i + 1] if i + 1 < len(segments) else ''
                      for i, segment in enumerate(segments) if segment == 'expire']
    try:
        if any(int(expiry) <= time.time() + 90 for expiry in expiry_values):
            return None
    except ValueError:
        return None
    return copy.deepcopy(info)


def configure_runtime(native_library_dir=None):
    """Register Resonance's APK-bundled QuickJS executable with yt-dlp."""
    global _QUICKJS_PATH
    candidate = os.path.join(str(native_library_dir or ""), "libresonance_qjs.so")
    _QUICKJS_PATH = candidate if os.path.isfile(candidate) else None
    return bool(_QUICKJS_PATH)


class _DiagnosticLogger:
    """Capture bounded yt-dlp warnings/errors instead of writing them to logcat."""

    def __init__(self):
        self.messages = []

    def debug(self, _message):
        pass

    def info(self, _message):
        pass

    def warning(self, message):
        self._record(message)

    def error(self, message):
        self._record(message)

    def _record(self, message):
        text = " ".join(str(message).split())
        if text and text not in self.messages:
            self.messages.append(text[:1024])
            while len(" | ".join(self.messages)) > _MAX_DIAGNOSTIC_CHARS:
                self.messages.pop(0)

    @property
    def summary(self):
        return " | ".join(self.messages)

    @property
    def account_cookies_invalid(self):
        return "account cookies are no longer valid" in self.summary.lower()

# Let yt-dlp choose its maintained default clients first. Hard-coding
# web_embedded,tv_simply caused ordinary public videos to return no formats as
# YouTube changed its PO-token policy. android_vr remains the first fallback
# because it does not need a JavaScript runtime, but yt-dlp intentionally skips
# it whenever a cookie file is supplied. Run that attempt without cookies, then
# try the cookie-capable web_embedded client last. This preserves authenticated
# extraction as the primary path without making imported cookies disable the
# Android-safe fallback.
_ANDROID_VR_EXTRACTOR_ARGS = {
    "youtube": {"player_client": ["android_vr"]},
}
_WEB_EMBEDDED_EXTRACTOR_ARGS = {
    "youtube": {"player_client": ["web_embedded"]},
}


def _is_rate_limited(message):
    return any(marker in str(message).lower() for marker in (
        "http error 429", "http status 429", "too many requests", "rate limit",
        "this content isn't available, try again later",
        "this content isn’t available, try again later",
    ))


def _is_transient_network_failure(error):
    message = str(error).lower()
    if _is_rate_limited(message) or any(marker in message for marker in (
            "certificate verify failed", "sign in", "login required", "private video",
            "account cookies are no longer valid", "video unavailable")):
        return False
    return isinstance(error, (TimeoutError, ConnectionError)) or any(
        marker in message for marker in (
            "timed out", "connection reset", "connection aborted", "connection refused",
            "remote end closed", "network is unreachable", "name or service not known",
            "temporary failure in name resolution", "http error 502", "http error 503",
            "http error 504", "unexpected eof", "incomplete read",
        ))


def _should_try_alternate_player(error):
    """Keep network, rate limit and rejected-account errors intact."""
    message = str(error).lower()
    return not (
        _is_transient_network_failure(error) or _is_rate_limited(error)
        or any(marker in message for marker in (
            "certificate verify failed", "sign in to confirm", "login required",
            "account cookies are no longer valid",
        ))
    )


def _ytmusic_cookie_header(cookie_file):
    """Build a cookie header from the private Netscape copy only."""
    if not cookie_file or not os.path.isfile(cookie_file):
        raise RuntimeError("YouTube cookies are not configured")
    jar = http.cookiejar.MozillaCookieJar(cookie_file)
    jar.load(ignore_discard=True, ignore_expires=True)
    pairs = []
    for cookie in jar:
        if cookie.domain and ("youtube.com" in cookie.domain or "google.com" in cookie.domain):
            pairs.append(f"{cookie.name}={cookie.value}")
    if not pairs:
        raise RuntimeError("The configured YouTube cookie file is empty")
    return "; ".join(pairs)


def _home_shelf_kind(title):
    """Stable layout category, independent of the server's display language."""
    value = str(title).strip().lower().replace("ـ", "")
    if any(token in value for token in ("quick pick", "اختيارات سريعة", "مختارات سريعة", "اختياراتك السريعة")):
        return "quickPicks"
    if value in ("suggestions", "اقتراحات", "الاقتراحات"):
        return "suggestions"
    if any(token in value for token in ("speed dial", "الوصول السريع", "الاتصال السريع")):
        return "speedDial"
    return None


def _build_authenticated_ytmusic(cookie_file, language="en"):
    """Create an authenticated YTMusic client from the private cookie copy."""
    try:
        from ytmusicapi import YTMusic
        from ytmusicapi.helpers import get_authorization
    except ImportError as error:
        raise RuntimeError("YouTube Music support is missing from this build") from error
    cookie = _ytmusic_cookie_header(cookie_file)
    sapisid = None
    for part in cookie.split("; "):
        if part.startswith("__Secure-3PAPISID="):
            sapisid = part.split("=", 1)[1]
            break
    if not sapisid:
        raise RuntimeError("The YouTube session is missing its authenticated SAPISID cookie")
    origin = "https://music.youtube.com"
    auth = {
        "cookie": cookie,
        "origin": origin,
        "x-origin": origin,
        # ytmusicapi refreshes the timestamped SAPISID hash per request.
        "authorization": get_authorization(sapisid + " " + origin),
    }
    return YTMusic(auth=auth, language=language)


def _validated_music_video_id(video_id):
    value = str(video_id or "").strip()
    if not re.fullmatch(r"[A-Za-z0-9_-]{11}", value):
        raise RuntimeError("The YouTube video ID is invalid")
    return value


def _normalize_music_item(item):
    """Convert a ytmusicapi parsed item to the app's safe track schema."""
    if not isinstance(item, dict):
        return None
    video_id = item.get("videoId") or item.get("video_id")
    if not video_id or len(str(video_id)) != 11:
        return None
    title = str(item.get("title") or "Unknown").strip()
    if not title:
        return None
    artists = item.get("artists") or []
    artist = "Unknown"
    if artists and isinstance(artists[0], dict):
        artist = str(artists[0].get("name") or "Unknown")
    elif item.get("artist"):
        artist = str(item.get("artist"))
    thumbnail = _normalize_music_thumbnail(item, str(video_id))
    duration = item.get("duration_seconds")
    if duration is None:
        duration = item.get("duration")
    try:
        duration = int(duration) if duration is not None else None
    except (TypeError, ValueError):
        duration = None
    return {
        "title": title,
        "artist": artist,
        "artistId": artists[0].get("id") if artists and isinstance(artists[0], dict) else None,
        "year": item.get("year"),
        "release_date": item.get("release_date"),
        "url": f"https://www.youtube.com/watch?v={video_id}",
        "duration_seconds": duration,
        "thumbnail": thumbnail,
    }


def _normalize_music_thumbnail(item, video_id=None):
    direct = item.get("thumbnail")
    if isinstance(direct, str) and direct.strip():
        return direct.strip()
    if isinstance(direct, dict) and direct.get("url"):
        return str(direct["url"])
    for thumb in reversed(item.get("thumbnails") or []):
        if isinstance(thumb, dict) and thumb.get("url"):
            return str(thumb["url"])
    if video_id:
        return f"https://i.ytimg.com/vi/{video_id}/hqdefault.jpg"
    return ""


def _normalize_music_home_item(item):
    if not isinstance(item, dict):
        return None
    track = _normalize_music_item(item)
    artists = item.get("artists") or []
    subtitle = " · ".join(
        str(artist.get("name")) for artist in artists if isinstance(artist, dict) and artist.get("name")
    )
    kind = str(item.get("resultType") or item.get("type") or ("track" if track else "collection"))
    if not subtitle and kind.lower() not in ("track", "collection"):
        subtitle = kind
    thumbnail = track["thumbnail"] if track else _normalize_music_thumbnail(item)
    title = str(item.get("title") or "").strip()
    if not title:
        return None
    playlist_id = item.get("audioPlaylistId") or item.get("playlistId")
    return {
        "title": title,
        "subtitle": subtitle,
        "artistId": artists[0].get("id") if artists and isinstance(artists[0], dict) else None,
        "thumbnail": thumbnail,
        "kind": kind,
        "track": track,
        "playlistId": str(playlist_id) if playlist_id else None,
        "browseId": str(item.get("browseId")) if item.get("browseId") else None,
    }


def _music_media_versions(ytmusic, video_id):
    if not re.fullmatch(r"[A-Za-z0-9_-]{11}", str(video_id or "")):
        raise ValueError("Invalid video ID")
    tracks = (ytmusic.get_watch_playlist(videoId=video_id, limit=1) or {}).get("tracks") or []
    for item in tracks:
        alternate = item.get("counterpart") or {}
        if item.get("videoId") == video_id:
            current, other = item, alternate
        elif alternate.get("videoId") == video_id:
            current, other = alternate, item
        else:
            continue
        other_id = other.get("videoId")
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}", str(other_id or "")):
            other_id = None
        audio_only = current.get("videoType") == "MUSIC_VIDEO_TYPE_ATV"
        return {"originalId": video_id,
                "songId": video_id if audio_only else (other_id if other.get("videoType") == "MUSIC_VIDEO_TYPE_ATV" else video_id),
                "videoId": other_id if audio_only else video_id}
    return {"originalId": video_id, "songId": video_id, "videoId": video_id}


def get_music_media_versions(video_id):
    from ytmusicapi import YTMusic
    return json.dumps(_music_media_versions(YTMusic(language="en"), video_id))


def get_music_related(video_id: str, limit: int = 25) -> str:
    """Return YouTube Music's actual radio/watch queue for one video."""
    from ytmusicapi import YTMusic

    validated = _validated_music_video_id(video_id)
    items = (YTMusic(language="en").get_watch_playlist(
        videoId=validated, radio=True, limit=max(1, min(int(limit), 50))
    ) or {}).get("tracks") or []
    tracks = []
    seen = {validated}
    for item in items:
        track = _normalize_music_item(item)
        if track:
            candidate = track["url"].split("v=", 1)[-1]
            if candidate not in seen:
                seen.add(candidate)
                tracks.append(track)
    return json.dumps({"tracks": tracks[: max(1, min(int(limit), 50))]}, ensure_ascii=False)


def _music_collection(ytmusic, url):
    # Music and regular YouTube can expose different renditions of one song.
    # Keep the exact Music catalog IDs and ordered occurrences, never title-search.
    from urllib.parse import urlparse, parse_qs
    parsed = urlparse(url)
    if parsed.scheme != "https" or parsed.hostname != "music.youtube.com":
        raise RuntimeError("The YouTube Music collection URL is invalid")
    playlist_id = parse_qs(parsed.query).get("list", [""])[0]
    browse_id = parsed.path.removeprefix("/browse/")
    if playlist_id and re.fullmatch(r"[A-Za-z0-9_-]+", playlist_id):
        collection = ytmusic.get_playlist(playlist_id, limit=1000)
    elif parsed.path.startswith("/browse/") and re.fullmatch(r"MPRE[A-Za-z0-9_-]+", browse_id):
        collection = ytmusic.get_album(browse_id)
    else:
        raise RuntimeError("The YouTube Music collection ID is invalid")
    entries = []
    for item in (collection or {}).get("tracks") or []:
        if not isinstance(item, dict):
            continue
        video_id = str(item.get("videoId") or "")
        if not re.fullmatch(r"[A-Za-z0-9_-]{11}", video_id):
            continue
        artists = item.get("artists") or (collection or {}).get("artists") or []
        entries.append({
            "id": video_id,
            "title": str(item.get("title") or "Unknown"),
            "artist": " & ".join(str(a["name"]) for a in artists if isinstance(a, dict) and a.get("name")) or "Unknown",
            "duration": item.get("duration_seconds"),
            "thumbnail": _normalize_music_thumbnail(item, video_id),
        })
        if len(entries) >= 1000:
            break
    return {"title": (collection or {}).get("title") or "YouTube Music", "entries": entries}


def get_music_playlist(url, cookie_file=None, language="en") -> str:
    from ytmusicapi import YTMusic
    client = (_build_authenticated_ytmusic(cookie_file, language)
              if cookie_file else YTMusic(language=language))
    return json.dumps(_music_collection(client, url), ensure_ascii=False)


def get_music_library(cookie_file=None, language="en") -> str:
    """Read all saved playlists separately, without delaying the Home feed."""
    ytmusic = _build_authenticated_ytmusic(cookie_file, language)
    items = []
    seen = set()
    for playlist in ytmusic.get_library_playlists(limit=None) or []:
        if not isinstance(playlist, dict):
            continue
        playlist_id = str(playlist.get("playlistId") or "").strip()
        title = str(playlist.get("title") or "").strip()
        if not playlist_id or not title or playlist_id in seen:
            continue
        seen.add(playlist_id)
        count = playlist.get("count")
        items.append({
            "title": title,
            "subtitle": f"{count} songs" if count is not None and str(count).strip() else "Playlist",
            "thumbnail": _normalize_music_thumbnail(playlist),
            "kind": "playlist",
            "playlistId": playlist_id,
        })
    return json.dumps({"shelves": [{"title": "Playlist Library", "tracks": [], "items": items}]}, ensure_ascii=False)


def get_music_home(limit: int = 24, cookie_file=None, language="en") -> str:
    """Return normalized authenticated shelves from YouTube Music home."""
    ytmusic = _build_authenticated_ytmusic(cookie_file, language)
    home = ytmusic.get_home(limit=max(1, min(int(limit), 80)))
    shelves = []
    for shelf in home or []:
        title = str(shelf.get("title") or "").strip()
        tracks = []
        items = []
        for item in shelf.get("contents") or []:
            normalized = _normalize_music_item(item)
            if normalized and normalized not in tracks:
                tracks.append(normalized)
            normalized_item = _normalize_music_home_item(item)
            if normalized_item and normalized_item not in items:
                items.append(normalized_item)
        if title and items:
            shelves.append({"title": title, "kind": _home_shelf_kind(title), "tracks": tracks, "items": items})
    shelves.sort(key=lambda shelf: 0 if _home_shelf_kind(shelf["title"]) == "quickPicks" else 1)
    existing_playable = []
    for shelf in shelves:
        for track in shelf["tracks"]:
            if track not in existing_playable:
                existing_playable.append(track)
    # Optional enrichment should not block an already playable Home feed.
    history_tracks = []
    if len(existing_playable) < 4:
        try:
            for history_item in ytmusic.get_history() or []:
                track = _normalize_music_item(history_item)
                if track and track not in history_tracks:
                    history_tracks.append(track)
        except Exception:
            pass
    fallback_tracks = []
    if not history_tracks and not existing_playable:
        resolution_attempts = 0
        for shelf in home or []:
            for item in shelf.get("contents") or []:
                try:
                    playlist_id = item.get("playlistId") or item.get("audioPlaylistId")
                    if playlist_id:
                        resolution_attempts += 1
                        resolved = (ytmusic.get_playlist(playlist_id, limit=20) or {}).get("tracks") or []
                    elif item.get("browseId"):
                        resolution_attempts += 1
                        resolved = (ytmusic.get_album(item["browseId"]) or {}).get("tracks") or []
                    else:
                        continue
                    for resolved_item in resolved:
                        track = _normalize_music_item(resolved_item)
                        if track and track not in fallback_tracks:
                            fallback_tracks.append(track)
                except Exception:
                    continue
                if fallback_tracks or resolution_attempts >= 2:
                    break
            if fallback_tracks or resolution_attempts >= 2:
                break
    pick_source = history_tracks or (existing_playable + [track for track in fallback_tracks if track not in existing_playable])
    if pick_source and not any(_home_shelf_kind(shelf["title"]) == "quickPicks" for shelf in shelves):
        picks = pick_source[:20]
        pick_items = [
            {"title": track["title"], "subtitle": track["artist"], "thumbnail": track["thumbnail"], "kind": "track", "track": track}
            for track in picks
        ]
        shelves.insert(0, {"title": "Quick picks", "kind": "quickPicks", "tracks": picks, "items": pick_items})
    if not any(_home_shelf_kind(shelf["title"]) == "suggestions" for shelf in shelves):
        seen = set()
        suggestions = []
        seed = next((track for shelf in shelves for track in shelf["tracks"]), None)
        if seed and len(pick_source) < 4:
            try:
                video_id = seed["url"].split("v=", 1)[1].split("&", 1)[0]
                for item in (ytmusic.get_watch_playlist(videoId=video_id, radio=True, limit=25) or {}).get("tracks") or []:
                    track = _normalize_music_item(item)
                    if track and track["url"] != seed["url"] and track["url"] not in seen:
                        seen.add(track["url"])
                        suggestions.append(track)
                    if len(suggestions) >= 20:
                        break
            except Exception:
                pass
        for shelf in shelves:
            if _home_shelf_kind(shelf["title"]) == "quickPicks":
                continue
            for track in shelf["tracks"]:
                if track["url"] not in seen:
                    seen.add(track["url"])
                    suggestions.append(track)
                if len(suggestions) >= 20:
                    break
            if len(suggestions) >= 20:
                break
        if suggestions:
            suggestions = suggestions[:20]
            suggestion_items = [
                {"title": track["title"], "subtitle": track["artist"], "thumbnail": track["thumbnail"], "kind": "track", "track": track}
                for track in suggestions
            ]
            shelves.insert(1 if shelves else 0, {"title": "Suggestions", "kind": "suggestions", "tracks": suggestions, "items": suggestion_items})
    speed_dial = []
    seen_speed_dial = set()
    for shelf in shelves:
        if any(token in shelf["title"].lower() for token in ("listen again", "forgotten", "quick pick")):
            for track in shelf["tracks"]:
                if track["url"] not in seen_speed_dial:
                    seen_speed_dial.add(track["url"])
                    speed_dial.append(track)
                if len(speed_dial) >= 12:
                    break
        if len(speed_dial) >= 12:
            break
    for track in pick_source:
        if track["url"] not in seen_speed_dial:
            seen_speed_dial.add(track["url"])
            speed_dial.append(track)
        if len(speed_dial) >= 12:
            break
    if speed_dial and not any(_home_shelf_kind(shelf["title"]) == "speedDial" for shelf in shelves):
        speed_items = [
            {"title": track["title"], "subtitle": track["artist"], "thumbnail": track["thumbnail"], "kind": "track", "track": track}
            for track in speed_dial
        ]
        shelves.insert(min(2, len(shelves)), {"title": "Speed dial", "kind": "speedDial", "tracks": speed_dial, "items": speed_items})
    return json.dumps({"shelves": shelves}, ensure_ascii=False)


def get_music_history(limit: int = 100, cookie_file=None) -> str:
    """Return recent listening history immediately, without engagement lookups."""
    ytmusic = _build_authenticated_ytmusic(cookie_file)
    tracks = []
    for item in ytmusic.get_history() or []:
        track = _normalize_music_item(item)
        if track:
            tracks.append(track)
        if len(tracks) >= max(1, min(int(limit), 100)):
            break
    return json.dumps({"tracks": tracks}, ensure_ascii=False)


def add_music_history(video_id: str, cookie_file=None) -> str:
    """Best-effort write of one genuine Resonance listen to YT Music history."""
    video_id = _validated_music_video_id(video_id)
    ytmusic = _build_authenticated_ytmusic(cookie_file)
    song = ytmusic.get_song(video_id)
    response = ytmusic.add_history_item(song)
    status_code = getattr(response, "status_code", None)
    if status_code != 204:
        raise RuntimeError(f"YouTube Music history write failed with HTTP {status_code}")
    return json.dumps({"ok": True, "videoId": video_id, "statusCode": status_code}, ensure_ascii=False)


class StreamRequestCancelled(Exception):
    pass


def _check_cancelled(cancelled):
    if cancelled is not None and cancelled.get():
        raise StreamRequestCancelled("Stream request superseded")


def _make_ydl(extra=None, cookie_file=None, logger=None, cancelled=None):
    opts = dict(_BASE_OPTS)
    if _QUICKJS_PATH:
        opts["js_runtimes"] = {"quickjs": {"path": _QUICKJS_PATH}}
    if extra:
        opts.update(extra)
    if cookie_file:
        if not os.path.isfile(cookie_file):
            raise RuntimeError("The configured YouTube cookie file is unavailable")
        opts["cookiefile"] = cookie_file
    if logger:
        opts["logger"] = logger
    ydl = yt_dlp.YoutubeDL(opts)
    if cancelled is not None and hasattr(ydl, "urlopen"):
        original_open = ydl.urlopen

        def checked_open(request):
            _check_cancelled(cancelled)
            response = original_open(request)
            if cancelled.get():
                response.close()
                raise StreamRequestCancelled("Stream request superseded")
            return response

        ydl.urlopen = checked_open
    return ydl


def _extract_info(target, extra=None, download=False, cookie_file=None, transform=None,
                  prefer_guest=False, cancelled=None, can_fallback=None):
    """Extract with defaults, cookie-free android_vr, then web_embedded."""
    android_vr = dict(extra or {})
    android_vr["extractor_args"] = _ANDROID_VR_EXTRACTOR_ARGS
    web_embedded = dict(extra or {})
    web_embedded["extractor_args"] = _WEB_EMBEDDED_EXTRACTOR_ARGS
    attempts = ([(dict(extra or {}), None), (android_vr, None),
                 (dict(extra or {}), cookie_file), (web_embedded, cookie_file)]
                if prefer_guest and cookie_file else
                [(dict(extra or {}), cookie_file), (android_vr, None),
                 (web_embedded, cookie_file)])
    last_error = None
    for opts, attempt_cookie_file in attempts:
        _check_cancelled(cancelled)
        logger = _DiagnosticLogger()
        try:
            with _make_ydl(opts, cookie_file=attempt_cookie_file, logger=logger,
                           cancelled=cancelled) as ydl:
                info = ydl.extract_info(target, download=download)
                _check_cancelled(cancelled)
                if logger.account_cookies_invalid:
                    raise RuntimeError(logger.summary)
                return (transform(info, ydl) if transform else info), ydl
        except StreamRequestCancelled:
            raise
        except Exception as error:
            _check_cancelled(cancelled)
            detail = logger.summary
            message = str(error)
            last_error = (
                RuntimeError(f"{message} | {detail}")
                if detail and detail not in message
                else error
            )
            guest_auth_failure = (
                prefer_guest and cookie_file and attempt_cookie_file is None
                and any(marker in message.lower() for marker in (
                    "sign in to confirm", "login required", "private video", "age restricted"
                ))
            )
            if (can_fallback is not None and not can_fallback()) or (
                    not guest_auth_failure and not _should_try_alternate_player(last_error)):
                raise last_error
    raise last_error or RuntimeError(f"Could not extract: {target}")


# ── search ─────────────────────────────────────────────────────────────────────

def search(query: str, limit: int = 10, cookie_file=None, source=None) -> str:
    """Return a JSON array capped to the requested search result count."""
    result_limit = max(1, min(int(limit), 120))
    # YT Music's search endpoint returns parsed video results and follows its
    # continuation pages up to the requested limit. Guest search avoids reading
    # or copying browser cookies for each request.
    if source not in (None, "music", "youtube"):
        raise ValueError("Unknown search source")
    try:
        from ytmusicapi import YTMusic
        if source == "youtube":
            raise LookupError("Use regular YouTube search")
        items = YTMusic(language="en").search(query, filter="songs" if source == "music" else "videos", limit=result_limit)
        fast_results = [_normalize_music_item(item) for item in items]
        fast_results = [item for item in fast_results if item][:result_limit]
        if fast_results or source == "music":
            return json.dumps(fast_results, ensure_ascii=False)
    except Exception:
        if source == "music":
            raise
        pass  # Preserve yt-dlp's broader YouTube search as a fallback.
    opts = {
        "extract_flat": True,
        "skip_download": True,
    }
    # A flat search never extracts a video player. Running the android_vr and
    # web_embedded player fallbacks on search errors repeats the same request
    # and can turn a network failure into a minute-long wait.
    logger = _DiagnosticLogger()
    try:
        with _make_ydl(opts, cookie_file=cookie_file, logger=logger) as ydl:
            info = ydl.extract_info(f"ytsearch{result_limit}:{query}", download=False)
            if logger.account_cookies_invalid:
                raise RuntimeError(logger.summary)
    except Exception as error:
        detail = logger.summary
        if detail and detail not in str(error):
            raise RuntimeError(f"{error} | {detail}") from error
        raise

    results = []
    for entry in (info.get("entries") or []):
        title = entry.get("title") or "Unknown"
        uploader = (
            entry.get("uploader")
            or entry.get("channel")
            or entry.get("uploader_id")
            or "Unknown"
        )
        url = entry.get("webpage_url") or entry.get("url") or ""
        duration = entry.get("duration")
        thumbnail = entry.get("thumbnail") or ""
        thumbnails = entry.get("thumbnails") or []
        if thumbnails:
            thumbnail = (thumbnails[-1] or {}).get("url") or thumbnail
        results.append({
            "title": title,
            "uploader": uploader,
            "channel_id": entry.get("channel_id"),
            "url": url,
            "duration_seconds": int(duration) if duration else None,
            "thumbnail": thumbnail,
            "view_count": entry.get("view_count"),
            "upload_date": entry.get("upload_date"),
            "release_date": entry.get("release_date"),
            "like_count": entry.get("like_count"),
            "live_status": entry.get("live_status"),
            "availability": entry.get("availability"),
            "is_short": "/shorts/" in str(entry.get("original_url") or entry.get("webpage_url") or ""),
        })

    return json.dumps(results, ensure_ascii=False)


# ── get_metadata ───────────────────────────────────────────────────────────────

def get_metadata(url: str, cookie_file=None) -> str:
    """Return JSON object with title and artist for a single video."""
    opts = {
        "skip_download": True,
        "extract_flat": False,
    }
    info, _ = _extract_info(url, opts, cookie_file=cookie_file)

    title = info.get("title") or "Streaming Track"
    artist = (
        info.get("uploader")
        or info.get("channel")
        or info.get("uploader_id")
        or "YouTube"
    )
    thumbnail = info.get("thumbnail") or ""
    thumbnails = info.get("thumbnails") or []
    if thumbnails:
        thumbnail = (thumbnails[-1] or {}).get("url") or thumbnail
    return json.dumps({
        "title": title,
        "artist": artist,
        "url": info.get("webpage_url") or url,
        "channel_id": info.get("channel_id"),
        "duration_seconds": int(info["duration"]) if info.get("duration") else None,
        "thumbnail": thumbnail,
        "view_count": info.get("view_count"),
        "upload_date": info.get("upload_date"),
        "release_date": info.get("release_date"),
        "like_count": info.get("like_count"),
    }, ensure_ascii=False)


# ── get_playlist_metadata ────────────────────────────────────────────────────

def get_playlist_metadata(url: str, cookie_file=None) -> str:
    """Return compact, ordered metadata for a public YouTube playlist."""
    opts = {
        "skip_download": True,
        "extract_flat": "in_playlist",
        "noplaylist": False,
        "playlistend": 1000,
    }
    info, _ = _extract_info(url, opts, cookie_file=cookie_file)
    if not isinstance(info, dict) or not info.get("entries"):
        raise RuntimeError("YouTube did not return readable playlist metadata")

    entries = []
    for entry in info.get("entries") or []:
        if not isinstance(entry, dict):
            continue
        entries.append({
            "id": entry.get("id") or "",
            "title": entry.get("title") or "",
            "uploader": (
                entry.get("uploader")
                or entry.get("channel")
                or entry.get("artist")
                or ""
            ),
            "url": entry.get("webpage_url") or entry.get("url") or "",
            "duration_seconds": (
                int(entry["duration"]) if entry.get("duration") is not None else None
            ),
        })

    return json.dumps({
        "title": info.get("title") or info.get("playlist_title") or "YouTube Playlist",
        "entries": entries,
    }, ensure_ascii=False)


def get_first_thumbnail(query: str, cookie_file=None) -> str:
    """Search YouTube and return the first result's thumbnail URL."""
    opts = {
        "extract_flat": False,
        "skip_download": True,
    }
    info, _ = _extract_info(f"ytsearch1:{query}", opts, cookie_file=cookie_file)

    entries = info.get("entries") or []
    first = entries[0] if entries else info
    thumbnail = first.get("thumbnail") or ""
    thumbnails = first.get("thumbnails") or []
    if thumbnails:
        best = thumbnails[-1]
        thumbnail = best.get("url") or thumbnail

    return json.dumps(
        {
            "title": first.get("title") or "",
            "artist": first.get("uploader") or first.get("channel") or "",
            "thumbnail": thumbnail,
        },
        ensure_ascii=False,
    )


# ── get_stream_url ─────────────────────────────────────────────────────────────

def _stream_payload(info, ydl):
    if not isinstance(info, dict):
        raise RuntimeError("YouTube returned invalid stream data")
    selected = info
    requested = info.get("requested_downloads") or []
    if requested and isinstance(requested[0], dict):
        selected = requested[0]
    stream_url = selected.get("url") or info.get("url")
    if not stream_url or not stream_url.startswith(("http://", "https://")):
        raise RuntimeError("YouTube returned no playable stream URL")

    raw_headers = selected.get("http_headers") or info.get("http_headers") or {}
    headers = {
        str(key): str(value)
        for key, value in raw_headers.items()
        if value is not None
    }
    cookie_jar = getattr(ydl, "cookiejar", None)
    if cookie_jar is not None and hasattr(cookie_jar, "get_cookie_header"):
        cookie_header = cookie_jar.get_cookie_header(stream_url)
        if cookie_header:
            headers["Cookie"] = str(cookie_header)
    thumbnail = info.get("thumbnail") or ""
    return {
        "url": stream_url,
        "protocol": selected.get("protocol") or info.get("protocol") or "",
        "headers": headers,
        "title": info.get("title") or "",
        "artist": info.get("uploader") or info.get("channel") or "",
        "thumbnail": thumbnail,
    }


def get_stream_data(url: str, cookie_file=None, prefer_authenticated=False, cancelled=None) -> str:
    """Return the selected HTTP URL, required headers and transport protocol."""
    opts = {
        "skip_download": True,
        # Prefer a single seekable file and keep HLS as a fallback. Older
        # extractors may omit has_drm for ordinary media; explicit DRM is excluded.
        "format": "bestaudio[protocol=https][has_drm!=?true]/bestaudio[has_drm!=?true]/best[has_drm!=?true]",
        "no_playlist": True,
    }
    def prepare(info, ydl):
        payload = _stream_payload(info, ydl)
        try:
            _remember_audio_info(url, cookie_file, info, payload)
        except Exception:
            # Reuse is optional; unsupported extractor internals must never
            # prevent a perfectly playable stream from starting.
            pass
        return payload

    payload, _ = _extract_info(
        url, opts, cookie_file=cookie_file, transform=prepare,
        prefer_guest=not prefer_authenticated, cancelled=cancelled,
    )
    return json.dumps(payload, ensure_ascii=False)


def _video_stream_payload(info, ydl):
    selected = info.get("requested_formats") or [info]
    video = next((f for f in selected if f.get("vcodec") not in (None, "none")), None)
    audio = next((f for f in selected if f.get("acodec") not in (None, "none")), None)
    if not video or not audio:
        raise RuntimeError("This upload has no playable video and audio pair")
    def stream_headers(fmt):
        headers = dict(fmt.get("http_headers") or info.get("http_headers") or {})
        jar = getattr(ydl, "cookiejar", None)
        if jar is not None and hasattr(jar, "get_cookie_header"):
            cookie = jar.get_cookie_header(fmt["url"])
            if cookie:
                headers["Cookie"] = cookie
        return headers
    return {"videoUrl": video["url"], "audioUrl": audio["url"],
            "videoHeaders": stream_headers(video), "audioHeaders": stream_headers(audio)}


def get_video_stream_data(url, cookie_file=None, cancelled=None):
    opts = {"skip_download": True, "no_playlist": True,
            "format": "bestvideo[height<=720][has_drm!=?true]+bestaudio[has_drm!=?true]/best[height<=720][has_drm!=?true]"}
    payload, _ = _extract_info(url, opts, cookie_file=cookie_file, transform=_video_stream_payload,
                              prefer_guest=True, cancelled=cancelled)
    return json.dumps(payload, ensure_ascii=False)


def get_stream_url(url: str, cookie_file=None) -> str:
    """Compatibility wrapper for older native callers and bridge tests."""
    return json.loads(get_stream_data(url, cookie_file))["url"]


def test_access(url: str, cookie_file) -> str:
    if not cookie_file:
        raise RuntimeError("No YouTube cookies are configured")
    info, _ = _extract_info(
        url,
        {"skip_download": True, "no_playlist": True},
        cookie_file=cookie_file,
    )
    video_id = None
    if isinstance(info, dict):
        entries = info.get("entries") or []
        if entries:
            first = next((entry for entry in entries if isinstance(entry, dict)), None)
            video_id = first.get("id") if first else None
        else:
            video_id = info.get("id")
    if not video_id:
        raise RuntimeError("YouTube did not return a valid video during the access test")
    return json.dumps({"ok": True, "id": str(video_id)}, ensure_ascii=False)


# ── download ───────────────────────────────────────────────────────────────────

def download(url: str, output_dir: str, event_sink, cookie_file=None, include_cover=True, cancelled=None, economical=False) -> None:
    """
    Download audio to output_dir, reporting progress via event_sink.

    event_sink.success(msg) is called with:
      "progress:<percent>:<message>"
      "track-json:<base64 UTF-8 JSON payload>"
      "done"
      "error:<message>"
    """
    import os
    import math
    from urllib.request import Request, urlopen

    def unicode_text(value) -> str:
        """Normalize downloader/filesystem values without dropping Unicode."""
        if value is None:
            return ""
        if isinstance(value, bytes):
            try:
                return value.decode("utf-8")
            except UnicodeDecodeError:
                # Some extractors/device code pages still surface legacy bytes.
                # Latin-1 is a lossless byte mapping and is preferable to either
                # throwing or stripping non-ASCII characters.
                return value.decode("latin-1")
        text = str(value)
        return text.encode("utf-8", errors="replace").decode("utf-8")

    def track_event(filepath, title, artist, cover_path, video_id) -> str:
        payload = {
            "path": unicode_text(filepath),
            "title": unicode_text(title),
            "artist": unicode_text(artist),
            "coverPath": unicode_text(cover_path),
            "videoId": unicode_text(video_id),
        }
        encoded = base64.b64encode(
            json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        ).decode("ascii")
        return f"track-json:{encoded}"

    output_template = os.path.join(output_dir, "%(title)s [%(id)s].%(ext)s")

    current_item = [1]
    total_items = [1]

    last_progress = [0.0]

    def progress_hook(d):
        _check_cancelled(cancelled)
        status = d.get("status")
        if status == "downloading":
            import time
            now = time.monotonic()
            if now - last_progress[0] < 0.2:
                return
            last_progress[0] = now
            # Only transfer numbers cross the channel; never extractor metadata.
            def numeric(key):
                value = d.get(key)
                return value if isinstance(value, (int, float)) and math.isfinite(value) and value >= 0 else None
            event_sink.success("resonance_transfer:" + json.dumps({
                "downloadedBytes": numeric("downloaded_bytes"), "totalBytes": numeric("total_bytes"),
                "estimatedTotalBytes": numeric("total_bytes_estimate"), "bytesPerSecond": numeric("speed"),
                "etaSeconds": numeric("eta"),
            }, separators=(",", ":")))
            pct_str = d.get("_percent_str", "0%").strip().replace("%", "")
            try:
                pct = float(pct_str)
            except ValueError:
                pct = 0.0
            prefix = (
                f"({current_item[0]}/{total_items[0]}) "
                if total_items[0] > 1
                else ""
            )
            msg = f"progress:{pct:.1f}:{prefix}Downloading... {pct:.1f}%"
            event_sink.success(msg)
        elif status == "finished":
            prefix = (
                f"({current_item[0]}/{total_items[0]}) "
                if total_items[0] > 1
                else ""
            )
            event_sink.success(f"progress:99.0:{prefix}Processing audio...")
            filepath = unicode_text(os.fsdecode(
                d.get("filename") or d.get("info_dict", {}).get("filepath", "")
            ))
            info = d.get("info_dict", {})
            if filepath:
                title = info.get("title") or ""
                artist = info.get("uploader") or info.get("channel") or info.get("artist") or ""
                video_id = info.get("id") or ""
                cover_path = ""
                thumbnail_url = info.get("thumbnail")
                if thumbnail_url and include_cover:
                    try:
                        cover_path = filepath + ".cover"
                        request = Request(thumbnail_url, headers={"User-Agent": "Mozilla/5.0"})
                        event_sink.success("progress:99.0:Loading cover art…")
                        with urlopen(request, timeout=4) as response:
                            content = response.read(2 * 1024 * 1024 + 1)
                        if len(content) > 2 * 1024 * 1024:
                            raise ValueError("Thumbnail exceeds download limit")
                        with open(cover_path, "wb") as cover:
                            cover.write(content)
                    except Exception:
                        try:
                            if os.path.isfile(cover_path):
                                os.remove(cover_path)
                        except OSError:
                            pass
                        cover_path = ""
                _check_cancelled(cancelled)
                event_sink.success(track_event(filepath, title, artist, cover_path, video_id))
                current_item[0] += 1

    def postprocessor_hook(d):
        _check_cancelled(cancelled)
        if d.get("status") == "finished":
            filepath = d.get("info_dict", {}).get("filepath") or d.get("filepath", "")
            if not filepath:
                return
            info = d.get("info_dict", {})
            title = info.get("title") or ""
            artist = (
                info.get("uploader")
                or info.get("channel")
                or info.get("artist")
                or ""
            )
            event_sink.success(track_event(filepath, title, artist, "", info.get("id") or ""))
            current_item[0] += 1

    opts = {
        # Prefer a directly downloadable audio file. HLS/DASH merging would
        # make yt-dlp look for an external ffmpeg binary, which does not exist
        # in the Android Python runtime; Flutter converts the result afterward.
        "format": ("bestaudio[abr<=96][has_drm!=?true]/worstaudio[has_drm!=?true]/" if economical else "") + "bestaudio[has_drm!=?true]/best[has_drm!=?true]",
        "continuedl": not economical,
        "outtmpl": output_template,
        "concurrent_fragment_downloads": 4,
        "progress_hooks": [progress_hook],
        # Keep valid Unicode. yt-dlp still replaces only separators/control
        # characters which are actually invalid for the target filesystem.
        "restrictfilenames": False,
        "windowsfilenames": False,
        # Conversion is handled by the app's bundled FFmpegKit library.
        # Never ask yt-dlp to locate desktop ffmpeg/ffprobe executables on Android.
        "yes_playlist": True,
        "extractor_retries": 1,
        "socket_timeout": 10,
        "retries": 3,
        "fragment_retries": 3,
    }

    try:
        _check_cancelled(cancelled)
        event_sink.success("progress:0:Finding audio...")
        cached = None if economical else _take_audio_info(url, cookie_file)
        def can_retry():
            return current_item[0] == 1

        def extract_download():
            result, _ = _extract_info(url, opts, download=True, cookie_file=cookie_file,
                                      prefer_guest=True, cancelled=cancelled, can_fallback=can_retry)
            return result

        for attempt in range(2):
            _check_cancelled(cancelled)
            try:
                if cached is not None:
                    try:
                        with _make_ydl(opts, cancelled=cancelled) as ydl:
                            info = ydl.process_ie_result(cached, download=True)
                    except Exception as error:
                        _check_cancelled(cancelled)
                        if not can_retry() or _is_rate_limited(error):
                            raise
                        event_sink.success('progress:0:Refreshing audio link...')
                        # Fresh extraction may select a different encoding.
                        opts['continuedl'] = False
                        info = extract_download()
                    finally:
                        cached = None
                else:
                    info = extract_download()
                break
            except Exception as error:
                _check_cancelled(cancelled)
                # A failed initial connection is not retried by yt-dlp's media
                # retries. Retry it once, but never replay completed items or
                # hammer an account/rate-limit/permanently unavailable error.
                if attempt or not can_retry() or not _is_transient_network_failure(error):
                    raise
                # A fresh extractor can select another encoding for the same
                # filename. Avoid appending bytes to the previous partial file.
                opts['continuedl'] = False
                event_sink.success("progress:0:Connection dropped. Retrying...")
                time.sleep(0.5)
        entries = info.get("entries") if info else None
        if entries:
            total_items[0] = len(list(entries))
        _check_cancelled(cancelled)
        event_sink.success("done")
    except StreamRequestCancelled:
        event_sink.success("cancelled")
    except Exception as e:
        if cancelled is not None and cancelled.get():
            event_sink.success("cancelled")
            return
        event_sink.success(f"error:{unicode_text(e)}")
