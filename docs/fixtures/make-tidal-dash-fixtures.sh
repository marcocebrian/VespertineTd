#!/bin/zsh
# Generates the TIDAL DASH fixtures (VespertineTidalTests/Fixtures/dash): synthesized tones only, nothing from TIDAL.
# Each set is a FLAC file (source.flac) and the same FLAC frames muxed by FFmpeg into fragmented-MP4 DASH, the way TIDAL
# sends hi-res FLAC: init.mp4 (a 'fLaC' sample entry with its 'dfLa' box), segment-<n>.m4s (moof + mdat, one FLAC frame
# per sample) and manifest.mpd. The rewrapping tests hold the DASH set to source.flac frame for frame.
#   hires: 1.25 s, 24-bit 96 kHz stereo, L 440 Hz, R 550 Hz, -6 dB, 0.4 s segments (three).
#   cd:    0.75 s, 16-bit 44.1 kHz stereo, L 330 Hz, R 495 Hz, -6 dB, 0.3 s segments (three).
# Needs ffmpeg (with its native FLAC encoder and the dash muxer).
#   docs/fixtures/make-tidal-dash-fixtures.sh
set -euo pipefail
ROOT=${0:A:h:h:h}
OUT=$ROOT/Packages/VespertineKit/Tests/VespertineTidalTests/Fixtures/dash
F() { ffmpeg -hide_banner -v error -y "$@"; }
make_set() {  # name rate format left right seconds segment
  local dir=$OUT/$1 work
  work=$(mktemp -d)
  mkdir -p $dir
  F -f lavfi -i "sine=f=${4}:r=${2}:d=${6}" -f lavfi -i "sine=f=${5}:r=${2}:d=${6}" \
    -filter_complex "[0][1]join=inputs=2:channel_layout=stereo,volume=0.5" -c:a $3 $work/tones.wav
  F -i $work/tones.wav -c:a flac -map_metadata -1 -fflags +bitexact -flags:a +bitexact $dir/source.flac
  F -i $dir/source.flac -c:a copy -map_metadata -1 -fflags +bitexact -f dash -seg_duration $7 -use_template 1 -use_timeline 1 \
    -init_seg_name 'init.mp4' -media_seg_name 'segment-$Number$.m4s' $work/manifest.mpd
  cp $work/init.mp4 $work/segment-*.m4s $work/manifest.mpd $dir/
  rm -r $work
}
make_set hires 96000 pcm_s24le 440 550 1.25 0.4
make_set cd 44100 pcm_s16le 330 495 0.75 0.3
# A High (AAC) song's one file: 1 s, 44.1 kHz stereo, L 330 Hz, R 495 Hz, AAC-LC 128 kb/s in MP4 (Apple's encoder).
mkdir -p $OUT/../aac
work=$(mktemp -d)
F -f lavfi -i "sine=f=330:r=44100:d=1" -f lavfi -i "sine=f=495:r=44100:d=1" \
  -filter_complex "[0][1]join=inputs=2:channel_layout=stereo,volume=0.5" -c:a pcm_s16le $work/tones.wav
afconvert -f m4af -d aac -b 128000 $work/tones.wav $OUT/../aac/source.m4a
rm -r $work
ls -l $OUT/* $OUT/../aac
