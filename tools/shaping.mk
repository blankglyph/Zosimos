# Opt-in experiment. Ordinary builds need neither HarfBuzz nor host fonts.
HB := harfbuzz-15.2.0
HB_SHA256 := e2ec49090744383cdbe7df808c1cedaafba06a97be8dc4211fe546ba585f12cb
HB_CFLAGS := -Oz -fno-stack-protector -fno-unwind-tables -fno-asynchronous-unwind-tables -fno-pic -fno-pie \
             -mno-red-zone -ffunction-sections -fdata-sections -DHB_TINY -DHB_CUSTOM_MALLOC
NOTO_DIR ?= /usr/share/fonts/noto
NOTO_LICENSE ?= /usr/share/licenses/noto-fonts-ttf/LICENSE

build/$(HB).tar.xz: | build
	curl -fsSL https://github.com/harfbuzz/harfbuzz/releases/download/15.2.0/$(HB).tar.xz -o $@.part
	mv $@.part $@

build/$(HB)/.verified: build/$(HB).tar.xz tools/shaping.mk
	echo "$(HB_SHA256)  $<" | sha256sum -c -
	tar -xJf $< -C build $(HB)/src $(HB)/COPYING
	touch $@

build/hb-engine.o: build/$(HB)/.verified
	clang++ $(HB_CFLAGS) -fno-builtin -fno-exceptions -fno-rtti -fno-threadsafe-statics -fno-use-cxa-atexit \
	    -std=c++17 -c build/$(HB)/src/harfbuzz.cc -o $@

build/hb-bridge.o: user/harfbuzz/bridge.c build/$(HB)/.verified
	clang $(HB_CFLAGS) -ffreestanding -Ibuild/$(HB)/src -c $< -o $@

build/hb-runtime.o: user/harfbuzz/runtime.c tools/shaping.mk | build
	clang $(HB_CFLAGS) -ffreestanding -msse4.1 -c $< -o $@

build/shaping-notices.txt: build/$(HB)/.verified $(NOTO_LICENSE)
	cat build/$(HB)/COPYING $(NOTO_LICENSE) > $@

build/font-masks: tools/font_masks.c tools/shaping.mk | build
	cc -std=c11 -O2 $< $$(pkg-config --cflags --libs freetype2) -o $@

build/grid.ttf: $(NOTO_DIR)/NotoSansMono-Regular.ttf
build/flow.ttf: $(NOTO_DIR)/NotoSans-Regular.ttf
build/arab.ttf: $(NOTO_DIR)/NotoSansArabic-Regular.ttf
build/indic.ttf: $(NOTO_DIR)/NotoSansDevanagari-Regular.ttf
build/grid.ttf build/flow.ttf: CHARS := 0020-007e,00e9,0301
build/arab.ttf: CHARS := 0633,0644,0627,0645
build/indic.ttf: CHARS := 0915,094d,0937,093f
FACES := grid flow arab indic
SUBSETS := $(addprefix build/,$(addsuffix .ttf,$(FACES)))
$(SUBSETS): tools/shaping.mk | build
	hb-subset $(filter %.ttf,$^) --unicodes=$(CHARS) --no-hinting -o $@

build/%.mask: build/%.ttf build/font-masks
	build/font-masks $< $(if $(filter grid,$*),20,16) > $@.tmp
	mv $@.tmp $@

HB_OBJECTS := build/hb-engine.o build/hb-bridge.o build/hb-runtime.o
build/shaped-reader.elf: $(READER) $(SUBSETS:.ttf=.mask) $(HB_OBJECTS) tools/shaping.mk
	$(ODIN) build user/compositor $(READER_FLAGS) -define:SHAPING_DEMO=true -out:build/shaped-reader.o
	$(LINK_USER) --gc-sections $(HB_OBJECTS)

build/shaped-terminal.img: $(TERMINAL_IMAGE) build/shaped-reader.elf build/shaping-notices.txt
	python3 tools/terminal_image.py --shaping

.PHONY: test-terminal-shaping
## Q35 | Optional HarfBuzz and font fixtures
test-terminal-shaping: build/shaped-terminal.img
	python3 tools/test_terminal_shaping.py
