"""Creates the alternate app icons (one per color theme) inside RojLoad/Assets.xcassets.
Names must match ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES in project.yml."""
import json, math, os
from PIL import Image, ImageDraw, ImageChops

ICONS = {
    "IconOcean":  ("38BDF8", "6366F1"),
    "IconMint":   ("34D399", "059669"),
    "IconRose":   ("F472B6", "E11D48"),
    "IconViolet": ("A78BFA", "7C3AED"),
    "IconMono":   ("E5E7EB", "6B7280"),
}
S = 1024

def rgb(h):
    return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))

def make(c1, c2):
    v = Image.linear_gradient("L").resize((S, S))
    h = v.transpose(Image.ROTATE_90)
    mask = ImageChops.add(v, h, scale=2)
    img = Image.composite(Image.new("RGB", (S, S), rgb(c2)), Image.new("RGB", (S, S), rgb(c1)), mask)
    d = ImageDraw.Draw(img)
    cx = cy = S // 2
    d.ellipse((cx - 150, cy - 150, cx + 150, cy + 150), fill="white")
    for k in range(8):
        a = math.radians(k * 45)
        x1, y1 = cx + math.cos(a) * 230, cy + math.sin(a) * 230
        x2, y2 = cx + math.cos(a) * 330, cy + math.sin(a) * 330
        d.line((x1, y1, x2, y2), fill="white", width=48)
        for x, y in ((x1, y1), (x2, y2)):
            d.ellipse((x - 24, y - 24, x + 24, y + 24), fill="white")
    return img

root = os.path.join("RojLoad", "Assets.xcassets")
os.makedirs(root, exist_ok=True)
for name, (c1, c2) in ICONS.items():
    folder = os.path.join(root, name + ".appiconset")
    os.makedirs(folder, exist_ok=True)
    make(c1, c2).save(os.path.join(folder, "icon.png"))
    with open(os.path.join(folder, "Contents.json"), "w") as f:
        json.dump({"images": [{"filename": "icon.png", "idiom": "universal",
                               "platform": "ios", "size": "1024x1024"}],
                   "info": {"author": "xcode", "version": 1}}, f, indent=2)
print("alternate icons created:", ", ".join(ICONS))
