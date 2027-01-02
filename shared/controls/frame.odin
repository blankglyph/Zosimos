package controls

// A description lives for one update. Keys and actions are supplied by
// the caller. Labels are borrowed until paint. Presses retain no strings.
Rect :: struct { x,y,w,h: int }
GAP :: 8
Role :: enum { Label, Button, Menu, Item, Text, Answer }
Item :: struct {
	key, action: u16,
	role: Role,
	box: Rect,
	label: string,
	enabled: bool,
}
Frame :: struct {
	items: [8]Item,
	count: int,
	failed: bool,
}
Press :: struct { sequence: u64, key,action: u16 }

row :: proc "contextless" (remaining: ^Rect, height: int, gap := GAP) -> Rect {
	r := remaining^
	r.h = clamp(height,0,r.h)
	step := min(remaining.h,r.h+gap)
	remaining.y += step
	remaining.h -= step
	return r
}

column :: proc "contextless" (remaining: ^Rect, width: int, gap := GAP) -> Rect {
	r := remaining^
	r.w = clamp(width,0,r.w)
	step := min(remaining.w,r.w+gap)
	remaining.x += step
	remaining.w -= step
	return r
}

find :: proc "contextless" (f: ^Frame, key: u16) -> Item {
	if !f.failed {
		for item in f.items[:f.count] { if item.key == key { return item } }
	}
	return {}
}

add :: proc "contextless" (f: ^Frame, item: Item) {
	if f.failed || f.count == len(f.items) || item.key == 0 || find(f,item.key).key != 0 ||
	   item.box.w <= 0 || item.box.h <= 0 {
		f.failed = true
		return
	}
	f.items[f.count] = item
	f.count += 1
}

hit :: proc "contextless" (f: ^Frame, x,y: int) -> Item {
	if !f.failed {
		for i := f.count-1; i >= 0; i -= 1 {
			r := f.items[i].box
			if x >= r.x && x < r.x+r.w && y >= r.y && y < r.y+r.h { return f.items[i] }
		}
	}
	return {}
}

// The application first checks window, document, presentation and input
// ownership. Never redirect a press to a new action at the old location.
click :: proc "contextless" (held: ^Press, sequence: u64, visible,live: Item, down,up: bool) -> bool {
	p := Press{sequence,visible.key,visible.action}
	if sequence == 0 || visible.key == 0 || visible.role == .Label ||
	   visible != live || (!down && held^ != p) {
		held^ = {}
		return false
	}
	if down { held^ = p }
	if !up { return false }
	held^ = {}
	return true
}

// Stable keys, independent of visual order. Disabled buttons can receive
// focus so clients can explain the refusal.
next :: proc "contextless" (f: ^Frame, focus: u16, backwards: bool) -> u16 {
	if f.failed { return focus }
	start := 0
	for item,i in f.items[:f.count] { if item.key == focus { start = i } }
	step := -1 if backwards else 1
	for offset in 1..=f.count {
		i := (start+f.count+offset*step)%f.count
		item := f.items[i]
		if item.role != .Label && item.role != .Item { return item.key }
	}
	return focus
}
