-- qamus keybindings for Hyprland (Lua config, Omarchy 4.6).
--
-- Load it from ~/.config/hypr/bindings.lua with the block in README.md, or
-- paste the o.bind lines there. Check a key is free first:
--   omarchy menu keybindings --print | grep -i 'CTRL + Q'
--
--   SUPER + CTRL + Q          toggle the dictionary
--   SUPER + SHIFT + CTRL + Q  open it prefilled with the highlighted text
--                             (the primary selection, no copy needed)
--   SUPER + ALT + Q           drag a box around a word anywhere on screen (OCR)
--                             and get the card under it
--   SUPER + CTRL + ALT + Q    copy lookup on/off

local id = "io.github.korex-f.qamus"

-- Directory of this file, so the selection script is found wherever the
-- plugin is installed (~/.config/omarchy/plugins/<id>/ by default).
local here = debug.getinfo(1, "S").source:match("^@(.*)/hypr/[^/]+$")
  or ((os.getenv("HOME") or "") .. "/.config/omarchy/plugins/" .. id)

o.bind("SUPER + CTRL + Q", "Dictionary (qamus)", "omarchy-shell shell toggle " .. id)
o.bind("SUPER + SHIFT + CTRL + Q", "Dictionary: look up selection", here .. "/bin/qamus-lookup-selection")
o.bind("SUPER + ALT + Q", "Dictionary: look up text on screen (OCR)", here .. "/bin/qamus-ocr-lookup")
o.bind("SUPER + CTRL + ALT + Q", "Dictionary: copy lookup on/off", "omarchy-shell shell summon " .. id .. " '{\"popup\":\"toggle\"}'")

return true
