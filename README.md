<p align="center"><img src="docs/hero-dark.png" alt="See your Claude and Codex usage in real time"></p>

# Usage Bar

**Use every drop of your plan.** Usage Bar puts your live Claude and Codex limits in the Mac menu bar, so you never hit a limit by surprise and never let quota you paid for expire unused.

<p align="center"><img src="docs/demo.gif" alt="Usage climbing from green to red, then resetting"></p>

<p align="center"><a href="docs/promo.mp4"><b>Watch the 19-second video</b></a></p>

## What it shows

Works with **Claude only, Codex only, or both**. Installed providers appear automatically; missing providers take no space. When both are installed, right-click the dropdown to choose Show Claude and Show Codex. At least one installed provider stays visible.

For each visible provider, at a glance:

- The model you used last
- Your **5-hour** and **weekly** usage, as a bar and a percentage
- How long until each one resets, rounded so it reads instantly (`46m`, `2h`, `5d`)

| You see | It means |
| --- | --- |
| Green bar | Plenty left |
| Amber bar | 75% used |
| Red bar | 90% used, pace yourself |
| **Bold blue time** | Use it or lose it: the limit resets soon and over 20% is still unspent |

Click the bubbles to unfold one or two compact frosted-black glass columns, exactly as wide as the menu bar bubbles above. Each column lists local live sessions with a full-width title, running or idle state, elapsed time, and cumulative token usage (including cached input). Click a row to open that session in Claude or Codex. Claude desktop links use its host session ID; Claude CLI sessions without a desktop host ID are shown but cannot be opened from this panel. Timers tick each second and sessions refresh every five seconds while open. Scroll for more sessions and hover for full titles and exact token totals. Escape or clicking outside dismisses the panel. Right-click for Refresh, Open at Login, and Quit.

Below each platform's sessions, a weekly pacing bar compares actual allowance used against an even target of 100% by that platform's weekly reset. Seven segments represent seven days; the white marker shows the target right now. The labels show the target percentage and whether usage is ahead, behind, or on pace. Missing or expired reset data is marked unavailable instead of inventing a target.

The blue alert starts an hour before a 5-hour reset and a day before a weekly one. The menu bar continues to show usage and reset countdowns.

| | |
| --- | --- |
| ![See the wall before you hit it](docs/limit-dark.png) | ![Use it before you lose it](docs/reset-light.png) |

## Install

You need macOS 14 or later, Xcode's command line tools, Python 3 with Pillow, and at least one of Claude Code or Codex. Sign in to whichever provider you use. Desktop apps are optional when their CLI is installed; builds use installed app icons when present and fallback icons otherwise. With neither provider installed, a small setup item remains available until you install one.

```bash
git clone https://github.com/judsondunne/usage-bar.git
cd usage-bar
python3 -m pip install pillow
./build.sh
cp -R "Usage Bar.app" /Applications/
open "/Applications/Usage Bar.app"
```

It opens at login. You can turn that off from its menu.

## Details

- **Fits beside the notch.** When the menu bar gets crowded it drops the names rather than disappearing.
- **Frosted glass look** that adapts to light and dark menu bars.
- **Refreshes every two minutes**, and after your Mac wakes.

## Privacy

Usage Bar never sees your passwords or tokens. It asks the Claude Code and Codex command line tools you are already signed in to for your usage, and reads local settings, session registries, and read-only session logs for model names and session statistics. It has no analytics and no server.

Those usage requests are not a documented public API, so an update to either tool could break them.

---

Not affiliated with or endorsed by Anthropic, OpenAI or Apple. Claude, Codex and Mac are trademarks of their owners.
