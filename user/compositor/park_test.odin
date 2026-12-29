#+build !freestanding
package compositor

import "core:testing"
import "os:protocol"

@(test)
private_parked_rows :: proc(t: ^testing.T) {
	p := new(Parked_Front)
	defer free(p)
	a := make([]protocol.RGB,protocol.GRID_CAPACITY+1)
	defer delete(a)
	b := make([]protocol.RGB,protocol.GRID_CAPACITY)
	defer delete(b)
	for &c,i in a {
		j := i%2048
		c = {u8(j),u8(j>>8),u8(i*79)}
	}
	for n in ([5]int{len(b),1,202033,13,len(b)}) {
		testing.expect(t,store_front(p,a[:n]))
		read_front(p,b[:n])
		for c,i in b[:n] { if c != a[i] { testing.expect(t,false); break } }
	}
	testing.expect(t,!store_front(p,a))
	for &c,i in a[:4097] { c = {u8(i),u8(i>>8),0} }
	testing.expect(t,!store_front(p,a[:4097]))
}
