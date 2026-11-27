# libssh2 for PowerPC (10.4+)

[libssh2](https://libssh2.org) 1.11.1 as one fat static library (g3/g4/g5) for Mac OS X
10.4 and later, built with gcc-4.0 and the 10.4u SDK on `tls/`'s OpenSSL 3 and zlib.
libssh2 is BSD-licensed (`dist/share/licenses/libssh2-COPYING`).

Mac OS X 10.4 and 10.5 ship OpenSSH 4.x/5.x, which today's servers refuse (key exchange,
host key and cipher types). With OpenSSL 3 underneath, this libssh2 speaks curve25519,
ed25519 and ECDSA keys, chacha20-poly1305 and AES-GCM/CTR, and still talks to old
servers (diffie-hellman-group-exchange, ssh-rsa, aes-ctr).

    make          # fetch (pinned, SHA-256 from MacPorts' Portfile), build, dist/
    make test     # each slice against a modern (MacPorts OpenSSH) and a 10.5 sshd,
                  # started here as this user on 127.0.0.1; SSHTEST_REMOTE=host adds
                  # a handshake with that machine

The upstream source compiles with gcc-4.0 as is (its `#pragma GCC diagnostic` lines only
warn). Apps link it with `mk/ssh.mk`.
