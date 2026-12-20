// Schichtwerk – Bambu-Lab-LAN-Anbindung (LAN-only + Entwicklermodus)
// FTPS (implizit, Port 990, mit TLS-Sitzungs-Wiederverwendung) und MQTT 3.1.1 über TLS (Port 8883).
// Alle Funktionen blockieren: aus einem Hintergrund-Thread aufrufen.

#ifndef BAMBU_LAN_H
#define BAMBU_LAN_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct bl_printer {
    const char* host;         // IP-Adresse oder Hostname
    const char* access_code;  // Zugangscode vom Druckerdisplay
    const char* serial;       // Seriennummer
    int ftp_port;             // 0 = 990
    int mqtt_port;            // 0 = 8883
    int timeout_s;            // 0 = 15
} bl_printer;

typedef void (*bl_progress_fn)(void* ctx, double fraction);

enum { BL_OK = 0, BL_TIMEOUT = 1, BL_ERROR = -1 };

// Lädt Daten als Datei ins Hauptverzeichnis des Druckerspeichers hoch.
int bl_ftps_upload(const bl_printer* printer, const char* remote_name,
                   const uint8_t* data, size_t length,
                   bl_progress_fn progress, void* progress_ctx,
                   char* error, size_t error_capacity);

// Verbindet per MQTT, abonniert device/<serial>/report, sendet payload an device/<serial>/request
// und wartet bis zu wait_s Sekunden auf eine Report-Nachricht, die wait_for enthält.
// Die Nachricht landet in response (abgeschnitten auf response_capacity-1).
// payload darf NULL sein (dann nur warten). Rückgabe: BL_OK, BL_TIMEOUT oder BL_ERROR.
int bl_mqtt_request(const bl_printer* printer, const char* payload, const char* wait_for, int wait_s,
                    char* response, size_t response_capacity,
                    char* error, size_t error_capacity);

// Diagnose: TCP-Verbindung + TLS-1.2-Handshake (Secure Transport) und erste Serverantwort lesen.
// info erhält eine kurze Beschreibung. Rückgabe BL_OK oder BL_ERROR.
int bl_tls_probe(const char* host, int port, int timeout_s, char* info, size_t info_capacity);

#ifdef __cplusplus
}
#endif

#endif
