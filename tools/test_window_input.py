"""Keep the third installed owner live through reader replacement and refusal."""
import argparse
import struct
import tempfile
from pathlib import Path

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_hardware_move import A, profile
from test_offline import machine
from test_registration_versions import visit
from test_selection import media, schedule, wait
from test_system import button, point_at
from test_input_selection import scheduled_enter
from test_window_recovery import Schedule, images, trace_plan
from test_tasks import move_pointer
from test_window_app import register, registration, workspace
from test_window_scene import drafts, launch, select_app
from window_pixels import START, expect


def tap(g):
    button(g,True)
    button(g,False)


def edit_during_replacement(g,folder,modifier):
    lines=drafts(g)
    launch(g)
    expect(g,"installed",lines,None)
    select_app(g)
    expect(g,"selected",lines,2)
    g.type("live")
    app=START+"live"

    def show(name,who,order,tip=None):
        return expect(g,name,lines,who,order=order,content=app,notice="Modified",tip=tip)

    show("third-draft",2,(2,1,0))
    for step,(focus,order) in enumerate([(1,(1,2,0)),(0,(0,1,2)),(1,(1,0,2))]):
        g.key("ctrl","bracket_right")
        show("uncover-"+str(step),focus,order)
    # Keep the app behind the two terminal bodies. Replacement must
    # collect both taps while the exiting right reader is actually asleep.
    plan=schedule(folder,"control-repeat","cycle",False,False)
    trace=Path(tempfile.mkdtemp(prefix="app-"+modifier+"-",dir=BUILD))
    print("Replacement evidence",trace,flush=True)
    (trace/"debug").symlink_to(folder/"debug")
    try:
        with plan.run(trace):
            g.key("ctrl","t")
            wait(trace/"delayed")
            g.verify_pair("waiting",None,*lines,waiting=1)
            g.edge(True,modifier)
            g.key("bracket_right")
            left=g.verify_pair("transferred",0,*lines,waiting=1)
            for tag in ("choice","again"):
                g.key("bracket_right")
                marker=trace/(tag+".state")
                wait(marker)
                assert struct.unpack("<Q",marker.read_bytes())==(6,)
                assert g.verify_pair("refusal-"+tag,0,*lines,waiting=1)==left
                assert not (trace/"rebind").exists(), "INCONCLUSIVE late second refusal"
                print(modifier,tag,"collected against sleeping reader",flush=True)
            g.edge(False,modifier)
            # No successful selection, including a re-click, may rescue
            # the interval. Check each character before rebind as well.
            for c in "xb":
                g.key(c)
                lines[0][-1]+=c
                g.verify_pair("immediate-"+c,0,*lines,waiting=1)
                assert not (trace/"rebind").exists(), "INCONCLUSIVE late typing"
    finally:
        (trace/"debug").unlink()
    assert (trace/"rebind").is_file()
    show("resumed",0,(0,1,2))
    g.key("ctrl","bracket_right")
    show("new-switch",1,(1,0,2))
    g.key("r")
    lines[1][-1]+="r"
    show("right-edited",1,(1,0,2))
    # An inactive content click only selects. A fresh one can move the
    # application's caret. Both points stay uncovered above both terminals.
    pos=(606,304)
    move_pointer(g,*pos)
    show("aim",1,(1,0,2),pos)
    tap(g)
    show("focus-only",2,(2,1,0),pos)
    tap(g)
    expect(g,"clicked",lines,2,content=app,notice="Modified",caret=2,tip=pos)
    g.key("d")
    expect(g,"own-edit",lines,2,content=app[:2]+"d"+app[2:],notice="Modified",caret=3,tip=pos)
    g.key("ctrl","w")
    expect(g,"close",lines,2,content=app[:2]+"d"+app[2:],closing=True,caret=3,tip=pos)
    g.key("y")
    g.verify_pair("released",None,*lines)
    g.key("ctrl","bracket_right")
    g.verify_pair("right",1,*lines)
    g.key("ret")
    lines[1].extend(["rightr","zosimos> "])
    g.verify_pair("executed-right",1,*lines)
    g.key("ctrl","bracket_right")
    g.verify_pair("left",0,*lines)
    g.key("ret")
    lines[0].extend(["leftxb","zosimos> "])
    g.verify_pair("executed-left",0,*lines)


def uncertain(g,folder,img,case):
    # Same physical target positions, ticket checks and original expiry
    # as the shared baseline. Keep the third owner and its draft alive.
    lines=drafts(g)
    launch(g)
    expect(g,"installed",lines,None)
    select_app(g)
    expect(g,"active",lines,2)
    g.key("q")
    text=START+"q"
    def show(step,focus,order=(2,1,0),tip=None):
        expect(g,step,lines,focus,content=text,notice="Modified",order=order,tip=tip)
    show("third",2)
    for focus,order in ((1,(1,2,0)),(0,(0,1,2))):
        g.key("ctrl","bracket_right")
        show("front-"+str(focus),focus,order)
    pos=(300 if case=="same" else 1020,505)
    point_at(g,"aim",*pos)
    scheduled_enter(g,folder,img,case)
    if case=="same":
        lines[0].extend(["left","zosimos> "])
        g.verify_pair("same-once",0,*lines)
        g.key("ctrl","bracket_right")
    elif case=="expiry":
        g.verify_pair("warning",None,*lines,lost=0)
        g.type("bad\n")
        g.verify_pair("blocked",None,*lines,lost=0)
        g.key("ctrl","bracket_right")
        g.verify_pair("recover",0,*lines)
        g.key("ctrl","bracket_right")
    g.verify_pair("right-ready",1,*lines)
    g.key("z")
    lines[1][-1]+="z"
    g.verify_pair("no-replay",1,*lines)
    g.key("ret")
    lines[1].extend(["rightz","zosimos> "])
    g.verify_pair("only-once",1,*lines)
    select_app(g,step="return")
    if case=="expiry":
        pos=None  # An expired device report drops the old aim.
    show("third-preserved",2,tip=pos)
    g.key("ctrl","w")
    expect(g,"close",lines,2,content=text,closing=True,tip=pos)
    g.key("y")
    g.verify_pair("retired",None,*lines)
    for focus in (1,0):
        g.key("ctrl","bracket_right")
        g.verify_pair("back-"+str(focus),focus,*lines)
    if case!="same":
        g.key("ret")
        lines[0].extend(["left","zosimos> "])
        g.verify_pair("left-once",0,*lines)


def unread(g,folder,img):
    lines=drafts(g)
    launch(g)
    expect(g,"three",lines,None)
    select_app(g)
    expect(g,"fresh",lines,2)
    text=START+"drft"
    g.type("drft")
    def draft(step,position,tip=None):
        expect(g,step,lines,2,content=text,notice="Modified",caret=position,tip=tip)
    draft("typed",len(text))
    for n in (1,2):
        g.key("left")
        draft("confirmed-"+str(n),len(text)-n)
    position=len(text)-2
    # Deliver another Left and a confirmed pointer question to the scene.
    # Neither may change the draft while the client has not read the batch.
    pos=(606,304)
    move_pointer(g,*pos)
    draft("aim",position,pos)
    plan=Schedule(img)
    plan.stop("grid","$rdi == 4 && *(long long*)0x401fe008 == 81 && "
              "*(unsigned short*)0x401fe018 == 0x0201","input")
    plan.commands.append("dump binary memory arrow 0x401fe010 0x401fe061")
    plan.stop("window","$rdi == 2 && *(long long*)0x401fe000 == 0x57490002 && "
              "*(unsigned char*)0x401fe011 == 0")
    plan.delay(2)
    plan.stop("grid","$rdi == 38 && *(long long*)0x401fe000 == 23 && "
              "*(long long*)0x401fe008 == 424 && *(int*)0x401fe090 == 3","scene")
    plan.commands.extend(["dump binary memory click 0x401fe010 0x401fe1b8",
                          "dump binary value asleep (long long)*(long long*)($task+728)",
                          "shell touch picked"])
    plan.stop("grid","$rdi == 4 && *(long long*)0x401fe008 == 142","scene")
    plan.commands.append("dump binary memory interrupted 0x401fe010 0x401fe09e")
    with trace_plan(folder,plan,"caret") as (trace,done):
        g.key("left")
        wait(trace/"delayed")
        button(g,True)
        wait(trace/"picked")
        button(g,False)
        g.key("ctrl","bracket_right")
        expect(g,"peer",lines,1,content=text,notice="Modified",caret=position,
               order=(1,2,0),tip=pos,body_active=True)
        done()
    assert struct.unpack("<Q",(trace/"asleep").read_bytes())==(6,)
    assert struct.unpack_from("<II",(trace/"click").read_bytes(),88)==pos
    event=(trace/"interrupted").read_bytes()
    assert event[65:70]==bytes([0,1,0,0,0]),"INCONCLUSIVE late focus"
    print("Confirmed caret",position,"unread report",event.hex(),flush=True)
    g.key("r")
    lines[1][-1]+="r"
    expect(g,"intact",lines,1,content=text,notice="Modified",order=(1,2,0),tip=pos)
    select_app(g,step="back")
    draft("confirmed-return",position,pos)
    g.key("a")
    text=START+"draft"
    draft("inserted",position+1,pos)
    g.key("ctrl","w")
    expect(g,"close",lines,2,content=text,closing=True,caret=position+1,tip=pos)
    g.key("y")
    g.verify_pair("both",None,*lines)
    for i in (1,0):
        g.key("ctrl","bracket_right")
        g.verify_pair("selected-"+str(i),i,*lines)
        g.key("ret")
        lines[i].extend(["rightr" if i else "left","zosimos> "])
        g.verify_pair("worked-"+str(i),i,*lines)


def main(modifiers):
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-input") as g:
            register(g,one)
        before=list(media(folder))
        for modifier in modifiers:
            with machine(folder,"app-"+modifier,profile(A),debug=True) as (g,vm):
                if modifier=="caret":
                    unread(g,folder,images(folder,one))
                elif modifier in ("same","other","expiry"):
                    uncertain(g,folder,images(folder,one),modifier)
                else:
                    assert modifier in ("ctrl","ctrl_r")
                    edit_during_replacement(g,folder,modifier)
                g.type("shutdown\n")
                assert vm.wait(timeout=15)==0
            registration(folder,one)
            assert before==list(media(folder))
            print("PASS installed input",modifier,"working app and both commands",flush=True)


if __name__=="__main__":
    args=argparse.ArgumentParser()
    args.add_argument("cases",nargs="*")
    main(args.parse_args().cases or ("ctrl","ctrl_r","same","other","expiry","caret"))
