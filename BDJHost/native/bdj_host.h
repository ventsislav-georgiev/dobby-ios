/* #983 (BD-J on iOS, P4): the BD-J host. Creates the JVM in-process (OpenJDK Zero, ZeroJDK.xcframework) with the BD-J
 * layer patched into java.base and registers the host natives (host_media.c). P5 hands the VM to libbluray
 * (bd_set_bdj_host_vm) or the JNI entry points (bd_set_bdj_jvm_api). */
#ifndef DOBBY_BDJ_HOST_H
#define DOBBY_BDJ_HOST_H
#include <jni.h>
#include <stddef.h>

/* bdj_dir holds layer-native.jar, jvm-ios.args and bdj-host.jar (scripts/build-bdj-layer-ios.sh); extra_cp is appended
 * to the class path or NULL. java.home is the VM's own: on iOS <executable dir>/lib, where the runtime image goes.
 * Returns JNI_OK, or a JNI error / -100 (bad bdj_dir) with a reason in err. */
jint dobby_bdj_create_vm(const char *bdj_dir, const char *extra_cp, JavaVM **vm, JNIEnv **env, char *err, size_t errlen);

/* #984: the process VM, made once (a JVM cannot be created twice in a process; a failed create is remembered): the
 * VM and a global ref to IosBdj.prepare()'s class loader, for bd_set_bdj_host_vm(vm, loader). JNI_OK or an error with err. */
jint dobby_bdj_shared_vm(const char *bdj_dir, void **vm, void **loader, char *err, size_t errlen);

/* #984: System.setProperty in the shared VM (value NULL: clearProperty), from any thread. JNI_OK, or -1 with no VM. */
jint dobby_bdj_set_property(const char *key, const char *value);

/* host_media.c: HostMedia's natives (ImageIO, CoreText) on com/solarflare/dobby/player/bdj/HostMedia. */
jint dobby_bdj_register_media(JNIEnv *env);

/* #985: the Xlet sandbox (bdj_sandbox.c), installed by dobby_bdj_create_vm before anything else runs: the network off
 * for the VM, disc code's file opens and listings confined, no native code loaded from a disc. JNI_OK or an error. */
jint dobby_bdj_sandbox_install(JNIEnv *env, char *err, size_t errlen);

/* #985: the roots disc code may use: store (read and write: the per-disc store) and read_root (read only, or NULL: a
 * disc folder). Until it is called disc code reads only the runtime image. In the shared VM from any thread
 * (dobby_bdj_confine) or on a thread already attached (dobby_bdj_confine_env). JNI_OK, or -1. */
jint dobby_bdj_confine(const char *store, const char *read_root);
jint dobby_bdj_confine_env(JNIEnv *env, const char *store, const char *read_root);
#endif
