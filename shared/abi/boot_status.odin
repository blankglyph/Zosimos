package abi

// Private to the trusted paired Q35 image and its launcher. The debug
// port carries only these bytes, never guest text or a host command.
// Admitted takes both driver controls. A positive Display or Keyboard
// result leaves the refusal report available after init rolls back.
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
}
