// The boot bundle's public application index. Only init resolves selectors.
package catalog

import "os:abi"
import "os:image"
import "os:protocol"

Index :: struct {
	records: []u8,
}

Entry :: struct {
	key, label: string,
	read_document: bool,
}

take :: proc "contextless" (data: ^[]u8) -> string {
	if len(data^) == 0 { return "" }
	end := 1 + int(data^[0])
	if end > len(data^) { return "" }
	value := string(data^[1:end])
	data^ = data^[end:]
	return value
}

read_entry :: proc "contextless" (data: ^[]u8) -> (string, Entry) {
	// The caller checks the action byte before consuming each record.
	action := data^[0]
	data^ = data^[1:]
	selector := take(data)
	key := take(data)
	label := take(data)
	return selector, {key, label, action == 1}
}

// Private boot roles bypass the public catalog. They cannot be installed.
boot_role :: proc "contextless" (selector: string) -> bool {
	switch selector {
	case "init", "console", "display", "virtio-display", "shell", "filesystem", "block",
	     "grid", "grid-view", "keyboard", "pointer", "appload", "boot-origin", "hwcoord": return true
	}
	return false
}

// Validate the whole index once, including records after a possible match.
// Strict byte order rules out ambiguous selectors without allocating a table.
parse :: proc "contextless" (index: []u8) -> (Index, bool) {
	if len(index) == 0 || index[0] != 2 { return {}, false }
	data := index[1:]
	previous := ""
	for len(data) != 0 {
		if data[0] > 1 { return {}, false }
		selector, entry := read_entry(&data)
		key, label := entry.key, entry.label
		if !protocol.valid_selector(selector) || selector <= previous ||
		   boot_role(selector) ||
		   len(key) <= 4 || key[:4] != "app." || !image.valid_key(transmute([]u8)key) ||
		   len(label) == 0 || len(label) > len(abi.Task_Label) { return {}, false }
		for c in transmute([]u8)label {
			if c == 0 { return {}, false }
		}
		previous = selector
	}
	return {index[1:]}, true
}

// The validated index stays mapped read-only. Never fall back to a raw tar key.
lookup :: proc "contextless" (index: Index, selector: string) -> (Entry, bool) {
	data := index.records
	for len(data) != 0 {
		name, entry := read_entry(&data)
		if name == selector { return entry, true }
		if name > selector { break }
	}
	return {}, false
}

// An ordinary launch can still pass literal arguments and private grants.
// The reserved read action has exactly two roles and no positional data.
accepts :: proc "contextless" (entry: Entry, names: []string, no_args: bool) -> bool {
	for name in names {
		if name == protocol.READ_DOCUMENT {
			return entry.read_document && no_args && len(names) == 2 &&
			       names[0] == protocol.OUTPUT && names[1] == protocol.READ_DOCUMENT
		}
	}
	return true
}
