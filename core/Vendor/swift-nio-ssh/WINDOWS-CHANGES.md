# Change against swift-nio-ssh 0.3.8 (Wellz26 fork, revision 053c2aa)

One line, in `Sources/NIOSSH/CSPRNG/CSPRNG.swift`: Windows is added to the systems on which the library takes its
random bytes from Swift's `SystemRandomNumberGenerator`.

Why it is needed: upstream only trusts that generator on Apple systems, Linux and Android and stops the process
with a fatal error everywhere else. On Windows that error fired in the middle of the first key exchange and took
the whole core down.

Why it is sound: the random bytes go into the SSH key exchange, so they must come from a cryptographically secure
source. On Windows the Swift runtime fills `SystemRandomNumberGenerator` from `BCryptGenRandom` with the system's
preferred generator, which is Windows' own cryptographic random source. If the Swift runtime ever changed that,
this line would have to be revisited; it is the one security-relevant change in the vendored code.

Worth offering upstream, after which this copy can go.
