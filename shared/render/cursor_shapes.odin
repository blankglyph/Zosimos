package render

// Native desktop masks use the same ink, outline and transparency as
// system_arrow. Each new shape has a black center on the selected pixel.
// Keep the complete mask within the display's 12 by 16 saved background.

system_ibeam :: proc "contextless" () -> Cursor_Shape {
	return {{9,15}, {4,7},
		".... ...." +
		".###.###." +
		"...###..." +
		"  ..#..  " +
		"   .#.   " +
		"   .#.   " +
		"   .#.   " +
		"   .#.   " +
		"   .#.   " +
		"   .#.   " +
		"   .#.   " +
		"  ..#..  " +
		"...###..." +
		".###.###." +
		".... ...."}
}

system_resize_horizontal :: proc "contextless" () -> Cursor_Shape {
	return {{11,7}, {5,3},
		"   .   .   " +
		"  .#. .#.  " +
		" .#.....#. " +
		".#########." +
		" .#.....#. " +
		"  .#. .#.  " +
		"   .   .   "}
}

system_resize_vertical :: proc "contextless" () -> Cursor_Shape {
	return {{7,11}, {3,5},
		"   .   " +
		"  .#.  " +
		" .###. " +
		".#.#.#." +
		" ..#.. " +
		"  .#.  " +
		" ..#.. " +
		".#.#.#." +
		" .###. " +
		"  .#.  " +
		"   .   "}
}

system_resize_nw_se :: proc "contextless" () -> Cursor_Shape {
	return {{11,11}, {5,5},
		" .....     " +
		".#####.    " +
		".##...     " +
		".#.#.      " +
		".#..#.   . " +
		".#. .#. .#." +
		" .   .#..#." +
		"      .#.#." +
		"     ...##." +
		"    .#####." +
		"     ..... "}
}

system_resize_ne_sw :: proc "contextless" () -> Cursor_Shape {
	return {{11,11}, {5,5},
		"     ..... " +
		"    .#####." +
		"     ...##." +
		"      .#.#." +
		" .   .#..#." +
		".#. .#. .#." +
		".#..#.   . " +
		".#.#.      " +
		".##...     " +
		".#####.    " +
		" .....     "}
}
