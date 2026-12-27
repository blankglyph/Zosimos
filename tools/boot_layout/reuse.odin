// Additional observations for the paired lifetime journeys. See selection.odin
// for the shared point, reader and message layout and main.odin for tasks.
package boot_layout

import "os:abi"
import "os:protocol"
import k "../../kernel"
import c "../../user/compositor"

#assert(abi.SYS_REVOKE == 24 && abi.CANCELLED == -12 && abi.SYS_WAIT_ANY == 17)
#assert(int(k.Kind.Control) == 5 && int(k.Kind.Wait) == 7)
#assert(offset_of(k.Cap, shell_stop) == 9)
#assert(abi.FIRST_SHELL == 1 && protocol.GRID_WINDOWS == 2 && protocol.POWER_SLOTS == 4)
#assert(int(protocol.Shortcut.Close_Window) == 5)
#assert(offset_of(c.Point_Answer, origins) == 40)
#assert(offset_of(c.Reader, epoch) == 8024 && size_of(c.Event_Queue) == 64)
#assert(int(c.Event_Source.Pointer) == 1 && int(c.Event_Kind.Button_Down) == 3 && int(c.Event_Kind.Button_Up) == 4)
#assert(c.READER_VERSION == 3 && size_of(c.Reader_Request) == 32)
#assert(offset_of(c.Reader_Packet, count) == 4 && offset_of(c.Reader_Packet, events) == 8)
#assert(size_of(c.Reader_Event) == 52 && offset_of(c.Reader_Event, kind) == 0 && offset_of(c.Reader_Event, code) == 2)
#assert(offset_of(c.Reader_Event, sequence) == 4 && offset_of(c.Reader_Event, time_ns) == 12)
#assert(offset_of(c.Reader_Event, generation) == 20 && offset_of(c.Reader_Event, mapping) == 28)
#assert(offset_of(c.Reader_Event, x) == 36 && offset_of(c.Reader_Event, y) == 44)
#assert(size_of(abi.Task_Label) == 32 && offset_of(c.Event_Inbox, mapping) == 7944)
#assert(offset_of(c.Event_Inbox, held) == 7953)
