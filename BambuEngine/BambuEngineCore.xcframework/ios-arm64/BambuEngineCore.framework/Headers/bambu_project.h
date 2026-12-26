// Plain C interface an app would call to save a Bambu Studio project with Bambu's own engine.
#ifndef BAMBU_PROJECT_H
#define BAMBU_PROJECT_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct { uint32_t width, height; const uint8_t *rgba; } bp_picture; // 4 bytes per pixel, top row first; rgba NULL = none

typedef struct {
    const char *resources_dir;      // folder that holds profiles/BBL.json and profiles/BBL/
    const char *work_dir;           // writable scratch folder
    const char *output_path;        // the .3mf to write
    const char *object_name;
    // Model in millimeters, Z up. It is centered on the plate and set down on it.
    const float    *vertices;       // x y z per vertex
    size_t          vertex_count;
    const uint32_t *triangles;      // 3 vertex numbers per triangle
    size_t          triangle_count;
    const uint8_t  *triangle_color; // one per triangle, index into colors; NULL = all color 0
    const char *const *colors;      // "#RRGGBB", one filament each, 1 to 16
    size_t          color_count;
    const char *printer;            // "Bambu Lab P1S"
    const char *nozzle;             // "0.4"
    const char *process;            // preset name, or NULL for the printer's own default
    const char *filament;           // preset name, or NULL for the printer's own default (Bambu PLA Basic)
    bp_picture plate, no_light, top, pick; // all optional; top and pick only together
    int supports;                   // 0 = as in the print preset (off), 1 = automatic tree supports
} bp_project;

enum { BP_OK = 0, BP_BAD_INPUT = 1, BP_NO_PRESET = 2, BP_SAVE_FAILED = 3, BP_ENGINE_ERROR = 4, BP_TOO_BIG = 5, BP_CANCELLED = 6, BP_CANNOT_PRINT = 7 };

// Returns BP_OK or a code above, with a message in error. Not thread safe: one call at a time, off the main thread.
// warnings gets one line per thing worth telling the user, or an empty text. Nothing is sliced, so
// warnings that need slicing, such as parts in mid-air without supports, are not among them.
int bp_save_project(const bp_project *project, char *error, size_t error_size, char *warnings, size_t warnings_size);

typedef struct {
    double seconds, grams;
    int layers;
    int needs_supports; // 1 if parts hang in mid-air and supports was 0
} bp_sliced;
typedef int (*bp_progress)(int percent, void *context); // called on the engine's threads; return 1 to stop

// Slices for a printer with one nozzle and writes what the desktop app sends to a printer: a .gcode.3mf with the
// finished G-code, without the model. The pictures in the input are not used; the engine draws its own.
int bp_slice_project(const bp_project *project, bp_progress progress, void *context, bp_sliced *sliced,
                     char *error, size_t error_size, char *warnings, size_t warnings_size);

#ifdef __cplusplus
}
#endif
#endif
