// Test des LAN-Moduls gegen lokale Testserver (vsftpd mit require_ssl_reuse, mosquitto mit TLS)
#include "bambu_lan.h"
#include "../../Sources/BambuLAN/tls.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void prog(void* ctx, double f) { (void)ctx; static int last = -1; int p = (int)(f * 100); if (p / 25 != last) { last = p / 25; printf("  Fortschritt %d %%\n", p); } }

int main(int argc, char** argv) {
    bl_printer p = {"127.0.0.1", argc > 1 ? argv[1] : "12345678", "SN0TEST", 9990, 18883, 5};
    size_t n = 3 * 1024 * 1024 + 123;
    uint8_t* d = malloc(n);
    for (size_t i = 0; i < n; ++i) d[i] = (uint8_t)(i * 31 + 7);
    char err[300] = {0};
    int r = bl_ftps_upload(&p, "test.gcode.3mf", d, n, prog, NULL, err, sizeof err);
    printf("FTPS upload: %d %s\n", r, err);
    char resp[4096];
    r = bl_mqtt_request(&p, "{\"pushing\":{\"sequence_id\":\"1\",\"command\":\"pushall\"}}", "gcode_state", 5, resp, sizeof resp, err, sizeof err);
    printf("MQTT: %d %s | Antwort: %s\n", r, err, resp);
    return 0;
}
