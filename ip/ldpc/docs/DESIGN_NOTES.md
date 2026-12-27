# ldpc (basic) - design notes
A small serial layered min-sum decoder and matching encoder for one code of our own, (432, 216), with no 4- or 6-cycles and a dual-diagonal parity part.
It is meant for learning and low-rate links. **No novelty or performance advantage is claimed.** Simulated error rates are in the
user guide. The check-node approximation follows Chen et al., "Reduced-complexity decoding of LDPC codes",
IEEE Trans. Commun., 2005. **Patents exist on layered LDPC decoding** (for example US 7730377, shown as active); they have
not been reviewed. Get a freedom-to-operate opinion before commercial use.
