"""Independent whole-frame expectations for two terminals and an installed window."""
from functools import lru_cache
from hashlib import sha256

from desktop_pixels import FONT, label, start_button, title_icons
from test_cursor import overlay
from test_grid import editor_caret
from test_floating import LEFT, RIGHT, redraw

START = "Field notes\n\nLow tide at North Pier.\nThree gulls above the bay."
INITIAL = (556,224,808,564)
MAXIMUM = (476,212,968,628)
PAPER, INK, TEAL = (253,251,245), (28,46,56), (0,99,83)
DARK, LIGHT = (36,54,78), (229,238,248)
ACTIVE, IDENT = (104,221,207),(9,39,48)


def rect(frame, x, y, w, h, color):
    assert 0 <= x <= x+w <= 1920 and 0 <= y <= y+h <= 1080
    row = bytes(color)*w
    for i in range(y,y+h):
        start = (i*1920+x)*3
        frame[start:start+len(row)] = row


def put(frame,x,y,rows):
    for i,row in enumerate(rows):
        pos = ((y+i)*1920+x)*3
        frame[pos:pos+len(row)] = row


@lru_cache(maxsize=160)
def client_text(text,paper,ink):
    # The app rounds its glyphs. Trusted chrome uses the terminal palette.
    colors = [bytes((a*i+b*(255-i)+127)//255 for a,b in zip(ink,paper)) for i in range(256)]
    cells = [FONT[(ord(c)-32)*364:][:364] for c in text]
    return [b"".join(colors[v] for cell in cells for v in cell[y:y+13]) for y in range(0,364,13)]


def field(frame,area,active,content,*,notice="",closing=False,edition="One",caret=None,title=None,restore=False,body_active=None):
    x,y,w,h = area
    paper,ink = (ACTIVE,IDENT) if active else (DARK,LIGHT)
    rect(frame,x,y,w,h,paper)
    title_icons(frame,area,restore,ink)
    put(frame,x+13,y+10,label(title or "App field",paper,ink))
    if closing and not title:
        put(frame,x+13*((w-132)//13-11),y+10,label("Closing...",paper,ink))
    x,y,w,h = x+4,y+48,w-8,h-52
    assert 640 <= w <= 960 and 384 <= h <= 576
    # The trusted title can move focus before a stalled client repaints.
    if body_active is not None:
        active=body_active
    rect(frame,x,y,w,h-40,PAPER)
    row,col = 0,0
    positions = []
    for c in content:
        if c != "\n" and col == (w-42)//13:
            col,row = 0,row+1
        positions.append((col,row))
        if c == "\n":
            col,row = 0,row+1
        else:
            col += 1
    positions.append((col,row))
    cx,cy = positions[-1 if caret is None else caret]
    rows=(h-80)//32
    top=max(0,cy+1-rows)
    for (col,row),c in zip(positions,content):
        if c > " " and top <= row < top+rows:
            put(frame,x+20+13*col,y+20+(row-top)*32,client_text(c,PAPER,INK))
    if active:
        rect(frame,x+19+cx*13,y+21+(cy-top)*32,2,24,TEAL)
    bg,fg = ((224,241,232),TEAL) if active else ((235,237,237),(78,88,97))
    rect(frame,x,y+h-40,w,40,bg)
    rect(frame,x+20,y+h-25,10,10,fg)
    if not active:
        rect(frame,x+22,y+h-23,6,6,bg)
    put(frame,x+40,y+h-34,client_text("Editing" if active else "Inactive",bg,fg))
    put(frame,x+w-59,y+h-34,client_text(edition,bg,TEAL))
    if closing:
        notice = "Discard? Y yes / Esc stay" if closing is True else closing
    put(frame,x+176,y+h-34,client_text(notice[:(w-248)//13+1],bg,INK))
    for px,py,mark in ((x,y,(17,83,211)),(x+w-1,y,(211,83,17)),(x,y+h-1,TEAL),(x+w-1,y+h-1,INK)):
        rect(frame,px,py,1,1,mark)


def tasks(frame,live,focus,parked,highlight):
    start_button(frame)
    for i in live:
        paper,ink = (44,60,80),LIGHT
        state = ""
        if i == focus:
            paper,ink = ACTIVE,IDENT
        if i in parked:
            paper,ink = (25,37,54),(186,205,227)
            state = " - Minimized"
        if i == highlight:
            paper,ink = (255,190,82),(23,30,42)
        name = "3 App" if i == 2 else f"{i+1} Terminal"
        put(frame,402+i*376,1052,label(f" {name:11}{state:16}",paper,ink))


def three(lines,focus,*,area=INITIAL,content=START,order=(2,1,0),parked=(),enlarged=(),
          highlight=None,tip=None,resize=None,beam=False,areas=(LEFT,RIGHT),**options):
    frame=redraw([],slots=())
    assert set(order)=={0,1,2} and len(order)==3
    live=[i for i,r in enumerate((*areas,area)) if r]
    for i in reversed(order):
        if i not in live or i in parked:
            continue
        if i == 2:
            field(frame,area,focus==2,content,restore=2 in enlarged,**options)
            continue
        x,y,w,h=areas[i]
        terminal=redraw([(areas[i],lines[i],i==focus,editor_caret(lines[i]))],slots=(),maximized=(0,) if i in enlarged else ())
        for row in range(y,y+h):
            pos=(row*1920+x)*3
            frame[pos:pos+3*w]=terminal[pos:pos+3*w]
    tasks(frame,live,focus,parked,highlight)
    if tip:
        frame=overlay(frame,*tip,text=beam,resize=resize)
    return frame


def expect(g,name,lines,focus,**kwargs):
    wanted=three(lines,focus,**kwargs)
    assert len(wanted)==1920*1080*3
    actual=g.verify_pixels(name,[(0,wanted)],timeout=8)
    print("Whole frame",name,sha256(actual).hexdigest(),flush=True)
    return actual
