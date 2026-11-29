# Touchbar Claude

A little Claude guy on your MacBook Touch Bar that shows what Claude Code is doing!

## What it shows

#### Ready
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 11 59 PM" src="https://github.com/user-attachments/assets/058f16f5-76c1-4f45-9292-b77e7c42cda8" />

#### Building
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 16 PM" src="https://github.com/user-attachments/assets/f3cc5c26-6fd3-4e77-859f-e0691de239e5" />

#### Needs you
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 14 10 PM" src="https://github.com/user-attachments/assets/0b59dc49-53f1-4e6f-96f6-c5e7075de15d" />

#### Done
<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 22 PM" src="https://github.com/user-attachments/assets/a2861c89-4eed-4410-bb4d-6cda91e292b5" /><img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 12 19 PM" src="https://github.com/user-attachments/assets/7c75d239-2dea-45ea-bd3e-bbdf167442d4" />

## Tap and hold

- **Tap** the mascot to jump back to your Claude session. It restores a minimized or closed window, or opens Claude if it isn't running.
- **Tap** while Claude is already in front to see details: the model and your plan limits. They stay up until Claude's status changes.
- **Hold** the mascot to see details any time.
- When Claude asks you to choose, the answers show up as buttons. **Tap one** to answer right from the Touch Bar (needs the Accessibility permission from setup).

Limit bars turn yellow when you're on pace to run out around the reset, and red when you'll run out well before it or are above 90%.

<img width="1085" height="30" alt="Touch Bar Shot 2026-11-20 at 5 14 20 PM" src="https://github.com/user-attachments/assets/3831dce5-7ea0-47c0-8e76-859f89dd1ff4" />

## Install

Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/murdrd00/touchbar-claude/main/setup.sh | bash
```

It walks you through each step, tells you before macOS asks for anything, and says when it's safe to close the window. Run the same command again to update.

You'll need a Mac with a Touch Bar and Claude Code (or the Claude desktop app). If Apple's Command Line Tools aren't installed, setup offers to install them.

## Uninstall

```bash
curl -fsSL https://raw.githubusercontent.com/murdrd00/touchbar-claude/main/setup.sh | bash -s -- --uninstall
```

## Working on the code

From a clone: `./build.sh` rebuilds, `./install.sh` builds and installs the hooks, `./install.sh --uninstall` removes them. With an Apple Development signing identity on your Mac, rebuilds keep their permissions.
