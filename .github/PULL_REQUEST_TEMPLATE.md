<!--
For AI agents only. Human authors can skip this note and fill in the sections below as usual.

Start the description with up to three slides, so that the reviewer takes in the PR on one screen:
  1. What changes: a one-line headline and a picture of the change, such as before/after captures.
  2. Why and how: why the change is needed and how it works, in a few points or a small diagram.
  3. What to check: the trade-offs the reviewer accepts, breaking changes, whether the protocol pin
     moves, and the test results, failures included. Write "None" or "No" instead of leaving one out.
A small PR may put slides 1 and 2 on one slide. Write the slides in English with few words. Lay each
one out in HTML at 1600x900 with no text under 28 px, render it to a PNG with a headless browser,
look at the PNG, and attach it with `--attach` under alt text that names it:
![1. What changes](./slide1.png). Do not draw slides with an image-generation model; it garbles text.

Under the slides, put the "Fixed issues / References" section, so that `Closes #...` stays outside
any fold. Then fold every other section, in full, into one <details> block; full-size captures stay in
"Screenshots / Screen recordings". Leave a blank line after </summary> and before </details>, or GitHub
shows the Markdown inside as plain text:

<details><summary>Full description</summary>

## Description
...

</details>

Do not hide the text in an HTML comment instead: `--attach` does not rewrite images inside a comment,
and on the PR page only people who can edit the PR can read it. When the description changes, for
example after review fixes, update the slides to match.
-->

## Description
<!-- What does this PR do and why? Bullet points encouraged. -->

## Screenshots / Screen recordings
<!-- Show what this PR changes on screen. Write "None" if nothing visible changes.
     - UI: a simulator or device screenshot, or a short screen recording of the new behavior
     - Layouts that differ by size class: iPhone and iPad, and light and dark where it matters
     Put everything below this comment: text inside it stays hidden, and `--attach` does not rewrite it.
     Drag images or videos in, or pass them to `gh pr create` / `gh pr edit` with `--attach`
     (gh rewrites Markdown references to the attached files; it leaves <img src> tags alone).
     Before / after side by side:

     | Before | After |
     | --- | --- |
     | ![Before](./before.png) | ![After](./after.png) |

     Fold long galleries into <details><summary>More</summary> ... </details>. -->

## Affected areas
<!-- Check the parts this PR touches. -->
- [ ] iOS app UI (`ios/BeutlMobile`, screens and view models)
- [ ] Remote control client (`ios/BeutlMobile/RemoteControl`: keys, handshake, session, transports)
- [ ] Account and hosts (sign-in, tokens, desktop list)
- [ ] Protocol types (`protocol/`, `scripts/`, generated Swift)
- [ ] Android app (`android/`)
- [ ] Build / CI / distribution / docs only

## Breaking changes
<!-- Changes that need a newer desktop, a newer Beutl Web, or a data migration on the phone
     (Keychain items, stored settings). Write "None" if there are none. Breaking PRs use a
     `feat!:` / `refactor!:` title and a `BREAKING CHANGE:` commit footer. -->

## Protocol pin
<!-- Does this PR move `protocol/BEUTL_COMMIT`? Give the new b-editor/beutl commit and the desktop
     PR that added what the app now uses, or "No". A pin to an unmerged branch must say so. -->

## Test plan
<!-- - Unit tests added or updated (path + brief intent)
     - The simulator and OS version the tests ran on, and the pass / fail / skip counts
     - Manual steps for behavior changes, and the desktop Beutl build used if the change talks to one -->

## Fixed issues / References
<!-- - Closes #1234
     - Project board: b-editor/projects/14 ("item title")
     - Leave blank if none -->

---
<!--
Reminders:
- New logic ships with an XCTest under `ios/BeutlMobileTests/`.
- UI changes come with iPhone and iPad simulator captures.
- Generated protocol types are never edited by hand; run `scripts/update-protocol.sh`.
-->
