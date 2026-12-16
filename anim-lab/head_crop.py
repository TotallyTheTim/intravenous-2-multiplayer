from PIL import Image, ImageSequence
f = [fr.convert("RGB") for fr in ImageSequence.Iterator(Image.open("out/operator/walk.gif"))]
crops = [fr.crop((fr.width // 2, 0, fr.width, fr.height)) for fr in (f[0], f[4], f[8], f[11])]
s = Image.new("RGB", (crops[0].width * 4, crops[0].height))
for k, c in enumerate(crops): s.paste(c, (k * c.width, 0))
s.save("out/operator/head_row.png")
