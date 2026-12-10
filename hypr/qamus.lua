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

-- The keys only send fixed payloads to the plugin. The plugin reads the primary
-- selection and runs the OCR itself, so no clipboard or screen text is ever part
-- of a command line.
o.bind("SUPER + CTRL + Q", "Dictionary (qamus)", "omarchy-shell shell toggle " .. id)
o.bind("SUPER + SHIFT + CTRL + Q", "Dictionary: look up selection", "omarchy-shell shell toggle " .. id .. " '{\"selection\":\"primary\"}'")
o.bind("SUPER + ALT + Q", "Dictionary: look up text on screen (OCR)", "omarchy-shell shell summon " .. id .. " '{\"ocr\":\"start\"}'")
o.bind("SUPER + CTRL + ALT + Q", "Dictionary: copy lookup on/off", "omarchy-shell shell summon " .. id .. " '{\"popup\":\"toggle\"}'")

return true
