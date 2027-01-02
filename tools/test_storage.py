"""Disposable guest and offline storage tests."""
from hashlib import sha256
from pathlib import Path
import os
import subprocess
import sys
import tempfile
import json
import struct
import time
from unittest.mock import patch

import pairing
from fixture_io import write_image
from test import boot, BUILD, make_image
from sparse_disk import CLUSTER, SparseDisk
from volume import BANK, DATA, ENTRY, PAGE, SECOND, Volume, append, check, create, digest
from storage import APPS, encode_drive, encode_mounts, provision, prepare, disk_path, import_tree, export_tree, place


def expect_error(function):
    try:
        function()
    except ValueError:
        return
    raise AssertionError("expected operation to fail")


def metadata_recovery(base):
    disk = base/"protected.img"
    create(disk, blocks=64)
    for key in ("home/one", "home/two"):
        v = append(Volume(disk), key, b"preserved")
        clean = disk.read_bytes()
        slot = v.generation % 2
        first = 2+slot*BANK

        def damage(*blocks):
            image = bytearray(clean)
            for block in blocks:
                image[block*PAGE+64] ^= 1
            disk.write_bytes(image)

        for block in [slot, SECOND+slot, *range(first, first+BANK)]:
            damage(block)
            copy = Volume(disk)
            assert copy.generation == v.generation and copy.index == v.index
            copy.verify()
        for blocks in [(slot, SECOND+slot), (first, first+1), (first, slot)]:
            damage(*blocks)
            expect_error(lambda: Volume(disk))
        # Valid per-page checksums cannot justify a mismatching bank digest
        # or two valid roots that disagree about the next object ID.
        for roots, offset in [([slot, SECOND+slot], 40), ([slot], 24)]:
            image = bytearray(clean)
            for block in roots:
                start = block*PAGE
                image[start+offset] ^= 1
                end = start+PAGE-8
                struct.pack_into("<Q", image, end, digest(image[start:end]))
            disk.write_bytes(image)
            expect_error(lambda: Volume(disk))
        # A later host import must retain the reconstructed index.
        damage(first)
    assert append(Volume(disk), "home/third", b"ok").read("home/two") == b"preserved"


def editor_capacity(s):
    def send(data):
        s.process.stdin.write(data)
        s.process.stdin.flush()

    send(b"edit limit\r")
    s.expect("^S Save  ^K Save As  ^R Load ^Q Quit\r\n1> ")
    line = "a"*256
    send(line.encode() + b"xabc")
    s.expect("Line full (256). Edit or split.\r\n1> " + line)
    send(b"\r")
    s.expect("\r\n2> ")
    for i in range(3, 17):
        send(line.encode() + b"\r")
        s.expect(line + f"\r\n{i}> ")
    # 15 lines plus CRLF leave 226 bytes. Saving adds no terminator.
    send(b"b"*226 + b"x")
    s.expect("Draft full (4096). Shorten text.\r\n16> " + "b"*226)
    send(b"\x08z\x11\x13")
    s.expect("saved revision 1 (volatile)\r\nzosimos> ")
    s.command("read limit", (line + "\r\n")*15 + "b"*225 + "z\r\n")
    s.command("remove limit", "")


def editor_save_as(s):
    def send(data):
        s.process.stdin.write(data)
        s.process.stdin.flush()

    send(b"edit new.txt\r")
    s.expect("1> ")
    send(b"mine\x0b")
    s.expect("> new-copy.txt")
    send(b"\x1b")
    s.expect("Save As cancelled. Draft kept.\r\n1> mine")
    send(b"\x0b")
    s.expect("> new-copy.txt")
    send(b"\r")
    s.expect("Copy r1 volatile.\r\n1> mine")
    send(b"more\x13")
    s.expect("Saved r2 volatile.\r\n1> minemore")
    send(b"\x13")
    s.expect("No local changes.\r\n1> minemore")
    send(b"x\x11")
    s.expect("^S Save & quit ^Q Discard Esc Cancel\r\n1> minemorex")
    send(b"\x1b")
    s.expect("\r\n1> minemorex")
    send(b"\x11y\x11")
    s.expect("^S Save & quit ^Q Discard Esc Cancel\r\n1> minemorexy")
    send(b"\x11")
    s.expect("Closed without saving.\r\nzosimos> ")
    s.command("read new-copy.txt", "minemore\r\n")
    s.command("read new.txt", "not found\r\nCheck names with ls or collections.\r\n")
    s.command("remove new-copy.txt", "")


def serial_handoffs():
    """Each write is a synthetic UART burst. Only a fresh prompt may start the next interaction."""
    from test_display import configure_q35

    for profile in ("pc", "q35"):
        with patch.dict(os.environ):
            if profile == "q35":
                configure_q35(serial="stdio", cpus=1)
            print("Serial handoff", profile, os.environ["QEMU_FLAGS"], flush=True)
            with boot("serial-handoff-"+profile, BUILD/"zosimos.img") as s:
                def send(data):
                    s.process.stdin.write(data)
                    s.process.stdin.flush()

                s.prompt()
                s.command("write note base", "saved revision 1 (volatile)\r\n")
                for i in range(30):
                    send(b"edit note\r")
                    s.expect("1> |base")
                    send(b"\x0bwrong")
                    s.expect("> note-copy")
                    send(b"\x1bwrongtext")
                    # An old destination suffix must neither choose a new
                    # name nor become text in the resumed editor.
                    assert s.expect("Save As cancelled. Draft kept.\r\n1> |base") == b"\r\n"
                    send(b"\x11echo wrong\r")
                    assert s.expect("Closed without saving.\r\nzosimos> ") == b"\r\n"
                    s.command("echo fresh", "fresh\r\n")
                s.command("read note", "base\r\n")
                for i in range(8):
                    send(b"edit next\r")
                    s.expect("1> ")
                    # Save retains its reader, including the next typed
                    # character regardless of completion order.
                    send(b"a\x13b")
                    s.expect("Saved r1 volatile.")
                    s.expect("1> ab")
                    send(b"\x13")
                    s.expect("Saved r2 volatile.\r\n1> ab")
                    send(b"\x11echo wrong\r")
                    s.expect("saved revision 2 (volatile)\r\nzosimos> ")
                    s.command("echo fresh", "fresh\r\n")
                    s.command("read next", "ab\r\n")
                    s.command("remove next", "")
                print("PASS", profile, "30 picker and clean returns, 8 saved returns and same-reader typing", flush=True)


def ram():
    with boot("ram-fs", BUILD/"zosimos.img") as s:
        s.prompt()
        s.command("help move", "move source destination\r\nOn one volume, move the same document.\r\n"
                  "Across volumes, copy and keep the source.\r\nRename folders within their parent only.\r\n")
        editor_capacity(s)
        editor_save_as(s)
        # Reach 32 levels with 32 handle slots and 24 provider sessions.
        # Renaming an ancestor can also push the display above 1 KiB.
        component = "d"*30
        for _ in range(32):
            s.command("mkdir " + component, "")
            s.command("cd " + component, "")
        s.command("pwd", "@home" + ("/"+component)*32 + "\r\n")
        s.command("move @home/" + component + " @home/" + "r"*63, "")
        s.command("pwd", "Path too long. Shorten it or use bind.\r\n")
        s.command("write leaf safe", "saved revision 1 (volatile)\r\n")
        s.command("workspace .", "Zosimos v0.1\r\n")
        s.command("pwd", "@project\r\n")
        s.command("cd ..", "At collection root. Use collections.\r\n")
        s.command("read leaf", "safe\r\n")
        s.command("exit", "")
        s.command("cd " + "/".join([".."]*32), "")
        s.command("pwd", "@home\r\n")
        for _ in range(36):
            s.command("cd @home/" + "r"*63 + "/absent", "not found\r\nCheck names with ls or collections.\r\n")
        s.command("pwd", "@home\r\n")
        s.command("cd @projects", "")
        s.command("cd ..", "At collection root. Use collections.\r\n")
        s.command("mkdir Zosimos", "")
        s.command("copy Zosimos Zosimos/self", "Choose a destination outside the source.\r\n")
        s.command("cd Zosimos", "")
        s.command("pwd", "@projects/Zosimos\r\n")
        s.command('write README.md "hello world"', "saved revision 1 (volatile)\r\n")
        s.command("ls", "README.md\r\n")
        s.command("copy README.md @temporary/other", "")
        s.command("read @temporary/other", "hello world\r\n")
        s.command("move README.md @temporary/cross", "copy verified, source retained until explicit remove\r\n")
        s.command("read @temporary/cross", "hello world\r\n")
        s.command("move README.md @documents/", "")
        s.command("read README.md", "not found\r\nCheck names with ls or collections.\r\n")
        s.command("read @documents/README.md", "hello world\r\n")
        s.command("copy @documents/README.md README.md", "")
        s.command("move README.md @documents/", "already exists\r\nChoose an unused name.\r\n")
        s.command("move README.md note", "")
        s.command("read README.md", "not found\r\nCheck names with ls or collections.\r\n")
        s.process.stdin.write(b"edit note\r")
        s.process.stdin.flush()
        s.expect("1> |hello world")
        s.process.stdin.write(b"\x04"*11 + b"new line\r\x11\x13")
        s.process.stdin.flush()
        s.expect("saved revision 2 (volatile)\r\nzosimos> ")
        s.command("read note", "new line\r\n\r\n")
        s.command("bind @repo @projects/Zosimos", "")
        s.command("read @repo/note", "new line\r\n\r\n")
        s.command("move note @repo/renamed", "")
        s.command("move @repo/renamed note", "")
        s.command("copy @projects/Zosimos @repo/self", "Choose a destination outside the source.\r\n")
        s.command("mkdir child", "")
        s.command("cd @repo/child", "")
        s.command("cd ../..", "At collection root. Use collections.\r\n")
        s.command("pwd", "@repo/child\r\n")
        s.command("cd ..", "")
        s.command("pwd", "@repo\r\n")
        s.command("workspace @repo", "Zosimos v0.1\r\n")
        s.command("pwd", "@project\r\n")
        s.command("read @project/note", "new line\r\n\r\n")
        s.command("ls @projects", "not found\r\nCheck names with ls or collections.\r\n")
        s.command("cd child", "")
        s.command("pwd", "@project/child\r\n")
        s.command("cd ..", "")
        s.command("cd ..", "At collection root. Use collections.\r\n")
        s.command("exit", "")
        s.command("workspace @documents", "Zosimos v0.1\r\n")
        s.command("read @project/README.md", "hello world\r\n")
        s.command("ls @repo", "not found\r\nCheck names with ls or collections.\r\n")
        s.command("exit", "")
        s.command("workspace @repo @documents @downloads @temporary", "Zosimos v0.1\r\n")
        s.command("read @source/README.md", "hello world\r\n")
        s.command("write @source/README.md wrong", "access denied\r\nCheck access or choose another path.\r\n")
        s.command("mkdir @source/denied", "access denied\r\nCheck access or choose another path.\r\n")
        s.command("copy @source/README.md @output/artifact", "")
        s.command("read @output/artifact", "hello world\r\n")
        denied = "access denied\r\nCheck access or choose another path.\r\n"
        s.command("move @source/README.md @output/forbidden", denied)
        s.command("move note @source/forbidden", denied)
        s.command("move note @output/transferred", "")
        s.command("read note", "not found\r\nCheck names with ls or collections.\r\n")
        s.command("read @output/transferred", "new line\r\n\r\n")
        s.command("move @output/transferred @project/note", "")
        s.command("ls @archive", "not found\r\nCheck names with ls or collections.\r\n")
        s.command("exit", "")
        s.command("workspace @repo @repo @downloads @temporary", "Zosimos v0.1\r\n")
        s.command("move note @source/renamed", denied)
        s.command("cd @source/child", "")
        s.command("write ../note bad", denied)
        s.command("cd ..", "")
        s.command("move note @project/renamed", denied)
        s.command("read note", "new line\r\n\r\n")
        s.command("exit", "")
        s.command("remove child", "")
        s.command("remove note", "")
        s.command("ls", "")
        for _ in range(40):
            s.command("read missing", "not found\r\nCheck names with ls or collections.\r\n")


def lost_directory(folder):
    image = folder / "directory-restart.img"
    make_image(image, dict(init="init", console="console", filesystem="test-filesystem",
                           shell="shell", files="files"))
    with boot("directory-restart", image) as s:
        s.prompt()
        s.command("mkdir @temporary/work", "")
        s.command("cd @temporary/work", "")
        lost = "Directory or provider unavailable.\r\nUse collections, then cd @name.\r\n"
        s.command("read #fault", lost)
        # Even the RAM volume and object numbers repeat after restart.
        s.command("mkdir @temporary/work", "")
        s.command("pwd", lost)
        s.command("cd ..", lost)
        s.command("write wrong data", lost)
        s.command("cd @temporary/work", "")
        s.command("ls", "")
        s.command("write right ok", "saved revision 1 (volatile)\r\n")
        s.command("read right", "ok\r\n")


def exercise(folder, profiles, name, large=False):
    folder.mkdir()
    state = provision(folder, profiles)
    image = folder/"boot.img"
    volumes = {d["id"]: disk_path(folder,d) for d in state["disks"]}
    work = volumes[state["bindings"]["projects"]]
    archive = volumes[state["bindings"]["archive"]]
    pattern = bytes(range(256))*33 + b"\x00"
    if profiles == ["virtio"]:
        append(Volume(work), "projects/pattern.bin", pattern)
    if large:
        source = append(Volume(work), "projects/Zosimos")
        source = import_tree(source, Path("kernel"), "projects/Zosimos/kernel")
        source = import_tree(source, Path("shared/storage"), "projects/Zosimos/protocol")
        source = import_tree(source, Path("README.md"), "projects/Zosimos/README.md")
        binary = bytes(range(256))*8193
        source = append(source, "projects/Zosimos/boot.bin", binary)
    flags = prepare(folder, state, image)
    digest = sha256(image.read_bytes()).digest()
    with boot(name+"-write", image, flags) as s:
        s.prompt()
        s.process.stdin.write(b"storage\r")
        s.process.stdin.flush()
        listing = s.expect("zosimos> ")
        check(f"volume {state['bindings']['projects']} free ".encode() in listing and
              b"@temporary volatile RAM" in listing, "bad volume diagnostics")
        s.command('write @documents/note "first save"', "saved revision 1 (durable)\r\n")
        s.command('write @documents/note "next save"', "saved revision 2 (durable)\r\n")
        s.command("write @archive/B sibling", "saved revision 1 (durable)\r\n")
        s.command("write @temporary/test volatile", "saved revision 1 (volatile)\r\n")
        if profiles == ["virtio"]:
            s.command("copy @projects/pattern.bin @documents/saved.bin", "")
        if large:
            s.command("cd @projects/Zosimos", "")
            s.command('write README.md "edited in Zosimos"', "saved revision 2 (durable)\r\n")
            started = time.monotonic()
            s.process.stdin.write(b"copy @projects/Zosimos @archive/clone\r")
            s.process.stdin.flush()
            check(s.expect("zosimos> ",120)==b"copy @projects/Zosimos @archive/clone\r\n","copy failed")
            print(f"Guest tree copy took {time.monotonic()-started:.2f}s", flush=True)
        s.process.kill()
    check(sha256(image.read_bytes()).digest()==digest, "boot image altered")
    for d in volumes.values():
        Volume(d).verify()
    check(Volume(work).read("documents/note")==b"next save","bad work data")
    check(Volume(archive).read("archive/B")==b"sibling","bad bulk data")
    if large:
        check(Volume(archive).read("archive/clone/boot.bin")==binary,"binary mismatch")
        check(Volume(archive).read("archive/clone/kernel/task.odin")==Path("kernel/task.odin").read_bytes(),"source mismatch")
        exported = folder / "export"
        export_tree(Volume(archive), "archive/clone", exported)
        for root, dest in (("kernel", "kernel"), ("shared/storage", "protocol")):
            for f in Path(root).iterdir():
                check((exported/dest/f.name).read_bytes() == f.read_bytes(), "tree mismatch")
        check((exported/"README.md").read_bytes() == b"edited in Zosimos", "edit mismatch")
        check((exported/"boot.bin").read_bytes() == binary, "export mismatch")
    state["disks"].reverse()
    state["work"].reverse()
    state["bulk"].reverse()
    existing = state["bindings"].copy()
    place(state)
    check(state["bindings"] == existing, "preferences redirected an existing binding")
    flags = prepare(folder, state, image)
    with boot(name+"-reopen", image, flags) as s:
        s.prompt()
        s.command("read @documents/note", "next save\r\n")
        s.command("read @archive/B", "sibling\r\n")
        s.command("read @temporary/test", "not found\r\nCheck names with ls or collections.\r\n")
    if profiles == ["virtio"]:
        v = Volume(work)
        check(v.read("documents/saved.bin") == pattern, "virtio binary mismatch")
        start=v.entries[v.paths["documents/note"]][3]
        with work.open("r+b") as f:
            f.seek(start*4096)
            f.write(b"!")
        with boot("damaged",image,flags) as s:
            s.prompt()
            s.command("read @documents/note","damaged volume\r\nStop writes and check the volume offline.\r\n")
            s.command("read @archive/B","sibling\r\n")
            s.command("write @archive/B changed","access denied\r\nCheck access or choose another path.\r\n")
    if large:
        target=Volume(archive).identity
        # These guests ran without the launcher, which would have recorded how the disks were left.
        pairing.publish(folder/"mounts.json",state)
        pairing.pair(folder,state)
        before=work.read_bytes()
        for said in ("Moved @projects","Nothing was changed."):
            done=subprocess.run([sys.executable,"tools/storage.py","--folder",folder,"migrate","@projects",str(target)],
                                capture_output=True,text=True)
            check(done.returncode==0 and said in done.stdout,done.stdout+done.stderr)
        state=json.loads((folder/"mounts.json").read_text())
        archive=folder/next(d["name"] for d in state["disks"] if d["id"]==target)
        check(work.read_bytes()==before,"source altered")
        check(Volume(work).read("projects/Zosimos/boot.bin")==binary,"source altered")
        flags=prepare(folder,state,image)
        with boot("migrated", image, flags) as s:
            s.prompt()
            s.command("ls @projects/Zosimos", "README.md\r\nboot.bin\r\nkernel/\r\nprotocol/\r\n")
            s.command("read @projects/Zosimos/README.md", "edited in Zosimos\r\n")
        archive.rename(archive.with_suffix(".offline"))
        flags=prepare(folder,state,image)
        with boot("missing-volume",image,flags) as s:
            s.prompt()
            s.command("read @documents/note","next save\r\n")
            s.command("ls @projects","provider unavailable\r\nCheck available volumes with storage.\r\n")


def bounded_disk(base, name, profile, *, native_4k=False):
    """Exercise a data range on a disposable disk. The boot image stays separate."""
    folder = base/name
    folder.mkdir()
    state = provision(folder, [profile])
    image, path = folder/"boot.img", folder/"volume-0.img"
    flags = prepare(folder, state, image)
    if native_4k:
        flags[-1] += ",logical_block_size=4096,physical_block_size=4096"
    volume = Volume(path)
    prefix, suffix = bytes([0x53])*3*PAGE, bytes([0x97])*5*PAGE
    write_image(path, prefix + path.read_bytes() + suffix)
    ids, bindings = [volume.identity, 0, 0], [volume.identity]*5
    drives = [encode_drive(state["disks"][0]["serial"])]
    medium = volume.blocks + 8
    region = (medium, 3, volume.blocks, 3)
    packet = encode_mounts(ids, bindings, [region, (0,)*4, (0,)*4], drives)
    programs = dict(APPS, filesystem="range-filesystem")
    if profile == "virtio":
        programs["block"] = "test-block"  # Recover a lost read on the nonzero range.
    make_image(image, programs, mounts=packet)
    original = sha256(image.read_bytes()).digest()
    with boot(name, image, flags) as serial:
        serial.prompt()
        serial.command("write @documents/note bounded", "saved revision 1 (durable)\r\n")
        serial.command("read @documents/note", "bounded\r\n")
    check(sha256(image.read_bytes()).digest() == original, "boot image changed")
    raw = path.read_bytes()
    check(len(raw) == medium*PAGE and raw.startswith(prefix) and raw.endswith(suffix),
          "write escaped the approved range")
    body = raw[len(prefix):-len(suffix)]
    check(body[-PAGE:] == b"\xab" + bytes(PAGE-2) + b"\xcd", "wrong final block")
    copy = folder/"inside.img"
    write_image(copy, body)
    saved = Volume(copy)
    saved.verify()
    check(saved.read("documents/note") == b"bounded", "bounded save missing")

    if profile == "virtio":
        for fault, grant in (("capacity", (medium+1, 3, volume.blocks, 3)),
                             ("overrun", (medium, 9, volume.blocks, 3)),
                             ("stale", region)):
            packet = encode_mounts(ids, bindings, [grant, (0,)*4, (0,)*4], drives)
            build = dict(APPS, init="stale-grant-init") if fault == "stale" else APPS
            make_image(image, build, mounts=packet)
            with boot("range-"+fault, image, flags) as serial:
                serial.prompt()
                serial.command("ls @documents", "provider unavailable\r\nCheck available volumes with storage.\r\n")
                serial.command("write @temporary/ok live", "saved revision 1 (volatile)\r\n")
            check(raw == path.read_bytes(), "invalid grant changed the device")

        readonly = (medium, 3, volume.blocks, 1)
        packet = encode_mounts(ids, bindings, [readonly, (0,)*4, (0,)*4], drives)
        make_image(image, dict(APPS, filesystem="range-filesystem"), mounts=packet)
        with boot("range-readonly", image, flags) as serial:
            serial.prompt()
            serial.process.stdin.write(b"storage\r")
            serial.process.stdin.flush()
            status = serial.expect("zosimos> ")
            check(any(b"@documents" in line and b" read-only" in line for line in status.splitlines()), status)
            serial.command("read @documents/note", "bounded\r\n")
            serial.command("write @documents/note denied", "access denied\r\nCheck access or choose another path.\r\n")
            serial.command("read @documents/note", "bounded\r\n")
        check(raw == path.read_bytes(), "read-only medium changed")


def far_disk(base, name, profile, boundary, options=""):
    """Save across a sector address that no longer fits in 32 bits.

    A truncated address would land at the start of the medium. Fill that
    area and both neighbors, and allow no other part of the medium to exist.
    """
    folder = base/name
    folder.mkdir()
    state = provision(folder, [profile])
    image, path = folder/"boot.img", folder/"volume-0.img"
    pattern = bytes(range(256))*48  # three whole blocks
    volume = append(Volume(path), "projects/pattern.bin", pattern)
    flags = prepare(folder, state, image)
    flags[1] = flags[1].replace("format=raw", "format=qcow2").replace(str(path), str(folder/"far.img"))
    flags[-1] += options
    # The guest's copy takes the next three blocks. Put the boundary inside it.
    first = boundary-DATA-4
    start = first*PAGE//CLUSTER*CLUSTER
    end = -(-(first+volume.blocks)*PAGE//CLUSTER)*CLUSTER
    before, after = first*PAGE-start, end-(first+volume.blocks)*PAGE
    disk = SparseDisk(folder/"far.img", end+CLUSTER)
    disk.fill(0, b"\x53"*CLUSTER)
    disk.fill(start, b"\x97"*before + path.read_bytes() + b"\x61"*after)
    expected = {0, *range(start//CLUSTER, end//CLUSTER)}
    check(set(disk.clusters()) == expected, "bad test medium")
    region = (disk.size//PAGE, first, volume.blocks, 3)
    packet = encode_mounts([volume.identity, 0, 0], [volume.identity]*5, [region, (0,)*4, (0,)*4],
                           [encode_drive(state["disks"][0]["serial"])])
    make_image(image, dict(APPS, filesystem="range-filesystem"), mounts=packet)
    with boot(name, image, flags) as serial:
        serial.prompt()
        serial.command("copy @projects/pattern.bin @documents/copy.bin", "")
        serial.command("write @documents/note beyond", "saved revision 1 (durable)\r\n")
        serial.command("read @documents/note", "beyond\r\n")
    check(set(disk.clusters()) == expected, "write outside the filled areas")
    check(disk.read(0, CLUSTER) == b"\x53"*CLUSTER, "write at the truncated address")
    raw = disk.read(start, end-start)
    check(raw[:before] == b"\x97"*before and raw[len(raw)-after:] == b"\x61"*after, "write escaped the approved range")
    copy = folder/"inside.img"
    write_image(copy, raw[before:len(raw)-after])
    saved = Volume(copy)
    saved.verify()
    check(saved.entries[saved.paths["documents/copy.bin"]][3] == DATA+3, "copy does not cross the boundary")
    check(saved.read("documents/copy.bin") == pattern and saved.read("documents/note") == b"beyond",
          "far contents differ")


if __name__ == "__main__":
    ram()
    serial_handoffs()
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        base=Path(tmp)
        metadata_recovery(base)
        lost_directory(base)
        policy = base/"policy"
        policy.mkdir()
        pinned = provision(policy, ["ssd", "hdd"], {"pin": {"work": 1}})
        check(pinned["bindings"]["projects"] == pinned["disks"][1]["id"], "pin ignored")
        pinned["disks"][1]["full"] = True
        del pinned["bindings"]["projects"]
        expect_error(lambda: place(pinned))
        pinned["pin"].clear()
        place(pinned)
        check(pinned["bindings"]["projects"] == pinned["disks"][0]["id"], "full disk selected")
        expect_error(lambda: provision(policy, ["virtio"]))
        probe = base/"probe.img"
        make_image(probe, dict(init="init", console="console", filesystem="test-filesystem",
                               shell="fsprobe", reader="fsprobe", delayed="fsprobe", scoped="fsprobe"))
        with boot("fsprobe",probe) as s:
            s.expect("document isolation and conflict passed")
            s.expect("scoped withdrawal passed")
            s.expect("move authority passed")
            s.expect("independent read passed")
            s.expect("provider recovery passed")
        recovery = base / "recovery"
        recovery.mkdir()
        state = provision(recovery, ["virtio"])
        flags = prepare(recovery, state, probe, dict(init="init", console="console", block="test-block",
                        filesystem="test-filesystem", shell="fsprobe", reader="fsprobe", delayed="fsprobe", scoped="fsprobe"))
        with boot("lost-reply", probe, flags) as s:
            s.expect("document isolation and conflict passed")
            s.expect("scoped withdrawal passed")
            s.expect("move authority passed")
            s.expect("lost reply recovered")
            s.expect("independent read passed")
            s.expect("provider recovery passed")
        bounded_disk(base, "range-virtio", "virtio")
        exercise(base/"virtio",["virtio"],"virtio")
        os.environ["QEMU_FLAGS"]=os.environ["QEMU_FLAGS"].replace("-machine pc","-machine q35")
        bounded_disk(base, "range-sata", "hdd")
        bounded_disk(base, "range-nvme", "nvme-ssd")
        bounded_disk(base, "range-nvme-4k", "nvme-ssd", native_4k=True)
        # The first address past 32 bits is at 2 TiB in 512-byte sectors and
        # at 16 TiB in 4 KiB sectors.
        for size in (2, 16):
            for label, profile, options in (("virtio", "virtio", ""), ("sata-512e", "hdd", ",physical_block_size=4096"),
                                            ("nvme", "nvme-ssd", ""),
                                            ("nvme-4k", "nvme-ssd", ",logical_block_size=4096,physical_block_size=4096")):
                far_disk(base, f"far-{size}T-{label}", profile, size << 28, options)
        exercise(base/"sata",["hdd"],"sata")
        exercise(base/"ssd",["ssd"],"ssd")
        exercise(base/"mixed",["hdd","ssd","nvme-ssd"],"mixed",True)
