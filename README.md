<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/logo.svg">
    <img src="docs/brand/logo-on-light.svg" width="440" alt="Vespertine">
  </picture>
</p>

<p align="center">
  <strong>The free, open-source Mac player for surround and hi-res music collections, and now for TIDAL.</strong>
</p>

<p align="center">
  <a href="https://github.com/vespertineapp/Vespertine/releases/latest"><strong>Download the DMG</strong></a> or <code>brew install --cask szeremeta1/tap/vespertine</code> · macOS 14.4+ · Apple silicon and Intel<br>
  Signed and notarized · no account, no telemetry · <a href="https://vespertineapp.com/">Website</a> · <a href="https://vespertineapp.com/press.html">Press kit</a> · <a href="https://vespertineapp.com/privacy.html">Privacy</a> · <a href="https://github.com/sponsors/szeremeta1">Sponsor</a>
</p>

- **One library for stereo and surround.** FLAC, DSD, SACD and DVD-Video images, DTS CDs, TrueHD, DTS-HD MA and Atmos, listed once.
- **A signal path you can check.** Every step from the file to your DAC, read back from Core Audio. BIT-PERFECT appears only when the [conditions in code](Packages/VespertineKit/Sources/VespertineAudio/SignalPath.swift) are met.
- **TIDAL through the same path (new in 1.4, unofficial beta).** Max streams up to 24-bit/192 kHz, put back together frame for frame, so your DAC switches to each song's rate and BIT-PERFECT is possible, as for a file.
- **Surround where you listen.** Spatial Audio on AirPods, an AV receiver over HDMI, several USB DACs as one speaker system (beta), and room correction measured in your room.
- **A collection worth looking at.** Albums on a 3D carousel, shelf or record crate, a photoreal turntable that plays the song, and lyrics that follow along.

<p align="center">
  <a href="https://github.com/vespertineapp/Vespertine/releases/latest"><img src="https://img.shields.io/github/v/release/vespertineapp/Vespertine?label=download&color=c8a765" alt="Latest release"></a>
  <a href="https://github.com/vespertineapp/Vespertine/actions/workflows/ci.yml"><img src="https://github.com/vespertineapp/Vespertine/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI status"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-1f1f1f" alt="GPL-3.0"></a>
</p>

<p align="center">
  <a href="https://u24.gov.ua/"><img src="https://img.shields.io/badge/Stand_with-Ukraine-ffd700?labelColor=0057b7" alt="Stand with Ukraine"></a><br>
  <sub><strong>Vespertine stands with Ukraine.</strong> Please donate through <a href="https://u24.gov.ua/">United24</a>, <a href="https://savelife.in.ua/en/donate-en/">Come Back Alive</a> or <a href="https://www.razomforukraine.org/donate/">Razom for Ukraine</a>, or see <a href="https://stand-with-ukraine.pp.ua/">more ways to help</a>.</sub>
</p>

<p align="center">
  <img src="docs/screenshots/tour.gif" width="800" alt="Vespertine's bit-perfect signal path on a Fosi Audio ZD3, room correction measured in a real room, DSD over DoP, stereo and 5.1 versions listed once, 7.1 as head-tracked Spatial Audio on AirPods Max, albums as records in a 3D row, and the Visualizer's photoreal turntable">
</p>

<p align="center">
  <a href="#tidal-new-in-14">TIDAL</a> · <a href="#what-makes-it-different">What makes it different</a> · <a href="#the-sound">The sound</a> · <a href="#the-collection">The collection</a> · <a href="#the-room">The room</a> · <a href="#around-the-house">Around the house</a> · <a href="#everything-else">Everything else</a> · <a href="#compared-with-other-mac-players">Compared</a> · <a href="#known-limitations">Limitations</a>
</p>

## TIDAL (new in 1.4)

Your own TIDAL subscription, played by the same engine as your files. It is an **unofficial beta, off by default**: turn it on in Settings › Library › TIDAL (or on Setup's "More ways to play" page) and sign in. You need a paid TIDAL subscription of your own.

- **Your music and the whole catalogue.** The sidebar gets a TIDAL section with My Collection (your hearted songs and albums) and your TIDAL playlists. Search gets a Library | TIDAL switch that searches TIDAL's artists, albums and songs. Album and artist pages from the catalogue play without adding anything to your library, and Add to My Collection hearts an album on TIDAL and brings it in.
- **Max, put back together untouched.** Choose Max (up to 24-bit/192 kHz FLAC, the default), Lossless (16-bit/44.1 kHz FLAC) or High (AAC). TIDAL sends hi-res FLAC in DASH segments; Vespertine joins the FLAC frames back into a plain FLAC stream without changing them, so the decoder sees what it would see in a file.
- **Your DAC at the song's own rate.** The device switches to each TIDAL song's sample rate, exclusive (hog) mode and integer mode work as they do for files, and BIT-PERFECT appears under the same conditions as for a FLAC file. AAC never reads BIT-PERFECT.
- **A signal path that names the stream.** Its first row says what TIDAL actually sent, for example "From TIDAL · Max (24-bit/192 kHz, FLAC, rewrapped from DASH)". If TIDAL refuses the tier you chose and a lower one plays, the path says so.
- **The rest of the player still applies.** Gapless playback, the equalizer, room correction and Speaker Groups (several USB DACs as one output) work on TIDAL songs as they do on files, and the signal path shows each one.
- **Badges that don't overpromise.** An album's or song's badge (MAX, LOSSLESS) never shows more than you'll get: not above the quality you chose, and not above what your sign-in allows.
- **Your password stays with TIDAL.** Sign in on TIDAL's own page, in a window that keeps nothing (this one gets Max), or with a short code at TIDAL's site on any device (TIDAL limits that one to Lossless, and Settings says so). Only the sign-in is kept, in your login Keychain.
- **Nothing is downloaded or kept.** Songs stream through the temporary playback cache and are deleted when they're done. No downloads, no offline copies.
- **Dolby Atmos from TIDAL is coming.**
- **On your iPhone or iPad,** the remote shows TIDAL songs with a "Plays on the Mac" mark and controls them there.

> **Please read this before you turn it on.** TIDAL hasn't made or approved this. Vespertine uses the same private interface TIDAL's own apps use, so it can stop working whenever TIDAL changes it, and TIDAL could limit an account that uses an unofficial player. Nothing protected is worked around. "Tell TIDAL what I play" is its own switch, off by default, and in this beta it sends nothing even when on. [How it works, and what is and isn't verified](docs/STREAMING.md#tidal-unofficial-beta).

## What makes it different

Plenty of Mac players are bit-perfect. These are the things Vespertine does that most don't:

- **It shows its work.** The signal path is read back from Core Audio, not assumed, and the BIT-PERFECT conditions are in the source, with tests, a [loopback test](docs/LOOPBACK.md) you can run yourself and a [verification guide](docs/VERIFICATION.md). A TIDAL stream gets the same scrutiny as a file.
- **Surround is first class.** SACD and DVD-Video images, DTS CDs, TrueHD, DTS-HD MA and Atmos sit in the same library as your stereo albums, and the right version plays for the output you have: AirPods, an AV receiver, or several USB DACs placed in a 3D room.
- **It measures your room.** Room correction with a USB microphone, designed in the app from your own measurement, not only imported.
- **It tells you when hi-res isn't.** Padded bit depths, upsampled masters and lossy sources are flagged, with the evidence.
- **It's yours.** Free, GPL-3.0, no account, no telemetry, no subscription (TIDAL is the one exception, and only if you add your own). In English and 44 more languages.

## The sound

- **A signal path you can check.** Decoding, resampling, mixing, gain and output format are shown for every track, read back from Core Audio. BIT-PERFECT appears only when the [conditions in code](Packages/VespertineKit/Sources/VespertineAudio/SignalPath.swift) are met, and when something changed the samples it says what. A built-in [loopback test](docs/LOOPBACK.md) checks the software path sample by sample, and Copy Signal Path puts the whole path into a bug report or forum post as text.
- **Native DSD.** DSF and DSDIFF from DSD64 to DSD512, including DST-compressed files, go out as DoP to DACs that take it (up to DSD256 on the DACs tried), or convert to high-rate PCM. A 5-second test finds out whether your DAC takes native DSD.
- **Disc images, played directly.** SACD `.iso` images (stereo and multichannel, DST or plain) and DVD-Video LPCM (`.iso` or a `VIDEO_TS` folder) play straight from the image, with nothing mounted or extracted.
- **Stereo and surround in one library.** SACD 5.1, multichannel FLAC, DTS CDs, TrueHD and DTS-HD MA sit next to your stereo albums. A song you have in stereo and in surround or Dolby Atmos, on one album or across editions of it, is listed once, and your output picks the version that plays: surround on AirPods or a multichannel device, stereo on a stereo DAC.
- **Spatial Audio for your own files.** Local surround plays through Apple's Spatial Audio renderer on AirPods (head-tracked where macOS provides it), with Atmos objects rendered from Dolby Digital Plus. Surround can also be exported as binaural stereo or multichannel ALAC.
- **Surround on an AV receiver.** Over HDMI, 5.1 and 7.1 files land on their own speakers with the samples unchanged, and Dolby Digital, Dolby Digital Plus and DTS go out for the receiver to decode. Checked on one receiver, an Onkyo TX-NR717, with a capture of every HDMI channel ([details](docs/DEVICES.md)).
- **Fake hi-res detection.** Flags 16-bit audio padded to 24, likely upsampled masters and likely lossy sources, with the measurements behind each verdict. `vespertine-analyze` runs the same analysis on a Linux server next to your files.

<p align="center">
  <img src="docs/screenshots/bit-perfect-fosi-zd3-24-96.png" width="800" alt="Vespertine playing a 24-bit / 96 kHz FLAC on a Fosi Audio ZD3: the Now Playing inspector shows the BIT-PERFECT and EXCLUSIVE badges and the signal path from the source and decoder to the DAC's native 96 kHz rate, unity volume and exclusive access">
</p>

## The collection

- **Albums in 3D.** Any albums page, and Favorites, can swap its grid for a Carousel of covers on a mirror floor, CD Cases with the disc sliding out, Records in their sleeves, a CD Shelf of spines or a Record Crate to flip through. Swipe, scroll, use the arrow keys or type a name; your filters and sort order still apply. Optional: the grid stays the default.
- **A turntable that plays the song.** The Visualizer's Vinyl style is a photoreal record and tonearm on one of five turntables, seen from four camera views. The needle sets down when the song starts and reaches the run-out as it ends, and the cover stands beside the deck. Nothing in it flashes with the music.
- **Lyrics.** Plain or synced, from the file's tags or a `.lrc` or `.txt` beside it, and optionally from LRCLIB for songs that have none (off by default). They show in Now Playing, in a big Lyrics window over the cover, or as a Visualizer style; click a synced line to play from there. The iPhone and iPad app shows them too, asking the Mac.
- **More to watch.** Spectrum bars, a spectrogram, club lights, a goniometer and oscilloscope, particles, mirrored bars, and VU and PPM meters modelled on real broadcast, studio and tape-deck instruments. The Visualizer reads a copy of what the DAC gets and never touches the sound. [How it works](docs/VISUALIZER.md).
- **Your folders, too.** Each source opens in the sidebar to its folders, nested as they are on disk, next to albums, artists, songs and genres with combinable filters.

<p align="center">
  <img src="docs/screenshots/albums-3d-records.png" width="800" alt="Vespertine's Albums page in the Records view: album sleeves standing in a row on a dark mirror floor, with Daft Punk's Random Access Memories in front, its record half out of the sleeve, and Play and Go to Album buttons under its title">
</p>

<p align="center">
  <img src="docs/screenshots/albums-3d-cases.png" width="49%" alt="The CD Cases view: jewel cases in a row, with Pink Floyd's The Dark Side of the Moon in front and its disc sliding out">
  <img src="docs/screenshots/albums-3d-crate.png" width="49%" alt="The Record Crate view: a wooden crate of sleeves, with Michael Jackson's Thriller lifted out and its record showing above the sleeve">
</p>

<p align="center">
  <img src="docs/screenshots/visualizer-vinyl.png" width="800" alt="The Visualizer's Vinyl style, seen at eye level: a black studio turntable with strobe dots on its platter playing Daft Punk's Touch, the tonearm in the groove part-way through the song, and the Random Access Memories cover standing on a stand beside the deck">
</p>

## The room

### Room correction

Measure your room with a UMIK-1 (or another calibrated USB microphone) from one to five listening spots. Vespertine plays sweeps through one speaker at a time and designs filters for each speaker from the measurement. They are cut-dominant: they take down the room's peaks and boost broad dips only gently. The same measurement sets each speaker's delay and level, so they all reach your seat together and at the same loudness.

- **Targets:** Warm (the default), Gentle tilt or Flat, for the bass only or the full range. Change the target and redesign the filters without measuring again.
- **Import and export:** REW and Equalizer APO filters (each speaker's delay, level and filters) in, Equalizer APO text out. Impulse responses (WAV, AIFF, CAF or FLAC) play by convolution.
- **Stereo and 5.1** (5.1 is tested with simulated rooms and imported profiles, not yet in a real 5.1 room).
- **Profiles:** keep several for each output and switch between them, in a Guided or an Advanced view.
- **See the change:** the Room Portrait shows the speakers, your seat and each microphone spot as it's measured, and the Curve Reveal turns the measured response into the predicted one. A before/after switch compares them. "After" is predicted, not measured.
- **Off by default.** Playback is bit-perfect while it's off. While it's on, the signal path says ROOM CORRECTION.

**Measured in a real room:** a stereo pair on a Fosi Audio ZD3, measured with a UMIK-1 (its serial number is blacked out), with the Warm target. The thin lines are the measurement, the bold lines the predicted result, and the window scrolls on to each speaker's delay, level and filters.

<p align="center">
  <img src="docs/screenshots/room-correction-fosi-zd3.png" width="560" alt="Vespertine's Room Correction window for a Fosi Audio ZD3, with room correction on and Keep native DSD ticked. The stereo profile measured with a UMIK-1 microphone, its serial number blacked out, shows the measured and predicted response of the left and right speakers against the Warm target, with a room peak near 125 Hz flattened in the predicted result, and the window scrolling on to each speaker's delay, level and filters">
</p>

[How room correction works](docs/ROOM-CORRECTION.md)

### Speaker Groups (beta)

Two or more USB DACs, played as one multichannel system: a Fosi ZD3 and a FiiO K11 as the front and back pairs of a quad, for example. One DAC, the clock leader, sets the time; every other DAC is resampled by a few millionths to follow it, so the speakers stay together without the image drifting.

- **Your room, in three dimensions.** Drag the speakers and your seat to where they are in a room you can turn, zoom, or look at from above, the back or the side. Each speaker's distance, angle, delay and level are worked out from it, so every speaker reaches the seat together.
- **Layouts from stereo to 9.1.6,** up to 16 output channels, with an Identify button that plays quiet pink noise on one channel of one DAC to check the wiring, and level, delay and polarity for each speaker.
- **Surround placed by where your speakers stand.** Stereo, 5.1 and 7.1 files, and the channel bed of a Dolby Digital Plus Atmos file, are routed to the speakers you actually have. Fill the room makes every speaker play the whole song for a room where people listen from anywhere. TIDAL songs play to a group like files do.
- **A signal path that stays honest.** Only the clock leader's channels can be bit-perfect, and the signal path says which DAC got what.
- **Mac Sound Output (beta).** A group can become an output of the Mac under the name you gave it, so a browser, the TV app or a video player can play stereo, 5.1 or 7.1 to it. [Details and limits](docs/MAC-SOUND-OUTPUT.md).

<p align="center">
  <img src="docs/screenshots/speaker-groups-setup.png" width="800" alt="The room in Vespertine's Speaker Group editor: a room drawn in three dimensions, 5.2 by 4.4 metres with a 2.5 metre ceiling, with front left and right speakers on stands in one colour for the first DAC, back left and right speakers in another for the second, and the listening seat between them. Above it are the 3D, From above, From the back and From the side views; below it the room's width, depth, ceiling and ear height, and the choice between One seat and Fill the room">
</p>

<sub>The room is cut from the editor of a demonstration group, which the app can make for screenshots. Its two outputs carry the names of the DACs this was tried on by hand, but no DAC was connected: it shows the screen, not a measurement of real DACs.</sub>

> **This is a beta.** It is off by default, behind one switch in Settings › Playback › Speaker Groups (beta), and with the switch off nothing about playback changes. It is covered by automated tests and tests against virtual devices, and has been tested by hand on one real pair of DACs (a Fosi Audio ZD3 and a FiiO K11). Hand testing is not a measurement, and a group is PCM only: DSD is converted, and Dolby and DTS are decoded rather than passed through. [How it works, a demo video, and everything that is and isn't verified](docs/SPEAKER-GROUPS.md).

## Around the house

Everything here is optional and off until you switch it on.

- **TIDAL (unofficial, beta).** Your own subscription, through the same engine and signal path as a file: [above](#tidal-new-in-14), and in detail in [Streaming](docs/STREAMING.md#tidal-unofficial-beta).
- **Network Players (Sonos and UPnP, beta).** Sonos rooms and UPnP AV and OpenHome players on your network (moOde, Volumio, streamers) are listed as outputs. A player gets the original file. If the equalizer, room correction, ReplayGain or Vespertine's volume is in use, it gets 24-bit FLAC made after that processing, and the signal path says so. Sonos plays stereo up to 24-bit / 48 kHz: a song above that is resampled to 48 or 44.1 kHz, surround is folded to stereo, and the output list says what each output will get before you choose it. Not yet tested on a real Sonos. Details: [Output routes](docs/output-routes.md).
- **AirPlay Players (beta).** AirPlay receivers are listed as outputs too, AirPlay 2 ones included. A receiver that asks for a password or shows a code is asked once, and the answer is kept in your keychain. A CD-quality file goes out as its own samples in ALAC; everything else is converted, and the signal path says which. An Apple TV 4K is sent 24-bit / 48 kHz for anything above CD quality. Receivers that show covers get the album art.
- **Music Servers (OpenSubsonic, beta).** The music on your own Navidrome, Gonic or Airsonic server gets its own section in the sidebar and plays through the same engine and signal path as a file. If the server converts a song, the signal path says "Converted by the server" and the badge is not BIT-PERFECT.
- **Receive from Other Apps (beta).** Control apps such as mconnect and BubbleUPnP list this Mac as a player and send it music, which plays on the output you chose with the same signal path as a file. Your own queue waits and comes back afterwards.
- **A remote for your phone.** Play, queue, browse and search from a phone, a tablet or any browser on your network, and add the page to a home screen to open it like an app. Phones pair with a QR code or a 6-digit code, each with its own key. Off by default, in Settings › Remote.

Receive from Other Apps and Music Servers have been tested with Vespertine's own test control point and test server, not yet with real control apps or servers. Reports are wanted. [Streaming in detail](docs/STREAMING.md).

**On iPhone and iPad.** Vespertine for iPhone and iPad is a separate app on its own schedule. It is a remote for the Mac, and it can also play the Mac's library on the phone itself. It can set the Mac's equalizer, room correction, Spatial Audio and balance. Everything else on this page is about the Mac app.

## Everything else

- **Output:** Switches your DAC to each file's sample rate, with exclusive (hog) mode, integer mode and an option to send 16-bit files as 16-bit. Remembers your DAC and falls back to the best connected output when it's unplugged. Lossless 24-bit / 48 kHz on AirPods Max over USB-C. Every output in the list says what it will play before you choose it.
- **EQ:** A 20-band parametric EQ that imports AutoEQ and Equalizer APO presets per output. It's off by default, and when it is on the signal path says EQUALIZER.
- **Library:** Albums, artists, songs and genres with combinable filters, smart playlists in units like 24-bit and 88.2 kHz, gapless CUE-sheet albums, and favorites. Choose and sort your columns, with play counts, skips and ratings that survive a rescan or a moved file. Imports M3U and Apple Music playlists, play counts and favorites.
- **Metadata:** A tag editor that backs up every file before writing, with MusicBrainz and cover art lookup.
- **Network shares:** SMB, NFS and WebDAV, with caching and Keep Offline. Library scans step aside for the song you're playing.
- **Transitions:** Crossfade, Smart Mix or Live Set blend one song into the next. Albums, CUE sheets and SACDs always play gapless, and with the switch off every song plays as before, bit for bit. [Details](docs/TRANSITIONS.md).
- **Playback speed:** An optional control plays music from half to double speed with the pitch following, like a turntable at another speed. Off by default, and bit-perfect at 1.00×.
- **Sound:** A left/right balance for each output that changes nothing while centered, ReplayGain, and Spatialize stereo, which upmixes stereo to 5.1 for Spatial Audio or a multichannel output.
- **Everyday:** Mini player, menu-bar extra, media keys, an optional Discord status with cover and format, ListenBrainz scrobbling, a Mac that stays awake while music plays, a short setup assistant and automatic updates.
- **Speaks your language.** English and 44 more, from Ukrainian and Japanese to Amharic and Tamil, with right-to-left layouts for Arabic, Hebrew, Persian and Urdu and separate Simplified, Traditional and Hong Kong Chinese. A check on every change confirms each string exists in every language with matching placeholders and plural forms. Corrections from native speakers are welcome.

<p align="center">
  <img src="docs/screenshots/languages-wall.png" width="800" alt="Vespertine written in each of its 45 interface languages, from ヴェスパタイン and Веспертайн to فسبرتاين and वेस्परटाइन, at mixed sizes and typefaces">
</p>

**Formats:** FLAC, ALAC, WAV, AIFF, DSF, DSDIFF, SACD ISO, DVD-Video LPCM, Dolby Digital, Dolby Digital Plus with Atmos, Dolby TrueHD, MLP, DTS, DTS-HD MA, DTS CDs, APE, WavPack (including DSD), TTA, TAK, Opus, Vorbis, Musepack, MP3 and AAC, the audio of Matroska and WebM files, plus CUE sheets (beside the file, or inside a FLAC). From TIDAL: FLAC (Max and Lossless) and AAC (High).

[All features, formats and screenshots](docs/FEATURES.md)

## Compared with other Mac players

Bit-perfect playback is available in several Mac players. Vespertine focuses on a surround collection, a signal path you can inspect, and GPL source you can audit. Here's what each player's own documentation or source code says. "Not documented" means the vendor doesn't say either way; it is not a claim that the player lacks the feature.

| | Vespertine | Apple Music (Mac) | Audirvana Studio / Origin | Roon | VeraVox | Colibri | Cog | foobar2000 for Mac |
|---|---|---|---|---|---|---|---|---|
| Source code | GPL-3.0 | Closed | Closed | Closed | Closed | Closed | GPL-2.0 | Closed |
| FLAC / DSD files | Yes / Yes | No / No | Yes / Yes | Yes / Yes | Yes / Yes | Yes / Yes | Yes / Yes | Yes / No⁴ |
| Automatic DAC rate switching | Yes | No | Yes | Yes | Yes | Yes | Yes | Not documented |
| Exclusive (hog) mode | Yes | No | Yes | Yes | Yes | Yes | Yes | Yes |
| 16/24-bit PCM without sample changes | Conditions + tests | macOS 27: third-party tests¹ | Vendor claim | Vendor claim | In-app loopback test | Vendor claim | In-app indicator | Not documented |
| Local surround files | Yes² | Not documented | Yes | Yes | Yes | Not documented | Yes | Not documented |
| Apple Spatial Audio for local surround | Yes | Catalog Atmos only³ | Not documented | Not documented | Not documented | Not documented | Yes | Not documented |
| Hi-res file analysis | Yes | No | AudioScan | Dynamic range, loudness | Yes | Not documented | No (live spectrum only) | No (live spectrum only) |
| SACD ISO | Yes | No | Yes | No (DSF/DFF only) | Yes | No | No | No⁴ |
| Room correction | Measured in the app (USB mic), or REW / APO and impulse-response import | No | Via convolution (Origin: paid option) or Audio Units | Via convolution | No (by design) | Not documented | No | Not documented |
| Convolution / audio effect plugins | Yes (room correction) / No | No / No | Yes (Origin: paid option) / Audio Units | Yes / No | No / No | Not documented / Not documented | No / No | Not documented / Audio Units |
| Streaming services | TIDAL only, unofficial (beta); plays your own OpenSubsonic server and what UPnP control apps send (all three beta, off by default)⁵ | Apple Music | Studio: yes; Origin: no | Yes | No (local + UPnP) | No (internet radio) | No (internet radio) | No (internet radio) |

¹ Apple Music on macOS 27 was bit-exact at 16/24-bit in [third-party loopback tests reported on ASR](https://www.audiosciencereview.com/forum/index.php?threads/music-app-on-macos-27-and-ios-27-finally-plays-bit-perfect.73373/). This is not a Vespertine measurement or a claim about every Mac configuration. Volume was at 100%; there is still no automatic rate switching, hog mode, FLAC or DSD on Mac. The thread was read again on November 17, 2026: it is a forum member's report made with an RME ADI-2 DAC's bit-test files, and nobody on this project has repeated it.

² Multichannel output to an AV receiver over HDMI has been tested on one receiver, an Onkyo TX-NR717 with 5.1 speakers, with a capture of what was sent on each HDMI channel (see docs/DEVICES.md); a Sony TV over HDMI was tested earlier. Multichannel USB DACs are untested on real hardware; reports wanted. Automated routing and carrier tests do not establish hardware compatibility.

³ Apple documents Spatial Audio with head tracking for Dolby Atmos tracks in the Apple Music catalog. It does not document spatial rendering of your own multichannel files.

⁴ Tested on foobar2000 2.26 (macOS 27.0.1), with no components: DSF, DFF and SACD ISO files fail with "Unsupported file format". DSF and DFF play only as 352.8 kHz PCM after installing FFmpeg separately and adding them to its FFmpeg Decoder Wrapper; SACD ISO still fails.

⁵ Music servers: your own server that speaks the open OpenSubsonic API (Navidrome, Gonic, Airsonic and others), tested against Vespertine's own test server, not yet against real ones. TIDAL (unofficial, beta): not made or approved by TIDAL; tried against a real account at Max, Lossless and High; Dolby Atmos from TIDAL is coming. Receive from Other Apps: a UPnP control app that signs in to a service itself and hands over an ordinary http address can play through it; protected streams (Apple Music, Spotify, Amazon Music) can't. Tested against Vespertine's own test control point, not yet against real control apps. See [docs/STREAMING.md](docs/STREAMING.md).

[Comparison sources and scope](docs/COMPARISON.md). Corrections welcome: [open an issue](https://github.com/vespertineapp/Vespertine/issues).

## Known limitations

PCM playback has been tested up to 768 kHz and DSD256 on a Fosi Audio ZD3, and up to 384 kHz and DSD128 on a FiiO K11 (developer reports). DSD up to DSD256 over DoP has also been tested end to end on a FiiO KA15, which passed Vespertine's DoP test (developer report). Playback has also been tested on AirPods Max over USB-C and Bluetooth, MacBook Pro speakers, a Sony TV over HDMI in 5.1, and an Onkyo TX-NR717 AV receiver over HDMI in 5.1 ([details](docs/DEVICES.md)). [Device reports](https://github.com/vespertineapp/Vespertine/issues/new?template=dac_report.yml) help extend that.

- Channel-for-channel output has been tested on an AV receiver, an Onkyo TX-NR717 over HDMI: 5.1 and 7.1 at 32 to 192 kHz reached their own HDMI channels with the samples unchanged, checked with a capture of every channel and a speaker-by-speaker listening test; 5.1 DSD was converted to PCM; Dolby Digital, Dolby Digital Plus and DTS bitstream were decoded by the receiver. Earlier, a Sony TV over HDMI (developer report without a capture). See [Tested devices](docs/DEVICES.md). Multichannel USB DACs are untested on real hardware; reports wanted.
- Intel Macs are untested (the Intel build has run under Rosetta). DoP is reported to work up to DSD256 on the Fosi Audio ZD3, up to DSD128 on the FiiO K11, and up to DSD256 on the FiiO KA15 (developer reports, no capture); DSD512 over DoP is untested on hardware.
- No audio effect plugins, and no client for any commercial streaming service except TIDAL's, which is unofficial. Convolution is only part of room correction. Network Players (Sonos and UPnP), AirPlay Players, Receive from Other Apps, Music Servers (OpenSubsonic) and TIDAL (unofficial) are beta and off by default. A network player or AirPlay receiver is never labelled BIT-PERFECT: the badge says what was sent.
- TIDAL: no downloads or offline copies, one account at a time, no editing of TIDAL playlists from Vespertine, and Dolby Atmos from TIDAL is coming. It was tried against a real account at Max (24-bit at 192, 96 and 44.1 kHz), Lossless and High; the code sign-in to its end and a token refresh after a day are not yet verified ([details](docs/STREAMING.md#tidal-unofficial-beta)).
- No DVD-Audio or DRM-protected Apple Music downloads. Dolby AC-4 and MPEG-H 3D Audio (Sony 360 Reality Audio) files are listed and named but not decoded, MQA plays as the plain FLAC it contains, and Auro-3D as ordinary surround PCM (no decoder for any of them; see [docs/FEATURES.md](docs/FEATURES.md)). TrueHD Atmos and DTS:X objects are not rendered, and TrueHD and DTS-HD MA receiver passthrough is unsupported on macOS.

## Building

You need Xcode and XcodeGen (`brew install xcodegen`):

```bash
scripts/generate-project.sh && open Vespertine.xcodeproj
```

Run the tests with `swift test` in `Packages/VespertineKit` and `Packages/VespertineAnalysis` (the analysis core also builds on Linux), or `scripts/audit.sh` for everything. [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md) covers command-line builds, a synthesized demo library, and the tools for checking playback on your own hardware. A build from source has no TIDAL client id: TIDAL says "Not available in this build" until you add your own client file ([details](docs/STREAMING.md#signing-in)).

## Contributing

Bug reports, device reports and pull requests are welcome. See [CONTRIBUTING.md](CONTRIBUTING.md) and the [code of conduct](CODE_OF_CONDUCT.md).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE). Third-party components and their licenses are listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Trademarks

Dolby, Dolby Atmos, Dolby Digital, Dolby Digital Plus and Dolby TrueHD are trademarks of Dolby Laboratories. DTS, DTS-HD Master Audio and DTS:X are trademarks of DTS, Inc. Apple, AirPods, AirPods Max and Spatial Audio are trademarks of Apple Inc. TIDAL is a trademark of its owner. Vespertine names these formats, products and services only to describe what it plays and where. It is not certified, licensed or endorsed by Dolby, DTS, Apple or TIDAL, and it doesn't use their logos.

Vespertine was called Nocturne until version 0.6.0.
