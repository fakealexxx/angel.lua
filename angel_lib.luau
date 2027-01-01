local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local ContentProvider = game:GetService("ContentProvider")
local SoundService = game:GetService("SoundService")
local Vec2, Dim2 = Vector2.new, UDim2.new
local Offset = UDim2.fromOffset
local RGB = Color3.fromRGB
local floor, round = math.floor, math.round
local FULL = 99

local Metrics = {
	Pad = 10, Gap = 6, SectionGap = 10, ScrollPad = 6,
	Radius = 3, SmallRadius = 2, CardRadius = 4, PillRadius = 5, PopupRadius = 5, FloatRadius = 6, WindowRadius = 6,
	WindowW = 780, WindowH = 560, MinWindowW = 560, MinWindowH = 470, SidebarW = 181, ContentX = 182, ColumnW = 284, CollapseWidth = 640, SidebarWMin = 47,
	TabW = 157, TabH = 32, TabPitch = 36, CategoryToTab = 27, TabToCategory = 27, CategoryPitch = 22, FirstCategory = 58,
	Row = 18, HeaderH = 26, HeaderDescH = 46, ProfileH = 54, HeaderY = 46, ContentFooterH = 28, SidebarHeaderH = 46,
	SubTabH = 24, SubTabPitch = 26, SubTabIndent = 22,
	DividerH = 9, SliderH = 38, DropdownH = 52, InputH = 30, ButtonH = 32, ListRowH = 26,
	ToggleW = 32, ToggleH = 18, ToggleKnob = 12, Knob = 13, PickerKnob = 10, TrackH = 11, TrackY = 27, TrackInset = 6,
	ChipH = 18, ValueChipH = 19, Swatch = 16, ChipGap = 2,
}

local Themes = {
	Graphite = {
		Background = RGB(0, 0, 0), Tab = RGB(10, 10, 10), Outline = RGB(56, 56, 56), Inline = RGB(20, 20, 20),
		Text = RGB(255, 255, 255), InactiveText = RGB(132, 132, 132), Accent = RGB(255, 255, 255), Element = RGB(24, 24, 24),
		Gradient = RGB(150, 150, 150), Shadow = RGB(0, 0, 0), HoveredElement = RGB(42, 42, 42),
	},
}
local Current = table.clone(Themes.Graphite)
local FontFamily = "rbxasset://fonts/families/Montserrat.json"
local BodyWeight = Enum.FontWeight.SemiBold

-------------------------------------------------------------------------------
-- Animator: one render-step loop driving springs. Retargeting keeps velocity,
-- so interrupted motion stays continuous, and it costs far less than TweenService.
-------------------------------------------------------------------------------

local Presets = {
	Fast = { W = 50, Z = 1 },      -- hover and colour feedback
	Knob = { W = 52, Z = 0.86 },   -- toggles and slider knobs
	Follow = { W = 40, Z = 1 },    -- things attached to the pointer
	Smooth = { W = 31, Z = 1 },    -- layout and popups
	Soft = { W = 23, Z = 1 },      -- page transitions, theme morphs
	Settle = { W = 28, Z = 0.82 }, -- small overshoot for reflow
}

local Active, Tracks, Jobs = {}, {}, {}
local EPS = { number = 0.0015, Color3 = 0.003, UDim2 = 0.4, Vector2 = 0.4 }

local function encode(v)
	local kind = typeof(v)
	if kind == "number" then return { v } end
	if kind == "Color3" then return { v.R, v.G, v.B } end
	if kind == "UDim2" then return { v.X.Scale, v.X.Offset, v.Y.Scale, v.Y.Offset } end
	if kind == "Vector2" then return { v.X, v.Y } end
	error("cannot animate " .. kind)
end

local function decode(kind, x)
	if kind == "number" then return x[1] end
	if kind == "Color3" then return Color3.new(math.clamp(x[1], 0, 1), math.clamp(x[2], 0, 1), math.clamp(x[3], 0, 1)) end
	if kind == "UDim2" then return Dim2(x[1], round(x[2]), x[3], round(x[4])) end
	return Vec2(round(x[1]), round(x[2]))
end

local function untrack(entry)
	entry.Dead = true
	local map = Tracks[entry.Target]
	if map and map[entry.Prop] == entry then
		map[entry.Prop] = nil
		if next(map) == nil then Tracks[entry.Target] = nil end
	end
end

local function animate(target, prop, goal, preset, opts)
	local map = Tracks[target]
	if not map then map = {}; Tracks[target] = map end
	local entry = map[prop]
	if not entry then
		local from = encode(target[prop])
		local vel = {}
		for i = 1, #from do vel[i] = 0 end
		entry = { Target = target, Prop = prop, Kind = typeof(goal), X = from, V = vel }
		map[prop] = entry
		table.insert(Active, entry)
	end
	entry.G, entry.Goal = encode(goal), goal
	entry.P = Presets[preset or "Smooth"]
	entry.Done = opts and opts.Done or nil
	entry.Step = opts and opts.Step or nil
end

local function snap(target, prop, value)
	local map = Tracks[target]
	local entry = map and map[prop]
	if entry then untrack(entry) end
	target[prop] = value
end

local function place(target, prop, value, animated, preset)
	if animated then animate(target, prop, value, preset) else snap(target, prop, value) end
end

local function stepAnimator(dt)
	dt = math.min(dt, 1 / 20)
	local cache = {}
	local i = 1
	while i <= #Active do
		local e = Active[i]
		if e.Dead then
			Active[i] = Active[#Active]
			Active[#Active] = nil
		else
			local c = cache[e.P]
			if not c then
				local w, z = e.P.W, e.P.Z
				local t = dt
				if z >= 1 then
					local k = math.exp(-w * t)
					c = { k * (1 + w * t), k * t, -k * w * w * t, k * (1 - w * t) }
				else
					local wd = w * math.sqrt(1 - z * z)
					local k, co, si = math.exp(-z * w * t), math.cos(wd * t), math.sin(wd * t)
					c = { k * (co + z * w * si / wd), k * si / wd, -k * w * w * si / wd, k * (co - z * w * si / wd) }
				end
				cache[e.P] = c
			end
			local x, v, g = e.X, e.V, e.G
			local eps, settled = EPS[e.Kind], true
			local velEps = eps * e.P.W
			for n = 1, #x do
				local d = x[n] - g[n]
				local nv = c[3] * d + c[4] * v[n]
				local nd = c[1] * d + c[2] * v[n]
				x[n], v[n] = g[n] + nd, nv
				local channelEps = (e.Kind == "UDim2" and n % 2 == 1) and 0.0005 or eps
				if math.abs(nd) > channelEps or math.abs(nv) > velEps then settled = false end
			end
			if settled then
				e.Target[e.Prop] = e.Goal
				if e.Step then e.Step(e.Goal) end
				local done = e.Done
				untrack(e)
				Active[i] = Active[#Active]
				Active[#Active] = nil
				if done then task.spawn(done) end
			else
				local value = decode(e.Kind, x)
				if value ~= e.Last then
					e.Last = value
					e.Target[e.Prop] = value
					if e.Step then e.Step(value) end
				end
				i += 1
			end
		end
	end
end

local FrameConnection
local sweepHover
local function ensureLoop()
	if FrameConnection then return end
	FrameConnection = RunService.RenderStepped:Connect(function(dt)
		stepAnimator(dt)
		for job in Jobs do job(dt) end
		sweepHover()
	end)
end

-------------------------------------------------------------------------------
-- Theme bindings
-------------------------------------------------------------------------------

local Bound, ByKey, Dynamic, NoFade = {}, {}, {}, {}

local function resolve(source)
	if type(source) == "function" then return source() end
	return Current[source]
end

local function forget(inst)
	local bindings = Bound[inst]
	if bindings then
		for prop, source in bindings do
			if type(source) == "string" then
				local set = ByKey[source]
				if set then set[inst] = nil end
			end
		end
	end
	Bound[inst], Dynamic[inst], Tracks[inst], NoFade[inst] = nil, nil, nil, nil
end

local function bind(inst, prop, source)
	local bindings = Bound[inst]
	if not bindings then
		bindings = {}
		Bound[inst] = bindings
		inst.Destroying:Once(function() forget(inst) end)
	end
	bindings[prop] = source
	if type(source) == "string" then
		local set = ByKey[source]
		if not set then set = {}; ByKey[source] = set end
		set[inst] = prop
	else
		Dynamic[inst] = true
	end
	inst[prop] = resolve(source)
end

local function refresh(inst, preset)
	local bindings = Bound[inst]
	if not bindings then return end
	for prop, source in bindings do
		local value = resolve(source)
		if preset == false or typeof(value) == "ColorSequence" then
			snap(inst, prop, value)
		else
			animate(inst, prop, value, preset or "Fast")
		end
	end
end

local function fontOf(weight)
	return Font.new(FontFamily, weight or BodyWeight, Enum.FontStyle.Normal)
end

local function setText(inst, text, prop)
	inst[prop or "Text"] = text
end

local TEXT_CLASSES = { TextLabel = true, TextButton = true, TextBox = true }

local function new(class, props, parent)
	local inst = Instance.new(class)
	if inst:IsA("GuiObject") then
		inst.BorderSizePixel = 0
		inst.BackgroundTransparency = 1
	end
	if class == "TextButton" then
		inst.AutoButtonColor = false
		inst.Text = ""
	end
	if TEXT_CLASSES[class] then
		inst.FontFace = fontOf(nil)
		inst.TextSize = 13
		inst.TextXAlignment = Enum.TextXAlignment.Left
		inst.TextYAlignment = Enum.TextYAlignment.Top
	end
	local bg, fg, radius, border
	if props then
		for key, value in props do
			if key == "Bg" then bg = value
			elseif key == "Fg" then fg = value
			elseif key == "Radius" then radius = value
			elseif key == "Border" then border = value
			elseif key == "Weight" then
				inst.FontFace = fontOf(value)
			elseif (key == "Text" and class ~= "TextBox" or key == "PlaceholderText") and TEXT_CLASSES[class] then
				setText(inst, value, key)
			else
				inst[key] = value
			end
		end
	end
	if bg then
		if not (props and props.BackgroundTransparency) then inst.BackgroundTransparency = 0 end
		bind(inst, "BackgroundColor3", bg)
	end
	if fg then bind(inst, "TextColor3", fg) end
	if radius then
		local corner = Instance.new("UICorner")
		corner.CornerRadius = radius >= FULL and UDim.new(0.5, 0) or UDim.new(0, radius)
		corner.Parent = inst
	end
	if border then
		local stroke = Instance.new("UIStroke")
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Thickness = 1
		bind(stroke, "Color", border)
		stroke.Parent = inst
	end
	if parent then inst.Parent = parent end
	return inst
end

-- Top-aligned text at a computed whole-pixel offset. Roblox blurs glyphs that land on half pixels,
-- which is what centred alignment produces when the free space is odd.
local function capOffset(rowH, size)
	local capHeight = round(size * 0.7)
	return math.ceil((rowH - capHeight) / 2 - round(size * 0.16))
end

local function label(parent, o)
	local size, rowH = o.TextSize or 12, o.RowH or Metrics.Row
	local x = o.X or 0
	return new("TextLabel", {
		Fg = o.Fg or "Text", Text = o.Text or "", TextSize = size, Weight = o.Weight, TextTruncate = o.Truncate,
		TextTransparency = o.TextTransparency, TextWrapped = o.TextWrapped, ZIndex = o.ZIndex,
		Position = Offset(x, (o.Y or 0) + capOffset(rowH, size)),
		Size = o.W and Offset(o.W, rowH) or Dim2(1, -x - (o.Right or 0), 0, rowH),
	}, parent)
end

-- Centres text inside a fixed width using its measured bounds, floored to a whole pixel.
local function centeredLabel(parent, width, o)
	o.Truncate = Enum.TextTruncate.AtEnd
	local text = label(parent, o)
	local y, rowH = text.Position.Y.Offset, o.RowH or Metrics.Row
	local function fit()
		-- The box keeps the full available width. Sizing a truncating label from its own
		-- bounds shrinks it further each time, because truncated text measures narrower.
		text.Size = Offset(width - 12, rowH)
		text.Position = Offset(floor((width - math.min(math.ceil(text.TextBounds.X), width - 12)) / 2), y)
	end
	text:GetPropertyChangedSignal("TextBounds"):Connect(fit)
	fit()
	return text, function(newWidth)
		width = newWidth
		fit()
	end
end

local function addGradient(inst)
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = 90
	bind(gradient, "Color", function() return ColorSequence.new(Color3.new(1, 1, 1), Current.Gradient) end)
	gradient.Parent = inst
	return gradient
end

-- Native UIShadow styles, fitted to the original: a CSS-like blur (2 sigma) with Spread split across both sides.
local Shadows = {
	Large = { Blur = 10, Spread = 0, Transparency = 0.3 },    -- window and popup windows
	Small = { Blur = 6, Spread = 0, Transparency = 0.42 },     -- hover tooltips
	PickerKnob = { Blur = 6, Spread = 6, Transparency = 0.5 }, -- colour picker knobs only
}

-- UIShadow is still rolling out, so clients without it simply draw no shadow.
local ShadowsAvailable = pcall(function() Instance.new("UIShadow"):Destroy() end)

local function addShadow(inst, style)
	if not ShadowsAvailable then return nil end
	local preset = Shadows[style]
	local shadow = Instance.new("UIShadow")
	shadow.BlurRadius = UDim.new(0, preset.Blur)
	shadow.Spread = Offset(preset.Spread, preset.Spread)
	shadow.Transparency = preset.Transparency
	bind(shadow, "Color", "Shadow")
	shadow.Parent = inst
	return shadow
end

local function fire(callback, ...)
	if callback then task.spawn(callback, ...) end
end

local function clamp01(n) return math.clamp(n, 0, 1) end

-- Executors expose clipboard access under a handful of names; try each environment until one works.
local function envList()
	local list, seen = {}, {}
	local function add(env)
		if type(env) == "table" and not seen[env] then
			seen[env] = true
			table.insert(list, env)
		end
	end
	if typeof(getgenv) == "function" then pcall(function() add(getgenv()) end) end
	add(_G)
	if type(shared) == "table" then add(shared) end
	if typeof(getfenv) == "function" then pcall(function() add(getfenv(0)) end) end
	return list
end

local function copyToClipboard(text)
	local copied = false
	for _, env in envList() do
		for _, name in { "setclipboard", "toclipboard" } do
			local fn = env[name]
			if not copied and type(fn) == "function" then
				local ok = pcall(fn, text)
				if ok then copied = true end
			end
		end
		local clipboard = env.Clipboard or env.clipboard
		if not copied and type(clipboard) == "table" and type(clipboard.Set) == "function" then
			local ok = pcall(clipboard.Set, text)
			if ok then copied = true end
		end
		-- Internal fallback: some executors only ship setclipboard, so Paste still works between pickers.
		pcall(function() env.__angel_clipboard = text end)
	end
	return copied or next(envList()) ~= nil
end

local function readClipboard()
	for _, env in envList() do
		for _, name in { "getclipboard", "fromclipboard", "getclipboardtext", "readclipboard" } do
			local fn = env[name]
			if type(fn) == "function" then
				local ok, text = pcall(fn)
				if ok and type(text) == "string" and text ~= "" then return text end
			end
		end
		local clipboard = env.Clipboard or env.clipboard
		if type(clipboard) == "table" then
			for _, method in { "Get", "Read" } do
				if type(clipboard[method]) == "function" then
					local ok, text = pcall(clipboard[method])
					if ok and type(text) == "string" and text ~= "" then return text end
				end
			end
		end
	end
	for _, env in envList() do
		local text = rawget(env, "__angel_clipboard")
		if type(text) == "string" and text ~= "" then return text end
	end
	return nil
end

local function colorToHex(value)
	return "#" .. string.upper(value:ToHex())
end

-- Accepts #RRGGBB, #RGB, #RRGGBBAA and "R, G, B" (with or without an rgb() wrapper).
local function parseColorText(text)
	if type(text) ~= "string" then return nil end
	local trimmed = string.match(text, "^%s*(.-)%s*$")
	local hex = string.match(trimmed, "^#?(%x%x%x%x%x%x%x%x)$")
	if hex then
		return Color3.fromHex(hex:sub(1, 6)), tonumber(hex:sub(7, 8), 16) / 255
	end
	hex = string.match(trimmed, "^#?(%x%x%x%x%x%x)$")
	if hex then return Color3.fromHex(hex) end
	hex = string.match(trimmed, "^#?(%x%x%x)$")
	if hex then return Color3.fromHex(hex) end
	local r, g, b = string.match(trimmed, "(%d+)%s*,?%s*(%d+)%s*,?%s*(%d+)")
	if r then
		return RGB(
			math.clamp(tonumber(r), 0, 255),
			math.clamp(tonumber(g), 0, 255),
			math.clamp(tonumber(b), 0, 255)
		)
	end
	return nil
end

local function isClick(input)
	return input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch
end

-- AbsolutePosition and GetMouseLocation use different origins whenever a top bar inset exists.
-- Offsetting by the ScreenGui's own AbsolutePosition puts the pointer in AbsolutePosition space.
local ScreenRef

local function mousePos()
	local location = UserInputService:GetMouseLocation()
	if ScreenRef then return location + ScreenRef.AbsolutePosition end
	return location
end

local function toLayer(point)
	return ScreenRef and point - ScreenRef.AbsolutePosition or point
end

local function inside(frame, point, margin)
	margin = margin or 0
	local p, s = frame.AbsolutePosition, frame.AbsoluteSize
	return point.X >= p.X - margin and point.X <= p.X + s.X + margin and point.Y >= p.Y - margin and point.Y <= p.Y + s.Y + margin
end

-- Polls once per rendered frame, so dragging costs one update per frame however fast the mouse reports.
local function beginDrag(onMove, onEnd, onFrame)
	local last
	local function job(dt)
		local point = mousePos()
		if not last or point ~= last then
			last = point
			if onMove then onMove(point) end
		end
		if onFrame then onFrame(point, dt) end
	end
	Jobs[job] = true
	local ended
	ended = UserInputService.InputEnded:Connect(function(input)
		if isClick(input) then
			ended:Disconnect()
			Jobs[job] = nil
			local point = mousePos()
			if onMove and point ~= last then onMove(point) end
			if onEnd then onEnd(point) end
		end
	end)
end

-- Roblox skips MouseLeave on fast movement and fires MouseEnter for covered objects, so hover
-- is confirmed against the pointer every frame instead of trusting those events alone.
local Focus
local HoverSet = {}

local function isShown(inst)
	local node = inst
	while node and node:IsA("GuiObject") do
		if not node.Visible then return false end
		node = node.Parent
	end
	return true
end

local function covered(inst, point)
	local win = Focus
	if not win then return false end
	local dropdown = win.OpenDropdown
	if dropdown then
		if inst:IsDescendantOf(dropdown.Panel) then return false end
		if inside(dropdown.Panel, point) then return true end
	end
	local popup = win.ActivePopup
	if popup and inside(popup.Frame, point) and not inst:IsDescendantOf(popup.Frame) then return true end
	if win.Search and win.Search.Open and not inst:IsDescendantOf(win.Search.Overlay) then return true end
	return false
end

local function hoverable(inst, onEnter, onLeave)
	local entered = false
	local function leave()
		if not entered then return end
		entered = false
		HoverSet[inst] = nil
		onLeave()
	end
	inst.MouseEnter:Connect(function()
		if entered or covered(inst, mousePos()) then return end
		entered = true
		HoverSet[inst] = leave
		onEnter()
	end)
	inst.MouseLeave:Connect(leave)
	inst.Destroying:Once(function() HoverSet[inst] = nil end)
end

function sweepHover()
	if next(HoverSet) == nil then return end
	local point = mousePos()
	for inst, leave in HoverSet do
		if not inside(inst, point) or not isShown(inst) or covered(inst, point) then leave() end
	end
end

-------------------------------------------------------------------------------
-- Fader: one animated alpha drives every transparency beneath a root
-------------------------------------------------------------------------------

local Fader = {}
Fader.__index = Fader

local function newFader(root)
	return setmetatable({ Root = root, Alpha = 1, Entries = nil }, Fader)
end

local function captureFade(root)
	local entries = {}
	local function add(inst, prop)
		-- A value that's still animating would be restored stale when the fade ends.
		if NoFade[inst] or (Tracks[inst] and Tracks[inst][prop]) then return end
		local base = inst[prop]
		if base < 1 then table.insert(entries, { inst, prop, base }) end
	end
	local function visit(inst)
		if inst:IsA("GuiObject") then
			if inst ~= root and not inst.Visible then return end
			add(inst, "BackgroundTransparency")
			if TEXT_CLASSES[inst.ClassName] then add(inst, "TextTransparency") end
			if inst:IsA("ImageLabel") then add(inst, "ImageTransparency") end
		elseif inst:IsA("UIStroke") or inst.ClassName == "UIShadow" then
			add(inst, "Transparency")
		end
		for _, child in inst:GetChildren() do visit(child) end
	end
	visit(root)
	return entries
end

function Fader:_apply(alpha)
	local entries = self.Entries
	if not entries then return end
	for _, e in entries do
		e[1][e[2]] = 1 - (1 - e[3]) * alpha
	end
end

function Fader:Show(onDone, preset)
	if not self.Entries then
		self.Entries = captureFade(self.Root)
		self.Alpha = 0
		self:_apply(0)
	end
	self.Root.Visible = true
	animate(self, "Alpha", 1, preset or "Smooth", {
		Step = function(value) self:_apply(value) end,
		Done = function()
			self.Entries = nil
			if onDone then onDone() end
		end,
	})
end

function Fader:Hide(onDone, preset)
	if not self.Entries then
		self.Entries = captureFade(self.Root)
		self.Alpha = 1
	end
	animate(self, "Alpha", 0, preset or "Fast", {
		Step = function(value) self:_apply(value) end,
		Done = function()
			self.Root.Visible = false
			self:_apply(1)
			self.Entries = nil
			if onDone then onDone() end
		end,
	})
end

-------------------------------------------------------------------------------
-- Built-in procedural icons: drawn from frames on a 16x16 grid, so no decals have to be uploaded
-- { kind, x, y, w, h, radius, rotation }   kind: f = fill, h = hole, r = ring
-------------------------------------------------------------------------------

local Icons = {
	target = { { "f", 0.5, 0.5, 15, 15, FULL }, { "h", 3, 3, 10, 10, FULL }, { "f", 4.8, 4.8, 6.4, 6.4, FULL } },
	bullet = { { "f", 1, 4, 3, 8, 1 }, { "f", 5, 4, 6, 8, 1 }, { "f", 8.2, 5.2, 5.6, 5.6, 1, 45 } },
	smile = {
		{ "f", 1, 1, 14, 14, FULL }, { "h", 4.4, 5, 2.6, 2.6, FULL }, { "h", 9, 5, 2.6, 2.6, FULL },
		{ "h", 4.6, 9.8, 6.8, 2, FULL },
	},
	globe = {
		{ "f", 1, 1, 14, 14, FULL }, { "h", 3, 3.2, 4.4, 3, FULL, -20 }, { "h", 8.2, 8, 4.6, 3.8, FULL, 20 },
		{ "h", 9.8, 2.8, 2.6, 2, FULL }, { "h", 3.4, 9.6, 2.6, 2.6, FULL },
	},
	bomb = { { "f", 1, 4, 11, 11, FULL }, { "f", 9.2, 2.8, 4, 3, 0.5, 45 }, { "f", 12.8, 0.8, 2.4, 2.4, FULL } },
	file = {
		{ "f", 3, 1, 10, 14, 1.5 }, { "h", 10.6, -0.8, 4.2, 4.2, 0, 45 }, { "h", 5.5, 7.5, 5, 1.1, 0 },
		{ "h", 5.5, 10.3, 5, 1.1, 0 },
	},
	gear = {
		{ "f", 6.5, 0.8, 3, 14.4, 0.6, 0 }, { "f", 6.5, 0.8, 3, 14.4, 0.6, 45 }, { "f", 6.5, 0.8, 3, 14.4, 0.6, 90 },
		{ "f", 6.5, 0.8, 3, 14.4, 0.6, 135 }, { "f", 2.6, 2.6, 10.8, 10.8, FULL }, { "h", 5.6, 5.6, 4.8, 4.8, FULL },
	},
	robot = {
		{ "f", 7.2, 2, 1.6, 3.5, 0 }, { "f", 6.4, 0.5, 3.2, 3.2, FULL }, { "f", 2.2, 5, 11.6, 9.4, 2 },
		{ "f", 0.2, 8, 1.4, 4, 0.5 }, { "f", 14.4, 8, 1.4, 4, 0.5 }, { "h", 4.6, 7.6, 2.5, 2.5, FULL },
		{ "h", 8.9, 7.6, 2.5, 2.5, FULL }, { "h", 5.4, 11.4, 5.2, 1.1, 0 },
	},
	wrench = {
		{ "f", 5.6, 4.2, 3.8, 12.6, 1.4, 45 }, { "f", 8.8, 0.8, 6.6, 6.6, FULL },
		{ "h", 11.4, -1.2, 3.2, 5.8, 0, 45 },
	},
	cube = {
		{ "f", 4, 1.1, 8, 13.8, 0, 0 }, { "f", 4, 1.1, 8, 13.8, 0, 60 }, { "f", 4, 1.1, 8, 13.8, 0, 120 },
		{ "h", 7.5, 8, 1, 6.6, 0, 0 }, { "h", 4.6, 2.6, 1, 6.8, 0, 120 }, { "h", 10.4, 2.6, 1, 6.8, 0, 60 },
	},
	search = { { "r", 2, 2, 9, 9, FULL, 0, 1.7 }, { "f", 9.6, 11.2, 5.6, 2, FULL, 45 } },
	user = { { "f", 5, 1, 6, 6, FULL }, { "f", 2.5, 8.5, 11, 6.5, 3 } },
	key = {
		{ "f", 1, 8.5, 7, 7, FULL }, { "f", 6.2, 5, 9, 2.2, 0.6, -45 }, { "f", 11.2, 4.6, 3.4, 2, 0.4, 45 },
		{ "h", 3.1, 10.6, 2.8, 2.8, FULL },
	},
	grip = { { "f", 5.5, 11.3, 11, 1.5, FULL, -45 }, { "f", 10.2, 12.7, 5.6, 1.5, FULL, -45 } },
	check = { { "f", 2, 8.4, 6.2, 2, FULL, 45 }, { "f", 5.2, 6.8, 10, 2, FULL, -45 } },
	layout = { { "f", 0.5, 1, 15, 4.5, 1 }, { "f", 0.5, 6.5, 7, 8.5, 1 }, { "f", 8.5, 6.5, 7, 8.5, 1 } },
	reset = { { "r", 2.6, 2.6, 10.8, 10.8, FULL, 0, 1.8 }, { "h", 9.5, 0.5, 6, 5.5, 0 }, { "f", 9.2, 1.2, 4.6, 4.6, 0.5, 45 } },
	logo = (function()
		local parts = { { "f", 0.6, 0.6, 14.8, 14.8, FULL } }
		for arm = 0, 2 do
			for step = 0, 3 do
				local degrees = arm * 120 + step * 42
				local angle, radius = math.rad(degrees), 6.3 - step * 1.45
				local cx, cy = 8 + math.cos(angle) * radius, 8 + math.sin(angle) * radius
				table.insert(parts, { "h", cx - 2, cy - 0.6, 4, 1.2, FULL, degrees + 118 })
			end
		end
		table.insert(parts, { "h", 7, 7, 2, 2, FULL })
		return parts
	end)(),
}

-------------------------------------------------------------------------------
-- Lucide icons: any icon name from https://lucide.dev/icons can be passed to
-- makeIcon / Icon fields, e.g. Icon = "house" or Icon = "lucide:house". Names are
-- looked up case-insensitively; legacy names such as "home" or "trash-2" are aliased.
-- Two 1000x1000 spritesheets hold 24px cells on a 25px grid. Each entry packs
--   (sheet - 1) * 1600 + column * 40 + row (column = x / 25, row = y / 25).
-- Lucide icons are ISC licensed (https://lucide.dev/license).
-------------------------------------------------------------------------------

local LucideSheets = {
	"rbxassetid://136111683851629",
	"rbxassetid://135883070486325",
}

local LucideAliases = {
	["activity-square"] = "square-activity",
	["alert-circle"] = "circle-alert",
	["alert-octagon"] = "octagon-alert",
	["alert-triangle"] = "triangle-alert",
	["area-chart"] = "chart-area",
	["arrow-down-circle"] = "circle-arrow-down",
	["arrow-down-square"] = "square-arrow-down",
	["arrow-left-circle"] = "circle-arrow-left",
	["arrow-left-square"] = "square-arrow-left",
	["arrow-right-circle"] = "circle-arrow-right",
	["arrow-right-square"] = "square-arrow-right",
	["arrow-up-circle"] = "circle-arrow-up",
	["arrow-up-square"] = "square-arrow-up",
	["bar-chart"] = "chart-bar",
	["bar-chart-big"] = "chart-bar-big",
	["candlestick-chart"] = "chart-candlestick",
	["check-circle"] = "circle-check",
	["check-circle-2"] = "circle-check",
	["check-square"] = "square-check",
	["check-square-2"] = "square-check",
	edit = "pencil",
	["edit-2"] = "pencil",
	filter = "funnel",
	["filter-x"] = "funnel-x",
	["gantt-chart"] = "chart-gantt",
	["help-circle"] = "circle-question-mark",
	home = "house",
	["line-chart"] = "chart-line",
	["minus-square"] = "square-minus",
	["more-horizontal"] = "ellipsis",
	["more-vertical"] = "ellipsis-vertical",
	["pie-chart"] = "chart-pie",
	["plus-square"] = "square-plus",
	["scatter-chart"] = "chart-scatter",
	sliders = "sliders-horizontal",
	["trash-2"] = "trash",
	unlock = "lock-open",
	["user-circle"] = "circle-user",
	["user-circle-2"] = "circle-user-round",
	["x-circle"] = "circle-x",
	["x-square"] = "square-x"
}

local LucideIcons = {
	["a-arrow-down"] = 0, ["a-arrow-up"] = 40, accessibility = 80, activity = 41,
	ad = 2, airplay = 81, ["air-vent"] = 120, ["a-large-small"] = 1,
	["alarm-clock"] = 82, ["alarm-clock-check"] = 42, ["alarm-clock-minus"] = 3, ["alarm-clock-off"] = 160,
	["alarm-clock-plus"] = 121, ["alarm-smoke"] = 43, ["align-center-horizontal"] = 4, ["align-center-vertical"] = 200,
	["align-end-horizontal"] = 161, ["align-end-vertical"] = 122, ["align-horizontal-distribute-center"] = 83, ["align-horizontal-distribute-end"] = 44,
	["align-horizontal-distribute-start"] = 5, ["align-horizontal-justify-center"] = 240, ["align-horizontal-justify-end"] = 201, ["align-horizontal-justify-start"] = 162,
	["align-horizontal-space-around"] = 123, ["align-horizontal-space-between"] = 84, ["align-start-horizontal"] = 45, ["align-start-vertical"] = 6,
	["align-vertical-distribute-center"] = 280, ["align-vertical-distribute-end"] = 241, ["align-vertical-distribute-start"] = 202, ["align-vertical-justify-center"] = 163,
	["align-vertical-justify-end"] = 124, ["align-vertical-justify-start"] = 85, ["align-vertical-space-around"] = 46, ["align-vertical-space-between"] = 7,
	ambulance = 320, ampersand = 281, ampersands = 242, amphora = 203,
	anchor = 164, angle = 125, antenna = 86, anvil = 47,
	aperture = 8, apple = 282, ["app-window"] = 321, ["app-window-mac"] = 360,
	archive = 165, ["archive-restore"] = 243, ["archive-x"] = 204, armchair = 126,
	["armenian-dram"] = 87, ["arrow-big-down"] = 9, ["arrow-big-down-dash"] = 48, ["arrow-big-left"] = 361,
	["arrow-big-left-dash"] = 400, ["arrow-big-right"] = 283, ["arrow-big-right-dash"] = 322, ["arrow-big-up"] = 205,
	["arrow-big-up-dash"] = 244, ["arrow-down"] = 167, ["arrow-down-0-1"] = 166, ["arrow-down-1-0"] = 127,
	["arrow-down-a-z"] = 88, ["arrow-down-from-line"] = 49, ["arrow-down-left"] = 10, ["arrow-down-narrow-wide"] = 440,
	["arrow-down-right"] = 401, ["arrow-down-to-dot"] = 362, ["arrow-down-to-line"] = 323, ["arrow-down-up"] = 284,
	["arrow-down-wide-narrow"] = 245, ["arrow-down-z-a"] = 206, ["arrow-left"] = 11, ["arrow-left-from-line"] = 128,
	["arrow-left-right"] = 89, ["arrow-left-to-line"] = 50, ["arrow-right"] = 363, ["arrow-right-from-line"] = 480,
	["arrow-right-left"] = 441, ["arrow-right-to-line"] = 402, ["arrows-up-from-line"] = 364, ["arrow-up"] = 403,
	["arrow-up-0-1"] = 324, ["arrow-up-1-0"] = 285, ["arrow-up-a-z"] = 246, ["arrow-up-down"] = 207,
	["arrow-up-from-dot"] = 168, ["arrow-up-from-line"] = 129, ["arrow-up-left"] = 90, ["arrow-up-narrow-wide"] = 51,
	["arrow-up-right"] = 12, ["arrow-up-to-line"] = 520, ["arrow-up-wide-narrow"] = 481, ["arrow-up-z-a"] = 442,
	asterisk = 325, astroid = 286, atom = 208, ["at-sign"] = 247,
	["audio-lines"] = 91, ["audio-lines-off"] = 169, ["audio-lines-x"] = 130, ["audio-waveform"] = 52,
	award = 13, axe = 560, ["axis-3d"] = 521, baby = 482,
	backpack = 443, badge = 366, ["badge-alert"] = 404, ["badge-cent"] = 365,
	["badge-check"] = 326, ["badge-dollar-sign"] = 287, ["badge-euro"] = 248, ["badge-indian-rupee"] = 209,
	["badge-info"] = 170, ["badge-japanese-yen"] = 131, ["badge-minus"] = 92, ["badge-percent"] = 53,
	["badge-plus"] = 14, ["badge-pound-sterling"] = 600, ["badge-question-mark"] = 561, ["badge-russian-ruble"] = 522,
	["badge-swiss-franc"] = 483, ["badge-turkish-lira"] = 444, ["badge-x"] = 405, ["baggage-claim"] = 327,
	balloon = 288, ban = 249, banana = 210, bandage = 171,
	["bangladeshi-taka"] = 132, banknote = 601, ["banknote-arrow-down"] = 93, ["banknote-arrow-up"] = 54,
	["banknote-check"] = 15, ["banknote-x"] = 640, barcode = 562, barrel = 523,
	baseline = 484, bath = 445, battery = 172, ["battery-charging"] = 406,
	["battery-full"] = 367, ["battery-low"] = 328, ["battery-medium"] = 289, ["battery-plus"] = 250,
	["battery-warning"] = 211, beaker = 133, bean = 55, ["bean-off"] = 94,
	bed = 641, ["bed-double"] = 16, ["bed-single"] = 680, beef = 563,
	["beef-off"] = 602, beer = 485, ["beer-off"] = 524, bell = 173,
	["bell-check"] = 446, ["bell-dot"] = 407, ["bell-electric"] = 368, ["bell-minus"] = 329,
	["bell-off"] = 290, ["bell-plus"] = 251, ["bell-ring"] = 212, ["between-horizontal-end"] = 134,
	["between-horizontal-start"] = 95, ["between-vertical-end"] = 56, ["between-vertical-start"] = 17, ["biceps-flexed"] = 720,
	bike = 681, binary = 642, binoculars = 603, biohazard = 564,
	bird = 525, birdhouse = 486, bitcoin = 447, blend = 408,
	blender = 369, blinds = 330, blocks = 291, bluetooth = 135,
	["bluetooth-connected"] = 252, ["bluetooth-off"] = 213, ["bluetooth-searching"] = 174, bold = 96,
	bolt = 57, bomb = 18, bone = 721, ["bone-fracture"] = 760,
	book = 527, ["book-a"] = 682, ["book-alert"] = 643, ["book-audio"] = 604,
	["book-bookmark"] = 565, ["book-check"] = 526, ["book-copy"] = 487, ["book-dashed"] = 448,
	["book-down"] = 409, ["book-headphones"] = 370, ["book-heart"] = 331, ["book-image"] = 292,
	["book-key"] = 253, ["book-lock"] = 214, bookmark = 293, ["bookmark-check"] = 488,
	["bookmark-minus"] = 449, ["bookmark-off"] = 410, ["bookmark-plus"] = 371, ["bookmark-x"] = 332,
	["book-minus"] = 175, ["book-open"] = 58, ["book-open-check"] = 136, ["book-open-text"] = 97,
	["book-plus"] = 19, ["book-search"] = 800, ["book-text"] = 761, ["book-type"] = 722,
	["book-up"] = 644, ["book-up-2"] = 683, ["book-user"] = 605, ["book-x"] = 566,
	["boom-box"] = 254, bot = 137, ["bot-message-square"] = 215, ["bot-off"] = 176,
	["bottle-wine"] = 98, ["bow-arrow"] = 59, box = 20, boxes = 840,
	braces = 801, brackets = 762, brain = 645, ["brain-circuit"] = 723,
	["brain-cog"] = 684, ["brick-wall"] = 528, ["brick-wall-fire"] = 606, ["brick-wall-shield"] = 567,
	bridge = 489, briefcase = 294, ["briefcase-business"] = 450, ["briefcase-conveyor-belt"] = 411,
	["briefcase-medical"] = 372, ["briefcase-plus"] = 333, ["bring-to-front"] = 255, broccoli = 216,
	broom = 138, ["broom-sparkles"] = 177, brush = 60, ["brush-cleaning"] = 99,
	bubbles = 21, bug = 802, ["bug-off"] = 880, ["bug-play"] = 841,
	building = 685, ["building-complex"] = 724, ["building-complex-plus"] = 763, bus = 607,
	["bus-front"] = 646, cable = 529, ["cable-car"] = 568, cake = 451,
	["cake-slice"] = 490, calculator = 412, calendar = 491, ["calendar-1"] = 373,
	["calendar-arrow-down"] = 334, ["calendar-arrow-up"] = 295, ["calendar-check"] = 217, ["calendar-check-2"] = 256,
	["calendar-chevrons-right"] = 178, ["calendar-clock"] = 139, ["calendar-cog"] = 100, ["calendar-days"] = 61,
	["calendar-fold"] = 22, ["calendar-heart"] = 920, ["calendar-minus"] = 842, ["calendar-minus-2"] = 881,
	["calendar-off"] = 803, ["calendar-plus"] = 725, ["calendar-plus-2"] = 764, ["calendar-range"] = 686,
	calendars = 452, ["calendar-search"] = 647, ["calendar-sync"] = 608, ["calendar-x"] = 530,
	["calendar-x-2"] = 569, camera = 374, ["camera-off"] = 413, can = 296,
	candy = 179, ["candy-cane"] = 257, ["candy-off"] = 218, cannabis = 101,
	["cannabis-off"] = 140, ["can-soda"] = 335, captions = 23, ["captions-off"] = 62,
	car = 843, caravan = 804, ["car-battery"] = 960, ["card-sim"] = 765,
	["car-front"] = 921, carrot = 726, ["car-taxi-front"] = 882, carton = 648,
	["carton-off"] = 687, ["case-lower"] = 609, ["case-sensitive"] = 570, ["case-upper"] = 531,
	["cassette-tape"] = 492, cast = 453, castle = 414, cat = 375,
	cctv = 297, ["cctv-off"] = 336, ["chart-area"] = 258, ["chart-bar"] = 63,
	["chart-bar-big"] = 219, ["chart-bar-decreasing"] = 180, ["chart-bar-increasing"] = 141, ["chart-bar-stacked"] = 102,
	["chart-candlestick"] = 24, ["chart-column"] = 844, ["chart-column-big"] = 1000, ["chart-column-decreasing"] = 961,
	["chart-column-increasing"] = 922, ["chart-column-stacked"] = 883, ["chart-gantt"] = 805, ["chart-line"] = 766,
	["chart-network"] = 727, ["chart-no-axes-column"] = 610, ["chart-no-axes-column-decreasing"] = 688, ["chart-no-axes-column-increasing"] = 649,
	["chart-no-axes-combined"] = 571, ["chart-no-axes-gantt"] = 532, ["chart-pie"] = 493, ["chart-scatter"] = 454,
	["chart-spline"] = 415, check = 298, ["check-check"] = 376, ["check-line"] = 337,
	["chef-hat"] = 259, cherry = 220, ["chess-bishop"] = 181, ["chess-king"] = 142,
	["chess-knight"] = 103, ["chess-pawn"] = 64, ["chess-queen"] = 25, ["chess-rook"] = 1040,
	["chevron-down"] = 1001, ["chevron-first"] = 962, ["chevron-last"] = 923, ["chevron-left"] = 884,
	["chevron-right"] = 845, ["chevrons-down"] = 728, ["chevrons-down-up"] = 767, ["chevrons-left"] = 611,
	["chevrons-left-right"] = 650, ["chevrons-left-right-ellipsis"] = 689, ["chevrons-right"] = 533, ["chevrons-right-left"] = 572,
	["chevrons-up"] = 455, ["chevrons-up-down"] = 494, ["chevron-up"] = 806, church = 416,
	cigarette = 338, ["cigarette-off"] = 377, circle = 691, ["circle-alert"] = 299,
	["circle-arrow-down"] = 260, ["circle-arrow-left"] = 221, ["circle-arrow-out-down-left"] = 182, ["circle-arrow-out-down-right"] = 143,
	["circle-arrow-out-up-left"] = 104, ["circle-arrow-out-up-right"] = 65, ["circle-arrow-right"] = 26, ["circle-arrow-up"] = 1080,
	["circle-check"] = 1002, ["circle-check-big"] = 1041, ["circle-chevron-down"] = 963, ["circle-chevron-left"] = 924,
	["circle-chevron-right"] = 885, ["circle-chevron-up"] = 846, ["circle-dashed"] = 768, ["circle-dashed-check"] = 807,
	["circle-divide"] = 729, ["circle-dollar-sign"] = 690, ["circle-dot"] = 612, ["circle-dot-dashed"] = 651,
	["circle-ellipsis"] = 573, ["circle-equal"] = 534, ["circle-euro"] = 495, ["circle-fading-arrow-up"] = 456,
	["circle-fading-plus"] = 417, ["circle-gauge"] = 378, ["circle-minus"] = 339, ["circle-off"] = 300,
	["circle-parking"] = 222, ["circle-parking-off"] = 261, ["circle-pause"] = 183, ["circle-percent"] = 144,
	["circle-pile"] = 105, ["circle-play"] = 66, ["circle-plus"] = 27, ["circle-pound-sterling"] = 1120,
	["circle-power"] = 1081, ["circle-question-mark"] = 1042, ["circle-slash"] = 964, ["circle-slash-2"] = 1003,
	["circle-small"] = 925, ["circle-star"] = 886, ["circle-stop"] = 847, ["circle-user"] = 769,
	["circle-user-round"] = 808, ["circle-x"] = 730, ["circuit-board"] = 652, citrus = 613,
	clapperboard = 574, ["clef-alto"] = 535, ["clef-bass"] = 496, ["clef-treble"] = 457,
	clipboard = 1160, ["clipboard-check"] = 418, ["clipboard-clock"] = 379, ["clipboard-copy"] = 340,
	["clipboard-list"] = 301, ["clipboard-minus"] = 262, ["clipboard-paste"] = 223, ["clipboard-pen"] = 145,
	["clipboard-pen-line"] = 184, ["clipboard-plus"] = 106, ["clipboard-type"] = 67, ["clipboard-x"] = 28,
	clock = 341, ["clock-1"] = 1121, ["clock-10"] = 1082, ["clock-11"] = 1043,
	["clock-12"] = 1004, ["clock-2"] = 965, ["clock-3"] = 926, ["clock-4"] = 887,
	["clock-5"] = 848, ["clock-6"] = 809, ["clock-7"] = 770, ["clock-8"] = 731,
	["clock-9"] = 692, ["clock-alert"] = 653, ["clock-arrow-down"] = 614, ["clock-arrow-left"] = 575,
	["clock-arrow-right"] = 536, ["clock-arrow-up"] = 497, ["clock-check"] = 458, ["clock-fading"] = 419,
	["clock-plus"] = 380, ["closed-caption"] = 302, cloud = 732, ["cloud-alert"] = 263,
	["cloud-backup"] = 224, ["cloud-check"] = 185, ["cloud-cog"] = 146, ["cloud-download"] = 107,
	["cloud-drizzle"] = 68, ["cloud-fog"] = 29, ["cloud-hail"] = 1200, ["cloud-lightning"] = 1161,
	["cloud-moon"] = 1083, ["cloud-moon-rain"] = 1122, ["cloud-off"] = 1044, ["cloud-rain"] = 966,
	["cloud-rain-wind"] = 1005, ["cloud-snow"] = 927, ["cloud-sun"] = 849, ["cloud-sun-rain"] = 888,
	["cloud-sync"] = 810, ["cloud-upload"] = 771, cloudy = 693, clover = 654,
	club = 615, code = 537, ["code-xml"] = 576, coffee = 498,
	cog = 459, coins = 420, ["columns-2"] = 381, ["columns-3"] = 303,
	["columns-3-cog"] = 342, ["columns-4"] = 264, combine = 225, command = 186,
	compass = 147, component = 108, computer = 69, ["concierge-bell"] = 30,
	cone = 1240, construction = 1201, contact = 1123, ["contact-round"] = 1162,
	container = 1084, contrast = 1045, cookie = 1006, ["cooking-pot"] = 967,
	copy = 733, ["copy-check"] = 928, copyleft = 694, ["copy-minus"] = 889,
	["copy-plus"] = 850, copyright = 655, ["copy-slash"] = 811, ["copy-x"] = 772,
	["corner-down-left"] = 616, ["corner-down-right"] = 577, ["corner-left-down"] = 538, ["corner-left-up"] = 499,
	["corner-right-down"] = 460, ["corner-right-up"] = 421, ["corner-up-left"] = 382, ["corner-up-right"] = 343,
	cpu = 304, ["creative-commons"] = 265, ["credit-card"] = 31, ["credit-card-check"] = 226,
	["credit-card-minus"] = 187, ["credit-card-plus"] = 148, ["credit-card-reader"] = 109, ["credit-card-x"] = 70,
	croissant = 1280, crop = 1241, cross = 1202, crosshair = 1163,
	crown = 1124, cuboid = 1085, cupcake = 1007, ["cup-soda"] = 1046,
	currency = 968, cylinder = 929, dam = 890, database = 500,
	["database-arrow-down"] = 851, ["database-arrow-up"] = 812, ["database-backup"] = 773, ["database-check"] = 734,
	["database-minus"] = 695, ["database-plus"] = 656, ["database-search"] = 617, ["database-x"] = 578,
	["database-zap"] = 539, ["decimals-arrow-left"] = 461, ["decimals-arrow-right"] = 422, delete = 383,
	dessert = 344, diameter = 305, diamond = 149, ["diamond-minus"] = 266,
	["diamond-percent"] = 227, ["diamond-plus"] = 188, ["dice-1"] = 110, ["dice-2"] = 71,
	["dice-3"] = 32, ["dice-4"] = 1320, ["dice-5"] = 1281, ["dice-6"] = 1242,
	dices = 1203, diff = 1164, disc = 1008, ["disc-2"] = 1125,
	["disc-3"] = 1086, ["disc-album"] = 1047, divide = 969, dna = 891,
	["dna-off"] = 930, dock = 852, dog = 813, ["dollar-sign"] = 774,
	dome = 735, donut = 696, ["door-closed"] = 540, ["door-closed-cog"] = 657,
	["door-closed-locked"] = 618, ["door-closed-package"] = 579, ["door-open"] = 501, ["door-stairwell"] = 462,
	dot = 423, download = 384, ["drafting-compass"] = 345, drama = 306,
	drill = 267, drone = 228, droplet = 150, ["droplet-off"] = 189,
	droplets = 111, drum = 72, drumstick = 33, dumbbell = 1360,
	ear = 1282, ["ear-off"] = 1321, earth = 1204, ["earth-lock"] = 1243,
	eclipse = 1165, egg = 1048, ["egg-fried"] = 1126, ["egg-off"] = 1087,
	eject = 1009, ellipse = 970, ellipsis = 892, ["ellipsis-vertical"] = 931,
	engine = 853, equal = 697, ["equal-approximately"] = 775, ["equal-approximately-not"] = 814,
	["equal-not"] = 736, eraser = 658, ["ethernet-port"] = 619, euro = 580,
	["ev-charger"] = 541, expand = 502, ["external-link"] = 463, eye = 307,
	["eye-closed"] = 424, ["eye-dashed"] = 385, ["eye-off"] = 346, ["face-angry"] = 268,
	["face-expressionless"] = 229, ["face-grinning"] = 190, ["face-neutral"] = 151, ["face-slightly-frowning"] = 112,
	["face-slightly-smiling"] = 34, ["face-slightly-smiling-plus"] = 73, factory = 1400, fan = 1361,
	["fast-forward"] = 1322, faucet = 1283, feather = 1244, fence = 1205,
	["ferris-wheel"] = 1166, file = 465, ["file-archive"] = 1127, ["file-axis-3d"] = 1088,
	["file-badge"] = 1049, ["file-box"] = 1010, ["file-braces"] = 932, ["file-braces-corner"] = 971,
	["file-chart-column"] = 854, ["file-chart-column-increasing"] = 893, ["file-chart-line"] = 815, ["file-chart-pie"] = 776,
	["file-check"] = 698, ["file-check-corner"] = 737, ["file-clock"] = 659, ["file-code"] = 581,
	["file-code-corner"] = 620, ["file-cog"] = 542, ["file-diff"] = 503, ["file-digit"] = 464,
	["file-down"] = 425, ["file-exclamation-point"] = 386, ["file-headphone"] = 347, ["file-heart"] = 308,
	["file-image"] = 269, ["file-input"] = 230, ["file-key"] = 191, ["file-lock"] = 152,
	["file-minus"] = 74, ["file-minus-corner"] = 113, ["file-music"] = 35, ["file-output"] = 1440,
	["file-pen"] = 1362, ["file-pen-line"] = 1401, ["file-play"] = 1323, ["file-plus"] = 1245,
	["file-plus-corner"] = 1284, ["file-question-mark"] = 1206, files = 426, ["file-scan"] = 1167,
	["file-search"] = 1089, ["file-search-corner"] = 1128, ["file-signal"] = 1050, ["file-sliders"] = 1011,
	["file-spreadsheet"] = 972, ["file-stack"] = 933, ["file-symlink"] = 894, ["file-terminal"] = 855,
	["file-text"] = 816, ["file-type"] = 738, ["file-type-corner"] = 777, ["file-up"] = 699,
	["file-user"] = 660, ["file-video-camera"] = 621, ["file-volume"] = 582, ["file-x"] = 504,
	["file-x-corner"] = 543, film = 387, ["fingerprint-pattern"] = 348, ["fire-extinguisher"] = 309,
	fish = 192, ["fishing-hook"] = 153, ["fishing-rod"] = 114, ["fish-off"] = 270,
	["fish-symbol"] = 231, flag = 1441, ["flag-off"] = 75, ["flag-triangle-left"] = 36,
	["flag-triangle-right"] = 1480, flame = 1363, ["flame-kindling"] = 1402, flashlight = 1285,
	["flashlight-off"] = 1324, ["flask-conical"] = 1207, ["flask-conical-off"] = 1246, ["flask-round"] = 1168,
	flower = 1090, ["flower-2"] = 1129, focus = 1051, folder = 1286,
	["folder-archive"] = 934, ["folder-bookmark"] = 895, ["folder-check"] = 856, ["folder-clock"] = 817,
	["folder-closed"] = 778, ["folder-code"] = 739, ["folder-cog"] = 700, ["folder-dot"] = 661,
	["folder-down"] = 622, ["folder-git"] = 544, ["folder-git-2"] = 583, ["folder-heart"] = 505,
	["folder-input"] = 466, ["folder-kanban"] = 427, ["folder-key"] = 388, ["folder-lock"] = 349,
	["folder-minus"] = 310, ["folder-open"] = 232, ["folder-open-dot"] = 271, ["folder-output"] = 193,
	["folder-pen"] = 154, ["folder-plus"] = 115, ["folder-root"] = 76, folders = 1247,
	["folder-search"] = 1520, ["folder-search-2"] = 37, ["folder-symlink"] = 1481, ["folder-sync"] = 1442,
	["folder-tree"] = 1403, ["folder-up"] = 1364, ["folder-x"] = 1325, ["fold-horizontal"] = 1012,
	["fold-vertical"] = 973, footprints = 1208, forklift = 1169, form = 1130,
	forward = 1091, frame = 1052, fuel = 1013, fullscreen = 974,
	funnel = 857, ["funnel-plus"] = 935, ["funnel-x"] = 896, galaxy = 818,
	["gallery-horizontal"] = 740, ["gallery-horizontal-end"] = 779, ["gallery-thumbnails"] = 701, ["gallery-vertical"] = 623,
	["gallery-vertical-end"] = 662, gamepad = 506, ["gamepad-2"] = 584, ["gamepad-directional"] = 545,
	["gap-horizontal"] = 467, ["gap-vertical"] = 428, gauge = 389, gavel = 350,
	gem = 311, ["georgian-lari"] = 272, germ = 194, ["germ-off"] = 233,
	ghost = 155, gift = 116, ["git-branch"] = 1560, ["git-branch-minus"] = 77,
	["git-branch-plus"] = 38, ["git-commit-horizontal"] = 1521, ["git-commit-vertical"] = 1482, ["git-compare"] = 1404,
	["git-compare-arrows"] = 1443, ["git-fork"] = 1365, ["git-graph"] = 1326, ["git-merge"] = 1248,
	["git-merge-conflict"] = 1287, ["git-pull-request"] = 1014, ["git-pull-request-arrow"] = 1209, ["git-pull-request-closed"] = 1170,
	["git-pull-request-create"] = 1092, ["git-pull-request-create-arrow"] = 1131, ["git-pull-request-draft"] = 1053, glasses = 936,
	["glass-water"] = 975, globe = 702, ["globe-check"] = 897, ["globe-code"] = 858,
	["globe-lock"] = 819, ["globe-off"] = 780, ["globe-x"] = 741, goal = 663,
	gpu = 624, ["graduation-cap"] = 585, grape = 546, ["grid-2x2"] = 390,
	["grid-2x2-check"] = 507, ["grid-2x2-plus"] = 468, ["grid-2x2-x"] = 429, ["grid-3x2"] = 351,
	["grid-3x3"] = 312, grip = 195, ["grip-horizontal"] = 273, ["grip-vertical"] = 234,
	group = 156, guitar = 117, ham = 78, hamburger = 39,
	hammer = 1561, hand = 1249, handbag = 1210, ["hand-coins"] = 1522,
	["hand-fist"] = 1483, ["hand-grab"] = 1444, ["hand-heart"] = 1405, ["hand-helping"] = 1366,
	["hand-metal"] = 1327, ["hand-platter"] = 1288, handshake = 1171, ["hard-drive"] = 1054,
	["hard-drive-download"] = 1132, ["hard-drive-upload"] = 1093, ["hard-hat"] = 1015, hash = 976,
	["hat-glasses"] = 937, haze = 898, hd = 859, ["hdmi-port"] = 820,
	heading = 547, ["heading-1"] = 781, ["heading-2"] = 742, ["heading-3"] = 703,
	["heading-4"] = 664, ["heading-5"] = 625, ["heading-6"] = 586, ["headphone-off"] = 508,
	headphones = 469, headset = 430, heart = 118, ["heart-crack"] = 391,
	["heart-handshake"] = 352, ["heart-minus"] = 313, ["heart-off"] = 274, ["heart-plus"] = 235,
	["heart-pulse"] = 196, ["heart-x"] = 157, heater = 79, helicopter = 1562,
	hexagon = 1523, highlighter = 1484, hop = 1406, ["hop-off"] = 1445,
	hospital = 1367, hotel = 1328, hourglass = 1250, ["hourglass-cog"] = 1289,
	house = 1016, ["house-cog"] = 1211, ["house-heart"] = 1172, ["house-plug"] = 1133,
	["house-plus"] = 1094, houses = 977, ["house-wifi"] = 1055, ["ice-cream-bowl"] = 938,
	["ice-cream-cone"] = 899, ["id-card"] = 821, ["id-card-lanyard"] = 860, image = 509,
	["image-down"] = 782, ["image-minus"] = 743, ["image-off"] = 704, ["image-play"] = 665,
	["image-plus"] = 626, images = 470, ["image-up"] = 587, ["image-upscale"] = 548,
	import = 431, inbox = 392, ["indian-rupee"] = 353, infinity = 314,
	info = 275, ["inspection-panel"] = 236, italic = 197, ["iteration-ccw"] = 158,
	["iteration-cw"] = 119, ["iv-bag"] = 1563, ["japanese-yen"] = 1524, joystick = 1485,
	kanban = 1446, kayak = 1407, ["kazakh-tenge"] = 1368, key = 1251,
	keyboard = 1134, ["keyboard-music"] = 1212, ["keyboard-off"] = 1173, ["key-round"] = 1329,
	["key-square"] = 1290, lambda = 1095, lamp = 861, ["lamp-ceiling"] = 1056,
	["lamp-desk"] = 1017, ["lamp-floor"] = 978, ["lamp-wall-down"] = 939, ["lamp-wall-up"] = 900,
	landmark = 783, ["land-plot"] = 822, languages = 744, laptop = 627,
	["laptop-minimal"] = 666, ["laptop-minimal-check"] = 705, lasso = 549, ["lasso-select"] = 588,
	["layer-arrow-down"] = 510, ["layer-arrow-up"] = 471, layers = 237, ["layers-2"] = 432,
	["layers-arrow-down"] = 393, ["layers-arrow-up"] = 354, ["layers-minus"] = 315, ["layers-plus"] = 276,
	["layout-arrow-down"] = 198, ["layout-arrow-right"] = 159, ["layout-dashboard"] = 1564, ["layout-freeform"] = 1525,
	["layout-grid"] = 1447, ["layout-grid-circles"] = 1486, ["layout-list"] = 1408, ["layout-panel-left"] = 1369,
	["layout-panel-top"] = 1330, ["layout-template"] = 1291, leaf = 1252, ["leafy-green"] = 1213,
	lectern = 1174, ["lens-concave"] = 1135, ["lens-convex"] = 1096, letters = 1057,
	library = 979, ["library-big"] = 1018, ["life-buoy"] = 940, ligature = 901,
	lightbulb = 823, ["lightbulb-off"] = 862, lighthouse = 784, ["line-dot-bottom-vertical"] = 745,
	["line-dot-left-horizontal"] = 706, ["line-dot-right-horizontal"] = 667, ["line-dot-top-vertical"] = 628, ["line-squiggle"] = 589,
	["line-style"] = 550, link = 433, ["link-2"] = 472, ["link-2-off"] = 511,
	list = 902, ["list-check"] = 394, ["list-checks"] = 355, ["list-chevrons-down-up"] = 316,
	["list-chevrons-up-down"] = 277, ["list-clock"] = 238, ["list-collapse"] = 199, ["list-end"] = 1565,
	["list-filter"] = 1487, ["list-filter-plus"] = 1526, ["list-indent-decrease"] = 1448, ["list-indent-increase"] = 1409,
	["list-minus"] = 1370, ["list-music"] = 1331, ["list-ordered"] = 1292, ["list-plus"] = 1253,
	["list-restart"] = 1214, ["list-sort-ascending"] = 1175, ["list-sort-descending"] = 1136, ["list-start"] = 1097,
	["list-todo"] = 1058, ["list-tree"] = 1019, ["list-video"] = 980, ["list-x"] = 941,
	loader = 785, ["loader-circle"] = 863, ["loader-pinwheel"] = 824, locate = 668,
	["locate-fixed"] = 746, ["locate-off"] = 707, lock = 512, ["lock-keyhole"] = 590,
	["lock-keyhole-open"] = 629, ["lock-open"] = 551, ["log-in"] = 473, ["log-out"] = 434,
	logs = 395, lollipop = 356, luggage = 317, magnet = 278,
	mail = 1176, ["mail-badge"] = 239, mailbox = 1137, ["mail-check"] = 1566,
	["mail-clock"] = 1527, ["mail-minus"] = 1488, ["mail-open"] = 1449, ["mail-pen"] = 1410,
	["mail-plus"] = 1371, ["mail-question-mark"] = 1332, mails = 1098, ["mail-search"] = 1293,
	["mail-warning"] = 1254, ["mail-x"] = 1215, map = 435, ["map-minus"] = 1059,
	["map-pin"] = 552, ["map-pin-check"] = 981, ["map-pin-check-inside"] = 1020, ["map-pin-house"] = 942,
	["map-pin-minus"] = 864, ["map-pin-minus-inside"] = 903, ["map-pinned"] = 513, ["map-pin-off"] = 825,
	["map-pin-pen"] = 786, ["map-pin-plus"] = 708, ["map-pin-plus-inside"] = 747, ["map-pin-search"] = 669,
	["map-pin-x"] = 591, ["map-pin-x-inside"] = 630, ["map-plus"] = 474, mars = 357,
	["mars-stroke"] = 396, martini = 318, maximize = 1567, ["maximize-2"] = 279,
	medal = 1528, megaphone = 1450, ["megaphone-off"] = 1489, ["memory-stick"] = 1411,
	menu = 1372, merge = 1333, ["message-circle"] = 826, ["message-circle-check"] = 1294,
	["message-circle-code"] = 1255, ["message-circle-dashed"] = 1177, ["message-circle-dashed-check"] = 1216, ["message-circle-heart"] = 1138,
	["message-circle-more"] = 1099, ["message-circle-off"] = 1060, ["message-circle-plus"] = 1021, ["message-circle-question-mark"] = 982,
	["message-circle-reply"] = 943, ["message-circle-warning"] = 904, ["message-circle-x"] = 865, ["messages-circle"] = 1412,
	["message-square"] = 1451, ["message-square-check"] = 787, ["message-square-code"] = 748, ["message-square-dashed"] = 709,
	["message-square-diff"] = 670, ["message-square-dot"] = 631, ["message-square-heart"] = 592, ["message-square-lock"] = 553,
	["message-square-more"] = 514, ["message-square-off"] = 475, ["message-square-plus"] = 436, ["message-square-quote"] = 397,
	["message-square-reply"] = 358, ["message-square-share"] = 319, ["message-square-text"] = 1568, ["message-square-warning"] = 1529,
	["message-square-x"] = 1490, ["messages-square"] = 1373, metronome = 1334, mic = 1139,
	["mic-audio-lines"] = 1295, ["mic-off"] = 1256, microchip = 1100, microscope = 1061,
	microwave = 1022, ["mic-signal"] = 1217, ["mic-vocal"] = 1178, ["midi-port"] = 983,
	milestone = 944, milk = 866, ["milk-off"] = 905, minimize = 788,
	["minimize-2"] = 827, minus = 749, ["mirror-rectangular"] = 710, ["mirror-round"] = 671,
	monitor = 1335, ["monitor-check"] = 632, ["monitor-cloud"] = 593, ["monitor-cog"] = 554,
	["monitor-dot"] = 515, ["monitor-down"] = 476, ["monitor-off"] = 437, ["monitor-pause"] = 398,
	["monitor-pc"] = 359, ["monitor-play"] = 1569, ["monitor-smartphone"] = 1530, ["monitor-speaker"] = 1491,
	["monitor-stop"] = 1452, ["monitor-up"] = 1413, ["monitor-x"] = 1374, moon = 1257,
	["moon-star"] = 1296, mop = 1179, ["mop-sparkles"] = 1218, mosque = 1140,
	motorbike = 1101, mountain = 1023, ["mountain-snow"] = 1062, mouse = 672,
	["mouse-left"] = 984, ["mouse-off"] = 945, ["mouse-pointer"] = 750, ["mouse-pointer-2"] = 867,
	["mouse-pointer-2-off"] = 906, ["mouse-pointer-ban"] = 828, ["mouse-pointer-click"] = 789, ["mouse-right"] = 711,
	mouth = 594, ["mouth-off"] = 633, move = 1258, ["move-3d"] = 555,
	["move-diagonal"] = 477, ["move-diagonal-2"] = 516, ["move-down"] = 1570, ["move-down-left"] = 438,
	["move-down-right"] = 399, ["move-horizontal"] = 1531, ["move-left"] = 1492, ["move-right"] = 1453,
	["move-up"] = 1336, ["move-up-left"] = 1414, ["move-up-right"] = 1375, ["move-vertical"] = 1297,
	music = 1102, ["music-2"] = 1219, ["music-3"] = 1180, ["music-4"] = 1141,
	navigation = 946, ["navigation-2"] = 1024, ["navigation-2-off"] = 1063, ["navigation-off"] = 985,
	["nepali-rupee"] = 907, network = 868, newspaper = 829, nfc = 790,
	["non-binary"] = 751, notebook = 556, ["notebook-dot"] = 712, ["notebook-pen"] = 673,
	["notebook-tabs"] = 634, ["notebook-text"] = 595, ["notepad-text"] = 478, ["notepad-text-dashed"] = 517,
	nut = 1571, ["nut-off"] = 439, octagon = 1376, ["octagon-alert"] = 1532,
	["octagon-minus"] = 1493, ["octagon-pause"] = 1454, ["octagon-x"] = 1415, omega = 1337,
	option = 1298, orbit = 1259, origami = 1220, package = 908,
	["package-2"] = 1181, ["package-check"] = 1142, ["package-minus"] = 1103, ["package-open"] = 1064,
	["package-plus"] = 1025, ["package-search"] = 986, ["package-x"] = 947, paintbrush = 752,
	["paintbrush-vertical"] = 791, ["paint-bucket"] = 869, ["paint-roller"] = 830, palette = 713,
	panda = 674, ["panel-bottom"] = 518, ["panel-bottom-close"] = 635, ["panel-bottom-dashed"] = 596,
	["panel-bottom-open"] = 557, ["panel-left"] = 1455, ["panel-left-close"] = 479, ["panel-left-dashed"] = 1572,
	["panel-left-open"] = 1533, ["panel-left-right-dashed"] = 1494, ["panel-right"] = 1299, ["panel-right-close"] = 1416,
	["panel-right-dashed"] = 1377, ["panel-right-open"] = 1338, ["panels-left-bottom"] = 1065, ["panels-right-bottom"] = 1026,
	["panels-top-left"] = 987, ["panel-top"] = 1104, ["panel-top-bottom-dashed"] = 1260, ["panel-top-close"] = 1221,
	["panel-top-dashed"] = 1182, ["panel-top-open"] = 1143, ["paper-bag"] = 948, paperclip = 909,
	parasol = 870, parentheses = 831, park = 792, ["parking-meter"] = 753,
	["party-popper"] = 714, pause = 675, ["paw-print"] = 636, ["pc-case"] = 597,
	pen = 1534, pencil = 1339, ["pencil-line"] = 1495, ["pencil-off"] = 1456,
	["pencil-ruler"] = 1417, ["pencil-sparkles"] = 1378, ["pen-line"] = 558, ["pen-off"] = 519,
	pentagon = 1300, ["pen-tool"] = 1573, percent = 1261, ["person-standing"] = 1222,
	phi = 1183, ["philippine-peso"] = 1144, phone = 871, ["phone-call"] = 1105,
	["phone-forwarded"] = 1066, ["phone-incoming"] = 1027, ["phone-missed"] = 988, ["phone-off"] = 949,
	["phone-outgoing"] = 910, pi = 832, piano = 793, pickaxe = 754,
	["picture-in-picture"] = 676, ["picture-in-picture-2"] = 715, ["piggy-bank"] = 637, pilcrow = 1574,
	["pilcrow-left"] = 598, ["pilcrow-right"] = 559, pill = 1496, ["pill-bottle"] = 1535,
	pin = 1418, ["pin-off"] = 1457, pipette = 1379, pizza = 1340,
	plane = 1223, ["plane-landing"] = 1301, ["plane-takeoff"] = 1262, ["plant-pot"] = 1184,
	play = 1106, ["playing-card"] = 1067, ["playing-cards"] = 989, ["playing-cards-fan"] = 1028,
	["play-off"] = 1145, plug = 872, ["plug-2"] = 950, ["plug-zap"] = 911,
	plus = 833, ["pocket-knife"] = 794, podium = 755, pointer = 677,
	["pointer-off"] = 716, popcorn = 638, popsicle = 599, ["pound-sterling"] = 1575,
	power = 1497, ["power-off"] = 1536, presentation = 1458, printer = 1302,
	["printer-3d"] = 1419, ["printer-check"] = 1380, ["printer-x"] = 1341, projector = 1263,
	proportions = 1224, puzzle = 1185, pyramid = 1146, ["qr-code"] = 1107,
	quote = 1068, rabbit = 1029, radar = 990, radiation = 951,
	radical = 912, radio = 756, ["radio-off"] = 873, ["radio-receiver"] = 834,
	["radio-tower"] = 795, radius = 717, rainbow = 678, rat = 639,
	ratio = 1576, receipt = 1186, ["receipt-cent"] = 1537, ["receipt-euro"] = 1498,
	["receipt-indian-rupee"] = 1459, ["receipt-japanese-yen"] = 1420, ["receipt-pound-sterling"] = 1381, ["receipt-russian-ruble"] = 1342,
	["receipt-swiss-franc"] = 1303, ["receipt-text"] = 1264, ["receipt-turkish-lira"] = 1225, ["rectangle-circle"] = 1147,
	["rectangle-ellipsis"] = 1108, ["rectangle-goggles"] = 1069, ["rectangle-horizontal"] = 1030, ["rectangle-vertical"] = 991,
	recycle = 952, redo = 835, ["redo-2"] = 913, ["redo-dot"] = 874,
	["refresh-ccw"] = 757, ["refresh-ccw-dot"] = 796, ["refresh-cw"] = 679, ["refresh-cw-off"] = 718,
	refrigerator = 1577, regex = 1538, ["remove-formatting"] = 1499, ["repeat"] = 1343,
	["repeat-1"] = 1460, ["repeat-2"] = 1421, ["repeat-off"] = 1382, replace = 1265,
	["replace-all"] = 1304, reply = 1187, ["reply-all"] = 1226, rewind = 1148,
	ribbon = 1109, road = 1070, ["robot-arm"] = 1031, ["robot-vacuum"] = 992,
	rocket = 953, ["rocking-chair"] = 914, ["roller-coaster"] = 875, rose = 836,
	["rotate-3d"] = 797, ["rotate-ccw"] = 1539, ["rotate-ccw-clock"] = 758, ["rotate-ccw-key"] = 719,
	["rotate-ccw-square"] = 1578, ["rotate-cw"] = 1383, ["rotate-cw-clock"] = 1500, ["rotate-cw-fading-clock"] = 1461,
	["rotate-cw-square"] = 1422, route = 1305, ["route-off"] = 1344, router = 1266,
	["rows-2"] = 1227, ["rows-3"] = 1188, ["rows-4"] = 1149, rss = 1110,
	["rugby-ball"] = 1071, ruler = 993, ["ruler-dimension-line"] = 1032, ["russian-ruble"] = 954,
	sailboat = 915, salad = 876, sandwich = 837, satellite = 759,
	["satellite-dish"] = 798, ["saudi-riyal"] = 1579, save = 1345, ["save-all"] = 1540,
	["save-check"] = 1501, ["save-off"] = 1462, ["save-pen"] = 1423, ["save-plus"] = 1384,
	scale = 1267, ["scale-3d"] = 1306, scaling = 1228, scan = 799,
	["scan-barcode"] = 1189, ["scan-box"] = 1150, ["scan-eye"] = 1111, ["scan-face"] = 1072,
	["scan-heart"] = 1033, ["scan-line"] = 994, ["scan-qr-code"] = 955, ["scan-search"] = 916,
	["scan-square"] = 877, ["scan-text"] = 838, school = 1580, scissors = 1502,
	["scissors-line-dashed"] = 1541, scooter = 1463, ["screen-share"] = 1385, ["screen-share-off"] = 1424,
	scroll = 1307, ["scroll-text"] = 1346, search = 1073, ["search-alert"] = 1268,
	["search-check"] = 1229, ["search-code"] = 1190, ["search-slash"] = 1151, ["search-x"] = 1112,
	section = 1034, send = 917, ["send-horizontal"] = 995, ["send-to-back"] = 956,
	["separator-horizontal"] = 878, ["separator-vertical"] = 839, server = 1425, ["server-cog"] = 1581,
	["server-crash"] = 1542, ["server-off"] = 1503, ["server-plus"] = 1464, settings = 1347,
	["settings-2"] = 1386, shapes = 1308, share = 1230, ["share-2"] = 1269,
	sheet = 1191, shell = 1152, ["shelving-unit"] = 1113, shield = 1231,
	["shield-alert"] = 1074, ["shield-ban"] = 1035, ["shield-check"] = 996, ["shield-cog"] = 918,
	["shield-cog-corner"] = 957, ["shield-ellipsis"] = 879, ["shield-half"] = 1582, ["shield-keyhole"] = 1543,
	["shield-lock"] = 1504, ["shield-minus"] = 1465, ["shield-off"] = 1426, ["shield-plus"] = 1387,
	["shield-question-mark"] = 1348, ["shield-user"] = 1309, ["shield-x"] = 1270, ship = 1114,
	["ship-cargo"] = 1192, ["ship-wheel"] = 1153, shirt = 1075, ["shopping-bag"] = 1036,
	["shopping-basket"] = 997, ["shopping-cart"] = 1583, ["shopping-cart-minus"] = 958, ["shopping-cart-plus"] = 919,
	shovel = 1544, ["shower-head"] = 1505, shredder = 1466, shrimp = 1388,
	["shrimp-off"] = 1427, shrink = 1349, shrub = 1310, shuffle = 1271,
	sigma = 1232, signal = 1037, ["signal-high"] = 1193, ["signal-low"] = 1154,
	["signal-medium"] = 1115, ["signal-zero"] = 1076, signature = 998, signpost = 1584,
	["signpost-big"] = 959, siren = 1545, ["skip-back"] = 1506, ["skip-forward"] = 1467,
	skull = 1428, slash = 1389, slice = 1350, ["sliders-horizontal"] = 1311,
	["sliders-vertical"] = 1272, smartphone = 1155, ["smartphone-charging"] = 1233, ["smartphone-nfc"] = 1194,
	snail = 1116, snowflake = 1077, ["soap-dispenser-droplet"] = 1038, sofa = 999,
	["solar-panel"] = 1585, soup = 1546, space = 1507, spade = 1468,
	sparkle = 1429, sparkles = 1390, speaker = 1351, speech = 1312,
	["spell-check"] = 1234, ["spell-check-2"] = 1273, spline = 1156, ["spline-pointer"] = 1195,
	split = 1117, spool = 1078, ["sport-shoe"] = 1039, spotlight = 1586,
	["spray-can"] = 1547, sprout = 1508, square = 1437, ["square-activity"] = 1469,
	["square-arrow-down"] = 1352, ["square-arrow-down-left"] = 1430, ["square-arrow-down-right"] = 1391, ["square-arrow-left"] = 1313,
	["square-arrow-out-down-left"] = 1274, ["square-arrow-out-down-right"] = 1235, ["square-arrow-out-up-left"] = 1196, ["square-arrow-out-up-right"] = 1157,
	["square-arrow-right"] = 1587, ["square-arrow-right-enter"] = 1118, ["square-arrow-right-exit"] = 1079, ["square-arrow-up"] = 1470,
	["square-arrow-up-left"] = 1548, ["square-arrow-up-right"] = 1509, ["square-asterisk"] = 1431, ["square-bookmark"] = 1392,
	["square-bottom-dashed-scissors"] = 1353, ["square-centerline-dashed-horizontal"] = 1314, ["square-centerline-dashed-vertical"] = 1275, ["square-chart-gantt"] = 1236,
	["square-check"] = 1158, ["square-check-big"] = 1197, ["square-chevron-down"] = 1119, ["square-chevron-left"] = 1588,
	["square-chevron-right"] = 1549, ["square-chevron-up"] = 1510, ["square-code"] = 1471, ["square-dashed"] = 1550,
	["square-dashed-bottom"] = 1393, ["square-dashed-bottom-code"] = 1432, ["square-dashed-kanban"] = 1354, ["square-dashed-mouse-pointer"] = 1315,
	["square-dashed-plus"] = 1276, ["square-dashed-text"] = 1237, ["square-dashed-top-solid"] = 1198, ["square-dashed-x"] = 1589,
	["square-dashed-x-corner"] = 1159, ["square-dimensions"] = 1511, ["square-divide"] = 1472, ["square-dot"] = 1433,
	["square-equal"] = 1394, ["square-exclamation-point"] = 1355, ["square-function"] = 1316, ["square-kanban"] = 1277,
	["square-library"] = 1238, ["square-m"] = 1199, ["square-menu"] = 1590, ["square-minus"] = 1551,
	["square-mouse-pointer"] = 1512, ["square-off"] = 1473, ["square-parking"] = 1395, ["square-parking-off"] = 1434,
	["square-pause"] = 1356, ["square-pen"] = 1317, ["square-percent"] = 1278, ["square-pi"] = 1239,
	["square-pilcrow"] = 1591, ["square-play"] = 1552, ["square-plus"] = 1513, ["square-power"] = 1474,
	["square-radical"] = 1435, ["square-round-corner"] = 1396, ["square-scissors"] = 1357, ["squares-exclude"] = 1398,
	["square-sigma"] = 1318, ["squares-intersect"] = 1359, ["square-slash"] = 1279, ["square-sparkles"] = 1592,
	["square-split-horizontal"] = 1553, ["square-split-vertical"] = 1514, ["square-square"] = 1475, ["squares-subtract"] = 1594,
	["square-stack"] = 1436, ["square-star"] = 1397, ["square-stop"] = 1358, ["squares-unite"] = 1555,
	["square-terminal"] = 1319, ["square-text"] = 1593, ["square-user"] = 1515, ["square-user-round"] = 1554,
	["square-x"] = 1476, squircle = 1477, ["squircle-dashed"] = 1516, squirrel = 1438,
	stamp = 1399, star = 1557, ["star-check"] = 1595, ["star-half"] = 1556,
	["star-minus"] = 1517, ["star-off"] = 1478, ["star-plus"] = 1439, ["star-x"] = 1596,
	["step-back"] = 1518, ["step-forward"] = 1479, stethoscope = 1597, sticker = 1558,
	["sticky-note"] = 1640, ["sticky-note-check"] = 1519, ["sticky-note-minus"] = 1598, ["sticky-note-off"] = 1559,
	["sticky-note-plus"] = 1599, ["sticky-notes"] = 1601, ["sticky-note-x"] = 1600, stone = 1680,
	store = 1641, ["stretch-horizontal"] = 1602, ["stretch-vertical"] = 1720, strikethrough = 1681,
	subscript = 1642, summary = 1603, sun = 1604, ["sun-dim"] = 1760,
	["sun-medium"] = 1721, ["sun-moon"] = 1682, sunrise = 1800, sunset = 1761,
	["sun-snow"] = 1643, superscript = 1722, ["swatch-book"] = 1683, ["swiss-franc"] = 1644,
	["switch-camera"] = 1605, sword = 1840, swords = 1801, syringe = 1762,
	table = 1763, ["table-2"] = 1723, ["table-cells-merge"] = 1684, ["table-cells-split"] = 1645,
	["table-columns-split"] = 1606, ["table-of-contents"] = 1880, ["table-properties"] = 1841, ["table-rows-split"] = 1802,
	tablet = 1685, tablets = 1646, ["tablet-smartphone"] = 1724, tag = 1881,
	["tag-plus"] = 1607, tags = 1842, ["tag-x"] = 1920, ["tally-1"] = 1803,
	["tally-2"] = 1764, ["tally-3"] = 1725, ["tally-4"] = 1686, ["tally-5"] = 1647,
	tangent = 1608, target = 1960, telescope = 1921, tent = 1843,
	["tent-tree"] = 1882, terminal = 1804, ["test-tube"] = 1726, ["test-tube-diagonal"] = 1765,
	["test-tubes"] = 1687, ["text-align-center"] = 1648, ["text-align-end"] = 1609, ["text-align-justify"] = 1883,
	["text-align-justify-center"] = 2000, ["text-align-justify-end"] = 1961, ["text-align-justify-start"] = 1922, ["text-align-start"] = 1844,
	["text-cursor"] = 1766, ["text-cursor-input"] = 1805, ["text-initial"] = 1727, ["text-quote"] = 1688,
	["text-search"] = 1649, ["text-wrap"] = 1610, theater = 2040, thermometer = 1923,
	["thermometer-snowflake"] = 2001, ["thermometer-sun"] = 1962, ["thumbs-down"] = 1884, ["thumbs-up"] = 1845,
	ticket = 2041, ["ticket-check"] = 1767, ["ticket-minus"] = 1728, ["ticket-percent"] = 1689,
	["ticket-plus"] = 1650, tickets = 1963, ["ticket-slash"] = 1611, ["tickets-plane"] = 2002,
	["ticket-x"] = 2080, ["tic-tac-toe"] = 1806, timeline = 1924, timer = 1807,
	["timer-off"] = 1885, ["timer-reset"] = 1846, ["toggle-left"] = 1768, ["toggle-right"] = 1729,
	toilet = 1690, toolbox = 1612, ["tool-case"] = 1651, toothbrush = 2081,
	["toothbrush-sparkles"] = 2120, tornado = 2042, torus = 2003, touchpad = 1925,
	["touchpad-off"] = 1964, ["towel-rack"] = 1886, ["tower-control"] = 1847, ["toy-brick"] = 1808,
	tractor = 1769, ["traffic-cone"] = 1730, trailer = 1691, ["train-front"] = 1613,
	["train-front-tunnel"] = 1652, ["train-track"] = 2160, ["tram-front"] = 2121, transgender = 2082,
	trash = 2004, ["trash-off"] = 2043, ["tree-deciduous"] = 1965, ["tree-palm"] = 1926,
	["tree-pine"] = 1887, trees = 1848, ["trending-down"] = 1809, ["trending-up"] = 1731,
	["trending-up-down"] = 1770, triangle = 2200, ["triangle-alert"] = 1692, ["triangle-dashed"] = 1653,
	["triangle-right"] = 1614, ["triangles-centerline-dashed-horizontal"] = 2161, ["triangles-centerline-dashed-vertical"] = 2122, trophy = 2083,
	truck = 2005, ["truck-electric"] = 2044, ["tube-lotion"] = 1966, ["turkish-lira"] = 1927,
	turntable = 1888, turtle = 1849, tv = 1732, ["tv-minimal"] = 1771,
	["tv-minimal-play"] = 1810, ["type"] = 1654, ["type-outline"] = 1693, umbrella = 2240,
	["umbrella-off"] = 1615, underline = 2201, undo = 2084, ["undo-2"] = 2162,
	["undo-dot"] = 2123, ["unfold-horizontal"] = 2045, ["unfold-vertical"] = 2006, ungroup = 1967,
	university = 1928, unlink = 1850, ["unlink-2"] = 1889, unplug = 1811,
	upload = 1772, usb = 1694, ["usb-c-port"] = 1733, user = 2203,
	["user-check"] = 1655, ["user-cog"] = 1616, ["user-group"] = 2280, ["user-key"] = 2241,
	["user-lock"] = 2202, ["user-minus"] = 2163, ["user-pen"] = 2124, ["user-plus"] = 2085,
	["user-round"] = 1656, ["user-round-arrow-left"] = 2046, ["user-round-check"] = 2007, ["user-round-cog"] = 1968,
	["user-round-group"] = 1929, ["user-round-key"] = 1890, ["user-round-minus"] = 1851, ["user-round-pen"] = 1812,
	["user-round-plus"] = 1773, ["user-round-search"] = 1734, ["user-round-x"] = 1695, users = 2125,
	["user-search"] = 1617, ["user-shield"] = 2320, ["users-round"] = 2164, ["user-star"] = 2281,
	["user-x"] = 2242, utensils = 2047, ["utensils-crossed"] = 2086, ["utility-pole"] = 2008,
	van = 1969, variable = 1930, vault = 1891, ["vector-polygon"] = 1852,
	["vector-square"] = 1813, vegan = 1774, ["venetian-mask"] = 1735, venus = 1657,
	["venus-and-mars"] = 1696, vibrate = 2360, ["vibrate-off"] = 1618, video = 2282,
	["video-off"] = 2321, videotape = 2243, view = 2204, virus = 2126,
	["virus-off"] = 2165, voicemail = 2087, volleyball = 2048, volume = 1853,
	["volume-1"] = 2009, ["volume-2"] = 1970, ["volume-off"] = 1931, ["volume-x"] = 1892,
	vote = 1814, wallet = 1697, ["wallet-cards"] = 1775, ["wallet-minimal"] = 1736,
	wallpaper = 1658, wand = 2361, ["wand-sparkles"] = 1619, warehouse = 2322,
	["washing-machine"] = 2283, watch = 2244, ["waves-arrow-down"] = 2205, ["waves-arrow-up"] = 2166,
	["waves-horizontal"] = 2127, ["waves-ladder"] = 2088, ["waves-vertical"] = 2049, waypoints = 2010,
	webcam = 1932, ["webcam-off"] = 1971, webhook = 1854, ["webhook-off"] = 1893,
	weight = 1776, ["weight-tilde"] = 1815, wheat = 1698, ["wheat-off"] = 1737,
	whistle = 1659, ["whole-word"] = 2362, wifi = 2050, ["wifi-cog"] = 2323,
	["wifi-high"] = 2284, ["wifi-low"] = 2245, ["wifi-off"] = 2206, ["wifi-pen"] = 2167,
	["wifi-sync"] = 2128, ["wifi-zero"] = 2089, wind = 1933, ["wind-arrow-down"] = 2011,
	["wind-arrow-up"] = 1972, wine = 1855, ["wine-off"] = 1894, workflow = 1816,
	worm = 1777, wrench = 1699, ["wrench-off"] = 1738, x = 2324,
	["x-line-top"] = 2363, zap = 2246, ["zap-off"] = 2285, ["zodiac-aquarius"] = 2207,
	["zodiac-aries"] = 2168, ["zodiac-cancer"] = 2129, ["zodiac-capricorn"] = 2090, ["zodiac-gemini"] = 2051,
	["zodiac-leo"] = 2012, ["zodiac-libra"] = 1973, ["zodiac-ophiuchus"] = 1934, ["zodiac-pisces"] = 1895,
	["zodiac-sagittarius"] = 1856, ["zodiac-scorpio"] = 1817, ["zodiac-taurus"] = 1778, ["zodiac-virgo"] = 1739,
	["zoom-in"] = 2364, ["zoom-out"] = 2325
}

local function lucideLookup(name)
	local code = LucideIcons[name]
	if not code then
		local alias = LucideAliases[name]
		if alias then code = LucideIcons[alias] end
	end
	return code
end

local function makeIcon(parent, name, size, color, hole, props)
	props = props or {}
	local root = new("Frame", { Name = "Icon", Size = Offset(size, size), Position = props.Position, AnchorPoint = props.AnchorPoint, ZIndex = props.ZIndex }, parent)
	local icon = { Root = root, Parts = {} }
	local asset, rect
	if type(name) == "string" then
		if string.find(name, "rbxasset", 1, true) then
			asset = name
		else
			local key = string.lower((string.gsub(name, "^%s*(.-)%s*$", "%1")))
			local prefixed = string.match(key, "^lucide[:/]") ~= nil
			if prefixed then key = string.match(key, "^lucide[:/]%s*(.-)$") end
			local code = lucideLookup(key)
			if code then
				local cell = code % 1600
				asset = LucideSheets[floor(code / 1600) + 1]
				rect = Vec2(floor(cell / 40) * 25, (cell % 40) * 25)
			elseif prefixed then
				name = false -- unknown Lucide name falls back to the default procedural icon
			end
		end
	end
	if asset then
		local image = new("ImageLabel", { Size = Dim2(1, 0, 1, 0), Image = asset, ScaleType = Enum.ScaleType.Fit }, root)
		if rect then
			image.ImageRectSize = Vec2(24, 24)
			image.ImageRectOffset = rect
		end
		bind(image, "ImageColor3", color)
		table.insert(icon.Parts, image)
	else
		local scale = size / 16
		for _, part in Icons[name] or Icons.cube do
			local kind, x, y, w, h, radius, rotation, thickness = table.unpack(part, 1, 8)
			local frame = new("Frame", {
				Position = UDim2.fromScale(x / 16, y / 16), Size = UDim2.fromScale(w / 16, h / 16),
				Rotation = rotation or 0, Radius = radius and radius > 0 and (radius >= FULL and FULL or math.max(1, round(radius * scale))) or nil,
			}, root)
			if kind == "r" then
				local stroke = new("UIStroke", { Thickness = (thickness or 1.5) * scale }, frame)
				bind(stroke, "Color", color)
				table.insert(icon.Parts, stroke)
			else
				frame.BackgroundTransparency = 0
				bind(frame, "BackgroundColor3", kind == "h" and hole or color)
				table.insert(icon.Parts, frame)
			end
		end
	end
	function icon.Update(preset)
		for _, part in icon.Parts do refresh(part, preset) end
	end
	return icon
end

-- Hover and press colours resolved through the theme, so a theme change can't strand a stale colour.
local function interactive(target, base, hover, press, handle)
	local state = { Hover = false, Press = false }
	local source = handle or target
	bind(target, "BackgroundColor3", function()
		if state.Press and press then return Current[press] end
		if state.Hover then return Current[hover or "HoveredElement"] end
		return Current[base]
	end)
	hoverable(source, function() state.Hover = true; refresh(target) end, function() state.Hover, state.Press = false, false; refresh(target) end)
	if source:IsA("GuiButton") then
		source.MouseButton1Down:Connect(function() state.Press = true; refresh(target) end)
		source.MouseButton1Up:Connect(function() state.Press = false; refresh(target) end)
	end
	return state
end

-------------------------------------------------------------------------------
-- Classes
-------------------------------------------------------------------------------

local Window, Tab, Section, Column = {}, {}, {}, {}
Window.__index, Tab.__index, Section.__index, Column.__index = Window, Tab, Section, Column

local LastWindow
local TooltipWidth = 260

local function formatNumber(value, decimals)
	if decimals and decimals > 0 then return string.format("%." .. decimals .. "f", value) end
	return tostring(floor(value + 0.5))
end

-- Rounds away float noise so callbacks receive 0.3 instead of 0.30000000000000004.
local function quantize(value, decimals)
	local scale = 10 ^ decimals
	return round(value * scale) / scale
end

local function keyName(key)
	if key == nil then return "-" end
	local short = {
		LeftShift = "LS", RightShift = "RS", LeftControl = "LC", RightControl = "RC", LeftAlt = "LA", RightAlt = "RA",
		MouseButton1 = "M1", MouseButton2 = "M2", MouseButton3 = "M3", Return = "Ent", Backspace = "Bk",
		One = "1", Two = "2", Three = "3", Four = "4", Five = "5", Six = "6", Seven = "7", Eight = "8", Nine = "9", Zero = "0",
	}
	return short[key.Name] or key.Name
end

local function makeChip(parent, text, anchorRight, outerHeight)
	local height = (outerHeight or Metrics.ChipH) - 2
	local chip = new("Frame", {
		Bg = "Element", Radius = Metrics.Radius, Border = "Outline", Size = Offset(16, height),
		AnchorPoint = anchorRight and Vec2(1, 0) or nil,
	}, parent)
	addGradient(chip)
	local caption = label(chip, { Fg = "InactiveText", Text = text, TextSize = 11, X = 4, RowH = height })
	return chip, caption
end

-- Sizes a chip around its text. Widths given to onFit are outer widths, borders included.
local function fitChip(chip, text, minimum, onFit)
	local height = chip.Size.Y.Offset
	local function apply(bounds)
		local width = math.max((minimum or 2) - 2, bounds + 8)
		chip.Size = Offset(width, height)
		text.Position = Offset(floor((width - bounds) / 2), text.Position.Y.Offset)
		if onFit then onFit(width + 2) end
		return width
	end
	local function fit() apply(math.ceil(text.TextBounds.X)) end
	text:GetPropertyChangedSignal("TextBounds"):Connect(fit)
	fit()
	return apply, fit
end

-- Click a slider amount to type a value; Enter or clicking away commits, anything non-numeric reverts.
local function makeEditable(chip, text, read, write, apply, fit)
	local height = chip.Size.Y.Offset
	local hit = new("TextButton", { Size = Dim2(1, 0, 1, 0), ZIndex = 2 }, chip)
	interactive(chip, "Element", nil, nil, hit)
	local editing = false
	local stroke = chip:FindFirstChildOfClass("UIStroke")
	bind(stroke, "Color", function() return editing and Current.Accent or Current.Outline end)
	local box = new("TextBox", {
		Fg = "Text", TextSize = 11, Visible = false, ZIndex = 3, ClearTextOnFocus = false,
		Position = Offset(4, capOffset(height, 11)), Size = Dim2(1, -8, 0, height),
	}, chip)
	box:GetPropertyChangedSignal("Text"):Connect(function()
		if editing then apply(math.ceil(box.TextBounds.X)) end
	end)
	hit.MouseButton1Click:Connect(function()
		editing = true
		refresh(stroke)
		box.Text = read()
		text.Visible, box.Visible = false, true
		box:CaptureFocus()
		box.CursorPosition = #box.Text + 1
		box.SelectionStart = 1
	end)
	box.FocusLost:Connect(function()
		if not editing then return end
		editing = false
		refresh(stroke)
		local number = tonumber(string.match(box.Text, "%-?%d*%.?%d+") or "")
		box.Visible, text.Visible = false, true
		if number then write(number) end
		fit()
	end)
end

-------------------------------------------------------------------------------
-- Column
-------------------------------------------------------------------------------

function Column:Layout(animated)
	local y = Metrics.ScrollPad
	for _, section in self.Sections do
		section.Y = y
		if not section.Dragging and not section.Dropping then
			place(section.Root, "Position", Offset(0, y), animated, "Settle")
		end
		y += section.TotalH + Metrics.SectionGap
	end
	self.ContentH = math.max(0, y - Metrics.SectionGap)
	self.Scroll.CanvasSize = Offset(0, self.ContentH)
	self:ClampScroll()
end

function Column:ClampScroll()
	-- Uses the window's own height so it's right on the same frame as a resize.
	-- The tab header strip and the content footer are the real viewport insets.
	self.Target = math.clamp(self.Target, 0, math.max(0, self.ContentH - (self.Tab.Window.Height - Metrics.HeaderY - Metrics.ContentFooterH)))
end

function Column:ScrollTo(y)
	self.Target = y
	self:ClampScroll()
	animate(self.Scroll, "CanvasPosition", Vec2(0, self.Target), "Soft")
end

-------------------------------------------------------------------------------
-- Section
-------------------------------------------------------------------------------

function Section:Layout(animated)
	local y, any = Metrics.Pad, false
	for _, item in self.Items do
		if item.Visible then
			item.Y, any = y, true
			place(item.Frame, "Position", Offset(0, y), animated)
			y += item.Height + Metrics.Gap
		end
	end
	if any then y -= Metrics.Gap end
	self.CardH = y + Metrics.Pad
	self.TotalH = self.HeaderH + self.CardH
	place(self.Card, "Size", Dim2(1, -2, 0, self.CardH - 2), animated)
	if not self.Dragging then place(self.Root, "Size", Dim2(1, 0, 0, self.TotalH), animated) end
	if self.Column then self.Column:Layout(animated) end
end

function Section:_item(height, kind, name, indexed)
	local frame = new("Frame", { Size = Dim2(1, 0, 0, height) }, self.Body)
	local item = { Frame = frame, Height = height, Kind = kind, Name = name, Section = self, Slots = {}, Visible = true, Y = 0 }
	table.insert(self.Items, item)
	if name and indexed ~= false then table.insert(self.Window.Index, item) end
	self:Layout(false)
	return item
end

local function layoutSlots(item)
	local x = 0
	for _, slot in item.Slots do
		x += slot.Gap
		slot.Frame.Position = Dim2(1, -x - 1, 0, floor((Metrics.Row - slot.Height) / 2) + 1)
		x += slot.Width
	end
	if item.Label then item.Label.Size = Dim2(1, -(x + Metrics.Gap), 0, Metrics.Row) end
end

local function addSlot(item, frame, width, height, gap)
	local slot = { Frame = frame, Width = width, Height = height, Gap = #item.Slots == 0 and 0 or gap }
	frame.AnchorPoint = Vec2(1, 0)
	table.insert(item.Slots, slot)
	layoutSlots(item)
	return slot
end

local function attachKeybind(section, item, options)
	local win = section.Window
	local object = {
		Key = options.Key, Mode = options.Mode or "Toggle", Listening = false,
		OnPress = options.OnPress, OnRelease = options.OnRelease, Name = options.Name,
	}
	local chip, text = makeChip(item.Frame, keyName(object.Key))
	local button = new("TextButton", { Size = Dim2(1, 0, 1, 0), ZIndex = 2 }, chip)
	local slot = addSlot(item, chip, 18, Metrics.ChipH, Metrics.Gap + 2)
	fitChip(chip, text, 18, function(width)
		slot.Width = width
		layoutSlots(item)
	end)
	interactive(chip, "Element", nil, nil, button)
	bind(text, "TextColor3", function()
		if object.Listening then return Current.Accent end
		return Current.InactiveText
	end)
	function object.Refresh()
		setText(text, object.Listening and "..." or keyName(object.Key))
		refresh(text)
		if object.OnKeyChanged then object.OnKeyChanged() end
	end
	function object:Set(key)
		object.Key = key
		object.Refresh()
	end
	button.MouseButton1Click:Connect(function()
		object.Listening = true
		win.Listening = object
		object.Refresh()
	end)
	button.MouseButton2Click:Connect(function() win:OpenKeybindMenu(chip, object) end)
	object.Chip, object.Label = chip, text
	table.insert(win.Binds, object)
	return object
end

local function attachColor(section, item, options)
	local win = section.Window
	local color = {
		Value = options.Default or Color3.new(1, 1, 1), Alpha = options.Alpha or 0,
		Callback = options.Callback, Flag = options.Flag,
	}
	local swatch = new("TextButton", {
		Size = Offset(Metrics.Swatch - 2, Metrics.Swatch - 2), Radius = Metrics.Radius, BackgroundTransparency = 0,
		BackgroundColor3 = color.Value, Border = "Outline",
	}, item.Frame)
	addSlot(item, swatch, Metrics.Swatch, Metrics.Swatch, Metrics.Gap + 2)
	color.Swatch = swatch
	function color:Set(value, alpha, silent, internal)
		color.Value = value
		if alpha ~= nil then color.Alpha = alpha end
		swatch.BackgroundColor3 = value
		-- Any outside assignment (configs, user code) ends an active rainbow; the picker and
		-- the rainbow loop itself pass internal = true so they don't switch it off.
		if color.Rainbow and not internal then
			color.Rainbow = false
			local index = table.find(win.Rainbows, color)
			if index then table.remove(win.Rainbows, index) end
			if win.Picker and win.Picker.RefreshRainbow then win.Picker.RefreshRainbow() end
		end
		if win.Picker.Target == color and not win.Picker.Dragging and win.Picker.Frame.Visible then win.Picker.Sync() end
		if not silent then fire(color.Callback, value, color.Alpha) end
	end
	swatch.MouseButton1Click:Connect(function() win:OpenPicker(swatch, color) end)
	table.insert(win.Colors, color)
	return color
end

local function addInlineControls(section, item, options, name)
	local keybind, color
	if options.Color then
		color = attachColor(section, item, { Default = options.Color, Alpha = options.ColorAlpha, Callback = options.ColorCallback })
	end
	if options.Keybind ~= nil then
		keybind = attachKeybind(section, item, { Key = options.Keybind, Mode = options.KeybindMode, Name = options.KeybindName or name })
	end
	return keybind, color
end

-- Every element joins configs automatically under Tab/Section/Name unless NoSave is set.
local function register(section, object, options, item)
	local win = section.Window
	win.FlagOwners[item] = object
	if options.NoSave then return nil end
	local base = options.Flag or (section.Tab.Name .. "/" .. section.Name .. "/" .. tostring(options.Name or item.Kind))
	local flag, count = base, 1
	while win.Flags[flag] do
		count += 1
		flag = base .. "#" .. count
	end
	win.Flags[flag] = object
	object.Flag = flag
	return flag
end

-- Hover descriptions: `Description` (or `Tooltip`) on any widget or section.
-- `free` marks owners outside the scrolling pages (sidebar tabs), which are not clipped.
local function addTooltip(win, frame, text, free)
	if type(text) ~= "string" or text == "" then return end
	table.insert(win.TooltipOwners, { Frame = frame, Text = text, Free = free })
end

-- Liquid Glass surfaces: every registered frame fades to its glass transparency while the
-- mode is on, and returns to `base` (normally 0) when it is switched off.
local function glassable(win, inst, glassValue, base)
	base = base or 0
	table.insert(win.GlassTargets, { Inst = inst, Glass = glassValue, Base = base })
	if win.Glass then inst.BackgroundTransparency = glassValue end
end

function Section:Toggle(options)
	local win, name = self.Window, options.Name
	local item = self:_item(Metrics.Row, "Toggle", name)
	addTooltip(win, item.Frame, options.Description or options.Tooltip)
	local toggle = { Value = options.Default == true, Item = item, Callback = options.Callback, NoPanic = options.NoPanic == true }
	local hit = new("TextButton", { Position = Offset(0, -3), Size = Dim2(1, 0, 1, 6) }, item.Frame)
	local hovering = false
	local text = label(item.Frame, {
		Text = name, Truncate = Enum.TextTruncate.AtEnd,
		Fg = function()
			if toggle.Value then return Current.Text end
			return hovering and Current.InactiveText:Lerp(Current.Text, 0.45) or Current.InactiveText
		end,
	})
	item.Label = text
	local track = new("Frame", {
		Bg = function() return toggle.Value and Current.Accent or Current.Element end,
		Size = Offset(Metrics.ToggleW - 2, Metrics.ToggleH - 2), Radius = FULL, Border = "Outline",
	}, item.Frame)
	addGradient(track)
	local knob = new("Frame", {
		Bg = function() return toggle.Value and Current.Text or Current.InactiveText end,
		Size = Offset(Metrics.ToggleKnob, Metrics.ToggleKnob), Radius = FULL,
	}, track)
	addSlot(item, track, Metrics.ToggleW, Metrics.ToggleH, 0)

	local function render(animated)
		local x = toggle.Value and Metrics.ToggleW - 2 - Metrics.ToggleKnob - 2 or 2
		place(knob, "Position", Offset(x, 2), animated, "Knob")
		local preset = animated and "Fast" or false
		refresh(track, preset); refresh(knob, preset); refresh(text, preset)
	end
	local function syncHotkey()
		if toggle.Keybind then win:SetHotkeyActive(toggle.Keybind, toggle.Value) end
	end

	function toggle:Set(value, silent)
		value = value == true
		if value == toggle.Value then return end
		toggle.Value = value
		render(true)
		syncHotkey()
		if not silent then fire(toggle.Callback, value) end
	end

	hoverable(hit, function()
		hovering = true
		refresh(text)
	end, function()
		hovering = false
		refresh(text)
	end)
	hit.MouseButton1Click:Connect(function() toggle:Set(not toggle.Value) end)

	local hotkeyName = options.KeybindName or (name == "Enabled" and self.Name) or name
	options.KeybindName = hotkeyName
	toggle.Keybind, toggle.Color = addInlineControls(self, item, options, hotkeyName)
	if toggle.Keybind then
		toggle.Keybind.OnPress = function()
			if toggle.Keybind.Mode == "Hold" then toggle:Set(true) else toggle:Set(not toggle.Value) end
		end
		toggle.Keybind.OnRelease = function()
			if toggle.Keybind.Mode == "Hold" then toggle:Set(false) end
		end
		toggle.Keybind.OnKeyChanged = syncHotkey
	end
	render(false)
	syncHotkey()
	local flag = register(self, toggle, options, item)
	if flag and toggle.Keybind then win.Flags[flag .. "/Key"] = toggle.Keybind end
	if flag and toggle.Color then win.Flags[flag .. "/Color"] = toggle.Color end
	return toggle
end

function Section:Label(options)
	local name = options.Name or options.Text
	local item = self:_item(Metrics.Row, "Label", name, false)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	local text = label(item.Frame, { Text = name, Truncate = Enum.TextTruncate.AtEnd })
	item.Label = text
	local object = { Item = item, Instance = text }
	function object:Set(value) setText(text, value) end
	object.Keybind, object.Color = addInlineControls(self, item, options, name)
	return object
end

function Section:Divider()
	local item = self:_item(Metrics.DividerH, "Divider", nil, false)
	new("Frame", { Bg = "Outline", Position = Offset(1, floor(Metrics.DividerH / 2)), Size = Dim2(1, -2, 0, 1) }, item.Frame)
	return item
end

function Section:Keybind(options)
	local item = self:_item(Metrics.Row, "Keybind", options.Name)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	item.Label = label(item.Frame, { Text = options.Name, Truncate = Enum.TextTruncate.AtEnd })
	local object = attachKeybind(self, item, { Key = options.Default, Mode = options.Mode, Name = options.Name, OnPress = options.Callback })
	object.Item = item
	register(self, object, options, item)
	return object
end

function Section:Colorpicker(options)
	local item = self:_item(Metrics.Row, "Colorpicker", options.Name, options.Indexed)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	item.Label = label(item.Frame, { Text = options.Name, Truncate = Enum.TextTruncate.AtEnd })
	local object = attachColor(self, item, options)
	object.Item = item
	register(self, object, options, item)
	return object
end

local function trackWidth(win)
	return win.ColumnW - Metrics.Pad * 2 - 2
end

local function makeTrack(parent)
	local track = new("Frame", {
		Bg = "Element", Position = Offset(1, Metrics.TrackY + 1), Size = Dim2(1, -2, 0, Metrics.TrackH - 2),
		Radius = FULL, Border = "Outline",
	}, parent)
	addGradient(track)
	local fill = new("Frame", { Name = "Fill", Bg = "Accent", Radius = FULL, Size = Dim2(0, 0, 1, 0) }, track)
	addGradient(fill)
	local hit = new("TextButton", { Position = Offset(-4, Metrics.Row), Size = Dim2(1, 8, 0, Metrics.Row + 1), ZIndex = 4 }, parent)
	return track, fill, hit
end

local function makeKnob(track)
	return new("Frame", { Name = "Knob", Bg = "Text", Size = Offset(Metrics.Knob, Metrics.Knob), Radius = FULL, ZIndex = 3 }, track)
end

local function knobPixels(alpha, width)
	return round(Metrics.TrackInset + alpha * (width - Metrics.TrackInset * 2))
end

-- Pixel positions keep the knob centred exactly: the same overhang above and below the track.
local function placeKnob(knob, pixels, animated)
	place(knob, "Position", Offset(pixels - floor(Metrics.Knob / 2), floor((Metrics.TrackH - 2 - Metrics.Knob) / 2)), animated, "Follow")
end

local function alphaAt(track, point)
	local inset = Metrics.TrackInset
	return clamp01((point.X - track.AbsolutePosition.X - inset) / (track.AbsoluteSize.X - inset * 2))
end

function Section:Slider(options)
	local item = self:_item(Metrics.SliderH, "Slider", options.Name)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	local caption = label(item.Frame, { Text = options.Name, Truncate = Enum.TextTruncate.AtEnd })
	local minimum, maximum = options.Min or 0, options.Max or 100
	local decimals, suffix = options.Decimals or 0, options.Suffix or ""
	local slider = { Value = minimum, Item = item, Callback = options.Callback }
	local chip, chipText = makeChip(item.Frame, "", true, Metrics.ValueChipH)
	chip.Position = Dim2(1, -1, 0, 0)
	local apply, fit = fitChip(chip, chipText, 24, function(width) caption.Size = Dim2(1, -(width + Metrics.Gap), 0, Metrics.Row) end)
	local track, fill, hit = makeTrack(item.Frame)
	local knob = makeKnob(track)

	local function render(animated)
		local alpha = maximum == minimum and 0 or (slider.Value - minimum) / (maximum - minimum)
		local pixels = knobPixels(alpha, trackWidth(self.Window))
		placeKnob(knob, pixels, animated)
		place(fill, "Size", Dim2(0, pixels, 1, 0), animated, "Follow")
	end

	function slider:Set(value, silent, animated)
		value = math.clamp(quantize(value, decimals), minimum, maximum)
		local changed = value ~= slider.Value
		slider.Value = value
		setText(chipText, formatNumber(value, decimals) .. suffix)
		render(animated ~= false)
		if changed and not silent then fire(slider.Callback, value) end
	end

	makeEditable(chip, chipText, function() return formatNumber(slider.Value, decimals) end, function(number) slider:Set(number) end, apply, fit)

	local function fromMouse(point)
		slider:Set(minimum + (maximum - minimum) * alphaAt(track, point))
	end
	hit.InputBegan:Connect(function(input)
		if not isClick(input) then return end
		fromMouse(mousePos())
		beginDrag(fromMouse)
	end)

	table.insert(self.Window.ResizeJobs, function() render(false) end)
	slider:Set(options.Default or minimum, true, false)
	register(self, slider, options, item)
	return slider
end

function Section:RangeSlider(options)
	local item = self:_item(Metrics.SliderH, "Range Slider", options.Name)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	local caption = label(item.Frame, { Text = options.Name, Truncate = Enum.TextTruncate.AtEnd })
	local minimum, maximum = options.Min or 0, options.Max or 100
	local decimals, suffix = options.Decimals or 0, options.Suffix or ""
	local default = options.Default or { minimum, maximum }
	local range = { Value = { default[1], default[2] }, Item = item, Callback = options.Callback }
	local highChip, highText = makeChip(item.Frame, "", true, Metrics.ValueChipH)
	local lowChip, lowText = makeChip(item.Frame, "", true, Metrics.ValueChipH)
	highChip.Position = Dim2(1, -1, 0, 0)
	local highWidth, lowWidth = 24, 24
	local function layoutChips()
		lowChip.Position = Dim2(1, -(highWidth + Metrics.ChipGap + 1), 0, 0)
		caption.Size = Dim2(1, -(highWidth + lowWidth + Metrics.ChipGap + Metrics.Gap), 0, Metrics.Row)
	end
	local applyHigh, fitHigh = fitChip(highChip, highText, 24, function(width) highWidth = width; layoutChips() end)
	local applyLow, fitLow = fitChip(lowChip, lowText, 24, function(width) lowWidth = width; layoutChips() end)
	local track, fill, hit = makeTrack(item.Frame)
	local lowKnob, highKnob = makeKnob(track), makeKnob(track)

	local function alphaOf(value) return (value - minimum) / (maximum - minimum) end

	local function render(animated)
		local width = trackWidth(self.Window)
		local low, high = knobPixels(alphaOf(range.Value[1]), width), knobPixels(alphaOf(range.Value[2]), width)
		placeKnob(lowKnob, low, animated)
		placeKnob(highKnob, high, animated)
		place(fill, "Position", Dim2(0, low, 0, 0), animated, "Follow")
		place(fill, "Size", Dim2(0, high - low, 1, 0), animated, "Follow")
	end

	function range:Set(value, silent, animated)
		range.Value = { math.min(value[1], value[2]), math.max(value[1], value[2]) }
		setText(lowText, formatNumber(range.Value[1], decimals) .. suffix)
		setText(highText, formatNumber(range.Value[2], decimals) .. suffix)
		render(animated ~= false)
		if not silent then fire(range.Callback, range.Value) end
	end

	local function snapped(value)
		return math.clamp(quantize(value, decimals), minimum, maximum)
	end

	makeEditable(lowChip, lowText, function() return formatNumber(range.Value[1], decimals) end, function(number)
		range:Set({ math.min(snapped(number), range.Value[2]), range.Value[2] })
	end, applyLow, fitLow)
	makeEditable(highChip, highText, function() return formatNumber(range.Value[2], decimals) end, function(number)
		range:Set({ range.Value[1], math.max(snapped(number), range.Value[1]) })
	end, applyHigh, fitHigh)

	local active = 1
	local function valueAt(point)
		return snapped(minimum + (maximum - minimum) * alphaAt(track, point))
	end
	local function fromMouse(point)
		local value, nextValue = valueAt(point), { range.Value[1], range.Value[2] }
		if active == 1 then
			nextValue[1] = math.min(value, nextValue[2])
		else
			nextValue[2] = math.max(value, nextValue[1])
		end
		range:Set(nextValue)
	end
	hit.InputBegan:Connect(function(input)
		if not isClick(input) then return end
		local point = mousePos()
		local value = valueAt(point)
		active = math.abs(value - range.Value[1]) <= math.abs(value - range.Value[2]) and 1 or 2
		fromMouse(point)
		beginDrag(fromMouse)
	end)

	table.insert(self.Window.ResizeJobs, function() render(false) end)
	range:Set(range.Value, true, false)
	register(self, range, options, item)
	return range
end

-- The option list is its own floating panel above the UI, so opening it never moves the section.
local function buildDropdown(win, parent, options)
	local dropdown = {
		Options = options.Options or {}, Multi = options.Multi == true, Open = false,
		Value = options.Multi and {} or options.Default, Callback = options.Callback,
	}
	if options.Multi and options.Default then
		for _, value in options.Default do dropdown.Value[value] = true end
	end

	local input = new("TextButton", {
		Position = Offset(1, (options.Y or 0) + 1), Size = Dim2(1, -2, 0, Metrics.InputH - 2), Radius = Metrics.Radius, BackgroundTransparency = 0,
	}, parent)
	interactive(input, "Element")
	addGradient(input)
	local stroke = new("UIStroke", { ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Thickness = 1 }, input)
	bind(stroke, "Color", function() return dropdown.Open and Current.Accent or Current.Outline end)
	local value = label(input, { Fg = "InactiveText", TextSize = 13, X = 7, RowH = Metrics.InputH - 2, Right = 28, Truncate = Enum.TextTruncate.AtEnd })
	makeIcon(input, "layout", 14, "InactiveText", "Element", { AnchorPoint = Vec2(1, 0), Position = Dim2(1, -5, 0, 5) })

	local panel = new("TextButton", { Bg = "Background", BackgroundTransparency = 1, Radius = Metrics.Radius, Visible = false, Size = Offset(10, 0) }, win.Dropdowns)
	local panelStroke = new("UIStroke", { ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Thickness = 1, Transparency = 1 }, panel)
	bind(panelStroke, "Color", "Outline")
	local list = new("ScrollingFrame", { Size = Dim2(1, 0, 1, 0), ScrollBarThickness = 0, CanvasSize = Offset(0, 0) }, panel)
	local rows, panelH, flipped = {}, 0, false
	local emptyText = label(panel, { Fg = "InactiveText", Text = options.Empty or "No options", TextSize = 13, X = 9, RowH = Metrics.ListRowH, Right = 8, TextTransparency = 1 })
	dropdown.Reveal = 0

	local function isSelected(option)
		if dropdown.Multi then return dropdown.Value[option] == true end
		return dropdown.Value == option
	end

	local function caption()
		if not dropdown.Multi then return dropdown.Value and tostring(dropdown.Value) or "None" end
		local names = {}
		for _, option in dropdown.Options do
			if dropdown.Value[option] then table.insert(names, tostring(option)) end
		end
		return #names > 0 and table.concat(names, ", ") or "None"
	end

	-- Selection, hover and the panel's reveal are separate numbers combined on every write.
	-- Nothing stores a transparency to restore later, so interrupted animations can't leave stale rows.
	local function applyRow(row)
		local reveal = dropdown.Reveal
		row.Button.BackgroundTransparency = 1 - math.max(row.Sel, row.Hov) * reveal
		row.Bar.BackgroundTransparency = 1 - row.Sel * reveal
		row.Text.TextTransparency = 1 - reveal
	end

	local function applyReveal()
		local reveal = dropdown.Reveal
		panel.BackgroundTransparency = 1 - reveal
		panelStroke.Transparency = 1 - reveal
		emptyText.TextTransparency = 1 - reveal
		for _, row in rows do applyRow(row) end
	end

	local function paint(animated)
		local preset = animated and "Fast" or false
		for _, row in rows do
			local selected = isSelected(row.Option)
			if animated then
				animate(row, "Sel", selected and 1 or 0, "Fast", { Step = function() applyRow(row) end })
			else
				snap(row, "Sel", selected and 1 or 0)
				applyRow(row)
			end
			place(row.Text, "Position", Offset(selected and 17 or 8, row.TextY), animated, "Smooth")
			refresh(row.Text, preset)
			refresh(row.Button, preset)
		end
		setText(value, caption())
	end

	local function rebuild()
		for _, row in rows do row.Button:Destroy() end
		rows = {}
		local count = #dropdown.Options
		for index, option in dropdown.Options do
			local row = { Option = option, Sel = 0, Hov = 0, Hovering = false }
			row.Button = new("TextButton", {
				Bg = function() return row.Hovering and Current.Inline or Current.Tab end,
				BackgroundTransparency = 1, Position = Offset(0, (index - 1) * Metrics.ListRowH), Size = Dim2(1, 0, 0, Metrics.ListRowH),
				Radius = (index == 1 or index == count) and Metrics.Radius or nil,
			}, list)
			row.Bar = new("Frame", { Bg = "Accent", BackgroundTransparency = 1, Position = Offset(7, 6), Size = Offset(2, 12) }, row.Button)
			row.Text = label(row.Button, {
				Text = tostring(option), X = 8, TextSize = 13, RowH = Metrics.ListRowH, Right = 18, Truncate = Enum.TextTruncate.AtEnd, TextTransparency = 1,
				Fg = function() return isSelected(option) and Current.Text or Current.InactiveText end,
			})
			row.TextY = row.Text.Position.Y.Offset
			local function step() applyRow(row) end
			hoverable(row.Button, function()
				row.Hovering = true
				refresh(row.Button)
				animate(row, "Hov", 1, "Fast", { Step = step })
			end, function()
				row.Hovering = false
				refresh(row.Button)
				animate(row, "Hov", 0, "Fast", { Step = step })
			end)
			row.Button.MouseButton1Click:Connect(function()
				if dropdown.Multi then
					dropdown.Value[option] = not dropdown.Value[option] or nil
					paint(true)
					fire(dropdown.Callback, table.clone(dropdown.Value))
				else
					dropdown:Set(option)
					dropdown:Toggle(false)
				end
			end)
			table.insert(rows, row)
		end
		list.CanvasSize = Offset(0, count * Metrics.ListRowH)
		emptyText.Visible = count == 0
		paint(false)
	end

	local function measure()
		panelH = math.clamp(#dropdown.Options, 1, options.MaxRows or 10) * Metrics.ListRowH
	end

	-- Called each frame while open, so the panel stays attached while the page scrolls or the window moves.
	local function follow()
		local p, s = input.AbsolutePosition, input.AbsoluteSize
		local screen = win.Screen.AbsolutePosition.Y + win.Screen.AbsoluteSize.Y
		flipped = p.Y + s.Y + 6 + panelH > screen - 8 and p.Y - 6 - panelH > win.Screen.AbsolutePosition.Y + 8
		local goal = toLayer(Vec2(p.X, flipped and p.Y - 6 or p.Y + s.Y + 6))
		panel.AnchorPoint = flipped and Vec2(0, 1) or Vec2(0, 0)
		panel.Position = Offset(goal.X, goal.Y)
	end
	dropdown.Follow = follow

	function dropdown:Toggle(open)
		if open == nil then open = not dropdown.Open end
		if open == dropdown.Open then return end
		dropdown.Open = open
		refresh(stroke)
		local width = input.AbsoluteSize.X
		if open then
			if win.OpenDropdown and win.OpenDropdown ~= dropdown then win.OpenDropdown:Toggle(false) end
			win.OpenDropdown = dropdown
			measure()
			follow()
			panel.Visible = true
			panel.Size = Offset(width, panelH)
			animate(dropdown, "Reveal", 1, "Fast", { Step = applyReveal })
			local selectedIndex = not dropdown.Multi and table.find(dropdown.Options, dropdown.Value)
			local furthest = math.max(0, #dropdown.Options * Metrics.ListRowH - panelH)
			list.CanvasPosition = Vec2(0, selectedIndex and math.clamp(floor((selectedIndex - 1) * Metrics.ListRowH - (panelH - Metrics.ListRowH) / 2), 0, furthest) or 0)
			for index, row in rows do
				local y = (index - 1) * Metrics.ListRowH
				row.Button.Position = Offset(0, y + 6)
				task.delay(math.min(index, 10) * 0.012, function()
					if row.Button.Parent then place(row.Button, "Position", Offset(0, y), dropdown.Open, "Smooth") end
				end)
			end
		else
			if win.OpenDropdown == dropdown then win.OpenDropdown = nil end
			animate(dropdown, "Reveal", 0, "Fast", {
				Step = applyReveal,
				Done = function() panel.Visible = false end,
			})
		end
	end

	function dropdown:Set(newValue, silent)
		if dropdown.Multi then
			dropdown.Value = {}
			for _, option in newValue do dropdown.Value[option] = true end
		else
			dropdown.Value = newValue
		end
		paint(true)
		if not silent then fire(dropdown.Callback, dropdown.Multi and table.clone(dropdown.Value) or newValue) end
	end

	function dropdown:SetOptions(newOptions)
		dropdown.Options = newOptions
		rebuild()
		if dropdown.Open then
			measure()
			panel.Size = Offset(input.AbsoluteSize.X, panelH)
		end
	end

	dropdown.Input, dropdown.Panel = input, panel
	input.MouseButton1Click:Connect(function()
		-- The press that closes an open list must not reopen it on release.
		if win.DropdownClosedBy == input and os.clock() - win.DropdownClosedAt < 0.25 then return end
		dropdown:Toggle()
	end)
	rebuild()
	return dropdown
end

function Section:Dropdown(options)
	local item = self:_item(Metrics.DropdownH, "Dropdown", options.Name)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	label(item.Frame, { Text = options.Name, Truncate = Enum.TextTruncate.AtEnd })
	options.Y = Metrics.DropdownH - Metrics.InputH
	local dropdown = buildDropdown(self.Window, item.Frame, options)
	dropdown.Item = item
	register(self, dropdown, options, item)
	return dropdown
end

function Section:Button(options)
	local item = self:_item(Metrics.ButtonH, "Button", options.Name)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	local win = self.Window
	local button = new("TextButton", { Position = Offset(1, 1), Size = Dim2(1, -2, 0, Metrics.ButtonH - 2), Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0 }, item.Frame)
	interactive(button, "Element", "HoveredElement", "Inline")
	addGradient(button)
	local _, setWidth = centeredLabel(button, trackWidth(win), { Text = options.Name, TextSize = 13, RowH = Metrics.ButtonH - 2 })
	table.insert(win.ResizeJobs, function() setWidth(trackWidth(win)) end)
	local object = { Item = item, Instance = button, Callback = options.Callback }
	button.MouseButton1Click:Connect(function() fire(object.Callback) end)
	return object
end

function Section:Textbox(options)
	local item = self:_item(Metrics.InputH, "Textbox", options.Name or options.Placeholder)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	local frame = new("Frame", { Bg = "Element", Position = Offset(1, 1), Size = Dim2(1, -2, 0, Metrics.InputH - 2), Radius = Metrics.Radius, Border = "Outline" }, item.Frame)
	addGradient(frame)
	local box = new("TextBox", {
		Fg = "Text", PlaceholderText = options.Placeholder or options.Name or "", Text = options.Default or "", TextSize = 13,
		Position = Offset(7, capOffset(Metrics.InputH - 2, 13)), Size = Dim2(1, -14, 0, 18), ClearTextOnFocus = false,
	}, frame)
	bind(box, "PlaceholderColor3", "InactiveText")
	local object = { Item = item, Instance = box, Value = box.Text, Callback = options.Callback }

	-- Optional inline action button that sits inside the right end of the field while text exists.
	local actionButton, actionText, actionWidth = nil, nil, 0
	local function updateAction()
		if not actionButton then return end
		local show = box.Text ~= ""
		if actionButton.Visible ~= show then actionButton.Visible = show end
		box.Size = Dim2(1, -14 - (show and actionWidth + 6 or 0), 0, 18)
	end
	local function fitAction()
		if not actionButton then return end
		-- A width-10 unwrapped label still reports the full text width, which sizes the pill.
		local measured = math.max(math.ceil(actionText.TextBounds.X), 14)
		actionWidth = math.max(44, measured + 16)
		actionButton.Size = Offset(actionWidth, 20)
		actionText.Size = Offset(measured + 1, 20)
		actionText.Position = Offset(floor((actionWidth - measured) / 2), actionText.Position.Y.Offset)
		updateAction()
	end
	if options.Action then
		actionButton = new("TextButton", {
			Bg = "Accent", AnchorPoint = Vec2(1, 0), Position = Dim2(1, -4, 0, floor((Metrics.InputH - 2 - 20) / 2)),
			Size = Offset(60, 20), Radius = Metrics.Radius, Visible = false, ZIndex = 2,
		}, frame)
		actionText = label(actionButton, {
			Text = options.Action.Text or "Create", TextSize = 11, RowH = 20, W = 10, Fg = function() return RGB(0, 0, 0) end,
		})
		actionText:GetPropertyChangedSignal("TextBounds"):Connect(fitAction)
		fitAction()
		addTooltip(self.Window, actionButton, options.Action.Description or options.Action.Tooltip)
		hoverable(actionButton, function() animate(actionButton, "BackgroundTransparency", 0.12, "Fast") end, function() animate(actionButton, "BackgroundTransparency", 0, "Fast") end)
		actionButton.MouseButton1Down:Connect(function() animate(actionButton, "BackgroundTransparency", 0.24, "Fast") end)
		actionButton.MouseButton1Up:Connect(function() animate(actionButton, "BackgroundTransparency", 0.12, "Fast") end)
		actionButton.MouseButton1Click:Connect(function()
			if box.Text ~= "" then fire(options.Action.Callback, box.Text) end
		end)
		box:GetPropertyChangedSignal("Text"):Connect(updateAction)
		updateAction()
	end
	if options.MaxLength then
		local limit = options.MaxLength
		box:GetPropertyChangedSignal("Text"):Connect(function()
			if #box.Text > limit then box.Text = string.sub(box.Text, 1, limit) end
		end)
	end

	function object:Set(text, silent)
		text = tostring(text)
		if options.MaxLength and #text > options.MaxLength then text = string.sub(text, 1, options.MaxLength) end
		local changed = text ~= object.Value
		box.Text = text
		object.Value = text
		updateAction()
		if changed and not silent then fire(object.Callback, text) end
	end
	local stroke = frame:FindFirstChildOfClass("UIStroke")
	local focused = false
	bind(stroke, "Color", function() return focused and Current.Accent or Current.Outline end)
	box.Focused:Connect(function() focused = true; refresh(stroke) end)
	box.FocusLost:Connect(function()
		focused = false
		refresh(stroke)
		object:Set(box.Text)
	end)
	register(self, object, options, item)
	return object
end

function Section:Listbox(options)
	local height = options.Height or 177
	local item = self:_item(height, "Listbox", options.Name, false)
	addTooltip(self.Window, item.Frame, options.Description or options.Tooltip)
	local frame = new("ScrollingFrame", {
		Bg = "Inline", Position = Offset(1, 1), Size = Dim2(1, -2, 0, height - 2), Radius = Metrics.Radius, Border = "Outline",
		ScrollBarThickness = 0, CanvasSize = Offset(0, 0),
	}, item.Frame)
	local listbox = { Options = {}, Value = nil, Item = item, Callback = options.Callback }
	local rows = {}
	local emptyText = label(frame, { Fg = "InactiveText", Text = options.Empty or "Nothing here yet", TextSize = 13, X = 10, Y = 2, RowH = Metrics.ListRowH, Right = 8 })

	local function paint(animated)
		local preset = animated and "Fast" or false
		for _, row in rows do
			local selected = listbox.Value == row.Option
			refresh(row.Text, preset)
			place(row.Text, "Position", Offset(selected and 17 or 8, row.TextY), animated, "Smooth")
			place(row.Bar, "BackgroundTransparency", selected and 0 or 1, animated, "Fast")
		end
	end

	function listbox:Set(value, silent)
		listbox.Value = value
		paint(true)
		if not silent then fire(listbox.Callback, value) end
	end

	function listbox:SetOptions(optionsList)
		for _, row in rows do row.Button:Destroy() end
		rows, listbox.Options = {}, optionsList
		for index, option in optionsList do
			local row = { Option = option }
			row.Button = new("TextButton", {
				Bg = "HoveredElement", BackgroundTransparency = 1, Position = Offset(2, 2 + (index - 1) * Metrics.ListRowH),
				Size = Dim2(1, -4, 0, Metrics.ListRowH), Radius = Metrics.SmallRadius,
			}, frame)
			NoFade[row.Button] = true
			row.Bar = new("Frame", { Bg = "Accent", BackgroundTransparency = 1, Position = Offset(6, 6), Size = Offset(2, 12) }, row.Button)
			row.Text = label(row.Button, {
				Text = option, X = 8, TextSize = 13, RowH = Metrics.ListRowH, Right = 18, Truncate = Enum.TextTruncate.AtEnd,
				Fg = function() return listbox.Value == option and Current.Text or Current.InactiveText end,
			})
			row.TextY = row.Text.Position.Y.Offset
			hoverable(row.Button, function() animate(row.Button, "BackgroundTransparency", 0, "Fast") end, function() animate(row.Button, "BackgroundTransparency", 1, "Fast") end)
			row.Button.MouseButton1Click:Connect(function() listbox:Set(option) end)
			table.insert(rows, row)
		end
		frame.CanvasSize = Offset(0, 4 + #optionsList * Metrics.ListRowH)
		emptyText.Visible = #optionsList == 0
		paint(false)
	end

	listbox:SetOptions(options.Options or {})
	return listbox
end

function Section:_beginDrag()
	-- A locked menu keeps its layout: sections stay in their columns.
	if self.Window.Locked or self.Dropping then return end
	local win, start = self.Window, mousePos()
	local grab = start - self.Root.AbsolutePosition
	local stroke = self.Card:FindFirstChildOfClass("UIStroke")
	local lifted, ghost, ghostFader = false, nil, nil

	local function slotPosition(column)
		return column.Scroll.AbsolutePosition + Vec2(0, self.Y - column.Scroll.CanvasPosition.Y)
	end

	local function targetFor(point)
		local page = self.Tab
		local left, right = page.Columns[1], page.Columns[2]
		local boundary = (left.Scroll.AbsolutePosition.X + left.Scroll.AbsoluteSize.X + right.Scroll.AbsolutePosition.X) / 2
		local column = point.X < boundary and left or right
		local current = table.find(column.Sections, self)
		local index = 1
		for position, other in column.Sections do
			if other ~= self then
				local middle = column.Scroll.AbsolutePosition.Y - column.Scroll.CanvasPosition.Y + other.Y + other.TotalH / 2
				-- A dead zone either side of each midpoint stops sections trading places repeatedly.
				local bias = (current and position < current) and -14 or 14
				if point.Y > middle + bias then index += 1 end
			end
		end
		return column, index
	end

	local function lift()
		lifted = true
		self.Dragging = true
		win:CloseFloating()
		local absolute, size = self.Root.AbsolutePosition, self.Root.AbsoluteSize
		local layer = toLayer(absolute)
		self.Root.Parent = win.DragLayer
		self.Root.Size = Offset(size.X, self.TotalH)
		self.Root.Position = Offset(layer.X, layer.Y)
		refresh(stroke)
		ghost = new("Frame", {
			Bg = "Accent", BackgroundTransparency = 0.92, Radius = Metrics.CardRadius, Border = "Accent",
			Position = Offset(layer.X, layer.Y), Size = Offset(size.X, self.TotalH), ZIndex = -1,
		}, win.DragLayer)
		ghostFader = newFader(ghost)
		ghost.Visible = false
		ghostFader:Show(nil, "Fast")
	end

	local function move(point)
		if not lifted then
			if (point - start).Magnitude < 5 then return end
			lift()
		end
		local goal = toLayer(point - grab)
		animate(self.Root, "Position", Offset(goal.X, goal.Y), "Follow")
		local column, index = targetFor(point)
		local current = table.find(column.Sections, self)
		if column ~= self.Column or current ~= index then
			local previous = self.Column
			table.remove(previous.Sections, table.find(previous.Sections, self))
			table.insert(column.Sections, math.min(index, #column.Sections + 1), self)
			self.Column = column
			if previous ~= column then previous:Layout(true) end
			column:Layout(true)
		end
	end

	local function frame(point)
		if not lifted then return end
		-- Scroll the column while the pointer rests near its top or bottom edge.
		local column = self.Column
		local scroll = column.Scroll
		local top, bottom = scroll.AbsolutePosition.Y, scroll.AbsolutePosition.Y + scroll.AbsoluteSize.Y
		if point.X >= scroll.AbsolutePosition.X and point.X <= scroll.AbsolutePosition.X + scroll.AbsoluteSize.X then
			if point.Y < top + 36 then column:ScrollTo(column.Target - 8)
			elseif point.Y > bottom - 36 then column:ScrollTo(column.Target + 8) end
		end
		local slot = toLayer(slotPosition(column))
		animate(ghost, "Position", Offset(slot.X, slot.Y), "Smooth")
	end

	beginDrag(move, function()
		if not lifted then return end
		local column = self.Column
		column:Layout(true)
		self.Dragging = false
		self.Dropping = true
		refresh(stroke)
		local goal = toLayer(slotPosition(column))
		local doomed = ghost
		ghostFader:Hide(function() doomed:Destroy() end)
		animate(self.Root, "Position", Offset(goal.X, goal.Y), "Smooth", {
			Done = function()
				self.Dropping = false
				self.Root.Parent = column.Scroll
				self.Root.Size = Dim2(1, 0, 0, self.TotalH)
				self.Root.Position = Offset(0, self.Y)
			end,
		})
	end, frame)
end

-------------------------------------------------------------------------------
-- Tab
-------------------------------------------------------------------------------

-- Two scroll columns and their edge fades for one page (main tab or sub-tab).
local function makeColumns(win, owner, page)
	owner.Columns = {}
	for index = 1, 2 do
		local scroll = new("ScrollingFrame", {
			Position = Offset(Metrics.Pad + (index - 1) * (win.ColumnW + Metrics.Pad), 0),
			Size = Dim2(0, win.ColumnW, 1, 0), ScrollBarThickness = 0, CanvasSize = Offset(0, 0),
			ScrollingEnabled = not UserInputService.MouseEnabled, ClipsDescendants = true,
		}, page)
		local column = setmetatable({ Scroll = scroll, Sections = {}, Target = 0, ContentH = 0, Tab = owner, Index = index, ShowTop = false, ShowBottom = false }, Column)
		local function edge(position, rotation)
			local frame = new("Frame", { Bg = "Tab", BackgroundTransparency = 1, Position = position, Size = Offset(win.ColumnW, 14), ZIndex = 4 }, page)
			new("UIGradient", { Rotation = rotation, Transparency = NumberSequence.new(1, 0) }, frame)
			return frame
		end
		local edgeX = Metrics.Pad + (index - 1) * (win.ColumnW + Metrics.Pad)
		column.FadeTop, column.FadeBottom = edge(Offset(edgeX, 0), 270), edge(Dim2(0, edgeX, 1, -14), 90)
		table.insert(win.Columns, column)
		owner.Columns[index] = column
	end
end

-- Sub-tabs are nested rows in the sidebar, shown only while their parent tab is selected.
-- Each one still owns a full two-column page inside the parent tab's page.
function Tab:Subtab(options)
	if self.Host then return self.Host:Subtab(options) end
	local win = self.Window
	if not self.Subtabs then self.Subtabs = {} end
	if #self.Subtabs == 0 then
		-- Plain tabs keep their columns directly on the page; once sub-tabs exist the pages take over.
		for _, column in self.Columns do
			column.Scroll.Visible = false
			column.FadeTop.Visible = false
			column.FadeBottom.Visible = false
		end
	end
	local subtab = setmetatable({
		Window = win, Host = self, Name = self.Name .. "/" .. options.Name, Index = #self.Subtabs + 1,
		Label = options.Name, IconName = options.Icon or "cube", Description = options.Description or "",
		Columns = {},
	}, Tab)
	table.insert(self.Subtabs, subtab)
	subtab.Page = new("Frame", { Name = options.Name, Size = Dim2(1, 0, 1, 0), Visible = false }, self.Page)
	makeColumns(win, subtab, subtab.Page)

	if self.Button then
		local rowH = Metrics.SubTabH
		local button = new("TextButton", {
			Bg = "Inline", BackgroundTransparency = 1,
			Position = Offset(win.TabX + Metrics.SubTabIndent, self.Y + Metrics.TabH + 2),
			Size = Offset(win.TabW - Metrics.SubTabIndent, rowH), Radius = Metrics.PillRadius, Visible = false, ZIndex = 2,
		}, win.Sidebar)
		local stroke = new("UIStroke", { ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Thickness = 1, Transparency = 1 }, button)
		bind(stroke, "Color", "Outline")
		local color = function()
			return (self.Active == subtab or subtab.Hovering) and Current.Text or Current.InactiveText
		end
		local icon = makeIcon(button, options.Icon or "cube", 12, color, "Inline", { Position = Offset(8, floor((rowH - 12) / 2)) })
		local text = label(button, { Text = options.Name, TextSize = 12, X = 24, RowH = rowH, Fg = color, Right = 8, Truncate = Enum.TextTruncate.AtEnd })
		subtab.Button, subtab.Icon, subtab.Text, subtab.Stroke = button, icon, text, stroke
		function subtab.Paint()
			local active = self.Active == subtab
			animate(button, "BackgroundTransparency", active and 0 or (subtab.Hovering and 0.55 or 1), "Fast")
			animate(stroke, "Transparency", active and 0 or 1, "Fast")
			icon.Update()
			refresh(text)
		end
		hoverable(button, function() subtab.Hovering = true; subtab.Paint() end, function() subtab.Hovering = false; subtab.Paint() end)
		button.MouseButton1Click:Connect(function() self:SelectSubtab(subtab) end)
		addTooltip(win, button, options.Tooltip or options.Description, true)
	end
	win:_layoutSidebar(true)
	if not self.Active then self:SelectSubtab(subtab) end
	return subtab
end

function Tab:SelectSubtab(subtab)
	if self.Host then return self.Host:SelectSubtab(subtab) end
	if not subtab or subtab.Host ~= self or self.Active == subtab then return end
	local previous = self.Active
	self.Active = subtab
	if previous then
		previous.Page.Visible = false
		if previous.Paint then previous.Paint() end
	end
	subtab.Page.Visible = true
	if subtab.Paint then subtab.Paint() end
end

function Tab:Section(options)
	local win = self.Window
	local column = self.Columns[options.Side or 1]
	local headerH = Metrics.HeaderH
	local root = new("Frame", { Name = options.Name, Size = Dim2(1, 0, 0, headerH) }, column.Scroll)
	local header = new("TextButton", { Size = Dim2(1, 0, 0, headerH - 8) }, root)
	local hovering = false
	local titleColor = function() return hovering and Current.Text or Current.InactiveText end
	local icon = makeIcon(header, options.Icon or "cube", 16, titleColor, "Tab")
	local title = label(header, { Text = options.Name, X = 27, Fg = titleColor, Truncate = Enum.TextTruncate.AtEnd })
	local section
	local card = new("Frame", {
		Bg = "Inline", Active = true, Position = Offset(1, headerH + 1), Size = Dim2(1, -2, 0, 0),
		Radius = Metrics.CardRadius,
	}, root)
	glassable(win, card, 0.28)
	local stroke = new("UIStroke", { ApplyStrokeMode = Enum.ApplyStrokeMode.Border, Thickness = 1 }, card)
	bind(stroke, "Color", function() return section and section.Dragging and Current.Accent or Current.Outline end)
	local body = new("Frame", { Position = Offset(Metrics.Pad - 1, -1), Size = Dim2(1, -(Metrics.Pad - 1) * 2, 1, 2) }, card)
	section = setmetatable({
		Window = win, Tab = self, Column = column, Name = options.Name, Root = root, Card = card, Body = body,
		Items = {}, HeaderH = headerH, TotalH = headerH, CardH = 0, Y = 0, Dragging = false, Dropping = false, Title = title,
	}, Section)
	table.insert(column.Sections, section)
	table.insert(win.Sections, section)
	-- Descriptions stay out of the list; hovering the section header shows them in a tooltip.
	addTooltip(win, header, options.Tooltip or options.Description)
	hoverable(header, function() hovering = true; icon.Update(); refresh(title) end, function() hovering = false; icon.Update(); refresh(title) end)
	header.MouseButton1Down:Connect(function() section:_beginDrag() end)
	section:Layout(false)
	return section
end

-------------------------------------------------------------------------------
-- Window
-------------------------------------------------------------------------------

local function guiParent(screen)
	local ok = false
	if typeof(gethui) == "function" then
		ok = pcall(function() screen.Parent = gethui() end)
	end
	if not ok then
		ok = pcall(function() screen.Parent = game:GetService("CoreGui") end)
	end
	if not ok or not screen.Parent then
		screen.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	end
end

-- The strip above the pages mirrors the active tab: icon, name and description, right
-- up to the three corner buttons.
function Window:_setTabHeader(tab)
	local header = self.TabHeader
	if not header then return end
	if self.TabHeaderIcon then self.TabHeaderIcon.Root:Destroy() end
	local iconName = tab and tab.IconName or "cube"
	self.TabHeaderIcon = makeIcon(header, iconName, 16, "Accent", "Tab", { Position = Offset(Metrics.Pad + 4, 15), ZIndex = 2 })
	local description = tab and tab.Description or ""
	setText(self.TabHeaderTitle, tab and tab.Name or "")
	-- With no description the title alone is centred on the header's middle line.
	self.TabHeaderTitle.Position = Offset(Metrics.Pad + 28, (description ~= "" and 8 or 14) + capOffset(18, 14))
	setText(self.TabHeaderDesc, description)
end

-- Sidebar rows stay stacked in creation order. Sub-tabs of the selected tab open under
-- it and push every row below down; switching tabs folds the old group away again.
function Window:_layoutSidebar(animated)
	local offset = 0
	local open = (not self.SidebarCollapsed) and self.CurrentTab or nil
	local bottom = Metrics.FirstCategory
	local baseBottom, maxExtra = Metrics.FirstCategory, 0
	for _, entry in self.SidebarEntries do
		if entry.Kind == "Category" then
			local y = entry.BaseY + offset
			entry.Y = y
			place(entry.Label, "Position", Offset(Metrics.Pad, y), animated, "Smooth")
			if y + 12 > bottom then bottom = y + 12 end
			if entry.BaseY + 12 > baseBottom then baseBottom = entry.BaseY + 12 end
		else
			local tab = entry.Tab
			local top = entry.BaseY + offset
			tab.Y = top
			if entry.BaseY + Metrics.TabH > baseBottom then baseBottom = entry.BaseY + Metrics.TabH end
			if tab.Button then
				place(tab.Button, "Position", Offset(self.TabX, top), animated, "Smooth")
			end
			if tab.Subtabs and #tab.Subtabs > 0 then
				local expanded = tab == open
				for _, sub in tab.Subtabs do
					if sub.Button then
						if expanded then
							local sy = top + Metrics.TabH + 2 + (sub.Index - 1) * Metrics.SubTabPitch
							local target = Offset(self.TabX + Metrics.SubTabIndent, sy)
							sub.Y = sy
							sub.Button.Size = Offset(self.TabW - Metrics.SubTabIndent, Metrics.SubTabH)
							if not sub.Button.Visible then
								sub.Button.Position = target
								sub.Button.Visible = true
							else
								place(sub.Button, "Position", target, animated, "Smooth")
							end
						else
							sub.Button.Visible = false
						end
					end
				end
				local count = #tab.Subtabs
				local extra = count * Metrics.SubTabPitch
				if extra > maxExtra then maxExtra = extra end
				if expanded then
					offset += extra
					local last = top + Metrics.TabH + 2 + (count - 1) * Metrics.SubTabPitch + Metrics.SubTabH
					if last > bottom then bottom = last end
				end
			end
			if top + Metrics.TabH > bottom then bottom = top + Metrics.TabH end
		end
	end
	self.SidebarBottom = bottom
	-- Reserve room for the tallest sub-tab group so opening one never covers the profile footer.
	self.SidebarWorstBottom = baseBottom + maxExtra
end

function Window:Category(name)
	local y = self.SidebarY
	if self.SidebarHasTabs then
		y += Metrics.TabToCategory
	elseif self.SidebarAfterCategory then
		-- Two categories in a row keep their own pitch instead of stacking on one line.
		y += Metrics.CategoryPitch
	end
	local text = label(self.Sidebar, { Fg = "InactiveText", Text = name, TextSize = 9, X = Metrics.Pad, RowH = 12, Y = y - 6, Right = Metrics.Pad, Truncate = Enum.TextTruncate.AtEnd })
	table.insert(self.CategoryLabels, text)
	table.insert(self.SidebarEntries, { Kind = "Category", Label = text, BaseY = text.Position.Y.Offset })
	self.SidebarY = y
	self.SidebarHasTabs = false
	self.SidebarAfterCategory = true
	self:_layoutSidebar(false)
end

function Window:Tab(options)
	-- Hidden tabs (built-in settings) take no space in the sidebar and shift nothing.
	local hidden = options.Hidden == true
	-- A script-made "Settings" tab folds away: the real settings live on the hidden page.
	if not hidden and self.SettingsTab and options.Name == "Settings" then hidden = true end
	local y = self.SidebarY
	if not hidden then
		local gap = (self.SidebarAfterCategory or not self.SidebarHasTabs) and Metrics.CategoryToTab or Metrics.TabPitch
		y = self.SidebarY + gap
		self.SidebarAfterCategory, self.SidebarHasTabs = false, true
		self.SidebarY = y
	end

	local tab = setmetatable({
		Window = self, Name = options.Name, Y = y - Metrics.TabH / 2, Hidden = hidden,
		IconName = options.Icon or "cube", Description = options.Description or "", Subtabs = {},
	}, Tab)
	if not tab.Hidden then
		-- Honour the current sidebar state so a window created narrow (or collapsed early)
		-- places later tabs straight into the compact geometry.
		local collapsed = self.SidebarCollapsed
		local tabW = collapsed and Metrics.SidebarWMin - 12 or Metrics.TabW
		local iconX = collapsed and floor((tabW - 16) / 2) or 6
		local button = new("TextButton", { Position = Offset(self.TabX, tab.Y), Size = Offset(self.TabW, Metrics.TabH), ZIndex = 2 }, self.Sidebar)
		tab.Button = button
		local isActive = function() return self.CurrentTab == tab end
		local color = function() return (isActive() or tab.Hovering) and Current.Text or Current.InactiveText end
		local hole = function() return isActive() and Current.Inline or Current.Background end
		tab.Icon = makeIcon(button, options.Icon or "cube", 16, color, hole, { Position = Offset(iconX, floor((Metrics.TabH - 16) / 2)) })
		tab.Label = label(button, { Text = options.Name, X = 33, TextSize = 13, RowH = Metrics.TabH, Fg = color, Right = 6, Truncate = Enum.TextTruncate.AtEnd })
		tab.Label.Visible = not collapsed
		tab.LabelY = tab.Label.Position.Y.Offset
		addTooltip(self, button, options.Tooltip or options.Description, true)
		hoverable(button, function() tab.Hovering = true; tab.Paint() end, function() tab.Hovering = false; tab.Paint() end)
		button.MouseButton1Click:Connect(function() self:SelectTab(tab) end)
		table.insert(self.SidebarEntries, { Kind = "Tab", Tab = tab, BaseY = tab.Y })
		self:_layoutSidebar(false)
	end

	tab.Page = new("Frame", { Name = options.Name, Size = Dim2(1, 0, 1, 0), Visible = false }, self.Pages)
	makeColumns(self, tab, tab.Page)

	local function paint()
		-- Hidden tabs (settings behind the corner icon) have nothing to repaint.
		if not tab.Button then return end
		tab.Icon.Update()
		refresh(tab.Label)
		animate(tab.Label, "Position", Offset(tab.Hovering and self.CurrentTab ~= tab and 35 or 33, tab.LabelY), "Smooth")
	end
	tab.Paint = paint
	table.insert(self.Tabs, tab)
	if not self.CurrentTab and not tab.Hidden then self:SelectTab(tab, true) end
	return tab
end

-- Removes a tab's sidebar button; the page itself stays reachable from code.
function Window:_hideTabButton(tab)
	if tab.Button then
		tab.Button:Destroy()
		tab.Button, tab.Label, tab.Icon = nil, nil, nil
	end
	tab.Hidden = true
	local removed = false
	for index, entry in self.SidebarEntries do
		if entry.Tab == tab then
			table.remove(self.SidebarEntries, index)
			removed = true
			break
		end
	end
	if self.CurrentTab == tab then self.Indicator.Visible = false end
	if removed then self:_layoutSidebar(false) end
end

function Window:SelectTab(tab, instant)
	if self.CurrentTab == tab then return end
	local previous = self.CurrentTab
	self.CurrentTab = tab
	self:CloseFloating()
	self:_setTabHeader(tab)
	if previous then
		previous.Page.Visible = false
		previous.Paint()
	end
	tab.Page.Visible = true
	tab.Paint()
	-- Switching tabs opens this tab's sub-tabs and folds the previous group away.
	self:_layoutSidebar(not instant)
	-- The indicator only makes sense for tabs that live in the sidebar.
	if tab.Button then
		self.Indicator.Visible = true
		place(self.Indicator, "Position", Offset(self.TabX + 1, tab.Y + 1), not instant, "Soft")
	else
		self.Indicator.Visible = false
	end
	if not instant then
		self.Veil.BackgroundTransparency = 0
		animate(self.Veil, "BackgroundTransparency", 1, "Soft")
		tab.Page.Position = Offset(0, 10)
		animate(tab.Page, "Position", Offset(0, 0), "Soft")
	end
end

-- Columns of the page currently shown for a tab: the active sub-tab's, or the tab's own.
function Window:_tabColumns(tab)
	if tab.Active and tab.Active.Columns then return tab.Active.Columns end
	return tab.Columns
end

function Window:SetHotkeyActive(object, active)
	local entry = self.HotkeyEntries[object]
	local shouldShow = active and object.Key ~= nil
	if shouldShow and not entry then
		-- Accent bar ends at x = 3, text starts at x = 10, so the trailing pad is 7 as well.
		local frame = new("Frame", { Bg = "Background", Size = Offset(17, 24), Radius = Metrics.FloatRadius, Border = "Outline", Visible = false }, self.Hotkeys)
		new("Frame", { Bg = "Accent", Position = Offset(1, 5), Size = Offset(2, 14), Radius = Metrics.SmallRadius }, frame)
		local text = label(frame, { TextSize = 12, X = 10, RowH = 24, Weight = Enum.FontWeight.SemiBold })
		entry = { Frame = frame, Label = text, Fader = newFader(frame) }
		self.HotkeyEntries[object] = entry
		table.insert(self.HotkeyOrder, object)
		text:GetPropertyChangedSignal("TextBounds"):Connect(function()
			frame.Size = Offset(math.ceil(text.TextBounds.X) + 17, 24)
		end)
		setText(text, (object.Name or "Key") .. " - " .. keyName(object.Key))
		frame.Size = Offset(math.ceil(text.TextBounds.X) + 17, 24)
		frame.Position = Offset(-14, 32 * #self.HotkeyOrder + 1)
		entry.Fader:Show()
	elseif entry and shouldShow then
		setText(entry.Label, (object.Name or "Key") .. " - " .. keyName(object.Key))
		return
	elseif entry then
		self.HotkeyEntries[object] = nil
		table.remove(self.HotkeyOrder, table.find(self.HotkeyOrder, object))
		animate(entry.Frame, "Position", Offset(-14, entry.Frame.Position.Y.Offset), "Smooth")
		entry.Fader:Hide(function() entry.Frame:Destroy() end)
	else
		return
	end
	for index, key in self.HotkeyOrder do
		animate(self.HotkeyEntries[key].Frame, "Position", Offset(1, 32 * index + 1), "Settle")
	end
end

-- One soft built-in ping for toasts: brighter for confirmations, lower and gentler for warnings.
function Window:_playNotifySound(warning)
	if self.NotifySound == false then return end
	if self.NotifySound == nil then
		local ok, sound = pcall(function()
			local inst = Instance.new("Sound")
			inst.Name = "AngelNotify"
			inst.SoundId = "rbxasset://sounds/electronicpingshort.wav"
			inst.Volume = 0.35
			inst.Parent = SoundService
			return inst
		end)
		if not ok or not sound then
			self.NotifySound = false
			return
		end
		self.NotifySound = sound
	end
	local sound = self.NotifySound
	pcall(function()
		sound.PlaybackSpeed = warning and 0.82 or 1.18
		sound.TimePosition = 0
		sound:Play()
	end)
end

function Window:Notify(options)
	if type(options) == "string" then options = { Text = options } end
	if options.Sound ~= false then self:_playNotifySound(options.Icon == "x") end
	local frame = new("Frame", { Bg = "Background", Size = Offset(60, 28), Radius = Metrics.FloatRadius, Border = "Outline", Visible = false }, self.Notifications)
	makeIcon(frame, options.Icon or "check", 14, "Text", "Background", { Position = Offset(8, 7) })
	local text = label(frame, { Text = options.Text, TextSize = 12, X = 28, RowH = 28, W = 340, Truncate = Enum.TextTruncate.AtEnd })
	local entry = { Frame = frame, Fader = newFader(frame) }
	local function fit() frame.Size = Offset(math.min(math.ceil(text.TextBounds.X), 340) + 38, 28) end
	text:GetPropertyChangedSignal("TextBounds"):Connect(fit)
	fit()
	table.insert(self.NotifyStack, 1, entry)
	local function stack()
		local count = #self.NotifyStack
		for index, item in self.NotifyStack do
			local y = (count - index) * 36
			if not item.Placed then
				item.Placed = true
				item.Frame.Position = Offset(-36, y)
			end
			animate(item.Frame, "Position", Offset(0, y), "Settle")
		end
	end
	function entry.Dismiss()
		if entry.Gone then return end
		entry.Gone = true
		table.remove(self.NotifyStack, table.find(self.NotifyStack, entry))
		animate(frame, "Position", Offset(-36, frame.Position.Y.Offset), "Smooth")
		entry.Fader:Hide(function() frame:Destroy() end)
		stack()
	end
	stack()
	entry.Fader:Show()
	-- Rapid actions shouldn't bury the screen.
	if #self.NotifyStack > 6 then self.NotifyStack[#self.NotifyStack].Dismiss() end
	task.delay(options.Duration or 3, entry.Dismiss)
end

function Window:CloseFloating()
	if self.OpenDropdown then self.OpenDropdown:Toggle(false) end
	self:ClosePopup()
end

function Window:ClosePopup()
	local popup = self.ActivePopup
	if not popup then return end
	self.ActivePopup = nil
	self.LastPopupAnchor, self.LastPopupTime = popup.Anchor, os.clock()
	if popup.OnClose then popup.OnClose() end
	local position = popup.Frame.Position
	animate(popup.Frame, "Position", Offset(position.X.Offset, position.Y.Offset - 4), "Fast")
	popup.Fader:Hide()
end

function Window:_openPopup(popup, anchor, absolute)
	if self.LastPopupAnchor == anchor and os.clock() - self.LastPopupTime < 0.2 then return false end
	self:ClosePopup()
	local point = toLayer(absolute)
	local viewport, size = self.Screen.AbsoluteSize, popup.Frame.Size
	local x = math.clamp(floor(point.X), 8, math.max(8, viewport.X - size.X.Offset - 8))
	local y = math.clamp(floor(point.Y), 8, math.max(8, viewport.Y - size.Y.Offset - 8))
	popup.Anchor = anchor
	popup.Frame.Position = Offset(x, y - 6)
	animate(popup.Frame, "Position", Offset(x, y), "Settle")
	popup.Fader:Show()
	self.ActivePopup = popup
	return true
end

function Window:OpenKeybindMenu(chip, object)
	local menu = self.KeybindMenu
	menu.Target = object
	menu.Paint(false)
	local p, s = chip.AbsolutePosition, chip.AbsoluteSize
	self:_openPopup(menu, chip, Vec2(p.X, p.Y + s.Y + Metrics.Gap))
end

function Window:OpenPicker(swatch, color)
	local picker = self.Picker
	if self.LastPopupAnchor == swatch and os.clock() - self.LastPopupTime < 0.2 then return end
	local p, s = swatch.AbsolutePosition, swatch.AbsoluteSize
	picker.Target = color
	picker.Sync()
	self:_openPopup(picker, swatch, Vec2(p.X - 8, p.Y + s.Y + Metrics.Pad))
end

function Window:_clamped(target, x, y)
	local screen, size, anchor = self.Screen.AbsoluteSize, target.AbsoluteSize, target.AnchorPoint
	local keep = math.min(60, size.X)
	local left = math.clamp(x - anchor.X * size.X, keep - size.X, math.max(keep - size.X, screen.X - keep))
	local top = math.clamp(y - anchor.Y * size.Y, 0, math.max(0, screen.Y - 30))
	return Offset(round(left + anchor.X * size.X), round(top + anchor.Y * size.Y))
end

function Window:_modalPosition(offsetY)
	return Offset(floor((self.Width - 460) / 2), floor((self.Height - 380) / 2) + offsetY)
end

-- Sizes stay even so a centre anchor still lands on whole pixels.
local function evenClamp(value, minimum, maximum)
	local clamped = math.clamp(floor(value), minimum, math.max(minimum, maximum))
	return clamped - clamped % 2
end

-- The tab list and search box must both fit, however many tabs were added.
function Window:_minHeight()
	local bottom = math.max(self.SidebarBottom or 0, self.SidebarWorstBottom or 0)
	if bottom <= 0 then bottom = self.SidebarY + Metrics.TabH / 2 end
	local needed = math.ceil(bottom + Metrics.Gap + Metrics.ProfileH + Metrics.Pad)
	return evenClamp(math.max(self.MinSize.Y, needed + needed % 2), 0, math.huge)
end

-- Narrow windows fold the sidebar down to the logo and bare icons.
-- `fromLayout` is set when a window resize drives the state; manual calls re-flow the
-- columns themselves without forcing the sidebar back to the width-based state.
function Window:SetSidebarCollapsed(collapsed, fromLayout)
	if self.SidebarCollapsed == collapsed then return end
	self.SidebarCollapsed = collapsed
	self.ContentX = collapsed and Metrics.SidebarWMin + 1 or Metrics.ContentX
	local full, small = Metrics.SidebarW, Metrics.SidebarWMin
	-- Collapsed tabs become a centred square that only holds the icon.
	local tabW = collapsed and small - 12 or Metrics.TabW
	local tabX = collapsed and floor((small - tabW) / 2) or Metrics.Pad
	local iconX = collapsed and floor((tabW - 16) / 2) or 6
	self.TabX, self.TabW = tabX, tabW
	animate(self.Sidebar, "Size", Dim2(0, collapsed and small or full, 1, 0), "Smooth")
	animate(self.SidebarLine, "Position", Offset(collapsed and small or full, 0), "Smooth")
	self.Content.Position = Offset(self.ContentX, 0)
	self.Content.Size = Dim2(1, -self.ContentX, 1, 0)
	if self.Footer then
		animate(self.Footer, "Size", Offset(collapsed and 34 or full - Metrics.Pad * 2, Metrics.ProfileH), "Smooth")
		animate(self.Footer, "Position", Dim2(0, collapsed and floor((small - 34) / 2) or Metrics.Pad, 1, -(Metrics.Pad + Metrics.ProfileH)), "Smooth")
	end
	if self.Logo then
		animate(self.Logo.Root, "Position", Offset(collapsed and floor((small - 20) / 2) or Metrics.Pad, floor((Metrics.SidebarHeaderH - 20) / 2)), "Smooth")
	end
	self.TitleLabel.Visible = not collapsed
	for _, category in self.CategoryLabels do category.Visible = not collapsed end
	if self.ApplyProfileText then self:ApplyProfileText() end
	for _, tab in self.Tabs do
		if tab.Button then
			animate(tab.Button, "Size", Offset(tabW, Metrics.TabH), "Smooth")
			if tab.Icon then animate(tab.Icon.Root, "Position", Offset(iconX, floor((Metrics.TabH - 16) / 2)), "Smooth") end
			tab.Label.Visible = not collapsed
		end
	end
	-- Collapsed sidebars have no room for nested rows; layout also slides tabs back into place.
	self:_layoutSidebar(true)
	if self.CurrentTab and self.CurrentTab.Button then
		animate(self.Indicator, "Position", Offset(tabX + 1, self.CurrentTab.Y + 1), "Smooth")
	end
	animate(self.Indicator, "Size", Offset(tabW - 2, Metrics.TabH - 2), "Smooth")
	if not fromLayout then self:_applySize(self.Width, self.Height, true) end
end

function Window:_applySize(width, height, keepSidebar)
	self.Width, self.Height = width, height
	if not keepSidebar then self:SetSidebarCollapsed(width < Metrics.CollapseWidth, true) end
	self.ColumnW = (width - self.ContentX - Metrics.Pad * 3) / 2
	self.Holder.Size = Offset(width, height)
	for _, column in self.Columns do
		local x = Metrics.Pad + (column.Index - 1) * (self.ColumnW + Metrics.Pad)
		column.Scroll.Position = Offset(x, 0)
		column.Scroll.Size = Dim2(0, self.ColumnW, 1, 0)
		column.FadeTop.Position, column.FadeTop.Size = Offset(x, 0), Offset(self.ColumnW, 14)
		column.FadeBottom.Position, column.FadeBottom.Size = Dim2(0, x, 1, -14), Offset(self.ColumnW, 14)
		column:ClampScroll()
		if column.Scroll.CanvasPosition.Y > column.Target then
			snap(column.Scroll, "CanvasPosition", Vec2(0, column.Target))
		end
	end
	for _, job in self.ResizeJobs do job() end
	if self.Search and not self.Search.Open then self.Search.Modal.Position = self:_modalPosition(0) end
end

-- Resizes from code, keeping the window's top-left corner where it is.
function Window:SetSize(width, height)
	width = evenClamp(width, self.MinSize.X, math.huge)
	height = evenClamp(height, self:_minHeight(), math.huge)
	local position = self.Holder.Position
	snap(self.Holder, "Position", Offset(position.X.Offset + (width - self.Width) / 2, position.Y.Offset + (height - self.Height) / 2))
	self.Moved[self.Holder] = true
	self:_applySize(width, height)
end

function Window:_beginResize(axisX, axisY, onEnd)
	-- A locked menu keeps its layout, and the search modal owns the screen while open.
	if self.Locked or (self.Search and self.Search.Open) then return end
	self:CloseFloating()
	local start, startW, startH = mousePos(), self.Width, self.Height
	local minHeight = self:_minHeight()
	local position = self.Holder.Position
	local left, top = position.X.Offset - startW / 2, position.Y.Offset - startH / 2
	beginDrag(function(point)
		local delta, screen = point - start, self.Screen.AbsoluteSize
		local width = axisX == 1 and evenClamp(startW + delta.X, self.MinSize.X, screen.X - left - 4) or startW
		local height = axisY == 1 and evenClamp(startH + delta.Y, minHeight, screen.Y - top - 4) or startH
		if width == self.Width and height == self.Height then return end
		self.Moved[self.Holder] = true
		snap(self.Holder, "Position", Offset(left + width / 2, top + height / 2))
		self:_applySize(width, height)
	end, onEnd)
end

function Window:_buildResize()
	local hovering, resizing = 0, false
	local color = function() return (hovering > 0 or resizing) and Current.InactiveText or Current.Outline end
	local grip = makeIcon(self.Root, "grip", 12, color, "Tab", { AnchorPoint = Vec2(1, 1), Position = Dim2(1, -2, 1, -2), ZIndex = 15 })
	self.ResizeGrip = grip
	-- A locked menu hides its resize affordances entirely.
	grip.Root.Visible = not self.Locked
	local function handle(name, position, size, anchor, axisX, axisY)
		local button = new("TextButton", { Name = name, AnchorPoint = anchor, Position = position, Size = size, ZIndex = 16, Visible = not self.Locked }, self.Root)
		hoverable(button, function() hovering += 1; grip.Update() end, function() hovering -= 1; grip.Update() end)
		button.MouseButton1Down:Connect(function()
			resizing = true
			grip.Update()
			self:_beginResize(axisX, axisY, function()
				resizing = false
				grip.Update()
			end)
		end)
		table.insert(self.ResizeHandles, button)
	end
	handle("ResizeRight", Dim2(1, 3, 0, 12), Dim2(0, 6, 1, -30), Vec2(1, 0), 1, 0)
	handle("ResizeBottom", Dim2(0, 12, 1, 3), Dim2(1, -30, 0, 6), Vec2(0, 1), 0, 1)
	handle("ResizeCorner", Dim2(1, 3, 1, 3), Offset(18, 18), Vec2(1, 1), 1, 1)
end

function Window:_makeDraggable(handle, target, allowed)
	handle.InputBegan:Connect(function(input)
		if not isClick(input) then return end
		local start, origin = mousePos(), target.Position
		if allowed and not allowed(start) then return end
		beginDrag(function(point)
			local delta = point - start
			if delta.Magnitude < 1 and not self.Moved[target] then return end
			self.Moved[target] = true
			animate(target, "Position", self:_clamped(target, origin.X.Offset + delta.X, origin.Y.Offset + delta.Y), "Follow")
		end)
	end)
end

-- Input can reach the window background through anything above it, so check the pointer directly.
function Window:_overControl(point)
	if self.Search and self.Search.Open then return true end
	if self.OpenDropdown and inside(self.OpenDropdown.Panel, point) then return true end
	if self.ActivePopup and inside(self.ActivePopup.Frame, point) then return true end
	for _, button in self.CornerButtons do
		if inside(button, point) then return true end
	end
	for _, handle in self.ResizeHandles do
		if inside(handle, point) then return true end
	end
	for _, tab in self.Tabs do
		if tab.Button and inside(tab.Button, point) then return true end
	end
	if self.CurrentTab then
		for _, column in self:_tabColumns(self.CurrentTab) do
			if inside(column.Scroll, point) then
				for _, section in column.Sections do
					if inside(section.Root, point) then return true end
				end
			end
		end
	end
	return false
end

function Window:_popupFrame(width, height)
	local wrapper = new("Frame", { Size = Offset(width, height), Visible = false, Active = true }, self.Popups)
	-- A button, so nothing beneath the popup can take the click.
	local body = new("TextButton", { Bg = "Background", Size = Dim2(1, 0, 1, 0), Radius = Metrics.PopupRadius, Border = "Outline" }, wrapper)
	glassable(self, body, 0.22)
	addShadow(body, "Large")
	local controls = {}
	self:_makeDraggable(body, wrapper, function(point)
		for _, control in controls do
			if inside(control, point, 6) then return false end
		end
		return true
	end)
	return wrapper, body, controls
end

function Window:_buildKeybindMenu()
	local pad, gap, rowH = Metrics.Pad, Metrics.Gap, Metrics.InputH
	local width = 220
	local inner = width - pad * 2
	local half = (inner - gap) / 2
	local frame, body, controls = self:_popupFrame(width, pad * 2 + rowH * 2 + gap)
	local menu = { Frame = frame, Fader = newFader(frame), Target = nil }
	local pill = new("Frame", { Bg = "Accent", Size = Offset(half - 2, rowH - 2), Position = Offset(pad + half + gap + 1, pad + 1), Radius = Metrics.Radius, Border = "Outline" }, body)
	addGradient(pill)
	local onToggle = new("TextButton", { Position = Offset(pad, pad), Size = Offset(half, rowH), ZIndex = 2 }, body)
	local onToggleText = centeredLabel(onToggle, half, { Text = "On Toggle", RowH = rowH, Fg = function()
		return menu.Target and menu.Target.Mode == "Toggle" and RGB(0, 0, 0) or Current.InactiveText
	end })
	local onHold = new("TextButton", { Position = Offset(pad + half + gap, pad), Size = Offset(half, rowH), ZIndex = 2 }, body)
	local onHoldText = centeredLabel(onHold, half, { Text = "On Hold", RowH = rowH, Fg = function()
		return menu.Target and menu.Target.Mode == "Hold" and RGB(0, 0, 0) or Current.InactiveText
	end })
	local reset = new("TextButton", { Position = Offset(pad + 1, pad + rowH + gap + 1), Size = Offset(inner - 2, rowH - 2), Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0 }, body)
	interactive(reset, "Element")
	addGradient(reset)
	table.insert(controls, onToggle)
	table.insert(controls, onHold)
	table.insert(controls, reset)
	local center = floor(inner / 2)
	makeIcon(reset, "reset", 14, "Text", "Element", { Position = Offset(center - 32, 5) })
	label(reset, { Text = "Reset", X = center - 12, RowH = rowH - 2, W = 50 })

	function menu.Paint(animated)
		local target = menu.Target
		if not target then return end
		local x = target.Mode == "Hold" and pad + half + gap or pad
		place(pill, "Position", Offset(x + 1, pad + 1), animated, "Knob")
		-- The option under the white pill switches to black, the rest stay grey.
		refresh(onToggleText)
		refresh(onHoldText)
	end
	onToggle.MouseButton1Click:Connect(function()
		if menu.Target then menu.Target.Mode = "Toggle"; menu.Paint(true) end
	end)
	onHold.MouseButton1Click:Connect(function()
		if menu.Target then menu.Target.Mode = "Hold"; menu.Paint(true) end
	end)
	reset.MouseButton1Click:Connect(function()
		if menu.Target then menu.Target:Set(nil) end
		self:ClosePopup()
	end)
	self.KeybindMenu = menu
end

function Window:_buildPicker()
	local pad = Metrics.Pad
	local width = 250
	local fieldH, gap = 26, 6
	local svW, svH, barW = width - pad * 3 - 12, 150, 14
	local alphaY = pad + svH + pad
	local innerW = width - pad * 2 - 2
	local hexY = alphaY + barW + 8
	local rgbY = hexY + fieldH + gap
	local buttonY = rgbY + fieldH + gap
	local buttonH = 28
	local height = buttonY + buttonH + pad
	local frame, body, controls = self:_popupFrame(width, height)
	local picker = { Frame = frame, Fader = newFader(frame), Target = nil, H = 0, S = 0, V = 1, Alpha = 0, Dragging = false }

	local sv = new("Frame", { BackgroundTransparency = 0, Position = Offset(pad + 1, pad + 1), Size = Offset(svW - 2, svH - 2), Radius = Metrics.Radius, Border = "Outline" }, body)
	local white = new("Frame", { BackgroundTransparency = 0, BackgroundColor3 = Color3.new(1, 1, 1), Size = Dim2(1, 0, 1, 0), Radius = Metrics.Radius }, sv)
	new("UIGradient", { Transparency = NumberSequence.new(0, 1) }, white)
	local black = new("Frame", { BackgroundTransparency = 0, BackgroundColor3 = Color3.new(0, 0, 0), Size = Dim2(1, 0, 1, 0), Radius = Metrics.Radius }, sv)
	new("UIGradient", { Rotation = 90, Transparency = NumberSequence.new(1, 0) }, black)

	local function ringKnob(parent)
		local size = Metrics.PickerKnob
		local knob = new("Frame", { Name = "Knob", BackgroundTransparency = 0, AnchorPoint = Vec2(0.5, 0.5), Size = Offset(size, size), Radius = FULL, ZIndex = 3 }, parent)
		local ring = new("UIStroke", { Thickness = 2 }, knob)
		bind(ring, "Color", "Text")
		addShadow(knob, "PickerKnob")
		return knob
	end
	local svKnob = ringKnob(sv)
	picker.SVKnob = svKnob
	-- The knob's centre travels 6px inside each edge, matching the original.
	local INSET = (Metrics.PickerKnob + 4) / 2 - 1
	local function along(scale) return round(INSET - INSET * 2 * scale) end
	local function fromPointer(position, origin, length)
		return clamp01((position - origin - INSET) / (length - INSET * 2))
	end

	local hue = new("Frame", { BackgroundTransparency = 0, BackgroundColor3 = Color3.new(1, 1, 1), Position = Offset(pad + svW + 9, pad + 1), Size = Offset(barW - 2, svH - 2), Radius = Metrics.Radius, Border = "Outline" }, body)
	local keys = {}
	for index = 0, 6 do
		table.insert(keys, ColorSequenceKeypoint.new(index / 6, Color3.fromHSV((index / 6) % 1, 1, 1)))
	end
	new("UIGradient", { Rotation = 90, Color = ColorSequence.new(keys) }, hue)
	local hueKnob = ringKnob(hue)

	local alphaBar = new("Frame", { Bg = "Background", Position = Offset(pad + 1, alphaY + 1), Size = Offset(innerW, barW - 2), Radius = Metrics.Radius, Border = "Outline" }, body)
	-- A CanvasGroup is the only container whose UICorner clips its children, so the square
	-- checker cells stay inside the rounded ends.
	local alphaClip = new("CanvasGroup", { Name = "AlphaClip", BackgroundTransparency = 0, BackgroundColor3 = Color3.new(1, 1, 1), Size = Dim2(1, 0, 1, 0), Radius = Metrics.Radius }, alphaBar)
	for column = 0, math.ceil(innerW / 4) do
		for row = 0, 2 do
			if (column + row) % 2 == 1 then
				new("Frame", { BackgroundTransparency = 0, BackgroundColor3 = RGB(190, 190, 190), Position = Offset(column * 4, row * 4), Size = Offset(4, 4) }, alphaClip)
			end
		end
	end
	local alphaFill = new("Frame", { BackgroundTransparency = 0, Size = Dim2(1, 0, 1, 0) }, alphaClip)
	new("UIGradient", { Transparency = NumberSequence.new(0, 1) }, alphaFill)
	local alphaKnob = ringKnob(alphaBar)

	for _, control in { sv, hue, alphaBar } do table.insert(controls, control) end

	-- HEX and RGB inputs share one look: dark field, accent outline while focused.
	local focused = {}
	local function makeField(x, y, w, prefix, placeholder)
		local box = new("Frame", { Bg = "Element", Position = Offset(x, y), Size = Offset(w, fieldH), Radius = Metrics.Radius, Border = "Outline" }, body)
		addGradient(box)
		local stroke = box:FindFirstChildOfClass("UIStroke")
		bind(stroke, "Color", function() return focused[box] and Current.Accent or Current.Outline end)
		if prefix then
			label(box, { Fg = "InactiveText", Text = prefix, TextSize = 10, X = 6, RowH = fieldH })
		end
		local offsetX = prefix and 15 or 6
		local input = new("TextBox", {
			Fg = "Text", Text = "", PlaceholderText = placeholder or "", TextSize = 12, ClearTextOnFocus = false,
			Position = Offset(offsetX, capOffset(fieldH, 12)), Size = Dim2(1, -offsetX - 6, 0, 14),
		}, box)
		bind(input, "PlaceholderColor3", "InactiveText")
		input.Focused:Connect(function() focused[box] = true; refresh(stroke) end)
		input.FocusLost:Connect(function() focused[box] = nil; refresh(stroke) end)
		table.insert(controls, box)
		return input, box
	end
	local hexInput, hexFrame = makeField(pad + 1, hexY, innerW, nil, "#RRGGBB")
	local rgbW = floor((innerW - gap * 2) / 3)
	local rInput, rFrame = makeField(pad + 1, rgbY, rgbW, "R", "255")
	local gInput, gFrame = makeField(pad + 1 + rgbW + gap, rgbY, rgbW, "G", "255")
	local bInput, bFrame = makeField(pad + 1 + (rgbW + gap) * 2, rgbY, rgbW, "B", "255")

	local buttonW = floor((innerW - gap * 2) / 3)
	local function actionButton(index, text)
		local button = new("TextButton", {
			Position = Offset(pad + 1 + (buttonW + gap) * (index - 1), buttonY),
			Size = Offset(buttonW, buttonH), Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0,
		}, body)
		interactive(button, "Element", "HoveredElement", "Inline")
		addGradient(button)
		centeredLabel(button, buttonW, { Text = text, TextSize = 12, RowH = buttonH - 2 })
		table.insert(controls, button)
		return button
	end
	local copyButton = actionButton(1, "Copy")
	local pasteButton = actionButton(2, "Paste")

	-- Rainbow is a toggle: while active the button turns white with black text.
	local rainbowButton = new("TextButton", {
		Position = Offset(pad + 1 + (buttonW + gap) * 2, buttonY),
		Size = Offset(buttonW, buttonH), Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0,
	}, body)
	addGradient(rainbowButton)
	table.insert(controls, rainbowButton)
	local rainbowLabel = centeredLabel(rainbowButton, buttonW, { Text = "Rainbow", TextSize = 12, RowH = buttonH - 2 })
	local rainbowHover = false
	hoverable(rainbowButton, function() rainbowHover = true; refresh(rainbowButton); refresh(rainbowLabel) end, function() rainbowHover = false; refresh(rainbowButton); refresh(rainbowLabel) end)
	bind(rainbowButton, "BackgroundColor3", function()
		if picker.Target and picker.Target.Rainbow then return rainbowHover and Current.Gradient or Current.Accent end
		return rainbowHover and Current.HoveredElement or Current.Element
	end)
	bind(rainbowLabel, "TextColor3", function()
		if picker.Target and picker.Target.Rainbow then return RGB(0, 0, 0) end
		return rainbowHover and Current.Text or Current.InactiveText
	end)
	local function refreshRainbow()
		refresh(rainbowButton, false)
		refresh(rainbowLabel, false)
	end
	picker.RefreshRainbow = refreshRainbow

	local function paint()
		local color = Color3.fromHSV(picker.H, picker.S, picker.V)
		local pure = Color3.fromHSV(picker.H, 1, 1)
		sv.BackgroundColor3 = pure
		svKnob.BackgroundColor3 = color
		svKnob.Position = Dim2(picker.S, along(picker.S), 1 - picker.V, along(1 - picker.V))
		hueKnob.Position = Dim2(0.5, 0, picker.H, along(picker.H))
		hueKnob.BackgroundColor3 = pure
		alphaFill.BackgroundColor3 = color
		alphaKnob.Position = Dim2(picker.Alpha, along(picker.Alpha), 0.5, 0)
		alphaKnob.BackgroundColor3 = color
		if not focused[hexFrame] then hexInput.Text = colorToHex(color) end
		if not focused[rFrame] then rInput.Text = tostring(round(color.R * 255)) end
		if not focused[gFrame] then gInput.Text = tostring(round(color.G * 255)) end
		if not focused[bFrame] then bInput.Text = tostring(round(color.B * 255)) end
	end

	local function commit()
		local target = picker.Target
		local value = Color3.fromHSV(picker.H, picker.S, picker.V)
		if target and target.Rainbow then
			target.RainbowHue, target.RainbowS, target.RainbowV = picker.H, picker.S, picker.V
		end
		paint()
		if target then target:Set(value, picker.Alpha, false, true) end
	end

	local function applyColor(color)
		local h, s, v = color:ToHSV()
		if s > 0 and v > 0 then picker.H = h end
		picker.S, picker.V = s, v
		commit()
	end

	function picker.Sync()
		local target = picker.Target
		if not target then return end
		local h, s, v = target.Value:ToHSV()
		if s > 0 and v > 0 then picker.H = h end
		picker.S, picker.V, picker.Alpha = s, v, target.Alpha or 0
		paint()
		refreshRainbow()
	end

	hexInput.FocusLost:Connect(function()
		if not picker.Target then return end
		local color = parseColorText(hexInput.Text)
		if color then applyColor(color) else paint() end
	end)
	local function readChannel(input, fallback)
		local number = tonumber(string.match(input.Text, "%d+") or "")
		if not number then return fallback end
		return math.clamp(round(number), 0, 255)
	end
	local function applyRgbFields()
		if not picker.Target then return end
		local current = Color3.fromHSV(picker.H, picker.S, picker.V)
		applyColor(RGB(
			readChannel(rInput, round(current.R * 255)),
			readChannel(gInput, round(current.G * 255)),
			readChannel(bInput, round(current.B * 255))
		))
	end
	for _, input in { rInput, gInput, bInput } do input.FocusLost:Connect(applyRgbFields) end

	copyButton.MouseButton1Click:Connect(function()
		local target = picker.Target
		if not target then return end
		-- Alpha rides along as a trailing pair when it is not zero, so Paste restores the whole colour.
		local text = colorToHex(target.Value)
		local alpha = target.Alpha or 0
		if alpha > 0 then text ..= string.format("%02X", math.clamp(round(alpha * 255), 0, 255)) end
		self.CopiedColor = text
		if copyToClipboard(text) then
			self:Notify({ Text = "Copied " .. text, Icon = "copy" })
		else
			self:Notify({ Text = "Clipboard is unavailable", Icon = "x" })
		end
	end)
	pasteButton.MouseButton1Click:Connect(function()
		local text = readClipboard()
		if text == "" then text = nil end
		-- Another picker in this same menu copied a colour: that always wins over a stale clipboard.
		local fallback = self.CopiedColor
		if fallback and fallback ~= text then
			if not text or not parseColorText(text) then text = fallback end
		end
		text = text or fallback
		if not text or text == "" then self:Notify({ Text = "Clipboard is unavailable", Icon = "x" }); return end
		local color, alpha = parseColorText(text)
		if not color then self:Notify({ Text = "Clipboard has no color", Icon = "x" }); return end
		if not picker.Target then return end
		if alpha ~= nil then picker.Alpha = alpha end
		applyColor(color)
		self:Notify({ Text = "Pasted " .. colorToHex(color), Icon = "check" })
	end)
	rainbowButton.MouseButton1Click:Connect(function()
		local target = picker.Target
		if not target then return end
		if target.Rainbow then
			target.Rainbow = false
			local index = table.find(self.Rainbows, target)
			if index then table.remove(self.Rainbows, index) end
			refreshRainbow()
			return
		end
		-- Pure white or black would only cycle brightness, so lift them to a visible hue first.
		if picker.S < 0.05 then picker.S = 1 end
		if picker.V < 0.05 then picker.V = 1 end
		target.Rainbow = true
		target.RainbowHue, target.RainbowS, target.RainbowV = picker.H, picker.S, picker.V
		table.insert(self.Rainbows, target)
		commit()
		refreshRainbow()
	end)

	-- Each hit area overhangs its control so knobs resting on an edge can still be grabbed.
	local function dragArea(area, knob, update)
		local hit = new("TextButton", { Position = Offset(-6, -6), Size = Dim2(1, 12, 1, 12), ZIndex = 5 }, area)
		hit.InputBegan:Connect(function(input)
			if not isClick(input) then return end
			picker.Dragging = true
			update(mousePos())
			beginDrag(update, function() picker.Dragging = false end)
		end)
	end
	dragArea(sv, svKnob, function(point)
		picker.S = fromPointer(point.X, sv.AbsolutePosition.X, sv.AbsoluteSize.X)
		picker.V = 1 - fromPointer(point.Y, sv.AbsolutePosition.Y, sv.AbsoluteSize.Y)
		commit()
	end)
	dragArea(hue, hueKnob, function(point)
		picker.H = math.min(fromPointer(point.Y, hue.AbsolutePosition.Y, hue.AbsoluteSize.Y), 0.9999)
		commit()
	end)
	dragArea(alphaBar, alphaKnob, function(point)
		picker.Alpha = fromPointer(point.X, alphaBar.AbsolutePosition.X, alphaBar.AbsoluteSize.X)
		commit()
	end)

	self.Picker = picker
end

function Window:_buildTooltip()
	local layer = new("Frame", { Name = "Tooltips", Size = Dim2(1, 0, 1, 0), ZIndex = 60 }, self.Screen)
	local frame = new("Frame", {
		Name = "Tooltip", Bg = "Background", Radius = Metrics.FloatRadius, Border = "Outline",
		Size = Offset(TooltipWidth, 30), Visible = false, Active = false, ZIndex = 1,
	}, layer)
	addShadow(frame, "Small")
	local text = new("TextLabel", {
		Fg = "Text", TextSize = 12, Weight = Enum.FontWeight.Medium, TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left, TextYAlignment = Enum.TextYAlignment.Top,
		Position = Offset(Metrics.Pad, Metrics.Pad), Size = Offset(TooltipWidth - Metrics.Pad * 2, 0),
		AutomaticSize = Enum.AutomaticSize.Y, ZIndex = 2,
	}, frame)
	self.TooltipLayer, self.TooltipFrame, self.TipLabel = layer, frame, text
end

function Window:_updateTooltip()
	local frame = self.TooltipFrame
	if not frame then return end
	local point = mousePos()
	local hit
	local pressed = UserInputService:IsMouseButtonPressed(Enum.UserInputType.MouseButton1)
	if self.Visible and not pressed and not self.IntroPlaying and not (self.Search and self.Search.Open) then
		local blocked = false
		local dropdown = self.OpenDropdown
		if dropdown and inside(dropdown.Panel, point) then blocked = true end
		local popup = self.ActivePopup
		if popup and inside(popup.Frame, point) then blocked = true end
		-- Rows scrolled past the header or footer are clipped away even though their frame still
		-- reports a position behind it, so only the visible page area counts.
		local overPages = inside(self.Pages, point)
		if not blocked then
			for index = #self.TooltipOwners, 1, -1 do
				local owner = self.TooltipOwners[index]
				if (owner.Free or overPages) and owner.Frame.Parent and isShown(owner.Frame) and inside(owner.Frame, point) then
					hit = owner
					break
				end
			end
		end
	end
	if hit ~= self.TipOwner then
		self.TipOwner = hit
		self.TipAt = hit and os.clock() + 0.35 or 0
		if frame.Visible then frame.Visible = false end
	end
	if not hit then return end
	if not frame.Visible then
		if os.clock() < self.TipAt then return end
		setText(self.TipLabel, hit.Text)
		frame.Visible = true
	end
	-- TextBounds carries the wrapped height; AbsoluteSize can trail a frame behind after setText.
	local wrapped = self.TipLabel.TextBounds.Y
	if wrapped <= 0 then wrapped = self.TipLabel.AbsoluteSize.Y end
	local height = math.max(28, math.ceil(wrapped) + Metrics.Pad * 2)
	frame.Size = Offset(TooltipWidth, height)
	local viewport = self.Screen.AbsoluteSize
	local pos = toLayer(point)
	local x, y = pos.X + 16, pos.Y + 20
	if x + TooltipWidth > viewport.X - 8 then x = pos.X - TooltipWidth - 12 end
	if y + height > viewport.Y - 8 then y = pos.Y - height - 12 end
	x = math.clamp(x, 8, math.max(8, viewport.X - TooltipWidth - 8))
	y = math.clamp(y, 8, math.max(8, viewport.Y - height - 8))
	frame.Position = Offset(floor(x), floor(y))
end

function Window:_buildSearch()
	local width, height, pad = 460, 380, Metrics.Pad
	local overlay = new("TextButton", {
		BackgroundTransparency = 0.45, BackgroundColor3 = Color3.new(0, 0, 0), Size = Dim2(1, 0, 1, 0), Visible = false,
		ZIndex = 20, Radius = Metrics.WindowRadius,
	}, self.Root)
	local modal = new("TextButton", {
		Bg = "Background", Position = self:_modalPosition(0), Size = Offset(width, height), Radius = Metrics.WindowRadius, Border = "Outline",
	}, overlay)
	local title = label(modal, { Text = "Search", TextSize = 14, Weight = Enum.FontWeight.SemiBold, X = pad * 2, Y = pad + 2, RowH = 20 })
	local field = new("Frame", { Bg = "Inline", Position = Offset(pad * 2 + 1, 43), Size = Offset(width - pad * 4 - 2, 34), Radius = Metrics.PillRadius, Border = "Outline" }, modal)
	makeIcon(field, "search", 14, "InactiveText", "Inline", { Position = Offset(10, 10) })
	local box = new("TextBox", {
		Fg = "Text", Text = "", PlaceholderText = "Type to search...", Position = Offset(34, capOffset(34, 13)), Size = Dim2(1, -45, 0, 20), ClearTextOnFocus = false,
	}, field)
	bind(box, "PlaceholderColor3", "InactiveText")
	local results = new("ScrollingFrame", {
		Position = Offset(pad * 2, 88), Size = Offset(width - pad * 4 + 6, height - 88 - pad), CanvasSize = Offset(0, 0),
		ScrollBarThickness = 2, ScrollBarImageTransparency = 0,
	}, modal)
	bind(results, "ScrollBarImageColor3", "Accent")

	local noResults = centeredLabel(modal, width, { Fg = "InactiveText", Text = "No results", Y = 170 })
	noResults.Visible = false
	local search = { Overlay = overlay, Modal = modal, Fader = newFader(overlay), Open = false, Rows = {}, Dirty = false, Box = box, Order = {} }

	local function goTo(entry)
		self:CloseSearch()
		local section = entry.Section or entry
		local owner = section.Tab
		local tab = owner.Host or owner
		self:SelectTab(tab)
		if owner.Host then tab:SelectSubtab(owner) end
		section.Column:ScrollTo(section.Y + (entry.Section and section.HeaderH + entry.Y or 0) - 40)
		if entry.Frame then
			local flash = new("Frame", {
				Bg = "Accent", BackgroundTransparency = 0.7, Position = Offset(-6, -3), Size = Dim2(1, 12, 1, 6), Radius = Metrics.Radius, ZIndex = 0,
			}, entry.Frame)
			task.delay(0.2, function()
				animate(flash, "BackgroundTransparency", 1, "Soft", { Done = function() flash:Destroy() end })
			end)
		end
	end

	local function retire(row)
		row.Retired = true
		row.Frame:Destroy()
	end

	local function makeRow(entry, name, sub, y)
		local frame = new("TextButton", {
			Bg = "HoveredElement", BackgroundTransparency = 1, Position = Offset(10, y), Size = Offset(width - pad * 4, 44), Radius = Metrics.Radius,
		}, results)
		NoFade[frame] = true
		local row = { Frame = frame, Y = y, Retired = false }
		row.Bar = new("Frame", { Bg = "Accent", BackgroundTransparency = 1, Position = Offset(4, 8), Size = Offset(3, 28), Radius = Metrics.SmallRadius }, frame)
		row.Name = label(frame, { Text = name, TextSize = 13, X = 14, Y = 5, RowH = 18, TextTransparency = 1, Right = 10, Truncate = Enum.TextTruncate.AtEnd })
		row.Sub = label(frame, { Fg = "InactiveText", Text = sub, TextSize = 11, X = 14, Y = 22, RowH = 16, TextTransparency = 1, Right = 10, Truncate = Enum.TextTruncate.AtEnd })
		hoverable(frame, function() animate(frame, "BackgroundTransparency", 0.4, "Fast") end, function() animate(frame, "BackgroundTransparency", 1, "Fast") end)
		frame.MouseButton1Click:Connect(function() goTo(entry) end)
		return row
	end

	-- Rows are matched to results and reused, so a keystroke only touches what actually changed.
	local function sync()
		local text = box.Text
		setText(title, text ~= "" and text or "Search")
		local wanted, order = {}, {}
		if text ~= "" then
			local needle = string.lower(text)
			local function add(entry, name, sub)
				if #order < 30 and name and string.find(string.lower(name), needle, 1, true) then
					wanted[entry] = true
					table.insert(order, { entry, name, sub })
				end
			end
			local function pathOf(section)
				local owner = section.Tab
				if owner.Host then return owner.Host.Name .. " / " .. owner.Label end
				return owner.Name
			end
			for _, section in self.Sections do
				add(section, section.Name, pathOf(section) .. " / " .. section.Name .. "  \u{00B7}  Section")
			end
			for _, item in self.Index do
				add(item, item.Name, pathOf(item.Section) .. " / " .. item.Section.Name .. "  \u{00B7}  " .. item.Kind)
			end
		end
		for entry, row in search.Rows do
			if not wanted[entry] then
				search.Rows[entry] = nil
				retire(row)
			end
		end
		local fresh = 0
		for index, data in order do
			local entry, y = data[1], (index - 1) * 48
			local row = search.Rows[entry]
			if row then
				row.Y = y
				animate(row.Frame, "Position", Offset(0, y), "Smooth")
			else
				row = makeRow(entry, data[2], data[3], y)
				search.Rows[entry] = row
				fresh += 1
				task.delay(math.min(fresh, 8) * 0.025, function()
					if row.Retired then return end
					animate(row.Frame, "Position", Offset(0, row.Y), "Smooth")
					animate(row.Bar, "BackgroundTransparency", 0, "Smooth")
					animate(row.Name, "TextTransparency", 0, "Smooth")
					animate(row.Sub, "TextTransparency", 0, "Smooth")
				end)
			end
		end
		results.CanvasSize = Offset(0, #order * 48)
		search.Order = order
		noResults.Visible = text ~= "" and #order == 0
	end

	box:GetPropertyChangedSignal("Text"):Connect(function() search.Dirty = true end)
	box.FocusLost:Connect(function(enterPressed)
		if UserInputService:IsKeyDown(Enum.KeyCode.Escape) then
			self:CloseSearch()
		elseif enterPressed then
			if search.Dirty then
				search.Dirty = false
				sync()
			end
			if search.Order[1] then goTo(search.Order[1][1]) end
		end
	end)
	overlay.MouseButton1Click:Connect(function() self:CloseSearch() end)
	search.Sync = sync
	self.Search = search
end

function Window:OpenSearch()
	local search = self.Search
	if search.Open or self.IntroPlaying then return end
	search.Open = true
	self:CloseFloating()
	search.Modal.Position = self:_modalPosition(10)
	animate(search.Modal, "Position", self:_modalPosition(0), "Smooth")
	search.Fader:Show()
	search.Box:CaptureFocus()
end

function Window:CloseSearch()
	local search = self.Search
	if not search.Open then return end
	search.Open = false
	search.Box:ReleaseFocus()
	animate(search.Modal, "Position", self:_modalPosition(7), "Fast")
	search.Fader:Hide()
end

-- Liquid Glass: every registered menu surface turns translucent. It never touches the game
-- view; the separate Blur setting below owns the screen-wide BlurEffect.
function Window:_applyGlass(animated)
	local targets = self.GlassTargets
	for index = #targets, 1, -1 do
		local item = targets[index]
		if item.Inst.Parent == nil then
			table.remove(targets, index)
		else
			place(item.Inst, "BackgroundTransparency", self.Glass and item.Glass or item.Base, animated, "Soft")
		end
	end
end

function Window:SetGlass(enabled)
	enabled = enabled == true
	if self.Glass == enabled then return end
	self.Glass = enabled
	self:_applyGlass(true)
end

-- Screen blur is a standalone effect: it stays on even while the menu is hidden.
function Window:_syncBlur()
	if not self.BlurOn and not self.BlurEffect then return end
	if self.BlurEffect == false then return end
	if not self.BlurEffect then
		local blur = Instance.new("BlurEffect")
		blur.Name = "AngelBlur"
		blur.Size = 0
		local parented = pcall(function() blur.Parent = game:GetService("Lighting") end)
		if not parented then blur:Destroy(); self.BlurEffect = false; return end
		self.BlurEffect = blur
	end
	place(self.BlurEffect, "Size", self.BlurOn and 16 or 0, true, "Soft")
end

function Window:SetBlur(enabled)
	enabled = enabled == true
	if self.BlurOn == enabled then return end
	self.BlurOn = enabled
	self:_syncBlur()
end

function Window:SetVisible(visible)
	if self.Visible == visible then return end
	self.Visible = visible
	self:CloseFloating()
	self.ModalButton.Visible = visible
	if not self.Scale.Parent then
		if not visible then self.Scale.Scale = 1 end
		self.Scale.Parent = self.Holder
	end
	if visible then
		animate(self.Scale, "Scale", 1, "Smooth", {
			-- A UIScale is removed once idle so text is never resampled at rest.
			Done = function()
				if self.Visible then self.Scale.Parent = nil end
			end,
		})
		self.Fader:Show()
	else
		animate(self.Scale, "Scale", 0.97, "Fast")
		self.Fader:Hide()
	end
end

function Window:Toggle()
	if self.IntroPlaying then return end
	self:SetVisible(not self.Visible)
end

local ConfigMemory = {}
local ConfigNameLimit = 24
local function configPath(name) return "Angel/" .. name .. ".json" end

-- Keeps config names from escaping the Angel folder or resolving to another file; limit
-- caps new names while existing files stay reachable by their full name.
local function safeName(name, limit)
	name = string.gsub(tostring(name or ""), "[^%w%s%-%._]", "")
	name = string.gsub(name, "^%.+", "")
	name = string.match(name, "^%s*(.-)%s*$")
	if limit and #name > limit then name = string.match(name:sub(1, limit), "^%s*(.-)%s*$") end
	if name == "" then return nil end
	return name
end

function Window:_serialize()
	local data = {}
	for flag, object in self.Flags do
		local value = object.Value
		if object.Swatch then
			value = { Color = object.Value:ToHex(), Alpha = object.Alpha }
		elseif object.Chip then
			value = { Key = object.Key and object.Key.Name or false, Mode = object.Mode }
		elseif object.Multi then
			local list = {}
			for option, enabled in object.Value do
				if enabled then table.insert(list, option) end
			end
			value = list
		end
		if value ~= nil then data[flag] = value end
	end
	return HttpService:JSONEncode(data)
end

function Window:_deserialize(json)
	local data = HttpService:JSONDecode(json)
	for flag, value in data do
		local object = self.Flags[flag]
		if object then
			-- One bad value in a config must not abort the whole load.
			pcall(function()
				if object.Swatch then
					object:Set(Color3.fromHex(value.Color), value.Alpha)
				elseif object.Chip then
					object.Mode = value.Mode or object.Mode
					local key = nil
					if value.Key then
						key = string.find(value.Key, "MouseButton", 1, true) and Enum.UserInputType[value.Key] or Enum.KeyCode[value.Key]
					end
					object:Set(key)
				else
					object:Set(value)
				end
			end)
		end
	end
end

function Window:ListConfigs()
	local names = {}
	if typeof(listfiles) == "function" and typeof(isfolder) == "function" and isfolder("Angel") then
		for _, path in listfiles("Angel") do
			local name = string.match(path, "([^/\\]+)%.json$")
			if name and not table.find(names, name) then table.insert(names, name) end
		end
	end
	for name in ConfigMemory do
		if not table.find(names, name) then table.insert(names, name) end
	end
	table.sort(names)
	return names
end

function Window:SaveConfig(name)
	-- New names are capped where they are created; saving an older, longer config still hits its own file.
	name = safeName(name)
	if not name then return false end
	local json = self:_serialize()
	if typeof(writefile) == "function" then
		if typeof(isfolder) == "function" and not isfolder("Angel") then makefolder("Angel") end
		writefile(configPath(name), json)
	else
		ConfigMemory[name] = json
	end
	self.LastConfig = name
	if self.ConfigsRefresh then self.ConfigsRefresh() end
	return true
end

function Window:LoadConfig(name)
	name = safeName(name)
	if not name then return false end
	local json
	if typeof(readfile) == "function" and typeof(isfile) == "function" and isfile(configPath(name)) then
		json = readfile(configPath(name))
	else
		json = ConfigMemory[name]
	end
	if not json then return false end
	-- A corrupt JSON file fails softly instead of erroring into the caller.
	local ok = pcall(self._deserialize, self, json)
	if ok then
		self.LastConfig = name
		if self.ConfigsRefresh then self.ConfigsRefresh() end
	end
	return ok
end

-- Startup hygiene: every function stays off until a config is loaded.
-- Pass silent = false (the panic key) to fire each toggle's callback as well.
function Window:DisableAll(silent)
	if silent == nil then silent = true end
	for _, object in self.Flags do
		-- NoPanic marks the appearance/safety toggles (glass, blur, nickname, lock) that survive panic.
		if object.Set and object.Value == true and not object.Swatch and not object.Chip and not object.NoPanic then
			object:Set(false, silent)
		end
	end
	-- Settings-only toggles (hotkeys, watermark) are not saved in configs, so panic handles them here.
	for _, toggle in self.PanicToggles do
		if toggle.Value == true then toggle:Set(false, silent) end
	end
end

function Window:DeleteConfig(name)
	name = safeName(name)
	if not name then return end
	if typeof(delfile) == "function" and typeof(isfile) == "function" and isfile(configPath(name)) then
		delfile(configPath(name))
	end
	ConfigMemory[name] = nil
	if self.LastConfig == name then self.LastConfig = nil end
	if self.ConfigsRefresh then self.ConfigsRefresh() end
end

-- Quick save: writes into the last used config, or creates "autosave" when there was none.
function Window:QuickSave()
	local name = self.LastConfig
	if not name or not table.find(self:ListConfigs(), name) then name = "autosave" end
	if self:SaveConfig(name) then
		self:Notify(('Saved "%s".'):format(name))
	end
end

-- Panic: turns every enabled feature off and fires its callback so effects stop at once.
function Window:Panic()
	self:CloseFloating()
	self:DisableAll(false)
	self:Notify({ Text = "Panic key pressed - all features disabled.", Icon = "shield" })
end

-- Unload confirmation, opened from the settings button.
function Window:_buildUnloadMenu()
	local pad, gap, rowH = Metrics.Pad, Metrics.Gap, Metrics.InputH
	local width = 220
	local inner = width - pad * 2
	local half = (inner - gap) / 2
	local height = pad + 16 + gap + 16 + gap + rowH + pad
	local frame, body, controls = self:_popupFrame(width, height)
	label(body, { Text = "Unload", TextSize = 13, Weight = Enum.FontWeight.SemiBold, X = pad, Y = pad - 2, RowH = 16 })
	label(body, { Fg = "InactiveText", Text = "Unload the script?", TextSize = 12, X = pad, Y = pad + 14, RowH = 16 })
	local yes = new("TextButton", { Position = Offset(pad + 1, height - pad - rowH + 1), Size = Offset(half - 1, rowH - 2), Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0 }, body)
	interactive(yes, "Element")
	addGradient(yes)
	centeredLabel(yes, half, { Text = "Yes", TextSize = 13, RowH = rowH - 2 })
	local no = new("TextButton", { Position = Offset(pad + half + gap + 1, height - pad - rowH + 1), Size = Offset(half - 1, rowH - 2), Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0 }, body)
	interactive(no, "Element")
	addGradient(no)
	centeredLabel(no, half, { Text = "No", TextSize = 13, RowH = rowH - 2 })
	table.insert(controls, yes)
	table.insert(controls, no)
	local menu = { Frame = frame, Fader = newFader(frame) }
	yes.MouseButton1Click:Connect(function()
		self:ClosePopup()
		self:Unload()
	end)
	no.MouseButton1Click:Connect(function() self:ClosePopup() end)
	self.UnloadMenu = menu
end

-- Fully frees the menu and its global handles.
function Window:Unload()
	self:Destroy()
end

-- One row of equally sized buttons sharing a single section item, reflowed on resize.
local function makeButtonRow(section, defs)
	local win = section.Window
	local item = section:_item(Metrics.ButtonH, "ButtonRow")
	local gap = Metrics.Gap
	local buttons = {}
	local function layout()
		local total = trackWidth(win)
		local width = floor((total - gap * (#defs - 1)) / #defs)
		for index, entry in ipairs(buttons) do
			entry.Button.Position = Offset(1 + (index - 1) * (width + gap), 1)
			entry.Button.Size = Offset(width, Metrics.ButtonH - 2)
			entry.SetWidth(width)
		end
	end
	for index, def in ipairs(defs) do
		local button = new("TextButton", {
			Position = Offset(1 + (index - 1) * 60, 1), Size = Offset(60, Metrics.ButtonH - 2),
			Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0,
		}, item.Frame)
		interactive(button, "Element", "HoveredElement", "Inline")
		addGradient(button)
		local _, setWidth = centeredLabel(button, 60, { Text = def.Name, TextSize = 13, RowH = Metrics.ButtonH - 2 })
		addTooltip(win, button, def.Description or def.Tooltip)
		local object = { Item = item, Instance = button, Callback = def.Callback }
		button.MouseButton1Click:Connect(function() fire(object.Callback) end)
		table.insert(buttons, { Button = button, SetWidth = setWidth })
	end
	layout()
	table.insert(win.ResizeJobs, layout)
	return item
end

function Window:BuildSettings(tab)
	-- Settings build themselves when the window is created; repeat calls just return the tab.
	if self.SettingsTab then
		-- A second call with its own tab folds that one away, so no stray button stays in the sidebar.
		if tab and tab ~= self.SettingsTab then self:_hideTabButton(tab) end
		return self.SettingsTab
	end
	-- Without a tab, settings live on a hidden page opened from the corner gear icon.
	if not tab then
		tab = self:Tab({ Name = "Settings", Icon = "settings", Hidden = true, Description = "Configs, interface and keybinds." })
	else
		self:_hideTabButton(tab)
	end
	self.SettingsTab = tab
	local selected
	local profiles = tab:Section({ Name = "Profiles", Icon = "cube", Side = 1, Description = "Save, load and remove configuration files." })
	profiles:Label({ Name = "Configs", Description = "Select a configuration from the list." })
	local listbox = profiles:Listbox({
		Height = 177, Empty = "No configs yet", Options = self:ListConfigs(),
		Description = "Saved configurations available on this device.",
		Callback = function(value) selected = value end,
	})
	local function refreshList()
		local names = self:ListConfigs()
		-- Some executors cache listfiles, so a freshly saved config may lag behind.
		local last = self.LastConfig
		if last and not table.find(names, last) then
			table.insert(names, last)
			table.sort(names)
		end
		listbox:SetOptions(names)
	end
	self.ConfigsRefresh = refreshList
	local function createConfig(text)
		local name = safeName(text, ConfigNameLimit)
		if not name then self:Notify({ Text = "Enter a valid config name first.", Icon = "x" }); return false end
		local exists = table.find(self:ListConfigs(), name) ~= nil
		if not exists and typeof(isfile) == "function" then
			exists = isfile(configPath(name))
		end
		if exists then
			self:Notify({ Text = ('Configuration "%s" already exists.'):format(name), Icon = "x" })
			return false
		end
		if not self:SaveConfig(name) then self:Notify({ Text = "Could not save that configuration.", Icon = "x" }); return false end
		selected = name
		listbox:Set(name, true)
		refreshList()
		self:Notify(('Created "%s".'):format(name), "check")
		return true
	end
	local nameBox
	nameBox = profiles:Textbox({
		Placeholder = "Config name", NoSave = true, MaxLength = ConfigNameLimit,
		Description = "Name for a new configuration (up to " .. ConfigNameLimit .. " characters).",
		Action = {
			Text = "Create",
			Description = "Save the current settings as a new configuration and clear the name field.",
			Callback = function(text)
				if createConfig(text) then nameBox:Set("") end
			end,
		},
	})
	makeButtonRow(profiles, {
		{ Name = "Load", Description = "Apply the selected configuration to the menu.", Callback = function()
			if not selected then self:Notify({ Text = "Select a configuration first.", Icon = "x" }); return end
			if self:LoadConfig(selected) then
				refreshList()
				self:Notify(('Loaded "%s".'):format(selected), "check")
			end
		end },
		{ Name = "Save", Description = "Save the current settings into the selected configuration.", Callback = function()
			if not selected then self:Notify({ Text = "Select a configuration first.", Icon = "x" }); return end
			if self:SaveConfig(selected) then
				refreshList()
				self:Notify(('Saved "%s".'):format(selected), "check")
			end
		end },
		{ Name = "Delete", Description = "Remove the selected configuration from disk.", Callback = function()
			if not selected then self:Notify({ Text = "Select a configuration first.", Icon = "x" }); return end
			local name = selected
			self:DeleteConfig(name)
			selected = nil
			listbox:Set(nil, true)
			refreshList()
			self:Notify(('Deleted "%s".'):format(name), "check")
		end },
	})

	local menu = tab:Section({ Name = "Menu", Icon = "cube", Side = 2, Description = "Keybinds, appearance and safety controls." })
	local menuBind = menu:Keybind({ Name = "Menu Key", Default = self.MenuKey, NoSave = true, Description = "Key that opens and closes the menu." })
	menuBind.OnKeyChanged = function() self.MenuKey = menuBind.Key end
	menu:Keybind({
		Name = "Panic Key", Default = Enum.KeyCode.Delete, NoSave = true,
		Description = "Instantly turns off every enabled feature.",
		Callback = function() self:Panic() end,
	})
	menu:Toggle({
		Name = "Liquid Glass", Default = self.Glass, NoSave = true, NoPanic = true,
		Description = "Applies translucent glass styling to the whole menu.",
		Callback = function(value) self:SetGlass(value) end,
	})
	menu:Toggle({
		Name = "Blur", Default = self.BlurOn, NoSave = true, NoPanic = true,
		Description = "Blurs the game view behind the menu.",
		Callback = function(value) self:SetBlur(value) end,
	})
	local hotkeysToggle = menu:Toggle({ Name = "Hotkey List", Default = false, NoSave = true, Description = "Show active keybinds on the left side of the screen.", Callback = function(value)
		self.HotkeysOn = value
		self.Hotkeys.Visible = value
	end })
	table.insert(self.PanicToggles, hotkeysToggle)
	menu:Toggle({ Name = "Hide Nickname", Default = false, NoSave = true, NoPanic = true, Description = "Replaces your Roblox name with angel666 (@angel666).", Callback = function(value)
		self.Anonymous = value
		if self.ApplyProfileText then self:ApplyProfileText() end
		if self.ApplyProfile then self:ApplyProfile() end
		if self.WatermarkRebuild then self.WatermarkRebuild() end
	end })
	menu:Toggle({ Name = "Lock Menu", Default = self.Locked, NoSave = true, NoPanic = true, Description = "Prevents dragging sections and resizing the window.", Callback = function(value)
		self.Locked = value
		if self.ResizeGrip then self.ResizeGrip.Root.Visible = not value end
		for _, handle in self.ResizeHandles do handle.Visible = not value end
	end })
	local unloadButton
	unloadButton = menu:Button({ Name = "Unload", Description = "Close the menu and remove it from the game.", Callback = function()
		local inst = unloadButton.Instance
		local p, s = inst.AbsolutePosition, inst.AbsoluteSize
		self:_openPopup(self.UnloadMenu, inst, Vec2(p.X, p.Y + s.Y + Metrics.Gap))
	end })

	-- Watermark: only the visibility switch lives here; its elements are in the right-click menu.
	local watermark = tab:Section({ Name = "Watermark", Icon = "cube", Side = 2, Description = "Small info bar shown at the bottom of the screen." })
	local watermarkToggle = watermark:Toggle({ Name = "Show", Default = false, NoSave = true, Description = "Display the watermark on screen. Right-click the watermark itself to choose its elements.", Callback = function(value)
		self.WatermarkOn = value
		self.Watermark.Visible = value
	end })
	table.insert(self.PanicToggles, watermarkToggle)
	return tab
end

function Window:_buildWatermark(options)
	local player = Players.LocalPlayer
	local frame = new("Frame", { Bg = "Background", Size = Offset(140, 28), Radius = Metrics.FloatRadius, Border = "Outline", Active = true }, self.Screen)
	-- The script name always stays; the other parts are toggled from the settings tab.
	local show = { Version = true, FPS = true, Ping = true, Nick = true }
	self.WatermarkShow = show
	local parts = {}

	local function textOf(kind)
		if kind == "Version" then return options.Build or "release" end
		if kind == "FPS" then return self.StatFPS .. " fps" end
		if kind == "Ping" then return self.StatPing .. " ms" end
		if kind == "Nick" then return self.Anonymous and "angel666 (@angel666)" or string.format("%s (@%s)", player.DisplayName, player.Name) end
		return options.Script or "angel.lua"
	end

	local function layout()
		local x = Metrics.Pad
		for _, part in parts do
			local width = math.ceil(part.Label.TextBounds.X)
			part.Label.Size = Offset(width + 1, 28)
			part.Label.Position = Offset(x, part.Label.Position.Y.Offset)
			-- Equal 8px gaps on both sides of every separator keep the spacing even.
			x += width + 8
			if part.Sep then
				part.Sep.Position = Offset(x, 7)
				x += 1 + 8
			end
		end
		frame.Size = Offset(x + Metrics.Pad - 8, 28)
		self:_placeOverlays()
	end

	local function rebuild()
		for _, part in parts do
			part.Label:Destroy()
			if part.Sep then part.Sep:Destroy() end
		end
		parts, self.WatermarkLabels = {}, {}
		local order = {}
		for _, kind in { "Script", "Version", "FPS", "Ping", "Nick" } do
			if kind == "Script" or show[kind] then table.insert(order, kind) end
		end
		for index, kind in order do
			local part = { Kind = kind }
			part.Label = label(frame, {
				Text = textOf(kind), RowH = 28, W = 10,
				TextSize = 12, Weight = Enum.FontWeight.SemiBold,
			})
			part.Label:GetPropertyChangedSignal("TextBounds"):Connect(layout)
			if index < #order then
				part.Sep = new("Frame", { Bg = "Outline", Position = Offset(0, 7), Size = Offset(1, 14) }, frame)
			end
			self.WatermarkLabels[kind] = part.Label
			table.insert(parts, part)
		end
		layout()
	end

	-- Called from the per-frame job twice a second with fresh FPS and ping numbers.
	function self.WatermarkUpdate()
		local labels = self.WatermarkLabels
		if not labels then return end
		if labels.FPS then setText(labels.FPS, self.StatFPS .. " fps") end
		if labels.Ping then setText(labels.Ping, self.StatPing .. " ms") end
	end

	self.Watermark = frame
	self.WatermarkRebuild = rebuild
	rebuild()
	self:_makeDraggable(frame, frame, function() return self.Visible end)
	-- Right-click opens the element picker right where the watermark is.
	frame.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseButton2 then return end
		local menu = self.WatermarkMenu
		if not menu then return end
		if self.ActivePopup == menu then
			self:ClosePopup()
			return
		end
		local point = mousePos()
		self:_openPopup(menu, frame, Vec2(point.X, point.Y))
	end)
end

function Window:_buildWatermarkMenu()
	local pad, rowH, gap = Metrics.Pad, Metrics.ListRowH, Metrics.Gap
	local width = 200
	local parts = { "Version", "FPS", "Ping", "Nick" }
	local top = pad + 18 + gap
	local height = top + #parts * rowH + pad
	local frame, body, controls = self:_popupFrame(width, height)
	local menu = { Frame = frame, Fader = newFader(frame), Rows = {} }
	label(body, { Text = "Watermark", TextSize = 13, Weight = Enum.FontWeight.SemiBold, X = pad, Y = pad - 2, RowH = 16 })
	for index, part in parts do
		local y = top + (index - 1) * rowH
		local row = new("TextButton", {
			Bg = "HoveredElement", BackgroundTransparency = 1, Position = Offset(pad - 4, y),
			Size = Offset(width - pad * 2 + 8, rowH), Radius = Metrics.SmallRadius,
		}, body)
		NoFade[row] = true
		table.insert(controls, row)
		local box = new("Frame", {
			Bg = function() return self.WatermarkShow[part] == true and Current.Accent or Current.Element end,
			BackgroundTransparency = 0, Position = Offset(4, floor((rowH - 14) / 2)), Size = Offset(14, 14),
			Radius = Metrics.SmallRadius, Border = "Outline",
		}, row)
		local check = makeIcon(box, "check", 10, function() return RGB(0, 0, 0) end, "Element", { Position = Offset(2, 2) })
		local text = label(row, { Text = part, X = 26, TextSize = 13, RowH = rowH })
		hoverable(row, function() animate(row, "BackgroundTransparency", 0, "Fast") end, function() animate(row, "BackgroundTransparency", 1, "Fast") end)
		local function paint()
			local on = self.WatermarkShow[part] == true
			check.Root.Visible = on
			refresh(box)
		end
		row.MouseButton1Click:Connect(function()
			self.WatermarkShow[part] = not (self.WatermarkShow[part] == true)
			paint()
			if self.WatermarkRebuild then self.WatermarkRebuild() end
		end)
		paint()
		menu.Rows[index] = { Part = part, Paint = paint }
	end
	self.WatermarkMenu = menu
end

function Window:_buildHotkeys()
	local holder = new("Frame", { Size = Offset(200, 300) }, self.Screen)
	-- Header shares the 24px row height and 32px pitch of the entries so every row lines up.
	local head = new("Frame", { Bg = "Background", Position = Offset(1, 1), Size = Offset(88, 24), Radius = Metrics.FloatRadius, Border = "Outline", Active = true }, holder)
	local text = label(head, { Text = "Hotkeys", TextSize = 12, Weight = Enum.FontWeight.SemiBold, X = Metrics.Pad, RowH = 24 })
	local function fit() head.Size = Offset(math.ceil(text.TextBounds.X) + Metrics.Pad * 2, 24) end
	text:GetPropertyChangedSignal("TextBounds"):Connect(fit)
	fit()
	self.Hotkeys = holder
	self:_makeDraggable(head, holder, function() return self.Visible end)
end

-- Everything anchored to the screen is placed at whole pixels, the main defence against blurry text.
function Window:_placeOverlays()
	local size = self.Screen.AbsoluteSize
	if size.X <= 0 then return end
	if not self.Moved[self.Holder] then self.Holder.Position = Offset(floor(size.X / 2), floor(size.Y / 2)) end
	if self.Watermark and not self.Moved[self.Watermark] then
		self.Watermark.Position = Offset(floor((size.X - self.Watermark.Size.X.Offset) / 2), size.Y - 44)
	end
	if self.Hotkeys and not self.Moved[self.Hotkeys] then self.Hotkeys.Position = Offset(14, floor((size.Y - 300) / 2)) end
end

function Window:Destroy()
	for _, connection in self.Connections do connection:Disconnect() end
	table.clear(Jobs)
	table.clear(HoverSet)
	for _, entry in Active do entry.Dead = true end
	table.clear(Active)
	table.clear(Tracks)
	table.clear(self.Rainbows)
	table.clear(self.TooltipOwners)
	if self.BlurEffect then pcall(self.BlurEffect.Destroy, self.BlurEffect) end
	if self.NotifySound then pcall(function() self.NotifySound:Destroy() end) end
	table.clear(self.GlassTargets)
	table.clear(Bound)
	table.clear(ByKey)
	table.clear(Dynamic)
	table.clear(NoFade)
	if self.IntroBlur then pcall(self.IntroBlur.Destroy, self.IntroBlur) end
	if FrameConnection then
		FrameConnection:Disconnect()
		FrameConnection = nil
	end
	if Focus == self then Focus = nil end
	if ScreenRef == self.Screen then ScreenRef = nil end
	if LastWindow == self then LastWindow = nil end
	if self.GlobalEnv then pcall(function() self.GlobalEnv.__angel_lua_window = nil end) end
	self.Screen:Destroy()
end

local Angel = { Themes = Themes, Metrics = Metrics }

function Angel.new(options)
	options = options or {}
	local globalEnv = typeof(getgenv) == "function" and getgenv() or nil
	local previous = LastWindow or (globalEnv and globalEnv.__angel_lua_window)
	if previous then pcall(previous.Destroy, previous) end
	local minSize = options.MinSize or Vec2(Metrics.MinWindowW, Metrics.MinWindowH)
	minSize = Vec2(minSize.X - minSize.X % 2, minSize.Y - minSize.Y % 2)
	local startSize = options.Size or Vec2(Metrics.WindowW, Metrics.WindowH)
	local startW, startH = evenClamp(startSize.X, minSize.X, math.huge), evenClamp(startSize.Y, minSize.Y, math.huge)
	local win = setmetatable({
		Width = startW, Height = startH, MinSize = minSize, ColumnW = (startW - Metrics.ContentX - Metrics.Pad * 3) / 2,
		ResizeJobs = {}, ResizeHandles = {},
		Title = options.Title or "Angel", Tabs = {}, Sections = {}, Columns = {}, Index = {}, Binds = {}, Colors = {}, Rainbows = {}, Flags = {},
		HotkeyEntries = {}, HotkeyOrder = {}, NotifyStack = {}, Connections = {}, Jobs = {}, Moved = {}, FlagOwners = {}, CategoryLabels = {},
		SidebarEntries = {}, SidebarBottom = Metrics.FirstCategory, PanicToggles = {},
		TooltipOwners = {}, Glass = false, BlurOn = false, GlassTargets = {},
		SidebarY = Metrics.FirstCategory, SidebarHasTabs = false, SidebarAfterCategory = false,
		Visible = true, MenuKey = options.MenuKey or Enum.KeyCode.RightShift,
		Locked = options.LockMenu ~= false,
		LastPopupTime = 0, DropdownClosedAt = 0, IntroPlaying = false, StatFPS = 0, StatPing = 0, RainbowAcc = 0,
		WatermarkOn = false, HotkeysOn = false, Anonymous = false,
		ContentX = Metrics.ContentX, SidebarCollapsed = false, TabX = Metrics.Pad, TabW = Metrics.TabW, GlobalEnv = globalEnv,
	}, Window)
	ensureLoop()
	LastWindow, Focus = win, win
	if globalEnv then globalEnv.__angel_lua_window = win end
	-- Registered before the settings build, so the startup reset runs before user callbacks.
	task.defer(function()
		if win.Screen.Parent ~= nil then win:DisableAll() end
	end)

	local screen = new("ScreenGui", { Name = "Angel", ResetOnSpawn = false, IgnoreGuiInset = true, ZIndexBehavior = Enum.ZIndexBehavior.Sibling, DisplayOrder = 100 })
	guiParent(screen)
	win.Screen = screen
	ScreenRef = screen

	local holder = new("Frame", {
		Name = "Window", AnchorPoint = Vec2(0.5, 0.5), Size = Offset(win.Width, win.Height), ZIndex = 10,
	}, screen)
	win.Holder = holder
	win.Scale = new("UIScale", { Scale = 0.97 })
	local root = new("Frame", { Bg = "Background", Active = true, Size = Dim2(1, 0, 1, 0), Radius = Metrics.WindowRadius, Border = "Outline" }, holder)
	glassable(win, root, 0.36)
	addShadow(root, "Large")
	win.Root = root
	win.Fader = newFader(holder)
	-- A Modal button frees the cursor from first-person camera lock while the menu is open.
	win.ModalButton = new("TextButton", { Modal = true, Size = Offset(1, 1) }, holder)

	local sidebar = new("Frame", { Size = Dim2(0, Metrics.SidebarW, 1, 0) }, root)
	win.Sidebar = sidebar
	-- Logo marks the corner; the title folds away when the sidebar collapses. Both sit on
	-- the same centre line, shared with the tab header on the right.
	win.Logo = makeIcon(sidebar, "drafting-compass", 20, "Accent", "Background", { Position = Offset(Metrics.Pad, floor((Metrics.SidebarHeaderH - 20) / 2)) })
	win.TitleLabel = label(sidebar, { Text = win.Title, TextSize = 16, Weight = Enum.FontWeight.SemiBold, X = Metrics.Pad + 28, Y = floor((Metrics.SidebarHeaderH - 24) / 2), RowH = 24, Right = Metrics.Pad, Truncate = Enum.TextTruncate.AtEnd })
	win.Indicator = new("Frame", { Bg = "Inline", Size = Offset(Metrics.TabW - 2, Metrics.TabH - 2), Radius = Metrics.PillRadius, Border = "Outline", Visible = false }, sidebar)

	-- Footer pinned to the sidebar's bottom edge: separator and profile. The avatar and the
	-- two text rows share the same vertical centre.
	local profile = new("Frame", {
		Position = Dim2(0, Metrics.Pad, 1, -(Metrics.Pad + Metrics.ProfileH)),
		Size = Offset(Metrics.SidebarW - Metrics.Pad * 2, Metrics.ProfileH),
	}, sidebar)
	win.Footer = profile
	new("Frame", { Bg = "Outline", Size = Dim2(1, 0, 0, 1) }, profile)
	-- Avatar: sources are tried in order until one actually loads; a procedural glyph is the last resort.
	local player = Players.LocalPlayer
	local avatar = new("ImageLabel", { Position = Offset(0, 10), Size = Offset(34, 34), Radius = FULL, Border = "Outline", BackgroundTransparency = 0 }, profile)
	-- Pure black in stealth mode, neutral otherwise.
	bind(avatar, "BackgroundColor3", function() return win.Anonymous and RGB(0, 0, 0) or Current.Inline end)
	local avatarFallback = makeIcon(profile, "user", 18, "Text", "Inline", { Position = Offset(8, 18) })
	win.ProfileAvatar, win.AvatarFallback = avatar, avatarFallback
	-- One place decides what the circle shows: real image, user glyph, or solid black in stealth mode.
	function win.ApplyProfile()
		if win.Anonymous then
			avatar.ImageTransparency = 1
			avatarFallback.Root.Visible = false
		elseif win.ProfileAvatarLoaded then
			avatar.ImageTransparency = 0
			avatarFallback.Root.Visible = false
		else
			avatar.ImageTransparency = 1
			avatarFallback.Root.Visible = true
		end
	end
	win.ApplyProfile()
	local avatarSources = {
		function() return string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", player.UserId) end,
		function() return Players:GetUserThumbnailAsync(player.UserId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size420x420) end,
		function()
			local req = (syn and syn.request) or (fluxus and fluxus.request) or http_request or request
			if type(req) ~= "function" then return nil end
			local ok, res = pcall(req, {
				Url = string.format("https://thumbnails.roblox.com/v1/users/avatar-headshot?userIds=%d&size=150x150&format=Png&isCircular=false", player.UserId),
				Method = "GET",
			})
			if not ok or not res or not res.Success then return nil end
			local decoded = HttpService:JSONDecode(res.Body)
			if decoded and decoded.data and decoded.data[1] then return decoded.data[1].imageUrl end
			return nil
		end,
	}
	task.spawn(function()
		for _, source in avatarSources do
			local ok, url = pcall(source)
			if ok and type(url) == "string" and #url > 0 and avatar.Parent then
				avatar.Image = url
				local loaded = false
				pcall(function()
					ContentProvider:PreloadAsync({ avatar }, function(_, status)
						loaded = status ~= Enum.AssetFetchStatus.Failure
					end)
				end)
				if loaded then
					win.ProfileAvatarLoaded = url
					break
				end
			end
		end
		win.ApplyProfile()
	end)
	win.ProfileName = label(profile, {
		Text = Players.LocalPlayer.DisplayName, TextSize = 12, Weight = Enum.FontWeight.SemiBold,
		X = 44, Y = 13, RowH = 14, W = Metrics.SidebarW - Metrics.Pad * 2 - 46, Truncate = Enum.TextTruncate.AtEnd,
	})
	win.ProfileHandle = label(profile, {
		Text = "@" .. Players.LocalPlayer.Name, TextSize = 10, Fg = "InactiveText", TextTransparency = 0.25,
		X = 44, Y = 29, RowH = 12, W = Metrics.SidebarW - Metrics.Pad * 2 - 46, Truncate = Enum.TextTruncate.AtEnd,
	})
	-- Nick and handle follow both stealth mode and the collapsed sidebar.
	function win.ApplyProfileText()
		if win.Anonymous then
			setText(win.ProfileName, "angel666")
			setText(win.ProfileHandle, "@angel666")
		else
			setText(win.ProfileName, Players.LocalPlayer.DisplayName)
			setText(win.ProfileHandle, "@" .. Players.LocalPlayer.Name)
		end
		win.ProfileName.Visible = not win.SidebarCollapsed
		win.ProfileHandle.Visible = not win.SidebarCollapsed
	end

	win.SidebarLine = new("Frame", { Bg = "Outline", Position = Offset(Metrics.SidebarW, 0), Size = Dim2(0, 1, 1, 0) }, root)
	local content = new("Frame", { Bg = "Tab", Position = Offset(Metrics.ContentX, 0), Size = Dim2(1, -Metrics.ContentX, 1, 0), Radius = Metrics.WindowRadius }, root)
	win.Content = content
	glassable(win, content, 0.3)
	local cornerPatch = new("Frame", { Name = "CornerPatch", Bg = "Tab", Size = Dim2(0, 12, 1, 0) }, content)
	glassable(win, cornerPatch, 0.22)
	-- Active tab summary, left of the three corner buttons. A solid strip with a hairline
	-- keeps it above the scrolling pages so content never bleeds into the header.
	win.TabHeader = new("Frame", { Name = "TabHeader", Bg = "Tab", Size = Dim2(1, 0, 0, Metrics.HeaderY), ZIndex = 3 }, content)
	glassable(win, win.TabHeader, 0.22)
	win.TabHeaderTitle = label(win.TabHeader, { Text = "", TextSize = 14, Weight = Enum.FontWeight.SemiBold, X = Metrics.Pad + 28, Y = 8, RowH = 18, Right = 104, ZIndex = 2, Truncate = Enum.TextTruncate.AtEnd })
	-- The tab description stays in the header; items inside a tab only show theirs on hover.
	win.TabHeaderDesc = label(win.TabHeader, { Fg = "InactiveText", Text = "", TextSize = 11, X = Metrics.Pad + 28, Y = 24, RowH = 14, Right = 104, ZIndex = 2, Truncate = Enum.TextTruncate.AtEnd })
	new("Frame", { Name = "HeaderLine", Bg = "Outline", Position = Dim2(0, 0, 1, -1), Size = Dim2(1, 0, 0, 1), ZIndex = 3 }, win.TabHeader)
	-- The header strip keeps the corner icons clear of the page content; the footer carries the version.
	win.Pages = new("Frame", {
		Name = "Pages", Position = Offset(0, Metrics.HeaderY), Size = Dim2(1, 0, 1, -Metrics.HeaderY - Metrics.ContentFooterH), ClipsDescendants = true,
	}, content)
	win.Veil = new("Frame", { Bg = "Tab", BackgroundTransparency = 1, Size = Dim2(1, 0, 1, 0), ZIndex = 5 }, win.Pages)
	win.ContentFooter = new("Frame", { Name = "Footer", Bg = "Tab", Position = Dim2(0, 0, 1, -Metrics.ContentFooterH), Size = Dim2(1, 0, 0, Metrics.ContentFooterH), ZIndex = 3 }, content)
	glassable(win, win.ContentFooter, 0.22)
	new("Frame", { Name = "FooterLine", Bg = "Outline", Size = Dim2(1, 0, 0, 1), ZIndex = 3 }, win.ContentFooter)
	win.VersionLabel = label(win.ContentFooter, {
		Text = options.Build or "release", TextSize = 10, Fg = "InactiveText", TextTransparency = 0.2,
		X = Metrics.Pad + 4, RowH = Metrics.ContentFooterH, Right = 110, ZIndex = 2, Truncate = Enum.TextTruncate.AtEnd,
	})

	-- Corner controls: bare icons for search, settings and config save.
	local function cornerButton(xOff, iconName, onClick)
		local button = new("TextButton", {
			Position = Dim2(1, -Metrics.Pad - xOff, 0, floor((Metrics.HeaderY - 24) / 2)), AnchorPoint = Vec2(1, 0),
			Size = Offset(24, 24), Radius = Metrics.Radius, Border = "Outline", BackgroundTransparency = 0, Bg = "Background", ZIndex = 6,
		}, root)
		interactive(button, "Background", "HoveredElement")
		glassable(win, button, 0.24)
		makeIcon(button, iconName, 16, "InactiveText", "Background", { Position = Offset(4, 4) })
		button.MouseButton1Click:Connect(function() onClick(button) end)
		return button
	end
	local searchCorner = cornerButton(0, "search", function()
		if win.Search and win.Search.Open then win:CloseSearch() else win:OpenSearch() end
	end)
	local settingsCorner = cornerButton(30, "settings", function()
		local target = win.SettingsTab
		if not target then return end
		if win.CurrentTab == target then
			for _, other in win.Tabs do
				if other ~= target and other.Button then
					win:SelectTab(other)
					break
				end
			end
		else
			win:SelectTab(target)
		end
	end)
	local saveCorner = cornerButton(60, "save", function() win:QuickSave() end)
	win.CornerButtons = { searchCorner, settingsCorner, saveCorner }

	win.DragLayer = new("Frame", { Name = "Drag", Size = Dim2(1, 0, 1, 0), ZIndex = 30 }, screen)
	win.Popups = new("Frame", { Name = "Popups", Size = Dim2(1, 0, 1, 0), ZIndex = 40 }, screen)
	win.Dropdowns = new("Frame", { Name = "Dropdowns", Size = Dim2(1, 0, 1, 0), ZIndex = 45 }, screen)
	win.Notifications = new("Frame", { Name = "Notifications", Position = Offset(16, 16), Size = Offset(400, 600), ZIndex = 50 }, screen)

	win:_buildWatermark(options)
	win:_buildWatermarkMenu()
	win:_buildHotkeys()
	win:_buildKeybindMenu()
	win:_buildPicker()
	win:_buildTooltip()
	win:_buildSearch()
	win:_buildUnloadMenu()
	win:BuildSettings()
	-- Apply the startup size once so a window created narrower than CollapseWidth starts
	-- with the collapsed sidebar and matching column widths.
	win:_applySize(startW, startH)
	if options.Resizable ~= false then win:_buildResize() end
	win:_placeOverlays()
	table.insert(win.Connections, screen:GetPropertyChangedSignal("AbsoluteSize"):Connect(function() win:_placeOverlays() end))

	win:_makeDraggable(root, holder, function(point) return not win:_overControl(point) end)

	table.insert(win.Connections, UserInputService.InputBegan:Connect(function(input, processed)
		if isClick(input) then
			local point = mousePos()
			local dropdown = win.OpenDropdown
			local overDropdown = dropdown and inside(dropdown.Panel, point)
			if dropdown and not overDropdown then
				if inside(dropdown.Input, point) then
					win.DropdownClosedBy, win.DropdownClosedAt = dropdown.Input, os.clock()
				end
				dropdown:Toggle(false)
			end
			if win.ActivePopup and not overDropdown and not inside(win.ActivePopup.Frame, point, 6) then
				win:ClosePopup()
			end
		end
		local listening = win.Listening
		if listening then
			local isKey = input.UserInputType == Enum.UserInputType.Keyboard
			local isMouse = input.UserInputType == Enum.UserInputType.MouseButton2 or input.UserInputType == Enum.UserInputType.MouseButton3
			if isKey or isMouse then
				win.Listening = nil
				listening.Listening = false
				if isKey and input.KeyCode == Enum.KeyCode.Escape then
					listening.Key = nil
				else
					listening.Key = isKey and input.KeyCode or input.UserInputType
				end
				listening.Refresh()
			elseif isClick(input) then
				win.Listening = nil
				listening.Listening = false
				listening.Refresh()
			end
			return
		end
		-- Ctrl+F toggles search; it works even while the search box already has focus.
		if input.UserInputType == Enum.UserInputType.Keyboard and input.KeyCode == Enum.KeyCode.F
			and (UserInputService:IsKeyDown(Enum.KeyCode.LeftControl) or UserInputService:IsKeyDown(Enum.KeyCode.RightControl)) then
			if win.Search.Open then
				win:CloseSearch()
			elseif not processed then
				win:OpenSearch()
			end
			return
		end
		if processed then return end
		if input.KeyCode == win.MenuKey then win:Toggle() end
		for _, object in win.Binds do
			if object.Key and (object.Key == input.KeyCode or object.Key == input.UserInputType) and object.OnPress then
				object.OnPress()
			end
		end
	end))

	table.insert(win.Connections, UserInputService.InputEnded:Connect(function(input)
		for _, object in win.Binds do
			if object.Key and (object.Key == input.KeyCode or object.Key == input.UserInputType) and object.OnRelease then
				object.OnRelease()
			end
		end
	end))

	table.insert(win.Connections, UserInputService.InputChanged:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.MouseWheel or not win.Visible or (win.Search and win.Search.Open) or not win.CurrentTab then return end
		local point = mousePos()
		local dropdown = win.OpenDropdown
		if dropdown then
			if inside(dropdown.Panel, point) then return end
			dropdown:Toggle(false)
		end
		for _, column in win:_tabColumns(win.CurrentTab) do
			if inside(column.Scroll, point) then
				column:ScrollTo(column.Target - input.Position.Z * 60)
			end
		end
	end))

	local frames, statClock = 0, 0
	local function perFrame(dt)
		frames += 1
		statClock += dt
		if statClock >= 0.5 then
			win.StatFPS = floor(frames / statClock + 0.5)
			frames, statClock = 0, 0
			pcall(function() win.StatPing = floor(Players.LocalPlayer:GetNetworkPing() * 1000 + 0.5) end)
			if win.WatermarkUpdate then win.WatermarkUpdate() end
		end
		if win.OpenDropdown then win.OpenDropdown.Follow() end
		-- Rainbows advance independently of the picker popup, at a steady 30 steps a second.
		if #win.Rainbows > 0 then
			win.RainbowAcc += dt
			if win.RainbowAcc >= 1 / 30 then
				local step = win.RainbowAcc
				win.RainbowAcc = 0
				for index = #win.Rainbows, 1, -1 do
					local color = win.Rainbows[index]
					if not color.Rainbow then
						table.remove(win.Rainbows, index)
					else
						color.RainbowHue = (color.RainbowHue + step * 0.25) % 1
						color:Set(Color3.fromHSV(color.RainbowHue, color.RainbowS or 1, color.RainbowV or 1), color.Alpha, false, true)
					end
				end
			end
		end
		if win.CurrentTab then
			for _, column in win:_tabColumns(win.CurrentTab) do
				local y = column.Scroll.CanvasPosition.Y
				local showTop, showBottom = y > 1, y < column.ContentH - column.Scroll.AbsoluteSize.Y - 1
				if showTop ~= column.ShowTop then
					column.ShowTop = showTop
					animate(column.FadeTop, "BackgroundTransparency", showTop and 0 or 1, "Fast")
				end
				if showBottom ~= column.ShowBottom then
					column.ShowBottom = showBottom
					animate(column.FadeBottom, "BackgroundTransparency", showBottom and 0 or 1, "Fast")
				end
			end
		end
		win:_updateTooltip()
		if win.Search.Dirty then
			win.Search.Dirty = false
			win.Search.Sync()
		end
	end
	Jobs[perFrame] = true
	table.insert(win.Jobs, perFrame)

	holder.Visible, win.Visible = false, false
	win.Watermark.Visible, win.Hotkeys.Visible = false, false

	local function reveal()
		win:SetVisible(true)
		if win.WatermarkOn then newFader(win.Watermark):Show() end
		if win.HotkeysOn then newFader(win.Hotkeys):Show() end
	end

	task.defer(function()
		if win.Screen.Parent == nil then return end
		if options.Intro == false then
			reveal()
			return
		end
		win.IntroPlaying = true

		-- Inject intro: the world blurs while the script name fades in at the centre.
		local blur = Instance.new("BlurEffect")
		blur.Name = "AngelIntro"
		local blurred = pcall(function() blur.Parent = game:GetService("Lighting") end)
		if blurred then
			win.IntroBlur = blur
		else
			blur:Destroy()
		end

		local veil = new("Frame", { BackgroundColor3 = RGB(0, 0, 0), BackgroundTransparency = 1, Size = Dim2(1, 0, 1, 0), ZIndex = 90 }, win.Screen)
		local plate = new("Frame", { AnchorPoint = Vec2(0.5, 0.5), Position = Dim2(0.5, 0, 0.45, 0), Size = Dim2(0.8, 0, 0, 64) }, veil)
		local scale = new("UIScale", { Scale = 0.93 }, plate)
		local title = new("TextLabel", {
			Text = options.Script or "angel.lua", TextColor3 = RGB(255, 255, 255), TextTransparency = 1,
			TextSize = 30, Weight = Enum.FontWeight.SemiBold, TextXAlignment = Enum.TextXAlignment.Center,
			Position = Offset(0, 2), Size = Dim2(1, 0, 0, 36),
		}, plate)
		local line = new("Frame", { Bg = "Text", AnchorPoint = Vec2(0.5, 0), Position = Dim2(0.5, 0, 0, 44), Size = Offset(0, 1) }, plate)
		local sub = new("TextLabel", {
			Text = options.Build or "release", TextColor3 = RGB(180, 180, 180), TextTransparency = 1,
			TextSize = 12, Weight = Enum.FontWeight.SemiBold, TextXAlignment = Enum.TextXAlignment.Center,
			Position = Offset(0, 50), Size = Dim2(1, 0, 0, 14),
		}, plate)

		if win.IntroBlur then animate(win.IntroBlur, "Size", 24, "Soft") end
		animate(veil, "BackgroundTransparency", 0.35, "Soft")
		animate(scale, "Scale", 1, "Soft")
		animate(title, "TextTransparency", 0, "Soft")
		animate(sub, "TextTransparency", 0, "Smooth")
		animate(line, "Size", Offset(150, 1), "Smooth")

		task.delay(2, function()
			if win.Screen.Parent == nil then return end
			-- Every animated part reports completion, so nothing is destroyed mid-flight.
			local pending = (win.IntroBlur and 1 or 0) + 5
			local function finish()
				pending -= 1
				if pending > 0 or win.Screen.Parent == nil then return end
				if win.IntroBlur then pcall(win.IntroBlur.Destroy, win.IntroBlur); win.IntroBlur = nil end
				veil:Destroy()
				win.IntroPlaying = false
				reveal()
			end
			if win.IntroBlur then animate(win.IntroBlur, "Size", 0, "Fast", { Done = finish }) end
			animate(veil, "BackgroundTransparency", 1, "Fast", { Done = finish })
			animate(title, "TextTransparency", 1, "Fast", { Done = finish })
			animate(sub, "TextTransparency", 1, "Fast", { Done = finish })
			animate(line, "Size", Offset(0, 1), "Fast", { Done = finish })
			animate(scale, "Scale", 0.97, "Fast", { Done = finish })
		end)
	end)

	return win
end

return Angel
