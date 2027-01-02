"""Install once, keep both terminal drafts and exercise the third owner."""
from hashlib import sha256

from bundle import BUILD
from desktop_pixels import title_point
from mvp_vm import FUNCTIONAL, select_profile
from test_cursor import NW_SE
from test_grid import BANNER, PROMPT, move_pointer
from test_tasks import LEFT, RIGHT, scene
from test_registration_versions import visit
from test_system import button, check_relief, check_window_relief
from test_start_menu import open_menu, press, menu_text
from test_window_app import workspace, register, registration
from window_pixels import expect, panel_pixels, three, START, INITIAL, MAXIMUM


def panel(g,step,text,*,third=False):
    x,top,rows=panel_pixels(text,third=third)
    f=g.verify_pixels(step,[(((top+y)*1920+x)*3,p) for y,p in enumerate(rows)])
    print("Panel",step,text,sha256(f).hexdigest(),flush=True)


def prepare(g,name="field",step="choose"):
    g.key("f5")
    panel(g,step,"Open app (Esc back): ")
    g.type(name+"\n")
    panel(g,step+"-checked","Enter open/Esc back > "+name)


def launch(g,name="field",step="launch"):
    prepare(g,name,step)
    g.key("ret")


def select_app(g,name="field",step="status"):
    g.key("f5")
    panel(g,step,"Enter focus/X stop/Esc  "+name,third=True)
    g.key("ret")


def drafts(g):
    left=[BANNER,PROMPT+"echo left"]
    right=[BANNER,PROMPT+"echo right"]
    g.type("echo left")
    g.lines=left
    g.verify("left")
    g.key("ctrl","ret")
    g.verify_pair("two",1,left,[BANNER,PROMPT])
    g.type("echo right")
    g.verify_pair("right",1,left,right)
    return left,right


def lifetime(g):
    lines=drafts(g)
    prepare(g)
    g.key("esc")
    scene(g,"cancelled",lines,[LEFT,RIGHT],None)
    launch(g)
    for step,focus in (("appeared",None), ("active",2)):
        if focus is not None:
            select_app(g)
        frame=expect(g,step,lines,focus)
        check_relief(frame,focus,(402,778,1154))
        check_window_relief(frame,INITIAL,focus == 2)
    g.type("test")
    edited=START+"test"
    observed=expect(g,"edited",lines,2,content=edited,notice="Modified")
    g.key("ctrl","spc")
    expect(g,"menu",lines,2,content=edited,notice="Modified",title="M Move  S Size  N Min  X Max  W Close")
    g.key("x")
    expect(g,"maximum",lines,2,content=edited,notice="Modified",area=MAXIMUM,enlarged=(2,))
    g.key("ctrl","spc")
    g.key("x")
    assert expect(g,"restored",lines,2,content=edited,notice="Modified")==observed
    g.key("ctrl","w")
    expect(g,"asking",lines,2,content=edited,closing=True)
    g.key("esc")
    assert expect(g,"stay",lines,2,content=edited,notice="Modified")==observed
    # An exposed app close can need an answer even while a terminal
    # has focus. Bring the draft forward and allow cancellation.
    g.key("ctrl","bracket_right")
    pos=title_point(INITIAL,2)
    move_pointer(g,*pos)
    expect(g,"inactive-close",lines,1,order=(1,2,0),content=edited,notice="Modified",tip=pos)
    button(g,True)
    expect(g,"inactive-held",lines,1,order=(1,2,0),content=edited,notice="Modified",tip=pos,pressed=2)
    button(g,False)
    expect(g,"title-asking",lines,2,content=edited,closing=True,tip=pos)
    g.key("esc")
    expect(g,"title-stay",lines,2,content=edited,notice="Modified",tip=pos)
    g.key("ctrl","w")
    expect(g,"asking-again",lines,2,content=edited,closing=True,tip=pos)
    g.key("y")
    scene(g,"both-returned",lines,[LEFT,RIGHT],None,cursor=pos)
    launch(g,step="again")
    expect(g,"new-instance",lines,None,tip=pos)
    select_app(g,step="reopened")
    expect(g,"new-active",lines,2,tip=pos)
    open_menu(g, "app-start")
    press(g, "power", 96, 1024)
    menu_text(g, "app-blocked", ("An app is open", "Close it and try again."))
    g.key("esc")
    expect(g,"app-still-active",lines,2,tip=(400,984))
    move_pointer(g,650,245)
    expect(g,"title",lines,2,tip=(650,245))
    button(g,True)
    move_pointer(g,550,205)
    area=(452,184,816,560)
    expect(g,"moved",lines,2,area=area,tip=(550,205))
    button(g,False)
    move_pointer(g,1266,742)
    expect(g,"corner",lines,2,area=area,tip=(1266,742),resize=NW_SE)
    button(g,True)
    move_pointer(g,1510,880)
    # The trusted geometry clamps the handle before making any offer.
    # The separate applicant check rejects actual oversized submissions.
    expect(g,"bounded",lines,2,area=(452,184,976,624),tip=(1510,880))
    move_pointer(g,1106,614)
    area=(452,184,656,432)
    expect(g,"minimum",lines,2,area=area,tip=(1106,614),resize=NW_SE)
    button(g,False)
    move_pointer(g,100,100)
    expect(g,"small",lines,2,area=area,tip=(100,100))
    def control(step, which, rect, enlarged=()):
        pos=title_point(rect,which)
        move_pointer(g,*pos)
        expect(g,step,lines,2,area=rect,tip=pos,enlarged=enlarged)
        # Deliver both edges together, with no pause or screenshot between
        # them. Even the shortest click must first show the recessed face.
        pressed=three(lines,2,area=rect,tip=pos,enlarged=enlarged,pressed=which)
        g.execute("input-send-event",events=[
            dict(type="btn",data=dict(button="left",down=down)) for down in (True,False)])
        frame=g.verify_pixels(step+"-pressed",[(0,pressed)],timeout=2,interval=0)
        print("Quick click",step,sha256(frame).hexdigest(),flush=True)
        move_pointer(g,100,100)

    control("title-max",1,area)
    control("title-restore",1,MAXIMUM,(2,))
    control("title-min",0,area)
    expect(g,"parked",lines,1,area=area,parked=(2,),tip=(100,100))
    move_pointer(g,1490,1062)
    expect(g,"retrieve",lines,1,area=area,parked=(2,),tip=(1490,1062))
    button(g,True)
    button(g,False)
    control("title-close",2,area)
    scene(g,"clean-close",lines,[LEFT,RIGHT],None,cursor=(100,100))
    # The final motion during Close and an independent later motion
    # must both paint, with neither terminal implicitly taking focus.
    move_pointer(g,156,160)
    scene(g,"after-close-motion",lines,[LEFT,RIGHT],None,cursor=(156,160))
    move_pointer(g,100,100)
    scene(g,"after-close-return",lines,[LEFT,RIGHT],None,cursor=(100,100))
    g.key("ctrl","bracket_right")
    scene(g,"deliberate",lines,[LEFT,RIGHT],1,cursor=(100,100))
    g.key("ret")
    lines[1].extend(["right",PROMPT])
    scene(g,"right-owned",lines,[LEFT,RIGHT],1,cursor=(100,100))
    g.key("ctrl","bracket_right")
    scene(g,"left-owned",lines,[LEFT,RIGHT],0,cursor=(100,100))
    g.key("ret")
    lines[0].extend(["left",PROMPT])
    scene(g,"left-command",lines,[LEFT,RIGHT],0,cursor=(100,100))


def main():
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one=(BUILD/"field.pkg").read_bytes()
    with workspace({"one":one}) as folder:
        with visit(folder,"install-field") as g:
            register(g,one)
        first=registration(folder,one)
        with visit(folder,"three") as g:
            lifetime(g)
        assert registration(folder,one)==first
        print("PASS app launch, editing, controls, both draft owners, cancel, close and reuse",flush=True)


if __name__=="__main__":
    main()
