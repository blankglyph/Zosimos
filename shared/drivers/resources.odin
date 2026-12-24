package drivers

import "os:abi"
import rt "os:native"

// Private, compiled declarations for the trusted boot set. A mode is a
// whole configuration. Never splice the counts from different modes.
Resource_Mode :: struct {
	bar, bytes, dma_pages, vectors: u64,
}

MAX_MODES :: 8
select_mode :: proc "contextless" (modes: []Resource_Mode, available: Resource_Mode) -> (mode: Resource_Mode, ok: bool) {
	if len(modes) == 0 || len(modes) > MAX_MODES { return {}, false }
	for m in modes {
		if m.bar > 5 || m.bytes == 0 || m.bytes%abi.PAGE != 0 || m.bytes > 16*abi.PAGE ||
		   m.dma_pages == 0 || m.dma_pages > len(abi.Device_Info{}.dma)+abi.GPU_PAGES || m.vectors > 2048 {
			return {}, false
		}
		if !ok && m.bar == available.bar && m.bytes == available.bytes &&
		   m.dma_pages <= available.dma_pages && m.vectors <= available.vectors {
			mode, ok = m, true
		}
	}
	return
}

// The fixed role selects the template at attachment. The driver checks
// its immutable grant against the same build's compatibility and resource
// declarations before activation. Only storage may fall back to polling.
boot_mode :: proc "contextless" (info: ^abi.Device_Info, offer: abi.PCI_Offer) -> (Resource_Mode, bool) {
	if offer.version != abi.PCI_RESOURCE_VERSION { return {}, false }
	mode := Resource_Mode{4, 4*abi.PAGE, len(info.dma), 1}
	poll := false
	switch info.config[0] {
	case abi.VIRTIO_INPUT:
	case 0x10501af4:
		mode.dma_pages += abi.GPU_PAGES
		if !abi.GPU_GRID { mode.vectors = 0 }
	case 0x10421af4: poll = true
	case 0x29228086: mode.bar, mode.bytes, poll = 5, abi.PAGE, true
	case 0x00101b36: mode.bar, mode.bytes, poll = 0, 2*abi.PAGE, true
	case: return {}, false
	}
	modes := [2]Resource_Mode{mode, mode}
	modes[1].vectors = 0
	available := Resource_Mode{info.bar, info.bytes, offer.dma_pages, offer.vectors}
	selected, ok := select_mode(modes[:2 if poll else 1], available)
	// These fixtures have no mechanism to shrink an excessive mapping.
	return selected, ok && selected == available
}

activate :: proc "contextless" (info: ^abi.Device_Info) -> int {
	if !abi.valid_dma_pages(info) { return abi.DENIED }
	offer := (cast(^abi.PCI_Offer)(uintptr(info)+abi.PCI_OFFER_OFFSET))^
	mode, ok := boot_mode(info, offer)
	if !ok { return abi.DENIED }
	return rt.invoke(abi.PCI_ACTIVATE, int(mode.bar), int(mode.bytes), int(mode.dma_pages), int(mode.vectors))
}
