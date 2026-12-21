// Only the short SDL diagnostic loads this into QEMU. Count swap calls
// without reading the GPU back, changing swap intervals or forcing a wait.
#define _GNU_SOURCE
#include <dlfcn.h>
#include <SDL.h>
#include <SDL_opengl.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>

static void (*swap_window)(SDL_Window *);
static unsigned swaps;

__attribute__((constructor)) static void init_probe(void) {
    swap_window = dlsym(RTLD_NEXT, "SDL_GL_SwapWindow");
    if (!swap_window) {
        fputs("cadence: cannot load SDL_GL_SwapWindow\n", stderr);
        _Exit(1);
    }
}

static long long now(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return 1000000000LL*t.tv_sec + t.tv_nsec;
}

void SDL_GL_SwapWindow(SDL_Window *window) {
    int w, h;
    SDL_GL_GetDrawableSize(window, &w, &h);
    if (w != 1920 || h != 1080) {
        swap_window(window);
        return;
    }
    if (swaps >= 2048) {
        if (swaps == 2048) fputs("Z overflow\n", stderr);
        ++swaps;
        swap_window(window);
        return;
    }
    if (swaps == 0) {
        const GLubyte *(*get_string)(GLenum) = SDL_GL_GetProcAddress("glGetString");
        const GLubyte *renderer = get_string && SDL_GL_GetCurrentWindow() == window
            ? get_string(GL_RENDERER) : NULL;
        if (!renderer) {
            fputs("cadence: cannot identify SDL GL renderer\n", stderr);
            _Exit(1);
        }
        fprintf(stderr, "Z renderer %.256s\n", renderer);
    }
    ++swaps;
    long long start = now();
    swap_window(window);
    fprintf(stderr, "Z swap %lld %lld\n", start, now());
}
