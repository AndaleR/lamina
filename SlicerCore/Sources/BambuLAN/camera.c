// Lamina – Kamerabild der Bambu-Lab-Drucker im LAN
// X-, H- und P2-Serie: RTSP über TLS (Port 322), H.264 in RTP, alles über dieselbe TCP-Verbindung (RFC 2326, 6184)
// A1- und P1-Serie: einzelne JPEG-Bilder über TLS (Port 6000)
#include "bambu_lan.h"
#include "tls.h"

#include <ctype.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>

static void errf(char* err, size_t cap, const char* fmt, ...) {
    if (!err || !cap) return;
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(err, cap, fmt, ap);
    va_end(ap);
}

typedef struct {
    uint8_t* d;
    size_t len, cap;
} vec;

static int vec_put(vec* b, const void* src, size_t n) {
    if (b->len + n > b->cap) {
        size_t nc = b->cap ? b->cap : 4096;
        while (nc < b->len + n) nc *= 2;
        uint8_t* nd = realloc(b->d, nc);
        if (!nd) return -1;
        b->d = nd;
        b->cap = nc;
    }
    if (n) memcpy(b->d + b->len, src, n);
    b->len += n;
    return 0;
}

// Wartet höchstens limit_s auf Daten. 1 = lesbar, 0 = abgebrochen, -1 = Fehler/Zeitlimit
static int wait_data(bl_tls* t, const volatile int32_t* cancel, int limit_s) {
    const time_t end = time(NULL) + limit_s;
    for (;;) {
        if (*cancel) return 0;
        const int w = bl_tls_wait(t, 250);
        if (w != 0) return w;
        if (time(NULL) >= end) return -1;
    }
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

// ---------------------------------------------------------------- MD5 (nur für die RTSP-Anmeldung)

static void md5_block(uint32_t h[4], const uint8_t* p) {
    static const uint8_t R[64] = {7,12,17,22,7,12,17,22,7,12,17,22,7,12,17,22,5,9,14,20,5,9,14,20,5,9,14,20,5,9,14,20,
                                  4,11,16,23,4,11,16,23,4,11,16,23,4,11,16,23,6,10,15,21,6,10,15,21,6,10,15,21,6,10,15,21};
    static const uint32_t K[64] = {
        0xd76aa478,0xe8c7b756,0x242070db,0xc1bdceee,0xf57c0faf,0x4787c62a,0xa8304613,0xfd469501,
        0x698098d8,0x8b44f7af,0xffff5bb1,0x895cd7be,0x6b901122,0xfd987193,0xa679438e,0x49b40821,
        0xf61e2562,0xc040b340,0x265e5a51,0xe9b6c7aa,0xd62f105d,0x02441453,0xd8a1e681,0xe7d3fbc8,
        0x21e1cde6,0xc33707d6,0xf4d50d87,0x455a14ed,0xa9e3e905,0xfcefa3f8,0x676f02d9,0x8d2a4c8a,
        0xfffa3942,0x8771f681,0x6d9d6122,0xfde5380c,0xa4beea44,0x4bdecfa9,0xf6bb4b60,0xbebfbc70,
        0x289b7ec6,0xeaa127fa,0xd4ef3085,0x04881d05,0xd9d4d039,0xe6db99e5,0x1fa27cf8,0xc4ac5665,
        0xf4292244,0x432aff97,0xab9423a7,0xfc93a039,0x655b59c3,0x8f0ccc92,0xffeff47d,0x85845dd1,
        0x6fa87e4f,0xfe2ce6e0,0xa3014314,0x4e0811a1,0xf7537e82,0xbd3af235,0x2ad7d2bb,0xeb86d391};
    uint32_t w[16], a = h[0], b = h[1], c = h[2], d = h[3];
    for (int i = 0; i < 16; ++i)
        w[i] = (uint32_t)p[i*4] | (uint32_t)p[i*4+1] << 8 | (uint32_t)p[i*4+2] << 16 | (uint32_t)p[i*4+3] << 24;
    for (int i = 0; i < 64; ++i) {
        uint32_t f; int g;
        if (i < 16)      { f = (b & c) | (~b & d); g = i; }
        else if (i < 32) { f = (d & b) | (~d & c); g = (5*i + 1) & 15; }
        else if (i < 48) { f = b ^ c ^ d;          g = (3*i + 5) & 15; }
        else             { f = c ^ (b | ~d);       g = (7*i) & 15; }
        const uint32_t x = a + f + K[i] + w[g];
        a = d; d = c; c = b;
        b += (x << R[i]) | (x >> (32 - R[i]));
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d;
}

static void md5_hex(const char* s, char out[33]) {
    uint32_t h[4] = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476};
    const size_t n = strlen(s);
    size_t i = 0;
    for (; i + 64 <= n; i += 64) md5_block(h, (const uint8_t*)s + i);
    uint8_t tail[128] = {0};
    const size_t r = n - i;
    memcpy(tail, s + i, r);
    tail[r] = 0x80;
    const size_t tl = r < 56 ? 64 : 128;
    const uint64_t bits = (uint64_t)n * 8;
    for (int k = 0; k < 8; ++k) tail[tl - 8 + (size_t)k] = (uint8_t)(bits >> (8 * k));
    md5_block(h, tail);
    if (tl == 128) md5_block(h, tail + 64);
    for (int k = 0; k < 16; ++k) snprintf(out + 2 * k, 3, "%02x", (unsigned)(h[k / 4] >> (8 * (k % 4))) & 0xFF);
}

static const char B64[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static void b64_encode(const char* s, char* out, size_t cap) {
    const size_t n = strlen(s);
    size_t o = 0;
    for (size_t i = 0; i < n && o + 5 < cap; i += 3) {
        const uint32_t v = (uint32_t)(uint8_t)s[i] << 16 | (i + 1 < n ? (uint32_t)(uint8_t)s[i+1] << 8 : 0)
                         | (i + 2 < n ? (uint32_t)(uint8_t)s[i+2] : 0);
        out[o++] = B64[v >> 18];
        out[o++] = B64[(v >> 12) & 63];
        out[o++] = i + 1 < n ? B64[(v >> 6) & 63] : '=';
        out[o++] = i + 2 < n ? B64[v & 63] : '=';
    }
    out[o] = 0;
}

static size_t b64_decode(const char* s, size_t n, uint8_t* out, size_t cap) {
    uint32_t v = 0;
    int bits = 0;
    size_t o = 0;
    for (size_t i = 0; i < n; ++i) {
        const char* p = s[i] ? strchr(B64, s[i]) : NULL;
        if (!p) break;
        v = v << 6 | (uint32_t)(p - B64);
        bits += 6;
        if (bits >= 8) { bits -= 8; if (o < cap) out[o++] = (uint8_t)(v >> bits); }
    }
    return o;
}

// ---------------------------------------------------------------- RTSP

typedef struct {
    bl_tls* t;
    const volatile int32_t* cancel;
    const char* code;
    char url[300];      // ohne Zugangsdaten
    int cseq;
    int digest, basic;
    char realm[160], nonce[200];
    char session[128];
    int keepalive_s;
    int status;         // letzte Antwort
    char head[8192];    // Kopfzeilen der letzten Antwort
    vec body;
} rtsp;

// Kopfzeile suchen (Groß-/Kleinschreibung egal); from = NULL → von vorn
static const char* header(const char* head, const char* name) {
    const size_t n = strlen(name);
    for (const char* p = strchr(head, '\n'); p; p = strchr(p, '\n')) {
        ++p;
        if (strncasecmp(p, name, n) == 0 && p[n] == ':') {
            p += n + 1;
            while (*p == ' ' || *p == '\t') ++p;
            return p;
        }
    }
    return NULL;
}

static void copy_until(char* dst, size_t cap, const char* src, const char* stop) {
    size_t n = strcspn(src, stop);
    if (n >= cap) n = cap - 1;
    memcpy(dst, src, n);
    dst[n] = 0;
}

// Wert aus key="wert" in einer Zeile
static int quoted(const char* line, const char* key, char* dst, size_t cap) {
    const size_t len = strcspn(line, "\r\n"), kl = strlen(key);
    for (size_t i = 0; i + kl + 1 < len; ++i) {
        if (strncasecmp(line + i, key, kl) == 0 && line[i + kl] == '=' && (i == 0 || !isalnum((unsigned char)line[i-1]))) {
            const char* v = line + i + kl + 1;
            if (*v == '"') copy_until(dst, cap, v + 1, "\"\r\n");
            else copy_until(dst, cap, v, ",\r\n ");
            return 1;
        }
    }
    return 0;
}

static void read_challenge(rtsp* r) {
    r->digest = r->basic = 0;
    for (const char* p = r->head; (p = header(p, "WWW-Authenticate")) != NULL;) {
        if (strncasecmp(p, "Digest", 6) == 0) {
            r->digest = quoted(p, "nonce", r->nonce, sizeof r->nonce);
            quoted(p, "realm", r->realm, sizeof r->realm);
        } else if (strncasecmp(p, "Basic", 5) == 0) {
            r->basic = 1;
        }
    }
}

static int rtsp_send(rtsp* r, const char* method, const char* url, const char* extra) {
    char auth[900] = "";
    if (r->digest) {
        char a[700], h1[33], h2[33], resp[33];
        snprintf(a, sizeof a, "bblp:%s:%s", r->realm, r->code);
        md5_hex(a, h1);
        snprintf(a, sizeof a, "%s:%s", method, url);
        md5_hex(a, h2);
        snprintf(a, sizeof a, "%s:%s:%s", h1, r->nonce, h2);
        md5_hex(a, resp);
        snprintf(auth, sizeof auth,
                 "Authorization: Digest username=\"bblp\", realm=\"%s\", nonce=\"%s\", uri=\"%s\", response=\"%s\"\r\n",
                 r->realm, r->nonce, url, resp);
    } else if (r->basic) {
        char plain[160], enc[260];
        snprintf(plain, sizeof plain, "bblp:%s", r->code);
        b64_encode(plain, enc, sizeof enc);
        snprintf(auth, sizeof auth, "Authorization: Basic %s\r\n", enc);
    }
    char sess[160] = "";
    if (r->session[0]) snprintf(sess, sizeof sess, "Session: %s\r\n", r->session);
    char out[2400];
    const int n = snprintf(out, sizeof out, "%s %s RTSP/1.0\r\nCSeq: %d\r\nUser-Agent: Lamina\r\n%s%s%s\r\n",
                           method, url, ++r->cseq, auth, sess, extra ? extra : "");
    if (n <= 0 || (size_t)n >= sizeof out) return -1;
    return bl_tls_write_all(r->t, out, (size_t)n);
}

// Liest das nächste Element: 1 = RTP-Paket (channel, body), 2 = RTSP-Antwort, 0 = abgebrochen, -1 = Fehler
static int rtsp_next(rtsp* r, int* channel) {
    const int w = wait_data(r->t, r->cancel, 12);
    if (w <= 0) return w;
    uint8_t c;
    if (read_exact(r->t, &c, 1) != 0) return -1;
    r->body.len = 0;
    if (c == '$') {
        uint8_t h[3];
        if (read_exact(r->t, h, 3) != 0) return -1;
        const size_t n = (size_t)h[1] << 8 | h[2];
        *channel = h[0];
        if (vec_put(&r->body, NULL, 0) != 0) return -1;
        if (r->body.cap < n) {
            uint8_t* nd = realloc(r->body.d, 65536);
            if (!nd) return -1;
            r->body.d = nd;
            r->body.cap = 65536;
        }
        if (n && read_exact(r->t, r->body.d, n) != 0) return -1;
        r->body.len = n;
        return 1;
    }
    size_t n = 0;
    r->head[n++] = (char)c;
    while (n < sizeof r->head - 1) {
        if (read_exact(r->t, (uint8_t*)r->head + n, 1) != 0) return -1;
        ++n;
        if (n >= 4 && memcmp(r->head + n - 4, "\r\n\r\n", 4) == 0) break;
        if (n >= 2 && memcmp(r->head + n - 2, "\n\n", 2) == 0) break;
    }
    r->head[n] = 0;
    r->status = 0;
    if (strncmp(r->head, "RTSP/", 5) == 0) {
        const char* sp = strchr(r->head, ' ');
        if (sp) r->status = atoi(sp + 1);
    }
    const char* cl = header(r->head, "Content-Length");
    const long len = cl ? atol(cl) : 0;
    if (len < 0 || len > 256 * 1024) return -1;
    uint8_t tmp[1024];
    for (long left = len; left > 0;) {
        const size_t k = left < (long)sizeof tmp ? (size_t)left : sizeof tmp;
        if (read_exact(r->t, tmp, k) != 0 || vec_put(&r->body, tmp, k) != 0) return -1;
        left -= (long)k;
    }
    if (vec_put(&r->body, "", 1) != 0) return -1; // als Text lesbar
    return 2;
}

// Anfrage senden und Antwort abwarten, bei 401 einmal mit Anmeldung wiederholen
static int rtsp_call(rtsp* r, const char* method, const char* url, const char* extra) {
    for (int attempt = 0; attempt < 2; ++attempt) {
        if (rtsp_send(r, method, url, extra) != 0) return -1;
        int ch, k;
        do {
            k = rtsp_next(r, &ch);
            if (k <= 0) return k;
        } while (k == 1 || strncmp(r->head, "RTSP/", 5) != 0);
        if (r->status != 401 || attempt == 1) return 1;
        read_challenge(r);
        if (!r->digest && !r->basic) return 1;
    }
    return 1;
}

typedef struct {
    bl_frame_fn fn;
    void* ctx;
    vec au;        // laufendes Bild (AVCC)
    vec fu;        // laufende zerlegte NAL-Einheit
    int fu_open, key, started, has_sps, has_pps;
    int have_ts;
    uint32_t ts;
} h264;

static void h264_flush(h264* h) {
    if (h->au.len && h->has_sps && h->has_pps && (h->started || h->key)) {
        h->started = 1; // erst ab dem ersten vollständigen Bild anzeigen
        h->fn(h->ctx, h->key ? BL_FRAME_H264_KEY : BL_FRAME_H264, h->au.d, h->au.len);
    }
    h->au.len = 0;
    h->key = 0;
}

static void h264_nal(h264* h, const uint8_t* p, size_t n) {
    if (!n) return;
    const int type = p[0] & 0x1F;
    if (type == 7) { h->has_sps = 1; h->fn(h->ctx, BL_FRAME_SPS, p, n); return; }
    if (type == 8) { h->has_pps = 1; h->fn(h->ctx, BL_FRAME_PPS, p, n); return; }
    if (type == 9 || type == 12) return; // Trenner und Fülldaten
    if (type == 5) h->key = 1;
    const uint8_t len[4] = {(uint8_t)(n >> 24), (uint8_t)(n >> 16), (uint8_t)(n >> 8), (uint8_t)n};
    if (h->au.len + n > 16u * 1024 * 1024) { h->au.len = 0; return; }
    vec_put(&h->au, len, 4);
    vec_put(&h->au, p, n);
}

static void h264_rtp(h264* h, const uint8_t* p, size_t n, int payload_type) {
    if (n < 12 || (p[0] >> 6) != 2 || (p[1] & 0x7F) != payload_type) return;
    const int marker = p[1] >> 7;
    const uint32_t ts = (uint32_t)p[4] << 24 | (uint32_t)p[5] << 16 | (uint32_t)p[6] << 8 | p[7];
    size_t off = 12 + 4u * (p[0] & 0x0F);
    if (p[0] & 0x10) { // Erweiterungskopf
        if (off + 4 > n) return;
        off += 4 + 4u * ((size_t)p[off + 2] << 8 | p[off + 3]);
    }
    size_t end = n;
    if (p[0] & 0x20) { // Füllbytes
        if (p[n - 1] > n) return;
        end = n - p[n - 1];
    }
    if (off >= end) return;
    if (h->have_ts && ts != h->ts) h264_flush(h); // fehlender Marker
    h->ts = ts;
    h->have_ts = 1;
    p += off;
    n = end - off;
    const int type = p[0] & 0x1F;
    if (type >= 1 && type <= 23) {
        h264_nal(h, p, n);
    } else if (type == 24) { // STAP-A: mehrere kleine NAL-Einheiten
        for (size_t i = 1; i + 2 <= n;) {
            const size_t k = (size_t)p[i] << 8 | p[i + 1];
            i += 2;
            if (i + k > n) break;
            h264_nal(h, p + i, k);
            i += k;
        }
    } else if (type == 28 && n >= 2) { // FU-A: zerlegte NAL-Einheit
        if (p[1] & 0x80) {
            const uint8_t nh = (uint8_t)((p[0] & 0xE0) | (p[1] & 0x1F));
            h->fu.len = 0;
            h->fu_open = 1;
            vec_put(&h->fu, &nh, 1);
        }
        if (h->fu_open && h->fu.len + n < 16u * 1024 * 1024) vec_put(&h->fu, p + 2, n - 2);
        if ((p[1] & 0x40) && h->fu_open) {
            h264_nal(h, h->fu.d, h->fu.len);
            h->fu_open = 0;
        }
    }
    if (marker) h264_flush(h);
}

static int run_rtsp(bl_tls* t, const char* host, int port, const char* code, bl_frame_fn fn, void* ctx,
                    const volatile int32_t* cancel, char* err, size_t cap) {
    int rc = BL_ERROR, k;
    rtsp* r = calloc(1, sizeof *r);
    h264 h = {0};
    if (!r) return BL_ERROR;
    r->t = t;
    r->cancel = cancel;
    r->code = code;
    h.fn = fn;
    h.ctx = ctx;
    snprintf(r->url, sizeof r->url, "rtsps://%s:%d/streaming/live/1", host, port);

    k = rtsp_call(r, "DESCRIBE", r->url, "Accept: application/sdp\r\n");
    if (k < 0) { errf(err, cap, "Die Kamera antwortet nicht. Ist die Live-Ansicht im LAN am Drucker eingeschaltet?"); goto out; }
    if (k == 0) { rc = BL_OK; goto out; }
    if (r->status == 401) { errf(err, cap, "Die Kamera lehnt den Zugangscode ab."); goto out; }
    if (r->status != 200) { errf(err, cap, "Die Kamera meldet Fehler %d.", r->status); goto out; }

    // SDP: erste Videospur
    int pt = 96;
    char control[300] = "", base[300], track[620];
    snprintf(base, sizeof base, "%s", r->url);
    const char* cb = header(r->head, "Content-Base");
    if (cb && *cb != '\r') copy_until(base, sizeof base, cb, "\r\n");
    {
        const char* v = r->body.len ? strstr((const char*)r->body.d, "m=video") : NULL;
        if (!v) { errf(err, cap, "Die Kamera liefert kein Videobild."); goto out; }
        char codec[40] = "";
        const char* line = v;
        sscanf(v, "m=video %*s %*s %d", &pt);
        while ((line = strchr(line, '\n')) != NULL) {
            ++line;
            if (strncmp(line, "m=", 2) == 0) break;
            int lp;
            if (sscanf(line, "a=rtpmap:%d", &lp) == 1 && lp == pt) {
                const char* sp = strchr(line, ' ');
                if (sp) copy_until(codec, sizeof codec, sp + 1, "/\r\n ");
            } else if (strncmp(line, "a=control:", 10) == 0) {
                copy_until(control, sizeof control, line + 10, "\r\n");
            } else if (strncmp(line, "a=fmtp:", 7) == 0) {
                const size_t ll = strcspn(line, "\r\n");
                const char* sp = strstr(line, "sprop-parameter-sets=");
                if (sp && sp < line + ll) {
                    sp += 21;
                    for (;;) {
                        const size_t n = strcspn(sp, ",; \r\n");
                        uint8_t ps[1024];
                        const size_t m = b64_decode(sp, n, ps, sizeof ps);
                        if (m && ((ps[0] & 0x1F) == 7 || (ps[0] & 0x1F) == 8)) h264_nal(&h, ps, m);
                        if (sp[n] != ',') break;
                        sp += n + 1;
                    }
                }
            }
        }
        if (codec[0] && strcasecmp(codec, "H264") != 0) {
            errf(err, cap, "Die Kamera sendet das Videoformat %s, das Lamina noch nicht kennt.", codec);
            goto out;
        }
    }
    if (strncasecmp(control, "rtsp", 4) == 0) snprintf(track, sizeof track, "%s", control);
    else if (!control[0] || strcmp(control, "*") == 0) snprintf(track, sizeof track, "%s", base);
    else snprintf(track, sizeof track, "%s%s%s", base, base[strlen(base) - 1] == '/' ? "" : "/", control);

    k = rtsp_call(r, "SETUP", track, "Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n");
    if (k == 0) { rc = BL_OK; goto out; }
    if (k < 0 || r->status != 200) { errf(err, cap, "Die Kamera nimmt die Verbindung nicht an (%d).", k < 0 ? 0 : r->status); goto out; }
    r->keepalive_s = 25;
    const char* s = header(r->head, "Session");
    if (s) {
        copy_until(r->session, sizeof r->session, s, "; \r\n");
        const char* to = strstr(s, "timeout=");
        if (to && to < s + strcspn(s, "\r\n")) {
            const int v = atoi(to + 8) / 2;
            if (v >= 2 && v < r->keepalive_s) r->keepalive_s = v;
        }
    }
    int video_channel = 0;
    const char* tr = header(r->head, "Transport");
    if (tr) {
        const char* il = strstr(tr, "interleaved=");
        if (il && il < tr + strcspn(tr, "\r\n")) video_channel = atoi(il + 12);
    }
    k = rtsp_call(r, "PLAY", base, "Range: npt=0.000-\r\n");
    if (k == 0) { rc = BL_OK; goto out; }
    if (k < 0 || r->status != 200) { errf(err, cap, "Die Kamera startet das Bild nicht (%d).", k < 0 ? 0 : r->status); goto out; }

    time_t last = time(NULL);
    for (;;) {
        int ch = -1;
        k = rtsp_next(r, &ch);
        if (k == 0) { rc = BL_OK; break; }
        if (k < 0) { errf(err, cap, "Das Kamerabild ist abgerissen."); break; }
        if (k == 1 && ch == video_channel) h264_rtp(&h, r->body.d, r->body.len, pt);
        const time_t now = time(NULL);
        if (now - last >= r->keepalive_s) {
            last = now;
            if (rtsp_send(r, "OPTIONS", base, NULL) != 0) { errf(err, cap, "Das Kamerabild ist abgerissen."); break; }
        }
    }
    if (rc == BL_OK) rtsp_send(r, "TEARDOWN", base, NULL);
out:
    free(h.au.d);
    free(h.fu.d);
    free(r->body.d);
    free(r);
    return rc;
}

// ---------------------------------------------------------------- Einzelbilder (A1, P1)

static uint32_t le32(const uint8_t* p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }

static int run_jpeg(bl_tls* t, const char* code, bl_frame_fn fn, void* ctx,
                    const volatile int32_t* cancel, char* err, size_t cap) {
    uint8_t hello[80] = {0};
    hello[0] = 0x40;  // Länge der Anmeldedaten
    hello[5] = 0x30;  // Typ 0x3000
    memcpy(hello + 16, "bblp", 4);
    size_t cl = strlen(code);
    if (cl > 32) cl = 32;
    memcpy(hello + 48, code, cl);
    if (bl_tls_write_all(t, hello, sizeof hello) != 0) { errf(err, cap, "Die Kamera nimmt die Anmeldung nicht an."); return BL_ERROR; }

    vec img = {0};
    int rc = BL_ERROR, frames = 0;
    for (;;) {
        const int w = wait_data(t, cancel, 20);
        if (w == 0) { rc = BL_OK; break; }
        uint8_t h[16];
        size_t n = 0;
        int ok = w > 0 && read_exact(t, h, sizeof h) == 0;
        if (ok) {
            n = le32(h);
            ok = n > 0 && n <= 8u * 1024 * 1024;
        }
        if (ok && img.cap < n) {
            uint8_t* nd = realloc(img.d, n);
            ok = nd != NULL;
            if (ok) { img.d = nd; img.cap = n; }
        }
        ok = ok && read_exact(t, img.d, n) == 0;
        if (!ok) {
            errf(err, cap, frames ? "Das Kamerabild ist abgerissen."
                                  : "Die Kamera liefert kein Bild. Zugangscode und Kamera-Einstellung am Drucker prüfen.");
            break;
        }
        if (n > 4 && img.d[0] == 0xFF && img.d[1] == 0xD8) {
            ++frames;
            fn(ctx, BL_FRAME_JPEG, img.d, n);
        }
    }
    free(img.d);
    return rc;
}

int bl_camera_run(const char* host, int port, const char* code, int kind, bl_frame_fn fn, void* ctx,
                  const volatile int32_t* cancel, char* err, size_t cap) {
    if (port <= 0) port = kind == BL_CAM_JPEG ? 6000 : 322;
    int fd = bl_tcp_connect(host, port, 8, err, cap);
    if (fd < 0) {
        errf(err, cap, "Die Kamera ist nicht erreichbar (Port %d). Ist die Live-Ansicht im LAN am Drucker eingeschaltet?", port);
        return BL_ERROR;
    }
    bl_tls* t = bl_tls_start(fd, NULL, err, cap);
    if (!t) return BL_ERROR;
    const int rc = kind == BL_CAM_JPEG ? run_jpeg(t, code, fn, ctx, cancel, err, cap)
                                       : run_rtsp(t, host, port, code, fn, ctx, cancel, err, cap);
    bl_tls_close(t);
    return rc;
}
