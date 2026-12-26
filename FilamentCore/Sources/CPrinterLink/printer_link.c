#include "printer_link.h"
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "mbedtls/ctr_drbg.h"
#include "mbedtls/entropy.h"
#include "mbedtls/net_sockets.h"
#include "mbedtls/sha256.h"
#include "mbedtls/ssl.h"
#include "psa/crypto.h"

typedef struct { int fd; int wait_ms; struct link *owner; } wire;

typedef struct link {
    const pl_printer *to;
    pl_progress progress; void *context;
    int64_t sent, total;
    int stopped;
    mbedtls_entropy_context entropy;
    mbedtls_ctr_drbg_context random;
    mbedtls_ssl_config config;
    mbedtls_ssl_context ssl;
    mbedtls_ssl_session session;
    wire control;
    int plain, no_cipher; // send the file unencrypted; encrypting it failed before any of it was sent
    char in[1024]; size_t in_used;
} link_t;

static int stop(link_t *l) {
    if (!l->stopped && l->progress && l->progress(l->sent, l->total, l->context)) l->stopped = 1;
    return l->stopped;
}

static int64_t now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (int64_t) t.tv_sec * 1000 + t.tv_nsec / 1000000; }

// Waits in short steps, so that a stop is noticed quickly.
static int ready(link_t *l, int fd, short what, int wait_ms) {
    int64_t end = now_ms() + wait_ms;
    for (;;) {
        if (stop(l)) return 0;
        int64_t left = end - now_ms();
        if (left <= 0) return 0;
        struct pollfd p = {fd, what, 0};
        int n = poll(&p, 1, (int) (left < 200 ? left : 200));
        if (n > 0) return 1;
        if (n < 0 && errno != EINTR) return 0;
    }
}

static int dial(link_t *l, const char *host, int port, int wait_ms) {
    char service[16]; snprintf(service, sizeof service, "%d", port);
    struct addrinfo hints, *all = NULL; memset(&hints, 0, sizeof hints);
    hints.ai_family = AF_UNSPEC; hints.ai_socktype = SOCK_STREAM;
    if (getaddrinfo(host, service, &hints, &all) != 0) return -1;
    int fd = -1;
    for (struct addrinfo *a = all; a && fd < 0; a = a->ai_next) {
        int s = socket(a->ai_family, a->ai_socktype, a->ai_protocol), one = 1;
        if (s < 0) continue;
#ifdef SO_NOSIGPIPE
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
        setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
        fcntl(s, F_SETFL, fcntl(s, F_GETFL, 0) | O_NONBLOCK);
        int error = 0; socklen_t size = sizeof error;
        if (connect(s, a->ai_addr, a->ai_addrlen) == 0
            || (errno == EINPROGRESS && ready(l, s, POLLOUT, wait_ms) && getsockopt(s, SOL_SOCKET, SO_ERROR, &error, &size) == 0 && error == 0)) fd = s;
        else close(s);
    }
    freeaddrinfo(all);
    return fd;
}

static int wire_send(void *p, const unsigned char *data, size_t size) {
    wire *w = p;
#ifdef MSG_NOSIGNAL
    const int flags = MSG_NOSIGNAL;
#else
    const int flags = 0;
#endif
    for (;;) {
        ssize_t n = send(w->fd, data, size, flags);
        if (n >= 0) return (int) n;
        if (errno == EINTR) continue;
        if (errno != EAGAIN && errno != EWOULDBLOCK) return MBEDTLS_ERR_NET_CONN_RESET;
        if (!ready(w->owner, w->fd, POLLOUT, w->wait_ms)) return MBEDTLS_ERR_SSL_TIMEOUT;
    }
}

static int wire_receive(void *p, unsigned char *data, size_t size) {
    wire *w = p;
    for (;;) {
        ssize_t n = recv(w->fd, data, size, 0);
        if (n >= 0) return (int) n;
        if (errno == EINTR) continue;
        if (errno != EAGAIN && errno != EWOULDBLOCK) return MBEDTLS_ERR_NET_CONN_RESET;
        if (!ready(w->owner, w->fd, POLLIN, w->wait_ms)) return MBEDTLS_ERR_SSL_TIMEOUT;
    }
}

static int handshake(mbedtls_ssl_context *ssl) {
    int r;
    do r = mbedtls_ssl_handshake(ssl); while (r == MBEDTLS_ERR_SSL_WANT_READ || r == MBEDTLS_ERR_SSL_WANT_WRITE);
    return r;
}

static int write_all(mbedtls_ssl_context *ssl, const unsigned char *data, size_t size) {
    while (size) {
        int n = mbedtls_ssl_write(ssl, data, size);
        if (n == MBEDTLS_ERR_SSL_WANT_READ || n == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
        if (n <= 0) return -1;
        data += n; size -= (size_t) n;
    }
    return 0;
}

// Reads one whole answer and returns its number, or -1. text gets the last line without the number.
static int answer(link_t *l, char *text, size_t text_size) {
    int code = -1; // of an answer with several lines
    for (;;) {
        char *end = memchr(l->in, '\n', l->in_used);
        if (!end) {
            if (l->in_used == sizeof l->in) return -1;
            int n = mbedtls_ssl_read(&l->ssl, (unsigned char *) l->in + l->in_used, sizeof l->in - l->in_used);
            if (n == MBEDTLS_ERR_SSL_WANT_READ || n == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
            if (n <= 0) return -1;
            l->in_used += (size_t) n;
            continue;
        }
        size_t size = (size_t) (end - l->in) + 1, length = size - 1;
        while (length && l->in[length - 1] == '\r') --length;
        int number = -1;
        if (length >= 3 && l->in[0] >= '1' && l->in[0] <= '5' && l->in[1] >= '0' && l->in[1] <= '9' && l->in[2] >= '0' && l->in[2] <= '9')
            number = (l->in[0] - '0') * 100 + (l->in[1] - '0') * 10 + l->in[2] - '0';
        int more = length > 3 && l->in[3] == '-', last = number >= 0 && !more && (code < 0 || number == code);
        if (last && text && text_size) {
            size_t from = length > 4 ? 4 : length, count = length - from < text_size - 1 ? length - from : text_size - 1;
            memcpy(text, l->in + from, count); text[count] = 0;
        }
        if (code < 0 && number < 0) return -1;
        if (code < 0) code = number;
        memmove(l->in, end + 1, l->in_used - size); l->in_used -= size;
        if (last) return number;
    }
}

// The P1S loses its place unless a command arrives in one piece.
static int command(link_t *l, const char *verb, const char *value, char *text, size_t text_size) {
    char line[600];
    int n = value ? snprintf(line, sizeof line, "%s %s\r\n", verb, value) : snprintf(line, sizeof line, "%s\r\n", verb);
    if (n < 0 || (size_t) n >= sizeof line) return -1;
    int bad = write_all(&l->ssl, (unsigned char *) line, (size_t) n);
    mbedtls_platform_zeroize(line, sizeof line);
    return bad ? -1 : answer(l, text, text_size);
}

static void shut(link_t *l) {
    if (l->control.fd >= 0) close(l->control.fd);
    l->control.fd = -1;
    mbedtls_ssl_free(&l->ssl); mbedtls_ssl_session_free(&l->session);
    mbedtls_ssl_config_free(&l->config); mbedtls_ctr_drbg_free(&l->random); mbedtls_entropy_free(&l->entropy);
}

static void leave(link_t *l) {
    l->control.wait_ms = 2000;
    if (!l->stopped) (void) command(l, "QUIT", NULL, NULL, 0);
    (void) mbedtls_ssl_close_notify(&l->ssl);
    shut(l);
}

static int failed(link_t *l, int code) { return l->stopped ? PL_CANCELLED : code; }

// Connects and makes sure it is the known printer.
static int greet(link_t *l, const pl_printer *to, pl_about *about, pl_progress progress, void *context) {
    memset(l, 0, sizeof *l);
    l->to = to; l->progress = progress; l->context = context; l->control.fd = -1; l->control.owner = l; l->control.wait_ms = 15000;
    mbedtls_entropy_init(&l->entropy); mbedtls_ctr_drbg_init(&l->random); mbedtls_ssl_config_init(&l->config);
    mbedtls_ssl_init(&l->ssl); mbedtls_ssl_session_init(&l->session);
    if (psa_crypto_init() != PSA_SUCCESS || mbedtls_ctr_drbg_seed(&l->random, mbedtls_entropy_func, &l->entropy, NULL, 0)
        || mbedtls_ssl_config_defaults(&l->config, MBEDTLS_SSL_IS_CLIENT, MBEDTLS_SSL_TRANSPORT_STREAM, MBEDTLS_SSL_PRESET_DEFAULT)) return PL_NOT_PRINTER;
    mbedtls_ssl_conf_rng(&l->config, mbedtls_ctr_drbg_random, &l->random);
    // The printer signs its own certificate. It is compared below with the one from when it was set up.
    mbedtls_ssl_conf_authmode(&l->config, MBEDTLS_SSL_VERIFY_NONE);
    // Resuming a session on the second connection, which the printer insists on, is dependable with TLS 1.2.
    mbedtls_ssl_conf_min_tls_version(&l->config, MBEDTLS_SSL_VERSION_TLS1_2);
    mbedtls_ssl_conf_max_tls_version(&l->config, MBEDTLS_SSL_VERSION_TLS1_2);
    if (mbedtls_ssl_setup(&l->ssl, &l->config)) return PL_NOT_PRINTER;
    if ((l->control.fd = dial(l, to->host, to->port, 10000)) < 0) return failed(l, PL_UNREACHABLE);
    mbedtls_ssl_set_bio(&l->ssl, &l->control, wire_send, wire_receive, NULL);
    if (handshake(&l->ssl)) return failed(l, PL_NOT_PRINTER);

    const mbedtls_x509_crt *crt = mbedtls_ssl_get_peer_cert(&l->ssl);
    uint8_t pin[32];
    if (!crt || mbedtls_sha256(crt->raw.p, crt->raw.len, pin, 0)) return PL_NOT_PRINTER;
    if (to->pin && memcmp(pin, to->pin, 32)) return PL_CHANGED;
    if (about) {
        memset(about, 0, sizeof *about); memcpy(about->pin, pin, 32); about->space = -1;
        for (const mbedtls_x509_name *n = &crt->subject; n; n = n->next)
            if (n->oid.len == 3 && !memcmp(n->oid.p, "\x55\x04\x03", 3) && n->val.len < sizeof about->serial) memcpy(about->serial, n->val.p, n->val.len);
        for (const mbedtls_x509_name *n = &crt->issuer; n; n = n->next)
            if (n->val.len >= 3 && !memcmp(n->val.p, "BBL", 3)) about->bambu = 1; // "BBL CA", "BBL Technologies Co., Ltd"
    }
    return PL_OK;
}

// Greets the printer, and only then signs in.
static int sign_in(link_t *l, const pl_printer *to, pl_about *about, pl_progress progress, void *context) {
    int result = greet(l, to, about, progress, context);
    if (result) return result;
    if (mbedtls_ssl_get_session(&l->ssl, &l->session)) return PL_NOT_PRINTER;
    if (answer(l, NULL, 0) != 220) return failed(l, PL_NOT_PRINTER);
    int code = command(l, "USER", "bblp", NULL, 0);
    if (code == 331) code = command(l, "PASS", to->code, NULL, 0);
    if (code < 0) return failed(l, PL_LOST);
    if (code != 230) return PL_BAD_CODE;
    if (command(l, "PBSZ", "0", NULL, 0) != 200 || command(l, "PROT", "P", NULL, 0) != 200 || command(l, "TYPE", "I", NULL, 0) != 200) return failed(l, PL_NOT_PRINTER);
    return PL_OK;
}

static int64_t size_of(link_t *l, const char *name, int *code) {
    char text[64] = "";
    *code = command(l, "SIZE", name, text, sizeof text);
    return *code == 213 ? strtoll(text, NULL, 10) : -1;
}

static int64_t space_of(link_t *l) {
    char text[64] = "";
    return command(l, "AVBL", NULL, text, sizeof text) == 213 ? strtoll(text, NULL, 10) : -1;
}

int pl_open(const uint32_t *hosts, size_t count, int port, int wait_ms, uint8_t *open, pl_progress progress, void *context) {
    enum { AT_ONCE = 64 }; // an iPhone app may have 256 files and connections open
    size_t reached = 0; // connected, refused or silent, all of which mean the network could be used
    memset(open, 0, count);
    for (size_t from = 0; from < count; from += AT_ONCE) {
        struct pollfd all[AT_ONCE]; size_t size = count - from < AT_ONCE ? count - from : AT_ONCE, waiting = 0;
        int stopped = 0;
        for (size_t i = 0; i < size; ++i) {
            all[i].fd = -1; all[i].events = POLLOUT; all[i].revents = 0;
            int s = socket(AF_INET, SOCK_STREAM, 0);
            if (s < 0) continue;
            fcntl(s, F_SETFL, fcntl(s, F_GETFL, 0) | O_NONBLOCK);
            struct sockaddr_in to; memset(&to, 0, sizeof to);
            to.sin_family = AF_INET; to.sin_port = htons((uint16_t) port); to.sin_addr.s_addr = htonl(hosts[from + i]);
            int done = connect(s, (struct sockaddr *) &to, sizeof to) == 0;
            if (done) open[from + i] = 1;
            if (done || errno == ECONNREFUSED) ++reached;
            if (done || errno != EINPROGRESS) close(s); else { all[i].fd = s; ++waiting; }
        }
        int64_t end = now_ms() + wait_ms;
        while (waiting && !stopped) {
            int64_t left = end - now_ms();
            if (left <= 0) break;
            if (progress && progress(0, 0, context)) { stopped = 1; break; }
            if (poll(all, (nfds_t) size, (int) (left < 200 ? left : 200)) <= 0) continue;
            for (size_t i = 0; i < size; ++i) {
                if (all[i].fd < 0 || !all[i].revents) continue;
                int error = 0; socklen_t length = sizeof error;
                if (getsockopt(all[i].fd, SOL_SOCKET, SO_ERROR, &error, &length) != 0) error = errno;
                if (error == 0 && (all[i].revents & POLLOUT)) open[from + i] = 1;
                if (error == 0 || error == ECONNREFUSED) ++reached;
                close(all[i].fd); all[i].fd = -1; --waiting;
            }
        }
        for (size_t i = 0; i < size; ++i) if (all[i].fd >= 0) { close(all[i].fd); ++reached; }
        if (stopped) return PL_CANCELLED;
    }
    return reached ? PL_OK : PL_UNREACHABLE;
}

int pl_meet(const pl_printer *printer, pl_about *about, pl_progress progress, void *context) {
    link_t l; int result = greet(&l, printer, about, progress, context);
    if (!result) (void) mbedtls_ssl_close_notify(&l.ssl);
    if (l.stopped) result = PL_CANCELLED;
    shut(&l);
    return result;
}

int pl_check(const pl_printer *printer, pl_about *about, pl_progress progress, void *context) {
    link_t l; int result = sign_in(&l, printer, about, progress, context);
    if (result) { shut(&l); return result; }
    int64_t space = space_of(&l);
    if (about) about->space = space;
    leave(&l);
    return l.stopped ? PL_CANCELLED : PL_OK;
}

// Opens the second connection, on which the file travels.
static int upload(link_t *l, FILE *file, const char *remote, int *begun, int *confirmed) {
    char text[128] = ""; unsigned a, b, c, d, high, low;
    if (command(l, "PASV", NULL, text, sizeof text) != 227) return PL_LOST;
    const char *from = strpbrk(text, "0123456789");
    if (!from || sscanf(from, "%u,%u,%u,%u,%u,%u", &a, &b, &c, &d, &high, &low) != 6 || high > 255 || low > 255) return PL_LOST;
    // Some printers give 0.0.0.0 here, so keep using the known address.
    wire w = {dial(l, l->to->host, (int) (high * 256 + low), 10000), 30000, l};
    if (w.fd < 0) return PL_LOST;
    int code = command(l, "STOR", remote, NULL, 0);
    if (code != 150 && code != 125) { close(w.fd); return code < 0 ? PL_LOST : code == 552 || code == 452 ? PL_FULL : PL_NO_CARD; }
    *begun = 1;
    mbedtls_ssl_context ssl; mbedtls_ssl_init(&ssl);
    unsigned char *piece = malloc(16384);
    int bad = !piece;
    if (!bad && !l->plain) {
        bad = mbedtls_ssl_setup(&ssl, &l->config) || mbedtls_ssl_set_session(&ssl, &l->session);
        if (!bad) { mbedtls_ssl_set_bio(&ssl, &w, wire_send, wire_receive, NULL); bad = handshake(&ssl) != 0; l->no_cipher = bad; }
    }
    while (!bad) {
        size_t n = fread(piece, 1, 16384, file);
        if (!n) { bad = ferror(file); break; }
        if (l->plain) for (size_t done = 0; done < n && !bad;) { int some = wire_send(&w, piece + done, n - done); if (some <= 0) bad = 1; else done += (size_t) some; }
        else bad = write_all(&ssl, piece, n) != 0;
        l->sent += (int64_t) n;
        if (stop(l)) bad = 1;
    }
    if (!bad) {
        if (!l->plain) (void) mbedtls_ssl_close_notify(&ssl);
        shutdown(w.fd, SHUT_WR);
        w.wait_ms = 3000; // some printers never say goodbye
        if (l->plain) while (wire_receive(&w, piece, 16384) > 0) {}
        else while (mbedtls_ssl_read(&ssl, piece, 16384) > 0) {}
    }
    mbedtls_ssl_free(&ssl); close(w.fd); free(piece);
    if (bad) return PL_LOST;
    // Writing the last of it to the card can take the printer a while. Its size is checked afterward, so what it says here matters less.
    l->control.wait_ms = 60000;
    code = answer(l, NULL, 0);
    l->control.wait_ms = 15000;
    *confirmed = code == 226 || code == 250;
    return code < 0 ? PL_LOST : code == 552 || code == 452 ? PL_FULL : PL_OK;
}

static int no_progress(int64_t sent, int64_t total, void *context) { (void) sent; (void) total; (void) context; return 0; }

static int send_file(const pl_printer *printer, int plain, int *no_cipher, const char *path, const char *name, const char *ending,
            char *stored, size_t stored_size, pl_progress progress, void *context) {
    for (const char *p = name; *p; ++p) if ((unsigned char) *p < 32 || *p == 127 || *p == '/' || *p == '\\') return PL_FILE;
    if (!*name || strlen(name) + strlen(ending) > 200) return PL_FILE;
    struct stat info; FILE *file = fopen(path, "rb");
    if (!file || fstat(fileno(file), &info) || info.st_size <= 0) { if (file) fclose(file); return PL_FILE; }

    link_t l; int result = sign_in(&l, printer, NULL, progress, context), begun = 0, confirmed = 0;
    char remote[256] = "";
    if (!result && plain) { l.plain = 1; if (command(&l, "PROT", "C", NULL, 0) != 200) result = failed(&l, PL_LOST); }
    if (!result) {
        l.total = info.st_size;
        int64_t space = space_of(&l);
        if (space >= 0 && space < l.total) result = PL_FULL;
    }
    int code = 0;
    for (int i = 1; !result; ++i) {
        if (i == 1) snprintf(remote, sizeof remote, "/%s%s", name, ending); else snprintf(remote, sizeof remote, "/%s %d%s", name, i, ending);
        size_of(&l, remote, &code);
        if (code < 0) result = failed(&l, PL_LOST);
        else if (code != 213) break; // the name is free
        else if (i == 99) result = PL_FILE;
    }
    if (!result) result = upload(&l, file, remote, &begun, &confirmed);
    fclose(file);
    *no_cipher = l.no_cipher;
    if (!result) {
        int64_t arrived = size_of(&l, remote, &code);
        if (code == 500 || code == 502 ? !confirmed : arrived != l.total) result = PL_LOST; // some printers can't tell a size
    }
    if (l.stopped) result = PL_CANCELLED;
    if (!result) { snprintf(stored, stored_size, "%s", remote + 1); leave(&l); return PL_OK; }
    if (l.control.fd >= 0 && result != PL_LOST && !l.stopped) leave(&l); else shut(&l);
    if (begun) { // clear away the piece that arrived, over a fresh connection
        link_t again;
        if (!sign_in(&again, printer, NULL, no_progress, NULL)) { (void) command(&again, "DELE", remote, NULL, 0); leave(&again); } else shut(&again);
    }
    return result;
}

int pl_send(const pl_printer *printer, const char *path, const char *name, const char *ending,
            char *stored, size_t stored_size, pl_progress progress, void *context) {
    int no_cipher = 0, result = send_file(printer, 0, &no_cipher, path, name, ending, stored, stored_size, progress, context);
    if (result == PL_LOST && no_cipher && printer->plain_ok) result = send_file(printer, 1, &no_cipher, path, name, ending, stored, stored_size, progress, context);
    return result;
}

// MARK: Status

static size_t put_text(uint8_t *to, const char *text) {
    size_t n = strlen(text);
    to[0] = (uint8_t) (n >> 8); to[1] = (uint8_t) n; memcpy(to + 2, text, n);
    return n + 2;
}

// Sends one MQTT packet. body holds up to 400 bytes.
static int put_packet(link_t *l, uint8_t kind, const uint8_t *body, size_t size) {
    uint8_t all[420]; size_t at = 0, left = size;
    if (size > 400) return -1;
    all[at++] = kind;
    do { uint8_t b = left & 127; left >>= 7; all[at++] = left ? b | 128 : b; } while (left);
    if (size) memcpy(all + at, body, size);
    int bad = write_all(&l->ssl, all, at + size);
    mbedtls_platform_zeroize(all, sizeof all);
    return bad;
}

static int read_all(link_t *l, uint8_t *to, size_t size, int64_t end) {
    while (size) {
        int64_t left = end - now_ms();
        if (left <= 0) return -1;
        l->control.wait_ms = (int) left;
        int n = mbedtls_ssl_read(&l->ssl, to, size);
        if (n == MBEDTLS_ERR_SSL_WANT_READ || n == MBEDTLS_ERR_SSL_WANT_WRITE) continue;
        if (n <= 0) return -1;
        to += n; size -= (size_t) n;
    }
    return 0;
}

// Reads one packet into a new block, which the caller frees. Returns its first byte, or -1.
static int get_packet(link_t *l, uint8_t **body, size_t *size, int64_t end) {
    uint8_t kind, b; size_t length = 0; int shift = 0;
    *body = NULL;
    if (read_all(l, &kind, 1, end)) return -1;
    do {
        if (shift > 21 || read_all(l, &b, 1, end)) return -1;
        length |= (size_t) (b & 127) << shift; shift += 7;
    } while (b & 128);
    if (length > 2000000 || !(*body = malloc(length + 1))) return -1;
    if (read_all(l, *body, length, end)) { free(*body); *body = NULL; return -1; }
    *size = length;
    return kind;
}

static int ask(link_t *l, const char *code, const char *serial, pl_look look, void *look_context) {
    static const char want[] = "{\"pushing\":{\"sequence_id\":\"0\",\"command\":\"pushall\",\"version\":1,\"push_target\":1}}";
    uint8_t out[400], name[4], *in; size_t n = 0, size; char topic[100], own[32];
    int64_t end = now_ms() + 15000;
    if (strlen(code) > 64 || strlen(serial) > 63 || mbedtls_ctr_drbg_random(&l->random, name, sizeof name)) return PL_FILE;
    snprintf(own, sizeof own, "BambuHelper%02x%02x%02x%02x", name[0], name[1], name[2], name[3]);
    n = put_text(out, "MQTT");
    out[n++] = 4; out[n++] = 0xC2; out[n++] = 0; out[n++] = 60; // version 3.1.1, a name and a password, nothing kept, 60 seconds
    n += put_text(out + n, own); n += put_text(out + n, "bblp"); n += put_text(out + n, code);
    int bad = put_packet(l, 0x10, out, n);
    mbedtls_platform_zeroize(out, sizeof out);
    if (bad) return PL_LOST;
    int kind = get_packet(l, &in, &size, end);
    if (kind < 0) return PL_LOST;
    int refused = kind != 0x20 || size < 2 ? -1 : in[1];
    free(in);
    if (refused) return refused == 4 || refused == 5 ? PL_BAD_CODE : PL_NOT_PRINTER;

    snprintf(topic, sizeof topic, "device/%s/report", serial);
    out[0] = 0; out[1] = 1; n = 2 + put_text(out + 2, topic); out[n++] = 0;
    if (put_packet(l, 0x82, out, n)) return PL_LOST;
    for (int asked = 0;;) {
        kind = get_packet(l, &in, &size, end);
        if (kind < 0) return PL_LOST;
        int found = 0;
        if (kind == 0x90) {
            if (size < 3 || in[2] > 2) { free(in); return PL_NOT_PRINTER; }
            if (!asked) {
                asked = 1;
                snprintf(topic, sizeof topic, "device/%s/request", serial);
                n = put_text(out, topic); memcpy(out + n, want, sizeof want - 1);
                if (put_packet(l, 0x30, out, n + sizeof want - 1)) { free(in); return PL_LOST; }
            }
        } else if ((kind & 0xF0) == 0x30 && size >= 2) {
            size_t skip = 2 + ((size_t) in[0] << 8 | in[1]) + (kind & 6 ? 2 : 0);
            if (skip <= size) found = look(in + skip, size - skip, look_context);
        }
        free(in);
        if (found) return PL_OK;
    }
}

int pl_status(const pl_printer *printer, const char *serial, pl_look look, void *look_context, pl_progress progress, void *context) {
    link_t l; int result = greet(&l, printer, NULL, progress, context);
    if (!result) {
        result = ask(&l, printer->code, serial, look, look_context);
        l.control.wait_ms = 2000;
        if (!l.stopped && result != PL_LOST) { (void) put_packet(&l, 0xE0, NULL, 0); (void) mbedtls_ssl_close_notify(&l.ssl); }
    }
    if (l.stopped) result = PL_CANCELLED;
    shut(&l);
    return result;
}
