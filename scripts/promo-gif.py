"""The film as a GIF, for a README: fifteen frames a second and one palette.

    python3 scripts/promo-gif.py <folder with frames.txt> <out.gif>
"""
import os, sys
from PIL import Image

folder, out = sys.argv[1:3]
SIZE = (900, 600)
timeline = []
for line in open(f"{folder}/frames.txt"):
    name, count = line.split()
    timeline += [name] * int(count)
timeline = timeline[::2]

shown = []
for name in timeline:
    if shown and shown[-1][0] == name:
        shown[-1][1] += 1
    else:
        shown.append([name, 1])

small = {}
def picture(name):
    if name not in small:
        small[name] = Image.open(f"{folder}/{name}").convert("RGB").resize(SIZE, Image.LANCZOS)
    return small[name]

# One palette, from all through the film, or its colours flicker.
sample = [picture(shown[i * (len(shown) - 1) // 15][0]).resize((450, 300)) for i in range(16)]
sheet = Image.new("RGB", (1800, 1200))
for i, one in enumerate(sample):
    sheet.paste(one, (i % 4 * 450, i // 4 * 300))
chosen = sheet.quantize(176, method=Image.Quantize.MEDIANCUT).getpalette()[:176 * 3]
# It goes by how much there is of a colour, and the ones that say something here
# are dots and thin edges. So they are kept by name, and on their way to white.
KEPT = ["ff5f57", "febc2e", "28c840", "5e9eff", "34c759", "bf5af2", "ff9f0a", "007aff", "ff9500", "4f5fd9", "1b1c22", "8fb4ff", "6fdc8c"]
for name in KEPT:
    rgb = [int(name[i:i + 2], 16) for i in (0, 2, 4)]
    for share in (1, 0.8, 0.6, 0.4, 0.2):
        chosen += [round(255 - (255 - c) * share) for c in rgb]
chosen += [255, 255, 255, 0, 0, 0]
palette = Image.new("P", (1, 1))
palette.putpalette(chosen + [0] * (768 - len(chosen)))

frames = [picture(name).quantize(palette=palette, dither=Image.Dither.NONE) for name, _ in shown]
# In hundredths of a second, and the remainder carried so it keeps time.
at, lengths = 0, []
for _, count in shown:
    lengths.append((round((at + count) * 100 / 15) - round(at * 100 / 15)) * 10)
    at += count
frames[0].save(out, save_all=True, append_images=frames[1:], duration=lengths, loop=0, optimize=False, disposal=1)
print(f"{os.path.basename(out)}: {len(frames)} frames, {os.path.getsize(out) / 1e6:.1f} MB")
