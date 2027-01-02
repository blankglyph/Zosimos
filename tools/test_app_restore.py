"""Restore a previous installation on the ordinary paired kit without either installer."""
from hashlib import sha256
from itertools import groupby

from test_application import (CHECKING, FAILED, INSTALLED, RECOVERED, UPDATED, inventory,
                              review_lines, update_app, variant)
from test_grid import BANNER, PROMPT, editor_rows, publication_medium
from test_input_selection import SOURCE, drafts
from test_registration_versions import DISK, HELLO, NOTE, digest, visit
from test_window_app import BUILD, FUNCTIONAL, select_profile, workspace
from volume import DATA, PAGE, Volume, append

RESTORED = "Restored. Previous build kept."
QUESTION = "Restore? Type yes + Enter or Esc> "
CONFLICT = "Changed. Check apps before retrying."


def identities(before, after, revision):
    lines = review_lines(before, after, revision)[:6]
    lines[0] = lines[0].replace("Old ", "Now ", 1)
    lines[3] = lines[3].replace("New ", "Next ", 1)
    return lines + [f"Revision {revision}", "Space to review access, Esc to cancel"]


def permissions(lines, state="Neither", *, window=False):
    request = "window v1, edit selected file" if window else "os.output only"
    details = ["Now " + request, "Next " + request, "Next launch compatible with this OS.",
               "Running when checked  " + state, "Open instances keep their build."]
    if window:
        details += ["Older systems may block app changes", "or all disk writes. Keep this OS."]
    return (lines + details + [QUESTION])[-8:]


def ask(g, name, command, before, after, revision):
    g.type(command + "\n")
    g.lines = identities(before, after, revision)
    g.verify(name + "-identities")
    g.key("spc")
    g.lines = permissions(g.lines)
    g.verify(name + "-access")


def answer(g, name, *result, cancel=False):
    if cancel:
        g.key("esc")
    else:
        g.type("yes\n")
        g.lines[-1] += "yes"
    g.lines = (g.lines + [*result, PROMPT])[-8:]
    g.verify(name)


def setup(folder, one, two, label):
    with visit(folder, "restore-setup-" + label) as g:
        g.submit("first", "install one", CHECKING, INSTALLED)
        g.submit("missing", "apps --restore early", "no previous build kept",
                 "Use install with a verified package.")
        update_app(g, "second", "install two", one, two, 1, UPDATED)
        g.submit("new-work", "write @projects/proof latest", "saved revision 1 (durable)")
        g.submit("drop-one", "remove one")
        g.submit("drop-two", "remove two")
        g.submit("prune", "apps --prune", "Unused builds removed 0")
    return check(folder, two, one, 2)


def check(folder, active, fallback, revision, old=None):
    v = Volume(folder / DISK)
    v.verify()
    assert v.read(NOTE) == b"latest" and "home/one" not in v.paths and "home/two" not in v.paths
    r = v.read_registrations()[active[16:32]]
    assert r.revision == revision and r.digest == sha256(active).digest() and r.previous == sha256(fallback).digest()
    assert v._read(r.active) == active and v._read(r.rollback) == fallback
    if old:
        assert (r.oid, r.installation, r.active, r.rollback) == (old.oid, old.installation, old.rollback, old.active)
        assert r.token != old.token and r.revision == old.revision + 1
    print("Restore", v.identity, v.generation, r.installation.hex(), r.oid, r.revision, r.token,
          r.active, r.digest.hex(), r.rollback, r.previous.hex(), flush=True)
    return v, r


def interruption(one, two):
    with workspace(dict(one=one, two=two)) as folder:
        v, old = setup(folder, one, two, "interruption")
        before = digest(v.path)
        cmd = "apps --restore later"
        with visit(folder, "restore-cancel") as g:
            ask(g, "cancel", cmd, two, one, 2)
            answer(g, "cancelled", "Update cancelled.", cancel=True)
            g.submit("still", "later", HELLO)
            # A directory lookup uses the same binding service as restore.
            # Check both the persistent and temporary providers after release.
            g.submit("cd", "cd @projects")
            g.submit("where", "pwd", "@projects")
            g.submit("relative", "read proof", "latest")
            g.submit("ram", "cd @temporary")
            g.submit("there", "pwd", "@temporary")
        assert digest(v.path) == before
        with visit(folder, "restore-interrupted", interrupt=True) as g:
            ask(g, "interrupted", cmd, two, one, 2)
        assert digest(v.path) == before
        with visit(folder, "restore-root", data=publication_medium(folder, v, False)) as g:
            ask(g, "refuse", cmd, two, one, 2)
            answer(g, "refused", "Install not applied. Check apps.", FAILED)
            g.submit("still", "later", HELLO)
            g.submit("document", "read @projects/proof", "latest")
        kept, same = check(folder, two, one, 2)
        assert old == same and v.generation == kept.generation
        with visit(folder, "restore-flush", data=publication_medium(folder, kept, True)) as g:
            ask(g, "restore", cmd, two, one, 2)
            answer(g, "confirmed", RECOVERED, RESTORED)
            g.submit("restored", "early", HELLO)
        changed, new = check(folder, one, two, 3, old)
        assert changed.generation == v.generation + 1
        with visit(folder, "restore-reverse") as g:
            g.submit("cold", "early", HELLO)
            g.submit("check", "apps", *inventory(one, 3, "early"))
            ask(g, "reverse", f"apps --restore-id {old.oid}", one, two, 3)
            answer(g, "reversed", RESTORED)
            g.submit("prune", "apps --prune", "Unused builds removed 0")
        back, _ = check(folder, two, one, 4, new)
        assert back.generation == changed.generation + 1
        with visit(folder, "restore-cold") as g:
            g.submit("cold", "later", HELLO)
            g.submit("check", "apps", *inventory(two, 4, "later"))
            g.submit("document", "read @projects/proof", "latest")
        print("PASS offline restore, cancelled and interrupted review, root failure, lost acknowledgement and reversal")


def full(one, two):
    with workspace(dict(one=one, two=two)) as folder:
        v, r = setup(folder, one, two, "full")
        lengths = [len(list(group)) for occupied, group in groupby(range(DATA, v.blocks), key=v.used.__contains__)
                   if not occupied]
        for i, n in enumerate(lengths):
            v = append(v, "home/pad" + str(i), bytes(n * PAGE))
        assert len(v.used) == v.blocks
        before = digest(v.path)
        with visit(folder, "restore-full") as g:
            ask(g, "restore", "apps --restore later", two, one, 2)
            answer(g, "full", "No space. Check storage or apps --prune.", FAILED)
            g.submit("survives", "later", HELLO)
            g.submit("document", "read @projects/proof", "latest")
        assert digest(v.path) == before and check(folder, two, one, 2)[1] == r
        print("PASS no metadata space, both builds and latest work unchanged")


def race(one, two):
    third = variant(one, "third")
    rival = variant(one, "later", new_product=True)
    with workspace(dict(one=one, two=two, three=third, rival=rival)) as folder:
        v, old = setup(folder, one, two, "race")
        with visit(folder, "restore-race") as g:
            g.type("apps --restore later")
            g.burst("\n yes\n")
            g.lines = identities(two, one, 2)
            g.verify("fresh-first-page")
            g.burst(" yes\n")
            g.lines = permissions(g.lines)
            g.verify("fresh-answer")
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)
            g.type("install three\n")
            right = review_lines(two, third, 2)
            g.verify_pair("competing", 1, left, right)
            g.type("yes\n")
            right[-1] += "yes"
            g.verify_pair("winner", 1, left, (right + [UPDATED, PROMPT])[-8:])
            g.key("ctrl", "w")
            g.centered("back", left, True)
            answer(g, "stale", CONFLICT, FAILED)
            g.submit("active", "third", HELLO)
            g.submit("check", "apps", *inventory(third, 3, "third"))
            g.submit("rival", "install rival", CHECKING, INSTALLED)
            g.submit("conflict", "apps --restore third", CHECKING, "Command in use. Choose another name.", FAILED)
            g.submit("unrelated", "later", HELLO)
            g.submit("document", "read @projects/proof", "latest")
        current, r = check(folder, third, two, 3)
        assert r.oid == old.oid and r.installation == old.installation and r.rollback == old.active
        assert r.token != old.token and current.identity == v.identity
        print("PASS fresh prompts, two-terminal replacement wins, stale approval and command conflict refused")


def unresolved(one, two):
    # Publication reaches the new root. Both its final flush and the
    # separate attempt to confirm it fail. Never turn cache visibility
    # into a successful receipt or automatically toggle back.
    with workspace(dict(one=one, two=two)) as folder:
        v, old = setup(folder, one, two, "unresolved")
        config = folder / "uncertain.conf"
        rules = '[set-state]\nevent = "write_aio"\nstate = "1"\nnew_state = "2"\n'
        for state in range(2, 5):
            rules += (f'[set-state]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                      f'new_state = "{state+1}"\n')
            if state in (3, 4):
                rules += (f'[inject-error]\nevent = "flush_to_disk"\nstate = "{state}"\n'
                          'errno = "5"\nonce = "on"\nimmediately = "on"\n')
        config.write_text(rules)
        with visit(folder, "restore-unknown", data=f"blkdebug:{config}:{v.path}", interrupt=True) as g:
            ask(g, "ask", "apps --restore later", two, one, 2)
            answer(g, "uncertain", "Install uncertain. Check apps before retry.", FAILED)
        changed, _ = check(folder, one, two, 3, old)
        assert changed.generation == v.generation + 1
        with visit(folder, "restore-observe") as g:
            g.submit("check", "apps", *inventory(one, 3, "early"))
            g.submit("new", "early", HELLO)
            g.submit("document", "read @projects/proof", "latest")
        print("PASS both flushes failed, no false success or replay, exact cold state")


def editing(one, two):
    with workspace(dict(one=one, two=two)) as folder:
        _, old = setup(folder, one, two, "editing")
        with visit(folder, "restore-edit") as g:
            left, right = drafts(g, True)
            g.key("ctrl", "bracket_right")
            g.verify_pair("sibling", 1, left, right)
            g.type("\n")
            right.extend(["right", PROMPT])
            g.verify_pair("progress", 1, left, right)
            g.type("apps --restore later\n")
            right = identities(two, one, 2)
            g.verify_pair("review", 1, left, right)
            g.key("spc")
            right = permissions(right)
            g.verify_pair("access", 1, left, right)
            g.type("yes\n")
            right[-1] += "yes"
            right = (right + [RESTORED, PROMPT])[-8:]
            g.verify_pair("still-dirty", 1, left, right)
            g.key("ctrl", "bracket_right")
            g.verify_pair("return", 0, left, right)
            g.type("new ")
            left[-6:] = editor_rows("left new base", column=9)
            g.verify_pair("later", 0, left, right)
            g.save_and_quit()
            left[-6:] = ["saved revision 2 (durable)", PROMPT]
            g.verify_pair("saved", 0, left, right)
        after, _ = check(folder, one, two, 3, old)
        assert after.read(SOURCE) == b"left new base"
        with visit(folder, "restore-edit-cold") as g:
            g.submit("file", f"read @{SOURCE}", "left new base")
            g.submit("new", "early", HELLO)
        print("PASS simultaneous terminal draft retained, later edit saved and reopened")


if __name__ == "__main__":
    assert __debug__
    select_profile(FUNCTIONAL)
    pkg = (BUILD / "mvp-paired/greet.pkg").read_bytes()
    first, second = variant(pkg, "early"), variant(pkg, "later")
    interruption(first, second)
    unresolved(first, second)
    editing(first, second)
    race(first, second)
    full(first, second)
