# Resonance 5.1.1

## YouTube playback and downloads

- Updated the YouTube downloader on Windows and Android and upgraded Android’s bundled Python runtime.
- Fixed some playable tracks being rejected before a download could start. Streams refresh links that are about to expire and recover more reliably from temporary connection problems.
- Downloads can retry once after an initial connection failure. Android’s playback error details now show the underlying cause when available.

## Library

- Add a whole album to an existing or new playlist from **Browse library → Albums**. Use a track’s menu to add just that song. Adding an album skips duplicate file entries.
