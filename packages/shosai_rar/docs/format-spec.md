# RAR 4.x and 5.x decoding — format and behavior specification

Status: specification for a clean-room reader. It describes the
container, compression streams, encryption, and required reader behavior from
the public RAR 5.0 technote, the RAR 4.x TechNote, published algorithm
descriptions, and black-box observation of archives produced by the RAR
authoring tool. It is not a description of any particular implementation.

Scope: reading RAR 5.0 and RAR 4.x archives (compression version 29), including
stored, LZ/Huffman, and PPMd entries, solid streams, multi-volume sets,
encrypted file data, encrypted headers, and the standard post-processing
transforms. Out of scope: archive writing, repair, RAR 1.5/2.0 compression,
self-extracting stubs, and password recovery.

How to use this document: give it, the committed fixtures, and the property
harness to an implementer who has not read an existing RAR decoder. The
implementer should work from the format descriptions, the public references,
and the acceptance suite, and should not consult another decoder's source.
Record any behavior that the document does not pin down, and add it here before
relying on it. The property suite is the acceptance gate, not a substitute for
the written contract.

## 1. Conventions

- Fixed integers are little-endian: `u8`, `u16`, `u32`, `u64`.
- `vint` is a variable-length unsigned integer: seven data bits per byte, bit 7
  is the continuation flag, least-significant group first. At most ten bytes
  for a 64-bit value; the tenth byte must be zero, and a larger value is
  corruption. Leading `0x80` bytes are valid zero padding.
- `crc32` is the reflected IEEE polynomial `0xEDB88320`, initial value
  `0xFFFFFFFF`, final XOR `0xFFFFFFFF`.
- `rar4HeaderCrc` is the low 16 bits of the standard `crc32` over the header
  bytes starting at the header type and ending at the end of the header.
- A bit reader is MSB-first: the next bit is the most significant unread bit of
  the current byte. Reads past the end return zero bits. `read(n)` returns the
  next `n` bits as an integer; `skip(n)` advances.
- `[field]` means the field is optional. `...` means variable-length data.

## 2. RAR 5.0 container

### 2.1 Signature and layout

Signature: `52 61 72 21 1A 07 01 00` (8 bytes).

```
[SFX stub]
signature
[archive encryption header]
main archive header
[service headers]
file header, [service headers for that file]
...
[end of archive header]
```

### 2.2 Block header

| Field | Type | Notes |
| --- | --- | --- |
| header CRC32 | u32 | CRC32 of everything from `header size` through the end of the extra area |
| header size | vint | size from `header type` through the extra area; at most 3 bytes (2 MiB) |
| header type | vint | 1 main, 2 file, 3 service, 4 archive encryption, 5 end |
| header flags | vint | see below |
| [extra size] | vint | present when flag `0x0001` |
| [data size] | vint | present when flag `0x0002` |
| ... | | type-specific fields |
| [extra area] | | records; ends at the end of the header |
| data area | | `data size` bytes, not covered by header CRC or header size |

Header flags:

| Flag | Meaning |
| --- | --- |
| `0x0001` | extra area present |
| `0x0002` | data area present |
| `0x0004` | unknown block may be skipped |
| `0x0008` | data continues from the previous volume |
| `0x0010` | data continues in the next volume |
| `0x0020` | block depends on the preceding file |
| `0x0040` | preserve child block |

Extra area: a sequence of records. Each record is `size: vint` (bytes from
`type` to the end of the record), `type: vint`, then `size - len(type)` bytes of
data. Unknown record types are skipped. The type-specific fields end where the
extra area begins; a field read may not consume extra-record bytes.

### 2.3 Main archive header

After the common fields: `archive flags: vint`, then `volume number: vint` when
`archive flags & 0x0002`.

| Flag | Meaning |
| --- | --- |
| `0x0001` | archive is part of a multi-volume set |
| `0x0002` | volume number is present |
| `0x0004` | solid archive |
| `0x0008` | recovery record present |
| `0x0010` | locked |

Extra records of interest: locator (`1`) and metadata (`2`); a reader may skip
both.

End header: after the common fields, `archive flags: vint`; bit `0x0001` means
the archive continues in the next volume.

### 2.4 File and service headers

Common fields: `header type`, `header flags`, optional extra/data sizes, then:

| Field | Type | Notes |
| --- | --- | --- |
| file flags | vint | see below |
| unpacked size | vint | |
| attributes | vint | |
| [mtime] | u32 | present when `file flags & 0x0002`; Unix seconds |
| [data CRC32] | u32 | present when `file flags & 0x0004` |
| compression info | vint | see 2.5 |
| host OS | vint | 0 Windows, 1 Unix |
| name length | vint | |
| name | bytes | UTF-8 |
| extra area | | starts at `header end - extra size` |

File flags:

| Flag | Meaning |
| --- | --- |
| `0x0001` | directory |
| `0x0002` | mtime present |
| `0x0004` | CRC32 present |
| `0x0008` | unpacked size unknown; a bounded reader should reject it unless it can stream under a limit |

Split flags are header flags `0x0008` (continues previous) and `0x0010`
(continues next).

Extra records:

| Type | Meaning | Data |
| --- | --- | --- |
| `1` | file encryption | `version: vint` (0), `flags: vint`, `lg2: u8`, salt 16, IV 16, [pswcheck 8, checksum 4] |
| `2` | file hash | `hash type: vint`; type 0 is BLAKE2sp, 32 bytes. Verify it when present. |
| `3` | high-resolution time | flags (`0x01` Unix time, `0x02` mtime, `0x04` ctime, `0x08` atime, `0x10` Unix nanoseconds); present times in mtime/ctime/atime order as 4-byte Unix seconds or 8-byte Windows FILETIMEs, then a 4-byte nanosecond fraction for each present time when `0x10` is set |
| `4` | version | flags, version |
| `5` | filesystem redirection | link target |
| `6` | Unix owner | names/ids |
| `7` | service data | bytes |

Encryption flags: `0x0001` password check present, `0x0002` use MAC for the
data checksum. Salt is 16 bytes; IV is 16 bytes.

### 2.5 Compression info

`compInfo` bit layout:

| Bits | Meaning |
| --- | --- |
| 0..5 | compression version: 0 = RAR 5.0, 1 = RAR 7.0, others unsupported |
| 6 | solid |
| 7..9 | method: 0 stored, 1..5 compressed |
| 10..14 (v50) / 10..18 (v70) | dictionary exponent |
| 15..19 (v70) | dictionary fraction, in 1/32 units |
| 20 | RAR 7 header with RAR 5 compression; clear the v70 flag |

Dictionary size:

```
v50: dict = 0x20000 << ((compInfo >> 10) & 0x0F)
v70: dict = 0x20000 << ((compInfo >> 10) & 0x1F)
     dict += dict / 32 * ((compInfo >> 15) & 0x1F)
     if compInfo & 0x00100000: version = v50
```

A reader must reject dictionaries above its admission limit. The minimum
working window is 256 KiB.

### 2.6 Archive encryption header

After the common fields: `version: vint` (0 = AES-256), `flags: vint`,
`lg2: u8`, salt 16, then if `flags & 0x0001`: `pswcheck 8`, `checksum 4`.

Every header after this one is preceded by a 16-byte AES-CBC IV; the header
plaintext is padded to a 16-byte boundary with arbitrary bytes. The header CRC
covers the plaintext header. The header is encrypted with the archive key.

### 2.7 Encryption

Password bytes are UTF-8. PBKDF2-HMAC-SHA256 with the 16-byte salt and
`1 << lg2` iterations produces a 32-byte AES key. Continue the same PBKDF2
block for 16 more iterations to obtain a 32-byte hash key, and 16 more for a
32-byte password-check value. The stored 8-byte check is the XOR of the 32
check bytes, byte `i` XORed into position `i mod 8`. The accompanying 4-byte
checksum is the first four bytes of SHA-256 of the stored 8-byte check; if it
does not match, ignore the check and let data or header validation decide.

Archive-header keys are derived while opening the archive. File keys are
derived only when the entry is read, so opening a large encrypted archive does
not run one KDF per entry.

Encrypted file data uses AES-256-CBC with the file's IV; the packed data is
padded to a 16-byte boundary. Only complete 16-byte blocks are decrypted; the
trailing partial block is ignored.

When the file encryption flags use a MAC, the stored 4-byte checksum is
`HMAC-SHA256(hashKey, littleEndian32(crc32))` XOR-folded into 32 bits: XOR
digest byte `i` into bit position `(i mod 4) * 8`.

### 2.8 Compressed stream

The packed data is a sequence of chunks. A chunk header is byte-aligned:

| Field | Type | Notes |
| --- | --- | --- |
| flags | u8 | bits 0..2: used bits in the last data byte minus 1; bits 3..4: size byte count minus 1; bit 6: last chunk; bit 7: alphabets present |
| checksum | u8 | `0x5A ^ flags ^ size ^ (size >> 8) ^ (size >> 16)` |
| size | 1..3 bytes | little-endian payload size |

The payload begins immediately after the header. `dataStart + size - 1` is the
last payload byte, and `usedBits` is the number of valid bits in it. The declared
payload must fit inside the packed data; a size that runs past it is corruption.
The decoder reads a header when it reaches the end of a chunk and needs the next
symbol. A `last` chunk ends the stream there; otherwise the next header follows.
A header whose size field would need four bytes, or whose checksum does not
match, is corruption. A stream is complete only after a chunk with the `last`
flag; a missing or invalid final header is corruption even when the expected
output bytes are already complete.

A symbol or a table may read past the current chunk's last payload byte. Such
reads continue through the packed bytes and are zero past the end of the packed
data; the chunk boundary only decides when the next header is read between
symbols. RAR's encoder can emit a final table that overruns its chunk, so the
decoder must tolerate this rather than reject the stream at the boundary.

If alphabets are present, read 20 four-bit code lengths for the length
alphabet. A length of 15 introduces a zero run: read another four-bit value;
zero means a literal 15, otherwise the run length is that value plus 2. Build
the canonical Huffman table.

Then read one continuous sequence of 430 code lengths (446 for v70) and split
it into the main 306 literal/length symbols, 64 distance symbols (80 for v70),
16 low-distance symbols, and 44 repeat-length symbols, in that order. Symbols
are encoded with the length alphabet; values 0..15 are literal code lengths; 16
repeats the previous length 3..10 times; 17 repeats the previous length 11..138
times; 18 writes zero 3..10 times; 19 writes zero 11..138 times. (The
repeat-count widths are 3 bits for 16/18 and 7 bits for 17/19.) The repeat codes
operate on the whole 430-entry sequence, so a repeat at the start of the
distance, low-distance, or repeat alphabet can copy the last length of the
preceding alphabet. A repeat at sequence position 0 is invalid.

Canonical Huffman decoding: count symbols per code length; compute the first
code and the first symbol index for each length; decode by reading bits until
the prefix falls inside a length's code range; the symbol is the corresponding
entry in the length-ordered symbol list. A final table may be over-subscribed
or may run past the last chunk; build the table as described and pad missing
bits with zero rather than rejecting the stream.

Symbols:

| Symbol | Meaning |
| --- | --- |
| 0..255 | literal byte |
| 256 | filter/transform record |
| 257 | repeat the last match length with distance `recent[0]` |
| 258..261 | promote `recent[0..3]` to the front, then read a length slot from the repeat alphabet |
| 262.. | length/distance match |

Length from slot:

```
len = 2
if slot < 8: len += slot
else: bits = slot / 4 - 1; len += (4 | (slot & 3)) << bits; len += read(bits)
```

The same formula applies to the slot read from the repeat alphabet; do not add
a constant to the slot.

Distance:

```
slot = read(distance alphabet)
if slot < 4: dist = 1 + slot; bits = 0
else: bits = slot / 2 - 1; dist = 1 + ((2 | (slot & 1)) << bits)
if bits > 0:
  if bits >= 4:
    if bits > 4: dist += read(bits - 4) << 4
    dist += read(low-distance alphabet)
  else: dist += read(bits)
if dist > 0x100: len++
if dist > 0x2000: len++
if dist > 0x40000: len++
```

Only the `bits - 4` high bits above the low-distance nibble are stored; do not
consume a full 32- or 64-bit word for them.

Maintain four recent distances. A normal match shifts all four entries and
inserts its distance at the front. Symbol 257 leaves the list and the last
length unchanged. Symbols 258..261 move the selected entry to the front and
shift only the entries that were above it; entries after the selected one keep
their values. Initialize the list to `-1` at the start of a solid stream. The
window is circular of the declared dictionary size. A distance greater than the
bytes produced so far is only valid after the window has wrapped at least once;
otherwise copy zero bytes. Overlapping matches copy byte by byte.

Filter record: `block start` and `block length` each begin with a 2-bit field
holding the byte count minus one, followed by 1..4 little-endian bytes. Then
read `type` (3 bits). For type 0 (delta), read `channels - 1` in 5 bits. The
filter starts at `currentWritePosition + blockStart`; its absolute file offset
is `produced + blockStart - fileStart`, not a modulo-window position. A filter
block that starts before the file or ends past it is skipped after its fields
are consumed. Apply filters after the file's raw bytes are decoded:

- Delta: copy the block first. For each channel from 0 to `channels - 1`, walk
  destination positions `start + channel`, `start + channel + channels`, ... and
  consume source bytes sequentially from the copy in that channel-major order:
  `previous = (previous - source[sourcePos++]) & 0xFF`. The source cursor does
  not restart for each channel.
- E8/E8E9: scan for `0xE8` (and `0xE9` for E8E9); read a 32-bit little-endian
  address and rewrite it:

  ```
  offset = (position + fileOffset) % 0x1000000
  addr = le32(data + position)
  if addr & 0x80000000:
    if ((addr + offset) & 0x80000000) == 0: addr = (addr + 0x1000000) & 0xFFFFFFFF
  else:
    if ((addr - 0x1000000) & 0x80000000) != 0: addr = (addr - offset) & 0xFFFFFFFF
  write le32(addr)
  position += 4
  ```

- ARM: for each 4-byte group with `byte[3] == 0xEB`, subtract
  `(fileOffset + position) / 4` from the 24-bit little-endian value.

Solid streams: a file with the solid flag continues the previous file's window,
alphabets, recent distances, last length, and first-window state. A non-solid
file resets them. Each file starts a fresh bit stream and chunk header. A
zero-size file with no packed data returns empty without processing; a zero-size
file that carries a chunk still processes its tables and symbols, because the
next solid file depends on them. Decoding continues to the end of the packed
stream even after the declared file size is filled: output is truncated at the
declared size, but matches advance the window and update the recent-distance and
last-length state by their full length. Filters are per file and never cross
solid file boundaries.

### 2.9 Multi-volume sets

Volumes are read in order. A file block with split-before continues the
previous file; split-after says the next volume continues it. Concatenate the
packed segments in order. Each part except the last stores the CRC of its own
packed segment; the last part stores the CRC of the unpacked file, so the entry
uses the last part's CRC. The archive encryption key and file IV are taken from
the first part; the ciphertext is one continuous CBC stream across volume
boundaries.

## 3. RAR 4.x container (version 29)

### 3.1 Signature and layout

Signature: `52 61 72 21 1A 07 00` (7 bytes).

```
[SFX stub]
signature
main header
file header, [service headers]
...
end header
```

### 3.2 Block header

| Field | Type | Notes |
| --- | --- | --- |
| header CRC | u16 | low 16 bits of CRC32 over bytes from `type` to the end of the header |
| type | u8 | `0x73` main, `0x74` file, `0x7A` service, `0x7B` end |
| flags | u16 | see below |
| header size | u16 | |
| [add size] | u32 | present when `flags & 0x8000` |
| ... | | type-specific |
| data | | `pack size` bytes |

Block flags: `0x0001` split before, `0x0002` split after, `0x0004` password,
`0x0008` comment, `0x0010` solid, `0x00E0` window/directory mask,
`0x0100` large, `0x0200` Unicode name, `0x0400` salt, `0x0800` version,
`0x1000` extended time, `0x8000` long block.

### 3.3 Main header

After the common fields: `high position` u16, `position` u32. Main flags:
`0x0001` volume, `0x0002` comment, `0x0004` lock, `0x0008` solid,
`0x0010` new numbering, `0x0020` AV, `0x0040` recovery record,
`0x0080` encrypted headers, `0x0100` first volume.

End header: common flags bit `0x0001` means the next volume follows, `0x0002`
means a data CRC follows, `0x0004` reserves recovery space, and `0x0008` means
a 16-bit volume number follows (after the optional data CRC).

### 3.4 File and service headers

| Field | Type | Notes |
| --- | --- | --- |
| pack size low | u32 | |
| unpacked size low | u32 | |
| host OS | u8 | 0 DOS, 1 OS/2, 2 Windows, 3 Unix, 4 macOS, 5 BeOS |
| data CRC32 | u32 | |
| DOS time | u32 | |
| unpack version | u8 | 29 for the supported LZ format |
| method | u8 | `0x30` stored, `0x31..0x35` compressed |
| name size | u16 | |
| attributes | u32 | |
| [pack size high] | u32 | present when `flags & 0x0100` |
| [unpacked size high] | u32 | present when `flags & 0x0100` |
| name | bytes | |
| [service subdata] | | service headers only, before the salt |
| [salt] | 8 bytes | present when `flags & 0x0400` |
| [extended time] | | present when `flags & 0x1000`; a 16-bit flags word, optional 4-byte DOS times for ctime/atime, and 1..3 remainder bytes per selected timestamp |

Window size is `0x10000 << ((flags & 0x00E0) >> 5)`; `0x00E0` means directory.
A non-stored file with an unpack version other than 29 is unsupported. An
unpacked size of `0xFFFFFFFF` means unknown; a bounded reader should reject it
unless it can stream under a limit.

Name encoding: the name field is an ANSI byte prefix terminated by `0x00`,
followed by a Unicode tail. If the Unicode flag is clear, decode the prefix as
Latin-1. Otherwise the tail starts with a high byte, then two-bit flags per
symbol:

| Flag | Meaning |
| --- | --- |
| 0 | next tail byte is a literal |
| 1 | next tail byte plus `highByte << 8` |
| 2 | next two tail bytes as a UTF-16LE code unit |
| 3 | run length: low 7 bits plus 2; if bit 7 set, next byte is a correction; copy that many ANSI bytes (with correction) plus `highByte << 8` |

### 3.5 Encryption

RAR 3 encryption uses a deliberately non-standard SHA-1. The password is
converted to UTF-16LE code units, followed by the file's 8-byte salt. Hash the
material and a three-byte little-endian round index for `0x40000` rounds. The
non-standard part is that after hashing a 64-byte block, the implementation
writes the final sixteen message-schedule words (the words for rounds 64..79)
back into the input block in little-endian order; later rounds therefore hash
mutated material. The same mutation applies to the first partial block held in
the hash context. This behavior is required for compatibility.

Every `0x40000 / 16` rounds, snapshot the hash and record the low byte of digest
word 4 as the next IV byte. The final digest words, low byte first, form the
16-byte AES-128 key. Decrypt with AES-128-CBC.

Encrypted headers: after the unencrypted main header, each header is preceded
by an 8-byte salt and its `header size` bytes are encrypted and padded to a
16-byte boundary. A wrong password usually shows up as an implausible header
size or a header CRC mismatch; report it as a password error. A valid header
that exceeds the configured header budget is a limit error, not a credential
error.

RAR 3 file data has no password verifier. A missing password is rejected before
reading. For encrypted file data, a decode, size, or CRC failure is reported as
a password error; without a verifier, the same error can also mean corrupt data.
The encrypted header CRC still proves the password when headers are encrypted.

### 3.6 Compressed stream

The packed data starts with a table header. Align to a byte; read 16 bits:

- bit `0x8000`: PPMd variant H block. Consume the bit, then read seven flags.
  If flag `0x20` is set, read the model memory byte and order from the low five
  flag bits; if flag `0x40` is set, read a new escape byte. The range decoder
  starts at the next byte. Escape `0` ends the PPMd block and a new table
  header follows; `1` emits the escape byte; `2` ends the file; `3` carries an
  embedded filter program, which this reader rejects as unsupported; `4`
  carries a 24-bit distance plus 2 and a length plus 32; `5` carries a
  distance-1 RLE length plus 4. A model created by one block persists across
  solid files and blocks until a block requests a new model.
- bit `0x4000`: if clear, zero the old code-length table.
- skip two bits.

Read 20 four-bit code lengths with the same 15/zero-run encoding as RAR 5, and
build the length alphabet. Then read 404 table entries (299 literal/length,
60 distance, 17 low-distance, 28 repeat-length). Values 0..15 are added to the
old table entry modulo 16; 16 repeats the previous entry 3..10 times; 17
repeats the previous entry 11..138 times; 18 writes zero 3..10 times; 19 writes
zero 11..138 times. Save the new table as the old table.

Symbols:

| Symbol | Meaning |
| --- | --- |
| 0..255 | literal |
| 256 | end of block |
| 257 | filter program |
| 258 | repeat last match length with `recent[0]` |
| 259..262 | repeat distance `recent[0..3]`, then a length from the repeat alphabet |
| 263..270 | short distance |
| 271.. | length/distance |

Length base and extra bits for symbols 271.. (28 entries):

```
base: 0 1 2 3 4 5 6 7 8 10 12 14 16 20 24 28 32 40 48 56 64 80 96 112 128 160 192 224
bits: 0 0 0 0 0 0 0 0 1  1  1  1  2  2  2  2  3  3  3  3  4  4  4   4   5   5   5   5
```

Distance slots 0..59 are generated from the run lengths
`4,2,2,2,2,2,2,2,2,2,2,2,2,2,2,2,14,0,12`; slot `i` has base `distance` and
`bits = bitLength`, with `distance` advanced by `1 << bitLength` for each slot.
For slots above 9, the low four bits of the distance come from the low-distance
alphabet, with a repeat mechanism: a low-distance symbol of 16 reuses the
previous low distance for 15 following distances.

Short distances use bases `0,4,8,16,32,64,128,192` and bits
`2,2,3,4,5,6,6,6`; the match length is 2.

If a distance is at least `0x2000`, increment the length; at least `0x40000`,
increment again. Maintain four recent distances and the last length.

End of block: read one bit; if set, a new table follows. Otherwise read a
second bit: if set, a new table follows and the stream continues; if clear, the
file ends. A new table resets the low-distance repeat state.

Filters: symbol 257 introduces a filter program. Read the first byte; its low
three bits select the program length (7 means one more byte plus 7, 8 means a
16-bit length). Read that many bytes. The first byte's flags select: filter
position (0 resets the filter list), block start (add 258 when bit 6),
block length (bit 5), and initial parameters (bit 4). Variable-length fields
use this encoding: two high bits `00` → 4-bit value; `01` → 8-bit value (14-bit
zero-extended form when the middle bits are zero); `10` → 16-bit; `11` →
32-bit.

A new program is identified by its CRC32 and length:

| CRC32 | Length | Transform |
| --- | --- | --- |
| `0xAD576887` | 53 | E8 |
| `0x3CD7E57E` | 57 | E8/E9 |
| `0x3769893F` | 120 | Itanium (unsupported) |
| `0x0E06077D` | 29 | delta |
| `0x1C2C5DC8` | 149 | RGB |
| `0xBC85E701` | 216 | audio |

Filter parameters: `R[0]` channels or width, `R[1]` red position, `R[4]` block
length, `R[6]` file offset (set to the block's absolute file offset). Delta,
RGB, audio, and E8/E8E9 are applied to the decoded block; their formulas are
the standard RAR transforms:

- Delta: same channel de-interleave as RAR 5.
- RGB: with `width = R[0] - 3` and `redPosition = R[1]`, for each of three
  channels and each position `i`:

  ```
  if i >= width + 3:
    upper = out[i - width]; upperLeft = out[i - width - 3]
    predicted = prev + upper - upperLeft
    pa = |predicted - prev|; pb = |predicted - upper|; pc = |predicted - upperLeft|
    if pa <= pb && pa <= pc: predicted = prev
    elif pb <= pc: predicted = upper
    else: predicted = upperLeft
  else: predicted = prev
  prev = out[i] = (predicted - source[sourcePos++]) & 0xFF
  ```

  Then for `i = redPosition; i < length - 2; i += 3`: add `out[i + 1]` to
  `out[i]` and `out[i + 2]`.
- Audio: for each channel, with `prev = prevDelta = d1 = d2 = d3 = 0`,
  `k1 = k2 = k3 = 0`, and seven difference counters:

  ```
  d3 = d2; d2 = prevDelta - d1; d1 = prevDelta
  predicted = ((8 * prev + k1 * d1 + k2 * d2 + k3 * d3) >> 3) & 0xFF
  cur = source[sourcePos++]
  predicted = (predicted - cur) & 0xFF
  out[i] = predicted
  prevDelta = signed8(predicted - prev)
  prev = predicted
  d = signed8(cur) << 3
  dif[0] += |d|; dif[1] += |d - d1|; dif[2] += |d + d1|
  dif[3] += |d - d2|; dif[4] += |d + d2|; dif[5] += |d - d3|; dif[6] += |d + d3|
  every 32 bytes: choose the smallest dif index 0..6, reset dif
    index 1: k1-- (floor -16); 2: k1++ (ceiling 16)
    index 3: k2-- (floor -16); 4: k2++ (ceiling 16)
    index 5: k3-- (floor -16); 6: k3++ (ceiling 16)
  ```

  `signed8(x)` is the low byte of `x` interpreted as a signed 8-bit value.
- E8/E8E9: same as RAR 5.

Filters are per file; their program list, last filter index, and last lengths
persist across solid files, but the pending application stack is cleared for
each file. A filter list reset occurs when a filter record carries position 0.

Solid streams: window, alphabets, recent distances, and last length persist; a
non-solid file resets them. Zero-size files still process their table stream.
The low-distance repeat state resets whenever a new table is read.

### 3.7 Multi-volume sets

Same segment model as RAR 5. Each part has its own pack size; concatenate the
parts in order. Parts except the last store the CRC of their packed segment;
the last part stores the unpacked file CRC, which is the entry's CRC. For
encrypted sets the ciphertext is one continuous CBC stream; the file salt comes
from the first part.

## 4. Reader behavior contract

### 4.1 API contract

The acceptance tests use this public surface. Internal design is free; these
names and semantics are the contract.

```dart
abstract class RarByteSource {
  int get length;
  Uint8List read(int offset, int length);
}

class RarBytes implements RarByteSource {
  RarBytes(Uint8List bytes);
}

class RarLimits {
  const RarLimits({
    int maxEntries = 4096,
    int maxEntryBytes = 64 * 1024 * 1024,
    int maxTotalBytes = 512 * 1024 * 1024,
    int maxPackedBytes = 512 * 1024 * 1024,
    int maxHeaderBytes = 2 * 1024 * 1024,
    int maxDictionaryBytes = 64 * 1024 * 1024,
    int maxPasswordIterationExponent = 20,
    int maxPasswordKdfPairs = 16,
  });
}

enum RarFormat { rar4, rar5 }

class RarArchive {
  static RarArchive open(
    List<RarByteSource> volumes, {
    String? password,
    RarLimits limits = const RarLimits(),
  });
  static RarArchive fromBytes(
    Uint8List bytes, {
    String? password,
    RarLimits limits = const RarLimits(),
  });
  RarFormat get format;
  List<RarEntry> get entries;
  bool get isEncrypted;
  RarLimits get limits;
}

class RarEntry {
  String get name;        // '/' separators, UTF-8 / Unicode decoded
  int get size;           // declared unpacked size
  int get packedSize;     // packed bytes across volumes
  bool get isDirectory;
  bool get isEncrypted;
  bool get isSolid;
  int? get crc32;         // stored CRC or RAR 5 MAC
  DateTime? get modified;
  Uint8List read();       // decodes; solid state is kept by the archive
}

sealed class RarException implements Exception {
  String get message;
}
class RarFormatException extends RarException {}
class RarUnsupportedException extends RarException {}
class RarCorruptException extends RarException {}
class RarPasswordException extends RarException {}
class RarLimitException extends RarException {}
```

- Open an ordered list of volume byte sources plus an optional password.
- Enumerate entries in archive order. Directory entries are included and carry
  `isDirectory`; service and metadata blocks are not entries.
- Read an entry to a bounded byte buffer. No extraction to disk, no external
  process, no writes.
- Expose name, unpacked size, packed size, directory flag, encryption flag,
  solid flag, stored checksum (if any), and modification time.

### 4.2 Solid reads

A solid entry can only be decoded after the preceding entries of its solid
group. The reader may keep a cursor and decoder state so sequential reads are
linear. Reading an earlier entry restarts the group from its first non-solid
entry. Reading a later entry decodes and discards the intermediate outputs.
Zero-size entries must still update the stream state.

### 4.3 Multi-volume order

Volumes are supplied first to last. Missing, extra, or out-of-order volumes
must fail with a typed error, not return partial data. Validate volume numbers
when the format records them.

### 4.4 Admission limits

Check declared sizes, header sizes, entry counts, total bytes, packed bytes,
dictionary size, the RAR 5 password KDF exponent, and distinct RAR 4/5
password salts before allocation or key derivation. Default limits: 4096
entries, 64 MiB unpacked per entry, 512 MiB unpacked total, 512 MiB packed per
entry, 2 MiB header, 64 MiB dictionary, KDF exponent 20, and 16 distinct
salt/exponent pairs. A read that would exceed a limit throws a limit error.

RAR 4 encrypted headers and file data share one salt-key cache and one
`maxPasswordKdfPairs` budget across all volumes. Check the budget before deriving
a new key, at open for headers and at read for file data. Reusing a salt does
not consume another slot. Updating an encrypted archive can leave file salts
from an earlier authoring session, so do not assume every salt is the same.

### 4.5 Errors

| Condition | Error |
| --- | --- |
| bad signature, impossible structure | format |
| valid structure, unsupported feature (old algorithms, SFX, PPMd embedded filters, Itanium filter) | unsupported |
| CRC/header/truncation mismatch | corrupt |
| missing or wrong password | password |
| admission limit exceeded | limit |

Encrypted headers are checked at open; encrypted file data at read. A wrong
password must never be reported as successful decoding. Because RAR 3 file data
has no password verifier, a non-empty data-only encrypted entry that fails
decoding or checksum validation is reported as a password error even though
corruption is also possible. When encrypted headers have verified the password,
file-data failures keep their real category (unsupported or corrupt) instead of
being rewritten as password errors. An encrypted empty entry with no packed
payload still requires a password but cannot be verified.

### 4.6 Checksums

Verify header CRCs, the file size, and the stored CRC/MAC when present.
Truncated archives must fail closed: if the last volume ends before its end
block, or a block's data extends past the volume, report corruption.

## 5. Acceptance suite

A conforming implementation must pass:

1. The committed fixture matrix: RAR 4/5, stored/compressed/solid/multipart,
   encrypted data, encrypted headers, UTF-8 names, empty files, filters, and
   PPMd, including allocator exhaustion/restart and byte preservation during
   statistics shrinking, relocation, and block release.
2. The differential property matrix: 87 fixed cases (format × level × solid ×
   multipart × encryption, plain and encrypted BLAKE2 hashes including split
   volumes, PPMd plain/solid/mixed/encrypted-header cases, 1 MiB PPMd allocator
   pressure, rescaling, shrink-policy, glue-frontier, and text-boundary cases,
   a 16 MiB PPMd glue-cap case, and a RAR 4 64 KiB dictionary/window case),
   plus seeded random cases.
   Every case compares entry bytes, names, sizes, CRC, timestamps,
   solid/encryption flags, and archive format against the source files and the
   reference extractor.
3. Negative cases: missing/wrong password, truncated at several points,
   corrupted payload, missing/reordered volumes, admission limits, and non-RAR
   input.
4. `dart test` on the committed fixtures and `dart analyze` with no issues.

## 6. References

- RAR 5.0 archive format: <https://www.rarlab.com/technote.htm>.
- RAR 4.x TechNote distributed with WinRAR/RAR 4.x; the Library of Congress RAR
  family record indexes available copies:
  <https://www.loc.gov/preservation/digital/formats/fdd/fdd000450.shtml>.
- Public descriptions of the RAR 3 key derivation, LZ/Huffman coding, and
  post-processing transforms; the constants and formulas above are the
  compatibility contract.
