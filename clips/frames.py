# frames.py OUTDIR: source frame numbers (real frames of Pixabay 119286, 24000/1001 fps) of the wallpaper clips.
# iOS plays about the last 13 frames before the key photo, so the whole opening sits there, eased; before it the closed
# bud, after it the open flower, both at the take's own speed.
import json,sys
FPS=24000/1001
def clip(n,key,bud=2.0,open_=46.0,ease=1.5,out=30):
    t=[]
    for i in range(n):
        d=key-i
        if d>13: s=bud-(d-13)/out          # real time up to the first played frame
        elif d>=0: u=1-d/13; s=bud+(open_-bud)*(1-(1-u)**ease)
        else: s=open_-d/out
        t.append(max(0,round(s*FPS)))
    return t
C={"3s":(clip(90,78),78),"1s":(clip(31,26),26),"cam":(clip(87,42),42)}
json.dump({k:{"frames":a,"key":b} for k,(a,b) in C.items()},open(sys.argv[1],"w"))
for k,(a,b) in C.items(): print(k,len(a),"key",b,b/30,[round(x/FPS,1) for x in a[b-13:b+1]])
