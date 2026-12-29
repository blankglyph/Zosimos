"""Installed application diagnostic. Repeated wire bytes on a fresh window link."""
import struct

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_hardware_move import A, profile
from test_offline import machine
from test_registration_versions import visit
from test_selection import media
from test_window_app import register, registration, workspace
from test_window_correction import observe
from test_window_recovery import Schedule, images, trace_plan
from test_window_scene import drafts, launch, select_app
from window_pixels import START, expect


def repeat(g,folder,img):
    lines=drafts(g)
    stream="*(long long*)0x401fe000 == 0x57490002"
    submit="$rdi == 0x425506 && *(long long*)0x401fe03a == 3 && "+stream
    close="$rdi == 2 && *(unsigned char*)0x401fe011 == 3 && "+stream
    plan=Schedule(img)
    plan.stop("window",submit)
    observe(plan,0x401fe010,70,"original")
    plan.stop("window",close)
    observe(plan,0x401fe010,26,"reply")
    plan.stop("window",submit)
    observe(plan,0x401fe010,70,"late")
    plan.stop("grid","$rdi == 4 && (long long)$rsi == -2","scene")
    plan.stop("window",close)
    observe(plan,0x401fe010,26,"old-reply")
    plan.stop("grid","$rdi == 4 && (long long)$rsi == -2","scene")
    plan.stop("window",submit)
    observe(plan,0x401fe010,70,"fresh")
    with trace_plan(folder,plan,"retired") as (trace,done):
        launch(g)
        expect(g,"old",lines,None,notice="Window only")
        select_app(g)
        expect(g,"old-selected",lines,2,notice="Window only")
        g.key("ctrl","w")
        g.verify_pair("retired",None,*lines)
        launch(g,step="reuse")
        done()
    original=(trace/"original").read_bytes()
    assert original==(trace/"late").read_bytes()
    reply=(trace/"reply").read_bytes()
    assert reply==(trace/"old-reply").read_bytes()
    before,epoch,number=struct.unpack_from("<QQQ",original,2)
    assert before and epoch and number==1
    assert struct.unpack("<BBQQQ",reply)==(1,3,before,epoch,1)
    current=(trace/"fresh").read_bytes()
    assert current==original[:2]+struct.pack("<Q",before+1)+original[10:]
    print("Retired and repeated",original.hex(),reply.hex(),"current",current.hex(),flush=True)
    expect(g,"new",lines,None,notice="Window only")
    select_app(g,step="choose")
    expect(g,"new-selected",lines,2,notice="Window only")
    g.key("x")
    expect(g,"edit",lines,2,content=START+"x",notice="Modified")
    g.key("ctrl","w")
    expect(g,"closing",lines,2,content=START+"x",closing=True)
    g.key("y")
    g.verify_pair("intact",None,*lines)
    for i in (1,0):
        g.key("ctrl","bracket_right")
        g.verify_pair("choose-"+str(i),i,*lines)
        g.key("ret")
        lines[i].extend(["right" if i else "left","zosimos> "])
        g.verify_pair("result-"+str(i),i,*lines)


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field-check.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-late") as g:
            register(g,one)
        initial=list(media(folder))
        with machine(folder,"late-window",profile(A),debug=True) as (g,vm):
            repeat(g,folder,images(folder,one))
            g.type("shutdown\n")
            assert vm.wait(timeout=15)==0
        assert initial==list(media(folder))
        registration(folder,one)
        print("PASS both old messages refused on new link, both commands and unchanged media",flush=True)


if __name__=="__main__":
    main()
