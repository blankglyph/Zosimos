"""Reach the fixed tier and the last two routes without synthetic kernel limits."""
import argparse

from bundle import BUILD
from desktop_pixels import label
from mvp_vm import FUNCTIONAL, select_profile
from storage import encode_drive
from test_application import CHECKING, INSTALLED
from test_boot import symbols
from test_grid import BANNER, PROMPT
from test_hardware_move import A, profile
from test_offline import machine
from test_registration_versions import visit
from test_selection import media
from test_shared import Kit, beside, digest, nvme, virtio, without_data
from test_tasks import LEFT, RIGHT, scene
from test_window_app import register, registration, workspace
from test_window_scene import drafts, launch, select_app, panel
from test_window_owners import capture, settled, stable
from test_window_recovery import Schedule, trace_plan
from volume import Volume, create
from window_pixels import expect, START


def hint(g,step,message="Apps need more desktop memory."):
    rows=label(message,(27,40,57),(234,234,234))
    x=(1920-len(message)*13)//2
    g.verify_pixels(step,[(((18+y)*1920+x)*3,p) for y,p in enumerate(rows)])


def fixed(g,folder,k):
    lines=drafts(g)
    before=capture(g,folder,k,"fixed",ready=settled)
    assert not any(t[0]=="renderer" for t in before["tasks"].values())
    g.key("f5")
    hint(g,"limitation")
    g.verify_pair("still-selected",1,*lines)
    g.key("r")
    lines[1][-1]+="r"
    g.verify_pair("edited",1,*lines)
    assert stable(before)==stable(capture(g,folder,k,"refused",ready=settled))
    g.key("ret")
    lines[1].extend(["rightr",PROMPT])
    g.verify_pair("intact",1,*lines)


def blocked(line):
    return [BANNER,PROMPT+"greet --wait","Waiting. Press Ctrl+C to stop.",""] if line else [BANNER,PROMPT]


def stop(g,line):
    g.key("ctrl","c")
    line[-1:]=["Command stopped. Check for changes.",PROMPT]


def joint(g,folder,k,third):
    left,right=blocked(False),blocked(False)
    g.key("ctrl","ret")
    g.verify_pair("both",1,left,right)
    def snap(tag,jobs,app):
        def ready(d):
            commands=[t[1] for t in d["tasks"].values() if t[0]=="greet"]
            apps=[t for t in d["tasks"].values() if t[0]=="window"]
            return settled(d) and commands==[7]*jobs and len(apps)==int(app)
        return capture(g,folder,k,tag,ready=ready)
    initial=snap("before-jobs",0,False)
    if third:
        # Three independent providers and a spare keyboard leave no room
        # for the optional app if both terminals must keep their rights.
        g.key("f5")
        hint(g,"route-limit","Apps need fewer device connections.")
        g.verify_pair("no-third",1,left,right)
        assert stable(initial)==stable(snap("denied",0,False))
    else:
        launch(g)
        expect(g,"installed",(left,right),None)
        snap("before-commands",0,True)
        g.key("ctrl","bracket_right")
        expect(g,"right",(left,right),1,order=(1,2,0))
    g.type("greet --wait\n")
    right=blocked(True)
    if third:
        g.verify_pair("blocked-right",1,left,right)
    else:
        expect(g,"blocked-right",(left,right),1,order=(1,2,0))
    snap("one-job",1,not third)
    g.key("ctrl","bracket_right")
    g.verify_pair("left",0,left,right)
    g.type("greet --wait\n")
    left=blocked(True)
    g.verify_pair("blocked-left",0,left,right)
    peak=snap("two-jobs",2,not third)
    assert peak["init_free"]>=(1 if third else 2) and peak["standby"]==initial["standby"]!=0
    if not third:
        assert peak["init_free"]==2
        select_app(g)
        expect(g,"recover",(left,right),2,order=(2,0,1))
        plan=Schedule({"grid":symbols(folder,"grid")})
        plan.stop("grid","$rdi == 4","renderer")
        plan.commands.append("set $rdi = 1")
        plan.stop("grid","$rdi == 0x425503 && $rsi == 1643","renderer")
        with trace_plan(folder.resolve(),plan,"pressure") as (_,done):
            g.key("a")
            done()
        expect(g,"edit",(left,right),2,content=START+"a",notice="Modified",order=(2,0,1))
        recovered=snap("still-blocked",2,True)
        assert recovered["init_free"]==2
        for name in ("available","reserves","standby"):
            assert peak[name]==recovered[name]
        def owner(data,which):
            return [key for key,o in data["objects"].items() if o["owner"]==which]
        assert owner(peak,"window")==owner(recovered,"window")
        assert owner(peak,"renderer")!=owner(recovered,"renderer")
        assert len(owner(recovered,"renderer"))==1
        g.key("ctrl","w")
        expect(g,"close",(left,right),2,content=START+"a",closing=True,order=(2,0,1))
        g.key("y")
        scene(g,"left-alone",(left,right),[LEFT,RIGHT],None)
        g.key("ctrl","bracket_right")
        scene(g,"back",(left,right),[LEFT,RIGHT],0)
    stop(g,left)
    g.verify_pair("cancel-left",0,left,right)
    g.key("ctrl","bracket_right")
    g.verify_pair("select-right",1,left,right)
    stop(g,right)
    g.verify_pair("cancel-right",1,left,right)
    refund=snap("refund",0,False)
    if third:
        assert stable(initial)==stable(refund)
    else:
        # Only R may change identity, and it must be exactly the new R.
        a,b=stable(initial),stable(refund)
        assert a[:4]==b[:4]
        assert owner(refund,"renderer")==owner(recovered,"renderer")
        [(worker,_,pages)]=[item for item in a[4] if item[1]=="renderer"]
        assert pages==1519 and worker not in refund["objects"]
        assert b[4]==sorted((n if name!="renderer" else owner(recovered,name)[0],name,p)
                            for n,name,p in a[4])


# The limits deliberately target three different allocation owners.
# Changing the boot footprint may move a boundary. Verify the actual
# visible reason and owner balances on each revision.
# The retained renderer and display increased the two-terminal boot
# footprint by four pages. Keep the full 1,643-page scene and leave only
# about 2, 41 and 80 spendable frames respectively. The image case needs
# both loader and child creation to succeed before the refusal.
SHORT = {
    "loader": ("115520K","Loader needs free memory or a task slot."),
    "image": ("115680K","Not enough memory for the program."),
    "writer": ("115840K","Not enough memory for the window."),
}


def shortage(g,folder,k,case):
    lines=drafts(g)
    before=capture(g,folder,k,"before-"+case,ready=settled)
    assert before["init_free"]==6 and before["standby"]
    assert [o["pages"] for o in before["objects"].values() if o["owner"]=="scene"]==[1643]
    assert 0 < before["available"] < 405  # A full application writer cannot fit.
    g.key("f5")
    panel(g,"name","Open app (Esc back): ")
    g.type("field\n")
    panel(g,"reason",SHORT[case][1])
    # A refused launch may not change a single live object or reservation.
    def refunded(d):
        return settled(d) and stable(d)==stable(before)
    capture(g,folder,k,"refused-"+case,ready=refunded)
    g.key("esc")
    scene(g,"unchanged",lines,[LEFT,RIGHT],None)
    for i in (1,0):
        g.key("ctrl","bracket_right")
        scene(g,"still-live-"+str(i),lines,[LEFT,RIGHT],i)
        g.key("ret")
        lines[i].extend(["right" if i else "left",PROMPT])
        scene(g,"progress-"+str(i),lines,[LEFT,RIGHT],i)


def main(cases):
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as base:
        with visit(base,"install-capacity") as g:
            register(g,one)
            g.submit("command","install @downloads/greet.pkg",CHECKING,INSTALLED)
        for case in cases:
            folder=base
            args=profile(A)
            if case in SHORT:
                args[args.index("-m")+1]=SHORT[case][0]
            elif case=="fixed":
                args[args.index("-m")+1]="88M"
            elif case=="triple":
                kit=Kit(base,base.name+"/triple")
                folder=kit.folder
                third=folder/"volume-2.img"
                create(third)
                kit.record([encode_drive(kit.serial),encode_drive("DRIVE-B")],extra=Volume(third))
                without_data(args)
                args+=virtio(kit.files[1],"DRIVE-B")+nvme(kit.serial,{1:(kit.files[0],0)},address="0b.0")+beside(third)
            else:
                assert case=="pair"
            before=list(media(folder))
            other={p:digest(p) for p in folder.glob("volume-[12].img")}
            k=symbols(folder,"kernel")
            with machine(folder,"admit-"+case,args,debug=case=="pair") as (g,vm):
                if case in SHORT:
                    shortage(g,folder,k,case)
                elif case=="fixed":
                    fixed(g,folder,k)
                else:
                    joint(g,folder,k,case=="triple")
                g.type("shutdown\n")
                assert vm.wait(timeout=15)==0
            assert before==list(media(folder)) and all(digest(p)==d for p,d in other.items())
            registration(folder,one)
            print("PASS protected admission",case,flush=True)


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument("cases",nargs="*")
    main(parser.parse_args().cases or ("fixed","pair","triple",*SHORT))
