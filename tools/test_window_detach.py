"""Both return orders, the two-terminal limit, and continued edits with no views."""
import argparse
from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_boot import symbols
from test_registration_versions import visit
from test_selection import media
from test_tasks import LEFT, RIGHT, SINGLE, scene
from test_window_app import register, registration, workspace
from test_window_scene import drafts, launch, select_app
from test_window_owners import capture, settled
from window_pixels import START, expect


def detach(g,folder,first):
    k=symbols(folder,"kernel")
    lines=drafts(g)
    def count(name,n):
        def present(data):
            views=[o for o in data["objects"].values() if o["pages"]==576]
            return len(views)==n and settled(data)
        state=capture(g,folder,k,name,ready=present)
        assert sum(t[0]=="terminal" for t in state["tasks"].values())==2
        return state
    before=count("before",2)
    launch(g)
    expect(g,"three",lines,None)
    select_app(g)
    expect(g,"active",lines,2)
    draft=START
    if first=="limit":
        for key,x in (("ret","x"),("t","b")):
            g.key("ctrl",key)
            expect(g,"no-extra-"+key,lines,2,content=draft,notice="Modified" if len(draft)>len(START) else "")
            g.key(x)
            draft+=x
            expect(g,"app-survives-"+key,lines,2,content=draft,notice="Modified")
        count("limit",2)
        last=1
    else:
        first=int(first)
        last=1-first
        single=[None,None]
        single[last]=SINGLE
        g.key("a")
        draft+="a"
        expect(g,"changed",lines,2,content=draft,notice="Modified")
        g.key("ctrl","bracket_right")
        expect(g,"right",lines,1,content=draft,notice="Modified",order=(1,2,0))
        if first==0:
            g.key("ctrl","bracket_right")
            expect(g,"left",lines,0,content=draft,notice="Modified",order=(0,1,2))
        g.key("ctrl","w")
        expect(g,"one-view",lines,last,areas=single,content=draft,notice="Modified",order=(last,2,first))
        count("one",1)
        g.key("ctrl","w")
        expect(g,"app-alone",lines,None,areas=(None,None),content=draft,notice="Modified")
        count("none",0)
        select_app(g,step="alone")
        expect(g,"sole",lines,2,areas=(None,None),content=draft,notice="Modified")
        g.key("b")
        draft+="b"
        expect(g,"alone-edit",lines,2,areas=(None,None),content=draft,notice="Modified")
        g.key("ctrl","ret")
        expect(g,"first-return",lines,None,areas=single,content=draft,notice="Modified",order=(2,last,first))
        count("first-back",1)
        g.key("ctrl","ret")
        expect(g,"both-return",lines,None,content=draft,notice="Modified",order=(2,last,first))
        count("both-back",2)
        select_app(g,step="choose")
        expect(g,"refocus",lines,2,content=draft,notice="Modified")
        last=first
    g.key("ctrl","w")
    expect(g,"close",lines,2,content=draft,closing=True)
    g.key("y")
    scene(g,"returned",lines,[LEFT,RIGHT],None)
    after=count("retired",2)
    for key in ("available","reserves","init_free","standby"):
        assert before[key]==after[key],key
    for i in (last,1-last):
        g.key("ctrl","bracket_right")
        scene(g,"selected-"+str(i),lines,[LEFT,RIGHT],i)
        g.key("ret")
        lines[i].extend(["right" if i else "left","zosimos> "])
        scene(g,"executed-"+str(i),lines,[LEFT,RIGHT],i)


def main(cases):
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-detach") as g:
            register(g,one)
        before=list(media(folder))
        for case in cases:
            with visit(folder,"detach-"+case) as g:
                detach(g,folder,case)
            assert list(media(folder))==before
            registration(folder,one)
            print("PASS app and both sessions",case,flush=True)


if __name__=="__main__":
    args=argparse.ArgumentParser()
    args.add_argument("cases",nargs="*")
    main(args.parse_args().cases or ("0","1","limit"))
