# macOS golden reference

These pixel-exact baselines use Flutter 3.50.1 from the pinned Nix CI shell on
Apple Silicon macOS 26.7.2 (GitHub's `macos-26-arm64/20261123.0526.1` image).
All nine renders were pixel-identical across CI runs
[47004111172](https://github.com/chaba-dev/shosai/actions/runs/47004111172) and
[47005067055](https://github.com/chaba-dev/shosai/actions/runs/47005067055).

macOS 26.3.1 and 27.2 produced small text-edge rasterization differences with
the same SDK and source. A different host OS is not interchangeable with this
reference environment. Review new captures against this environment before
refreshing the baselines; the comparisons remain exact, without tolerance or
skips for host differences.
