"""Control identity on the ordinary paired Notepad package, beside both terminal drafts."""
import struct
from desktop_pixels import title_point
from window_pixels import INITIAL
from test_window_recovery import slept
from test_cursor import NW_SE
from test_notepad import show
from test_grid import move_pointer
from test_selection import wait
from test_system import button
from test_window_continuity import (
    BUILD, FIRST, FUNCTIONAL, LEFT, RIGHT, Volume, choose, drafts, finish, launch,
    observed, owners, progress, register, registration, scene, select_app, select_profile,
    settled, stable, throttle, trace_plan, visit, workspace, writes,
)

SMALL = (552,224,656,432)
DIRTY = "Unsaved changes"
PROMPT = "Discard changes? Y discard / Esc stay"


def stale(g,lines,folder,plan):
    tip = (1290,294)
    move_pointer(g,*tip)
    show(g,lines,"on-save",FIRST,DIRTY,dirty=True,tip=tip)
    # Pause this app at its actual prompt submission. Sample a click
    # on the old Save image and capture the detailed reply at pickup.
    reply = "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 497"
    plan.stop("grid",reply+" && *(long long*)0x401fe041 == 1","scene")
    plan.stop("window","$rdi == 0x425506")
    plan.commands.append("dump binary memory prompt 0x401fe010 0x401fe056")
    plan.delay(3)
    plan.stop("grid",reply+" && *(unsigned char*)0x401fe09f >= 1","scene")
    plan.commands.append("dump binary memory click 0x401fe010 0x401fe201")
    with trace_plan(folder,plan,"queued-save") as (path,done):
        g.key("ctrl","w")
        wait(path/"delayed")
        show(g,lines,"previous",FIRST,DIRTY,dirty=True,tip=tip,pending=True)
        button(g,True)
        button(g,False)
        done()
        seq, = struct.unpack_from("<Q",(path/"prompt").read_bytes(),18)
        packet = (path/"click").read_bytes()
        shown,close = struct.unpack_from("<QQ",packet,41)
        count = packet[143]
        print("prompt",seq,"presented",shown,"close",close,"samples",count)
        assert close and seq and count == 2
        for offset,kind in ((217,0),(245,2)):
            sample,_,x,y,_,mods,actual,outside = struct.unpack_from("<QQHHBBBB",packet,offset)
            print("pointer",sample,x,y,actual)
            assert 0 < sample < seq and (x,y,mods,actual,outside) == (730,30,0,kind,0)
    show(g,lines,"still-reviewing",FIRST,PROMPT,dirty=True,tip=tip,closing=True)
    g.key("tab")
    show(g,lines,"alive",FIRST,PROMPT,dirty=True,tip=tip,closing=True,control="discard")
    assert writes(g) == 0
    # A genuinely new click in the very same place must work.
    button(g,True)
    button(g,False)
    return "Low tide",tip,0


def keyboard(g,lines,folder,plan):
    g.key("shift","left")
    show(g,lines,"selected",FIRST,DIRTY,dirty=True,caret=8,anchor=9)
    g.key("tab")
    g.key("tab")
    show(g,lines,"wide",FIRST,DIRTY,dirty=True,caret=8,anchor=9,control="button")
    g.key("f8")
    for key,count in (("left",20),("up",16)):
        for _ in range(count):
            g.key(key)
    g.key("ret")
    def selected(name,control):
        show(g,lines,name,FIRST,DIRTY,dirty=True,caret=8,anchor=9,control=control,area=SMALL)
    selected("compact","button")
    g.key("shift","tab")
    selected("reverse","file")
    g.key("ret")
    selected("expanded","item")
    g.key("esc")
    selected("back","body")
    g.key("b")
    result = "Low tideb"
    show(g,lines,"replaced",result,DIRTY,dirty=True,area=SMALL)
    g.key("ctrl","w")
    show(g,lines,"stay-first",result,PROMPT,dirty=True,closing=True,area=SMALL)
    g.key("ret")
    show(g,lines,"stayed",result,DIRTY,dirty=True,area=SMALL)
    assert writes(g) == 0
    g.key("tab")
    show(g,lines,"compact-file",result,DIRTY,dirty=True,control="file",area=SMALL)
    g.key("ret")
    show(g,lines,"compact-menu",result,DIRTY,dirty=True,control="item",area=SMALL)
    g.key("ret")
    show(g,lines,"saved",result,"Saved",area=SMALL)
    g.key("shift","home")
    show(g,lines,"old-selection",result,"Saved",area=SMALL,caret=0,anchor=len(result))
    choose(g,"other",True,"replace")
    show(g,lines,"new-document","Keep me","Ready",area=SMALL)
    g.key("ctrl","w")
    return result,None,23


def dragging(g,lines,folder,plan):
    tip = (610,352)
    move_pointer(g,*tip)
    show(g,lines,"aim",FIRST,DIRTY,dirty=True,tip=tip)
    button(g,True)
    show(g,lines,"held",FIRST,DIRTY,dirty=True,tip=tip,caret=2)
    tip = (675,352)
    move_pointer(g,*tip)
    show(g,lines,"drag",FIRST,DIRTY,dirty=True,tip=tip,anchor=2,caret=7)
    g.key("esc")
    show(g,lines,"cancelled",FIRST,DIRTY,dirty=True,tip=tip)
    button(g,False)
    button(g,True)
    show(g,lines,"held-again",FIRST,DIRTY,dirty=True,tip=tip,caret=7)
    g.key("ctrl","bracket_right")
    show(g,lines,"away",FIRST,DIRTY,dirty=True,tip=tip,order=(1,2,0),focus=1)
    button(g,False)
    select_app(g,"notepad",step="return")
    show(g,lines,"restored",FIRST,DIRTY,dirty=True,tip=tip)
    button(g,True)
    button(g,False)
    show(g,lines,"fresh",FIRST,DIRTY,dirty=True,tip=tip,caret=7)
    g.key("x")
    result = "Low tidxea"
    show(g,lines,"inserted",result,DIRTY,dirty=True,tip=tip,caret=8)
    g.key("ctrl","s")
    show(g,lines,"saved",result,"Saved",tip=tip,caret=8)
    tip = (1290,294)
    move_pointer(g,*tip)
    show(g,lines,"park",result,"Saved",tip=tip,caret=8)
    g.key("ctrl","w")
    return result,tip,23


def resize(g,lines,folder,plan):
    # All nine new lines arrive after the snapshot. Narrowing the
    # window must scroll without changing the logical selection.
    text = FIRST+"".join("\n"+ch for ch in "bcdefghij")
    selected = dict(caret=len(text)-1,anchor=len(text),dirty=True)
    tip = (100,100)
    small = dict(tip=tip,area=SMALL,top=3)
    throttle(g,1)
    try:
        g.key("ctrl","s")
        issued = progress(g,0)
        show(g,lines,"saving",FIRST,"Saving...",saving=True,dirty=True)
        g.type(text[len(FIRST):])
        g.key("shift","left")
        def pending(name,**opts):
            show(g,lines,name,text,"Saving...",saving=True,**selected,**opts)
        pending("later")
        move_pointer(g,1366,782)
        pending("grip",tip=(1366,782),resize=NW_SE)
        button(g,True)
        move_pointer(g,1206,654)
        pending("minimum",area=SMALL,tip=(1206,654),top=3,resize=NW_SE)
        button(g,False)
        move_pointer(g,*tip)
        pending("resized",**small)
        for i,letter,order in ((1,"r",(1,2,0)),(0,"l",(0,1,2))):
            g.key("ctrl","bracket_right")
            pending("peer-"+letter,focus=i,order=order,**small)
            g.key(letter)
            lines[i][-1] += letter
            pending("type-"+letter,focus=i,order=order,**small)
            g.key("backspace")
            lines[i][-1] = lines[i][-1][:-1]
            pending("undo-"+letter,focus=i,order=order,**small)
        g.key("ctrl","bracket_right")
        pending("both",focus=1,order=(1,0,2),**small)
        select_app(g,"notepad",step="return")
        pending("returned",**small)
        assert 0 < issued < progress(g,issued) < 23
    finally:
        throttle(g,0)
    notice = "Saved. Later edits unsaved"
    show(g,lines,"preserved",text,notice,**selected,**small)
    move_pointer(g,644,387)
    small["tip"] = (644,387)
    show(g,lines,"wheel-target",text,notice,**selected,**small)
    for key,top in (("wheel-up",2),("wheel-down",3)):
        button(g,True,key)
        button(g,False,key)
        small["top"] = top
        show(g,lines,key,text,notice,**selected,**small)
    g.key("z")
    text = text[:-1]+"z"
    show(g,lines,"replace",text,DIRTY,dirty=True,**small)
    move_pointer(g,*tip)
    small["tip"] = tip
    g.key("ctrl","w")
    show(g,lines,"review",text,PROMPT,closing=True,dirty=True,**small)
    g.key("y")
    return FIRST,tip,23


def stalled(g,lines,folder,plan):
    # Hold the editor before a real frame submission. The title and
    # taskbar belong to the desktop, even with no new application image.
    plan.stop("window","$rdi == 0x425506")
    plan.delay(6)
    with trace_plan(folder,plan,"notepad-stall") as (path,done):
        g.key("b")
        wait(path/"delayed")
        done()
    slept(owners(g,folder,plan.images["kernel"],"asleep",ready=settled))
    tip = title_point(INITIAL,0)
    move_pointer(g,*tip)
    show(g,lines,"title",FIRST,DIRTY,tip=tip,dirty=True)
    button(g,True)
    button(g,False)
    move_pointer(g,100,100)
    show(g,lines,"minimized",FIRST,DIRTY,focus=1,parked=(2,),tip=(100,100))
    tip = (1490,1062)
    move_pointer(g,*tip)
    show(g,lines,"retrieve",FIRST,DIRTY,focus=1,parked=(2,),tip=tip)
    button(g,True)
    button(g,False)
    show(g,lines,"restored-asleep",FIRST,DIRTY,dirty=True,tip=tip)
    slept(owners(g,folder,plan.images["kernel"],"after-restore",ready=settled))
    result = FIRST+"b"
    show(g,lines,"awake",result,DIRTY,dirty=True,tip=tip)
    g.key("ctrl","s")
    show(g,lines,"saved",result,"Saved",tip=tip)
    g.key("ctrl","w")
    return result,tip,23


def full(g,lines,folder,plan):
    # Fill the bounded document across several visual wraps. Refusal
    # must retain every byte, while a replacement at capacity still fits.
    text = FIRST
    while len(text) < 256:
        part = "x"*min(40,256-len(text))
        g.type(part)
        text += part
        show(g,lines,"length-"+str(len(text)),text,DIRTY,dirty=True)
    g.key("z")
    show(g,lines,"refused",text,"Full at 256 bytes",dirty=True)
    g.key("shift","left")
    show(g,lines,"unchanged",text,"Full at 256 bytes",dirty=True,caret=255,anchor=256)
    g.key("z")
    text = text[:-1]+"z"
    show(g,lines,"fits",text,DIRTY,dirty=True)
    g.key("ctrl","w")
    show(g,lines,"full-review",text,PROMPT,dirty=True,closing=True)
    g.key("tab")
    show(g,lines,"discard-focused",text,PROMPT,dirty=True,closing=True,control="discard")
    g.key("ret")
    return "Low tide",None,0


def edges(g,lines,folder,plan):
    tip=(610,352)
    move_pointer(g,*tip)
    show(g,lines,"aim",FIRST,DIRTY,dirty=True,tip=tip)
    plan.stop("window", "$rdi == 2 && *(unsigned short*)0x401fe010 == 0x701")
    plan.delay(.25)
    plan.stop("grid", "$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 497 && "
              "*(unsigned char*)0x401fe09f > 0", "scene")
    plan.commands.append("dump binary memory packet 0x401fe010 0x401fe201")
    with trace_plan(folder,plan,"word") as (trace,done):
        button(g,True)
        wait(trace/"delayed")
        button(g,False)
        button(g,True)
        button(g,False)
        done()
        raw = (trace/"packet").read_bytes()
        points = [struct.unpack_from("<QQHHBBBBi",raw,217+28*i) for i in range(raw[143])]
        print("Captured double-click",points)
        assert [p[6] for p in points] == [0,2,0,2]
        assert all(p[0] == points[0][0] != 0 and p[2:4] == (50,88) for p in points)
        assert 0 <= points[2][1]-points[0][1] <= 500_000_000
    show(g,lines,"word",FIRST,DIRTY,dirty=True,tip=tip,anchor=0,caret=3)
    g.key("esc")
    show(g,lines,"collapsed",FIRST,DIRTY,dirty=True,tip=tip,caret=3)
    tip=(597,352)
    move_pointer(g,*tip)
    show(g,lines,"begin",FIRST,DIRTY,dirty=True,tip=tip,caret=3)
    button(g,True)
    show(g,lines,"down",FIRST,DIRTY,dirty=True,tip=tip,caret=1)
    tip=(1400,352)
    move_pointer(g,*tip)
    show(g,lines,"edge",FIRST,DIRTY,dirty=True,tip=tip,anchor=1)
    button(g,False)
    tip=(697,352)
    move_pointer(g,*tip)
    show(g,lines,"released",FIRST,DIRTY,dirty=True,tip=tip,anchor=1)
    g.key("k")
    show(g,lines,"replacement","Lk",DIRTY,dirty=True,tip=tip)
    g.key("ctrl","s")
    show(g,lines,"after","Lk","Saved",tip=tip)
    tip=(1290,294)
    move_pointer(g,*tip)
    show(g,lines,"park","Lk","Saved",tip=tip)
    g.key("ctrl","w")
    return "Lk",tip,23


def clipboard(g,lines,folder,plan):
    # Reverse selection across a line end. Undo and redo must carry
    # both endpoints, even when a save changes the clean baseline.
    g.type("\nbc")
    draft = FIRST+"\nbc"
    show(g,lines,"two",draft,DIRTY,dirty=True)
    for _ in range(4):
        g.key("shift","left")
    ends = dict(caret=8,anchor=12)
    show(g,lines,"reverse",draft,DIRTY,dirty=True,**ends)
    g.key("ctrl","x")
    show(g,lines,"cut","Low tide","Ready")
    g.key("ctrl","z")
    show(g,lines,"restored",draft,DIRTY,dirty=True,**ends)
    g.key("ctrl","shift","z")
    show(g,lines,"redone","Low tide","Ready")
    g.key("ctrl","v")
    show(g,lines,"pasted",draft,DIRTY,dirty=True)
    g.key("ctrl","a")
    show(g,lines,"all",draft,DIRTY,dirty=True,anchor=0)
    g.key("ctrl","c")
    g.type("\nx"*14)
    show(g,lines,"scrolled","\nx"*14,DIRTY,dirty=True,top=4)
    g.key("ctrl","a")
    show(g,lines,"offscreen","\nx"*14,DIRTY,dirty=True,top=4,anchor=0)
    g.key("ctrl","v")
    show(g,lines,"short",draft,DIRTY,dirty=True)
    g.key("ctrl","s")
    show(g,lines,"saved",draft,"Saved")
    g.key("ctrl","z")
    show(g,lines,"earlier","\nx"*14,DIRTY,dirty=True,top=4,anchor=0)
    g.key("ctrl","y")
    show(g,lines,"clean",draft,"Ready")
    choose(g,"other",False,"replace")
    show(g,lines,"readonly","Keep me","Read only",writable=False)
    g.key("ctrl","z")
    g.key("ctrl","a")
    g.key("ctrl","x")
    show(g,lines,"no-cut","Keep me","Read only. File unchanged",writable=False,anchor=0)
    g.key("ctrl","c")
    choose(g,"tide",True,"return")
    show(g,lines,"reopen",draft,"Ready")
    g.key("ctrl","v")
    show(g,lines,"local",draft+"Keep me",DIRTY,dirty=True)
    g.key("ctrl","z")
    show(g,lines,"original",draft,"Ready")
    g.key("ctrl","w")
    return draft,None,23


def run(case):
    package = (BUILD/"notepad.pkg").read_bytes()
    with workspace({"one":package}) as folder:
        with visit(folder,"install-controls-"+case.__name__) as g:
            register(g,package)
        original = registration(folder,package,command=b"notepad")
        with observed(folder,"controls-"+case.__name__,package) as (g,plan):
            lines = drafts(g)
            def baseline(name):
                return stable(owners(g,folder,plan.images["kernel"],name,ready=settled))
            before = baseline("terminals")
            launch(g,"notepad")
            show(g,lines,"loaded","","Ctrl+N new / Ctrl+O open / F4 choose",focus=None,writable=False)
            choose(g,"tide",True,"edit")
            show(g,lines,"file","Low tide","Ready")
            g.key("a")
            show(g,lines,"changed",FIRST,DIRTY,dirty=True)
            result,tip,count = case(g,lines,folder,plan)
            scene(g,"closed",lines,[LEFT,RIGHT],None,cursor=tip)
            assert writes(g) == count and baseline("retired") == before
            finish(g,lines,cursor=tip)
        assert registration(folder,package,command=b"notepad") == original
        disk = Volume(folder/"volume-0.img")
        disk.verify()
        assert disk.read("projects/tide") == result.encode()
        assert disk.read("projects/other") == b"Keep me"
        with visit(folder,"cold-controls-"+case.__name__) as g:
            g.submit("submitted-only","read @projects/tide",*result.split("\n"))
            g.submit("sibling","read @projects/other","Keep me")
    print("PASS controls",case.__name__,"exact cold bytes, sibling and both terminals")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    for test in (stale,keyboard,dragging,edges,resize,stalled,full,clipboard):
        run(test)
