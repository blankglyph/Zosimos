"""Detach a view, keep its editor and save, then return while the app is live."""
from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_boot import symbols
from test_grid import editor_rows, picker_rows
from test_input_selection import drafts, throttle, writes, SOURCE
from test_registration_versions import visit
from test_tasks import SINGLE
from test_window_app import register, registration, workspace
from test_window_owners import capture, settled
from test_window_scene import launch, select_app
from test_window_recovery import maximize
from volume import Volume
from window_pixels import expect, MAXIMUM, START


def exercise(g,folder):
    k=symbols(folder,"kernel")
    lines=drafts(g,True)
    a,b=lines
    launch(g)
    expect(g,"three",lines,None)
    maximize(g,lines)
    g.key("p")
    def show(step,focus,order,**opts):
        expect(g,step,lines,focus,content=START+"p",notice="Modified",
               area=MAXIMUM,enlarged=(2,),order=order,**opts)
    show("other-draft",2,(2,0,1))
    g.key("ctrl","bracket_right")
    show("selected",0,(0,2,1))
    g.key("ctrl","bracket_right")
    show("second",1,(1,0,2))
    g.key("ctrl","bracket_right")
    show("editor",0,(0,1,2))
    def owners(name,count):
        def ready(data):
            return sum(o["pages"]==576 for o in data["objects"].values())==count and settled(data)
        data=capture(g,folder,k,name,ready=ready)
        assert sum(t[0]=="terminal" for t in data["tasks"].values())==2
        return {key for key,o in data["objects"].items() if o["pages"]==576}
    views=owners("before",2)
    start=writes(g)
    throttle(g,1)
    try:
        g.key("ctrl","s")
        pending="Saving... You can keep editing."
        a[-6:]=editor_rows("left base",column=5,status=pending)
        g.verify_pair("saving",0,a,b)
        g.type("new ")
        a[-6:]=editor_rows("left new base",column=9,status=pending)
        g.verify_pair("later",0,a,b)
        g.key("ctrl","w")
        show("detached",1,(1,2,0),areas=(None,SINGLE))
        remaining=owners("one-view",1)
        assert remaining < views
        first=writes(g)
        g.key("ctrl","ret")
        g.verify_pair("pending-return",None,a,b)
        g.key("ctrl","bracket_right")
        g.verify_pair("selected-again",0,a,b)
        back=owners("two-views",2)
        assert remaining==views & back
        held=writes(g)
    finally:
        throttle(g,0)
    a[-6:]=editor_rows("left new base",column=9,status="Saved r2 durable. Unsaved edits.")
    g.verify_pair("durable",0,a,b)
    end=writes(g)
    print("Writes before, detached, returned and done",start,first,held,end,flush=True)
    assert start<first<=held<end,"INCONCLUSIVE detach missed pending writes"
    g.key("ctrl","k")
    a[-6:]=picker_rows("@projects/focus-copy.txt")
    g.verify_pair("picker",0,a,b)
    g.type("@projects/newer\n")
    g.quit_copy("newer", a, "@projects/newer", "left new base", 9, pane=0)
    a[-2:]=["Save As > @projects/newer","saved revision 1 (durable)","zosimos> "]
    a[:]=a[-8:]
    g.verify_pair("second-save",0,a,b)
    select_app(g,step="return")
    show("still-edited",2,(2,0,1))
    g.key("ctrl","w")
    expect(g,"close",lines,2,area=MAXIMUM,enlarged=(2,),order=(2,0,1),content=START+"p",closing=True)
    g.key("y")
    g.verify_pair("clean",None,a,b)
    for focus in (0,1):
        g.key("ctrl","bracket_right")
        g.verify_pair("select-"+str(focus),focus,a,b)
    g.key("ret")
    b.extend(["right","zosimos> "])
    g.verify_pair("command",1,a,b)


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-save") as g:
            register(g,one)
        with visit(folder,"save-detach") as g:
            exercise(g,folder)
        registration(folder,one)
        disk=Volume(folder/"volume-0.img")
        disk.verify()
        expected={SOURCE:b"left base","projects/newer":b"left new base","projects/other":b"Keep me"}
        assert {path:disk.read(path) for path in expected}==expected
        with visit(folder,"save-cold") as g:
            for path,data in expected.items():
                g.submit(path.split("/")[1],"read @"+path,data.decode())
        print("PASS pending save across view removal and return, later draft, active app and cold data")


if __name__=="__main__":
    main()
