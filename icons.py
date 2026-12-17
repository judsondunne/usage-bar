# Draws the two panel icons and the app icon to match the reference photo.
import sys
from pathlib import Path
from PIL import Image, ImageDraw, ImageChops, ImageFont
src, out = sys.argv[1], sys.argv[2]
N=1024
def rr(col): 
    m=Image.new('L',(N,N),0); ImageDraw.Draw(m).rounded_rectangle((0,0,N-1,N-1),int(N*.24),fill=255)
    i=Image.new('RGBA',(N,N),(0,0,0,0)); i.paste(col,(0,0),m); return i,m
def grad(a,b):
    g=Image.new('RGBA',(1,N)); [g.putpixel((0,y),tuple(int(p+(q-p)*y/N) for p,q in zip(a,b))+(255,)) for y in range(N)]
    return g.resize((N,N))
# Claude: vivid orange tile with Claude's own starburst, masked out of the installed icon
def fallback(label, color):
    tile,_=rr(grad(color, tuple(max(0,v-20) for v in color)))
    font=ImageFont.truetype('/System/Library/Fonts/Supplemental/Arial Bold.ttf', 560 if len(label)==1 else 360)
    ImageDraw.Draw(tile).text((N/2,N/2),label,anchor='mm',font=font,fill='white')
    return tile
if Path(src).is_file():
    im=Image.open(src).convert('RGBA').resize((N,N),Image.LANCZOS)
    bb=im.getchannel('A').point(lambda v:255 if v>200 else 0).getbbox()
    im=im.crop(bb).resize((N,N),Image.LANCZOS)
    star=im.getchannel('B').point(lambda v:max(0,min(255,int((v-120)*255/70))))
    safe=Image.new('L',(N,N),0); ImageDraw.Draw(safe).rectangle((90,90,N-90,N-90),fill=255)
    star=ImageChops.multiply(star,safe)
    c,_=rr(grad((255,104,36),(250,72,14))); c.paste((255,246,232,255),(0,0),star)
else:
    c=fallback('C',(255,104,36))
c.resize((256,256),Image.LANCZOS).save(out+'/claude.png')
# Use an installed Codex icon when available, otherwise a neutral terminal tile.
codex_paths=[Path('/Applications/Codex.app/Contents/Resources/icon-codex-light.png'),
             Path.home()/'Applications/Codex.app/Contents/Resources/icon-codex-light.png']
codex_src=next((p for p in codex_paths if p.is_file()),None)
if codex_src:
    x=Image.open(codex_src).convert('RGBA')
    x=x.crop(x.getchannel('A').point(lambda v:255 if v>200 else 0).getbbox()).resize((256,256),Image.LANCZOS)
else:
    x=fallback('>_', (60,89,190)).resize((256,256),Image.LANCZOS)
x.save(out+'/codex.png')
# Cursor's ICNS includes macOS icon padding. Normalize the opaque tile to the
# same visible bounds and resolution as Codex before all three draw at 20pt.
cursor_src=Path(out)/'cursor-source.png'
if cursor_src.is_file():
    cursor=Image.open(cursor_src).convert('RGBA')
    bounds=cursor.getchannel('A').point(lambda v:255 if v>200 else 0).getbbox()
    if bounds:
        cursor.crop(bounds).resize((256,256),Image.LANCZOS).save(out+'/cursor.png')
# App icon: both tiles' bars
a=Image.new('RGBA',(N,N),(0,0,0,0)); b,_=rr(grad((36,12,13),(12,4,5))); b=b.resize((824,824)); a.paste(b,(100,100),b); d=ImageDraw.Draw(a)
for y,ic,f in [(330,c,.62),(570,x,.3)]:
    t=ic.resize((130,130),Image.LANCZOS); a.paste(t,(200,y),t)
    d.rounded_rectangle((370,y+30,820,y+100),35,fill=(140,131,115)); d.rounded_rectangle((370,y+30,370+int(450*f),y+100),35,fill=(82,245,42))
a.save(out+'/app.png')
