package loader

import "os:abi"

Config_Table :: struct { id: Guid, address: u64 }

// Read firmware data only while the firmware mapping is still active.
// Keep just the fields needed by the Q35 profile across ExitBootServices.
region :: proc "contextless" (boot:^abi.Boot, address, size:u64) -> []u8 {
	if boot.stride < 40 || size > 65536 || size == 0 || address == 0 || address > max(u64)-size { return nil }
	for at: u64 = 0; at+40 <= boot.map_size; at += boot.stride {
		d := cast(^[5]u64)uintptr(boot.memory_map+at)
		kind := u32(d[0])
		if kind != 9 && kind != 10 && kind != 4 { continue }
		if d[1] <= address && (address+size-1-d[1])/4096 < d[3] {
			return (cast([^]u8)uintptr(address))[:size]
		}
	}
	return nil
}

read_le :: proc "contextless" (b:[]u8, pos, width:int) -> u64 {
	if pos+width > len(b) { return 0 }
	v: u64
	for i in 0..<width { v |= u64(b[pos+i])<<uint(8*i) }
	return v
}
valid_sum :: proc "contextless" (bytes:[]u8) -> bool {
	sum: u8
	for b in bytes { sum += b }
	return sum == 0 && len(bytes) != 0
}
sdt :: proc "contextless" (boot:^abi.Boot, address:u64) -> []u8 {
	header := region(boot, address, 36)
	n := read_le(header, 4, 4)
	if n < 36 { return nil }
	bytes := region(boot, address, n)
	if !valid_sum(bytes) { return nil }
	return bytes
}
platform :: proc "contextless" (system: ^System_Table, boot: ^abi.Boot) {
	// A stale map key repeats this on the same record. Report only what the
	// current map and tables support, including when nothing is found.
	boot.ecam, boot.local_apic, boot.pm_timer, boot.cpus = 0, 0, 0, 0
	acpi2 := Guid{0x8868e871, 0xe4f1, 0x11d3, {0xbc, 0x22, 0, 0x80, 0xc7, 0x3c, 0x88, 0x81}}
	if system.count > 4096 || system.tables == nil { return }
	for cfg in system.tables[:system.count] {
		if cfg.id != acpi2 { continue }
		rsdp := region(boot, cfg.address, 36)
		if len(rsdp) != 36 || string(rsdp[:8]) != "RSD PTR " || !valid_sum(rsdp[:20]) ||
		   read_le(rsdp, 20, 4) != 36 || !valid_sum(rsdp) { continue }
		xsdt := sdt(boot, read_le(rsdp, 24, 8))
		if len(xsdt) < 36 || string(xsdt[:4]) != "XSDT" || (len(xsdt)-36)%8 != 0 { continue }
		seen_mcfg := false
		for at := 36; at < len(xsdt); at += 8 {
			b := sdt(boot, read_le(xsdt, at, 8))
			if len(b) < 44 { continue }
			switch string(b[:4]) {
			case "MCFG":
				when abi.OFFLINE_KIT {
					// Only the single, complete segment-zero Q35 aperture.
					duplicate := seen_mcfg
					seen_mcfg = true
					boot.ecam = 0
					if duplicate || len(b) != 60 || b[55] != 255 || read_le(b, 44, 8)&0xfffffff != 0 { continue }
				}
				if len(b) >= 60 && b[54] == 0 && read_le(b, 52, 2) == 0 { boot.ecam = read_le(b, 44, 8) }
			case "FACP":
				timer := read_le(b, 76, 4)
				if timer > 0 && timer < 65536 { boot.pm_timer = u32(timer) }
			case "APIC":
				boot.local_apic = read_le(b, 36, 4)
				cpus: u32
				for p := 44; p < len(b); {
					if p+2 > len(b) || b[p+1] < 2 || p+int(b[p+1]) > len(b) {
						boot.local_apic, cpus = 0, 0
						break
					}
					if b[p] == 0 && b[p+1] >= 8 && b[p+4]&1 != 0 { cpus += 1 }
					p += int(b[p+1])
				}
				boot.cpus += cpus
			}
		}
		return
	}
}
