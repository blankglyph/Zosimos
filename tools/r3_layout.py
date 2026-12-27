"""An independent x86-64 layout check, including internal and trailing padding.

The expected schemas name every field, even those hidden in existing padding.
A new shape needs inspection before it can participate in any comparison.
"""
from collections import namedtuple
from pathlib import Path

Shape = namedtuple('Shape','size align fields')
PACKED = {'receipt','request','packet','wire'}


def align(n,a):
    return (n+a-1)//a*a


def layout(spec, packed=False):
    end,maximum = 0,1
    fields = []
    for name,size,a in spec:
        boundary = 1 if packed else a
        maximum = max(maximum,boundary)
        at = align(end,boundary)
        fields.append((name,at,size,a))
        end = at+size
    return Shape(align(end,maximum),maximum,fields)


def schema(spec):
    """name:bytes/alignment or name:bytes for naturally aligned primitives."""
    fields = []
    for token in spec.split():
        name,width = token.split(':')
        size,_,boundary = width.partition('/')
        fields.append((name,int(size),int(boundary or size)))
    return fields


def ordered():
    root = Path('user/compositor')
    tags = ('selection_typing: bool' in (root/'reader.odin').read_text(),
            'after_point: u8' in (root/'event_queue.odin').read_text(),
            'scroll: [64]u8' in (root/'point_stream.odin').read_text())
    if len(set(tags)) != 1:
        raise ValueError('Mixed input sources, inspect the compiler layout before replay')
    return tags[0]


def expected(n):
    common = ('edges:8 mapping:8 uses_keys:1 held:1 crossed:1 origin:16/8 previous:16/8 '
              'have_point:1 drag_distance:4 direction:2/1')
    records = {
        'event':'kind:8 code:2 modifiers:2 generation:8 mapping:8 time_ns:8 sequence:8 point:16/8 combine:1',
        'queue':('generation:8 active:1 head:1 tail:1 count:8 peak:8 combined:8 suppressed:8 '
                 'losses:8 cancellations:8'),
        'compact':'generation:8 time_ns:8 sequence:8 kind:2 code:2 modifiers:2 after_point:1',
        'receipt':'version:4 reserved:4 generation:8 sequence:8',
        'request':'version:4 limit:4 keys:8 pointer:8 mapping:8',
        'packet':'version:4 count:4 events:312/1',
        'wire':'kind:2 code:2 sequence:8 time_ns:8 generation:8 mapping:8 x:8 y:8',
        'status':'keys:24/8 pointer:16/8',
        'service':('reader:8 keys:129/1 cycle:16/8 switch_keys:2/1 switch_other:1 generation:8 '
                   'focused:1 paused:1 active:1 lost:1 changed:1 reactivate:1 cancel:1 action:8 '
                   'retry:8 fresh:1 bytes:64/1 head:8 count:8 repeating:2 due:8'),
        'group':'targets:16/8 selected:8 desktop:8 scene:8',
        'stream':('recovery:24/8 samples:1024/8 epochs:1024/8 buttons:3/1 head:8 count:8 issued:8 '
                  'ticket:8 deadline:8 absolute:1 announced:1 reset:1 window:1 selection:8 generations:16/8'),
        'terminal':'bytes:512/1 head:8 count:8',
    }
    recovery = ('buttons:1 checking_keys:1 armed:1 down:1 pressed:1 confirmed:1 spent:1')
    records['recovery'] = 'cue:16/8 '+recovery
    extra = ''
    if ordered():
        records['event'] += ' after_point:1 new_click:1'
        records['queue'] = records['queue'].replace('tail:1','tail:1 waiting:1')
        records['wait'] = 'press:1 scroll:1 text:1 typing:1 guarded:1'
        extra = f"wait:{layout(schema(records['wait'])).size}/1 selection_typing:1 left_control:1 "
        records['recovery'] = 'cue:16/8 key_generation:8 '+recovery+' resuming:1'
        recovery_size = layout(schema(records['recovery'])).size
        records['stream'] = records['stream'].replace('recovery:24',f'recovery:{recovery_size}')
        records['stream'] = records['stream'].replace('buttons:3/1','scroll:64/1 buttons:3/1 primary:1')
        records['stream'] = records['stream'].replace('window:1','window:1 capture:1')
    models = {key:layout(schema(spec),key in PACKED) for key,spec in records.items()}
    heads = 2*models['queue'].size
    event = models['event'].size
    models['header'] = layout(schema(f'queues:{heads}/8 '+common))

    def pool(slots):
        return layout(schema(f'queues:{heads}/8 limits:24/8 events:{event*slots}/8 '
                             f'first_ns:{8*slots}/8 next:{slots}/1 free:1 used:1 '+common))

    models['inbox'] = pool(n)
    # The separately imported production Reader is the unscaled type in
    # both sensitivity builds. Only the fixture Reader changes stride.
    models['reader'] = layout(schema(f'box:{pool(96).size}/8 order:8 scroll:1 {extra}epoch:8 '
                                     'pending:8 copied:8 origin:8/4'))
    models['scratch'] = layout(schema(f"request:{models['request'].size}/1 events:{6*event}/8 "
                                      f"packet:{models['packet'].size}/1 cell:{event}/8 short:{models['compact'].size}/8"))
    return models


def parse_shape(raw):
    tag,name,size,a,*members = raw.decode().split()
    assert tag == 'shape'
    fields = []
    for word in members:
        key,pos,width,alignment = word.split(':')
        fields.append((key,int(pos),int(width),int(alignment)))
    return name,Shape(int(size),int(a),fields)


def check(name,actual,want):
    if actual != want:
        raise AssertionError(f'{name} layout changed, inspect before comparing\n{actual}\nexpected {want}')


def check_records(n,sizes,lines):
    want = expected(n)
    seen = {}
    for _ in want:
        key,actual = parse_shape(next(lines))
        assert key not in seen
        check(key,actual,want[key])
        seen[key] = actual
    v = [n,seen['inbox'].size,seen['event'].size,seen['event'].align,seen['queue'].size,
         3*8,seen['header'].size,seen['compact'].size,seen['service'].size,seen['status'].size,
         seen['packet'].size,8,seen['stream'].size,seen['group'].size,seen['reader'].size,52,
         seen['request'].size]
    assert sizes == v,(sizes,v)
    return seen


def check_mirror(actual,a,records):
    suffix = [(k,s,b) for k,_,s,b in records['reader'].fields[1:]]
    spec = [('box',a.used,8),('unused',a.tail,1)] + suffix
    check('candidate reader',actual,layout(spec))
    assert a.reader == actual.size
    assert a.used+a.tail == records['inbox'].size
    assert a.key_size in (records['compact'].size,records['event'].size)


def check_storage(actual,a,records):
    if a.burst:
        want = records['inbox']
    else:
        want = layout(schema(f"header:{records['header'].size}/8 keys:{a.k*a.key_size}/8 "
                             f"pointer:{a.p*records['event'].size}/8 first_ns:{8*a.p}/8"))
    check('storage',actual,want)
    assert actual.size == a.used


def split(name,n,room):
    eq = room//152
    use = {
        'adaptive':(32,32,n-64,72),
        'equal':(eq,eq,0,72),
        'keyboard':((room-32*80)//72,32,0,72),
        'pointer':(32,(room-32*72)//80,0,72),
        'mixed':(eq-4,(room-(eq-4)*72)//80,0,72),
        'compact':(64,(room-64*32)//80,0,32),
        'matched':((room-(n-32)*80)//32,n-32,0,32),
    }
    return use[name]


def negative_controls(records,a,actual,storage):
    def reject(label,fn,*args):
        try:
            fn(*args)
        except AssertionError:
            return
        raise AssertionError('accepted '+label)
    # Mutate the compiler report. Total stride alone would miss omissions.
    for field in ('pending','copied'):
        missing = actual._replace(fields=[f for f in actual.fields if f[0] != field])
        reject(field,check_mirror,missing,a,records)
    reject('discounted receipt',check_mirror,actual,a._replace(reader=a.reader-8),records)
    reject('extra slot',check_mirror,actual,a._replace(used=a.used+72),records)
    for label in ('receipt','service','scratch','terminal','stream'):
        shape = records[label]
        reject(label,check,label,shape._replace(size=shape.size-8),shape)
    reject('unbilled key',check_storage,storage,a._replace(k=a.k+1),records)
    reject('unbilled pointer',check_storage,storage,a._replace(p=a.p+1),records)
    for label,member in (('compact','after_point'),('scratch','short'),('scratch','cell'),
                         ('queue','cancellations'),('service','changed'),('status','pointer')):
        shape = records[label]
        reject(member,check,label,shape._replace(fields=[f for f in shape.fields if f[0] != member]),shape)
    if 'wait' in records:
        for field in ('wait','selection_typing','left_control'):
            missing = actual._replace(fields=[f for f in actual.fields if f[0] != field])
            reject(field,check_mirror,missing,a,records)
        for label,member in (('queue','waiting'),('event','after_point'),('event','new_click'),
                             ('wait','typing'),('recovery','resuming'),('stream','scroll'),
                             ('stream','capture')):
            shape = records[label]
            reject(member,check,label,shape._replace(fields=[f for f in shape.fields if f[0] != member]),shape)
    print('rejected',24 if 'wait' in records else 17,
          'layout mutations including both receipt markers and an uncharged slot')
