#!/bin/zsh
# Makes the media for the fake TIDAL that `-VespertineTidalDemo <dir>` starts (App/Sources/App/TidalDemoServer.swift): synthesized
# tones and gradient pictures only, nothing from TIDAL. Long enough (40 s a song) to screenshot a song while it plays.
#   cd/song.flac            16-bit 44.1 kHz FLAC, one file (TIDAL's Lossless arrives as one file)
#   hires96/, hires192/     24-bit 96 and 192 kHz FLAC in DASH fragmented MP4 (init.mp4, segment-<n>.m4s, manifest.mpd)
#   atmos/                  5.1 E-AC-3 in DASH fragmented MP4, standing in for a Dolby Atmos stream
#   aac/song.m4a            AAC-LC 320 kb/s, one file (TIDAL's High)
#   covers/<n>.jpg          eight 640 x 640 gradients
# Needs ffmpeg (FLAC, E-AC-3, the dash muxer and the gradients source) and afconvert.
#   scripts/make-tidal-demo-media.sh ~/Workspace/scratch/tidal-demo-media
set -euo pipefail
(( $# == 1 )) || { print -u2 "usage: scripts/make-tidal-demo-media.sh <dir>"; exit 2; }
OUT=${1:A}
SECONDS_LONG=40
F() { ffmpeg -hide_banner -v error -y "$@"; }
mkdir -p $OUT/{cd,hires96,hires192,atmos,aac,covers}
work=$(mktemp -d)
tones() {  # rate format out: a quiet chord, left and right apart
  F -f lavfi -i "sine=f=220:r=$1:d=$SECONDS_LONG" -f lavfi -i "sine=f=330:r=$1:d=$SECONDS_LONG" \
    -filter_complex "[0][1]join=inputs=2:channel_layout=stereo,volume=0.12" -c:a $2 $3
}
dash() {  # in dir codec-args...
  local input=$1 dir=$2; shift 2
  F -i $input -map_metadata -1 "$@" -f dash -seg_duration 4 -use_template 1 -use_timeline 1 \
    -init_seg_name 'init.mp4' -media_seg_name 'segment-$Number$.m4s' $work/$dir/manifest.mpd
  cp $work/$dir/init.mp4 $work/$dir/segment-*.m4s $work/$dir/manifest.mpd $OUT/$dir/
}
mkdir -p $work/{hires96,hires192,atmos}
tones 44100 pcm_s16le $work/cd.wav
F -i $work/cd.wav -c:a flac -map_metadata -1 $OUT/cd/song.flac
tones 96000 pcm_s24le $work/h96.wav
F -i $work/h96.wav -c:a flac -map_metadata -1 $work/h96.flac
dash $work/h96.flac hires96 -c:a copy
tones 192000 pcm_s24le $work/h192.wav
F -i $work/h192.wav -c:a flac -map_metadata -1 $work/h192.flac
dash $work/h192.flac hires192 -c:a copy
F -f lavfi -i "sine=f=220:r=48000:d=$SECONDS_LONG" -filter_complex "[0]volume=0.12,pan=5.1|FL=c0|FR=c0|FC=c0|LFE=c0|BL=c0|BR=c0" \
  -c:a pcm_s16le $work/atmos.wav
dash $work/atmos.wav atmos -c:a eac3 -b:a 640k
afconvert -f m4af -d aac -b 320000 $work/cd.wav $OUT/aac/song.m4a
colors=(0x1A140A:0xC9A25E 0x0E0E12:0x7A5C3A 0x14181F:0x8FA3B8 0x1B1010:0xB86B4B 0x101A14:0x8DB38F 0x18121C:0xA88BC2 0x0B0B0B:0xD8C7A0 0x201A10:0x5E7C8F)
for i in {1..8}; do
  c=(${(s.:.)colors[$i]})
  F -f lavfi -i "gradients=s=640x640:c0=${c[1]}:c1=${c[2]}:x0=0:y0=0:x1=640:y1=640:nb_colors=2:seed=$i" -frames:v 1 -q:v 3 $OUT/covers/$i.jpg
done
rm -r $work
du -sh $OUT/*
