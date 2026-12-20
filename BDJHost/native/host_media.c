/* #983: HostMedia's natives on iOS: the Android build's desktop-harness host seam (native/host/host_media.c, what
 * BdjImages and BdjFonts do with android.graphics) over ImageIO and CoreText, same Java signatures. Here the functions
 * are registered by dobby_bdj_register_media (RegisterNatives) instead of exported Java_* symbols: the iOS app links
 * the JDK statically and has no library for System.loadLibrary to find. Builds for macOS too (the Mac check). */
#include <jni.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <CoreText/CoreText.h>
#include <ImageIO/ImageIO.h>
#include "bdj_host.h"
#define MAX_PIXELS (4L * 1920 * 1080)

/* (encoded bytes, int[2] wh out) -> non-premultiplied ARGB ints, or null */
static jintArray hm_decode(JNIEnv *env, jclass c, jbyteArray data, jintArray wh) {
    (void)c;
    jsize n = (*env)->GetArrayLength(env, data);
    jbyte *b = (*env)->GetByteArrayElements(env, data, NULL);
    CFDataRef cf = CFDataCreate(NULL, (const UInt8 *)b, n);
    (*env)->ReleaseByteArrayElements(env, data, b, JNI_ABORT);
    CGImageSourceRef src = CGImageSourceCreateWithData(cf, NULL);
    CFRelease(cf);
    if (!src) return NULL;
    CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, NULL);
    CFRelease(src);
    if (!img) return NULL;
    size_t w = CGImageGetWidth(img), h = CGImageGetHeight(img);
    if (w == 0 || h == 0 || (long)(w * h) > MAX_PIXELS) { CGImageRelease(img); return NULL; }
    uint32_t *px = calloc(w * h, 4);
    if (!px) { CGImageRelease(img); return NULL; }
    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(px, w, h, 8, w * 4, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    if (!ctx) { free(px); CGImageRelease(img); return NULL; }
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), img);
    CGContextRelease(ctx);
    CGImageRelease(img);
    for (size_t i = 0; i < w * h; i++) { /* premultiplied ARGB -> straight */
        uint32_t p = px[i], a = p >> 24;
        if (a != 0 && a != 255) {
            uint32_t r = ((p >> 16) & 255) * 255 / a, g = ((p >> 8) & 255) * 255 / a, bl = (p & 255) * 255 / a;
            px[i] = (a << 24) | ((r > 255 ? 255 : r) << 16) | ((g > 255 ? 255 : g) << 8) | (bl > 255 ? 255 : bl);
        }
    }
    jintArray out = (*env)->NewIntArray(env, (jsize)(w * h));
    if (out) (*env)->SetIntArrayRegion(env, out, 0, (jsize)(w * h), (const jint *)px);
    free(px);
    jint d[2] = {(jint)w, (jint)h};
    (*env)->SetIntArrayRegion(env, wh, 0, 2, d);
    return out;
}

static CFStringRef cfstr(JNIEnv *env, jstring s) {
    const jchar *u = (*env)->GetStringChars(env, s, NULL);
    CFStringRef r = CFStringCreateWithCharacters(NULL, u, (*env)->GetStringLength(env, s));
    (*env)->ReleaseStringChars(env, s, u);
    return r;
}

/* path: a disc font file or null; family: system font name; style: AWT bits (1 bold, 2 italic) -> CTFontRef or 0 */
static jlong hm_fontLoad(JNIEnv *env, jclass c, jstring path, jstring family, jint style, jint size) {
    (void)c;
    CTFontRef f = NULL;
    CGFloat pt = size > 0 ? size : 1;
    if (path) {
        const char *p = (*env)->GetStringUTFChars(env, path, NULL);
        CGDataProviderRef dp = CGDataProviderCreateWithFilename(p);
        (*env)->ReleaseStringUTFChars(env, path, p);
        if (dp) {
            CGFontRef g = CGFontCreateWithDataProvider(dp);
            CGDataProviderRelease(dp);
            if (g) { f = CTFontCreateWithGraphicsFont(g, pt, NULL, NULL); CGFontRelease(g); }
        }
    }
    if (!f && family) { CFStringRef n = cfstr(env, family); f = CTFontCreateWithName(n, pt, NULL); CFRelease(n); }
    if (f && (style & 3)) {
        CTFontSymbolicTraits t = ((style & 1) ? kCTFontBoldTrait : 0) | ((style & 2) ? kCTFontItalicTrait : 0);
        CTFontRef s = CTFontCreateCopyWithSymbolicTraits(f, pt, NULL, t, t);
        if (s) { CFRelease(f); f = s; }
    }
    return (jlong)(intptr_t)f;
}

static CTLineRef line_for(JNIEnv *env, CTFontRef f, jstring text) {
    CFStringRef s = cfstr(env, text);
    CFStringRef keys[] = {kCTFontAttributeName, kCTForegroundColorFromContextAttributeName};
    CFTypeRef vals[] = {f, kCFBooleanTrue};
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, (const void **)keys, (const void **)vals, 2,
                                               &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef as = CFAttributedStringCreate(NULL, s, attrs);
    CTLineRef l = CTLineCreateWithAttributedString(as);
    CFRelease(as); CFRelease(attrs); CFRelease(s);
    return l;
}

/* {ascent, descent, leading, width of "W"} */
static jintArray hm_fontMetrics(JNIEnv *env, jclass c, jlong h) {
    (void)c; CTFontRef f = (CTFontRef)(intptr_t)h;
    jint m[4] = {0};
    if (f) {
        m[0] = (jint)ceil(CTFontGetAscent(f)); m[1] = (jint)ceil(CTFontGetDescent(f)); m[2] = (jint)ceil(CTFontGetLeading(f));
        UniChar ch = 'W'; CGGlyph g; CGSize adv;
        if (CTFontGetGlyphsForCharacters(f, &ch, &g, 1)) { CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, &g, &adv, 1); m[3] = (jint)ceil(adv.width); }
    }
    jintArray out = (*env)->NewIntArray(env, 4);
    if (out) (*env)->SetIntArrayRegion(env, out, 0, 4, m);
    return out;
}

static jint hm_fontWidth(JNIEnv *env, jclass c, jlong h, jstring text) {
    (void)c; CTFontRef f = (CTFontRef)(intptr_t)h;
    if (!f || !text) return 0;
    CTLineRef l = line_for(env, f, text);
    double w = CTLineGetTypographicBounds(l, NULL, NULL, NULL);
    CFRelease(l);
    return (jint)lround(w);
}

/* BdjFonts.mask's layout: {w, h, originX, baselineY, alpha...} or null */
static jintArray hm_fontRender(JNIEnv *env, jclass c, jlong h, jstring text) {
    (void)c; CTFontRef f = (CTFontRef)(intptr_t)h;
    if (!f || !text || (*env)->GetStringLength(env, text) == 0) return NULL;
    CTLineRef l = line_for(env, f, text);
    CGFloat asc, desc, lead;
    double tw = CTLineGetTypographicBounds(l, &asc, &desc, &lead);
    int pad = 2, w = (int)ceil(tw) + 2 * pad, ht = (int)ceil(asc) + (int)ceil(desc) + 2 * pad;
    if (w <= 0 || ht <= 0 || (long)w * ht > 4096L * 512) { CFRelease(l); return NULL; }
    uint8_t *a = calloc((size_t)w * ht, 1);
    CGContextRef ctx = CGBitmapContextCreate(a, w, ht, 8, w, NULL, kCGImageAlphaOnly);
    int base = pad + (int)ceil(asc);
    if (ctx) {
        CGContextSetGrayFillColor(ctx, 1, 1);
        CGContextSetTextPosition(ctx, pad, ht - base);
        CTLineDraw(l, ctx);
        CGContextRelease(ctx);
    }
    CFRelease(l);
    jint *m = malloc(sizeof(jint) * (4 + (size_t)w * ht));
    if (!a || !m) { free(a); free(m); return NULL; }
    m[0] = w; m[1] = ht; m[2] = pad; m[3] = base;
    int any = 0;
    for (long i = 0; i < (long)w * ht; i++) { m[4 + i] = a[i]; any |= a[i]; }
    free(a);
    jintArray out = NULL;
    if (any) { out = (*env)->NewIntArray(env, 4 + w * ht); if (out) (*env)->SetIntArrayRegion(env, out, 0, 4 + w * ht, m); }
    free(m);
    return out;
}

static const JNINativeMethod METHODS[] = {
    {"decode", "([B[I)[I", (void *)hm_decode},
    {"fontLoad", "(Ljava/lang/String;Ljava/lang/String;II)J", (void *)hm_fontLoad},
    {"fontMetrics", "(J)[I", (void *)hm_fontMetrics},
    {"fontWidth", "(JLjava/lang/String;)I", (void *)hm_fontWidth},
    {"fontRender", "(JLjava/lang/String;)[I", (void *)hm_fontRender},
};

jint dobby_bdj_register_media(JNIEnv *env) {
    jclass c = (*env)->FindClass(env, "com/solarflare/dobby/player/bdj/HostMedia");
    if (!c) { (*env)->ExceptionClear(env); return JNI_ERR; }
    jint rc = (*env)->RegisterNatives(env, c, METHODS, sizeof METHODS / sizeof *METHODS);
    if (rc != JNI_OK) (*env)->ExceptionClear(env);
    (*env)->DeleteLocalRef(env, c);
    return rc;
}
