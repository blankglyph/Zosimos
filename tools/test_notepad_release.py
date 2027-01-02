"""Follow the installed editor exercise in order, then reopen both files offline."""
from collections import Counter
import sys

from test_application import CHECKING, INSTALLED
from test_compute import STOPPED, SAVED
from test_cursor import EW, NW_SE
from test_grid import move_pointer, editor_rows
from test_input_selection import SOURCE, drafts as terminal_drafts
from test_selection import wait
from test_window_recovery import Schedule, slept, trace_plan
from test_memory_baseline import segments
from test_memory_growth import MIDDLE
from test_memory_recovery import FAULT, replace_at_pressure
from test_notepad import NEW, QUESTION, START, show
from test_notepad_lifecycle import CLOSE, DIRTY, destination
from test_picker import target
from test_system import button
from test_window_continuity import (
    BUILD, FUNCTIONAL, LEFT, RIGHT, PROMPT, Volume, drafts, finish, launch,
    observed, owners, register, registration, scene, select_app, select_profile,
    settled, stable, visit, workspace, writes,
)
from volume import append
from window_pixels import INITIAL

FIRST = "north\nsouth"
ORIGINAL = FIRST+" east"
COPY = ORIGINAL+" west"
FINAL = COPY+" again!"
BAD = b"a\x00b"


def handles(data):
    # Generations advance when a slot is reused. Compare live kinds per
    # owner, in addition to stable tasks, object numbers and all charges.
    return {i:Counter(h[0] for h in t[2].values()) for i,t in data["tasks"].items()}


class Desktop:
    def __init__(self,g,folder,plan):
        self.g=g
        self.folder=folder
        self.kernel=plan.images["kernel"]
        self.lines=drafts(g)
        self.area=INITIAL
        self.tip=None
        self.before=self.sample("shells")

    def sample(self,name,ready=settled):
        return owners(self.g,self.folder,self.kernel,name,ready=ready)

    def returned(self,name,prior):
        def same(s):
            return (settled(s) and stable(s)==stable(prior) and handles(s)==handles(prior)
                    and all(s[k]==prior[k] for k in ("free","held","standby","private")))
        self.sample(name,same)

    def frame(self,step,text,notice,**kw):
        show(self.g,self.lines,step,text,notice,area=self.area,tip=self.tip,**kw)

    def run(self,tag):
        launch(self.g,"notepad",step=tag)
        self.frame(tag+"-opened","",START,focus=None,writable=False)
        select_app(self.g,"notepad",step=tag+"-focus")
        self.frame(tag+"-active","",START,writable=False)

    def close(self,tag):
        self.g.key("ctrl","w")
        scene(self.g,tag,self.lines,[LEFT,RIGHT],None,cursor=self.tip)
        self.returned(tag+"-collected",self.before)

    def arrange(self):
        g=self.g
        def point(tag,x,y,**kw):
            self.tip=(x,y)
            move_pointer(g,x,y)
            self.frame(tag,FIRST,"Ready",**kw)
        # Drag the title over the left terminal. Move only the right edge,
        # then resize both dimensions at the corner. Check all three views.
        point("title",650,245)
        button(g,True)
        self.area=(452,184,816,560)
        point("moved",550,205)
        button(g,False)
        point("edge",1266,450,resize=EW)
        button(g,True)
        self.area=(452,184,896,560)
        point("wider",1346,450,resize=EW)
        button(g,False)
        point("corner",1346,742,resize=NW_SE)
        button(g,True)
        self.area=(452,184,816,496)
        point("resized",1266,678,resize=NW_SE)
        button(g,False)
        point("released",100,100)
        g.key("ctrl","spc")
        g.key("n")
        self.frame("minimized",FIRST,"Ready",focus=1,parked=(2,))
        point("taskbar",1490,1062,focus=1,parked=(2,))
        button(g,True)
        button(g,False)
        self.frame("retrieved",FIRST,"Ready")
        point("away",100,100)
        g.key("ctrl","bracket_right")
        self.right("keyboard",FIRST,"Ready")
        g.key("x")
        self.lines[1][-1]+="x"
        self.right("only-right",FIRST,"Ready")
        g.key("backspace")
        self.lines[1][-1]=self.lines[1][-1][:-1]
        self.right("right-restored",FIRST,"Ready")
        point("mouse",550,205,focus=1,order=(1,2,0))
        button(g,True)
        button(g,False)
        point("focused",100,100)

    def right(self,tag,text,notice=DIRTY):
        self.frame(tag,text,notice,focus=1,order=(1,2,0),dirty=notice==DIRTY)

    def peer(self,index):
        g=self.g
        right=self.lines[1]
        draft=COPY+" a"
        baseline=self.sample("unsaved")
        [editor]=baseline["private"]
        assert baseline["tasks"][editor][0]=="window"
        g.key("ctrl","bracket_right")
        self.right("worker-terminal",draft)
        def command(tag,cmd,*output,blocked=False):
            g.type(cmd+"\n")
            right[-1]+=cmd
            right.extend([*output,"" if blocked else PROMPT])
            assert len(right)<=8
            self.right(tag,draft)
        def clear(tag):
            # Keep the complete command history on a single visible page.
            g.type("clear\n")
            right[:]=[PROMPT]
            self.right(tag,draft)
        command("execute-right","","right")
        clear("ready-for-worker")
        command("blocked","lineidx hole",MIDDLE,blocked=True)
        live=self.sample("stalled")
        [worker]=set(live["private"])-{editor}
        assert live["tasks"][worker][:2]==("lineidx",7)
        assert live["private"][editor]==baseline["private"][editor]
        launch_cost=22+sum((n+4095)//4096 for _,_,n in segments(index))
        assert launch_cost<=30
        [payer]=[key for key,entry in live["reserves"].items() if entry[0]==worker]
        assert baseline["reserves"][payer][2]-live["reserves"][payer][2]==launch_cost
        assert baseline["available"]-live["available"]==664
        assert sum(live["private"][worker][1:])==664
        replace_at_pressure(g,self.folder,self.kernel)
        self.right("coordinator-returned",draft)
        self.returned("still-blocked",live)
        select_app(g,"notepad",step="while-blocked")
        self.frame("back-in-note",draft,DIRTY,dirty=True)
        g.type("gain")
        draft=COPY+" again"
        self.frame("live-edit",draft,DIRTY,dirty=True)
        assert self.sample("concurrent")["tasks"][worker][:2]==("lineidx",7)
        g.key("ctrl","bracket_right")
        self.right("stop-owner",draft)
        g.key("ctrl","c")
        right[-1:]=[STOPPED,PROMPT]
        self.right("worker-stopped",draft)
        command("collected","ps","No running commands.")
        self.returned("post-stop",baseline)
        clear("ready-for-fault")
        command("crash","lineidx crash",MIDDLE,FAULT)
        command("gone","ps","No running commands.")
        self.returned("fault-collected",baseline)
        clear("ready-again")
        command("usable","echo ok","ok")
        command("echo-collected","ps","No running commands.")
        select_app(g,"notepad",step="after-fault")
        self.frame("survived",draft,DIRTY,dirty=True)

    def exercise(self,index):
        g=self.g
        self.run("launch")
        g.key("ctrl","n")
        self.frame("blank","",NEW,untitled=True)
        g.type(FIRST)
        self.frame("multiline",FIRST,DIRTY,dirty=True)
        g.key("ctrl","s")
        destination(g,"first","note.txt")
        self.frame("created",FIRST,"Copy saved")
        assert writes(g)==23
        self.close("first-close")
        self.run("relaunch")
        target(g,"original","note.txt")
        self.frame("reopened",FIRST,"Ready")
        self.arrange()
        g.type(" east")
        self.frame("only-editor",ORIGINAL,DIRTY,dirty=True)
        g.key("ctrl","s")
        self.frame("in-place",ORIGINAL,"Saved")
        g.type(" west")
        self.frame("second-edit",COPY,DIRTY,dirty=True)
        g.key("ctrl","k")
        destination(g,"as","copy.txt")
        self.frame("copied",COPY,"Copy saved")
        assert writes(g)==69
        g.type(" a")
        draft=COPY+" a"
        self.frame("later",draft,DIRTY,dirty=True)
        g.key("ctrl","w")
        self.frame("review",draft,CLOSE,dirty=True,closing=True)
        g.key("esc")
        self.frame("stay",draft,DIRTY,dirty=True)
        target(g,"invalid","binary")
        question=dict(review=("copy.txt","binary"),dirty=True)
        self.frame("question",draft,QUESTION,**question)
        g.key("tab")
        self.frame("conditional",draft,QUESTION,control="discard",**question)
        g.key("ret")
        self.frame("kept",draft,"Needs plain ASCII text",dirty=True)
        g.key("ctrl","z")
        self.frame("undo",COPY+" ",DIRTY,dirty=True)
        g.key("ctrl","y")
        self.frame("redo",draft,DIRTY,dirty=True)
        self.peer(index)
        assert writes(g)==69
        g.key("shift","1")
        self.frame("continued",FINAL,DIRTY,dirty=True)
        g.key("ctrl","s")
        self.frame("final",FINAL,"Saved")
        assert writes(g)==92
        self.close("final-close")
        finish(g,self.lines,ran_right=True,cursor=self.tip)

    def cold(self):
        self.run("offline")
        # No pointer input on this boot. Retrieve the minimized editor and
        # inspect both documents in the installed application itself.
        g=self.g
        for tag,name,text in (("original","note.txt",ORIGINAL),("copy","copy.txt",FINAL)):
            target(g,tag,name)
            self.frame(tag+"-exact",text,"Ready")
            if tag=="original":
                g.key("ctrl","spc")
                g.key("n")
                self.frame("parked",text,"Ready",focus=1,parked=(2,))
                g.key("alt","tab")
                self.frame("keyboard-return",text,"Ready")
        self.close("offline-close")
        finish(g,self.lines)
        assert writes(g)==0


def journey():
    pkg=(BUILD/"notepad.pkg").read_bytes()
    index=(BUILD/"neighbor.pkg").read_bytes()
    with workspace({"one":pkg,"index":index}) as folder:
        append(Volume(folder/"volume-0.img"),"projects/binary",BAD)
        with visit(folder,"install-editor") as g:
            register(g,pkg)
            g.submit("worker","install index",CHECKING,INSTALLED)
        rec=registration(folder,pkg,command=b"notepad")
        with observed(folder,"editor-release",pkg) as (g,plan):
            Desktop(g,folder,plan).exercise(index)
        for boot in ("before","after"):
            assert registration(folder,pkg,command=b"notepad")==rec
            disk=Volume(folder/"volume-0.img")
            disk.verify()
            for name,data in (("note.txt",ORIGINAL.encode()),("copy.txt",FINAL.encode()),
                              ("binary",BAD),("other",b"Keep me"),("tide",b"Low tide")):
                assert disk.read("projects/"+name)==data
                print(boot,"cold restart",name,data,flush=True)
            if boot=="before":
                with observed(folder,"editor-offline",pkg) as (g,plan):
                    Desktop(g,folder,plan).cold()
    print("PASS installed editor, two terminals, worker and coordinator recovery, cold original and copy")


def survivor():
    # Exercise the opposite direction. Pause the actual installed editor
    # with an unsaved draft in a different client, then lose the editor.
    pkg=(BUILD/"notepad.pkg").read_bytes()
    with workspace({"one":pkg}) as folder:
        with visit(folder,"install-survivor") as g:
            register(g,pkg)
        rec=registration(folder,pkg,command=b"notepad")
        with observed(folder,"survivor",pkg) as (g,plan):
            lines=terminal_drafts(g,True)
            left,right=lines
            def sample(tag):
                return owners(g,folder,plan.images["kernel"],tag,ready=settled)
            before=sample("editor-in-terminal")
            launch(g,"notepad")
            show(g,lines,"app","",START,focus=None,writable=False,order=(2,0,1))
            select_app(g,"notepad")
            show(g,lines,"focused","",START,writable=False,order=(2,0,1))
            target(g,"tide","tide")
            show(g,lines,"read","Low tide","Ready",order=(2,0,1))
            g.key("a")
            show(g,lines,"dirty","Low tidea",DIRTY,dirty=True,order=(2,0,1))
            start=writes(g)
            # The delayed frame is still private. Check both the trusted
            # focus and the previous client pixels while the writer sleeps.
            plan.stop("window","$rdi == 0x425506")
            plan.delay(7)
            with trace_plan(folder,plan,"editor-stalled") as (trace,done):
                g.key("b")
                wait(trace/"delayed")
                done()
            slept(sample("asleep"))
            g.key("ctrl","bracket_right")
            def front(tag):
                show(g,lines,tag,"Low tidea",DIRTY,dirty=True,focus=0,order=(0,2,1),body_active=True)
            front("terminal")
            g.type("more ")
            left[-6:]=editor_rows("left more base",column=10)
            front("progress")
            slept(sample("typed-while-asleep"))
            # Existing disposable fault fixture. Restrict the event to the
            # installed window when it resumes the same submission.
            fault=Schedule(plan.images)
            fault.stop("window","$rdi == 0x425506")
            fault.commands.append("set $pc = 0")
            with trace_plan(folder,fault,"editor-fault") as (_,done):
                done()
            g.verify_pair("survivors",0,left,right)
            after=sample("collected")
            assert stable(after)==stable(before) and handles(after)==handles(before)
            assert after["private"]==before["private"] and after["held"]==before["held"]
            assert writes(g)==start
            g.key("ctrl","s")
            left[-6:]=editor_rows("left more base",column=10,status="Saved r2 durable.")
            g.verify_pair("durable",0,left,right)
            g.key("ctrl","q")
            left[-6:]=[SAVED,PROMPT]
            g.verify_pair("saved",0,left,right)
            g.key("ctrl","bracket_right")
            g.verify_pair("second-terminal",1,left,right)
            g.key("ret")
            right.extend(["right",PROMPT])
            g.verify_pair("ran",1,left,right)
        assert registration(folder,pkg,command=b"notepad")==rec
        disk=Volume(folder/"volume-0.img")
        disk.verify()
        with visit(folder,"survivor-cold") as g:
            for name,text in ((SOURCE,"left more base"),("projects/tide","Low tide"),("projects/other","Keep me")):
                assert disk.read(name)==text.encode()
                g.submit(name.split("/")[-1],"read @"+name,text)
    print("PASS editor stall and fault, terminal progress, exact collection and cold files")


if __name__=="__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    select_profile(FUNCTIONAL)
    for case in sys.argv[1:] or ["journey","survivor"]:
        {"journey":journey,"survivor":survivor}[case]()
