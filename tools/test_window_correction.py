"""Observe the actual candidate, withdrawal, display correction and subsequent repaint."""
import argparse
import struct
from hashlib import sha256

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_hardware_move import A, profile
from test_offline import machine
from test_registration_versions import visit
from test_selection import media, wait
from test_system import button
from test_tasks import LEFT, RIGHT, scene, move_pointer
from test_window_app import register, registration, workspace
from test_window_owners import capture, settled, stable
from test_window_recovery import images, trace_plan, Schedule
from test_window_scene import drafts, launch, select_app
from window_pixels import INITIAL, START, expect, three

SUBMIT="$rdi == 0x425506 && *(long long*)0x401fe000 == 0x524e4401"
SWITCH="$rdi == 38 && *(long long*)0x401fe000 == 5 && *(long long*)0x401fe010 == 0x46524102"


def observe(plan,start,n,name):
    plan.commands.append(f"dump binary memory {name} {start:#x} {start+n:#x}")


def body(raw,w,h):
    return b"".join(raw[3*(w*i+4):3*(w*(i+1)-4)] for i in range(48,h-4))


def pixels(lines,content):
    frame=three(lines,2,content=content,notice="Modified")
    x,y,w,h=INITIAL
    raw=b"".join(frame[(1920*j+x)*3:(1920*j+x+w)*3] for j in range(y,y+h))
    return body(raw,w,h)


def same_size(g,folder,img):
    lines=drafts(g)
    before=capture(g,folder,img["kernel"],"before",ready=settled)
    launch(g)
    expect(g,"visible",lines,None)
    select_app(g)
    expect(g,"ready",lines,2)
    g.key("a")
    old=START+"a"
    expect(g,"prior",lines,2,content=old,notice="Modified")
    live=capture(g,folder,img["kernel"],"before-submit",ready=settled)
    [slot]=[o["slot"] for o in live["objects"].values() if o["owner"]=="scene"]
    turn=img["grid"]["compositor::scene_app"]
    region=0x41000000+slot*(8<<20)+3*1635200
    _,_,w,h=INITIAL
    plan=Schedule(img)
    plan.stop("grid",SUBMIT+f" && *(long long*){turn+96} != 0","scene")
    observe(plan,turn,216,"pending")
    observe(plan,region,w*h*3,"candidate.rgb")
    plan.stop("grid","$rdi == 4","renderer")
    plan.delay(2)
    plan.stop("grid",SWITCH,"scene")
    observe(plan,turn,216,"at-switch")
    observe(plan,0x401fe010,32,"first.id")
    plan.stop("grid",SUBMIT,"scene")
    observe(plan,turn,216,"correcting")
    observe(plan,region,w*h*3,"restored.rgb")
    plan.stop("grid",SWITCH,"scene")
    observe(plan,0x401fe010,32,"second.id")
    with trace_plan(folder,plan,"correction") as (trace,done):
        g.key("b")
        wait(trace/"delayed")
        g.key("ctrl","w")
        done()
    pending,withdrawn,correcting=[(trace/n).read_bytes() for n in ("pending","at-switch","correcting")]
    assert pending[:48]==pending[96:144] and pending[208:210]==b"\0\0"
    assert withdrawn[:208]==pending[:208] and withdrawn[208:210]==b"\1\0", "INCONCLUSIVE close missed pending image"
    assert correcting[:48]==pending[:48] and correcting[208:210]==b"\0\1"
    first,second=[(trace/(n+".id")).read_bytes()[8:] for n in ("first","second")]
    assert first==pending[168:192] and second==correcting[168:192]
    assert first[:16]==second[:16] and struct.unpack("<Q",first[16:])<struct.unpack("<Q",second[16:])
    for name,expected in (("candidate",old+"b"),("restored",old)):
        rgb=body((trace/(name+".rgb")).read_bytes(),w,h)
        assert rgb==pixels(lines,expected)
        print("Loan",name,sha256(rgb).hexdigest(),flush=True)
    expect(g,"question",lines,2,content=old+"b",closing=True)
    g.key("esc")
    expect(g,"kept",lines,2,content=old+"b",notice="Modified")
    g.key("x")
    expect(g,"fresh",lines,2,content=old+"bx",notice="Modified")
    g.key("ctrl","w")
    expect(g,"again",lines,2,content=old+"bx",closing=True)
    g.key("y")
    scene(g,"both",lines,[LEFT,RIGHT],None)
    after=capture(g,folder,img["kernel"],"after",ready=settled)
    assert stable(before)==stable(after)
    g.key("ctrl","bracket_right")
    scene(g,"command",lines,[LEFT,RIGHT],1)
    g.key("ret")
    lines[1].extend(["right","zosimos> "])
    scene(g,"resumed",lines,[LEFT,RIGHT],1)


def across(g,folder,img,case):
    lines=drafts(g)
    launch(g)
    expect(g,"visible",lines,None)
    select_app(g)
    expect(g,"ready",lines,2)
    g.key("a")
    old=START+"a"
    expect(g,"edited",lines,2,content=old,notice="Modified")
    permanent=case=="continuous"
    pos=(340,430) if permanent else (520,430)
    move_pointer(g,*pos)
    expect(g,"aim",lines,2,content=old,notice="Modified",tip=pos)
    g.key("ctrl","spc")
    expect(g,"menu",lines,2,content=old,notice="Modified",tip=pos,title="M Move  S Size  N Min  X Max  W Close")
    turn=img["grid"]["compositor::scene_app"]
    state=capture(g,folder,img["kernel"],"before-maximum",ready=settled)
    [slot]=[o["slot"] for o in state["objects"].values() if o["owner"]=="scene"]
    base=0x41000000+slot*(8<<20)
    tail=base+3*(1635200+INITIAL[2]*INITIAL[3])
    count=base+1643*4096-tail
    plan=Schedule(img)
    plan.stop("grid",SUBMIT+f" && *(unsigned int*){turn+136} == 960","scene")
    observe(plan,turn,216,"pending")
    observe(plan,tail,count,"large-tail")
    plan.stop("grid","$rdi == 4","renderer")
    plan.delay(1)
    plan.stop("grid",SWITCH,"scene")
    observe(plan,turn,216,"withdrawing")
    plan.stop("grid",SUBMIT,"scene")
    observe(plan,tail,count,"restored-tail")
    plan.stop("grid",SWITCH,"scene")
    observe(plan,turn,216,"correction")
    plan.stop("grid","$rdi == 39","scene")
    plan.delay(.065)
    plan.commands.append("shell touch answer-gap")
    plan.stop("grid","$rdi == 18 && $rdx == 23 && $rcx != 0","input")
    plan.commands.append("dump binary value active (long long)*(long long*)($task+728)")
    plan.stop("grid","$rdi == 39","scene")
    plan.stop("grid","$rdi == 4 && $rsi == 0 && *(long long*)0x401fe008 == 144"
              " && (*(long long*)0x401fe038 == 0x101100001 ||"
              " (*(unsigned int*)0x401fe014 == 2 && *(long long*)0x401fe048 == 0x101100001))","input")
    plan.commands.append("set $ticket = *(long long*)0x401fe020")
    observe(plan,0x401fe010,144,"question")
    plan.stop("grid","$rdi == 38 && *(long long*)0x401fe000 == 23 && *(long long*)0x401fe008 == 424"
              " && *(long long*)0x401fe018 == $ticket","scene")
    observe(plan,0x401fe010,424,"answer")
    with trace_plan(folder,plan,case) as (trace,done):
        g.key("x")
        wait(trace/"delayed")
        g.key("ctrl","w")
        wait(trace/"answer-gap")
        button(g,True)
        done()
    button(g,False)
    candidate,withdrawing,correction=[(trace/n).read_bytes() for n in ("pending","withdrawing","correction")]
    assert struct.unpack_from("<II",candidate,40)==(800,512)
    assert struct.unpack_from("<II",candidate,136)==(960,576)
    assert candidate[96:192]==withdrawing[96:192] and withdrawing[208:210]==b"\1\0"
    original=(trace/"large-tail").read_bytes()
    assert len(original)==count and any(original) and original[-1]==0
    assert (trace/"restored-tail").read_bytes()==bytes(count)
    print("Repaint cleared through final scene page",count,flush=True)
    assert candidate[:48]==correction[:48] and correction[208:210]==b"\0\1"
    assert struct.unpack("<Q",(trace/"active").read_bytes())==(6,), "INCONCLUSIVE press missed receipt"
    q=(trace/"question").read_bytes()
    answer=(trace/"answer").read_bytes()
    version,count,_,reset,ticket=struct.unpack_from("<4IQ",q)
    assert version==10 and count in (1,2) and reset==0 and ticket
    assert struct.unpack_from("<HHi",q,40+16*(count-1))==(1,0x110,1)
    ix=88+48*(count-1)
    x,y,hit=struct.unpack_from("<IIQ",answer,ix)
    slot=struct.unpack_from("<I",answer,ix+40)[0]
    print("Press across receipt",pos,"window",hit,"slot",slot,flush=True)
    assert (x,y)==pos and slot==int(permanent) and bool(hit)==permanent
    if permanent:
        expect(g,"selected-peer",lines,0,content=old,closing=True,tip=pos,order=(0,2,1))
        g.key("b")
        lines[0][-1]+="b"
        expect(g,"edited-peer",lines,0,content=old,closing=True,tip=pos,order=(0,2,1))
        select_app(g,step="resume")
    expect(g,"question",lines,2,content=old,closing=True,tip=pos)
    g.key("esc")
    expect(g,"stayed",lines,2,content=old,notice="Modified",tip=pos)
    g.key("x")
    expect(g,"fresh",lines,2,content=old+"x",notice="Modified",tip=pos)
    g.key("ctrl","w")
    expect(g,"close",lines,2,content=old+"x",closing=True,tip=pos)
    g.key("y")
    scene(g,"both",lines,[LEFT,RIGHT],None,cursor=pos)
    which=0 if permanent else 1
    g.key("ctrl","bracket_right")
    scene(g,"chosen",lines,[LEFT,RIGHT],which,cursor=pos)
    g.key("ret")
    lines[which].extend(["leftb" if permanent else "right","zosimos> "])
    scene(g,"resumed",lines,[LEFT,RIGHT],which,cursor=pos)


def main(cases):
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-correction") as g:
            register(g,one)
        before=list(media(folder))
        img=images(folder,one)
        for case in cases:
            with machine(folder,"app-"+case,profile(A),debug=True) as (g,vm):
                if case=="correction":
                    same_size(g,folder,img)
                else:
                    assert case in ("continuous","disputed")
                    across(g,folder,img,case)
                g.type("shutdown\n")
                assert vm.wait(timeout=15)==0
            registration(folder,one)
            assert before==list(media(folder))
            print("PASS withdrawal, correction, fresh decision and retained edit",case,flush=True)


if __name__=="__main__":
    args=argparse.ArgumentParser()
    args.add_argument("cases",nargs="*")
    main(args.parse_args().cases or ("correction","disputed","continuous"))
