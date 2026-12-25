"""Build outside the tree, import offline and verify the normal Q35 grid."""
from hashlib import sha256
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time

from application import HEADER
from bundle import BUILD, make_image
from pairing import new_serial
from storage import GRID_APPS, GRID_DEVICES, exclusive, prepare, prepare_display
from test_display import boot, configure_q35, monitor
from test_grid import BANNER, PROMPT, Grid, editor_rows, publication_fault
from volume import BANK, PAGE, DATA, NAMES, Volume, append, create


def invalid_packages(data):
    # Mutate the raw bytes so both consumers see packages that bypassed the builder.
    def change(offset, value):
        return data[:offset] + value + data[offset+len(value):]

    yield "short", data[:HEADER.size-1], "Truncated package header."
    for key, blob in (("lost", data[:-1]), ("tail", data+b"x")):
        yield key, blob, "Executable length mismatch."
    yield "format", change(4, b"\xff"), "Unknown package format or version."
    yield "abi", change(8, bytes(4)), "Incompatible native ABI. Rebuild the app."
    for key, mask in (("missing", 0), ("extra", 3)):
        yield key, change(12, struct.pack("<I", mask)), "Only os.output is allowed for this package."
    yield "uuid", change(16, bytes(16)), "Missing application UUID."
    for key, offset in (("empty", 40), ("nul", 41)):
        yield key, change(offset, b"\0"), "Invalid command selector."
    yield "padding", change(HEADER.size-1, b"x"), "Invalid command padding."
    for name in ("shell", "block", "files", "echo", "appcheck", "appstage", "appload", "stage", "install", "apps", "edit"):
        command = struct.pack("<B255s", len(name), name.encode())
        yield name, change(40, command), "Reserved command. Choose another name."
    phoff, = struct.unpack_from("<Q", data, HEADER.size+32)
    for key, offset, value in (("magic", 0, b"X"), ("rwx", phoff+4, struct.pack("<I", 7)),
                               ("dynamic", phoff, struct.pack("<I", 2)),
                               ("memsz", phoff+56+40, bytes(8)),
                               ("overflow", 32, b"\xff"*8), ("entry", 24, bytes(8))):
        yield key, change(HEADER.size+offset, value), "Invalid native executable. Rebuild the app."


def check_invalid(folder, data):
    bad = folder / "invalid.pkg"
    for name, candidate, reason in invalid_packages(data):
        bad.write_bytes(candidate)
        result = subprocess.run([BUILD/"appcheck", bad], capture_output=True, text=True)
        assert result.returncode == 1 and reason in result.stderr, (name, result)


def summary(data, command='Command "greet"'):
    digest = sha256(data).hexdigest()
    return ("Package valid. No installation made.", command,
            "Requests os.output only.", "Package SHA-256", digest[:32], digest[32:])


def large_package(data):
    # Count the unmapped tail inside the ELF and fingerprint even its last byte.
    large = bytearray(data).ljust(1 << 20, b"\0")
    large[-1] = 0xA5
    struct.pack_into("<Q", large, 32, len(large)-HEADER.size)
    return large


def check_validation(folder, data):
    workspace, image = folder/"validation", folder/"validate.img"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        v = append(Volume(disk), "home/greet.pkg", data)
        for key, bad, _ in invalid_packages(data):
            v = append(v, "home/"+key, bad)
        # Split an actual program header over the provider's block boundary.
        split = bytearray(data)
        start, = struct.unpack_from("<Q", data, HEADER.size+32)
        count, = struct.unpack_from("<H", data, HEADER.size+56)
        position = 4096-8
        split[position:position+56*count] = data[HEADER.size+start:HEADER.size+start+56*count]
        struct.pack_into("<Q", split, HEADER.size+32, position-HEADER.size)
        v = append(v, "home/split", split)
        large = large_package(data)
        v = append(v, "home/large", large)
        # A literal selector can contain control bytes. Never print those as terminal text.
        controls = data[:41]+b"x\r\ny!"+data[46:]
        v = append(v, "home/special", controls)
        v.verify()
        before = sha256(disk.read_bytes()).digest()
        name = "grid-package-validation"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            failure = "command exited with code 1"
            g.submit("no-grant", "appcheck greet.pkg", "Use open path with appcheck.", failure)
            g.submit("valid", "open greet.pkg with appcheck", *summary(data))
            for key, _, reason in invalid_packages(data):
                g.submit(key, f"open {key} with appcheck", reason, failure)
            g.submit("split", "open split with appcheck", *summary(split))
            g.submit("large", "open large with appcheck", *summary(large))
            g.submit("special", "open special with appcheck",
                     *summary(controls, "Command has special bytes. Name hidden."))
            g.submit("workspace", "workspace .", BANNER)
            g.submit("scoped", "open greet.pkg with appcheck", *summary(data))
            g.submit("unbound", "open @home/nul with appcheck",
                     "not found", "Check names with ls or collections.")
            g.submit("inert", "greet", "Unknown command. Type help for a list.")
        assert sha256(disk.read_bytes()).digest() == before


def check_change(folder, data):
    workspace, image = folder/"race", folder/"race.img"
    with exclusive(workspace):
        devices = prepare_display(workspace, image, {**GRID_APPS, "filesystem": "operation-filesystem"})
        disk = workspace/"volume-0.img"
        append(Volume(disk), "home/paused.pkg", large_package(data))
        name = "grid-package-change"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            cmd = "open paused.pkg with appcheck"
            g.type(cmd+"\n")
            g.lines[-1] += cmd
            g.lines.append("")
            g.verify("reading")
            time.sleep(0.4)
            g.key("ctrl", "c")
            g.lines[-1:] = ["Command stopped. Check for changes.", PROMPT]
            g.verify("cancelled", timeout=2)
            g.submit("still-live", "echo ready", "ready")
            # Drain the abandoned request before starting another revision.
            g.submit("drained", "ls", "paused.pkg")
            g.type(cmd+"\n")
            g.lines[-1] += cmd
            left, right = (g.lines+[""])[-8:], [BANNER, PROMPT]
            g.lines = left
            g.verify("again")
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)
            g.type("echo ready\n")
            right[-1] += "echo ready"
            right += ["ready", PROMPT]
            g.verify_pair("responsive", 1, left, right)
            g.type("write paused.pkg changed\n")
            right[-1] += "write paused.pkg changed"
            right += ["saved revision 2 (durable)", PROMPT]
            left[-1:] = ["Package changed. Check it again.", "command exited with code 1", PROMPT]
            g.verify_pair("conflict", 1, left[-8:], right)
            g.type("read paused.pkg\n")
            right[-1] += "read paused.pkg"
            right += ["changed", PROMPT]
            g.verify_pair("winner", 1, left[-8:], right[-8:])
        volume = Volume(disk)
        volume.verify()
        assert volume.read("home/paused.pkg") == b"changed"


CHECKING = "Checking package... Ctrl+C to stop."
FAILED = "command exited with code 1"


def sealed(data, existing=False):
    digest = sha256(data).hexdigest()
    return (CHECKING, "Already sealed. Verified again." if existing else "Package sealed privately. No install.",
            "Package SHA-256", digest[:32], digest[32:])


def verify_seals(disk, *builds):
    v = Volume(disk)
    v.verify()
    assert set(v.seals) == {sha256(data).hexdigest() for data in builds}
    for data in builds:
        key = sha256(data).hexdigest()
        oid = v.seals[key]
        assert oid not in v.paths.values() and v._read(oid) == data
    return v


def check_stage(folder, data):
    workspace, image = folder/"sealing", folder/"sealing.img"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        v = append(Volume(disk), "downloads/greet.pkg", data)
        v = append(v, "home/bad", data[:-1])
        large = large_package(data)
        v = append(v, "home/large", large)
        name = "grid-private-seal"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("usage", "help stage", "stage path", "Check and seal a private package copy.",
                     "Requires persistent storage. No install.")
            g.submit("no-grant", "appstage", "Use stage path in the main shell.", FAILED)
            g.submit("no-implicit", "open large with appstage", "Choose an app that reads documents.")
            g.submit("refused", "stage bad", CHECKING, "Executable length mismatch.", FAILED)
            g.submit("workspace", "workspace .", BANNER)
            g.submit("scoped", "stage large", "access denied", "Check access or choose another path.")
            g.submit("back", "exit")
            g.submit("stage", "stage @downloads/greet.pkg", *sealed(data))
            g.submit("retry", "stage @downloads/greet.pkg", *sealed(data, True))
            g.submit("large", "stage large", *sealed(large))
            g.submit("hidden", "ls", "bad", "large")
            g.submit("inert", "greet", "Unknown command. Type help for a list.")
        first = verify_seals(disk, data, large)
        assert first.paths == v.paths and first.generation == v.generation+2 and first.next_id == v.next_id+2
        assert first.entries[1] == v.entries[1] and first.entries[4] == v.entries[4]
        # Ordinary offline imports must retain seals without exporting them.
        v = append(first, "home/note", b"sibling")
        with monitor() as (flags, execute), boot(name+"-reboot", image, devices+flags):
            g = Grid(execute, name)
            g.submit("retry", "stage @downloads/greet.pkg", *sealed(data, True))
            g.submit("replace", "write @downloads/greet.pkg changed", "saved revision 2 (durable)")
            g.submit("invalid", "stage @downloads/greet.pkg", CHECKING, "Truncated package header.", FAILED)
            g.submit("remove", "remove large")
            g.submit("untouched", "read note", "sibling")
            g.submit("inert", "greet", "Unknown command. Type help for a list.")
        final = verify_seals(disk, data, large)
        assert final.seals == first.seals and final.generation == v.generation+2
        assert final.read("downloads/greet.pkg") == b"changed" and "home/large" not in final.paths


def check_stage_change(folder, data):
    workspace, image = folder/"stage-race", folder/"stage-race.img"
    with exclusive(workspace):
        # Exactly enough room for the source, one stage, and the competing edit.
        disk = workspace/"tiny.img"
        identity = create(disk, blocks=DATA+33)
        state = dict(disks=[dict(id=identity, name=disk.name, kind="virtio", serial=new_serial())],
                     bindings=dict.fromkeys(NAMES, identity))
        devices = GRID_DEVICES + prepare(workspace, state, image,
                                         {**GRID_APPS, "filesystem": "operation-filesystem"})
        src = bytearray(data).ljust(65536, b"\0")
        struct.pack_into("<Q", src, 32, len(src)-HEADER.size)
        v = append(Volume(disk), "home/swap.pkg", src)
        name = "grid-seal-change"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            cmd = "stage swap.pkg"
            g.type(cmd+"\n")
            g.lines[-1] += cmd
            g.lines += [CHECKING, ""]
            g.verify("copy")
            time.sleep(0.7)
            g.key("ctrl", "c")
            g.lines[-1:] = ["Command stopped. Check for changes.", PROMPT]
            g.verify("cancelled", timeout=2)
            g.submit("drain", "ls", "swap.pkg")
            g.type(cmd+"\n")
            g.lines[-1] += cmd
            left, right = (g.lines+[CHECKING, ""])[-8:], [BANNER, PROMPT]
            g.lines = left
            g.verify("retry")
            time.sleep(0.7)
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)
            g.type("echo ready\n")
            right[-1] += "echo ready"
            right += ["ready", PROMPT]
            g.verify_pair("responsive", 1, left, right, timeout=1)
            g.type("write swap.pkg winner\n")
            right[-1] += "write swap.pkg winner"
            right += ["saved revision 2 (durable)", PROMPT]
            left[-1:] = ["Package changed. Check it again.", FAILED, PROMPT]
            g.verify_pair("conflict", 1, left[-8:], right)
        after = verify_seals(disk)
        assert after.generation == v.generation+1 and after.read("home/swap.pkg") == b"winner"


def check_stage_full(folder, data):
    workspace, image = folder/"stage-full", folder/"stage-full.img"
    with exclusive(workspace):
        disk = workspace/"tiny.img"
        size = (len(data)+4095)//4096
        identity = create(disk, blocks=DATA+2*size)
        state = dict(disks=[dict(id=identity, name=disk.name, kind="virtio", serial=new_serial())],
                     bindings=dict.fromkeys(NAMES, identity))
        devices = GRID_DEVICES + prepare(workspace, state, image, GRID_APPS)
        v = append(Volume(disk), "home/greet.pkg", data)
        v = append(v, "home/spare", b"x")
        name = "grid-seal-full"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("full", "stage greet.pkg", CHECKING, "No staging space. Free space and retry.", FAILED)
            g.submit("read", "read spare", "x")
            g.submit("free", "remove spare")
            g.submit("no-record", "install greet.pkg", CHECKING, "No space. Check storage or apps --prune.", FAILED)
            g.submit("stage", "stage greet.pkg", *sealed(data))
            g.submit("retry-full", "stage greet.pkg", *sealed(data, True))
        after = verify_seals(disk, data)
        assert after.generation == v.generation+2 and len(after.used) == after.blocks


def check_stage_cut(folder, data, after_root):
    name = "grid-seal-cut-" + ("flush" if after_root else "root")
    workspace, image = folder/name, folder/(name+".img")
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        v = append(Volume(disk), "home/greet.pkg", data)
        v = append(v, "home/note", b"untouched")
        fault = publication_fault(workspace, devices, v, after_root, stage=True)
        with monitor() as (flags, execute), boot(name, image, fault+flags):
            g = Grid(execute, name)
            g.submit("uncertain", "stage greet.pkg", CHECKING, "Seal uncertain. Stage same build to check.", FAILED)
            g.submit("responsive", "echo ready", "ready")
        recovered = Volume(disk)
        recovered.verify()
        assert after_root or not recovered.seals
        assert recovered.read("home/note") == b"untouched" and recovered.read("home/greet.pkg") == data
        print(name, "recovered", "sealed" if recovered.seals else "absent")
        with monitor() as (flags, execute), boot(name+"-reboot", image, devices+flags):
            g = Grid(execute, name)
            g.submit("retry", "stage greet.pkg", *sealed(data, bool(recovered.seals)))
            g.submit("inert", "greet", "Unknown command. Type help for a list.")
        after = verify_seals(disk, data)
        assert after.generation == v.generation+1 and after.next_id == v.next_id+1


def build_example(folder, source_root):
    source = source_root/"external source"
    shutil.copytree("examples/greet", source)
    output = folder/"greet.pkg"
    command = ["make", "-s", "local-app", f"APP={source}", f"PACKAGE={output}"]
    subprocess.run(command, check=True)
    data = output.read_bytes()
    _, _, _, _, length, n, name = HEADER.unpack_from(data)
    assert length == len(data)-HEADER.size and name[:n] == b"greet"
    assert bytes(str(source.resolve()), 'utf-8') not in data
    assert bytes(str(Path.cwd()), 'utf-8') not in data
    subprocess.run(["make", "-s", "local-app", "APP=examples/greet", f"PACKAGE={folder/'second.pkg'}"], check=True)
    assert (folder/'second.pkg').read_bytes() == data
    check_invalid(folder, data)
    manifest = source/"app.toml"
    manifest.write_text(manifest.read_text().replace('["os.output"]', '["os.output", "os.input"]'))
    result = subprocess.run(command, capture_output=True, text=True)
    assert result.returncode and "os.output" in result.stderr and output.read_bytes() == data
    return output, data


def check_transfer(folder):
    workspace, image = folder/"workspace", folder/"boot.img"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
    before = sha256(image.read_bytes()).digest()
    with tempfile.TemporaryDirectory() as source_root:
        package, data = build_example(folder, Path(source_root))
    command = [sys.executable, "tools/storage.py", "--folder", workspace,
               "import", package, "@downloads/greet.pkg"]
    subprocess.run(command, check=True)
    disk = workspace/"volume-0.img"
    prior = sha256(disk.read_bytes()).digest()
    again = subprocess.run(command, capture_output=True)
    assert again.returncode and sha256(disk.read_bytes()).digest() == prior
    name = "grid-local-package"
    with exclusive(workspace), monitor() as (flags, execute), boot(name, image, devices+flags):
        g = Grid(execute, name)
        g.submit("import", "ls @downloads", "greet.pkg")
        cmd = "open @downloads/greet.pkg with appcheck"
        g.type(cmd+"\n")
        # The first row of this wrapped command scrolls off the 44x8 grid.
        g.lines = [(PROMPT+cmd)[44:], *summary(data), PROMPT]
        g.verify("validate")
        g.submit("inert", "greet", "Unknown command. Type help for a list.")
        g.submit("copy", "copy @downloads/greet.pkg local.pkg")
        g.submit("working", "echo ready", "ready")
    volume = Volume(disk)
    volume.verify()
    assert volume.read("downloads/greet.pkg") == volume.read("home/local.pkg") == data
    assert sha256(image.read_bytes()).digest() == before
    return data


INSTALLED = "Installed. Use apps to check the build."
SAME = "Already installed. Verified again."
UPDATED = "Updated. Previous build kept."
RECOVERED = "Confirmed after storage recovery."


def inventory(build, revision, name="greet"):
    key = sha256(build).hexdigest()
    return (f'Command "{name}"', f"Revision {revision}" + ("  Rollback" if revision > 1 else ""),
            "Package SHA-256", key[:32], key[32:])


def variant(data, command, new_product=False):
    # Change a counted selector or the developer UUID, keeping the ELF intact.
    other = bytearray(data)
    struct.pack_into("<B255s", other, 40, len(command), command.encode())
    if new_product:
        other[16] ^= 1
    return bytes(other)


def review_lines(before, after, revision):
    def build(label, data):
        *_, n, cmd = HEADER.unpack_from(data)
        name = cmd[:n].decode("ascii")
        key = sha256(data).hexdigest()
        return [f'{label} SHA-256 "{name}"', key[:32], key[32:]]
    return [*build("Old", before), *build("New", after), f"Rev {revision} Both use os.output",
            "Replace? Type yes + Enter or Esc> "]


def update_app(g, step, command, before, after, revision, *result, cancel=False):
    g.type(command+"\n")
    g.lines = review_lines(before, after, revision)
    g.verify(step+"-review")
    if cancel:
        g.key("esc")
    else:
        g.type("yes\n")
        g.lines[-1] += "yes"
    g.lines = (g.lines+[*result, PROMPT])[-8:]
    g.verify(step)


def check_review_controls(folder, data):
    name = "grid-review-controls"
    workspace, image = folder/name, folder/(name+".img")
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        long_name = "test\x1b" + "z"*36
        second = variant(data, "hello")
        v = append(Volume(disk), "home/one", data)
        v = append(v, "home/two", second)
        v = append(v, "home/long", variant(data, long_name))
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("install", "install one", CHECKING, INSTALLED)
            g.type("install long\n")
            escaped = "test\\x1b" + "z"*36
            g.lines = ["New command (escaped bytes)", escaped[:40], escaped[40:], "", "", "", "",
                       "Space to continue, Esc to cancel"]
            g.verify("escaped")
            g.key("spc")
            g.lines = review_lines(data, variant(data, long_name), 1)
            g.lines[3] = "New SHA-256 (name shown separately)"
            g.verify("summary")
            g.key("ctrl", "c")
            g.lines = (g.lines+["", "Command stopped. Check for changes.", PROMPT])[-8:]
            g.verify("stopped")
            g.submit("running", "ps", "No running commands.")
            g.type("install two\n")
            left, right = review_lines(data, second, 1), [BANNER, PROMPT]
            g.lines = left
            g.verify("ask")
            g.key("ctrl", "ret")
            g.verify_pair("pair", 1, left, right)
            g.type("write two changed\n")
            right[-1] += "write two changed"
            right += ["saved revision 2 (durable)", PROMPT]
            g.verify_pair("mutated", 1, left, right)
            g.key("ctrl", "w")
            g.centered("closed", left, True)
            g.type("yes\n")
            left[-1] += "yes"
            g.lines = (left+["Package changed. Check it again.", FAILED, PROMPT])[-8:]
            g.verify("changed")
            g.submit("same", "install one --replace", CHECKING, SAME)
        after = verify_seals(disk, data)
        assert after.generation == v.generation+3
        assert after.read_registrations()[data[16:32]].revision == 1


def check_review_races(folder, data):
    name = "grid-update-approval"
    workspace, image = folder/name, folder/(name+".img")
    second, third, rival = (variant(data, cmd) for cmd in ("hello", "welcome", "other"))
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        v = Volume(disk)
        for path, package in [("one", data), ("two", second), ("three", third), ("rival", rival)]:
            v = append(v, "home/"+path, package)

        def back(g, left):
            g.key("ctrl", "w")
            g.centered("closed", left, True)
            g.type("yes\n")
            left[-1] += "yes"

        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("install", "install one", CHECKING, INSTALLED)
            g.type("install two")
            g.burst("\nyes\n")
            g.lines = review_lines(data, second, 1)
            g.verify("fresh")
            # Queued approval cannot confirm, and Enter defaults to cancel.
            g.burst("\necho stale\n")
            g.lines = (g.lines+["Update cancelled.", PROMPT])[-8:]
            g.verify("decline")
            g.type("install two --replace\n")
            left, right = review_lines(data, second, 1), [BANNER, PROMPT]
            g.lines = left
            g.verify("ask")
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)
            for step, cmd in [("drop", "remove two"), ("rename", "move three two")]:
                g.type(cmd+"\n")
                right[-1] += cmd
                right.append(PROMPT)
                g.verify_pair(step, 1, left, right)
            back(g, left)
            g.lines = (left+["Package unavailable. Reopen the file.", FAILED, PROMPT])[-8:]
            g.verify("stale")
            g.submit("unchanged", "apps", *inventory(data, 1))
            update_app(g, "new", "install two", data, third, 1, "Update cancelled.", cancel=True)
        old = verify_seals(disk, data)
        assert old.generation == v.generation+4 and old.read("home/two") == third
        assert old.read_registrations()[data[16:32]].revision == 1
        name += "-race"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.type("install two\n")
            left, right = review_lines(data, third, 1), [BANNER, PROMPT]
            g.lines = left
            g.verify("ask")
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)
            g.type("install rival\n")
            right = review_lines(data, rival, 1)
            g.verify_pair("competing", 1, left, right)
            g.type("yes\n")
            right[-1] += "yes"
            right = (right+[UPDATED, PROMPT])[-8:]
            g.verify_pair("winner", 1, left, right)
            back(g, left)
            g.lines = (left+["Changed. Check apps before retrying.", FAILED, PROMPT])[-8:]
            g.verify("conflict")
            g.submit("current", "apps", *inventory(rival, 2, "other"))
        current = verify_seals(disk, data, rival)
        assert current.generation == old.generation+2
        assert current.read_registrations()[data[16:32]].digest == sha256(rival).digest()


def check_registration(folder, data):
    workspace, image = folder/"register", folder/"register.img"
    second, third = variant(data, "hello"), variant(data, "welcome")
    app = data[16:32]
    with exclusive(workspace):
        devices = prepare_display(workspace, image, {**GRID_APPS, "bundled": "echo"})
        disk = workspace/"volume-0.img"
        v = Volume(disk)
        for key, payload in (("one", data), ("two", second), ("three", third),
                             ("clash", variant(data, "greet", True)), ("boot", variant(data, "bundled")),
                             ("bad", data[:-1])):
            v = append(v, "home/"+key, payload)
        name = "grid-registration"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("empty", "apps", "No personal apps installed.")
            g.submit("workspace", "workspace .", BANNER)
            for cmd in ("install one", "apps", "apps --prune"):
                g.submit("scoped-"+cmd.split()[-1], cmd, "access denied", "Check access or choose another path.")
            g.submit("back", "exit")
            g.submit("bad", "install bad", CHECKING, "Executable length mismatch.", FAILED)
            g.submit("boot", "install boot", CHECKING, "Command in use. Choose another name.", FAILED)
            g.submit("install", "install one", CHECKING, INSTALLED)
            g.submit("retry", "install one", CHECKING, SAME)
            g.submit("conflict", "install clash --replace", CHECKING, "Command in use. Choose another name.", FAILED)
            update_app(g, "approval", "install two", data, second, 1, "Update cancelled.", cancel=True)
            g.submit("apps", "apps", *inventory(data, 1))
            g.submit("no-source", "remove one")
            g.submit("installed", "greet", "Hello from a local application!")
        first = verify_seals(disk, data)
        r = first.read_registrations()[app]
        assert first.generation == v.generation+3 and r.revision == 1 and r.command == b"greet"
        assert r.digest == sha256(data).digest() and not r.rollback and r.oid not in first.paths.values()
        v = append(first, "home/note", b"untouched")
        with monitor() as (flags, execute), boot(name+"-update", image, devices+flags):
            g = Grid(execute, name)
            g.submit("reboot", "apps", *inventory(data, 1))
            g.submit("recovered", "greet", "Hello from a local application!")
            update_app(g, "update", "install two --replace", data, second, 1, UPDATED)
            g.submit("updated", "apps", *inventory(second, 2, "hello"))
            g.submit("retired", "greet", "Unknown command. Type help for a list.")
            g.submit("current", "hello", "Hello from a local application!")
            g.submit("retry", "install two", CHECKING, SAME)
            g.submit("kept", "apps --prune", "Unused builds removed 0")
        updated = verify_seals(disk, data, second)
        u = updated.read_registrations()[app]
        assert updated.generation == v.generation+2 and u.revision == 2 and u.installation == r.installation
        assert (u.oid, u.rollback, u.previous) == (r.oid, r.active, r.digest) and u.token != r.token
        with monitor() as (flags, execute), boot(name+"-prune", image, devices+flags):
            g = Grid(execute, name)
            g.submit("updated", "apps", *inventory(second, 2, "hello"))
            update_app(g, "update", "install three", second, third, 2, UPDATED)
            g.submit("clean", "apps --prune", "Unused builds removed 1")
            g.submit("again", "apps --prune", "Unused builds removed 0")
            g.submit("list", "apps", *inventory(third, 3, "welcome"))
            g.submit("read", "read note", "untouched")
        final = verify_seals(disk, second, third)
        f = final.read_registrations()[app]
        assert f.installation == r.installation and f.rollback == u.active and f.revision == 3
        assert final.generation == updated.generation+3 and final.read("home/note") == b"untouched"

        # Damage the selected record without touching the bank or seals.
        with disk.open("r+b") as stream:
            stream.seek(final.entries[f.oid][3]*4096)
            stream.write(b"X")
        try:
            Volume(disk).verify()
        except ValueError as e:
            assert "damaged data" in str(e)
        else:
            raise AssertionError("offline reader accepted a damaged registration")
        before = sha256(disk.read_bytes()).digest()
        devices = prepare_display(workspace, image, {**GRID_APPS, "bundled": "echo"})
        with monitor() as (flags, execute), boot(name+"-damage", image, devices+flags):
            g = Grid(execute, name+"-damage")
            for command in ("apps", "apps --prune"):
                g.submit("blocked-"+command.split()[-1], command, "damaged volume", "Stop writes and check the volume offline.")
            g.submit("blocked-removal", "apps --remove welcome", "Damaged installation. Check storage.", FAILED)
            g.submit("sibling", "read note", "untouched")
        assert sha256(disk.read_bytes()).digest() == before


def check_registration_fault(folder, data, kind):
    name = "grid-register-"+kind
    workspace, image = folder/name, folder/(name+".img")
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        v = append(Volume(disk), "home/one", data)
        v = append(v, "home/note", b"untouched")
        update = kind == "update"
        previous = variant(data, "old")
        if update:
            v = append(v, "home/old", previous)
        builds = (data, previous) if update else (data,)
        # Reuse a seal so the fault targets the registration transaction.
        with monitor() as (flags, execute), boot(name+"-stage", image, devices+flags):
            g = Grid(execute, name)
            if update:
                g.submit("original", "install old", CHECKING, INSTALLED)
            g.submit("stage", "stage one", *sealed(data))
        v = verify_seals(disk, *builds)
        if kind == "reply":
            fault = prepare_display(workspace, image, {**GRID_APPS, "filesystem": "test-filesystem"})
        else:
            fault = publication_fault(workspace, devices, v, kind == "flush")
        with monitor() as (flags, execute), boot(name, image, fault+flags):
            g = Grid(execute, name)
            command = "install one --replace" if update else "install one"
            if kind == "root" or update:
                if update:
                    update_app(g, "refused", command, previous, data, 1, "Install not applied. Check apps.", FAILED)
                else:
                    g.submit("refused", command, CHECKING, "Install not applied. Check apps.", FAILED)
                expected = inventory(previous, 1, "old") if update else ("No personal apps installed.",)
                g.submit("before", "apps", *expected)
            else:
                g.submit("confirmed", "install one", CHECKING, RECOVERED, INSTALLED)
                g.submit("list", "apps", *inventory(data, 1))
            # The provider restart invalidates the old working directory.
            g.submit("read", "read @home/note", "untouched")
        recovered = verify_seals(disk, *builds)
        if update:
            assert recovered.read_registrations() == v.read_registrations()
        assert bool(recovered.read_registrations()) == (kind != "root")
        devices = prepare_display(workspace, image)
        with monitor() as (flags, execute), boot(name+"-reboot", image, devices+flags):
            g = Grid(execute, name)
            if update:
                update_app(g, "retry", command, previous, data, 1, UPDATED)
            else:
                g.submit("retry", command, CHECKING, INSTALLED if kind == "root" else SAME)
            g.submit("apps", "apps", *inventory(data, 1+update))
        final = verify_seals(disk, *builds)
        assert final.generation == v.generation+1 and final.read_registrations()[data[16:32]].revision == 1+update
        assert final.read("home/note") == b"untouched"


def probe_builds(folder, names=("one", "two", "three")):
    # Separate builds exercise a multi-page initialized segment and BSS.
    source = folder/"external"
    source.mkdir()
    shutil.copy2("tools/launch_probe.odin", source/"main.odin")
    manifest = Path("examples/greet/app.toml").read_text()
    (source/"app.toml").write_text(manifest.replace("greet", "probe").replace("87076586", "99cf53ca"))
    builds = {}
    for name in names:
        (source/"version.odin").write_text(f'package probe\nBUILD_NAME :: "{name}"\n')
        package = folder/(name+".pkg")
        subprocess.run(["make", "-s", "local-app", f"APP={source}", f"PACKAGE={package}"], check=True)
        builds[name] = package.read_bytes()
    return builds


def check_installed(folder, data):
    workspace, image = folder/"discovery", folder/"discovery.img"
    name = "grid-installed"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        boot_hash = sha256(image.read_bytes()).digest()
        disk = workspace/"volume-0.img"
        large = large_package(data)
        append(Volume(disk), "home/one", large)
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("install", "install one", CHECKING, INSTALLED)
            g.submit("remove", "remove one")
            g.submit("run", "greet", "Hello from a local application!")
            g.submit("private", "appload", "Unknown command. Type help for a list.")
            g.submit("workspace", "workspace .", BANNER)
            g.submit("restricted", "greet", "Unknown command. Type help for a list.")
            g.submit("exit", "exit")
        before = sha256(disk.read_bytes()).digest()
        with monitor() as (flags, execute), boot(name+"-restart", image, devices+flags):
            g = Grid(execute, name)
            g.type("gre")
            g.key("tab")
            g.lines[-1] += "greet "
            g.verify("complete")
            g.key("ret")
            g.lines += ["Hello from a local application!", PROMPT]
            g.verify("cold")
            g.submit("controls", "ps", "No running commands.")
        assert boot_hash == sha256(image.read_bytes()).digest()
        assert before == sha256(disk.read_bytes()).digest()
        verify_seals(disk, large)
        # A later immutable boot index can introduce a new collision.
        devices = prepare_display(workspace, image, {**GRID_APPS, "greet": "echo"})
        with monitor() as (flags, execute), boot(name+"-priority", image, devices+flags):
            g = Grid(execute, name)
            g.submit("priority", "greet bundled", "bundled")
        assert before == sha256(disk.read_bytes()).digest()


def check_live_build(folder):
    workspace, image = folder/"live", folder/"live.img"
    name = "grid-installed-live"
    builds = probe_builds(folder)
    command = 'probe "two words" "" last'
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        v = Volume(disk)
        for key, payload in builds.items():
            v = append(v, "home/"+key, payload)
        with monitor() as (flags, execute), boot(name+"-setup", image, devices+flags):
            g = Grid(execute, name)
            g.submit("install", "install one", CHECKING, INSTALLED)
            g.submit("check", command, "checked one")
            g.submit("status", "probe status", "command exited with code 17")
        # Each registration change now stops the provider before its reply.
        devices = prepare_display(workspace, image, {**GRID_APPS, "filesystem": "test-filesystem"})

        def hold(execute, name, build):
            g = Grid(execute, name)
            g.type("probe hold\n")
            g.lines[-1] += "probe hold"
            g.lines += ["holding "+build, ""]
            g.verify("hold")
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)

            def other(step, cmd, *out):
                g.type(cmd+"\n")
                if cmd.startswith("install @home/"):
                    key = cmd.split("/")[1].split()[0]
                    right[:] = review_lines(builds["one" if key == "two" else "two"], builds[key],
                                            1 if key == "two" else 2)
                    g.verify_pair(step+"-review", 1, left, right)
                    g.type("yes\n")
                    right[-1] += "yes"
                else:
                    right[-1] += cmd
                right[:] = (right+[*out, PROMPT])[-8:]
                g.verify_pair(step, 1, left, right)

            other("live", "ps", "ID  State    Program", "1   blocked  probe")
            return other, left

        def stop(other, left):
            stopped = "Command stopped. Check for changes."
            left[:] = (left[:-1]+[stopped, PROMPT])[-8:]
            other("stop", "stop 1", stopped)
            other("release", "apps --prune", "Unused builds removed 1")
            other("empty", "ps", "No running commands.")

        with monitor() as (flags, execute), boot(name, image, devices+flags):
            other, left = hold(execute, name, "one")
            for key in ("two", "three"):
                other("update-"+key, "install @home/"+key+" --replace", RECOVERED, UPDATED)
                other("run-"+key, command, "checked "+key)
            other("keep", "apps --prune", "Unused builds removed 0")
            other("retained", "ps", "ID  State    Program", "1   blocked  probe")
            stop(other, left)
            other("current", command, "checked three")
        updated = verify_seals(disk, builds["two"], builds["three"])
        assert len(updated.read_registrations()) == 1
        # Drop the reply to an uninstall while its active build is running.
        # One rollback seal can go immediately. Prune can collect only after exit.
        name = "grid-uninstall-live"
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            other, left = hold(execute, name, "three")
            other("remove", "apps --remove probe", RECOVERED, REMOVED)
            other("gone", command, UNKNOWN_COMMAND)
            other("inventory", "apps", EMPTY_APPS)
            other("held", "apps --prune", "Unused builds removed 0")
            other("retained", "ps", "ID  State    Program", "1   blocked  probe")
            stop(other, left)
        final = verify_seals(disk)
        assert not final.read_registrations() and final.generation == updated.generation+2
        for key, payload in builds.items():
            assert final.read("home/"+key) == payload


def check_load_faults(folder, data):
    workspace, image = folder/"load-fault", folder/"load-fault.img"
    name = "grid-installed-faults"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        v = append(Volume(disk), "home/slow", variant(data, "paused"))
        v = append(v, "home/bad", variant(data, "tamper", True))
        lost = bytearray(variant(data, "lost"))
        lost[16] ^= 2
        append(v, "home/lost", lost)
        with monitor() as (flags, execute), boot(name+"-setup", image, devices+flags):
            g = Grid(execute, name)
            for key in ("slow", "bad", "lost"):
                g.submit("install-"+key, "install "+key, CHECKING, INSTALLED)
        before = sha256(disk.read_bytes()).digest()
        devices = prepare_display(workspace, image, {**GRID_APPS, "filesystem": "operation-filesystem"})
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("loss", "lost", "App storage unavailable. Check storage.")
            g.submit("aborted", "ps", "No running commands.")
            g.submit("retry", "lost", "Hello from a local application!")
            for i in range(2):
                g.submit(f"mismatch-{i}", "tamper", "App failed verification. Check apps.")
            started = time.monotonic()
            g.type("paused\n")
            g.lines[-1] += "paused"
            g.lines = (g.lines+[""])[-8:]
            g.verify("waiting")
            time.sleep(0.45)
            left, right = g.lines, [BANNER, PROMPT]
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)
            g.type("echo ready\n")
            right[-1] += "echo ready"
            right += ["ready", PROMPT]
            g.verify_pair("independent", 1, left, right, timeout=2)
            g.type("ps\n")
            right[-1] += "ps"
            right += ["ID  State    Program", "5   preparing  paused", PROMPT]
            g.verify_pair("preparing", 1, left, right, timeout=1)
            g.key("ctrl", "bracket_right")
            g.verify_pair("refocused", 0, left, right, timeout=1)
            g.key("ctrl", "c")
            left[:] = (left[:-1]+["Command cancelled before launch.", PROMPT])[-8:]
            g.verify_pair("cancelled", 0, left, right, timeout=2)
            g.type("echo ok\n")
            left[-1] += "echo ok"
            left[:] = (left+["ok", PROMPT])[-8:]
            g.verify_pair("resumed", 0, left, right, timeout=2)
            # Require both prompts before the provider's six-second delay expires.
            assert time.monotonic()-started < 6
        with monitor() as (flags, execute), boot(name+"-restart", image, devices+flags):
            g = Grid(execute, name)
            g.submit("healthy", "paused", "Hello from a local application!")
        assert before == sha256(disk.read_bytes()).digest()


REMOVED = "App removed. Documents kept."
NOT_INSTALLED = "No such personal app. Check apps."
EMPTY_APPS = "No personal apps installed."
UNKNOWN_COMMAND = "Unknown command. Type help for a list."


def check_uninstall(folder, data):
    workspace, image = folder/"remove", folder/"remove.img"
    name = "grid-uninstall"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        original = sha256(image.read_bytes()).digest()
        disk = workspace/"volume-0.img"
        # A document, an application and a staged package are different
        # objects even when names or bytes coincide.
        hidden = variant(data, "unsafe\x1bname", True)
        loose = variant(data, "unused")
        files = {"downloads/greet.pkg": data, "home/greet": b"my work",
                 "home/special": hidden, "home/loose": loose,
                 "projects/greet": b"\x00\xff" + b"unchanged"*1024}
        v = Volume(disk)
        for path, payload in files.items():
            v = append(v, path, payload)
        with monitor() as (flags, execute), boot(name+"-install", image, devices+flags):
            g = Grid(execute, name+"-install")
            g.submit("install", "install @downloads/greet.pkg", CHECKING, INSTALLED)
            g.submit("run", "greet", "Hello from a local application!")
            g.submit("special", "install special", CHECKING, INSTALLED)
            g.submit("stage", "stage loose", *sealed(loose))
        before = verify_seals(disk, data, hidden, loose)
        records = before.read_registrations()
        number = records[hidden[16:32]].oid
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("cold", "greet", "Hello from a local application!")
            g.submit("restricted", "workspace .", BANNER)
            g.submit("denied", "apps --remove greet", "access denied", "Check access or choose another path.")
            g.submit("back", "exit")
            g.submit("private", "appstage --remove greet", "Use stage path in the main shell.", FAILED)
            g.submit("bundled", "apps --remove echo", NOT_INSTALLED, FAILED)
            g.submit("boot-role", "apps --remove shell", NOT_INSTALLED, FAILED)
            g.submit("path", "apps --remove @home/greet", NOT_INSTALLED, FAILED)
            g.type("apps --remove gre")
            g.key("tab")
            g.lines[-1] += "apps --remove greet "
            g.verify("complete")
            g.key("ret")
            g.lines = (g.lines+[REMOVED, PROMPT])[-8:]
            g.verify("removed")
            g.type("gre")
            g.key("tab")
            g.lines[-1] += "gre"
            g.verify("no-completion")
            g.submit("gone", "et", UNKNOWN_COMMAND)
            g.submit("repeat", "apps --remove greet", NOT_INSTALLED, FAILED)
            g.submit("document", "read greet", "my work")
            g.submit("list", "apps", f"Hidden command. ID {number}", *inventory(hidden, 1)[1:])
        after = verify_seals(disk, hidden, loose)
        assert after.generation == before.generation+1
        assert after.read_registrations() == {hidden[16:32]: records[hidden[16:32]]}
        with monitor() as (flags, execute), boot(name+"-restart", image, devices+flags):
            g = Grid(execute, name+"-restart")
            g.submit("gone", "greet", UNKNOWN_COMMAND)
            g.submit("document", "read greet", "my work")
            g.submit("hidden", f"apps --remove-id {number}", REMOVED)
            g.submit("empty", "apps", EMPTY_APPS)
            g.submit("again", "install @downloads/greet.pkg", CHECKING, INSTALLED)
            g.submit("old-id", f"apps --remove-id {records[data[16:32]].oid}", NOT_INSTALLED, FAILED)
            g.submit("new", "greet", "Hello from a local application!")
        new = verify_seals(disk, loose, data).read_registrations()[data[16:32]]
        assert new.installation != records[data[16:32]].installation and new.revision == 1
        with monitor() as (flags, execute), boot(name+"-final", image, devices+flags):
            g = Grid(execute, name+"-final")
            g.submit("remove", "apps --remove greet", REMOVED)
            g.submit("gone", "greet", UNKNOWN_COMMAND)
            g.submit("empty", "apps", EMPTY_APPS)
        final = verify_seals(disk, loose)
        assert not final.read_registrations() and final.paths == v.paths
        for oid in v.paths.values():
            assert final.entries[oid] == v.entries[oid]
        for path, payload in files.items():
            assert final.read(path) == payload
        assert sha256(image.read_bytes()).digest() == original


def check_uninstall_edit(folder, data):
    # Keep an unsaved draft and its exact write grant across removal in
    # another terminal. Even "uninstall" remains a legal personal selector.
    name = "grid-uninstall-edit"
    workspace, image = folder/name, folder/(name+".img")
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        pkg = variant(data, "uninstall")
        v = append(Volume(disk), "home/source", pkg)
        v = append(v, "home/uninstall", b"original")
        with monitor() as (flags, execute), boot(name, image, devices+flags):
            g = Grid(execute, name)
            g.submit("install", "install source", CHECKING, INSTALLED)
            g.submit("run", "uninstall", "Hello from a local application!")
            g.edit("edit", "edit uninstall", "original")
            g.type("draft ")
            left, right = g.lines, [BANNER, PROMPT]
            left[-6:] = editor_rows("draft original", column=6)
            g.verify("draft")
            g.key("ctrl", "ret")
            g.verify_pair("other", 1, left, right)
            g.type("apps --remove uninstall\n")
            right[-1] += "apps --remove uninstall"
            right.extend([REMOVED, PROMPT])
            g.verify_pair("removed", 1, left, right)
            g.type("read uninstall\n")
            right[-1] += "read uninstall"
            right.extend(["original", PROMPT])
            g.verify_pair("unchanged", 1, left, right)
            g.key("ctrl", "w")
            g.centered("closed", left, True)
            g.save("save", "saved revision 2 (durable)")
            g.submit("gone", "uninstall", UNKNOWN_COMMAND)
            g.submit("read", "read uninstall", "draft original")
        after = verify_seals(disk)
        assert not after.read_registrations() and after.paths == v.paths
        assert after.read("home/uninstall") == b"draft original" and after.read("home/source") == pkg


def check_uninstall_faults(folder, data):
    workspace, image = folder/"remove-fault", folder/"remove-fault.img"
    name = "grid-uninstall"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        disk = workspace/"volume-0.img"
        first = variant(data, "old")
        v = append(Volume(disk), "home/old", first)
        v = append(v, "home/current", data)
        append(v, "home/note", b"untouched")
        with monitor() as (flags, execute), boot(name+"-setup", image, devices+flags):
            g = Grid(execute, name+"-setup")
            g.submit("old", "install old", CHECKING, INSTALLED)
            update_app(g, "current", "install current --replace", first, data, 1, UPDATED)
        v = verify_seals(disk, data, first)
        original = v.read_registrations()
        # Root rejection leaves the complete registration for the next fault.
        for kind in ("root", "flush"):
            fault = publication_fault(workspace, devices, v, kind == "flush")
            with monitor() as (flags, execute), boot(name+"-"+kind, image, fault+flags):
                g = Grid(execute, name+"-"+kind)
                if kind == "root":
                    g.submit("refused", "apps --remove greet", "App still installed. Check apps.", FAILED)
                    g.submit("active", "greet", "Hello from a local application!")
                else:
                    g.submit("confirmed", "apps --remove greet", RECOVERED, REMOVED)
                    g.submit("gone", "greet", UNKNOWN_COMMAND)
                g.submit("read", "read @home/note", "untouched")
            if kind == "root":
                old = verify_seals(disk, data, first)
                assert old.read_registrations() == original and old.generation == v.generation
        with monitor() as (flags, execute), boot(name+"-recover", image, devices+flags):
            g = Grid(execute, name+"-recover")
            g.submit("absent", "apps", EMPTY_APPS)
            g.submit("retry", "apps --remove greet", NOT_INSTALLED, FAILED)
            g.submit("read", "read note", "untouched")
        final = verify_seals(disk)
        assert final.generation == v.generation+1 and not final.read_registrations()
        assert final.read("home/note") == b"untouched"
        assert final.read("home/old") == first and final.read("home/current") == data


def check_metadata_recovery(folder, data):
    workspace = folder/"protected"
    image, disk = workspace/"grid.img", workspace/"volume-0.img"
    with exclusive(workspace):
        devices = prepare_display(workspace, image)
        append(Volume(disk), "downloads/greet.pkg", data)
        for action in ("remove", "save"):
            name = "grid-recover-"+action
            with monitor() as (flags, execute), boot(name, image, devices+flags):
                g = Grid(execute, name)
                if action == "remove":
                    g.submit("install", "install @downloads/greet.pkg", CHECKING, INSTALLED)
                    g.submit("remove", "apps --remove greet", REMOVED)
                    g.submit("gone", "greet", UNKNOWN_COMMAND)
                else:
                    g.submit("old", "write note before", "saved revision 1 (durable)")
                    g.submit("new", "write note after", "saved revision 2 (durable)")
            saved = Volume(disk)
            saved.verify()
            # Flip an unused byte in the newest bank while the guest is stopped.
            offset = (2+(1+saved.generation%2)*BANK)*PAGE-1
            with disk.open("r+b") as f:
                f.seek(offset)
                byte = f.read(1)[0]
                f.seek(offset)
                f.write(bytes([byte ^ 1]))
            recovered = Volume(disk)
            recovered.verify()
            assert recovered.generation == saved.generation and recovered.index == saved.index
            with monitor() as (flags, execute), boot(name+"-damaged", image, devices+flags):
                g = Grid(execute, name+"-damaged")
                g.submit("empty", "apps", EMPTY_APPS)
                g.submit("gone", "greet", UNKNOWN_COMMAND)
                if action == "save":
                    g.submit("read", "read note", "after")
                g.submit("write", "write other"+action+" kept", "saved revision 1 (durable)")
            final = Volume(disk)
            final.verify()
            assert final.generation == saved.generation+1 and not final.read_registrations()
            assert final.read("home/other"+action) == b"kept"
            if action == "save":
                assert final.read("home/note") == b"after"


def check_executable(folder, elf):
    # Separate ABI smoke test only. This disposable boot fixture deliberately
    # registers the extracted ELF and has no access to the package volume.
    name = "grid-example-elf"
    image = folder/"fixture.img"
    with tempfile.NamedTemporaryFile(dir=BUILD, suffix=".elf") as binary:
        binary.write(elf)
        binary.flush()
        make_image(image, {**GRID_APPS, "greet": Path(binary.name).stem})
    with monitor() as (flags, execute), boot(name, image, GRID_DEVICES+flags):
        g = Grid(execute, name)
        g.submit("run", "greet", "Hello from a local application!")
        g.submit("return", "echo ready", "ready")


if __name__ == "__main__":
    configure_q35(serial="none")
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        directory = Path(tmp)
        data = check_transfer(directory)
        check_validation(directory, data)
        check_change(directory, data)
        check_stage(directory, data)
        check_stage_change(directory, data)
        check_stage_full(directory, data)
        check_stage_cut(directory, data, False)
        check_stage_cut(directory, data, True)
        check_registration(directory, data)
        check_review_races(directory, data)
        check_review_controls(directory, data)
        for kind in ("root", "flush", "reply", "update"):
            check_registration_fault(directory, data, kind)
        check_installed(directory, data)
        check_live_build(directory)
        check_load_faults(directory, data)
        check_uninstall(directory, data)
        check_uninstall_edit(directory, data)
        check_uninstall_faults(directory, data)
        check_metadata_recovery(directory, data)
        check_executable(directory, data[HEADER.size:])
