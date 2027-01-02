"""Installed application selection in the paired desktop alongside two shells."""
from test_boot import symbols
from test_selection import wait
import sys

from test_notepad import show, QUESTION, REVOKED
from test_window_continuity import (
    BUILD, FUNCTIONAL, LEFT, RIGHT, PROMPT, Volume, drafts, finish, launch,
    observed, owners, progress, register, registration, scene, select_app, select_profile,
    settled, stable, trace_plan, visit, workspace, writes,
)
from test_window_scene import panel
from volume import append

MODE = "@projects   R read   E edit   Esc cancel"
PENDING = QUESTION


def check(g, tag, message):
    panel(g, tag, message, third=True)


def begin(g, tag, edit=True):
    g.key("ctrl", "o")
    check(g, tag+"-mode", MODE)
    g.key("e" if edit else "r")
    check(g, tag+"-field", ("Edit" if edit else "Read")+" @projects/")


def review(g, tag, mode, name):
    prefix = f"Enter {mode} @projects/"
    width = 56-len(prefix)
    for start in range(0, len(name), width):
        title = prefix
        if start+width < len(name):
            title = f"{1+start//width:02d}/{1+(len(name)-1)//width:02d}"+prefix[5:]
        check(g, tag+"-review-"+str(start), title+name[start:start+width])
        g.key("ret")


def target(g, tag, name):
    begin(g, tag)
    g.type(name+"\n")
    review(g, tag, "edit", name)


def new_target(g, tag):
    g.key("ctrl", "shift", "s")
    check(g, tag+"-destination", "New @projects/")


def nested(g, lines, snap):
    target(g, "open", "tide")
    show(g, lines, "original", "Low tide", "Ready")
    prior = snap("original")
    g.type("abc")
    draft = "Low tideabc"
    show(g, lines, "changed", draft, "Unsaved changes", dirty=True)
    target(g, "second", "other")
    show(g, lines, "waiting", draft, PENDING, review=("tide","other"), dirty=True)
    new_target(g, "nested")
    g.type("copied\n")
    check(g, "decline", "Enter new @projects/copied")
    assert writes(g) == 0
    g.key("esc")
    show(g, lines, "cancel-inner", draft, PENDING, review=("tide","other"), dirty=True)
    g.key("esc")
    show(g, lines, "cancel-outer", draft, "Unsaved changes", dirty=True)
    assert writes(g) == 0
    g.key("ctrl", "s")
    show(g, lines, "original-saved", draft, "Saved")
    assert writes(g) == 23
    g.key("d")
    show(g, lines, "later", draft+"d", "Unsaved changes", dirty=True)
    target(g, "again", "other")
    show(g, lines, "again-waiting", draft+"d", PENDING, review=("tide","other"), dirty=True)
    new_target(g, "copy")
    g.type("copied\n")
    review(g, "copy", "new", "copied")
    show(g, lines, "selected", "Keep me", "Ready")
    assert writes(g) == 46
    assert stable(snap("after"))[1:4] == stable(prior)[1:4]
    return {"tide":draft, "copied":draft+"d", "other":"Keep me"}



SHORT = "a"*28+".txt"
LONG = "b"*29+".txt"
TAIL = "c"*250+".txtz"
MIDDLE = TAIL[:126]+"y"+TAIL[127:]
LAST = TAIL[:-1]+"y"
ODD = "special-\u00e9-\u200b-\\x20"
EXAMPLES = {SHORT:"Thirty two",LONG:"Thirty three",TAIL:"Last z",LAST:"Last y",
            MIDDLE:"Middle y",ODD:"Untouched",ODD+"z":"Special"}


def names(g,lines,snap):
    for i,name in enumerate((SHORT,LONG)):
        target(g,"short"+str(i),name)
        show(g,lines,"typed"+str(i),EXAMPLES[name],"Ready")
    begin(g,"long")
    g.type(TAIL)
    g.burst("x\n")
    check(g,"too-long","255 bytes max. Fix: ")
    assert writes(g) == 0
    g.key("backspace")
    g.type("y\n")
    review(g,"exact","edit",LAST)
    show(g,lines,"last",EXAMPLES[LAST],"Ready")
    g.key("z")
    result = EXAMPLES[LAST]+"z"
    show(g,lines,"changed",result,"Unsaved changes",dirty=True)
    g.key("ctrl","s")
    show(g,lines,"saved",result,"Saved")
    assert writes(g) == 23
    return {**EXAMPLES,LAST:result,"tide":"Low tide","other":"Keep me"}


def browse(g,lines,snap):
    begin(g,"browse")
    g.key("c")
    g.key("tab")
    check(g,"first","001 Up/Dn Enter F  "+TAIL[:17]+"..."+TAIL[-17:])
    g.key("down")
    check(g,"second","002 Up/Dn Enter F  "+LAST[:17]+"..."+LAST[-17:])
    g.key("down")
    check(g,"third","003 Up/Dn Enter F  "+MIDDLE[:17]+"..."+MIDDLE[-17:])
    g.key("ret")
    review(g,"middle","edit",MIDDLE)
    show(g,lines,"exact-middle",EXAMPLES[MIDDLE],"Ready")
    begin(g,"special",False)
    g.type("spe")
    g.key("tab")
    escaped = r"special-\xC3\xA9-\xE2\x80\x8B-\x5Cx20"
    check(g,"literal","001 Up/Dn Enter F  "+escaped)
    g.key("f")
    check(g,"fill","Read @projects/")
    # Change the result, keeping the unsupported bytes verbatim.
    g.type("z\n")
    review(g,"bytes","read",escaped+"z")
    show(g,lines,"exact-special",EXAMPLES[ODD+"z"],"Read only",writable=False)
    g.key("ctrl","s")
    show(g,lines,"protected",EXAMPLES[ODD+"z"],"Read only. File unchanged",writable=False)
    assert writes(g) == 0
    return {**EXAMPLES,"tide":"Low tide","other":"Keep me"}


def create(g,lines,snap):
    target(g,"open","tide")
    show(g,lines,"known","Low tide","Ready")
    g.key("x")
    draft = "Low tidex"
    show(g,lines,"edit",draft,"Unsaved changes",dirty=True)
    new_target(g,"existing")
    g.type("other\n")
    check(g,"refused","File exists. Choose a new name. Esc back.")
    g.key("esc")
    show(g,lines,"safe",draft,"Selection failed. Draft kept",dirty=True)
    assert writes(g)==0
    new_target(g,"new")
    g.type(TAIL+"\n")
    review(g,"destination","new",TAIL)
    show(g,lines,"copy",draft,"Copy saved")
    assert writes(g)==23
    g.key("y")
    show(g,lines,"new-change",draft+"y","Unsaved changes",dirty=True)
    g.key("ctrl","s")
    show(g,lines,"saved",draft+"y","Saved")
    assert writes(g)==46
    return {"tide":"Low tide","other":"Keep me",TAIL:draft+"y"}


def lifetime(g,lines,snap):
    target(g,"live","tide")
    show(g,lines,"grant","Low tide","Ready")
    assert all(t[0]!="picker" for t in snap("after-pickup")["tasks"].values())
    g.type("yes")
    text="Low tideyes"
    def kept(tag):
        show(g,lines,tag,text,"Unsaved changes",dirty=True)
    kept("kept")
    begin(g,"lose")
    current = snap("picking")
    (slot,) = [i for i,t in current["tasks"].items() if t[0]=="picker"]
    plan = snap.plan
    plan.stop("grid", "$rdi == 38 && *(long long*)0x401fe000 == 0x53460018", "picker")
    plan.commands.append("set $rdi = 1")
    with trace_plan(snap.folder,plan,"lost-picker"):
        g.type("other\n")
        check(g,"lost","File lookup interrupted. Try again.")
    g.key("esc")
    show(g,lines,"retry",text,"Selection failed. Draft kept",dirty=True)
    begin(g,"fresh")
    fresh = snap("fresh-picker")
    assert fresh["tasks"][slot][0] == "picker"
    g.key("esc")
    show(g,lines,"fresh-cancel",text,"Selection failed. Draft kept",dirty=True)
    g.key("ctrl","s")
    show(g,lines,"saved",text,"Saved")
    assert writes(g) == 23
    g.key("f3")
    check(g,"revoke","File access revoked. Esc back.")
    g.key("esc")
    select_app(g,"notepad",step="ended")
    show(g,lines,"withdrawn",text,REVOKED,writable=False)
    return {"tide":text,"other":"Keep me"}


def stall(g,lines,snap):
    target(g,"known","tide")
    show(g,lines,"ready","Low tide","Ready")
    g.key("x")
    draft="Low tidex"
    show(g,lines,"edited",draft,"Unsaved changes",dirty=True)
    begin(g,"delayed")
    plan = snap.plan
    plan.images["filesystem"] = symbols(snap.folder,"filesystem")
    plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 7","persistent")
    plan.delay(8)
    with trace_plan(snap.folder,plan,"listing") as (path,done):
        g.key("tab")
        wait(path/"delayed")
        done()
    check(g,"reading","Listing files. Esc to cancel.")
    g.key("esc")
    show(g,lines,"returned",draft,"Unsaved changes",dirty=True)
    g.key("y")
    show(g,lines,"editing",draft+"y","Unsaved changes",dirty=True)
    assert any(t[0]=="persistent" and t[1]==6 for t in snap("still-waiting")["tasks"].values())
    begin(g,"different")
    g.type("ti\n")
    check(g,"not-prefix","No such file in @projects. Esc back.")
    g.key("esc")
    show(g,lines,"retained",draft+"y","Selection failed. Draft kept",dirty=True)
    g.key("ctrl","s")
    show(g,lines,"saved",draft+"y","Saved")
    assert writes(g)==23
    return {"tide":draft+"y","other":"Keep me"}


def changed(g,lines,snap,listed):
    target(g,"original","tide")
    show(g,lines,"ready","Low tide","Ready")
    g.key("x")
    draft="Low tidex"
    show(g,lines,"edited",draft,"Unsaved changes",dirty=True)
    g.key("ctrl","bracket_right")
    def peer(step):
        show(g,lines,step,draft,"Unsaved changes",focus=1,order=(1,2,0),dirty=True)
    peer("peer")
    plan = snap.plan
    plan.images["files"] = symbols(snap.folder,"files")
    plan.stop("files","$rdi == 2 && $rdx == 1 && *(char*)0x401fe011 == 28","files")
    plan.delay(7)
    with trace_plan(snap.folder,plan,"rename") as (path,done):
        g.type("move other ebb\n")
        wait(path/"delayed")
        done()
    select_app(g,"notepad",step="resume")
    # The shell is waiting for its command. Verify the entire focused
    # editor before issuing another shortcut, then check both shells too.
    from window_pixels import INITIAL, three
    from test_notepad import note
    frame = three(lines,2,client=note,content=draft,notice="Unsaved changes",dirty=True)
    x,y,w,h = INITIAL
    g.verify_pixels("refocused",[(i,frame[i:i+3*w]) for i in
                    ((1920*j+x)*3 for j in range(y,y+h))])
    begin(g,"peer-change")
    if listed:
        g.type("oth")
        g.key("tab")
        expected = "001 Up/Dn Enter F  other"
    else:
        g.type("other\n")
        expected = "Enter edit @projects/other"
    check(g,"before-move",expected)
    assert writes(g)==0
    progress(g,0)
    lines[1][-1]+="move other ebb"
    lines[1].append(PROMPT)
    check(g,"after-move",expected)
    g.key("ret")
    check(g,"stale","File changed. Choose again.")
    g.key("esc")
    show(g,lines,"retained",draft,"Selection failed. Draft kept",dirty=True)
    before=writes(g)
    g.key("ctrl","s")
    show(g,lines,"saved",draft,"Saved")
    assert writes(g)==before+23
    return {"tide":draft,"ebb":"Keep me"}


def pointer(g,lines,snap):
    from test_grid import move_pointer,pointer_tip
    from test_system import button
    def click(tag,col):
        tip=(402+col*13,1023)
        move_pointer(g,*tip)
        g.verify_pixels(tag,pointer_tip(*tip,floating=True))
        button(g,True)
        button(g,False)
        move_pointer(g,100,100)
        g.verify_pixels(tag+"-away",pointer_tip(100,100,floating=True))
    g.key("ctrl","o")
    check(g,"mode",MODE)
    click("edit",23)
    check(g,"field","Edit @projects/")
    g.type("tid")
    click("list",48)
    check(g,"row","001 Up/Dn Enter F  tide")
    click("pick",11)
    check(g,"review","Enter edit @projects/tide")
    click("approve",3)
    show(g,lines,"approved","Low tide","Ready",tip=(100,100))
    assert writes(g)==0
    return {"tide":"Low tide","other":"Keep me"}


def replace(g,lines,snap):
    old = snap("first-instance")
    (slot,) = [i for i,t in old["tasks"].items() if t[0]=="window"]
    begin(g,"early")
    plan = snap.plan
    plan.stop("grid", "$rdi == 38 && *(long long*)0x401fe000 == 0x53460018", "picker")
    plan.delay(8)
    with trace_plan(snap.folder,plan,"old-choice") as (path,done):
        g.type("tide\n")
        wait(path/"delayed")
        done()
    check(g,"pending","Checking file. Esc to cancel.")
    g.key("f5")
    check(g,"quit","Enter focus/X stop/Esc  notepad")
    g.key("x")
    check(g,"force","Force quit? Unsaved work will be lost. Y yes / Esc stay")
    g.key("y")
    panel(g,"ended","App ended unexpectedly. F5 to reopen.")
    g.key("esc")
    scene(g,"two-again",lines,[LEFT,RIGHT],None)
    launch(g,"notepad",step="new-instance")
    show(g,lines,"fresh","","Ctrl+N new / Ctrl+O open / F4 choose",focus=None,writable=False)
    select_app(g,"notepad",step="again")
    show(g,lines,"new","","Ctrl+N new / Ctrl+O open / F4 choose",writable=False)
    other = snap("second-instance")
    assert slot not in other["tasks"] or other["tasks"][slot][0]!="window"
    assert any(t[0]=="picker" and t[1]==6 for t in other["tasks"].values())
    begin(g,"fresh-request")
    g.type("other\n")
    check(g,"new-review","Enter edit @projects/other")
    import time
    end = time.monotonic()+10
    while True:
        after=snap("after-restart")
        if sum(t[0]=="picker" for t in after["tasks"].values())==1:
            break
        assert time.monotonic()<end
        time.sleep(.6)
    check(g,"still-other","Enter edit @projects/other")
    g.key("ret")
    show(g,lines,"approved","Keep me","Ready")
    g.key("ctrl","w")
    scene(g,"fresh-ended",lines,[LEFT,RIGHT],None)
    # Reuse the first task slot as well as the one graphical window.
    launch(g,"notepad",step="third-instance")
    show(g,lines,"third","","Ctrl+N new / Ctrl+O open / F4 choose",focus=None,writable=False)
    select_app(g,"notepad",step="third-start")
    show(g,lines,"third-active","","Ctrl+N new / Ctrl+O open / F4 choose",writable=False)
    assert snap("reused")["tasks"][slot][0]=="window"
    begin(g,"third-pick")
    g.key("esc")
    show(g,lines,"third-blank","","Ctrl+N new / Ctrl+O open / F4 choose",writable=False)
    assert writes(g)==0
    return {"tide":"Low tide","other":"Keep me"}


def run(case):
    pkg = (BUILD / "notepad.pkg").read_bytes()
    with workspace({"one":pkg},other_moved=case in ("row","review")) as folder:
        if case in ("names","browse"):
            v = Volume(folder/"volume-0.img")
            for name,content in EXAMPLES.items():
                v = append(v,"projects/"+name,content.encode())
        with visit(folder, "install-picker-"+case) as g:
            register(g,pkg)
        original = registration(folder,pkg,command=b"notepad")
        with observed(folder,"picker-"+case,pkg) as (g,plan):
            lines = drafts(g)
            def snap(tag):
                return owners(g,folder,plan.images["kernel"],tag,ready=settled)
            snap.plan,snap.folder = plan,folder
            if case in ("row","review"):
                # Match the peer's directory and one retired command record
                # on both sides. Init collects the prior access at next use.
                g.key("ret")
                lines[1].extend(["right",PROMPT])
                scene(g,"right-executed",lines,[LEFT,RIGHT],1)
                g.type("cd @projects\n")
                lines[1][-1]+="cd @projects"
                lines[1].append(PROMPT)
                scene(g,"projects",lines,[LEFT,RIGHT],1)
            before = snap("before")
            launch(g,"notepad")
            show(g,lines,"loaded","","Ctrl+N new / Ctrl+O open / F4 choose",focus=None,writable=False)
            select_app(g,"notepad")
            show(g,lines,"active","","Ctrl+N new / Ctrl+O open / F4 choose",writable=False)
            saved = CASES[case](g,lines,snap)
            g.key("ctrl","w")
            tip=(100,100) if case=="pointer" else None
            scene(g,"closed",lines,[LEFT,RIGHT],None,cursor=tip)
            owners(g,folder,plan.images["kernel"],"retired",
                   ready=lambda s: settled(s) and stable(s)==stable(before))
            finish(g,lines,ran_right=case in ("row","review"),cursor=tip)
        assert registration(folder,pkg,command=b"notepad")==original
        disk = Volume(folder/"volume-0.img")
        for name,value in saved.items():
            assert disk.read("projects/"+name)==value.encode()
        with visit(folder,"cold-picker-"+case) as g:
            for name,value in saved.items():
                if name.isascii() and len(name)<20:
                    g.submit("cold-"+name,"read @projects/"+name,value)
        print("PASS picker",case,"exact files, both terminals and retirement",flush=True)


CASES = {"create":create,"replace":replace,"stall":stall,"pointer":pointer,"row":lambda *args: changed(*args,True),
         "review":lambda *args: changed(*args,False),"nested":nested,"names":names,"browse":browse,"lifetime":lifetime}
if __name__=="__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    select_profile(FUNCTIONAL)
    for case in sys.argv[1:] or CASES:
        run(case)
