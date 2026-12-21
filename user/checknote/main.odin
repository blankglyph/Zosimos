// Independent diagnostic reader. No launcher, workspace or terminal input.
package checknote

import "os:abi"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

@(export)
user_main :: proc "c" () -> ! {
	args: rt.Args
	words := rt.args(&args)
	for &grant in rt.startup().grants {
		if grant.length == 0 { continue }
		label := string(grant.bytes[:grant.length])
		if label != protocol.OUTPUT && label != protocol.READ_DOCUMENT { rt.exit(1) }
	}
	doc := rt.read_document()
	if doc == abi.NOT_FOUND && len(words) == 1 && words[0] == "note" {
		rt.write("argument only\r\n")
		rt.exit(0)
	}
	if doc <= 0 || len(words) != 0 { rt.exit(2) }
	h, status := fs.stat(doc)
	if status != 0 || h.writable != 0 { rt.exit(3) }
	_, data, rc := fs.rpc(doc, {action=.Read, revision=h.revision})
	if rc != 0 || data != "hello world" { rt.exit(4) }
	if _, result := fs.replace(doc, h.revision, "wrong"); result != abi.DENIED { rt.exit(5) }
	rt.write("read matched, write denied\r\n")
	rt.exit(0)
}
