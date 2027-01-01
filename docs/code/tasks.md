# Tasks, interrupts and scheduling

Each task has one saved CPU context. A trap preserves that context, the kernel updates it and `dispatch` picks a context to resume. One processor runs these operations with ordinary interrupts masked, except while waiting in `idle`.

## [kernel/task.odin](../../kernel/task.odin)

### [`bootstrap`](../../kernel/task.odin#L110)

Builds `init` in slot zero using the loader's already parsed image. This is the only task created before there is a user-space launcher.

**[Lines 111–122](../../kernel/task.odin#L111-L122)** request the space with archive access and walk each segment one page at a time. `n` begins at zero on every iteration. While there are file bytes left, it becomes the smaller of a page and the remaining bytes. Once past the file, `map_page` receives a zero count and leaves the whole frame zeroed.

```odin
root := &tasks[0]
if !new_space(&root.space, true) { panic_kernel("init page tables") }
for i in 0..<boot.init.count {
	s := boot.init.segments[i]
	for offset: u64 = 0; offset < s.memory_size; offset += abi.PAGE {
		n: u64
		if offset < s.file_size { n = min(u64(abi.PAGE), s.file_size-offset) }
		if !map_page(&root.space, s.address+offset, s.flags, ram_address(s.source)+offset, n) {
			panic_kernel("init segment")
		}
	}
}
```

**[Lines 123–130](../../kernel/task.odin#L123-L130)** give `init` a task factory, COM1 delegation and frame accounting. Its startup page names `init`, gives the archive length and supplies [boot and PCI role observations](../../shared/abi/pci.odin). The [boot claim](../../kernel/pci_claim.odin) pins eligible functions to this critical task. Init must pass the observed lifetime when it requests an attachment.

```odin
root.caps[abi.FACTORY].kind = .Factory
root.caps[abi.PORT].kind = .Delegate_Port
root.caps[abi.FRAME_STATS].kind = .Frame_Stats
start := abi.Startup{version=abi.VERSION, bundle_size=boot.bundle_size, label_len=4}
copy(start.label[:], transmute([]u8)string("init"))
pci_claim_boot(&pci_claim, &pci_inventory, root)
when abi.OFFLINE_KIT { paired_origin = paired_unique(&pci_inventory, 0) }
pci_boot_view(&pci_inventory, &start, &boot.origin)
```

**[Line 131](../../kernel/task.odin#L131)** calls `prepare` with `critical=true`. There is no launcher to report a failed first task to, so setup errors panic the kernel.

```odin
if prepare(root, boot.init.entry, &start, true) != 0 { panic_kernel("init entry") }
```

### [`prepare`](../../kernel/task.odin#L76)

Finishes a task's initial register state and memory layout. Returns zero once it can run. The normal caller holds a control handle to a building task. `bootstrap` uses the same path for `init`.

**[Lines 77–93](../../kernel/task.odin#L77-L93)** reject a bad address, label or data length or ABI version with `INVALID`. The expression `pte & (PRESENT|NX) != PRESENT` requires a present page with the no-execute bit clear. A failed check gives `BAD_IMAGE`. Before mapping, `check_private` validates the optional range and the total frame cost. The kernel replaces the staged page count and display fields with the authorized values.

```odin
if entry < abi.USER_BASE || entry >= abi.IMAGE_LIMIT ||
   start.version != abi.VERSION || start.label_len > len(start.label) ||
   start.data_len > len(start.data) { return abi.INVALID }
pte := table(task.space.leaves)[(entry-abi.USER_BASE)>>12]
if pte & (PRESENT|NX) != PRESENT { return abi.BAD_IMAGE }
if rc := check_private(table(task.space.user_pd), pages, available_frames(&task.space)); rc != 0 { return rc }
start.private_pages = pages
start.display = {}
if task == pci_claim.slots[abi.BOOT_DISPLAY_SLOT].driver {
	fb := boot_display
	start.display = {fb.width, fb.height, fb.stride, fb.format}
}
if !prepare_stack(&task.space, start) { return abi.NO_SPACE }
if !map_private(&task.space, int(pages)) { return abi.NO_SPACE }
```

**[Lines 94–100](../../kernel/task.odin#L94-L100)** copy the supplied label for diagnostics, record whether failure is fatal and install a receive capability targeting this task.

```odin
task.label_len = int(start.label_len)
copy(task.label[:], start.label[:start.label_len])
task.critical = critical
for cap, slot in task.caps {
	if cap.kind != .Empty { task.startup_slots |= u64(1) << uint(slot) }
}
task.caps[abi.SELF] = Cap{kind=.Receive, target=task}
```

**[Line 101](../../kernel/task.odin#L101)** builds the frame that `iretq` will consume. `0x23` and `0x1b` select user code and data. `0x202` sets the interrupt flag and the fixed bit 1. `STACK_TOP-8` gives the stack alignment a System V function expects after a call. There is no real return address, so user programs call `exit`.

```odin
task.frame = Frame{rip=entry, cs=0x23, ss=0x1b, flags=0x202, rsp=abi.STACK_TOP-8}
```

**[Lines 103–106](../../kernel/task.odin#L103-L106)** encode the little-endian x87 control word `0x037f` and SSE control register `0x1f80` in the zeroed save area. The task gets one full CPU turn before it becomes `.Ready`.

```odin
task.fx[0], task.fx[1] = 0x7f, 3
task.fx[24], task.fx[25] = 0x80, 0x1f
task.budget = {remaining=turn_ns()}
task.state = .Ready
```

### [`init_timer`](../../kernel/task.odin#L59)

Set up the PIT fallback on vector 32 at about 100 Hz. On Q35 [`local_timer`](../../kernel/clock.odin) calibrates a free-running counter and the APIC one-shot timer. [Dispatch](#dispatch) checks due times against that clock.

**[Lines 61–64](../../kernel/task.odin#L61-L64)** send `0x11` to both 8259 interrupt controllers to begin initialization. The next pair sets vector bases 32 and 40, leaving the low vectors for CPU exceptions.

```odin
port_out(0x20, 0x11)
port_out(0xa0, 0x11)
port_out(0x21, 32)
port_out(0xa1, 40)
```

**[Lines 65–68](../../kernel/task.odin#L65-L68)** describe how the controllers connect. Value 4 is a bit mask for the master's IRQ2 input, and value 2 is the slave's identity. The final pair selects 8086 mode.

```odin
port_out(0x21, 4)
port_out(0xa1, 2)
port_out(0x21, 1)
port_out(0xa1, 1)
```

**[Lines 69–70](../../kernel/task.odin#L69-L70)** set the masks. A set bit disables the corresponding line. `0xfe` leaves only IRQ0 open on the master and `0xff` masks every slave input.

```odin
port_out(0x21, 0xfe)
port_out(0xa1, 0xff)
```

**[Lines 71–73](../../kernel/task.odin#L71-L73)** send `0x36` to the timer control port to configure channel 0 for a repeating square wave. Port `0x40` takes the divisor 11,932 in two writes, low byte first. Dividing the roughly 1.193 MHz input by that value gives about one tick per 10 ms.

```odin
port_out(0x43, 0x36)
port_out(0x40, 11932 & 255)
port_out(0x40, 11932 >> 8)
```

### [`trap`](../../kernel/task.odin#L413)

Read the clock at entry and save the user frame and floating-point state. A kernel exception reports the [first fatal cause](kernel.md#panic_kernel) to the paired launcher, logs the fault registers and halts the machine. A user fault records the vector, error and instruction pointer, plus CR2 for a page fault, then ends the task.

For timer and device vectors, [`service_interrupt`](../../kernel/task.odin#L459) acknowledges the source. The elapsed clock continues advancing. On Q35 [`charge`](../../kernel/task.odin#L167) subtracts only the time up to trap entry. Device interrupts rotate the runnable queue. A timer prompts a new check of the deadline and CPU budget. The fallback PIT clock advances in 10 ms steps.

For `int 0x80`, the kernel runs the [system call](syscalls.md#syscall), writes the signed result into RAX and measures elapsed time again. Direct kernel work counts toward the caller’s budget, even on validation failure or when the caller blocks. A blocked or exhausted task yields its place. The scheduler scan runs outside that charge.

### [`wake`](../../kernel/task.odin#L134)

Completes a blocked operation by putting its result in the task's saved `RAX`, marking the task `.Ready` and clearing its outgoing `peer` link. For a bulk call, `wake` restores the caller’s buffer before clearing the ticket, reply slot and offer count. Converting the signed result to `u64` preserves the register bit pattern for negative errors.

```odin
wake :: proc "contextless" (task: ^Task, result: int) {
	when abi.BULK {
		if task.state == .Calling && task.frame.rcx == abi.CALL_BUFFER { restore_buffer(task) }
	}
	when TRACE_SCHEDULER {
		if task.state == .Calling { trace_call_ready(task) }
	}
	task.frame.rax = u64(result)
	task.state = .Ready
	task.peer = nil
	task.call_ticket = 0
	task.reply_slot = 0
	task.call_slot = 0
	task.offer_count = 0
}
```

Waking a client clears its queue ticket and outgoing slot reservation, including on peer loss. The incoming `caller` link survives. A task can still owe a reply after waking.

### [`scan_waits`](../../kernel/task.odin#L213)

Scan all tasks at one instant before choosing a worker. [The operation that just ran](../../kernel/task.odin#L190) can limit which parked tasks need another handle check. A queued call can affect its receiver. A value reply can affect its caller. A timer alone changes no handle levels. These limits apply only within one dispatch on the single CPU, including any immediate rescan. Always check every due wait in full. A device interrupt, return from idle or unclassified operation restores full checks. [`check_events`](../../kernel/events.odin) samples readiness, closure and expiry together and wakes a parked task with its [private record](abi.md#waitable-events). A sleeper wakes only at its tick boundary. The scan returns the earliest outstanding wakeup and whether an absolute wait newly expired.

### [`dispatch`](../../kernel/task.odin#L296)

[`select_task`](../../kernel/task.odin#L261) scans live waits and selects a runnable task. The [host checks](../../kernel/contention_test.odin) call this same function with controlled timestamps. The [diagnostic kernel](../../kernel/schedule_trace.odin) records the first dispatch after expiry and checks each task’s saved allowance. The normal build omits the trace.

Begin with the current slot after an ordinary syscall, or the next slot on rotation. A batch of expired absolute waits can cause [one early rotation](../design/decisions.md#047--allow-one-early-rotation-per-quantum) in the current task’s remaining turn. Later expirations still wake all due tasks. A bounded Q35 [handoff](../../kernel/task.odin#L247) can favor a runnable service if it just accepted the departing caller or that caller has the [oldest pending request](../../kernel/events.odin#L49) and the service owes no reply. A reply can continue the same chain. Otherwise pick the first runnable slot in circular order. Rescan if a deadline passed during selection.

With no runnable task, [arm the clock](../../kernel/clock.odin) for the earliest outstanding wakeup and idle. An indefinite idle disarms the Q35 local timer. The CPU resumes the scheduler on interrupt.

A runnable task keeps its balance and rotation flag through preemption and blocking. Only an exhausted task receives a fresh turn at dispatch. Set the alarm for the earlier of the remaining CPU allowance and the next wait deadline. An existing earlier alarm is safe while busy because the handler rechecks elapsed time. Record the start of the new charging interval and [resume](#resume).

### [`finish`](../../kernel/task.odin#L327)

Ends a task after `SYS_EXIT` or a user exception. Essential tasks stop the session even if the exit code was zero. [`report_fatal`](../../kernel/main.odin#L51) sends the first cause to the paired launcher before the log names the service and any fault. An ordinary child releases its memory immediately, while its status may outlive it.

`finish` switches to kernel page tables. Both this path and [remote termination](../../kernel/syscall.odin#L311-L314) use `retire_task` to free the address space and close every owned handle. This also detaches running children and frees abandoned exit records.

```odin
finish :: proc "contextless" (task: ^Task, completion: abi.Completion) -> ! {
	if task.critical {
		report_fatal(.Essential_Exit)
		if completion.kind == .Faulted {
			fault := completion.fault
			log("user exception vector="); hex(fault.vector)
			log(" rip="); hex(fault.instruction_pointer)
			log(" error="); hex(fault.error_code)
			if fault.vector == abi.PAGE_FAULT { log(" cr2="); hex(fault.address) }
			log("\r\n")
		}
		log("essential service failed: ")
		log(string(task.label[:task.label_len]))
		log("\r\n")
		halt()
	}
	load_tables(kernel_root)
	retire_task(task, completion)
	dispatch(true)
}

// A remote victim is never the running task. Its user mappings can be
// released without switching away from the caller's address space.
retire_task :: proc "contextless" (task: ^Task, completion: abi.Completion) {
	when TRACE_SCHEDULER {
		for &peer, i in tasks {
			if &peer == task {
				trace_expected[i], trace_request[i], trace_pending[i] = {}, {}, nil
				break
			}
		}
	}
	detach(task)
	when abi.BULK { detach_loans(task) }
	destroy_space(&task.space)
	for cap, i in task.caps {
		if cap.kind != .Empty && cap.kind != .Receive { close_handle(task, u64(handle_at(task, u64(i)))) }
	}
	task.caps[abi.SELF] = {}
	notify_exit(task, completion, tasks[:])
}
```

### [`notify_exit`](../../kernel/task.odin#L369)

Copy the completion record before waking a waiting owner with zero. Wake other blocked callers with CLOSED. A queued waitable request becomes `.Rejected`. An accepted one becomes `.Unknown` because the service may already have acted. A server that lost its own caller must consume one abandoned reply. Invalidate every endpoint to the dying task before its slot can be reused. Keep the record only if a control or wait handle still exists. This includes init between START and MAKE_WAIT.

```odin
notify_exit :: proc "contextless" (task: ^Task, completion: abi.Completion, peers: []Task) {
	task.state = .Exited
	task.budget = {}
	task.completion = completion
	task.caller, task.peer = nil, nil
	// The owner might still hold Control between START and MAKE_WAIT.
	// A blocked WAIT already consumed its handle and gets the result directly.
	retain := false
	for &other in peers {
		for r in ([2]^Request{&other.request,other.extra}) {
			if r == nil || r.peer != task { continue }
			if r.result.kind == .None {
				finish_request(r, .Rejected if r.ticket != 0 else .Unknown, abi.CLOSED)
			}
			r.peer = nil // Preserve completed results across peer slot reuse.
		}
		if other.caller == task { other.caller, other.abandoned = nil, true }
		if other.peer == task {
			if other.state == .Waiting {
				completion_slot(&other)^ = completion
				wake(&other, 0)
			} else {
				wake(&other, abi.CLOSED)
			}
		}
		invalidate(&other, task, 0, true)
		check_request(&other)
		for cap in other.caps {
			if (cap.kind == .Control || cap.kind == .Wait) && cap.target == task {
				retain = true
			}
		}
	}
	if !retain { task^ = {} }
}
```

### [`hex`](../../kernel/task.odin#L405)

Prints exactly 16 lowercase hexadecimal digits to the kernel log. Each loop shifts the next group of four bits to the bottom, masks with `15` and looks up that digit. Writing to `buf[15-i]` puts the least significant digit on the right and preserves leading zeros. For example, vector 14 appears as `000000000000000e`.

```odin
hex :: proc "contextless" (value: u64) {
	digits := "0123456789abcdef"
	buf: [16]u8
	for i in 0..<16 { buf[15-i] = digits[(value>>u64(4*i))&15] }
	log(string(buf[:]))
}
```

### [`setup_cpu`](../../kernel/task.odin#L53)

Installs the CPU state needed to enter and leave user mode. The assembly in `arch/x86_64/cpu.asm` sets up the processor in four steps.

**[Lines 42–55](../../arch/x86_64/cpu.asm#L42-L55)** put the kernel stack in TSS.RSP0 and the emergency stack in IST1. The shifts place the pieces of the TSS address into its descriptor.

```nasm
setup_cpu:
    ; GDT includes a 64-bit TSS. RSP0 is the stack for all ring 3 entries.
    lea rax, [stack_top]
    mov [tss+4], rax
    lea rax, [emergency_top]
    mov [tss+36], rax
    mov word [tss+102], 104         ; no user I/O bitmap
    lea rax, [tss]
    mov [tss_desc+2], ax
    shr rax, 16
    mov [tss_desc+4], al
    mov [tss_desc+7], ah
    shr rax, 16
    mov [tss_desc+8], eax
```

**[Lines 56–70](../../arch/x86_64/cpu.asm#L56-L70)** install the new selectors. `lgdt` installs the new descriptor table. A far return reloads the code selector, then `ltr` selects the TSS.

```nasm
lgdt [gdtr]
    push 8
    lea rax, [rel .cs_loaded]
    push rax
    retfq
.cs_loaded:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax
    xor eax, eax
    mov fs, ax
    mov gs, ax
    mov ax, 0x28
    ltr ax
```

**[Lines 72–90](../../arch/x86_64/cpu.asm#L72-L90)** build 256 interrupt gates from the vector addresses. Each gate occupies 16 bytes. `0xee` allows a user program to invoke vector 128. Vector 8 uses IST1 so a double fault has a separate stack.

```nasm
lea rdi, [idt]
    lea rsi, [vectors]
    xor ecx, ecx
.gate:
    lodsq
    mov [rdi], ax
    mov word [rdi+2], 8
    mov byte [rdi+5], 0x8e
    shr rax, 16
    mov [rdi+6], ax
    shr rax, 16
    mov [rdi+8], eax
    add rdi, 16
    inc ecx
    cmp ecx, 256
    jb .gate
    mov byte [idt+128*16+5], 0xee  ; int 0x80 is callable from ring 3
    mov byte [idt+8*16+4], 1       ; double fault uses IST1
    lidt [idtr]
```

**[Lines 92–104](../../arch/x86_64/cpu.asm#L92-L104)** enable the no-execute bit and supervisor write protection, prepare floating-point and SSE support and initialize the x87 unit. These settings make the memory permissions and context saves used later effective.

```nasm
mov ecx, 0xc0000080            ; EFER.NXE
rdmsr
or eax, 1<<11
wrmsr
mov rax, cr0
and rax, ~((1<<2)|(1<<3))
or rax, (1<<16)|(1<<1)        ; supervisor write protection
mov cr0, rax
mov rax, cr4
or rax, (1<<9)|(1<<10)        ; FXSR and SSE exceptions
mov cr4, rax
fninit
ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L42)

### [`resume`](../../kernel/task.odin#L54)

Restores the selected user context and transfers control to its saved instruction pointer. The same routine enters a brand-new program and continues a preempted one.

In `arch/x86_64/cpu.asm`, **[lines 212–219](../../arch/x86_64/cpu.asm#L212-L219)** compare the root in `RDX` with CR3 to avoid a redundant address-space switch. `fxrstor64 [rsi]` restores floating-point and SSE state. `mov rsp, rdi` makes the selected task's `Frame` act like a stack.

```nasm
resume:
    mov rax, cr3
    cmp rax, rdx
    je .mapped
    mov cr3, rdx
.mapped:
    fxrstor64 [rsi]
    mov rsp, rdi
```

**[Lines 220–234](../../arch/x86_64/cpu.asm#L220-L234)** pop the saved registers in the order they appear in `Frame`. Each pop also advances the stack pointer by one word.

```nasm
pop r15
pop r14
pop r13
pop r12
pop r11
pop r10
pop r9
pop r8
pop rbp
pop rsi
pop rdi
pop rdx
pop rcx
pop rbx
pop rax
```

**[Lines 235–237](../../arch/x86_64/cpu.asm#L235-L237)** skip the vector and error words with `add rsp, 16`. `iretq` restores RIP, CS, flags, RSP and SS, returning to user mode.

```nasm
add rsp, 16
iretq
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L212)

### [`idle`](../../kernel/task.odin#L55)

Waits when no task can run. The assembly sequence in `arch/x86_64/cpu.asm` [lines 119–128](../../arch/x86_64/cpu.asm#L119-L128) clears RAX, enables interrupts, sleeps until one arrives and masks interrupts again. A serviced interrupt replaces RAX with its vector. A [spurious vector](../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts) leaves zero, so `idle` waits again with the original alarm instead of returning a false timer tick. The [idle interrupt path](../../arch/x86_64/cpu.asm#L168-L186) clears IF in the saved kernel flags before IRETQ. This prevents a second interrupt from replacing the vector in RAX before the scheduler can acknowledge it. The user frame stays untouched.

```nasm
idle:
    ; Only a serviced IRQ replaces RAX. A spurious wake leaves zero, so
    ; wait again with the original alarm and no synthetic timer tick.
    xor eax, eax
    sti
    hlt
    cli
    test eax, eax
    jz idle
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L119)

### [`fault_address`](../../kernel/task.odin#L56)

Reads CR2 into `RAX` and returns it in `arch/x86_64/cpu.asm` [lines 116–118](../../arch/x86_64/cpu.asm#L116-L118). For a page fault, CR2 identifies the virtual address the instruction tried to access. The saved `rip` instead identifies the instruction itself. On other exception vectors CR2 may still describe an earlier page fault.

```nasm
fault_address:
    mov rax, cr2
    ret
```

[Assembly implementation](../../arch/x86_64/cpu.asm#L116)

### Saved CPU state

```odin
Frame :: struct {
	r15, r14, r13, r12, r11, r10, r9, r8: u64,
	rbp, rsi, rdi, rdx, rcx, rbx, rax: u64,
	vector, error, rip, cs, flags, rsp, ss: u64,
}
#assert(size_of(Frame) == 22*8)
Fx_State :: [512]u8
```

| Symbol | Meaning |
| --- | --- |
| [`Frame`](../../kernel/task.odin#L6) | The 176-byte register layout shared with `trap_entry` and `resume`. Fifteen general registers come first, then vector and error, then five words for `iretq`. Field order is part of the assembly interface. The size assertion alone cannot detect swapped fields. |
| [`Frame.r15`](../../kernel/task.odin#L7) | Last register pushed by `trap_entry`, so it is the first word at the frame address and the first register popped by `resume`. |
| [`Frame.r14`](../../kernel/task.odin#L7) | Saved R14 at byte offset 8. The restore sequence takes it immediately after R15. |
| [`Frame.r13`](../../kernel/task.odin#L7) | Saved R13 at byte offset 16. Preserved across the switch even if a different task uses the same register. |
| [`Frame.r12`](../../kernel/task.odin#L7) | Saved R12 at byte offset 24. Its position matches the fourth pop in `resume`. |
| [`Frame.r11`](../../kernel/task.odin#L7) | Saved R11 at byte offset 32. Preserved even when the timer interrupted a temporary calculation. |
| [`Frame.r10`](../../kernel/task.odin#L7) | Saved R10 at byte offset 40. Restored between R11 and R9. |
| [`Frame.r9`](../../kernel/task.odin#L7) | Saved R9 at byte offset 48. The Zosimos syscall dispatcher takes its four arguments from other registers. |
| [`Frame.r8`](../../kernel/task.odin#L7) | Saved R8 at byte offset 56. The user wrapper has already copied its fourth syscall argument from R8 to RCX before trapping. |
| [`Frame.rbp`](../../kernel/task.odin#L8) | Saved base pointer. Preserves the interrupted program's frame pointer when the compiler uses one. |
| [`Frame.rsi`](../../kernel/task.odin#L8) | Second syscall argument. For MAP it holds the child's destination virtual address. |
| [`Frame.rdi`](../../kernel/task.odin#L8) | First syscall argument. Often a handle, but EXIT uses it for the status and REPLY for the ordinary result. |
| [`Frame.rdx`](../../kernel/task.odin#L8) | Third syscall argument. For MAP this carries the ELF permissions. For GRANT it holds the parent's source handle. |
| [`Frame.rcx`](../../kernel/task.odin#L8) | Fourth syscall argument, used by GRANT for the permitted service operation. The assembly wrapper copies this value from R8. |
| [`Frame.rbx`](../../kernel/task.odin#L8) | Saved user RBX immediately before the accumulator in memory. `resume` restores it just before RAX. |
| [`Frame.rax`](../../kernel/task.odin#L8) | Syscall number on entry and result on return. `wake` replaces the provisional value of a blocked call with its final result. |
| [`Frame.vector`](../../kernel/task.odin#L9) | Interrupt number pushed by the assembly stub. Vector 32 is the timer and 128 is the user syscall gate. |
| [`Frame.error`](../../kernel/task.odin#L9) | CPU-supplied error for exceptions that carry one. The stub supplies a zero word for other vectors to keep subsequent offsets fixed. |
| [`Frame.rip`](../../kernel/task.odin#L9) | Instruction pointer used by `iretq`. For a new task this is the ELF entry. For a page fault it identifies the faulting instruction. |
| [`Frame.cs`](../../kernel/task.odin#L9) | Saved code selector. Its low two bits identify whether execution came from the kernel or user space. |
| [`Frame.flags`](../../kernel/task.odin#L9) | Saved RFLAGS. New tasks begin with `0x202` so the timer can interrupt user code. |
| [`Frame.rsp`](../../kernel/task.odin#L9) | Saved user stack pointer. A new task starts eight bytes below `STACK_TOP` for System V alignment. |
| [`Frame.ss`](../../kernel/task.odin#L9) | Saved stack selector. `prepare` sets it to the user data selector `0x1b` for the return to ring 3. |
| [`Fx_State`](../../kernel/task.odin#L12) | A 512-byte image for `fxsave64` and `fxrstor64`. It preserves x87 and SSE state separately from the general registers. `Task` places it first at 16-byte alignment. |

### Task lifecycle

```odin
State :: enum { Free, Building, Ready, Receiving, Calling, Waiting, Sleeping, Watching, Exited }
```

| Symbol | Meaning |
| --- | --- |
| [`State`](../../kernel/task.odin#L13) | Describes whether a task slot is available, under construction, runnable, blocked or waiting to be collected. Only `.Ready` can be selected by `dispatch`. |
| [`State.Free`](../../kernel/task.odin#L13) | Unused slot. Zeroing a `Task` returns it to this first enum value so CREATE can reuse it. |
| [`State.Building`](../../kernel/task.odin#L13) | A parent owns a control handle and may MAP, GRANT, START or ABORT. The scheduler skips this task. |
| [`State.Ready`](../../kernel/task.odin#L13) | Eligible to run. The task currently executing user code also has this state until it blocks or finishes. |
| [`State.Receiving`](../../kernel/task.odin#L13) | The server is waiting for a caller. `deliver` copies the next matching request and wakes the server. |
| [`State.Calling`](../../kernel/task.odin#L13) | A client is waiting for the target in `peer`. Revocation can cancel a queued request. After acceptance the server still owes a reply. |
| [`State.Waiting`](../../kernel/task.odin#L13) | The wait handle has been consumed. `peer` points to the child whose status will complete the wait. |
| [`State.Sleeping`](../../kernel/task.odin#L13) | Blocked until `scan_waits` observes the next 10 ms boundary. The task may still owe an incoming caller a reply. |
| [`State.Watching`](../../kernel/task.odin#L13) | Dispatch rechecks ordinary readiness and last-release watches until a condition holds, a watched endpoint closes or the timeout expires. |
| [`State.Exited`](../../kernel/task.odin#L13) | Private memory is already released. The slot holds the result until collection, close or owner exit. |

### Capabilities

```odin
Kind :: enum { Empty, Receive, Factory, Delegate_Port, Port, Control, Endpoint, Wait, Request, Task_Access, Frame_Stats, Interrupt, Device_IRQ, Closed, Host_Notice }
Cap :: struct {
	kind: Kind,
	reply_cap, shell_stop: bool,
	target: ^Task,
	op: u64,
	parent: ^Cap, // Direct source of this endpoint copy, if still held.
}
```

| Symbol | Meaning |
| --- | --- |
| [`Kind`](../../kernel/task.odin#L14) | Selects which operations a handle authorizes. Service endpoints carry a target and operation. An outstanding reply is tracked separately by `Task.caller`. |
| [`Kind.Empty`](../../kernel/task.odin#L14) | Unused slot and default result of an out-of-range lookup. Grants no operations. |
| [`Kind.Receive`](../../kernel/task.odin#L14) | Accepts messages on the holder's own service. Can also supply the target for a grant to a child. |
| [`Kind.Factory`](../../kernel/task.odin#L14) | Allows `init` to create a building task and receive a control handle. |
| [`Kind.Delegate_Port`](../../kernel/task.odin#L14) | Lets `init` give COM1 access with operation zero or its interrupt with operation four. COM1 register access requires `.Port`. |
| [`Kind.Port`](../../kernel/task.odin#L14) | Allows byte I/O on offsets 0 through 7 of COM1 through the kernel. |
| [`Kind.Control`](../../kernel/task.odin#L14) | Identifies a child for construction. After start it can supply a service target. MAKE_WAIT consumes control of a nonessential child and returns a fresh wait handle in the same slot. |
| [`Kind.Endpoint`](../../kernel/task.odin#L14) | Permits a call to one target with one operation. The grant fixes whether success requires a returned capability. |
| [`Kind.Request`](../../kernel/task.odin#L14) | Watches a submitted request and allows collection or cancellation. |
| [`Kind.Task_Access`](../../kernel/task.odin#L14) | Allows [inspection, termination or both](../../kernel/process.odin#L20-L37) according to the granted rights. |
| [`Kind.Interrupt`](../../kernel/task.odin#L14) | Watches the serial interrupt and permits rearming it. |
| [`Kind.Device_IRQ`](../../kernel/task.odin#L14) | Watches a device interrupt and permits clearing its pending state. |
| [`Kind.Host_Notice`](../../kernel/task.odin#L14) | Lets the active input or recovery owner [read and answer a host notice](../../kernel/host_notice.odin) on the paired guest. |
| [`Kind.Frame_Stats`](../../kernel/task.odin#L14) | Permits reading the free-frame count. |
| [`Kind.Closed`](../../kernel/task.odin#L14) | Revoked or disconnected endpoint. The holder can close this slot. |
| [`Kind.Wait`](../../kernel/task.odin#L14) | Grants exactly one collection of a child's result. After validation and the deadlock check, WAIT consumes the handle even if the caller must block for the child’s exit. |
| [`Cap`](../../kernel/task.odin#L15) | A kernel-owned handle-table entry. A user sees a number containing the slot and generation. Copying that number into another task's message does not copy the authority. |
| [`Cap.kind`](../../kernel/task.odin#L16) | Discriminator checked by the requested operation. Zero-initialization chooses `.Empty`. |
| [`Cap.reply_cap`](../../kernel/task.odin#L17) | When set, CALL must reserve a slot for a capability reply. |
| [`Cap.shell_stop`](../../kernel/task.odin#L17) | Lets init retain [termination authority](../../kernel/process.odin#L7-L16) on the wait for a designated shell. |
| [`Cap.parent`](../../kernel/task.odin#L20) | Nearest live ancestor of an endpoint copy. A root has no parent. |
| [`Cap.target`](../../kernel/task.odin#L18) | Task referenced by receive, endpoint, control or wait capabilities. Its meaning depends on the capability kind. |
| [`Cap.op`](../../kernel/task.odin#L19) | Single operation allowed on an endpoint. `call` compares this to `Message.op` before blocking the client. |

### Task records

```odin
Task :: struct #align(16) {
	fx: Fx_State,
	frame: Frame,
	space: Space,
	state: State,
	caps: [abi.HANDLE_COUNT]Cap,
	generations: [abi.HANDLE_COUNT]u64,
	peer, caller: ^Task,
	request: Request,
	extra: ^Request,
	abandoned: bool, // Accepted caller died or cancelled. Consume one late reply.
	// Independent roles: a server may itself be queued on another service.
	last_ticket, call_ticket: u64,
	reply_slot: int,
	call_slot: u64,
	offers: [abi.MAX_OFFERS]u64,
	offer_count: int,
	startup_slots: u64,
	irq_slot: int, // Reserved at device attachment until activation.
	critical: bool,
	completion: abi.Completion,
	preemptions: int,
	budget: Budget,
	label: abi.Task_Label,
	label_len: int,
	events: Events,
}
```

| Symbol | Meaning |
| --- | --- |
| [`Task`](../../kernel/task.odin#L22) | One task slot combines its CPU state, private address space, capabilities and outstanding work. The 16-byte alignment and first field keep the floating-point image suitable for `fxrstor64`. |
| [`Task.fx`](../../kernel/task.odin#L23) | Aligned per-task copy of the floating-point and SSE state. `trap` saves it before the interrupt stack can be reused. |
| [`Task.frame`](../../kernel/task.odin#L24) | Per-task register snapshot. `prepare` constructs the first one, `trap` replaces it and `resume` consumes it. |
| [`Task.space`](../../kernel/task.odin#L25) | Page-table frames belonging to this task. `resume` selects its root and `finish` releases the space. |
| [`Task.state`](../../kernel/task.odin#L26) | Scheduling and lifetime state. A change from `.Ready` to a blocking state makes syscall dispatch rotate to another slot. |
| [`Task.caps`](../../kernel/task.odin#L27) | 32 kernel-managed handle slots. Slot 0 stays empty and slot 1 holds the receive handle. |
| [`Task.peer`](../../kernel/task.odin#L29) | Outgoing dependency. A calling task names its server here and a waiting task names its child. `wake` clears this pointer. |
| [`Task.caller`](../../kernel/task.odin#L29) | Incoming reply obligation. `deliver` records the client here and `reply` consumes it. This can remain set while the server sleeps. |
| [`Task.generations`](../../kernel/task.odin#L28) | Slot generations used to reject stale handles. |
| [`Task.request`](../../kernel/task.odin#L30) | One [waitable request](abi.md#waitable-requests), with its own message, ticket and reply. |
| [`Task.extra`](../../kernel/task.odin#L31) | An optional [second request record](../../kernel/request.odin) borrowed from a shared pool. Both requests must target different servers. |
| [`Task.abandoned`](../../kernel/task.odin#L32) | The accepted client died or cancelled. REPLY consumes this state without transferring a handle. |
| [`Task.last_ticket`](../../kernel/task.odin#L34) | Counter for queued calls to this receiver. At the limit, [compact live tickets](../../kernel/events.odin#L64) before assigning the next one. |
| [`Task.call_ticket`](../../kernel/task.odin#L34) | This task’s outgoing queue position. Zero after delivery, on cancellation or when no call is queued. Independent of the incoming counter. |
| [`Task.reply_slot`](../../kernel/task.odin#L35) | Slot reserved in the blocked caller for a returned handle, or zero for an ordinary result. |
| [`Task.call_slot`](../../kernel/task.odin#L36) | Exact slot used for a pending call. Revoking a different copy leaves the call intact. |
| [`Task.offers`](../../kernel/task.odin#L37) | Full handles offered by the blocked client, checked again on acceptance. |
| [`Task.offer_count`](../../kernel/task.odin#L38) | Remaining offers. Acceptance removes the first and wake clears all remaining offers. |
| [`Task.startup_slots`](../../kernel/task.odin#L39) | Tracks original grants. Moving or closing a handle clears its bit permanently. |
| [`Task.irq_slot`](../../kernel/task.odin#L40) | A handle slot held for device interrupt activation. |
| [`Task.critical`](../../kernel/task.odin#L41) | Causes `finish` to print the service's name and halt on any exit or fault. Set for init and the console. Init supervises the shell as an ordinary waitable task. |
| [`Task.completion`](../../kernel/task.odin#L42) | Tagged exit code, CPU fault record or forced termination. It remains available if the child finishes before the wait. |
| [`Task.preemptions`](../../kernel/task.odin#L43) | Number of exhausted CPU turns. `spin` reads it through `SYS_STATS` with selector zero. |
| [`Task.budget`](../../kernel/task.odin#L44) | Remaining CPU time and whether this turn already rotated early. |
| [`Task.label`](../../kernel/task.odin#L45) | Up to 32 diagnostic bytes copied from Startup.label. |
| [`Task.label_len`](../../kernel/task.odin#L46) | Number of valid bytes in `label`. Spaces have no special meaning. |
| [`Task.events`](../../kernel/task.odin#L47) | Published method levels, selected slot bits, a subset for release watches and the due time and mode. |
| [`tasks`](../../kernel/task.odin#L49) | Fixed array of 32 task records. Stable addresses let capabilities point to slots. An exited, uncollected child still occupies one. |
| [`current`](../../kernel/task.odin#L50) | Index chosen by `dispatch` before `resume`. `trap` uses it to find the owner of the interrupted register state. |

[Back to the function index](README.md)
