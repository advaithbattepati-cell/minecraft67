# Roblox Auto-Parry (macOS 14+)

```bash
cd RobloxParry && ./build.sh && open RobloxParry.app
```

1. Press Start; grant **Accessibility** and **Screen Recording** in System Settings > Privacy & Security, relaunch the app.
2. Set the attack cue. Roblox has no universal "I'm being attacked" signal, so you tune it for your game:
   - **Color match**: pick the color of the attack indicator/hit flash (use "Pick from screen center" while hovering it). It fires when enough of the watched region matches.
   - **Sudden change**: fires on abrupt frame-to-frame change in the region (e.g. a ball/projectile closing in).
3. Watch the "Live signal" bar while the cue happens, then set the threshold just below its peak.
4. F8 toggles on/off while in game; F9 records a move in Learned mode. F is only pressed when Roblox is active.

Note: automating inputs may violate a game's rules; use at your own risk, ideally not in competitive/ranked play.

## Learned moves mode
The app can't read Deepwoken's animation IDs (that needs code injected into the game), so it learns moves from the screen instead:
1. Pick **Learned moves**, press Start, aim the camera at the attacker (keep the watched region on them).
2. Have a friend/dummy use a move; press **F9** the instant it begins. The next N frames are saved as a template.
3. Name it and set its delay so F lands in that move's parry window (the wiki and your own testing tell you this).
4. During play it matches the live region against every template and presses F after that move's delay. "Best match now" shows live scores; tune *Match strictness* between your hit scores and the idle score.
Accuracy depends on camera angle, distance and background staying similar to when you recorded; record each move a few times from realistic angles.
