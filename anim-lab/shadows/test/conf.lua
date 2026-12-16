function love.conf(t)
	t.identity = "um_shadowtest"
	t.window.width, t.window.height = 64, 64
	t.window.x, t.window.y = -3000, -3000     -- out of sight: the user may be playing
	t.window.borderless = true
	t.window.vsync = 0
	t.modules.audio, t.modules.sound, t.modules.joystick, t.modules.physics = false, false, false, false
end
