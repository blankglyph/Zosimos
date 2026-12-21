package pointer

import "os:abi"
import rt "os:native"
import "os:protocol"
import "os:render"

// Optional boot-display fixture. The serial record follows the last fill, so
// a host can check the completed image. Intermediate fills are not atomic.
AIM_WIDTH :: 1920
AIM_HEIGHT :: 1080

aim_pixel :: proc "contextless" (mode: Mode, sample: [2]i64) -> [2]u32 {
	// Wrap only the diagnostic projection. Never clip the accumulated turn.
	if mode == .Relative { return {u32(sample[0] %% AIM_WIDTH), u32(sample[1] %% AIM_HEIGHT)} }
	m, valid := render.cursor_map({AIM_WIDTH,AIM_HEIGHT}, 100)
	if !valid { rt.exit(1) }
	point, ok := render.absolute_point(m, sample, 32767)
	if !ok { rt.exit(1) }
	pixel, mapped := render.cursor_pixel(m, &point)
	if !mapped { rt.exit(1) }
	return pixel
}

aim_fill :: proc "contextless" (screen: int, rect: protocol.Rect, color: protocol.RGB) {
	if !protocol.encode_rect(rt.message(), rect, []protocol.RGB{color}) ||
	   rt.invoke(abi.SYS_CALL, screen, 0, abi.REPLY_VALUE) != 0 { rt.exit(1) }
}

start_aim_display :: proc "contextless" (screen: int) {
	extent: protocol.Extent
	if rt.request(screen, protocol.PRESENT, protocol.PRESENT_QUERY) != 0 ||
	   rt.message().length != size_of(extent) { rt.exit(1) }
	copy((cast(^[size_of(extent)]u8)&extent)[:], rt.message().bytes[:size_of(extent)])
	if extent != (protocol.Extent{AIM_WIDTH,AIM_HEIGHT}) { rt.exit(1) }
	aim_fill(screen, {0,0,AIM_WIDTH,AIM_HEIGHT}, {14,21,32})
}

aim_mark :: proc "contextless" (screen: int, pixel: [2]u32, rx, ry: int, color: protocol.RGB) {
	x, y := int(pixel[0]), int(pixel[1])
	left, top := max(0,x-rx), max(0,y-ry)
	right, bottom := min(AIM_WIDTH,x+rx+1), min(AIM_HEIGHT,y+ry+1)
	aim_fill(screen, {u32(left),u32(top),u32(right-left),u32(bottom-top)}, color)
}

paint_aim :: proc "contextless" (screen: int, mode: Mode, aim: ^Aim, erase: bool) {
	if mode == .Absolute && (!aim.known[0] || !aim.known[1]) { return }
	background := protocol.RGB{14,21,32}
	if aim.presses > 0 {
		shot := protocol.RGB{255,140,48}
		aim_mark(screen, aim_pixel(mode, aim.click), 4, 4, background if erase else shot)
	}
	center := aim_pixel(mode, aim.position)
	if erase {
		aim_mark(screen, center, 10, 10, background)
		return
	}
	color := protocol.RGB{66,232,216}
	if aim.down { color = {255,255,255} }
	aim_mark(screen, center, 10, 1, color)
	aim_mark(screen, center, 1, 10, color)
}
