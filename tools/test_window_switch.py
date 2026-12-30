"""A held switch, a named close and a dirty independent owner on a real installation."""
import struct

from bundle import BUILD
from test_window_correction import SUBMIT, SWITCH, observe
from test_window_recovery import images, Schedule, trace_plan
from test_selection import wait
from desktop_pixels import title_point
from mvp_vm import FUNCTIONAL, select_profile
from test_hardware_move import A, profile
from test_offline import machine
from test_registration_versions import visit
from test_system import button
from test_tasks import LEFT, RIGHT, scene, move_pointer
from test_window_app import register, registration, workspace
from test_window_document import choose
from test_window_scene import drafts, launch, select_app
from volume import Volume
from window_pixels import expect, INITIAL


def press_during_highlight(g,folder,img,attempt,pos):
    # Keep the prior display authoritative while the renderer is holding
    # the switch overlay. Require both the delivered press and its actual
    # response before that job's presentation.
    plan=Schedule(img)
    plan.stop("grid",SUBMIT,"scene")
    observe(plan,0x401fe010,104,"job")
    plan.stop("grid","$rdi == 4","renderer")
    plan.delay(.6)
    plan.stop("grid","$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 144"
              " && *(long long*)0x401fe038 == 0x101100001","input")
    plan.commands.append("set $ticket = *(long long*)0x401fe020")
    observe(plan,0x401fe010,144,"question")
    plan.stop("grid","$rdi == 38 && *(long long*)0x401fe000 == 23 && *(long long*)0x401fe008 == 424"
              " && *(long long*)0x401fe018 == $ticket","scene")
    observe(plan,0x401fe010,424,"answer")
    plan.commands.append("dump binary value asleep (long long)*(long long*)($task+728)")
    plan.stop("grid",SWITCH,"scene")
    observe(plan,0x401fe010,32,"receipt")
    with trace_plan(folder,plan,attempt) as (trace,done):
        g.key("tab")
        wait(trace/"delayed")
        button(g,True)
        done()
    assert (trace/"asleep").read_bytes()==struct.pack("<Q",6),"INCONCLUSIVE frame already resumed"
    q=(trace/"question").read_bytes()
    a=(trace/"answer").read_bytes()
    assert struct.unpack_from("<4I",q)==(12,1,1,0)
    assert struct.unpack_from("<HHi",q,40)==(1,0x110,1)
    version,count,ticket=struct.unpack_from("<IIQ",a)
    assert (version,count)==(12,1) and ticket and a[8:16]==q[16:24]
    x,y,hit,_,_,frame,_,slot=struct.unpack_from("<IIQII?7xQI",a,88)
    assert (x,y)==pos and hit and hit==struct.unpack_from("<Q",a,80)[0] and slot==3 and frame
    job=(trace/"job").read_bytes()
    assert job[16:40]==(trace/"receipt").read_bytes()[8:32]
    print("Observed press during highlighted frame",attempt,ticket,hit,job[:32].hex(),flush=True)
    return hit


def exercise(g,folder,img):
    lines=drafts(g)
    launch(g)
    expect(g,"launch-complete",lines,None)
    choose(g,"tide",True,"grant")
    expect(g,"read",lines,2,content="Low tide",notice="Ctrl+S saves")
    g.type(" one")
    saved="Low tide one"
    expect(g,"dirty",lines,2,content=saved,notice="Modified")
    g.key("ctrl","s")
    expect(g,"saved",lines,2,content=saved,notice="Saved (durable)")
    g.type(" two")
    later=saved+" two"
    expect(g,"later",lines,2,content=later,notice="Modified")
    pos=title_point(INITIAL,2)
    move_pointer(g,*pos)
    for attempt in ("keep","discard"):
        def right(name,marked=None):
            expect(g,attempt+"-"+name,lines,1,order=(1,2,0),content=later,notice="Modified",tip=pos,highlight=marked)
        g.key("ctrl","bracket_right")
        right("middle")
        g.edge(True,"alt")
        if attempt=="keep":
            # First prove the actual highlight and transfer in this
            # history. Then interrupt another copy of that transition.
            g.key("tab")
            right("highlight",2)
            g.edge(False,"alt")
            expect(g,"marked-selected",lines,2,content=later,notice="Modified",tip=pos)
            g.key("ctrl","bracket_right")
            right("again")
            g.edge(True,"alt")
        hit=press_during_highlight(g,folder,img,attempt,pos)
        if attempt=="keep":
            old=hit
        else:
            assert hit==old
        expect(g,attempt+"-held",lines,1,order=(1,2,0),content=later,notice="Modified",
               tip=pos,highlight=2,pressed=2)
        button(g,False)
        expect(g,attempt+"-question",lines,2,content=later,closing=True,tip=pos)
        g.edge(False,"alt")
        expect(g,attempt+"-release",lines,2,content=later,closing=True,tip=pos)
        if attempt=="keep":
            g.key("esc")
            expect(g,"retained",lines,2,content=later,notice="Modified",tip=pos)
            g.key("x")
            later+="x"
            expect(g,"fresh-edit",lines,2,content=later,notice="Modified",tip=pos)
        else:
            # Keep a second press down across the owner's retirement.
            # Its eventual release must leave the replacement untouched.
            button(g,True)
            g.key("y")
    scene(g,"hole",lines,[LEFT,RIGHT],None,cursor=pos)
    launch(g,step="reuse")
    expect(g,"new",lines,None,tip=pos)
    select_app(g,step="select-new")
    expect(g,"new-active",lines,2,tip=pos)
    button(g,False)
    expect(g,"old-release",lines,2,tip=pos)
    choose(g,"tide",False,"read-again")
    expect(g,"saved-only",lines,2,content=saved,notice="Read only",tip=pos)
    g.key("ctrl","w")
    scene(g,"closed",lines,[LEFT,RIGHT],None,cursor=pos)
    for i,key in ((1,"x"),(0,"b")):
        g.key("ctrl","bracket_right")
        scene(g,"select-"+key,lines,[LEFT,RIGHT],i,cursor=pos)
        g.key(key)
        lines[i][-1]+=key
        scene(g,"edit-"+key,lines,[LEFT,RIGHT],i,cursor=pos)
        g.key("ret")
        lines[i].extend([("right" if i else "left")+key,"zosimos> "])
        scene(g,"own-"+key,lines,[LEFT,RIGHT],i,cursor=pos)


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-switch") as g:
            register(g,one)
        with machine(folder,"window-switch",profile(A),debug=True) as (g,vm):
            exercise(g,folder,images(folder,one))
            g.type("shutdown\n")
            assert vm.wait(timeout=15)==0
        registration(folder,one)
        disk=Volume(folder/"volume-0.img")
        assert disk.read("projects/tide")==b"Low tide one"
        with visit(folder,"switch-cold") as g:
            g.submit("saved","read @projects/tide","Low tide one")
            g.submit("other","read @projects/other","Keep me")
        print("PASS held switch, close refusal and acceptance, reused slot, both edits and cold bytes",flush=True)


if __name__=="__main__":
    main()
