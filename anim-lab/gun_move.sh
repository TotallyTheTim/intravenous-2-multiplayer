#!/bin/sh
# walk and sprint with one gun, beside the game's walk:  sh gun_move.sh m4
B="C:/Program Files/Blender Foundation/Blender 5.3/blender.exe"; P="$(cd "$(dirname "$0")" && pwd -W)"; G="${1:-m4}"
for x in "Walk_Loop walk" "Sprint_Loop sprint"; do set -- $x
  GUN=$G "$B" -b "$P/out/operator/operator.blend" -P "$P/anim_export.py" -- "$P/out/packs/ual1/UAL1_Standard.glb" $1 14 "$P/out/operator/$2_$G.npz" 2>&1 | grep -E "EXPORTED|REACH|Error|Traceback|line [0-9]"
done
cd "$P" && python gun_move.py "$G"
