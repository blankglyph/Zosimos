"""Independent whole-frame expectations for two terminals and an installed window."""
from functools import lru_cache
from hashlib import sha256

from desktop_pixels import FOCUSED_TITLE, INACTIVE_TITLE, FONT, MERCURY, label, strip, title_icons, window_edges
from test_cursor import overlay
from test_grid import editor_caret
from test_floating import LEFT, RIGHT, redraw

START = "Field notes\n\nLow tide at North Pier.\nThree gulls above the bay."
INITIAL = (552,224,816,560)
MAXIMUM = (472,208,976,624)
PAPER, INK, TEAL = (253,251,245), (28,46,56), (0,99,83)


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


def panel_pixels(text,*,third=False):
    return (402 if third else 590), 1012, label(text,(23,37,53),(240,243,249))


@lru_cache(maxsize=160)
def client_text(text,paper,ink):
    # The app rounds its glyphs. Trusted chrome uses the terminal palette.
    colors = [bytes((a*i+b*(255-i)+127)//255 for a,b in zip(ink,paper)) for i in range(256)]
    cells = [FONT[(ord(c)-32)*364:][:364] for c in text]
    return [b"".join(colors[v] for cell in cells for v in cell[y:y+13]) for y in range(0,364,13)]


def chrome(frame,area,active,title,closing,restore,pressed,command="field"):
    x,y,w,h = area
    paper = FOCUSED_TITLE if active else INACTIVE_TITLE
    ink = (224,234,245)
    accent = (91,228,197) if active else (119,140,158)
    rect(frame,x,y,w,h,paper)
    window_edges(frame,area,paper,accent)
    title_icons(frame,area,restore,pressed)
    put(frame,x+12,y+8,[b"".join(bytes(accent if c == "#" else paper) for c in row) for row in MERCURY])
    put(frame,x+36,y+6,label(title or "App "+command,paper,ink))
    if closing and not title:
        put(frame,x+13*((w-110)//13-11),y+6,label("Closing...",paper,ink))


def field(frame,area,active,content,*,notice="",closing=False,edition="One",caret=None,anchor=None,title=None,restore=False,body_active=None,pressed=None):
    chrome(frame,area,active,title,closing,restore,pressed)
    x,y,w,h = area
    x,y,w,h = x+8,y+40,w-16,h-48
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
    for i,((col,row),c) in enumerate(zip(positions,content)):
        selected = anchor is not None and min(anchor,caret) <= i < max(anchor,caret)
        if (c > " " or selected and c == " ") and top <= row < top+rows:
            bg = (181,225,215) if selected else PAPER
            put(frame,x+20+13*col,y+20+(row-top)*32,client_text(c,bg,INK))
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


def three(lines,focus,*,area=INITIAL,content=START,order=(2,1,0),parked=(),enlarged=(),
          highlight=None,tip=None,resize=None,beam=False,areas=(LEFT,RIGHT),panel=None,client=field,**options):
    frame=redraw([],slots=())
    assert set(order)=={0,1,2} and len(order)==3
    live=[i for i,r in enumerate((*areas,area)) if r]
    for i in reversed(order):
        if i not in live or i in parked:
            continue
        if i == 2:
            client(frame,area,focus==2,content,restore=2 in enlarged,**options)
            continue
        x,y,w,h=areas[i]
        terminal=redraw([(areas[i],lines[i],i==focus,editor_caret(lines[i]))],slots=(),maximized=(0,) if i in enlarged else ())
        for row in range(y,y+h):
            pos=(row*1920+x)*3
            frame[pos:pos+3*w]=terminal[pos:pos+3*w]
    strip(frame,live,focus,parked=parked,highlight=highlight,third=True)
    if panel is not None:
        # The open panel paints two full task slots, including trailing blanks.
        put(frame,*panel_pixels(panel.ljust(56),third=True))
    if tip:
        frame=overlay(frame,*tip,text=beam,resize=resize)
    return frame


def expect(g,name,lines,focus,**kwargs):
    wanted=three(lines,focus,**kwargs)
    assert len(wanted)==1920*1080*3
    actual=g.verify_pixels(name,[(0,wanted)],timeout=8)
    print("Whole frame",name,sha256(actual).hexdigest(),flush=True)
    return actual
