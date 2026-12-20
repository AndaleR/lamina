// Schichtwerk – FTPS-Upload und MQTT für Bambu-Lab-Drucker im LAN-only-/Entwicklermodus
#include "bambu_lan.h"
#include "tls.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static void errf(char* err, size_t cap, const char* fmt, ...) {
    if (!err || !cap) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, cap, fmt, ap);
    va_end(ap);
}

static int port_or(int p, int d) { return p > 0 ? p : d; }
static int timeout_of(const bl_printer* p) { return p->timeout_s > 0 ? p->timeout_s : 15; }

// ================================================================ FTPS

typedef struct {
    bl_tls* tls;
    char buf[4096];
    size_t len;
} ftp_ctrl;

// Liest eine (ggf. mehrzeilige) FTP-Antwort; gibt den Code zurück, Text in text
static int ftp_reply(ftp_ctrl* c, char* text, size_t cap) {
    char line[1024];
    int code = -1;
    char first[4] = {0};
    for (;;) {
        // eine Zeile lesen
        size_t ll = 0;
        for (;;) {
            char* nl = memchr(c->buf, '\n', c->len);
            if (nl) {
                size_t n = (size_t)(nl - c->buf) + 1;
                size_t cp = n < sizeof line - 1 ? n : sizeof line - 1;
                memcpy(line, c->buf, cp);
                line[cp] = 0;
                ll = cp;
                memmove(c->buf, c->buf + n, c->len - n);
                c->len -= n;
                break;
            }
            if (c->len >= sizeof c->buf) { c->len = 0; }
            long r = bl_tls_read(c->tls, c->buf + c->len, sizeof c->buf - c->len);
            if (r <= 0) return -1;
            c->len += (size_t)r;
        }
        while (ll > 0 && (line[ll - 1] == '\n' || line[ll - 1] == '\r')) line[--ll] = 0;
        if (text && cap) { strncpy(text, line, cap - 1); text[cap - 1] = 0; }
        if (ll < 3) continue;
        if (!first[0]) memcpy(first, line, 3);
        // Ende: "NNN " mit gleichem Code wie die erste Zeile
        if (ll >= 4 && memcmp(line, first, 3) == 0 && line[3] == ' ') { code = atoi(first); break; }
        if (ll == 3 && memcmp(line, first, 3) == 0) { code = atoi(first); break; }
    }
    return code;
}

static int ftp_cmd(ftp_ctrl* c, const char* cmd, char* text, size_t cap) {
    char out[512];
    snprintf(out, sizeof out, "%s\r\n", cmd);
    if (bl_tls_write_all(c->tls, out, strlen(out)) != 0) return -1;
    return ftp_reply(c, text, cap);
}

int bl_ftps_upload(const bl_printer* p, const char* remote_name, const uint8_t* data, size_t length,
                   bl_progress_fn progress, void* pctx, char* err, size_t cap) {
    const int port = port_or(p->ftp_port, 990);
    const int to = timeout_of(p);
    char sid[256];
    snprintf(sid, sizeof sid, "bambu-ftps:%s:%d", p->host, port);
    char text[1024];
    char cmd[600];
    int rc = BL_ERROR;
    ftp_ctrl c;
    memset(&c, 0, sizeof c);
    bl_tls* dt = NULL;

    int fd = bl_tcp_connect(p->host, port, to, err, cap);
    if (fd < 0) return BL_ERROR;
    c.tls = bl_tls_start(fd, sid, err, cap);
    if (!c.tls) return BL_ERROR;

    int code = ftp_reply(&c, text, sizeof text);
    if (code != 220) { errf(err, cap, "FTPS: unerwartete Begrüßung (%s).", text); goto out; }
    code = ftp_cmd(&c, "USER bblp", text, sizeof text);
    if (code != 331 && code != 230) { errf(err, cap, "FTPS: USER abgelehnt (%s).", text); goto out; }
    if (code == 331) {
        snprintf(cmd, sizeof cmd, "PASS %s", p->access_code);
        code = ftp_cmd(&c, cmd, text, sizeof text);
        if (code != 230) { errf(err, cap, "Anmeldung abgelehnt – Zugangscode prüfen (%s).", text); goto out; }
    }
    ftp_cmd(&c, "PBSZ 0", text, sizeof text);
    code = ftp_cmd(&c, "PROT P", text, sizeof text);
    if (code != 200) { errf(err, cap, "FTPS: PROT P abgelehnt (%s).", text); goto out; }
    code = ftp_cmd(&c, "TYPE I", text, sizeof text);
    if (code != 200) { errf(err, cap, "FTPS: TYPE I abgelehnt (%s).", text); goto out; }
    code = ftp_cmd(&c, "PASV", text, sizeof text);
    if (code != 227) { errf(err, cap, "FTPS: PASV abgelehnt (%s).", text); goto out; }
    int h1, h2, h3, h4, p1, p2;
    const char* paren = strchr(text, '(');
    if (!paren || sscanf(paren, "(%d,%d,%d,%d,%d,%d)", &h1, &h2, &h3, &h4, &p1, &p2) != 6) {
        errf(err, cap, "FTPS: PASV-Antwort unverständlich (%s).", text);
        goto out;
    }
    // Datenverbindung zum selben Host (nicht zur gemeldeten IP – hilft bei NAT)
    int dfd = bl_tcp_connect(p->host, p1 * 256 + p2, to, err, cap);
    if (dfd < 0) goto out;
    snprintf(cmd, sizeof cmd, "STOR %s", remote_name);
    {
        char out[700];
        snprintf(out, sizeof out, "%s\r\n", cmd);
        if (bl_tls_write_all(c.tls, out, strlen(out)) != 0) { close(dfd); errf(err, cap, "FTPS: Verbindung unterbrochen."); goto out; }
    }
    // TLS auf der Datenverbindung sofort starten (gleiche Sitzung → Wiederverwendung).
    // So funktioniert es mit Servern, die erst nach dem Handshake „150“ senden, und mit vsftpd,
    // das „150“ vorher sendet (die Antwort wartet dann im Puffer der Steuerverbindung).
    {
        char terr[200] = {0};
        dt = bl_tls_start(dfd, sid, terr, sizeof terr);
        if (!dt) {
            char t2[1024] = {0};
            const int c2 = ftp_reply(&c, t2, sizeof t2);
            if (c2 > 0 && c2 != 150 && c2 != 125)
                errf(err, cap, "FTPS: Upload abgelehnt (%s).", t2);
            else
                errf(err, cap, "FTPS-Datenverbindung: %s", terr);
            goto out;
        }
    }
    code = ftp_reply(&c, text, sizeof text);
    if (code != 150 && code != 125) {
        errf(err, cap, "FTPS: Upload abgelehnt (%s).", text);
        goto out;
    }
    {
        const size_t chunk = 64 * 1024;
        size_t done = 0;
        while (done < length) {
            size_t n = length - done < chunk ? length - done : chunk;
            if (bl_tls_write_all(dt, data + done, n) != 0) {
                errf(err, cap, "FTPS: Übertragung abgebrochen nach %zu von %zu Bytes.", done, length);
                bl_tls_close(dt);
                dt = NULL;
                goto out;
            }
            done += n;
            if (progress) progress(pctx, (double)done / (double)(length ? length : 1));
        }
    }
    bl_tls_close(dt);
    dt = NULL;
    code = ftp_reply(&c, text, sizeof text);
    if (code != 226 && code != 250) {
        if (strstr(text, "reuse"))
            errf(err, cap, "FTPS: Der Drucker verlangt TLS-Sitzungs-Wiederverwendung, die hier nicht geklappt hat (%s).", text);
        else
            errf(err, cap, "FTPS: Upload nicht bestätigt (%s).", text);
        goto out;
    }
    rc = BL_OK;
    ftp_cmd(&c, "QUIT", text, sizeof text);
out:
    if (dt) bl_tls_close(dt);
    bl_tls_close(c.tls);
    return rc;
}

// ================================================================ MQTT 3.1.1

typedef struct {
    uint8_t* d;
    size_t len, cap;
} buf_t;

static void b_put(buf_t* b, const void* src, size_t n) {
    if (b->len + n > b->cap) {
        size_t nc = b->cap ? b->cap * 2 : 256;
        while (nc < b->len + n) nc *= 2;
        b->d = realloc(b->d, nc);
        b->cap = nc;
    }
    memcpy(b->d + b->len, src, n);
    b->len += n;
}
static void b_u8(buf_t* b, uint8_t v) { b_put(b, &v, 1); }
static void b_u16(buf_t* b, uint16_t v) { uint8_t x[2] = {(uint8_t)(v >> 8), (uint8_t)v}; b_put(b, x, 2); }
static void b_str(buf_t* b, const char* s) { size_t n = strlen(s); b_u16(b, (uint16_t)n); b_put(b, s, n); }

static int mqtt_send(bl_tls* t, uint8_t type, const buf_t* body) {
    buf_t pk = {0};
    b_u8(&pk, type);
    size_t rem = body ? body->len : 0;
    do {
        uint8_t e = rem % 128;
        rem /= 128;
        if (rem) e |= 0x80;
        b_u8(&pk, e);
    } while (rem);
    if (body && body->len) b_put(&pk, body->d, body->len);
    int r = bl_tls_write_all(t, pk.d, pk.len);
    free(pk.d);
    return r;
}

static int read_exact(bl_tls* t, uint8_t* dst, size_t n) {
    size_t got = 0;
    while (got < n) {
        long r = bl_tls_read(t, dst + got, n - got);
        if (r <= 0) return -1;
        got += (size_t)r;
    }
    return 0;
}

// Liest ein Paket; *payload (malloc) muss freigegeben werden
static int mqtt_recv(bl_tls* t, uint8_t* type, uint8_t** payload, size_t* len) {
    uint8_t h;
    if (read_exact(t, &h, 1) != 0) return -1;
    size_t rem = 0, mul = 1;
    for (int i = 0; i < 4; ++i) {
        uint8_t e;
        if (read_exact(t, &e, 1) != 0) return -1;
        rem += (size_t)(e & 0x7F) * mul;
        mul *= 128;
        if (!(e & 0x80)) break;
    }
    if (rem > 8 * 1024 * 1024) return -1;
    uint8_t* p = malloc(rem + 1);
    if (rem && read_exact(t, p, rem) != 0) { free(p); return -1; }
    p[rem] = 0;
    *type = h;
    *payload = p;
    *len = rem;
    return 0;
}

int bl_mqtt_request(const bl_printer* p, const char* payload, const char* wait_for, int wait_s,
                    char* response, size_t rcap, char* err, size_t cap) {
    const int port = port_or(p->mqtt_port, 8883);
    const int to = timeout_of(p);
    char topic_req[160], topic_rep[160];
    snprintf(topic_req, sizeof topic_req, "device/%s/request", p->serial);
    snprintf(topic_rep, sizeof topic_rep, "device/%s/report", p->serial);
    if (response && rcap) response[0] = 0;

    int fd = bl_tcp_connect(p->host, port, to, err, cap);
    if (fd < 0) return BL_ERROR;
    bl_tls* t = bl_tls_start(fd, NULL, err, cap);
    if (!t) return BL_ERROR;

    int rc = BL_ERROR;
    uint8_t type;
    uint8_t* pl = NULL;
    size_t plen = 0;

    // CONNECT
    {
        buf_t b = {0};
        char cid[64];
        snprintf(cid, sizeof cid, "schichtwerk-%ld", (long)time(NULL));
        b_str(&b, "MQTT");
        b_u8(&b, 4);       // 3.1.1
        b_u8(&b, 0xC2);    // Benutzer, Passwort, Clean Session
        b_u16(&b, 60);
        b_str(&b, cid);
        b_str(&b, "bblp");
        b_str(&b, p->access_code);
        int w = mqtt_send(t, 0x10, &b);
        free(b.d);
        if (w != 0 || mqtt_recv(t, &type, &pl, &plen) != 0 || (type & 0xF0) != 0x20 || plen < 2) {
            errf(err, cap, "MQTT: keine Antwort vom Drucker.");
            goto out;
        }
        if (pl[1] != 0) {
            errf(err, cap, pl[1] == 4 || pl[1] == 5 ? "MQTT: Zugangscode abgelehnt."
                                                     : "MQTT: Verbindung abgelehnt (Code %d).", pl[1]);
            goto out;
        }
        free(pl);
        pl = NULL;
    }
    // SUBSCRIBE auf Reports
    {
        buf_t b = {0};
        b_u16(&b, 1);
        b_str(&b, topic_rep);
        b_u8(&b, 0);
        int w = mqtt_send(t, 0x82, &b);
        free(b.d);
        if (w != 0) { errf(err, cap, "MQTT: Abonnieren fehlgeschlagen."); goto out; }
    }
    // PUBLISH
    if (payload) {
        buf_t b = {0};
        b_str(&b, topic_req);
        b_put(&b, payload, strlen(payload));
        int w = mqtt_send(t, 0x30, &b);
        free(b.d);
        if (w != 0) { errf(err, cap, "MQTT: Senden fehlgeschlagen."); goto out; }
    }
    // Auf passenden Report warten
    rc = BL_TIMEOUT;
    {
        const time_t end = time(NULL) + (wait_s > 0 ? wait_s : 10);
        while (time(NULL) < end) {
            if (mqtt_recv(t, &type, &pl, &plen) != 0) break; // Zeitlimit oder Verbindung beendet
            if ((type & 0xF0) == 0x90 && plen >= 3 && pl[2] == 0x80) {
                errf(err, cap, "MQTT: Abonnieren abgelehnt – Seriennummer prüfen.");
                rc = BL_ERROR;
                free(pl);
                pl = NULL;
                break;
            }
            if ((type & 0xF0) == 0x30 && plen >= 2) {
                const size_t tl = ((size_t)pl[0] << 8) | pl[1];
                size_t off = 2 + tl;
                if ((type & 0x06) != 0) off += 2; // Packet-ID bei QoS > 0
                if (off <= plen) {
                    const char* msg = (const char*)pl + off;
                    if (!wait_for || strstr(msg, wait_for)) {
                        if (response && rcap) { strncpy(response, msg, rcap - 1); response[rcap - 1] = 0; }
                        rc = BL_OK;
                        free(pl);
                        pl = NULL;
                        break;
                    }
                }
            }
            free(pl);
            pl = NULL;
        }
    }
    if (rc == BL_TIMEOUT) errf(err, cap, "MQTT: Keine passende Antwort vom Drucker erhalten.");
    mqtt_send(t, 0xE0, NULL);
out:
    free(pl);
    bl_tls_close(t);
    return rc;
}

// ================================================================ Diagnose

int bl_tls_probe(const char* host, int port, int timeout_s, char* info, size_t cap) {
    int fd = bl_tcp_connect(host, port, timeout_s > 0 ? timeout_s : 8, info, cap);
    if (fd < 0) return BL_ERROR;
    bl_tls* t = bl_tls_start(fd, NULL, info, cap);
    if (!t) return BL_ERROR;
    char buf[256];
    long n = bl_tls_read(t, buf, sizeof buf - 1);
    if (n > 0) {
        buf[n] = 0;
        char* nl = strpbrk(buf, "\r\n");
        if (nl) *nl = 0;
        errf(info, cap, "Handshake ok, Server: %s", buf);
    } else {
        errf(info, cap, "Handshake ok, aber keine Begrüßung");
    }
    bl_tls_close(t);
    return BL_OK;
}
