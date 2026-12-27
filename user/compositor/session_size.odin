package compositor

import "os:abi"
import "os:protocol"
import term "os:terminal"

// Only visible rows go into a frozen transfer. Keep the full writer
// and its history independent of the tallest permitted paired frame.
PAIRED_ROWS :: (int(protocol.GRID_MAX[1])-term.GRID_CHROME_HEIGHT)/term.CELL_H
#assert(PAIRED_ROWS >= 16 && PAIRED_ROWS <= len(term.Text_Buffer{}.lines))
when abi.OFFLINE_KIT { Session_Transfer :: term.Screen_Rows(PAIRED_ROWS) }
else { Session_Transfer :: term.Screen_Transfer }

// The preparing turn never changes the writer. Each size (including a
// return to the same size) gets a new serial within the live session.
Grid_Sizes :: struct {
	serial, checked: u64,
	active, offer: protocol.Extent,
	snapshot: protocol.Grid_Size,
	revision: u64,
	edit_length: int,
}

Grid_Read :: struct {
	size: protocol.Grid_Size,
	header: term.Screen_Header,
}
#assert(size_of(Grid_Read) < len(abi.Payload))

// Keep each 32 KiB scratch off the enclosing session loop frame. That
// loop also dispatches ordinary writes with a separate 32 KiB staging copy.
grid_command :: #force_no_inline proc "contextless" (g: ^Grid_Sizes, doc: ^term.Text_Buffer,
                                    request: protocol.Grid_Size) -> (int, bool) {
	if g.active == {} { g.active = protocol.GRID_DEFAULT }
	if request.op != .Bind && (g.serial == 0 || request.serial != g.serial) {
		return abi.CANCELLED, false
	}
	#partial switch request.op {
	case .Bind, .Offer, .Cancel:
		if request.op == .Offer {
			if g.offer != {} { return abi.BUSY, false }
			if !protocol.grid_fits(request.extent) { return abi.NO_SPACE, false }
		}
		if g.serial == max(u64) { return abi.NO_SPACE, false }
		g.serial += 1
		g.offer = request.extent if request.op == .Offer else {}
		g.snapshot, g.checked = {},0
		return 0, true
	case .Check:
		if request.snapshot == 0 || request.snapshot != g.snapshot.snapshot ||
		   g.snapshot.serial != g.serial || g.offer == {} || request.extent != g.offer {
			return abi.CANCELLED, true
		}
		if g.snapshot.extent != g.offer { return abi.NO_SPACE, false }
		if g.revision != doc.revision || g.edit_length != doc.edit_length { return abi.CANCELLED, true }
		if g.checked != 0 { return abi.CANCELLED, false }
		g.checked = request.snapshot
		return 0, false
	case .Apply:
		if g.checked == 0 || g.checked != request.snapshot ||
		   g.offer == {} || request.extent != g.offer { return abi.CANCELLED, false }
		// A save, edit or handoff may have happened after Check. Never
		// install the document used to produce a submitted image.
		columns, rows := term.dimensions(g.offer)
		next: term.Text_Buffer
		if !term.prepare_grid(doc,&next,columns,rows) { return abi.NO_SPACE, false }
		dirty := g.revision != doc.revision || g.edit_length != doc.edit_length ||
		         request.snapshot != g.snapshot.snapshot
		doc^ = next
		g.active, g.offer, g.checked = g.offer, {}, 0
		return 0, dirty
	}
	return abi.INVALID, false
}

// The file editor publishes a five-line 44-column viewport and a status
// row as one printable edit. Keep that live suffix aligned when the shell
// has more room. Do not insert padding or line breaks into the document.
editor_grid :: proc "contextless" (doc: ^term.Text_Buffer) -> bool {
	if doc.columns == 44 || doc.edit_length < 44*5 { return true }
	x,y,ok := term.line_position(doc.lines[:],doc.column,doc.row,doc.edit_length)
	if !ok || x != 0 { return false }
	text: [protocol.LINE_MAX]u8
	n := 0
	for &line in doc.lines[y:doc.row+1] { n += copy(text[n:],line.bytes[:line.size]) }
	if n != doc.edit_length { return false }
	doc.column, doc.row = 0,y
	doc.lines[y] = {}
	columns := doc.columns
	doc.columns = 44
	defer doc.columns = columns
	return term.append_text(doc,text[:n])
}

freeze_grid :: #force_no_inline proc "contextless" (g: ^Grid_Sizes, doc: ^term.Text_Buffer, frozen: ^term.Screen_Rows($N),
                                   editor: bool, m: ^abi.Message) -> bool {
	if g.active == {} { g.active = protocol.GRID_DEFAULT }
	size := g.active
	preview: term.Text_Buffer
	if g.offer != {} {
		columns, rows := term.dimensions(g.offer)
		if term.prepare_grid(doc,&preview,columns,rows) { size = g.offer }
	}
	if size == g.active { preview = doc^ }
	if editor && !editor_grid(&preview) { return false }
	// A small prelude binds extent and offer to the same frozen transfer.
	// Leave all 480 bytes available to a single row in subsequent packets.
	m^ = {op=protocol.SCREEN_READ,length=size_of(term.Screen_Header)}
	(cast(^term.Screen_Header)&m.bytes[0]).version = term.SNAPSHOT_VERSION
	ok, began := term.screen_reply(frozen,&preview,m)
	if !ok || !began { return false }
	frozen.header.first = 0
	g.snapshot = {.Check,g.serial,frozen.header.id,size}
	g.revision, g.edit_length = doc.revision,doc.edit_length
	read := Grid_Read{g.snapshot,frozen.header}
	m^ = {op=protocol.SCREEN_READ,length=size_of(read)}
	copy(m.bytes[:],(cast(^[size_of(read)]u8)&read)[:])
	return true
}
