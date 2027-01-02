SHELL := /bin/sh
ODIN ?= odin
GRID_FOLDER ?= .zosimos-grid
STORAGE_FOLDER ?= .zosimos-data
QEMU ?= qemu-system-x86_64
# Launchers default to KVM, functional tests to TCG. Image builds are
# independent of this choice. Keep the defaults in the standalone launcher.
ACCEL_OPTION = $(if $(ACCEL),--accel "$(ACCEL)")
OVMF ?= $(firstword $(wildcard /usr/share/edk2/x64/OVMF.4m.fd /usr/share/edk2/x64/OVMF.fd /usr/share/OVMF/OVMF.fd /usr/share/ovmf/OVMF.fd /usr/share/edk2/ovmf/OVMF.fd))
QEMU_FLAGS = -machine pc -cpu qemu64,+nx -accel tcg -smp 1 -m 256M -bios $(OVMF) -display none -monitor none -serial stdio -no-reboot -net none
export QEMU QEMU_FLAGS OVMF

COMMON := -collection:os=shared -no-entry-point -no-crt -no-rtti -no-thread-local \
          -disable-red-zone -default-to-nil-allocator -o:speed -use-single-module -build-mode:obj
ELF := $(COMMON) -target:freestanding_amd64_sysv -reloc-mode:static -debug
# Use the same non-overlapping copy in every System V ELF. The Win64
# loader and Odin's overlap handling in memmove keep their own implementations.
LINK_ELF := ld.lld -nostdlib -static --wrap=memcpy
# Build the kit from the same sources and linker scripts in its own
# directory. Keep debug information available for development and tests.
GUEST := build
ifneq ($(filter 1 paired timing scheduled,$(MVP_BUILD)),)
GUEST := build/mvp
COMMON += -source-code-locations:filename
ELF := $(filter-out -debug,$(ELF)) -source-code-locations:filename
LINK_ELF += -s
ifneq ($(filter paired timing scheduled,$(MVP_BUILD)),)
GUEST := build/mvp-paired
COMMON += -define:GPU_GRID=true
ELF += -define:GPU_GRID=true
ifeq ($(MVP_BUILD),paired)
COMMON += -define:OFFLINE_KIT=true
ELF += -define:OFFLINE_KIT=true
ifeq ($(GUEST),build/registration-writer)
# Paired comparison only. Keep the writer out of the ordinary kit.
ELF += -define:QUALIFIED_WRITER=true
endif
# Grid code is resident in several roles alongside the controller. Keep
# code, both terminals and standby keyboard admission within 88 MiB.
# The isolated timing and scheduled builds retain their own settings.
$(GUEST)/init.elf $(GUEST)/shell.elf $(GUEST)/grid.elf: private ELF := $(subst -o:speed,-o:size,$(ELF))
endif
ifneq ($(filter timing scheduled,$(MVP_BUILD)),)
GUEST := build/mvp-$(MVP_BUILD)
ifeq ($(MVP_BUILD),scheduled)
$(GUEST)/grid.elf: private ELF += -define:SCHEDULE_OUTPUT=true
endif
COMMON += -define:GPU_TIMING=true
ELF += -define:GPU_TIMING=true
endif
endif
endif
KERNEL_OBJECTS := build/cpu.o build/memcpy.o
USER_OBJECTS := build/syscall.o build/memcpy.o
LINK_USER = $(LINK_ELF) -T arch/x86_64/user.ld -o $@ $(@:.elf=.o) $(USER_OBJECTS)

# Freestanding packages exclude the host-only *_test.odin files. Keep the
# full package inputs for native tools and let odin test discover its own files.
odin_sources = $(wildcard $(addsuffix /*.odin,$(1)))
guest_sources = $(filter-out %_test.odin,$(call odin_sources,$(1)))
CORE_PACKAGES := shared/abi shared/image
CORE := $(call guest_sources,$(CORE_PACKAGES))
SHARED := $(CORE) $(call guest_sources,shared/drivers shared/sha256 shared/application shared/native shared/heap shared/virtio \
                  shared/protocol shared/gesture shared/render shared/catalog shared/storage shared/store)
PROGRAMS := init console display shell echo filesystem files grid grid-view keyboard appcheck appstage appload
APPS := $(addprefix build/,$(addsuffix .elf,$(PROGRAMS)))

.PHONY: image run debug test test-store-v2 test-block test-files clean
image: build/zosimos.img

debug: DEBUG_FLAGS := -S -gdb unix:build/gdb.sock,server=on,wait=off
run debug: image
	@test -r "$(OVMF)" || { echo "Set OVMF to a combined x64 OVMF firmware file"; exit 1; }
	$(QEMU) $(QEMU_FLAGS) $(DEBUG_FLAGS) -drive format=raw,readonly=on,if=virtio,file=build/zosimos.img

## Host | Storage record codec
test-store-v2: | build
	$(ODIN) test shared/store_v2 -collection:os=shared -out:build/store-v2-tests

## Host | Block commands, grants and disk layouts
test-block: | build
	$(ODIN) test user/block -collection:os=shared -out:build/block-tests

## Host | Editor actions and snapshots
test-files: | build
	$(ODIN) test user/files -collection:os=shared -out:build/files-tests

.PHONY: check-worktree check-staged
check-worktree:
	@changes=$$(git --no-optional-locks status --porcelain=v1 --untracked-files=all) || exit 1; \
	if test -n "$$changes"; then \
		printf '%s\n' "$$changes" 'Resume the current change or isolate it before starting another.' >&2; \
		exit 1; \
	fi
	@git log -1 --format='Clean worktree at %H'

check-staged:
	@set -eu; \
	: "$${REVIEWED:?set REVIEWED to the frozen source directory}"; \
	test -d "$$REVIEWED" || { echo 'Missing reviewed source directory' >&2; exit 1; }; \
	git diff --cached --check; \
	git diff --cached --name-status; \
	tree=$$(git write-tree); \
	base=$$(git rev-parse 'HEAD^{tree}'); \
	test "$$tree" != "$$base" || { echo 'Nothing staged' >&2; exit 1; }; \
	staged=$$(mktemp -d); \
	trap 'rm -rf -- "$$staged"' EXIT; \
	git checkout-index --all --prefix="$$staged/"; \
	git -c core.fileMode=true diff --no-index --exit-code --stat -- "$$REVIEWED" "$$staged"; \
	test "$$(git write-tree)" = "$$tree"; \
	printf 'Verified tree %s\n' "$$tree"

.PHONY: check-decisions index-decisions audit-decisions
check-decisions:
	python3 tools/decisions.py check
	python3 tools/test_decisions.py
	python3 tools/test_regression.py

index-decisions:
	python3 tools/decisions.py index

audit-decisions:
	python3 tools/decisions.py audit

# Run the first three packages before image construction as in the serial suite.
## PC | Standard host checks and serial guest suite
test: check-decisions test-store-v2 test-block test-files image build/fault.elf build/probe.elf build/alternate-probe.elf build/exercise.elf build/spin.elf build/test-init.elf build/events.elf \
      build/recovery-shell.elf build/recovery-init.elf build/stress-init.elf build/quiet-console.elf test-packages
	python3 tools/test.py $(SERIAL_TEST_FLAGS)

.PHONY: list-tests test-host test-packages
list-tests:
	@python3 -B tools/list_tests.py $(MAKEFILE_LIST)

## Host | Headless packages, fixtures and reporting
test-host: check-decisions test-packages test-input-reverse test-present-input
	python3 -B tests/host/test_build.py
	python3 -B tools/test_cursor.py
	python3 -B tools/test_registration_compatibility.py
	python3 -B tools/test_registration_preservation.py
	python3 -B tests/host/test_input_dispatch.py
	python3 -B tests/host/test_input_interrupt.py
	python3 -B tools/test_input_selection_host.py
	python3 -B tools/test_input_reuse_host.py
	python3 -B tools/test_window_link.py
	python3 -B tools/test_fallback_retirement.py
	python3 -B tools/test_standby_capture.py
	python3 -B tools/test_standby_order_report.py
	# This fixture shares a canvas between callbacks. Give it a single test worker.
	$(ODIN) test tools/client_repaint -collection:os=shared -define:ODIN_TEST_THREADS=1 -out:build/client-repaint-tests

## Host | Odin package tests and boot archive
test-packages: test-store-v2 test-block test-files | build
	$(ODIN) test shared/application -collection:os=shared -out:build/application-tests
	$(ODIN) test shared/storage -collection:os=shared -out:build/storage-tests
	$(ODIN) test shared/store -collection:os=shared -out:build/store-tests
	$(ODIN) test shared/drivers -collection:os=shared -out:build/driver-tests
	$(ODIN) test shared/image -collection:os=shared -out:build/image-tests
	$(ODIN) test shared/catalog -collection:os=shared -out:build/catalog-tests
	python3 tools/test_bundle.py
	$(ODIN) test shared/protocol -collection:os=shared -out:build/launch-tests
	$(ODIN) test shared/gesture -collection:os=shared -out:build/gesture-tests
	$(ODIN) test shared/render -collection:os=shared -out:build/render-tests
	$(ODIN) test shared/tiling -collection:os=shared -out:build/tiling-tests
	$(ODIN) test examples/window-layout -collection:os=shared -out:build/layout-example-tests
	$(ODIN) test loader -collection:os=shared -out:build/loader-tests
	$(ODIN) test user/origin -collection:os=shared -out:build/origin-tests
	# Hosted fixtures share the kernel task table, as in the bulk suite.
	$(ODIN) test kernel -collection:os=shared -define:ODIN_TEST_THREADS=1 -out:build/kernel-tests
	$(ODIN) test user/shell -collection:os=shared -out:build/shell-tests
	$(ODIN) test user/init -collection:os=shared -out:build/init-tests
	$(ODIN) test user/keyboard -collection:os=shared -out:build/keyboard-tests
	$(ODIN) test user/pointer -collection:os=shared -out:build/pointer-tests
	$(ODIN) test user/display -collection:os=shared -out:build/display-tests
	$(ODIN) test user/compositor -collection:os=shared -out:build/compositor-tests
	$(ODIN) test shared/shape -collection:os=shared -out:build/shape-tests
	$(ODIN) test shared/terminal -collection:os=shared -out:build/terminal-tests
	$(ODIN) test user/exercise -collection:os=shared -out:build/exercise-tests

build build/mvp build/mvp-paired build/mvp-timing build/mvp-scheduled build/registration-writer:
	mkdir -p $@

$(GUEST)/loader.obj: $(call guest_sources,loader shared/sha256) $(CORE) Makefile | $(GUEST)
	$(ODIN) build loader $(COMMON) -target:freestanding_amd64_win64 -out:$@

$(GUEST)/entry.obj: loader/entry.asm Makefile | $(GUEST)
	nasm -f win64 $(if $(filter paired,$(MVP_BUILD)),-DPAIRED_HANDOFF) $< -o $@

$(GUEST)/BOOTX64.EFI: $(GUEST)/loader.obj $(GUEST)/entry.obj
	lld-link /subsystem:efi_application /entry:efi_main /nodefaultlib /timestamp:0 /out:$@ $^

build/%.o: arch/x86_64/%.asm | build
	nasm -f elf64 -g -F dwarf $< -o $@

$(GUEST)/kernel.o: $(call guest_sources,kernel) $(CORE) Makefile | $(GUEST)
	$(ODIN) build kernel $(ELF) -out:$@

$(GUEST)/kernel.elf: $(GUEST)/kernel.o $(KERNEL_OBJECTS) arch/x86_64/kernel.ld
	$(LINK_ELF) -T arch/x86_64/kernel.ld -o $@ $< $(KERNEL_OBJECTS)

build/trace-kernel.elf: $(call guest_sources,kernel) $(CORE) Makefile $(KERNEL_OBJECTS) arch/x86_64/kernel.ld | build
	$(ODIN) build kernel $(ELF) -define:TRACE_SCHEDULER=true -out:build/trace-kernel.o
	$(LINK_ELF) -T arch/x86_64/kernel.ld -o $@ build/trace-kernel.o $(KERNEL_OBJECTS)

build/turn-exercise.elf: $(call guest_sources,user/exercise) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/exercise $(ELF) -define:RETIREMENT_TEST=true -out:build/turn-exercise.o
	$(LINK_USER)

build/test-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:SCHEDULER_TEST=true -out:build/test-init.o
	$(LINK_USER)

build/recovery-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:RECOVERY_TEST=true -out:build/recovery-init.o
	$(LINK_USER)

build/stress-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:SHELL_STRESS=true -define:SHELL_RESTARTS=19 -out:build/stress-init.o
	$(LINK_USER)

build/quiet-console.elf: $(call guest_sources,user/console shared/terminal shared/shape) user/console/ascii.bin $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/console $(ELF) -define:IGNORE_DIAGNOSTICS=true -out:build/quiet-console.o
	$(LINK_USER)

# Keep the layout and contention probes out of the 4 MiB GPU test bundles.
build/contention-shell.elf: private SHELL_TEST_FLAGS := -define:CONTENTION_TEST=true
# Large graphical fixtures share a smaller link. Get symbols from recovery-shell.elf.
build/gpu-recovery-shell.elf: private LINK_ELF += --strip-debug
build/recovery-shell.elf build/contention-shell.elf build/gpu-recovery-shell.elf: $(call guest_sources,user/shell) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/shell $(ELF) -define:RECOVERY_TEST=true $(SHELL_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_USER)

build/alternate-probe.elf: $(call guest_sources,user/probe) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/probe $(ELF) -define:ALTERNATE_PROBE=true -out:build/alternate-probe.o
	$(LINK_USER)

# Keep the document tools within the protected command launch budget.
$(GUEST)/files.elf build/fault-editor.elf $(GUEST)/appcheck.elf $(GUEST)/appstage.elf $(GUEST)/appload.elf: private ELF := $(subst -o:speed,-o:size,$(ELF))
# Keep runtime source locations independent of the checkout path.
build/files.elf build/fault-editor.elf: private ELF += -source-code-locations:filename
build/fault-editor.elf: $(call guest_sources,user/files) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/files $(ELF) -define:DRAFT_FAULT_TEST=true -out:build/fault-editor.o
	$(LINK_USER)

# Expand the package after Make knows the stem. Only match existing user
# directories, without rebuilding an executable on directory mtime changes.
.SECONDEXPANSION:
$(GUEST)/%.elf: $$(call guest_sources,user/$$*) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | $(GUEST) user/%
	$(ODIN) build user/$* $(ELF) -out:$(@:.elf=.o)
	$(LINK_USER)

TERMINAL := $(call guest_sources,shared/terminal shared/shape) user/console/ascii.bin
$(GUEST)/console.elf build/compositor.elf $(GUEST)/display.elf build/test-display.elf build/edit-fault-display.elf: $(TERMINAL)
ACTIONS := $(wildcard $(addsuffix /actions,$(addprefix user/,$(PROGRAMS))))
build/zosimos.img: $(ACTIONS) user/console/font-license.txt build/BOOTX64.EFI build/kernel.elf $(APPS) tools/bundle.py
	python3 tools/bundle.py $@ $(PROGRAMS)

clean:
	rm -rf build

.PHONY: run-display run-volatile-display run-serial-display run-virtio-display run-terminal run-shaped-terminal
run-shaped-terminal: build/shaped-terminal.img
run-shaped-terminal: VIDEO := bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864
run-terminal: build/terminal.img
run-terminal: VIDEO := bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864
run-display: image build/block.elf
	@test -r "$(OVMF)" || { echo "Set OVMF to a combined x64 OVMF firmware file"; exit 1; }
	python3 tools/storage.py --folder "$(GRID_FOLDER)" display $(PROGRAMS)

run-volatile-display run-serial-display: build/zosimos.img
run-volatile-display: GRID_INPUT := -device virtio-keyboard-pci,disable-legacy=on,addr=09.0 -serial none
run-volatile-display run-serial-display: VIDEO := bochs-display,addr=04.0,xres=1920,yres=1080,vgamem=67108864
run-virtio-display: build/virtio-display.img
run-virtio-grid: build/virtio-grid.img
	python3 tools/virtio_grid.py --run $(ACCEL_OPTION)

run-virtio-display: VIDEO := virtio-gpu-pci,disable-legacy=on,addr=08.0,xres=1920,yres=1080
run-volatile-display run-serial-display run-virtio-display run-terminal run-shaped-terminal:
	@test -r "$(OVMF)" || { echo "Set OVMF to a combined x64 OVMF firmware file"; exit 1; }
	$(QEMU) -machine q35,pit=off,hpet=off,i8042=off -cpu max -accel tcg -smp $(or $(CPUS),4) -m 2G \
	    -bios $(OVMF) -vga none -monitor none $(if $(GRID_INPUT),$(GRID_INPUT),-serial stdio -no-reboot) -net none \
	    -device $(VIDEO) \
	    -drive format=raw,readonly=on,if=virtio,file=$<

build/virtio-display.elf: $(call guest_sources,user/display) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/display $(ELF) -define:VIRTIO_GPU=true -out:build/virtio-display.o
	$(LINK_USER)

build/virtio-display.img: build/zosimos.img build/virtio-display.elf
	python3 tools/bundle.py $@ $(filter-out display grid grid-view keyboard,$(PROGRAMS)) virtio-display

.PHONY: storage-init storage-run test-storage test-q35 test-display
storage-init:
	python3 tools/storage.py --folder "$(STORAGE_FOLDER)" create $(DRIVES)

storage-run: image build/block.elf
	python3 tools/storage.py --folder "$(STORAGE_FOLDER)" run

## PC/Q35 | Block and storage scenarios
test-storage: build/stale-grant-init.elf build/range-filesystem.elf test-block image build/block.elf build/fsprobe.elf build/test-filesystem.elf build/test-block.elf
	python3 tools/test_storage.py
	python3 -u tools/test_migrate.py
	python3 -u tools/test_older.py grid serial
	$(MAKE) local-app
	python3 -u tools/test_older.py converted-grid converted-serial

.PHONY: test-uefi
## PC | Firmware and boot origin
test-uefi: image build/origin-init.elf build/boot-origin.elf
	python3 tools/test_uefi.py

build/origin-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:ORIGIN_TEST=true -out:build/origin-init.o
	$(LINK_USER)

build/boot-origin.elf: $(call guest_sources,user/origin) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/origin $(ELF) -out:build/boot-origin.o
	$(LINK_USER)

# With the PIT and HPET off, only the local timer keeps time. Check its setup first.
## Q35 | Standard suite using the local timer
test-q35:
	$(MAKE) test SERIAL_TEST_FLAGS=--local-timer QEMU_FLAGS="$(subst -machine pc,-machine q35$(comma)pit=off$(comma)hpet=off,$(QEMU_FLAGS))"

build/test-display.elf: $(call guest_sources,user/display) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/display $(ELF) -define:DISPLAY_FAULT_TEST=true -out:build/test-display.o
	$(LINK_USER)

build/edit-fault-display.elf: $(call guest_sources,user/display) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/display $(ELF) -define:DISPLAY_EDIT_FAULT_TEST=true -out:build/edit-fault-display.o
	$(LINK_USER)

build/scene-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:COMPOSITOR_TEST=true -define:SHELL_RESTARTS=0 -out:build/scene-init.o
	$(LINK_USER)

build/terminal-demo.elf: $(call guest_sources,user/compositor shared/tiling shared/selection) $(TERMINAL) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/compositor $(ELF) -define:TERMINAL_DEMO=true -out:build/terminal-demo.o
	$(LINK_USER)

READER := $(call guest_sources,user/compositor shared/tiling shared/selection) $(TERMINAL) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile
READER_FLAGS := $(ELF) -define:TERMINAL_DEMO=true -define:TERMINAL_READER=true
ifeq ($(MVP_BUILD),paired)
# The two terminal sessions and two readers load this image separately.
READER_FLAGS := $(subst -o:speed,-o:size,$(READER_FLAGS))
endif

# Opt-in paired scanout. Keep the kit and single-resource serial fixture independent.
.PHONY: run-virtio-grid test-virtio-grid
build/cadence-kernel.elf build/cadence-view.elf build/cadence-grid.elf: private GPU_TEST_FLAGS := -define:PRESENT_TRACE=true
build/cadence-paced-grid.elf: private GPU_TEST_FLAGS := -define:PRESENT_TRACE=true -define:OUTPUT_PACE_HZ=60
build/gpu-kernel.elf build/cadence-kernel.elf: $(call guest_sources,kernel) $(CORE) Makefile $(KERNEL_OBJECTS) arch/x86_64/kernel.ld | build
	$(ODIN) build kernel $(ELF) -define:GPU_GRID=true $(GPU_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_ELF) -T arch/x86_64/kernel.ld -o $@ $(@:.elf=.o) $(KERNEL_OBJECTS)

build/gpu-init.elf: $(call guest_sources,user/init)
build/gpu-display.elf: $(call guest_sources,user/display) $(TERMINAL)
build/gpu-init.elf build/gpu-display.elf: build/gpu-%.elf: $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/$* $(ELF) -define:GPU_GRID=true -out:$(@:.elf=.o)
	$(LINK_USER)

build/gpu-fault-display.elf: private GPU_TEST_FLAGS := -define:GPU_RECOVERY_TEST=true
build/gpu-reset-stall.elf: private GPU_TEST_FLAGS := -define:GPU_RECOVERY_TEST=true -define:RESET_ACK_STALL=true
build/gpu-delay-display.elf: private GPU_TEST_FLAGS := -define:GPU_DELAY_TEST=true
build/gpu-fault-display.elf build/gpu-reset-stall.elf build/gpu-delay-display.elf: $(call guest_sources,user/display) $(TERMINAL) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/display $(ELF) -define:GPU_GRID=true $(GPU_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_USER)

build/gpu-service-grid.elf: GPU_TEST_FLAGS := -define:SERVICE_TEST=true
build/gpu-limit-grid.elf: GPU_TEST_FLAGS := -define:SERVICE_TEST=true -define:LIMIT_TEST=true
build/gpu-focus-grid.elf: GPU_TEST_FLAGS := -define:SERVICE_TEST=true -define:FOCUS_TEST=true
build/gpu-grid.elf build/cadence-grid.elf build/cadence-paced-grid.elf build/gpu-service-grid.elf build/gpu-limit-grid.elf build/gpu-focus-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:GPU_GRID=true $(GPU_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_USER)

build/gpu-stalled-view.elf: GPU_TEST_FLAGS := -define:VIEW_STALL_TEST=true
# As for grid-view.elf below. The objects retain DWARF for source debugging.
build/gpu-view.elf build/gpu-stalled-view.elf build/cadence-view.elf: private LINK_ELF += --strip-debug
build/gpu-view.elf build/gpu-stalled-view.elf build/cadence-view.elf: $(READER) | build
	$(ODIN) build user/compositor $(READER_FLAGS) -define:BOOT_GRID=true -define:GPU_GRID=true $(GPU_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_USER)

build/virtio-grid.img: build/zosimos.img build/gpu-kernel.elf build/gpu-init.elf build/gpu-display.elf build/gpu-grid.elf build/gpu-view.elf tools/virtio_grid.py
	python3 tools/virtio_grid.py $(PROGRAMS)

## Q35 | Paired kernel and Virtio grid scenarios
test-virtio-grid: build/gpu-reset-stall.elf build/gpu-delay-display.elf build/cadence-grid.elf build/cadence-kernel.elf
test-virtio-grid: build/virtio-grid.img build/gpu-service-grid.elf build/gpu-recovery-shell.elf build/gpu-fault-display.elf build/gpu-limit-grid.elf build/gpu-focus-grid.elf build/gpu-stalled-view.elf
	$(ODIN) test kernel -collection:os=shared -define:GPU_GRID=true -define:ODIN_TEST_THREADS=1 -out:build/bulk-kernel-tests
	python3 tools/virtio_grid.py --test $(ACCEL_OPTION) $(PROGRAMS)

# Optional X11 observer. The headless check requires no graphical session.
.PHONY: test-cadence measure-cadence
build/cadence.img: build/cadence-grid.elf
build/cadence-paced.img: build/cadence-paced-grid.elf
build/cadence.img build/cadence-paced.img: build/virtio-grid.img build/cadence-kernel.elf build/cadence-view.elf build/gpu-recovery-shell.elf tools/virtio_grid.py
	python3 tools/virtio_grid.py --$(basename $(notdir $@)) $(PROGRAMS)

build/observe-window: tools/observe_window.c tools/cadence_digits.h | build
	$(CC) -O2 -Wall -Wextra -o $@ $< -lxcb -lxcb-present

build/observe-gtk.so: tools/observe_gtk.c tools/cadence_digits.h | build
	$(CC) -O2 -Wall -Wextra -fPIC -shared -o $@ $< $$(pkg-config --cflags --libs gtk+-3.0) -ldl

build/observe-sdl-gl.so: tools/observe_sdl_gl.c | build
	$(CC) -O2 -Wall -Wextra -fPIC -shared -o $@ $< $$(pkg-config --cflags --libs sdl2) -ldl

.PHONY: measure-host measure-host-gl
HOST_MODE ?= both
measure-host: build/cadence.img build/observe-window build/observe-gtk.so
	python3 tools/cadence.py gtk --host $(HOST_MODE) $(ACCEL_OPTION)

measure-host-gl: build/cadence.img build/observe-window build/observe-gtk.so build/observe-sdl-gl.so
	python3 tools/cadence.py gtk sdl-gl --host compare $(ACCEL_OPTION)

## Timing | Numbered frames, pacing and focus
test-cadence: build/cadence.img build/cadence-paced.img build/gpu-delay-display.elf build/gpu-fault-display.elf
	python3 tools/test_cadence.py
	python3 tools/test_host_delivery.py
	python3 tools/cadence.py none $(ACCEL_OPTION)
	python3 tools/cadence.py none --paced $(ACCEL_OPTION)
	python3 tools/virtio_grid.py --test-paced $(ACCEL_OPTION) $(PROGRAMS)

CADENCE_FRONTENDS ?= gtk sdl
measure-cadence: build/cadence.img build/cadence-paced.img build/observe-window
	python3 tools/cadence.py $(CADENCE_FRONTENDS) $(CADENCE_FLAGS) $(ACCEL_OPTION)

$(GUEST)/grid.elf: $(READER) | $(GUEST)
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -out:$(@:.elf=.o)
	$(LINK_USER)

# Keep the full diagnostic grid archive inside the loader limit even
# in long checkout paths. The object retains DWARF for source debugging.
build/grid-view.elf: private LINK_ELF += --strip-debug
$(GUEST)/grid-view.elf: $(READER) | $(GUEST)
	$(ODIN) build user/compositor $(READER_FLAGS) -define:BOOT_GRID=true -out:$(@:.elf=.o)
	$(LINK_USER)

.PHONY: test-frame-schedule
## Timing | Frame deadlines and burst edits
test-frame-schedule: image build/paced-view.elf
	python3 tools/test_frame_schedule.py

build/paced-view.elf: $(READER) | build
	$(ODIN) build user/compositor $(READER_FLAGS) -define:BOOT_GRID=true -define:GRID_REFRESH_HZ=60 -out:build/paced-view.o
	$(LINK_USER)

build/stalled-view.elf: $(READER) | build
	$(ODIN) build user/compositor $(READER_FLAGS) -define:BOOT_GRID=true -define:VIEW_STALL_TEST=true -out:build/stalled-view.o
	$(LINK_USER)

build/fault-view.elf: $(READER) | build
	$(ODIN) build user/compositor $(READER_FLAGS) -define:BOOT_GRID=true -define:VIEW_FAULT_TEST=true -out:build/fault-view.o
	$(LINK_USER)

build/status-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:INPUT_STATUS_TEST=true -out:build/status-grid.o
	$(LINK_USER)

build/release-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:INPUT_RELEASE_TEST=true -out:build/release-grid.o
	$(LINK_USER)

build/status-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:INPUT_STATUS_TEST=true -out:build/status-init.o
	$(LINK_USER)

build/routing-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:INPUT_ROUTING_TEST=true -out:build/routing-grid.o
	$(LINK_USER)

build/routing-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:INPUT_ROUTING_TEST=true -out:build/routing-init.o
	$(LINK_USER)

build/service-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:SERVICE_TEST=true -out:build/service-grid.o
	$(LINK_USER)

build/focus-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:SERVICE_TEST=true -define:FOCUS_TEST=true -out:build/focus-grid.o
	$(LINK_USER)

build/budget-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:SERVICE_TEST=true -define:VIEW_BUDGET_TEST=true -out:build/budget-grid.o
	$(LINK_USER)

build/desktop-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:DESKTOP_TEST=true -out:build/desktop-grid.o
	$(LINK_USER)

build/desktop-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:DESKTOP_TEST=true -out:build/desktop-init.o
	$(LINK_USER)

build/desktop-shell.elf: $(call guest_sources,user/shell) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/shell $(ELF) -define:RECOVERY_TEST=true -define:DESKTOP_TEST=true -out:build/desktop-shell.o
	$(LINK_USER)

build/repeat-keyboard.elf: $(call guest_sources,user/keyboard) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/keyboard $(ELF) -define:REPEAT_TEST=true -out:build/repeat-keyboard.o
	$(LINK_USER)

.PHONY: bench profile
bench: image build/block.elf
	python3 tools/bench.py

profile: image build/block.elf build/blocks.so
	python3 tools/bench.py --profile

build/blocks.so: tools/blocks.c | build
	$(CC) -O2 -fPIC -shared $$(pkg-config --cflags glib-2.0) -o $@ $<

.PHONY: test-pci
## Q35 | PCI discovery and driver supervision
test-pci: build/pci-budget.elf build/plan-pointer.elf
test-pci: build/init.elf build/console.elf build/display.elf build/shell.elf build/grid.elf build/grid-view.elf build/echo.elf build/prepared-keyboard.elf
test-pci: build/supervision-init.elf build/watch-observer.elf build/hwcoord.elf
test-pci: build/claim-init.elf build/stale-matcher.elf build/pci-replace-pointer.elf build/pci-replace-other.elf
test-pci: build/start-stall-pointer.elf build/match-init.elf build/matcher.elf build/ambiguous-matcher.elf build/stall-matcher.elf
test-pci: build/BOOTX64.EFI build/pci-kernel.elf build/pointer-init.elf build/keyboard.elf build/pointer.elf
	python3 tools/test_pci.py

build/pci-replace-pointer.elf: private PCI_TEST_FLAGS := -define:PCI_CHANGE_SLOT=11
build/pci-replace-other.elf: private PCI_TEST_FLAGS := -define:PCI_CHANGE_SLOT=12
build/pci-budget.elf: private PCI_TEST_FLAGS := -define:PCI_RESOURCE_TEST=true
build/pci-budget.elf build/pci-kernel.elf build/pci-replace-pointer.elf build/pci-replace-other.elf: $(call guest_sources,kernel) $(CORE) Makefile $(KERNEL_OBJECTS) arch/x86_64/kernel.ld | build
	$(ODIN) build kernel $(ELF) -define:TRACE_PCI=true $(PCI_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_ELF) -T arch/x86_64/kernel.ld -o $@ $(@:.elf=.o) $(KERNEL_OBJECTS)

.PHONY: test-pointer
## Q35 | Pointer reports and virtual devices
test-pointer: build/display.elf build/BOOTX64.EFI build/kernel.elf build/pointer-init.elf build/keyboard.elf build/pointer.elf build/fault-pointer.elf build/pressure-pointer-init.elf build/stall-keyboard.elf
	$(ODIN) test user/pointer -collection:os=shared -out:build/pointer-tests
	python3 tools/test_pointer.py

build/start-stall-pointer.elf: private POINTER_DRIVER_TEST := -define:POINTER_START_STALL=true
build/fault-pointer.elf: private POINTER_DRIVER_TEST := -define:POINTER_FAILURE_TEST=true
build/plan-pointer.elf: private POINTER_DRIVER_TEST := -define:POINTER_PLAN_TEST=true
build/plan-pointer.elf build/fault-pointer.elf build/start-stall-pointer.elf: $(call guest_sources,user/pointer) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/pointer $(ELF) $(POINTER_DRIVER_TEST) -out:$(@:.elf=.o)
	$(LINK_USER)

build/stall-keyboard.elf: $(call guest_sources,user/keyboard) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/keyboard $(ELF) -define:KEY_STALL_TEST=true -out:build/stall-keyboard.o
	$(LINK_USER)

build/ambiguous-matcher.elf: private MATCH_TEST_FLAGS := -define:MATCH_TIE=true
build/stall-matcher.elf: private MATCH_TEST_FLAGS := -define:MATCH_STALL=true
build/stale-matcher.elf: private MATCH_TEST_FLAGS := -define:MATCH_WRONG_LIFETIME=true
build/ambiguous-matcher.elf build/stall-matcher.elf build/stale-matcher.elf: $(call guest_sources,user/matcher) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/matcher $(ELF) $(MATCH_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_USER)

build/prepared-keyboard.elf: $(call guest_sources,user/lifecycle) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/lifecycle $(ELF) -define:PREPARED_KEYBOARD_TEST=true -out:build/prepared-keyboard.o
	$(LINK_USER)

build/hwcoord.elf: $(call guest_sources,user/hwcoord) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/hwcoord $(ELF) -out:build/hwcoord.o
	$(LINK_USER)

build/watch-observer.elf: $(call guest_sources,user/pointer) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/pointer $(ELF) -define:SUPERVISION_TEST=true -out:build/watch-observer.o
	$(LINK_USER)

build/supervision-init.elf: private POINTER_TEST_FLAGS := -define:SUPERVISION_TEST=true
build/match-init.elf: private POINTER_TEST_FLAGS := -define:PCI_MATCH_TEST=true
build/claim-init.elf: private POINTER_TEST_FLAGS := -define:PCI_CLAIM_TEST=true
build/pressure-pointer-init.elf: private POINTER_TEST_FLAGS := -define:POINTER_PRESSURE_TEST=true
build/supervision-init.elf build/claim-init.elf build/match-init.elf build/pointer-init.elf build/pressure-pointer-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:POINTER_TEST=true $(POINTER_TEST_FLAGS) -out:$(@:.elf=.o)
	$(LINK_USER)

.PHONY: test-grid test-contention
CONTENTION := image build/trace-kernel.elf build/contention-shell.elf build/contention.elf \
              build/test-init.elf build/quiet-console.elf build/turn-exercise.elf build/fault.elf
## Q35 | Scheduler contention and progress
test-contention: $(CONTENTION)
	python3 tools/test_contention.py

## Q35 | Graphical grid with QMP input
test-grid: $(CONTENTION) build/recovery-shell.elf build/gpu-recovery-shell.elf build/fault-editor.elf build/block.elf build/power-test-block.elf build/test-filesystem.elf build/checknote.elf build/stalled-view.elf build/operation-filesystem.elf build/fault-view.elf build/probe.elf build/status-grid.elf build/status-init.elf build/repeat-keyboard.elf \
           build/routing-grid.elf build/routing-init.elf build/release-grid.elf \
           build/service-grid.elf build/focus-grid.elf build/budget-grid.elf build/desktop-grid.elf build/desktop-init.elf build/desktop-shell.elf
	python3 tools/test_grid.py
	python3 tools/test_contention.py

build/terminal-reader.elf: $(READER) | build
	$(ODIN) build user/compositor $(READER_FLAGS) -out:build/terminal-reader.o
	$(LINK_USER)

TERMINAL_IMAGE := build/zosimos.img build/terminal-demo.elf build/scene-init.elf build/workspace.elf tools/terminal_image.py
build/terminal.img: $(TERMINAL_IMAGE) build/terminal-reader.elf
	python3 tools/terminal_image.py

include tools/shaping.mk
include tools/application.mk
include tools/mvp.mk

.PHONY: test-terminal-session
## Q35 | Session and view detachment
test-terminal-session: build/terminal.img
	python3 tools/test_terminal_session.py

## Q35 | Display and screen capture
test-display: image build/virtio-display.img build/terminal.img build/probe.elf build/fault.elf build/test-display.elf build/edit-fault-display.elf \
              build/scene-init.elf build/compositor.elf
	python3 tools/test_display.py

build/zosimos.img: build/workspace.elf
# The same program as the shell. As for grid-view.elf, leave debug sections
# out of this second copy. Use shell.elf for source debugging.
build/workspace.elf: private LINK_ELF += --strip-debug
$(GUEST)/workspace.elf: $(GUEST)/shell.elf
	$(LINK_ELF) -T arch/x86_64/user.ld -o $@ $(<:.elf=.o) $(USER_OBJECTS)
comma := ,

build/operation-filesystem.elf: $(call guest_sources,user/filesystem) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/filesystem $(ELF) -define:OPERATION_TEST=true -out:build/operation-filesystem.o
	$(LINK_USER)

build/stale-grant-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:STALE_BLOCK_TEST=true -out:build/stale-grant-init.o
	$(LINK_USER)

build/range-filesystem.elf: $(call guest_sources,user/filesystem) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/filesystem $(ELF) -define:BLOCK_RANGE_TEST=true -out:build/range-filesystem.o
	$(LINK_USER)

build/test-filesystem.elf: $(call guest_sources,user/filesystem) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/filesystem $(ELF) -define:FAULT_TEST=true -out:build/test-filesystem.o
	$(LINK_USER)

build/power-test-block.elf: $(call guest_sources,user/block) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/block $(ELF) -define:POWER_TEST=true -out:build/power-test-block.o
	$(LINK_USER)

build/test-block.elf: $(call guest_sources,user/block) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/block $(ELF) -define:RESET_TEST=true -out:build/test-block.o
	$(LINK_USER)

build/probe-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:BOOT_PROGRESS_TEST=true -out:build/probe-init.o
	$(LINK_USER)

build/stall-%.elf: $(call guest_sources,user/filesystem) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/filesystem $(ELF) -define:POWER_STALL=$* -out:$(@:.elf=.o)
	$(LINK_USER)

.PHONY: test-memory-objects
## Q35 | Mapping, partial allocation and cancellation
test-memory-objects: build/BOOTX64.EFI build/object-kernel.elf build/object-init.elf
	python3 tools/test_memory_objects.py

build/object-kernel.elf: $(call guest_sources,kernel) $(CORE) Makefile $(KERNEL_OBJECTS) arch/x86_64/kernel.ld | build
	$(ODIN) build kernel $(ELF) -define:OBJECT_TEST=true -out:build/object-kernel.o
	$(LINK_ELF) -T arch/x86_64/kernel.ld -o $@ build/object-kernel.o $(KERNEL_OBJECTS)

build/object-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:OBJECT_TEST=true -out:build/object-init.o
	$(LINK_USER)

build/memory-kernel.elf: $(call guest_sources,kernel) $(CORE) Makefile $(KERNEL_OBJECTS) arch/x86_64/kernel.ld | build
	$(ODIN) build kernel $(ELF) -define:MEMORY_TEST=true -out:build/memory-kernel.o
	$(LINK_ELF) -T arch/x86_64/kernel.ld -o $@ build/memory-kernel.o $(KERNEL_OBJECTS)

build/memory-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:SERVICE_TEST=true -define:MEMORY_TEST=true -out:build/memory-grid.o
	$(LINK_USER)

build/memory-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:MEMORY_TEST=true -out:build/memory-init.o
	$(LINK_USER)

build/session-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:SESSION_TEST=true -out:build/session-grid.o
	$(LINK_USER)

build/limit-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:SERVICE_TEST=true -define:LIMIT_TEST=true -out:build/limit-grid.o
	$(LINK_USER)

build/limit-init.elf: $(call guest_sources,user/init) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/init $(ELF) -define:LIMIT_TEST=true -out:build/limit-init.o
	$(LINK_USER)

build/binding-grid.elf: $(READER) | build
	$(ODIN) build user/compositor $(ELF) -define:BOOT_GRID=true -define:SERVICE_TEST=true -define:BIND_TEST=true -out:build/binding-grid.o
	$(LINK_USER)

build/generation-keyboard.elf: $(call guest_sources,user/keyboard) $(USER_OBJECTS) arch/x86_64/user.ld $(SHARED) Makefile | build
	$(ODIN) build user/keyboard $(ELF) -define:GENERATION_TEST=true -out:build/generation-keyboard.o
	$(LINK_USER)

.PHONY: test-lifecycle
## Q35 | Stalled peers, startup and recovery
test-lifecycle: build/service-grid.elf build/desktop-grid.elf build/recovery-init.elf build/appcheck build/power-test-block.elf build/test-filesystem.elf build/binding-grid.elf build/generation-keyboard.elf
test-lifecycle: build/session-grid.elf build/limit-init.elf build/limit-grid.elf build/desktop-shell.elf
test-lifecycle: build/memory-kernel.elf build/memory-grid.elf build/memory-init.elf
test-lifecycle: image build/stall-1.elf build/stall-2.elf build/probe-init.elf build/lifecycle.elf build/fault.elf build/block.elf build/gpu-recovery-shell.elf
	python3 tools/test_lifecycle.py
