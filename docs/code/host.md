# Image building and host tests

These Python helpers run on the build host. The Makefile provides the compiled files, firmware location and QEMU flags. For the normal graphical image, see the [paired guest checks](desktop.md#tests-to-follow). The serial harness below boots its own fixtures.

## [tools/bundle.py](../../tools/bundle.py)

### [`pack`](../../tools/bundle.py#L60)

Map public selectors to compiled ELF basenames in `programs`. Boot services keep fixed archive names for the loader and init. For applications, [sort the selectors and assign keys](../../tools/bundle.py#L71-L97) in the private `app.N` namespace. Each selector gets its own version 2 [index record](../guides/boot-and-memory.md#boot-application-index), including the action declared by the binary and a diagnostic label that `labels` can override.

Multiple selectors for the same application binary share one key and one archive member. For example, the [process-control fixture](../../tools/test_grid.py#L1103) launches `busy` and `park` from the same image. Both see their own full selector. The shell boot role keeps its separate entry even in this fixture. The builder rejects publishing a boot service by its binary name as an application.

### [`make_image`](../../tools/bundle.py#L108)

With `paired=True`, [`make_image`](../../tools/bundle.py#L108-L126) requires a mount policy and adds the coordinator, alternate keyboard and pointer builds. [`check_set`](../../tools/bundle.py#L33-L42) checks the full set of offline prerequisites and allowed diagnostic substitutions. [`pin_kit`](../../tools/bundle.py#L44) embeds the kernel and archive digests in the EFI image. The [loader](loader.md#efi_main) checks the pair again before using either the primary or recovery set.

The archive must fit in the loader's 4 MiB buffer. The builder writes a 64 MiB bootable FAT image at `path`, replacing its contents.

**[Lines 120–122](../../tools/bundle.py#L120-L122)** pack CRC32 as a little-endian 32-bit integer. In the corruption test, flipping a bit at byte 512 **after** computing the checksum changes the first payload byte while retaining the original checksum.

```python
crc = struct.pack("<I", zlib.crc32(archive))
if corrupt:
    archive = archive[:512] + bytes([archive[512] ^ 1]) + archive[513:]
```

**[Lines 131–147](../../tools/bundle.py#L131-L147)** size and format the destination, create the firmware boot path and copy the loader, kernel, archive and checksum. The paired build also writes the `SAFE.*` copies used by the [offline boot path](../manual/03-boot.md#offline-driver-availability). In an ordinary image `missing_kernel` skips the kernel copy to test the loader’s diagnostic.

```python
with path.open("wb") as disk:
    disk.truncate(64 * 1024 * 1024)
mtools("mformat", "-F", "-v", "ZOSIMOS", "::")
mtools("mmd", "::/EFI", "::/EFI/BOOT")
if paired:
    mtools("mcopy", "-", "::/EFI/BOOT/BOOTX64.EFI", payload=loader)
    mtools("mcopy", "-", "::/SAFE.ELF", payload=executable)
    mtools("mcopy", "-", "::/SAFE.TAR", payload=archive)
    mtools("mcopy", "-", "::/SAFE.CRC", payload=crc)
else:
    mtools("mcopy", binaries / "BOOTX64.EFI", "::/EFI/BOOT/")
if paired:
    mtools("mcopy", "-", "::/KERNEL.ELF", payload=executable)
elif not missing_kernel:
    mtools("mcopy", binaries / kernel, "::/KERNEL.ELF")
mtools("mcopy", "-", "::/BOOT.TAR", payload=archive)
mtools("mcopy", "-", "::/BOOT.CRC", payload=crc)
```

### [`make_image.mtools`](../../tools/bundle.py#L128)

Runs one mtools command against the image path captured from `make_image`. `-i` points the tool at that disk file. The argument list passes paths as separate arguments. `input=payload` supplies bytes to commands such as `mcopy -`, avoiding intermediate tar and CRC files. `check=True` raises on a failed command.

```python
def mtools(command, *args, payload=None):
    subprocess.run([command, "-i", path, *args], input=payload, check=True)
```

## [tools/test.py](../../tools/test.py)

### [`Serial.__init__`](../../tools/test.py#L33)

Keeps the QEMU subprocess and its open binary log together. `pending` begins as an empty byte string. It holds bytes already read and logged that a future expectation still needs to consume.

```python
def __init__(self, process, log):
    self.process = process
    self.log = log
    self.pending = b""
```

### [`Serial.expect`](../../tools/test.py#L38)

Waits for a marker in the serial stream and returns the bytes before its first occurrence. The marker itself is consumed. Any bytes after it remain in `self.pending` for the next check.

**[Lines 39–44](../../tools/test.py#L39-L44)** encode the marker once and use a single monotonic deadline. A VM that keeps printing unrelated data cannot extend the timeout indefinitely.

```python
marker = text.encode()
deadline = time.monotonic() + timeout
while marker not in self.pending:
    remaining = deadline - time.monotonic()
    if remaining <= 0 or not select.select([self.process.stdout], [], [], remaining)[0]:
        raise AssertionError(f"timeout awaiting {marker!r} in {self.log.name}: {self.pending[-600:]!r}")
```

**[Lines 45–49](../../tools/test.py#L45-L49)** read up to 4,096 bytes at a time. An empty read signals VM exit. Every chunk goes into both the transcript and the pending buffer, so a marker may cross a read boundary.

```python
chunk = os.read(self.process.stdout.fileno(), 4096)
if not chunk:
    raise AssertionError(f"VM exited awaiting {marker!r}: {self.pending[-600:]!r}")
self.log.write(chunk)
self.pending += chunk
```

**[Line 50](../../tools/test.py#L50)** uses `partition` to split the first match without dropping the beginning of the next response. Failures include a tail of the pending data for diagnosis.

```python
before, _, self.pending = self.pending.partition(marker)
```

### [`Serial.quiet`](../../tools/test.py#L53)

Check that no buffered or newly arrived bytes follow the final expected marker for 400 ms. This covers several idle retry intervals.

### [`Serial.prompt`](../../tools/test.py#L57)

Consumes the exact version banner, CRLF and first `zosimos> ` prompt. The bytes before this marker can contain variable firmware output. Later commands check just the prompt because the shell prints its banner only once.

```python
def prompt(self):
    self.expect("Zosimos v0.1\r\nzosimos> ")
```

### [`Serial.command`](../../tools/test.py#L60)

Sends an encoded command followed by carriage return, flushes the pipe and collects everything through the next prompt. The comparison includes the shell's echoed keystrokes, its line ending and the program's output.

```python
def command(self, line, expected, *, echoed=None):
    raw = line if isinstance(line, bytes) else line.encode()
    self.process.stdin.write(raw + b"\r")
    self.process.stdin.flush()
    got = self.expect("zosimos> ")
    transcript = (raw if echoed is None else echoed.encode()) + b"\r\n" + expected.encode()
    if got != transcript:
        raise AssertionError(f"{line!r}: expected {transcript!r}, got {got!r}")
```

The optional `echoed` argument describes what should actually appear on the wire. For example, the Delete input byte produces a backspace, space and backspace on output. A mismatch raises with both byte strings.

### [`boot`](../../tools/test.py#L71)

The [context manager](../../tools/test.py#L70-L82) records the phase and attaches a read-only boot image. With `boot_slot` set it places that drive at the requested PCI address. The serial harness connects through standard I/O. By default the log in `build/<name>.log` includes QEMU diagnostics in the same stream. With `log_stderr` the diagnostics go directly to the log and bypass transcript matching.

```python
@contextmanager
def boot(name, image, devices=(), *, env=None, log_stderr=False, boot_slot=None):
    report_phase(name)
    drive = f"format=raw,readonly=on,if=virtio,file={image}"
    media = ["-drive", drive]
    if boot_slot is not None:
        media = ["-drive", f"format=raw,readonly=on,if=none,id=selected,file={image}",
                 "-device", f"virtio-blk-pci,disable-legacy=on,drive=selected,addr={boot_slot:02x}.0,bootindex=1"]
    cmd = [os.environ["QEMU"], *shlex.split(os.environ["QEMU_FLAGS"]), *devices, *media]
    with (BUILD / f"{name}.log").open("wb") as log, subprocess.Popen(
        cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env,
        stderr=log if log_stderr else subprocess.STDOUT
    ) as vm:
```

**[Lines 83–91](../../tools/test.py#L83-L91)** guarantee cleanup even when an assertion fails. Ask QEMU to terminate, allow three seconds and force termination if necessary. Waiting collects the process. The [PASS line](../../tools/test.py#L92) is reached on normal completion.

```python
try:
    yield Serial(vm, log)
finally:
    vm.terminate()
    try:
        vm.wait(timeout=3)
    except subprocess.TimeoutExpired:
        vm.kill()
        vm.wait()
```

### [`main`](../../tools/test.py#L95)

Checks for a combined OVMF file, then runs 15 guest boots. Each variant reuses `build/test.img` after the previous VM has stopped.

**[Lines 99–132](../../tools/test.py#L99-L132)** check ordinary boot, help, echo, editing, whitespace, unknown and reserved names and a full 256-byte command. They also check quoting, rejection of overflow and recovery at the next prompt.

```python
with boot("normal", BUILD / "zosimos.img") as serial:
    serial.expect("Zosimos kernel: firmware exited")
    if local_timer:
        # Without this setup the prompt can still answer while the clock is
        # stopped. The message confirms setup, not that time keeps advancing.
        startup = serial.expect("Zosimos kernel: starting init\r\n")
        if b"Zosimos kernel: Q35 local timer\r\n" not in startup:
            raise AssertionError("local timer setup was not confirmed before init started, so timeouts and "
                                 f"preemption may not work, see {serial.log.name}: {startup!r}")
    serial.prompt()
    serial.command("help", "help [command]   show usage\r\necho [words]     print words\r\n"
                   "ls @  collections  storage  bind  workspace\r\npwd  cd  ls  mkdir  info  read  write\r\n"
                   "edit  copy  move  remove  open\r\n")
    serial.command("help write", 'write path "text"\r\nCreate or replace a document.\r\n')
    serial.command("write note", 'write path "text"\r\nCreate or replace a document.\r\n')
    serial.command("help exit", "No help for that name. Try help.\r\n")
    serial.command("echo hello", "hello\r\n")
    serial.command("echo", "\r\n")
    serial.command("echo helo\x7flo", "hello\r\n", echoed="echo helo\b \blo")
    serial.command("  echo   a  b ", "a b\r\n")
    serial.command("   ", "")
    serial.command("unknown", "Unknown command. Type help for a list.\r\n")
    serial.command("init", "Unknown command. Type help for a list.\r\n")
    serial.command("echo " + "x"*251, "x"*251 + "\r\n")
    serial.command('echo "a   b" "" c', "a   b  c\r\n")
    serial.command(r'echo a\ b "x\"y"', 'a b x"y\r\n')
    serial.command('echo "incomplete', 'Close the double quote with ".\r\n')
    serial.command("echo 'incomplete", "Close the single quote with '.\r\n")
    serial.command("echo incomplete\\", "Trailing backslash. Use \\\\ to write one.\r\n")
    serial.command('""', "Use a command name of 1 to 255 bytes.\r\n")
    serial.command("x"*256, "Use a command name of 1 to 255 bytes.\r\n")
    serial.command("clear", "Use clear in a graphical grid shell.\r\n")
    serial.command("echo " + "x"*252, "Line too long. Use up to 256 characters.\r\n", echoed="echo " + "x"*251)
    serial.command("echo x\ty", "Unsupported input. Use printable ASCII.\r\n", echoed="echo x")
```

**[Lines 137–158](../../tools/test.py#L137-L158)** test a 128-word shell line, access restrictions, exact 255-byte selectors, missing names, a quoted selector and signed exit codes. Two different probe binaries share the label `shell`. Each reports its own marker and the full selector. The host compares every byte. Each deliberate fault is followed by a successful echo.

```python
programs = {name: name for name in ("init", "console", "shell", "echo")}
diagnostics = dict(programs, probe="probe", fault="fault", spin="spin")
diagnostics["argument probe"] = "probe"
prefix = "x" * 254
first, second = prefix + "A", prefix + "B"
targets = {**diagnostics, "e": "echo", first: "probe", second: "alternate-probe"}
make_image(variant, targets, labels={first: "shell", second: "shell"})
with boot("isolation", variant) as serial:
    serial.prompt()
    # A one-byte selector leaves room for 127 one-byte words and a final space.
    serial.command("e " + "x " * 127, " ".join(["x"] * 127) + "\r\n")
    serial.command("probe", "access checks passed\r\n")
    serial.command(first, f"first: {first}\r\n")
    serial.command(second, f"second: {second}\r\n")
    for missing in (prefix, prefix[:99], "app.0", "apps", "shell", "console", "init"):
        serial.command(missing, "Unknown command. Type help for a list.\r\n")
    serial.command("""'argument probe' "" "a  b" 'say "hi"' ''""", "arguments preserved\r\n")
    for mode, code in (("negative", -6), ("denied", -2), ("minimum", -(1 << 63)), ("maximum", (1 << 63)-1)):
        serial.command(f"probe {mode}", f"command exited with code {code}\r\n")
    for target in ("kernel", "startup", "guard", "instruction"):
        serial.command(f"fault {target}", "Command faulted. Check for changes.\r\n")
        serial.command("echo alive", "alive\r\n")
```

**[Lines 175–206](../../tools/test.py#L175-L206)** substitute `exercise` for the shell and use the test build of init for its statistics grant. The direct launch test must report 255 preserved arguments before the workers start. Sorting the two pairs separately allows either worker to lead while requiring both to start before either finishes. The test then checks recovery and exactly 32 successful echo lines in 64 cycles. The final markers require a write over the returned endpoint and completion of all cleanup checks. The harness checks all 700 bytes written through a named endpoint and verifies that the silent and redirected children emit no bytes on the console. After the circular wait checks, it requires all three [object checks](diagnostics.md#exercise_objects) in order with no intervening output. The last marker confirms that the oldest pending call was served first.

```python
make_image(variant, dict(diagnostics, init="test-init", console="quiet-console", shell="exercise", worker="exercise"))
with boot("scheduler", variant) as serial:
    serial.expect("Zosimos kernel: starting init\r\n")
    if serial.expect("full diagnostic queue and retained service exits passed\r\n", timeout=10):
        raise AssertionError("diagnostic queue drained or silent child wrote output")
    serial.expect("private launch memory passed\r\n")
    serial.expect("arguments preserved\r\n255 arguments preserved\r\n")
    output = serial.expect("preemption passed\r\n")
    lines = output.splitlines()
    if (sorted(lines[:2]) != [b"spin A started", b"spin B started"] or
            sorted(lines[2:]) != [b"spin A finished", b"spin B finished"]):
        raise AssertionError(f"workers did not overlap: {lines!r}")
    serial.expect("ordinary reply at capacity\r\ncapacity recovered\r\n")
    cycles = serial.expect("64 cycles: frames and handles reclaimed\r\n")
    if cycles != b"cycle\r\n"*32:
        raise AssertionError(f"unexpected child output: {cycles!r}")
    serial.expect("structured completion passed\r\n")
    serial.expect("endpoint received\r\ncapability transfer and cleanup passed\r\n")
    data = serial.expect("\r\nnamed grants and fallible I/O passed\r\n")
    if data != b"z" * 700:
        raise AssertionError(f"unexpected large write: {data!r}")
    serial.expect("branch revocation and lifetime passed\r\n")
    leaked = serial.expect("explicit output passed\r\n")
    if leaked:
        raise AssertionError(f"unexpected console bytes during output tests: {leaked!r}")
    serial.expect("circular waits rejected\r\n")
    unexpected = serial.expect("object isolation and read-only access passed\r\n"
                               "object delegation and revocation passed\r\n"
                               "object reuse and fault cleanup passed\r\n")
    if unexpected:
        raise AssertionError(f"unexpected output during object tests: {unexpected!r}")
    serial.expect("oldest pending call passed\r\n")
```

**[Lines 162–173](../../tools/test.py#L162-L173)** withhold serial input while the [event test](../../user/events/main.odin) observes an exit and then blocks in a read. After two delayed writes the host injects `x`. It waits for the guest to begin a wait without a deadline, pauses for 250 ms and sends `y` to check that the clock advanced during idle.

```python
make_image(variant, dict(programs, shell="events", writer="events"))
with boot("events", variant) as serial:
    serial.expect("wait snapshots and deadlines passed\r\nwaiting for input or exit\r\n")
    serial.expect("delayed writer\r\nexit collected before input\r\n")
    serial.expect("blocking read\r\ndelayed writer\r\n")
    serial.process.stdin.write(b"x")
    serial.process.stdin.flush()
    serial.expect("one byte consumed\r\nwaiting without a deadline\r\n")
    time.sleep(0.25)
    serial.process.stdin.write(b"y")
    serial.process.stdin.flush()
    serial.expect("idle clock advanced\r\n")
```

The [recovery image](../../tools/test.py#L208-L227) uses a test build of the interactive shell. The host distinguishes a clean exit, a page fault and an exit with code −6, then compares a complete echo transcript after each replacement. A worker observes its owner's death before launching echo. On the last attempt the host sends the trigger only after init reports exhaustion.

The [repeated failure images](../../tools/test.py#L246-L261) assert exact counts for a faulting shell, a missing binary and a 20-attempt resource check. See the [expected logs](../guides/lab.md#serial-logs).

**[Lines 263–274](../../tools/test.py#L263-L274)** replace the console and then init with faulting programs to check fatal diagnostics. Two final images omit the kernel or corrupt the archive to check the loader's error paths.

```python
for role in ("console", "init"):
    make_image(variant, {**programs, role: "fault"})
    with boot(f"fatal-{role}", variant) as serial:
        serial.expect("user exception vector=000000000000000e")
        serial.expect(f"essential service failed: {role}\r\n")
for name, options, message in [
    ("missing", {"missing_kernel": True}, "missing or unreadable kernel"),
    ("corrupt", {"corrupt": True}, "damaged boot bundle"),
]:
    make_image(variant, {"init": "init"}, **options)
    with boot(name, variant) as serial:
        serial.expect(f"loader: {message}")
```

[Back to the function index](README.md)
