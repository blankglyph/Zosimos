"""Save, keep typing and deliberately quit on an ordinary paired desktop."""
from test_grid import DRAFT_NOTICE, PROMPT, editor_rows, picker_rows
from test_input_selection import SOURCE, drafts, throttle
from test_system import A, guest
from test_window_app import FUNCTIONAL, Volume, select_profile, visit, workspace

QUIT = "^S Save & quit ^Q Discard Esc Cancel"
LEAVING = "Saving & quitting... Esc stays open"
BUSY = "Saving... You can keep editing."


def writing():
    with workspace({}) as folder:
        with visit(folder, "editor-stay") as g:
            left, right = drafts(g, True)

            def show(name, text, col, status):
                left[-6:] = editor_rows(text, column=col, status=status)
                g.verify_pair(name, 0, left, right)

            g.key("ctrl", "s")
            show("stored", "left base", 5, "Saved r2 durable.")
            g.key("ctrl", "s")
            show("unchanged", "left base", 5, "No local changes.")
            # The old editor put this into a shell prompt.
            g.type("x")
            show("after", "left xbase", 6, "^S Save  ^K Save As  ^R Load ^Q Quit")
            g.key("ctrl", "q")
            show("ask", "left xbase", 6, QUIT)
            g.key("esc")
            show("cancel", "left xbase", 6, "^S Save  ^K Save As  ^R Load ^Q Quit")
            g.key("ctrl", "q")
            g.type("y")
            show("changed", "left xybase", 7, "^S Save  ^K Save As  ^R Load ^Q Quit")
            throttle(g, 4)
            try:
                # Same owner throughout Save. These keys must survive even
                # when the shortcut and following text arrive together.
                g.burst("az", shortcut="s")
                show("queued", "left xyazbase", 9, BUSY)
                g.key("ctrl", "bracket_right")
                g.verify_pair("sibling", 1, left, right)
                g.key("ret")
                right.extend(["right", PROMPT])
                g.verify_pair("progress", 1, left, right)
                g.key("ctrl", "bracket_right")
                g.verify_pair("back", 0, left, right)
            finally:
                throttle(g, 0)
            show("later", "left xyazbase", 9, "Saved r3 durable. Unsaved edits.")
            g.key("ctrl", "k")
            left[-6:] = picker_rows("@projects/focus-copy.txt")
            g.verify_pair("choose", 0, left, right)
            g.type("@projects/editor-copy\n")
            left[-2:] = ["Save As > @projects/editor-copy"] + editor_rows(
                "left xyazbase", column=9, status="Copy r1 durable.")
            left[:] = left[-8:]
            g.verify_pair("copied", 0, left, right)
            g.type("b")
            g.key("ctrl", "q")
            show("quit-copy", "left xyazbbase", 10, QUIT)
            g.key("ctrl", "s")
            left[-6:] = ["saved revision 2 (durable)", PROMPT]
            g.verify_pair("quit", 0, left, right)
            g.type("echo new\n")
            left[-1] += "echo new"
            left.extend(["new", PROMPT])
            g.verify_pair("fresh", 0, left, right)
        disk = Volume(folder/"volume-0.img")
        disk.verify()
        for name, content, revision in ((SOURCE, "left xybase", 3), ("projects/editor-copy", "left xyazbbase", 2)):
            assert disk.read(name) == content.encode()
            assert disk.entries[disk.paths[name]][7] == revision
        with visit(folder, "editor-stay-cold") as g:
            g.submit("original", "read @"+SOURCE, "left xybase")
            g.submit("copy", "read @projects/editor-copy", "left xyazbbase")
        print("PASS continued typing, Save As target, sibling and cold revisions", flush=True)


def interrupted_quit():
    with workspace({}) as folder:
        with visit(folder, "editor-quit") as g:
            left, right = drafts(g, True)

            def show(name, text, col, status):
                left[-6:] = editor_rows(text, column=col, status=status)
                g.verify_pair(name, 0, left, right)

            for attempt, prefix in enumerate(("left ", "left x", "left xy"), 2):
                if attempt > 2:
                    g.type(prefix[-1])
                g.key("ctrl", "q")
                show(f"ask-{attempt}", prefix+"base", len(prefix), QUIT)
                throttle(g, 4)
                try:
                    g.key("ctrl", "s")
                    show(f"pending-{attempt}", prefix+"base", len(prefix), LEAVING)
                    if attempt == 2:
                        g.key("esc")
                        show("escape", prefix+"base", len(prefix), "Saving... Staying open.")
                    else:
                        g.type("z")
                        show(f"typed-{attempt}", prefix+"zbase", len(prefix)+1, BUSY)
                        if attempt == 3:
                            g.key("backspace")
                            show("undone", prefix+"base", len(prefix), BUSY)
                finally:
                    throttle(g, 0)
                if attempt < 4:
                    show(f"stayed-{attempt}", prefix+"base", len(prefix), f"Saved r{attempt} durable.")
            show("newer", "left xyzbase", 8, "Saved r4 durable. Unsaved edits.")
            g.key("ctrl", "q")
            show("discard", "left xyzbase", 8, QUIT)
            # A real change of reader must discard trailing text.
            g.burst("echo wrong\n", shortcut="q")
            left[-6:] = ["Closed without saving.", PROMPT]
            g.verify_pair("closed", 0, left, right)
        with visit(folder, "editor-quit-cold") as g:
            g.submit("kept", "read @"+SOURCE, "left xybase")
        print("PASS Escape, undone and later changes, discard and shell handoff", flush=True)


def refused_edit():
    with workspace({"limit": b"a"*255}) as folder:
        with visit(folder, "editor-limit") as g:
            g.edit("limit", "edit limit", "a"*255)
            g.type("b")
            text = "b"+"a"*255

            def show(name, status):
                g.lines[-6:] = editor_rows(text, column=1, status=status)
                g.verify(name)

            throttle(g, 4)
            try:
                g.save_and_quit()
                show("pending", LEAVING)
                g.type("z")
                show("refused", "Line full (256). Edit or split.")
            finally:
                throttle(g, 0)
            show("stayed", "Saved r2 durable.")
            # A rejected insertion prevented exit. No recoverable edits remain.
            g.key("ctrl", "c")
            g.lines = (g.lines + ["Command stopped. Check for changes.", PROMPT])[-8:]
            g.verify("no-draft")
        disk = Volume(folder/"volume-0.img")
        disk.verify()
        assert disk.read("home/limit") == text.encode()
        assert disk.entries[disk.paths["home/limit"]][7] == 2
        print("PASS refused edit cancels exit, clean snapshot releases draft", flush=True)


def earlier_warning(*, copy, timing):
    # A successful rescue cannot settle a failed flush on a different
    # publication. Compare a splice on an active draft with a fresh seed.
    with workspace({"note": b"old"}) as folder:
        before = Volume(folder/"volume-0.img")
        config = folder/"uncertain.conf"
        rules = '[set-state]\nevent = "write_aio"\nstate = "1"\nnew_state = "2"\n'
        for state in range(2, 5):
            rules += (f'[set-state]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                      f'new_state = "{state+1}"\n')
            if state in (3, 4):
                rules += (f'[inject-error]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                          'errno = "5"\nonce = "on"\nimmediately = "on"\n')
        config.write_text(rules)
        kind = "Copy" if copy else "Save"
        name = f"warning-{kind.lower()}-{timing}"
        with guest(folder, name, A, data=f"blkdebug:{config}:{before.path.name}") as (g, vm):
            def show(step, text, col, status):
                g.lines[-6:] = editor_rows(text, column=col, status=status)
                g.verify(step)

            def choose(step, path, status):
                g.key("ctrl", "k")
                g.lines[-6:] = picker_rows("note-copy")
                g.verify(step+"-picker")
                g.type(path+"\n")
                g.lines[-2:] = ["Save As > "+path] + editor_rows("my old", column=3, status=status)
                g.lines = g.lines[-8:]
                g.verify(step)

            g.edit("opened", "edit note", "old")
            g.type("my ")
            issue = kind+" unknown. ^S Check  ^K Save As"
            if copy:
                choose("unknown", "@home/first", issue)
            else:
                g.save_and_quit()
                show("unknown", "my old", 3, issue)

            if timing == "during":
                throttle(g, 4)
                try:
                    pending = "Saving copy... You can keep editing."
                    choose("rescue", "@home/copy", pending)
                    g.type("x")
                    show("typed", "my xold", 4, pending)
                finally:
                    throttle(g, 0)
                show("stored", "my xold", 4, "Copy r1 durable. Unsaved edits.")
                g.key("left")
                g.key("right")
            else:
                choose("rescue", "@home/copy", "Copy r1 durable.")
                if timing == "after":
                    g.type("x")
            if timing == "clean":
                g.key("ctrl", "c")
                g.lines = (g.lines + ["Command stopped. Check for changes.", PROMPT])[-8:]
                g.verify("released")
            else:
                warning = "Copy unknown. Check the new path." if copy else "Original save still uncertain."
                show("newer", "my xold", 4, warning)
                g.key("ctrl", "c")
                g.lines = (g.lines + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
                g.verify("stopped")
                g.type("edit\n")
                g.lines[-1] += "edit"
                prior = "Prior save unknown. ^S Save As"
                g.lines = g.lines[-2:] + editor_rows("my xold", column=4, status=prior)
                g.verify("restored-warning")
                g.key("left")
                show("still-unknown", "my xold", 3, prior)
                g.key("ctrl", "q")
                g.key("ctrl", "q")
                g.lines[-6:] = ["Closed. Check uncertain saves.", PROMPT]
                g.verify("discarded")
            # Neither a stopped clean editor nor explicit discard can
            # carry that warning into a different command's recovery.
            g.clear("clear")
            g.edit("separate", "edit @home/copy", "my old")
            g.type("z")
            show("other-edit", "zmy old", 1, "^S Save  ^K Save As  ^R Load ^Q Quit")
            g.key("ctrl", "c")
            g.lines = (g.lines + ["Command stopped. Check for changes.", DRAFT_NOTICE, PROMPT])[-8:]
            g.verify("separate-stop")
            g.type("edit\n")
            g.lines[-1] += "edit"
            g.lines = g.lines[-2:] + editor_rows("zmy old", column=1, status="Recovered. ^S Save As  ^Q Quit")
            g.verify("no-inheritance")
            g.key("ctrl", "q")
            g.key("ctrl", "q")
            g.lines[-6:] = ["Closed without saving.", PROMPT]
            g.verify("fresh")
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
        disk = Volume(before.path)
        disk.verify()
        assert disk.generation == before.generation+2
        expected = {"home/note": ("old", 1) if copy else ("my old", 2), "home/copy": ("my old", 1)}
        if copy:
            expected["home/first"] = "my old", 1
        with visit(folder, name+"-cold") as g:
            for path, (text, revision) in expected.items():
                assert disk.read(path) == text.encode()
                assert disk.entries[disk.paths[path]][7] == revision
                g.submit(path[5:], "read @"+path, text)
        print("PASS", name, "clean release, independent draft and cold revisions", flush=True)


def failed_rescue(*, saved):
    # After a successful Save, the next root can land without a reply.
    # Its writer is superseded by a rescue whose first flush then fails.
    # Returning to the old bytes cannot make the old receipt current.
    name = "failed-rescue-" + ("saved" if saved else "opened")
    with workspace({"note": b"old" if saved else b"xold"}) as folder:
        before = Volume(folder/"volume-0.img")
        config = folder/"barriers.conf"
        start = 5 if saved else 3
        rules = '[set-state]\nevent = "write_aio"\nstate = "1"\nnew_state = "2"\n'
        for state in range(2, start+3):
            rules += (f'[set-state]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                      f'new_state = "{state+1}"\n')
            if state >= start:
                rules += (f'[inject-error]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                          'errno = "5"\nonce = "on"\nimmediately = "on"\n')
        config.write_text(rules)
        with guest(folder, name, A, data=f"blkdebug:{config}:{before.path.name}") as (g, vm):
            g.edit("edit", "edit note", "old" if saved else "xold")
            if saved:
                g.type("x")
                g.key("ctrl", "s")
                g.lines[-6:] = editor_rows("xold", column=1, status="Saved r2 durable.")
                g.verify("first")
            else:
                g.key("right")
            g.type("y")
            g.save_and_quit()
            g.lines[-6:] = editor_rows("xyold", column=2, status="Save unknown. ^S Check  ^K Save As")
            g.verify("unknown", timeout=7)
            g.key("ctrl", "k")
            g.lines[-6:] = picker_rows("note-copy")
            g.verify("choose")
            g.type("@home/copy\n")
            g.lines[-2:] = ["Save As > @home/copy"] + editor_rows(
                "xyold", column=2, status="Copy not saved. ^K Save As.")
            g.lines = g.lines[-8:]
            g.verify("failed", timeout=7)
            g.key("backspace")
            g.lines[-6:] = editor_rows("xold", column=1, status="Save unknown. ^K Save As  ^R Load")
            g.verify("undo")
            g.key("ctrl", "q")
            g.lines[-6:] = ["Closed. Check uncertain saves.", PROMPT]
            g.verify("warning")
            g.type("shutdown\n")
            assert vm.wait(timeout=15) == 0
        disk = Volume(before.path)
        disk.verify()
        assert disk.generation == before.generation+1+int(saved)
        assert disk.read("home/note") == b"xyold" and "home/copy" not in disk.paths
        assert disk.entries[disk.paths["home/note"]][7] == 2+int(saved)
        with visit(folder, name+"-cold") as g:
            g.submit("original", "read note", "xyold")
        print("PASS", name, "current uncertainty, no retry and exact cold file", flush=True)


if __name__ == "__main__":
    assert __debug__
    select_profile(FUNCTIONAL)
    writing()
    interrupted_quit()
    refused_edit()
    for saved in (False, True):
        failed_rescue(saved=saved)
    for copy in (False, True):
        for timing in ("after", "during", "clean"):
            earlier_warning(copy=copy, timing=timing)
