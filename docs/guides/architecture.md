# How a command runs

At the [serial prompt](../../README.md#serial-shell), `zosimos> echo hello` and the reply `hello` come from two different programs. The shell displays the command line as you type. For `echo`, pressing Enter starts a new process whose only job is to write its arguments and exit. The [graphical terminal](#the-graphical-terminal) adds a session and a view, but runs the same `echo` program.

## Who runs where

The CPU enforces two privilege levels here. Ring 0 can change page tables, set interrupt handlers and access the serial port. Ring 3 runs ordinary instructions in a protected address space. A ring 3 program asks the kernel for one of a small set of operations through a system call.

```mermaid
flowchart TD
    subgraph U["User space · one address space per box"]
        I["init · launcher"]
        C["console · serial driver"]
        S["shell · foreground commands"]
        E["echo · one invocation"]
        S -->|launch request and output offer| I
        I -->|construct and start| E
        S -->|read and write| C
        E -->|write only| C
    end
    subgraph K["Kernel · ring 0"]
        M["Page tables and task state"]
        P["Capability checks and message copies"]
        T["Timer and scheduling"]
    end
    I --> M
    C -->|restricted port access| P
    P --> UART["QEMU COM1"]
    T --> M
```

A **system call** asks the kernel to do something. **Interprocess communication** (IPC) lets one process ask another for a service. Here the shell makes a system call to send a message to the console. The kernel checks the sender’s handle and delivers the message. The console decides how to handle it.

The arrows between user programs show these requests. The console owns the decisions about which serial registers to read or write. The kernel checks its authority and executes the privileged port instruction. Early boot and fatal diagnostics also use COM1 so a console crash can still be reported.

## What happens when you press Enter

1. In [the shell](../../user/shell/main.odin), `rt.read_byte(input)` asks the console for one byte. The [console](../../user/console/main.odin) returns a queued byte or WOULD_BLOCK. In the latter case the shell waits for input readiness and retries. The console remains free to serve writers. Editing, quoting and word splitting happen in the shell.
2. `run` recognizes `help` locally. For `echo hello`, [the native library](../../shared/native/command.odin) offers a command-specific copy of the shell’s output and encodes the output tag, name `echo` and one argument `hello` in the shell's message page and calls the named `os.launcher` handle. That handle leads to `init`.
3. [The launcher](../../user/init/main.odin) copies the request to its stack because it will reuse the message page to load code. It validates the argument vector, resolves `echo` in the application index, finds the resulting archive key, checks its ELF segments, creates a suspended child, and copies each page into the child's address space. It accepts the offered WRITE endpoint with a value reply, grants a copy to the child, closes the temporary copy and starts the child. The diagnostic label, grant labels and counted launch vector arrive on the read-only startup page.
4. Init uses MAKE_WAIT to reduce its control handle to a single-use wait handle. REPLY moves it into the slot reserved when the shell called the launcher. The shell waits for completion. [The echo program](../../user/echo/main.odin) sends just its arguments to its output handle, writes a line ending and exits.
5. The kernel frees the child's frames and handles. If the shell has already called wait, the kernel writes the [completion record](../code/abi.md#structured-process-completion) and wakes it. If the child finished first, the task slot retains the record until collection. Before printing another prompt, `rt.wait_command` withdraws the command’s output copies, including any held by a surviving helper.

```mermaid
sequenceDiagram
    participant S as Shell
    participant I as init
    participant K as Kernel
    participant E as echo
    participant C as Console
    S->>I: LAUNCH name="echo", args=["hello"], offer output
    I->>K: CREATE, MAP, ACCEPT_ENDPOINT, GRANT_COPY, CLOSE, START
    K->>E: First user instruction
    I->>K: MAKE_WAIT, REPLY
    I-->>S: Reply with wait handle
    S->>K: WAIT
    E->>C: WRITE "hello" and line ending
    C-->>E: Acknowledge each queued write
    E->>K: EXIT 0
    K-->>S: WAIT succeeded, child exited with code 0
    S->>C: WRITE next prompt
```

The diagram shows one possible order. START makes the child runnable. The child can exit before init calls MAKE_WAIT or before the shell calls WAIT. The kernel keeps the result for the holder in both cases. If the holder abandons the wait, a running child continues independently.

## The graphical terminal

In the [graphical boot](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot), a keyboard driver supplies events. The focused terminal session holds the text and the input queue. The shell edits its command line and sends updates to the session. A separate view draws the text. Replacing the view can leave the session, the shell and a running command intact.

On the [paired desktop](desktop.md), the input service also reads a tablet when available. A click selects a target using the last confirmed picture. The compositor waits for the display to confirm the new focus before the input service releases typing to that terminal. A wheel step can scroll the other terminal without changing where the next command goes.

Before launching `echo`, the [shell](../../user/shell/operation.odin) registers the operation with init, gets a single-use launch ticket and tells the terminal which operation to track. Output goes to the session. This association lets [Ctrl+C](../manual/13-shell-and-commands.md) target a running foreground command while another terminal keeps its own prompt. Switching focus changes where keys go. It does not stop work in the other terminal.

An [installed window application](local-applications.md#open-field-beside-two-terminals) follows a different path. The desktop asks init to load it, and init gives it a single connection. Through that connection the compositor returns input and accepts finished images. The application has no terminal and cannot open a file until you select one for it.

## Why waiting for a key leaves the console available

The [events test](../../user/events/main.odin) runs a reader in the shell's place and starts a delayed writer. The host withholds input. A READ on an empty queue takes one synchronous round trip. Once the console replies, its single reply right is free for the next caller.

```mermaid
sequenceDiagram
    participant R as Reader
    participant C as Console
    participant K as Kernel
    participant W as Writer
    R->>C: READ
    C-->>R: WOULD_BLOCK
    R->>K: WAIT_ANY on input and child
    W->>C: WRITE
    C-->>W: Bytes accepted
    W->>K: EXIT 42
    K-->>R: Child ready
    R->>K: WAIT
    K-->>R: Exited with code 42
```

The reader then starts a second writer and calls `rt.read`. That wrapper waits and retries internally. The second writer also prints before the host sends a key. This demonstrates concurrency even though the [interactive shell](../../user/shell/main.odin) runs one foreground command at a time. A service that never replies can still stall a synchronous caller.

## How a blocked program starts running again

A task contains saved registers, floating-point and SSE state, page tables, a handle table, and its current state. There is one thread per task. [The scheduler](../../kernel/task.odin) scans 32 task slots in a circle. Only `Ready` tasks may return to user space. The currently executing user program also has state `Ready`.

| State | What ends it |
|---|---|
| Free | Creation reserves a slot and allocates its page tables. |
| Building | Start installs the stack and entry registers. Abort discards a partial build. |
| Ready | A blocking operation, exit or fault changes the state. Timer preemption keeps it ready. |
| Calling | A server replies, the peer disappears or the endpoint is revoked while the call is still queued. |
| Receiving | A matching client calls the server. |
| Watching | A selected handle becomes ready, the last copy under a watched endpoint disappears, an endpoint is invalidated or the timeout expires. |
| Sleeping | The next timer tick wakes the task. |
| Waiting | A child exits or faults. |
| Exited | The holder collects or drops the status, or exits. |

The PC's programmable interval timer interrupts roughly 100 times per second. The [Q35 local APIC timer](../../kernel/clock.odin) uses a 375 µs scheduling quantum and an independent 1 ms synchronous handoff limit. The interrupt gate masks further ordinary interrupts while the kernel handles an event. [The assembly entry](../../arch/x86_64/cpu.asm) saves general registers and the x87/SSE state before calling Odin. `dispatch` selects a task, `resume` switches page tables if needed, and `iretq` restores the selected ring 3 context. Each task gets the same priority. A successful nonblocking system call normally returns to its caller.

[Endpoint copies](../code/abi.md#capability-lifetime-and-revocation) retain their ancestry across transfers. A grantor can revoke the copies under one endpoint or watch for the last copy to disappear. Closing a temporary handle preserves the link to the grantor. The kernel checks a generation on every handle lookup so a recycled slot cannot give an old handle new authority.

The scheduler checks every deadline and [rechecks selected handles](../../kernel/events.odin) for due waits and any task whose readiness may have changed. The check and the original transition into Watching both run with interrupts masked. A pending call, buffered byte or uncollected exit remains observable across scheduling decisions.

If everyone is waiting, the scheduler enables interrupts and halts the CPU until a device or timer wakes it. Q35 stops its local timer when there is no runnable task or timed wait. The assembly handler recognizes idle interrupts by the saved privilege level and returns the vector to the scheduler without overwriting the last user's saved registers. A [spurious interrupt](../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts) carries no work, so the CPU goes back to waiting with the same alarm.

## Failure boundaries

An invalid memory access in a command destroys its address space and reports a fault with its vector, CPU error code, instruction pointer and page-fault address to the wait owner. If the shell exits or faults, [init supervises its replacement](../code/abi.md#shell-supervision) while continuing to serve launch requests. Its other clients keep their endpoints to live services. The kernel halts if init dies, or if the essential console dies on a serial boot. The graphical path has [separate recovery rules](../manual/12-terminal-and-input.md#128-recovery) for the session, view and drivers. A kernel exception prints the vector, instruction address, error code and fault-address register. That register is meaningful for a page fault. The paired desktop has no serial console. There the kernel sends the launcher one fixed code for the first fatal cause, and the [host shows the warning](getting-started.md#if-zosimos-stops-while-you-are-working) because the stopped guest cannot draw it.

The ordinary `echo` launch gives the program output. Other bundled launches can carry [up to eight endpoints](../code/abi.md#capability-transfer-and-cleanup), including output. The serial console itself is trusted with the bytes it handles. The [security model](../manual/15-security-model.md) describes the wider trust placed in the launcher, drivers, kernel and boot environment.
