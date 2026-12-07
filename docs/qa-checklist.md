# Kairo, 5-minute check

Quit any pet you already have open, then `swift run KairoApp`. Glass is the alert sound. Railway is skipped.

- [ ] Drag the dragon. Let go. It stays where you dropped it. Open the panel, drag again: the panel closes while you drag.
- [ ] Click the dragon. The usage panel opens. Click again and it closes. Esc or a click outside also closes it.
- [ ] Hover the empty space around the dragon: the click falls through. Hover the body: the cursor hits the pet.
- [ ] In the panel, switch Tokens and Cost. The charts follow. Click the speaker: the icon changes to muted, click again and it comes back.
- [ ] If the panel is taller than the screen, scroll it. The header stays put.
- [ ] Mute off. Trigger a high-priority event (`kairo notify --title "QA" --body "sound" --priority high --source cli`). You hear Glass once. Mute, trigger it again: silence.
- [ ] Sleep and wake. In config.json set `"idle": {"minutes": 1}`, restart, and don't touch the keyboard or mouse for about a minute. The pet plays sleep and holds the last frame. Move the mouse: it plays wake and returns to idle. Put it to sleep again, then send an alert: it wakes straight into the alert pose, not the wake animation.
- [ ] Pomodoro badge. `kairo pomodoro start 1 1`. A badge counts down beside the pet. Click the badge: the timer stops and the badge goes away. Quit and reopen during a longer timer: the countdown continues from where it was.
- [ ] Calendar line. With calendar access on, an event inside the next 12 hours shows one line at the top of the panel (title and "in N min"). An event further out, or one that has ended, does not.
