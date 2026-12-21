"""Compare X Present counter receipts with independently sampled window content."""
import argparse
from bisect import bisect_left, bisect_right
import json
from operator import itemgetter
from pathlib import Path

from host_delivery import WARM, distribution


def counters(rows):
    ticks = []
    for index, line in enumerate(rows, 1):
        if not line.endswith("\n"):
            raise AssertionError("partial refresh record")
        serial, stamp, msc, ust = map(int, line.split())
        if serial != index or index > 262144 or stamp <= 0 or msc <= 0 or ust < 0:
            raise AssertionError("invalid refresh record")
        if ticks and (stamp <= ticks[-1][0] or msc <= ticks[-1][1]):
            raise AssertionError("refresh clock or counter went backwards")
        ticks.append((stamp, msc, ust))
    return ticks


def correlate(rows, reads, sent):
    """Use local receipt times only. The server clock need not be available."""
    ticks = counters(rows)
    if not ticks or ticks[0][0] >= reads[0][0] or ticks[-1][0] <= reads[-1][1]:
        raise AssertionError("refresh observer did not span the window samples")
    first = bisect_left(ticks, reads[0][1], key=itemgetter(0))
    last = bisect_right(ticks, reads[-1][0], key=itemgetter(0)) - 1
    if last <= first:
        raise AssertionError("too few refresh notifications")
    final = WARM+sent
    after_ids, bracket_ids = set(), set()
    repeats = jumps = same_both_times = ambiguous = unreadable = 0
    gaps = skipped = no_server_time = 0
    intervals, consecutive, delays = [], [], []
    previous = previous_match = None
    warm = finished = False
    for i in range(first, last+1):
        stamp, msc, ust = ticks[i]
        prev_time, prev_msc, _ = ticks[i-1]
        no_server_time += ust == 0
        if i > first:
            intervals.append(stamp-prev_time)
            if msc == prev_msc+1:
                consecutive.append(stamp-prev_time)
            gaps += msc > prev_msc+1
            skipped += msc-prev_msc-1

        # A read crossing receipt is neither a before nor an after sample.
        # Never search past a bad strip for a more favorable number.
        left = bisect_right(reads, stamp, key=itemgetter(1))-1
        right = bisect_left(reads, stamp, key=itemgetter(0))
        start, _, before = reads[left]
        _, end, after = reads[right]
        if start < prev_time:
            before = None
        if end > ticks[i+1][0]:
            after = None
        if after is not None:
            delays.append(end-stamp)
            warm |= after == WARM
            finished |= after == final
            if after > WARM:
                after_ids.add(after)
        if before is None or after is None or any(r[2] is None for r in reads[left+1:right]):
            unreadable += 1
            match = False
        else:
            match = before == after
            ambiguous += not match
            if match and after > WARM:
                bracket_ids.add(after)

        # Ignore warm-up and the deliberate final hold. A counter gap
        # invalidates this comparison, even when the two strips agree.
        if msc == prev_msc+1 and previous is not None and after is not None:
            if previous == after and WARM < after < final:
                repeats += 1
                same_both_times += match and previous_match
            jumps += after > previous+1
        previous, previous_match = after, match
    if not warm or not finished:
        raise AssertionError("missing warm-up or final refresh sample")
    start, base, _ = ticks[first]
    end, limit, _ = ticks[last]
    period = (end-start)/(limit-base)
    return dict(notifications=last-first+1, counter_hz=round(1e9/period, 4),
                short_consecutive_receipts=sum(2*d < period for d in consecutive),
                long_consecutive_receipts=sum(2*d > 3*period for d in consecutive),
                counter_gaps=gaps, missing_notifications=skipped, zero_ust=no_server_time,
                receipt_interval_ms=distribution(intervals), receipt_to_read_ms=distribution(delays),
                distinct_after=len(after_ids), distinct_matching_both_sides=len(bracket_ids),
                unreadable_brackets=unreadable, changed_across_receipt=ambiguous,
                adjacent_repeats=repeats, repeats_matching_both_sides=same_both_times,
                adjacent_jumps=jumps, physical_verified=False)


def replay(path):
    from mvp_cadence import analyze_window
    report = json.loads(path.read_text())
    if not report.get("refresh_trace") or "window" not in report:
        raise AssertionError("expected a sampled --refresh run")
    reads = []
    with path.with_suffix(".window").open() as samples:
        view = analyze_window(samples, report["keys"], report["producer"], report["write_commands_ns"], reads=reads)
        if view != report["window"]:
            raise AssertionError("window samples disagree with saved report")
    with path.with_suffix(".refresh").open() as rows:
        return correlate(rows, reads, report["producer"]["sent"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, nargs="+")
    for path in parser.parse_args().reports:
        print(path, json.dumps(replay(path)))
