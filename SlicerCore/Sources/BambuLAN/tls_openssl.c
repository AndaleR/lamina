// TLS über OpenSSL – nur für Tests unter Linux. Auf Apple-Systemen leer.
#ifndef __APPLE__

#include "tls.h"

#include <openssl/err.h>
#include <openssl/ssl.h>
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct bl_tls {
    int fd;
    SSL* ssl;
};

static SSL_CTX* g_ctx;
static struct { char id[128]; SSL_SESSION* s; } g_cache[8];

static SSL_SESSION* cache_get(const char* id) {
    for (int i = 0; i < 8; ++i) if (g_cache[i].s && strcmp(g_cache[i].id, id) == 0) return g_cache[i].s;
    return NULL;
}
static void cache_put(const char* id, SSL_SESSION* s) {
    for (int i = 0; i < 8; ++i) {
        if (!g_cache[i].s || strcmp(g_cache[i].id, id) == 0) {
            if (g_cache[i].s) SSL_SESSION_free(g_cache[i].s);
            snprintf(g_cache[i].id, sizeof g_cache[i].id, "%s", id);
            g_cache[i].s = s;
            return;
        }
    }
}

bl_tls* bl_tls_start(int fd, const char* session_id, char* err, size_t cap) {
    if (!g_ctx) {
        g_ctx = SSL_CTX_new(TLS_client_method());
        SSL_CTX_set_verify(g_ctx, SSL_VERIFY_NONE, NULL);
        SSL_CTX_set_max_proto_version(g_ctx, TLS1_2_VERSION);
        SSL_CTX_set_session_cache_mode(g_ctx, SSL_SESS_CACHE_CLIENT);
    }
    struct bl_tls* t = calloc(1, sizeof *t);
    t->fd = fd;
    t->ssl = SSL_new(g_ctx);
    SSL_set_fd(t->ssl, fd);
    SSL_SESSION* s = session_id ? cache_get(session_id) : NULL;
    if (s) SSL_set_session(t->ssl, s);
    if (SSL_connect(t->ssl) != 1) {
        snprintf(err, cap, "TLS-Handshake fehlgeschlagen.");
        SSL_free(t->ssl); close(fd); free(t);
        return NULL;
    }
    if (session_id && !s) cache_put(session_id, SSL_get1_session(t->ssl));
    return t;
}

long bl_tls_read(bl_tls* t, void* buf, size_t len) {
    int n = SSL_read(t->ssl, buf, (int)len);
    if (n > 0) return n;
    int e = SSL_get_error(t->ssl, n);
    return e == SSL_ERROR_ZERO_RETURN ? 0 : -1;
}

int bl_tls_wait(bl_tls* t, int ms) {
    if (SSL_pending(t->ssl) > 0) return 1;
    struct pollfd p = {t->fd, POLLIN, 0};
    int r = poll(&p, 1, ms);
    if (r < 0) return errno == EINTR ? 0 : -1;
    return r > 0 ? 1 : 0;
}

int bl_tls_write_all(bl_tls* t, const void* buf, size_t len) {
    size_t done = 0;
    while (done < len) {
        int n = SSL_write(t->ssl, (const char*)buf + done, (int)(len - done));
        if (n <= 0) return -1;
        done += (size_t)n;
    }
    return 0;
}

void bl_tls_close(bl_tls* t) {
    if (!t) return;
    SSL_shutdown(t->ssl);
    SSL_free(t->ssl);
    close(t->fd);
    free(t);
}

int bl_tls_was_resumed(bl_tls* t) { return SSL_session_reused(t->ssl); }

#endif
