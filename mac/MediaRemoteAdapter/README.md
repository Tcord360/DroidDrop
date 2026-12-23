Copied from https://github.com/ungive/mediaremote-adapter (commit 9e9dcbe, BSD 3-Clause, see LICENSE), without its test program.

Since macOS 15.4 only Apple's own programs may ask macOS what's playing. `/usr/bin/perl` is one of them, so it loads this
small library, which prints what's playing. `MacMedia.swift` runs it.
