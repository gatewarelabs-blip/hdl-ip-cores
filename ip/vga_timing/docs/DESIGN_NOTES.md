# vga_timing / vga_signature - Design notes

Survey date: 25 December 2026. It was a web search of public pages, not an exhaustive review of the market or a
patent search. "Not found" means not found in the sources listed, nothing stronger.

## What exists
VGA timing generators are a very common student exercise. Display controllers and video test equipment use frame
CRCs to test a video path. We found no open student VGA core with a frame CRC, but the search was short.

## What this core adds
`vga_signature`: a CRC-32 per visible frame that equals Python's `zlib.crc32` of the same pixels. A student (or an
automatic grader) computes the expected number from a few lines of Python and compares it in simulation or on the
board, with no monitor. Equal CRC means "almost certainly the same picture"; collisions are possible.

## What is measured
Test: the signature of a full 640x480 colour-bar frame equals a value computed independently with `zlib`.
Area and clock speed are in the Performance section of the user guide.

## Patents
US 8018492 (Cisco, "Video testing using a test pattern and checksum calculation") claims testing an HD video / HDMI data path with checksums; it may be near expiry, status not checked. This module only summarises the frame being generated (VGA, no receive path). CRC signature analysis itself is much older. Get it checked before using it in commercial video test equipment.

## Sources
* [US 8018492](https://patents.google.com/patent/US8018492)
* [CRC testing in video (Analog Devices)](https://www.analog.com/en/resources/technical-articles/crc-testing-in-video-applications.html)
