--[[
    GenESP.lua - ESP de generadores para Violence District (Roblox), lado cliente, Luau.
    Estado: NO ejecutado ni probado.

    Datos tomados de tus capturas de Dex:
      Workspace.Map.Generators > varios hijos llamados "Generator"
      cada Generator tiene hijos como GeneratorBody, HitBox, RootPart, GeneratorPoint2/4, Gen Invis
    Supuesto a verificar: cada "Generator" es un Model (por el icono). Si es otra clase, el script lo dice en consola.
    Desconocido: no se sabe si hay un valor de progreso o "reparado". Por eso Config.IsCompleted esta en nil.

    Uso: ejecutalo. Empieza activo. F6 (Config.ToggleKey) lo activa/desactiva.
    Control: shared.GenESP.Set(true/false) y shared.GenESP.Stop()
]]

if shared.GenESP then
	pcall(shared.GenESP.Stop)
end

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")
local HttpService = game:GetService("HttpService")

local LocalPlayer = Players.LocalPlayer

--------------------------------------------------------------------------
-- Config
--------------------------------------------------------------------------
local Config = {
	ToggleKey = Enum.KeyCode.F6,
	StartEnabled = true,

	-- Ruta bajo Workspace (de tus capturas de Dex).
	Path = { "Map", "Generators" },

	-- Limite de seguridad de entradas (el motor dibuja como maximo 31 Highlight a la vez).
	MaxEntries = 24,

	-- function(model: Instance): boolean  -> true si el generador ya esta terminado.
	-- nil = sin configurar: todos se pintan con el color "Pending".
	IsCompleted = nil,

	Colors = {
		Pending = Color3.fromRGB(255, 200, 60),
		Done = Color3.fromRGB(90, 220, 120),
	},
}

--------------------------------------------------------------------------
-- Utilidades
--------------------------------------------------------------------------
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

local lastStatus = nil
local function status(text)
	if text ~= lastStatus then
		lastStatus = text
		print("[GenESP] " .. text)
	end
end

local warned = {}
local function warnOnce(key, text)
	if not warned[key] then
		warned[key] = true
		warn("[GenESP] " .. text)
	end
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

--------------------------------------------------------------------------
-- Estado
--------------------------------------------------------------------------
local container = new("Folder", { Name = HttpService:GenerateGUID(false) })
container.Parent = resolveGuiParent()

local entries = {} -- [Instance] = { highlight, billboard, label }
local entryCount = 0
local enabled = false
local connections = {}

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

local function addEntry(inst)
	if entries[inst] or entryCount >= Config.MaxEntries then
		return
	end
	local part = getAdorneePart(inst)
	if not part then
		warnOnce(inst, "Sin BasePart utilizable en " .. inst:GetFullName())
		return
	end

	local color = Config.Colors.Pending
	local highlight = new("Highlight", {
		Adornee = inst,
		FillColor = color,
		OutlineColor = color,
		FillTransparency = 0.6,
		OutlineTransparency = 0,
		DepthMode = Enum.HighlightDepthMode.AlwaysOnTop,
	}, container)

	local billboard = new("BillboardGui", {
		Adornee = part,
		AlwaysOnTop = true,
		Size = UDim2.fromOffset(140, 28),
		StudsOffset = Vector3.new(0, 4, 0),
		ResetOnSpawn = false,
	}, container)

	local label = new("TextLabel", {
		BackgroundTransparency = 1,
		Size = UDim2.fromScale(1, 1),
		Font = Enum.Font.GothamBold,
		TextSize = 13,
		TextColor3 = color,
		TextStrokeTransparency = 0.5,
		Text = "Generador",
	}, billboard)

	entries[inst] = { highlight = highlight, billboard = billboard, label = label }
	entryCount += 1
end

local function findFolder()
	local node = Workspace
	for _, name in ipairs(Config.Path) do
		node = node:FindFirstChild(name)
		if not node then
			return nil
		end
	end
	return node
end

local function sync()
	local folder = findFolder()
	local present = {}

	if folder then
		for _, child in ipairs(folder:GetChildren()) do
			if child:IsA("Model") or child:IsA("BasePart") then
				present[child] = true
				addEntry(child)
			else
				warnOnce(child, "Hijo no esperado en la carpeta: " .. child:GetFullName() .. " [" .. child.ClassName .. "]")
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

	if not folder then
		status("Esperando Workspace." .. table.concat(Config.Path, ".") .. " (no existe todavia)")
	else
		status(entryCount .. " generadores resaltados")
	end
end

local function updateLabels()
	local myRoot = getRoot(LocalPlayer.Character)
	for inst, entry in pairs(entries) do
		local done = false
		if Config.IsCompleted then
			local ok, result = pcall(Config.IsCompleted, inst)
			done = ok and result == true
		end
		local color = done and Config.Colors.Done or Config.Colors.Pending
		entry.highlight.FillColor = color
		entry.highlight.OutlineColor = color
		entry.label.TextColor3 = color

		local text = done and "Generador (listo)" or "Generador"
		if myRoot then
			text = string.format("%s | %dm", text, math.floor((getPosition(inst) - myRoot.Position).Magnitude))
		end
		entry.label.Text = text
	end
end

local function setEnabled(value)
	enabled = value and true or false
	if enabled then
		sync()
	else
		clearEntries()
		status("Desactivado")
	end
end

--------------------------------------------------------------------------
-- Bucle y entrada
--------------------------------------------------------------------------
local syncTimer, labelTimer = 0, 0
table.insert(connections, RunService.Heartbeat:Connect(function(dt)
	if not enabled then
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

table.insert(connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed then
		return
	end
	if input.KeyCode == Config.ToggleKey then
		setEnabled(not enabled)
	end
end))

local function stop()
	enabled = false
	for _, connection in ipairs(connections) do
		pcall(function()
			connection:Disconnect()
		end)
	end
	table.clear(connections)
	clearEntries()
	container:Destroy()
	if shared.GenESP and shared.GenESP.Stop == stop then
		shared.GenESP = nil
	end
end

shared.GenESP = { Set = setEnabled, Stop = stop, Config = Config }

if Config.StartEnabled then
	setEnabled(true)
end
print("[GenESP] Cargado. " .. Config.ToggleKey.Name .. " activa/desactiva.")
