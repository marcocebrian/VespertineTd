# This fork is about getting more out of TIDAL in Vespertine

<p align="center">
  <img src="docs/screenshots/tour.gif" width="800" alt="Vespertine's main window">
</p>

This is an unofficial fork of [Vespertine](https://github.com/vespertineapp/Vespertine), the free, open-source Mac player for surround and hi-res music by [Alexander Szeremeta](https://github.com/szeremeta1). The player, its sound and its library are his work. Vespertine now plays TIDAL itself, built from this fork's integration with permission; this fork follows his latest release and adds what his doesn't. If you don't need these extras, use the [original](https://github.com/vespertineapp/Vespertine), and consider [sponsoring him](https://github.com/sponsors/szeremeta1).

## What this fork adds

- **Downloads, only when you ask.** Download a TIDAL song, album, playlist or mix to a folder you choose. Files are tagged (ISRC, cover, ReplayGain) and play offline. A downloaded song and its TIDAL copy are the same song in your library. Nothing else is kept on disk.
- **Your edits go back to TIDAL.** Add, remove or reorder songs in a TIDAL playlist, rename or delete it, make a new one, or heart a song, and TIDAL gets the change. Edits made offline wait, even through a quit, and are sent in order. If the playlist changed on TIDAL meanwhile, TIDAL's version is read first, so nothing is overwritten.
- **My Mixes and New Releases.** Your TIDAL mixes with their covers, and the last six months of albums by artists you've hearted.
- **Track Radio.** Start a radio from any TIDAL song, or from a file you also have on TIDAL. It plays songs like it, picked by TIDAL.
- **TIDAL in the inspector.** Ids, the quality TIDAL lists, ISRC, UPC, copyright, credits by role, and TIDAL's lyrics.
- **Analysis of TIDAL songs.** Check a TIDAL song's real bit depth, upsampling, lossy origins and spectrum, like a file's. It is read into a temporary file that is deleted afterwards.
- **Updates come from this fork.** The app checks this repository's releases, never the original's.

All of it sits behind TIDAL's switch in Settings › Library, which is off by default. While it's off, the app behaves exactly like the original.

> [!IMPORTANT]
> **This is not a hack.** It requires a paid TIDAL subscription and signing in through TIDAL's official login page. It plays and downloads only what your own account can already play. Nothing is unlocked or bypassed.

TIDAL support uses TIDAL's unofficial API. It isn't affiliated with or endorsed by TIDAL.

## Install

Download the DMG from [Releases](https://github.com/marcocebrian/VespertineTd/releases/latest). macOS 14.4 or later, Apple silicon or Intel.

The DMG is not signed with a Developer ID or notarized, so macOS blocks it the first time. Right-click Vespertine in Applications and choose Open, or run:

```sh
xattr -dr com.apple.quarantine /Applications/Vespertine.app
```

## License

GPL-3.0, like the original. See [LICENSE](LICENSE).
