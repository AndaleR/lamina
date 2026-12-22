// Kleine TLS-Abstraktion: Secure Transport auf Apple-Systemen (mit SSLSetPeerID für
// Sitzungs-Wiederverwendung), OpenSSL anderswo (nur für Tests).
#ifndef BL_TLS_H
#define BL_TLS_H

#include <stddef.h>
#include <stdint.h>

typedef struct bl_tls bl_tls;

// Öffnet eine TCP-Verbindung (mit Zeitlimit).
int bl_tcp_connect(const char* host, int port, int timeout_s, char* err, size_t cap);

// TLS-Handshake auf einem verbundenen Socket. Gleiche session_id → Sitzung wird wiederverwendet.
// Das Zertifikat wird nicht geprüft (Drucker nutzen selbstsignierte Zertifikate im lokalen Netz).
bl_tls* bl_tls_start(int fd, const char* session_id, char* err, size_t cap);
long bl_tls_read(bl_tls* t, void* buf, size_t len);         // >0 Bytes, 0 = Ende, <0 = Fehler/Zeitlimit
int bl_tls_wait(bl_tls* t, int ms); // 1 = Daten lesbar, 0 = Zeit abgelaufen, <0 = Fehler
int bl_tls_write_all(bl_tls* t, const void* buf, size_t len); // 0 ok
void bl_tls_close(bl_tls* t);                                  // schließt auch den Socket
int bl_tls_was_resumed(bl_tls* t);

#endif
