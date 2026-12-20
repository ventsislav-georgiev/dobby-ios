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

/* host_media.c: HostMedia's natives (ImageIO, CoreText) on com/solarflare/dobby/player/bdj/HostMedia. */
jint dobby_bdj_register_media(JNIEnv *env);
#endif
