# From a keystroke to command output

Try typing `echo   hello`. The shell displays the line as you type, including all three spaces. Then it splits the input into two words and launches a separate program, which prints just `hello` and a line ending.

## [user/shell/main.odin](../../user/shell/main.odin)

### [`shell.user_main`](../../user/shell/main.odin#L160)

The [recovery fixture](../../user/shell/recovery.odin) adds grant checks, forced exits and a worker only in the recovery test image.

Echo and edit up to 256 printable ASCII bytes. CR and LF each end a line, with CRLF handled as one terminator. After unsupported input or overflow the shell drains the rest of that line, reports the error and skips execution.

The [graphical terminal](abi.md#graphical-terminal-io) grants an editing endpoint to this shell. The serial console uses backspace bytes. The grid shell sends a whole line and its caret after an edit. [Up and Down](../../user/shell/history.odin) browse a private ring. The first Up saves the current draft and caret. Down past the newest entry restores both.

```odin
if c == protocol.KEY_CTRL_Q || c == protocol.KEY_CTRL_R || c == protocol.KEY_CTRL_S ||
   c == protocol.KEY_SAVE_AS || c == protocol.KEY_ESCAPE { continue }
if c == protocol.KEY_TAB {
	if !complete_line(&buf, &length, &cursor) { continue }
	rc = rt.replace_line(line_editor, buf[:length], cursor)
} else if c == protocol.KEY_UP || c == protocol.KEY_DOWN {
	if !recall(&history, &browse, c, &buf, &length, &cursor) { continue }
	rc = rt.replace_line(line_editor, buf[:length], cursor)
} else {
	rc = rt.edit_line(line_editor, buf[:], &length, &cursor, c)
}
```

Save the submitted spelling before `split` modifies the buffer. The editor and sibling shells cannot read this history.

### [`complete_line`](../../user/shell/completion.odin)

Decode a scratch copy of the input with [`scan_word`](../../user/shell/main.odin#L16), keeping the position of the caret inside the decoded word. The [command table](../../user/shell/help.odin) distinguishes paths, directories, help topics and literal arguments. For example, `write` takes a path followed by literal text.

[Path completion](../../user/shell/path_completion.odin) walks the parent and opens a [filtered listing cursor](storage.md#protocol) with the literal text on each side of the caret and the directory constraint. Guard each page request with the command ticket. Keep only the current page, the common insertion and four preview rows. Require the provider’s end marker before using the result. Match both sides of the caret, re-encode the active word and check its size before moving the remaining arguments. A failed scan or an oversized edit leaves the draft intact.

### [`split`](../../user/shell/main.odin#L44)

The shell allocates `(LINE_LIMIT+1)/2` words including the selector. At 256 input bytes this allows 128 one-byte words separated by spaces. Quoted empty words consume at least two input bytes.

Scan the buffer once. Outside quotes a space ends a word. Backslash takes the next byte literally except inside single quotes. Removing syntax in place keeps the result no longer than the input. Adjacent quoted and unquoted spans form one word. Empty quotes still produce a word. An unfinished quote or escape rejects the entire line. The [diagnostic](../../user/shell/errors.odin) identifies the missing closing quote or suggests doubling a final backslash. Completion may still work on an unfinished quoted word.

```odin
split :: proc "contextless" (text: []u8, words: ^Words) -> (int, Parse_Error) {
	at, count := 0, 0
	for at < len(text) {
		if text[at] == ' ' { at += 1; continue }
		if count == len(words) { return 0, .Too_Many }
		word, n, _, issue := scan_word(text[at:])
		if issue != .None { return 0, issue }
		words[count] = word
		count += 1
		at += n
	}
	return count, .None
}
```

### [`report_exit`](../../user/shell/main.odin#L64)

Format a nonzero signed exit code in decimal. Compute the magnitude using an unsigned final addition so the minimum signed code also fits.

```odin
report_exit :: proc "contextless" (code: int) {
	// Form the magnitude without negating the most negative signed word.
	n := u64(code)
	if code < 0 { n = u64(-(code+1))+1 }
	buf: [20]u8
	at := len(buf)
	for {
		at -= 1
		buf[at] = '0' + u8(n%10)
		n /= 10
		if n == 0 { break }
	}
	if code < 0 { at -= 1; buf[at] = '-' }
	print("command exited with code ")
	print(string(buf[at:]))
	print("\r\n")
}
```

### [`run`](../../user/shell/main.odin#L82)

Handle an empty line and [help](../../user/shell/help.odin) locally. The [storage path](../../user/shell/namespace.odin) checks argument counts before opening objects or handing off input. For an ordinary launch, pass the first word as the exact name and the rest as separate arguments. The [runtime](abi.md#choosing-output) gives the command a branch of the shell’s WRITE endpoint.

```odin
grants := [1]rt.Grant{{protocol.OUTPUT, rt.handle(protocol.OUTPUT)}}
command := rt.launch_command(execution(), grants[:], words[0], ..words[1:count])
// Boot lookup never depends on an available package volume. Only
// a failed lookup leaves the original preparation ticket usable.
if command.child == abi.NOT_FOUND && !workspace && operation.ticket > 0 {
	if prepare := rt.handle(protocol.PREPARE_APP); prepare > 0 {
		command.child = prepare_application(prepare, words[0])
		if command.child == 0 {
			command = rt.launch_command(execution(), grants[:], words[0], ..words[1:count])
		}
	}
}
finish_command(command, .Program)
```

The shell first tries the boot catalog. On `NOT_FOUND`, a main shell with a live ticket and the preparation grant calls [`prepare_application`](../../user/shell/operation.odin#L64) and retries the launch once on success. A workspace skips that lookup. See [local applications](../guides/local-applications.md).

For `clear`, [the runtime](../../shared/native/foreground.odin) acquires a separate foreground grant and closes it after clearing the grid. The shell’s next prompt starts at the top. No new input activation is needed.

[`launch_interactive`](../../user/shell/namespace.odin#L355) requests a child controller before a graphical launch. A workspace takes it in the slot used for the serial keyboard. For `edit`, the shell uses the controller to acquire the child’s pair, passes only the pair for input and closes its own copies. It retains the controller for [Save As](../design/decisions.md#071--let-the-shell-authorize-save-as). Output-only commands skip this step.

While waiting for `edit`, [`serve_picker`](../../user/shell/save_as.odin) handles requests on a dedicated grant. Only the shell knows the command’s original path. It can suggest a name without consulting a missing provider. The selected name is a literal path, including spaces. A fresh reader and line grant in each direction isolate the selection from the editor’s input queue. Esc restores the editor. Ctrl+C still stops the tracked job.

[`finish_command`](../../user/shell/namespace.odin) collects the child, restores interactive access when needed and distinguishes a launch failure, a lost status, a fault and a signed exit code. Only file tools use negative exit codes as storage errors. Collection withdraws the entire output branch before the shell reports a result. The same rule covers editors and nested workspaces, including any output copies held by their helpers.

### [`echo.user_main`](../../user/echo/main.odin#L7)

Iterate over the arguments supplied by the runtime. Write a space between adjacent arguments, preserving spaces within each one. With no arguments only the line ending is written.

```odin
user_main :: proc "c" () -> ! {
	output := rt.handle(protocol.OUTPUT)
	storage: rt.Args
	for arg, i in rt.args(&storage) {
		if i != 0 {
			if _, status := rt.write_all(output, " "); status != 0 { rt.exit(1) }
		}
		if _, status := rt.write_all(output, arg); status != 0 { rt.exit(1) }
	}
	if _, status := rt.write_all(output, "\r\n"); status != 0 { rt.exit(1) }
	rt.exit(0)
}
```

[Back to the function index](README.md)
