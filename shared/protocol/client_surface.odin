package protocol

import "os:abi"

// Internal limits of the paired software desktop. The renderer and the
// controller must use the same source length, independent of client input.
CLIENT_EDGE :: 4
CLIENT_FRAME_HEIGHT :: TITLE_HEIGHT+CLIENT_EDGE
CLIENT_INITIAL :: Extent{800,512}
CLIENT_MAX :: Extent{960,576}
CLIENT_BYTES :: 960*576*3
CLIENT_PAGES :: (CLIENT_BYTES+abi.PAGE-1)/abi.PAGE
CLIENT_STRIP :: 58240
CLIENT_SLOT :: GRID_WINDOWS*GRID_CAPACITY+4096+CLIENT_STRIP
// Keep the existing reservation so the paired scene's memory contract is stable.
CLIENT_PIXELS :: CLIENT_SLOT+968*628
#assert((CLIENT_MAX[0]+2*CLIENT_EDGE)*(CLIENT_MAX[1]+CLIENT_FRAME_HEIGHT) <= CLIENT_PIXELS-CLIENT_SLOT)
CLIENT_SCENE_BYTES :: CLIENT_PIXELS*size_of(RGB)
CLIENT_SCENE_PAGES :: (CLIENT_SCENE_BYTES+abi.PAGE-1)/abi.PAGE
#assert(CLIENT_PAGES == 405 && CLIENT_SCENE_PAGES == 1643)

scene_span :: proc "contextless" (client: bool) -> (pages, pixels: int) {
	if client { return CLIENT_SCENE_PAGES,CLIENT_PIXELS }
	return LARGE_SCENE_PAGES,SCENE_PIXELS
}

CLIENT_MIN :: Extent{640,384}
client_size :: proc "contextless" (size: Extent) -> bool {
	return size[0] >= CLIENT_MIN[0] && size[1] >= CLIENT_MIN[1] &&
	       size[0] <= CLIENT_MAX[0] && size[1] <= CLIENT_MAX[1]
}

// One full RGB app body and two lossless, privately indexed terminal
// fronts, including their palettes. No private byte joins a worker loan.
PARK_BYTES :: 4096*4 + (GRID_CAPACITY*3+1)/2
SCENE_PRIVATE :: CLIENT_PAGES+(GRID_WINDOWS*PARK_BYTES+abi.PAGE-1)/abi.PAGE
#assert(SCENE_PRIVATE == 989 && SCENE_PRIVATE <= abi.PRIVATE_MAX_PAGES)
