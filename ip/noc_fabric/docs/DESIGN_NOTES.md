# noc_fabric - Design Notes

## Aim
A ready-made mesh with priority classes, built on this library's `noc_router`, small enough to read.

## Choices
* **A class owns its virtual channels.** A stalled low-priority packet never occupies a buffer a higher class needs.
* **A packet keeps its VC end to end**, so XY dimension-order routing stays deadlock-free for every class.
* **One allocation stage per output over all input VCs** (noc_router uses a two-stage allocator). One arbiter sees
  every contender, so priority cannot be lost in a first stage.
* **Strict priority with a starvation limit**, so a flood in a high class slows lower classes without stopping them.

## Prior work
Mesh generators with virtual channels are well established, among them
[Constellation](https://github.com/ucb-bar/constellation), [FlooNoC](https://github.com/pulp-platform/FlooNoC) and
[ProNoC](https://github.com/amonemi/ProNoC), which already offers service differentiation. Priority arbitration,
wormhole switching, credits and ageing are textbook techniques. **This core claims no novelty**; it is a small,
plain-Verilog member of that family.

## Patents and originality
Written for this library; no third-party RTL was copied. No freedom-to-operate search was made.
