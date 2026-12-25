#!/bin/sh
# Add a spoken narration to a video, mixed with its music.
#
#   tools/voiceover.sh VIDEO MUSIC.wav SCRIPT.txt OUT.mp4
#
# VIDEO supplies the picture (its own audio is not used), MUSIC.wav is the
# score (`render` leaves it as music.wav in the frames directory) and
# SCRIPT.txt is the narration (see narrate.py). Needs uv and ffmpeg.
# Settings, as environment variables:
#   MUSIC_DB=-10              music level under the whole video, dB
#   DUCK_THRESHOLD=0.02       voice level above which the music ducks (lower = more often)
#   DUCK_RATIO=3              how hard it ducks (1 = not at all)
#   VOICE_GAIN=4              voice level, as a factor (0 = music only, still ducked)
#   VOICE_STYLE=close|hall    close: dry, with a low-end lift, as if close to the microphone;
#                             hall: a faint echo, as if in the room with the orchestra
#   VOICE=bm_george  SPEED=0.9   Kokoro voice and speaking rate
#
# With the defaults the voice measured about 6.5 dB above the music in the
# screw example's loudest passage.
#
# Voice: rumble removed below 85 Hz, a little less 250 Hz (boxiness), more
# 3.5 kHz (clarity) and 10 kHz (air), compressed 3:1, then the style.
# Music: ducked under the voice by a sidechain compressor (fast down, slow
# back up), plus a small fixed dip at 3 kHz where consonants live.
# Master: a limiter at -1 dB, and the same edge fades as the video's music.
set -eu
[ $# -eq 4 ] || { echo "usage: tools/voiceover.sh VIDEO MUSIC.wav SCRIPT.txt OUT.mp4" >&2; exit 1; }
in=$1; music=$2; script=$3; out=$4
here=$(dirname "$0")
voice=${out%.*}-voice
case ${VOICE_STYLE:-close} in
  hall) style="aecho=0.9:0.25:70|110:0.18|0.12" ;;
  # The hall echo passes a quarter of the level; match it, so both styles
  # sit at the same level against the music.
  close) style="volume=0.25,bass=g=3:f=140:w=0.7,deesser=i=0.3" ;;
  *) echo "VOICE_STYLE must be hall or close" >&2; exit 1 ;;
esac
uv run --script "$here/narrate.py" "$script" "$voice" --voice "${VOICE:-bm_george}" --speed "${SPEED:-0.9}" > "$voice.tsv"
seconds=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$in")
fade=$(awk "BEGIN { printf \"%.3f\", $seconds - 0.6 }")

inputs=""; delays=""; labels=""; n=0
while IFS="$(printf '\t')" read -r path start _; do
  n=$((n + 1))
  ms=$(awk "BEGIN { printf \"%d\", $start * 1000 }")
  inputs="$inputs -i $path"
  delays="$delays[$((n + 1)):a]aresample=48000,adelay=$ms:all=1[v$n];"
  labels="$labels[v$n]"
done < "$voice.tsv"

ffmpeg -v error -y -i "$in" -i "$music" $inputs -filter_complex "
  $delays
  ${labels}amix=inputs=$n:normalize=0,
    highpass=f=85,equalizer=f=250:t=q:w=1.2:g=-2.5,equalizer=f=3500:t=q:w=1:g=3,highshelf=f=10000:g=2,
    acompressor=threshold=-22dB:ratio=3:attack=8:release=160:makeup=2.5,
    $style,aformat=channel_layouts=stereo,asplit=2[dry][key];
  [dry]volume=${VOICE_GAIN:-4}[voice];
  [1:a]aresample=48000,volume=${MUSIC_DB:--10}dB,equalizer=f=3000:t=q:w=1.5:g=-2[music];
  [music][key]sidechaincompress=threshold=${DUCK_THRESHOLD:-0.02}:ratio=${DUCK_RATIO:-3}:attack=25:release=450[ducked];
  [ducked][voice]amix=inputs=2:normalize=0,alimiter=limit=0.89:level=false,
    afade=t=in:d=0.05,afade=t=out:st=$fade:d=0.6[a]" \
  -map 0:v -map "[a]" -c:v copy -c:a aac -b:a 192k -t "$seconds" "$out"
echo "wrote $out"
