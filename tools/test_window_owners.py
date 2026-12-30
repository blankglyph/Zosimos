"""Admission and teardown on the ordinary paired kit, read while the guest is stopped."""
from collections import Counter
import json
import struct
import time

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_boot import memory, symbols
from test_registration_versions import visit
from test_selection import media
from test_tasks import LEFT, RIGHT, scene
from test_window_app import register, registration, workspace
from test_window_scene import drafts, launch, panel, prepare, select_app
from window_pixels import expect, MAXIMUM, START


def rows(data, size):
    assert len(data)%size==0
    for start in range(0,len(data),size):
        yield data[start:start+size]


def word(data, start):
    return struct.unpack_from("<Q",data,start)[0]


def accounting(read, k):
    # Task and Space offsets match test_boot and tools/boot_layout.
    base=k["kernel::tasks"]
    tasks={}
    owners={}
    for i,t in enumerate(rows(read(base,32*3424),3424)):
        if word(t,728)==0:
            continue
        label=t[3088:3120].rstrip(b"\0").decode()
        owners[base+i*3424+688]=label
        handles={}
        for j,h in enumerate(rows(t[736:2016],40)):
            if word(h,0):
                handles[j]=(word(h,0),word(h,24),word(t,2016+8*j))
        tasks[i]=(label,word(t,728),handles)
    reserves={key:(i,limit,held,slot) for i,(key,limit,held,slot) in
              enumerate(struct.iter_unpack("<4Q",read(k["kernel::reservations"],32*32))) if key}
    free, held, reserved = (word(read(k["kernel::"+name],8),0)
                            for name in ("free_count","held_frames","reserved_slots"))
    standby=word(read(k["kernel::key_hold"],8),0)
    # Eight DMA queue pages, grant, user table and interrupt table.
    budget=sum(e[2] for e in reserves.values())+(11 if standby else 0)
    assert held<=free
    # A live private preparation also protects its remaining table and
    # data credits. Already installed entries have left the free stack.
    private = {}
    if "kernel::growth_owners" in k:
        owners_raw = read(k["kernel::growth_owners"], 32*24)
        for i, (account, _, book) in enumerate(struct.iter_unpack("<3Q", owners_raw)):
            if book:
                record = read(book, 2040)
                assert account and account == word(record, 8) and i in tasks
                credit = word(record, 2032)
                budget += credit
                private[i] = (account, 1, word(record, 24), word(record, 32), word(record, 40), credit)
    # Object header, four leaf addresses, one mapping per task.
    objects={}
    loans=read(k["kernel::loans"],12*96)
    for slot,o in enumerate(rows(read(k["kernel::bulk_store"]+8,12*840),840)):
        owner,number,pages,_,pending=struct.unpack_from("<5Q",o)
        if not owner:
            assert not number
            continue
        assert pages>0 and pending<=pages
        leaves=sum(bool(x) for x in struct.unpack_from("<4Q",o,40))
        budget+=pending+(pages+511)//512-leaves
        mappings=[(owners[space],identity,write) for space,identity,write in
                  struct.iter_unpack("<QQB7x",o[72:]) if space]
        loan=loans[96*slot:][:96]
        writer,_,_,request,reader,reserve,credit=struct.unpack_from("<7Q",loan)
        who=owners.get(owner,"retained")
        assert who!="retained" or owner==k["kernel::loans"]+96*slot+56
        if who!="retained":
            budget+=reserve+credit
        assert all(w in (0,1) for _,_,w in mappings)
        objects[number]=dict(slot=slot,owner=who,pages=pages,pending=pending,mappings=mappings,
                             credit=credit,reserve=reserve,reading=bool(reader),
                             loan=bool(request),writer=bool(writer))
    return dict(private=private,standby=standby,accounted=budget,tasks=tasks,reserves=reserves,free=free,held=held,available=free-held,
                init_free=sum(j not in tasks[0][2] and not reserved>>j&1 for j in range(2,32)),
                objects=objects)


def capture(g, folder, kernel, step, *, ready=lambda data: True):
    end=time.monotonic()+5
    while True:
        g.execute("stop")
        try:
            data=accounting(lambda a,n: memory(g,folder,a,n),kernel)
        finally:
            g.execute("cont")
        if ready(data) or time.monotonic()>end:
            break
        time.sleep(.04)
    print("Owners",step,json.dumps(data,separators=(",",":")),flush=True)
    assert ready(data), step
    assert data['held']==data['accounted'], (step, data['held'],data['accounted'],data['standby'])
    return data


def settled(data):
    return all(not o["reading"] and not o["loan"] and not o["pending"] for o in data["objects"].values())


def task_signature(data):
    return sorted((i,t[0]) for i,t in data["tasks"].items())


def stable(data):
    return (data["available"], data["init_free"], data["reserves"], task_signature(data),
            sorted((n,o["owner"],o["pages"]) for n,o in data["objects"].items()))


def controls(g, folder):
    k=symbols(folder,"kernel")
    lines=drafts(g)
    def snap(step):
        return capture(g,folder,k,step,ready=settled)
    before=snap("both")
    prepare(g)
    holds=snap("pending")
    g.key("esc")
    scene(g,"cancel",lines,[LEFT,RIGHT],None)
    refund=snap("cancel")
    assert stable(before)==stable(refund)
    assert [t[1] for t in holds["tasks"].values()].count(1)==1
    assert len(holds["tasks"])==len(before["tasks"])+1
    assert holds["available"]<before["available"]
    launch(g)
    expect(g,"visible",lines,None)
    select_app(g)
    expect(g,"focused",lines,2)
    g.key("ctrl","spc")
    g.key("x")
    expect(g,"maximum",lines,2,area=MAXIMUM,enlarged=(2,))
    live=snap("maximum")
    assert live['standby']==holds['standby']==before['standby']!=0
    # kernel/task.start charges the stack, startup and IPC page before
    # the Ready transition. No task can run between those operations.
    assert live["available"]+16+2==holds["available"]
    assert holds["init_free"]+1==before["init_free"]
    assert live["init_free"]+2==before["init_free"]
    assert live["init_free"]>=2
    assert len(live["tasks"])==len(holds["tasks"])
    [(name,_,caps)]=[t for t in live["tasks"].values() if t[0]=="window"]
    assert sorted((kind,op) for kind,op,_ in caps.values())==[(1,0),(6,0x57490001),(6,0x57490002)]
    objects=Counter((o["owner"],o["pages"]) for o in live["objects"].values())
    assert objects["window",405]==objects["scene",1643]==objects["renderer",1519]==1
    g.key("a")
    expect(g,"modified",lines,2,area=MAXIMUM,enlarged=(2,),content=START+"a",notice="Modified")
    g.key("f5")
    panel(g,"status","Enter focus/X stop/Esc  field",third=True)
    g.key("x")
    panel(g,"stop","Force quit? Unsaved work will be lost. Y yes / Esc stay",third=True)
    g.key("y")
    panel(g,"ended","App ended unexpectedly. F5 to reopen.")
    g.key("esc")
    scene(g,"survived",lines,[LEFT,RIGHT],None)
    after=snap("retired")
    assert stable(before)==stable(after)
    launch(g,step="relaunch")
    expect(g,"again",lines,None)
    again=snap("fresh")
    old={n for n,o in live["objects"].items() if o["owner"]=="window"}
    assert old.isdisjoint(again["objects"]) and again["available"]==live["available"]
    select_app(g,step="new")
    expect(g,"active",lines,2)
    g.key("ctrl","w")
    scene(g,"closed",lines,[LEFT,RIGHT],None)
    assert stable(before)==stable(snap("closed"))
    g.key("ctrl","bracket_right")
    scene(g,"return",lines,[LEFT,RIGHT],1)
    g.key("ret")
    lines[1].extend(["right","zosimos> "])
    scene(g,"resumed",lines,[LEFT,RIGHT],1)


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"intake-owners") as g:
            register(g,one)
        before=list(media(folder))
        with visit(folder,"owners") as g:
            controls(g,folder)
        registration(folder,one)
        assert before==list(media(folder))
        print("PASS actual hold, cancellation, maximum, exact grants, stop, refunds and relaunch",flush=True)


if __name__=="__main__":
    main()
