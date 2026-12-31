"""An installed Notepad grows and retries beside an unrelated memory user."""
from test_application import CHECKING, INSTALLED
from test_boot import symbols
from test_compute import STOPPED
from test_grid import PROMPT
from test_notepad import show
from test_picker import MODE, begin, check, trace_plan, wait
from test_window_recovery import Schedule
from test_window_continuity import (
    A, BUILD, FUNCTIONAL, LEFT, RIGHT, Volume, choose, drafts, finish, launch,
    machine, owners, profile, progress, register, registration, scene, select_app,
    select_profile, settled, stable, throttle, visit, workspace, writes,
)

DIRTY = "Unsaved changes"
LATER = "Saved earlier. Free memory and retry edit"
LIMIT = "No undo memory. Free memory and retry"


def pressure(folder, lost=False):
    k = symbols(folder,"kernel")
    args = profile(A)
    args[args.index("-m")+1] = "144M"
    with machine(folder,"history-lost" if lost else "history",args,debug=True) as (g,vm):
        lines = drafts(g)
        right = lines[1]
        def sample(name):
            return owners(g,folder,k,name,ready=settled)
        before = sample("shells")
        launch(g,"notepad")
        show(g,lines,"loaded","","Ctrl+N new / Ctrl+O open / F4 choose",focus=None,writable=False)
        choose(g,"tide",True,"edit")
        show(g,lines,"file","Low tide","Ready")
        assert not sample("open")["private"]
        g.type("abcd")
        first = "Low tideabcd"
        show(g,lines,"four",first,DIRTY,dirty=True)
        small = sample("first")
        (app,initial), = small["private"].items()
        assert small["tasks"][app][0] == "window"
        g.key("e")
        sent = first+"e"
        show(g,lines,"expanded",sent,DIRTY,dirty=True)
        grown = sample("grown")
        expanded = grown["private"][app]
        assert expanded[0] == initial[0] and expanded[4] > initial[4]
        g.key("ctrl","bracket_right")
        def peer(step):
            show(g,lines,step,sent,DIRTY,dirty=True,focus=1,order=(1,2,0))
        peer("right")
        g.key("ret")
        right.extend(["right",PROMPT])
        peer("echo")
        g.type("lineidx\n")
        right[-1] += "lineidx"
        right.extend(["Backing refused. Retry passed.",""])
        peer("holding")
        full = sample("held")
        worker, = set(full["private"])-{app}
        assert full["tasks"][worker][:2] == ("lineidx",7) and full["private"][worker][4] >= 1172
        assert sum(full["private"][worker][1:]) == grown["available"]
        assert full["available"] == 0 and full["private"][app] == expanded
        select_app(g,"notepad")
        show(g,lines,"back",sent,DIRTY,dirty=True)
        # No file has been requested yet. A refused task must identify
        # picker admission and release every provisional route.
        for action in ("open", "copy"):
            if action == "open":
                g.key("ctrl","o")
                check(g,"zero-mode",MODE)
                g.key("e")
            else:
                g.key("ctrl","k")
            check(g,"zero-"+action,"Picker needs free memory or a task slot. Esc back.")
            g.key("esc")
            show(g,lines,"back-"+action,sent,"Selection failed. Draft kept",dirty=True)
            after = sample("refused-"+action)
            assert stable(after) == stable(full) and after["private"] == full["private"]
            assert after["available"] == 0 and writes(g) == 0
            assert all(t[0] != "picker" for t in after["tasks"].values())
        throttle(g,1)
        try:
            g.key("ctrl","s")
            show(g,lines,"pending",sent,"Saving...",dirty=True,saving=True)
            assert 0 < progress(g,writes(g)) < 23
            g.type("fgh")
            draft = sent+"fgh"
            g.key("shift","left")
            selection = dict(anchor=len(draft),caret=len(draft)-1,dirty=True)
            show(g,lines,"eight",draft,"Saving...",saving=True,**selection)
            g.key("k")
            show(g,lines,"refused",draft,LIMIT,saving=True,**selection)
            refused = sample("refusal")
            assert refused["available"] == 0 and refused["private"] == full["private"]
            g.key("ctrl","z")
            show(g,lines,"undo",draft[:-1],"Saving...",dirty=True,saving=True)
            g.key("ctrl","y")
            show(g,lines,"redo",draft,"Saving...",dirty=True,saving=True)
            g.key("shift","left")
            g.key("k")
            show(g,lines,"again",draft,LIMIT,saving=True,**selection)
            g.key("ctrl","w")
            show(g,lines,"review",draft,"Saving. Esc to stay",saving=True,closing=True,**selection)
            g.key("esc")
            show(g,lines,"stay",draft,LIMIT,saving=True,**selection)
            assert progress(g,writes(g)) < 23
            if lost:
                # Lose only the final delivery after real publication. Hold
                # the receipt check so its interaction with refusal is visible.
                plan = Schedule({"kernel":k,"filesystem":symbols(folder,"filesystem")})
                plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 12","persistent")
                plan.commands.append("set {long long}0x401fe008 = 0")
                plan.stop("filesystem","$rdi == 4 && $rsi == 0 && *(char*)0x401fe011 == 44","persistent")
                plan.delay(2)
                with trace_plan(folder,plan,"history-lost") as (path,done):
                    throttle(g,0)
                    wait(path/"delayed")
                    done()
                assert writes(g) == 23
                show(g,lines,"checking",draft,"Checking save. Free memory and retry edit",saving=True,**selection)
                assert sample("checking")["private"] == full["private"]
        finally:
            throttle(g,0)
        show(g,lines,"published",draft,LATER,**selection)
        assert writes(g) == 23
        g.key("ctrl","bracket_right")
        def waiting(step):
            show(g,lines,step,draft,LATER,focus=1,order=(1,2,0),**selection)
        waiting("return")
        g.key("ctrl","c")
        right[-1:] = [STOPPED,PROMPT]
        waiting("released")
        g.type("clear\n")
        right[:] = [PROMPT]
        waiting("clear")
        g.type("read @projects/tide\n")
        right[-1] += "read @projects/tide"
        right[:] = (right+[sent,PROMPT])[-8:]
        waiting("submitted-only")
        # Collect the last completed command before comparing supervisor slots.
        g.type("ps\n")
        right[-1] += "ps"
        right.extend(["No running commands.",PROMPT])
        waiting("collected")
        recovered = sample("recovered")
        assert recovered["private"] == {app:expanded} and stable(recovered) == stable(grown)
        select_app(g,"notepad",step="resume")
        show(g,lines,"intact",draft,LATER,**selection)
        g.key("k")
        result = draft[:-1]+"k"
        show(g,lines,"retried",result,DIRTY,dirty=True)
        assert sample("retried")["private"][app][4] > expanded[4]
        g.key("ctrl","z")
        show(g,lines,"undo-retry",draft,DIRTY,**selection)
        g.key("ctrl","y")
        show(g,lines,"redo-retry",result,DIRTY,dirty=True)
        g.key("ctrl","s")
        show(g,lines,"saved",result,"Saved")
        assert writes(g) == 46
        begin(g,"recovered")
        g.key("esc")
        show(g,lines,"cancel-recovered",result,"Saved")
        assert writes(g) == 46
        g.key("ctrl","w")
        scene(g,"closed",lines,[LEFT,RIGHT],None)
        owners(g,folder,k,"retired",ready=lambda s: settled(s) and not s["private"]
               and stable(s) == stable(before))
        finish(g,lines,ran_right=True)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    return result


def exercise(lost=False):
    package = (BUILD/"notepad.pkg").read_bytes()
    with workspace({"one":package,"index":(BUILD/"credit.pkg").read_bytes()}) as folder:
        with visit(folder,"install-history") as g:
            register(g,package)
            g.submit("load","install index",CHECKING,INSTALLED)
        original = registration(folder,package,command=b"notepad")
        result = pressure(folder,lost)
        assert registration(folder,package,command=b"notepad") == original
        disk = Volume(folder/"volume-0.img")
        disk.verify()
        assert disk.read("projects/tide") == result.encode()
        with visit(folder,"cold-history") as g:
            g.submit("retried","read @projects/tide",result)
            g.submit("sibling","read @projects/other","Keep me")
    print("PASS real editor growth, zero spare frames during save, undo, release, retry and cold bytes",
          "with lost receipt" if lost else "with ordinary receipt")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    exercise()
    exercise(lost=True)
