#!/bin/sh
# every gun's idle, then the sheet beside the game
B="C:/Program Files/Blender Foundation/Blender 5.3/blender.exe"; P="$(cd "$(dirname "$0")" && pwd -W)"
for g in p89 mk23 revolver mp5 m4 870 r700; do
  GUN=$g "$B" -b "$P/out/operator/operator.blend" -P "$P/anim_export.py" -- "$P/out/packs/ual1/UAL1_Standard.glb" Idle_Loop 10 "$P/out/operator/idle_$g.npz" 2>&1 | grep -E "REACH|Error|Traceback|line [0-9]"
done
cd "$P" && python guns_vs.py
