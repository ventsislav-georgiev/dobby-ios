package java.awt.event;
import java.awt.Component;
public class KeyEvent extends InputEvent {
    public static final int KEY_FIRST = 400, KEY_LAST = 402, KEY_TYPED = 400, KEY_PRESSED = 401, KEY_RELEASED = 402;
    public static final int VK_ENTER = '\n', VK_BACK_SPACE = '\b', VK_TAB = '\t', VK_CANCEL = 0x03, VK_CLEAR = 0x0C, VK_SHIFT = 0x10,
        VK_CONTROL = 0x11, VK_ALT = 0x12, VK_PAUSE = 0x13, VK_CAPS_LOCK = 0x14, VK_ESCAPE = 0x1B, VK_SPACE = 0x20,
        VK_PAGE_UP = 0x21, VK_PAGE_DOWN = 0x22, VK_END = 0x23, VK_HOME = 0x24, VK_LEFT = 0x25, VK_UP = 0x26, VK_RIGHT = 0x27, VK_DOWN = 0x28,
        VK_COMMA = 0x2C, VK_MINUS = 0x2D, VK_PERIOD = 0x2E, VK_SLASH = 0x2F,
        VK_0 = 0x30, VK_1 = 0x31, VK_2 = 0x32, VK_3 = 0x33, VK_4 = 0x34, VK_5 = 0x35, VK_6 = 0x36, VK_7 = 0x37, VK_8 = 0x38, VK_9 = 0x39,
        VK_SEMICOLON = 0x3B, VK_EQUALS = 0x3D,
        VK_A = 0x41, VK_B = 0x42, VK_C = 0x43, VK_D = 0x44, VK_E = 0x45, VK_F = 0x46, VK_G = 0x47, VK_H = 0x48, VK_I = 0x49, VK_J = 0x4A,
        VK_K = 0x4B, VK_L = 0x4C, VK_M = 0x4D, VK_N = 0x4E, VK_O = 0x4F, VK_P = 0x50, VK_Q = 0x51, VK_R = 0x52, VK_S = 0x53, VK_T = 0x54,
        VK_U = 0x55, VK_V = 0x56, VK_W = 0x57, VK_X = 0x58, VK_Y = 0x59, VK_Z = 0x5A,
        VK_OPEN_BRACKET = 0x5B, VK_BACK_SLASH = 0x5C, VK_CLOSE_BRACKET = 0x5D,
        VK_NUMPAD0 = 0x60, VK_NUMPAD1 = 0x61, VK_NUMPAD2 = 0x62, VK_NUMPAD3 = 0x63, VK_NUMPAD4 = 0x64, VK_NUMPAD5 = 0x65,
        VK_NUMPAD6 = 0x66, VK_NUMPAD7 = 0x67, VK_NUMPAD8 = 0x68, VK_NUMPAD9 = 0x69, VK_MULTIPLY = 0x6A, VK_ADD = 0x6B, VK_SEPARATER = 0x6C,
        VK_SEPARATOR = VK_SEPARATER, VK_SUBTRACT = 0x6D, VK_DECIMAL = 0x6E, VK_DIVIDE = 0x6F, VK_DELETE = 0x7F, VK_NUM_LOCK = 0x90, VK_SCROLL_LOCK = 0x91,
        VK_F1 = 0x70, VK_F2 = 0x71, VK_F3 = 0x72, VK_F4 = 0x73, VK_F5 = 0x74, VK_F6 = 0x75, VK_F7 = 0x76, VK_F8 = 0x77, VK_F9 = 0x78,
        VK_F10 = 0x79, VK_F11 = 0x7A, VK_F12 = 0x7B, VK_PRINTSCREEN = 0x9A, VK_INSERT = 0x9B, VK_HELP = 0x9C, VK_META = 0x9D,
        VK_BACK_QUOTE = 0xC0, VK_QUOTE = 0xDE, VK_KP_UP = 0xE0, VK_KP_DOWN = 0xE1, VK_KP_LEFT = 0xE2, VK_KP_RIGHT = 0xE3,
        VK_FINAL = 0x18, VK_CONVERT = 0x1C, VK_NONCONVERT = 0x1D, VK_ACCEPT = 0x1E, VK_MODECHANGE = 0x1F, VK_KANA = 0x15, VK_KANJI = 0x19,
        VK_UNDEFINED = 0x0;
    public static final char CHAR_UNDEFINED = 0xFFFF;
    public static final int KEY_LOCATION_UNKNOWN = 0, KEY_LOCATION_STANDARD = 1, KEY_LOCATION_LEFT = 2, KEY_LOCATION_RIGHT = 3, KEY_LOCATION_NUMPAD = 4;
    int keyCode; char keyChar; int keyLocation;
    public KeyEvent(Component source, int id, long when, int modifiers, int keyCode, char keyChar) { this(source, id, when, modifiers, keyCode, keyChar, KEY_LOCATION_UNKNOWN); }
    public KeyEvent(Component source, int id, long when, int modifiers, int keyCode, char keyChar, int keyLocation) {
        super(source, id, when, modifiers);
        if (id == KEY_TYPED && keyChar == CHAR_UNDEFINED) throw new IllegalArgumentException("invalid keyChar");
        if (id == KEY_TYPED && keyCode != VK_UNDEFINED) throw new IllegalArgumentException("invalid keyCode");
        this.keyCode = keyCode; this.keyChar = keyChar; this.keyLocation = keyLocation;
    }
    public KeyEvent(Component source, int id, long when, int modifiers, int keyCode) { this(source, id, when, modifiers, keyCode, (char)keyCode); }
    public int getKeyCode() { return keyCode; }
    public void setKeyCode(int keyCode) { this.keyCode = keyCode; }
    public char getKeyChar() { return keyChar; }
    public void setKeyChar(char keyChar) { this.keyChar = keyChar; }
    public int getKeyLocation() { return keyLocation; }
    public void setModifiers(int modifiers) { this.modifiers = modifiers; }
    public boolean isActionKey() { return keyCode >= VK_PAGE_UP && keyCode <= VK_DOWN || keyCode >= VK_F1 && keyCode <= VK_F12; }
    public static String getKeyText(int keyCode) { return "Unknown keyCode: 0x" + Integer.toHexString(keyCode); }
    public static String getKeyModifiersText(int modifiers) { return ""; }
    public String paramString() { return "id=" + id + ",keyCode=" + keyCode + ",keyChar=" + (int)keyChar; }
}
