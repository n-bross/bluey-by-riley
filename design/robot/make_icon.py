"""Puts the rendered robot on the app's blue and writes the Mac and iPhone icons.

    python3 design/robot/make_icon.py ROBOT.png      (ROBOT.png comes from build_robot.py --icon)
"""
import pathlib
import subprocess
import sys
import tempfile

from PIL import Image, ImageDraw, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
TOP, BOTTOM = (104, 156, 255), (32, 78, 214)


def scene(robot, side, width, drop):   # the robot in front of the blue, cut off by the lower edge
    bg = Image.new('RGB', (1, side))
    for y in range(side):
        k = y / side
        bg.putpixel((0, y), tuple(round(a + (b - a) * k) for a, b in zip(TOP, BOTTOM)))
    bg = bg.resize((side, side)).convert('RGBA')
    box = robot.getbbox(); r = robot.crop(box); s = width / r.width
    r = r.resize((round(r.width * s), round(r.height * s)), Image.LANCZOS)
    at = ((side - r.width) // 2, drop)
    shade = Image.new('RGBA', bg.size); shade.paste((8, 24, 92, 150), (at[0], at[1] + side // 40), r.getchannel('A'))
    bg.alpha_composite(shade.filter(ImageFilter.GaussianBlur(side / 34))); bg.alpha_composite(r, at)
    return bg


def rounded(side, radius):
    m = Image.new('L', (side * 4, side * 4)); ImageDraw.Draw(m).rounded_rectangle((0, 0, side * 4 - 1, side * 4 - 1), radius * 4, fill=255)
    return m.resize((side, side), Image.LANCZOS)


robot = Image.open(sys.argv[1]).convert('RGBA')
mac = Image.new('RGBA', (1024, 1024)); art = scene(robot, 824, 690, 128); art.putalpha(rounded(824, 186)); mac.paste(art, (100, 100))
with tempfile.TemporaryDirectory(suffix='.iconset') as d:
    for n in (16, 32, 128, 256, 512):
        for k in (1, 2):
            mac.resize((n * k, n * k), Image.LANCZOS).save(f'{d}/icon_{n}x{n}{"@2x" if k == 2 else ""}.png')
    subprocess.run(['iconutil', '-c', 'icns', d, '-o', str(ROOT / 'Mac/AppIcon.icns')], check=True)
phone = ROOT / 'iOS/Assets.xcassets/AppIcon.appiconset'; phone.mkdir(parents=True, exist_ok=True)
scene(robot, 1024, 860, 160).convert('RGB').save(phone / 'icon.png')
(phone / 'Contents.json').write_text('{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}\n')
(phone.parent / 'Contents.json').write_text('{"info":{"author":"xcode","version":1}}\n')
mac.save(sys.argv[2]) if len(sys.argv) > 2 else None
