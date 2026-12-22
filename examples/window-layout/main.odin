package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "os:tiling"

// Host preview format only. Configuration and policy code belong outside
// the scene controller. Keep the editable settings separate from the
// simulated snapshot the controller would supply.
Example :: struct {
	layout: string,
	split, masters, gap: u16,
	work: tiling.Rect,
	windows: []tiling.Window,
	selected: u64,
	root: u64,
	splits: []Step,
}

// Simulate the controller's choice before asking for geometry. Keep the
// full window list intact for the next layout.
visible_example :: proc(e: Example) -> (Example, tiling.Error) {
	if e.layout != "monocle" { return e,.Ok }
	visible := e
	visible.windows = nil
	for w, i in e.windows {
		if w.id == 0 { return e,.Invalid_Input }
		for prior in e.windows[:i] { if prior.id == w.id { return e,.Invalid_Input } }
		if w.id == e.selected { visible.windows = e.windows[i:i+1] }
	}
	if len(visible.windows) == 0 && (len(e.windows) != 0 || e.selected != 0) { return e,.Unassigned }
	return visible,.Ok
}

preview :: proc(e: Example, out: []tiling.Rect) -> tiling.Error {
	input := tiling.Input{e.work,e.windows,e.gap}
	if e.layout == "recursive" {
		return preview_tree(input,e.root,e.splits,out)
	} else if e.layout == "columns" {
		if err := columns(input,out); err != .Ok { return err }
	} else {
		options := tiling.Settings{split=e.split,masters=e.masters,gap=e.gap}
		switch e.layout {
		case "master-left":   options.layout = tiling.MASTER_LEFT
		case "master-right":  options.layout = tiling.MASTER_RIGHT
		case "master-top":    options.layout = tiling.MASTER_TOP
		case "master-bottom": options.layout = tiling.MASTER_BOTTOM
		case "grid-rows":     options.layout = tiling.GRID_ROWS
		case "grid-columns":  options.layout = tiling.GRID_COLUMNS
		case "monocle":       options.layout = tiling.MONOCLE
		case: return .Unknown_Layout
		}
		if err := tiling.builtin(input,options,out); err != .Ok { return err }
	}
	return tiling.validate(input,out)
}

main :: proc() {
	if len(os.args) != 2 { fmt.eprintln("Supply the path to a layout JSON file."); os.exit(2) }
	data, err := os.read_entire_file(os.args[1],context.temp_allocator)
	if err != nil { fmt.eprintln(err); os.exit(2) }
	config := Example{layout="master-left",masters=1,split=500}
	if issue := json.unmarshal(data,&config,allocator=context.temp_allocator,
	    flags={.Disallow_Unknown_Fields,.Disallow_Short_Arrays,.Disallow_Integer_Wrap}); issue != nil {
		fmt.eprintln(issue)
		os.exit(2)
	}
	tiles: [tiling.LIMIT]tiling.Rect
	if len(config.windows) > len(tiles) { fmt.eprintln("Too many windows for this fixture."); os.exit(2) }
	e, selection := visible_example(config)
	if selection != .Ok { fmt.eprintln("Selection rejected",selection); os.exit(1) }
	out := tiles[:len(e.windows)]
	if problem := preview(e,out); problem != .Ok {
		fmt.eprintln("Layout rejected",problem)
		if problem == .Size || problem == .Gap || problem == .Overlap || problem == .Outside {
			_, i, j := tiling.inspect({e.work,e.windows,e.gap},out)
			if i >= 0 {
				w := e.windows[i]
				fmt.eprintln("Window",w.id,"proposed",out[i])
				#partial switch problem {
				case .Size: fmt.eprintln("Minimum",w.minimum,"maximum",w.maximum,"(zero maximum means unlimited)")
				case .Outside: fmt.eprintln("Work area",e.work)
				case .Overlap, .Gap:
					if j >= 0 { fmt.eprintln("Conflicts with window",e.windows[j].id,out[j],"required gap",e.gap) }
				}
			}
		}
		os.exit(1)
	}
	fmt.println("Window     Left     Top    Width   Height")
	for r, i in out {
		fmt.printf("%6d %8d %7d %8d %8d\n",e.windows[i].id,r.x,r.y,r.width,r.height)
	}
}
