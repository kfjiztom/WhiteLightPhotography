"""Make the web copy of a photograph for the site's img folder.

Resizes to 1800 px on the long edge, adds the hidden ownership mark (see wlmark.py), a small corner
credit, and the copyright notice in EXIF and XMP. Camera and location data are not kept.
Never commit the full-resolution original: this repository is public.

  WL_MARK_KEY=... python3 tools/make_web_copy.py <original> <name>      writes site/img/<name>.webp
"""
import sys, os
from PIL import Image, ImageDraw, ImageFont
OUT=os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','site','img')
B='/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf'; R='/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'
OWNER='White Light Photo Works'; RIGHTS='© White Light Photo Works. All rights reserved. No reproduction without written permission.'
XMP=('<?xpacket begin="﻿" id="W5M0MpCehiHzreSzNTczkc9d"?><x:xmpmeta xmlns:x="adobe:ns:meta/"><rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
 '<rdf:Description rdf:about="" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:xmpRights="http://ns.adobe.com/xap/1.0/rights/" xmlns:photoshop="http://ns.adobe.com/photoshop/1.0/" '
 'xmpRights:Marked="True" xmpRights:WebStatement="https://whitelightphotoworks.netlify.app/" photoshop:Credit="%s">'
 '<dc:creator><rdf:Seq><rdf:li>%s</rdf:li></rdf:Seq></dc:creator><dc:rights><rdf:Alt><rdf:li xml:lang="x-default">%s</rdf:li></rdf:Alt></dc:rights>'
 '</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>')%(OWNER,OWNER,RIGHTS)
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__))); import wlmark
def hidden(im, strength): return wlmark.embed(im, os.environ['WL_MARK_KEY'])
def make(src,name,strength=2):
    im=Image.open(src).convert('RGB'); k=min(1,1800/max(im.size)); im=im.resize((round(im.width*k),round(im.height*k)),Image.LANCZOS)
    im=hidden(im,strength); w,h=im.size
    fs2=max(11,round(max(w,h)/110)); f2=ImageFont.truetype(R,fs2); tag='© '+OWNER; t2=int(f2.getlength(tag)); pad=round(fs2*.5)
    base=im.convert('RGBA'); ov=Image.new('RGBA',base.size,(0,0,0,0)); d=ImageDraw.Draw(ov); x=w-round(fs2*.8)-t2-pad*2; y=h-round(fs2*.8)-fs2-pad*2
    d.rectangle((x,y,x+t2+pad*2,y+fs2+pad*2),fill=(11,14,18,150)); d.text((x+pad,y+pad*.7),tag,font=f2,fill=(255,255,255,225)); base.alpha_composite(ov)
    ex=Image.Exif(); ex[0x8298]=RIGHTS.replace('\u00a9','Copyright'); ex[0x013B]=OWNER
    base.convert('RGB').save('%s/%s.webp'%(OUT,name),'WEBP',quality=86,method=6,exif=ex.tobytes(),xmp=XMP.encode('utf-8')); print(name,(w,h))
if __name__=='__main__':
    if len(sys.argv)!=3 or not os.environ.get('WL_MARK_KEY'): sys.exit(__doc__)
    make(sys.argv[1],sys.argv[2])
