# meatproxy for macOS

meatproxy is a floating command bar for controlling your Mac with voice or text. It uses on-device dictation, local shortcuts and a visual agent connected through the [Codex app server](https://developers.openai.com/codex/app-server/). Sign in with ChatGPT through Codex.

Try saying **“Open Safari and search Google for the best hotels in Rome.”** Once meatproxy hears “Open Safari and…”, it can open Safari while you finish speaking. It waits for the end of the search before submitting it.

meatproxy is an independent fork of [Volo](https://github.com/federicobarrosgiuffrida/Volo) by Federico Barros and contributors. This fork uses a native AppKit Send button to work around a SwiftUI crash and includes a regression test for repeated clicks. It is not affiliated with OpenAI. The MIT license covers this source code. ChatGPT, Codex services and macOS have their own terms and availability requirements.

If you already use Volo, quit it before launching meatproxy so the keyboard shortcut is available. macOS treats meatproxy as a separate app with its own permissions.

## Build and run

You need macOS 26 or later, Xcode with Swift 6.2 or later, and a recent Codex CLI with app-server support. meatproxy checks the standard ChatGPT and Codex app bundles, /opt/homebrew/bin, /usr/local/bin and ~/.local/bin for the executable. Your ChatGPT account needs access to a model that supports images.

```sh
git clone https://github.com/anmolsrivastavadev-pixel/meatproxy.git
cd meatproxy
MEATPROXY_SIGN_IDENTITY=- zsh build.sh
open build/meatproxy.app
```

This quick start creates an ad hoc signature. For regular use, run `zsh build.sh` without the override to select an Apple Development identity from your keychain. You can also set `MEATPROXY_SIGN_IDENTITY` to a specific identity. Quit meatproxy before replacing its bundle. Keep the same signing identity, bundle identifier and app location across builds to help macOS recognize existing grants.

1. Choose **Sign in with ChatGPT** if Codex is not already connected. Complete sign-in in your browser. The CLI manages credentials.
2. Allow **Screen Recording** and **Accessibility** in System Settings → Privacy & Security. meatproxy checks the grants while the setup window is open. If a checkmark stays off, choose **Restart meatproxy**. If needed, use **Show in Finder** to identify this copy and replace a stale entry in System Settings.
3. Choose **Open meatproxy**. Summon the bar with **Control–Space** or the paper plane in the menu bar. If the shortcut is taken, setup shows the fallback.
4. Type a request and press Return. For speech, install the matching dictation language under System Settings → Keyboard. Choose English (US) or Italian in meatproxy preferences, then click the microphone and grant access. Click the waveform to stop listening.

## Using meatproxy

| Try this | What happens |
| --- | --- |
| Open Calculator | Launches the app locally. |
| Scroll down | Scrolls at the pointer. |
| Highlight Save | Looks for a single matching label using Vision. |
| Click on Settings | Tries an exact local match before using the visual agent. |
| Find the font size control and set it to 18 | Uses screenshots to decide what to do and inspect the result. |

**Actions run automatically.** Watch the screen while meatproxy works. Move the mouse or type in another app to interrupt it. Stop cancels the task and leaves dictation enabled if active. Press **Esc twice within one second** to end the session, stop listening and clear the conversation. Stopping cannot undo actions that have already happened.

## How it works

- **Speech** combines audio level, transcript stability and incomplete phrases. A clear first clause can launch an app, open a tab or scroll early. A pause after an unfinished phrase can leave up to six seconds for a continuation. Noise, recognition errors and late corrections can change the result.
- **Local actions** handle common commands without sending a screenshot. A local Google search opens the query in a browser and sends it to Google.
- **Visual actions** use a temporary Codex thread. The model receives the request, custom instructions, active app name and screenshots of the main display. It can return up to ten actions per batch. meatproxy validates them, performs them and captures the resulting screen for the next step. A task is limited to 48 batches. Repeated lack of progress stops the loop.
- **Latency** varies by task, network, model and account. meatproxy can start a visual request during a short pause and discard the plan if the transcript changes. Model actions wait for the speech endpoint. Partial requests can still use quota. The timer measures submission to first action or reply and excludes dictation. Fast and Ultrafast appear when available and may use more quota or credits.

## Privacy and limitations

meatproxy processes microphone audio on the Mac. It does not stream audio to Codex or write screenshots to disk. Screenshots may include unrelated windows, notifications and confidential information. Preferences and custom instructions are stored locally. Close sensitive windows before use.

The agent can misread a screen, click the wrong target or type in the wrong field. meatproxy restricts some protected apps and instructs the model to leave authentication, payments and irreversible decisions to the user. These checks cannot guarantee safety. Use a disposable document or test account when evaluating automation.

## Tests

```sh
swift test
zsh Scripts/replay.sh
MEATPROXY_LIVE_TEST=1 swift test --filter Integration
```

The default suite skips the two opt-in tests. The replay uses the Samantha voice and installed US English dictation to exercise the audio pipeline in real time. It checks early navigation, the final search and a second command. The live test uses your signed-in Codex account and quota with a generated image. Both use a mock desktop and send no real mouse or keyboard events.

## Contributing

Run the tests and include a reproducible example with changes to speech timing or desktop actions. Use synthetic screens and audio in bug reports. Keep account information, private screenshots and signing material out of commits.

## License

[MIT](LICENSE) © 2026 Volo contributors
