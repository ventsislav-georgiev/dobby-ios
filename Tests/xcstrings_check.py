"""Every player string in Localizable.xcstrings has an en and a bg value, and every L("...") key and
shortcut line used in Dobby/Playback or by the live list (#1088) is in the catalog (the player's language follows the page)."""
import json, pathlib, re, sys

root = pathlib.Path(__file__).resolve().parent.parent
cat = json.loads((root / "Dobby/Localizable.xcstrings").read_text())["strings"]
fails = [f"{k}: missing {lang}" for k, e in cat.items() for lang in ("en", "bg")
         if not e.get("localizations", {}).get(lang, {}).get("stringUnit", {}).get("value")]

def key(lit):  # Swift interpolation -> the catalog's format specifier (shown is the one Int)
    lit = lit.replace("\\(shown)", "%lld")
    return re.sub(r"\\\((?:[^()]|\([^()]*\))*\)", "%@", lit)

used = set()
for f in [*(root / "Dobby/Playback").glob("*.swift"), *(root / "Dobby/TvLink").glob("LiveList*.swift"), *(root / "Dobby/LiveTv").glob("*.swift")]:
    src = f.read_text()
    used |= {key(m) for m in re.findall(r'\bL\("((?:[^"\\]|\\.|\\\([^)]*\))*)"\)', src)}
    if f.name == "ShortcutsOverlay.swift":
        used |= set(re.findall(r'^\s+"([^"]+)",$', src.split("static let shortcutLines")[1].split("]")[0], re.M))
fails += [f"{k}: used in the player or the live list, not in the catalog" for k in sorted(used - cat.keys())]
if not used:
    fails.append("no L(...) keys found")
print("\n".join(fails) or f"xcstrings_check: {len(cat)} keys, en and bg; {len(used)} used keys present")
sys.exit(1 if fails else 0)
