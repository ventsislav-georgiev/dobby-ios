/* #983: JNI_CreateJavaVM in-process with the BD-J layer (see bdj_host.h). The options are what the Android build's
 * desktop harness passes to java (scripts/disc-host.sh): --patch-module java.base=<layer>, then jvm-ios.args, one
 * option per line in the single-string form JNI takes (--add-exports=java.base/<pkg>=ALL-UNNAMED). */
#include "bdj_host.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_OPTS 512

static char *join(const char *a, const char *b, const char *c) {
    size_t n = strlen(a) + strlen(b) + (c ? strlen(c) : 0) + 1;
    char *s = malloc(n);
    if (s) snprintf(s, n, "%s%s%s", a, b, c ? c : "");
    return s;
}

jint dobby_bdj_create_vm(const char *bdj_dir, const char *extra_cp, JavaVM **vm, JNIEnv **env, char *err, size_t errlen) {
    JavaVMOption opts[MAX_OPTS];
    char *owned[MAX_OPTS];
    int n = 0, o = 0;
    jint rc = -100;
    if (!bdj_dir || !vm || !env) { snprintf(err, errlen, "no bdj dir"); return rc; }
    char *path = join(bdj_dir, "/jvm-ios.args", NULL);
    FILE *f = path ? fopen(path, "r") : NULL;
    free(path);
    if (!f) { snprintf(err, errlen, "no jvm-ios.args in %s", bdj_dir); return rc; }
    char *cp = join("-Djava.class.path=", bdj_dir, "/bdj-host.jar");
    if (cp && extra_cp) { char *c2 = join(cp, ":", extra_cp); free(cp); cp = c2; }
    owned[o++] = cp;
    owned[o++] = join("--patch-module=java.base=", bdj_dir, "/layer-native.jar");
    /* #985: libbluray's cache of the disc's files (CacheDir) goes under java.io.tmpdir; the JDK's default (/var/tmp) is
     * outside an iOS app's container, so it is the process's own temporary directory, which the sandbox allows */
    const char *tmp = getenv("TMPDIR");
    if (tmp && tmp[0]) owned[o++] = join("-Djava.io.tmpdir=", tmp, NULL);
    for (int i = 0; i < o; i++) opts[n++].optionString = owned[i];
    static char *fixed[] = {"-Xmx192m", "-Xss1m", "-Dorg.videolan.bdj.nosecuritymanager=true", "-Dfile.encoding=UTF-8"};
    for (size_t i = 0; i < sizeof fixed / sizeof *fixed; i++) opts[n++].optionString = fixed[i];
    char line[1024];
    while (fgets(line, sizeof line, f)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!line[0] || line[0] == '#') continue;
        if (n >= MAX_OPTS) { snprintf(err, errlen, "jvm-ios.args: more than %d options", MAX_OPTS); goto out; }
        owned[o] = strdup(line);
        opts[n++].optionString = owned[o++];
    }
    for (int i = 0; i < n; i++) {
        if (!opts[i].optionString) { snprintf(err, errlen, "out of memory"); goto out; }
        opts[i].extraInfo = NULL;
    }
    JavaVMInitArgs args = {.version = JNI_VERSION_1_8, .nOptions = n, .options = opts, .ignoreUnrecognized = JNI_FALSE};
    rc = JNI_CreateJavaVM(vm, (void **)env, &args);
    if (rc != JNI_OK) { snprintf(err, errlen, "JNI_CreateJavaVM rc=%d", (int)rc); goto out; }
    rc = dobby_bdj_register_media(*env);
    if (rc != JNI_OK) snprintf(err, errlen, "RegisterNatives HostMedia rc=%d", (int)rc);
    else rc = dobby_bdj_sandbox_install(*env, err, errlen); /* #985: before any Xlet can load */
out:
    fclose(f);
    for (int i = 0; i < o; i++) free(owned[i]);
    return rc;
}

/* #984: the app's one VM (bdj_host.h). */
#include <pthread.h>
static pthread_mutex_t shared_mu = PTHREAD_MUTEX_INITIALIZER;
static JavaVM *shared_vm;
static jobject shared_loader;
static char shared_err[256];

static jint prepare_loader(JNIEnv *env, char *err, size_t errlen) {
    jclass c = (*env)->FindClass(env, "com/solarflare/dobby/player/bdj/IosBdj");
    jmethodID m = c ? (*env)->GetStaticMethodID(env, c, "prepare", "()Ljava/lang/ClassLoader;") : NULL;
    jobject l = m ? (*env)->CallStaticObjectMethod(env, c, m) : NULL;
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); l = NULL; }
    if (!l) { snprintf(err, errlen, "IosBdj.prepare failed"); return -101; }
    shared_loader = (*env)->NewGlobalRef(env, l);
    return JNI_OK;
}

jint dobby_bdj_shared_vm(const char *bdj_dir, void **vm, void **loader, char *err, size_t errlen) {
    pthread_mutex_lock(&shared_mu);
    jint rc = JNI_OK;
    if (!shared_vm && !shared_err[0]) {
        JavaVM *v = NULL;
        JNIEnv *env = NULL;
        rc = dobby_bdj_create_vm(bdj_dir, NULL, &v, &env, shared_err, sizeof shared_err);
        if (rc == JNI_OK) rc = prepare_loader(env, shared_err, sizeof shared_err);
        if (rc == JNI_OK) shared_vm = v;
        else if (!shared_err[0]) snprintf(shared_err, sizeof shared_err, "rc=%d", (int)rc);
    }
    if (!shared_vm) {
        if (rc == JNI_OK) rc = -102;
        snprintf(err, errlen, "%s", shared_err);
    } else {
        *vm = shared_vm;
        *loader = shared_loader;
    }
    pthread_mutex_unlock(&shared_mu);
    return rc;
}

jint dobby_bdj_set_property(const char *key, const char *value) {
    pthread_mutex_lock(&shared_mu);
    JavaVM *vm = shared_vm;
    pthread_mutex_unlock(&shared_mu);
    if (!vm || !key) return -1;
    JNIEnv *env = NULL;
    int attached = 0;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_8) == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThreadAsDaemon(vm, (void **)&env, NULL) != JNI_OK) return -1;
        attached = 1;
    }
    jint rc = -1;
    jclass sys = (*env)->FindClass(env, "java/lang/System");
    jstring k = (*env)->NewStringUTF(env, key);
    jstring v = value ? (*env)->NewStringUTF(env, value) : NULL;
    jmethodID m = !sys ? NULL : value ? (*env)->GetStaticMethodID(env, sys, "setProperty", "(Ljava/lang/String;Ljava/lang/String;)Ljava/lang/String;")
                                      : (*env)->GetStaticMethodID(env, sys, "clearProperty", "(Ljava/lang/String;)Ljava/lang/String;");
    if (m && k && (!value || v)) {
        if (value) (*env)->CallStaticObjectMethod(env, sys, m, k, v);
        else (*env)->CallStaticObjectMethod(env, sys, m, k);
        rc = (*env)->ExceptionCheck(env) ? -1 : JNI_OK;
    }
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
    if (v) (*env)->DeleteLocalRef(env, v);
    if (k) (*env)->DeleteLocalRef(env, k);
    if (attached) (*vm)->DetachCurrentThread(vm);
    return rc;
}

/* #985: XletSandbox.confine in the shared VM (bdj_host.h). */
jint dobby_bdj_confine(const char *store, const char *read_root) {
    pthread_mutex_lock(&shared_mu);
    JavaVM *vm = shared_vm;
    pthread_mutex_unlock(&shared_mu);
    if (!vm || !store) return -1;
    JNIEnv *env = NULL;
    int attached = 0;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_8) == JNI_EDETACHED) {
        if ((*vm)->AttachCurrentThreadAsDaemon(vm, (void **)&env, NULL) != JNI_OK) return -1;
        attached = 1;
    }
    jint rc = dobby_bdj_confine_env(env, store, read_root);
    if (attached) (*vm)->DetachCurrentThread(vm);
    return rc;
}
