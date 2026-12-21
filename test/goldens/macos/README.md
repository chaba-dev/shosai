# macOS golden reference

These pixel-exact baselines use Flutter 3.50.1 from the pinned Nix CI shell on
Apple Silicon macOS 26.7.2 (GitHub's `macos-26-arm64/20261123.0526.1` image).
All nine renders were pixel-identical across CI runs
[47004111172](https://github.com/chaba-dev/shosai/actions/runs/47004111172) and
[47005067055](https://github.com/chaba-dev/shosai/actions/runs/47005067055).

The six Library baselines (`library-*.png`) were later refreshed for the
header margin from CI run
[49134062847](https://github.com/chaba-dev/shosai/actions/runs/49134062847),
on macOS 26.7.3 (GitHub's `macos-26-arm64/20261207.0551.1` image). In that run
the three reader baselines, still the original 26.7.2 captures, matched with
zero changed pixels. That accepts 26.7.3 for these six captures only; it does
not make the two versions generally interchangeable.

The two phone Library baselines (`library-compact-390.png` and
`library-compact-390-ja-t200.png`) were refreshed again for the phone's
one-line format row (RFD 29) from CI run
[50645250056](https://github.com/chaba-dev/shosai/actions/runs/50645250056),
on macOS 26.7.3 (GitHub's `macos-26-arm64/20261215.0569.1` image). Only those
two comparisons failed in that run.

macOS 26.3.1 and 27.2 produced small text-edge rasterization differences with
the same SDK and source. A different host OS is not interchangeable with this
reference environment. Review new captures against this environment before
refreshing the baselines; the comparisons remain exact, without tolerance or
skips for host differences.
