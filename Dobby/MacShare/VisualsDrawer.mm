#import "VisualsDrawer.h"
#include <TargetConditionals.h>
#if TARGET_OS_OSX
#define GL_SILENCE_DEPRECATION
#import <VideoToolbox/VideoToolbox.h>
#include <OpenGL/CGLIOSurface.h>
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#include <projectM-4/projectM.h>
#include <pthread/qos.h>
#include <atomic>
#include <condition_variable>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include "VisualsHear.h"
#include "VisualsLimiter.h"
#include "VisualsWords.h"

namespace {
int64_t ns() { return (int64_t) clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
[[noreturn]] void broken(const char *what) { throw std::runtime_error(what); }

/// The finished picture, sharpened, straight into the encoder's own planes: no copy.
struct Planes {
    struct Target { GLuint tex[2], fbo[2]; };
    int w, h; CGLContextObj ctx; GLuint prog, vao; std::map<IOSurfaceID, Target> known;
    Planes(int w, int h, CGLContextObj c) : w(w), h(h), ctx(c) {
        prog = Limiter::program("#version 410 core\nin vec2 uv; out vec4 o; uniform sampler2D t; uniform int uvPlane; uniform float pulse;\n"
            "float rnd(vec2 p){ return fract(sin(dot(p,vec2(12.9898,78.233)))*43758.5453)-.5; }\n"
            "void main(){ vec2 q=.5+(vec2(uv.x,1.-uv.y)-.5)*(1.-.05*pulse); vec3 c=clamp(texture(t,q).rgb,0.,1.);\n"
            " vec2 e=1./vec2(textureSize(t,0)); vec3 lo=c,hi=c,s=vec3(0.),far=vec3(0.);\n"
            " for(int i=0;i<8;i++){ float g=float(i)*.7854; vec2 d=vec2(cos(g),sin(g)); vec3 n=texture(t,q+d*1.5*e).rgb; lo=min(lo,n); hi=max(hi,n); s+=n; far+=texture(t,q+d*5.*e).rgb; }\n"
            " vec3 r=(hi-lo)*.35+.004; c=clamp(c+.6*((c-s/8.)*1.1+(s-far)/8.*.6),lo-r,hi+r); c=clamp(c*(1.+.18*pulse),0.,1.);\n"
            " float y=dot(c,vec3(.2126,.7152,.0722)); vec2 z=vec2((c.b-y)/1.8556,(c.r-y)/1.5748);\n"
            " vec2 v=uvPlane==1?128.+224.*z:vec2(16.+219.*y); v=floor(v+rnd(gl_FragCoord.xy)*.9+.5); o=vec4(v/255.,0.,1.); }");
        glGenVertexArrays(1, &vao);
    }
    void run(GLuint src, float pulse, CVPixelBufferRef to) {
        IOSurfaceRef s = CVPixelBufferGetIOSurface(to);
        if (!s) broken("surface");
        auto it = known.find(IOSurfaceGetID(s));
        if (it == known.end()) {
            Target t; glGenTextures(2, t.tex); glGenFramebuffers(2, t.fbo);
            for (int i = 0; i < 2; i++) {
                glBindTexture(GL_TEXTURE_RECTANGLE, t.tex[i]);
                if (CGLTexImageIOSurface2D(ctx, GL_TEXTURE_RECTANGLE, i ? GL_RG8 : GL_R8, w >> i, h >> i, i ? GL_RG : GL_RED, GL_UNSIGNED_BYTE, s, i)) broken("surface texture");
                glBindFramebuffer(GL_FRAMEBUFFER, t.fbo[i]); glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_RECTANGLE, t.tex[i], 0);
                if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) broken("planes");
            }
            it = known.emplace(IOSurfaceGetID(s), t).first;
        }
        glDisable(GL_BLEND); glActiveTexture(GL_TEXTURE0); glBindSampler(0, 0); glBindTexture(GL_TEXTURE_2D, src); glUseProgram(prog); glBindVertexArray(vao);
        glUniform1i(glGetUniformLocation(prog, "t"), 0); glUniform1f(glGetUniformLocation(prog, "pulse"), pulse);
        for (int i = 0; i < 2; i++) { glUniform1i(glGetUniformLocation(prog, "uvPlane"), i); glBindFramebuffer(GL_FRAMEBUFFER, it->second.fbo[i]); glViewport(0, 0, w >> i, h >> i); glDrawArrays(GL_TRIANGLES, 0, 3); }
        glUseProgram(0); glBindVertexArray(0); glBindTexture(GL_TEXTURE_2D, 0);
    }
};

/// The old and the new effect in one picture while they blend, before the flash limiter.
struct Mix {
    int w, h; GLuint prog, vao, tex, fbo;
    Mix(int w, int h) : w(w), h(h) {
        prog = Limiter::program("#version 410 core\nin vec2 uv; out vec4 o; uniform sampler2D a,b; uniform float k; void main(){ o=vec4(mix(texture(a,uv).rgb,texture(b,uv).rgb,k),1.); }");
        glGenVertexArrays(1, &vao); Limiter::target(tex, &fbo, GL_RGBA8, w, h);
    }
    GLuint run(GLuint from, GLuint to, float k) {
        glDisable(GL_BLEND); glUseProgram(prog); glBindVertexArray(vao);
        for (int i = 0; i < 2; i++) { glActiveTexture(GL_TEXTURE0 + i); glBindSampler(i, 0); glBindTexture(GL_TEXTURE_2D, i ? to : from); }
        glUniform1i(glGetUniformLocation(prog, "a"), 0); glUniform1i(glGetUniformLocation(prog, "b"), 1); glUniform1f(glGetUniformLocation(prog, "k"), k);
        glBindFramebuffer(GL_FRAMEBUFFER, fbo); glViewport(0, 0, w, h); glDrawArrays(GL_TRIANGLES, 0, 3);
        for (int i = 1; i >= 0; i--) { glActiveTexture(GL_TEXTURE0 + i); glBindTexture(GL_TEXTURE_2D, 0); }
        glUseProgram(0); glBindVertexArray(0);
        return tex;
    }
};

/// One projectM in its own GL context, so that the next effect is made ready aside.
struct Engine {
    CGLContextObj ctx = nullptr; projectm_handle pm = nullptr; GLuint fbo = 0, tex = 0, depth = 0; int64_t began = 0; bool refused = false; uint32_t id = 0;
    int w = 0, h = 0, fps = 0; std::string textures;
    void open(CGLPixelFormatObj pix, CGLContextObj share, int width, int height, int rate, const char *folder) {
        w = width; h = height; fps = rate; textures = folder;
        if (CGLCreateContext(pix, share, &ctx)) broken("context");
        CGLSetCurrentContext(ctx);
        glGenFramebuffers(1, &fbo); glBindFramebuffer(GL_FRAMEBUFFER, fbo); glGenTextures(1, &tex); glBindTexture(GL_TEXTURE_2D, tex);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, nullptr);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR); glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
        glGenRenderbuffers(1, &depth); glBindRenderbuffer(GL_RENDERBUFFER, depth); glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, w, h);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT, GL_RENDERBUFFER, depth);
        if (glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE) broken("framebuffer");
        make();
    }
    /// Every effect gets a projectM of its own: one that is used again keeps its running average of the loudness, which a
    /// clock set back to 0 breaks for good (most effects then stay dark or hear nothing but the beat). About 40 ms.
    void make() {
        if (pm) { projectm_destroy(pm); pm = nullptr; }
        if (!(pm = projectm_create())) broken("projectm");
        projectm_set_window_size(pm, (size_t) w, (size_t) h); projectm_set_fps(pm, fps); projectm_set_mesh_size(pm, 96, 54);
        projectm_set_aspect_correction(pm, true); projectm_set_hard_cut_enabled(pm, false); projectm_set_preset_locked(pm, true);
        const char *folder = textures.c_str(); projectm_set_texture_search_paths(pm, &folder, 1);
        projectm_set_preset_switch_failed_event_callback(pm, [](const char *, const char *, void *me) { ((Engine *) me)->refused = true; }, this);
    }
    void draw(const Hear &h) { projectm_set_frame_time(pm, (double) (ns() - began) / 1e9); projectm_pcm_add_float(pm, h.out, HEARD, PROJECTM_MONO); projectm_opengl_render_frame_fbo(pm, fbo); }
    /// Into the picture the effect goes on from: it carries it away. `ink` is multiplied by its alpha.
    void burn(GLuint ink) {
        glEnable(GL_BLEND); glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA); glViewport(0, 0, w, h);
        projectm_opengl_burn_texture(pm, ink, 0, 0, w, h); glDisable(GL_BLEND);
    }
    /// On the loading thread. The text goes into projectM as text only, never as a file name. The effect then runs aside for
    /// AHEAD pictures of the music that plays, as many start from black; heard gives the levels, or false to stop.
    template <class Heard> bool load(const std::string &text, uint32_t effect, Heard heard) {
        static const int AHEAD = 45;
        glFinish(); make();
        refused = false; id = effect; projectm_set_frame_time(pm, 0); projectm_load_preset_data(pm, text.c_str(), false);
        if (refused) return false;
        Hear hear; uint8_t lv[BANDS];
        for (int i = 1; i <= AHEAD && heard(lv); i++) {
            hear.make(lv, 1. / fps); began = ns() - (int64_t) i * 1000000000 / fps; draw(hear); glFinish();
            usleep(4000); // the effect that is shown needs the GPU too
        }
        return true;
    }
    void close() {
        if (!ctx) return;
        CGLSetCurrentContext(ctx); if (pm) projectm_destroy(pm);
        CGLSetCurrentContext(nullptr); CGLDestroyContext(ctx); ctx = nullptr; pm = nullptr;
    }
};
}

@implementation VisualsDrawer {
    int _w, _h, _fps; BOOL _hevc; std::atomic<int> _bits;
    CGLContextObj _ctx; Engine _engine[2]; std::unique_ptr<Limiter> _limit; std::unique_ptr<Planes> _planes; std::unique_ptr<Mix> _mix; std::unique_ptr<Words> _words;
    VTCompressionSessionRef _encoder; dispatch_queue_t _line, _writing; std::atomic<int> _encoding; std::atomic<long> _leftOut;
    std::thread _draw, _loader; BOOL _closed;
    // under _m
    std::mutex _m; std::condition_variable _news, _work;
    bool _closing, _key, _fresh; uint32_t _seq; NSInteger _unsent; uint8_t _levels[BANDS]; float _pulse;
    struct Wanted { std::string text; uint32_t id; float blend; }; std::optional<Wanted> _next;
    bool _free, _ready; float _blend; // the engine aside may be loaded; it is loaded and waits to be shown
    std::optional<std::string> _text; std::optional<std::vector<unsigned char>> _written; // the newest line: as it came, and as a picture (empty: none)
    int _on; // the engine shown: changed by the drawing thread under _m, and only while _ready
}

- (nullable instancetype)initWithWidth:(int)width height:(int)height fps:(int)fps hevc:(BOOL)hevc bitrate:(int)bitrate textures:(NSString *)folder {
    if (!(self = [super init])) return nil;
    _w = width; _h = height; _fps = fps; _hevc = hevc; _bits = bitrate; _key = true; _free = true;
    // the low latency encoder keeps its caller waiting, so it has a queue of its own
    _line = dispatch_queue_create("visuals-encode", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    _writing = dispatch_queue_create("visuals-words", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    CGLContextObj before = CGLGetCurrentContext(); CGLPixelFormatObj pix = nullptr; BOOL ok = NO;
    try {
        if (![self openEncoder]) broken("encoder");
        const CGLPixelFormatAttribute want[] = {kCGLPFAAccelerated, kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute) kCGLOGLPVersion_GL4_Core,
            kCGLPFAColorSize, (CGLPixelFormatAttribute) 24, kCGLPFAAllowOfflineRenderers, (CGLPixelFormatAttribute) 0};
        GLint n = 0;
        if (CGLChoosePixelFormat(want, &pix, &n) || !pix || CGLCreateContext(pix, nullptr, &_ctx)) broken("GL");
        CGLSetCurrentContext(_ctx);
        _limit = std::make_unique<Limiter>(_w, _h, _fps); _planes = std::make_unique<Planes>(_w, _h, _ctx); _mix = std::make_unique<Mix>(_w, _h); _words = std::make_unique<Words>(_w, _h);
        for (Engine &e : _engine) e.open(pix, _ctx, _w, _h, _fps, folder.fileSystemRepresentation);
        ok = YES;
    } catch (...) { }
    CGLSetCurrentContext(before); if (pix) CGLDestroyPixelFormat(pix);
    if (!ok) { [self close]; return nil; }
    // the threads hold no reference; close, which dealloc calls too, joins them
    __unsafe_unretained VisualsDrawer *me = self;
    _draw = std::thread([me] { [me drawing]; }); _loader = std::thread([me] { [me loading]; });
    return self;
}

- (void)dealloc { [self close]; }

- (void)close {
    if (_closed) return;
    _closed = YES;
    { std::lock_guard<std::mutex> l(_m); _closing = true; _news.notify_all(); _work.notify_all(); }
    if (_draw.joinable()) _draw.join();
    if (_loader.joinable()) _loader.join();
    dispatch_sync(_line, ^{ }); dispatch_sync(_writing, ^{ });
    if (_encoder) { VTCompressionSessionCompleteFrames(_encoder, kCMTimeInvalid); VTCompressionSessionInvalidate(_encoder); CFRelease(_encoder); _encoder = nullptr; }
    CGLContextObj before = CGLGetCurrentContext();
    for (Engine &e : _engine) e.close();
    CGLSetCurrentContext(before);
    if (_ctx) { CGLDestroyContext(_ctx); _ctx = nullptr; } // the last of its group: every texture and buffer goes with it
    self.picture = nil; self.effect = nil; self.failed = nil;
}

- (NSInteger)leftOut { return _leftOut; }

- (void)load:(NSData *)text effect:(uint32_t)effect blend:(float)seconds {
    std::lock_guard<std::mutex> l(_m);
    _next = Wanted{std::string((const char *) text.bytes, text.length), effect, seconds}; _work.notify_all();
}

- (void)levels:(NSData *)levels seq:(uint32_t)seq unsent:(NSInteger)unsent {
    if (levels.length != BANDS) return;
    std::lock_guard<std::mutex> l(_m);
    [levels getBytes:_levels length:BANDS]; _seq = seq; _unsent = unsent; _fresh = true; _news.notify_all();
}

- (void)wantKey { std::lock_guard<std::mutex> l(_m); _key = true; }

- (void)pulse:(float)hard { std::lock_guard<std::mutex> l(_m); _pulse = hard; }

- (void)words:(NSString *)line {
    { std::lock_guard<std::mutex> l(_m); _text = std::string(line.UTF8String ?: ""); }
    __unsafe_unretained VisualsDrawer *me = self; // close waits for the queue
    dispatch_async(_writing, ^{
        std::string text;
        { std::lock_guard<std::mutex> l(me->_m); if (!me->_text || me->_closing) return; text = std::move(*me->_text); me->_text.reset(); }
        auto px = Words::written(text, me->_w, me->_h);
        std::lock_guard<std::mutex> l(me->_m); me->_written = std::move(px);
    });
}

- (void)setBitrate:(int)bitrate {
    if (_bits.exchange(bitrate) == bitrate || !_encoder) return;
    VTCompressionSessionRef encoder = _encoder;
    dispatch_async(_line, ^{ VTSessionSetProperty(encoder, kVTCompressionPropertyKey_AverageBitRate, (__bridge CFTypeRef) @(bitrate)); });
}

- (void)broke { void (^failed)(void) = self.failed; if (failed) failed(); }

// MARK: Effects

- (void)loading {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INITIATED, 0);
    for (;;) @autoreleasepool {
        Wanted want; int aside;
        {
            std::unique_lock<std::mutex> l(_m);
            _work.wait(l, [&] { return _closing || (_next && _free && !_ready); });
            if (_closing) return;
            want = std::move(*_next); _next.reset(); _free = false; aside = _on ^ 1;
        }
        bool ok = false;
        try { CGLSetCurrentContext(_engine[aside].ctx); ok = _engine[aside].load(want.text, want.id, [&](uint8_t *lv) {
            std::lock_guard<std::mutex> l(_m); memcpy(lv, _levels, BANDS); return !_closing;
        }); } catch (...) { }
        CGLSetCurrentContext(nullptr);
        { std::lock_guard<std::mutex> l(_m); if (ok) { _ready = true; _blend = want.blend; } else _free = true; }
        void (^told)(uint32_t, BOOL) = self.effect; if (told) told(want.id, ok);
    }
}

// MARK: Pictures

- (void)drawing {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    Hear hear; bool any = false, blending = false; const int64_t began = ns(); int64_t last = began, blendFrom = 0; float blend = 0; int64_t count = 0;
    try {
        for (;;) @autoreleasepool {
            uint8_t lv[BANDS]; uint32_t seq; bool key; int on; float pulse; std::optional<std::vector<unsigned char>> line;
            {
                std::unique_lock<std::mutex> l(_m); _news.wait(l, [&] { return _closing || _fresh; });
                if (_closing) break;
                _fresh = false; seq = _seq; pulse = _pulse; memcpy(lv, _levels, BANDS);
                if (_ready) { _on ^= 1; _ready = false; blend = _blend; blending = any && blend > 0; blendFrom = ns(); any = true; if (!blending) { _free = true; _work.notify_all(); } }
                // the blend is over, or a newer effect is wanted and needs the old one's place
                else if (blending && (_next || (ns() - blendFrom) / 1e9 >= blend)) { blending = false; _free = true; _work.notify_all(); }
                if (!any) continue;
                if (_unsent > _bits / 8 / 20) { _leftOut++; continue; }
                if (_encoding >= 3) continue;
                key = _key; _key = false; on = _on; line.swap(_written);
            }
            const int64_t now = ns(); hear.make(lv, (double) (now - last) / 1e9); last = now;
            CVPixelBufferRef px = nullptr;
            if (CVPixelBufferPoolCreatePixelBuffer(nullptr, VTCompressionSessionGetPixelBufferPool(_encoder), &px) || !px) broken("pixel buffer");
            try {
                if (blending) { CGLSetCurrentContext(_engine[on ^ 1].ctx); _engine[on ^ 1].draw(hear); glFlush(); }
                CGLSetCurrentContext(_engine[on].ctx); _engine[on].draw(hear); glFlush();
                CGLSetCurrentContext(_ctx);
                GLuint tex = _engine[on].tex;
                if (blending) { const float k = fminf(1, (float) ((now - blendFrom) / 1e9 / blend)); tex = _mix->run(_engine[on ^ 1].tex, tex, k * k * (3 - 2 * k)); }
                _limit->run(tex);
                const double t = (now - began) / 1e9; bool burn = false; GLuint done = _limit->hist[_limit->cur];
                if (line) _words->say(*line, t);
                // over the limited picture, so that they stay readable; with words the beat is already in it
                if (const GLuint worded = _words->run(done, tex, t, pulse, burn)) { done = worded; pulse = 0; }
                _planes->run(done, pulse, px); glFinish();
                if (burn) { CGLSetCurrentContext(_engine[on].ctx); _engine[on].burn(_words->ink); glFlush(); CGLSetCurrentContext(_ctx); }
            } catch (...) { CVPixelBufferRelease(px); throw; }
            [self encode:px at:CMTimeMake(count++, _fps) seq:seq effect:_engine[on].id key:key];
        }
    } catch (...) { [self broke]; }
    CGLSetCurrentContext(nullptr);
}

- (void)encode:(CVPixelBufferRef)px at:(CMTime)at seq:(uint32_t)seq effect:(uint32_t)effect key:(bool)key {
    _encoding++;
    VTCompressionSessionRef encoder = _encoder;
    __unsafe_unretained VisualsDrawer *me = self; // close waits for the queue and for the encoder's last picture
    dispatch_async(_line, ^{
        NSDictionary *how = key ? @{(id) kVTEncodeFrameOptionKey_ForceKeyFrame: @YES} : nil;
        const OSStatus e = VTCompressionSessionEncodeFrameWithOutputHandler(encoder, px, at, kCMTimeInvalid, (__bridge CFDictionaryRef) how, nullptr,
            ^(OSStatus status, VTEncodeInfoFlags flags, CMSampleBufferRef sample) {
                me->_encoding--;
                if (status) [me broke];
                else if (sample && !(flags & kVTEncodeInfo_FrameDropped)) [me encoded:sample seq:seq effect:effect];
                else if (key) [me wantKey];
            });
        CVPixelBufferRelease(px);
        if (e) { me->_encoding--; [me broke]; }
    });
}

/// The encoder's length-prefixed units as Annex B, with the parameter sets apart on a key picture.
- (void)encoded:(CMSampleBufferRef)sample seq:(uint32_t)seq effect:(uint32_t)effect {
    static const char code[] = {0, 0, 0, 1};
    CFArrayRef marks = CMSampleBufferGetSampleAttachmentsArray(sample, false);
    const BOOL key = !(marks && CFArrayGetCount(marks) && CFDictionaryContainsKey((CFDictionaryRef) CFArrayGetValueAtIndex(marks, 0), kCMSampleAttachmentKey_NotSync));
    NSMutableData *settings = [NSMutableData data], *data = [NSMutableData data];
    if (key) {
        CMFormatDescriptionRef f = CMSampleBufferGetFormatDescription(sample); size_t n = 1;
        for (size_t i = 0; i < n; i++) {
            const uint8_t *p = nullptr; size_t length = 0;
            if (_hevc ? CMVideoFormatDescriptionGetHEVCParameterSetAtIndex(f, i, &p, &length, &n, nullptr) : CMVideoFormatDescriptionGetH264ParameterSetAtIndex(f, i, &p, &length, &n, nullptr)) { [self broke]; return; }
            [settings appendBytes:code length:4]; [settings appendBytes:p length:length];
        }
    }
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample); if (!block) return;
    NSMutableData *raw = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(block)];
    if (CMBlockBufferCopyDataBytes(block, 0, raw.length, raw.mutableBytes)) { [self broke]; return; }
    const uint8_t *p = (const uint8_t *) raw.bytes;
    for (size_t i = 0; i + 4 <= raw.length;) {
        const size_t n = (size_t) p[i] << 24 | (size_t) p[i + 1] << 16 | (size_t) p[i + 2] << 8 | p[i + 3];
        if (n > raw.length - i - 4) { [self broke]; return; }
        [data appendBytes:code length:4]; [data appendBytes:p + i + 4 length:n]; i += 4 + n;
    }
    void (^out)(uint32_t, uint32_t, BOOL, NSData *, NSData *) = self.picture;
    if (out) out(seq, effect, key, settings, data);
}

- (BOOL)openEncoder {
    NSDictionary *spec = @{(id) kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: @YES, (id) kVTVideoEncoderSpecification_EnableLowLatencyRateControl: @YES};
    NSDictionary *px = @{(id) kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange), (id) kCVPixelBufferWidthKey: @(_w), (id) kCVPixelBufferHeightKey: @(_h),
        (id) kCVPixelBufferIOSurfacePropertiesKey: @{}, (id) kCVPixelBufferOpenGLCompatibilityKey: @YES};
    if (VTCompressionSessionCreate(nullptr, _w, _h, _hevc ? kCMVideoCodecType_HEVC : kCMVideoCodecType_H264, (__bridge CFDictionaryRef) spec, (__bridge CFDictionaryRef) px, nullptr, nullptr, nullptr, &_encoder)) return NO;
    NSDictionary *all = @{
        (id) kVTCompressionPropertyKey_RealTime: @YES, (id) kVTCompressionPropertyKey_AllowFrameReordering: @NO, (id) kVTCompressionPropertyKey_ExpectedFrameRate: @(_fps),
        (id) kVTCompressionPropertyKey_ProfileLevel: (__bridge id) (_hevc ? kVTProfileLevel_HEVC_Main_AutoLevel : kVTProfileLevel_H264_ConstrainedHigh_AutoLevel),
        (id) kVTCompressionPropertyKey_AverageBitRate: @(_bits.load()), (id) kVTCompressionPropertyKey_MaxKeyFrameInterval: @(1 << 30), (id) kVTCompressionPropertyKey_PrioritizeEncodingSpeedOverQuality: @YES,
        (id) kVTCompressionPropertyKey_ColorPrimaries: (__bridge id) kCMFormatDescriptionColorPrimaries_ITU_R_709_2, (id) kVTCompressionPropertyKey_TransferFunction: (__bridge id) kCMFormatDescriptionTransferFunction_ITU_R_709_2,
        (id) kVTCompressionPropertyKey_YCbCrMatrix: (__bridge id) kCMFormatDescriptionYCbCrMatrix_ITU_R_709_2};
    for (NSString *k in all) VTSessionSetProperty(_encoder, (__bridge CFStringRef) k, (__bridge CFTypeRef) all[k]); // one an encoder does not know is left at its default
    return VTCompressionSessionPrepareToEncodeFrames(_encoder) == noErr;
}
@end
#endif
