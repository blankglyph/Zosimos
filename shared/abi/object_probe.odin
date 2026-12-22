package abi

// Private to the paired Q35 test images. No application ABI numbers.
OBJECT_TEST :: #config(OBJECT_TEST, false)
when OBJECT_TEST {
	// Same ticket protocol as BUFFER_INIT. Only a finished ticket can map.
	PROBE_CREATE :: 0x4f4201
	PROBE_MAP :: 0x4f4202
	PROBE_WITHDRAW :: 0x4f4203
	PROBE_DESTROY :: 0x4f4204
	PROBE_DONE :: 0x4f4205
	PROBE_CANCEL :: 0x4f4206
	PROBE_BASE :: 0x4100_0000
	PROBE_SLOTS :: 12
	PROBE_STRIDE :: 8<<20
}
