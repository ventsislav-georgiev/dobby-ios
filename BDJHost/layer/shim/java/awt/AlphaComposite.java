package java.awt;
public final class AlphaComposite implements Composite {
    public static final int CLEAR = 1, SRC = 2, SRC_OVER = 3, DST_OVER = 4, SRC_IN = 5, DST_IN = 6, SRC_OUT = 7, DST_OUT = 8, DST = 9, SRC_ATOP = 10, DST_ATOP = 11, XOR = 12;
    public static final AlphaComposite Clear = new AlphaComposite(CLEAR, 1f);
    public static final AlphaComposite Src = new AlphaComposite(SRC, 1f);
    public static final AlphaComposite SrcOver = new AlphaComposite(SRC_OVER, 1f);
    private final int rule; private final float alpha;
    private AlphaComposite(int rule, float alpha) {
        if (rule < CLEAR || rule > XOR) throw new IllegalArgumentException("unknown composite rule");
        if (alpha < 0f || alpha > 1f) throw new IllegalArgumentException("alpha value out of range");
        this.rule = rule; this.alpha = alpha;
    }
    public static AlphaComposite getInstance(int rule) {
        switch (rule) { case CLEAR: return Clear; case SRC: return Src; case SRC_OVER: return SrcOver; default: return new AlphaComposite(rule, 1f); }
    }
    public static AlphaComposite getInstance(int rule, float alpha) { return alpha == 1f ? getInstance(rule) : new AlphaComposite(rule, alpha); }
    public int getRule() { return rule; }
    public float getAlpha() { return alpha; }
    public AlphaComposite derive(int rule) { return getInstance(rule, alpha); }
    public AlphaComposite derive(float alpha) { return getInstance(rule, alpha); }
    public int hashCode() { return Float.floatToIntBits(alpha) * 31 + rule; }
    public boolean equals(Object o) { return (o instanceof AlphaComposite) && ((AlphaComposite)o).rule == rule && ((AlphaComposite)o).alpha == alpha; }
}
