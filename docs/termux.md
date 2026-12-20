# Run the Claude bridge on the phone (Termux)

**Status: not tested yet.** These steps use community projects. Anthropic does not publish a Claude Code build for Android.

The Claude Code CLI ships as a Linux binary (glibc and musl). Android uses another C library (bionic), so the binary needs a helper to start.

## Steps

1. Install Termux from F-Droid or from its GitHub releases. Do not use the Play Store build: the glibc helper does not work in it.
2. In Termux:
   ```sh
   pkg update && pkg install nodejs git
   ```
3. Install Claude Code with the `glibc-runner` method from [claude-code-android](https://github.com/ferrumclaudepilgrim/claude-code-android). This method runs the official binary without changes.
   **Caution:** Do not use methods that patch the binary. Anthropic's terms refer to the unmodified Claude Code binary.
4. Sign in with your plan:
   ```sh
   claude        # then type /login and finish the sign-in in the browser
   ```
5. Copy `bridge/claude-bridge.mjs` to the phone and start it:
   ```sh
   termux-wake-lock
   CLAUDE_BIN="$(command -v claude)" node claude-bridge.mjs
   ```
6. In PhoneDive, select Claude and keep the bridge address `http://127.0.0.1:8765`.

## vivo and other phones with strict battery rules

Allow Termux to run in the background. Without this, the system can stop the bridge.
