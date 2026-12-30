"""Paired Q35. Exercise the shipped return paths, then control boot and idle separately."""
from contextlib import chdir
from hashlib import sha256
from pathlib import Path
import re
import struct
import subprocess
import sys
import tempfile
import time
import tomllib
import uuid
import zipfile

from application import package
from bundle import BUILD
from mvp import ARCHIVE, PAIRED_BUILD, prepare_workspace
from test_application import CHECKING, INSTALLED
from test_boot import machine, memory, refused, symbols
from test_grid import BANNER, PROMPT, editor_rows
from test_mvp import extract_kit, report_kit
from test_workspace import NOTE, start
from volume import Volume

VECTORS = {39: "spurious_pic_count", 255: "spurious_apic_count"}


def locate(root):
    # symbols() compares file-backed contents. Counters are in zero-fill storage.
    kernel = symbols(root, "kernel")

    def bss(elf):
        sections = subprocess.check_output(["readelf", "-SW", elf], text=True)
        region, = re.findall(r"\.bss\s+NOBITS\s+(\w+)\s+\w+\s+(\w+)\s+\w+\s+WA\s", sections)
        return tuple(int(x, 16) for x in region)

    shipped = PAIRED_BUILD/"kernel.elf"
    base, size = bss(shipped)
    assert (base, size) == bss(root/"kernel")
    counters = [kernel[n] for n in VECTORS.values()]
    assert len(set(counters)) == 2
    assert all(base <= a <= base+size-8 and a % 8 == 0 for a in counters)
    print("Kernel", sha256(shipped.read_bytes()).hexdigest(), "PIC and APIC counters", counters)
    return kernel


def counts(g, folder, kernel):
    return tuple(int.from_bytes(memory(g, folder, kernel[n], 8), "little") for n in VECTORS.values())


def check_routes(g, folder, kernel):
    # Check actual gates, including privilege, before using those entry points.
    for vector in VECTORS:
        gate = memory(g, folder, kernel["idt"]+16*vector, 16)
        low, cs, stack, access, mid, high, reserved = struct.unpack("<HHBBHII", gate)
        assert (cs, stack, access, reserved) == (8, 0, 0x8e, 0)
        assert low | mid << 16 | high << 32 == kernel[f"isr{vector}"]
    pic = g.execute("human-monitor-command", **{"command-line": "info pic"})
    mask, = re.findall(r"^pic0:.*?imr=(?:0x)?([0-9a-fA-F]+)", pic, re.M)
    print("Master mask", mask)
    assert int(mask, 16) & 0x84 == 0x84, pic  # IRQ2 and IRQ7


def user_return(g, folder, kernel, vector):
    # At the final IRETQ the selected user's registers and CPU return frame
    # are already in place. Substitute just the verified stub for that IRETQ.
    # This models the return to ring 3, not natural interrupt generation.
    stop = kernel["resume.user_return"]
    commands = ["set architecture i386:x86-64", "set pagination off", "set confirm off",
                "target remote debug", f"thbreak *{stop}", f"shell touch armed-{vector}", "continue"]

    def check(expression):
        commands.extend([f"if !({expression})", f"echo Failed: {expression}\\n", "quit 2", "end"])

    check(f"$pc == {stop} && ($cs & 3) == 0")
    registers = "rax rbx rcx rdx rdi rsi rbp r8 r9 r10 r11 r12 r13 r14 r15".split()
    for reg in registers:
        commands.append(f"set $old_{reg} = ${reg}")
    for i, reg in enumerate(("rip", "cs", "eflags", "rsp", "ss")):
        commands.append(f"set $old_{reg} = *(unsigned long long*)($rsp+{8*i})")
    check("($old_cs & 3) == 3")
    commands += [f"set $pc = {kernel[f'isr{vector}']}", "stepi", "stepi"]
    for reg in [*registers, "rip", "cs", "eflags", "rsp", "ss"]:
        width = "unsigned int" if reg == "eflags" else "unsigned long long"
        check(f"({width})${reg} == $old_{reg}")
    commands.append("detach")
    (folder/"return.gdb").write_text("\n".join(commands)+"\n")
    with subprocess.Popen(["gdb", "-nx", "-q", "-batch", "-x", "return.gdb"], cwd=folder,
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True) as p:
        try:
            end = time.monotonic()+15
            while p.poll() is None:
                if (folder/f"armed-{vector}").exists() and g.execute("query-status")["running"]:
                    break
                assert time.monotonic() < end, "waiting for a running VM"
                time.sleep(.01)
            g.key("ret")
            output, _ = p.communicate(timeout=15)
            assert p.returncode == 0, output
        finally:
            if p.poll() is None:
                p.kill()
    print("Controlled user return", vector, "preserved registers, flags and return address")


def install_fixture(root, folder, vector):
    # If the gate becomes user-callable this command returns successfully,
    # which must fail the fault assertion. No privileged test gate is needed.
    name = f"gate{vector}"
    source, obj, elf = root/"gate.asm", root/"gate.o", root/"gate.elf"
    source.write_text(f"""bits 64
section .text
global user_main
user_main:
    int {vector}
    mov eax, 1
    xor edi, edi
    int 0x80
""")
    subprocess.run(["nasm", "-f", "elf64", source, "-o", obj], check=True)
    subprocess.run(["ld.lld", "-nostdlib", "-static", "-s", "-T", "arch/x86_64/user.ld",
                    "-o", elf, obj], check=True)
    manifest = tomllib.loads(Path("examples/greet/app.toml").read_text())
    manifest.update(id=str(uuid.UUID(int=vector)), command=name)
    app = root/(name+".pkg")
    app.write_bytes(package(manifest, elf.read_bytes()))
    subprocess.run([BUILD/"appcheck", app], check=True)
    subprocess.run([sys.executable, "tools/storage.py", "--folder", folder, "import", app,
                    "@downloads/"+name], check=True)


def paired(root):
    kernel = locate(root)
    folder = root/"kit"
    with zipfile.ZipFile(ARCHIVE) as archive:
        extract_kit(archive, folder)
    for vector in VECTORS:
        install_fixture(root, folder, vector)
    with start(folder, "edit", suite="spurious", extra=["-gdb", "unix:debug,server=on,wait=off"]) as s:
        report_kit(folder)
        boot_kernel = subprocess.check_output(["mcopy", "-i", folder/"boot.img", "::/KERNEL.ELF", "-"])
        assert boot_kernel == (PAIRED_BUILD/"kernel.elf").read_bytes()
        g = s.g
        check_routes(g, folder, kernel)
        print("Before controlled delivery", counts(g, folder, kernel))
        for vector in VECTORS:
            g.submit(f"install-{vector}", f"install @downloads/gate{vector}", CHECKING, INSTALLED)
        g.submit("original", f"write {NOTE} base", "saved revision 1 (durable)")
        g.clear("ready")
        g.edit("editor", f"edit {NOTE}", "base")
        g.type("new ")
        left, right = g.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("new base", column=4)
        g.verify("draft")
        g.key("ctrl", "ret")
        g.verify_pair("open", 1, left, right)
        for vector in VECTORS:
            command = f"echo live{vector}"
            g.type(command)
            right[-1] += command
            g.verify_pair(f"typed-{vector}", 1, left, right)
            before = counts(g, folder, kernel)
            user_return(g, folder, kernel, vector)
            right[:] = (right+[f"live{vector}", PROMPT])[-8:]
            g.verify_pair(f"continued-{vector}", 1, left, right)
            after = counts(g, folder, kernel)
            assert after == tuple(n+(v == vector) for v, n in zip(VECTORS, before)), (before, after)
            g.type(f"gate{vector}\n")
            right[-1] += f"gate{vector}"
            right[:] = (right+["Command faulted. Check for changes.", PROMPT])[-8:]
            g.verify_pair(f"denied-{vector}", 1, left, right)
            assert counts(g, folder, kernel) == after
            print("Denied software INT", vector, "counters", after)
        g.key("ctrl", "w")
        g.centered("survived", left, True)
        g.save("published", "saved revision 2 (durable)")
        s.finish()
    disk = Volume(folder/"volume-0.img")
    disk.verify()
    assert disk.read("projects/note") == b"new base"
    with start(folder, "cold", suite="spurious") as s:
        s.g.submit("saved", "read "+NOTE, "new base")
        s.finish()


def controlled(root):
    # Only this scratch copy contains software INTs. Exercise both real IDT
    # gates at boot and at idle. Simulate a no-work return once before each
    # actual STI/HLT, then exercise the same stubs with the real IRQ in RAX.
    source = Path("arch/x86_64/cpu.asm").read_text()
    window = "boot_irq_window:\n    xor eax, eax"
    sleep = "    sti\n    hlt\n    cli"
    assert source.count(window) == source.count(sleep) == 1
    source = source.replace(window, window+"\n    int 39\n    int 255")
    source = source.replace(sleep, """    cmp byte [rel retry], 0
    jne .sleep
    mov byte [rel retry], 1
    jmp .wake
.sleep:
    mov byte [rel retry], 0
    inc qword [rel retries]
    sti
    hlt
.wake:
    cli
    int 39
    int 255""")
    (root/"probe.asm").write_text(source+"\nsection .bss\nalignb 8\nretries: resq 1\nretry: resb 1\n")
    (root/"arch").symlink_to(Path("arch").resolve())
    (root/"user").symlink_to(Path("user").resolve())
    (root/PAIRED_BUILD).mkdir(parents=True)
    (root/BUILD/"memcpy.o").symlink_to((BUILD/"memcpy.o").resolve())
    for path in PAIRED_BUILD.iterdir():
        if path.name != "kernel.elf":
            (root/path).symlink_to(path.resolve())
    with chdir(root):
        subprocess.run(["nasm", "-f", "elf64", "probe.asm", "-o", BUILD/"cpu.o"], check=True)
        subprocess.run(["ld.lld", "-nostdlib", "-static", "--wrap=memcpy", "-s", "-T",
                        "arch/x86_64/kernel.ld", "-o", PAIRED_BUILD/"kernel.elf",
                        PAIRED_BUILD/"kernel.o", BUILD/"cpu.o", BUILD/"memcpy.o"], check=True)
        folder = root/"guest"
        folder.mkdir()
        prepare_workspace(folder, paired=True)
        kernel = locate(folder)

    def snapshot(g):
        retries = int.from_bytes(memory(g, folder, kernel["retries"], 8), "little")
        return counts(g, folder, kernel), retries

    # Use the existing boot injection to suppress the timer unmask store.
    # Neither the CPU count reaching zero nor spurious delivery suffices.
    stages, notices = [], []
    with machine(folder, "masked", [kernel]+[None]*6, notices, stages) as (g, vm, _):
        end = time.monotonic()+15
        while not notices:
            assert vm.poll() is None and time.monotonic() < end
            time.sleep(.03)
        assert stages == [0xb0, 0xb3, 0xb5] and "(B5)" in notices[0], (stages, notices)
        refused(g, lambda a, n: memory(g, folder, a, n), kernel, "B5", "masked")
        (pic, apic), retries = snapshot(g)
        assert pic == apic and pic > 1 and retries == 0, (pic, apic, retries)
        print("PASS spurious masked timer", notices, "deliveries each", pic)

    stages, notices = [], []
    with machine(folder, "spurious", [], notices, stages) as (g, vm, _):
        g.verify("boot")
        check_routes(g, folder, kernel)
        before, start = snapshot(g)
        g.repeat()  # One key-down needs genuine deadlines. Key-up must stop it.
        end = time.monotonic()+8
        while True:
            g.execute("stop")
            registers = g.execute("human-monitor-command", **{"command-line": "info registers"})
            if "HLT=1" in registers:
                assert int(re.search(r"RIP=([a-f0-9]+)", registers)[1], 16) == kernel["idle.wake"], registers
                break
            assert time.monotonic() < end, "missing idle halt"
            g.execute("cont")
            time.sleep(.02)
        after, finish = snapshot(g)
        assert finish > start and after[0] == after[1] and min(after) > max(before)
        # A zero return leaking to service_interrupt would advance the legacy clock.
        assert memory(g, folder, kernel["kernel::pit_ns"], 8) == bytes(8)
        print("Real sleeps after simulated zero returns", start, finish, "counters", before, after)
        g.execute("cont")
        g.submit("device", "echo awake", "awake")
        g.type("shutdown\n")
        assert vm.wait(timeout=15) == 0 and not notices, notices
    print("PASS spurious boot, idle retry, deadlines and device input")


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with assertions enabled")
    for exercise in (paired, controlled):
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            exercise(Path(tmp).resolve())
