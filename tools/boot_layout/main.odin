// Guard the QEMU debugger's offsets without adding metadata to the kit.
package boot_layout

import "os:abi"
import k "../../kernel"
import d "../../user/display"

#assert(offset_of(abi.Boot, ecam) == 736 && offset_of(abi.Boot, version) == 8)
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
#assert(size_of(k.Device) == 120 && offset_of(k.Device, info) == 16)
#assert(offset_of(k.Device, irq_reg) == 92 && offset_of(k.Device, pending) == 100)
#assert(offset_of(abi.Device_Info, dma) == 256 && offset_of(abi.GPU_Info, ranges) == 344)
#assert(abi.DEVICE_DMA == 0x48010000 && k.GPU_INDEX == 4)
#assert(offset_of(d.Gpu_Queue, doorbell) == 0 && offset_of(d.Gpu_Queue, sequence) == 8)
#assert(int(k.State.Exited) == 8 && offset_of(k.Device, active) == 88)
#assert(abi.GPU_SLOT == 8 && abi.KEYBOARD_SLOT == 9 && abi.POINTER_SLOT == 11)
#assert(abi.SYS_EXIT == 1 && abi.SYS_MONOTONIC_NS == 32 && d.TRANSFER_2D == 0x105)

// Storage recovery schedules in test_recovery.py.
import fs "os:storage"
import "os:protocol"

#assert(int(k.State.Receiving) == 3 && int(k.Kind.Request) == 8)
#assert(offset_of(k.Task, caller) == 2280 && offset_of(k.Task, caps) == 736)
#assert(size_of(k.Cap) == 40 && offset_of(k.Cap, kind) == 0)
#assert(abi.SYS_SUBMIT == 38 && abi.REPLY_VALUE == 1 && abi.BUSY == -3 && abi.ABANDONED == -11)
#assert(abi.STARTUP+offset_of(abi.Startup, data)+fs.PROVIDER_ATTEMPT == 0x401ff237)
#assert(protocol.DRAFT_ADMIN == 0x44520002 && int(protocol.Draft_Action.Proof) == 5)
#assert(size_of(protocol.Draft_Header) == 10 && offset_of(abi.Message, bytes) == 16)
#assert(int(fs.Action.Write) == 11 && int(fs.Action.Commit) == 12)
#assert(int(fs.Action.Begin_Save) == 43 && int(fs.Action.Recover_Save) == 44)
#assert(fs.BLOCK == 0x424c4b && fs.VERSION == 11)

#assert(offset_of(k.PCI_Function, address) == 8 && offset_of(k.Cap, target) == 16)
#assert(int(k.State.Ready) == 2)
#assert(offset_of(abi.Boot, origin)+offset_of(abi.Boot_Origin, status) == 788)
#assert(abi.SYS_ATTACH == 28)
#assert(offset_of(k.Device, active) == 88 && offset_of(k.Device, lifetime) == 8)

// Paired repaint under pressure.
#assert(abi.BUFFER_SUBMIT == 0x425506 && abi.BUFFER_READ == 0x425503)
#assert(protocol.FRONT_PAGES == 333 && abi.LEAF_PAGES == 512)

// Walk the ordinary guest's own page tables during the held display read.
#assert(offset_of(k.Task, space) == 688 && offset_of(k.Space, root) == 0)
#assert(offset_of(k.Space, user_pd) == 16 && offset_of(k.Space, reservation) == 32)
#assert(size_of(k.Reservation) == 32 && offset_of(k.Reservation, held) == 16)
#assert(abi.LAUNCH_FRAMES == 22 && abi.PRIVATE_BASE == 0x40400000 && abi.PRIVATE_MAX_PAGES == 1024)
#assert(size_of(k.Memory_Object) == 840 && offset_of(k.Object_Store, objects) == 8)
#assert(offset_of(k.Memory_Object, first_pd) == 24 && offset_of(k.Memory_Object, mappings) == 72)
#assert(k.OBJECT_SLOTS == 12 && offset_of(k.Memory_Object, leaves) == 40)
when abi.BULK {
	#assert(offset_of(k.Buffer_Loan, writer) == 0 && size_of(k.Object_Mapping) == 24)
	#assert(offset_of(k.Object_Mapping, id) == 8 && offset_of(k.Object_Mapping, write) == 16)
	#assert(size_of(k.Buffer_Loan) == 96 && offset_of(k.Buffer_Loan, reader) == 32)
	#assert(offset_of(k.Buffer_Loan, reader_credit) == 48 && offset_of(k.Buffer_Loan, orphan) == 56)
	#assert(offset_of(k.Buffer_Loan, request) == 24 && offset_of(k.Request, message) == 40)
	#assert(size_of(protocol.Window_Submit) == 70 && protocol.CLIENT_PAGES == 405)
}
#assert(abi.USER_BASE == 0x40000000 && abi.DIRECT_BASE == 0xffff800000000000)
#assert(abi.KERNEL_BASE == 0x4000000 && abi.PAGE == 4096)
#assert(size_of(abi.Physical_Range) == 24 && offset_of(abi.Physical_Map, count) == 24576)

import hw "os:drivers"
#assert(offset_of(hw.Selection, builds) == 16 && size_of(hw.Build) == 4)
#assert(offset_of(hw.Selection, keyboard_modes) == 48 && abi.PAIRED_MODE_OFFSET == 4056)
#assert(int(k.State.Exited) == 8 && offset_of(k.Task, space)+offset_of(k.Space, leaves) == 712)
#assert(offset_of(k.Device, base) == 32 && offset_of(k.Device, irq_base) == 64)
#assert(size_of(k.Paired_Hold) == 32 && offset_of(k.Paired_Hold, disk) == 8)
#assert(k.PAIR_KEY_MIN == 11 && k.PAIR_DISK_MIN == 11 && abi.STACK_PAGES == 16)
#assert(abi.PCI_OFFER_OFFSET == 4072)
#assert(offset_of(abi.Boot, map_size) == 24 && int(k.State.Watching) == 7)
#assert(offset_of(abi.Device_Info, bytes) == 328 && abi.DEVICE_BASE == 0x48000000)

// Private growth accounting and the stopped-guest translation walk.
#assert(offset_of(k.Task,space)+offset_of(k.Space,directory) == 696)
#assert(size_of(k.Growth_Owner) == 24 && offset_of(k.Growth_Owner,book) == 16)
#assert(offset_of(k.Growth,owner) == 8 && offset_of(k.Growth,regions) == 48)
#assert(offset_of(k.Growth,work)+offset_of(k.Growth_Work,held) == 2032)
#assert(offset_of(k.Growth,steps) == 2080 && offset_of(k.Growth,longest_ns) == 2088)
#assert(offset_of(k.Growth,prepare_ns) == 2096 && offset_of(k.Growth,remove_ns) == 2104)

// Interactive progress schedule. Six inert completions represent the
// previous ordinary borrowing limit on a disposable paired guest.
#assert(size_of(k.Request) == 584 && offset_of(k.Request,result) == 568)
#assert(int(abi.Request_Kind.Replied) == 1 && abi.CANCELLED == -12)
#assert(offset_of(protocol.Window_Submit,proposal) == 26)
