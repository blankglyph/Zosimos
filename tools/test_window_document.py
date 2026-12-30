"""Prove selection, revision pinning, cancellation and withdrawal inside the kit."""
import argparse

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from test_registration_versions import visit
from test_tasks import LEFT,RIGHT,scene
from test_window_scene import drafts, launch, select_app, panel
from test_window_app import workspace, register, registration
from test_grid import PROMPT
from volume import Volume
from window_pixels import expect


def choose(g,name,edit,step,approve=True):
    g.key("f4")
    panel(g,step+"-pick","@projects   R read   E edit   Esc cancel",third=True)
    g.key("e" if edit else "r")
    panel(g,step+"-leaf",("Edit" if edit else "Read")+" @projects/",third=True)
    g.type(name+"\n")
    panel(g,step+"-review","Enter "+("edit" if edit else "read")+" @projects/"+name,third=True)
    g.key("ret" if approve else "esc")


def exercise(g,scope):
    initial="Window only" if scope else ""
    lines=drafts(g)
    launch(g)
    expect(g,"unbound",lines,None,notice=initial)
    choose(g,"other",True,"cancel",False)
    expect(g,"cancelled",lines,None,notice=initial)
    select_app(g)
    expect(g,"blank-active",lines,2,notice=initial)
    g.key("ctrl","s")
    expect(g,"not-selected",lines,2,notice="No edit access. F4 to open")
    choose(g,"tide",False,"read")
    expect(g,"reading",lines,2,content="Low tide",notice="Read only")
    g.key("ctrl","s")
    expect(g,"refused",lines,2,content="Low tide",notice="Read only. File unchanged")
    choose(g,"tide",True,"edit")
    expect(g,"editing",lines,2,content="Low tide",notice="Ctrl+S saves")
    g.type(" today")
    expect(g,"dirty",lines,2,content="Low tide today",notice="Modified")
    g.key("ctrl","s")
    expect(g,"saved",lines,2,content="Low tide today",notice="Saved (durable)")
    g.key("f3")
    panel(g,"revocation","File access revoked. Esc back.",third=True)
    g.key("esc")
    expect(g,"revoked",lines,None,content="Low tide today",notice="Access revoked")
    select_app(g,step="again")
    expect(g,"revoked-active",lines,2,content="Low tide today",notice="Access revoked")
    g.key("ctrl","s")
    expect(g,"no-grant",lines,2,content="Low tide today",notice="No edit access. F4 to open")
    choose(g,"tide",True,"new-base")
    notice = "New selection. Receipt refused" if scope else "Ctrl+S saves"
    expect(g,"reopened",lines,2,content="Low tide today",notice=notice)
    g.key("z")
    expect(g,"local",lines,2,content="Low tide todayz",notice="Modified")
    g.key("ctrl","bracket_right")
    def right(step):
        expect(g,step,lines,1,order=(1,2,0),content="Low tide todayz",notice="Modified")
    right("ready")
    g.key("ret")
    lines[1].extend(["right",PROMPT])
    right("owned")
    for action,cmd in enumerate(("cd @projects","move tide ebb")):
        g.type(cmd+"\n")
        lines[1][-1]+=cmd
        lines[1].append(PROMPT)
        right("peer-"+str(action))
    select_app(g,step="return")
    expect(g,"same-edit",lines,2,content="Low tide todayz",notice="Modified")
    g.key("ctrl","s")
    expect(g,"dest-changed",lines,2,content="Low tide todayz",notice="File changed. Draft kept")
    g.key("ctrl","w")
    expect(g,"check-discard",lines,2,content="Low tide todayz",closing=True)
    g.key("y")
    scene(g,"returned",lines,[LEFT,RIGHT],None)
    g.key("ctrl","bracket_right")
    scene(g,"reselected",lines,[LEFT,RIGHT],1)


def main(scope):
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    name="scope" if scope else "doc"
    one=(BUILD/("field-check.pkg" if scope else "field.pkg")).read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-"+name) as g:
            register(g,one)
        first=registration(folder,one)
        with visit(folder,"document-"+name) as g:
            exercise(g,scope)
        assert registration(folder,one)==first
        assert Volume(folder/"volume-0.img").read("projects/ebb")==b"Low tide today"
        with visit(folder,"cold-"+name) as g:
            g.submit("saved","read @projects/ebb","Low tide today")
            g.submit("other","read @projects/other","Keep me")
        print("PASS",name,"selected file, cancellation, read, save, revocation, changed name and both cold files",flush=True)


if __name__=="__main__":
    parser=argparse.ArgumentParser()
    parser.add_argument('--scope',action='store_true')
    main(parser.parse_args().scope)
