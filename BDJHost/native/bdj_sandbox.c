/* #985 (BD-J on iOS, P6): the Xlet sandbox's native half. The JDK has no SecurityManager to install, so the host
 * rebinds (RegisterNatives) the JDK natives a disc program could reach the device through, right after the VM starts and
 * before any Xlet loads:
 *   network   sun.nio.ch.Net.socket0 and UnixDomainSockets.socket0 (every Socket, ServerSocket, DatagramSocket and
 *             channel is made by one of them) and the InetAddress lookups refuse, for the whole VM: it only plays discs,
 *             with the player profile that has no BD-Live
 *   files     FileInputStream / FileOutputStream / RandomAccessFile open0, UnixFileSystem.list0 and the NIO
 *             UnixNativeDispatcher open0 / opendir0 ask org.videolan.XletSandbox.check first, then call the JDK's own
 *             native: disc code is confined to the roots dobby_bdj_confine gives
 *   native    NativeLibraries.load of a library not linked into the app asks XletSandbox.checkNative: disc code cannot
 *             load native code
 * The JDK's natives are found by dlsym (linked into the app on iOS) or in java.home's libjava / libnio (the Mac run).
 * Any one missing fails the VM start: no sandbox, no BD-J. */
#include "bdj_host.h"
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static jclass sandbox;
static jmethodID check_mid, list_mid, native_mid;

typedef void (*open_fn)(JNIEnv *, jobject, jstring);
typedef void (*open_bool_fn)(JNIEnv *, jobject, jstring, jboolean);
typedef void (*open_int_fn)(JNIEnv *, jobject, jstring, jint);
typedef jobjectArray (*list_fn)(JNIEnv *, jobject, jobject);
typedef jint (*nio_open_fn)(JNIEnv *, jclass, jlong, jint, jint);
typedef jlong (*nio_opendir_fn)(JNIEnv *, jclass, jlong);
typedef jboolean (*load_fn)(JNIEnv *, jclass, jobject, jstring, jboolean, jboolean);
static open_fn fis_open;
static open_bool_fn fos_open;
static open_int_fn raf_open;
static list_fn ufs_list;
static nio_open_fn nio_open;
static nio_opendir_fn nio_opendir;
static load_fn lib_load;

/* XletSandbox.check(path, write): 0 when allowed, -1 with its SecurityException pending */
static int checked(JNIEnv *env, jstring path, jboolean write) {
    (*env)->CallStaticVoidMethod(env, sandbox, check_mid, path, write);
    return (*env)->ExceptionCheck(env) ? -1 : 0;
}

static int checked_c(JNIEnv *env, jlong address, jboolean write) {
    jstring s = (*env)->NewStringUTF(env, (const char *)(intptr_t)address);
    if (!s) return -1;
    int rc = checked(env, s, write);
    (*env)->DeleteLocalRef(env, s);
    return rc;
}

static void h_fis_open(JNIEnv *env, jobject self, jstring path) {
    if (checked(env, path, JNI_FALSE) == 0) fis_open(env, self, path);
}

static void h_fos_open(JNIEnv *env, jobject self, jstring path, jboolean append) {
    if (checked(env, path, JNI_TRUE) == 0) fos_open(env, self, path, append);
}

static void h_raf_open(JNIEnv *env, jobject self, jstring path, jint mode) {
    if (checked(env, path, mode != 1 /* RandomAccessFile.O_RDONLY */) == 0) raf_open(env, self, path, mode);
}

static jobjectArray h_ufs_list(JNIEnv *env, jobject self, jobject file) {
    (*env)->CallStaticVoidMethod(env, sandbox, list_mid, file);
    return (*env)->ExceptionCheck(env) ? NULL : ufs_list(env, self, file);
}

static jint h_nio_open(JNIEnv *env, jclass c, jlong path, jint flags, jint mode) {
    if (checked_c(env, path, (flags & 3) != 0 /* O_WRONLY | O_RDWR */) != 0) return -1;
    return nio_open(env, c, path, flags, mode);
}

static jlong h_nio_opendir(JNIEnv *env, jclass c, jlong path) {
    return checked_c(env, path, JNI_FALSE) != 0 ? 0 : nio_opendir(env, c, path);
}

static jboolean h_lib_load(JNIEnv *env, jclass c, jobject impl, jstring name, jboolean builtin, jboolean throw_) {
    if (!builtin) {
        (*env)->CallStaticVoidMethod(env, sandbox, native_mid, name);
        if ((*env)->ExceptionCheck(env)) return JNI_FALSE;
    }
    return lib_load(env, c, impl, name, builtin, throw_);
}

static void refuse(JNIEnv *env, const char *cls, const char *msg) {
    jclass e = (*env)->FindClass(env, cls);
    if (e) (*env)->ThrowNew(env, e, msg);
}

static jint h_socket0(JNIEnv *env, jclass c, jboolean v6, jboolean stream, jboolean reuse, jboolean fast) {
    (void)c; (void)v6; (void)stream; (void)reuse; (void)fast;
    refuse(env, "java/net/SocketException", "xlet-sandbox: the network is off");
    return -1;
}

static jint h_unix_socket0(JNIEnv *env, jclass c) {
    (void)c;
    refuse(env, "java/net/SocketException", "xlet-sandbox: the network is off");
    return -1;
}

static jobjectArray h_lookup4(JNIEnv *env, jobject self, jstring host) {
    (void)self; (void)host;
    refuse(env, "java/net/UnknownHostException", "xlet-sandbox: the network is off");
    return NULL;
}

static jobjectArray h_lookup6(JNIEnv *env, jobject self, jstring host, jint characteristics) {
    (void)characteristics;
    return h_lookup4(env, self, host);
}

static jstring h_reverse(JNIEnv *env, jobject self, jbyteArray addr) {
    (void)self; (void)addr;
    refuse(env, "java/net/UnknownHostException", "xlet-sandbox: the network is off");
    return NULL;
}

/* the JDK's native: the app's own symbols (iOS links the JDK in), else java.home/lib/<lib> (the Mac run) */
static void *jdk_symbol(const char *home, const char *lib, const char *name) {
    void *p = dlsym(RTLD_DEFAULT, name);
    if (p || !home) return p;
    char path[1024];
    snprintf(path, sizeof path, "%s/lib/%s", home, lib);
    void *h = dlopen(path, RTLD_LAZY | RTLD_GLOBAL);
    return h ? dlsym(h, name) : NULL;
}

static jint bind_native(JNIEnv *env, const char *cls, const char *name, const char *sig, void *fn, char *err, size_t errlen) {
    jclass c = (*env)->FindClass(env, cls);
    JNINativeMethod m = {(char *)name, (char *)sig, fn};
    if (!c || (*env)->RegisterNatives(env, c, &m, 1) != JNI_OK) {
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        snprintf(err, errlen, "sandbox: cannot bind %s.%s", cls, name);
        return -110;
    }
    (*env)->DeleteLocalRef(env, c);
    return JNI_OK;
}

jint dobby_bdj_sandbox_install(JNIEnv *env, char *err, size_t errlen) {
    jclass s = (*env)->FindClass(env, "org/videolan/XletSandbox");
    if (!s) { (*env)->ExceptionClear(env); snprintf(err, errlen, "sandbox: no org.videolan.XletSandbox in the layer"); return -111; }
    sandbox = (*env)->NewGlobalRef(env, s);
    check_mid = (*env)->GetStaticMethodID(env, s, "check", "(Ljava/lang/String;Z)V");
    list_mid = check_mid ? (*env)->GetStaticMethodID(env, s, "checkList", "(Ljava/io/File;)V") : NULL;
    native_mid = list_mid ? (*env)->GetStaticMethodID(env, s, "checkNative", "(Ljava/lang/String;)V") : NULL;
    if (!native_mid) { (*env)->ExceptionClear(env); snprintf(err, errlen, "sandbox: XletSandbox lacks a check"); return -112; }

    char home[1024] = "";
    jclass sys = (*env)->FindClass(env, "java/lang/System");
    jmethodID gp = sys ? (*env)->GetStaticMethodID(env, sys, "getProperty", "(Ljava/lang/String;)Ljava/lang/String;") : NULL;
    jstring k = (*env)->NewStringUTF(env, "java.home");
    jstring v = gp && k ? (*env)->CallStaticObjectMethod(env, sys, gp, k) : NULL;
    if (v) {
        const char *u = (*env)->GetStringUTFChars(env, v, NULL);
        if (u) { snprintf(home, sizeof home, "%s", u); (*env)->ReleaseStringUTFChars(env, v, u); }
    }
    if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);

    fis_open = (open_fn)jdk_symbol(home, "libjava.dylib", "Java_java_io_FileInputStream_open0");
    fos_open = (open_bool_fn)jdk_symbol(home, "libjava.dylib", "Java_java_io_FileOutputStream_open0");
    raf_open = (open_int_fn)jdk_symbol(home, "libjava.dylib", "Java_java_io_RandomAccessFile_open0");
    ufs_list = (list_fn)jdk_symbol(home, "libjava.dylib", "Java_java_io_UnixFileSystem_list0");
    lib_load = (load_fn)jdk_symbol(home, "libjava.dylib", "Java_jdk_internal_loader_NativeLibraries_load");
    nio_open = (nio_open_fn)jdk_symbol(home, "libnio.dylib", "Java_sun_nio_fs_UnixNativeDispatcher_open0");
    nio_opendir = (nio_opendir_fn)jdk_symbol(home, "libnio.dylib", "Java_sun_nio_fs_UnixNativeDispatcher_opendir0");
    if (!fis_open || !fos_open || !raf_open || !ufs_list || !lib_load || !nio_open || !nio_opendir) {
        snprintf(err, errlen, "sandbox: a JDK file or library native is missing");
        return -113;
    }
    jint rc = JNI_OK;
#define BIND(c, n, s, f) if (rc == JNI_OK) rc = bind_native(env, c, n, s, (void *)(f), err, errlen)
    BIND("sun/nio/ch/Net", "socket0", "(ZZZZ)I", h_socket0);
    BIND("sun/nio/ch/UnixDomainSockets", "socket0", "()I", h_unix_socket0);
    BIND("java/net/Inet4AddressImpl", "lookupAllHostAddr", "(Ljava/lang/String;)[Ljava/net/InetAddress;", h_lookup4);
    BIND("java/net/Inet4AddressImpl", "getHostByAddr", "([B)Ljava/lang/String;", h_reverse);
    BIND("java/net/Inet6AddressImpl", "lookupAllHostAddr", "(Ljava/lang/String;I)[Ljava/net/InetAddress;", h_lookup6);
    BIND("java/net/Inet6AddressImpl", "getHostByAddr", "([B)Ljava/lang/String;", h_reverse);
    BIND("java/io/FileInputStream", "open0", "(Ljava/lang/String;)V", h_fis_open);
    BIND("java/io/FileOutputStream", "open0", "(Ljava/lang/String;Z)V", h_fos_open);
    BIND("java/io/RandomAccessFile", "open0", "(Ljava/lang/String;I)V", h_raf_open);
    BIND("java/io/UnixFileSystem", "list0", "(Ljava/io/File;)[Ljava/lang/String;", h_ufs_list);
    BIND("sun/nio/fs/UnixNativeDispatcher", "open0", "(JII)I", h_nio_open);
    BIND("sun/nio/fs/UnixNativeDispatcher", "opendir0", "(J)J", h_nio_opendir);
    BIND("jdk/internal/loader/NativeLibraries", "load",
         "(Ljdk/internal/loader/NativeLibraries$NativeLibraryImpl;Ljava/lang/String;ZZ)Z", h_lib_load);
#undef BIND
    return rc;
}

jint dobby_bdj_confine_env(JNIEnv *env, const char *store, const char *read_root) {
    if (!sandbox || !store) return -1;
    jclass str = (*env)->FindClass(env, "java/lang/String");
    jobjectArray w = str ? (*env)->NewObjectArray(env, 1, str, NULL) : NULL;
    jobjectArray r = str ? (*env)->NewObjectArray(env, read_root ? 1 : 0, str, NULL) : NULL;
    jstring ws = (*env)->NewStringUTF(env, store);
    jstring rs = read_root ? (*env)->NewStringUTF(env, read_root) : NULL;
    jmethodID m = (*env)->GetStaticMethodID(env, sandbox, "confine", "([Ljava/lang/String;[Ljava/lang/String;)V");
    jint rc = -1;
    if (w && r && ws && (!read_root || rs) && m) {
        (*env)->SetObjectArrayElement(env, w, 0, ws);
        if (rs) (*env)->SetObjectArrayElement(env, r, 0, rs);
        (*env)->CallStaticVoidMethod(env, sandbox, m, w, r);
        rc = (*env)->ExceptionCheck(env) ? -1 : JNI_OK;
    }
    if ((*env)->ExceptionCheck(env)) { (*env)->ExceptionDescribe(env); (*env)->ExceptionClear(env); }
    return rc;
}
