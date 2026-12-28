// #1099: the flash limiter of the music visuals the Mac draws for a TV. Included by VisualsDrawer.mm only.
#pragma once
#include <OpenGL/gl3.h>
#include <cmath>
#include <stdexcept>
#include <vector>
// Flash limiter: counts light-dark swings (0.1 or more of relative luminance) in 80x45 cells over the last second. A cell
// near 3 flashes a second is smoothed over time, the rest of the picture stays as drawn. Always on.
struct Limiter {
    static const int CW = 80, CH = 45, N = CW * CH;
    int w, h, fps; GLuint prog[2], vao, small, smallFbo, map, hist[2], histFbo[2], pbo[2]; int cur = 0; long frame = 0;
    std::vector<float> lo, hi, keep, up; std::vector<signed char> dir; std::vector<unsigned char> ring, count; float lut[256];

    static GLuint program(const char* frag) {
        const char* vert = "#version 410 core\nout vec2 uv; void main(){ uv=vec2((gl_VertexID<<1)&2,gl_VertexID&2); gl_Position=vec4(uv*2.-1.,0.,1.); }";
        GLuint p = glCreateProgram(); const char* src[] = {vert, frag}; GLint ok;
        for (int i = 0; i < 2; i++) { GLuint s = glCreateShader(i ? GL_FRAGMENT_SHADER : GL_VERTEX_SHADER); glShaderSource(s, 1, &src[i], nullptr); glCompileShader(s); glAttachShader(p, s); }
        glLinkProgram(p); glGetProgramiv(p, GL_LINK_STATUS, &ok);
        if (!ok) throw std::runtime_error("shader");
        return p;
    }
    static void target(GLuint& tex, GLuint* fbo, GLenum format, int w, int h) {
        glGenTextures(1, &tex); glBindTexture(GL_TEXTURE_2D, tex);
        glTexImage2D(GL_TEXTURE_2D, 0, format, w, h, 0, format == GL_R32F ? GL_RED : GL_RGBA, GL_FLOAT, nullptr);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        if (!fbo) return;
        glGenFramebuffers(1, fbo); glBindFramebuffer(GL_FRAMEBUFFER, *fbo);
        glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, tex, 0);
        glClearColor(0, 0, 0, 1); glClear(GL_COLOR_BUFFER_BIT);
    }
    Limiter(int w, int h, int fps) : w(w), h(h), fps(fps), lo(N, 0.f), hi(N, 0.f), keep(N, 1.f), up(N), dir(N, 0), ring((size_t) N * fps, 0), count(N, 0) {
        for (int i = 0; i < 256; i++) lut[i] = powf(i / 255.f, 2.2f);
        prog[0] = program("#version 410 core\nin vec2 uv; out vec4 o; uniform sampler2D t; uniform float lod; void main(){ o=textureLod(t,uv,lod); }");
        prog[1] = program("#version 410 core\nin vec2 uv; out vec4 o; uniform sampler2D t,last,a; void main(){ o=vec4(mix(texture(last,uv).rgb,textureLod(t,uv,0.).rgb,texture(a,uv).r),1.); }");
        glGenVertexArrays(1, &vao); target(small, &smallFbo, GL_RGBA8, CW, CH); target(map, nullptr, GL_R32F, CW, CH);
        for (int i = 0; i < 2; i++) target(hist[i], &histFbo[i], GL_RGBA16F, w, h);
        glGenBuffers(2, pbo);
        for (GLuint b : pbo) { glBindBuffer(GL_PIXEL_PACK_BUFFER, b); glBufferData(GL_PIXEL_PACK_BUFFER, N * 4, nullptr, GL_STREAM_READ); }
        glBindBuffer(GL_PIXEL_PACK_BUFFER, 0);
    }
    void look(const unsigned char* p) {
        unsigned char* now = &ring[(size_t) (frame % fps) * N];
        for (int i = 0; i < N; i++) {
            const float x = .0722f * lut[p[i * 4]] + .7152f * lut[p[i * 4 + 1]] + .2126f * lut[p[i * 4 + 2]];
            if (x < lo[i]) lo[i] = x;
            if (x > hi[i]) hi[i] = x;
            unsigned char ev = 0;
            if (x - lo[i] >= .08f && dir[i] != 1 && lo[i] < .8f) { ev = 1; dir[i] = 1; hi[i] = lo[i] = x; }
            else if (hi[i] - x >= .08f && dir[i] != -1 && x < .8f) { ev = 1; dir[i] = -1; hi[i] = lo[i] = x; }
            count[i] += ev - now[i]; now[i] = ev;
            // up to 4 swings a second (every beat at 120 BPM) nothing; from there to 7 down to 0.05 of the new picture per 1/60 s
            const float s = count[i] <= 4 ? 0 : count[i] >= 7 ? 1 : (count[i] - 4) / 3.f;
            up[i] = powf(1 - powf(1 - .05f, 60.f / fps), s);
        }
        const float release = 1 - expf(-1.f / (fps * .8f));
        for (int y = 0; y < CH; y++) for (int x = 0; x < CW; x++) {
            float want = 1;
            for (int b = y ? y - 1 : 0; b <= y + 1 && b < CH; b++) for (int a = x ? x - 1 : 0; a <= x + 1 && a < CW; a++) want = fminf(want, up[b * CW + a]);
            float& k = keep[y * CW + x];
            k = want < k ? k + (want - k) * .5f : expf(logf(k) + (logf(want) - logf(k)) * release);
        }
    }
    GLuint run(GLuint tex) { // returns the framebuffer that holds the finished picture
        glDisable(GL_BLEND); glDisable(GL_DEPTH_TEST); glDisable(GL_CULL_FACE); glDisable(GL_SCISSOR_TEST); glColorMask(1, 1, 1, 1);
        glBindVertexArray(vao); glActiveTexture(GL_TEXTURE0);
        for (int i = 0; i < 3; i++) glBindSampler(i, 0);
        glBindTexture(GL_TEXTURE_2D, tex); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR); glGenerateMipmap(GL_TEXTURE_2D);
        glUseProgram(prog[0]); glUniform1i(glGetUniformLocation(prog[0], "t"), 0); glUniform1f(glGetUniformLocation(prog[0], "lod"), log2f((float) w / CW));
        glBindFramebuffer(GL_FRAMEBUFFER, smallFbo); glViewport(0, 0, CW, CH); glDrawArrays(GL_TRIANGLES, 0, 3);
        glBindBuffer(GL_PIXEL_PACK_BUFFER, pbo[frame & 1]); glReadPixels(0, 0, CW, CH, GL_BGRA, GL_UNSIGNED_INT_8_8_8_8_REV, nullptr);
        if (frame) { // the cells of the frame before: no waiting for the GPU
            glBindBuffer(GL_PIXEL_PACK_BUFFER, pbo[(frame & 1) ^ 1]);
            if (auto* p = (const unsigned char*) glMapBufferRange(GL_PIXEL_PACK_BUFFER, 0, N * 4, GL_MAP_READ_BIT)) { look(p); glUnmapBuffer(GL_PIXEL_PACK_BUFFER); }
        }
        glBindBuffer(GL_PIXEL_PACK_BUFFER, 0); glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0); glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
        glActiveTexture(GL_TEXTURE2); glBindTexture(GL_TEXTURE_2D, map); glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, CW, CH, GL_RED, GL_FLOAT, keep.data());
        glActiveTexture(GL_TEXTURE1); glBindTexture(GL_TEXTURE_2D, hist[cur]);
        cur ^= 1; glUseProgram(prog[1]); const char* n[] = {"t", "last", "a"};
        for (int i = 0; i < 3; i++) glUniform1i(glGetUniformLocation(prog[1], n[i]), i);
        glBindFramebuffer(GL_FRAMEBUFFER, histFbo[cur]); glViewport(0, 0, w, h); glDrawArrays(GL_TRIANGLES, 0, 3);
        for (int i = 2; i >= 0; i--) { glActiveTexture(GL_TEXTURE0 + i); glBindTexture(GL_TEXTURE_2D, 0); }
        glUseProgram(0); glBindVertexArray(0); frame++;
        return histFbo[cur];
    }
};

