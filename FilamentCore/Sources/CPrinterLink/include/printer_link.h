// Puts files on a Bambu printer's microSD card over the home network (FTPS, port 990).
// It can also read the printer's status. It never starts a print. The calls block, so make them away from the main thread.
#ifndef PRINTER_LINK_H
#define PRINTER_LINK_H
#include <stddef.h>
#include <stdint.h>

enum {
    PL_OK = 0,
    PL_UNREACHABLE = 1, // nothing answers at that address
    PL_NOT_PRINTER = 2, // something answers, but not a printer's file server
    PL_CHANGED = 3,     // a different machine than the one that was set up; the access code was not sent
    PL_BAD_CODE = 4,    // the access code was refused
    PL_NO_CARD = 5,     // the printer won't store the file
    PL_FULL = 6,        // the file doesn't fit
    PL_LOST = 7,        // the connection broke, or the file didn't arrive whole
    PL_CANCELLED = 8,
    PL_FILE = 9         // the file to send can't be read, or its name can't be used
};

typedef struct {
    const char *host;   // address on the home network
    int port;           // 990
    const char *code;   // the access code on the printer's screen
    const uint8_t *pin; // SHA-256 of the printer's certificate from pl_check, or NULL
    int plain_ok;       // the file itself may travel unencrypted if the printer fails to encrypt it, as some A1 printers are said to
} pl_printer;

typedef struct {
    uint8_t pin[32];
    char serial[64];    // the name in the printer's certificate, which is its serial number
    int64_t space;      // free bytes on the card, or -1 if the printer doesn't say
    int bambu;          // the certificate says it was issued by Bambu Lab
} pl_about;

// Called while waiting and between pieces; return 1 to stop.
typedef int (*pl_progress)(int64_t sent, int64_t total, void *context);

// Marks which addresses accept a connection on the port. hosts holds IPv4 addresses as numbers, 192.168.1.20 as 0xC0A80114.
// Returns PL_UNREACHABLE when every connection failed by itself, with no refusal or silence from anyone. That happens
// without a network, or when the app isn't allowed to use it.
int pl_open(const uint32_t *hosts, size_t count, int port, int wait_ms, uint8_t *open, pl_progress progress, void *context);

// Reads the certificate of whatever answers there. Never signs in, so code and pin aren't used and nothing secret is sent.
int pl_meet(const pl_printer *printer, pl_about *about, pl_progress progress, void *context);

// Signs in and out again.
int pl_check(const pl_printer *printer, pl_about *about, pl_progress progress, void *context);

// Sends the file as "<name><ending>" to the top level of the card. If that name is taken it becomes "<name> 2<ending>"
// and so on, so nothing on the card is replaced. stored gets the final name.
// A file that doesn't arrive whole is deleted again if the printer can still be reached.
int pl_send(const pl_printer *printer, const char *path, const char *name, const char *ending,
            char *stored, size_t stored_size, pl_progress progress, void *context);

// Looks at one report from the printer; return 1 when it has what was wanted.
typedef int (*pl_look)(const uint8_t *report, size_t size, void *context);

// Asks the printer for its full status once and hands its reports to look (MQTT, port 8883). It sends nothing else,
// so it can't change or start anything. serial is the printer's serial number. PL_LOST when no wanted report came in time.
int pl_status(const pl_printer *printer, const char *serial, pl_look look, void *look_context, pl_progress progress, void *context);
#endif
