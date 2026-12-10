import os, json, math
from PIL import Image, ImageDraw
S = 1024; c = S // 2
im = Image.new("RGB", (S, S), (20, 22, 31)); d = ImageDraw.Draw(im)
for i in range(8):
    a = i * math.pi / 4
    d.line([(c + math.cos(a) * 330, c + math.sin(a) * 330),
            (c + math.cos(a) * 450, c + math.sin(a) * 450)], fill=(255, 150, 40), width=44)
d.ellipse([c - 210, c - 210, c + 210, c + 210], fill=(255, 140, 40))
d.polygon([(c - 90, c - 20), (c + 90, c - 20), (c, c + 90)], fill=(20, 22, 31))
d.rectangle([c - 26, c - 120, c + 26, c - 10], fill=(20, 22, 31))
p = "RojLoad/Assets.xcassets/AppIcon.appiconset"
os.makedirs(p, exist_ok=True)
im.save(p + "/icon.png")
json.dump({"images": [{"filename": "icon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
           "info": {"author": "xcode", "version": 1}}, open(p + "/Contents.json", "w"))
json.dump({"info": {"author": "xcode", "version": 1}}, open("RojLoad/Assets.xcassets/Contents.json", "w"))
