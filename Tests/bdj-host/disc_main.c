/* #984: the BD-J disc proof in the simulator. The app's path without the UI: the shared VM (bdj_host.c) handed to
 * libbluray (bd_set_bdj_host_vm), the disc opened, BD-Live off and the per-disc roots set as Dobby/Disc/DiscBDJ.swift
 * does, bd_play, then bd_read_ext until the Xlet's graphics come through the ARGB overlay callback.
 * Usage: bdj-disc <bdj dir> <disc folder> <store dir>. Exit 0 when the Xlet's red rectangle is drawn. */
#include "bdj_host.h"
#include <Bluray/bluray.h>
#include <Bluray/overlay.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static int draws, flushes, opaque;
static uint32_t probe; /* the pixel at 150,150 (inside the Xlet's rectangle) */

static void argb_cb(void *h, const BD_ARGB_OVERLAY *ov) {
    (void)h;
    if (!ov || ov->plane != BD_OVERLAY_IG) return;
    if (ov->cmd == BD_ARGB_OVERLAY_FLUSH) { flushes++; return; }
    if (ov->cmd != BD_ARGB_OVERLAY_DRAW || !ov->argb) return;
    draws++;
    for (int y = 0; y < ov->h; y++)
        for (int x = 0; x < ov->w; x++)
            if (ov->argb[y * ov->stride + x] >> 24) opaque++;
    if (150 >= ov->x && 150 < ov->x + ov->w && 150 >= ov->y && 150 < ov->y + ov->h)
        probe = ov->argb[(150 - ov->y) * ov->stride + (150 - ov->x)];
}

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec / 1e9; }

int main(int argc, char **argv) {
    if (argc < 4) { fprintf(stderr, "usage: bdj-disc <bdj dir> <disc> <store>\n"); return 2; }
    char err[256] = "", path[1024];
    void *vm = NULL, *loader = NULL;
    double t0 = now();
    if (dobby_bdj_shared_vm(argv[1], &vm, &loader, err, sizeof err) != JNI_OK) { printf("FAIL vm: %s\n", err); return 1; }
    double tvm = now();
    bd_set_bdj_host_vm(vm, loader);
    BLURAY *bd = bd_open(argv[2], NULL);
    const BLURAY_DISC_INFO *di = bd ? bd_get_disc_info(bd) : NULL;
    if (!di) { printf("FAIL open %s\n", argv[2]); return 1; }
    printf("disc: bdj_detected=%d libjvm_detected=%d bdj_handled=%d first_play_supported=%d\n", di->bdj_detected,
           di->libjvm_detected, di->bdj_handled, di->first_play_supported);
    bd_set_player_setting(bd, BLURAY_PLAYER_SETTING_PLAYER_PROFILE, (0x01 << 16) | 0x0110);
    snprintf(path, sizeof path, "%s/persistent", argv[3]);
    bd_set_player_setting_str(bd, BLURAY_PLAYER_PERSISTENT_ROOT, path);
    snprintf(path, sizeof path, "%s/cache", argv[3]);
    bd_set_player_setting_str(bd, BLURAY_PLAYER_CACHE_ROOT, path);
    snprintf(path, sizeof path, "%s/copy", argv[3]);
    if (dobby_bdj_set_property("dobby.bdj.copy.root", path) != JNI_OK) { printf("FAIL property\n"); return 1; }
    bd_register_argb_overlay_proc(bd, NULL, argb_cb, NULL);
    if (!bd_play(bd)) { printf("FAIL bd_play\n"); return 1; }
    static unsigned char buf[6144 * 8];
    double end = now() + 30;
    while (now() < end && !(opaque && flushes)) {
        BD_EVENT ev;
        int n = bd_read_ext(bd, buf, sizeof buf, &ev);
        while (ev.event != BD_EVENT_NONE) {
            if (ev.event == BD_EVENT_ERROR) { printf("FAIL BD_EVENT_ERROR %u\n", ev.param); return 1; }
            if (!bd_get_event(bd, &ev)) break;
        }
        if (n <= 0) usleep(20000);
    }
    printf("overlay: draws=%d flushes=%d opaque_px=%d pixel(150,150)=%08x\n", draws, flushes, opaque, probe);
    printf("timing: create_vm=%.0fms first_frame=%.0fms\n", (tvm - t0) * 1000, (now() - tvm) * 1000);
    int ok = opaque > 0 && flushes > 0 && probe == 0xc8ff0000u;
    printf("%s bdj-disc: the Xlet's red rectangle (alpha 200) reached the ARGB overlay\n", ok ? "PASS" : "FAIL");
    fflush(stdout);
    _exit(ok ? 0 : 1); /* the layer's non-daemon threads would keep DestroyJavaVM waiting (see selftest_main.c) */
}
