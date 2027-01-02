"""Paired OS storage checks on disposable Virtio media, followed by normal boots."""
from pathlib import Path
from tempfile import TemporaryDirectory

from mvp import PAIRED_BUILD
from pairing import new_serial
from storage import GRID_APPS, prepare
from test_grid import (BANNER, DRAFT_NOTICE, PROMPT, editor_caret, editor_rows, picker_rows,
                       publication_medium, terminal_grid)
from test_system import A, BUILD, guest
from volume import DATA, NAMES, Volume, append, create


def provision(folder, blocks, **overrides):
    disk = folder/"volume-0.img"
    identity = create(disk, blocks=blocks)
    boot_image(folder, identity, overrides)
    return Volume(disk)


def boot_image(folder, identity, overrides):
    state = dict(disks=[dict(id=identity, name="volume-0.img", kind="virtio", serial=new_serial())],
                 bindings=dict.fromkeys(NAMES, identity))
    prepare(folder, state, folder/"boot.img", {**GRID_APPS, **overrides}, binaries=PAIRED_BUILD)


def cold_check(folder, name, before, changes, expected):
    disk = before.path
    saved = Volume(disk)
    saved.verify()
    assert saved.identity == before.identity and saved.generation == before.generation + changes
    assert "home/rescue" not in saved.paths
    for key, text in expected.items():
        assert saved.read("home/"+key) == text.encode()
    boot_image(folder, saved.identity, {})
    with guest(folder, name+"-cold", A) as (g, vm):
        for key, text in expected.items():
            g.submit(key, "read "+key, text)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    print("PASS", name, "cold restart and exact contents", flush=True)


def media(folder, retry):
    name = "retry" if retry else "sector"
    v = provision(folder, DATA+10, **({"block": "retry-block"} if retry else {}))
    v = append(v, "home/other", b"other bytes")
    v = append(v, "home/note", b"old")
    assert v.entries[v.paths["home/other"]][3] == DATA
    config = folder/"media.conf"
    if retry:
        # Refuse the second publication's root after both resets. A remount
        # must reconnect, establish absence and wait for explicit retry.
        sector = ((v.generation+2) % 2)*8
        config.write_text(f'[inject-error]\nevent = "write_aio"\nsector = "{sector}"\n'
                          'errno = "5"\nonce = "on"\nimmediately = "on"\n')
    else:
        # Mount a healthy volume. Make one sector unreadable after the first write.
        config.write_text('[set-state]\nevent = "write_aio"\nstate = "1"\nnew_state = "2"\n'
                          f'[inject-error]\nevent = "read_aio"\nstate = "2"\nsector = "{DATA*8}"\n'
                          'errno = "5"\nonce = "off"\nimmediately = "on"\n')
    data = f"blkdebug:{config}:{v.path.name}"
    with guest(folder, name, A, data=data) as (g, vm):
        g.submit("arm", "write seed ready", "saved revision 1 (durable)")
        g.edit("edit", "edit note", "old")
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("open", 1, left, right)
        for i in range(1 if retry else 3):
            g.type("read other\n")
            right[-1] += "read other"
            right[:] = (right + ["storage I/O error", "Check the volume before retrying.", PROMPT])[-8:]
            if i == 0:
                g.key("ctrl", "bracket_right")
                g.verify_pixels("editing", terminal_grid(left, True, caret=editor_caret(left),
                                                         area=(270, 368, 660, 344)))
                g.type("my ")
                left[-6:] = editor_rows("my old", column=3)
                g.key("ctrl", "bracket_right")
            g.verify_pair("error-"+str(i), 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        g.key("ctrl", "s")
        if retry:
            left[-6:] = editor_rows("my old", column=3, status="Not saved. ^S to retry.")
            g.verify_pair("absent", 0, left, right)
            g.key("ctrl", "s")
        left[-6:] = editor_rows("my old", column=3, status="Saved r2 durable.")
        g.verify_pair("receipt", 0, left, right)
        g.key("ctrl", "q")
        left[-6:] = ["saved revision 2 (durable)", PROMPT]
        g.verify_pair("saved", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    cold_check(folder, name, v, 2, {"other": "other bytes", "note": "my old", "seed": "ready"})


def older_unknown(folder):
    # Both publications reach the root. Fail each final flush and its
    # immediate recheck. Only the newest receipt survives for recovery.
    name = "older-unknown"
    v = append(provision(folder, DATA+10), "home/note", b"old")
    config = folder/"two-saves.conf"
    rules = '[set-state]\nevent = "write_aio"\nstate = "1"\nnew_state = "2"\n'
    for state in range(2, 8):
        rules += (f'[set-state]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                  f'new_state = "{state+1}"\n')
        if state in (3, 4, 6, 7):
            rules += (f'[inject-error]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                      'errno = "5"\nonce = "on"\nimmediately = "on"\n')
    config.write_text(rules)
    with guest(folder, name, A, data=f"blkdebug:{config}:{v.path.name}") as (g, vm):
        g.edit("edit", "edit note", "old")
        g.type("my ")
        g.key("ctrl", "s")
        g.lines[-6:] = editor_rows("my old", column=3, status="Save unknown. ^S Check  ^K Save As")
        g.verify("unknown")
        g.type("new ")
        g.key("ctrl", "k")
        g.lines[-6:] = picker_rows("note-copy")
        g.verify("picker")
        g.type("@home/copy\n")
        g.lines[-2:] = ["Save As > @home/copy"] + editor_rows(
            "my new old", column=7, status="Copy unknown. ^S Check  ^K Save As")
        g.lines = g.lines[-8:]
        g.verify("copy-unknown")
        g.key("ctrl", "c")
        left = (g.lines + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
        g.lines = left
        g.verify("stopped")
        right = [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("open", 1, left, right)
        g.type("read @home/note\n")
        right[-1] += "read @home/note"
        right.extend(["my old", PROMPT])
        g.verify_pair("sibling", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        g.type("edit\n")
        left[-1] += "edit"
        left = left[-2:] + editor_rows("my new old", column=7, status="Durable. Older unknown. ^S Save As")
        g.verify_pair("first-result", 0, left, right)
        g.key("left")
        left[-6:] = editor_rows("my new old", column=6, status="Prior save unknown. ^S Save As")
        g.verify_pair("still-unknown", 0, left, right)
        g.key("ctrl", "q")
        g.key("ctrl", "q")
        left[-6:] = ["Closed. Check uncertain saves.", PROMPT]
        g.verify_pair("closed", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    cold_check(folder, name, v, 2, {"note": "my old", "copy": "my new old"})


def delivery(folder, copy):
    # One free page. The first publication consumes it, so the second
    # picker succeeds but its Begin must refuse the nonempty rescue.
    name = "delivery-copy" if copy else "delivery-save"
    v = provision(folder, DATA+1, shell="scroll-shell")
    v = append(v, "home/lost-delivery", b"")
    data = publication_medium(folder, v, after_root=True)
    with guest(folder, name, A, data=data) as (g, vm):
        g.edit("edit", "edit lost-delivery", "")
        g.type("mine")
        if copy:
            g.key("ctrl", "k")
            g.lines[-6:] = picker_rows("lost-delivery-copy")
            g.verify("copy")
            g.type("copy\n")
            g.lines[-2:] = ["Save As > copy"] + editor_rows("mine", column=4)
            g.lines = g.lines[-8:]
        else:
            g.key("ctrl", "s")
        kind = "Copy" if copy else "Save"
        g.lines[-6:] = editor_rows("mine", column=4, status=kind+" unknown. ^S Check  ^K Save As")
        g.verify("unknown")
        g.type(" later")
        g.key("ctrl", "k")
        g.lines[-6:] = picker_rows("lost-delivery-copy")
        g.verify("rescue")
        g.type("@home/rescue\n")
        g.lines[-2:] = ["Save As > @home/rescue"] + editor_rows(
            "mine later", column=10, status="No space. Ctrl+K saves elsewhere.")
        left, right = g.lines[-8:], [BANNER, PROMPT]
        g.lines = left
        g.verify("refused")
        g.key("ctrl", "ret")
        g.verify_pair("open", 1, left, right)
        target = "copy" if copy else "lost-delivery"
        g.type("read @home/"+target+"\n")
        right[-1] += "read @home/"+target
        right.extend(["mine", PROMPT])
        g.verify_pair("sibling", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        g.key("ctrl", "s")
        status = ("Copy r1" if copy else "Saved r2")+" durable. Unsaved edits."
        left[-6:] = editor_rows("mine later", column=10, status=status)
        g.verify_pair("confirmed", 0, left, right)
        g.key("ctrl", "q")
        g.key("ctrl", "q")
        left[-6:] = ["Closed without saving.", PROMPT]
        g.verify_pair("closed", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert not copy or Volume(v.path).read("home/lost-delivery") == b""
    cold_check(folder, name, v, 1, {target: "mine"})


def read_only(folder):
    # One damaged document makes the volume read-only when it is mounted.
    # Healthy documents stay readable and a draft can still be rescued.
    v = provision(folder, DATA+10)
    v = append(v, "home/bad", b"bad bytes")
    v = append(v, "home/note", b"old")
    with v.path.open("r+b") as f:
        f.seek(v.entries[v.paths["home/bad"]][3]*4096)
        f.write(b"!")
    raw = v.path.read_bytes()
    damaged = ("damaged volume", "Stop writes and check the volume offline.")
    denied = ("access denied", "Check access or choose another path.")
    with guest(folder, "read-only", A) as (g, vm):
        g.edit("edit", "edit note", "old")
        g.type("my ")
        left, right = g.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("my old", column=3)
        g.key("ctrl", "ret")
        g.verify_pair("open", 1, left, right)
        for step, command, output in (("damaged", "read bad", damaged), ("healthy", "read note", ("old",)),
                                      ("denied", "write new blocked", denied)):
            g.type(command+"\n")
            right[-1] += command
            right[:] = (right + [*output, PROMPT])[-8:]
            g.verify_pair(step, 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        g.key("ctrl", "s")
        left[-6:] = editor_rows("my old", column=3, status="Access denied. Ctrl+K Save As.")
        g.verify_pair("refused", 0, left, right)
        g.key("ctrl", "k")
        left[-6:] = picker_rows("note-copy")
        g.verify_pair("picker", 0, left, right)
        g.type("@temporary/rescue\n")
        g.quit_copy("rescue", left, "@temporary/rescue", "my old", 3, pane=0, volatile=True)
        left[-2:] = ["Save As > @temporary/rescue", "saved revision 1 (volatile)", PROMPT]
        g.verify_pair("rescued", 0, left, right)
        g.type("read @temporary/rescue\n")
        left[-1] += "read @temporary/rescue"
        left[:] = (left + ["my old", PROMPT])[-8:]
        g.verify_pair("rescue-text", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert v.path.read_bytes() == raw
    with guest(folder, "read-only-cold", A) as (g, vm):
        g.submit("damaged", "read bad", *damaged)
        g.submit("healthy", "read note", "old")
        g.submit("denied", "write note changed", *denied)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    assert v.path.read_bytes() == raw
    print("PASS read-only unchanged media and rescued draft", flush=True)


def refused_writer(folder, name):
    # The normal image refuses a full disk. In the two controlled cases
    # the provider accepts Begin but the shell cannot hand off the writer.
    rescue = name == "lost-rescue"
    if name == "full":
        v = provision(folder, DATA+1)
    else:
        v = provision(folder, DATA+4, shell="scroll-shell")
    v = append(v, "home/"+name, b"base")
    data = publication_medium(folder, v, after_root=True) if rescue else v.path.name
    with guest(folder, name, A, data=data) as (g, vm):
        g.edit("edit", "edit "+name, "base")
        g.type("my ")
        g.key("ctrl", "s")
        text, col, saved = "my base", 3, "base"
        if rescue:
            g.lines[-6:] = editor_rows(text, column=col, status="Save unknown. ^S Check  ^K Save As")
            g.verify("unknown")
            g.type("now ")
            text, col, saved = "my now base", 7, "my base"
            g.key("ctrl", "k")
            g.lines[-6:] = picker_rows(name+"-copy")
            g.verify("picker")
            g.type("@home/rescue\n")
            g.lines[-2:] = ["Save As > @home/rescue"] + editor_rows(text, column=col)
            g.lines = g.lines[-8:]
            status = "Destination lost. Ctrl+K Save As."
        elif name == "full":
            status = "No space. Ctrl+K saves elsewhere."
        else:
            status = "Document lost. Ctrl+K Save As."
        g.lines[-6:] = editor_rows(text, column=col, status=status)
        g.verify("refused")
        left, right = g.lines, [BANNER, PROMPT]
        g.key("ctrl", "ret")
        g.verify_pair("open", 1, left, right)
        g.type("read @home/"+name+"\n")
        right[-1] += "read @home/"+name
        right.extend([saved, PROMPT])
        g.verify_pair("sibling", 1, left, right)
        g.key("ctrl", "bracket_right")
        g.verify_pair("back", 0, left, right)
        if rescue:
            g.key("ctrl", "q")
            left[-6:] = editor_rows(text, column=col, status="^S Check  ^Q Discard  Esc Cancel")
            g.verify_pair("check-only", 0, left, right)
            g.key("ctrl", "s")
            left[-6:] = editor_rows(text, column=col, status="Saved r2 durable. Unsaved edits.")
            g.verify_pair("confirmed", 0, left, right)
        g.key("ctrl", "c")
        left = (left + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
        g.verify_pair("stopped", 0, left, right)
        g.type("edit\n")
        left[-1] += "edit"
        left = left[-2:] + editor_rows(text, column=col, status="Recovered. ^S Save As  ^Q Quit")
        g.verify_pair("restored", 0, left, right)
        g.key("ctrl", "q")
        left[-6:] = editor_rows(text, column=col, status="^S Save As  ^Q Discard  Esc Cancel")
        g.verify_pair("confirm", 0, left, right)
        g.key("ctrl", "q")
        left[-6:] = ["Closed without saving.", PROMPT]
        g.verify_pair("closed", 0, left, right)
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0
    cold_check(folder, name, v, int(rescue), {name: saved})


if __name__ == "__main__":
    with TemporaryDirectory(dir=BUILD) as tmp:
        older_unknown(Path(tmp))
    with TemporaryDirectory(dir=BUILD) as tmp:
        read_only(Path(tmp))
    for journey in (media, delivery):
        for variant in (False, True):
            with TemporaryDirectory(dir=BUILD) as tmp:
                journey(Path(tmp), variant)
    for scenario in ("full", "lost-begin", "lost-rescue"):
        with TemporaryDirectory(dir=BUILD) as tmp:
            refused_writer(Path(tmp), scenario)
