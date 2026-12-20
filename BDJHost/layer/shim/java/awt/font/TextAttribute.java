package java.awt.font;
import java.text.AttributedCharacterIterator.Attribute;
public final class TextAttribute extends Attribute {
    private TextAttribute(String name) { super(name); }
    public static final TextAttribute FAMILY = new TextAttribute("family"), WEIGHT = new TextAttribute("weight"),
        WIDTH = new TextAttribute("width"), POSTURE = new TextAttribute("posture"), SIZE = new TextAttribute("size"),
        FONT = new TextAttribute("font"), FOREGROUND = new TextAttribute("foreground"), BACKGROUND = new TextAttribute("background");
    public static final Float WEIGHT_REGULAR = Float.valueOf(1.0f), WEIGHT_BOLD = Float.valueOf(2.0f),
        POSTURE_REGULAR = Float.valueOf(0.0f), POSTURE_OBLIQUE = Float.valueOf(0.20f);
}
