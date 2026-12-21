package appstage

import "os:abi"
import app "os:application"
import rt "os:native"
import "os:protocol"
import fs "os:storage"

REMOVAL_UNKNOWN :: "Removal uncertain. Check apps before retry."
REMOVAL_CHANGED :: "App changed. Check apps before retrying."

// Check the postcondition on the same volume. Absence confirms the old
// installation is gone, never who removed it. Do not retry by command.
check_removal :: proc "contextless" (manager: int, target: ^fs.Registration) -> string {
	end := rt.monotonic_ns()+3_000_000_000
	for rt.monotonic_ns() < end {
		rt.invoke(abi.SYS_SLEEP_TICK)
		cursor := removal_session(manager, .Inventory)
		if cursor <= 0 { continue }
		defer rt.close(cursor)
		_, data, rc := fs.rpc(cursor, {action=.Lookup, volume=target.volume}, string(target.build.app_id[:]), guard=cursor)
		if rc == abi.CLOSED || rc == fs.OFFLINE || rc == fs.CONFLICT { continue }
		if rc == abi.NOT_FOUND { return "" }
		r: fs.Registration
		if rc != 0 || !fs.decode_registration(data, &r) || r.volume != target.volume ||
		   r.build.app_id != target.build.app_id { return REMOVAL_UNKNOWN }
		if r == target^ { return "App still installed. Check apps." }
		return REMOVAL_CHANGED
	}
	return REMOVAL_UNKNOWN
}

remove_app :: proc "contextless" (manager: int, words: []string) -> string {
	if len(words) != 2 { return "See help apps." }
	key := words[1]
	id: u64
	if words[0] == "--remove-id" {
		id, key = protocol.parse_id(key), ""
		if id == 0 { return "See help apps." }
	} else if words[0] != "--remove" || !protocol.valid_selector(key) { return "See help apps." }
	handle := removal_session(manager, .Prepare_Uninstall)
	if handle <= 0 { return install_issue(handle) }
	defer rt.close(handle)
	plan, data, rc := fs.rpc(handle, {action=.Plan, id=id}, key, guard=handle)
	if rc == abi.NOT_FOUND { return "No such personal app. Check apps." }
	if rc != 0 { return install_issue(rc) }
	r: fs.Registration
	if !fs.decode_registration(data, &r) || plan.token == 0 ||
	   plan != (fs.Header{version=fs.VERSION, action=.Plan, volume=r.volume, id=r.id, revision=r.revision, token=plan.token}) ||
	   id != 0 && id != r.id || id == 0 && key != string(r.build.command[:r.build.length]) { return app.INVALID_REPLY }

	plan.action = .Uninstall
	reply, extra, status := fs.rpc(handle, plan, guard=handle)
	plan.length = reply.length // number of private seals reclaimed with this record
	if status == fs.UNCERTAIN || status == abi.CLOSED || status == abi.INVALID ||
	   status == 0 && (reply != plan || extra != "" || reply.length > 1+u64(r.rollback != 0)) {
		if issue := check_removal(manager, &r); issue != "" { return issue }
		write("Confirmed after storage recovery.\r\n")
	} else if status != 0 { return install_issue(status) }
	write("App removed. Documents kept.\r\n")
	return ""
}
