# Follow one command through Zosimos

Type `echo hello`. Two copies of the text appear on your terminal. The first is the shell printing each key as you type. The second is the output of a new program. That distinction explains why the automated test compares the whole conversation with the prompt.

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

The arrows between user programs represent logical requests. Every message passes through the kernel. The console owns the decisions about which serial registers to read or write. The kernel checks its authority and executes the privileged port instruction. Early boot and fatal diagnostics also use COM1 so a console crash can still be reported.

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

If everyone is waiting, the scheduler enables interrupts and halts the CPU until a device or timer wakes it. Q35 stops its local timer when there is no runnable task or timed wait. The assembly handler recognizes idle interrupts by the saved privilege level and returns the vector to the scheduler without overwriting the last user's saved registers.

## Failure boundaries

An invalid memory access in a command destroys its address space and reports a fault with its vector, CPU error code, instruction pointer and page-fault address to the wait owner. If the shell exits or faults, [init supervises its replacement](../code/abi.md#shell-supervision) while continuing to serve launch requests. Its other clients keep their endpoints to live services. The only essential user tasks are `init` and the console. The kernel prints the essential task's name and halts. A kernel exception prints the vector, instruction address, error code and fault-address register. That register is meaningful for a page fault.

The current prototype trusts the firmware, boot media, loader, kernel and launch policy. A console with port access can observe terminal input and output. The shell delegates its output to commands. A plain launch grants no console access. A caller can explicitly [delegate up to eight endpoints including output](../code/abi.md#capability-transfer-and-cleanup) at launch, including its own input or launch authority. There is no user login, authenticated boot chain, resource quota or guarantee against a command that runs forever. Timer preemption keeps other ready tasks running, while the foreground shell still waits for that command.
