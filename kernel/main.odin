package kernel

import "os:abi"

foreign {
	port_in :: proc "c" (port: u16) -> u8 ---
	port_out :: proc "c" (port: u16, data: u8) ---
	halt :: proc "c" () -> ! ---
}

log :: proc "contextless" (s: string) {
	for c in transmute([]u8)s {
		// A missing or stalled diagnostic UART must not block early boot.
		for attempts := 0; port_in(0x3fd)&0x20 == 0; attempts += 1 {
			if attempts >= 65535 { return }
		}
		port_out(0x3f8, c)
	}
}

log_number :: proc "contextless" (value: u32) {
	digits: [10]u8
	i, n := len(digits), value
	for {
		i -= 1
		digits[i] = '0' + u8(n%10)
		n /= 10
		if n == 0 { break }
	}
	log(string(digits[i:]))
}

log_display :: proc "contextless" (fb: abi.Framebuffer) {
	if fb == {} {
		log("Zosimos kernel: no linear framebuffer\r\n")
		return
	}
	log("Zosimos kernel: framebuffer ")
	log_number(fb.width)
	log("x")
	log_number(fb.height)
	log(" stride ")
	log_number(fb.stride)
	log(" RGBX\r\n" if fb.format == abi.RGBX else " BGRX\r\n")
}

panic_kernel :: proc "contextless" (s: string) -> ! {
	log("PANIC: ")
	log(s)
	log("\r\n")
	halt()
}

valid_handoff :: proc "contextless" (boot: ^abi.Boot) -> bool {
	return boot.magic == abi.MAGIC && boot.version == abi.BOOT_VERSION &&
	       (boot.display == {} || abi.valid_framebuffer(boot.display))
}

@(export=ODIN_OS == .Freestanding)
kernel_main :: proc "c" (boot: ^abi.Boot) -> ! {
	paired_status(.Kernel)
	log("Zosimos kernel: firmware exited\r\n")
	setup_cpu()
	if !valid_handoff(boot) { paired_status(.Memory_Layout); panic_kernel("bad handoff") }
	when abi.OFFLINE_KIT {
		if boot.ecam == 0 {
			paired_status(.Missing_ECAM)
			panic_kernel("no complete PCI configuration aperture")
		}
		paired_ecam = boot.ecam
		if !paired_root(paired_ecam,pci_read) {
			paired_status(.Root_Mismatch)
			panic_kernel("PCI root disagrees with firmware")
		}
	}
	memory_init(boot)
	boot_display = boot.display
	log_display(boot.display)
	discover_pci()
	init_timer()
	local_timer(boot)
	when abi.GPU_GRID {
		if ticks_per_slice == 0 {
			paired_status(.Clock)
			panic_kernel("paired clock calibration failed")
		}
		if !boot_timer_interrupt() {
			paired_status(.Wakeup)
			panic_kernel("paired timer wakeup failed")
		}
		paired_status(.Init)
	}
	when abi.OFFLINE_KIT { notice_setup() }
	bootstrap(boot)
	log("Zosimos kernel: starting init\r\n")
	dispatch(false)
}
