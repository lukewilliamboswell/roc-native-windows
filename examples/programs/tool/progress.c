/*
 * progress.exe: the console tool the Programs example ships in its assets.
 *
 *     progress.exe [STEPS] [DELAY_MS]
 *
 * Writes one line per step, pausing DELAY_MS between them, so the app can
 * show output as it arrives. Each line is flushed as it is written: a
 * program writing to a pipe otherwise buffers its output until it exits.
 * Exits 0 after the last step, or 2 for arguments it cannot read.
 *
 * The build makes assets/progress.exe from this file with the pinned Zig
 * (it is never checked in). By hand, from examples/programs:
 *
 *     zig cc -target x86_64-windows-gnu -Os -s tool/progress.c -o assets/progress.exe
 */
#include <stdio.h>
#include <stdlib.h>
#include <windows.h>

static const char *const phases[] = {
    "Reading the catalog",
    "Checking signatures",
    "Indexing records",
    "Compacting pages",
    "Verifying totals",
    "Writing the summary",
};

static int number(const char *text, int low, int high, int *out) {
    char *end = NULL;
    long value = strtol(text, &end, 10);
    if (end == text || *end != '\0' || value < low || value > high) {
        return 0;
    }
    *out = (int)value;
    return 1;
}

int main(int argc, char **argv) {
    int steps = 6;
    int delay = 400;
    if ((argc > 1 && !number(argv[1], 1, 100, &steps)) ||
        (argc > 2 && !number(argv[2], 0, 10000, &delay)) || argc > 3) {
        fprintf(stderr, "usage: progress [STEPS 1-100] [DELAY_MS 0-10000]\n");
        return 2;
    }
    for (int i = 1; i <= steps; i++) {
        printf("Step %d of %d: %s\n", i, steps,
               phases[(i - 1) % (sizeof phases / sizeof phases[0])]);
        fflush(stdout);
        if (i < steps) {
            Sleep((DWORD)delay);
        }
    }
    printf("Finished %d steps\n", steps);
    fflush(stdout);
    return 0;
}
