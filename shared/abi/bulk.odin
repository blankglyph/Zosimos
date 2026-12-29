package abi

// Private to the paired grid. One CPU-only object per authorized sender.
// The CALL flag offers that object for the lifetime of this value call.
BULK :: GPU_GRID && #config(BULK, true)
// (child, pages, 0) reserves a ticket. Repeat with that ticket until
// the result is 0 or an error other than WOULD_BLOCK. Abort to cancel.
BUFFER_INIT   :: 0x425507
BUFFER_SELF   :: 0x425502
BUFFER_READ   :: 0x425503
CALL_BUFFER   :: 0x425504
// Like SUBMIT for a value reply, with one exclusive object frozen
// before delivery. The request's reply releases the read loan.
BUFFER_SUBMIT :: 0x425506

// Private to the measurement image and its bitmap reader.
PRESENT_TRACE :: BULK && #config(PRESENT_TRACE, false)
when PRESENT_TRACE { TRACE_FRAME :: 0x425505 }

// Init alone can prepare private RAM for an inert child in bounded
// steps. This ticket never enters the sender store or grants a loan.
PRIVATE_INIT :: 0x425508
