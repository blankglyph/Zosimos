# Use a separate persistent workspace for the guided release exercise.
MVP_FOLDER ?= .zosimos-mvp-paired
MVP_BOCHS_FOLDER ?= .zosimos-mvp
MVP_PAIRED_FOLDER ?= .zosimos-mvp-paired
MVP_VULKAN_FOLDER ?= .zosimos-mvp-vulkan

.PHONY: run-mvp-vulkan test-mvp-vulkan test-mvp-gtk test-mvp-gtk-functional
run-mvp-vulkan: mvp-paired-programs build/presenter-interactive
	python3 tools/mvp.py run "$(MVP_VULKAN_FOLDER)" --frontend vulkan $(ACCEL_OPTION)

test-mvp-vulkan: build/zosimos-mvp.zip build/presenter-interactive
	python3 tools/test_interactive.py $(ACCEL_OPTION)

test-mvp-gtk: mvp-paired-image
	python3 tools/test_interactive.py --gtk --accel tcg

test-mvp-gtk-functional: mvp-paired-image
	python3 tools/test_interactive.py --gtk-functional --accel tcg

.PHONY: test-mvp-gtk-focus
test-mvp-gtk-focus: mvp-paired-image
	python3 -u tools/test_focus_return.py

.PHONY: test-mvp-gtk-recovery
test-mvp-gtk-recovery: mvp-paired-image
	python3 -u tools/test_fallback_recovery.py

.PHONY: test-mvp-gtk-capture
test-mvp-gtk-capture: mvp-paired-image
	python3 -u tools/test_capture_recovery.py

.PHONY: test-input-reverse
test-input-reverse:
	python3 -B tools/test_input_reverse.py

.PHONY: test-present-input
test-present-input: build/test-present-input
	build/test-present-input

build/test-present-input: tools/test_present_input.c tools/present_window.h tools/present_input.h \
                         tools/present_pointer.h tools/present_delivery.h tools/present_warning.h tools/mvp.mk | build
	$(CC) -std=gnu11 -O2 -Wall -Wextra -Wno-unused-parameter -Wno-unused-function -o $@ $< \
	    $$(pkg-config --cflags --libs gio-unix-2.0 xcb xcb-icccm xkbcommon-x11 xcb-xkb cairo)

.PHONY: mvp-programs mvp-image run-mvp test-mvp
.PHONY: mvp-paired-programs mvp-paired-image run-mvp-paired test-mvp-paired
mvp-programs: private PROFILE := 1
mvp-paired-programs: private PROFILE := paired
mvp-programs mvp-paired-programs:
	$(MAKE) MVP_BUILD=$(PROFILE) mvp-binaries
	$(MAKE) local-app APP=examples/greet PACKAGE=build/$(if $(filter paired,$(PROFILE)),mvp-paired/)greet.pkg

.PHONY: mvp-binaries
ifeq ($(MVP_BUILD),paired)
mvp-binaries: $(GUEST)/hwcoord.elf $(GUEST)/keyboard32.elf $(GUEST)/pointer.elf

$(GUEST)/keyboard32.elf: $(wildcard user/keyboard/*.odin) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile tools/mvp.mk | $(GUEST)
	$(ODIN) build user/keyboard $(ELF) -define:SHORT_INPUT_RING=true -out:$(@:.elf=.o)
	$(LINK_USER)
endif
mvp-binaries: $(GUEST)/BOOTX64.EFI $(GUEST)/kernel.elf \
              $(addprefix $(GUEST)/,$(addsuffix .elf,$(PROGRAMS) block workspace))

mvp-image: mvp-paired-programs build/presenter-interactive build/presenter-gtk
	python3 tools/mvp.py image

# GTK and TCG source launches need no Vulkan development packages.
run-mvp: mvp-paired-programs
ifeq ($(FRONTEND),qemu-gtk)
# The keyboard-only fallback uses QEMU's own window.
else ifneq ($(filter gtk,$(FRONTEND))$(filter tcg,$(ACCEL)),)
run-mvp: build/presenter-gtk
else
run-mvp: build/presenter-interactive
endif
	python3 tools/mvp.py run "$(MVP_FOLDER)" $(ACCEL_OPTION) $(if $(FRONTEND),--frontend "$(FRONTEND)") $(if $(CONTROLLER),--controller "$(CONTROLLER)")

.PHONY: run-mvp-bochs
run-mvp-bochs: mvp-programs
	python3 tools/mvp.py run "$(MVP_BOCHS_FOLDER)" --bochs $(ACCEL_OPTION)

test-mvp: mvp-image
	python3 tools/test_profiles.py
	python3 tools/test_mvp.py $(ACCEL_OPTION)

.PHONY: test-hardware-move test-hardware-move-matrix
test-hardware-move: mvp-paired-programs
	python3 tools/test_hardware_move.py

test-hardware-move-matrix: mvp-paired-programs
	python3 tools/test_hardware_move.py --matrix

mvp-paired-image: mvp-image

run-mvp-paired: mvp-paired-programs build/presenter-gtk
	python3 tools/mvp.py run "$(MVP_PAIRED_FOLDER)" --frontend gtk $(ACCEL_OPTION)

.PHONY: mvp-paired-probes
mvp-paired-probes: mvp-paired-programs
	$(MAKE) MVP_BUILD=paired $(addprefix build/mvp-paired/,delay-display.elf flush-display.elf scroll-shell.elf)

ifeq ($(MVP_BUILD),paired)
$(GUEST)/delay-display.elf: private INJECT := -define:GPU_DELAY_TEST=true
$(GUEST)/flush-display.elf: private INJECT := -define:GPU_FLUSH_TEST=true
$(GUEST)/delay-display.elf $(GUEST)/flush-display.elf: $(wildcard user/display/*.odin) $(TERMINAL) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile tools/mvp.mk | $(GUEST)
	$(ODIN) build user/display $(ELF) $(INJECT) -out:$(@:.elf=.o)
	$(LINK_USER)

$(GUEST)/retry-block.elf: $(wildcard user/block/*.odin) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile tools/mvp.mk | $(GUEST)
	$(ODIN) build user/block $(ELF) -define:RETRY_TEST=true -out:$(@:.elf=.o)
	$(LINK_USER)

$(GUEST)/held-filesystem.elf: $(wildcard user/filesystem/*.odin) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile tools/mvp.mk | $(GUEST)
	$(ODIN) build user/filesystem $(ELF) -define:FAULT_TEST=true -define:HELD_TEST=true -out:$(@:.elf=.o)
	$(LINK_USER)

$(GUEST)/scroll-shell.elf: $(wildcard user/shell/*.odin) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile tools/mvp.mk | $(GUEST)
	$(ODIN) build user/shell $(ELF) -define:RECOVERY_TEST=true -out:$(@:.elf=.o)
	$(LINK_USER)
endif

.PHONY: test-editor-quit
test-editor-quit: mvp-paired-image
	python3 -Bu tools/test_editor_quit.py

# Paired storage regressions, including two controlled guest variants.
.PHONY: test-save-recovery
test-save-recovery: test-files mvp-paired-programs
	$(MAKE) MVP_BUILD=paired build/mvp-paired/retry-block.elf build/mvp-paired/scroll-shell.elf
	python3 tools/test_save_recovery.py

# One installation across an interrupted edit, guest reboot and cold moves.
.PHONY: test-system
# Keep serial verification in the order checked by offline_functional_report.
# Separate rules can put the prerequisites on the recipe's rule first.
test-system: check-decisions mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 tools/test_system.py

.PHONY: test-start-menu
test-start-menu: mvp-paired-image
	python3 -Bu tools/test_start_menu.py

.PHONY: test-tasks
test-tasks: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_tasks.py
	python3 -u tools/test_selection.py

# Install the application through the normal guest path beside both terminals.
.PHONY: test-window-scene
test-window-scene: mvp-paired-image
	$(MAKE) local-app APP=examples/field PACKAGE=build/field.pkg
	python3 -u tools/test_window_scene.py

# One ordinary desktop image, separate packages, serial functional guests.
# The comparison reader sees a disposable copy only.
.PHONY: window-packages test-installed-window
window-packages:
	$(MAKE) local-app APP=examples/field PACKAGE=build/field.pkg
	$(MAKE) local-app APP=examples/field APP_DEFINES=-define:FIELD_EDITION=2 PACKAGE=build/field-two.pkg
	$(MAKE) local-app APP=examples/field APP_DEFINES=-define:FIELD_CHECK_SCOPE=true PACKAGE=build/field-check.pkg

test-installed-window: mvp-paired-image registration-writer window-packages
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -Bu tools/test_window_app.py
	python3 -Bu tools/test_window_scene.py
	python3 -Bu tools/test_window_document.py
	python3 -Bu tools/test_window_switch.py
	python3 -Bu tools/test_window_save.py
	python3 -Bu tools/test_window_input.py
	python3 -Bu tools/test_window_detach.py
	python3 -Bu tools/test_window_owners.py
	python3 -Bu tools/test_window_capacity.py
	python3 -Bu tools/test_window_recovery_host.py
	python3 -Bu tools/test_window_recovery.py
	python3 -Bu tools/test_window_correction.py
	python3 -Bu tools/test_window_refusal.py
	python3 -Bu tools/test_window_versions.py --reader build/registration-writer
	python3 -Bu tools/test_window_document.py --scope
	python3 -Bu tools/test_window_late.py

.PHONY: test-window-continuity
test-window-continuity: mvp-paired-image window-packages
	for case_name in keys64 keys65 split loss recover close transfer exit tide other during destinations; do \
		python3 -Bu tools/test_window_continuity.py "$$case_name" || exit $$?; \
	done

.PHONY: test-window-resume
test-window-resume: mvp-paired-image window-packages
	for case_name in batch plain interrupt click click-loss switch close full relative after menu; do \
		python3 -Bu tools/test_window_resume.py "$$case_name" || exit $$?; \
	done

.PHONY: test-window-controls
test-window-controls: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_window_controls.py

.PHONY: test-floating
test-floating: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_floating.py

.PHONY: test-shortened-draft
test-shortened-draft: mvp-paired-image
	python3 -u tools/test_shortened_draft.py

.PHONY: test-input-layout
test-input-layout: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_input_layout.py

.PHONY: test-input-controls
test-input-controls: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_input_controls.py

.PHONY: test-standby-order
test-standby-order: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_standby_order.py

.PHONY: test-standby-delays
test-standby-delays: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_standby_order.py --delays

.PHONY: test-kernel-stop
test-kernel-stop: mvp-paired-image
	python3 -u tools/test_kernel_stop.py
	python3 -u tools/test_critical_stop.py

.PHONY: test-spurious
test-spurious: mvp-paired-image
	python3 -u tools/test_spurious.py

.PHONY: test-retirement
test-retirement: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true
	python3 tools/test_retirement.py

.PHONY: test-slow-save
test-slow-save: image build/block.elf mvp-paired-image
	python3 tools/test_system.py --slow-save

test-mvp-paired: mvp-paired-image mvp-paired-probes
	python3 tools/test_profiles.py
	python3 tools/test_mvp.py $(if $(filter 1,$(MVP_WINDOW)),--window) $(ACCEL_OPTION)
	python3 tools/test_paired_mvp.py $(ACCEL_OPTION)

# Reuse the selected archive unchanged across measurements. Build it on
# first use only. An explicit mvp-image refreshes the kit.
build/zosimos-mvp.zip:
	$(MAKE) mvp-paired-image

build/observe-refresh: tools/observe_refresh.c | build
	$(CC) -O2 -Wall -Wextra -o $@ $< -lxcb -lxcb-present

ifneq (,$(filter --refresh,$(MVP_CADENCE_FLAGS)))
measure-mvp-cadence measure-mvp-latest measure-mvp-vulkan measure-mvp-interactive: build/observe-refresh
endif

.PHONY: mvp-cadence-app test-mvp-cadence measure-mvp-cadence
mvp-cadence-app: build/zosimos-mvp.zip
	$(MAKE) local-app APP=examples/scrollbench PACKAGE=build/scrollbench.pkg

test-mvp-cadence: mvp-cadence-app
	$(ODIN) test examples/scrollbench -collection:os=shared -out:build/scrollbench-tests
	python3 tools/test_mvp_cadence.py
	python3 tools/test_presenter.py
	python3 tools/mvp_cadence.py --seconds 8 --millihertz 59970 $(ACCEL_OPTION)

measure-mvp-cadence: mvp-cadence-app $(if $(filter 0,$(MVP_SAMPLE)),,build/observe-window)
	python3 tools/mvp_cadence.py --window $(if $(filter 0,$(MVP_SAMPLE)),,--sample) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

.PHONY: measure-mvp-host
measure-mvp-host: mvp-cadence-app $(if $(filter both trace compare,$(HOST_MODE)),build/observe-gtk.so)
measure-mvp-host: $(if $(filter both window compare,$(HOST_MODE)),build/observe-window)
	python3 tools/mvp_cadence.py --window --host $(HOST_MODE) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

.PHONY: measure-mvp-present
build/presenter build/presenter-vulkan build/presenter-latest build/presenter-interactive build/presenter-gtk: tools/presenter.c tools/present_window.h tools/cadence_digits.h | build
build/presenter-gtk: tools/present_gtk.h tools/present_input.h tools/present_pointer.h tools/present_delivery.h tools/present_warning.h
	$(CC) -O2 -Wall -Wextra -Wno-unused-parameter -DHOST_GTK -DHOST_INTERACTIVE -o $@ tools/presenter.c $$(pkg-config --cflags --libs gio-unix-2.0 pixman-1 gtk+-3.0 x11 xcb-icccm xcb xkbcommon-x11 xkbcommon xcb-xkb)
build/presenter: tools/present_x11.h
	$(CC) -O2 -Wall -Wextra -Wno-unused-parameter -o $@ tools/presenter.c $$(pkg-config --cflags --libs gio-unix-2.0 pixman-1 xcb-present xcb-shm xcb-icccm xcb)

build/presenter-latest: private LATEST := -DHOST_LATEST
build/presenter-latest build/presenter-interactive: tools/present_latest.h
build/presenter-interactive: private LATEST := -DHOST_LATEST -DHOST_INTERACTIVE
build/presenter-interactive: private INPUT_LIBS := xkbcommon-x11 xkbcommon xcb-xkb cairo
build/presenter-interactive: tools/present_input.h tools/present_pointer.h tools/present_delivery.h tools/present_warning.h
build/presenter-vulkan build/presenter-latest build/presenter-interactive: tools/present_vulkan.h tools/present_clock.h
	$(CC) -O2 -Wall -Wextra -Wno-unused-parameter -DHOST_VULKAN $(LATEST) -o $@ tools/presenter.c $$(pkg-config --cflags --libs gio-unix-2.0 pixman-1 vulkan xcb-icccm xcb $(INPUT_LIBS))

.PHONY: measure-mvp-latest measure-mvp-vulkan measure-mvp-interactive
measure-mvp-interactive: mvp-cadence-app build/presenter-interactive $(if $(filter 0,$(MVP_SAMPLE)),,build/observe-window)
	python3 tools/mvp_cadence.py --window --latest-ready --interactive $(if $(filter 0,$(MVP_SAMPLE)),,--sample) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

measure-mvp-latest: mvp-cadence-app build/presenter-latest $(if $(filter 0,$(MVP_SAMPLE)),,build/observe-window)
	python3 tools/mvp_cadence.py --window --latest-ready $(if $(filter 0,$(MVP_SAMPLE)),,--sample) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

measure-mvp-vulkan: mvp-cadence-app build/presenter-vulkan $(if $(filter 0,$(MVP_SAMPLE)),,build/observe-window)
	python3 tools/mvp_cadence.py --window --vulkan $(if $(filter 0,$(MVP_SAMPLE)),,--sample) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

measure-mvp-present: mvp-cadence-app build/presenter $(if $(filter 0,$(MVP_SAMPLE)),,build/observe-window)
	python3 tools/mvp_cadence.py --window --present $(if $(filter 0,$(MVP_SAMPLE)),,--sample) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

.PHONY: mvp-timing-programs measure-mvp-timing test-mvp-timing mvp-scheduled-programs measure-mvp-scheduled

mvp-scheduled-programs:
	$(MAKE) MVP_BUILD=scheduled mvp-binaries

measure-mvp-scheduled: mvp-scheduled-programs mvp-cadence-app build/presenter-vulkan $(if $(filter 0,$(MVP_SAMPLE)),,build/observe-window)
	python3 tools/mvp_cadence.py --window --vulkan --feedback --scheduled $(if $(filter 0,$(MVP_SAMPLE)),,--sample) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

test-mvp-timing: mvp-timing-programs mvp-scheduled-programs mvp-cadence-app
	$(ODIN) test user/compositor -collection:os=shared -out:build/schedule-tests
	$(ODIN) test user/display -collection:os=shared -out:build/timing-tests
	python3 tools/test_display_timing.py
	python3 tools/test_presenter.py
	python3 tools/mvp_cadence.py --timing-guest $(ACCEL_OPTION)
	python3 tools/mvp_cadence.py --timing-guest --scheduled $(ACCEL_OPTION)

mvp-timing-programs:
	$(MAKE) MVP_BUILD=timing mvp-binaries

measure-mvp-timing: mvp-timing-programs mvp-cadence-app build/presenter-vulkan $(if $(filter 0,$(MVP_SAMPLE)),,build/observe-window)
	python3 tools/mvp_cadence.py --window --vulkan --feedback $(if $(filter 0,$(MVP_SAMPLE)),,--sample) $(MVP_CADENCE_FLAGS) $(ACCEL_OPTION)

.PHONY: test-offline-functional
test-offline-functional: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_offline_functional.py

.PHONY: test-offline
test-offline: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 -u tools/test_offline.py

.PHONY: test-memory-recovery
test-memory-recovery: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=tools/memory_index APP_DEFINES=-define:INDEX_RECOVERY=true PACKAGE=build/recovery.pkg
	python3 -u tools/test_memory_recovery.py

.PHONY: test-memory-heap
test-memory-heap: mvp-paired-image
	$(ODIN) test shared/heap -collection:os=shared -out:build/heap-tests
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=tools/memory_index APP_DEFINES=-define:INDEX_HEAP=true PACKAGE=build/heap.pkg
	python3 -u tools/test_memory_heap.py

.PHONY: test-memory-growth
test-memory-growth: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=tools/memory_index APP_DEFINES=-define:INDEX_GROWTH=true PACKAGE=build/growth.pkg
	$(MAKE) local-app APP=tools/memory_index APP_DEFINES=-define:INDEX_CREDIT=true PACKAGE=build/credit.pkg
	python3 -u tools/test_memory_growth.py

.PHONY: test-memory-baseline
test-memory-baseline: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_memory_baseline.py

.PHONY: test-pressure
test-pressure: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 -u tools/test_pressure.py

.PHONY: test-activation
test-activation: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	python3 -u tools/test_activation.py

# Which drive, partition or image file may hold this installation's data.
.PHONY: test-drives test-binding test-sata
test-drives: image build/block.elf build/fsprobe.elf
	python3 -u tools/test_drives.py

test-binding: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	$(MAKE) mvp-programs
	$(MAKE) MVP_BUILD=paired build/mvp-paired/held-filesystem.elf
	python3 tools/test_pairing.py
	python3 -u tools/test_provision.py
	python3 -u tools/test_legacy.py
	python3 -u tools/test_convert.py
	python3 -u tools/test_older.py paired bochs
	python3 tools/test_unlock.py
	python3 -u tools/test_workspace.py
	python3 -u tools/test_installations.py
	python3 -u tools/test_restore.py
	python3 -u tools/test_copies.py
	python3 -u tools/test_choice.py
	python3 -u tools/test_release.py
	python3 -u tools/test_keep.py
	python3 -u tools/test_shutdown.py
	python3 -u tools/test_shared.py
	python3 -u tools/test_power_cut.py

# The packaged launcher with its data disk behind a standalone SATA controller.
test-sata: mvp-paired-image
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 -u tools/test_sata.py

.PHONY: test-window-detail
test-window-detail: mvp-paired-image window-packages
	$(MAKE) local-app APP=examples/field APP_DEFINES=-define:FIELD_INPUT=true PACKAGE=build/field-input.pkg
	python3 -Bu tools/test_window_detail.py

.PHONY: test-window-progress
test-window-progress: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=examples/field APP_DEFINES="-define:FIELD_INPUT=true -define:FIELD_PROGRESS=true" PACKAGE=build/field-progress.pkg
	python3 -Bu tools/test_window_progress.py

.PHONY: test-picker
test-picker: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(ODIN) test shared/selection -collection:os=shared -out:build/test-selection
	$(ODIN) test shared/storage -collection:os=shared -out:build/test-storage
	$(ODIN) test shared/store -collection:os=shared -out:build/test-store
	$(MAKE) local-app APP=examples/notepad PACKAGE=build/notepad.pkg
	python3 -Bu tools/test_picker.py

.PHONY: test-notepad-release
test-notepad-release: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(MAKE) local-app APP=tools/memory_index APP_DEFINES=-define:INDEX_WINDOW=true PACKAGE=build/neighbor.pkg
	$(MAKE) local-app APP=examples/notepad PACKAGE=build/notepad.pkg
	python3 -Bu tools/test_notepad_release.py

.PHONY: test-notepad-lifecycle
test-notepad-lifecycle: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(ODIN) test shared/selection -collection:os=shared -out:build/test-selection
	$(ODIN) test examples/notepad -collection:os=shared -out:build/test-notepad
	$(MAKE) local-app APP=examples/notepad PACKAGE=build/notepad.pkg
	python3 -Bu tools/test_notepad_lifecycle.py

.PHONY: test-notepad
test-notepad: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true -define:OFFLINE_KIT=true
	$(ODIN) test shared/controls -collection:os=shared -out:build/test-controls
	$(ODIN) test examples/notepad -collection:os=shared -out:build/test-notepad
	$(MAKE) local-app APP=examples/notepad PACKAGE=build/notepad.pkg
	python3 -Bu tools/test_notepad.py
	python3 -Bu tools/test_notepad_controls.py
	$(MAKE) local-app APP=tools/memory_index APP_DEFINES=-define:INDEX_CREDIT=true PACKAGE=build/credit.pkg
	python3 -Bu tools/test_notepad_history.py
