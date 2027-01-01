# Appendix A · Reference tables

Quick lookup for numbers, methods, labels and messages. Definitions live in [`shared/abi/`](../../shared/abi/), [`shared/protocol/`](../../shared/protocol/) and [`shared/storage/protocol.odin`](../../shared/storage/protocol.odin).

## Addresses and sizes

| Constant | Value | Meaning |
|---|---|---|
| `PAGE` | 4,096 | Page and frame size |
| `BOOT_LIMIT` | `0x10000000` (256 MiB) | Exclusive early staging limit |
| `LOW_DMA_END` | `0x10000000` | Exclusive device reach on trusted fixtures |
| `DIRECT_BASE` | `0xffff800000000000` | Supervisor RAM offset |
| `KERNEL_BASE` | `0x04000000` (64 MiB) | Linked virtual base, 8 MiB window |
| `USER_BASE` | `0x40000000` | Start of every program image |
| `IMAGE_LIMIT` | `0x401ed000` | End of the image window (also the stack guard page) |
| `STACK_TOP` | `0x401fe000` | Initial stack top. `RSP` starts 8 bytes below. |
| `STACK_PAGES` | 16 | 64 KiB stack |
| `BUFFER` | `0x401fe000` | Private buffer page |
| `STARTUP` | `0x401ff000` | Read-only startup page |
| `USER_END` | `0x40200000` | End of the image, stack and startup window |
| `PRIVATE_BASE` | `0x40400000` | First address for optional private launch memory |
| `PRIVATE_MAX_PAGES` | 1,024 | 4 MiB upper bound. START maps only the approved pages. |
| [`OBJECT_BASE`](../../kernel/memory_object.odin#L8-L15) | `0x41000000` | Twelve 8 MiB slots for protected CPU objects |
| `DEVICE_BASE` | `0x48000000` | Device register window |
| `DEVICE_DMA` | `0x48010000` | Eight DMA pages |
| `DEVICE_INFO` | `0x48020000` | Read-only device information |
| `EXCHANGE` | `0x48021000` | Storage exchange page |
| `BUNDLE` | `0x50000000` | Boot bundle (init only) |
| `MAX_BUNDLE` | 4 MiB | Bundle size limit |
| `DISPLAY_BASE` | `0x60000000` | Display mapping |
| `DISPLAY_LIMIT` | 64 MiB | Display mapping limit |
| `GPU_BYTES` | 8 or 16 MiB | One or two 8 MiB Virtio-GPU backings |
| Local APIC (kernel) | `0x30000000` | Supervisor-only, Q35 |
| `REQUEST_RESULT_OFFSET` | 3,752 | COLLECT result in the buffer page |
| `WAIT_RESULT_OFFSET` | 3,768 | WAIT_ANY readiness, closure and expiry in the buffer page |
| `HANDLES_OFFSET` | 3,792 | Handle list in the buffer page |
| `COMPLETION_OFFSET` | 4,048 | Completion record in the buffer page |
| `HANDLE_COUNT` | 32 | Slots per task |
| `MAX_OFFERS` | 8 | Endpoints offered per CALL |
| `VERSION` | 22 | Native ABI |
| `MAGIC` | `0x4f44494e4f533031` | Boot handoff magic |

## Status codes

| Code | Name | Defined by |
|---:|---|---|
| −1 | `INVALID` | Kernel |
| −2 | `DENIED` | Kernel |
| −3 | `BUSY` | Kernel |
| −4 | `NO_SPACE` | Kernel |
| −5 | `NOT_FOUND` | Kernel |
| −6 | (retired) | Former fault sentinel |
| −7 | `BAD_IMAGE` | Kernel |
| −8 | `CLOSED` | Kernel |
| −9 | `WOULD_BLOCK` | Kernel and services |
| −10 | `DEADLOCK` | Kernel |
| −11 | `ABANDONED` | Kernel reply after caller death or detachment |
| −12 | `CANCELLED` | Request cancellation or guard withdrawal |
| −20 | `CONFLICT` | Storage |
| −21 | `EXISTS` | Storage |
| −22 | `NOT_EMPTY` | Storage |
| −23 | `IO` | Storage |
| −24 | `WRONG_TYPE` | Storage |
| −25 | `OFFLINE` | Storage |
| −26 | `CORRUPT` | Storage |
| −27 | `UNCERTAIN` | Storage |
| −28 | `AT_ROOT` | Storage |
| −29 | `MOVE_UNCERTAIN` | Storage client |
| −30 | `RESTART_LIMIT` | Storage |
| −31 | [`NEWER_APP`](../../shared/storage/protocol.odin) | Storage. The installed application requires newer software. |
| −32 | [`RECORDED_WINDOW`](../../shared/storage/protocol.odin) | Storage. The name belongs to an installed window application that this command lookup cannot open. Use a paired build with window v1. |

Private services use further codes. The meaning depends on the method that returned them.

| Codes | Used by |
|---|---|
| −40 | [Launch](../../shared/protocol/grants.odin). The program does not support the requested action. |
| −41 to −45 | [Installed program preparation](../../shared/protocol/loading.odin). Preparation failed, the build changed or storage is offline. −44 means a window application was run as a command and −45 the reverse. |
| −51 to −54, −56 | [Draft and Save As recovery](../../shared/protocol/draft.odin) |
| −55, −60 | [Shutdown](../../shared/protocol/supervision.odin). Temporary storage retired or a volume that never started. |
| −57 to −59 | [Using an unrecognized disk](../../shared/protocol/choice.odin). Protected, moved or uncertain. |
| −101 to −109 | [Window launches](../../shared/protocol/window.odin). No surface, route, build, worker, image, writer, instance or child, or a window still open. |

## System call numbers

These are the 42 standard calls in native ABI 22. The [private extensions](07-system-call-reference.md#private-build-extensions) depend on the image.

| # | Name | # | Name |
|---:|---|---:|---|
| 0 | VERSION | 16 | MAKE_WAIT |
| 1 | EXIT | 17 | WAIT_ANY |
| 2 | CALL | 18 | SET_READY |
| 3 | RECEIVE | 19 | CLOSE |
| 4 | REPLY | 20 | DUPLICATE |
| 5 | CREATE | 21 | MINT_ENDPOINT |
| 6 | MAP | 22 | ACCEPT_ENDPOINT |
| 7 | GRANT | 23 | GRANT_COPY |
| 8 | START | 24 | REVOKE |
| 9 | ABORT | 25 | STARTUP_HANDLE |
| 10 | WAIT | 26 | REVOKE_DESCENDANTS |
| 11 | IN | 27 | ENDPOINT_INFO |
| 12 | OUT | 28 | ATTACH |
| 13 | SLEEP_TICK | 29 | CONTROL_ENDPOINT |
| 14 | STATS | 30 | REARM_SERIAL |
| 15 | GRANT_WITH_REPLY_CAP | 31 | DEVICE_IRQ |
| 32 | MONOTONIC_NS | 33 | CREATE_RESERVED |
| 34 | RETIRE_RESERVATION | 35 | TASK_ACCESS |
| 36 | INSPECT | 37 | TERMINATE |
| 38 | SUBMIT | 39 | COLLECT |
| 40 | ACCEPT_LOCAL | 41 | POWER |

Constants used with them: `SELF` = 1, `FACTORY` = 2, `PORT` = 3, `FRAME_STATS` = 4, `RECEIVE_POLL` = 1, `REPLY_VALUE` = 1, `REPLY_HANDLE` = 2, `FOREVER` = −1, permission flags `X` = 1, `W` = 2, `R` = 4.

## Methods by service

Methods are meaningful only for the service that defines them. The same number can mean different things on different services.

| Service | Method | Value | Reply | Holder |
|---|---|---:|---|---|
| Console | READ | 1 | value | Shell (`os.input`) |
| Console | WRITE | 2 | value | Shell and commands (`os.output`), init (diagnostics) |
| Console | DISPLAY_READY | 6 | value | Replacement display service (`os.display_setup`) |
| Init | LAUNCH | 3 | handle | Shell and delegates (`os.launcher`) |
| Init | COMMAND_FIRST + slot | 50, 51 | handle | Graphical shells and workspaces |
| Init | EXECUTE_FIRST + slot | 57, 58 | handle | Holder of a managed launch ticket |
| Init | CANCEL_FIRST + slot | 52, 53 | value | Terminal session for this slot |
| Init | INSPECT_COMMANDS | 54 | value | Desktop shells |
| Init | STOP_COMMAND | 55 | value | Desktop shells |
| Init | INIT_LOG | 35 | value | Console or first terminal |
| Init | SECOND_LOG | 38 | value | Second terminal |
| Init | POWER_METHOD | 0x504f5752 | handle | Main graphical shells |
| Init | [MENU_SHUTDOWN](../../shared/protocol/supervision.odin) | 0x504f574d | handle | Floating scene asks for one shutdown helper (`shutdown`) |
| Init | SHUTDOWN_STEP | 0x504f5753 | handle | The shutdown helper. Reboot is refused. |
| Init | [CHOICE_FIRST](../../shared/protocol/choice.odin) + slot | 0x43480010, 0x43480011 | value | Main shells on the persistent grid read facts about an unrecognized disk (`os.disk_choice`) |
| Init | CHOICE_GRANT_FIRST + slot | 0x43480020, 0x43480021 | handle | Same shells obtain one narrow driver right (`os.disk_grant`) |
| Init | [WINDOW_CONNECT](../../shared/protocol/window.odin) | 0x57490001 | handle | Installed window application (`os.window.v1`) |
| Init | WINDOW_FACTORY | 0x57490010 | value | Desktop supervisor launches and stops one [installed window](09-init-and-supervision.md#installed-window-applications) (`windows`) |
| Init | [WINDOW_PICK](../../shared/protocol/window_document.odin) | 0x57490011 | handle | Desktop supervisor selects one file for that application (`choose-file`) |
| Init | LOAD_WINDOW | 0x4c440012 | value | Loader preparing a window application (`mapping`) |
| Init | PREPARE_INSTALLED | 0x4c440001 | handle | Main shells on the persistent grid |
| Init | LOAD_FIRST + slot | 0x4c440010, 0x4c440011 | value | Installed program loader |
| Init | STAGE_RESOLVE, INSTALL_RESOLVE, UNINSTALL_RESOLVE | 0x53460010, 0x53460011, 0x53460013 | handle | Persistent shell and authorized workers |
| Init | LIVE_BUILDS | 0x53460012 | value | Home volume provider |
| Init | CONSOLE_READY | 4 | value | Console during setup (`os.console_setup`) |
| Init | RESOLVE | 5 | handle | Shell (`os.collections`) |
| Init | WINDOW_LAUNCH | 9 | handle | Desktop supervisor (`os.launcher`) |
| Display | PRESENT | 5 | value | Console or compositor (`os.boot_display`, `screen`) |
| Init | INPUT_EXIT, SCENE_EXIT | 36, 37 | value | Desktop supervisor |
| Init | REPLACE_INPUT, REPLACE_SCENE | 41, 42 | handle | Desktop supervisor |
| Display | DISPLAY_STOPPED | 0x44495350 | value | Init freezes presentation, offers recovery, resumes or disables the display |
| Keyboard driver | KEY_RECOVERY | 0x4b524554 | value | Init suspends normal input and requests one fresh F12 gesture |
| Init | GRID_READY | 47 | value | Rebuilding desktop confirms attachment after an explicit recovery |
| Init | SHELL_RECOVERY | 46 | value | Current desktop reads shell and session offers and can retry a stopped shell |
| Init | SESSION_RENEW | 48 | handle | Current desktop starts one fresh session and fetches its snapshot grant |
| Init | [POINT_SPARE](../../user/init/standby.odin) | 0x534713 | handle | Input service requests the standby pointer |
| Init | [RENDER_ROLE](../../user/init/render_service.odin) | 0x534722 | handle | Floating scene obtains a worker or a session size endpoint |
| Init | SCENE_FOCUS | 43 | handle | Compositor |
| Init | PROMPT_READY | 49 | value | Paired compositor during startup |
| Terminal session | SHELL_START | 27 | handle | Supervised shell |
| Terminal session | FOREGROUND + context | 256–287 | handle | Shell or workspace |
| Terminal session | DISARM | 56 | value | Shell tracking a command |
| Terminal session | SESSION_INPUT | 31 | value | Replacement input provider or diagnostic issuer |
| Terminal session | READ | 1 | value | Shell (`os.input`) |
| Terminal session | WRITE | 2 | value | Shell and commands |
| Terminal session | TERMINAL_EDIT | 7 | value | Diagnostic shell (`os.terminal.edit`) |
| Terminal session | TERMINAL_INFO | 8 | value | Diagnostic supervisor |
| Terminal session | SESSION_CONTROL | 11 | value | Desktop supervisor (`session`) |
| Terminal session | SCREEN_READ | 18 | value | Desktop supervisor and view (`snapshot`). A floating view uses the [`grid-v1` request](../../user/compositor/grid_transfer.odin). |
| Terminal session | [GRID_SIZE](../../user/compositor/session_size.odin) | 0x534721 | value | Floating scene checks and applies session geometry |
| Terminal session | TERMINAL_CLEAR | 45 | value | Active grid shell |
| Terminal session | DRAFT_EDIT, DRAFT_ADMIN | 0x44520001, 0x44520002 | value | Editor and owning shell respectively |
| Terminal session | DRAFT_PENDING | 0x44520003 | value | Init observes readiness during power checks |
| Terminal session | LINE_EDIT | 19 | value | Shell (`os.terminal.line`), editor and workspace (`line`) |
| Launching shell | SAVE_AS_METHOD | 0x53617665 | handle | Editor (`save-as`) |
| Editor | SAVE_AS_LIFETIME | 0x53617666 | value | Launching shell observes closure |
| Supervisor | REGISTER | 10 | value | Diagnostic view, compositor or session (`ready`) |
| Compositor | CONTROL | 11 | handle | Desktop supervisor |
| Compositor | PAINT + *n* | 12 + *n* | value | View of surface *n* |
| Compositor | SOURCE | 14 | value | Desktop supervisor |
| Compositor | KEYS + *n* | 16 + *n* | value | Diagnostic session of surface *n* |
| Compositor | RENDER_LIFETIME | 0x534723 | value | Renderer observes scene closure |
| Renderer | [COMPOSE](../../shared/render/job.odin) | 0x524e4401 | value | Floating scene submits a composition job |
| Display | [STAGE_PIXELS](../../user/display/final.odin) | 0x534724 | value | Renderer fills the hidden image authorized by the scene |
| Compositor | WINDOW_STREAM | 0x57490002 | value | Installed window application submits images and collects input |
| Compositor | WINDOW_DOCUMENT | 0x57490003 | handle | Same application picks up the selected file |
| Compositor | SCENE_LIFETIME | 44 | value | Input service observes closure |
| Desktop | DESKTOP_LIFETIME | 39 | value | Input service observes closure |
| Desktop | VIEW_BIND + *n* | 70, 71 | handle | Grid view of slot *n* fetches its paint grant |
| Desktop | VIEW_ACTION + *n* | 72, 73 | value | Same view fetches work and acknowledges presentations |
| Input service | INPUT_FOCUS | 23 | value | Compositor |
| Input service | INPUT_ACTION | 24 | value | Desktop |
| Input service | Read, status, target | 25, 26, 30 or 32, 33, 34 | value | One terminal session |
| Diagnostic view | CONTROL | 11 | value | Diagnostic supervisor |
| Pointer driver | [POINTER_READ](../../shared/protocol/pointer.odin) | 1 | value | Input service (`os.pointer`) |
| Keyboard driver | KEY_EVENT | 20 | value | Input service (`os.keyboard`) |
| Keyboard driver | KEY_RESET | 22 | value | Input service |
| Filesystem | QUIESCE | 0x53460016 | handle | Power barrier requested through init. The message carries `Held`: version, generation and entries |
| Keyboard driver | KEY_READY | 21 | value | Init (start-up check) |
| Filesystem | ROOT + *n* | `0x53460000` + *n* | handle | Init (one per collection, *n* = 0–5) |
| Filesystem | session | from `0x100000001` | handle (collections) or value | The client that opened it |
| [Paired coordinator](../../user/hwcoord/main.odin) | SELECT_BOOT | `0x534710` | value | Init requests a driver selection |
| Block driver | BLOCK_READY | `0x534711` | value | Init checks a candidate before starting the provider |
| Block driver | BLOCK | `0x424c4b` | value | Its filesystem provider (`disk`) |

## Grant labels

| Label | Assigned by | Endpoint |
|---|---|---|
| `os.input` | Init | READ on the console or terminal session |
| `os.output` | Init, or a launcher via tag 0 | WRITE on a sink |
| `os.document.read.v1` | Launcher via tag 255, after output | [Selected document](08-native-runtime-and-apps.md#opening-a-selected-document) for a declared reader |
| `os.launcher` | Init | LAUNCH (shell) or WINDOW_LAUNCH (desktop) on init |
| `os.shell.start` | Init | SHELL_START on this terminal |
| `os.power` | Init | Request [guest reboot or shutdown](09-init-and-supervision.md#913-responsiveness) |
| `os.prepare.v1` | Init | Prepare an installed command on the persistent grid |
| `os.disk_choice`, `os.disk_grant` | Init | CHOICE_FIRST and CHOICE_GRANT_FIRST for [choosing a disk](14-storage.md#choosing-an-unrecognized-disk) on the persistent grid |
| `os.window.v1` | Init → installed window application | WINDOW_CONNECT on init |
| `os.stage.v1`, `os.install.v1`, `os.uninstall.v1` | Init | Resolve the corresponding [personal application grant](../code/storage.md#installation-records) |
| `builds`, `mapping` | Init → `appload` | Read the selected build and stream its pages to init |
| `draft` | Shell → editor | Maintain the private recovery copy in this terminal |
| `os.commands` | Init | Register preparation and obtain a launch ticket for this slot |
| `os.inspect`, `os.stop` | Init | List and stop managed commands |
| `cancel` | Init → terminal | Cancel only the matching command in this slot |
| `os.collections` | Init | RESOLVE on init |
| `os.terminal.line` | Init | LINE_EDIT on the terminal session |
| `os.terminal.edit` | Diagnostic init | TERMINAL_EDIT on the terminal session |
| `os.serial` | Init | COM1 Port capability |
| `os.com1_irq` | Init | COM1 Interrupt capability |
| `os.console_setup` | Init | CONSOLE_READY on init |
| `diagnostics` | Init | INIT_LOG for the console or first terminal, SECOND_LOG for the second |
| `os.boot_display` | Init | PRESENT on the display service |
| `os.display_setup` | Init | DISPLAY_READY on the console |
| `os.keyboard`, `reset` | Init → input service | KEY_EVENT and KEY_RESET on the keyboard driver |
| `os.pointer`, `spare` | Init → input service, when available | POINTER_READ on the tablet driver and POINT_SPARE on init |
| `os.window` | Init → input service or recovery keyboard | [Host_Notice](07-system-call-reference.md#private-build-extensions) for the current owner of the host link |
| `renderer` | Init → floating scene | RENDER_ROLE on init |
| `shutdown` | Init → floating scene and shutdown helper | MENU_SHUTDOWN for the scene, SHUTDOWN_STEP for the helper |
| `windows`, `choose-file` | Init → desktop on the paired build | WINDOW_FACTORY and, with room for an application, WINDOW_PICK |
| `lifetime`, `pixels` or `pixels-wide` | Init → renderer | Observe scene loss and stage the authorized image on the display |
| `os.frame_stats` | Test init | Frame_Stats |
| `session`, `snapshot` and `session2`, `snapshot2` | Init → desktop | SESSION_CONTROL and SCREEN_READ on each terminal session |
| `disk` | Init → provider | BLOCK on the provider's driver |
| `ready` | Diagnostic supervisor → view | Registration endpoint |
| `snapshot`, `binding`, `actions` | Desktop → grid view | SCREEN_READ, VIEW_BIND and VIEW_ACTION for its slot |
| `screen`, `focus_source` | Init → compositor | PRESENT on the display and SCENE_FOCUS on init |
| `prompt` | Init → paired compositor | PROMPT_READY on init while startup is pending |
| `input_exit`, `scene_exit` | Init → desktop | Retained service reports |
| `replace_input`, `replace_scene` | Init → desktop | Replacement methods for those service instances |
| `renew` | Init → desktop | SESSION_RENEW for a retired terminal slot |
| `restored` | Init → rebuilding desktop | GRID_READY during emergency recovery |
| `retry_shell` | Init → desktop | SHELL_RECOVERY for the two graphical slots |
| `bind`, `bind2` | Init → replacement input service | SESSION_INPUT on the two live terminals |
| `object`, `destination`, `entry` | Shell → `files` | Storage sessions |
| `creation` | Shell → `files` | First save for a pending document or Apply_Create for a directory |
| `new-file` | Shell → `files` | One destination name for a document copy or cross-volume move |
| `move-to` | Shell → `files` | One vacant name for a local move. The paired `object` identifies the source selection. |
| `keyboard`, `line` | Shell → `edit` | Reader and optional line editor |
| `save-as` | Shell → `edit` | [Choose one new document](../code/abi.md#graphical-terminal-io) |
| `launch`, `commands` | Shell → `workspace` | Ordinary launcher and, on the grid, managed launcher |
| `foreground` or `keyboard` | Shell → `workspace` | Child controller on the grid or serial reader |
| `project`, `source`, `output`, `temporary` | Shell → `workspace` | Directory collections |

## Boot bundle members

| Member | Kind |
|---|---|
| `init`, `console`, `display`, `virtio-display`, `shell`, `filesystem`, `block`, `grid`, `grid-view`, `keyboard`, `appload` | Boot roles, loaded by fixed key according to the image |
| `hwcoord`, `keyboard32`, `pointer` | Hardware coordinator, alternate keyboard build and pointer driver in the current [paired kit](../../tools/mvp.mk) |
| `matcher`, `boot-origin` | Roles in separate diagnostic images |
| `app.N` | Applications, reachable only through `apps` |
| `apps` | [Application index](09-init-and-supervision.md#96-the-application-index) (format 2 with an action byte per entry) |
| `mounts` | [Drives, layouts, volume bindings and data ranges](14-storage.md#boot-record-and-host-tools) in storage images |
| `font-license.txt` | Font notice |
| `notices.txt` | Third-party notices (shaping image) |

## PCI functions

These are the default or diagnostic addresses. The paired guest discovers devices and uses [logical roles](10-devices-and-drivers.md#102-device-grants) 5–7 for candidate data drives, 8 for graphics, 9 for the primary keyboard and 11 for the primary pointer. The [launcher](../../tools/mvp_vm.py) marks the root ports for standby input. The guest identifies the spares by those port and slot labels, independently of bus numbering. QEMU GTK omits both tablets. An address can change across boots. The boot controller is excluded from data grants.

| Address | Device | Owner |
|---|---|---|
| `00:04.0` | Bochs display `1234:1111` | Display service |
| `00:05.0`–`00:07.0` | virtio-blk `1af4:1042`, ICH9 AHCI `8086:2922`, NVMe `1b36:0010` | Block drivers |
| `00:08.0` | Virtio-GPU `1af4:1050` | Paired display service or serial GPU diagnostic |
| `00:09.0` | virtio-input `1af4:1052` | Keyboard driver |
| `00:0b.0` | virtio-input `1af4:1052` | Pointer driver (diagnostic) |
| `00:15.0` | Paired Virtio tablet | Pointer driver (role 11) |
| Behind `00:16.0` | Standby tablet, port and slot 70 | Replacement pointer driver (role 3) |
| Behind `00:17.0` | Standby keyboard, port and slot 71 | Replacement keyboard driver (role 2) |
| other | The virtio boot disk and platform devices | Not assignable |

## Interrupt vectors

| Vector | Source |
|---|---|
| 0–31 | CPU exceptions (14 = page fault) |
| 32 | Scheduler timer |
| 35 | [Paired host window notices](../../kernel/host_notice.odin) on IRQ3 |
| 36 | COM1 on IRQ4 |
| 39 | Primary PIC spurious vector (IRQ7 reserved, IRQ2 cascade masked) |
| 48–50 | Storage roles 5, 6 and 7 |
| 51–53 | Primary keyboard, GPU and primary pointer, respectively |
| 54–55 | [Standby keyboard and pointer](../../kernel/device.odin), respectively |
| 128 | System call |
| 255 | Local APIC spurious vector (Q35) |

## Kernel and init messages

Serial logs can contain the following messages. The paired kit disconnects COM1 and uses [launcher status reports](../guides/getting-started.md#if-the-desktop-never-appears).

| Message | Meaning |
|---|---|
| `Zosimos loader` | Loader started |
| `loader: …` | Loader failure (see [Boot](03-boot.md#312-boot-failures-at-a-glance)) |
| `Zosimos kernel: firmware exited` | Kernel entered |
| `Zosimos kernel: framebuffer 1920x1080 stride 1920 BGRX` or `Zosimos kernel: no linear framebuffer` | Boot display metadata |
| `Zosimos kernel: Q35 local timer` | Local APIC timer calibrated |
| `Zosimos kernel: starting init` | Scheduler starts |
| `Zosimos kernel: boot display attached` | Display grant |
| `Zosimos kernel: trusted virtio GPU attached` / `detached` | Virtio-GPU grant |
| `PANIC: …` | Kernel stopped during boot |
| `kernel exception vector=… rip=… error=… cr2=…` | Kernel fault, system halted |
| `user exception vector=…` + `essential service failed: NAME` | Essential task failed, system halted |
| `init: shell exited`, `… exited with error`, `… faulted`, `… start failed`, `… supervision unavailable`, `… restarts disabled`, `init: automatic restarts stopped` | [Shell supervision](09-init-and-supervision.md#99-shell-supervision) |
