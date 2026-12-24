package abi

// Exclusive bounds for the trusted, identity-DMA diagnostic only. Keep
// every path narrow until its queues, backing, reset and reactivation all
// qualify together. A new ID or build does not inherit a default grant.
LOW_DMA_END :: u64(256)<<20
#assert(LOW_DMA_END <= 1<<32 && BOOT_LIMIT <= 1<<32)

dma_limit :: proc "contextless" (id: u32) -> u64 {
	switch id {
	case 0x10421af4: return LOW_DMA_END // Virtio block
	case 0x29228086: return LOW_DMA_END // AHCI
	case 0x00101b36: return LOW_DMA_END // NVMe
	case VIRTIO_INPUT: return LOW_DMA_END
	case 0x10501af4: return LOW_DMA_END // Virtio GPU
	}
	return 0
}

dma_reachable :: proc "contextless" (limit, address, bytes: u64) -> bool {
	return limit <= LOW_DMA_END && address != 0 && address%PAGE == 0 && bytes != 0 && bytes%PAGE == 0 &&
	       address < limit && bytes <= limit-address
}

valid_dma_pages :: proc "contextless" (info: ^Device_Info) -> bool {
	limit := dma_limit(info.config[0])
	for p, i in info.dma {
		if !dma_reachable(limit,p,PAGE) { return false }
		for other in info.dma[:i] { if other == p { return false } }
	}
	return true
}
