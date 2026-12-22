// TLS über Secure Transport. Veraltet, aber das einzige Apple-API mit SSLSetPeerID –
// ohne Sitzungs-Wiederverwendung lehnt der FTPS-Server (vsftpd) der Drucker Uploads ab.
#ifdef __APPLE__

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

#include "tls.h"

#include <Security/SecureTransport.h>
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

struct bl_tls {
    int fd;
    SSLContextRef ctx;
};

static OSStatus st_read(SSLConnectionRef conn, void* data, size_t* len) {
    const struct bl_tls* t = (const struct bl_tls*)conn;
    size_t want = *len, got = 0;
    while (got < want) {
        ssize_t n = recv(t->fd, (char*)data + got, want - got, 0);
        if (n > 0) { got += (size_t)n; continue; }
        *len = got;
        if (n == 0) return errSSLClosedGraceful;
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) return errSSLWouldBlock;
        return errSSLClosedAbort;
    }
    *len = got;
    return noErr;
}

static OSStatus st_write(SSLConnectionRef conn, const void* data, size_t* len) {
    const struct bl_tls* t = (const struct bl_tls*)conn;
    size_t want = *len, sent = 0;
    while (sent < want) {
        ssize_t n = send(t->fd, (const char*)data + sent, want - sent, 0);
        if (n > 0) { sent += (size_t)n; continue; }
        *len = sent;
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return errSSLWouldBlock;
        return errSSLClosedAbort;
    }
    *len = sent;
    return noErr;
}

bl_tls* bl_tls_start(int fd, const char* session_id, char* err, size_t cap) {
    struct bl_tls* t = calloc(1, sizeof *t);
    if (!t) return NULL;
    t->fd = fd;
    t->ctx = SSLCreateContext(NULL, kSSLClientSide, kSSLStreamType);
    if (!t->ctx) { snprintf(err, cap, "TLS konnte nicht gestartet werden."); close(fd); free(t); return NULL; }
    SSLSetIOFuncs(t->ctx, st_read, st_write);
    SSLSetConnection(t->ctx, t);
    // TLS 1.2: Wiederaufnahme per Session-ID, wie vsftpd sie erwartet
    SSLSetProtocolVersionMin(t->ctx, kTLSProtocol12);
    SSLSetProtocolVersionMax(t->ctx, kTLSProtocol12);
    SSLSetSessionOption(t->ctx, kSSLSessionOptionBreakOnServerAuth, true);
    if (session_id) SSLSetPeerID(t->ctx, session_id, strlen(session_id));

    // Zeitgrenze: errSSLWouldBlock entsteht durch das Socket-Zeitlimit – nicht endlos wiederholen
    const time_t deadline = time(NULL) + 20;
    OSStatus st;
    do {
        st = SSLHandshake(t->ctx);
        // Selbstsigniertes Druckerzertifikat: Prüfung bewusst überspringen
    } while ((st == errSSLServerAuthCompleted || st == errSSLWouldBlock) && time(NULL) < deadline);
    if (st == errSSLWouldBlock) {
        snprintf(err, cap, "TLS-Handshake: Der Drucker antwortet nicht (Zeitlimit).");
        CFRelease(t->ctx);
        close(fd);
        free(t);
        return NULL;
    }
    if (st != noErr) {
        snprintf(err, cap, "TLS-Handshake fehlgeschlagen (Code %d).", (int)st);
        CFRelease(t->ctx);
        close(fd);
        free(t);
        return NULL;
    }
    return t;
}

long bl_tls_read(bl_tls* t, void* buf, size_t len) {
    size_t processed = 0;
    OSStatus st = SSLRead(t->ctx, buf, len, &processed);
    if (processed > 0) return (long)processed;
    if (st == errSSLClosedGraceful || st == errSSLClosedNoNotify) return 0;
    return -1;
}

int bl_tls_wait(bl_tls* t, int ms) {
    size_t buffered = 0;
    if (SSLGetBufferedReadSize(t->ctx, &buffered) == noErr && buffered > 0) return 1;
    struct pollfd p = {t->fd, POLLIN, 0};
    int r = poll(&p, 1, ms);
    if (r < 0) return errno == EINTR ? 0 : -1;
    return r > 0 ? 1 : 0;
}

int bl_tls_write_all(bl_tls* t, const void* buf, size_t len) {
    size_t done = 0;
    while (done < len) {
        size_t processed = 0;
        OSStatus st = SSLWrite(t->ctx, (const char*)buf + done, len - done, &processed);
        done += processed;
        if (st != noErr && st != errSSLWouldBlock) return -1;
        if (st == errSSLWouldBlock && processed == 0) return -1; // Zeitlimit
    }
    return 0;
}

void bl_tls_close(bl_tls* t) {
    if (!t) return;
    SSLClose(t->ctx);
    CFRelease(t->ctx);
    close(t->fd);
    free(t);
}

int bl_tls_was_resumed(bl_tls* t) {
    (void)t;
    return -1; // Secure Transport meldet das nicht
}

#endif
