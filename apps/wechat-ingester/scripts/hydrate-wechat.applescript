#!/usr/bin/osascript
--
-- hydrate-wechat.applescript — make WeChat desktop download full-size images
-- for the CURRENTLY OPEN conversation, so they are on disk before `extract`.
--
-- WeChat fetches an image's original only when the message scrolls into view
-- (thumbnail) and, for the full resolution, when the image is opened. This
-- script scrolls the open chat from top to bottom in steps so every image is
-- rendered and requested. It deliberately does NOT click/open each image
-- (which would pop the viewer and is brittle); scrolling is enough to pull the
-- originals WeChat keeps once rendered, and a preview is acceptable when the
-- original is withheld.
--
-- USAGE:
--   1. Open WeChat desktop and select the conversation to hydrate.
--   2. Run:  osascript hydrate-wechat.applescript [passes] [delaySeconds]
--        passes        how many top→bottom sweeps        (default 2)
--        delaySeconds  pause between scroll steps          (default 0.5)
--   3. Repeat per conversation. `wechat-ingester hydrate -msgdir …` lists the
--      conversations that still have thumbnail-only images.
--
-- REQUIREMENTS: grant the terminal/automation app Accessibility permission
-- (System Settings → Privacy & Security → Accessibility). This drives the UI
-- only; it reads nothing and sends nothing off the machine.
--
-- NOTE: this is the manual, user-run form of the "hydrate" step. When a Mac is
-- linked for agentic computer-use, the same sweep can be driven live instead.

on run argv
	set passes to 2
	set stepDelay to 0.5
	if (count of argv) ≥ 1 then set passes to (item 1 of argv) as integer
	if (count of argv) ≥ 2 then set stepDelay to (item 2 of argv) as real

	set wechatName to "WeChat"
	tell application "System Events"
		if not (exists process wechatName) then
			return "WeChat is not running — open it and select a chat first."
		end if
		tell process wechatName
			set frontmost to true
			delay 0.4
			repeat passes times
				-- jump to the top of the message list
				key code 115 -- Home
				delay stepDelay
				-- page down to the bottom, letting each screen of images load
				repeat 60 times
					key code 121 -- Page Down
					delay stepDelay
				end repeat
				key code 119 -- End (newest)
				delay stepDelay
			end repeat
		end tell
	end tell
	return "Hydrate sweep done (" & passes & " passes). Re-run `wechat-ingester hydrate` to confirm."
end run
