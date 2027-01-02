"""Document replacement in installed Notepad on the ordinary paired OS."""
import struct
import sys
import time
from test_notepad import START, NEW, QUESTION, REVOKED, show, note
from test_picker import begin, check, target, review, new_target
from test_boot import symbols
from test_grid import move_pointer
from test_system import button
from test_selection import wait
from test_window_recovery import Schedule, stopped_counts
from test_window_continuity import (
    BUILD, FIRST, FUNCTIONAL, LEFT, RIGHT, PROMPT, Volume, drafts, finish,
    launch, observed, owners, progress, register, registration, scene, select_app,
    select_profile, settled, stable, throttle, trace_plan, visit, workspace, writes,
)
from volume import append, PAGE
from window_pixels import INITIAL, three

DIRTY = "Unsaved changes"
SAVING = "Saving..."
CLOSE = "Discard changes? Y discard / Esc stay"
WAIT = "Saving. Esc to stay"
UNKNOWN = "Save unconfirmed. Ctrl+K saves a copy"
UNSURE = "Save unconfirmed. Y discard / Esc stay"
FAILED = "Save failed. Y discard / Esc stay"
A = "Low tide"
B = "Keep me"


def dirty(g,lines):
    target(g,"writer","tide")
    show(g,lines,"reading",A,"Ready")
    g.key("a")
    show(g,lines,"edited",FIRST,DIRTY,dirty=True)


def destination(g,tag,name):
    check(g,tag+"-new","New @projects/")
    g.type(name+"\n")
    review(g,tag,"new",name)


def new(g,lines,snap):
    g.key("tab")
    show(g,lines,"file-focus","",START,control="file",empty=True,writable=False)
    g.key("ret")
    for i,item in enumerate(("item","copy","open","new")):
        if i:
            g.key("down")
        show(g,lines,"menu-"+item,"",START,control=item,empty=True,writable=False)
    g.key("ret")
    show(g,lines,"blank","",NEW,untitled=True)
    g.type("abcdef")
    show(g,lines,"typed","abcdef",DIRTY,dirty=True)
    target(g,"from-untitled","other")
    show(g,lines,"pending","abcdef",QUESTION,dirty=True,review=(None,"other"),copy_only=True)
    g.key("ctrl","s")
    check(g,"inner","New @projects/")
    g.key("esc")
    show(g,lines,"still-pending","abcdef",QUESTION,dirty=True,review=(None,"other"),copy_only=True)
    assert writes(g)==0
    g.key("ctrl","s")
    destination(g,"again","draft")
    show(g,lines,"next",B,"Ready")
    assert writes(g)==23
    g.key("x")
    show(g,lines,"other-dirty",B+"x",DIRTY,dirty=True)
    g.key("ctrl","n")
    show(g,lines,"new-question",B+"x",QUESTION,review=("other",None),dirty=True)
    g.key("ret")
    show(g,lines,"stay",B+"x",DIRTY,dirty=True)
    g.key("ctrl","n")
    show(g,lines,"new-again",B+"x",QUESTION,review=("other",None),dirty=True)
    g.key("tab")
    show(g,lines,"discard",B+"x",QUESTION,review=("other",None),dirty=True,control="discard")
    g.key("ret")
    show(g,lines,"empty-again","",NEW,untitled=True)
    g.key("ctrl","z")
    g.key("a")
    show(g,lines,"fresh-history","a",DIRTY,dirty=True)
    g.key("ctrl","w")
    show(g,lines,"close","a",CLOSE,closing=True,dirty=True,copy_only=True)
    g.key("ctrl","s")
    destination(g,"close-as","last")
    return {"draft":"abcdef","last":"a"},46


def replace(g,lines,snap):
    dirty(g,lines)
    g.key("x")
    g.key("shift","left")
    text=FIRST+"x"
    selected=dict(anchor=len(text),caret=len(text)-1,dirty=True)
    def kept(step,notice=DIRTY,**kw):
        show(g,lines,step,text,notice,**selected,**kw)
    kept("selected")
    begin(g,"cancel")
    g.key("esc")
    kept("focus")
    begin(g,"read",False)
    g.type("tide\n")
    review(g,"same-read","read","tide")
    kept("read-only","Read only. Unsaved changes",writable=False)
    g.key("ctrl","z")
    kept("no-undo","Read only. File unchanged",writable=False)
    g.key("v")
    kept("no-edit","Read only. File unchanged",writable=False)
    target(g,"same-edit","tide")
    kept("writer-again")
    target(g,"alternative","other")
    kept("question",QUESTION,review=("tide","other"))
    g.key("esc")
    kept("cancelled")
    for i,(name,notice) in enumerate((("binary","Needs plain ASCII text"),("large","File exceeds 256 bytes"))):
        target(g,name,name)
        kept(name+"-question",QUESTION,review=("tide",name))
        g.key("tab")
        kept(name+"-conditional",QUESTION,review=("tide",name),control="discard")
        g.key("ret")
        kept(name+"-rejected",notice)
        assert writes(g)==0
    g.key("ctrl","z")
    show(g,lines,"history",FIRST,DIRTY,dirty=True)
    g.key("ctrl","y")
    show(g,lines,"redo",text,DIRTY,dirty=True)
    g.key("ctrl","s")
    show(g,lines,"still-writer",text,"Saved")
    assert writes(g)==23
    g.key("p")
    show(g,lines,"later",text+"p",DIRTY,dirty=True)
    target(g,"usable","other")
    show(g,lines,"discard-prompt",text+"p",QUESTION,review=("tide","other"),dirty=True)
    g.edge(True,"y")
    try:
        show(g,lines,"chosen",B,"Ready")
        time.sleep(.9)
    finally:
        g.edge(False,"y")
    show(g,lines,"no-typing-from-discard",B,"Ready")
    g.key("y")
    show(g,lines,"fresh-y",B+"y",DIRTY,dirty=True)
    g.key("ctrl","z")
    g.key("ctrl","w")
    return {"tide":text},23


def fresh_press(g,lines,text,tip=None,switched=True):
    # Check that no undo or redo step survived from the previous draft
    # or was generated by a repeat during the switch.
    def intact(tag):
        show(g,lines,tag,text,"Ready",tip=tip)
    intact("intact")
    if switched:
        g.key("ctrl","z")
        intact("no-stale-undo")
        g.key("ctrl","y")
        intact("no-stale-redo")
    g.key("backspace")
    show(g,lines,"fresh-backspace",text[:-1],DIRTY,dirty=True,tip=tip)
    g.key("ctrl","z")
    intact("one-undo")
    # Holding a fresh editing key still repeats within the document.
    g.edge(True,"backspace")
    try:
        show(g,lines,"repeated","",DIRTY,dirty=True,tip=tip)
    finally:
        g.edge(False,"backspace")
    for _ in text:
        g.key("ctrl","z")
    intact("repeat-undone")
    g.key("ctrl","w")


def held_switch(g,lines,snap):
    dirty(g,lines)
    target(g,"pending","other")
    show(g,lines,"question",FIRST,QUESTION,review=("tide","other"),dirty=True)
    throttle(g,1)
    try:
        g.key("ctrl","s")
        show(g,lines,"pending",FIRST,SAVING,dirty=True,saving=True)
        assert 0<progress(g,0)<23
        g.key("home")
        show(g,lines,"home",FIRST,SAVING,dirty=True,saving=True,caret=0)
        g.edge(True,"backspace")
        time.sleep(.7)
        show(g,lines,"at-start",FIRST,SAVING,dirty=True,saving=True,caret=0)
        assert 0<writes(g)<23
    finally:
        throttle(g,0)
    try:
        show(g,lines,"switched",B,"Ready")
        time.sleep(.9)
    finally:
        g.edge(False,"backspace")
    fresh_press(g,lines,B)
    return {"tide":FIRST},23


def held_answer(g,lines,snap,stay=False,closing=False,menu=False):
    dirty(g,lines)
    if menu:
        g.key("tab")
        show(g,lines,"file",FIRST,DIRTY,dirty=True,control="file")
        g.key("ret")
    elif closing:
        g.key("ctrl","w")
    else:
        target(g,"pending","other")
    tip=(860,354) if menu else (600,294) if stay else (1288,294)
    move_pointer(g,*tip)
    def question(tag):
        if menu:
            return show(g,lines,tag,FIRST,DIRTY,dirty=True,control="item",tip=tip)
        show(g,lines,tag,FIRST,CLOSE if closing else QUESTION,dirty=True,closing=closing,
             review=None if closing else ("tide","other"),tip=tip)
    question("question")
    g.edge(True,"backspace")
    try:
        time.sleep(.2)
        question("held")
        button(g,True)
        button(g,False)
        time.sleep(1.3)
    finally:
        g.edge(False,"backspace")
    if stay:
        show(g,lines,"unchanged",FIRST,DIRTY,dirty=True,tip=tip)
        g.key("ctrl","z")
        fresh_press(g,lines,A,tip,switched=False)
    else:
        fresh_press(g,lines,B,tip)
    return {},0


BOUND="x"*255


def before_confirmation(g,lines,snap,text):
    # Commit has succeeded. Hold only the ordinary client's next submission.
    # A keystroke on the still-visible Saving view must count before Open.
    plan=snap.plan
    plan.images["filesystem"]=symbols(snap.folder,"filesystem")
    plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12","persistent")
    plan.stop("window","$rdi == 0x425506")
    plan.commands.append("dump binary memory submitted 0x401fe010 0x401fe056")
    plan.delay(3)
    plan.stop("grid","$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 497 && *(unsigned char*)0x401fe053 == 1","scene")
    plan.commands.append("dump binary memory typed 0x401fe010 0x401fe201")
    with trace_plan(snap.folder,plan,"until-presented") as (trace,done):
        throttle(g,0)
        wait(trace/"delayed")
        assert writes(g)==23
        show(g,lines,"still-saving",text,SAVING,dirty=True,saving=True)
        g.key("b")
        done()
        pkt=(trace/"typed").read_bytes()
        seq,=struct.unpack_from("<Q",(trace/"submitted").read_bytes(),18)
        sampled,=struct.unpack_from("<Q",pkt,145)
        print("Confirmation",seq,"input before it",sampled,pkt[70],flush=True)
        assert seq and sampled<seq and pkt[70]==ord("b") and pkt[153]==0


def at_limit(g,lines,snap,new=False,late=False):
    target(g,"writer","bound")
    show(g,lines,"reading",BOUND,"Ready")
    g.key("a")
    text=BOUND+"a"
    show(g,lines,"at-limit",text,DIRTY,dirty=True)
    if new:
        g.key("ctrl","n")
    else:
        target(g,"pending","other")
    show(g,lines,"question",text,QUESTION,dirty=True,review=("bound",None if new else "other"))
    throttle(g,1)
    try:
        g.key("ctrl","s")
        show(g,lines,"pending",text,SAVING,dirty=True,saving=True)
        assert 0<progress(g,0)<23
        if late:
            before_confirmation(g,lines,snap,text)
        else:
            g.key("b")
            show(g,lines,"refused",text,"Full at 256 bytes",dirty=True,saving=True)
            assert 0<writes(g)<23
        if new:
            plan=snap.plan
            plan.images["filesystem"]=symbols(snap.folder,"filesystem")
            plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12","persistent")
            plan.commands.append("set {long long}0x401fe008 = 0")
            plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 44","persistent")
            plan.delay(2)
            with trace_plan(snap.folder,plan,"limit-receipt") as (trace,done):
                throttle(g,0)
                wait(trace/"delayed")
                done()
            show(g,lines,"checking",text,"Checking save. Full at 256 bytes",dirty=True,saving=True)
    finally:
        throttle(g,0)
    show(g,lines,"same-file",text,"Full at 256 bytes" if late else "Saved earlier. Full at 256 bytes")
    assert writes(g)==23
    g.key("ctrl","z")
    show(g,lines,"undo",BOUND,DIRTY,dirty=True)
    g.key("b")
    show(g,lines,"retried",BOUND+"b",DIRTY,dirty=True)
    g.key("ctrl","s")
    show(g,lines,"later",BOUND+"b","Saved")
    g.key("ctrl","w")
    return {"bound":BOUND+"b"},46


def slow(g,lines,snap):
    dirty(g,lines)
    target(g,"choose-b","other")
    show(g,lines,"prompt",FIRST,QUESTION,review=("tide","other"),dirty=True)
    throttle(g,1)
    try:
        g.key("ctrl","s")
        show(g,lines,"pending",FIRST,SAVING,dirty=True,saving=True)
        assert 0 < progress(g,0) < 23
        g.key("b")
        show(g,lines,"extra",FIRST+"b",SAVING,dirty=True,saving=True)
        g.key("ctrl","z")
        show(g,lines,"undo",FIRST,SAVING,dirty=True,saving=True)
        assert writes(g)<23
    finally:
        throttle(g,0)
    show(g,lines,"same-bytes",FIRST,"Saved")
    assert writes(g)==23
    g.key("x")
    show(g,lines,"further",FIRST+"x",DIRTY,dirty=True)
    target(g,"reselect","other")
    show(g,lines,"save-prompt",FIRST+"x",QUESTION,review=("tide","other"),dirty=True)
    g.key("tab")
    show(g,lines,"pass-discard",FIRST+"x",QUESTION,review=("tide","other"),dirty=True,control="discard")
    g.key("tab")
    show(g,lines,"save-focused",FIRST+"x",QUESTION,review=("tide","other"),dirty=True,control="answer")
    g.key("ret")
    show(g,lines,"switched",B,"Ready")
    g.key("ctrl","w")
    return {"tide":FIRST+"x"},46


def nested_change(g, lines, snap):
    target(g, "writer", "tide")
    show(g,lines,"writer-ready","Low tide","Ready")
    g.key("x")
    draft="Low tidex"
    show(g,lines,"edited",draft,"Unsaved changes",dirty=True)
    g.key("ctrl","bracket_right")
    show(g,lines,"peer",draft,"Unsaved changes",focus=1,order=(1,2,0),dirty=True)
    plan=snap.plan
    plan.images["files"]=symbols(snap.folder,"files")
    plan.stop("files","$rdi == 2 && $rdx == 1 && *(char*)0x401fe011 == 28","files")
    plan.delay(10)
    with trace_plan(snap.folder,plan,"during-copy") as (path,done):
        g.type("move other ebb\n")
        wait(path/"delayed")
        done()
    select_app(g,"notepad",step="resume")
    def editor_only(step,notice):
        frame=three(lines,2,client=note,content=draft,notice=notice,dirty=True,
                    review=("tide","other") if notice==QUESTION else None)
        x,y,w,h=INITIAL
        g.verify_pixels(step,[(i,frame[i:i+3*w]) for i in
            ((1920*j+x)*3 for j in range(y,y+h))])
        print("Editor",step,draft,notice,flush=True)
    editor_only("refocused","Unsaved changes")
    target(g,"pending","other")
    editor_only("awaiting",QUESTION)
    g.key("ctrl","k")
    check(g,"destination","New @projects/")
    g.type("backup\n")
    check(g,"prepared","Enter new @projects/backup")
    assert writes(g)==0
    snap("nested")
    start=time.monotonic()
    while writes(g)==0:
        assert time.monotonic()-start<14, "missing sibling move"
        time.sleep(.05)
    lines[1][-1]+="move other ebb"
    lines[1].append(PROMPT)
    check(g,"after-move","Enter new @projects/backup")
    time.sleep(.3)
    before=writes(g)
    print("Sibling changed, writes",before,flush=True)
    g.key("ret")
    show(g,lines,"stale-proposal",draft,"File changed. Choose again")
    assert writes(g)==before+23
    snap("copy-grant")
    g.key("z")
    show(g,lines,"editing-backup",draft+"z","Unsaved changes",dirty=True)
    g.key("ctrl","s")
    show(g,lines,"saved",draft+"z","Saved")
    assert writes(g)==before+46
    print("Writes post-copy and save",writes(g),flush=True)
    g.key("ctrl","w")
    return {"backup":draft+"z"},before+46


def withdraw(g,lines,snap):
    target(g,'current','tide')
    show(g,lines,'file','Low tide','Ready')
    g.type('ok')
    text='Low tideok'
    show(g,lines,'dirty',text,'Unsaved changes',dirty=True)
    snap('original')
    target(g,'second','other')
    show(g,lines,'waiting',text,QUESTION,review=("tide","other"),dirty=True)
    new_target(g,'inner')
    g.type('unapproved\n')
    check(g,'proposal','Enter new @projects/unapproved')
    s=snap('three-live')
    assert len([t for t in s['tasks'].values() if t[0]=='picker'])==1 and writes(g)==0
    g.key('f3')
    check(g,'withdraw','File access revoked. Esc back.')
    g.key('esc')
    select_app(g,'notepad',step='resume')
    show(g,lines,'revoked',text,REVOKED,dirty=True,writable=False)
    assert writes(g)==0
    s=snap('revoked')
    assert not any(t[0]=='picker' for t in s['tasks'].values())
    new_target(g,'new')
    g.type('.\n')
    check(g,'invalid','Invalid name. Fix: ')
    assert writes(g)==0
    g.key('backspace')
    g.type('rescued\n')
    review(g,'corrected','new','rescued')
    show(g,lines,'adopted',text,'Copy saved')
    assert writes(g)==23
    snap('after-copy')
    g.key('z')
    show(g,lines,'after-edit',text+'z','Unsaved changes',dirty=True)
    g.key('ctrl','s')
    show(g,lines,'saved',text+'z','Saved')
    assert writes(g)==46
    g.key('ctrl','w')
    return {'rescued':text+'z'},46


def full(g,lines,snap):
    dirty(g,lines)
    g.key("ctrl","s")
    show(g,lines,"full",FIRST,"Storage full. Draft kept",dirty=True)
    assert writes(g)==0
    g.key("ctrl","w")
    show(g,lines,"failed-close",FIRST,FAILED,closing=True,dirty=True)
    g.key("esc")
    show(g,lines,"after-cancel",FIRST,"Storage full. Draft kept",dirty=True)
    new_target(g,"again")
    g.type("unapproved\n")
    review(g,"approve","new","unapproved")
    show(g,lines,"full-copy",FIRST,"Storage full. Draft kept",dirty=True)
    g.key("ctrl","z")
    show(g,lines,"undo-full",A,"Ready")
    g.key("ctrl","w")
    return {},0


def conflict(g,lines,snap,denied=False):
    dirty(g,lines)
    g.key("ctrl","bracket_right")
    show(g,lines,"right",FIRST,DIRTY,dirty=True,focus=1,order=(1,2,0))
    g.type("move tide changed\n")
    lines[1][-1]+="move tide changed"
    lines[1].append(PROMPT)
    show(g,lines,"moved",FIRST,DIRTY,dirty=True,focus=1,order=(1,2,0))
    select_app(g,"notepad",step="back")
    show(g,lines,"stale",FIRST,DIRTY,dirty=True)
    prior=writes(g)
    plan=snap.plan
    plan.images["filesystem"]=symbols(snap.folder,"filesystem")
    plan.stop("filesystem","$rdi == 4 && (long long)$rsi == -20","persistent")
    if denied:
        # Exercise denial at the existing, write-free refusal boundary.
        plan.commands.append("set $rsi = -2")
    plan.delay(4)
    with trace_plan(snap.folder,plan,"conflict") as (path,done):
        g.key("ctrl","s")
        wait(path/"delayed")
        done()
    g.key("ctrl","w")
    show(g,lines,"waiting",FIRST,WAIT,closing=True,saving=True,dirty=True)
    show(g,lines,"failed",FIRST,FAILED,closing=True,dirty=True,copy_only=True,writable=False)
    g.key("esc")
    show(g,lines,"reason",FIRST,"Write denied. Ctrl+K saves a copy" if denied else "File changed. Draft kept",dirty=True,writable=False,ended=True)
    assert writes(g)==prior
    g.key("ctrl","k")
    destination(g,"safe","backup")
    show(g,lines,"adopted",FIRST,"Copy saved")
    g.key("ctrl","w")
    return {"backup":FIRST},prior+23


def closing(g,lines,snap,case):
    dirty(g,lines)
    timeout=case in ("timeout","recover")
    if timeout:
        plan=snap.plan
        plan.images["filesystem"]=symbols(snap.folder,"filesystem")
        plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12","persistent")
        plan.commands.append("set {long long}0x401fe008 = 0")
        plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 44","persistent")
        plan.delay(5)
        with trace_plan(snap.folder,plan,"timeout-answer") as (trace,done):
            g.key("ctrl","s")
            wait(trace/"delayed")
            done()
        assert writes(g)==23
    else:
        throttle(g,1)
        g.key("ctrl","s")
        progress(g,0)
    later=case!="clean"
    if later:
        g.key("b")
    body=FIRST+("b" if later else "")
    show(g,lines,"busy",body,"Checking save..." if timeout else SAVING,dirty=True,saving=True)
    g.key("ctrl","w")
    show(g,lines,"question",body,WAIT,dirty=True,saving=True,closing=True)
    g.edge(True,"y")
    try:
        if not timeout:
            assert 0<writes(g)<23
            throttle(g,0)
        label=UNSURE if timeout else CLOSE if later else "Saved. Y close / Esc stay"
        show(g,lines,"answered",body,label,dirty=later,closing=True,copy_only=timeout)
    finally:
        g.edge(False,"y")
    g.key("ctrl","y")
    show(g,lines,"still-open",body,label,dirty=later,closing=True,copy_only=timeout)
    g.key("esc")
    expected=UNKNOWN if timeout else "Saved. Later edits unsaved" if later else "Saved"
    show(g,lines,"retained",body,expected,dirty=later,ended=timeout,writable=not timeout)
    if timeout:
        g.key("c")
        body+="c"
        show(g,lines,"typed",body,UNKNOWN,dirty=True,ended=True,writable=False)
        g.key("ctrl","s")
        show(g,lines,"no-replay",body,UNKNOWN,dirty=True,ended=True,writable=False)
        if case=="recover":
            # The old receipt can arrive after the check has timed out.
            time.sleep(2.5)
            show(g,lines,"late",body,UNKNOWN,dirty=True,ended=True,writable=False)
            assert writes(g)==23
            new_target(g,"safe")
            throttle(g,1)
            try:
                g.type("backup\n")
                review(g,"safe","new","backup")
                show(g,lines,"separate",body,"Prior save unconfirmed. Saving copy",dirty=True,
                     saving=True,ended=True,writable=False)
                assert progress(g,23)<46
            finally:
                throttle(g,0)
            show(g,lines,"rescued",body,"Copy saved")
            g.key("ctrl","w")
            return {"tide":FIRST,"backup":body},46
    g.key("ctrl","w")
    if later:
        show(g,lines,"fresh",body,label,dirty=True,closing=True,copy_only=timeout)
        g.key("y")
    return {"tide":FIRST},23


def interrupt(g,lines,snap):
    dirty(g,lines)
    target(g,"different","other")
    show(g,lines,"switch",FIRST,QUESTION,review=("tide","other"),dirty=True)
    throttle(g,1)
    try:
        g.key("ctrl","s")
        show(g,lines,"pending",FIRST,SAVING,dirty=True,saving=True)
        progress(g,0)
        g.key("esc")
        show(g,lines,"cancel-switch",FIRST,SAVING,dirty=True,saving=True)
        assert progress(g,writes(g))<23
    finally:
        throttle(g,0)
    show(g,lines,"still-here",FIRST,"Saved")
    g.key("z")
    show(g,lines,"own-draft",FIRST+"z",DIRTY,dirty=True)
    g.key("ctrl","w")
    show(g,lines,"confirm-close",FIRST+"z",CLOSE,closing=True,dirty=True)
    g.key("ctrl","s")
    return {"tide":FIRST+"z"},46


def uncertain_copy(g,lines,snap):
    dirty(g,lines)
    target(g,"different","other")
    show(g,lines,"switch",FIRST,QUESTION,review=("tide","other"),dirty=True)
    new_target(g,"nested-copy")
    g.type("backup\n")
    check(g,"copy-approved","Enter new @projects/backup")
    plan=snap.plan
    plan.images["filesystem"]=symbols(snap.folder,"filesystem")
    plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12","persistent")
    plan.commands.append("set {long long}0x401fe008 = 0")
    plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 44","persistent")
    plan.delay(2)
    with trace_plan(snap.folder,plan,"copy-receipt") as (trace,done):
        g.key("ret")
        wait(trace/"delayed")
        done()
    assert writes(g)==23
    g.key("b")
    show(g,lines,"pending-copy",FIRST+"b","Checking save...",dirty=True,saving=True)
    show(g,lines,"kept",FIRST+"b","Saved. Later edits unsaved",dirty=True)
    assert writes(g)==23
    g.key("ctrl","s")
    show(g,lines,"saved-again",FIRST+"b","Saved")
    assert writes(g)==46
    g.key("ctrl","w")
    return {"backup":FIRST+"b"},46


LONG="a"*251+".txt"


def pages(g,lines,snap):
    dirty(g,lines)
    target(g,"long",LONG)
    for page in range(8):
        if page:
            g.key("right")
        show(g,lines,"review-"+str(page),FIRST,QUESTION,review=("tide",LONG),page=page,dirty=True)
    tip=(600,294)
    move_pointer(g,*tip)
    show(g,lines,"point-cancel",FIRST,QUESTION,review=("tide",LONG),page=7,dirty=True,tip=tip)
    button(g,True)
    button(g,False)
    show(g,lines,"cancelled",FIRST,DIRTY,dirty=True,tip=tip)
    g.key("ctrl","n")
    tip=(1288,294)
    move_pointer(g,*tip)
    show(g,lines,"point-discard",FIRST,QUESTION,review=("tide",None),dirty=True,tip=tip)
    button(g,True)
    button(g,False)
    show(g,lines,"blank","",NEW,untitled=True,tip=tip)
    g.key("ctrl","w")
    return {LONG:"Last page"},0


def lost_scene(g,lines,snap):
    dirty(g,lines)
    live=snap("live")
    plan,folder=snap.plan,snap.folder
    k=plan.images["kernel"]
    [body]=[o for o in live['objects'].values() if o['owner']=='window']
    [slot]=[i for i,t in live['tasks'].items() if t[0]=='scene']
    reader=k['kernel::loans']+96*body['slot']+32
    scene_task=k['kernel::tasks']+3424*slot
    plan.images['filesystem']=symbols(folder,'filesystem')
    plan.stop('filesystem', '$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12', 'persistent')
    plan.delay(6)
    with trace_plan(folder,plan,'hold-commit') as (trace,done):
        g.key('ctrl','s')
        wait(trace/'delayed')
        done()
    assert writes(g)==23
    show(g,lines,'saving',FIRST,'Saving...',dirty=True,saving=True)
    scene_end=Schedule(plan.images)
    scene_end.stop('grid',f'$rdi == 4 && *(long long*){reader} == {scene_task}', 'scene')
    count=stopped_counts(scene_end,"two-operations",private=live["private"])
    scene_end.commands.extend(['set $rdi = 1','set $rsi = 77'])
    with trace_plan(folder,scene_end,'end-scene') as (trace,done):
        g.key('b')
        done()
    snapshot=count(trace)
    [handles]=[t[2] for t in snapshot['tasks'].values() if t[0]=='window']
    assert sum(h[0]==8 for h in handles.values())==2
    assert any(o['owner']=='window' and o['reading'] for o in snapshot['objects'].values())
    warning=UNKNOWN
    def ended_view(*args,**kw):
        show(*args,ended=True,writable=False,**kw)
    ended_view(g,lines,"recovered",FIRST+"b",warning,dirty=True,focus=None)
    select_app(g,"notepad")
    ended_view(g,lines,"focus",FIRST+"b",warning,dirty=True)
    g.key("c")
    ended_view(g,lines,"typed",FIRST+"bc",warning,dirty=True)
    g.key("ctrl","s")
    ended_view(g,lines,"refused",FIRST+"bc",warning,dirty=True)
    g.key("ctrl","w")
    ended_view(g,lines,"review",FIRST+"bc","Save unconfirmed. Y discard / Esc stay",dirty=True,closing=True,copy_only=True)
    g.key('y')
    return {"tide":FIRST},23


CASES={"held":held_switch,"mixed":held_answer,"stay":lambda *args: held_answer(*args,stay=True),
       "menu":lambda *args: held_answer(*args,stay=True,menu=True),
       "close-stay":lambda *args: held_answer(*args,stay=True,closing=True),
       "bound-late":lambda *args: at_limit(*args,late=True),
       "bound":at_limit,"bound-new":lambda *args: at_limit(*args,new=True),
       "denied":lambda *args: conflict(*args,denied=True),"interrupt":interrupt,"copy":uncertain_copy,"pages":pages,"scene":lost_scene,"new":new,"replace":replace,"slow":slow,"move":nested_change,"withdraw":withdraw,
       "conflict":conflict,"full":full,**{name: (lambda *a,n=name: closing(*a,n)) for name in ("clean","later","timeout","recover")}}


def exercise(case):
    pkg=(BUILD/"notepad.pkg").read_bytes()
    peer=case in ("move","conflict","denied")
    with workspace({"one":pkg},other_moved=case=="move") as folder:
        if case in ("bound","bound-new","bound-late"):
            append(Volume(folder/"volume-0.img"),"projects/bound",BOUND.encode())
        if case=="pages":
            append(Volume(folder/"volume-0.img"),"projects/"+LONG,b"Last page")
        if case=="replace":
            v=append(Volume(folder/"volume-0.img"),"projects/binary",b"a\x00b")
            append(v,"projects/large",b"q"*257)
        with visit(folder,"install-lifecycle-"+case) as g:
            register(g,pkg)
        if case=="full":
            v=Volume(folder/"volume-0.img")
            while len(v.used)<v.blocks:
                first=min(set(range(v.blocks))-v.used)
                count=min([x for x in v.used if x>first]+[v.blocks])-first
                v=append(v,"home/fill"+str(first),bytes(count*PAGE))
            assert len(v.used)==v.blocks
        rec=registration(folder,pkg,command=b"notepad")
        with observed(folder,"lifecycle-"+case,pkg) as (g,plan):
            lines=drafts(g)
            def snap(tag):
                return owners(g,folder,plan.images["kernel"],tag,ready=settled)
            snap.plan,snap.folder=plan,folder
            if peer:
                g.key("ret")
                lines[1].extend(["right",PROMPT])
                scene(g,"right-executed",lines,[LEFT,RIGHT],1)
                g.type("cd @projects\n")
                lines[1][-1]+="cd @projects"
                lines[1].append(PROMPT)
                scene(g,"projects",lines,[LEFT,RIGHT],1)
            before=snap("before")
            launch(g,"notepad")
            show(g,lines,"loaded","",START,focus=None,writable=False)
            select_app(g,"notepad")
            show(g,lines,"active","",START,writable=False)
            changes,total=CASES[case](g,lines,snap)
            tip=(860,354) if case=="menu" else (1288,294) if case in ("pages","mixed") else (600,294) if case in ("stay","close-stay") else None
            scene(g,"closed",lines,[LEFT,RIGHT],None,cursor=tip)
            def retired(s):
                if not settled(s) or s["private"]!=before["private"] or s["standby"]!=before["standby"]:
                    return False
                if case!="scene":
                    return stable(s)==stable(before)
                # Both display owners republish. Require new object numbers for
                # those objects only, with the same sizes, owners and credit.
                old,now=stable(before),stable(s)
                def surfaces(data):
                    return {who:(n,pages) for n,who,pages in data[-1]}
                a,b=surfaces(old),surfaces(now)
                return (old[:-1]==now[:-1] and len(a)==len(b)==len(now[-1])==len(old[-1]) and a.keys()==b.keys()
                        and all(b[k][1]==a[k][1] and (b[k][0]!=a[k][0])==(k in ("scene","renderer")) for k in a))
            owners(g,folder,plan.images["kernel"],"retired",ready=retired)
            finish(g,lines,ran_right=peer,cursor=tip)
            assert writes(g)==total,(writes(g),total)
        assert registration(folder,pkg,command=b"notepad")==rec
        disk=Volume(folder/"volume-0.img")
        disk.verify()
        if case=="replace":
            assert disk.read("projects/binary")==b"a\x00b" and disk.read("projects/large")==b"q"*257
        contents={("changed" if case in ("conflict","denied") else "tide"):A,("ebb" if case=="move" else "other"):B,**changes}
        assert "projects/unapproved" not in disk.paths
        with visit(folder,"cold-lifecycle-"+case) as g:
            for filename,expected in contents.items():
                assert disk.read("projects/"+filename)==expected.encode()
                if filename==LONG: # Longer than the shell command buffer.
                    continue
                rows=[line[i:i+44] for line in expected.split("\n") for i in range(0,max(len(line),1),44)]
                g.submit("cold-"+filename,"read @projects/"+filename,*rows)
        print("PASS lifecycle",case,"exact cold files and both shells",flush=True)


if __name__=="__main__":
    if not __debug__:
        raise SystemExit("Assertions required")
    select_profile(FUNCTIONAL)
    for case in sys.argv[1:] or CASES:
        exercise(case)
