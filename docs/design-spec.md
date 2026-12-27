# Beutl Mobile — Design Spec

Status: design reference for the iOS/iPadOS client, written from the shipped app. Every rule here describes the
implementation; if a component differs from a rule, fix the component or amend this spec in the same PR.

Related documents:

- [README](../README.md) — build, test and repository layout
- [Remote control protocol](https://github.com/b-editor/beutl/blob/main/docs/remote-control/README.md)
- [Project board](https://github.com/orgs/b-editor/projects/14)

## 1. Product intent

Beutl Mobile is a companion for the agent in Beutl, the desktop video editor. It lets the user keep an eye on an
edit from the phone, talk to the agent, and watch the live picture while away from the desk. It is not a second
editor: editing, timeline changes and exports stay on the desktop.

### Principles

1. **The project is the context.** Every screen says which desktop, project and thread it shows, and a project's
   screen takes on the colours of its picture.
2. **Ask, and watch it happen.** The project's live picture stays on screen above the conversation, so an edit the
   user asks for can be seen while the agent makes it. The full preview is one tap away and zooms out of that
   picture.
3. **Attention first.** What waits for the user — an approval, a question, a desktop that needs this phone approved —
   is the loudest thing on screen. Amber marks waiting for the user, blue marks the agent at work, red marks
   errors and destructive choices.
4. **Live, not reloaded.** Project lists, thread lists, the transcript, the stream and playback follow the desktop's
   live notifications. Offline, the last known copy is explicitly marked and read-only.
5. **Quiet surfaces, clear actions.** Dark surfaces with hairlines carry the content; Liquid Glass is reserved for
   controls that float over content or a picture. One primary action per card.
6. **Native iOS 26.** SwiftUI, Liquid Glass controls, SF Symbols, system typography, system share and authentication
   sheets, VoiceOver, Dynamic Type and Reduce Motion.

### Platform

- iOS and iPadOS 26 or later, dark appearance only (`preferredColorScheme(.dark)`).
- iPhone in portrait is the primary experience. Where the screen is wide enough (720 pt or more: an iPad in
  landscape or without its sidebar, a phone held sideways), the project's conversation and full preview sit side by
  side.
- Localisation: all user-facing copy is English source strings prepared for `String(localized:)`; layout tolerates
  longer translations and Dynamic Type.

## 2. Foundations

The tokens live in [`BeutlTheme`](../ios/BeutlMobile/DesignSystem/BeutlTheme.swift) and the shared components in
[`Components.swift`](../ios/BeutlMobile/DesignSystem/Components.swift). Screens compose these instead of styling raw
shapes.

### 2.1 Colour

The neutrals match Beutl's default DarkBorder theme on the desktop; the accent is Beutl's blue.

| Token | Value | Use |
| --- | --- | --- |
| `accent` | `#2563EB` | primary actions, the current choice, selection, the play button |
| `accentBright` | `#5B95F9` | accent text and glyphs on dark surfaces; the working state |
| `background` | `#0E0E0F` | app background |
| `surface` | `#17181A` | cards, the timeline overview, code blocks |
| `surfaceRaised` | `#1F2023` | content raised on a card: fields, option rows, the work log's discs |
| `surfaceHigh` | `#2A2B2F` | the user's bubble, secondary buttons |
| `border` | white 8% | hairlines around cards |
| `borderStrong` | white 14% | hairlines around pictures: the stage and the player |
| `stroke` | `#222327` | dividers, the work log's line |
| `textPrimary` / `textSecondary` / `textTertiary` | `#EAEBED` / `#9FA0A4` / `#6B6D72` | text levels |
| `online` | `#22C55E` | a desktop online, completed plan steps, a finished export |
| `attention` | `#F5A524` | approvals, control from a phone turned off, untrusted |
| `danger` | `#EF4444` | errors, destructive choices, missing projects |

Status colours are never the only signal: a symbol and a label always go with them.

### 2.2 Typography

- System font (San Francisco); no custom type faces.
- The project list uses the large navigation title; section headers are `title3.bold` with the count in tertiary.
- Card titles use `headline`; supporting copy `subheadline`/`footnote` in secondary; metadata `caption` in tertiary.
- Eyebrows over cards (`Eyebrow`): `caption.bold`, uppercase, tracking 0.6, with a leading symbol.
- Numbers that align or tick (times, timecodes, counts, frame rates) use `.monospacedDigit()`.
- Markdown in messages, descriptions and questions uses the shared `MarkdownView`.

### 2.3 Shape, spacing and motion tokens

| Token | Value | Use |
| --- | --- | --- |
| `Radius.small` | 10 | chips, small thumbnails, image outputs |
| `Radius.medium` | 14 | grid thumbnails, fields, option rows, detail boxes |
| `Radius.large` | 20 | cards, the player, the timeline overview |
| `Radius.extraLarge` | 28 | the full-screen control panel |
| Page margin | 16 phone / 20 iPad | `BeutlTheme.margin(_:)` |
| `BeutlTheme.appear` | `smooth(duration: 0.28)` | cards, capsules and chips that come and go |
| `BeutlTheme.morph` | `spring(duration: 0.38, bounce: 0.12)` | controls that change shape: the stage |

All corners are continuous. The minimum touch target is 44 × 44 pt; icon-only buttons always carry an accessibility
label.

### 2.4 Components

| Component | What it is |
| --- | --- |
| `beutlCard(radius:fill:stroke:)` | A filled rounded rectangle with a hairline; the base of every card |
| `BeutlButtonStyle` | Capsule buttons by role — `primary` (accent), `secondary` (`surfaceHigh` + hairline), `destructive` (red 14% fill, red label) — and size: `regular` (44 pt, body), `medium` (44 pt, subheadline), `compact` (34 pt, subheadline). Pressed: scale 0.97 |
| `CardButtonStyle` | A tappable card that sinks to 0.975 and dims a little under the finger |
| `BusyLabel` | A button label that becomes a spinner while its action runs, keeping the button's size |
| `EqualWidthRow` | Buttons side by side at the widest one's width; inside `ViewThatFits` it falls back to a stack before any label would be cut |
| `Eyebrow`, `SectionHeader` | Card eyebrows and section titles with counts |
| `AgentStatePill` | Over a picture: Working (pulsing dot, white on dark), Needs approval (hand, black on amber), Idle (moon) |
| `PulseDot`, `WorkingBar`, `Shimmer` | Live motion: a breathing dot, an indeterminate light along a 2 pt bar, a sweep across running text. All still with Reduce Motion |
| `StatusDot` | A desktop's presence; green with a halo when online |
| `IconTile` | A symbol in a tinted rounded square, as banners, steps and empty states lead with |
| `StatusCapsule` | A glass capsule about the screen: an error (dismiss), a failed catch-up (Try Again), queued messages, offline |
| `EmptyStateView` | A centred icon tile, title, message and actions for loading failures and empty states |

## 3. Navigation model

```text
Signed out
  ├─ Sign in with Beutl (system browser session)
  ├─ Try the Demo → Projects, over a made-up desktop
  └─ Privacy Policy (browser)

Signed in
  └─ Projects (desktop menu, +, search)
       ├─ Desktop menu: switch desktop, refresh, privacy policy, sign out, delete account
       ├─ New Project sheet
       └─ Project screen
            ├─ Phone upright (< 720 pt): stage over the conversation
            │     ├─ Title → Threads sheet (switch, New Thread)
            │     ├─ ⋯ → New Thread, Threads, Open Preview, Scene, Export Video
            │     ├─ Stage tap → Full preview (zooms out of the stage)
            │     │     ├─ Mark Frame → annotation → attachment on the composer
            │     │     └─ Full screen player
            │     └─ Composer + → Photos or Videos, Mark an Area of the Frame
            └─ Wide (≥ 720 pt): conversation | full preview side by side
```

- On an iPad, `NavigationSplitView` shows the project list as the sidebar (min 320 / ideal 380 / max 440 pt) and the
  chosen project in the detail column, or "No Project Selected". On a phone the same `path` state pushes it, so a
  project stays open when the window changes width.
- The project is held open on the desktop while its screen is shown; leaving the screen closes this phone's hold.
- The stream runs while the project is open and the app is in the foreground, at the quality the user's data use
  picks (§5.5, Sound and data use).

## 4. The stage

The stage is the project's live picture over its conversation on a phone held upright. Implementation:
[`ProjectStage`](../ios/BeutlMobile/Agent/ProjectStage.swift), sized by `ProjectStageLayout` (unit-tested).

### Picture

- The desktop's stream once its first frame arrives; until then, and offline, the stream's latest frame or the
  project's thumbnail (`projects/thumbnail`) stands in. The live video fades in over the still (`easeOut 0.35`).
- The picture keeps the scene's aspect ratio; bars a different shape leaves are filled with the still, blurred
  (28 pt, 50% opacity).
- One picture view moves between the stage's sizes, so folding never restarts the stream.

### Sizes

| Size | Layout |
| --- | --- |
| Open (`regular`) | Full width minus 12 pt margins; height is the scene at that width, held between 150 pt and 34% of the screen's height. Corner radius 22, `borderStrong` hairline |
| Folded (`mini`) | A 64 pt bar on `surface`: the picture in a box 48 pt tall at 8 pt inset, its width following the scene between 1:1 and 16:9; then the scene's name and the timecode (Connecting…, or Try Again once the attempt failed); play/pause; an unfold chevron |

The open stage carries, over a bottom gradient: a status chip at the top-leading corner (Connecting…, Try Again on
failure, Desktop is offline), a glass play/pause circle and a glass timecode capsule (`0:12 / 0:45`) at the bottom
left, mute and Open Preview glass circles at the bottom right, and a 2 pt line along the bottom edge for the
playhead's share of the scene. Only the shown size's controls exist, so the hidden ones are neither tapped nor read
out.

### Behaviour

- Tap: opens the full preview, which zooms out of the stage (`matchedTransitionSource` +
  `navigationTransition(.zoom)`).
- Drag up further than 36 pt, or flick upwards faster than 500 pt/s: folds. Down: opens. A short slow drag, or one
  that goes more sideways than up or down, keeps the size.
- A play, pause or scene switch the desktop refuses says why in a status capsule under the stage, folded or not.
- While the keyboard is up the stage is folded, and it returns to the user's size when the keyboard goes away.
- Changes use `BeutlTheme.morph`; with Reduce Motion, `easeOut(duration: 0.2)`.

### The project's light

Behind the whole project screen, `AmbientBackdrop` draws the same picture blurred (70 pt), saturated (1.5) and at 50%
opacity across the top 62% of the screen, fading to the background. Every project's screen takes on its own colours,
with nothing but the plain background behind the conversation's text. It is decorative and hidden from
accessibility.

## 5. Screens

### 5.1 Sign in

- A breathing accent glow behind the Beutl mark (92 pt, radius 24, accent shadow), still with Reduce Motion.
- Title "Your edit, in your pocket" (`largeTitle.bold`), and "Talk to the agent in Beutl on your desktop and watch the
  project change live, wherever you are."
- A card of three numbered steps with icon tiles: Sign in with Beutl; Approve this phone (check the fingerprint);
  Ask, and watch it happen.
- Bottom, over a fade: the sign-in error in attention colour, "Sign in with Beutl" (primary, full width, spinner while
  the browser session is open), "Try the Demo" (secondary, full width), then in caption the server's host (tertiary)
  and a link to the privacy policy (secondary). Content max width 460 pt.
- Sign-in uses `ASWebAuthenticationSession`; tokens stay in the Keychain and refresh automatically.

### 5.2 Desktop menu and status banner

The project list's leading toolbar item is the desktop menu: a status dot (green with a halo online, tertiary
offline), the desktop's name and a chevron.

1. **Desktops**: one row per account host with its name and `Online · macOS 26.2 · 1.3.0` or
   `Last seen 3 hours ago · Windows 11 · 1.3.0`; a checkmark on the current one. Online hosts first, then by last seen;
   hosts online on the relay but missing from the device list still appear. "Loading…" / "No desktops yet".
2. **Refresh**, **Privacy Policy**, **Sign Out** (destructive) and **Delete Account on Beutl Web**, under the
   account's name. The policy and the deletion open Beutl Web in the browser; the account is deleted there.

The status banner sits at the top of the list's content while the chosen desktop cannot be controlled. It is a card
with an `IconTile`, a title and a message, tinted by its state (gradient from the tint at 10% into `surface`, tint
22% hairline), max width 640 pt:

| State | Symbol / tint | Title |
| --- | --- | --- |
| No desktops | `desktopcomputer`, secondary | No desktops yet |
| Waiting for approval | `lock.shield.fill`, accent | Waiting for approval on <name> — with the fingerprint chip |
| Control from a phone off | `hand.raised.fill`, attention | Control from a phone is off on <name> |
| Untrusted | `xmark.shield.fill`, attention | <name> does not trust this device — with the fingerprint chip |
| Offline | `moon.zzz.fill`, secondary | <name> is offline — showing saved projects and threads |

The fingerprint chip shows this phone's short fingerprint (16 characters in four groups, monospaced, selectable) with
a key symbol; VoiceOver reads the full fingerprint.

#### Demo

The demo runs the app's own screens over a made-up desktop (`Demo/`), without an account or a connection. App Review
uses it too, since nobody is there to approve its phone on a desktop.

- A card at the top of the project list says "This is a demo", that everything is made up and that nothing leaves the
  device, with **Leave Demo** (secondary, compact). The desktop menu has Leave Demo in place of Sign Out and Delete
  Account.
- The agent plays its part: it goes on after an approval or an answer. To a message it answers that this is the demo and
  that nothing was changed. An export ends with a video of 3 seconds, drawn on the phone from the preview's picture.
- It starts afresh each time. The signed-in account, the device key and the chosen desktop are not touched.
- A new screen or action has to work in the demo as well: App Review expects it to show all that the app does.

### 5.3 Project list

```text
┌──────────────────────────────┐
│ ● Studio Mac ⌄           (+) │
│ Projects                     │
│ ┌ status banner ───────────┐ │  only when needed
│ Agents at Work 2             │
│ ┌──────────────────────────┐ │
│ │✋ Needs approval    💬2 ②│ │  active tile: the picture across the card
│ │                          │ │
│ │ Kyoto Travel Vlog        │ │
│ │ Waiting for your approval│ │
│ └──────────────────────────┘ │
│ Recent 4                     │
│ ┌──────────┐ ┌──────────┐    │  grid of thumbnails
│ │     0:58 │ │     1:23 │    │
│ └──────────┘ └──────────┘    │
│ Podcast Ep…  Product Demo v2 │
│ On Beutl Web 1               │
│ [ Search projects          ] │
└──────────────────────────────┘
```

- Large title "Projects", the desktop menu, New Project (+, disabled offline) and `.searchable` ("Search projects",
  case- and diacritic-insensitive). Pull to refresh; `projects/changed` updates in place (`.snappy`).
- **Agents at Work**: projects waiting for approval, then working ones, then by last edit. Each is an
  `ActiveProjectTile`: 16:9, radius 22, the thumbnail full bleed under a top and bottom gradient; the state pill at
  the top left; the thread count chip at the top right with the unread count in an accent capsule;
  the name (`title3.bold`) and "Waiting for your approval · 45 min ago" / "The agent is working · 2 min ago" at the
  bottom; a `WorkingBar` along the bottom edge while working. A tile waiting for approval has a 2 pt amber stroke
  and an amber glow. Tiles flow in an adaptive grid (minimum 320 pt).
- **Recent**: a grid (adaptive 150–260 pt, 14 pt columns, 20 pt rows) of `ProjectGridCard`s: a 16:9 thumbnail
  (radius 14) with the length chip at the bottom right and a `macwindow` chip at the bottom left when the project is
  open on the desktop; under it the name (an accent dot first when a thread is unread) and "20 min. ago · 3 threads".
  A missing project is greyscale at 45% with "Missing on the desktop" in red, and does not open.
- **On Beutl Web**: hosted repositories not cloned on the desktop yet, as grid cards with a cloud tile. Tapping one
  clones and opens it ("Cloning on the desktop…"); a failure shows a red card with Try Again or Refresh Projects.
- On iPad the selected project has a 2–2.5 pt accent stroke.

States: loading shows the list's shape as pulsing placeholders; failure is an `EmptyStateView` ("Can't Load
Projects", Try Again); empty is "No Projects"; an empty search is `ContentUnavailableView.search`. Offline, the cached
list, thumbnails and the offline banner stay; a project opened online before can be opened read-only.

#### New Project sheet

A name field (`title3.semibold`, 54 pt, accent hairline while focused; blank lets the desktop pick a free name), then
**Templates** and **My Templates** as grids of `TemplateCard`s: the frame's shape drawn to scale in a 92 pt box, the
name, the format ("16:9 · 4K") and "3840×2160 · 30 fps". The selected card has an accent fill and stroke and a check
badge. Create (`glassProminent`) shows a spinner while the desktop creates it; errors appear as red cards. Offline, the
sheet says the desktop is offline.

### 5.4 Project screen (phone held upright)

```text
┌──────────────────────────────┐
│ ‹   ✋ Tighten the intro ⌄  ⋯ │  thread title over the project's name
│        Launch Teaser         │
│ ┌──────────────────────────┐ │
│ │ ◌ Connecting…            │ │  the stage
│ │      LIVE PICTURE        │ │
│ │ ▶ (0:12 / 0:45)        ⤢ │ │
│ └━━━━━━━━──────────────────┘ │
│            Trim the dead … ▌ │  the conversation
│ ⌾ Working for 3m 17s         │
│ │ 🔍 find_elements  4 markers│
│ ┌ ✋ APPROVAL NEEDED ──────┐ │
│ │ Allow "export_frame"?    │ │
│ │ [      Allow once      ] │ │
│ │ [Allow for session][Decline]│
│ └──────────────────────────┘ │
│ ( +  Ask the agent…   ◆⌄  ⏹ )│
└──────────────────────────────┘
```

#### Title, threads and menu

- The title (`ToolbarItem(placement: .title)`) is the thread's title over the project's name, led by the thread's
  state (a pulsing dot while working, an amber hand while waiting) and followed by a chevron. On a short bar (a phone
  held sideways) only the title shows. Tapping it opens the **Threads** sheet.
- The Threads sheet (medium and large detents) starts with New Thread, then the threads as the desktop orders them
  (pinned first, then latest activity). Each row: a 34 pt state tile (amber hand, pulsing dot, or the provider's
  mark), the title (semibold when unread, two lines), and "Needs approval · Claude Code · claude-opus-5-5 · 1 min.
  ago"; a checkmark on the one shown, an accent dot when unread. The footer says "Older threads are on the desktop."
  when the desktop capped the list.
- The ⋯ menu: New Thread, Threads; Open Preview, Scene (when the project has more than one), Export Video. In the wide
  layout New Thread and the preview's mute are toolbar buttons.

#### Conversation

The feed is padded 18 pt (24 on iPad, max width 820), and follows its end while the user is at the bottom; scrolling
up stops following until they return. Reaching the top or "Load earlier activity" (glass capsule) fetches the page
before the held history. The text on the screen stays in its place when earlier activity comes in above it: turns, or
the steps before those shown of a turn whose work is open. While a finger, or the fling it left, moves the feed, they
wait until it rests. When the desktop goes back to an earlier message, to edit it or to try it again, that turn and
every later one leave the feed at once.

- **User message**: a bubble at the trailing edge (`surfaceHigh`, corners 20 with the bottom-trailing one 6, at most
  85% of the width, 15 × 11 pt padding). Attachments sit above the text as small chips (photo, film, frame or
  paperclip); the time is a tertiary caption under it.
- **Reply**: Markdown without a bubble. After the turn's final reply: copy (turns into a checkmark for 1.5 s) and the
  time.
- **Work section**: a header row with a 26 pt disc (a pulsing dot while running, a check when done), "Working for
  3m 17s" shimmering, or "Worked for 42s" and "5 steps"; open while running, folded after.
- **Work log**: the turn's steps, one under the other, their 26 pt discs joined by a 1.5 pt `stroke` line. A step's
  symbol follows its kind (thought, inspection, command, edit, image, tool); a failed one has a red disc. Its label is
  the tool's name (primary, medium) and the first line of its output (tertiary). A chevron opens its detail in a box
  (`surface`, radius 14, at most 260 pt, scrolling): Input and Output eyebrows over monospaced caption text, image
  outputs at most 320 × 180. Cut outputs are fetched with `threads/toolOutput` when opened. A group of finished calls
  opens in place, its calls joining the log. Replies inside a turn's work are indented to the log's text.
- **Plan**: a card with "Plan", "1 of 4", a green progress bar, the explanation and the steps (completed: green check
  and struck-through text; running: a turning dotted circle; pending: an empty circle).
- **Notices**: a failed turn is a red card with the error; a stop or a warning is a step in the log.
- **Dividers** (compaction, cleared context, new model): a capsule label on a hairline.
- **Live status**: at the end of the feed, a disc with the activity's symbol pulsing and its label shimmering.
- **Generative UI cards**: desktop-authored cards rendered natively on `surface` cards (radius 20, padding 16):
  option galleries, forms, comparisons, curves, property editors and tool cards follow the card contract in
  `AgentUiSurface`; actions are capsules (primary accent, others `surfaceHigh` with a hairline); a cut card shows a
  retry state.
- **Empty**: "No conversation yet" / "Ask the agent to edit this project."

#### What waits for the user, and the composer

The bottom of the screen stacks, over a fade into the background:

1. **Approval** (while one is pending): a card fading from amber into `surface` with an amber hairline and a shadow;
   "APPROVAL NEEDED" with a hand, "1 of N" when more wait; the question ("Allow “export_frame” to run?"), the
   description scrolling within 96 pt; then **Allow once** (primary, full width) and the other decisions — Allow for
   session (secondary), Decline / Always decline (destructive) — side by side at one width, or stacked when they
   do not fit. The chosen button shows a spinner and all decisions wait while the answer is in flight.
2. **Status capsules**: a failed live catch-up (Try Again when it can be retried), a refused action (dismiss), queued
   messages.
3. **Question** (in the composer's place): a card fading from blue into `surface` with "THE AGENT ASKS" and "2 of 3
   answered"; each question's header, its Markdown text, its options as rows (a radio or a checkbox; the chosen one
   has a 16% accent fill and a 1.5 pt accent stroke), and "Or type your own answer"; the questions scroll within
   300 pt; **Send Answers** becomes primary once every question has an answer.
4. **Attachments**: the frame chip (the frame with an accent stroke when an area is marked, "Frame at 0:12",
   "Marked area 640 × 360" or "Whole frame") and the photo or video chip ("Adding to the project…" while it uploads),
   each with a remove button.
5. **Composer**.

The composer is one component with two forms that keep the text, focus and caret across the change
(`spring(duration: 0.32, bounce: 0.12)`): a glass capsule (radius 24) while the text fits one line, and a glass card
(radius 26) with the text above a toolbar row once it wraps or has a newline.

```text
capsule:  [ + ]  Ask the agent…              [◆⌄] [↑]
card:     ┌──────────────────────────────────────────┐
          │ Longer instruction text…                 │
          │ [ + ]          Claude Opus 5.5 Medium ◆⌄ [↑]│
          └──────────────────────────────────────────┘
```

- **+** opens Photos or Videos (imported into the project's materials) and Mark an Area of the Frame (when the stream
  is live); it is disabled when neither is possible.
- The model control shows the provider's mark (`accentBright`) and a chevron, with the model's name and effort in the
  card. On a new thread it chooses the provider, model and effort; on a thread it shows the thread's.
- Send is a 34 pt circle in a 44 pt target: accent when there is something to send, dim otherwise, a spinner while
  sending, and a red Stop while a turn runs and nothing is typed. There is no dictation button; the keyboard's own
  dictation works in the field.
- Placeholder "Ask the agent…"; while a permission is pending, "Send feedback to decline this request".
- Offline, the composer and the request cards give way to "Desktop is offline. Showing a saved copy of this
  conversation."

#### New thread

The provider's mark in a 52 pt tile, "New Thread", and the provider line ("Claude Code · Claude Opus 5.5 · High");
then "Try asking" with four suggestions (trim the dead air, title cards per section, match the clips' colours,
background music) that fill the composer when tapped. Offline there is no new thread: "No Saved Threads".

### 5.5 Full preview

On a phone it opens from the stage as a full-screen cover that zooms out of it, and pulls down to close (not while
marking a frame). In the wide layout it is the pane beside the conversation, without a composer of its own.
Implementation: [`PreviewView`](../ios/BeutlMobile/Preview/PreviewView.swift).

```text
┌──────────────────────────────┐
│ ⌄        Main ⌄        ♪  ⇪  │  close · scenes · mute · Export
│          Launch Teaser       │
│ ┌──────────────────────────┐ │
│ │         player           │ │
│ └──────────────────────────┘ │
│ ━━━━━━━●━━━━━━━━━━━━━━━━━━━━ │
│ 00:12:12     30 fps 00:44:29 │
│ [Full ⌃⌄] ◀▮  (▶)  ▮▶ (⌗ ⤢) │
│ ┌ Timeline ────────────────┐ │
│ └──────────────────────────┘ │
│ ( +  Ask the agent…   ◆⌄  ↑ )│
└──────────────────────────────┘
```

- **Header** (phone): close (chevron down), the scene's name over the project's with a title menu of the scenes, mute
  and Export Video.
- **Player**: the scene's aspect ratio across the width, at most 52% of the pane's height and no taller than what the
  controls leave; radius 20 with a `borderStrong` hairline. Over it: "Connecting to the desktop…" in a glass capsule;
  a failure panel with Try Again; offline, "Desktop is offline. Preview is unavailable."
- **Scrubber**: the system slider in accent; under it the playhead's timecode, the frame rate and the last frame's
  timecode (caption, monospaced digits), updated up to 30 times a second while playing. VoiceOver: "Playhead" with
  the timecode.
- **Transport**: the resolution menu on the leading side; previous frame (46 pt glass), play/pause (62 pt accent circle
  with a glow) and next frame centred, frame steps repeating while held; Mark Frame and Full Screen (40 × 42 pt each)
  in one glass capsule on the trailing side. A side may take 81 pt, which keeps the playback buttons in the centre on
  every iPhone held upright. Below 360 pt of width the tools take a row of their own above the playback buttons. Space
  toggles play/pause.
- **Resolution menu**: its button (42 pt glass capsule) shows Full, 1/2 or 1/4 on one line, and 1/1 where a language's
  word for Full does not fit. The menu names them as the desktop's player does, Full / Half (1/2) / Quarter (1/4), with
  their pixel sizes, then Data Use.
- **Timeline overview**: fills the height left (`surface`, radius 20, hairline); hidden while shorter than its
  header, ruler and one row. One row per track with elements in the desktop's order and colours; pinch zooms
  between fit and the line's maximum; tapping an element seeks to its start, tapping the ruler or a gap seeks there;
  the playhead stays in view while playing unless the user is touching it. VoiceOver reads it as one element.
- **Composer**: the same composer and drafts as the conversation, sending to the thread shown or starting the new
  thread's draft. A successful send closes the full preview to show the message and the reply; a refusal keeps the
  draft and says why.
- With the keyboard up, the timeline gives up its room before the player does; once that room is gone, the player
  shrinks to keep the controls in view (#41 tracks keeping it whole).

#### Sound and data use

- **Mute** turns the preview's sound off on this phone, which silent mode does not: the preview plays in the
  `playback` category. It is on the stage, in the full preview's header, in the wide layout's toolbar and in full
  screen, and it is kept for every project and launch.
- **Data Use**, in the resolution menu, is kept the same way:

| Choice | Stream quality (`preview/setQuality`) | Paused while an agent works |
| --- | --- | --- |
| Automatic on a mobile network, a Personal Hotspot or in Low Data Mode | `reduced` | `background` |
| Automatic on any other network | `full` | `full` |
| Always Full Quality | `full` | `full` |
| Always Save Data | `reduced` | `background` |

- `full` takes up to 60 MB a minute while playing. `reduced` takes up to 16 MB, for 15 frames a second up to 1280
  pixels with sound. `background` takes up to 2 MB, for 4 small frames a second without sound.
- Play raises `background` to `reduced` before the scene starts, so its sound is there from the first frame.
- A paused scene keeps `reduced`: dragging the playhead takes as much data as playing, and playing need not wait for a
  switch.
- A desktop without the `playback.reduced` capability is asked for `full` in its place with Automatic, and for
  `background` with Always Save Data. That one has no sound, so mute is dimmed.

#### Marking a frame

- **Mark Frame** (in the transport, or Mark an Area of the Frame in the conversation's + menu) pauses playback and
  freezes the shown frame. From the conversation it opens the full preview in this mode once the frame is captured,
  and returns to the conversation once the frame is attached or the marking is cancelled. Closing the full preview
  ends the marking, and a capture still on its way is dropped.
- The editor shows Cancel, a "Frame at 0:12" glass chip and **Attach** over the frozen frame (accent 60% border).
  Dragging on it marks a rectangle (at least 4% of the frame each way); outside it is dimmed 50%, the rectangle has
  a 2 pt `accentBright` stroke with a 12% accent fill and white corner handles. The line under the frame says what to
  do, then "Area marked. Drag again to redraw it." with Clear.
- Attach sends the frame as a JPEG within the desktop's 64 KiB limit, its scene time, and the rectangle in scene
  pixels when one is marked; the frame chip appears over the composer. VoiceOver reads the marked area as
  percentages.

#### Full screen

Black, the player filling the screen; a tap shows or hides the controls, which hide by themselves three seconds after
the last touch while playing and stay while scrubbing or showing an error. At the top: close, the scene's name, mute
and the resolution menu; at the bottom a glass panel (radius 28) with the scrubber and the transport. The status bar
and the home indicator hide with the controls.

### 5.6 Wide layout

At 720 pt and wider the project screen puts the conversation on the left and the full preview on the right,
separated by a 1 pt `stroke` divider, with no stage. Both are live at once. The preview pane has no composer; the
conversation's composer is used. Narrower — an iPad in portrait beside the sidebar, narrow multitasking — the screen
uses the stage layout of §5.4. Resizing keeps the project, the thread and the drafts.

### 5.7 Export

Export Video (⋯ menu, or the full preview's header) starts an export of the scene played now, or shows the export
still running, and opens a sheet. A finished or failed export gives way to a new one, as the project may have changed
since. The sheet (medium and large detents) has a 112 pt ring: accent progress with the percentage while exporting and
while saving to this phone, a green ring with a check when done, a red one with an exclamation mark on failure. Under
it the title (Exporting on the desktop…, Saving to this phone…, the file's name, The export didn't finish, The
download didn't finish) and the frame count or the error. Actions: Cancel Export (destructive) while exporting; Share
(primary) and Save to Photos (secondary, "Saved to Photos" once done) when complete; Try Again on failure. When only
the download failed, Try Again downloads the finished video again; it exports again when the desktop no longer has it.
The video on the phone is a temporary copy: the next download or the next launch removes it.

## 6. Motion and feedback catalogue

| Interaction | Motion | Notes |
| --- | --- | --- |
| Stage fold / open | `BeutlTheme.morph` | keyboard folds it too; Reduce Motion `easeOut 0.2` |
| Stage → full preview | system zoom navigation transition | pull down to close, except while marking a frame |
| Live video over the still | `easeOut(duration: 0.35)` | on the first decoded frame |
| Project light / stage still | `easeOut(duration: 0.6)` | thumbnail → live frames |
| Composer capsule ⇄ card | `spring(duration: 0.32, bounce: 0.12)` | text, focus and caret stay put |
| Cards, capsules, chips appear | `BeutlTheme.appear` | move from the bottom with a fade |
| Work section / step opens | `.snappy(duration: 0.24)` | selection haptic |
| Project list changes | `.snappy` | sections animate on changes and search |
| Buttons pressed | scale 0.97, `.snappy(duration: 0.18)` | cards sink to 0.975 |
| Pulse dot, working bar, shimmer | 1.4 s / 1.6 s / 2.4 s loops | still with Reduce Motion |
| Full-screen controls | `easeOut(duration: 0.22)` | hide after 3 s while playing |
| Send / Stop / play / pause / copy | symbol replace | state changes while an action is in flight |

Feedback rules:

- Buttons show an inline spinner and disable while their action is in flight (send, stop, approvals, answers,
  starting a thread, creating a project); text and drafts stay in place on refusal.
- Errors use a status capsule near the action with a dismiss control; failures that can be retried show Try Again.
- The stream's state is shown only when it is not live (connecting, failed, offline).

## 7. State matrix

| Screen | Loading | Empty | Error | Offline (cached) |
| --- | --- | --- | --- | --- |
| Projects | pulsing placeholders | No Projects | Can't Load Projects + Try Again | banner + cached list, read-only |
| Project | spinner | No Saved Threads (offline new thread) | Can't Open the Project + Try Again | saved threads read-only; no new thread |
| Thread | spinner (no turns) | No conversation yet | Can't Load the Thread + Try Again | saved conversation; offline capsule instead of the composer |
| Stage | Connecting… chip | — | Try Again chip | Desktop is offline chip over the thumbnail |
| Full preview | Connecting to the desktop… | — | play.slash panel + Try Again | moon panel, "Preview is unavailable" |
| Status banner | hidden until loaded | No desktops yet | — | offline / approval / control off / untrusted |

## 8. Accessibility and localisation

- **VoiceOver**: every icon-only control has a label; thumbnails, the stage's picture and the project's light are
  decorative and hidden; tiles and cards combine their children with a state value; the stage offers "Fold the
  Stage" / "Open the Stage" as an action and only the shown size's controls; the timeline overview is one element
  with a summary; the fingerprint chip reads the full fingerprint.
- **Dynamic Type**: system text styles throughout; the composer grows into its card; cards scroll internally (request
  descriptions, question lists, tool details) rather than pushing their buttons off-screen; button rows stack when
  their labels would not fit.
- **Reduce Motion**: the stage folds with a short fade; the glow, pulse, working bar and shimmer stand still.
- **Contrast**: text sits on the plain background or on cards, never on the picture without a gradient; accent text
  uses `accentBright`.
- **Localisation**: English is the source; plurals use string catalogs; dates and relative times use the system
  formatter; timecodes and frame rates use locale-independent digits.

## 9. Implementation map and open items

| Area | Primary implementation | Tests |
| --- | --- | --- |
| Tokens and components | `DesignSystem/BeutlTheme.swift`, `DesignSystem/Components.swift` | — |
| Sign in | `Account/SignInView.swift` | `AccountSessionTests` |
| Desktop menu / banner | `Hosts/HostPicker.swift`, `Hosts/HostStatusBanner.swift` | `HostsTests` |
| Demo | `Demo/DemoMode.swift`, `Demo/DemoDesktop.swift`, `Demo/DemoAgentSource.swift` | `DemoTests` |
| Project list | `Projects/ProjectListView.swift`, `Projects/ProjectCards.swift`, `Projects/NewProjectSheet.swift` | `ProjectListModelTests` |
| Project screen and stage | `Agent/AgentProjectView.swift`, `Agent/ProjectStage.swift`, `Agent/AgentBackdrop.swift`, `Agent/ThreadListSheet.swift` | `ProjectStageLayoutTests` |
| Conversation | `Agent/AgentThreadView.swift`, `Agent/AgentRowViews.swift`, `Agent/AgentComposer.swift`, `Agent/AgentNewThreadView.swift`, `Agent/AgentSurfaceViews.swift` | `AgentThreadModelTests`, `AgentThreadActionTests`, `AgentComposerTests`, `AgentUiSurfaceTests` |
| Full preview and timeline | `Preview/PreviewView.swift`, `Preview/PreviewSettings.swift`, `Preview/PreviewTimelineOverview.swift`, `Agent/PreviewAgentComposer.swift` | `PreviewModelTests`, `PreviewComposerTests` |
| Frame annotation | `Preview/PreviewFrameAnnotation.swift` | `PreviewFrameAnnotationTests` |
| Export | `Agent/AgentExportModel.swift`, `Agent/ExportedVideos.swift` | `AgentExportModelTests`, `ExportedVideosTests` |
| Offline cache / read-only | `RemoteControl/RemoteCacheStore.swift`, `Projects/RemoteProjectListSource.swift`, `Agent/RemoteAgentSource.swift` | `OfflineCacheTests` |

Screenshots with made-up data: launch with `-BeutlFakeData connected` (or `approval`, `control-off`, `offline`,
`signed-out`), `-BeutlFakeOpen <project>[/<thread>]`, `-BeutlFakeTab preview|fullscreen` and `-BeutlFakeStage mini`;
see [`FakeData`](../ios/BeutlMobile/Hosts/FakeData.swift).

Open design and implementation items on the board:

- #38 — resolve the thread model's display name and effort in the composer.
- #41 — keep the full preview's player at its full size while typing in its composer.
- #44 — push notifications for approvals, finished turns, errors and finished exports.
- #47 — TestFlight external testing and App Store release.
