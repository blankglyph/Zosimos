package appcheck

import app "os:application"
import "os:sha256"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

read :: proc "contextless" (doc: int, request: fs.Header) -> (fs.Header, string, int) {
	return fs.rpc(doc, request, guard=doc)
}

write :: proc "contextless" (text: string) {
	if _, rc := rt.write(text); rc != 0 { rt.exit(1) }
}

reject :: proc "contextless" (issue: string) -> ! {
	write(issue)
	write("\r\n")
	rt.exit(1)
}

// Selectors are counted byte strings. Never let an untrusted command
// inject a line of output or substitute a clipped name for the real one.
show_command :: proc "contextless" (name: string) {
	for c in transmute([]u8)name {
		if c < 32 || c > 126 || c == '"' || c == '\\' {
			write("Command has special bytes. Name hidden.\r\n")
			return
		}
	}
	if len(name) > 32 { write("Command too long to show on one line.\r\n"); return }
	write("Command \"")
	write(name)
	write("\"\r\n")
}

@(export)
user_main :: proc "c" () -> ! {
	doc := rt.read_document()
	if doc <= 0 { reject("Use open path with appcheck.") }
	for &grant in rt.startup().grants {
		if grant.length == 0 { continue }
		label := string(grant.bytes[:grant.length])
		if label != protocol.READ_DOCUMENT && label != protocol.OUTPUT { rt.exit(1) }
	}
	declaration: protocol.ABI_Message
	h, digest, issue := app.check_document(doc, read, buf=&declaration)
	if issue != "" { reject(issue) }
	write("Package valid. No installation made.\r\n")
	show_command(string(h.command[:h.length]))
	write("Requests ")
	write(protocol.request_text(h.requested))
	write(".\r\nPackage SHA-256\r\n")
	key := sha256.hex(digest)
	write(string(key[:32]))
	write("\r\n")
	write(string(key[32:]))
	write("\r\n")
	rt.exit(0)
}
