# shosai_rar

Pure-Dart RAR 5 reader for the Shōsai reader: bounded enumeration and in-memory
decoding of stored and LZ/Huffman-compressed entries, including solid streams,
multi-volume sets, and the delta, E8/E8E9, and ARM filters.

The format and behavior contract is in [docs/format-spec.md](docs/format-spec.md).
The acceptance suite uses committed fixtures shared by the package, and the
differential property harness generates archives with the RAR authoring tool
and checks them against the reference extractor.

Status: RAR 5 stored and compressed data are supported. RAR 4 and encrypted
archives are reported as unsupported. The compressed stream was verified
against real archives and the reference extractor.
