# A local application never enters PROGRAMS or the boot archive.
APP ?= examples/greet
PACKAGE ?= build/$(notdir $(APP)).pkg

build/appcheck: $(wildcard tools/appcheck/*.odin shared/sha256/*.odin shared/application/*.odin shared/protocol/*.odin shared/catalog/*.odin shared/storage/*.odin) $(CORE) | build
	$(ODIN) build tools/appcheck -collection:os=shared -out:$@

.PHONY: local-app test-local-app
local-app: export APP_COMPILER := $(ODIN) build
local-app: export APP_FLAGS := $(filter-out -debug,$(ELF)) -source-code-locations:filename
local-app: export APP_LINK := $(LINK_ELF) -s -T arch/x86_64/user.ld $(USER_OBJECTS)
local-app: build/appcheck $(USER_OBJECTS)
	python3 tools/application.py "$(APP)" "$(PACKAGE)"

test-local-app: image build/block.elf build/appcheck build/operation-filesystem.elf build/test-filesystem.elf $(USER_OBJECTS)
	python3 tools/test_application.py

.PHONY: test-running-builds test-registration-versions registration-writer
test-running-builds: mvp-paired-image
	python3 -B tools/test_running_builds.py

registration-writer:
	$(MAKE) MVP_BUILD=paired GUEST=build/registration-writer mvp-binaries

test-registration-versions: mvp-paired-image registration-writer
	python3 -B tools/test_registration_versions.py

.PHONY: test-compute
test-compute: mvp-paired-image
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 tools/test_compute.py

.PHONY: test-boot
test-boot: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 tools/test_profiles.py
	python3 tools/test_boot.py
	python3 -u tools/test_startup_memory.py

.PHONY: test-recovery
test-recovery: mvp-paired-image
	$(ODIN) check tools/boot_layout -no-entry-point -collection:os=shared -define:GPU_GRID=true
	$(MAKE) local-app APP=examples/compute PACKAGE=build/compute.pkg
	python3 tools/test_recovery.py
