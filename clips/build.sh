#!/bin/bash
# build.sh: Bloom wallpaper clips + stills from the 4K take, no upscaling. phone = 9:16 on the left flower,
# wide = the open Duo's 2670:1878 whose middle slice (the cover, 1398:2034) holds the left and middle flowers.
set -euo pipefail
cd "$(dirname "$0")"; F=$PWD/f; mkdir -p out
shapes="phone|1215:2160:660:0|1080:1920
wide|3072:2160:24:0|1920:1350"
python3 -I frames.py clips.json
SEL=$(python3 -I -c '
import json;d=json.load(open("clips.json"));s=sorted({f for c in d.values() for f in c["frames"]});open("sel.json","w").write(json.dumps(s));print("+".join(f"eq(n\\,{x})" for x in s))')
rm -rf $F; mkdir -p $F
ffmpeg -nostdin -v error -y -i 119286.mp4 -vf "select='$SEL'" -fps_mode passthrough -c:v ffv1 -an $F/sel.mkv
for clip in 3s 1s cam; do
  read -r KEY LIST < <(python3 -I -c '
import json,sys
c=json.load(open("clips.json"))[sys.argv[1]]; s=json.load(open("sel.json")); print(c["key"]," ".join(str(s.index(f)) for f in c["frames"]))' $clip)
  while IFS='|' read -r N CROP SC; do
    d=$F/$N; if [ ! -d $d ]; then mkdir -p $d; ffmpeg -nostdin -v error -y -i $F/sel.mkv -vf "crop=$CROP,scale=$SC:flags=lanczos+accurate_rnd+full_chroma_int+full_chroma_inp" -fps_mode passthrough -start_number 0 $d/%03d.png; [ $(ls $d | wc -l) = $(python3 -I -c "import json;print(len(json.load(open('sel.json'))))") ] || { echo "frame count wrong in $N"; exit 1; }; fi
    : > $F/l.txt; for i in $LIST; do printf "file '%s'\nduration 0.0333333\n" $d/$(printf %03d $i).png >> $F/l.txt; done
    # ponytail: only the 1 s phone clip is used, no 1 s wide one
    case "$clip-$N" in 1s-wide|cam-wide) continue;; esac
    ROT=""; [ $clip = cam ] && ROT="transpose=cclock,"   # stored sideways like the camera
    ffmpeg -nostdin -v error -y -r 30 -f concat -safe 0 -i $F/l.txt -vf "settb=1/30,setpts=N,${ROT}scale=out_color_matrix=bt709:out_range=tv:flags=lanczos+accurate_rnd+full_chroma_int+full_chroma_inp,format=yuv420p,setsar=1" -r 30 \
      -frames:v $(echo $LIST | wc -w) -c:v libx265 -preset slow -crf 14 -profile:v main -x265-params bframes=0:keyint=30:log-level=error:colorprim=bt709:transfer=bt709:colormatrix=bt709 \
      -color_primaries bt709 -color_trc bt709 -colorspace bt709 -tag:v hvc1 -an -map_metadata -1 -video_track_timescale 600 -movflags +faststart out/bloom_${N}_$clip.mov
    KF=$(echo $LIST | cut -d' ' -f$((KEY+1)))
    [ $clip = 3s ] && ffmpeg -nostdin -v error -y -i $F/sel.mkv -vf "select=eq(n\,$KF),crop=$CROP" -frames:v 1 -q:v 2 out/bloom_${N}_key.jpg
    [ $clip = 3s ] && ffmpeg -nostdin -v error -y -i $F/sel.mkv -vf "select=eq(n\,0),crop=$CROP" -frames:v 1 -q:v 2 out/bloom_${N}_bud.jpg
    [ $clip = cam ] && ffmpeg -nostdin -v error -y -i out/bloom_phone_key.jpg -vf transpose=cclock -q:v 1 out/bloom_cam_key.jpg
    true
  done <<< "$shapes"
done
ls -la out; for f in out/*.mov; do ffprobe -v error -count_packets -show_entries stream=width,height,nb_read_packets,duration,time_base,profile -of csv=p=0 $f; done
