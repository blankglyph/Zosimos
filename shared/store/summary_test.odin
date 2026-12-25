#+build !freestanding
package store

import "core:testing"

@(private="file") medium: Medium
@(private="file") refuse: int
@(private="file") page: Page
@(private="file") volume: Volume

@(private="file")
look :: proc "contextless" (block: u64) -> ^Page {
	if block >= len(Image) || refuse == int(block)+1 { return nil }
	page = medium.cache[block]
	return &page
}

@(private="file")
reseal :: proc(block: int, magic: u64) {
	p := &medium.cache[block]
	(cast(^Record)p).meta.root.magic = magic
	(cast(^Record)p).checksum = hash(p[:len(Page)-8])
}

// One test owns the file's medium, so these steps never run beside each other.
@(test)
summary_describes_a_volume_without_changing_it :: proc(t: ^testing.T) {
	fixture(t, &volume, &medium)
	before := medium.cache
	s, contents := summarize(look, len(Image))
	testing.expect_value(t, contents, Contents.Ready)
	testing.expect_value(t, s, Summary{volume=903, generation=volume.root.generation, digest=volume.root.digest, documents=2, counted=true})
	// Another size is another installation's record, or a cut copy.
	_, contents = summarize(look, len(Image)-1)
	testing.expect_value(t, contents, Contents.Foreign)
	// One lost root copy or a damaged table never changes which save is newest.
	live := int(volume.root.generation%2)
	refuse = live+1
	again, still := summarize(look, len(Image))
	testing.expect(t, still == .Ready && again == s)
	refuse = 0
	at := 2+live*PAGES
	medium.cache[at][9] ~= 1
	hurt, readable := summarize(look, len(Image))
	testing.expect(t, readable == .Ready && !hurt.counted && hurt.documents == 0 && hurt.generation == s.generation)
	medium.cache[at][9] ~= 1
	// The latest save lost both roots. Never offer the older one in its place.
	for block in ([2]int{live, live+SECOND}) { medium.cache[block][100] ~= 1 }
	_, contents = summarize(look, len(Image))
	testing.expect_value(t, contents, Contents.Unreadable)
	testing.expect(t, mount(&volume, {&medium, simulate, len(Image), 903, true, medium.checkpoints[:]}) != 0)
	medium.cache = before
	// Two volumes on one medium cannot both be right.
	(cast(^Record)&medium.cache[SECOND]).meta.root.volume = 904
	reseal(SECOND, MAGIC)
	_, contents = summarize(look, len(Image))
	testing.expect_value(t, contents, Contents.Foreign)
	medium.cache = before
	for state in ([]struct{magic: u64, want: Contents}{{MAGIC+1<<56, .Later}, {UNPROTECTED, .Older}, {1, .Foreign}}) {
		for block in ([4]int{0, 1, SECOND, SECOND+1}) { reseal(block, state.magic) }
		_, contents = summarize(look, len(Image))
		testing.expect_value(t, contents, state.want)
	}
	medium.cache = {}
	_, contents = summarize(look, len(Image))
	testing.expect_value(t, contents, Contents.Foreign)
	refuse = 1
	_, contents = summarize(look, len(Image))
	testing.expect_value(t, contents, Contents.Unreadable)
}
