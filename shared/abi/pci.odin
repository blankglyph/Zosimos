package abi

// A name inside this boot's inventory. It conveys no authority and must
// never be retained across boots. Zero means there is no observation.
PCI_Lifetime :: distinct u64
PCI_Observation :: struct {
	lifetime: PCI_Lifetime,
	id, class_revision: u32,
}

// Independently versioned kernel-to-init payload. The paired image uses
// role indices even when the physical address changes. Only slot zero
// describes the excluded boot controller and conveys no grant.
PCI_VIEW_VERSION :: 4
// Private driver operation v1. No operands, target selector or reset
// authority. Check the caller's existing local Virtio recovery boundary.
PCI_CHECK_LOCAL_RESET :: 0x504301
PCI_View :: struct {
	version: u64,
	slots: [POINTER_SLOT+1]PCI_Observation,
	origin: Boot_Origin,
	boot_address: u32, // Paired slot zero describes the excluded boot transport.
}

// Only this projection goes to the isolated one-shot matcher.
PCI_Sample :: struct {
	version: u64,
	observation: PCI_Observation,
}
#assert(size_of(PCI_View) <= size_of(Payload))
#assert(size_of(PCI_Sample) <= size_of(Payload))
#assert(offset_of(Startup, data) % align_of(PCI_View) == 0)

pci_observation :: proc "contextless" (start: ^Startup, slot: int) -> PCI_Observation {
	if start.bundle_size == 0 || start.data_len != size_of(PCI_View) { return {} }
	view := cast(^PCI_View)&start.data[0]
	if view.version != PCI_VIEW_VERSION || slot < 0 || slot >= len(view.slots) { return {} }
	return view.slots[slot]
}

// Private driver handshake v1. This trailer is outside both existing
// records on the same read-only grant page. No addresses come from user space.
PCI_ACTIVATE :: 0x504302
PCI_RESOURCE_VERSION :: 1
PCI_Offer :: struct {
	version, dma_pages, vectors: u64,
}
PCI_OFFER_OFFSET :: PAGE-size_of(PCI_Offer)
// The issuer compares its private startup grant to this kernel-supplied
// lifetime. Only the existing function identity crosses this boundary.
PCI_LIFETIME_OFFSET :: PCI_OFFER_OFFSET-size_of(PCI_Lifetime)
#assert(size_of(GPU_Info) <= PCI_LIFETIME_OFFSET && PCI_OFFER_OFFSET%align_of(PCI_Offer) == 0)
#assert(PCI_LIFETIME_OFFSET%align_of(PCI_Lifetime) == 0)

// Private owner query v1. A positive observation is never a grant or
// evidence that a stopped device has drained DMA.
PCI_GRANT_STATE :: 0x504303
PCI_Grant_State :: enum int { Unknown, Prepared, Active, Quarantined }
