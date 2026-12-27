"""Check the paired kit when the optional pointer role cannot be filled."""
from hashlib import sha256
from pathlib import Path
import tempfile

from bundle import BUILD
from mvp_vm import FUNCTIONAL, select_profile
from regression_timeline import phase
from test_boot import memory, symbols
from test_grid import BANNER, PROMPT, editor_rows, move_pointer
from test_hardware_move import A, profile
from test_input_recovery import exit_on_reply, headers, input_resources
from test_input_selection import shutdown
from test_offline import NOTE, machine, stored
from test_offline_functional import install
from test_pci import inventory
from test_shared import check_saved
from test_system import button, guest, point_at


TABLET, MOUSE = 0x0980, 0x0902
# Expected (slot, class) on the root bus and class behind the marked port.
LAYOUTS = {
    "spare-only": ([], TABLET),
    "conflict": ([(0x15, TABLET)], TABLET),
    "duplicate": ([(0x0b, TABLET), (0x15, TABLET)], TABLET),
    "empty-port": ([(0x15, TABLET)], None),
    "mouse-primary": ([(0x15, MOUSE)], TABLET),
    "mouse-spare": ([(0x15, TABLET)], MOUSE),
}


def layout(case):
    args = profile(A)
    primary, = [v for v in args if v.startswith("virtio-tablet-pci,") and "bus=" not in v]
    spare, = [v for v in args if v.startswith("virtio-tablet-pci,") and "bus=pointing," in v]
    # Keep the root ports in place even when their devices are missing.
    if case in ("spare-only", "empty-port"):
        i = args.index(primary if case == "spare-only" else spare)
        assert args[i-1] == "-device"
        del args[i-1:i+1]
    elif case == "conflict":
        port, = [v for v in args if v.startswith("pcie-root-port,id=pointing,")]
        assert ",port=70,slot=70," in port
        args[args.index(port)] = port.replace(",slot=70,", ",slot=72,")
    elif case in ("mouse-primary", "mouse-spare"):
        target = primary if case == "mouse-primary" else spare
        args[args.index(target)] = target.replace("virtio-tablet-pci", "virtio-mouse-pci")
    else:
        assert case == "duplicate" and "addr=15.0" in primary
        args.extend(["-device", primary.replace("addr=15.0", "addr=0b.0")])
    return args


def check_layout(g, case):
    root, = g.execute("query-pci")
    pointers = [(address, parent, kind) for address, parent, device, kind in inventory(root["devices"])
                if device == 0x10521af4 and kind in (TABLET, MOUSE)]
    expected, spare = LAYOUTS[case]
    direct = sorted((address, kind) for address, parent, kind in pointers if not parent)
    assert direct == [(0x80000000 | slot << 11, kind) for slot, kind in expected], pointers
    parked = [(parent, kind) for _, parent, kind in pointers if parent]
    assert parked == ([] if spare is None else [(0x80000000 | 0x16 << 11, spare)]), pointers
    print("Pointers", case, pointers, flush=True)


def journey(folder, case):
    name = "layout-"+case
    phase(name)
    before, _, boot = install(folder, name=name+"-install")
    disk = folder/"volume-0.img"
    images = {role: symbols(folder, role) for role in ("kernel", "pointer")}
    k = images["kernel"]
    with machine(folder, name, layout(case), debug=True) as (g, vm):
        check_layout(g, case)
        keyboard = input_resources(g, folder, k, 9)

        def absent(index):
            # Same paired device records checked by input_resources and no_standby.
            record = memory(g, folder, k["kernel::devices"]+120*index, 104)
            assert len(record) == 104 and not any(record), (case, index)

        absent(7)  # Dormant or missing spare.
        single = case == "empty-port"
        if single:
            primary = input_resources(g, folder, k, 11)
        else:
            absent(5)
        g.clear("empty")
        g.edit("editor", f"edit @{NOTE}", "base")
        g.type("kept ")
        left, right = g.lines, [BANNER, PROMPT]
        left[-6:] = editor_rows("kept base", column=5)
        g.verify("draft")
        g.key("ctrl", "ret")
        g.verify_pair("peer", 1, left, right)
        g.type("echo liv")
        right[-1] += "echo liv"
        headers(g, "two-drafts", "Zosimos  /  Terminal" if single else "Pointer offline", left, right, 1)
        if single:
            point_at(g, "primary", 300, 505)
            exit_on_reply(folder, images, "pointer", lambda: button(g, True))
            headers(g, "offline", "Pointer offline", left, right, 1)
            button(g, False)
        else:
            move_pointer(g, 300, 505)
            button(g, True)
            button(g, False)
        # A click must not switch terminals. F11 cannot revive a missing pointer.
        g.key("f11")
        g.type("e")
        right[-1] += "e"
        title = "Pointer offline"
        headers(g, "typing", title, left, right, 1)
        g.key("ret")
        right += ["live", PROMPT]
        headers(g, "response", title, left, right, 1)
        g.key("ctrl", "bracket_right")
        headers(g, "select", title, left, right, 0)
        g.key("ctrl", "s")
        left = left[:-6]+["saved revision 2 (durable)", PROMPT]
        headers(g, "saved", title, left, right, 0)
        assert input_resources(g, folder, k, 9) == keyboard
        absent(7)
        if single:
            assert input_resources(g, folder, k, 11, retired=True) == primary
        else:
            absent(5)
        print("Primary pointer", "retired" if single else "absent", "spare unused, original keyboard active", flush=True)
        shutdown(g, vm)
    after = stored(disk)
    check_saved(before, after, b"kept base")
    with guest(folder, name+"-cold", A) as (g, vm):
        g.submit("read", f"read @{NOTE}", "kept base")
        g.submit("greet", "greet", "Hello from a local application!")
        point_at(g, "restored", 300, 505)
        shutdown(g, vm)
    assert stored(disk) == after and sha256((folder/"boot.img").read_bytes()).digest() == boot
    print("PASS", name, "keyboard retained, editor saved once, cold pointer and reads", flush=True)


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run with Python assertions enabled")
    select_profile(FUNCTIONAL)
    for case in LAYOUTS:
        with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
            journey(Path(tmp).resolve(), case)
