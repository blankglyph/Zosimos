# A local application never enters PROGRAMS or the boot archive.
APP ?= examples/greet
PACKAGE ?= build/$(notdir $(APP)).pkg

# The native compiler reads host-only declarations in imported packages too.
build/appcheck: $(call odin_sources,tools/appcheck $(CORE_PACKAGES) shared/sha256 shared/application \
                 shared/protocol shared/catalog shared/storage shared/native shared/heap) tools/application.mk | build
	$(ODIN) build tools/appcheck -collection:os=shared -out:$@

.PHONY: local-app test-local-app
local-app: export APP_COMPILER := $(ODIN) build
local-app: export APP_FLAGS := -collection:os=shared -no-entry-point -no-crt -no-rtti -no-thread-local \
	-disable-red-zone -default-to-nil-allocator -o:speed -use-single-module -build-mode:obj \
	-target:freestanding_amd64_sysv -microarch:x86-64 -reloc-mode:static -source-code-locations:filename $(APP_DEFINES)
local-app: export APP_LINK := ld.lld -nostdlib -static --wrap=memcpy -s -T arch/x86_64/user.ld build/syscall.o build/memcpy.o
local-app: build/appcheck build/syscall.o build/memcpy.o
	python3 tools/application.py "$(APP)" "$(PACKAGE)"

## Q35 | Packages and local applications
test-local-app: image build/block.elf build/appcheck build/operation-filesystem.elf build/test-filesystem.elf $(USER_OBJECTS)
	python3 tools/test_application.py

.PHONY: test-running-builds test-registration-versions registration-writer
## Paired | Installed tasks during replacement
test-running-builds: mvp-paired-image
	python3 -B tools/test_running_builds.py

registration-writer:
	$(MAKE) MVP_BUILD=paired GUEST=build/registration-writer mvp-binaries

## Paired | Registration, version compatibility and offline rollback
test-registration-versions: mvp-paired-image registration-writer
	python3 -B tools/test_registration_versions.py
	python3 -Bu tools/test_app_restore.py

.PHONY: test-compute
## Paired | Save and cancel during CPU-bound work
test-compute: mvp-paired-image
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 tools/test_compute.py

.PHONY: test-boot
## Paired | Startup, refusal and memory boundaries
test-boot: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 tools/test_profiles.py
	python3 tools/test_boot.py
	python3 -u tools/test_startup_memory.py

.PHONY: test-recovery
## Paired | Storage recovery beside an installed worker
test-recovery: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 tools/test_recovery.py
