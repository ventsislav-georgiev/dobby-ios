// #1099: sound-like input for projectM out of 32 levels. The TV sends, for the newest 576 samples (Hann, 1024 point FFT: what
// projectM itself looks at), the sum of the magnitudes in each band; here a wave is made whose own bands have the same sums.
#pragma once
#include <cmath>
#include <complex>
#include <cstdint>
#include <cstdlib>
#include <vector>
static const int BANDS = 32, HEARD = 576, FFT_N = 1024;
// 85, 170 and 256 are projectM's borders of bass, middle and treble
static const int EDGE[BANDS + 1] = {0,2,3,4,5,6,8,10,12,14,17,20,24,28,33,39,46,54,63,73,85,99,115,133,151,170,196,226,256,300,360,430,512};
using cf = std::complex<float>;
static void fft(cf* a, bool back) {
    static const std::vector<cf> w = [] { std::vector<cf> v; for (int i = 0; i < FFT_N / 2; i++) v.push_back(std::polar(1.f, (float) (-2 * M_PI * i / FFT_N))); return v; }();
    for (int i = 1, j = 0; i < FFT_N; i++) { int b = FFT_N >> 1; for (; j & b; b >>= 1) j ^= b; j ^= b; if (i < j) std::swap(a[i], a[j]); }
    for (int n = 2; n <= FFT_N; n <<= 1) for (int i = 0; i < FFT_N; i += n) for (int k = 0; k < n / 2; k++) {
        const cf q = w[k * (FFT_N / n)], u = a[i + k], v = a[i + k + n / 2] * (back ? std::conj(q) : q);
        a[i + k] = u + v; a[i + k + n / 2] = u - v;
    }
}
static void bandsOf(const float* s, float* out) {
    cf a[FFT_N]; for (int i = 0; i < HEARD; i++) a[i] = s[i] * (float) (.5 - .5 * cos(2 * M_PI * i / HEARD));
    fft(a, false);
    for (int b = 0; b < BANDS; b++) { out[b] = 0; for (int k = EDGE[b]; k < EDGE[b + 1]; k++) out[b] += std::abs(a[k]); }
}
// one byte a band: 0 = nothing, else steps of 0.4 dB below 512
static float opened(uint8_t q) { return q ? 512 * powf(10, (q - 255) / 50.f) : 0; }
struct Hear {
    float phase[FFT_N / 2]; float out[HEARD];
    Hear() { unsigned s = 1; for (float& p : phase) { s = s * 1103515245 + 12345; p = (float) ((s >> 16 & 0x7fff) / 32768. * 2 * M_PI); } }
    void make(const uint8_t* lv, double seconds) { // the wave goes on by the time that passed
        float gain[BANDS], got[BANDS];
        for (int k = 1; k < FFT_N / 2; k++) phase[k] = (float) fmod(phase[k] + 2 * M_PI * k * 44100. / FFT_N * seconds, 2 * M_PI);
        for (int b = 0; b < BANDS; b++) gain[b] = opened(lv[b]) / (EDGE[b + 1] - EDGE[b]) / 288;
        for (int turn = 0; turn < 5; turn++) { // neighbours leak into each other: listen to the result and correct it
            cf a[FFT_N];
            for (int b = 0; b < BANDS; b++) for (int k = EDGE[b]; k < EDGE[b + 1]; k++) if (k) { a[k] = std::polar(gain[b] / 2, phase[k]); a[FFT_N - k] = std::conj(a[k]); }
            fft(a, true); for (int i = 0; i < HEARD; i++) out[i] = a[i].real();
            if (turn == 4) break;
            bandsOf(out, got); for (int b = 0; b < BANDS; b++) { const float r = opened(lv[b]) / fmaxf(got[b], 1e-9f); gain[b] *= fminf(4, fmaxf(.05f, r)); }
        }
        for (float& v : out) v = fmaxf(-1, fminf(1, v));
    }
};
