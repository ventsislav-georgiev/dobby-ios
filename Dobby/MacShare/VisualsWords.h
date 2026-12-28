// #1109: the line of a song that is sung, over the visuals the Mac draws for a TV: large, no box. It drifts in from the side,
// floats, glows on the beat, then comes apart while it is burnt into the running effect, which carries it away.
// Included by VisualsDrawer.mm only. The words are never logged or written anywhere.
#pragma once
#include <CoreText/CoreText.h>
#include <OpenGL/gl3.h>
#include <cmath>
#include <string>
#include <vector>
#include "VisualsLimiter.h"

struct Words {
    static constexpr double OUT = .75, BURN = .25, GAP = .2; // s: to come apart, of that burnt into the effect, and before the next line begins
    static int rowsOf(int h) { return h * 44 / 100; }
    struct Slot { double from = 0, to = 0; float side = 1; bool there = false; };
    int w, h, rows; float aspect; GLuint prog, vao, tex[2], out, fbo, ink, inkFbo; Slot slot[2]; int stands = -1; long count = 0; // stands: the slot not yet coming apart

    Words(int w, int h) : w(w), h(h), rows(rowsOf(h)), aspect((float) w / h) {
        prog = Limiter::program(R"(#version 410 core
in vec2 uv; out vec4 o; uniform sampler2D pic,soft,wa,wb; uniform vec4 a,b; uniform float aspect,band,beat,time; uniform int inkOnly;
// a,b: age (s since it began to show), out (0..1 how far it has come apart), side it came from, 1 = there
float hash(vec2 p){ return fract(sin(dot(p,vec2(127.1,311.7)))*43758.5453); }
float noise(vec2 p){ vec2 i=floor(p),f=fract(p); f=f*f*(3.-2.*f); return mix(mix(hash(i),hash(i+vec2(1,0)),f.x),mix(hash(i+vec2(0,1)),hash(i+vec2(1,1)),f.x),f.y); }
float fbm(vec2 p){ return noise(p)*.55+noise(p*2.1+7.)*.3+noise(p*4.3+3.)*.15; }
float at(sampler2D t,vec2 q,float lod){ return any(lessThan(q,vec2(0)))||any(greaterThan(q,vec2(1)))?0.:textureLod(t,q,lod).r; }
void word(sampler2D t,vec4 s,inout float ink,inout float glow,inout float shade){
  if(s.w<.5||(inkOnly==1&&s.y<=0.)) return;
  vec2 p=vec2((uv.x-.5)*aspect,uv.y-.30);
  if(abs(p.y)>band*.62) return;
  float come=1.-pow(1.-clamp(s.x/.75,0.,1.),3.), q=s.y;
  p.x+=s.z*((1.-come)*.16-.010*min(s.x,10.));              // drifts in, then keeps gliding slowly, never out of the picture
  p.y+=.007*sin(p.x*3.6+time*1.7)+.006*sin(time*.9+s.z);   // floats like a flag in light wind
  p/=(.95+.05*come+.006*min(s.x,10.)+.014*beat)*(1.+.10*q);
  vec2 n=vec2(fbm(p*3.2+vec2(time*.5,3.)),fbm(p*3.2+vec2(9.,-time*.6)))-.5;
  p+=n*(q*q*.34+(1.-come)*.10);
  p.y-=q*.13;                                              // rises out of the way of the next line
  vec2 c=vec2(p.x/aspect+.5,.5-p.y/band);
  float wipe=smoothstep(0.,.35,s.x*1.9-(s.z>0.?1.-c.x:c.x)*.55); // the words arrive one after another
  float eat=1.-smoothstep(-.12,.12,q*1.45-.13-fbm(p*9.)*.95), k=wipe*mix(1.,eat,step(.001,q));
  float px=textureSize(t,0).y, tight=0., wide=0.;
  ink=max(ink,at(t,c,0.)*k);
  float jit=hash(gl_FragCoord.xy)*6.2832;
  for(int i=0;i<10;i++){ float g=jit+float(i)*2.39996, r=sqrt((float(i)+.5)/10.); vec2 d=vec2(cos(g)*band/aspect,sin(g))*r;
    tight+=at(t,c+d*.035,log2(px/110.)); wide+=at(t,c+d*.13,log2(px/36.)); }
  float gone=wipe*(1.-q)*(1.-q);
  shade=max(shade,min(1.,tight*.13)*gone); glow=max(glow,min(1.,wide*.16+tight*.05)*wipe*(1.-q*.8));
}
void main(){
  float ink=0.,glow=0.,shade=0.; word(wa,a,ink,glow,shade); word(wb,b,ink,glow,shade);
  vec3 m=textureLod(soft,vec2(uv.x,.35),6.).rgb+textureLod(soft,vec2(.5),8.).rgb+.02; m/=max(m.r,max(m.g,m.b)); // the effect's own colour
  if(inkOnly==1){ float k=ink*.55; o=vec4(mix(vec3(1.),m,.6)*k,k); return; }
  // the beat brings the picture nearer and brighter as Planes does, but not the words on it
  vec3 c=min(textureLod(pic,.5+(uv-.5)*(1.-.05*beat),0.).rgb*(1.+.18*beat),1.);
  c*=1.-.62*shade-.22*glow;
  c+=mix(vec3(1.),m,.8)*glow*(.10+.34*beat);
  o=vec4(mix(c,mix(vec3(1.),m,.14),ink),1.);
})");
        glGenVertexArrays(1, &vao); glGenTextures(2, tex);
        for (GLuint t : tex) {
            glBindTexture(GL_TEXTURE_2D, t); glTexImage2D(GL_TEXTURE_2D, 0, GL_R8, w, rows, 0, GL_RED, GL_UNSIGNED_BYTE, nullptr); glGenerateMipmap(GL_TEXTURE_2D);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR_MIPMAP_LINEAR); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE); glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        }
        Limiter::target(out, &fbo, GL_RGBA16F, w, h); Limiter::target(ink, &inkFbo, GL_RGBA8, w / 2, h / 2);
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
    }

    /// The text white on black, one or two centred lines, w x rowsOf(h) bytes; nothing for no text. No OpenGL: it takes several
    /// milliseconds, so it is done aside from the pictures.
    static std::vector<unsigned char> written(const std::string &text, int w, int h) {
        if (text.empty()) return {};
        const int rows = rowsOf(h);
        std::vector<unsigned char> px((size_t) w * rows, 0);
        CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray(); CGContextRef c = CGBitmapContextCreate(px.data(), w, rows, 8, w, gray, (CGBitmapInfo) kCGImageAlphaNone);
        CGFloat one[] = {1, 1}; CGColorRef white = CGColorCreate(gray, one);
        std::vector<std::string> part{text};
        auto line = [&](const std::string &s, double size) {
            CFStringRef cs = CFStringCreateWithCString(nullptr, s.c_str(), kCFStringEncodingUTF8); if (!cs) cs = CFSTR("");
            CTFontRef base = CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, size, nullptr); CGFloat track = size * -.012; CFNumberRef tr = CFNumberCreate(nullptr, kCFNumberCGFloatType, &track);
            const void *k[] = {kCTFontAttributeName, kCTForegroundColorAttributeName, kCTKernAttributeName}, *v[] = {base, white, tr};
            CFDictionaryRef d = CFDictionaryCreate(nullptr, k, v, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
            CFAttributedStringRef a = CFAttributedStringCreate(nullptr, cs, d); CTLineRef l = CTLineCreateWithAttributedString(a);
            CFRelease(a); CFRelease(d); CFRelease(tr); CFRelease(base); CFRelease(cs); return l;
        };
        auto wide = [&](const std::string &s, double size) { CTLineRef l = line(s, size); double x = CTLineGetTypographicBounds(l, nullptr, nullptr, nullptr); CFRelease(l); return x; };
        double size = h * .105;
        if (wide(text, size) > w * .80) { // two lines, broken at the space that makes them most alike
            double best = 1e9; std::string p, q;
            for (size_t i = text.find(' '); i != std::string::npos; i = text.find(' ', i + 1)) { double x = fmax(wide(text.substr(0, i), size), wide(text.substr(i + 1), size)); if (x < best) { best = x; p = text.substr(0, i); q = text.substr(i + 1); } }
            if (best < 1e9) part = {p, q};
        }
        for (const auto &s : part) while (wide(s, size) > w * .82 && size > h * .03) size *= .95;
        double y = rows / 2. - size * .35 + (part.size() - 1) * size * .56;
        for (const auto &s : part) { CTLineRef l = line(s, size); CGContextSetTextPosition(c, (w - CTLineGetTypographicBounds(l, nullptr, nullptr, nullptr)) / 2, y); CTLineDraw(l, c); CFRelease(l); y -= size * 1.12; }
        CGColorRelease(white); CGContextRelease(c); CGColorSpaceRelease(gray);
        return px;
    }

    /// From t on this line stands (written's bytes); the one before comes apart. Nothing: only that.
    void say(const std::vector<unsigned char> &px, double t) {
        const int before = stands; const bool unseen = before >= 0 && slot[before].from >= t; // not begun: it never shows
        if (before >= 0) { slot[before].to = t; stands = -1; if (unseen) slot[before].there = false; }
        if (px.size() != (size_t) w * rows) return;
        const int s = unseen ? before : before >= 0 ? before ^ 1 : slot[0].there && (!slot[1].there || slot[1].to < slot[0].to) ? 1 : 0; // a free one, else the one further apart
        glActiveTexture(GL_TEXTURE0); glBindTexture(GL_TEXTURE_2D, tex[s]); glBindBuffer(GL_PIXEL_UNPACK_BUFFER, 0); glPixelStorei(GL_UNPACK_ALIGNMENT, 1);
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, w, rows, GL_RED, GL_UNSIGNED_BYTE, px.data()); glGenerateMipmap(GL_TEXTURE_2D); glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
        glBindTexture(GL_TEXTURE_2D, 0);
        slot[s] = {slot[s ^ 1].there ? fmax(t, slot[s ^ 1].to + GAP) : t, 0, count++ % 4 < 2 ? 1.f : -1.f, true}; stands = s;
    }

    /// The picture with the words, or 0 when there are none now. `soft`: the effect with its mipmaps. burn: `ink` now holds what
    /// is to be burnt into the effect.
    GLuint run(GLuint pic, GLuint soft, double t, float beat, bool &burn) {
        float now[2][4] = {}; bool any = false; burn = false;
        for (int i = 0; i < 2; i++) {
            Slot &s = slot[i]; const bool going = s.there && i != stands;
            if (going && t >= s.to + OUT) s.there = false;
            if (!s.there) continue;
            now[i][0] = (float) (t - s.from); now[i][1] = going ? (float) fmax(.0011, (t - s.to) / OUT) : 0; now[i][2] = s.side; now[i][3] = 1; any = true;
            if (going && t < s.to + BURN) burn = true;
        }
        if (!any) return 0;
        glDisable(GL_BLEND); glDisable(GL_DEPTH_TEST); glDisable(GL_CULL_FACE); glDisable(GL_SCISSOR_TEST); glColorMask(1, 1, 1, 1);
        const GLuint in[] = {pic, soft, tex[0], tex[1]}; const char *n[] = {"pic", "soft", "wa", "wb"};
        glUseProgram(prog); glBindVertexArray(vao); auto u = [&](const char *q) { return glGetUniformLocation(prog, q); };
        for (int i = 0; i < 4; i++) { glActiveTexture(GL_TEXTURE0 + i); glBindSampler(i, 0); glBindTexture(GL_TEXTURE_2D, in[i]); glUniform1i(u(n[i]), i); }
        glUniform4fv(u("a"), 1, now[0]); glUniform4fv(u("b"), 1, now[1]); glUniform1f(u("aspect"), aspect); glUniform1f(u("band"), (float) rows / h);
        glUniform1f(u("beat"), beat); glUniform1f(u("time"), (float) t);
        glUniform1i(u("inkOnly"), 0); glBindFramebuffer(GL_FRAMEBUFFER, fbo); glViewport(0, 0, w, h); glDrawArrays(GL_TRIANGLES, 0, 3);
        if (burn) { glUniform1i(u("inkOnly"), 1); glBindFramebuffer(GL_FRAMEBUFFER, inkFbo); glViewport(0, 0, w / 2, h / 2); glDrawArrays(GL_TRIANGLES, 0, 3); }
        for (int i = 3; i >= 0; i--) { glActiveTexture(GL_TEXTURE0 + i); glBindTexture(GL_TEXTURE_2D, 0); }
        glUseProgram(0); glBindVertexArray(0);
        return out;
    }
};
