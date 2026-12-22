package tiling

// A workspace policy owns this value. The controller sees only ordinary
// proposals. Each branch precedes its two subtrees in a bounded flat array.
RECURSIVE :: 7
Split_Axis :: enum u8 { Right, Below }
Split_Edit :: struct {
	action: enum { Show, Begin, Insert, Resize, Swap, Undo },
	target, window: u64,
	axis: Split_Axis,
	share: u16, // Thousandths retained by the left or upper subtree.
	levels: u8, // Resize the immediate divider (0) or an ancestor.
}

@(private)
Split_Node :: struct { id: u64, axis: Split_Axis, share: u16 }
@(private)
Tree :: struct { nodes: [2*LIMIT-1]Split_Node, count: int }

Split_State :: struct {
	current, previous: Tree,
	can_undo: bool,
}

@(private)
leaf :: proc "contextless" (tree: ^Tree, id: u64) -> int {
	if id != 0 {
		for n, i in tree.nodes[:tree.count] { if n.id == id { return i } }
	}
	return -1
}

split_member :: proc "contextless" (state: ^Split_State, id: u64, undo := false) -> bool {
	if undo { return state.can_undo && leaf(&state.previous,id) >= 0 }
	return leaf(&state.current,id) >= 0
}

// Skip complete earlier subtrees until the first enclosing branch.
@(private)
parent :: proc "contextless" (tree: ^Tree, index: int) -> int {
	skip := 0
	for i := index-1; i >= 0; i -= 1 {
		if tree.nodes[i].id != 0 { skip += 1 }
		else if skip > 1 { skip -= 1 }
		else { return i }
	}
	return -1
}

@(private)
remove_leaf :: proc "contextless" (tree: ^Tree, at: int) {
	p := parent(tree,at)
	dst := 0
	for n, i in tree.nodes[:tree.count] {
		if i != at && i != p { tree.nodes[dst] = n; dst += 1 }
	}
	for &n in tree.nodes[dst:tree.count] { n = {} }
	tree.count = dst
}

// A real close is final even if no display work is currently possible.
// A hidden/minimized leaf just drops out of the input until it returns.
forget_split :: proc "contextless" (state: ^Split_State, id: u64) {
	at := leaf(&state.current,id)
	if at >= 0 { remove_leaf(&state.current,at) }
	if at >= 0 || leaf(&state.previous,id) >= 0 {
		state.previous, state.can_undo = {}, false
	}
}

@(private)
modify :: proc "contextless" (tree: ^Tree, edit: Split_Edit) -> bool {
	a, b := leaf(tree,edit.target), leaf(tree,edit.window)
	switch edit.action {
	case .Begin:
		if tree.count != 0 || edit.window == 0 { return false }
		tree.nodes[0], tree.count = {id=edit.window}, 1
	case .Insert:
		if a < 0 || edit.window == 0 || a == b || edit.share == 0 || edit.share >= 1000 ||
		   edit.axis > .Below { return false }
		if b >= 0 { remove_leaf(tree,b); a = leaf(tree,edit.target) }
		if tree.count+2 > len(tree.nodes) { return false }
		for i := tree.count-1; i > a; i -= 1 { tree.nodes[i+2] = tree.nodes[i] }
		tree.nodes[a+2] = {id=edit.window}
		tree.nodes[a+1] = tree.nodes[a]
		tree.nodes[a] = {axis=edit.axis,share=edit.share}
		tree.count += 2
	case .Resize:
		if a < 0 || edit.share == 0 || edit.share >= 1000 { return false }
		for _ in 0..=int(edit.levels) {
			a = parent(tree,a)
			if a < 0 { return false }
		}
		tree.nodes[a].share = edit.share
	case .Swap:
		if a < 0 || b < 0 || a == b { return false }
		tree.nodes[a].id, tree.nodes[b].id = edit.window, edit.target
	case .Show, .Undo: return false
	}
	return true
}

@(private)
Region :: struct {
	minimum: [2]i64,
	area: Rect,
	end, slot: int,
}

// Fold child minima upwards, then divide space downwards. Missing members
// consume no gap and keep their branch and preferred ratio for restoration.
@(private)
project :: proc "contextless" (tree: ^Tree, input: Input, out: []Rect) -> Error {
	if tree.count == 0 { return .Ok if len(out) == 0 else .Unassigned }
	regions: [2*LIMIT-1]Region
	found := 0
	for i := tree.count-1; i >= 0; i -= 1 {
		n, r := tree.nodes[i], &regions[i]
		if n.id != 0 {
			r.end = i+1
			for w, j in input.windows {
				if w.id != n.id { continue }
				r.slot = j
				r.minimum = {bounds(w,0).lo,bounds(w,1).lo}
				found += 1
				break
			}
			continue
		}
		a := &regions[i+1]
		b := &regions[a.end]
		r.end = b.end
		for axis in 0..<2 {
			r.minimum[axis] = max(a.minimum[axis],b.minimum[axis])
			if axis == int(n.axis) && a.minimum != {} && b.minimum != {} {
				r.minimum[axis] = a.minimum[axis]+i64(input.gap)+b.minimum[axis]
			}
		}
	}
	if found != len(out) { return .Unassigned }
	if regions[0].minimum[0] > i64(input.work.width) || regions[0].minimum[1] > i64(input.work.height) { return .No_Fit }
	regions[0].area = input.work
	for n, i in tree.nodes[:tree.count] {
		r := &regions[i]
		if r.minimum == {} { continue }
		if n.id != 0 {
			box, w := r.area, input.windows[r.slot]
			box.width = min(box.width,u32(bounds(w,0).hi))
			box.height = min(box.height,u32(bounds(w,1).hi))
			out[r.slot] = box
			continue
		}
		a := &regions[i+1]
		b := &regions[a.end]
		a.area, b.area = r.area,r.area
		if a.minimum == {} || b.minimum == {} { continue }
		axis := int(n.axis)
		space := i64(r.area.width if axis == 0 else r.area.height)-i64(input.gap)
		first := clamp((space*i64(n.share)+500)/1000,a.minimum[axis],space-b.minimum[axis])
		if axis == 0 {
			a.area.width, b.area.width = u32(first),u32(space-first)
			b.area.x += u32(first)+u32(input.gap)
		} else {
			a.area.height, b.area.height = u32(first),u32(space-first)
			b.area.y += u32(first)+u32(input.gap)
		}
	}
	return validate(input,out)
}

@(private)
present :: proc "contextless" (input: Input, id: u64) -> bool {
	for w in input.windows { if w.id == id { return true } }
	return false
}

// Measure the scene without the incoming pane. For an existing window
// this is the arrangement after removing it from its old position.
@(private)
before_insert :: proc "contextless" (state: ^Split_State, input: Input, target, window: u64,
                                      before: ^[LIMIT]Rect) -> (Rect, Error) {
	if window == target || !present(input,target) || !present(input,window) { return {},.Invalid_Input }
	items: [LIMIT]Window
	n := 0
	for w in input.windows {
		if w.id != window { items[n] = w; n += 1 }
	}
	old: [LIMIT]Rect
	if err := project(&state.current,{input.work,items[:n],input.gap},old[:n]); err != .Ok { return {},err }
	box: Rect
	j := 0
	for w, i in input.windows {
		if w.id == window { continue }
		before[i] = old[j]
		if w.id == target { box = old[j] }
		j += 1
	}
	if box == {} { return {},.Invalid_Input }
	return box,.Ok
}

// Run against a draft while waiting for presentation. Keep the confirmed
// policy state until the controller accepts the corresponding scene.
// On failure neither the draft nor the caller's rectangles change.
plan_split :: proc "contextless" (state: ^Split_State, input: Input, edit: Split_Edit, out: []Rect) -> Error {
	if err := check_input(input,len(out)); err != .Ok { return err }
	next := state.current
	switch edit.action {
	case .Show:
	case .Undo:
		if !state.can_undo { return .Invalid_Input }
		next = state.previous
	case .Begin, .Insert, .Resize, .Swap:
		if edit.action != .Begin && !present(input,edit.target) ||
		   edit.action != .Resize && !present(input,edit.window) ||
		   !modify(&next,edit) { return .Invalid_Input }
	}
	scratch: [LIMIT]Rect
	if err := project(&next,input,scratch[:len(out)]); err != .Ok { return err }
	if edit.action == .Insert {
		before: [LIMIT]Rect
		if _, err := before_insert(state,input,edit.target,edit.window,&before); err != .Ok { return err }
		for w, i in input.windows {
			if w.id != edit.target && w.id != edit.window && before[i] != scratch[i] { return .No_Fit }
		}
	}
	if edit.action == .Undo {
		state.previous, state.can_undo = {}, false
	} else if edit.action != .Show {
		state.previous, state.can_undo = state.current,true
	}
	state.current = next
	copy(out,scratch[:len(out)])
	return .Ok
}

// A suggestion uses the same admission checks as an explicit choice.
// It never changes the user's tree or retries a failed edit implicitly.
suggest_split :: proc "contextless" (state: ^Split_State, input: Input, target, window: u64) -> (Split_Axis, Error) {
	if err := check_input(input,len(input.windows)); err != .Ok { return {},err }
	scratch: [LIMIT]Rect
	box, err := before_insert(state,input,target,window,&scratch)
	if err != .Ok { return {},err }
	axis: Split_Axis = .Right if box.width >= box.height else .Below
	draft := state^
	for _ in 0..<2 {
		err = plan_split(&draft,input,{action=.Insert,target=target,window=window,axis=axis,share=500},scratch[:len(input.windows)])
		if err == .Ok { return axis,.Ok }
		axis = .Below if axis == .Right else .Right
	}
	return {},err
}

// Find the nearest divider still separating visible panes. A minimized
// sibling can leave one or more dormant branches on the path to the root.
visible_divider :: proc "contextless" (state: ^Split_State, input: Input, target: u64) -> (Split_Edit, bool) {
	if !present(input,target) { return {},false }
	tree := &state.current
	child := leaf(tree,target)
	for levels := 0; child > 0; levels += 1 {
		p := parent(tree,child)
		if p < 0 { break }
		for w in input.windows {
			other := leaf(tree,w.id)
			for other > p {
				above := parent(tree,other)
				if above == p && other != child {
					n := tree.nodes[p]
					return {action=.Resize,target=target,share=n.share,axis=n.axis,levels=u8(levels)},true
				}
				other = above
			}
		}
		child = p
	}
	return {},false
}
