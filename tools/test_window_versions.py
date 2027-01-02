"""Two separately built versions on one unmodified boot, including live replacement."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import tempfile
import struct
import zipfile
from contextlib import nullcontext
from functools import partial
from unittest.mock import patch

import provision
from fixture_io import write_image

from bundle import BUILD
from desk import CHECKING as POWER_CHECK
from mvp_vm import FUNCTIONAL, select_profile
from test_application import CHECKING, FAILED, REMOVED, UPDATED, review_lines
from test_app_restore import RESTORED, identities, permissions
from test_grid import PROMPT, terminal_grid
from test_floating import redraw
from fixture_io import copy_image
from storage import prepare, GRID_APPS
from test_registration_versions import visit, NEEDS, MANAGE, DISK, digest
from test_tasks import LEFT, RIGHT, SINGLE
from test_window_app import workspace, register, registration
from test_window_scene import drafts, launch, select_app
from volume import Volume
from window_pixels import three, START, INITIAL


def region(frame,area):
    x,y,w,h=area
    for i in range(y,y+h):
        pos=(1920*i+x)*3
        yield pos,frame[pos:pos+3*w]


class Pair:
    def __init__(self,g):
        self.g=g
        self.lines=drafts(g)
        self.content=START
        self.edition="One"
        self.notice=""

    def show(self,name,focus,*,app=True,closing=False):
        # The transcript can scroll off the top. Verify all cells of the
        # front terminal during review and the whole app whenever raised.
        screen=three(self.lines,focus,area=INITIAL if app else None,content=self.content,
                     notice=self.notice,edition=self.edition,closing=closing,
                     order=(1,2,0) if focus==1 else (2,1,0))
        if not app:
            screen=redraw([(area,self.lines[i],focus==i,None) for i,area in enumerate((LEFT,RIGHT))])
        parts=list(region(screen,(402,1046,1116,28)))
        parts.extend(region(screen,(270,368,286,344)))
        if app:
            width=434 if focus==1 else INITIAL[2]
            parts.extend(region(screen,(*INITIAL[:2],width,INITIAL[3])))
        if not app or focus==1:
            parts.extend(terminal_grid(self.lines[1],focus==1,area=RIGHT))
        f=self.g.verify_pixels(name,parts,timeout=8)
        print("Check",name,"focus",focus,"edition",self.edition,sha256(f).hexdigest(),flush=True)

    def activate(self,name):
        select_app(self.g,step=name)
        self.show(name+"-ready",2)

    def terminal(self,name):
        self.g.key("ctrl","bracket_right")
        self.show(name,1)

    def command(self,name,cmd,*output,app=True):
        self.g.type(cmd+"\n")
        right=self.lines[1]
        right[-1]+=cmd
        right[:]=(right+[*output,PROMPT])[-8:]
        self.show(name,1,app=app)

    def approve(self,name,old,new,revision,app=True):
        self.g.type("install "+name+"\n")
        right=self.lines[1]
        right[:]=review_lines(old,new,revision)[:6]+[f"Revision {revision}","Space to review access, Esc to cancel"]
        self.show(name+"-identities",1,app=app)
        self.g.key("spc")
        right[:]=(right+["Old window v1, edit selected file","New window v1, edit selected file",
                         "Older systems may block app changes","or all disk writes. Keep this OS.",
                         "Replace? Type yes + Enter or Esc> "])[-8:]
        self.show(name+"-rights",1,app=app)
        self.command(name+"-accepted","yes",UPDATED,app=app)

    def restore(self,name,old,new,revision,*,cancel=False):
        self.g.type("apps --restore field\n")
        right=self.lines[1]
        right[:]=identities(old,new,revision)
        self.show(name+"-identities",1)
        self.g.key("spc")
        right[:]=permissions(right,"Now only",window=True)
        self.show(name+"-rights",1)
        if cancel:
            self.g.key("esc")
            right[:]=(right+["Installation cancelled.",PROMPT])[-8:]
            self.show(name+"-cancelled",1)
        else:
            self.command(name+"-accepted","yes",RESTORED)

    def start(self,name):
        launch(self.g,step=name)
        self.show(name+"-appeared",None)
        self.activate(name+"-focus")

    def close(self,name):
        self.g.key("ctrl","w")
        if self.content!=START:
            self.show(name+"-discard",2,closing=True)
            self.g.key("y")
        self.show(name+"-retired",None,app=False)
        self.g.key("ctrl","bracket_right")
        self.show(name+"-back",1,app=False)
        self.content,self.notice=START,""


def update(g,one,two):
    d=Pair(g)
    d.start("one")
    g.type("first")
    d.content+="first"
    d.notice="Modified"
    d.show("unpublished",2)
    d.terminal("peer")
    d.command("peer-command","","right")
    d.approve("two",one,two,1)
    d.command("unknown","install future",CHECKING,"Declares window v2.","Choose a build for window v1.",FAILED)
    d.command("prune","apps --prune","Unused builds removed 0")
    d.activate("first-still-here")
    g.key("z")
    d.content+="z"
    d.show("still-first",2)
    d.close("one")
    d.edition="Two"
    d.start("second")
    d.close("second")
    d.command("sibling","echo ok","ok",app=False)


def roll_back(g,one,two):
    d=Pair(g)
    d.edition="Two"
    d.start("cold-two")
    d.terminal("terminal")
    d.command("original","","right")
    d.approve("one",two,one,2)
    d.activate("second-still-here")
    d.close("two")
    d.edition="One"
    d.start("restored")
    d.close("restored")


def offline_restore(one,two):
    with workspace(dict(one=one,two=two)) as folder:
        with visit(folder,"restore-field-setup") as g:
            register(g,one)
            g.type("install two\n")
            g.lines=review_lines(one,two,1)[:6]+["Revision 1","Space to review access, Esc to cancel"]
            g.verify("field-update")
            g.key("spc")
            g.lines=(g.lines+["Old window v1, edit selected file","New window v1, edit selected file",
                              "Older systems may block app changes","or all disk writes. Keep this OS.",
                              "Replace? Type yes + Enter or Esc> "])[-8:]
            g.verify("field-review")
            g.type("yes\n")
            g.lines[-1]+="yes"
            g.lines=(g.lines+[UPDATED,PROMPT])[-8:]
            g.verify("field-installed")
            g.submit("document","write @projects/tide latest","saved revision 2 (durable)")
            g.submit("drop-one","remove one")
            g.submit("drop-two","remove two")
            g.submit("prune","apps --prune","Unused builds removed 0")
        current=registration(folder,two,2,one)
        for rev,old,new,active,target in [(2,two,one,"Two","One"),(3,one,two,"One","Two")]:
            v=Volume(folder/DISK)
            assert "home/one" not in v.paths and "home/two" not in v.paths and v.read("projects/tide")==b"latest"
            with visit(folder,"restore-live-"+active) as g:
                d=Pair(g)
                d.edition=active
                d.start(active)
                g.type("mine")
                d.content+="mine"
                d.notice="Modified"
                d.show("dirty",2)
                d.terminal("peer")
                d.command("right","","right")
                d.restore("decline",old,new,rev,cancel=True)
                d.restore("restore",old,new,rev)
                d.command("keep","apps --prune","Unused builds removed 0")
                d.command("latest","read @projects/tide","latest")
                d.activate("retained")
                g.type("z")
                d.content+="z"
                d.show("same-build-and-edit",2)
                d.close(active)
                d.edition=target
                d.start(target)
                d.close(target)
                g.key("ctrl","bracket_right")
                g.verify_pair("left-draft",0,*d.lines)
                g.type("\n")
                d.lines[0].extend(["left",PROMPT])
                g.verify_pair("left-alive",0,*d.lines)
            changed=registration(folder,new,rev+1,old)
            assert changed.installation==current.installation and changed.oid==current.oid
            assert changed.token!=current.token and (changed.active,changed.rollback)==(current.rollback,current.active)
            assert Volume(folder/DISK).generation==v.generation+1
            current=changed
        with visit(folder,"restore-live-cold") as g:
            g.submit("document","read @projects/tide","latest")
        assert registration(folder,two,4,one)==current
        print("PASS direct offline reversal both ways with an open dirty app, terminal draft and later file")


def retention(g):
    d=Pair(g)
    d.start("only")
    d.terminal("foreground")
    d.command("right-command","","right")
    d.command("remove","apps --remove field",REMOVED)
    d.command("pinned","apps --prune","Unused builds removed 0")
    d.command("refuse-power","shutdown",POWER_CHECK,"Close the app first. F5 for status.")
    d.activate("still-pinned")
    g.type("alive")
    d.content+="alive"
    d.notice="Modified"
    d.show("after-remove",2)
    d.close("last")
    d.command("collect","apps --prune","Unused builds removed 1",app=False)
    d.command("stable","apps --prune","Unused builds removed 0",app=False)


def preserving_reader(base,binaries,one,two):
    # A separate copy only. The primary installation never changes boot
    # code to update or switch applications.
    with tempfile.TemporaryDirectory(dir=base) as name:
        folder=Path(name)
        copy_image(base/DISK,folder/DISK)
        before=registration(folder,two,2,one)
        state=json.loads((base/"mounts.json").read_text())
        boot=folder/"boot.img"
        if binaries.is_file():
            # Rebind only the two documented identity fields in an
            # archived kit. Do not repack it with a newer loader.
            with zipfile.ZipFile(binaries) as kit:
                template=json.loads(kit.read("mounts.json"))["kit"]
                def identity(disk):
                    return disk["id"],disk["serial"]
                write_image(boot,provision.filled(kit.read("boot.img"),template["boot"],
                            identity(template),identity(state["disks"][0])))
        else:
            assert binaries==BUILD/"registration-writer"
            prepare(folder,state,boot,GRID_APPS,binaries=binaries)
        old=digest(boot)
        assert old!=digest(base/"boot.img")
        print("Preserving reader",binaries,old,flush=True)
        # The historical reader paints its focus label on the original
        # row. Preserve the entire focus and cell comparison on that row.
        header=(patch("test_grid.terminal_grid",partial(terminal_grid,standalone=True,historical=True))
                if binaries.is_file() else nullcontext())
        message=((NEEDS,) if binaries.is_file() else
                 ("Recorded window v1 unavailable.","Use a paired kit with window v1."))
        with header, visit(folder,"preserve") as g:
            g.submit("declined","field",*message)
            g.submit("other","echo alive","alive")
            g.submit("save","write @projects/kept yes","saved revision 1 (durable)")
            g.submit("keep","apps --prune","app needs newer software",MANAGE)
            g.submit("blocked","apps --remove field",MANAGE,FAILED)
            g.submit("still-declined","field",*message)
        assert registration(folder,two,2,one)==before
        assert digest(boot)==old
        boot.rename(folder/"older.img")
        copy_image(base/"boot.img",boot)
        with visit(folder,"compatible-return") as g:
            g.submit("new-save","read @projects/kept","yes")
            g.clear("clear")
            launch(g,step="returned")
            area=INITIAL
            first=three(([PROMPT],[]),None,areas=(SINGLE,None),edition="Two")
            g.verify_pixels("displayed",list(region(first,area)))
            select_app(g,step="installed")
            expected=three(([PROMPT],[]),2,areas=(SINGLE,None),edition="Two")
            g.verify_pixels("two",list(region(expected,area)))
            g.key("ctrl","w")
            g.verify("closed",focused=False)
            g.key("ctrl","bracket_right")
            g.verify("selected")
        assert registration(folder,two,2,one)==before
        assert digest(boot)==digest(base/"boot.img")
        print("PASS preserving reader and compatible return on copy",flush=True)


def main(reader):
    if not __debug__:
        raise SystemExit("Run without -O")
    select_profile(FUNCTIONAL)
    one,two=[(BUILD/n).read_bytes() for n in ("field.pkg","field-two.pkg")]
    assert one!=two and one[16:32]==two[16:32]
    assert one[:12]==two[:12] and one[:5]==b"NAPP\x02"
    future=two[:12]+struct.pack("<I",0x2000e)+two[16:]
    print("Incompatible replacement",sha256(future).hexdigest(),flush=True)
    offline_restore(one,two)
    with workspace(dict(one=one,two=two,future=future)) as folder:
        with visit(folder,"install-versions") as g:
            register(g,one)
        first=registration(folder,one)
        with visit(folder,"upgrade") as g:
            update(g,one,two)
        second=registration(folder,two,2,one)
        if reader:
            preserving_reader(folder,reader,one,two)
        with visit(folder,"rollback") as g:
            roll_back(g,one,two)
        returned=registration(folder,one,3,two)
        assert first.installation==second.installation==returned.installation
        assert first.oid==second.oid==returned.oid
        assert (first.active,second.active)==(returned.active,returned.rollback)
        with visit(folder,"retention") as g:
            retention(g)
        v=Volume(folder/"volume-0.img")
        assert not v.read_registrations() and not v.seals
        print("PASS upgrade in use, incompatible refusal, exact rollback, detached build, power and release",flush=True)


if __name__=="__main__":
    args=argparse.ArgumentParser()
    args.add_argument('--reader',type=Path)
    main(args.parse_args().reader)
