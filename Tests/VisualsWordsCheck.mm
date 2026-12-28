// #1109: the line over the visuals: when it begins, comes apart, is burnt and is gone; nothing is drawn without one. Invented text.
#define GL_SILENCE_DEPRECATION
#include <OpenGL/OpenGL.h>
#include <cstdio>
#include <cstdlib>
#include "../Dobby/MacShare/VisualsWords.h"
static void check(bool ok, const char *what) { if (!ok) { fprintf(stderr, "FAIL: %s (#1109)\n", what); exit(1); } }

int main() {
    const CGLPixelFormatAttribute want[] = {kCGLPFAAccelerated, kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute) kCGLOGLPVersion_GL4_Core, (CGLPixelFormatAttribute) 0};
    CGLPixelFormatObj pix = nullptr; GLint n = 0; CGLContextObj ctx = nullptr;
    check(!CGLChoosePixelFormat(want, &pix, &n) && pix && !CGLCreateContext(pix, nullptr, &ctx), "OpenGL"); CGLSetCurrentContext(ctx);
    const int W = 640, H = 360; Words words(W, H); GLuint gray, fbo; Limiter::target(gray, &fbo, GL_RGBA8, W, H);
    glClearColor(.25f, .25f, .25f, 1); glClear(GL_COLOR_BUFFER_BIT); glBindTexture(GL_TEXTURE_2D, gray); glGenerateMipmap(GL_TEXTURE_2D);
    bool burn = false;
    // how many pixels are as bright as the words; -1: no picture of them was drawn
    auto bright = [&](double t, float beat = 0) {
        if (!words.run(gray, gray, t, beat, burn)) return -1;
        std::vector<float> px((size_t) W * H * 4); glBindFramebuffer(GL_READ_FRAMEBUFFER, words.fbo); glReadPixels(0, 0, W, H, GL_RGBA, GL_FLOAT, px.data());
        int many = 0; for (size_t i = 0; i < px.size(); i += 4) many += px[i] > .9f; return many;
    };
    const auto one = Words::written("paper boats", W, H), two = Words::written("a lantern over the hill is waiting for the rain", W, H);
    check(Words::written("", W, H).empty() && one.size() == (size_t) W * Words::rowsOf(H) && one != two, "no text gives no picture");
    check(bright(0) == -1, "without words nothing is drawn");
    words.say({}, .5); check(bright(.6) == -1, "none after none is still nothing");
    words.say(one, 1);
    const int stood = bright(3);
    check(bright(1) == 0 && stood > 500 && !burn, "a line comes in and stands");
    check(bright(60) > 500, "a long one never leaves the picture");
    check(abs(bright(3, 1) - stood) < stood / 3, "the beat does not cover the words");
    words.say(two, 4);
    check(words.slot[words.stands].from == 4.2, "the next line waits until the one before is on its way out");
    check(bright(4.1) > 0 && burn && bright(4.3) > 0 && !burn, "the old one is burnt into the effect as it begins to come apart");
    words.say(one, 4.15); // another before the second began
    check(words.slot[words.stands ^ 1].there && words.slot[words.stands ^ 1].to == 4, "the one coming apart is not cut off");
    check(bright(5) > 500 && !words.slot[words.stands ^ 1].there, "after 0.75 s only the newest is there");
    words.say({}, 6);
    check(bright(6.1) > 0 && burn && bright(6.74) >= 0 && bright(6.76) == -1, "none: the shown one comes apart and is gone");
    words.say(one, 7); check(words.slot[words.stands].from == 7, "with nothing there a line begins at once");
    check(glGetError() == GL_NO_ERROR, "OpenGL's errors");
    puts("VisualsWordsCheck: all checks passed");
}
