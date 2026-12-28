"""HUD check: equips guns, fires/reloads in slow motion and saves a strip of HUD frames for each. python hud_test.py OUT.png [gun:mag:action ...]"""
import subprocess, sys, time, os
from pathlib import Path
from PIL import Image
import test_drive as T
out = sys.argv[1]; N = int(os.environ.get("N", 6)); cases = sys.argv[2:] or "usp:9:fire deagle:5:fire ak47:22:fire ar15:18:fire remington_870:4:fire m1014:3:fire r700:3:fire sawn_off_shotgun:2:fire sawn_off_shotgun:0:reload mp5:9:reload r700:1:reload remington_870:2:reload flare_gun:1:fire".split()
print(T.lua('''local H=game._zfHud game._zfCap={n=0} if not H._draw then H._draw=H.draw H.draw=function(m) H._draw(m) local c=game._zfCap if c.left and c.left>0 then game.playerActor.health=90 local now=love.timer.getTime() if now>=c.f then c.f=now+c.every c.left=c.left-1 c.n=c.n+1 local n=c.n
love.graphics.captureScreenshot(function(d) local w,h=d:getDimensions() local o=love.image.newImageData(760,340) o:paste(d,0,0,60,h-340,760,340) o:encode("png",("zf_cap_%d.png"):format(n)) c.done=n end) end end end end return "ready"'''))
rows = []
for c in cases:
    gun, mag, act = c.split(":")
    r = T.lua(f'''local p=game.playerActor p.health=90 local w for _,o in ipairs(p:getWeapons()) do if o.id=="{gun}" then w=o end end
if not w then w=weapons:instantiate("{gun}") p:addWeapon(w) end p:giveAmmo(w.ammoType,40,true) game.timescale=1 p:equipWeapon(w) w.mag={mag} return p.weapon==w''')
    time.sleep(1.1)
    r2 = T.lua(f'''local p=game.playerActor local w=p.weapon w.mag={mag} w.weaponBlock=0 game.timescale={0.2 if act == "fire" else 0.6} local c=game._zfCap c.n=0 c.done=0 c.f=1e9 c.left={N}
local ok,e=pcall(function() if "{act}"=="fire" then w:fire() else w:reload() end end) local span={"math.max(0.22,w.weaponBlock or 0)*1.15/0.2" if act == "fire" else "(w.fullReloadTime or 1)*1.08/0.6"} c.every=span/{N} c.f=0 return tostring(ok).." "..tostring(e).." mag "..w.mag.." block "..tostring(w.weaponBlock).." delay "..tostring(w.shotDelay).." reload "..tostring(w.reloading).." "..tostring(w.fullReloadTime)''')
    for _ in range(60):
        time.sleep(.15)
        if T.lua("return game._zfCap.done").split("|")[-1].strip().startswith(str(N)): break
    print(c, r, r2, flush=True); time.sleep(.2)
    rows.append([Image.open(T.SAVE / f"zf_cap_{i}.png").convert("RGB").copy() for i in range(1, N + 1)])
T.lua("game.timescale=1 return 1")
sheet = Image.new("RGB", (N * 510, len(rows) * 232))
for y, r in enumerate(rows):
    for x, im in enumerate(r): sheet.paste(im.resize((506, 228), 1), (x * 510, y * 232))
sheet.save(out)
for f in T.SAVE.glob("zf_cap_*.png"): f.unlink()
