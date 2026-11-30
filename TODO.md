# Leftover

What else needs to be done for Roux before we let it out into the wild.

## Roux base set

- [ ] Decide on the 32-bit userland for H700 and A133.  An armhf build of the base set or a smaller port baseline.

## Roux build system

- [ ] Publish `sources/` on our own mirror, set `ROUX_MIRROR`, and test a build with `ROUX_UPSTREAM=0`.
- [ ] Keep one core cache per architecture, as an x86_64 fetch currently replaces the aarch64 cache.
- [ ] Measure `optimise = speed` and `lto = yes` on more CPU bound packages as their recipes arrive.

