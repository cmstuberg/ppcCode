#!/bin/sh
# run-tests.sh SSHTEST...: each sshtest binary (one per slice) against two private
# sshd servers started here as this user on 127.0.0.1 (nothing in ~/.ssh is touched):
#   modern  MacPorts OpenSSH (/opt/local/sbin/sshd): ed25519 host + login keys
#   legacy  Mac OS X 10.5's own sshd (OpenSSH 5.2):  RSA host + login keys
# and, when SSHTEST_REMOTE=host is set, a handshake with that machine.
set -e
D=$(cd "$(dirname "$0")/.." && pwd)/build/sshd
rm -rf "$D"; mkdir -p "$D"; chmod 700 "$D"; cd "$D"
/opt/local/bin/ssh-keygen -q -t ed25519 -N '' -f host_ed25519 -C test-host
/opt/local/bin/ssh-keygen -q -t ed25519 -N '' -f client_ed25519 -C test-client
/usr/bin/ssh-keygen -q -t rsa -b 2048 -N '' -f host_rsa
/usr/bin/ssh-keygen -q -t rsa -b 2048 -N '' -f client_rsa
cat client_ed25519.pub client_rsa.pub > authorized_keys; chmod 600 authorized_keys
cat > modern.cfg <<C
Port 2232
ListenAddress 127.0.0.1
HostKey $D/host_ed25519
AuthorizedKeysFile $D/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
PidFile $D/modern.pid
Subsystem sftp /opt/local/libexec/sftp-server
C
cat > legacy.cfg <<C
Port 2233
ListenAddress 127.0.0.1
HostKey $D/host_rsa
AuthorizedKeysFile $D/authorized_keys
PasswordAuthentication no
ChallengeResponseAuthentication no
UsePAM no
UsePrivilegeSeparation no
StrictModes no
PidFile $D/legacy.pid
Subsystem sftp /usr/libexec/sftp-server
C
/opt/local/sbin/sshd -f "$D/modern.cfg" -E "$D/modern.log"   # (absolute: OpenSSH 10 re-executes from /)
/usr/sbin/sshd -f "$D/legacy.cfg" 2> "$D/legacy.log"
trap 'kill $(cat "$D/modern.pid" "$D/legacy.pid" 2>/dev/null) 2>/dev/null' EXIT
sleep 1
me=$(id -un); fail=0
for t in "$@"; do
  for s in "modern 2232 client_ed25519 ssh-ed25519 curve25519" "legacy 2233 client_rsa ssh-rsa diffie-hellman"; do
    set -- $s
    out=$("$t" 127.0.0.1 $2 "$me" "$D/$3" 2>&1) || true
    if echo "$out" | grep -q "^hostkey: $4" && echo "$out" | grep -q "^kex: $5" && echo "$out" | grep -q "^logged in as $me" &&
       echo "$out" | grep -q "^uname: Darwin" && echo "$out" | grep -q "^exit status: 0" && echo "$out" | grep -q "^sftp: . is a folder"; then
      echo "ok    $(basename $(dirname $t)) $1: $(echo "$out" | grep '^server:' | sed 's/server: //'), $(echo "$out" | grep '^kex:' | sed 's/kex: //'), login, exec, sftp"
    else echo "FAIL  $(basename $(dirname $t)) $1:"; echo "$out" | sed 's/^/      /'; fail=1; fi
  done
  if [ -n "$SSHTEST_REMOTE" ]; then
    out=$("$t" "$SSHTEST_REMOTE" 22 2>&1) || true
    if echo "$out" | grep -q "^fingerprint: SHA256:"; then echo "ok    $(basename $(dirname $t)) $SSHTEST_REMOTE: $(echo "$out" | grep '^server:' | sed 's/server: //'), $(echo "$out" | grep '^kex:' | sed 's/kex: //'), handshake"
    else echo "FAIL  $(basename $(dirname $t)) $SSHTEST_REMOTE:"; echo "$out" | sed 's/^/      /'; fail=1; fi
  fi
done
exit $fail
