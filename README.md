# This fork is about TIDAL in Vespertine

<p align="center">
  <img src="docs/screenshots/tour.gif" width="800" alt="Vespertine's main window">
</p>

This is an unofficial fork of [Vespertine](https://github.com/vespertineapp/Vespertine), the free, open-source Mac player for surround and hi-res music by [Alexander Szeremeta](https://github.com/szeremeta1). The player, its sound and its library are his work. This fork adds TIDAL on top and follows his latest release. If you don't need TIDAL, use the [original](https://github.com/vespertineapp/Vespertine), and consider [sponsoring him](https://github.com/sponsors/szeremeta1).

## What this fork changes

- **TIDAL, off by default.** Switch it on in Settings › TIDAL. While it's off, the app behaves exactly like the original.
- **Through Vespertine's own sound chain.** TIDAL tracks get the same signal path, EQ, room correction, gapless playback and network/AirPlay output as your files. Hi-res arrives as DASH segments, which the app joins back into plain FLAC.
- **One library.** TIDAL favorites and playlists sit beside your files, and favorites and playlists sync both ways. Search, My Mixes and New Releases have their own pages.
- **Downloads only when you ask.** Download a song, album or playlist to a folder you choose for offline play. Nothing else is kept on disk.
- **Updates come from this fork.** The app checks this repository's releases, never the original's (they have no TIDAL).

> [!IMPORTANT]
> **This is not a hack.** It requires a paid TIDAL subscription and signing in through TIDAL's official login page. It plays only what your own account can already play, and nothing is unlocked or bypassed.

TIDAL support uses TIDAL's unofficial API, ported from [python-tidal](https://github.com/tamland/python-tidal). It isn't affiliated with or endorsed by TIDAL.

## Install

Download the DMG from [Releases](https://github.com/marcocebrian/VespertineTd/releases/latest). macOS 14.4 or later, Apple silicon or Intel.

The DMG is not signed with a Developer ID or notarized, so macOS blocks it the first time. Right-click Vespertine in Applications and choose Open, or run:

```sh
xattr -dr com.apple.quarantine /Applications/Vespertine.app
```

## License

GPL-3.0, like the original. See [LICENSE](LICENSE).
