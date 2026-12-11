# Changes against Citadel 0.12.1 (revision ae8562f)

Made so the library compiles with Swift for Windows. Nothing else was touched; on other systems the code paths are
the ones upstream has. Worth offering upstream, after which this copy can go.

1. `Sources/CCitadelBcrypt/win_compat.h` (new) and an include of it at the top of `bcrypt-kdf.c`, `bcrypt.c`,
   `blf.c`, `bcrypt.h`, `blf.h`, `bcrypt-kdf.h`: the BSD names the bcrypt code uses (`u_int8_t` …,
   `explicit_bzero`, `getentropy`) for Windows, where `<sys/types.h>`, `<sys/random.h>` and `<unistd.h>` do not
   exist; those three includes are skipped on Windows. `getentropy` is built on `rand_s`, which Windows documents
   as cryptographically secure. It is only used to overwrite a key buffer on a failure path.
2. `Sources/Citadel/ClientSession.swift`, `Sources/Citadel/Server.swift`: the socket options are named with NIO's
   portable `ChannelOptions.socketOption(.so_reuseaddr)` and `ChannelOptions.tcpOption(.tcp_nodelay)` instead of
   the raw `SOL_SOCKET` / `IPPROTO_TCP` constants, which Swift does not see on Windows. Same options, same values.
3. `Sources/Citadel/Exec/Server/ExecHandler.swift`: on Windows the server-side "run a command" handler fails with
   `ExecNotAvailableOnWindows` instead of wiring pipes, because Foundation does not hand out pipe descriptors
   there. Client use (SSH, SFTP), which is all Dualis needs, does not pass through this code.
