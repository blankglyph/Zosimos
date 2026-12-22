#+build !freestanding
package loader

import "core:fmt"
import "core:testing"
import "core:time"
import "os:abi"

// Offsets of each table inside the fixture.
RSDP :: 0
XSDT :: 0x40
HPET :: 0x100
MCFG :: 0x200
FACP :: 0x300
APIC :: 0x400
LAST_CPU :: APIC+70 // The final MADT entry, 8 bytes.

// The loader follows these pointers for real. One descriptor covers `tables`
// exactly, so every range it can accept stays inside this struct.
Firmware :: struct #align(abi.PAGE) {
	tables: [17*abi.PAGE]u8, // One page beyond the 64 KiB table limit.
	descriptors: [12]u64, // Two entries, 48 bytes apart as in common firmware.
	config: [2]Config_Table,
	boot: abi.Boot,
}

Found :: struct { ecam, local_apic: u64, pm_timer, cpus: u32 }
VALID :: Found{0x12_3450_0000, 0xfee01000, 0x608, 2}

put :: proc(b: []u8, at: int, value: u64, width: int) {
	for i in 0..<width { b[at+i] = u8(value >> uint(8*i)) }
}
total :: proc(b: []u8) -> int {
	n := 0
	for x in b { n += int(x) }
	return n%256
}
// Table lengths here all fit in the low byte of the length field.
seal :: proc(b: []u8, table: int) {
	bytes := b[table:][:b[table+4]]
	bytes[9] = 0
	bytes[9] = u8((256-total(bytes))%256)
}
seal_all :: proc(b: []u8) {
	b[RSDP+8], b[RSDP+32] = 0, 0
	b[RSDP+8] = u8((256-total(b[RSDP:][:20]))%256)
	b[RSDP+32] = u8((256-total(b[RSDP:][:36]))%256)
	for table in ([?]int{XSDT, HPET, MCFG, FACP, APIC}) { seal(b, table) }
}

make_firmware :: proc(f: ^Firmware) -> []u8 {
	f^ = {}
	b := f.tables[:]
	base := u64(uintptr(&f.tables))
	header :: proc(b: []u8, at: int, name: string, length: u64) {
		copy(b[at:], name)
		put(b, at+4, length, 4)
	}
	copy(b[RSDP:], "RSD PTR ")
	b[RSDP+15] = 2
	put(b, RSDP+20, 36, 4)
	put(b, RSDP+24, base+XSDT, 8)
	header(b, XSDT, "XSDT", 36+4*8)
	for table, i in ([?]int{HPET, MCFG, FACP, APIC}) { put(b, XSDT+36+8*i, base+u64(table), 8) }
	header(b, HPET, "HPET", 56) // Unrelated, with a body no field may come from.
	for &x in b[HPET+36:HPET+56] { x = 0xff }
	header(b, MCFG, "MCFG", 60)
	put(b, MCFG+44, VALID.ecam, 8)
	b[MCFG+55] = 255
	header(b, FACP, "FACP", 80)
	put(b, FACP+76, u64(VALID.pm_timer), 4)
	header(b, APIC, "APIC", 78)
	put(b, APIC+36, VALID.local_apic, 4)
	entries := [?]u8{
		0, 8, 0, 0, 1, 0, 0, 0,
		0, 8, 1, 1, 2, 0, 0, 0, // Could be enabled later, but is not.
		2, 10, 0, 9, 9, 0, 0, 0, 13, 0, // Interrupt override. Its GSI sits where a CPU has flags.
		0, 8, 2, 2, 1, 0, 0, 0,
	}
	copy(b[APIC+44:], entries[:])
	seal_all(b)

	f.descriptors = {
		7, 0x100000, 0, 16, 0xf, max(u64),
		9, base, 0, 17, 0xf, max(u64),
	}
	f.config = {
		{{0xeb9d2d30, 0x2d88, 0x11d3, {0x9a, 0x16, 0, 0x90, 0x27, 0x3f, 0xc1, 0x4d}}, base+HPET}, // ACPI 1.0
		{{0x8868e871, 0xe4f1, 0x11d3, {0xbc, 0x22, 0, 0x80, 0xc7, 0x3c, 0x88, 0x81}}, base+RSDP},
	}
	f.boot = {memory_map=u64(uintptr(&f.descriptors)), map_size=96, stride=48}
	return b
}

found :: proc(boot: abi.Boot) -> Found {
	return {boot.ecam, boot.local_apic, boot.pm_timer, boot.cpus}
}
// One attempt on a fresh record.
discover :: proc(f: ^Firmware) -> Found {
	system := System_Table{count=len(f.config), tables=&f.config[0]}
	boot := f.boot
	platform(&system, &boot)
	return found(boot)
}

// efi_main passes one record to every attempt. Fill the fields that platform
// must not touch and keep only the map live.
make_record :: proc(f: ^Firmware) -> (boot: abi.Boot) {
	bytes := ([^]u8)(&boot)[:size_of(boot)]
	for &b, i in bytes { b = u8(i%251)+1 }
	boot.memory_map, boot.map_size, boot.stride = f.boot.memory_map, f.boot.map_size, f.boot.stride
	boot.ecam, boot.local_apic, boot.pm_timer, boot.cpus = 0, 0, 0, 0
	return
}
attempt :: proc(t: ^testing.T, system: ^System_Table, boot: ^abi.Boot, want: Found, what: string, loc := #caller_location) {
	before := boot^
	platform(system, boot)
	got := found(boot^)
	testing.expectf(t, got == want, "%s: %v, expected %v", what, got, want, loc=loc)
	before.ecam, before.local_apic, before.pm_timer, before.cpus = got.ecam, got.local_apic, got.pm_timer, got.cpus
	testing.expectf(t, before == boot^, "%s: another handoff field changed", what, loc=loc)
}

@(test)
acpi_reads_valid_tables :: proc(t: ^testing.T) {
	f: Firmware
	make_firmware(&f)
	testing.expect_value(t, discover(&f), VALID)
}

@(test)
acpi_checks_each_checksum_alone :: proc(t: ^testing.T) {
	f: Firmware
	b := make_firmware(&f)
	// The extended checksum also covers the first one. Offset the change.
	b[RSDP+8] += 1
	b[RSDP+32] -= 1
	testing.expect(t, total(b[RSDP:][:20]) == 1 && total(b[RSDP:][:36]) == 0)
	testing.expect_value(t, discover(&f), Found{})
	b = make_firmware(&f)
	b[RSDP+32] += 1
	testing.expect(t, total(b[RSDP:][:20]) == 0 && total(b[RSDP:][:36]) == 1)
	testing.expect_value(t, discover(&f), Found{})

	// A bad child loses only its own fields. The XSDT holds just addresses.
	no_ecam, no_timer, no_apic := VALID, VALID, VALID
	no_ecam.ecam, no_timer.pm_timer = 0, 0
	no_apic.local_apic, no_apic.cpus = 0, 0
	Case :: struct { table: int, want: Found }
	for c in ([?]Case{{XSDT, {}}, {HPET, VALID}, {MCFG, no_ecam}, {FACP, no_timer}, {APIC, no_apic}}) {
		b = make_firmware(&f)
		b[c.table+9] += 1
		testing.expect_value(t, discover(&f), c.want)
	}
}

@(test)
acpi_rejects_unusable_fields_with_valid_checksums :: proc(t: ^testing.T) {
	no_ecam, no_timer := VALID, VALID
	no_ecam.ecam, no_timer.pm_timer = 0, 0
	Case :: struct { at, width: int, value: u64, want: Found }
	cases := [?]Case{
		{RSDP+7, 1, 'X', {}}, // Signature
		{RSDP+20, 4, 40, {}}, // Length
		{XSDT+4, 4, 67, {}}, // Partial last entry
		{MCFG+52, 2, 1, no_ecam}, // Another segment
		{MCFG+54, 1, 1, no_ecam}, // Does not start at bus 0
		{FACP+76, 4, 0x10000, no_timer}, // Beyond I/O space
	}
	f: Firmware
	for c, i in cases {
		b := make_firmware(&f)
		put(b, c.at, c.value, c.width)
		seal_all(b)
		got := discover(&f)
		testing.expectf(t, got == c.want, "case %v: %v", i, got)
	}
	make_firmware(&f)
	f.config[1].id.a += 1 // Good tables under an unknown identifier
	testing.expect_value(t, discover(&f), Found{})
}

@(test)
acpi_rejects_malformed_processor_entries :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5*time.Second) // A zero length must not loop.
	Case :: struct { length: u8, table_length: u64 }
	cases := [?]Case{
		{0, 78},
		{1, 78}, // Shorter than its own header
		{9, 78}, // One byte past the table
		{8, 77}, // The table ends inside the entry
		{8, 71}, // Only the type byte fits
	}
	f: Firmware
	for c, i in cases {
		b := make_firmware(&f)
		b[LAST_CPU+1] = c.length
		put(b, APIC+4, c.table_length, 4)
		seal_all(b)
		got := discover(&f)
		// The first processor is valid and enabled. It must not be counted.
		testing.expectf(t, got.local_apic == 0 && got.cpus == 0, "case %v: %v", i, got)
		testing.expectf(t, got.ecam == VALID.ecam && got.pm_timer == VALID.pm_timer, "case %v: %v", i, got)
	}
}

@(test)
acpi_retry_forgets_the_previous_map :: proc(t: ^testing.T) {
	Change :: enum { Descriptor_Gone, Descriptor_Reused, Root_Checksum, List_Checksum, Unknown_Table, No_Tables, Null_Tables }
	f: Firmware
	for change in Change {
		b := make_firmware(&f)
		system := System_Table{count=len(f.config), tables=&f.config[0]}
		boot := make_record(&f)
		attempt(t, &system, &boot, VALID, "first attempt")
		switch change {
		case .Descriptor_Gone: boot.map_size = boot.stride // Only the unrelated first descriptor is left.
		case .Descriptor_Reused: f.descriptors[6] = 7
		case .Root_Checksum: b[RSDP+32] += 1
		case .List_Checksum: b[XSDT+9] += 1
		case .Unknown_Table: f.config[1].id.a += 1
		case .No_Tables: system.count = 0
		case .Null_Tables: system.tables = nil // Returns before looking for a table.
		}
		attempt(t, &system, &boot, {}, fmt.tprint(change))
	}
}

@(test)
acpi_retry_replaces_each_table_alone :: proc(t: ^testing.T) {
	// Every table moves on to a new value, so a kept one cannot pass for a fresh one.
	NEXT :: Found{0x56_7890_0000, 0xfee02000, 0x708, 3}
	no_ecam, no_timer, no_apic := NEXT, NEXT, NEXT
	no_ecam.ecam, no_timer.pm_timer = 0, 0
	no_apic.local_apic, no_apic.cpus = 0, 0
	Case :: struct { name: string, table: int, want: Found }
	f: Firmware
	for c in ([?]Case{{"MCFG", MCFG, no_ecam}, {"FACP", FACP, no_timer}, {"APIC", APIC, no_apic}}) {
		b := make_firmware(&f)
		system := System_Table{count=len(f.config), tables=&f.config[0]}
		boot := make_record(&f)
		attempt(t, &system, &boot, VALID, c.name)
		put(b, MCFG+44, NEXT.ecam, 8)
		put(b, FACP+76, u64(NEXT.pm_timer), 4)
		put(b, APIC+36, NEXT.local_apic, 4)
		b[APIC+56] = 1 // Enable the second processor.
		seal_all(b)
		b[c.table+9] += 1
		attempt(t, &system, &boot, c.want, c.name)
		b[c.table+9] -= 1
		attempt(t, &system, &boot, NEXT, c.name)
	}
}

@(test)
acpi_retry_discards_a_partial_processor_count :: proc(t: ^testing.T) {
	testing.set_fail_timeout(t, 5*time.Second)
	f: Firmware
	b := make_firmware(&f)
	system := System_Table{count=len(f.config), tables=&f.config[0]}
	boot := make_record(&f)
	no_apic := VALID
	no_apic.local_apic, no_apic.cpus = 0, 0
	for _ in 0..<2 {
		attempt(t, &system, &boot, VALID, "valid")
		attempt(t, &system, &boot, VALID, "valid again") // The count must not grow.
		b[LAST_CPU+1] = 0
		seal(b, APIC)
		attempt(t, &system, &boot, no_apic, "malformed")
		b[LAST_CPU+1] = 8
		seal(b, APIC)
	}
	attempt(t, &system, &boot, VALID, "recovered")
}

@(test)
acpi_regions_bound_every_read :: proc(t: ^testing.T) {
	f: Firmware
	make_firmware(&f)
	base, size := u64(uintptr(&f.tables)), u64(len(f.tables))
	Range :: struct { address, size: u64 }
	for r in ([?]Range{{base, 1}, {base, 65536}, {base+size-65536, 65536}, {base+size-1, 1}}) {
		got := region(&f.boot, r.address, r.size)
		testing.expectf(t, u64(uintptr(raw_data(got))) == r.address && u64(len(got)) == r.size, "%v", r)
	}
	rejected := [?]Range{
		{base-1, 1}, {base-1, 2}, {base+size-1, 2}, {base+size, 1},
		{base, 0}, {base, 65537}, {0, 1}, {max(u64), 1}, {max(u64)-1, 3},
	}
	for r in rejected { testing.expectf(t, region(&f.boot, r.address, r.size) == nil, "%v", r) }
}

@(test)
acpi_accepts_only_firmware_memory_descriptors :: proc(t: ^testing.T) {
	f: Firmware
	Kind :: struct { word: u64, want: Found }
	kinds := [?]Kind{
		{4, VALID}, {9, VALID}, {10, VALID},
		{0, {}}, {3, {}}, {7, {}}, {11, {}},
		{0xa5a5a5a5_00000009, VALID}, // Padding follows the 32-bit type.
		{0xa5a5a5a5_00000007, {}}, {0x00000009_00000007, {}},
	}
	for k in kinds {
		make_firmware(&f)
		f.descriptors[6] = k.word
		got := discover(&f)
		testing.expectf(t, got == k.want, "type word %x: %v", k.word, got)
	}

	make_firmware(&f)
	f.boot.map_size = 87 // One byte short of the second descriptor's prefix.
	testing.expect_value(t, discover(&f), Found{})
	// Move the good descriptor first, where any stride would find it.
	for stride in ([?]u64{40, 39}) {
		make_firmware(&f)
		for i in 0..<5 { f.descriptors[i] = f.descriptors[6+i] }
		f.boot.stride, f.boot.map_size = stride, 40
		testing.expect_value(t, discover(&f), VALID if stride == 40 else Found{})
	}
}
