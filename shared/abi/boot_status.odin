package abi

// Private to the trusted paired Q35 image and its launcher. The debug
// port carries only these bytes, never guest text or a host command.
// Admitted takes both driver controls. A positive Display or Keyboard
// result leaves the refusal report available after init rolls back.
// Release_Disk and Keep_Disk are init selectors only. The kernel emits the
// distinct Nibbles tags so a raw-byte launcher cannot act on a partial frame.
// Release_Answer only reads the launcher's reply and is never sent. Shutdown and
// Restart come from the kernel itself in the step that ends the VM. Nothing else
// can send them, so the launcher can tell a deliberate end from any other.
BOOT_STATUS :: 0x425301
Boot_Stage :: enum u8 {
	Loader = 0xb0,
	No_NX,
	Load_Failed,
	Kernel,
	Clock,
	Wakeup,
	Init,
	Display,
	Display_Deadline,
	Keyboard,
	Admitted,
	Essential_Exit,
	CPU,
	Interactive,
	Display_Lost,
	Keyboard_Lost,
	Desktop_Stopped,
	Recovery_Set,
	No_Set,
	Storage_Offline,
	Coordinator_Stopped,
	Missing_ECAM,
	Root_Mismatch,
	Memory_Layout,
	Selection_Unavailable,
	Disk_Absent,
	Disk_Ambiguous,
	Origin_Unverified,
	Issuer_Unavailable,
	Storage_Memory,
	Startup_Memory,
	Disk_Unrecognized,
	Release_Disk,
	Release_Answer,
	Keep_Disk,
	Shutdown,
	Restart,
	// Kernel only. The one output has retired after a confirmed prompt.
	Output_Stopped,
	Kernel_Panic,
	Kernel_Exception,
	Release_Nibbles,
	Keep_Nibbles,
}
#assert(u8(Boot_Stage.Output_Stopped) == 0xd5)
#assert(u8(Boot_Stage.Keep_Nibbles) == 0xd9)
