"""Validate cooperative priority against cross-isolate monotonic evidence."""
import json
import pathlib
import statistics
import sys


def check(data):
    events = sorted(data if isinstance(data, list) else data['events'], key=lambda e: e['us'])
    readers = 0
    entry_start = None
    decoded_us = 0
    admitted = 0
    waits = []
    violations = []
    prep_start = prep_end = reading_end = None
    prepared = prepared_at_reading_end = 0
    for e in events:
        kind = e['kind']
        if kind == 'prep-start':
            prep_start = e['us']
        elif kind == 'prep-complete':
            prep_end = e['us']
        elif kind == 'prep-entry-start':
            if readers or entry_start is not None:
                violations.append({'reason': 'prep overlaps foreground or another entry', 'event': e})
            entry_start = e['us']
        elif kind == 'prep-page':
            if entry_start is None:
                violations.append({'reason': 'entry completion without start', 'event': e})
            else:
                decoded_us += e['us'] - entry_start
            entry_start = None
            prepared = e['completed']
        elif kind == 'foreground-acquired':
            if entry_start is not None:
                violations.append({'reason': 'foreground overlaps prep', 'event': e})
            readers += 1
            admitted += 1
            waits.append(e['waitUs'])
        elif kind == 'foreground-release':
            readers -= 1
            if readers < 0:
                violations.append({'reason': 'unbalanced reader release', 'event': e})
        elif kind == 'prep-grant' and (e['readers'] or e['pointers']):
            violations.append({'reason': 'permit while reader/gesture active', 'event': e})
        elif kind == 'driver-mark' and e.get('label') == 'reading-end':
            reading_end = e['us']
            prepared_at_reading_end = prepared
        elif kind in ('prep-error', 'host-error'):
            violations.append({'reason': 'runtime error', 'event': e})
    if readers or entry_start is not None or prep_end is None:
        violations.append({'reason': 'unfinished intervals or preparation'})
    wall_us = prep_end - prep_start if prep_end and prep_start else None
    return {
        'violations': violations, 'foregroundRenders': admitted,
        'admissionWaitMedianMs': statistics.median(waits) / 1000 if waits else None,
        'admissionWaitMaxMs': max(waits) / 1000 if waits else None,
        'prepWallSeconds': wall_us / 1e6 if wall_us is not None else None,
        'entryWorkSeconds': decoded_us / 1e6,
        'betweenEntriesSeconds': (wall_us - decoded_us) / 1e6 if wall_us is not None else None,
        'preparedAtReadingEnd': prepared_at_reading_end if reading_end else None,
        'remainingAfterReadingSeconds': max(0, prep_end - reading_end) / 1e6 if prep_end and reading_end else None,
    }


if __name__ == '__main__':
    results = [{ 'file': str(p), **check(json.loads(p.read_text())) } for p in map(pathlib.Path, sys.argv[1:])]
    print(json.dumps(results, indent=2))
    sys.exit(1 if any(r['violations'] for r in results) else 0)
