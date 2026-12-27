#!/usr/bin/env python3
"""Offline R3 comparison. Run from the root with an unused output directory."""
from collections import Counter, namedtuple
from hashlib import sha256
from pathlib import Path
import csv
import gzip
import shutil
import struct
import subprocess
import sys
import tempfile
import r3_layout as mem

KD, KU, REPEAT, DOWN, UP, ABS, REL, WHEEL, READ, CANCEL, BIND, CHECK = range(12)
QUEUED, COMBINED, SUPPRESSED, STALE, LOST = range(5)
KEYS, POINTER = range(2)
ACTION = {KD, KU, DOWN, UP, WHEEL}
Op = namedtuple("Op", "kind reader time code mods x y merge gen mapping")
Event = namedtuple("Event", "kind time code mods x y merge gen mapping seq")
Layout = namedtuple("Layout", "n k p burst key_size meta used tail reader")


def source(kind):
    return int(kind >= DOWN)


class Trace:
    """All times are synthetic nanoseconds. Ordering at ties is file order."""
    def __init__(self, name, linked=False):
        self.name = name
        self.ops = [Op(-1, 0, 0, int(linked), 0, 0, 0, 0, 0, 0)]
        self.now = 1
        self.reader = 0

    def put(self, kind, code=0, x=0, y=0, mods=0, merge=False, gen=None,
            mapping=None, delay=125000):
        point = DOWN <= kind <= WHEEL
        gen = (2 if point else 1) if gen is None else gen
        mapping = (11 if point else 0) if mapping is None else mapping
        self.ops.append(Op(kind, self.reader, self.now, code, mods, x, y,
                           int(merge), gen, mapping))
        self.now += delay

    def drain(self, batch=6):
        # Fixed schedule, including the final empty poll. No candidate feedback.
        for _ in range(1 + (164+batch-1)//batch):
            self.put(READ, batch, delay=10000)

    def keys(self, n, delay=5000000):
        for i in range(n):
            self.put(KD, 97+i%26, delay=delay)

    def turns(self, n, shot=False, delay=125000):
        for i in range(n):
            self.put(REL, x=(-1)**i, y=1 if i%4 < 2 else -1, merge=True, delay=delay)
            if shot and i == 14:
                self.put(DOWN, 1, 1, 1, delay=0)
                self.put(UP, 1, 1, 1, delay=0)


def traces():
    t = Trace('desktop')
    t.put(READ, 1)
    for i in range(126):
        t.put(KD, 97+i%26, delay=0)
        if i%3 == 0:
            t.put(WHEEL, 8, y=1 if i%6 else -1, mods=7, delay=0)
        t.put(READ, 6, delay=80000000)
    yield t

    t = Trace('history')
    for i in range(180):
        if i%4 == 0:
            t.put(KD, 256 if i < 92 else 257, delay=0)
        t.put(WHEEL, 8, y=1 if i < 92 else -1, delay=2000000)
        if i%4 == 3:
            t.put(READ, 6, delay=0)
    t.drain()
    yield t

    t = Trace('edit-and-scroll')
    for i in range(90):
        t.put(KD, 8 if i%3 == 0 else 97+i%26, delay=0)
        t.put(ABS, 1, i, i%7, merge=True, delay=0)
        t.put(WHEEL, 8, y=1, delay=40000000)
        if i%2:
            t.put(READ, 6, delay=0)
    t.drain()
    yield t

    for detail in (False, True):
        t = Trace('drawing-detail' if detail else 'drag-return')
        t.put(DOWN, 1)
        for x in [*range(1, 30), *range(28, -1, -1)]:
            t.put(ABS, 1, x, -x, merge=not detail, delay=1000000)
        t.put(UP, 1)
        t.now += 30000000
        t.drain(3)
        yield t

    t = Trace('shift-fire', True)
    for i in range(12):
        t.put(KD, 42, mods=1, delay=0)
        for d, mod in [(1, 1), (-1, 0)]:
            for _ in range(10):
                t.put(REL, x=d, y=-d, mods=mod, merge=True)
            if mod:
                t.put(DOWN, 1, 10, -10, mods=1, delay=0)
                t.put(KU, 42, mods=0, delay=0)
                t.put(UP, 1, 10, -10, mods=0)
        t.put(READ, 5)
    t.drain()
    yield t

    # Constant report count. All changes at a read boundary precede that read.
    for hz, gap_us in ([(h, 4000) for h in (125,500,1000,2000,4000,8000)] +
                       [(8000, g) for g in (500,1000,1200,1300,2000,8000)]):
        t = Trace(f'aim-{hz}-{gap_us}us', True)
        gap = due = gap_us*1000
        x = y = 0
        for i in range(128):
            at = (i+1)*1000000000//hz
            while due < at:
                t.now = due
                t.put(READ, 6, delay=0)
                due += gap
            t.now = at
            dx, dy = (-1)**i, (1 if i%6 < 3 else -1)
            t.put(REL, x=dx, y=dy, merge=True, delay=0)
            x, y = x+dx, y+dy
            if i in (14, 50, 94, 126):
                t.put(DOWN, 1, x, y, delay=0)
                t.put(UP, 1, x, y, delay=0)
        # Continue the same bounded turns to empty the queue.
        for _ in range(22):
            t.now = due
            t.put(READ, 6, delay=0)
            due += gap
        yield t

    # These distinct histories have the same merged record. A consumer
    # with an unknown cut between t=1 and t=2 cannot infer its position.
    for first in (1,3):
        t = Trace(f'unknown-cut-{first}')
        t.put(REL,x=first,merge=True,delay=1)
        t.put(REL,x=4-first,merge=True,delay=1)
        t.put(READ,1)
        yield t

    t = Trace('known-cut')
    for i in range(128):
        t.put(REL, x=2 if i < 64 else -2, y=1, merge=i%16 != 15)
    t.drain(2)
    yield t

    for keys, turns in ((2,48),(48,16),(40,40),(32,56)):
        t = Trace(f'prior-{keys}-{turns}')
        t.keys(keys)
        t.turns(turns, shot=True)
        t.drain()
        yield t

    # Simulated input during a delayed read. Each step in a high-resolution
    # wheel burst is distinct. Some splits can preserve both, some only one.
    for k,p in ((48,48),(44,54),(52,44),(38,58),(58,38),(64,32),(70,22),(76,12),
                (32,66),(32,70),(42,40),(55,55),(84,62),(50,68)):
        t = Trace(f'burst-{k}-{p}')
        for i in range(max(k,p)):
            if i < k:
                t.put(KD, 13 if i == k-1 else 97+i%26, delay=0)
            if i < p:
                t.put(WHEEL, 8, y=1 if i < p//2 else -1, delay=0)
            t.now += 25000000
        t.drain()
        yield t

    for early in (True,False):
        t = Trace('keys-first' if early else 'pointer-first')
        if early:
            t.keys(40)
        t.turns(54)
        if not early:
            t.keys(40)
        for button in (1,2,3):
            t.put(DOWN, button, 0, 2, delay=0)
        for button in (3,2,1):
            t.put(UP, button, 0, 2, delay=0)
        t.put(WHEEL, 8, y=-1)
        t.put(WHEEL, 8, y=1)
        t.drain()
        yield t

    t = Trace('last-eight')
    t.turns(56)
    t.keys(32)
    for b in (1,2,3,4):
        t.put(DOWN, b, delay=0)
    for b in (2,4,1,3):
        t.put(UP, b, delay=0)
    t.drain()
    yield t

    t = Trace('repeat-then-enter')
    t.put(KD, 8, delay=450000000)
    for _ in range(40):
        t.put(REPEAT, 8, delay=40000000)
    t.keys(15)
    t.put(KD, 13)
    t.drain(1)
    yield t

    for busy in (False,True):
        t = Trace('stalled-peer' if busy else 'active-alone')
        for i in range(160):
            if busy:
                t.put(WHEEL, 8, y=-1, delay=0)
            t.reader = int(busy)
            t.put(KD, 97+i%26, delay=0)
            t.put(REL, x=1, merge=True, delay=0)
            if i%2:
                t.put(READ, 4, delay=0)
            t.reader = 0
            t.now += 5000000
        if busy:
            t.put(KD, 13)
            t.drain()
            t.reader = 1
        t.drain()
        yield t

    for linked in (False,True):
        t = Trace('linked-loss' if linked else 'unlinked-loss', linked)
        t.put(KD, 97)
        t.put(READ, 1)
        t.put(DOWN,1)
        t.put(UP,1)
        t.put(READ,2)
        t.put(WHEEL,8,y=1)
        t.put(KD,13)
        t.keys(95)
        t.put(CHECK)
        t.put(BIND,KEYS,gen=1)
        t.put(BIND,KEYS,gen=3)
        t.put(KD,13)  # stale
        t.put(KD,98,gen=3)
        if linked:
            t.put(BIND,POINTER,mods=1,gen=4,mapping=12)
        t.put(CHECK)
        t.drain()
        yield t

    t = Trace('escape-and-rebind')
    t.put(DOWN,1)
    t.put(READ,1)
    t.keys(32)
    for i in range(55):
        t.put(ABS,1,(-1)**i,0,merge=True)
    t.put(CANCEL,POINTER)  # recognized Escape before ordinary delivery
    t.put(CHECK)
    t.put(BIND,POINTER,gen=2,mapping=11)
    t.put(BIND,POINTER,gen=3,mapping=12)
    t.put(UP,1)            # old generation
    t.put(UP,1,gen=3,mapping=11)  # stale layout
    t.put(CHECK)
    t.put(DOWN,1,gen=3,mapping=12)
    t.put(UP,1,gen=3,mapping=12)
    t.drain()
    yield t

    t = Trace('protected-focus')
    t.keys(32)
    for _ in range(64):
        t.put(WHEEL,8,y=1)
    t.put(CANCEL,KEYS)    # consumed focus change invalidates both
    t.put(CANCEL,POINTER)
    t.put(BIND,KEYS,gen=3)
    t.put(KD,13)
    t.put(KD,97,gen=3)
    t.drain()
    yield t

    t = Trace('repeated-recovery')
    for g in range(2,5):
        for _ in range(96):
            t.put(WHEEL,8,y=1,gen=g)
        t.put(KD,97)
        t.put(BIND,POINTER,gen=g+1,mapping=11)
        t.put(UP,1,gen=g)
        t.put(WHEEL,8,y=-1,gen=g+1)
        t.put(READ,2)
    t.drain()
    yield t


def plus(a, b):
    return (a[0]+b[0], a[1]+b[1])


def position(before, e):
    if e.kind == REL:
        return plus(before, (e.x, e.y))
    if e.kind == ABS:
        return (e.x, e.y)
    return before


def verify_span(raw, got, start):
    """Require an exact endpoint, every action, and no hidden reversal.

    The history keeps even those samples a queue may combine. The traversal
    check does not use the admission predicate or the observed final aim.
    """
    end = raw[-1]
    assert got == end._replace(x=got.x, y=got.y), (end, got)
    if len(raw) == 1:
        assert got == end
        return position(start, got)
    assert end.kind in (ABS, REL)
    before = start
    travel = (0, 0)
    for i, e in enumerate(raw):
        assert e.merge and e.seq == end.seq+i+1-len(raw)
        assert (e.kind,e.code,e.mods,e.gen,e.mapping) == (end.kind,end.code,end.mods,end.gen,end.mapping)
        after = position(before, e)
        travel = plus(travel, tuple(abs(a-b) for a,b in zip(after,before)))
        before = after
    assert travel == tuple(abs(a-b) for a,b in zip(before,start))
    assert position(start,got) == before
    return before


class History:
    """Independent unbounded lists of original observations by recipient.

    A span is a list of raw events expected to occupy one record. No links,
    circular addressing, production admission result or stored delta feeds
    the oracle. Reachability is solved as guaranteed occupancy plus slack.
    """
    def __init__(self, layout, linked):
        self.layout = layout
        self.pending = [[], []]
        self.active = [True, True]
        self.gen = [1, 2]
        self.mapping = 11
        self.linked = linked
        self.origin = self.prev = None
        self.crossed = False
        self.sign = (0,0)
        self.owed = 0
        self.last = None
        self.peak = [0,0]
        self.max_age = [0,0]
        self.losses = [0,0]
        self.cancelled = [0,0]
        self.aim = self.target = (0,0)
        self.shots = []
        self.m = Counter()
        self.first = self.min_room = self.last_read = self.first_arrival = None
        self.cut_positions = []
        self.full_buttons = set()
        self.relative = False

    def counts(self):
        return list(map(len, self.pending))

    def age(self, now):
        return [now-q[0][0].time if q else 0 for q in self.pending]

    def observe(self, now):
        self.max_age = list(map(max,self.max_age,self.age(now)))
        k,p = self.counts()
        if k+p > self.m['peak']:
            self.m['peak'] = k+p
            self.m['owed_at_peak'] = self.owed
            self.m['room_at_peak'] = self.room(k,p)
        if self.active[1]:
            room = self.room(k,p)
            self.min_room = room if self.min_room is None else min(self.min_room, room)
            assert room >= self.owed

    def room(self, k, p):
        a = self.layout
        return a.p + a.burst - max(0,k-a.k) - p

    def current(self,e):
        s = source(e.kind)
        return self.active[s] and self.gen[s] == e.gen and (s == KEYS or e.mapping == self.mapping)

    def revoke(self, s, reason="withdrawn"):
        if self.active[s]:
            self.cancelled[s] += 1
        self.active[s] = False
        self.m[reason] += sum(e.kind in ACTION for span in self.pending[s] for e in span)
        self.pending[s].clear()
        if s == POINTER:
            self.owed = self.mapping = 0
            self.origin = self.prev = None
            self.linked = self.crossed = False
            self.sign = (0,0)
            self.full_buttons.clear()
            self.relative = False
        elif self.linked:
            self.revoke(POINTER,reason)

    def pointer(self,e):
        xy = e.x,e.y
        cross = False
        if e.kind == DOWN:
            self.origin,self.crossed = xy,False
            self.full_buttons.add(e.code)
        if e.kind == UP:
            self.origin = None
            self.full_buttons.discard(e.code)
            if self.full_buttons:
                self.m['single_hold_gap'] += 1
        if e.kind == ABS:
            if self.origin is not None and not self.crossed:
                cross = max(abs(a-b) for a,b in zip(self.origin,xy)) > 4
                self.crossed |= cross
            if cross or self.prev is None:
                e = e._replace(merge=0)
        if not self.linked:
            e = e._replace(mods=0)
        # Direction of the incoming segment, including from the previous
        # absolute endpoint. Existing segments cannot turn on either axis.
        delta = xy
        if e.kind == ABS:
            delta = tuple(a-b for a,b in zip(xy,self.prev or (0,0)))
        signs = tuple((d>0)-(d<0) for d in delta)
        self.prev = xy if e.kind in (ABS,DOWN,UP) else None
        prev = self.pending[1][-1][-1] if self.pending[1] else None
        join = (e.kind in (ABS,REL) and e.merge and prev and prev.merge and
                prev.seq+1 == e.seq and (prev.kind,prev.mods,prev.code) == (e.kind,e.mods,e.code)
                and all(i*j >= 0 for i,j in zip(signs,self.sign)))
        self.sign = tuple(i or j for i,j in zip(signs,self.sign)) if join else signs
        return e,cross,join

    def offer(self,op,seq,index):
        s = source(op.kind)
        e = Event(op.kind,op.time,op.code,op.mods,op.x,op.y,op.merge,op.gen,op.mapping,seq+1)
        self.m['offered'] += 1
        self.m['deliberate'] += int(e.kind in ACTION)
        self.m['intent_k' if s == KEYS else 'intent_p'] += int(e.kind in ACTION)
        if e.kind in (ABS,REL):
            self.relative = e.kind == REL
        self.target = position(self.target,e)
        if e.kind == DOWN:
            # A new absolute press is itself a position sample. For game
            # fire verify the independently integrated deltas instead.
            if not self.relative:
                self.target = (op.x,op.y)
            self.shots.append([index,op.time,*self.target,None,None])
        if not self.current(e):
            self.m['stale'] += 1
            self.m['stale_actions'] += int(e.kind in ACTION)
            return STALE,seq
        seq += 1
        k,p = self.counts()
        if e.kind == REPEAT and k >= 16:
            self.m['suppressed'] += 1
            return SUPPRESSED,seq
        owed = self.owed
        if s == POINTER:
            e,cross,join = self.pointer(e)
            if join:
                self.pending[s][-1].append(e)
                self.m['combined'] += 1
                return COMBINED,seq
            owed = 8 if e.kind in (ABS,REL) and not cross else max(0,owed-1)
        a = self.layout
        need = max(a.k,k+(s==KEYS))+max(a.p,p+(s==POINTER)+owed)
        if need > a.k+a.p+a.burst:
            self.losses[s] += 1
            if self.first is None:
                self.first = (index,op.time,'KP'[s],k,p,self.owed,self.room(k,p))
            self.m['failed_actions'] += int(e.kind in ACTION)
            self.revoke(s,'purged')
            return LOST,seq
        self.owed = owed
        self.pending[s].append([e])
        self.peak[s] = max(self.peak[s],len(self.pending[s]))
        self.first_arrival = self.first_arrival or e.time
        self.m['queued'] += 1
        return QUEUED,seq

    def read(self,op,lines):
        n = min(sum(self.counts()),op.code)
        if n:
            self.m['reads'] += 1
            if self.last_read is not None:
                self.m['read_gap_ns'] = max(self.m['read_gap_ns'],op.time-self.last_read)
            else:
                self.m['first_read_ns'] = op.time-self.first_arrival
            self.last_read = op.time
        for _ in range(n):
            s = min((i for i,q in enumerate(self.pending) if q),
                    key=lambda i:self.pending[i][0][0].seq)
            span = self.pending[s].pop(0)
            tag,*words = next(lines).split()
            assert tag == b'e'
            got = Event(*map(int,words))
            assert self.current(got)
            assert self.last is None or self.last.seq < got.seq
            self.aim = verify_span(span,got,self.aim)
            if got.kind == DOWN:
                shot = next(x for x in self.shots if x[1] == got.time and x[4] is None)
                if self.relative:
                    assert self.aim == (got.x,got.y)
                else:
                    self.aim = (got.x,got.y)
                shot[4:] = self.aim
                assert tuple(shot[2:4]) == self.aim
            if got.kind == REL and not got.merge:
                self.cut_positions.append((got.time,*self.aim))
            if got.kind == KD and got.code == 13:
                self.m['enters'] += 1
            self.m['delivered_k' if s == KEYS else 'delivered_p'] += 1
            self.m['raw_delivered'] += len(span)
            self.m['retained_k' if s == KEYS else 'retained_p'] += int(got.kind in ACTION)
            self.m['with_mods'] += int(got.mods != 0)
            self.last = got
        if not self.pending[1]:
            self.owed = 0
        return n

    def step(self,op,seq,index,lines):
        if op.kind < READ:
            rc,seq = self.offer(op,seq,index)
        elif op.kind == READ:
            rc = self.read(op,lines)
        elif op.kind == CANCEL:
            self.revoke(op.code)
            rc = 0
        elif op.kind == BIND:
            s = op.code
            rc = int(op.gen > self.gen[s] and (not s or op.mapping != 0)
                     and (not op.mods or s and self.active[0]))
            if rc:
                self.revoke(s)
                self.active[s],self.gen[s] = True,op.gen
                if s:
                    self.linked,self.mapping = bool(op.mods),op.mapping
            self.m['rebound' if rc else 'refused'] += 1
        else:
            assert op.kind == CHECK and self.last
            rc = int(self.current(self.last))
            self.m['copy_current' if rc else 'copy_invalid'] += 1
        tag,*words = next(lines).split()
        got = list(map(int,words))
        want = [rc,seq,*self.counts(),*self.peak,self.owed,*self.age(op.time),
                self.m['combined'],self.m['suppressed'],*self.losses,*self.cancelled,
                *self.active,*self.gen,self.mapping,self.origin is not None]
        assert tag == b's' and got == want, (op,got,want)
        self.observe(op.time)
        return seq

    def result(self):
        assert self.counts() == [0,0]
        m = self.m
        kept = m['retained_k']+m['retained_p']
        assert m['deliberate'] == kept+m['stale_actions']+m['failed_actions']+m['purged']+m['withdrawn']
        assert m['offered'] == m['queued']+m['combined']+m['suppressed']+m['stale']+sum(self.losses)
        if not (sum(self.cancelled) or m['stale']):
            assert kept == m['deliberate'] and self.aim == self.target
            assert m['raw_delivered']+m['suppressed'] == m['offered']
        fields = ('offered queued peak owed_at_peak room_at_peak combined suppressed stale deliberate '
                  'stale_actions failed_actions purged withdrawn intent_k intent_p retained_k retained_p delivered_k delivered_p raw_delivered '
                  'enters reads first_read_ns read_gap_ns with_mods rebound refused copy_invalid '
                  'copy_current single_hold_gap').split()
        first = self.first or ('',)*7
        return {**{k:m[k] for k in fields},
                'retained':kept,'undelivered':m['deliberate']-kept,
                'peak_k':self.peak[0],'peak_p':self.peak[1],
                'age_k_ns':self.max_age[0],'age_p_ns':self.max_age[1],
                'loss_k':self.losses[0],'loss_p':self.losses[1],
                'cancel_k':self.cancelled[0],'cancel_p':self.cancelled[1],
                'k_live':int(self.active[0]),'p_live':int(self.active[1]),
                'min_room':self.min_room,'end_room':self.room(0,0) if self.active[1] else '',
                'target_x':self.target[0],'target_y':self.target[1],
                'final_x':self.aim[0],'final_y':self.aim[1],
                'cuts':len(self.cut_positions),'clicks':len(self.shots),
                'fired':sum(x[4] is not None for x in self.shots),
                **dict(zip('loss_step loss_time_ns source before_k before_p owed_before room_before'.split(),first))}


def negative_controls():
    ref = Event(REL,100,1,2,1,0,1,2,11,1)
    tail = ref._replace(time=200,seq=2)
    good = tail._replace(x=2)
    verify_span([ref,tail],good,(0,0))
    bad = {key:([ref,tail],good._replace(**{key:value})) for key,value in
           dict(kind=UP,code=3,mods=1,x=3,y=1,gen=3,mapping=12,time=199,seq=3).items()}
    bad.update(turn=([ref,tail._replace(x=-1)],good._replace(x=0)),
               crossing=([ref._replace(merge=0),tail],good),
               action=([ref._replace(kind=DOWN),tail],good),
               gap=([ref._replace(seq=0),tail],good))
    for label,(samples,got) in bad.items():
        try:
            verify_span(samples,got,(0,0))
        except AssertionError:
            continue
        raise AssertionError(label)
    print('rejected',*bad)


def build(n,tmp,out):
    trial = Path('user')
    if n != 96:
        # No production edit or new config switch. Instantiate only the
        # queue in a disposable test package for two sensitivity points.
        trial = tmp/f'trial{n}'
        where = trial/'compositor'
        where.mkdir(parents=True)
        original = Path('user/compositor/event_queue.odin').read_text()
        prefix,marker,body = original.partition('#assert(EVENT_CAPACITY')
        assert marker and 'EVENT_BURST :: 32\n' in prefix and 'EVENT_FLOOR :: 32\n' in prefix
        prelude = ('package scaled_queue\nimport "os:gesture"\nimport c "repo:user/compositor"\n'
                   f'EVENT_FLOOR :: 32\nEVENT_BURST :: {n-64}\nEVENT_CAPACITY :: {n}\n')
        aliases = ['Point','READER_TURN','Reader_Receipt','READER_VERSION','Input_Service','Reader_Status','Reader_Packet',
                   'Reader_Event','Reader_Request','Reader','Point_Stream','Input_Group','Point_Recovery']
        if mem.ordered():
            aliases.append('Point_Wait')
        fixture = prelude+marker+body+'\n'.join(f'{x} :: c.{x}' for x in aliases)+'\n'
        (where/'queue.odin').write_text(fixture)
        print('sensitivity',n,sha256(fixture.encode()).hexdigest())
    exe = tmp/f'queue{n}'
    cmd = ['odin','build','tools/r3_queue.odin','-file','-collection:os=shared',
           '-collection:repo=.',f'-collection:trial={trial}','-thread-count:1',f'-out:{exe}']
    if mem.ordered():
        cmd.append('-define:R3_ORDERED=true')
    print(*cmd,flush=True)
    subprocess.run(cmd,check=True)
    with out.open('xb') as f:
        print(exe,tmp/'ops.bin',flush=True)
        subprocess.run([exe,tmp/'ops.bin'],check=True,stdout=f)


def csvfile(path,rows):
    with path.open('x',newline='') as f:
        writer = csv.DictWriter(f,fieldnames=list(rows[0]),lineterminator='\n')
        writer.writeheader()
        writer.writerows(rows)


def read_layout(line, n, sizes, records, mirror, storage):
    tag,name,*v = line.decode().split()
    assert tag == 'layout'
    a = Layout(*map(int,v))
    assert a.n == n and a.k >= 32 and a.p >= 32
    budget = sizes[1]
    slots = a.k+a.p+a.burst
    mem.check_mirror(mirror,a,records)
    mem.check_storage(storage,a,records)
    if n == 96 and name == 'compact':
        mem.negative_controls(records,a,mirror,storage)
    assert (a.k,a.p,a.burst,a.key_size) == mem.split(name,n,budget-records['header'].size)
    shared = name == 'adaptive'
    events = n*72 if shared else a.k*a.key_size+a.p*72
    ages = 8*(n if shared else a.p)
    links = n if shared else 0
    assert a.meta == (232 if shared else 200)
    assert a.used == a.meta+events+ages+links
    assert 0 <= a.tail < (152 if name == 'equal' else 80)
    assert a.reader-budget == records['reader'].size-records['reader'].fields[0][2]
    scratch = records['scratch'].size
    assert scratch >= records['receipt'].size
    pair_common = records['stream'].size+records['group'].size+sizes[11]
    terminal = records['terminal'].size+records['packet'].size+8
    service = sizes[8]
    return name,a,dict(n=n,candidate=name,key_floor=a.k,pointer_floor=a.p,burst=a.burst,
                       slots=slots,k_max=a.k+a.burst,p_max=a.p+a.burst,
                       motion_max=a.p+a.burst-8,key_size=a.key_size,events=events,
                       oldest=ages,links=links,metadata=a.meta,used=a.used,tail=a.tail,
                       inbox=budget,reader=a.reader,service=service,total=a.reader+service,
                       reader_extra=a.reader-budget,markers=16,receipt=records['receipt'].size,
                       scratch=scratch,with_scratch=a.reader+service+scratch,
                       pair_common=pair_common,pair_total=2*(a.reader+service)+pair_common,
                       client_queue_packet_receipt=terminal,pack_bytes=a.key_size if a.key_size<72 else 0,
                       pair_plus_work=2*(a.reader+service+scratch)+pair_common,
                       wait=records['wait'].size if 'wait' in records else 0,
                       selection=int('wait' in records),stream=records['stream'].size,
                       recovery=records['recovery'].size,
                       status=records['status'].size,request=records['request'].size,
                       packet=records['packet'].size,wire=records['wire'].size)


def replay(t,a,lines):
    readers = [History(a,bool(t.ops[0].code)) for _ in range(2)]
    seq = 0
    for i,op in enumerate(t.ops[1:],1):
        assert op.time >= t.ops[i-1].time
        for r in readers:
            r.observe(op.time)
        try:
            seq = readers[op.reader].step(op,seq,i,lines)
        except Exception as err:
            raise AssertionError((t.name,a,i,op)) from err
    return readers[:1+(t.name == 'stalled-peer')]


def check_results(results):
    table = {(r['n'],r['candidate'],r['trace'],r['reader']):r for r in results}
    assert len(table) == len(results)
    for (n,c,t,reader),r in table.items():
        if t in ('desktop','edit-and-scroll','history','shift-fire','drag-return',
                 'known-cut','repeat-then-enter','aim-8000-500us'):
            assert not (r['loss_k'] or r['loss_p'] or r['undelivered'])
        if t == 'drag-return':
            assert r['combined'] and r['peak_p'] >= 5
        if t == 'shift-fire':
            assert r['fired'] == 12 and r['with_mods'] == 36
        if t.startswith('unknown-cut-'):
            assert r['combined'] == 1 and r['final_x'] == 4 and r['delivered_p'] == 1
            assert r['age_p_ns'] == 2 and r['cuts'] == 0
        if t == 'known-cut':
            assert r['cuts'] == 8 and r['final_x'] == 0 and r['final_y'] == 128
        if t == 'repeat-then-enter':
            assert r['suppressed'] == 25 and r['enters'] == 1
        if t == 'stalled-peer':
            if reader:
                solo = table[n,c,'active-alone',0]
                assert all(v == solo[k] for k,v in r.items() if k not in ('trace','reader'))
                assert r['delivered_k'] == r['delivered_p'] == 160 and r['reads'] == 80
                assert not r['undelivered'] and r['peak'] == 4 and r['read_gap_ns'] == 10000000
            else:
                assert r['loss_p'] == 1 and r['enters'] == 1
        if t in ('linked-loss','unlinked-loss'):
            dep = t == 'linked-loss'
            assert r['loss_k'] == 1 and r['cancel_p'] == dep and r['copy_invalid'] == 2*dep
            assert r['copy_current'] == 2*(not dep) and r['enters'] == 0 and r['delivered_k'] == 2
            assert r['refused'] == 1 and r['rebound'] == 1+dep
        if t == 'escape-and-rebind':
            assert r['stale'] == 2 + (55-r['peak_p']-1 if r['loss_p'] else 0)
            assert r['refused'] == 1 and r['rebound'] == 1
            assert r['copy_invalid'] == 2 and r['delivered_k'] == 32 and r['delivered_p'] == 3
        if t == 'protected-focus':
            assert r['delivered_k'] == 1 and r['enters'] == 0 and not r['delivered_p']
        if t == 'repeated-recovery':
            assert r['loss_p'] == r['rebound'] == r['delivered_k'] == r['delivered_p'] == 3
    def complete(trace,n=96):
        return {c for (m,c,t,_),r in table.items() if m == n and t == trace and not (r['loss_k']+r['loss_p'])}
    assert complete('burst-52-44') == {'adaptive','compact','matched'}
    assert complete('burst-48-48') == {'adaptive','equal','compact','matched'}
    assert complete('burst-44-54') == {'mixed','compact','matched'}
    assert complete('burst-70-22') == {'keyboard','matched'}
    assert complete('drawing-detail') == {'pointer','compact'}
    assert complete('aim-8000-1200us') == {'pointer','compact'}
    assert complete('aim-8000-1300us') == {'compact'}
    assert complete('aim-8000-2000us') == set()
    assert complete('aim-8000-500us') == {c for n,c,t,i in table}
    assert complete('burst-32-70') == {'compact'}
    assert complete('burst-84-62') == {'matched'}
    assert complete('burst-50-68') == {'compact'}
    assert complete('burst-76-12',112) == {'adaptive','keyboard','matched'}
    assert complete('burst-42-40',80) == {'equal','compact','matched'}
    for t,s in [('keys-first','P'),('pointer-first','K')]:
        assert table[96,'adaptive',t,0]['source'] == s
    edge = table[96,'adaptive','last-eight',0]
    assert edge['room_at_peak'] == edge['owed_at_peak'] == 0
    assert edge['peak'] == 96 and edge['retained'] == 40 and edge['single_hold_gap'] == 3
    for t,loss in [('prior-2-48',0),('prior-48-16',0),('prior-40-40',0),('prior-32-56',1)]:
        assert table[96,'adaptive',t,0]['loss_p'] == loss


def reject_mutations(t, a, rows):
    """Corrupt captured Odin output. Check the actual replay path rejects it."""
    if t.name == 'unknown-cut-1':
        # rc, order, counts, age since the first contribution, combined
        mutations = [(1,1),(1,2),(1,4),(1,9),(1,10),(2,2),(2,5),(2,10)]
    elif t.name == 'escape-and-rebind':
        # Last record copied before a revocation, then status and read count.
        mutations = [(1,8),(1,9),(2,1),(-1,17)]
    else:
        return
    for pos,field in mutations:
        corrupted = list(rows)
        words = corrupted[pos].split()
        words[field] = str(int(words[field])+1).encode()
        corrupted[pos] = b' '.join(words)
        try:
            replay(t,a,iter(corrupted))
        except AssertionError:
            continue
        raise AssertionError(('accepted corruption',t.name,pos,field))
    print('rejected captured mutations',t.name,len(mutations))


def check_delivery(lines,n,name,a):
    """Watermarks before the boundary, handoff count, warning, invalid receipts,
    blocked keys and retained wheel records. Derive limits independently."""
    max_keys = a.k+a.burst
    expected = {
        'pending-enter':(1,0,0,1,3,0,0),
        'copied-enter':(1,1,0,1,3,0,0),
        'handoff-race':(1,1,1,1,3,0,0),
        'confirmed-enter':(0,0,1,0,4,0,0),
        'older-ack-newer-key':(2,0,1,1,1,1,0),
        'stale-after-recopy':(0,0,2,0,5,0,0),
        'partial-cancel':(3,1,0,1,1,1,0),
        'navigation-repeat':(0,0,0,0,1,0,0),
        'pointer-only-exit':(0,0,1,0,0,0,0),
        'stalled-overflow':(3*max_keys-1,1,max_keys,1,max_keys+1,max_keys,0),
    }
    for k,p in ((52,44),(44,54),(50,68)):
        retained = p if p <= a.p+a.burst else 0
        last = min(p,a.p+a.burst+1)+k
        lost = k > max_keys-max(0,retained-a.p)
        expected[f'delay-{k}-{p}'] = (0,0,0,1,0,0,0) if lost else (last,0,k,0,0,k,retained)
    keys = 'pending copied handed warning rejected queued_k queued_p'.split()
    for case,want in expected.items():
        tag,label,*values = next(lines).decode().split()
        got = tuple(map(int,values))
        assert tag == 'delivery' and label == case and got == want,(n,name,label,got,want)
        yield dict(n=n,candidate=name,case=case,**dict(zip(keys,got)))

def main():
    if not __debug__ or sys.byteorder != 'little' or len(sys.argv) != 2:
        sys.exit('Run python3 -B tools/test_r3.py NEW_DIRECTORY on a little-endian host, assertions enabled.')
    dest = Path(sys.argv[1])
    dest.mkdir()
    negative_controls()
    cases = list(traces())
    assert len({t.name for t in cases}) == len(cases)
    ops = b''.join(struct.pack('<10q',*op) for t in cases for op in t.ops)
    print('traces',len(cases),'steps',len(ops)//80,'input',sha256(ops).hexdigest())
    csvfile(dest/'inputs.csv',[dict(trace=t.name,step=i,**op._asdict())
                               for t in cases for i,op in enumerate(t.ops)])
    rows,clicks,memory,delivery = [],[],[],[]
    with tempfile.TemporaryDirectory(prefix='r3-') as d:
        tmp = Path(d)
        (tmp/'ops.bin').write_bytes(ops)
        for n in (96,80,112):
            log = tmp/f'states{n}'
            build(n,tmp,log)
            print('state log',n,sha256(log.read_bytes()).hexdigest())
            with log.open('rb') as lines:
                first = next(lines)
                print(first.decode().strip())
                sizes = list(map(int,first.split()[1:]))
                records = mem.check_records(n,sizes,lines)
                for tag in ('event','queue','inbox','header','service'):
                    line = next(lines).decode().strip()
                    print(line)
                    assert line.split()[0] == tag
                for name in ('adaptive','equal','pointer','keyboard','mixed','compact','matched'):
                    tag,mirror = mem.parse_shape(next(lines))
                    assert tag == 'mirror'
                    tag,storage = mem.parse_shape(next(lines))
                    assert tag == 'storage'
                    candidate,a,account = read_layout(next(lines),n,sizes,records,mirror,storage)
                    assert name == candidate
                    memory.append(account)
                    delivery.extend(check_delivery(lines,n,name,a))
                    for t in cases:
                        where = lines.tell()
                        readers = replay(t,a,lines)
                        if n == 96 and name == 'adaptive' and t.name in ('unknown-cut-1','escape-and-rebind'):
                            end = lines.tell()
                            lines.seek(where)
                            reject_mutations(t,a,lines.read(end-where).splitlines())
                        for i,r in enumerate(readers):
                            key = dict(n=n,candidate=name,trace=t.name,reader=i)
                            rows.append(dict(**key,**r.result()))
                            for shot in r.shots:
                                clicks.append(dict(**key,**dict(zip('step time_ns want_x want_y got_x got_y'.split(),shot))))
                assert not lines.read()
            # Retain the raw transitions for inspection alongside inputs.csv.
            with log.open('rb') as src, (dest/f'states{n}.gz').open('xb') as packed:
                with gzip.GzipFile(filename='',fileobj=packed,mode='wb',mtime=0,compresslevel=2) as dst:
                    shutil.copyfileobj(src,dst)
    for name,records in [('memory',memory),('delivery',delivery),('results',rows),('clicks',clicks)]:
        csvfile(dest/(name+'.csv'),records)
    check_results(rows)
    assert len(delivery) == 13*len(memory) and len(memory) == 21 and len(rows) == 1071
    print(len(delivery),'delivery comparisons')
    print('PASS',len(memory),'layouts',len(rows),'reader results',len(clicks),'presses offered')
    for p in sorted(dest.iterdir()):
        print(sha256(p.read_bytes()).hexdigest(),p.name)


if __name__ == '__main__':
    main()
