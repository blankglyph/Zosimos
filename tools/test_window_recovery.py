"""Ordinary Field and both terminals under the paired functional recovery schedules."""
import argparse
import json
from contextlib import contextmanager
from pathlib import Path
import struct
import subprocess
import tempfile

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_boot import symbols
from test_hardware_move import A, profile
from test_offline import machine
from test_grid import BANNER, PROMPT, recovery_panel, terminal_grid
from test_input_reuse import Witness, verify_owners
from test_input_selection import Inconclusive
from test_recovery import Schedule, label
from test_registration_versions import visit
from test_selection import media, wait
from test_tasks import LEFT, RIGHT, scene
from test_window_app import register, registration, workspace
from test_window_owners import accounting, capture, settled, stable, task_signature
from test_window_scene import drafts, launch, panel, select_app
from window_pixels import expect, MAXIMUM, START


def images(folder, one):
    # tools/application.mk links syscall.o first at USER_BASE. Confirm
    # the packaged instructions from the build before using that symbol.
    obj=folder/"entry.bin"
    subprocess.run(["objcopy","-O","binary","-j",".text",BUILD/"syscall.o",obj],check=True)
    elf=one[296:]
    phoff=struct.unpack_from("<Q",elf,32)[0]
    kind,flags,offset,base=struct.unpack_from("<IIQQ",elf,phoff)
    assert (kind,flags,base)==(1,5,0x40000000)
    assert obj.stat().st_size and elf[offset:].startswith(obj.read_bytes())
    return dict(window={"invoke":base},**{n:symbols(folder,n) for n in ("kernel","grid","grid-view","init")})


@contextmanager
def trace_plan(folder,plan,name):
    trace=Path(tempfile.mkdtemp(prefix="app-"+name+"-",dir=BUILD))
    print("Schedule",trace,flush=True)
    (trace/"debug").symlink_to(folder/"debug")
    try:
        with plan.run(trace) as done:
            yield trace,done
    finally:
        (trace/"debug").unlink()


def maximize(g,lines):
    select_app(g)
    expect(g,"active",lines,2)
    g.key("ctrl","spc")
    g.key("x")
    expect(g,"max",lines,2,area=MAXIMUM,enlarged=(2,))


def slept(snap):
    [app]=[t for t in snap["tasks"].values() if t[0]=="window"]
    assert app[1]==6, "INCONCLUSIVE application already resumed"


def stall(g,folder,img,first):
    lines=drafts(g)
    def at(step):
        return capture(g,folder,img["kernel"],step,ready=settled)
    before=at("terminals")
    if not first:
        launch(g)
        expect(g,"visible",lines,None)
        maximize(g,lines)
    plan=Schedule(img)
    plan.stop("window","$rdi == 0x425506")
    plan.commands.append("dump binary memory submit 0x401fe010 0x401fe056")
    plan.delay(5)
    with trace_plan(folder,plan,"initial" if first else "active") as (trace,done):
        if first:
            launch(g)
        else:
            g.key("a")
        wait(trace/"delayed")
        done()
    packet=(trace/"submit").read_bytes()
    assert packet[:2]==bytes([1,1])
    assert struct.unpack_from("<II",packet,34)==((800,512) if first else (960,576))
    slept(at("asleep"))
    g.key("ctrl","bracket_right")
    if first:
        g.verify_pair("focused-before-paint",1,*lines)
    else:
        expect(g,"raised",lines,1,order=(1,2,0),area=MAXIMUM,enlarged=(2,),body_active=True)
    lines[1][-1]+="r"
    g.key("r")
    if first:
        g.verify_pair("unblocked",1,*lines)
    else:
        expect(g,"unblocked",lines,1,order=(1,2,0),area=MAXIMUM,enlarged=(2,),body_active=True)
    slept(at("peer-edited"))
    if first:
        expect(g,"appeared",lines,1,order=(1,2,0))
        select_app(g)
        expect(g,"activate",lines,2)
        g.key("ctrl","w")
    else:
        expect(g,"woke",lines,1,order=(1,2,0),area=MAXIMUM,enlarged=(2,),content=START+"a",notice="Modified")
        select_app(g,step="return")
        expect(g,"edited",lines,2,area=MAXIMUM,enlarged=(2,),content=START+"a",notice="Modified")
        g.key("ctrl","w")
        expect(g,"discard",lines,2,area=MAXIMUM,enlarged=(2,),content=START+"a",closing=True)
        g.key("y")
    scene(g,"closed",lines,[LEFT,RIGHT],None)
    assert stable(at("after"))==stable(before)
    g.key("ctrl","bracket_right")
    scene(g,"return-peer",lines,[LEFT,RIGHT],1)
    g.key("ret")
    lines[1].extend(["rightr","zosimos> "])
    scene(g,"worked",lines,[LEFT,RIGHT],1)


def app_reader(data,owner):
    return [o for o in data["objects"].values() if o["owner"]==owner and o["reading"] and o["pages"]==405]


def hold_client_read(plan, live):
    # The scene may already be reading when the writer enters WAIT_ANY.
    # Arm both boundaries before submitting. Delay whichever arrives first,
    # then the other, while the real loan still belongs to this submission.
    [number]=[n for n,o in live["objects"].items() if o["owner"]=="window" and o["pages"]==405]
    [scene_slot]=[i for i,t in live["tasks"].items() if t[0]=="scene"]
    k=plan.images["kernel"]
    loan=k["kernel::loans"]+96*live["objects"][number]["slot"]
    scene_task=k["kernel::tasks"]+3424*scene_slot
    reply=f"$rdi == 4 && *(unsigned long long*){loan+32} == {scene_task}"
    wait_call="$rdi == 17"
    window=plan.images["window"]["invoke"]
    grid=plan.images["grid"]["invoke"]

    def delay_writer():
        plan.commands.extend(["set $rdi = 1","set $rsi = 77"])
        plan.delay(2)

    def delay_reader():
        # Compare the actual pending request payload with the captured submit.
        plan.commands.extend([f"set $req = *(unsigned long long*){loan+24}",
                              "if !$req", "quit 4", "end",
                              "dump binary memory accepted $req+56 $req+126"])
        plan.delay(6)

    plan.commands.extend([f"thbreak *{window} if {label('window')} && ({wait_call})",
                          f"thbreak *{grid} if {label('scene')} && ({reply})",
                          "continue", "delete breakpoints", f"if $pc == {window}"])
    delay_writer()
    plan.stop("grid",reply,"scene")
    delay_reader()
    plan.commands.extend(["else",f"if $pc != {grid}", "quit 5", "end"])
    delay_reader()
    plan.stop("window",wait_call)
    delay_writer()
    plan.commands.append("end")
    return number


def client_loss(g,folder,img):
    lines=drafts(g)
    def at(step,ready=settled):
        return capture(g,folder,img["kernel"],step,ready=ready)
    before=at("both")
    launch(g)
    expect(g,"visible",lines,None)
    maximize(g,lines)
    live=at("maximum")
    # The app submits its maximum body and sleeps at the next wait.
    # Its exit follows the scene's actual acquisition, before that reply.
    # Prove both boundaries by reading the kernel owners, then let the
    # controller settle the late reply without another intervention.
    plan=Schedule(img)
    plan.stop("window","$rdi == 0x425506")
    plan.commands.append("dump binary memory submitted 0x401fe010 0x401fe056")
    number=hold_client_read(plan,live)
    plan.commands.append("shell touch retained")
    with trace_plan(folder,plan,"read") as (trace,done):
        g.key("a")
        wait(trace/"retained")
        done()
    packet=(trace/"submitted").read_bytes()
    assert len(packet)==70 and packet==(trace/"accepted").read_bytes()
    assert struct.unpack_from("<II",packet,34)==(960,576)
    reading=at("writer-withdrawn",lambda d: app_reader(d,"window"))
    [writer]=app_reader(reading,"window")
    assert writer is reading["objects"][number] and writer["loan"]
    [(who,_,write)]=writer["mappings"]
    assert who=="scene" and write==0 and writer["writer"]
    slept(reading)
    lost=at("retained",lambda d: app_reader(d,"retained") and task_signature(d)==task_signature(before)
            and d["init_free"]==before["init_free"])
    [orphan]=app_reader(lost,"retained")
    assert orphan is lost["objects"][number] and not orphan["loan"]
    assert not orphan["writer"] and orphan["mappings"]==writer["mappings"]
    assert lost["available"]+406==before["available"]
    assert lost["init_free"]==before["init_free"]
    panel(g,"ended","App ended unexpectedly. F5 to reopen.")
    g.key("esc")
    scene(g,"survived",lines,[LEFT,RIGHT],None)
    assert stable(before)==stable(at("retired"))
    launch(g,step="again")
    expect(g,"fresh",lines,None)
    fresh=at("relaunched")
    assert live["available"]==fresh["available"]
    assert set(fresh["objects"]) & set(live["objects"])==set(before["objects"])
    select_app(g,step="return")
    expect(g,"armed",lines,2)
    g.key("ctrl","w")
    scene(g,"normal",lines,[LEFT,RIGHT],None)
    assert stable(at("clean"))==stable(before)
    g.key("ctrl","bracket_right")
    scene(g,"right",lines,[LEFT,RIGHT],1)
    g.key("ret")
    lines[1].extend(["right","zosimos> "])
    scene(g,"worked",lines,[LEFT,RIGHT],1)


def stopped_counts(plan,name,*,private=None):
    # Use the schedule's existing stop. A separate QMP stop would also
    # interrupt GDB, invalidating a later observation in this same plan.
    k=plan.images["kernel"]
    regions={}
    for label,n,skip in (("tasks",32*3424,0),("reservations",32*32,0),("loans",12*96,0),
                         ("growth_owners",32*24,0),("bulk_store",12*840,8),*((s,8,0) for s in
                         ("free_count","held_frames","reserved_slots","key_hold"))):
        at=k["kernel::"+label]+skip
        path=name+"-"+label
        plan.commands.append(f"dump binary memory {path} {at:#x} {at+n:#x}")
        regions[at,n]=path
    # Fixed-storage clients still require zero private books. An editor
    # that has grown must keep exactly the account observed before Save.
    expected = private if private is not None else {}
    for slot in expected:
        ptr = k["kernel::growth_owners"]+24*slot+16
        plan.commands.extend([f"set $book = *(unsigned long long*){ptr:#x}",
                              f"dump binary memory {name}-book-{slot} $book $book+2040"])
    def get(trace):
        owners=(trace/(name+"-growth_owners")).read_bytes()
        assert len(owners)==32*24
        books = {slot:book for slot,(_,_,book) in enumerate(struct.iter_unpack("<3Q",owners)) if book}
        assert books.keys() == expected.keys()
        captured = dict(regions)
        for slot,book in books.items():
            captured[book,2040] = f"{name}-book-{slot}"
        data=accounting(lambda a,n: (trace/captured[a,n]).read_bytes(),k)
        assert data["private"] == expected
        print("Owners",name,json.dumps(data,separators=(",",":")),flush=True)
        assert data["held"]==data["accounted"]
        return data
    return get


def controller_job(initial,received):
    # render.Job starts with scene epoch and revision. A retry can map
    # an entirely new scene's first job after the old one has exited.
    assert len(initial)==len(received)==504
    submitted=struct.unpack_from("<QQ", initial)
    mapped=struct.unpack_from("<QQ", received)
    if submitted != mapped:
        raise Inconclusive(f"INCONCLUSIVE controller submitted {submitted}, mapped {mapped}")
    assert initial==received, "renderer job changed under the same identity"
    return submitted


def renderer_loss(g,folder,img,case):
    lines=drafts(g)
    def at(step,ready=settled):
        return capture(g,folder,img["kernel"],step,ready=ready)
    before=at("both")
    launch(g)
    expect(g,"visible",lines,None)
    maximize(g,lines)
    g.key("a")
    def image(step,active,text):
        expect(g,step,lines,active,area=MAXIMUM,enlarged=(2,),content=START+text,notice="Modified")
    image("baseline",2,"a")
    live=at("maximum")
    scene_lost=case=="controller"
    plan=Schedule(img)
    plan.stop("grid","$rdi == 0x425506 && *(long long*)0x401fe000 == 0x524e4401","scene")
    plan.commands.append("dump binary memory initial 0x401fe010 0x401fe208")
    if scene_lost:
        plan.commands.extend(["set $epoch = *(unsigned long long*)0x401fe010",
                              "set $revision = *(unsigned long long*)0x401fe018"])
        plan.stop("grid","$rdi == 17","scene")
        plan.commands.append("set $rdi = 1")
        plan.delay(2)
    plan.stop("grid","$rdi == 0x425503 && $rsi == 1643","renderer")
    plan.commands.append("dump binary memory received 0x401fe010 0x401fe208")
    if scene_lost:
        plan.commands.append("set $same = $epoch == *(unsigned long long*)0x401fe010 && $revision == *(unsigned long long*)0x401fe018")
    plan.stop("grid","$rdi == 2 && *(long long*)0x401fe000 == 0x534724","renderer")
    if case=="staged":
        plan.stop("grid","$rdi == 4","renderer")
        plan.commands.append("dump binary memory staged 0x401fe010 0x401fe078")
    if not scene_lost:
        plan.commands.append("set $rdi = 1")
    observed=stopped_counts(plan,"last-reader")
    plan.delay(6 if scene_lost else 2)
    plan.commands.append("shell touch mapped")
    if scene_lost:
        # This wait is reachable only after a replacement factory request
        # returned BUSY. Observe the retained read before init signals.
        # Skip this breakpoint on a missed overlap. Let the host
        # classify the captured packets before waiting for the scene.
        plan.commands.append("if $same")
        plan.stop("grid","$rdi == 17 && $rsi == 1 && $rdx == 5000","scene")
        waiting=stopped_counts(plan,"lost-controller")
        plan.commands.append("end")
    else:
        plan.stop("grid","$rdi == 0x425503 && $rsi == 1643","renderer")
        plan.commands.append("dump binary memory replacement 0x401fe010 0x401fe208")
        plan.stop("grid","$rdi == 4","renderer")
        plan.commands.append("dump binary memory receipt 0x401fe010 0x401fe078")
    def reading(data,who):
        return [o for o in data["objects"].values() if o["pages"]==1643 and o["reading"] and o["owner"]==who]
    with trace_plan(folder,plan,case) as (trace,done):
        g.key("b")
        wait(trace/"mapped")
        mapped=observed(trace)
        if scene_lost:
            job=controller_job((trace/"initial").read_bytes(),(trace/"received").read_bytes())
            print("Matching controller job",job,flush=True)
            assert [t[1] for t in mapped["tasks"].values() if t[0]=="scene"]==[6], "old scene must be asleep"
        [s]=reading(mapped,"scene")
        assert s["credit"]==1647 and not s["reserve"] and s["writer"]
        [(reader,_,write)]=s["mappings"]
        assert reader=="renderer" and not write
        assert mapped["reserves"][20][2]==0
        assert sum(o["pages"]==1519 for o in mapped["objects"].values())==1
        if scene_lost:
            done()
            retained=waiting(trace)
            assert [t[1] for t in retained["tasks"].values() if t[0]=="renderer"]==[6]
            [new]=[o for o in retained["objects"].values() if o["owner"]=="scene"]
            assert new["pages"]==1643 and not new["pending"] and not new["reading"]
            [old]=reading(retained,"retained")
            assert old["mappings"]==s["mappings"] and not old["writer"]
            assert sorted(o["pages"] for o in retained["objects"].values())==[405,576,576,1519,1643,1643]
        done()
    initial=(trace/"initial").read_bytes()
    assert initial==(trace/"received").read_bytes()
    if case=="staged":
        assert initial[:104]==(trace/"staged").read_bytes()
    if scene_lost:
        image("recovered",None,"ab")
        select_app(g,step="select-again")
        image("confirmed",2,"ab")
    else:
        retry=(trace/"replacement").read_bytes()
        assert retry[:104]==(trace/"receipt").read_bytes()
        assert retry[104:]==initial[104:] and word64(retry)>word64(initial)
        image("recovered",2,"ab")
    g.key("c")
    image("resumed",2,"abc")
    after=at("recovered")
    assert live["available"]==after["available"] and live["init_free"]==after["init_free"]
    assert live["reserves"]==after["reserves"]
    def slots(d,who):
        return {n for n,o in d["objects"].items() if o["owner"]==who}
    assert slots(live,"window")==slots(after,"window")
    assert slots(live,"renderer").isdisjoint(slots(after,"renderer"))
    assert (slots(live,"scene")!=slots(after,"scene"))==scene_lost
    g.key("ctrl","w")
    expect(g,"close",lines,2,area=MAXIMUM,enlarged=(2,),content=START+"abc",closing=True)
    g.key("y")
    scene(g,"terminals",lines,[LEFT,RIGHT],None)
    final=at("clean")
    assert before["available"]==final["available"] and before["init_free"]==final["init_free"]
    g.key("ctrl","bracket_right")
    scene(g,"return-peer",lines,[LEFT,RIGHT],1)
    g.key("ret")
    lines[1].extend(["right","zosimos> "])
    scene(g,"worked",lines,[LEFT,RIGHT],1)


def peer_loss(g,folder,img,case):
    lines=drafts(g)
    launch(g)
    expect(g,"installed",lines,None)
    maximize(g,lines)
    g.key("a")
    def image(step,text,focus,order=(2,1,0)):
        expect(g,step,lines,focus,area=MAXIMUM,enlarged=(2,),order=order,
               content=START+text,notice="Modified")
    image("maximum","a",2)
    for i,order in ((1,(1,2,0)),(0,(0,1,2)),(1,(1,0,2))):
        g.key("ctrl","bracket_right")
        image("front-"+"".join(map(str,order)),"a",i,order)
    def sample(name):
        return capture(g,folder,img["kernel"],name,ready=settled)
    original=sample("before")
    plan=Witness(img)
    session=case=="session"
    if session:
        plan.packet("terminal",1)
    else:
        plan.stop("grid-view","$rdi == 2 && *(long long*)0x401fe000 == 13","reader2")
    plan.commands.append("set $rdi = 1")
    with trace_plan(folder,plan,case) as (trace,done):
        g.key("x")
        done()
    if session:
        assert word64((trace/"terminal.task").read_bytes())==original["reserves"][16][0]
        panel=recovery_panel(990,session=2)
        g.verify_pixels("session-lost",panel+terminal_grid(lines[0],False,area=LEFT))
        g.key("ctrl","2")
        lines[1][:]=[BANNER,PROMPT]
    else:
        lines[1][-1]+="x"
    g.verify_pair("inactive",None,*lines)
    g.type("bad")
    g.verify_pair("no-focus",None,*lines)
    g.key("ctrl","bracket_right")
    g.verify_pair("deliberate",1,*lines)
    after=sample("back")
    def owners(data):
        task=data["tasks"]
        def entry(key):
            ix,_,_,slot=data["reserves"][key]
            kind,_,generation=task[0][2][slot]
            return ix,slot,kind,generation,task[ix][0]
        return {name:entry(key) for key,name in ((6,"input"),(7,"scene"),(8,"desktop"),
                (15,"A"),(16,"B"),(1,"shell-A"),(2,"shell-B"))}
    verify_owners(owners(original),owners(after),session)
    for key in ("available","init_free","reserves","standby"):
        assert original[key]==after[key],key
    for name in ("reader","reader2","window","renderer","scene"):
        def current(data):
            [item]=[n for n,o in data["objects"].items() if o["owner"]==name]
            return item
        assert (current(original)!=current(after))==(name=="reader2"),name
    if session:
        g.type("echo new")
        lines[1][-1]+="echo new"
    g.key("z")
    lines[1][-1]+="z"
    g.verify_pair("fresh",1,*lines)
    select_app(g,step="choose")
    image("surviving","a",2)
    g.key("b")
    image("still-working","ab",2)
    g.key("ctrl","w")
    expect(g,"close",lines,2,area=MAXIMUM,enlarged=(2,),content=START+"ab",closing=True)
    g.key("y")
    g.verify_pair("both",None,*lines)
    for i in (1,0):
        g.key("ctrl","bracket_right")
        g.verify_pair("choose-"+str(i),i,*lines)
        g.key("ret")
        lines[i].extend(["left" if not i else "newz" if session else "rightxz",PROMPT])
        g.verify_pair("result-"+str(i),i,*lines)


def word64(packet):
    return struct.unpack_from("<Q",packet)[0]


def main(cases):
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-recovery") as g:
            register(g,one)
        before=list(media(folder))
        img=images(folder,one)
        for case in cases:
            with machine(folder,"window-"+case,profile(A),debug=True) as (g,vm):
                if case in ("mapped","staged","controller"):
                    renderer_loss(g,folder,img,case)
                elif case in ("peer","session"):
                    peer_loss(g,folder,img,case)
                elif case=="client":
                    client_loss(g,folder,img)
                else:
                    assert case in ("first","active")
                    stall(g,folder,img,case=="first")
                g.type("shutdown\n")
                assert vm.wait(timeout=15)==0
            registration(folder,one)
            assert list(media(folder))==before
            print("PASS installed recovery",case,flush=True)


if __name__=="__main__":
    args=argparse.ArgumentParser()
    args.add_argument("cases",nargs="*")
    main(args.parse_args().cases or ("first","active","client","mapped","staged","controller","peer","session"))
