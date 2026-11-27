/* sshtest HOST PORT [USER PRIVATEKEY]: connect with libssh2, print what was negotiated
 * and the host key's SHA-256 fingerprint; with a user and key, log in, run `uname -a`,
 * and stat "." over SFTP. For checking the build against real servers. */
#include <libssh2.h>
#include <libssh2_sftp.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const char *b64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
static void fingerprint (const unsigned char *h, char *out) {   /* base64, no padding, like ssh */
    int i, o = 0;
    for (i = 0; i < 32; i += 3) {
        unsigned v = h[i] << 16 | (i + 1 < 32 ? h[i + 1] << 8 : 0) | (i + 2 < 32 ? h[i + 2] : 0);
        out[o++] = b64[v >> 18 & 63]; out[o++] = b64[v >> 12 & 63];
        if (i + 1 < 32) out[o++] = b64[v >> 6 & 63];
        if (i + 2 < 32) out[o++] = b64[v & 63];
    }
    out[o] = 0;
}

int main (int argc, char **argv) {
    if (argc < 3) { fprintf (stderr, "usage: sshtest host port [user key]\n"); return 2; }
    if (libssh2_init (0) != 0) { fprintf (stderr, "libssh2_init failed\n"); return 1; }
    struct addrinfo hints, *ai;
    memset (&hints, 0, sizeof hints);
    hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo (argv[1], argv[2], &hints, &ai) != 0) { fprintf (stderr, "can't resolve %s\n", argv[1]); return 1; }
    int sock = socket (AF_INET, SOCK_STREAM, 0);
    if (connect (sock, ai->ai_addr, ai->ai_addrlen) != 0) { perror ("connect"); return 1; }
    LIBSSH2_SESSION *s = libssh2_session_init ();
    if (libssh2_session_handshake (s, sock) != 0) {
        char *m; libssh2_session_last_error (s, &m, NULL, 0);
        fprintf (stderr, "handshake failed: %s\n", m); return 1;
    }
    printf ("libssh2 %s\n", libssh2_version (0));
    printf ("server: %s\n", libssh2_session_banner_get (s));
    printf ("kex: %s\n", libssh2_session_methods (s, LIBSSH2_METHOD_KEX));
    printf ("hostkey: %s\n", libssh2_session_methods (s, LIBSSH2_METHOD_HOSTKEY));
    printf ("cipher: %s / mac: %s\n", libssh2_session_methods (s, LIBSSH2_METHOD_CRYPT_CS), libssh2_session_methods (s, LIBSSH2_METHOD_MAC_CS));
    const char *h = libssh2_hostkey_hash (s, LIBSSH2_HOSTKEY_HASH_SHA256);
    char fp[64];
    if (h != NULL) { fingerprint ((const unsigned char *) h, fp); printf ("fingerprint: SHA256:%s\n", fp); }
    int rc = 0;
    if (argc >= 5) {
        char *list = libssh2_userauth_list (s, argv[3], strlen (argv[3]));
        printf ("auth methods: %s\n", list ? list : "(none: already in?)");
        if (libssh2_userauth_publickey_fromfile (s, argv[3], NULL, argv[4], NULL) != 0) {
            char *m; libssh2_session_last_error (s, &m, NULL, 0);
            fprintf (stderr, "login failed: %s\n", m); return 1;
        }
        printf ("logged in as %s\n", argv[3]);
        LIBSSH2_CHANNEL *ch = libssh2_channel_open_session (s);
        if (ch == NULL || libssh2_channel_exec (ch, "uname -a") != 0) { fprintf (stderr, "exec failed\n"); return 1; }
        char buf[512]; ssize_t n;
        while ((n = libssh2_channel_read (ch, buf, sizeof buf - 1)) > 0) { buf[n] = 0; printf ("uname: %s", buf); }
        libssh2_channel_close (ch);
        printf ("exit status: %d\n", libssh2_channel_get_exit_status (ch));
        libssh2_channel_free (ch);
        LIBSSH2_SFTP *sftp = libssh2_sftp_init (s);
        LIBSSH2_SFTP_ATTRIBUTES a;
        if (sftp == NULL || libssh2_sftp_stat (sftp, ".", &a) != 0) { fprintf (stderr, "sftp failed\n"); rc = 1; }
        else printf ("sftp: . is a %s\n", LIBSSH2_SFTP_S_ISDIR (a.permissions) ? "folder" : "file");
        if (sftp) libssh2_sftp_shutdown (sftp);
    }
    libssh2_session_disconnect (s, "bye");
    libssh2_session_free (s);
    close (sock);
    libssh2_exit ();
    return rc;
}
