# Zosimos function index

The entries below link functions to their declarations and explain how they fit together. Line ranges point to the source for each step. Some excerpts omit surrounding setup or error handling. For foreign procedures the links point to the assembly implementation.

In **Odviser**, open Zosimos in Source view, select a declaration and open **Documentation** in the bottom panel. Select a field or enum value in **Outline** to see its own note. Odviser saves those notes in the local, Git-ignored `.odviser/project.json`. This directory contains a Markdown snapshot for reading outside the editor. Edits in one copy do not update the other.

For the current paired Q35 source, follow [the floating desktop](desktop.md) from startup to a confirmed frame. For background, see [paired scanout](../manual/11-graphics-and-display.md#paired-scanout) and [terminal wiring](../manual/12-terminal-and-input.md#122-wiring-on-the-normal-graphical-boot). The serial walkthroughs use `make run`. Follow the [ABI 22 reference](abi.md) and [storage path](storage.md) for current layouts, IRQs, launch grants, providers and devices.

## Paths through the code

- **First boot.** [`efi_main`](loader.md#efi_main) reads the images. [`_start`](assembly.md#_start) switches stacks. [`kernel_main`](kernel.md#kernel_main) sets up the CPU and memory. [`bootstrap`](tasks.md#bootstrap) prepares the first task and [`resume`](tasks.md#resume) enters user mode.
- **One command.** For `echo hello`, follow [`run`](shell.md#run) through [`launch_command`](abi.md#choosing-output), [`call`](syscalls.md#call) and [`spawn`](services.md#spawn). The [echo program](shell.md#echouser_main) prints the argument. [`make_wait`](syscalls.md#make_wait) and [`wait_child`](syscalls.md#wait_child) explain when the shell can issue the next prompt.
- **One delegation.** Trace [the two-worker example](../guides/abi-migration.md#following-one-delegation) through [`launch_on`](native.md#launch), [`configure`](services.md#configure) and [the kernel's copy and revocation paths](syscalls.md#tracking-a-delegated-endpoint).
- **Input and child exit.** Follow [the reader](../../user/events/main.odin) through [native waits](native.md#waiting-for-events), [kernel observation](../../kernel/events.odin#L165) and [`wait_child`](syscalls.md#wait_child).
- **Saving a file.** The [editor](../../user/files/saving.odin) submits work to a [provider](storage.md#volume-and-recovery). The [driver](storage.md#devices-and-limits) translates relative block numbers. If the reply never arrives, the [save receipt](storage.md#editor-save-recovery) can identify the published revision.
- **Service recovery.** [`supervise`](services.md#supervise) observes launches, shell exits and service failures together. [Retry deadlines](services.md#retry-deadlines) let the other monitors keep working between attempts.
- **Switching terminals.** Start with [selection and focus](desktop.md#selection-and-focus), then follow [the frame through the renderer and display](desktop.md#showing-a-frame-and-recovering-it). The [paired tests](desktop.md#tests-to-follow) interrupt this path during edits and saves.
- **Opening an installed window.** Follow [the launch and connection](desktop.md#installed-window-applications) from the desktop through [init](../../user/init/window.odin) to [Field](../../examples/field/main.odin), then one image through the scene and display.
- **Shutting down from the menu.** [`start_action`](../../user/compositor/start_control.odin) asks init for a [helper](services.md#launch-policy) with one shutdown grant. The [helper](../../user/shell/power.odin) checks storage before init requests power-off.
- **A fatal stop.** [`report_fatal`](kernel.md#panic_kernel) sends the first cause to the paired launcher, which [records and shows it](../../tools/mvp_vm.py) after the guest has stopped.
- **Compositor experiment.** Follow the [test supervisor and clients](../../user/compositor/experiment.odin) through [layout recovery](../../user/compositor/layout.odin) and [software composition](../../user/compositor/surface.odin). See how the [display test](../../tools/test_display.py#L287) compares frames before and after a compositor fault.
- **Synthetic focus test.** The [test source](../../user/compositor/experiment_input.odin) sends a synthetic key. [Focus routing](../../user/compositor/input.odin) selects one reader. Its [private frame messages](../../user/compositor/copy_ipc.odin) drive [staging and publication](../../user/compositor/frame.odin).
- **Terminal demonstration.** The [supervisor](../../user/compositor/terminal_supervisor.odin) connects the [session service](../../user/compositor/terminal_session.odin) to the [shell](../../user/shell/main.odin). Follow [plain text and typed edits](../../shared/terminal/session.odin) through the [application protocol](abi.md#graphical-terminal-io). The [view](../../user/compositor/terminal_demo.odin) pulls a [consistent snapshot](../../shared/terminal/snapshot.odin) of the [logical text](../../shared/terminal/text.odin) for [rendering](../../shared/terminal/display.odin). The [flowing view](../../shared/terminal/flow.odin) wraps paragraphs at the selected reading width. See the [reattachment test](../../tools/test_display.py#L430).
- **One selected object.** Follow [the test sessions](diagnostics.md#exercise_objects) through [CALL](syscalls.md#call) and [service checks](../../user/exercise/objects.odin). These run only in the scheduler test image.
- **One timer tick.** [`init_timer`](tasks.md#init_timer) establishes the tick. [`trap_entry`](assembly.md#trap_entry) distinguishes a busy CPU from an idle one. [`trap`](tasks.md#trap) saves a running task and [`dispatch`](tasks.md#dispatch) chooses who runs next.

## Reading the Odin examples

| Expression | How to read it here |
| --- | --- |
| `^Task`, `&tasks[i]`, `task^` | A pointer type, an address and the value at an address. For example, `task^ = {}` clears the task in its slot. |
| `request := rt.receive()^` | Copy the message value now. Keeping just the pointer would expose later writes to the same page. |
| `0..<count` and `1..=count` | The first range stops before `count`. The second includes it. Each visits `count` values for a positive count. |
| `cast(^Page)uintptr(frame)` | Interpret a numeric address as a pointer to a page. The code relies on the current mappings to make the address usable. |
| `proc "contextless"` and `proc "c"` | The first omits Odin's implicit context argument. The second follows the target's C calling convention, which differs between the loader and the kernel. |
| `-> !` | The procedure never returns to its caller. Look for the transfer of control, for example `resume` ending with `iretq`. |

For more background, see the [glossary](../guides/glossary.md), [address map](../guides/boot-and-memory.md) and [system call arguments](abi.md).

## Boot and image loading

| Source | Walkthroughs |
| --- | --- |
| [`loader/main.odin`](../../loader/main.odin) | [`efi_main`](loader.md#efi_main), [`reserve`](loader.md#reserve), [`fail`](loader.md#fail), [`log`](loader.md#log), [`putc`](loader.md#putc), [`enter_kernel`](loader.md#enter_kernel) |
| [`loader/uefi.odin`](../../loader/uefi.odin) | [`volume`](loader.md#volume), [`read_file`](loader.md#read_file) |
| [`shared/image/image.odin`](../../shared/image/image.odin) | [`parse`](images.md#parse), [`find`](images.md#find) |
| [`shared/image/image_test.odin`](../../shared/image/image_test.odin) | [`elf_requires_safe_load_regions`](images.md#elf_requires_safe_load_regions), [`elf_requires_safe_load_regions.valid`](images.md#elf_requires_safe_load_regionsvalid), [`tar_checks_names_and_lengths`](images.md#tar_checks_names_and_lengths) |
| [`kernel/main.odin`](../../kernel/main.odin) | [`kernel_main`](kernel.md#kernel_main), [`log`](kernel.md#log), [`panic_kernel`](kernel.md#panic_kernel), [`port_in`](kernel.md#port_in), [`port_out`](kernel.md#port_out), [`halt`](kernel.md#halt) |

## Kernel mechanisms

| Source | Walkthroughs |
| --- | --- |
| [`kernel/physical.odin`](../../kernel/physical.odin) | [`memory_init`](memory.md#memory_init) |
| [`kernel/memory.odin`](../../kernel/memory.odin) | [`table`](memory.md#table), [`alloc`](memory.md#alloc), [`release`](memory.md#release), [`boot_frame`](memory.md#boot_frame), [`direct_entry`](memory.md#direct_entry), [`protect_alias`](memory.md#protect_alias), [`page_flags`](memory.md#page_flags), [`new_space`](memory.md#new_space), [`map_page`](memory.md#map_page), [`frame_at`](memory.md#frame_at), [`prepare_stack`](memory.md#prepare_stack), [`destroy_space`](memory.md#destroy_space), [`load_tables`](memory.md#load_tables), [`flush_page`](memory.md#flush_page) |
| [`kernel/memory_object.odin`](../../kernel/memory_object.odin), [`kernel/bulk.odin`](../../kernel/bulk.odin), [`kernel/reservation.odin`](../../kernel/reservation.odin) | [Protected objects](../manual/04-memory.md#protected-cpu-objects), bulk transfers and [factory reservations](abi.md#factory-reservations) |
| [`kernel/clock.odin`](../../kernel/clock.odin), [`kernel/host_notice.odin`](../../kernel/host_notice.odin), [`kernel/boot_status.odin`](../../kernel/boot_status.odin) | [Timers and interrupts](../manual/05-tasks-scheduling-interrupts.md#56-traps-and-interrupts), host notices and [paired status codes](../manual/03-boot.md#310-interrupt-controllers-and-timers) |
| [`kernel/request.odin`](../../kernel/request.odin), [`kernel/process.odin`](../../kernel/process.odin), [`kernel/power.odin`](../../kernel/power.odin) | [Waitable requests](abi.md#waitable-requests), [stopping a task](../manual/13-shell-and-commands.md#1311-stopping-a-command) and [guest power](storage.md#guest-power-barrier) |
| [`kernel/pci.odin`](../../kernel/pci.odin), [`kernel/pci_claim.odin`](../../kernel/pci_claim.odin), [`kernel/pci_resources.odin`](../../kernel/pci_resources.odin), [`kernel/device.odin`](../../kernel/device.odin) | [Device inventory and claims](../manual/10-devices-and-drivers.md#101-the-device-model) and [interrupt routes](../manual/10-devices-and-drivers.md#105-interrupts) |
| [`kernel/paired_pci.odin`](../../kernel/paired_pci.odin), [`kernel/paired_budget.odin`](../../kernel/paired_budget.odin) | [Logical device roles](../manual/10-devices-and-drivers.md#101-the-device-model) and [startup capacity](../manual/09-init-and-supervision.md#paired-startup-capacity) |
| [`kernel/virtio_gpu.odin`](../../kernel/virtio_gpu.odin) | [Virtio-GPU grant](kernel.md#virtio-gpu-grant) and [range tests](../../kernel/virtio_gpu_test.odin) |
| [`kernel/display.odin`](../../kernel/display.odin) | [Diagnostic display grant](kernel.md#diagnostic-display-grant) and [bounds tests](../../kernel/boot_test.odin) |
| [`kernel/task.odin`](../../kernel/task.odin) | [`bootstrap`](tasks.md#bootstrap), [`prepare`](tasks.md#prepare), [`init_timer`](tasks.md#init_timer), [`trap`](tasks.md#trap), [`wake`](tasks.md#wake), [`scan_waits`](tasks.md#scan_waits), [`dispatch`](tasks.md#dispatch), [`finish`](tasks.md#finish), [`notify_exit`](tasks.md#notify_exit), [`hex`](tasks.md#hex), [`setup_cpu`](tasks.md#setup_cpu), [`resume`](tasks.md#resume), [`idle`](tasks.md#idle), [`fault_address`](tasks.md#fault_address) |
| [`kernel/capability.odin`](../../kernel/capability.odin) | [Copy, move, close and revocation](syscalls.md#tracking-a-delegated-endpoint) |
| [`kernel/events.odin`](../../kernel/events.odin) | [Readiness publication](../../kernel/events.odin#L16), [pending calls](../../kernel/events.odin#L36), [observation](../../kernel/events.odin#L165), [handle validation](../../kernel/events.odin#L220), [parking](../../kernel/events.odin#L234) and [resumption](../../kernel/events.odin#L270) |
| [`kernel/syscall.odin`](../../kernel/syscall.odin) | [`syscall`](syscalls.md#syscall), [`lookup`](syscalls.md#lookup), [`empty_slot`](syscalls.md#empty_slot), [`buffer`](syscalls.md#buffer), [`message`](syscalls.md#message), [`call`](syscalls.md#call), [`receive`](syscalls.md#receive), [`deliver`](syscalls.md#deliver), [`reply`](syscalls.md#reply), [`create`](syscalls.md#create), [`grant`](syscalls.md#grant), [`make_wait`](syscalls.md#make_wait), [`completion_slot`](syscalls.md#completion_slot), [`wait_child`](syscalls.md#wait_child) |

The host tests cover [IPC](../../kernel/ipc_test.odin), [capability transfer](../../kernel/capability_test.odin), [lifetime and revocation](../../kernel/lifetime_test.odin), [events](../../kernel/events_test.odin) and [process completion](../../kernel/completion_test.odin).

## User programs and their runtime

| Source | Walkthroughs |
| --- | --- |
| [`shared/native/capability.odin`](../../shared/native/capability.odin) | [Capability wrappers](native.md#managing-capabilities) |
| [`shared/native/io.odin`](../../shared/native/io.odin) | [`write`](native.md#write), [`read`](native.md#read), [partial I/O and retries](abi.md#fallible-console-io) |
| [`shared/catalog/catalog.odin`](../../shared/catalog/catalog.odin) | [Index format](../guides/boot-and-memory.md#boot-application-index), [validation and lookup](services.md#inituser_main), [tests](../../shared/catalog/catalog_test.odin) |
| [`shared/protocol/grants.odin`](../../shared/protocol/grants.odin) | [Named startup grants](abi.md#authority-at-startup) |
| [`shared/native/events.odin`](../../shared/native/events.odin) | [Wait sets and readiness](native.md#waiting-for-events) |
| [`shared/native/native.odin`](../../shared/native/native.odin) | [`invoke`](native.md#invoke), [`startup`](native.md#startup), [`message`](native.md#message), [`program`](native.md#program), [`args`](native.md#args), [`exit`](native.md#exit), [`handle`](native.md#handle), [`receive_offers`](native.md#receive_offers), [`receive`](native.md#receive), [`reply`](native.md#reply), [`request`](native.md#request), [`launch`](native.md#launch), [`launch_command`](abi.md#choosing-output), [`launch_on`](native.md#launch), [`wait`](native.md#wait), [`grant_endpoint`](native.md#grant_endpoint) |
| [`user/init/main.odin`](../../user/init/main.odin) | [`init.user_main`](services.md#inituser_main), [`serve_launch`](services.md#serve_launch), [`spawn`](services.md#spawn), [`load`](services.md#load), [`configure`](services.md#configure) |
| [`user/init/window.odin`](../../user/init/window.odin), [`user/init/loading.odin`](../../user/init/loading.odin), [`user/init/builds.odin`](../../user/init/builds.odin) | [Installed window launches](desktop.md#installed-window-applications), inert construction and [running build lifetimes](../manual/08-native-runtime-and-apps.md#installed-commands) |
| [`user/init/power.odin`](../../user/init/power.odin), [`user/shell/power.odin`](../../user/shell/power.odin) | [Power barrier](storage.md#guest-power-barrier) and the Start menu helper |
| [`user/init/choice.odin`](../../user/init/choice.odin), [`user/init/launcher.odin`](../../user/init/launcher.odin), [`user/shell/choice.odin`](../../user/shell/choice.odin), [`user/shell/keep.odin`](../../user/shell/keep.odin) | [Selecting](storage.md#selecting-an-unrecognized-drive) and [keeping](storage.md#keeping-a-chosen-drive) an unrecognized drive |
| [`user/init/hardware.odin`](../../user/init/hardware.odin), [`user/hwcoord/main.odin`](../../user/hwcoord/main.odin) | [Selecting and supervising drivers](../manual/10-devices-and-drivers.md#driver-supervision) |
| [`user/init/storage.odin`](../../user/init/storage.odin), [`user/block/main.odin`](../../user/block/main.odin) | [Selecting the device](../manual/14-storage.md#how-a-disk-becomes-available) and [checking the allowed range](../manual/10-devices-and-drivers.md#block-command-authority) |
| [`user/init/supervisor.odin`](../../user/init/supervisor.odin) | [`supervise`](services.md#supervise), [retry deadlines](services.md#retry-deadlines), [`report`](services.md#report) |
| [`user/console/main.odin`](../../user/console/main.odin) | [`console.user_main`](services.md#consoleuser_main), [`pump`](services.md#pump), [`publish`](services.md#publish), [`serve`](services.md#serve), [`read_register`](services.md#read_register), [`write_register`](services.md#write_register) |
| [`user/init/render_service.odin`](../../user/init/render_service.odin) | [Optional floating desktop admission](desktop.md#from-driver-admission-to-a-prompt) |
| [`user/compositor/desktop.odin`](../../user/compositor/desktop.odin), [`user/compositor/live_point.odin`](../../user/compositor/live_point.odin) | [Window selection, targeting and activation](desktop.md#selection-and-focus) |
| [`user/compositor/start_menu.odin`](../../user/compositor/start_menu.odin), [`user/compositor/start_control.odin`](../../user/compositor/start_control.odin) | [Start menu targets, state and drawing](desktop.md#selection-and-focus) |
| [`user/compositor/desktop_client.odin`](../../user/compositor/desktop_client.odin), [`user/compositor/window_client.odin`](../../user/compositor/window_client.odin), [`user/compositor/client_turn.odin`](../../user/compositor/client_turn.odin), [`user/compositor/chosen_file.odin`](../../user/compositor/chosen_file.odin), [`user/compositor/park.odin`](../../user/compositor/park.odin) | [Installed window control, images and file selection](desktop.md#installed-window-applications) |
| [`shared/protocol/window.odin`](../../shared/protocol/window.odin), [`shared/protocol/window_events.odin`](../../shared/protocol/window_events.odin), [`shared/protocol/window_document.odin`](../../shared/protocol/window_document.odin), [`shared/native/window.odin`](../../shared/native/window.odin) | [Window protocol and client runtime](../manual/08-native-runtime-and-apps.md#installed-window-applications) |
| [`user/compositor/session_size.odin`](../../user/compositor/session_size.odin) | [Resize offers, frozen rows and current edits](desktop.md#moving-and-resizing) |
| [`user/compositor/composition.odin`](../../user/compositor/composition.odin), [`user/display/final.odin`](../../user/display/final.odin) | [Retained images, worker replacement and display confirmation](desktop.md#showing-a-frame-and-recovering-it) |
| [`user/display/virtio.odin`](../../user/display/virtio.odin) | [Virtio-GPU 2D](../manual/10-devices-and-drivers.md#104-the-virtio-gpu-grant) and [driver tests](../../user/display/virtio_test.odin) |
| [`user/display/main.odin`](../../user/display/main.odin) | [Paired and diagnostic presentation](../manual/11-graphics-and-display.md#112-the-display-service), [protocol](../../shared/protocol/display.odin) and [bounds tests](../../user/display/display_test.odin) |
| [`shared/terminal/display.odin`](../../shared/terminal/display.odin) | [CPU console](../manual/11-graphics-and-display.md#113-console-mirroring-and-display-recovery) and [renderer tests](../../shared/terminal/display_test.odin) |
| [`user/shell/main.odin`](../../user/shell/main.odin) | [`shell.user_main`](shell.md#shelluser_main), [`split`](shell.md#split), [`report_exit`](shell.md#report_exit), [`run`](shell.md#run) |
| [`user/shell/recovery.odin`](../../user/shell/recovery.odin) | [Recovery test and survivor worker](../guides/lab.md#serial-logs) |
| [`examples/field`](../../examples/field) | [Installed window example](../guides/local-applications.md#open-field-beside-two-terminals) |
| [`user/echo/main.odin`](../../user/echo/main.odin) | [`echo.user_main`](shell.md#echouser_main) |

## Assembly, diagnostic programs and host tools

| Source | Walkthroughs |
| --- | --- |
| [`arch/x86_64/cpu.asm`](../../arch/x86_64/cpu.asm) | [`_start`](assembly.md#_start), [`trap_entry`](assembly.md#trap_entry), [Assembly bindings](assembly.md#routines-called-from-odin) |
| [`user/exercise/lifetime.odin`](../../user/exercise/lifetime.odin) | [Delegation and release watches](diagnostics.md#exerciseuser_main) |
| [`user/events/main.odin`](../../user/events/main.odin) | [Input and child exit regression](host.md#main) |
| [`user/probe/main.odin`](../../user/probe/main.odin) | [`probe.user_main`](diagnostics.md#probeuser_main) |
| [`user/fault/main.odin`](../../user/fault/main.odin) | [`fault.user_main`](diagnostics.md#faultuser_main) |
| [`user/spin/main.odin`](../../user/spin/main.odin) | [`report`](diagnostics.md#report), [`spin.user_main`](diagnostics.md#spinuser_main) |
| [`user/exercise/capabilities.odin`](../../user/exercise/capabilities.odin) | [Transfer and cleanup regression](diagnostics.md#exerciseuser_main) |
| [`user/exercise/completion.odin`](../../user/exercise/completion.odin) | [Structured process completion](abi.md#structured-process-completion) |
| [`user/exercise/output.odin`](../../user/exercise/output.odin) | [Silent and redirected output](diagnostics.md#exercise_output) |
| [`user/exercise/io.odin`](../../user/exercise/io.odin) | [Named grants and partial I/O](../guides/lab.md) |
| [`user/exercise/objects.odin`](../../user/exercise/objects.odin) | [Session lookup and access checks](diagnostics.md#exercise_objects) |
| [`user/exercise/object_clients.odin`](../../user/exercise/object_clients.odin) | [`exercise_objects`](diagnostics.md#exercise_objects) |
| [`user/exercise/main.odin`](../../user/exercise/main.odin) | [`exercise.user_main`](diagnostics.md#exerciseuser_main), [`exercise_arguments`](diagnostics.md#exercise_arguments) |
| [`tools/mvp.py`](../../tools/mvp.py), [`tools/pairing.py`](../../tools/pairing.py), [`tools/provision.py`](../../tools/provision.py), [`tools/release.py`](../../tools/release.py), [`tools/legacy.py`](../../tools/legacy.py) | [Graphical launch](../guides/getting-started.md#start-from-source) and [workspace files](../guides/storage.md#workspace-files-and-recovery) |
| [`tools/migrate.py`](../../tools/migrate.py) | [Moving a collection to another disk](../guides/storage.md#move-a-collection-to-another-disk) and [its rules](../design/decisions.md#moving-a-collection-between-vm-disks) |
| [`tools/v0.1.0-tools.tar.xz`](../../tools/v0.1.0-tools.tar.xz) | [Converting a workspace from before v0.1.0](../guides/storage.md#convert-a-workspace-from-before-v010) and [how to reproduce the archive](../manual/16-testing.md#workspace-and-disk-selection) |
| [`tools/bundle.py`](../../tools/bundle.py) | [`make_image`](host.md#make_image), [`make_image.mtools`](host.md#make_imagemtools) |
| [`tools/test_display.py`](../../tools/test_display.py) | [Screen capture](../../tools/test_display.py#L65) and [display recovery tests](../../tools/test_display.py#L214) |
| [`tools/test.py`](../../tools/test.py) | [`Serial.__init__`](host.md#serial__init__), [`Serial.expect`](host.md#serialexpect), [`Serial.quiet`](host.md#serialquiet), [`Serial.prompt`](host.md#serialprompt), [`Serial.command`](host.md#serialcommand), [`boot`](host.md#boot), [`main`](host.md#main) |

## Data and layouts

- [Structured launch](abi.md#structured-launch) describes the [encoder and decoder](../../shared/protocol/launch.odin).
- [Grant labels and methods](../../shared/protocol/protocol.odin) define the user-space conventions for the console and launcher.
- [Shared addresses, records and syscall numbers](contracts.md) define the interface between executables.
- [Firmware protocols](loader.md#protocol-and-file-handles) and [ELF headers](images.md#elf64-record-layouts) describe the bytes the loader reads.
- [Page-table bits](memory.md#entry-bits), [frame ownership](memory.md#frame-ownership) and [saved registers](tasks.md#saved-cpu-state) describe how a task gets its own memory and CPU state.
- [Task states](tasks.md#task-lifecycle), [capabilities](tasks.md#capabilities) and [task fields](tasks.md#task-records) explain which tasks can run and communicate.
- [Interrupt tables and stacks](assembly.md#tables-and-stacks), [kernel layout](assembly.md#kernel-executable) and [user layout](assembly.md#user-executable) connect assembly to the linker scripts.
