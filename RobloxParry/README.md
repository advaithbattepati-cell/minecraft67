# Roblox Auto-Parry (macOS 14+)

```bash
cd RobloxParry && ./build.sh && open RobloxParry.app
```

1. Press Start; grant **Accessibility** and **Screen Recording** in System Settings > Privacy & Security, relaunch the app.
2. Set the attack cue. Roblox has no universal "I'm being attacked" signal, so you tune it for your game:
   - **Color match**: pick the color of the attack indicator/hit flash (use "Pick from screen center" while hovering it). It fires when enough of the watched region matches.
   - **Sudden change**: fires on abrupt frame-to-frame change in the region (e.g. a ball/projectile closing in).
3. Watch the "Live signal" bar while the cue happens, then set the threshold just below its peak.
4. F8 toggles on/off while in game. F is only pressed when Roblox is the active app.

Note: automating inputs may violate a game's rules; use at your own risk, ideally not in competitive/ranked play.
