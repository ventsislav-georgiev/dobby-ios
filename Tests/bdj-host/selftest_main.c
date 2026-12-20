/* #983: the BD-J host self-test as a command-line program: dobby_bdj_create_vm (in-process JVM, the layer in java.base,
 * HostMedia's natives registered), then BdjSelfTest.run() from bdj-selftest.jar. scripts/bdj-selftest.sh builds it for
 * the iOS simulator (run by `simctl spawn`) and for macOS. usage: bdj-selftest <bdj-dir>; exit 0 = every check passed. */
#include "bdj_host.h"
#include <stdio.h>
#include <time.h>
#include "listen_loopback.h"

static double ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }

int main(int argc, char **argv) {
    if (argc < 2) { fprintf(stderr, "usage: %s <bdj-dir>\n", argv[0]); return 2; }
    char err[256] = "", cp[2048];
    snprintf(cp, sizeof cp, "%s/bdj-selftest.jar", argv[1]);
    JavaVM *vm; JNIEnv *env;
    double t0 = ms();
    jint rc = dobby_bdj_create_vm(argv[1], cp, &vm, &env, err, sizeof err);
    if (rc != JNI_OK) { fprintf(stderr, "bdj-selftest: %s\n", err); return 1; }
    double t1 = ms();
    char port[16];
    snprintf(port, sizeof port, "%d", listen_loopback());
    jclass sys = (*env)->FindClass(env, "java/lang/System");
    jmethodID sp = (*env)->GetStaticMethodID(env, sys, "setProperty", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;");
    (*env)->CallStaticObjectMethod(env, sys, sp, (*env)->NewStringUTF(env, "dobby.test.port"), (*env)->NewStringUTF(env, port));
    jclass c = (*env)->FindClass(env, "BdjSelfTest");
    jmethodID m = c ? (*env)->GetStaticMethodID(env, c, "run", "()I") : NULL;
    jint fails = m ? (*env)->CallStaticIntMethod(env, c, m) : -1;
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); fails = -1; }
    printf("bdj-selftest: %s create_vm=%.0fms run=%.0fms\n", fails == 0 ? "ok" : "FAILED", t1 - t0, ms() - t1);
    fflush(stdout);
    /* no DestroyJavaVM: it waits for the layer's non-daemon threads (GUIManager's event queue); the app keeps one VM
     * for the process's lifetime, and a test process just exits */
    (void)vm;
    return fails == 0 ? 0 : 1;
}
