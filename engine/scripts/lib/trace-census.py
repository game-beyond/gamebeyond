#!/usr/bin/env python3
"""Normalize Wine debug-channel logs into comparable per-frame call censuses.

    trace-census.py normalize LOG            -> one normalized line per traced call
    trace-census.py census    LOG            -> level/channel/function counts
    trace-census.py perframe  LO HI n_lo n_hi -> calls per frame, LO/HI censuses
    trace-census.py compare   A B --labels x,y -> per-frame counts side by side

A Wine trace line is `<tid>:<level>:<channel>:<function> <arguments>`, where the
thread id, every pointer and every handle differ between two runs of the same
program. `normalize` rewrites those fields to fixed tokens for manual log
inspection. The machine-readable census deliberately counts only
level/channel/function identities; it does not compare arguments.

`perframe` exists because a trace log cannot be split into frames: there is no
frame marker on any channel.  Instead the same probe is traced twice at two
frame counts and the counts are differenced. This removes fixed work only when
that work is stable between the two processes; a discarded warm-up reduces
cold-start asymmetry but cannot prove identical startup behavior:

    per-frame calls = (count_hi - count_lo) / (frames_hi - frames_lo)

A negative or fractional result is reported as-is rather than rounded away. It
can indicate polling, unstable fixed work, or another call that is not made a
fixed number of times per frame.
"""
import argparse
import collections
import re
import sys

# `0110:trace:d3d11:d3d11_device_context_Draw iface 0x..., ...`, optionally with
# a process id ahead of the thread id.
LINE = re.compile(
    r'^(?:[0-9a-f]{2,8}:)?[0-9a-f]{2,8}:'
    r'(?P<level>trace|warn|fixme|err):'
    r'(?P<channel>[A-Za-z0-9_]+):'
    r'(?P<function>[A-Za-z0-9_.$@?]+)'
    r'(?P<args>.*)$'
)

# Order matters: addresses before bare numbers, or 0x7f… loses its prefix.
SUBSTITUTIONS = (
    (re.compile(r'0x[0-9a-fA-F]+'), '<ptr>'),
    (re.compile(r'\b[0-9]+\.[0-9]+\b'), '<float>'),
    (re.compile(r'\b[0-9]{5,}\b'), '<num>'),
    (re.compile(r'/[^\s",]{4,}'), '<path>'),
    (re.compile(r'\s+'), ' '),
)


def normalize_args(args):
    for pattern, replacement in SUBSTITUTIONS:
        args = pattern.sub(replacement, args)
    return args.strip()


def parse(path):
    """Yield (level, channel, function, normalized_args) for each traced call."""
    with open(path, 'r', errors='replace') as handle:
        for raw in handle:
            match = LINE.match(raw.rstrip('\r\n'))
            if match:
                yield (match.group('level'), match.group('channel'),
                       match.group('function'), normalize_args(match.group('args')))


def census(path):
    counts = collections.Counter()
    for level, channel, function, _ in parse(path):
        counts[(level, channel, function)] += 1
    return counts


def read_census(path):
    counts = collections.Counter()
    with open(path) as handle:
        for line in handle:
            fields = line.rstrip('\n').split('\t')
            if len(fields) != 4 or fields[0] == 'level':
                continue
            counts[(fields[0], fields[1], fields[2])] += int(fields[3])
    return counts


def write_census(counts, out):
    out.write('level\tchannel\tfunction\tcount\n')
    for (level, channel, function), n in sorted(counts.items(),
                                                key=lambda kv: (-kv[1], kv[0])):
        out.write('%s\t%s\t%s\t%d\n' % (level, channel, function, n))


def read_perframe(path):
    rows = {}
    with open(path) as handle:
        for line in handle:
            fields = line.rstrip('\n').split('\t')
            if len(fields) != 6 or fields[0] == 'level':
                continue
            rows[(fields[0], fields[1], fields[2])] = float(fields[5])
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest='mode', required=True)

    p = sub.add_parser('normalize'); p.add_argument('log')
    p = sub.add_parser('census');    p.add_argument('log')
    p = sub.add_parser('perframe')
    p.add_argument('lo'); p.add_argument('hi')
    p.add_argument('frames_lo', type=int); p.add_argument('frames_hi', type=int)
    p = sub.add_parser('compare')
    p.add_argument('a'); p.add_argument('b')
    p.add_argument('--labels', default='a,b')
    args = parser.parse_args()

    if args.mode == 'normalize':
        for level, channel, function, rest in parse(args.log):
            print('%s:%s:%s %s' % (level, channel, function, rest))
        return 0

    if args.mode == 'census':
        write_census(census(args.log), sys.stdout)
        return 0

    if args.mode == 'perframe':
        span = args.frames_hi - args.frames_lo
        if span <= 0:
            sys.stderr.write('perframe: frames_hi must exceed frames_lo\n')
            return 2
        lo, hi = read_census(args.lo), read_census(args.hi)
        print('level\tchannel\tfunction\tcount_lo\tcount_hi\tper_frame')
        for key in sorted(set(lo) | set(hi)):
            a, b = lo[key], hi[key]
            print('%s\t%s\t%s\t%d\t%d\t%.4f' % (key + (a, b, (b - a) / span)))
        return 0

    # compare
    label_a, label_b = (args.labels.split(',') + ['a', 'b'])[:2]
    a, b = read_perframe(args.a), read_perframe(args.b)
    print('level\tchannel\tfunction\t%s\t%s\tdelta' % (label_a, label_b))
    differing = 0
    for key in sorted(set(a) | set(b)):
        va, vb = a.get(key, 0.0), b.get(key, 0.0)
        if abs(va - vb) > 1e-9:
            differing += 1
        print('%s\t%s\t%s\t%.4f\t%.4f\t%+.4f' % (key + (va, vb, va - vb)))
    sys.stderr.write('compare: %d of %d call sites differ per frame\n'
                     % (differing, len(set(a) | set(b))))
    return 0


if __name__ == '__main__':
    sys.exit(main())
