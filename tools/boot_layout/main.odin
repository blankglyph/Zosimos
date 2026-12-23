// Guard the QEMU debugger's offsets without adding metadata to the kit.
package boot_layout

import "os:abi"
import k "../../kernel"
import d "../../user/display"

#assert(abi.GPU_GRID && offset_of(abi.Boot, pm_timer) == 744)
#assert(abi.STARTUP+offset_of(abi.Startup, label) == 0x401ff020)
#assert(abi.BUFFER == 0x401fe000 && offset_of(abi.Message, op) == 0 && offset_of(abi.Message, length) == 8)
#assert(abi.BUFFER+abi.WAIT_RESULT_OFFSET == 0x401feeb8)
#assert(abi.BUFFER+abi.REQUEST_RESULT_OFFSET == 0x401feea8)
#assert(abi.BUFFER+abi.HANDLES_OFFSET == 0x401feed0)
#assert(size_of(k.Task) == 3424 && offset_of(k.Task, state) == 728)
#assert(offset_of(k.Task, generations) == 2016 && abi.HANDLE_COUNT == 32)
#assert(int(k.State.Sleeping) == 6 && int(k.State.Watching) == 7)
#assert(size_of(k.Reservation) == 32 && offset_of(k.Reservation, key) == 0)
#assert(offset_of(k.Reservation, slot) == 24)
#assert(offset_of(k.Task, events)+offset_of(k.Events, due_ns) == 3408)
#assert(offset_of(k.Frame, rax) == 112 && offset_of(k.Frame, vector) == 120)
#assert(offset_of(k.Frame, rip) == 136)
#assert(offset_of(k.Frame, rsi) == 72 && offset_of(k.Frame, rdi) == 80)
#assert(offset_of(k.Frame, rdx) == 88 && offset_of(k.Frame, rcx) == 96)
#assert(offset_of(k.Task, frame) == 512 && offset_of(k.Frame, cs) == 144)
#assert(offset_of(k.Task, frame)+offset_of(k.Frame, vector) == 632)
#assert(offset_of(k.Task, label) == 3088 && offset_of(k.Task, preemptions) == 3064)
#assert(size_of(k.PCI_Claim) == 304 && offset_of(k.PCI_Claim, slots) == 8)
#assert(size_of(k.PCI_Member) == 24 && offset_of(k.PCI_Member, driver) == 8 && offset_of(k.PCI_Member, quarantined) == 16)
#assert(size_of(k.Device) == 104 && offset_of(k.Device, info) == 16)
#assert(offset_of(k.Device, irq_reg) == 92 && offset_of(k.Device, pending) == 100)
#assert(offset_of(abi.Device_Info, dma) == 256 && offset_of(abi.GPU_Info, ranges) == 344)
#assert(abi.DEVICE_DMA == 0x48010000 && k.GPU_INDEX == 4)
#assert(offset_of(d.Gpu_Queue, doorbell) == 0 && offset_of(d.Gpu_Queue, sequence) == 8)
