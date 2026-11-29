# shosai_rar

Pure-Dart RAR 4 and RAR 5 reader for the Shōsai reader: bounded enumeration and
in-memory decoding of stored and LZ/Huffman-compressed entries, including solid
streams, multi-volume sets, RAR 4 AES-128 encryption, and the standard filters.

The format and behavior contract is in [docs/format-spec.md](docs/format-spec.md).
The acceptance suite uses committed fixtures shared by the package, and the
differential property harness generates archives with the RAR authoring tool
and checks them against the reference extractor.

Status: RAR 4 and RAR 5 stored and compressed data are supported, including
RAR 4 AES-128 encrypted data and headers. RAR 5 encryption and RAR 4 PPMd are
reported as unsupported. Compressed streams were verified against real archives
and the reference extractor.

RAR 3 file data carries no password verifier. A missing password is rejected
before reading; for data-only encrypted file data, a decode, size, or checksum
failure is reported as a password error, which can also mean that the data is
corrupt. Encrypted RAR 4 headers are verified by their header checksum; once
that verifies the password, data failures keep their unsupported or corrupt
category.
