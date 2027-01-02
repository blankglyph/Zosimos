# 9 · Init and supervision

`init` is the first user program and the root of all process creation. It starts the system services, wires them together with explicit grants, serves launch requests from the shell and other programs, and restarts the shell and selected services when they fail.

Source: [`user/init/main.odin`](../../user/init/main.odin) (launcher), [`supervisor.odin`](../../user/init/supervisor.odin) (shell and display recovery), [`desktop.odin`](../../user/init/desktop.odin) (graphical boot), [`storage.odin`](../../user/init/storage.odin) (storage roles). Decisions: [003](../design/decisions.md#003--separate-mechanism-from-policy), [014](../design/decisions.md#014--separate-executable-selection-from-boot-packaging), [015](../design/decisions.md#015--derive-argument-limits-from-the-launch-format), [016](../design/decisions.md#016--delegate-output-at-launch), [017](../design/decisions.md#017--supervise-the-shell-in-init), [035](../design/decisions.md#035--separate-exit-monitoring-from-desktop-recovery-policy), [037](../design/decisions.md#037--keep-init-minimal-and-responsive).

## 9.1 Responsibilities

The [accepted rule](../design/decisions.md#037--keep-init-minimal-and-responsive) keeps init small:

- **Bootstrap** trusted services and give each only the grants it needs.
- **Own process creation.** Init alone holds the Factory capability. It validates every launch request before creating a task.
- **Own the one-use waits** needed for recovery to survive the loss of other supervisors, collect each exit once, and restart supervised shells and essential supervisors within bounded budgets.
- **Stay responsive.** If any service stops responding, init must still accept unrelated launches, collect other exits and advance independent recovery.

For a graphical shell, init keeps its stop right and its one-use wait in [one private slot](../design/decisions.md#063--limit-process-control-to-authorized-commands). Losing the session can require stopping that exact shell. Even if it has already exited, init collects the result once before reuse. This leaves room for two foreground commands alongside three storage controllers.

Subsystem policy belongs elsewhere: the desktop supervisor decides graphical recovery, storage services own volume policy, and [application workers](../code/storage.md#installed-command-selection) parse installed executables and validate packages. Today init still knows volume bindings and probes the display and keyboard itself. Those are recorded gaps, see [9.13](#913-responsiveness).

## 9.2 Init's starting authority

| Capability | Slot | Use |
|---|---|---|
| Receive | 1 | Serve LAUNCH, RESOLVE and WINDOW_LAUNCH calls, receive the console's setup call |
| Factory | 2 | CREATE tasks |
| Delegate_Port | 3 | Grant the console COM1 port access and the COM1 interrupt |
| Frame_Stats | 4 | Read the free-frame count (test builds grant it onward) |
| Bundle mapping | — | Read the boot archive at `0x50000000` |
| ATTACH | — | Init holds the [trusted boot claim](../design/topics/b-hardware/10-device-discovery-and-drivers.md#shared-hardware-ownership). Only init may attach devices to a building child. It supplies the [observed lifetime](10-devices-and-drivers.md#102-device-grants) for each fixed role. |

## 9.3 Boot roles

Boot roles are loaded by **fixed archive key**, never through the public application index. A boot role can have a diagnostic label different from its archive key. Boot drivers also receive private startup data.

| Key → label | Role | Grants and attachments | Essential | Who watches its exit |
|---|---|---|---|---|
| `display` → `display` | Paired Virtio-GPU service in the kit, Bochs framebuffer service in the base image | ATTACH slot 8 for paired output or 4 for Bochs. Serial Bochs replacements get `os.display_setup`. | no | [Init](#911-display-recovery) parks input on paired display loss. Only serial Bochs allows three restarts. |
| `virtio-display` → `virtio-display` | Virtio-GPU display service (diagnostic image) | ATTACH slot 8 | no | Nobody (its DMA pages are quarantined, so it is never restarted) |
| `console` → `console` | Serial console | `os.serial` (Port), `os.com1_irq` (Interrupt), optional `os.boot_display` (PRESENT on the display), `os.console_setup` (CONSOLE_READY on init), `diagnostics` (INIT_LOG) | **yes** | The kernel halts if it fails |
| `keyboard` or `keyboard32` → `keyboard` | Virtio keyboard driver | ATTACH role 9 or paired standby role 2 | no | Paired init |
| `pointer` → `pointer` | Optional Virtio pointer driver | ATTACH role 11 or paired standby role 3 | no | Paired init |
| `grid` → `input` | Input service | `os.keyboard` (KEY_EVENT), `reset` (KEY_RESET), optional `os.pointer` (POINTER_READ), paired window notices and optional spare request, and on replacement one SESSION_INPUT grant per live session | no | Init monitors, desktop requests replacement |
| `grid` → `scene` | Compositor | PRESENT and SCENE_FOCUS. On the floating path `renderer` allows requests for a worker or per-session resize endpoint, and `shutdown` requests one power-off helper. | no | Init monitors, desktop requests replacement |
| `grid` → `renderer` | [Floating desktop renderer](../../user/compositor/worker.odin) | `lifetime` on the scene and `pixels` to stage a hidden image on the display | no | The scene observes the worker endpoint and requests replacement through [init](../../user/init/render_service.odin). |
| `grid` → `terminal` or `fresh-terminal` | Two terminal processes | Per-route `keys`, `status`, `target`, `cancel` and `diagnostics` (INIT_LOG or SECOND_LOG) | no | Init monitors each session control |
| `grid` → `desktop` or `desktop-restart` | Desktop supervisor | PRESENT, INPUT_ACTION, live session control and snapshot grants, WINDOW_LAUNCH, INPUT_EXIT, SCENE_EXIT, REPLACE_INPUT, REPLACE_SCENE, SHELL_RECOVERY, SESSION_RENEW, WINDOW_FACTORY and, with room for an application, WINDOW_PICK on the paired build, any surviving compositor control and GRID_READY during emergency recovery | no | Init, four automatic attempts and one per explicit retry |
| `shell` → `shell` | Supervised command shell | `os.output`, `os.launcher`, `os.collections` with storage, `os.stage.v1`, `os.install.v1` and `os.uninstall.v1` with persistent storage, `os.prepare.v1`, `os.disk_choice` and `os.disk_grant` on the persistent grid, and either `os.input` on serial or `os.shell.start`, `os.commands`, `os.inspect`, `os.stop` and `os.power` on the grid | no | Init, four automatic attempts per terminal per boot and explicit retries on the grid |
| `shell` → `power-off` | [Start menu shutdown helper](../../user/shell/power.odin) | `shutdown` (SHUTDOWN_STEP) only | no | The scene receives its completion. |
| Installed build → `window` | [Window application](#installed-window-applications). It comes from the home volume, never from a boot key. | `os.window.v1` (WINDOW_CONNECT) only | no | Init keeps the exact wait and stop right |
| `appload` → `appload` | [Installed program loader](../../user/init/loading.odin) | `builds` on the home provider and a per-launch `mapping` endpoint on init | no | The requesting shell receives a wait handle. Init keeps it for a window application. |
| `hwcoord` → `hwcoord` | Paired hardware coordinator | [Private selection snapshot](10-devices-and-drivers.md#driver-supervision) | no | Init, three starts total |
| `block` → `block` | Storage driver, one per controller. Init stops those holding no recorded volume. | ATTACH slot 5, 6 or 7 | no | Nobody |
| `filesystem` → `persistent` | Disk-backed provider | ATTACH of its volume’s exchange page, `disk` (its volume’s BLOCK method on the driver), the volume ID in the last 8 bytes of its startup data | no | Init, three restarts |
| `filesystem` → `filesystem` / `temporary` | RAM providers | none | no | Init, three restarts each |

The desktop requests [window launches](#98-window-launches) and owns the view waits. Init retains one-use waits for the desktop and compositor. It watches the input service’s control handle directly and [converts it to a wait on exit](../../user/init/reports.odin#L23-L35).

## 9.4 Boot sequence

```mermaid
flowchart TD
    A["check VERSION, parse and validate apps index"] -->|invalid| X["exit: essential failure, halt"]
    A --> KIT{"paired kit?"}
    KIT -->|yes| P["start temporary storage and request driver selection"] --> D
    KIT -->|no| B{"bundle has virtio-display?"}
    B -->|yes| G["start virtio-display (ATTACH slot 8)"]
    B -->|no| D["paired grid reserves its startup set<br/>start display if it fits<br/>slot 8 on the paired grid, slot 4 on Bochs"]
    D --> S["start storage providers"]
    S --> E{"display started,<br/>grid and grid-view present,<br/>screen ≥ 660 × 344?"}
    E -->|yes| KB{"KEY_READY and active keyboard?<br/>Paired grid also requires<br/>joint display admission"}
    KB -->|yes| GRID["graphical boot:<br/>input, two sessions, desktop,<br/>supervise both shells"]
    KB -->|no| R
    E -->|no| R{"paired refusal?"}
    R -->|yes| REFUSED["retire drivers and report"] --> U{"UART present?"}
    U -->|no| F["supervise storage without input"]
    U -->|yes| C
    R -->|no| C["start console (essential),<br/>mirror only on compatible displays"]
    G --> V["start storage providers"] --> C
    C --> SUP["supervise shell and accept CONSOLE_READY"]
```

1. **Index.** Init checks `SYS_VERSION`, finds the `apps` member and validates the whole index. Any problem ends init, which halts the system.
2. **Display.** After [paired selection](10-devices-and-drivers.md#driver-supervision), the paired grid [reserves its startup set](#paired-startup-capacity) and the kit attaches `display` to logical GPU role 8. Paired role indices can differ from physical slots. The Bochs development image attaches it to slot 4. A separate `virtio-display` member selects the single-resource GPU diagnostic. On a machine without a matching device, ATTACH fails, the launch is aborted and the boot continues headless.
3. **Storage.** [Providers](#910-storage-providers) start before display and keyboard queries so that independent storage work can proceed.
4. **Graphical path.** With a grid display of at least 660 × 344, `grid` and `grid-view` in the bundle and a keyboard that answers KEY_READY with an [active grant](10-devices-and-drivers.md#driver-supervision), init starts one input service. On the paired grid [joint admission](07-system-call-reference.md) must succeed before this step. Init keeps both termination rights and the serial option until then. After paired admission it can [launch the primary tablet driver](../../user/init/desktop.odin) without waiting for a pointer report to focus the first terminal. It keeps display control and starts two protected terminal sessions. The paired grid already holds capacity for the scene, two views and two commands. The Bochs grid reserves them here. It watches the input and session controls for exit, issues fresh grants from live controls and supervises the desktop and both shells. Only the first view opens at boot. The fixed layout needs room for both grids side by side. The [floating layout](../../user/compositor/window_placement.odin) can overlap the two views. This path skips the serial console. On the paired grid, init watches both device exits while awaiting a [prompt report](11-graphics-and-display.md#bulk-composition) from the current scene. It checks the display, keyboard, input service, scene, desktop, session and shell for exit and verifies both device grants. Scene replacement revokes its report endpoint.
5. **Serial path.** If paired admission fails, init [stops unadmitted owners](11-graphics-and-display.md#paired-scanout) and reports the refusal. The kernel checks that the Q35 UART scratch register retains two distinct values and restores its original contents. Without a verified port, init supervises storage without starting a console or shell. With a port, or on the separate serial diagnostic, init starts the essential console. A responsive Bochs or single-resource Virtio-GPU service can receive PRESENT calls from the console. [Paired output](../../user/init/main.odin) cannot mirror serial requests. The kit disconnects COM1, so it requires a working grid for interaction. On the serial Virtio-GPU image init closes the display's control handle. With the Bochs display it keeps a wait handle to restart it.
6. **Console setup.** The console sends an empty CONSOLE_READY request without offers. Its diagnostics grant reads queued messages from init.
7. **Supervision.** Init starts the shell and enters its supervision loop for the rest of the boot.

## 9.5 The launch protocol

An ordinary launch calls init’s LAUNCH method (3) on an `os.launcher` endpoint with a **handle** reply contract. A graphical shell first [registers a command](../code/abi.md#managed-commands) and uses the returned ticket for its launch. Both paths use the same selector and argument encoding. The runtime's `rt.launch_on` builds the request (see [`grants.odin`](../../shared/protocol/grants.odin) and [`launch.odin`](../../shared/protocol/launch.odin)).

**Wire format** (all counts are unsigned bytes, all inside the 512-byte payload):

```text
offer tags      one per offered endpoint, in offer order:
                  0x00              → this offer is the child's os.output
                  0xff              → read-document v1
                  n (1–31), n bytes → a private label of n bytes
selector        length (1–255), bytes (no NUL)
argument count  0–255
arguments       for each: length (0–255), bytes (any value, including NUL)
```

The endpoints themselves travel as CALL offers (at most 8), not as bytes. A label may not start with `os.`, so the launcher alone assigns reserved names. Tag 0 selects `os.output` and tag 255 selects `os.document.read.v1`. Labels must be unique within one request. The encoder and decoder reject requests that exceed 512 bytes, contain a 256th argument, or leave trailing bytes.

**What init does with a request** ([`serve_launch`](../../user/init/main.odin)):

1. Poll RECEIVE. A queued call may have been revoked since WAIT_ANY saw it.
2. Copy the message to init's stack, because loading the child will overwrite the buffer page.
3. Decode the tags and the counted launch vector. A malformed request gets INVALID.
4. Look the selector up in the application index. An unknown selector gets NOT_FOUND. There is no fallback to raw archive keys.
5. **Spawn**: find the archive member, parse its ELF, CREATE the child and MAP every page.
6. **Configure**: write the startup record (label from the index, data = the original counted selector and arguments). For each offer, in order, assign the label to the next free slot, ACCEPT the offer (typed for `os.output`: WRITE with a value reply), GRANT_COPY it into the child and close init's temporary copy.
7. START the child as non-essential.
8. Convert the control handle with MAKE_WAIT and **move** the wait handle to the caller with REPLY.

If any step fails after CREATE, init ABORTs the child, which destroys the partial address space and drops every grant already copied into it. The caller receives the negative status. A failed endpoint never falls back to the console.

The caller receives a wait handle, not control: it can observe and collect the child's completion, but it cannot map pages into it, derive endpoints to it or stop it.

For [managed commands](../design/decisions.md#063--limit-process-control-to-authorized-commands), init also keeps a separate inspection and termination grant. It assigns an ID [before lookup](../design/decisions.md#064--control-foreground-work-from-preparation-through-completion), trades the preparation root for a task grant during launch, refreshes the record on lookup and stops a remaining command when it withdraws a failed shell’s output. A desktop shell can list or stop these commands through dedicated endpoints. The terminal can only cancel its own exact launch.

## 9.6 The application index

The `apps` member of the bundle maps public selectors to private archive keys ([`catalog.odin`](../../shared/catalog/catalog.odin)):

```text
byte 0          format version, 2
records         until the end of the member, each:
                  action    one byte, 0 for none or 1 for read-document v1
                  selector  length byte + 1–255 bytes, no NUL
                  key       length byte + "app." + suffix (1–99 bytes total, no NUL or "/")
                  label     length byte + 1–32 bytes, no NUL
```

Selectors must appear in strictly increasing byte order. This rules out duplicates and lets lookup stop early. The selectors `init`, `console`, `display`, `virtio-display`, `shell`, `grid`, `grid-view`, `keyboard`, `pointer`, `filesystem`, `block`, [`boot-origin`](03-boot.md#boot-origin-evidence), [`hwcoord`](10-devices-and-drivers.md#driver-supervision) and `appload` are reserved. Init validates every record at boot, so one malformed record anywhere in the index stops the boot. The label is a diagnostic name: the builder uses the selector when it fits in 32 bytes, otherwise `app`, unless a test overrides it.

Keeping the selector separate from the archive key means a user cannot reach a boot role or an unlisted archive member by guessing its name. The isolation test launches two different programs whose 255-byte selectors share 254 leading bytes and the same diagnostic label, and checks each one sees its exact selector.

## 9.7 Collection resolution

When storage exists, the supervised shell receives `os.collections`, an endpoint to init with the RESOLVE method (5) and a handle reply. A request carries a standard collection name without the `@` (`home`, `documents`, `projects`, `downloads`, `archive` or `temporary`, at most 31 bytes, no offers). Init derives one root endpoint from the selected provider control and transfers it to the caller. An unknown name returns NOT_FOUND. A known collection with no live provider returns `OFFLINE` or `RESTART_LIMIT` after the [last replacement](#910-storage-providers) exits. See [Storage](14-storage.md#142-the-namespace).

## 9.8 Window launches

The desktop’s `os.launcher` endpoint carries WINDOW_LAUNCH (9). Init resolves `reader` and `reader2` to `grid-view` through a private table. Each view has its own reservation. [Ctrl+W](12-terminal-and-input.md#keymap-and-shortcuts) commits detachment to the terminal before collecting the reader. The desktop withdraws the view’s grants and releases its surface immediately. It keeps watching for exit so it can collect the reader and complete any pending Ctrl+Enter without charging a retry. A replacement desktop queries both sessions before launching readers, even if the old compositor still shows both windows. The initial compositor and its replacements use REPLACE_SCENE (42). Only the desktop receives this method and REPLACE_INPUT (41). The shell uses LAUNCH (3) and, on graphical boots, managed command tickets. It receives no window launch grant.

### Installed window applications

The paired desktop also holds WINDOW_FACTORY, a separate value method for [one installed window application](08-native-runtime-and-apps.md#installed-window-applications). [Init](../../user/init/window.odin) owns the launch record, so losing the desktop or compositor does not lose track of the program.

| Phase | Meaning |
|---|---|
| Vacant | Nothing has been launched. |
| Loading | A loader checks the installed build and fills an inert child. |
| Prepared | The build, digest and requested access are known. The desktop shows the name and waits for approval. |
| Running | The approved child has started. |
| Retiring | A cancelled load is waiting for its loader to exit. |
| Ended | The program exited, failed or was stopped. The reason stays available until the next launch. |

Prepare names a selector. Commit starts only the build that Prepare reported, after init compares its digest and requested access again. Cancel discards a load. Attach connects a running program to a replacement scene. Stop ends the exact instance. Commit, Cancel, Attach and Stop must carry the boot-unique ID that Prepare assigned.

WINDOW_PICK lets the desktop obtain a one-file selection grant for the running instance. Init checks the instance, digest and requested access first. Neither the application nor a terminal receives this method. Guest shutdown refuses with `WINDOW_BUSY` while an application is loading, awaiting approval or running.

## 9.9 Shell supervision

The shell holds the user's grants, so losing it should not end other work. Init supervises it ([`supervisor.odin`](../../user/init/supervisor.odin)):

- **Fresh grants.** Each shell receives output, launcher, any available collection access and either serial input or a new shell binding. On the grid the [terminal](12-terminal-and-input.md#126-the-keyboard-path) grants a fresh reader and editor pair. Init keeps the one-use shell wait and a [root for output](../design/decisions.md#062--scope-terminal-output-to-the-command) per terminal. On shell loss it withdraws all descendants before reporting the exit, including on the final attempt. The session watches a separate lifetime endpoint without calling into the shell.
- **Watching.** Init waits on its receive handle, all active shell and service waits and the earliest pending retry deadline. It collects every ready completion before handling one incoming request. A revoked caller may disappear after observation, so init polls when receiving.
- **Reporting.** Each terminal gets a private queue of one outcome per attempt and a final notice. The console or first terminal holds INIT_LOG. The second terminal holds SECOND_LOG. Each read consumes only that queue, and init never waits for a reader.
- **Budget.** **Four automatic attempts per terminal per boot** include the first launch and up to three replacements. A failed start counts as an attempt. A successful start never resets the budget, because a successful START cannot distinguish a healthy shell from a crash loop.
- **Backoff.** Between automatic attempts init waits for 100 ms of idle time or eight receive wake-ups, whichever comes first, serving launches meanwhile. The wake-up bound prevents a stream of launches from postponing recovery forever.
- **Exhaustion.** Serial supervision ends with `init: shell restarts disabled`. On the grid, `init: automatic restarts stopped` leaves the shell’s reservation and output root with init. Once the terminal has drained its diagnostics the desktop can request [one new attempt](../design/decisions.md#081--allow-one-user-requested-shell-retry-in-the-original-terminal) with the stopped instance number. A failed construction returns the role to the stopped state. If MAKE_WAIT fails after START, init disables every retry because the first reader could still be running.
- **Orphans.** A dead shell's children can keep running. The kernel closes endpoints targeting the dead shell. The graphical terminal also revokes its interactive grants and all delegated foreground control on shell loss. A replacement inherits no child waits.
- **Graphical reactivation.** On the graphical boot a replacement shell does not receive keystrokes until the user refocuses the window ([ADR 033](../design/decisions.md#033--give-each-terminal-one-foreground-job-at-a-time)).

The recovery tests check all of this, including a worker that loses shell output and launches `echo` with an independent diagnostic grant during the backoff window and a final serial fault after which no further prompt may appear. [Graphical tests](../../tools/test_lifecycle.py#L352) exercise deliberate retry and failure during construction.

## 9.10 Storage providers

On persistent boots the shell receives separate staging, [installation](../code/storage.md#installation-records) and [uninstall routes](../code/storage.md#personal-uninstall) to the home provider. Init checks the boot index for a conflicting selector. It does no on-disk application lookup.

The persistent grid uses a [private loader](../code/storage.md#installed-command-selection) after a boot miss. Init maps bounded fragments into an unstarted task. In the current development source, init reserves a [build record](../../user/init/builds.odin) by launch ID before starting the loader. It records the volume, seal and digest, then tracks the exact running task. Cancelling preparation aborts construction. Once started, the child keeps its build in use until init observes that task’s exit, even if the command record is cleared. The home provider queries these records before cleanup and [power checks](../../user/init/power.odin) return BUSY while a record is pending. Four records still serve just two terminal command paths. See [installed command lifetime](../design/topics/e-programs/22-program-loading.md#installed-command-lifetime).

`start_storage` ([`storage.odin`](../../user/init/storage.odin)) runs on both boot paths when the bundle contains `filesystem`:

- **Without a `mounts` member** (the base image): one RAM provider (`filesystem`) serves the five standard collections and a second RAM provider (`temporary`) serves `@temporary`.
- **With `mounts`**, init checks the [record size and version](14-storage.md#boot-record-and-host-tools). The paired build starts temporary storage early and [selects a drive](14-storage.md#how-a-disk-becomes-available) before starting its persistent provider. The Bochs and serial diagnostics use fixed slots 5–7. Each provider receives access to its driver’s exchange page and a `disk` endpoint. The volume ID determines which collections it serves.
- Init retains each provider control and derives the requested collection on demand (`CONTROL_ENDPOINT` with method `ROOT + n` and a handle reply). The same control reports the provider’s exit, so each provider costs init one handle. This [leaves both terminals room for commands](../guides/storage.md#pick-a-boot-mode).

**Provider recovery.** The kernel marks a provider’s control ready once the provider has exited. Init then converts it to a wait, collects the exit and starts a replacement up to **three times per provider**. The old roots, and every session derived from them, are already Closed, so clients must reopen with fresh authority. A RAM provider restarts empty. A persistent provider reconnects to the still-running driver. Init records the role and the confirmed final exit separately from the retry count. Only the dedicated RAM provider can qualify for [power after retirement](../design/decisions.md#080--allow-guest-power-after-confirmed-temporary-provider-retirement). Drivers themselves are never restarted: their DMA pages stay quarantined until reboot.

## 9.11 Display recovery

On the serial path with the Bochs display, init keeps a wait handle for the display service. When it exits, init starts a replacement (up to **three** per boot) with an `os.display_setup` grant. The replacement offers a new PRESENT endpoint to the console with DISPLAY_READY. The console checks that its previous endpoint is closed, accepts the new one, replies, then queries the display size and repaints its whole grid. See [Graphics](11-graphics-and-display.md#113-console-mirroring-and-display-recovery).

On the [paired grid](11-graphics-and-display.md#paired-scanout), the display can reset the device once during presentation. Init watches the display control. On exit it stops the desktop and parks keyboard input. The failed display cannot offer an F12 retry. Its pinned memory stays out of circulation for the rest of this boot.

On the grid, the surviving display and keyboard drivers provide [one desktop retry per confirmed gesture](../design/decisions.md#082--retry-a-stopped-desktop-through-the-boot-devices). [Init](../../user/init/stopped.odin) submits one request at a time and continues supervising other processes while waiting. The drivers withdraw ordinary grants. Init collects all three shared roles before the display offers the retry. For an eligible paired keyboard exit, init [settles any outstanding pointer inquiry](../../user/init/stopped.odin), posts the interruption notice and collects the old desktop before asking for a standby keyboard. An unanswered pointer inquiry can be made again after recovery. The keyboard discards queued events and waits for a fresh gesture. In paired guests without a focus link, F12 requests a [second prompt](12-terminal-and-input.md#full-screen-recovery-messages) and a fresh F11 press confirms recovery. The new desktop must bind both services and present the open windows before it confirms readiness. Failed reconstruction returns to the warning. Another attempt needs another gesture.

## 9.12 What is not supervised yet

| Component | Today | Accepted design |
|---|---|---|
| Desktop supervisor | [Up to three automatic replacements](11-graphics-and-display.md#115-layout-and-compositor-recovery). A successor receives live service grants and outstanding exit reports. | Reconcile surviving sessions and pending exits. |
| Compositor | Init publishes SCENE_EXIT. The desktop requests a [fresh scene and complete repaint](12-terminal-and-input.md#128-recovery). | Recover from surviving clients and the last layout. |
| Keyboard driver, input service | Init publishes INPUT_EXIT. The replacement binds surviving terminals. Paired init collects driver exit and can admit a [standby keyboard](12-terminal-and-input.md#128-recovery). | Renew input grants and require deliberate focus. |
| Paired pointer driver | Init collects exit. After quarantine and a fresh match, [F11 can request the spare](12-terminal-and-input.md#input-recovery-and-its-limits). | Cancel dependent gestures and preserve independent keyboard use. |
| Terminal view | The desktop collects the exit. The [session records three automatic replacements](../design/decisions.md#061--contain-repeated-view-failures). An exhausted slot displays a retry message. | Preserve sibling input and both sessions across takeover. |
| Terminal session | [Init collects the failed owner](../design/decisions.md#083--contain-session-loss-to-one-terminal), retires its foreground work and shell and offers a fresh session in that slot. | Keep the other terminal usable and warn about potential loss of unsaved work. |
| Block drivers | Not restarted. | General driver restart is post-MVP. |

## 9.13 Responsiveness

[ADR 037](../design/decisions.md#037--keep-init-minimal-and-responsive) requires independent progress when another service stops replying.

- [Queued diagnostic messages](../../tools/test.py) let recovery continue even when the reader ignores its grant.
- [Guest power requests](../design/decisions.md#078--require-a-live-storage-barrier-before-guest-power-changes) leave disk waits with a shell. On the floating desktop the Start menu can request a short-lived instance of the shell image with only a shutdown grant. The scene receives its completion and continues handling input. If temporary files require a separate confirmation, the menu leaves the guest on and directs the user to a main terminal. Init checks command records, pending drafts, provider readiness and any confirmed retirement before issuing the platform request. Dropping a temporary grant releases the storage barrier. Init answers `STORAGE_UNUSED` for a volume without a started provider since startup. The shell then checks `@temporary` and may have to ask.
- [Boot probes](../../user/init/probe.odin) wait up to two seconds each for display size and keyboard readiness. Init services incoming requests and watches storage exits throughout. The console's one-time readiness message goes through the same dispatcher as other calls.

Init keeps one report per service. Reading returns the instance and completion without consuming the report. The desktop requests replacement with the eight-byte instance. Init starts the new service under its own reservation and installs a wait before acknowledging that instance. Each service has a budget of three automatic replacements per boot. Rebinding and repainting happen outside init.

## 9.14 Recovery capacity

Without a reservation, another worker can take the former shell slot during retry. Init now reserves a role before starting it. Its control becomes a wait in the same protected slot. A failed build returns private frames to the role. The next start requires the old instance to be collected.

[ADR 056](../design/decisions.md#056--reserve-recovery-capacity-for-each-supervised-role) selects a reservation for each protected role, including its task, memory, handles and monitoring needs. Init authorizes the budget before launch. A live instance uses its share. The resource owners protect that share across failure and backoff so a competing launch cannot take it. A replacement still needs fresh grants and an authorized attempt. The current roles use factory reservations. The two-window reservation budget protects both shells and views and includes the compositor’s private memory. [Concurrent service loss](12-terminal-and-input.md#128-recovery) can occur while every unreserved frame is held. A failed private mapping returns through ABORT with the original report still pending.

[ADR 066](../design/decisions.md#066--protect-one-foreground-command-per-terminal) adds a command reservation for each graphical terminal. Once init commits to the grid, it closes the unused serial delegation and frame statistics grants. The two new roles fit in the existing handle table. Only the execution ticket selects a role. Each covers one task, its construction handle and 31 frames. The shell receives the completion wait, while init keeps the exact-task monitor. Both editors can stay live during separate input and scene recoveries with the ordinary pool full. The [lifecycle scenarios](../../tools/test_lifecycle.py) also fill the pool with live workers and then with uncollected exits. An ordinary workspace launch fails in both cases. Shell replacement, a protected command and collection of each original wait still work.

[ADR 130](../design/decisions.md#130--secure-capacity-through-resource-owners) extends the admission rule to operations spanning services. For example, budgeting for a control request does not guarantee that the input service can submit it. The service also needs a request record and a handle. Protect the capacity needed to make progress and unwind failures before admitting optional work. The [current diagnostic](../../user/init/budget_probe.odin) exercises real image allocations while modeling the control request.

### Application guarantees

[ADR 172](../design/decisions.md#172--guarantee-approved-minimums-and-share-spare-capacity) extends the design beyond the current role reservations. Ordinary applications would use resources on demand. An approved minimum would let a job count on a stated amount within its [parent group's allocation](05-tasks-scheduling-interrupts.md#application-and-job-accounting). The job could grow beyond that amount when capacity and limits permit.

For example, an exporter could use a game's idle memory for disposable cache entries if the memory owner could reclaim them in time even when the exporter stalls. A device transfer could prevent timely return. The owner would have to secure other backing or refuse that transfer before pinning the pages. Ordinary work cannot borrow the desktop's recovery reserves. The current system offers no general application guarantees.

### Paired startup capacity

Before it attaches the display, [init](../../user/init/desktop.odin) reserves the input service, desktop, compositor, both terminals, shells, views and commands. It also holds the launch frames of the keyboard driver and, when a disk is selected, the disk driver and its provider. Each hold uses the same image and budget calculation as the launch that later spends it. The kernel then checks the display's pages and the [pending driver minima](10-devices-and-drivers.md#102-device-grants) against what remains. If either step returns NO_SPACE, init returns the desktop's holds, starts eligible storage and reports CE. The GPU stays untouched. After admission no required launch depends on unreserved frames.

The [floating desktop check](../../user/init/render_service.odin) also tests the extra capacity for larger views, the scene, the renderer and their handles. If this optional set cannot be protected, the smaller fixed layout remains available. The [small guest test](../../tools/test_floating.py) exercises that fallback.

Init releases the disk driver reservation before launching the driver. With a standby keyboard, [init keeps the keyboard reservation](../../user/init/desktop.odin) across collection for one replacement. It covers the larger of the two approved builds. Without a standby the launch reservation ends before the primary starts. After essential admission, init attempts ordinary pointing first. Only if it can then protect [eleven device pages](10-devices-and-drivers.md#109-keyboard-driver) for the standby does it keep the right to stop a persistently stalled primary. A later shortage, such as one after the ten-second hardware hold expires, still reports CE with the display quarantined. If only the disk service runs out of memory, init reports CD and the desktop starts without persistent storage. [The regression](../../tools/test_startup_memory.py) checks sizes on both sides of the limit. It sets no minimum RAM size.
