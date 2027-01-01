package appstage

import "os:abi"
import app "os:application"
import rt "os:native"
import "os:protocol"
import "os:sha256"
import fs "os:storage"

read :: proc "contextless" (doc: int, request: fs.Header) -> (fs.Header, string, int) {
	return fs.rpc(doc, request, guard=doc)
}

write :: proc "contextless" (text: string) {
	if _, rc := rt.write(text); rc != 0 { rt.exit(1) }
}

declaration: protocol.ABI_Message

UNCERTAIN :: "Seal uncertain. Stage same build to check."

stage_issue :: proc "contextless" (rc: int) -> string {
	switch rc {
	case abi.NO_SPACE: return "No staging space. Free space and retry."
	case fs.CORRUPT: return "Seal mismatch. Check the target volume."
	case fs.IO: return "Stage failed. Check the target volume."
	case fs.EXISTS: return "Build staged concurrently. Check again."
	case fs.UNCERTAIN: return UNCERTAIN
	case abi.CLOSED, fs.OFFLINE: return "Stage unavailable. Check storage."
	}
	return "Staging denied. Check storage access."
}

stage_package :: proc "contextless" (doc, supplied, installer: int) -> string {
	// Validate before reserving space. Never reopen a user-supplied path
	// or rely on the result of a previous appcheck invocation.
	info: fs.Header
	manifest, digest, issue := app.check_document(doc, read, &info, &declaration)
	if issue != "" { return issue }
	stage := supplied
	plan: fs.Header
	previous: fs.Registration
	c := fs.Candidate{app_id=manifest.app_id, digest=digest, native_abi=manifest.native_abi,
	                  requested=manifest.requested, length=manifest.length, command=manifest.command}
	if installer > 0 {
		stage = ask_shell(installer, .Plan, fs.candidate_bytes(&c))
		if stage == abi.CANCELLED {
			if protocol.window_request(c.requested) { write("Installation cancelled.\r\n") }
			else { write("Update cancelled.\r\n") }
			return ""
		}
		if stage <= 0 { return install_issue(stage) }
		h, extra, ok := fs.decode(rt.message())
		if !ok || !fs.valid_plan(h) { return app.INVALID_REPLY }
		if extra != "" {
			if !fs.decode_registration(extra, &previous) || previous.id != h.id ||
			   previous.volume != h.volume || previous.revision != h.revision || h.offset == h.revision ||
			   previous.build.app_id != c.app_id || previous.previous != digest ||
			   info.volume != h.volume || previous.rollback != info.id || info.durable != 1 {
				return app.INVALID_REPLY
			}
		}
		plan = h
		// A confirmation can take arbitrarily long. Recheck the original
		// grant before reserving space, even for a previously sealed build.
		if plan.offset != plan.revision && (plan.id != 0 || protocol.window_request(c.requested)) {
			if problem := app.confirm_document(doc, read, info); problem != "" { return problem }
		}
	}
	defer rt.close(stage)
	start, reply, rc := fs.rpc(stage, {action=.Begin, length=info.length}, string(digest[:]), guard=stage)
	if rc == abi.NO_SPACE && installer > 0 { return install_issue(rc) }
	if rc != 0 { return stage_issue(rc) }
	if start.length != info.length || reply != "" { return app.INVALID_REPLY }
	if previous.id != 0 && start.id != previous.rollback { return app.INVALID_REPLY }
	if start.id == 0 {
		// A storage reply aliases the next outgoing packet. Copy it first.
		buf: [fs.CHUNK]u8
		for offset: u64 = 0; offset < info.length; {
			data, problem := app.document_chunk(doc, read, info, offset)
			if problem != "" { return problem }
			n := copy(buf[:], transmute([]u8)data)
			out, extra, status := fs.rpc(stage, {action=.Write, offset=offset}, string(buf[:n]), guard=stage)
			if status != 0 { return stage_issue(status) }
			if out.offset != offset || extra != "" { return app.INVALID_REPLY }
			offset += u64(n)
		}
	}
	if problem := app.confirm_document(doc, read, info); problem != "" { return problem }
	// The last page can publish. A missing acknowledgement must never
	// claim failure or success. Repeating the same digest is idempotent.
	for offset: u64 = 0; offset < info.length; {
		end := min(offset+abi.PAGE, info.length)
		result, extra, status := fs.rpc(stage, {action=.Seal, offset=offset}, guard=stage)
		if status != 0 {
			if end == info.length && (status == abi.CLOSED || status == abi.INVALID) { return UNCERTAIN }
			return stage_issue(status)
		}
		if result.offset != end || extra != "" { return UNCERTAIN }
		if end == info.length {
			if result.id == 0 || result.volume == 0 || result.writable != 0 || result.directory != 0 ||
			   result.durable != 1 || result.revision != 1 || result.length != info.length ||
			   result.token != result.id || start.id != 0 && result.id != start.id { return UNCERTAIN }
			if installer > 0 {
				if result.volume != plan.volume { return app.INVALID_REPLY }
				// A replacement may have changed again during seal readback.
				if plan.offset != plan.revision && (plan.id != 0 || protocol.window_request(c.requested)) {
					if problem := app.confirm_document(doc, read, info); problem != "" { return problem }
				}
				return publish(installer, stage, plan, result.id, &c, &previous)
			}
		} else if result.id != 0 { return app.INVALID_REPLY }
		offset = end
	}
	key := sha256.hex(digest)
	write("Package sealed privately. No install.\r\n" if start.id == 0 else "Already sealed. Verified again.\r\n")
	write("Package SHA-256\r\n")
	write(string(key[:32]))
	write("\r\n")
	write(string(key[32:]))
	write("\r\n")
	return ""
}

@(export)
user_main :: proc "c" () -> ! {
	doc, stage := rt.handle("object"), rt.handle("stage")
	installer, inventory, prune := rt.handle(fs.REVIEW_ACCESS), rt.handle("inventory"), rt.handle("prune")
	uninstaller := rt.handle("uninstaller")
	// Accept exactly one workflow. A normal launch or document
	// action must never become an installation by its arguments.
	for &grant in rt.startup().grants {
		if grant.length == 0 { continue }
		label := string(grant.bytes[:grant.length])
		if label == protocol.OUTPUT { continue }
		if uninstaller > 0 {
			if label == "uninstaller" { continue }
			rt.exit(1)
		}
		if inventory > 0 && label == "inventory" { continue }
		if inventory <= 0 && prune > 0 && label == "prune" { continue }
		if inventory <= 0 && prune <= 0 && (label == "object" ||
		   label == "stage" && installer <= 0 || label == fs.REVIEW_ACCESS && stage <= 0) { continue }
		rt.exit(1)
	}
	issue := ""
	args: rt.Args
	words := rt.args(&args)
	if uninstaller > 0 {
		issue = remove_app(uninstaller, words)
	} else if inventory > 0 || prune > 0 {
		issue = manage(inventory, prune)
	} else if doc > 0 && (stage > 0 || installer > 0) {
		if installer > 0 && len(words) != 0 { rt.exit(1) }
		write("Checking package... Ctrl+C to stop.\r\n")
		issue = stage_package(doc, stage, installer)
	} else { issue = "Use stage path in the main shell." }
	if issue != "" {
		write(issue)
		write("\r\n")
		rt.exit(1)
	}
	rt.exit(0)
}
