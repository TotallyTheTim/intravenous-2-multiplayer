exec(open(__file__.replace('patch2.py','patch.py')).read().split("code = '''")[0])
f = 'ragdoll.lua'
sub(f, 'local bodies, serial = setmetatable({}, {__mode = "k"}), 0\n', 'local bodies, serial = setmetatable({}, {__mode = "k"}), 0\nlocal disturb\n')
sub(f, 'local function wake(self)\n', 'local function wake(self)\n\tdisturb(self)                                 -- what lies on it shifts with it\n')
s = open(f,'rb').read().decode('utf8'); a = s.index('-- what lay on this body falls again'); b = s.index('function R.remove(self)')
nl = '\r\n' if '\r\n' in s else '\n'
new = '''-- what lay on this body wakes and falls again, and what lay on that, up the pile
function disturb(self)
	self.cache = nil
	for o in pairs(bodies) do
		if o.rests and o.rests[self] then
			o.rests, o.cache = nil, nil
			if o.done then o.time, o.left, o.done = 0.5, 0, false end
			disturb(o)
		end
	end
end
'''.replace('\n', nl)
open(f,'wb').write((s[:a]+new+s[b:]).encode('utf8'))
sub(f, 'if self.rests ~= nil or self.done then disturb(self) end\n', 'disturb(self)\n')
