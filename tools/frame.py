# Frames the App Store pictures: each screen in a dark phone edge on its mode's own colour, with a
# line above it, 1320x2868. The watch's go up as they are, 416x496.
# Push a commit with [shots] [only s-] in its message, put the pictures from the `shots` branch in a folder, then
#   python3 tools/frame.py <folder> <SchibstedGrotesk[wght].ttf, the lettering of the name (Google Fonts, OFL)>
import os, sys
from PIL import Image, ImageDraw, ImageFont
raw, font = sys.argv[1:3]
out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../store/screenshots")
W, H, TOP, SCREEN, EDGE = 1320, 2868, 540, 1120, 22
OAT, INK, BLUE, ORANGE, STONE, WORK = "#E4DCCB", "#0D0D0D", "#2626D1", "#FF5A1F", "#C5CDC5", "#4A4744"
SHOTS = [("s-1", "One mode\nat a time", OAT, INK),
         ("s-2", "See where\nthe day went", ORANGE, INK),
         ("s-3", "Type it now,\nsort it later", STONE, INK),
         ("s-4", "Your modes,\nyour colours", BLUE, "white"),
         ("s-5", "Habits that\ncome back", OAT, INK),
         ("s-6", "The year\nin dots", WORK, "white")]
os.makedirs(out, exist_ok=True)
for n, (name, words, back, ink) in enumerate(SHOTS, 1):
    im = Image.new("RGB", (W, H), back); d = ImageDraw.Draw(im)
    s = Image.open(os.path.join(raw, name + ".png")).convert("RGB")
    if sum(s.resize((1, 1)).getpixel((0, 0))) < 60: sys.exit(f"{name} is black; take it again")
    s = s.resize((SCREEN, round(s.height * SCREEN / s.width)), Image.LANCZOS)
    f = ImageFont.truetype(font, 168); f.set_variation_by_axes([800])
    l, t, r, b = d.multiline_textbbox((0, 0), words, font=f, spacing=18, align="center")
    d.multiline_text(((W - (r - l)) / 2 - l, 62), words, font=f, fill=ink, spacing=18, align="center")
    x = (W - SCREEN) // 2
    d.rounded_rectangle([x - EDGE, TOP, x + SCREEN + EDGE - 1, H + 300], radius=150, fill="#111111")
    mask = Image.new("L", s.size, 0); ImageDraw.Draw(mask).rounded_rectangle([0, 0, s.width - 1, s.height + 300], radius=130, fill=255)
    im.paste(s, (x, TOP + EDGE), mask)
    im.save(os.path.join(out, f"iphone-6.9-{n}.jpg"), quality=92)
w = Image.open(os.path.join(raw, "w1-watch.png")).convert("RGB")
assert w.size == (416, 496), w.size
w.save(os.path.join(out, "watch-46mm-1.jpg"), quality=95)
