#+build !freestanding
package block

import "core:testing"
import fs "os:storage"

// The answer to a question counts only for exactly what was shown.
@(test)
survey_seal_covers_every_fact :: proc(t: ^testing.T) {
	shown := fs.Drive_Survey{state=.Ready, transport=1, per_block=8, documents=3, apps=1, counted=true,
	                         sectors=32768, volume=7, generation=6, contents=9, drive={kind=.Assigned}}
	seal_survey(&shown)
	testing.expect(t, shown.seal != 0)
	again := shown
	seal_survey(&again)
	testing.expect_value(t, again.seal, shown.seal)
	for at in 0..<int(offset_of(fs.Drive_Survey, seal)) {
		other := shown
		(cast(^[size_of(other)]u8)&other)[at] ~= 1
		seal_survey(&other)
		testing.expect(t, other.seal != shown.seal)
	}
}
