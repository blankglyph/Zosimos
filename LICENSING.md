# Licensing

Zosimos is available under the [Mozilla Public License 2.0](LICENSE) (MPL-2.0). The code that applications build in, the examples and the samples in the manual and guides are available under [MIT](LICENSES/MIT.txt) or [Apache-2.0](LICENSES/Apache-2.0.txt), whichever you choose.

## Which license covers a file

| Files | License |
|---|---|
| `shared/abi` `shared/controls` `shared/heap` `shared/native` `shared/protocol` `shared/selection` `shared/storage` `shared/tiling` | MIT OR Apache-2.0 |
| `arch/x86_64/syscall.asm` `arch/x86_64/memcpy.asm` `arch/x86_64/user.ld` | MIT OR Apache-2.0 |
| `examples` | MIT OR Apache-2.0 |
| Code and command samples in `docs/manual` and `docs/guides`, including lines quoted from MPL-2.0 files | MIT OR Apache-2.0 |
| `user/console/ascii.bin` `user/console/font-license.txt` | [Font license](user/console/font-license.txt). The glyph masks come from DejaVu Sans Mono. |
| `LICENSE` `LICENSES` | Copies of the license texts, each under its own terms |
| Everything else, including the rest of the documentation | MPL-2.0 |

A directory includes everything inside it. Field and the optional controls library used by Notepad build in the DejaVu glyph masks. The masks keep the font license. Paths in the table refer to the source tree.

The source check in `tools/test_licensing.py` reads the imports, embedded files and link command used by the examples and the packages in the first row. It allows only code from the first three rows, Odin's own libraries and the named font in Field and the controls library. It cannot tell where code was copied from.

## What this means in practice

The license texts are authoritative. This is a summary.

- **Writing an application.** License your own code however you like, including as closed source. Include the MIT or Apache-2.0 notices for the parts you build in or copy. If you use the glyph masks from Field or the controls library, include the [font license](user/console/font-license.txt) too. Start from an example or a sample in the manual or guides. The programs in `user` are MPL-2.0, so a file with code copied from them stays under the MPL.
- **Distributing the OS, changed or not.** Make the source of the MPL-2.0 files available under the MPL, including your changes to them, and tell recipients how to get it for no more than the cost of distribution. Files you write yourself can use other terms. A new file that contains code copied from an MPL-2.0 file stays under the MPL. Include the MIT or Apache-2.0, font and [Unicode](LICENSES/Unicode-3.0.txt) notices.
- **Combining with GPL code.** Section 3.3 of the MPL lets you combine its files with code under GPL-2.0, LGPL-2.1, AGPL-3.0 or any later version of those. This includes code offered under GPL-2.0 only. The combined program must also meet that license's terms.
- **Using the name.** MPL-2.0 and Apache-2.0 grant no trademark rights.

## Third-party code

- Programs built with Odin include parts of its `base` and `core` libraries. See the [Odin license](LICENSES/Odin.txt) and the [compiler-rt notice](LICENSES/compiler-rt.txt) for certain 128-bit conversions in the runtime. Check additional imports for their own notices.
- The GTK and Vulkan windows use replaceable host libraries. The GTK window uses GTK 3 and GDK. Both use GLib, GObject, GIO and Cairo. See the [GNU Lesser General Public License 2.1](LICENSES/LGPL-2.1.txt) and the [X11, keyboard, pixman and Vulkan header notices](LICENSES/Host.txt). The kit relies on the host for these libraries, the Vulkan loader, Python, QEMU and firmware. Recheck the dependencies and their notices if bundling any of them.
- The console and terminal views use Odin's Unicode tables, which contain data under the [Unicode License V3](LICENSES/Unicode-3.0.txt). Include that notice with any image or kit that has a terminal.
- The optional shaping experiment in `tools/shaping.mk` downloads HarfBuzz and uses Noto fonts from the host. It puts both notices in the image it builds.

## Copyright and notice

Copyright (c) 2026 blankglyph

For files under MPL-2.0:

> This Source Code Form is subject to the terms of the Mozilla Public License, v. 2.0. If a copy of the MPL was not distributed with this file, You can obtain one at https://mozilla.org/MPL/2.0/.
