--[[
    GenHub.lua - hub gris, compacto y limpio con ESP de generadores para Violence District (Roblox), cliente, Luau.
    Estado: NO ejecutado ni probado.

    Datos tomados de tus logs de Dex:
      La carpeta de generadores bajo Workspace.Map cambia de nombre entre rondas
      (Generators / new Generators / Generator). Cada generador es un Model "Generator" con un hijo "GeneratorBody".
    Desconocido: si el juego guarda el progreso/estado de cada generador. Por eso no hay color de "terminado".

    Abrir/cerrar el menu: Config.MenuKey (por defecto RightShift).
    Mientras el menu esta abierto: el mouse se libera y se dibuja un cursor propio (el juego puede ocultar el del sistema).
    Control por consola: shared.GenHub.Unload()
    Reemplaza a GenESP.lua: si estaba cargado, este script lo detiene.
]]

if shared.GenHub then
	pcall(shared.GenHub.Unload)
end
if shared.GenESP then
	pcall(shared.GenESP.Stop)
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer

--------------------------------------------------------------------------
-- Config
--------------------------------------------------------------------------
local Config = {
	Title = "Gen Hub",
	Subtitle = "Violence District",
	MenuKey = Enum.KeyCode.RightShift,

	-- Botones que, mantenidos sobre el mundo (no sobre el menu), dejan que el juego mueva la camara.
	CameraButtons = { Enum.UserInputType.MouseButton1, Enum.UserInputType.MouseButton2 },

	-- Carpeta del mapa bajo Workspace y nombres posibles de la carpeta de generadores.
	MapPath = { "Map" },
	FolderNames = { "Generators", "new Generators", "Generator" },

	-- Deteccion por contenido: cualquier carpeta directa de Map que tenga un Model llamado
	-- ModelName con un hijo llamado BodyName (datos del log de una ronda real).
	AutoDetect = true,
	ModelName = "Generator",
	BodyName = "GeneratorBody",

	-- Limite de seguridad (el motor dibuja como maximo 31 Highlight a la vez).
	MaxEntries = 24,

	DefaultColor = Color3.fromRGB(255, 200, 60),
	DefaultFillTransparency = 0.6,
}

local Theme = {
	Bg = Color3.fromRGB(28, 28, 31),
	Card = Color3.fromRGB(37, 37, 41),
	Stroke = Color3.fromRGB(58, 58, 64),
	Text = Color3.fromRGB(232, 232, 235),
	Dim = Color3.fromRGB(145, 145, 152),
	Off = Color3.fromRGB(66, 66, 72),
	OffKnob = Color3.fromRGB(150, 150, 156),
	On = Color3.fromRGB(196, 196, 202),
	OnKnob = Color3.fromRGB(28, 28, 31),
}

local QuickColors = {
	Color3.fromRGB(255, 200, 60),
	Color3.fromRGB(90, 220, 120),
	Color3.fromRGB(255, 80, 80),
	Color3.fromRGB(90, 170, 255),
	Color3.fromRGB(80, 220, 230),
	Color3.fromRGB(230, 100, 230),
	Color3.fromRGB(240, 240, 240),
}

--------------------------------------------------------------------------
-- Utilidades y limpieza
--------------------------------------------------------------------------
local Cleanup = { connections = {}, instances = {}, callbacks = {} }

local function track(connection)
	table.insert(Cleanup.connections, connection)
	return connection
end

local function safeCall(fn, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		warn("[GenHub] " .. tostring(err))
	end
	return ok
end

local function new(className, props, parent)
	local inst = Instance.new(className)
	for key, value in pairs(props) do
		inst[key] = value
	end
	if parent then
		inst.Parent = parent
	end
	return inst
end

local function corner(parent, radius)
	return new("UICorner", { CornerRadius = UDim.new(0, radius or 6) }, parent)
end

local function stroke(parent, color)
	return new("UIStroke", {
		Color = color or Theme.Stroke,
		Thickness = 1,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, parent)
end

local function resolveGuiParent()
	local okHui, hui = pcall(function()
		return gethui and gethui() or nil
	end)
	if okHui and hui then
		return hui
	end
	local okCore, core = pcall(function()
		return game:GetService("CoreGui")
	end)
	if okCore and core then
		local probe = Instance.new("Folder")
		local okParent = pcall(function()
			probe.Parent = core
		end)
		probe:Destroy()
		if okParent then
			return core
		end
	end
	return LocalPlayer:WaitForChild("PlayerGui")
end

local function getRoot(character)
	if not character then
		return nil
	end
	return character:FindFirstChild("HumanoidRootPart") or character.PrimaryPart
end

local function getPosition(inst)
	if inst:IsA("Model") then
		return inst:GetPivot().Position
	end
	return inst.Position
end

local function getAdorneePart(inst)
	if inst:IsA("BasePart") then
		return inst
	end
	if inst.PrimaryPart then
		return inst.PrimaryPart
	end
	local root = inst:FindFirstChild("RootPart")
	if root and root:IsA("BasePart") then
		return root
	end
	return inst:FindFirstChildWhichIsA("BasePart", true)
end

local warned = {}
local function warnOnce(key, text)
	if not warned[key] then
		warned[key] = true
		warn("[GenHub] " .. text)
	end
end

local lastStatus = nil
local function status(text)
	if text ~= lastStatus then
		lastStatus = text
		print("[GenHub] " .. text)
	end
end

--------------------------------------------------------------------------
-- Motor del ESP de generadores
--------------------------------------------------------------------------
local guiParent = resolveGuiParent()

local container = new("Folder", { Name = HttpService:GenerateGUID(false) })
table.insert(Cleanup.instances, container)
container.Parent = guiParent

local style = {
	color = Config.DefaultColor,
	fill = Config.DefaultFillTransparency,
	labels = true,
}

local entries = {} -- [Instance] = { highlight, billboard, label }
local entryCount = 0
local espEnabled = false

local function removeEntry(inst)
	local entry = entries[inst]
	if not entry then
		return
	end
	entries[inst] = nil
	entryCount -= 1
	entry.highlight:Destroy()
	entry.billboard:Destroy()
end

local function clearEntries()
	local list = {}
	for inst in pairs(entries) do
		table.insert(list, inst)
	end
	for _, inst in ipairs(list) do
		removeEntry(inst)
	end
end

local function applyStyle()
	for _, entry in pairs(entries) do
		entry.highlight.FillColor = style.color
		entry.highlight.OutlineColor = style.color
		entry.highlight.FillTransparency = style.fill
		entry.label.TextColor3 = style.color
		entry.billboard.Enabled = style.labels
	end
end

local function addEntry(inst)
	if entries[inst] or entryCount >= Config.MaxEntries then
		return
	end
	local part = getAdorneePart(inst)
	if not part then
		warnOnce(inst, "Sin BasePart utilizable en " .. inst:GetFullName())
		return
	end

	local highlight = new("Highlight", {
		Adornee = inst,
		FillColor = style.color,
		OutlineColor = style.color,
		FillTransparency = style.fill,
		OutlineTransparency = 0,
		DepthMode = Enum.HighlightDepthMode.AlwaysOnTop,
	}, container)

	local billboard = new("BillboardGui", {
		Adornee = part,
		AlwaysOnTop = true,
		Size = UDim2.fromOffset(140, 28),
		StudsOffset = Vector3.new(0, 4, 0),
		ResetOnSpawn = false,
		Enabled = style.labels,
	}, container)

	local label = new("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		TextColor3 = style.color,
		TextStrokeTransparency = 0.5,
		Text = "Generador",
	}, billboard)

	entries[inst] = { highlight = highlight, billboard = billboard, label = label }
	entryCount += 1
end

local function findFolders()
	local node = Workspace
	for _, name in ipairs(Config.MapPath) do
		node = node:FindFirstChild(name)
		if not node then
			return {}
		end
	end
	local found, seen = {}, {}
	for _, name in ipairs(Config.FolderNames) do
		local folder = node:FindFirstChild(name)
		if folder and not seen[folder] then
			seen[folder] = true
			table.insert(found, folder)
		end
	end
	if Config.AutoDetect then
		for _, child in ipairs(node:GetChildren()) do
			if child:IsA("Folder") and not seen[child] then
				local model = child:FindFirstChild(Config.ModelName)
				if model and model:IsA("Model") and model:FindFirstChild(Config.BodyName) then
					seen[child] = true
					table.insert(found, child)
				end
			end
		end
	end
	return found
end

local function sync()
	local folders = findFolders()
	local present = {}

	for _, folder in ipairs(folders) do
		for _, child in ipairs(folder:GetChildren()) do
			if child:IsA("Model") or child:IsA("BasePart") then
				present[child] = true
				addEntry(child)
			else
				warnOnce(child, "Hijo no esperado: " .. child:GetFullName() .. " [" .. child.ClassName .. "]")
			end
		end
	end

	local stale = {}
	for inst in pairs(entries) do
		if not present[inst] or not inst:IsDescendantOf(Workspace) then
			table.insert(stale, inst)
		end
	end
	for _, inst in ipairs(stale) do
		removeEntry(inst)
	end

	if #folders == 0 then
		status("Esperando una carpeta de generadores en Workspace." .. table.concat(Config.MapPath, ".")
			.. " (" .. table.concat(Config.FolderNames, " / ") .. "): no existe todavia")
	else
		status(entryCount .. " generadores resaltados en " .. #folders .. " carpeta(s)")
	end
end

local function updateLabels()
	if not style.labels then
		return
	end
	local myRoot = getRoot(LocalPlayer.Character)
	for inst, entry in pairs(entries) do
		if myRoot then
			entry.label.Text = string.format("Generador | %dm", math.floor((getPosition(inst) - myRoot.Position).Magnitude))
		else
			entry.label.Text = "Generador"
		end
	end
end

local function setEsp(value)
	espEnabled = value and true or false
	if espEnabled then
		sync()
	else
		clearEntries()
		status("ESP de generadores desactivado")
	end
end

do
	local syncTimer, labelTimer = 0, 0
	track(RunService.Heartbeat:Connect(function(dt)
		if not espEnabled then
			return
		end
		syncTimer += dt
		labelTimer += dt
		if syncTimer >= 1 then
			syncTimer = 0
			sync()
		end
		if labelTimer >= 0.1 then
			labelTimer = 0
			updateLabels()
		end
	end))
end

table.insert(Cleanup.callbacks, function()
	espEnabled = false
	clearEntries()
end)

--------------------------------------------------------------------------
-- Interfaz
--------------------------------------------------------------------------
local screenGui = new("ScreenGui", {
	Name = HttpService:GenerateGUID(false),
	ResetOnSpawn = false,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	DisplayOrder = 999,
	IgnoreGuiInset = true,
})
table.insert(Cleanup.instances, screenGui)

local WINDOW_W, WINDOW_MAX_H, TITLE_H = 340, 420, 40

local main = new("Frame", {
	Name = "Main",
	Size = UDim2.fromOffset(WINDOW_W, 300),
	Position = UDim2.new(0, 40, 0.5, -150),
	BackgroundColor3 = Theme.Bg,
	BorderSizePixel = 0,
	ClipsDescendants = true,
	Active = true,
}, screenGui)
corner(main, 10)
stroke(main)

-- Cursor propio: el juego puede ocultar el del sistema mientras el menu esta abierto.
local cursor = new("Frame", {
	Size = UDim2.fromOffset(10, 10),
	AnchorPoint = Vector2.new(0.5, 0.5),
	BackgroundColor3 = Color3.fromRGB(255, 255, 255),
	BorderSizePixel = 0,
	ZIndex = 1000,
	Visible = false,
}, screenGui)
corner(cursor, 5)
stroke(cursor, Color3.fromRGB(0, 0, 0))

local titleBar = new("Frame", {
	Size = UDim2.new(1, 0, 0, TITLE_H),
	BackgroundTransparency = 1,
	Active = true,
}, main)

new("TextLabel", {
	BackgroundTransparency = 1,
	Position = UDim2.fromOffset(14, 0),
	Size = UDim2.new(1, -100, 1, 0),
	Text = string.format('<b>%s</b>  <font color="rgb(145,145,152)">%s</font>', Config.Title, Config.Subtitle),
	RichText = true,
	TextColor3 = Theme.Text,
	Font = Enum.Font.Gotham,
	TextSize = 14,
	TextXAlignment = Enum.TextXAlignment.Left,
}, titleBar)

new("Frame", {
	AnchorPoint = Vector2.new(0, 1),
	Position = UDim2.new(0, 0, 1, 0),
	Size = UDim2.new(1, 0, 0, 1),
	BackgroundColor3 = Theme.Stroke,
	BorderSizePixel = 0,
}, titleBar)

local function titleButton(text, offsetX)
	local button = new("TextButton", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, offsetX, 0.5, 0),
		Size = UDim2.fromOffset(26, 26),
		BackgroundColor3 = Theme.Card,
		BorderSizePixel = 0,
		Text = text,
		TextColor3 = Theme.Dim,
		Font = Enum.Font.GothamBold,
		TextSize = 14,
		AutoButtonColor = true,
	}, titleBar)
	corner(button, 6)
	return button
end

local closeButton = titleButton("×", -10)
local minimizeButton = titleButton("–", -42)

local content = new("ScrollingFrame", {
	Position = UDim2.fromOffset(0, TITLE_H + 1),
	Size = UDim2.new(1, 0, 1, -(TITLE_H + 1)),
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	ScrollBarThickness = 3,
	ScrollBarImageColor3 = Theme.Stroke,
	CanvasSize = UDim2.new(),
	AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, main)

new("UIPadding", {
	PaddingTop = UDim.new(0, 10),
	PaddingBottom = UDim.new(0, 10),
	PaddingLeft = UDim.new(0, 12),
	PaddingRight = UDim.new(0, 12),
}, content)

new("UIListLayout", {
	Padding = UDim.new(0, 10),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, content)

local layoutCounter = 0
local function nextOrder()
	layoutCounter += 1
	return layoutCounter
end

local function addCard(titleText)
	local card = new("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = Theme.Card,
		BorderSizePixel = 0,
		LayoutOrder = nextOrder(),
	}, content)
	corner(card, 8)
	stroke(card)
	new("UIPadding", {
		PaddingTop = UDim.new(0, 10),
		PaddingBottom = UDim.new(0, 12),
		PaddingLeft = UDim.new(0, 12),
		PaddingRight = UDim.new(0, 12),
	}, card)
	new("UIListLayout", {
		Padding = UDim.new(0, 8),
		SortOrder = Enum.SortOrder.LayoutOrder,
	}, card)
	new("TextLabel", {
		Size = UDim2.new(1, 0, 0, 14),
		BackgroundTransparency = 1,
		Text = string.upper(titleText),
		TextColor3 = Theme.Dim,
		Font = Enum.Font.GothamBold,
		TextSize = 11,
		TextXAlignment = Enum.TextXAlignment.Left,
		LayoutOrder = 0,
	}, card)
	return card
end

local tweenInfo = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local function addToggle(parent, text, default, onChange)
	local row = new("Frame", {
		Size = UDim2.new(1, 0, 0, 28),
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
	}, parent)

	new("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, -52, 1, 0),
		Text = text,
		TextColor3 = Theme.Text,
		Font = Enum.Font.Gotham,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, row)

	local switch = new("TextButton", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.fromOffset(40, 20),
		BackgroundColor3 = Theme.Off,
		Text = "",
		AutoButtonColor = false,
	}, row)
	corner(switch, 10)

	local knob = new("Frame", {
		Size = UDim2.fromOffset(16, 16),
		Position = UDim2.fromOffset(2, 2),
		BackgroundColor3 = Theme.OffKnob,
		BorderSizePixel = 0,
	}, switch)
	corner(knob, 8)

	local state = false
	local api = {}

	local function render(animated)
		local goalSwitch = { BackgroundColor3 = state and Theme.On or Theme.Off }
		local goalKnob = {
			BackgroundColor3 = state and Theme.OnKnob or Theme.OffKnob,
			Position = state and UDim2.fromOffset(22, 2) or UDim2.fromOffset(2, 2),
		}
		if animated then
			TweenService:Create(switch, tweenInfo, goalSwitch):Play()
			TweenService:Create(knob, tweenInfo, goalKnob):Play()
		else
			switch.BackgroundColor3 = goalSwitch.BackgroundColor3
			knob.BackgroundColor3 = goalKnob.BackgroundColor3
			knob.Position = goalKnob.Position
		end
	end

	function api.Set(value, silent)
		state = value and true or false
		render(not silent)
		if not silent then
			safeCall(onChange, state)
		end
	end

	switch.MouseButton1Click:Connect(function()
		api.Set(not state)
	end)

	api.Set(default, true)
	return api
end

local activeSliderDrag = nil

local function addSlider(parent, text, minValue, maxValue, default, step, format, onChange)
	local row = new("Frame", {
		Size = UDim2.new(1, 0, 0, 38),
		BackgroundTransparency = 1,
		LayoutOrder = nextOrder(),
	}, parent)

	new("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.new(1, -60, 0, 16),
		Text = text,
		TextColor3 = Theme.Text,
		Font = Enum.Font.Gotham,
		TextSize = 13,
		TextXAlignment = Enum.TextXAlignment.Left,
	}, row)

	local valueLabel = new("TextLabel", {
		AnchorPoint = Vector2.new(1, 0),
		Position = UDim2.new(1, 0, 0, 0),
		Size = UDim2.fromOffset(60, 16),
		BackgroundTransparency = 1,
		TextColor3 = Theme.Dim,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		TextXAlignment = Enum.TextXAlignment.Right,
	}, row)

	local bar = new("Frame", {
		Position = UDim2.new(0, 0, 0, 26),
		Size = UDim2.new(1, 0, 0, 4),
		BackgroundColor3 = Theme.Off,
		BorderSizePixel = 0,
	}, row)
	corner(bar, 2)

	local fill = new("Frame", {
		Size = UDim2.new(0, 0, 1, 0),
		BackgroundColor3 = Theme.On,
		BorderSizePixel = 0,
	}, bar)
	corner(fill, 2)

	local hit = new("TextButton", {
		Position = UDim2.new(0, 0, 0, 18),
		Size = UDim2.new(1, 0, 0, 20),
		BackgroundTransparency = 1,
		Text = "",
	}, row)

	local api = { Value = default }

	function api.Set(value, silent)
		value = math.clamp(math.round(value / step) * step, minValue, maxValue)
		api.Value = value
		fill.Size = UDim2.new((value - minValue) / (maxValue - minValue), 0, 1, 0)
		valueLabel.Text = format(value)
		if not silent then
			safeCall(onChange, value)
		end
	end

	local function fromX(x)
		local alpha = math.clamp((x - bar.AbsolutePosition.X) / math.max(bar.AbsoluteSize.X, 1), 0, 1)
		api.Set(minValue + alpha * (maxValue - minValue))
	end

	hit.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			activeSliderDrag = fromX
			fromX(input.Position.X)
		end
	end)

	api.Set(default, true)
	return api
end

local function addButton(parent, text, onClick)
	local button = new("TextButton", {
		Size = UDim2.new(1, 0, 0, 26),
		BackgroundColor3 = Theme.Bg,
		BorderSizePixel = 0,
		Text = text,
		TextColor3 = Theme.Dim,
		Font = Enum.Font.Gotham,
		TextSize = 12,
		LayoutOrder = nextOrder(),
	}, parent)
	corner(button, 6)
	stroke(button)
	button.MouseButton1Click:Connect(function()
		safeCall(onClick)
	end)
	return button
end

--------------------------------------------------------------------------
-- Ventana: ajuste de altura, arrastre, minimizar
--------------------------------------------------------------------------
local expanded = true

local function fitWindow()
	if not expanded then
		return
	end
	local height = math.min(TITLE_H + 1 + content.AbsoluteCanvasSize.Y, WINDOW_MAX_H)
	main.Size = UDim2.fromOffset(WINDOW_W, math.max(height, TITLE_H + 60))
end

track(content:GetPropertyChangedSignal("AbsoluteCanvasSize"):Connect(fitWindow))

do
	local dragging = false
	local dragStart, startPos

	titleBar.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			dragStart = input.Position
			startPos = main.Position
			input.Changed:Connect(function()
				if input.UserInputState == Enum.UserInputState.End then
					dragging = false
				end
			end)
		end
	end)

	track(UserInputService.InputChanged:Connect(function(input)
		local moving = input.UserInputType == Enum.UserInputType.MouseMovement
			or input.UserInputType == Enum.UserInputType.Touch
		if not moving then
			return
		end
		if dragging then
			local delta = input.Position - dragStart
			main.Position = UDim2.new(
				startPos.X.Scale, startPos.X.Offset + delta.X,
				startPos.Y.Scale, startPos.Y.Offset + delta.Y
			)
		end
		if activeSliderDrag then
			activeSliderDrag(input.Position.X)
		end
	end))

	track(UserInputService.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			activeSliderDrag = nil
		end
	end))
end

minimizeButton.MouseButton1Click:Connect(function()
	expanded = not expanded
	content.Visible = expanded
	if expanded then
		fitWindow()
	else
		main.Size = UDim2.fromOffset(WINDOW_W, TITLE_H + 1)
	end
	minimizeButton.Text = expanded and "–" or "+"
end)

--------------------------------------------------------------------------
-- Mouse: mientras el menu esta abierto se libera y se dibuja un cursor propio
--------------------------------------------------------------------------
local GUARD_NAME = "GenHubMouse_" .. HttpService:GenerateGUID(false)
local guardActive = false
local savedIconEnabled = nil
local cameraHold = false
local cameraButtonsHeld = {}

local function startGuard()
	if guardActive then
		return
	end
	guardActive = true
	savedIconEnabled = UserInputService.MouseIconEnabled
	RunService:BindToRenderStep(GUARD_NAME, Enum.RenderPriority.Last.Value, function()
		if cameraHold then
			-- Boton de camara mantenido sobre el mundo: no tocamos el mouse, lo controla el juego.
			cursor.Visible = false
			return
		end
		cursor.Visible = true
		UserInputService.MouseBehavior = Enum.MouseBehavior.Default
		UserInputService.MouseIconEnabled = false
		local position = UserInputService:GetMouseLocation()
		cursor.Position = UDim2.fromOffset(position.X, position.Y)
	end)
end

local function stopGuard()
	if not guardActive then
		return
	end
	guardActive = false
	pcall(function()
		RunService:UnbindFromRenderStep(GUARD_NAME)
	end)
	if savedIconEnabled ~= nil then
		UserInputService.MouseIconEnabled = savedIconEnabled
	end
end

local function setMenuVisible(visible)
	cameraHold = false
	table.clear(cameraButtonsHeld)
	main.Visible = visible
	cursor.Visible = visible
	if visible then
		startGuard()
	else
		stopGuard()
	end
end

table.insert(Cleanup.callbacks, stopGuard)

closeButton.MouseButton1Click:Connect(function()
	setMenuVisible(false)
end)

local function isCameraButton(input)
	for _, buttonType in ipairs(Config.CameraButtons) do
		if input.UserInputType == buttonType then
			return true
		end
	end
	return false
end

track(UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then
		return
	end
	if input.KeyCode == Config.MenuKey then
		setMenuVisible(not main.Visible)
	elseif main.Visible and isCameraButton(input) then
		cameraButtonsHeld[input.UserInputType] = true
		cameraHold = true
	end
end))

track(UserInputService.InputEnded:Connect(function(input)
	if isCameraButton(input) then
		cameraButtonsHeld[input.UserInputType] = nil
		cameraHold = next(cameraButtonsHeld) ~= nil
	end
end))

--------------------------------------------------------------------------
-- Contenido del menu (una sola tarjeta, compacta)
--------------------------------------------------------------------------
local sliderR, sliderG, sliderB
local rgbButton

local function formatInt(value)
	return string.format("%d", value)
end

local function formatPercent(value)
	return string.format("%d%%", math.round(value * 100))
end

local function setColor(color)
	style.color = color
	if rgbButton then
		rgbButton.BackgroundColor3 = color
	end
	applyStyle()
end

local function refreshColorFromSliders()
	setColor(Color3.fromRGB(sliderR.Value, sliderG.Value, sliderB.Value))
end

local genCard = addCard("Generadores")

addToggle(genCard, "ESP de generadores", false, setEsp)

addToggle(genCard, "Etiqueta y distancia", style.labels, function(value)
	style.labels = value
	applyStyle()
end)

addSlider(genCard, "Transparencia", 0, 1, style.fill, 0.05, formatPercent, function(value)
	style.fill = value
	applyStyle()
end)

-- Fila de color: etiqueta, colores rapidos y boton RGB (muestra el color actual y despliega los sliders)
local colorRow = new("Frame", {
	Size = UDim2.new(1, 0, 0, 28),
	BackgroundTransparency = 1,
	LayoutOrder = nextOrder(),
}, genCard)

new("TextLabel", {
	BackgroundTransparency = 1,
	Size = UDim2.new(0, 44, 1, 0),
	Text = "Color",
	TextColor3 = Theme.Text,
	Font = Enum.Font.Gotham,
	TextSize = 13,
	TextXAlignment = Enum.TextXAlignment.Left,
}, colorRow)

local swatchHolder = new("Frame", {
	Position = UDim2.fromOffset(48, 0),
	Size = UDim2.new(1, -96, 1, 0),
	BackgroundTransparency = 1,
}, colorRow)

new("UIListLayout", {
	FillDirection = Enum.FillDirection.Horizontal,
	VerticalAlignment = Enum.VerticalAlignment.Center,
	Padding = UDim.new(0, 6),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, swatchHolder)

rgbButton = new("TextButton", {
	AnchorPoint = Vector2.new(1, 0.5),
	Position = UDim2.new(1, 0, 0.5, 0),
	Size = UDim2.fromOffset(44, 22),
	BackgroundColor3 = style.color,
	BorderSizePixel = 0,
	Text = "RGB",
	TextColor3 = Color3.fromRGB(255, 255, 255),
	TextStrokeColor3 = Color3.fromRGB(0, 0, 0),
	TextStrokeTransparency = 0.4,
	Font = Enum.Font.GothamBold,
	TextSize = 11,
	AutoButtonColor = false,
}, colorRow)
corner(rgbButton, 6)
stroke(rgbButton)

local rgbPanel = new("Frame", {
	Size = UDim2.new(1, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
	Visible = false,
	LayoutOrder = nextOrder(),
}, genCard)

new("UIListLayout", {
	Padding = UDim.new(0, 4),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, rgbPanel)

local default = Config.DefaultColor
sliderR = addSlider(rgbPanel, "Rojo", 0, 255, math.round(default.R * 255), 1, formatInt, refreshColorFromSliders)
sliderG = addSlider(rgbPanel, "Verde", 0, 255, math.round(default.G * 255), 1, formatInt, refreshColorFromSliders)
sliderB = addSlider(rgbPanel, "Azul", 0, 255, math.round(default.B * 255), 1, formatInt, refreshColorFromSliders)

rgbButton.MouseButton1Click:Connect(function()
	rgbPanel.Visible = not rgbPanel.Visible
	task.defer(fitWindow)
end)

for index, color in ipairs(QuickColors) do
	local swatch = new("TextButton", {
		Size = UDim2.fromOffset(20, 20),
		BackgroundColor3 = color,
		BorderSizePixel = 0,
		Text = "",
		AutoButtonColor = false,
		LayoutOrder = index,
	}, swatchHolder)
	corner(swatch, 6)
	stroke(swatch)
	swatch.MouseButton1Click:Connect(function()
		sliderR.Set(math.round(color.R * 255), true)
		sliderG.Set(math.round(color.G * 255), true)
		sliderB.Set(math.round(color.B * 255), true)
		setColor(color)
	end)
end

addButton(genCard, "Descargar script", function()
	shared.GenHub.Unload()
end)

--------------------------------------------------------------------------
-- Descarga
--------------------------------------------------------------------------
local function unload()
	for _, callback in ipairs(Cleanup.callbacks) do
		pcall(callback)
	end
	for _, connection in ipairs(Cleanup.connections) do
		pcall(function()
			connection:Disconnect()
		end)
	end
	for _, instance in ipairs(Cleanup.instances) do
		pcall(function()
			instance:Destroy()
		end)
	end
	table.clear(Cleanup.callbacks)
	table.clear(Cleanup.connections)
	table.clear(Cleanup.instances)
	if shared.GenHub and shared.GenHub.Unload == unload then
		shared.GenHub = nil
	end
end

screenGui.Parent = guiParent
shared.GenHub = { Unload = unload, Config = Config }
setMenuVisible(true)
task.defer(fitWindow)
print("[GenHub] Cargado. " .. Config.MenuKey.Name .. " abre y cierra el menu.")
