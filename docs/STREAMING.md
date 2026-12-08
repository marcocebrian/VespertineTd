# Streaming

Vespertine has three ways to play music that isn't a file on your Mac, each off by default behind its own switch:

- A receiver. Other apps on your network send it music, and it plays that music through the same engine and the same signal path as a file. See [Receive from Other Apps](#receive-from-other-apps-beta).
- A client for your own music server. Servers that speak the open OpenSubsonic API (Navidrome, Gonic, Airsonic and others) get their own section in the sidebar, and their songs play like your files. See [Music servers](#music-servers-opensubsonic-beta).
- TIDAL (unofficial, beta). Your own TIDAL subscription, played through Vespertine's engine and signal path. It uses the interface TIDAL's own apps use, without TIDAL's approval. See [TIDAL (unofficial, beta)](#tidal-unofficial-beta).

TIDAL is the only commercial service Vespertine has a client for, and it is unofficial.

## Receive from Other Apps (beta)

Off by default. The switch is in Settings › Playback, next to Network Players.

While it is off, Vespertine opens no socket for it, announces nothing, adds nothing to any menu and reads or writes nothing for it. While it is on, this Mac appears on your network as a UPnP media renderer. A control app (mconnect, BubbleUPnP, Linn Kazoo, or the app of a streaming service that can send to UPnP players) lists it by the name you give it, and sends it the address of a song. Vespertine fetches that address and plays it.

### What you see

- The song's title, artist, album and cover as the control app describes them.
- The signal path as for any file, with one more step at the top: "From *app*, over the network". Rate switching, exclusive access, the `BIT-PERFECT` badge and the rest are decided exactly as they are for a file of the same format.
- A chip beside the song says who is sending it, such as "FROM MCONNECT".
- The queue shows the control app's song and the one after it. They are the app's to order, so they can't be changed here.
- Your own queue is kept, paused and out of sight. It comes back when the control app stops, or when you play something of your own. The two never mix.
- If a song can't be played, Vespertine says why in plain words, and the control app is told too.

### Volume

The volume is yours by default: a control app can read it but can't change it. "Let those apps set the volume" allows it. On an output with no volume control of its own that means Vespertine's digital volume, which changes the samples below 100%, and the signal path says so.

### How Qobuz, TIDAL and others work with it

Vespertine contains no code for Qobuz, Apple Music, Spotify, Amazon Music or Deezer: no client ids, no sign-in, no private endpoints. TIDAL is the one exception, as an optional unofficial client ([below](#tidal-unofficial-beta)).

Some of these services work through the receiver anyway, because the signing in and the choosing happen in a control app that has its own agreement with the service. Apps such as mconnect and BubbleUPnP sign in to TIDAL or Qobuz with your account and hand the renderer an ordinary http address for each song. Vespertine plays that address like any other. What arrives is whatever the service sends that app (for these two, usually FLAC), and the signal path shows its real format once it plays.

Services that only send protected streams (Apple Music, Spotify, Amazon Music) can't be played this way: a protected stream is refused with a sentence that says so.

This has been tested against Vespertine's own test control point, not yet against the control apps named above. Reports are welcome.

### What it accepts

- One whole audio file over http or https, in any format Vespertine plays. The server has to allow reading from the middle of the file (HTTP range requests), which playing and seeking need.
- The next song, sent ahead (`SetNextAVTransportURI`), plays without a gap when the formats allow it, as two files do.
- Not accepted: playlists of segments (HLS, DASH), live streams with no length, protected streams, and anything that isn't audio.

OpenHome control is not part of this version.

### Safety

- Only http and https addresses are fetched. `file:` addresses, this Mac itself, link-local addresses and redirects to any of them are refused.
- "Only from this Mac's own networks" (on by default) takes control only from devices on a network this Mac is on. Off, any device with a private address may control it, such as one reaching this Mac through a VPN. Addresses on the public internet are never accepted.
- Descriptions, requests and song descriptions are size-limited and read by strict parsers. A song description with a document type or entities is refused.
- Nothing is kept. A song is staged in the transient playback cache while it plays, like a file from a network share, and removed afterwards. Its address is held in memory only: it is not written to disk, to a log or to the queue. Covers are held in memory only.
- The Mac stays awake while a control app's song plays. Quitting says goodbye on the network (`ssdp:byebye`).
- Songs a control app sends are not added to the library, not counted, and not sent to Last.fm or Discord.

### Limits

- Plays on this Mac's own outputs. While the chosen output is a network player or an AirPlay receiver, a control app's song is refused with a sentence that says why.
- The address is checked when it arrives and again on every redirect. A name that changes what it points at between the check and the fetch is not defended against beyond that.
- UPnP has no sign-in: any device allowed by the setting above can send music or stop it. Turn the switch off on networks you don't trust.

## Music servers (OpenSubsonic, beta)

Off by default. The switch is "Music Servers (OpenSubsonic, beta)" in Settings › Library, under Sources, next to your folders and network shares.

OpenSubsonic is the open API at [opensubsonic.netlify.app](https://opensubsonic.netlify.app). It is spoken by servers you run yourself, such as Navidrome, Gonic and Airsonic. It is not a commercial service, and there is no account with anyone but your own server.

### What you see

- Each server under Music Servers in the sidebar. Selecting it shows that server's albums.
- Albums, Artists, Songs, Genres and Recently Added, and the counts beside them, show your files only. An album you hold as files and on the server stays in Albums as one album with two copies, and the copies list says which is which.
- Search, Favorites, playlists and history include the server's songs. A server's song carries a small house-and-note glyph beside its format, and pointing at it names the server. Song lists also gain a Source column while a server is on.
- A song's format as the server lists it, followed by "≈", until Vespertine has played the song. Once played, the format is what was read, and the "≈" goes.
- The signal path as for any file. Vespertine asks the server for the original file (`format=raw`). If the server sends something else anyway, the signal path says "Converted by the server" and the badge is never `BIT-PERFECT`.
- Seeking reads from the middle of the file by HTTP range, as it does for a file on a share. Two songs in a row play without a gap when their formats allow it, as two files do.
- If the server goes away while you listen, what has already arrived keeps playing. Once Vespertine needs more of the song and the server has been asked and has sent nothing for 15 seconds, playback stops and Vespertine says "Home isn't answering." with your server's name: in Now Playing, where it stays until you play something, in the banner, and on the server's row in Settings and its page. The 15 seconds are counted from the server's last byte, so they are the same however the player was waiting. It does not move on to the next song, which would wait for the same server. Playing a song from the server again, once it is back, clears the message, the same song included. While what has arrived still plays, the play button stays a pause button: it spins only when nothing is heard. A slow connection that is still sending is not given up on.
- Adding a server's song to Favorites stars it on the server, and the server's starred songs are favorites here.
- "Tell the server what I play" is its own switch, off by default. On, each song that counts as played is reported to the server (`scrobble`), as the server's own apps do.

### Signing in

You type the server's address, your user name, and either a password or an API key (for servers with OpenSubsonic's API key extension).

- With a password, Vespertine makes a token from it and a random salt, as the API describes, and keeps the token and salt. The password itself is kept only for a server that accepts nothing else.
- What is kept is one item in your login Keychain per server, under the service `org.szeremeta.vespertine.streaming.opensubsonic`. Nothing of it is written to Vespertine's settings, its library database, a log, the phone remote, or an address on disk. Signing out deletes the item.
- An `https` address is the default. An `http` address is accepted only when every address the server's name resolves to is on your own network (this Mac, a private range, a link-local address, or the range overlay networks such as Tailscale hand out), and the sign-in sheet warns that the sign-in then travels unencrypted. macOS itself refuses plain `http` to a full host name; an IP address, a `.local` name or a bare host name works.
- A redirect is followed only to the same host, and never from `https` to `http`.

Several servers can be added. Each is an account under the one switch.

### What is not in this version

- No offline copies of a server's music. Songs are streamed through the transient playback cache and removed afterwards.
- No editing of a server's tags or playlists from Vespertine, and no analysis of a server's or TIDAL's songs (analysis reads a file): the Analysis tab says so for them and has no Analyze button.
- A server's songs can't be sent on to a phone by the remote's own streaming.
- Not yet tested against a real Navidrome, Gonic or Airsonic server: the tests use Vespertine's own test server over loopback. Reports are welcome.

## TIDAL (unofficial, beta)

Off by default. The switch is "TIDAL (unofficial, beta)" in Settings › Library, under Music Servers, and on Setup's "More ways to play" page. It plays your own TIDAL subscription through Vespertine's engine and signal path, as a music server's songs play. Mac only: the iPhone and iPad app can control the Mac while it plays TIDAL, but never plays TIDAL itself.

### What "unofficial" means

TIDAL has not made or approved this. Vespertine talks to the private interface TIDAL's own apps use, as open-source projects such as python-tidal (tidalapi) do. Its code is Vespertine's own; none of theirs is included. That has consequences you should weigh before turning it on:

- It can stop working at any time, when TIDAL changes that interface or the client ids it accepts.
- TIDAL's terms reserve their service for their own apps and approved partners. TIDAL could limit or close an account that uses an unofficial client. This is unverified either way; nothing in Vespertine can rule it out.
- Nothing here works around protection. A stream TIDAL sends encrypted is refused with a sentence, and a preview is never played as if it were the song.

### Signing in

Vespertine needs a TIDAL client id to sign in with. A release build may carry one in a git-ignored resource (`App/Resources/TidalClient.json`, never in the repository). You can also add your own client file in Settings › Library › TIDAL (import or paste a JSON file naming a client id); it is kept in `~/Library/Application Support/Vespertine/tidal-client.json`, readable only by you, and it wins over the build's. Without either, the section says "Not available in this build", the switch can't be turned on, and the provider is never made.

There are two ways to sign in, and Vespertine never sees your password in either:

- **On TIDAL's page (recommended).** TIDAL's own sign-in page opens in a window that keeps nothing (no cookies, no cache). Vespertine catches the redirect at the end and exchanges its code (PKCE). This sign-in can get Max.
- **With a code.** A short code to type at TIDAL's site on any device, with a countdown. TIDAL limits this kind of sign-in to Lossless, and Settings says so.

The sign-in is kept as one item in your login Keychain (service `org.szeremeta.vespertine.streaming.tidal`): tokens, user id, country and the name the account goes by. Never an email address or a password. Signing out deletes it. Tokens refresh by themselves shortly before they expire; if TIDAL refuses a refresh, the account says "Sign in to TIDAL again" and its music stays listed.

### Quality

A picker in Settings: **Max** (up to 24-bit/192 kHz FLAC where TIDAL has it; the default), **Lossless** (16-bit/44.1 kHz FLAC) and **High** (AAC at 320 kb/s, the least data, never bit-perfect). Vespertine asks for the chosen tier, within what the sign-in allows. If TIDAL refuses a tier, or sends one that is protected or unreadable, it steps down one tier at a time, and the signal path says that a lower tier played. A song TIDAL only has at Lossless plays at Lossless without that note: it is the best the song has.

### Dolby Atmos

TIDAL's private API sends Vespertine the stereo version of a Dolby Atmos song, whatever it is asked. Its public API's track manifests, which TIDAL's own iOS and Android players use, send the Atmos mix (E-AC-3 JOC, about 768 kb/s) only as HLS protected by FairPlay. So with **"Dolby Atmos when TIDAL has it"** on (Settings › Library › TIDAL, on by default), a song TIDAL lists with an Atmos mix is played by macOS's own player, as TIDAL's app does: Spatial Audio on headphones, the speakers of a multichannel output. The key comes from TIDAL's licence server for your account, asked the way TIDAL's own player asks, and never leaves macOS's media stack. Nothing of the protection is worked around.

- Vespertine never sees those samples: no meters or Visualizer, never `BIT-PERFECT`, and the signal path says "Protected stream (FairPlay)".
- Only songs TIDAL lists with a mix are asked for (a song not seen in a list yet is looked up once), and only FairPlay is taken.
- When the mix can't play (switched off, not sent, or no licence within 20 seconds), the stereo version plays and its signal path says why: "This song has a Dolby Atmos mix on TIDAL. It plays in stereo here because Dolby Atmos is off in Settings.", "TIDAL didn't send its Dolby Atmos mix, so the stereo version played." or "TIDAL's Dolby Atmos mix couldn't play here, so the stereo version played."
- Badges never promise more than you get. A tier badge is what TIDAL lists, kept within your quality and what your sign-in allows. An album that is only an Atmos mix has no tier badge (TIDAL lists such mixes as LOW or HIGH, which describes the lossy mix), its songs read ATMOS, and with the switch off it says "Dolby Atmos album, plays in stereo here".
- A speaker group (several DACs played as one output) plays the stereo version, because macOS's player renders to one device. Nothing is asked of TIDAL for the mix, the signal path says so ("It plays in stereo here because macOS renders Dolby Atmos to one output, and this is a speaker group."), and while a group is the output no song row says ATMOS and an Atmos album says "plays in stereo here". Pick a single output (a receiver, a multichannel DAC or headphones) to hear the mix.
- Songs that are Atmos mixes each start with their own licence, so they aren't gapless with each other.

### What you see

- A TIDAL section in the sidebar: **My Collection** (your hearted songs and albums, and the songs of your own and hearted playlists) and your TIDAL playlists. Their songs join search, Favorites and the library's lists like a music server's, marked with the same glyph.
- **Search** gains a scope, Library or TIDAL. Searching TIDAL shows artists, albums and songs from the whole catalogue.
- **Album and artist pages** from the catalogue are read when you open them and write nothing to your library. Their songs play without being added. "Add to My Collection" hearts the album on TIDAL, and it joins the library with the next listing.
- **The signal path** starts with a row that says what TIDAL sent: "From TIDAL · Max (24-bit/96 kHz, FLAC, rewrapped from DASH)". FLAC arrives as MPEG-DASH segments (TIDAL may also send Lossless as one file); Vespertine puts the FLAC frames back into a plain FLAC stream without touching them, so `BIT-PERFECT` is possible exactly as for a FLAC file. High is AAC and never reads `BIT-PERFECT`. A Dolby Atmos mix reads "From TIDAL · Dolby Atmos (48 kHz, E-AC-3 JOC)" and is played by macOS (above).
- A format TIDAL only lists is marked "≈" until the song has played, as for a music server.

### Telling TIDAL what you play

"Tell TIDAL what I play" is its own switch, off by default. TIDAL counts plays from the reports its own apps send, and artists are paid per play, so with it off your listening here may not count toward the artist's payout. With it on, each song that counts as played would be reported as TIDAL's apps do; leave it off to send TIDAL less through an interface it hasn't approved for Vespertine. **In this beta nothing is sent even with it on:** the way TIDAL's apps report plays has not been checked against a real account yet, and Vespertine won't guess at it. Settings says so under the switch.

### What is kept

Nothing but the sign-in. Songs are streamed through the transient playback cache and deleted when they are let go (`.transientCacheOnly`). There are no downloads, no offline copies, no pins and no exports of TIDAL's songs. Covers go into the library's artwork store, as a music server's do.

### What is not in this version

- No downloads, ever, and no editing of TIDAL playlists from Vespertine.
- One TIDAL account at a time.
- Play reports send nothing yet (above).
- Dolby Atmos only as TIDAL sends it, protected, through macOS's player (above).
- Tried against a real TIDAL account (Max) in December 2026, on a Mac whose output was a virtual device: signing in on TIDAL's page, search, album pages, adding an album to My Collection and taking it out, and playback at Max (24-bit FLAC at 192, 96 and 44.1 kHz), Lossless (16-bit/44.1 kHz) and High (AAC), with the device following each song's rate, gapless between songs and seeking within one. Songs started in about a second and a half. Dolby Atmos: Björk's Fossora (Dolby Atmos) and Bad Bunny's DeBÍ TiRAR MáS FOToS (Dolby Atmos) played as FairPlay-protected E-AC-3 JOC through macOS, with seeking and one song handing over to the next; with the switch off, Fossora played as 24-bit/96 kHz FLAC and said why. Everything is also tested against a fake TIDAL over loopback with fictional music: sign-in both ways, refresh, the catalogue, every tier, DASH rewrapping (byte for byte against the source FLAC), seeking, expired addresses, protected streams and the request gate. Not yet verified: how the Atmos objects sound on headphones or a multichannel output (the test Mac's only output was a virtual stereo device), `BIT-PERFECT` on a real DAC, the code sign-in to its end, a token refresh after a day, and the answers TIDAL gives for a tier an account can't have.

### Credits

All of Vespertine's TIDAL code was written for Vespertine. marcocebrian's TIDAL work in [#323](https://github.com/vespertineapp/Vespertine/pull/323) shaped the streaming core it runs on (the Keychain store, the request gate and the hidden-while-off design, credited in those files), and showed what a TIDAL client in Vespertine could be.

## The rules every streaming provider is held to

Music servers and TIDAL are built on a small core (`VespertineStreaming`) that every provider has to go through. The core enforces these rules itself; they are not left to each provider.

1. **Off is off.** Each provider has one switch, `streaming.<id>.enabled`, registered off. While it is off the provider is never constructed, no request leaves the Mac for it, its Keychain item is not read, and its songs are left out of every library query: the counts, albums, artists, genres, songs, playlists, smart playlists, favorites, history and search. Nothing but the switch itself shows. Turning it off deletes nothing, and turning it on brings everything back.
2. **Credentials only in the Keychain.** One generic-password item per provider and account in the login Keychain, service `org.szeremeta.vespertine.streaming.<id>`. Never in settings, the database, a log, crash text, the remote protocol, or an address written to disk. Signing out deletes the item. No client secret of any service is in the repository. TIDAL's client id comes from a git-ignored resource in a release build, or from the listener's own client file; with neither it says "Not available in this build" and is never made.
3. **No audio on disk unless the terms allow it.** A stream lives in the transient playback cache and is deleted when the song is let go. A provider declares `.transientCacheOnly` or `.offlineAllowed(termsReference:)`. For the first, the cache refuses to pin, copy or export its streams. TIDAL declares the first. OpenSubsonic is your own server and declares the second, but no offline copy is offered yet.
4. **An honest verdict.** A provider that hands over the bytes (`.engine`) is played by Vespertine's engine and gets the normal signal path. A provider whose own player makes the sound (`.external`; none exists) can never read `BIT-PERFECT`. A stream that is not the file the server lists is marked as converted and can't read `BIT-PERFECT` either. A format that is only listed, not yet played, is marked "≈".
5. **One gate per provider.** Every request of a provider goes through one gate, which spaces them, lets playback go ahead of background listing, and backs off when the server answers 429 or 503 with `Retry-After` (60 seconds when the server names no time). Settings then says in a plain sentence that the server asked Vespertine to wait, and for how long.
6. **Library rows carry a source.** A provider's songs are rows of the one library, tied to a source that names the provider and a random account id. That is what lets an album held as files and on a server be one album with two copies. The migration that made room for them adds only empty tables and columns.

### The provider contract

A provider implements `StreamingProvider`:

| Member | What it is for |
|---|---|
| `id`, `account` | The provider's id (lower case, such as `opensubsonic`) and which of its accounts this instance reads. |
| `capabilities` | What it can do: search, library, playlists, favorites, play reports, range requests, several accounts, and browsing a catalogue beyond the account's library. The app shows only what is listed. |
| `playbackMode` | `.engine` (hands over bytes) or `.external` (its own player makes the sound). |
| `storagePolicy` | `.transientCacheOnly` or `.offlineAllowed(termsReference:)`. |
| `session()`, `signIn(_:)`, `signOut()` | Whether there is a credential (Keychain only, no network), checking what was typed with the server and keeping the least needed, and deleting it. |
| `beginSignIn(_:)`, `finishSignIn(_:_:)` | For a provider whose descriptor's `authStyle` is `.oauth`: a sign-in on the service's own page or with a code typed on its site. Vespertine never sees the password, and nothing is kept until the service accepts the sign-in. |
| `signInQualityLimit()`, `openStream(_:ceiling:)` | For a provider whose descriptor has a `qualityCeiling` (High, Lossless or Max): the best the account's sign-in allows, and opening a song at no more than the listener chose (`streaming.<id>.quality`, registered at the provider's best). |
| `search`, `library`, `tracks(of:)` | Listing. |
| `openStream(_:)` | A song's bytes for the transient playback cache (`.engine` only). |
| `setStarred`, `reportPlayed` | Favorites and play reports, when the capabilities list them. |
| `waitingUntil`, `stop()` | Until when the server asked to wait, and stopping everything in flight when the switch goes off. |

A provider is registered with `StreamingCore` as a `ProviderDescriptor`, which says what it is before one is made. The core makes it only while its switch is on.

Two providers exist: OpenSubsonic and TIDAL (unofficial, beta). None exists for Qobuz, Apple Music, Spotify, Amazon Music or Deezer.
