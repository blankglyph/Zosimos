package native

import "base:runtime"
import "os:heap"

@(private)
app_heap: heap.Heap

// Opt in before any ordinary Odin code tries to allocate. Re-entering
// never resets a live heap. Temporary storage remains caller-managed.
app_context :: proc "contextless" () -> runtime.Context {
	c := runtime.default_context()
	c.allocator = app_allocator()
	return c
}

app_allocator :: proc "contextless" (stable := false) -> runtime.Allocator {
	if app_heap.provider == nil { heap.init(&app_heap,private_memory) }
	return heap.allocator(&app_heap,stable)
}

allocation_failure :: proc "contextless" () -> heap.Failure { return app_heap.failure }
heap_stats :: proc "contextless" () -> heap.Stats { return app_heap.stats }
trim_heap :: proc() -> int { return heap.trim(&app_heap) }
