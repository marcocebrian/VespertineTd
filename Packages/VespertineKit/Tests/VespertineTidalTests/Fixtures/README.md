# TIDAL test fixtures

Everything here is fictional: made-up ids, names and ISRCs ("The Vesper Quartet", the ZZ prefix), and synthesized tones.
Nothing was fetched from TIDAL.

`api/catalogue.json`: a small catalogue shaped like the answers of TIDAL's private v1 API as open-source TIDAL clients
document them (tracks, albums, artists, playlists and their items), with the extra fields, nulls and mixed number and
string ids real answers have. The fake TIDAL (`FakeTidal.swift`) serves it a page at a time.

`dash/hires` and `dash/cd`: made by `docs/fixtures/make-tidal-dash-fixtures.sh`. Each is `source.flac` (FFmpeg's FLAC
encoder) and the same FLAC frames muxed by FFmpeg into fragmented-MP4 DASH: `init.mp4` (a `fLaC` sample entry with its
`dfLa` box), `segment-1.m4s` to `segment-3.m4s` (moof and mdat, one FLAC frame per sample) and `manifest.mpd`.

- `hires`: 1.25 s, 24-bit 96 kHz stereo, L 440 Hz, R 550 Hz at -6 dB, 0.4 s segments (40960, 40960, 38080 samples).
- `cd`: 0.75 s, 16-bit 44.1 kHz stereo, L 330 Hz, R 495 Hz at -6 dB, 0.3 s segments (16384, 16384, 307 samples).

`aac/source.m4a`: made by the same script. 1 s of 44.1 kHz stereo tones (L 330 Hz, R 495 Hz) as AAC-LC at 128 kb/s in MP4,
by Apple's encoder (`afconvert`): a High song's one file.
