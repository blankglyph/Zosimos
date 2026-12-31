"""Installed Save routes, checked snapshots and two live terminal drafts."""
import time
from contextlib import ExitStack
from test_window_continuity import (
    BUILD, FIRST, FUNCTIONAL, LEFT, RIGHT, Volume, choose, drafts, finish, launch,
    observed, owners, progress, register, registration, scene, select_app,
    select_profile, settled, stable, throttle, trace_plan, visit, workspace, writes,
)
from test_window_progress import pressure, verify
from test_window_recovery import Schedule, stopped_counts
from test_grid import move_pointer
from test_system import button
from test_selection import wait
from test_boot import symbols
from test_window_scene import panel
from window_pixels import chrome, expect, put, rect, client_text


QUESTION = "Tab choices   Esc cancel   Ctrl+K save as"
START = "Ctrl+N new / Ctrl+O open / F4 choose"
NEW = "New document. Ctrl+S saves as"
REVOKED = "Access revoked. Ctrl+K saves a copy"


def note(frame, area, active, content, *, notice, dirty=False, writable=True,
         saving=False, control="body", closing=False, restore=False, pending=False,
         caret=None, anchor=None, top=0, review=None, page=0, copy_only=False, untitled=False, empty=False, ended=False, body_active=None):
    chrome(frame, area, active, None, closing or pending, restore, None, "notepad")
    if body_active is not None:
        active=body_active
    x, y, w, h = area
    x, y, w, h = x+8, y+40, w-16, h-48
    white, paper, bar = (255,255,255), (255,254,250), (237,243,247)
    ink, muted, line = (26,46,66), (72,92,108), (190,205,211)
    accent, orange = (0,97,89), (186,91,12)
    def box(a,b,c,d,color):
        rect(frame,x+a,y+b,c,d,color)
    def text(a,b,s,bg=bar,fg=ink):
        put(frame,x+a,y+b,client_text(s,bg,fg))
    def action(name,a,b,width,height,s):
        enabled = (name in ("file","stay","back","more") or
                   not saving and (name in ("discard","answer","new","open") or
                                   name == "copy" and not empty or
                                   (dirty or untitled) and writable and not closing))
        edge = orange if active and name == control else line
        bg, fg = (accent,white) if enabled else (bar,muted)
        box(a,b,width,height,edge)
        box(a+2,b+2,width-4,height-4,bg)
        text(a+(width-13*len(s))//2,b+(height-28)//2,s,bg,fg)
    box(0,0,w,h,paper)
    box(0,0,w,59,bar)
    box(0,59,w,1,line)
    if closing or review:
        if control == "body":
            control = "stay"
        action("stay",16,10,104,40,"Stay" if closing else "Cancel")
        if closing:
            text(144,16,"Close Notepad?")
        action("discard",w-120,10,104,40,"Discard" if dirty or review else "Close")
        if dirty or review:
            action("answer",w-296,10,152,40,"Save As" if copy_only else "Save")
    else:
        compact = w <= 704
        title = 272 if compact else 144
        text(title,16,"Notepad")
        if dirty:
            text(title+104,16,"*",bar,orange)
        text(w-112 if compact else w-248,16,"Ctrl+S",bar,muted)
        action("file",16,10,104,40,"File v")
        action("button",144 if compact else w-120,10,104,40,"Save")
    if caret is None:
        caret = len(content)
    if anchor is None:
        anchor = caret
    row = col = 0
    for i,ch in enumerate(content+"\0"):
        if ch not in ("\n","\0") and col >= (w-50)//13:
            row,col = row+1,0
        if i == caret:
            cx,cy = col,row-top
        if top <= row < top+(h-140)//32 and ch != "\0":
            chosen = min(caret,anchor) <= i < max(caret,anchor)
            bg = (181,225,215) if chosen else paper
            if ch != "\n":
                text(24+13*col,76+32*(row-top),ch,bg)
            elif chosen:
                box(24+13*col,76+32*(row-top),6,28,bg)
        if ch == "\n":
            row,col = row+1,0
        else:
            col += 1
    if active and (writable or ended or notice.startswith("Read only") or notice.startswith("Access revoked") or notice.startswith("Access ended")) and control == "body" and not closing and 0 <= cy < (h-140)//32:
        box(23+13*cx,78+32*cy,2,24,accent)
    if review:
        a,b = review
        box(0,60,w,h-108,paper)
        text(24,78,"Save changes before opening?" if b else "Save changes before New?",paper)
        text(24,130,"From",paper,muted)
        text(24,178,"To",paper,muted)
        a,b = a or "(untitled)", b or "(new)"
        text(112,130,a[page*36:page*36+36],paper)
        text(112,178,b[page*36:page*36+36],paper)
        action("back",24,248,128,40,"Previous")
        action("more",168,248,128,40,"Next")
        text(320,254,"Names",paper,muted)
        text(410,254,f"{page+1:02}/{(max(len(a),len(b))+35)//36:02}",paper)
    box(0,h-48,w,1,line)
    box(0,h-47,w,47,bar)
    box(16,h-29,10,10,orange if dirty else accent)
    text(40,h-38,notice)
    if control in ("item","copy","open","new"):
        for i,(key,label) in enumerate((("item","Save     Ctrl+S"),("copy","Save As  Ctrl+K"),
                                        ("open","Open     Ctrl+O"),("new","New      Ctrl+N"))):
            box(16,54+52*i,248,52,ink)
            action(key,18,56+52*i,244,48,label)


def show(g, lines, step, content, notice, *, focus=2, **kwargs):
    expect(g,step,lines,focus,client=note,content=content,notice=notice,**kwargs)


def click(g,lines,step,content,tip,control="body"):
    move_pointer(g,*tip)
    show(g,lines,step,content,"Unsaved changes",dirty=True,tip=tip,control=control)
    button(g,True)
    button(g,False)


def routes(g, lines):
    start = writes(g)
    tip = (1290,294)
    click(g,lines,"aim-save",FIRST,tip)
    show(g,lines,"button",FIRST,"Saved",tip=tip)
    assert writes(g) == start+23
    g.key("b")
    show(g,lines,"second",FIRST+"b","Unsaved changes",tip=tip,dirty=True)
    tip = (620,294)
    click(g,lines,"aim-file",FIRST+"b",tip)
    show(g,lines,"menu",FIRST+"b","Unsaved changes",control="item",tip=tip,dirty=True)
    tip = (650,343)
    click(g,lines,"aim-item",FIRST+"b",tip,"item")
    show(g,lines,"item",FIRST+"b","Saved",tip=tip)
    assert writes(g) == start+46
    g.key("c")
    show(g,lines,"third",FIRST+"bc","Unsaved changes",dirty=True,tip=tip)
    g.key("tab")
    show(g,lines,"file-focus",FIRST+"bc","Unsaved changes",dirty=True,control="file",tip=tip)
    g.key("ret")
    show(g,lines,"key-menu",FIRST+"bc","Unsaved changes",dirty=True,control="item",tip=tip)
    g.key("ret")
    show(g,lines,"key-item",FIRST+"bc","Saved",tip=tip)
    g.key("ctrl","s")
    show(g,lines,"unchanged",FIRST+"bc","No changes to save",tip=tip)
    assert writes(g) == start+69
    g.key("ctrl","w")
    return FIRST+"bc",tip


def keyboard(g, lines, case):
    if case == "modifiers":
        # The extended route delivers these shortcuts as letters plus
        # per-key modifiers. A fresh shifted edit fences the last chord.
        for letter in "cvofn":
            g.key("ctrl",letter)
            if letter == "n":
                show(g,lines,"dirty-new",FIRST,QUESTION,review=("tide",None),dirty=True)
                g.key("esc")
                show(g,lines,"kept-new",FIRST,"Unsaved changes",dirty=True)
            if letter == "o":
                panel(g,"dirty-open","@projects   R read   E edit   Esc cancel",third=True)
                g.key("esc")
                show(g,lines,"dirty-cancel",FIRST,"Unsaved changes",dirty=True)
        g.key("shift","b")
        expected = FIRST+"B"
        show(g,lines,"only-typed",expected,"Unsaved changes",dirty=True)
        assert writes(g) == 0
        g.key("ctrl","s")
        show(g,lines,"saved-typed",expected,"Saved")
        assert writes(g) == 23
    elif case == "held-pointer":
        # Return to the body while the activation key is still down.
        # Park the pointer first so the click can precede typematic.
        tip = (755,370)
        move_pointer(g,*tip)
        expected = FIRST
        show(g,lines,"parked",expected,"Unsaved changes",dirty=True,tip=tip)
        for route in ("button","item"):
            g.key("tab")
            show(g,lines,route+"-file",expected,"Unsaved changes",control="file",dirty=True,tip=tip)
            g.key("tab" if route=="button" else "ret")
            show(g,lines,route+"-armed",expected,"Unsaved changes",control=route,dirty=True,tip=tip)
            start = writes(g)
            g.edge(True,"spc")
            try:
                owner = "button" if route=="button" else "file"
                show(g,lines,route+"-saved",expected,"Saved",control=owner,tip=tip)
                g.execute("input-send-event",events=[
                    dict(type="btn",data=dict(button="left",down=d)) for d in (True,False)])
                time.sleep(.9)
            finally:
                g.edge(False,"spc")
            show(g,lines,route+"-text",expected,"Saved",tip=tip)
            assert writes(g) == start+23
            g.key("spc")
            g.key("b")
            expected += " b"
            show(g,lines,route+"-fresh",expected,"Unsaved changes",dirty=True,tip=tip)
        g.key("ctrl","s")
        show(g,lines,"saved-again",expected,"Saved",tip=tip)
        assert writes(g) == 69
        tip = (1290,294)
        move_pointer(g,*tip)
        show(g,lines,"ready-to-close",expected,"Saved",tip=tip)
        g.key("ctrl","w")
        return expected,tip
    else:
        expected = FIRST
        for route in ("button","item"):
            for dirty in (True,False):
                step = route+("-dirty" if dirty else "-clean")
                notice = "Unsaved changes" if dirty else "Saved"
                g.key("tab")
                show(g,lines,step+"-file",expected,notice,control="file",dirty=dirty)
                g.key("tab" if route=="button" else "ret")
                show(g,lines,step+"-armed",expected,notice,control=route,dirty=dirty)
                start = writes(g)
                if dirty:
                    throttle(g,1)
                try:
                    g.hold("spc",.85)
                    g.key("esc")
                    if dirty:
                        show(g,lines,step+"-released",expected,"Saving...",dirty=True,saving=True)
                        for letter in "cvo":
                            g.key("ctrl",letter)
                        assert start < progress(g,writes(g)) < start+23
                finally:
                    if dirty:
                        throttle(g,0)
                # Check the text and caret after returning to the document.
                show(g,lines,step+"-done",expected,"Saved" if dirty else "No changes to save")
                assert writes(g) == start+(23 if dirty else 0)
            if route == "button":
                g.key("spc")
                g.key("b")
                expected += " b"
                show(g,lines,"fresh-space",expected,"Unsaved changes",dirty=True)
    g.key("ctrl","w")
    return expected,None


def busy(g, lines, trace=None, before_release=None):
    start = writes(g)
    if not trace:
        throttle(g,1)
    try:
        g.key("ctrl","s")
        if trace:
            wait(trace/"delayed")
            issued = writes(g)
            assert issued == start+23
        else:
            issued = progress(g,start)
        def pending(step, text, **opts):
            show(g,lines,step,text,"Saving...",saving=True,dirty=True,**opts)
        pending("saving",FIRST)
        later = FIRST+"b"
        g.key("b")
        pending("editing",later)
        g.key("ctrl","s")
        pending("still-saving",later)
        g.key("ctrl","w")
        show(g,lines,"pending-close",later,"Saving. Esc to stay",dirty=True,saving=True,closing=True)
        g.key("esc")
        pending("stay",later)
        for i, letter, order in ((1,"r",(1,2,0)),(0,"l",(0,1,2))):
            g.key("ctrl","bracket_right")
            pending("peer-"+letter,later,focus=i,order=order)
            g.key(letter)
            lines[i][-1] += letter
            pending("typing-"+letter,later,focus=i,order=order)
            g.key("backspace")
            lines[i][-1] = lines[i][-1][:-1]
            pending("undo-"+letter,later,focus=i,order=order)
        g.key("ctrl","bracket_right")
        pending("both",later,focus=1,order=(1,0,2))
        select_app(g,"notepad",step="return")
        pending("back",later)
        if trace:
            assert writes(g) == issued
        else:
            assert start < issued < progress(g,issued) < start+23
            if before_release:
                before_release()
    finally:
        if not trace:
            throttle(g,0)
    show(g,lines,"ack",later,"Saved. Later edits unsaved",dirty=True)
    assert writes(g) == start+23


def withdrawn(g, lines, folder, plan, live):
    kernel = plan.images["kernel"]
    [body] = [o for o in live["objects"].values() if o["owner"] == "window"]
    [slot] = [i for i,t in live["tasks"].items() if t[0]=="scene"]
    reader = kernel["kernel::loans"]+96*body["slot"]+32
    scene_task = kernel["kernel::tasks"]+3424*slot
    plan.stop("window","$rdi == 0x425506")
    plan.commands.append("set {long long}0x401fe02a = 0")
    plan.stop("grid","$rdi == 4 && (long long)$rsi == -12","scene")
    plan.commands.append("shell touch refused")
    plan.stop("grid",f"$rdi == 4 && *(long long*){reader} == {scene_task}","scene")
    seen = stopped_counts(plan,"reading",private=live["private"])
    plan.delay(3)
    with trace_plan(folder,plan,"refused-save-frame") as (trace,done):
        g.key("ctrl","s")
        wait(trace/"refused")
        g.key("b")
        wait(trace/"delayed")
        done()
    assert any(o["owner"]=="window" and o["reading"] and o["writer"] for o in seen(trace)["objects"].values())
    show(g,lines,"still-old",FIRST,"Unsaved changes",dirty=True)
    g.key("c")
    show(g,lines,"redrawn",FIRST+"bc","Unsaved changes",dirty=True)
    assert writes(g) == 23


def recovery(g, lines, folder, plan):
    # Delay a staged switch, then retire the renderer. Its replacement
    # must acknowledge the job without another app-level operation.
    plan.stop("grid","$rdi == 0x425503 && $rsi == 1643","renderer")
    plan.commands.append("dump binary memory first 0x401fe010 0x401fe208")
    plan.stop("grid","$rdi == 2 && *(long long*)0x401fe000 == 0x534724","renderer")
    plan.stop("grid","$rdi == 4","renderer")
    plan.commands.extend(["dump binary memory staged 0x401fe010 0x401fe078","set $rdi = 1"])
    plan.delay(3)
    plan.stop("grid","$rdi == 0x425503 && $rsi == 1643","renderer")
    plan.commands.append("dump binary memory retry 0x401fe010 0x401fe208")
    plan.stop("grid","$rdi == 4","renderer")
    plan.commands.append("dump binary memory receipt 0x401fe010 0x401fe078")
    with trace_plan(folder,plan,"recover-save-frame") as (trace,done):
        g.key("ctrl","s")
        wait(trace/"delayed")
        show(g,lines,"delayed",FIRST,"Unsaved changes",dirty=True)
        done()
    first,retry = [(trace/name).read_bytes() for name in ("first","retry")]
    assert first[:104] == (trace/"staged").read_bytes()
    assert retry[:104] == (trace/"receipt").read_bytes()
    assert retry[104:] == first[104:] and int.from_bytes(retry[:8],"little") > int.from_bytes(first[:8],"little")
    show(g,lines,"recovered",FIRST,"Saved")
    g.key("b")
    show(g,lines,"resumed",FIRST+"b","Unsaved changes",dirty=True)
    assert writes(g) == 23


def idle(data):
    apps = [t for t in data["tasks"].values() if t[0]=="window"]
    return settled(data) and len(apps)==1 and apps[0][1]==7 and all(h[0]!=8 for h in apps[0][2].values())


def exercise(case):
    package = (BUILD/"notepad.pkg").read_bytes()
    with workspace({"one":package}) as folder:
        with visit(folder,"install-note-"+case) as g:
            register(g,package)
        original = registration(folder,package,command=b"notepad")
        with observed(folder,"note-"+case,package) as (g,plan):
            lines = drafts(g)
            def baseline(name):
                return stable(owners(g,folder,plan.images["kernel"],name,ready=settled))
            before = baseline("two-shells")
            launch(g,"notepad")
            show(g,lines,"loaded","","Ctrl+N new / Ctrl+O open / F4 choose",focus=None,writable=False)
            choose(g,"tide",False,"read")
            show(g,lines,"read-only","Low tide","Read only",writable=False)
            g.key("ctrl","s")
            show(g,lines,"denied","Low tide","Read only. File unchanged",writable=False)
            assert writes(g) == 0
            choose(g,"tide",True,"edit")
            show(g,lines,"file","Low tide","Ready")
            if case == "modifiers":
                for letter in "cvofn":
                    g.key("ctrl",letter)
                    if letter == "n":
                        show(g,lines,"clean-new","",NEW,untitled=True)
                        assert writes(g) == 0
                        choose(g,"tide",True,"again")
                        show(g,lines,"restored","Low tide","Ready")
                    if letter == "o":
                        panel(g,"clean-open","@projects   R read   E edit   Esc cancel",third=True)
                        g.key("esc")
                        show(g,lines,"clean-cancel","Low tide","Ready")
                g.key("tab")
                show(g,lines,"still-clean","Low tide","Ready",control="file")
                g.key("esc")
                show(g,lines,"ready","Low tide","Ready")
            g.key("a")
            show(g,lines,"dirty",FIRST,"Unsaved changes",dirty=True)
            live = owners(g,folder,plan.images["kernel"],"idle",ready=idle)
            (slot,charge), = live["private"].items()
            assert live["tasks"][slot][0] == "window" and charge[4] > 0 and charge[-1] == 0
            if case in ("modifiers","held-space","held-pointer"):
                expected,tip = keyboard(g,lines,case)
            elif case == "routes":
                # Count attempts too, including a Begin refused before any
                # write. Three dirty activations followed by one clean one.
                for expected_call in (38,38,38,1):
                    plan.stop("window","$rdi == 1 || ($rdi == 38 && *(char*)0x401fe011 == 43)")
                    plan.commands.extend([f"if $rdi != {expected_call}", "quit 5", "end"])
                with trace_plan(folder,plan,"count") as (_,done):
                    expected,tip = routes(g,lines)
                    done()
                print("Exactly three Begin_Save calls followed by exit")
            else:
                expected,tip = FIRST,None
                if case == "writer":
                    withdrawn(g,lines,folder,plan,live)
                elif case == "recovery":
                    recovery(g,lines,folder,plan)
                elif case == "combined":
                    plan.images["filesystem"] = symbols(folder,"filesystem")
                    receipt = Schedule(plan.images)
                    check = pressure(plan,private=live["private"],receipt=receipt)
                    with ExitStack() as traces:
                        admitted,done = traces.enter_context(trace_plan(folder,plan,"admitted"))
                        def arm():
                            nonlocal reply
                            done()
                            reply,_ = traces.enter_context(trace_plan(folder,receipt,"released"))
                            assert 0 < writes(g) < 23, "missed delayed publication"
                        reply = None
                        busy(g,lines,before_release=arm)
                    verify(reply,lambda _:check(admitted))
                elif case == "pressure":
                    plan.images["filesystem"] = symbols(folder,"filesystem")
                    check = pressure(plan,private=live["private"])
                    with trace_plan(folder,plan,case) as (trace,done):
                        busy(g,lines,trace)
                        done()
                    verify(trace,check)
                else:
                    assert case == "ordinary"
                    busy(g,lines)
                later = FIRST+("bc" if case == "writer" else "b")
                choose(g,"other",True,"displace")
                show(g,lines,"offered",later,QUESTION,review=("tide","other"),dirty=True)
                g.key("esc")
                show(g,lines,"kept",later,"Unsaved changes",dirty=True)
                g.key("ctrl","w")
                show(g,lines,"review",later,"Discard changes? Y discard / Esc stay",dirty=True,closing=True)
                g.key("y")
                assert writes(g) == 23
            scene(g,"closed",lines,[LEFT,RIGHT],None,cursor=tip)
            after = baseline("retired")
            if case == "recovery":
                # Require a new renderer buffer. Every other owner, task
                # slot, credit, frame count and object number must match.
                assert after[:-1] == before[:-1]
                def split(state):
                    [(number,_,pages)] = [o for o in state[-1] if o[1]=="renderer"]
                    return number,pages,[o for o in state[-1] if o[1]!="renderer"]
                a,b = split(before),split(after)
                assert a[0] != b[0] and a[1] == b[1] == 1519 and a[2] == b[2]
            else:
                assert after == before
            finish(g,lines,cursor=tip)
        assert registration(folder,package,command=b"notepad") == original
        disk = Volume(folder/"volume-0.img")
        disk.verify()
        assert disk.read("projects/tide") == expected.encode()
        assert disk.read("projects/other") == b"Keep me"
        with visit(folder,"cold-note-"+case) as g:
            g.submit("submitted-only","read @projects/tide",expected)
            g.submit("sibling","read @projects/other","Keep me")
    print("PASS",case,"exact cold snapshot and sibling")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    for case in ("routes","modifiers","held-space","held-pointer","ordinary","pressure","combined","writer","recovery"):
        exercise(case)
