"""Calibration scenes, shared by calib_game.py (game) and calib.py (sim). goons: (x, y, view angle, speed);
cmds: (t seconds, goon index 1.., target x, target y). Starts sit inside a tile (never on a 16 px line: a body a
hair off the line rounds into the other tile and gets a different, equally short path)."""
SCENARIOS = {
    "iv1_3": {
        # one goon, a run with two turns, ends at a closed door
        "walk": {"goons": [(1042, 1150, 0, 80)], "cmds": [(0.2, 1, 1300, 1522)], "seconds": 8},
        # two goons head-on along the same street: bump + sidestep
        "headon": {"goons": [(1042, 1158, 0, 80), (1450, 1166, 180, 80)],
                   "cmds": [(0.2, 1, 1450, 1166), (0.2, 2, 1042, 1158)], "seconds": 6},
        # four goons converge on one spot: pushing, collision disabling
        "crowd": {"goons": [(1042, 1150, 0, 80), (1082, 1122, 0, 80), (1100, 1186, 0, 80), (1150, 1150, 0, 80)],
                  "cmds": [(0.2, 1, 1300, 1166), (0.25, 2, 1300, 1166), (0.3, 3, 1300, 1166), (0.35, 4, 1300, 1166)], "seconds": 6},
        # walking speed (idle) for the speed model
        "walkslow": {"goons": [(1042, 1150, 0, 35)], "cmds": [(0.2, 1, 1450, 1166)], "seconds": 8},
        # through a closed door (door_u_48, hinge 1440,1376): open task, swing, walk on
        "door": {"goons": [(1500, 1394, 180, 80)], "cmds": [(0.2, 1, 1370, 1394)], "seconds": 7},
        # two through the same door 0.4 s apart: the second is blocked while the first opens it
        "doorpair": {"goons": [(1500, 1394, 180, 80), (1530, 1394, 180, 80)],
                     "cmds": [(0.2, 1, 1370, 1394), (0.6, 2, 1370, 1410)], "seconds": 8},
    }
}
