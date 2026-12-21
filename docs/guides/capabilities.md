# Using capabilities in Zosimos

How can a program print a line without being able to read what you type next? The shell gives it access to **one operation on one destination**. Reading the keyboard would require a separate grant.

A **capability** combines a reference to a resource with permission to use it in specific ways. In Zosimos, each running program is a *task* with its own table of capabilities. The kernel protects that table. A task can use an entry, but it cannot edit the entry to give itself more rights.

Start with [two shell experiments](#try-it-in-the-shell). To write code, go on to [use a grant in Odin](#use-a-grant-in-odin), [build a document reader](#build-a-document-reader) or [give a child access](#give-a-child-access). The examples use native ABI 22.

## Try it in the shell

From a [source checkout with the build tools installed](../../README.md#try-the-prototype), run `make run`. This starts the serial shell with disposable storage. Type the part after each prompt in the host terminal.

```text
zosimos> write note "hello world"
saved revision 1 (volatile)
zosimos> echo note
note
zosimos> open note with echo
Choose an app that reads documents.
zosimos> open note with files
hello world
```

The word `note` appears in every command. Who gets to use it as a filename?

- **`write note "hello world"`** asks the shell to prepare a new document. The file tool gets [permission to create that one name](../design/decisions.md#068--publish-new-documents-on-first-save). It saves the text without needing access to the whole directory.
- **`echo note`** gives [echo](../../user/echo/main.odin) the four letters `note` and a way to print. It has no directory in which to look up that name.
- **`open note with echo`** asks the shell to launch a document reader. The launcher checks the selected program's [declared actions](../../shared/catalog/catalog.odin). It refuses this request before starting `echo`.
- **`open note with files`** works because [files](../../user/files/actions) declares the read action. The [shell](../../user/shell/namespace.odin) looks up `note` in a directory it can already use and obtains read-only access to that document. The reader receives that access and output. It gets no path argument, parent directory or permission to save.

Now try the **same path in two shells**. Continue in the same session.

```text
zosimos> mkdir demo
zosimos> workspace demo
Zosimos v0.1
zosimos> ls @
@project
zosimos> read @home/note
not found
Check names with ls or collections.
zosimos> exit
zosimos> read @home/note
hello world
```

The nested shell knows `demo` as `@project`. It has no `@home` binding. Here, “not found” tells you about the names available **in this workspace**. The document still exists. After `exit`, the parent shell resolves the same text using its own grants. Press **Ctrl+C** in the host terminal to stop this serial VM.

This is **least authority** in practice. Give a reader one document, a project tool the directory it needs, and `echo` just an output destination. Consider combinations too. Read-only access protects the original from changes through that grant. A reader with output can still send anything it reads to that destination.

## Use a grant in Odin

In Zosimos, the console is a separate program that provides a service. To print, `echo` sends it a message asking it to perform an operation called a *method*. Here is a simplified version of that write, using `rt` for the [native runtime](../../shared/native/) and `protocol` for the [shared protocol](../../shared/protocol/).

```odin
output := rt.handle(protocol.OUTPUT)
if output < 0 { rt.exit(1) }
if _, status := rt.write_all(output, "hello\r\n"); status != 0 { rt.exit(1) }
```

| Term | What it means in this write |
|---|---|
| **Grant** | The launcher placed a capability in this task's table when it started the program. |
| **Label** | `protocol.OUTPUT` is the string `"os.output"` on the read-only startup page. It tells the runtime which grant to find. |
| **Handle** | The positive integer returned by `rt.handle` selects that entry in this task. Looking it up twice uses the same slot. |
| **Endpoint** | The kind of capability in the slot. It lets the program call one method of one task, here `WRITE` on the selected output service. |
| **Reply contract** | A successful write returns a value, the number of bytes accepted. Other endpoints can return a new handle instead. |

The [write helper](../../shared/native/io.odin) asks the kernel to call `WRITE` and requires a value reply. Trying `READ` with this handle fails with `DENIED` before the service sees the message.

The service can accept just the first few bytes. `write_all` retries the remainder and waits for space if needed. The example exits on an error, so it ignores the first return value with `_`. If you plan to resume, keep that count to avoid repeating bytes the service already accepted. For the common case, `rt.write(text)` looks up `os.output` and calls `write_all` for you.

**What if another task guesses the number?** Suppose `output` is 7. If another task uses 7, the kernel looks in *that task's* table. It might find an unrelated entry or reject the number. Sending 7 as ordinary data gives the recipient no new entry. Even within one task, closing a slot changes its [generation](../manual/06-capabilities-and-ipc.md#61-handles), so a saved number cannot reach the next occupant.

## Build a document reader

This optional exercise adds a **bundled** command. [Installed personal commands](local-applications.md#run-an-installed-command) currently receive output only. In a development checkout, create `user/peek/actions` containing this single line.

```text
read-document-v1
```

Create `user/peek/main.odin` alongside it. Start reading at `user_main`. It looks up the document, asks `show` to print it and closes the handle. For simplicity, `show` rejects documents larger than one storage reply (456 bytes).

```odin
package peek

import "os:abi"
import rt "os:native"
import fs "os:storage"

show :: proc "contextless" (doc: int) -> int {
    info, status := fs.stat(doc)
    if status != 0 { return status }
    if info.length > fs.CHUNK { return abi.NO_SPACE }

    _, data, rc := fs.rpc(doc, {action = .Read, revision = info.revision})
    if rc != 0 { return rc }
    if u64(len(data)) != info.length { return abi.INVALID }

    // Output uses the same message page as the storage reply.
    buf: [fs.CHUNK]u8
    n := copy(buf[:], transmute([]u8)data)
    if _, err := rt.write(string(buf[:n])); err != 0 { return err }
    _, err := rt.write("\r\n")
    return err
}

@(export)
user_main :: proc "c" () -> ! {
    doc := rt.read_document()
    if doc == abi.NOT_FOUND {
        rt.write("Use open path with peek.\r\n")
        rt.exit(1)
    }
    if doc < 0 { rt.exit(doc) }
    status := show(doc)
    rt.close(doc)
    rt.exit(status)
}
```

Append `peek` to the `PROGRAMS` line in the [Makefile](../../Makefile). Run `make run` again. The new VM starts with empty working storage.

```text
zosimos> write note "hello world"
saved revision 1 (volatile)
zosimos> peek note
Use open path with peek.
command exited with code 1
zosimos> open note with peek
hello world
```

The **same executable** ran twice. Its declaration says it understands the action. Only the second launch supplies `os.document.read.v1`, which [`rt.read_document()`](../../shared/native/command.odin) looks up by name. The first run exits with the code we chose for a missing grant.

Three details matter when adapting the example.

1. **Check the revision.** Another writer can change the document between `stat` and `Read`. The [provider](../../shared/store/session.odin) returns `fs.CONFLICT` if the requested revision no longer matches.
2. **Keep bytes you still need.** The string from [`fs.rpc`](../../shared/storage/client.odin) points into the task's reusable message buffer. Copy it before the next call overwrites it. For larger files, follow the offset loop in [`files.show`](../../user/files/main.odin).
3. **Release what you own.** `rt.close(doc)` drops this reference. Exit releases remaining handles, including output. A long-running program should close finished sessions promptly to free slots.

### Who enforces read-only access?

The kernel checks the endpoint and method. The filesystem uses that method to find the session, the document and the allowed actions. A write request can therefore pass the kernel's checks and still get `DENIED` from the filesystem. The [diagnostic reader](../../user/checknote/main.odin) tests this by attempting a replacement.

**A label alone cannot make a writable grant read-only.** A launcher with directory access can request `fs.open(dir, .Open, "note", write=false)` and pass the resulting document endpoint. Duplicating a writable endpoint would give the recipient the same write access.

## Give a child access

A launcher needs its own launch endpoint and the endpoint it wants to share. This fragment runs in a parent such as the serial shell, which already has `os.launcher` and `os.output`. A command like `peek` lacks launch authority.

```odin
launcher := rt.handle(protocol.LAUNCHER)
output := rt.handle(protocol.OUTPUT)
if launcher < 0 || output < 0 { rt.exit(1) }
grants := []rt.Grant{{protocol.OUTPUT, output}}
command := rt.launch_command(launcher, grants, "echo", "hello")
if command.child < 0 { rt.exit(2) }
result, status := rt.wait_command(command)
if status != 0 { rt.exit(3) }
if result.kind != .Exited || result.exit_code != 0 { rt.exit(4) }
```

Giving another task some of your authority is called **delegation**. Follow the two directions of this launch.

1. **Parent to child.** The runtime makes a dedicated copy of the output endpoint and offers it through the kernel. Init, the system launcher, accepts a copy, installs a copy in the child and closes its temporary one. The parent keeps its original and the dedicated copy.
2. **Init to parent.** In its reply, init **moves** a one-use wait handle to the parent. Only the new owner can collect the child's outcome. Stopping a task requires [separate authority](../manual/13-shell-and-commands.md#1311-stopping-a-command).

### Why keep the extra copy?

Imagine a command that passes output to a helper before exiting. Each level below represents a copy of the endpoint above it.

```text
parent's output
    └── copy kept by the parent for this command
            └── command's output
                    └── helper's copy
```

When the command exits, the helper's copy survives and stays linked to the parent's retained copy. [`rt.wait_command`](../../shared/native/command.odin) collects the result and **revokes all descendants** of that retained copy before closing it. A late write through the helper's copy gets `CLOSED`. The parent can still print the prompt.

| If you need to… | Use… |
|---|---|
| Start a child without external grants | `rt.launch`. Pair a successful launch with `rt.wait` to collect the result. |
| Pass output or other named endpoints without automatic withdrawal | `rt.launch_with_output` or `rt.launch_on`, then `rt.wait`. Copies keep their original rights. |
| Limit output to one command | `rt.launch_command` and `rt.wait_command`. Only the output branch gets this automatic cleanup. |
| Launch a declared reader | `rt.read_document_command(launcher, output, doc, app)` with an already read-only document, then `rt.wait_command`. |
| Withdraw one delegation yourself | Keep a separate `rt.duplicate` for it, delegate from that copy, then call `rt.revoke_descendants` on the retained copy before closing it. |

Revocation stops future calls and cancels queued calls through the affected copies. A service can still finish a call it already received. Revocation cannot take back bytes or undo a save. A newly opened document has its own endpoint tree. For temporary access covering a directory **and** documents opened through it, use the filesystem's [scoped view and withdrawal right](../manual/14-storage.md#scoped-access).

## Diagnose a failure

| Observation | What to check |
|---|---|
| `rt.handle` returns `NOT_FOUND` | Did the launcher supply that exact label? Look at grants separately from arguments. |
| A call returns `DENIED` | Check the saved handle, method, reply contract and the service's rights for this session. |
| A lookup succeeds but the call returns `CLOSED` | The original slot can still record a revoked endpoint or a lost service. Close it and obtain a fresh grant from an authorized source. |
| `rt.handle` returns `CLOSED` | The startup grant was released locally or moved away. Looking up the same label cannot restore it. |
| A copy or handle-returning call fails with `NO_SPACE` | Check for unclosed handles, including revoked ones. A handle reply needs a free slot before delivery. |
| A parent waiting for a child gets `DEADLOCK` | Does the child need a reply from the parent? If the parent provides the output service, [handle writes while waiting](../code/abi.md#choosing-output). |

## Check the boundaries

Run `make test` to exercise [an output-only program trying to read](../../user/probe/main.odin) and [a revoked branch beside a live sibling](../../user/exercise/lifetime.odin). The [lab](lab.md#1-trace-a-command) explains the log markers. The separate [grid tests](../../tools/test_grid.py) include `check_document_action` for write denial and `check_command_output` for a helper that outlives its parent.

For the complete rules, see [Capabilities and IPC](../manual/06-capabilities-and-ipc.md). To implement the other side of a call, see [Writing a service](../manual/08-native-runtime-and-apps.md#89-writing-a-service). For the prototype's trust assumptions, see [Security model](../manual/15-security-model.md).
