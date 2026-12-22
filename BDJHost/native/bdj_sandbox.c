/* #985 (BD-J on iOS, P6): the Xlet sandbox's native half. The JDK has no SecurityManager to install, so the host
 * rebinds (RegisterNatives) the JDK natives a disc program could reach the device through, right after the VM starts and
 * before any Xlet loads:
 *   network   sun.nio.ch.Net.socket0 and UnixDomainSockets.socket0 (every Socket, ServerSocket, DatagramSocket and
 *             channel is made by one of them) and the InetAddress lookups refuse, for the whole VM: it only plays discs,
 *             with the player profile that has no BD-Live
 *   files     FileInputStream / FileOutputStream / RandomAccessFile open0, UnixFileSystem.list0 and the NIO
 *             UnixNativeDispatcher open0 / opendir0 ask org.videolan.XletSandbox.check first, then call the JDK's own
 *             native: disc code is confined to the roots dobby_bdj_confine gives
 *   mutators  delete, rename, mkdir, create, permission, owner, time and xattr setters (java.io and NIO, path, fd
 *             and *at forms) ask XletSandbox.checkMutate: only strictly under the writable roots; hard and symbolic
 *             links are refused to disc code everywhere (see bind_mutators and XletSandbox.audit)
 *   native    NativeLibraries.load of a library not linked into the app asks XletSandbox.checkNative: disc code cannot
 *             load native code
 * The JDK's natives are found by dlsym in this image (DobbyJDK.framework on iOS) or in java.home's libjava / libnio (the Mac run).
 * Any one missing fails the VM start: no sandbox, no BD-J. */
#include "bdj_host.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <sys/param.h>
#include <unistd.h>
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

/* ---- the file mutators: delete, rename, mkdir, create, permissions, owners, times, xattrs, links ----
 * Disc code may change only what lies strictly under its writable roots (XletSandbox.checkMutate); it may never make a
 * link (hard or symbolic), anywhere: a hard link is not seen by a canonical path, and a symbolic link made inside the
 * store after a check could lead out. An fd-based mutator is checked on the fd's path (F_GETPATH); an *at call on the
 * directory fd's path joined with the relative name. Each original is the JDK's own native, called once allowed. */
static jmethodID mutate_mid, mutate_file_mid, link_mid;

static int mut_s(JNIEnv *env, jstring path) {
    (*env)->CallStaticVoidMethod(env, sandbox, mutate_mid, path);
    return (*env)->ExceptionCheck(env) ? -1 : 0;
}

static int mut_cstr(JNIEnv *env, const char *p) {
    jstring s = (*env)->NewStringUTF(env, p);
    if (!s) return -1;
    int rc = mut_s(env, s);
    (*env)->DeleteLocalRef(env, s);
    return rc;
}

static int mut_c(JNIEnv *env, jlong address) { return mut_cstr(env, (const char *)(intptr_t)address); }

static int mut_file(JNIEnv *env, jobject file) {
    (*env)->CallStaticVoidMethod(env, sandbox, mutate_file_mid, file);
    return (*env)->ExceptionCheck(env) ? -1 : 0;
}

/* an fd's path; a path no root holds when the fd has none, so disc code is refused and the host is not */
static void fd_path(jint fd, char *out, size_t n) {
    char p[MAXPATHLEN];
    if (fcntl(fd, F_GETPATH, p) == -1) snprintf(out, n, "/nonexistent/xlet-sandbox-fd");
    else snprintf(out, n, "%s", p);
}

static int mut_fd(JNIEnv *env, jint fd) {
    char p[MAXPATHLEN];
    fd_path(fd, p, sizeof p);
    return mut_cstr(env, p);
}

/* the path an *at call names: absolute as given, else under the directory fd (or the working directory) */
static void at_path(jint dfd, jlong address, char *out, size_t n) {
    const char *rel = (const char *)(intptr_t)address;
    char dir[MAXPATHLEN];
    if (rel[0] == '/') { snprintf(out, n, "%s", rel); return; }
    if (dfd == AT_FDCWD) { if (!getcwd(dir, sizeof dir)) snprintf(dir, sizeof dir, "/nonexistent/xlet-sandbox-cwd"); }
    else fd_path(dfd, dir, sizeof dir);
    snprintf(out, n, "%s/%s", dir, rel);
}

static int mut_at(JNIEnv *env, jint dfd, jlong address) {
    char p[MAXPATHLEN * 2];
    at_path(dfd, address, p, sizeof p);
    return mut_cstr(env, p);
}

static int no_link(JNIEnv *env, const char *what) {
    jstring s = (*env)->NewStringUTF(env, what);
    if (!s) return -1;
    (*env)->CallStaticVoidMethod(env, sandbox, link_mid, s);
    (*env)->DeleteLocalRef(env, s);
    return (*env)->ExceptionCheck(env) ? -1 : 0;
}

/* java.io.UnixFileSystem (File.delete, renameTo, mkdir, createNewFile, setReadable/Writable/Executable, setReadOnly,
 * setLastModified) */
static void *o_delete0, *o_mkdir_io, *o_setro, *o_setperm, *o_setmtime, *o_rename_io, *o_create_excl;
static jboolean h_delete0(JNIEnv *env, jobject self, jobject f) {
    return mut_file(env, f) ? JNI_FALSE : ((jboolean (*)(JNIEnv *, jobject, jobject))o_delete0)(env, self, f);
}
static jboolean h_mkdir_io(JNIEnv *env, jobject self, jobject f) {
    return mut_file(env, f) ? JNI_FALSE : ((jboolean (*)(JNIEnv *, jobject, jobject))o_mkdir_io)(env, self, f);
}
static jboolean h_setro(JNIEnv *env, jobject self, jobject f) {
    return mut_file(env, f) ? JNI_FALSE : ((jboolean (*)(JNIEnv *, jobject, jobject))o_setro)(env, self, f);
}
static jboolean h_setperm(JNIEnv *env, jobject self, jobject f, jint a, jboolean e, jboolean o) {
    return mut_file(env, f) ? JNI_FALSE
        : ((jboolean (*)(JNIEnv *, jobject, jobject, jint, jboolean, jboolean))o_setperm)(env, self, f, a, e, o);
}
static jboolean h_setmtime(JNIEnv *env, jobject self, jobject f, jlong t) {
    return mut_file(env, f) ? JNI_FALSE : ((jboolean (*)(JNIEnv *, jobject, jobject, jlong))o_setmtime)(env, self, f, t);
}
static jboolean h_rename_io(JNIEnv *env, jobject self, jobject a, jobject b) {
    if (mut_file(env, a) || mut_file(env, b)) return JNI_FALSE;
    return ((jboolean (*)(JNIEnv *, jobject, jobject, jobject))o_rename_io)(env, self, a, b);
}
static jboolean h_create_excl(JNIEnv *env, jobject self, jstring p) {
    return mut_s(env, p) ? JNI_FALSE : ((jboolean (*)(JNIEnv *, jobject, jstring))o_create_excl)(env, self, p);
}

/* sun.nio.fs.UnixNativeDispatcher (Files.delete, move, createDirectory, setPosixFilePermissions, setOwner,
 * setLastModifiedTime, createLink, createSymbolicLink, SecureDirectoryStream, UserDefinedFileAttributeView) */
typedef void (*v_j)(JNIEnv *, jclass, jlong);
typedef void (*v_jj)(JNIEnv *, jclass, jlong, jlong);
typedef void (*v_ji)(JNIEnv *, jclass, jlong, jint);
typedef void (*v_jii)(JNIEnv *, jclass, jlong, jint, jint);
typedef void (*v_jjj)(JNIEnv *, jclass, jlong, jlong, jlong);
typedef void (*v_iii)(JNIEnv *, jclass, jint, jint, jint);
typedef void (*v_ii)(JNIEnv *, jclass, jint, jint);
typedef void (*v_ijj)(JNIEnv *, jclass, jint, jlong, jlong);
static void *o_link0, *o_symlink0, *o_unlink0, *o_rmdir0, *o_mkdir0, *o_chmod0, *o_mknod0, *o_rename0, *o_chown0,
    *o_lchown0, *o_utimes0, *o_lutimes0, *o_fchown0, *o_fchmod0, *o_futimes0, *o_futimens0, *o_fsetxattr0,
    *o_fremovexattr0, *o_openat0, *o_unlinkat0, *o_renameat0, *o_fchmodat0, *o_utimensat0, *o_clonefile0,
    *o_setattrlist0, *o_fsetattrlist0;

static void h_link0(JNIEnv *env, jclass c, jlong a, jlong b) {
    if (no_link(env, "a hard link") == 0) ((v_jj)o_link0)(env, c, a, b);
}
static void h_symlink0(JNIEnv *env, jclass c, jlong a, jlong b) {
    if (no_link(env, "a symbolic link") == 0) ((v_jj)o_symlink0)(env, c, a, b);
}
static void h_unlink0(JNIEnv *env, jclass c, jlong p) { if (mut_c(env, p) == 0) ((v_j)o_unlink0)(env, c, p); }
static void h_rmdir0(JNIEnv *env, jclass c, jlong p) { if (mut_c(env, p) == 0) ((v_j)o_rmdir0)(env, c, p); }
static void h_mkdir0(JNIEnv *env, jclass c, jlong p, jint m) { if (mut_c(env, p) == 0) ((v_ji)o_mkdir0)(env, c, p, m); }
static void h_chmod0(JNIEnv *env, jclass c, jlong p, jint m) { if (mut_c(env, p) == 0) ((v_ji)o_chmod0)(env, c, p, m); }
static void h_mknod0(JNIEnv *env, jclass c, jlong p, jint m, jlong d) {
    if (mut_c(env, p) == 0) ((void (*)(JNIEnv *, jclass, jlong, jint, jlong))o_mknod0)(env, c, p, m, d);
}
static void h_rename0(JNIEnv *env, jclass c, jlong a, jlong b) {
    if (mut_c(env, a) == 0 && mut_c(env, b) == 0) ((v_jj)o_rename0)(env, c, a, b);
}
static void h_chown0(JNIEnv *env, jclass c, jlong p, jint u, jint g) { if (mut_c(env, p) == 0) ((v_jii)o_chown0)(env, c, p, u, g); }
static void h_lchown0(JNIEnv *env, jclass c, jlong p, jint u, jint g) { if (mut_c(env, p) == 0) ((v_jii)o_lchown0)(env, c, p, u, g); }
static void h_utimes0(JNIEnv *env, jclass c, jlong p, jlong a, jlong m) { if (mut_c(env, p) == 0) ((v_jjj)o_utimes0)(env, c, p, a, m); }
static void h_lutimes0(JNIEnv *env, jclass c, jlong p, jlong a, jlong m) { if (mut_c(env, p) == 0) ((v_jjj)o_lutimes0)(env, c, p, a, m); }
static void h_fchown0(JNIEnv *env, jclass c, jint fd, jint u, jint g) { if (mut_fd(env, fd) == 0) ((v_iii)o_fchown0)(env, c, fd, u, g); }
static void h_fchmod0(JNIEnv *env, jclass c, jint fd, jint m) { if (mut_fd(env, fd) == 0) ((v_ii)o_fchmod0)(env, c, fd, m); }
static void h_futimes0(JNIEnv *env, jclass c, jint fd, jlong a, jlong m) { if (mut_fd(env, fd) == 0) ((v_ijj)o_futimes0)(env, c, fd, a, m); }
static void h_futimens0(JNIEnv *env, jclass c, jint fd, jlong a, jlong m) { if (mut_fd(env, fd) == 0) ((v_ijj)o_futimens0)(env, c, fd, a, m); }
static void h_fsetxattr0(JNIEnv *env, jclass c, jint fd, jlong n, jlong v, jint len) {
    if (mut_fd(env, fd) == 0) ((void (*)(JNIEnv *, jclass, jint, jlong, jlong, jint))o_fsetxattr0)(env, c, fd, n, v, len);
}
static void h_fremovexattr0(JNIEnv *env, jclass c, jint fd, jlong n) {
    if (mut_fd(env, fd) == 0) ((void (*)(JNIEnv *, jclass, jint, jlong))o_fremovexattr0)(env, c, fd, n);
}
static jint h_openat0(JNIEnv *env, jclass c, jint dfd, jlong p, jint flags, jint mode) {
    char full[MAXPATHLEN * 2];
    at_path(dfd, p, full, sizeof full);
    jstring s = (*env)->NewStringUTF(env, full);
    if (!s) return -1;
    int rc = checked(env, s, (flags & 3) != 0 /* O_WRONLY | O_RDWR */);
    (*env)->DeleteLocalRef(env, s);
    if (rc) return -1;
    return ((jint (*)(JNIEnv *, jclass, jint, jlong, jint, jint))o_openat0)(env, c, dfd, p, flags, mode);
}
static void h_unlinkat0(JNIEnv *env, jclass c, jint dfd, jlong p, jint flag) {
    if (mut_at(env, dfd, p) == 0) ((void (*)(JNIEnv *, jclass, jint, jlong, jint))o_unlinkat0)(env, c, dfd, p, flag);
}
static void h_renameat0(JNIEnv *env, jclass c, jint fa, jlong a, jint fb, jlong b) {
    if (mut_at(env, fa, a) == 0 && mut_at(env, fb, b) == 0)
        ((void (*)(JNIEnv *, jclass, jint, jlong, jint, jlong))o_renameat0)(env, c, fa, a, fb, b);
}
static void h_fchmodat0(JNIEnv *env, jclass c, jint dfd, jlong p, jint m, jint flag) {
    if (mut_at(env, dfd, p) == 0) ((void (*)(JNIEnv *, jclass, jint, jlong, jint, jint))o_fchmodat0)(env, c, dfd, p, m, flag);
}
static void h_utimensat0(JNIEnv *env, jclass c, jint dfd, jlong p, jlong a, jlong m, jint flag) {
    if (mut_at(env, dfd, p) == 0)
        ((void (*)(JNIEnv *, jclass, jint, jlong, jlong, jlong, jint))o_utimensat0)(env, c, dfd, p, a, m, flag);
}
/* sun.nio.fs.BsdNativeDispatcher (Files.copy's clone, the creation-time setter) */
static jint h_clonefile0(JNIEnv *env, jclass c, jlong src, jlong dst, jint flags) {
    if (checked_c(env, src, JNI_FALSE) || mut_c(env, dst)) return -1;
    return ((jint (*)(JNIEnv *, jclass, jlong, jlong, jint))o_clonefile0)(env, c, src, dst, flags);
}
static void h_setattrlist0(JNIEnv *env, jclass c, jlong p, jint a, jlong m, jlong t, jlong cr, jlong o) {
    if (mut_c(env, p) == 0)
        ((void (*)(JNIEnv *, jclass, jlong, jint, jlong, jlong, jlong, jlong))o_setattrlist0)(env, c, p, a, m, t, cr, o);
}
static void h_fsetattrlist0(JNIEnv *env, jclass c, jint fd, jint a, jlong m, jlong t, jlong cr, jlong o) {
    if (mut_fd(env, fd) == 0)
        ((void (*)(JNIEnv *, jclass, jint, jint, jlong, jlong, jlong, jlong))o_fsetattrlist0)(env, c, fd, a, m, t, cr, o);
}

/* the mutators, by class and JDK symbol. A JDK without one (utimes0 went in JDK 22, utimensat0 came) skips it;
 * XletSandbox.audit then refuses the start if a class declares a native that is neither hooked nor known read-only */
static const struct mutator {
    const char *cls, *name, *sig, *lib, *sym;
    void *hook;
    void **orig;
} MUTATORS[] = {
#define IO(n, s, h, o) {"java/io/UnixFileSystem", #n, s, "libjava.dylib", "Java_java_io_UnixFileSystem_" #n, (void *)h, &o}
    IO(delete0, "(Ljava/io/File;)Z", h_delete0, o_delete0),
    IO(createDirectory0, "(Ljava/io/File;)Z", h_mkdir_io, o_mkdir_io),
    IO(setReadOnly0, "(Ljava/io/File;)Z", h_setro, o_setro),
    IO(setPermission0, "(Ljava/io/File;IZZ)Z", h_setperm, o_setperm),
    IO(setLastModifiedTime0, "(Ljava/io/File;J)Z", h_setmtime, o_setmtime),
    IO(rename0, "(Ljava/io/File;Ljava/io/File;)Z", h_rename_io, o_rename_io),
    IO(createFileExclusively0, "(Ljava/lang/String;)Z", h_create_excl, o_create_excl),
#undef IO
#define NIO(n, s, h, o) {"sun/nio/fs/UnixNativeDispatcher", #n, s, "libnio.dylib", "Java_sun_nio_fs_UnixNativeDispatcher_" #n, (void *)h, &o}
    NIO(link0, "(JJ)V", h_link0, o_link0),
    NIO(symlink0, "(JJ)V", h_symlink0, o_symlink0),
    NIO(unlink0, "(J)V", h_unlink0, o_unlink0),
    NIO(rmdir0, "(J)V", h_rmdir0, o_rmdir0),
    NIO(mkdir0, "(JI)V", h_mkdir0, o_mkdir0),
    NIO(chmod0, "(JI)V", h_chmod0, o_chmod0),
    NIO(mknod0, "(JIJ)V", h_mknod0, o_mknod0),
    NIO(rename0, "(JJ)V", h_rename0, o_rename0),
    NIO(chown0, "(JII)V", h_chown0, o_chown0),
    NIO(lchown0, "(JII)V", h_lchown0, o_lchown0),
    NIO(utimes0, "(JJJ)V", h_utimes0, o_utimes0),
    NIO(lutimes0, "(JJJ)V", h_lutimes0, o_lutimes0),
    NIO(fchown0, "(III)V", h_fchown0, o_fchown0),
    NIO(fchmod0, "(II)V", h_fchmod0, o_fchmod0),
    NIO(futimes0, "(IJJ)V", h_futimes0, o_futimes0),
    NIO(futimens0, "(IJJ)V", h_futimens0, o_futimens0),
    NIO(fsetxattr0, "(IJJI)V", h_fsetxattr0, o_fsetxattr0),
    NIO(fremovexattr0, "(IJ)V", h_fremovexattr0, o_fremovexattr0),
    NIO(openat0, "(IJII)I", h_openat0, o_openat0),
    NIO(unlinkat0, "(IJI)V", h_unlinkat0, o_unlinkat0),
    NIO(renameat0, "(IJIJ)V", h_renameat0, o_renameat0),
    NIO(fchmodat0, "(IJII)V", h_fchmodat0, o_fchmodat0),
    NIO(utimensat0, "(IJJJI)V", h_utimensat0, o_utimensat0),
#undef NIO
#define BSDN(n, s, h, o) {"sun/nio/fs/BsdNativeDispatcher", #n, s, "libnio.dylib", "Java_sun_nio_fs_BsdNativeDispatcher_" #n, (void *)h, &o}
    BSDN(clonefile0, "(JJI)I", h_clonefile0, o_clonefile0),
    BSDN(setattrlist0, "(JIJJJJ)V", h_setattrlist0, o_setattrlist0),
    BSDN(fsetattrlist0, "(IIJJJJ)V", h_fsetattrlist0, o_fsetattrlist0),
#undef BSDN
};

/* #992: the image this file is linked into (DobbyJDK.framework in the app, ZeroJDK beside it), and only it: the default search
 * looks in the app executable first, whose native image (the core) defines the same Java_* names */
static void *own_image(void) {
    static void *self;
    Dl_info dli;
    if (!self && dladdr((void *)&own_image, &dli) && dli.dli_fname)
        self = dlopen(dli.dli_fname, RTLD_LAZY | RTLD_NOLOAD | RTLD_FIRST);
    return self;
}

/* the JDK's native: in this image (iOS links the JDK in beside the host), else java.home/lib/<lib> (the Mac run) */
static void *jdk_symbol(const char *home, const char *lib, const char *name) {
    void *self = own_image();
    void *p = self ? dlsym(self, name) : NULL;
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

/* binds every mutator the runtime declares, then XletSandbox.audit: any other native of those classes that is not
 * known read-only fails the start, so a JDK bump that adds a mutator cannot run unhooked */
static jint bind_mutators(JNIEnv *env, jclass s, const char *home, char *err, size_t errlen) {
    mutate_mid = (*env)->GetStaticMethodID(env, s, "checkMutate", "(Ljava/lang/String;)V");
    mutate_file_mid = mutate_mid ? (*env)->GetStaticMethodID(env, s, "checkMutateFile", "(Ljava/io/File;)V") : NULL;
    link_mid = mutate_file_mid ? (*env)->GetStaticMethodID(env, s, "refuseLink", "(Ljava/lang/String;)V") : NULL;
    jmethodID audit = link_mid ? (*env)->GetStaticMethodID(env, s, "audit", "([Ljava/lang/String;)V") : NULL;
    jclass str = audit ? (*env)->FindClass(env, "java/lang/String") : NULL;
    size_t n = sizeof MUTATORS / sizeof MUTATORS[0];
    jobjectArray hooked = str ? (*env)->NewObjectArray(env, (jsize)n, str, NULL) : NULL;
    if (!hooked) { (*env)->ExceptionClear(env); snprintf(err, errlen, "sandbox: XletSandbox lacks a mutator check"); return -114; }
    jsize k = 0;
    for (size_t i = 0; i < n; i++) {
        const struct mutator *m = &MUTATORS[i];
        jclass c = (*env)->FindClass(env, m->cls);
        if (!c) { (*env)->ExceptionClear(env); continue; }  /* no such class in this runtime: audit decides */
        jmethodID id = (*env)->GetStaticMethodID(env, c, m->name, m->sig);
        if (!id) { (*env)->ExceptionClear(env); id = (*env)->GetMethodID(env, c, m->name, m->sig); }
        (*env)->DeleteLocalRef(env, c);
        if (!id) { (*env)->ExceptionClear(env); continue; }  /* not in this JDK version: audit decides */
        *m->orig = jdk_symbol(home, m->lib, m->sym);
        if (!*m->orig) { snprintf(err, errlen, "sandbox: the JDK native %s is missing", m->sym); return -115; }
        jint rc = bind_native(env, m->cls, m->name, m->sig, m->hook, err, errlen);
        if (rc != JNI_OK) return rc;
        char dotted[160];
        snprintf(dotted, sizeof dotted, "%s.%s", m->cls, m->name);
        for (char *p = dotted; *p; p++) if (*p == '/') *p = '.';
        jstring js = (*env)->NewStringUTF(env, dotted);
        if (!js) return -114;
        (*env)->SetObjectArrayElement(env, hooked, k++, js);
        (*env)->DeleteLocalRef(env, js);
    }
    (*env)->CallStaticVoidMethod(env, s, audit, hooked);
    if ((*env)->ExceptionCheck(env)) {
        jthrowable t = (*env)->ExceptionOccurred(env);
        (*env)->ExceptionClear(env);
        jclass tc = (*env)->FindClass(env, "java/lang/Throwable");
        jmethodID gm = tc ? (*env)->GetMethodID(env, tc, "getMessage", "()Ljava/lang/String;") : NULL;
        jstring msg = gm ? (*env)->CallObjectMethod(env, t, gm) : NULL;
        const char *u = msg ? (*env)->GetStringUTFChars(env, msg, NULL) : NULL;
        snprintf(err, errlen, "sandbox: %s", u ? u : "the native audit failed");
        if (u) (*env)->ReleaseStringUTFChars(env, msg, u);
        if ((*env)->ExceptionCheck(env)) (*env)->ExceptionClear(env);
        return -116;
    }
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
    if (rc != JNI_OK) return rc;
    return bind_mutators(env, s, home, err, errlen);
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
