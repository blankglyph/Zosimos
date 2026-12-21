"""Replay the private clock exchange independently of presentation accounting."""
from bisect import bisect_right

from host_delivery import KeyTransitions, WARM, distribution


def observations(rows, offered, keys):
    frames, active, cells, first = {}, set(), {}, {}
    edits, waited = KeyTransitions(keys), KeyTransitions(keys)
    selected, released = {}, {}
    to_selection, transfer, wait = [], [], []
    for row in rows:
        if row.startswith("F "):
            serial, stamp, number, cell = map(int, row.split()[1:])
            frames[serial] = stamp
            if number in offered:
                active.add(serial)
            cells[serial] = cell
            sent = edits.observe(stamp, stamp, cell)
            if sent is not None:
                first[sent] = stamp
        elif row.startswith(("S ", "R ")):
            serial, stamp, _ = map(int, row.split()[1:])
            (selected if row.startswith("S ") else released)[serial] = stamp
        elif row.startswith("W "):
            serial, stamp = map(int, row.split()[1:])
            sent = waited.observe(frames[serial], stamp, cells[serial])
            # A later complete snapshot may be the first one submitted
            # with the edit. Match by injection, never by position in a list.
            if sent in first:
                to_selection.append(selected[serial]-first[sent])
                transfer.append(released[serial]-selected[serial])
                wait.append(stamp-released[serial])
    return frames, active, dict(edits_received=len(edits.latency), key_to_image_ms=distribution(edits.latency),
                               keys_over_8ms=sum(t > 8_000_000 for t in edits.latency),
                               edits_traced=len(wait), image_to_selection_ms=distribution(to_selection),
                               selection_to_release_ms=distribution(transfer), release_to_wait_ms=distribution(wait))


def selection_stats(plans, samples, exchanges, active):
    # G and D return one exchange later. Synchronous controls have no
    # selection trace. Keep immediate (shadow) plans separate from waits.
    batches = combined = 0
    holds, budgets, lateness, flushes = [], [], [], []
    for request, (arrived, cutoff, selected, windows, budget) in plans.items():
        if request not in samples or exchanges[request][0] not in active:
            continue
        if not any((arrived, cutoff, selected, windows, budget)):
            continue
        start, end = samples[request][:2]
        if not (0 < arrived <= selected <= start and 1 <= windows <= 2 and
                (cutoff == 0 or (cutoff > arrived and budget > 0))):
            raise AssertionError("inconsistent scene selection")
        batches += 1
        combined += windows > 1
        flushes.append(end-selected)
        if cutoff:
            holds.append(selected-arrived)
            budgets.append(budget)
            lateness.append(max(0, selected-cutoff))
    return dict(batches=batches, combined_batches=combined, planned_batches=len(holds),
                arrival_to_selection_ms=distribution(holds), budget_ms=distribution(budgets),
                past_cutoff_ms=distribution(lateness), selection_to_flush_ms=distribution(flushes))


def check_offsets(samples, exchanges, active):
    # Hold out the following exchange. Its causal bounds must overlap
    # the earlier estimate, allowing +/-1000 ppm in the intervening time.
    # Disjoint bounds disprove consistency. Overlap cannot prove accuracy.
    checked = conflicts = 0
    for request, (_, _, _, error, anchor) in samples.items():
        serial, _, sent, _ = exchanges[request]
        if not anchor or serial not in active or request+1 not in samples:
            continue
        _, arrival, departure, _ = exchanges[request+1]
        if not sent < arrival <= departure <= sent+100_000_000:
            continue
        start, end = samples[request+1][:2]
        limit = error+(departure-sent+999)//1000
        offset = anchor-sent
        checked += 1
        conflicts += start-arrival > offset+limit or end-departure < offset-limit
    return dict(offset_checks=checked, offset_conflicts=conflicts)


def analyze_clock(rows, frames, active):
    # B = exchange bracketing a snapshot, H = calibrated driver report,
    # G = guest observation returned with the next request. Ignore startup
    # before listener attachment and the last unreturned shutdown sample.
    host, exchanges, samples, targets, plans = {}, {}, {}, {}, {}
    last = 0
    for row in rows:
        if row.startswith("H "):
            serial, stamp, period, deviation = map(int, row.split()[1:])
            if serial in host or stamp and stamp <= last:
                raise AssertionError("invalid driver clock order")
            host[serial] = stamp, period, deviation
            last = stamp or last
        elif row.startswith("D "):
            request, arrived, cutoff, selected, windows, budget = map(int, row.split()[1:])
            if request in plans:
                raise AssertionError("duplicate selection trace")
            plans[request] = arrived, cutoff, selected, windows, budget
        elif row.startswith("J "):
            request, target = map(int, row.split()[1:])
            if request in targets:
                raise AssertionError("duplicate timing forecast")
            targets[request] = target
        elif row.startswith("B "):
            request, serial, received, sent, source = map(int, row.split()[1:])
            if request in exchanges or received > sent or serial <= 0 or source > serial:
                raise AssertionError("invalid clock exchange")
            exchanges[request] = serial, received, sent, source
        elif row.startswith("G "):
            request, start, end, deadline, uncertainty, anchor = map(int, row.split()[1:])
            if request not in exchanges:
                continue
            if request in samples or not 0 < start <= end:
                raise AssertionError("invalid guest clock order")
            samples[request] = start, end, deadline, uncertainty, anchor

    # Compare the next predicted refresh with the first subsequent driver
    # observation. A missing opportunity must never wrap into a small error.
    stamps = sorted(stamp for stamp, _, _ in host.values() if stamp)
    ordinal, forecasts = {serial: k for k, serial in enumerate(host)}, []
    reports = list(host.values())
    costs, raw, estimates, errors, phase, calibration = [], [], [], [], [], []
    accepted = matched = gaps = 0
    for request, (serial, received, sent, source) in exchanges.items():
        if serial not in active:
            continue
        if not received <= frames[serial] <= sent:
            raise AssertionError("snapshot outside exchange")
        costs.append(sent-received)
        if request not in samples:
            continue
        matched += 1
        start, end, deadline, uncertainty, anchor = samples[request]
        width = end-start-(sent-received)
        if width >= 0:
            raw.append((width+1)//2)
        if anchor:
            estimates.append(uncertainty)
        if not deadline:
            continue
        stamp, period, deviation = host.get(source, (0, 0, 0))
        if (not 0 < stamp <= sent or not 3_000_000 <= period <= 50_000_000 or
                not 0 < anchor <= end or not deviation <= uncertainty <= 250_000 or
                width < 0 or not end < deadline <= end+period+period//1000 or
                not targets and (deadline-anchor+sent-stamp) % period):
            raise AssertionError("unsubstantiated guest prediction")
        target = sent+deadline-anchor
        if targets:
            target = targets.get(request, 0)
            k = ordinal[source]
            if k < 3 or abs(target-sent-(deadline-anchor)) > (deadline-anchor)//999+2:
                raise AssertionError("unmatched clock projection")
            history = reports[k-3:k+1]
            if (any(not stamp or interval != period or dev > 250_000 for stamp, interval, dev in history) or
                    any(not period//2 <= b[0]-a[0] <= 3*period//2 for a, b in zip(history, history[1:]))):
                raise AssertionError("discontinuous forecast history")
            base = sum(report[0]+i*period for i, report in enumerate(reversed(history)))//4
            steps, remainder = divmod(target-base, period)
            if not 1 <= steps <= 5 or remainder:
                raise AssertionError("wrong target refresh")
            # Keep the ordinal even when the first timestamp after the
            # exchange falls on the other side of the projected boundary.
            if k+steps < len(reports) and reports[k+steps][0]:
                forecasts.append(abs(reports[k+steps][0]-target))
        accepted += 1
        calibration.append(deviation)
        index = bisect_right(stamps, sent+end-anchor)
        if index == len(stamps):
            continue
        error = abs(stamps[index]-target)
        errors.append(error)
        if 2*error >= period:
            gaps += 1
        else:
            phase.append(error)
    return dict(active_images=len(active), snapshots=len(costs), matched=matched, predictions=accepted,
                forecast_count=len(forecasts), forecast_error_ms=distribution(forecasts),
                rejected=matched-accepted, snapshot_ms=distribution(costs),
                raw_half_width_ms=distribution(raw), uncertainty_ms=distribution(estimates),
                calibrated_deviation_ms=distribution(calibration), checked=len(errors),
                outside_half_period=gaps, next_report_error_ms=distribution(errors),
                within_half_period_error_ms=distribution(phase),
                **selection_stats(plans, samples, exchanges, active),
                **check_offsets(samples, exchanges, active))


def replay(path, report, keys):
    offered = range(WARM+1, WARM+report["producer"]["sent"]+1)
    rows = path.with_suffix(".present").read_bytes()[:report["presenter_end_bytes"]].decode().splitlines()
    frames, active, edits = observations(rows, offered, keys)
    with path.with_suffix(".log").open() as log:
        result = analyze_clock(log, frames, active)
    replies = [end-start for end, (start, _) in zip(report["key_replies_ns"], report["keys"], strict=True)]
    result.update(key_round_trip_ms=distribution(replies), **edits)
    return result
