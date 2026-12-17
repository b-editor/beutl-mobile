# Beutl Mobile — Design Spec

Status: design reference for the iOS/iPadOS client, written from the shipped app and the concept mock.
Shipped behaviour is described from the implementation; sections marked **Planned** are the mock's remaining
proposals and are not implemented yet.

Related documents:

- [README](../README.md) — build, test and repository layout
- [Remote control protocol](https://github.com/b-editor/beutl/blob/main/docs/remote-control/README.md)
- [Project board](https://github.com/orgs/b-editor/projects/14)

## 1. Product intent

Beutl Mobile is a companion for the agent in Beutl, the desktop video editor. It lets the user keep an eye on an
edit from the phone, talk to the agent, and check the live picture while away from the desk. It is not a second
editor: editing, timeline changes and exports stay on the desktop.

### Principles

1. **The project is the context.** The screen always says which desktop, project and thread are being shown.
2. **The picture is one shared object.** The agent screen's blurred backdrop and the preview's player are the same
   frame layer. Moving between them changes what that layer means, not which layer is on screen.
3. **Agent first, preview one gesture away.** On iPhone the agent conversation is the home of a project; the preview
   is reached by a horizontal swipe or the Agent / Preview control. On iPad both are visible together.
4. **Live, not reloaded.** Project lists, thread lists, the transcript, the preview stream and playback state follow
   the desktop's live notifications. Offline, the last known copy is explicitly marked and read-only.
5. **Quiet surfaces, clear actions.** Dark, translucent surfaces sit over the project's picture. Accent is reserved
   for the current choice and primary actions; amber and red are reserved for attention and danger.
6. **Native iOS 26.** The app uses SwiftUI, Liquid Glass bars and controls, SF Symbols, system typography, system
   share / authentication sheets, VoiceOver, Dynamic Type and Reduce Motion.

### Platform

- iOS and iPadOS 26 or later, dark appearance only (`preferredColorScheme(.dark)`).
- iPhone is the primary one-pane experience; iPad (regular horizontal size class) uses a two-pane layout.
- Landscape and portrait, all supported iPhone and iPad sizes, keyboard and pointer trackpad on iPad.
- Localisation: all user-facing copy is English source strings prepared for `String(localized:)`; layout tolerates
  longer translations and Dynamic Type.

## 2. Foundations

### 2.1 Colour — Beutl DarkBorder

The app matches Beutl's default DarkBorder theme. Tokens live in
[`BeutlTheme`](../ios/BeutlMobile/Account/BeutlTheme.swift):

| Token | Value | Use |
| --- | --- | --- |
| Accent | `#2563EB` | selected controls, primary actions, online / active emphasis, unread count |
| Background | `#0E0E0F` | app background; opaque scrim over the shared picture |
| Surface | `#17181A` | project cards, host banner, cards on top of the backdrop |
| Border | white 9% | hairlines, card strokes, player outline |
| Stroke strong | `#333437` | thumbnail stroke, stronger card border |
| Stroke | `#222327` | dividers, subtle borders |
| Text primary | `#EAEBED` | titles, body on surfaces |
| Text secondary | `#9FA0A4` | supporting copy, unselected controls |
| Text tertiary | `#63656A` | metadata, idle labels |
| Online | `#22C55E` | online status dot |
| Warning / attention | `#F59E0B` | waiting states, approvals, control-off |
| Missing / danger | `#EF4444` | errors, destructive choices, missing projects |

Conversation surfaces use the system's translucent `.fill.quaternary` over the blurred frame rather than an opaque
card, so the project remains visible through the conversation. The preview stage is black behind the stream.

Scrim over the shared picture on the agent screen:

| Layer | Value at agent (`p = 0`) | Value at preview (`p = 1`) |
| --- | --- | --- |
| Base dim (`BeutlTheme.background`) | opacity `1` | opacity `0` |
| Vertical gradient | `black 0.42 → 0.58 → 0.72`, multiplied by scrim | hidden |
| Picture blur | `9 pt` (before scaling) | `0 pt` |
| Picture saturation | `1.25` | `1.0` |

### 2.2 Typography

- System font (San Francisco); no custom type faces.
- Navigation titles use inline navigation titles with a title menu; project list uses the large navigation title.
- Hierarchy: headline for project names and row titles; subheadline for supporting details and section headers;
  footnote/caption for metadata, capsules and chips; title2/title3.bold for sign-in and request-card headlines.
- Numbers that align in columns (times, timecodes, durations, frame rates) use `.monospacedDigit()`.
- Markdown in messages, descriptions and question text uses the shared `MarkdownView`.
- Code blocks and generated UI use the translucent quaternary surface and corner radius 20.
- Minimum touch target: 44 × 44 pt; icon-only buttons always carry an accessibility label.

### 2.3 Shape, materials and spacing

| Element | Corner radius | Notes |
| --- | --- | --- |
| Project card | 16 | surface; 1 pt stroke; attention stroke at 45% amber when waiting |
| Host status banner | 14 | surface; 1 pt border; 14 pt padding |
| Thumbnail | 10 | 112 × 63 pt in project rows |
| Player and shared picture landing | 14 | player outline 1 pt border |
| Conversation user bubble | 20 | quaternary fill; max 85% of feed width; 14 × 10 pt padding |
| Request card / question option | 16 | translucent card; selected accent border/tint |
| Timeline overview | 20 | quaternary surface, no border |
| Composer capsule / card | 24 / 30 | Liquid Glass; continuous corners |
| Status capsule | 22 | Liquid Glass pill; min height 44 pt |

Spacing and widths:

- Screen horizontal padding: 16 pt on phone, 20 pt on iPad for transcript content.
- Preview content: 12 pt horizontal phone / 20 pt iPad, top 6 pt, content max width 1000 pt.
- Transcript content: max width 960 pt on iPad, otherwise full width; top/bottom padding 12 pt.
- Project grid: horizontal padding 16 pt, bottom 24 pt, column gap and row spacing 12–14 pt; phone columns are
  adaptive with a 360 pt minimum, so landscape shows two columns.
- iPad project sidebar: minimum 320 pt, ideal 380 pt, maximum 440 pt.
- Composer: +/- 44 pt button targets, 32 pt circular send target inside a 44 pt hit area; card text inset
  14 top / 18 leading / 6 bottom / 18 trailing; compact model control width 54 pt.
- Glass materials: `.buttonStyle(.glass)` for secondary round/icon controls, `.glassProminent` for the primary
  action, `.glass` capsules for chips and status; the Agent / Preview segmented control hides its extra shared
  background so it stays a single capsule.

### 2.4 Layout language

- Cards and controls float over the frame on the agent and preview screens. There is no full-screen opaque
  container over the picture behind the agent.
- The bottom inset on both agent and preview screens is the action area: requests, status capsules, composer. Content
  scrolls behind it, with a gradient fade to background so text never collides with the glass.
- iPhone navigation is a single stack (projects → project screen). iPad is a split view with the project list as the
  sidebar and the chosen project in the detail column.

## 3. Navigation model

```text
Signed out
  └─ Sign in with Beutl (system browser session)

Signed in
  └─ Projects (host switcher + project list)
       ├─ Host menu: switch desktop, refresh devices, sign out
       └─ Project screen
            ├─ iPhone: Agent ⇄ Preview (swipe or segmented control)
            │     ├─ Thread / New Thread
            │     ├─ Preview + timeline + composer
            │     └─ Full-screen preview
            └─ iPad: sidebar | Agent + Preview side by side
                  ├─ Thread / New Thread / scenes via combined title menu
                  └─ Preview pane + full-screen preview
```

- The chosen desktop and project route survive re-renders and size-class changes. Going back to the project list
  keeps the selected desktop.
- A project stays open on the desktop while the phone is on its agent screen, preview screen or switching between
  them. Leaving the project screen closes this phone's hold on the project.
- The host menu is always reachable from the project list toolbar; the project title menu switches threads (agent)
  or scenes (preview), and creates a new thread.

## 4. Shared frame layer and Agent ⇄ Preview transition

This is the defining motion of the app. The implementation is
[`ProjectSwitchTransition`](../ios/BeutlMobile/Agent/ProjectSwitchTransition.swift) and
[`AgentBackdropView`](../ios/BeutlMobile/Agent/AgentBackdrop.swift).

### One picture, two meanings

- The picture is the project's current frame. While the preview stream is running, its latest decoded frame is
  preferred; until then the project's desktop-rendered thumbnail is shown. Both are decoration behind the agent and
  the stand-in for the stream on the preview.
- The picture sits below the navigation bar and below all content (`.ignoresSafeArea()`), is non-interactive and is
  hidden from accessibility.
- At progress `p = 0` (agent) the picture covers the whole screen behind the agent, blurred, slightly saturated, and
  dimmed by the scrim and the vertical readability gradient. At `p = 1` (preview) the same picture sits sharp in the
  player's rectangle at its final corner radius; the live video fades in over it.

### Transition values

`p` is clamped to `0...1`. Every property is a continuous function of `p`; nothing is keyframed separately.

| Property | Formula |
| --- | --- |
| Picture scale | `cover + (1 - cover) · p`, where `cover` is the scale that fills the screen |
| Picture offset | `(screenCentre - playerCentre) · (1 - p)` |
| Picture blur | `9 · (1 - p)` pt before scaling |
| Picture saturation | `1.25 - 0.25 · p` |
| Picture corner radius | `14 · p` pt |
| Scrim opacity | `1 - p` |
| Agent content x | `-screenWidth · p` |
| Agent content opacity | `1 - 0.6 · p` |
| Preview x | `screenWidth · (1 - p)` |
| Preview opacity | `0.4 + 0.6 · p` |
| Live video opacity over picture | `clamp((p - 0.9) / 0.1, 0...1)` |
| Player corner radius | `14` pt |

Reference numbers: blur `9 pt → 0`; saturation `1.25 → 1`; scrim `1 → 0`; live takeover above `p = 0.9`.

### Gesture and settle

- Swipe right-to-left on the agent goes to the preview; swipe left-to-right on the preview goes back.
- One-finger horizontal pan follows the finger. It begins only for a mostly horizontal drag towards the other
  screen; vertical scrolls and wrong-direction drags do not start it.
- It does not start within 28 pt of the screen's left edge (system back swipe), requires the navigation controller's
  back gestures to fail first, and yields to text fields/text views, sliders (the scrubber), horizontal scroll views
  whose content is wider than the viewport (timeline overview, code blocks, tables) and two-finger pinch.
- On release, horizontal velocity faster than 400 pt/s (0.4 pt/ms) commits in that direction; otherwise it settles
  on the nearer end. The settle is `0.42 s` on `cubic-bezier(0.2, 0.8, 0.2, 1)`.
- The Agent / Preview segmented control plays the same settle. Choosing Agent commits when the settle finishes, so a
  swipe dragged back does not change the shown screen. The stream does not wait for the choice: `PreviewModel.run()`
  starts for a connected foreground project as soon as the project is loaded, and selecting Preview raises the stream
  to full quality.
- On iPhone the preview view stays laid out beside the agent, so the player's frame and playback metadata are ready
  before the transition. The stream runs while the project is open and the app is in the foreground, including on the
  agent screen, and closes when the project closes or the app leaves the foreground.
- While on the agent, the stream runs at desktop `background` quality and feeds the blurred backdrop; on the preview
  (and always on iPad) it runs at `full` quality.
- **Reduce Motion:** nothing slides. The two end states cross-fade: the picture at `p=0` fades out while the picture
  at `p=1` fades in; agent/preview opacity cross-fades in place.
- **VoiceOver:** the picture layer is decorative; focus moves to the active pane's controls/feed. The segmented
  control exposes Agent and Preview as a single control.

## 5. Screens

### 5.1 Sign in and host switcher

#### Sign in

Shown while signed out:

- Centered Beutl mark 88 × 88 pt, corner radius 20.
- Title: “Control Beutl from your phone”.
- Supporting copy: “Sign in with the Beutl account you use on your desktop, then approve this device in Beutl.”
- Bottom: primary “Sign in with Beutl” button (progress while the browser sheet is open), error text in warning
  colour when sign-in fails/cancels, and the server host in caption/tertiary text.
- Content max width 440 pt, padding 24 pt.
- Sign-in uses `ASWebAuthenticationSession`; tokens stay in the Keychain and refresh automatically.

#### Host switcher

At the top-leading edge of the project list, a Liquid Glass menu labelled with:

```text
● Studio Mac   ⌄              ● green = online
                              ● grey = offline / last seen
```

Menu content:

1. **Desktops** section, one row per account host: desktop name and subtitle
   `Online · macOS 26.2 · 1.3.0` or `Last seen 3 hours ago · Windows 11 · 1.3.0`; checkmark on the current desktop.
   Online hosts sort first, then by last seen. Hosts online on the relay but missing from the device list still
   appear. Offline desktops remain listed.
2. **Refresh** (arrow.clockwise) refetches the account's devices and updates online state from the relay.
3. **Sign Out** (destructive, rectangle.portrait.and.arrow.right), under the account profile header when available.

States:

- Loading: “Loading…” in the Desktops section.
- Empty: “No desktops yet”.
- Selecting a host remembers its fingerprint and reconnects the sources to that host. The project screen follows
  the selected host.

#### Host status banner

An inline card at the top of the project list, visible when the selected host cannot be used for live control:

| State | Symbol / tint | Title | Message |
| --- | --- | --- | --- |
| No desktops | `desktopcomputer`, secondary | “No desktops yet” | Turn on Control from a phone in Beutl on the desktop |
| Waiting for approval | `lock.shield`, accent | “Waiting for approval on <name>” | Allow this device on the desktop; show this phone's short fingerprint in monospaced grouped groups (16 chars, four groups) |
| Control from a phone off | `hand.raised`, warning | “Control from a phone is off on <name>” | Turn it on in Beutl's Account settings on the desktop |
| Untrusted | `xmark.shield`, warning | “<name> does not trust this device” | Desktop denied this device; restart Beutl on the desktop; fingerprint shown |
| Offline | `moon.zzz`, secondary | “<name> is offline” | Showing saved projects and threads; open Beutl to control it; last-seen summary |
| Connected | — | hidden | — |

The banner has a 28 pt symbol column, subheadline semibold title, footnote secondary message, optional monospaced
fingerprint chip, 14 pt padding, surface fill, 14 pt corner radius, max width 640 pt. It sits in the top safe area
inset of the project list.

### 5.2 Project list

```text
┌──────────────────────────────┐
│ ● Studio Mac ⌄               │  host menu (leading toolbar)
│ Projects                     │  large navigation title
│ [ Search projects        ]   │  search
│ ┌ host status banner ──────┐ │  only when needed
│ └──────────────────────────┘ │
│ Agents at Work  2            │
│ ┌ thumbnail  name      (1) ┐ │
│ │ 112×63     details       │ │  project card
│ │            [badge]  2m   │ │
│ └──────────────────────────┘ │
│ Recent  4                    │
│ …                            │
└──────────────────────────────┘
```

Structure and behaviour:

- Large title “Projects”, leading host menu, `.searchable` field with prompt “Search projects”, and the host status
  banner in the top safe area inset.
- Sections: **Agents at Work** first, then **Recent**, each with a count. Active projects are working or waiting for
  approval; waiting projects sort before working ones, then by last edited. Recent projects sort by last edited.
  Missing/undated projects follow dated ones in the host's order. Empty sections are omitted.
- Search filters project names case- and diacritic-insensitively; an empty search result shows
  `ContentUnavailableView.search`.
- Pull to refresh lists again; `projects/changed` updates in place without a reload; the list is live.

Project card anatomy:

- 112 × 63 pt thumbnail (16:9) on the left, 14 pt gap. Thumbnail has 10 pt radius and a 1 pt strong stroke; while
  loading or missing, a film / question-mark SF Symbol sits on background. Missing projects are dimmed to 0.5.
- Bottom-leading overlay on the thumbnail: small `macwindow` badge with 55% black background when the project is open
  on the desktop.
- Right column: project name in headline, one line; thread count at trailing with an accent unread-count badge
  offset over its top-leading corner; resolution · frame rate · length in subheadline secondary monospaced digits;
  state badge at bottom-leading and relative last-edited time in caption tertiary at trailing.
- Missing projects show an amber-red “Missing on the desktop” label in place of details/badges.
- Card padding 12 pt, corner radius 16, surface fill, 1 pt stroke; waiting-for-approval cards use an amber 45% stroke.
- Agent state badges: Working (sparkles, accent, soft pulse); Needs approval (hand.raised.fill, attention); Idle
  (moon.zzz, tertiary). Each is a capsule with 8/3 pt padding and 15% tinted fill.

States:

- Loading: centered progress spinner (first load).
- Failed and empty: `ContentUnavailableView` with “Try Again” in glass-prominent style.
- Empty: “No Projects” with explanation that projects opened in Beutl appear here.
- Offline: cached project list, thumbnails and the offline banner remain visible. A project that was opened online
  before has a cached opened-project record and can be opened read-only; a project shown only in the cached list and
  never opened online may still fail to open offline. Interactive actions wait for the desktop to return, and Refresh
  shows the cached copy until reconnect.
- iPad sidebar uses one column and a selected-card accent stroke (2 pt).

### 5.3 Agent screen

The agent screen lives over the shared frame layer. On iPhone it fills the screen and can slide to the preview; on
iPad it occupies the left pane.

#### Chrome

- Inline navigation title: thread title (or “New Thread”); subtitle: project name when on iPad, preview mode or a
  thread is selected. The title menu opens:
  - “New Thread” (square.and.pencil),
  - each thread as a toggle row with title and a subtitle (Approval, Working, Done/unread, relative last activity,
    or provider line),
  - “Older threads are on the desktop.” when the desktop capped the list.
- On iPhone, trailing Agent / Preview segmented control; the capsule hides extra glass background. Swiping between
  the panes is described in §4.
- On iPhone the composer is in the bottom safe area inset with a gradient fade behind it.

#### Transcript feed

Feed content is top-padded 12, bottom-padded 12, horizontal 16 (phone) / 20 (iPad), max width 960 on iPad. It follows
the end automatically while the user is at the bottom; if the user scrolls up, new history or live content does not
pull them down until they return to the end.

- **User message:** right-aligned bubble, max 85% of feed width, 14 × 10 pt padding, quaternary fill, 20 pt radius.
  Attachments appear above the text as footnote labels with a document symbol. A footnote monospaced timestamp sits
  under the bubble at trailing.
- **Agent reply:** Markdown text without a bubble, 4 pt leading padding; a copy button (doc.on.doc, 28 pt target) and
  footnote timestamp follow the final reply.
- **Work section:** folded “Working for …” while running, “Worked for …” when done, with a hairline and a chevron;
  rows (reasoning, tool calls, plans, notices, generative-UI cards) nest underneath. Tool calls show name/status and
  a short summary; opening one fetches `threads/toolOutput` and shows the full input/output (images included, long
  text/code in a scrollable panel maxHeight 160). A group row folds several finished tool calls into one summary.
- **Plan rows:** progress steps as compact rows under the folded work section.
- **Live status:** while the agent works, a status line shows the current activity (thinking, running a tool, etc.).
- **Generative UI cards:** desktop-authored cards rendered natively with Beutl surfaces; option galleries, forms,
  comparisons, curves, property editors and tool cards follow the card contract in `AgentUiSurface`; a cut card
  shows a retry state instead of broken output.
- **History:** reaching the top or tapping “Load earlier activity” fetches the page before the held history and
  prepends it; a page that adds nothing continues to the next page.

#### Waiting cards and status capsules

The bottom inset stacks, from top to bottom:

1. **Permission request** (only while there is one): eyebrow “Approval needed”, optional “1 / N”, title3 bold
   question, optional selectable description in a scrollable area (max 160 pt), and one pill button per decision:
   Allow once (primary accent), Allow for session (secondary), Always decline / Decline (danger tint). The chosen
   button shows a spinner and all choices are disabled while the answer is in flight.
2. **Status capsules:** live catch-up errors (with Try Again when retryable) and dismissed action errors (xmark),
   queued-message notice (“1 message queued…”), offline read-only notice.
3. **User question** in place of the composer: eyebrow “User input needed”, action title (“Answer the question” or
   “Fill in the pending answers”), each question with optional uppercase header, Markdown text, selectable option
   cards (16 pt radius, accent border and 10% accent fill when selected, accent check state), custom answer field,
   and Submit answers (primary when complete).
4. **Composer** otherwise. While a turn runs and the field is empty, Send becomes a red Stop button.

#### Composer

One component, two forms, preserving text, focus and caret across the change:

```text
capsule (one line):  [ + ]  Ask anything…        [◆⌄] [mic] [↑]
card (wrapped):      ┌──────────────────────────────────────┐
                     │ Longer instruction text…             │
                     │ [ + ]       Opus 5.5 Medium [◆⌄] [mic] [↑] │
                     └──────────────────────────────────────┘
```

- Capsule radius 24; card radius 30; both are Liquid Glass with 2 pt inner inset.
- Capsule order: add menu (+), vertical text field, compact model control (provider mark and chevron only, 54 pt),
  dictation (mic), send. Card order: text on top (14 top / 18 leading / 6 bottom / 18 trailing), bottom row with add
  at left and the wide model control (provider mark, model name + effort e.g. “Opus 5.5 Medium”, chevron), mic and
  send at right.
- The text is measured unseen at the capsule field width; typing a newline, or wrapping past one line, animates to
  the card (`spring(duration: 0.32, bounce: 0.12)`).
- Model control opens the provider/model/effort menu on a new thread; on an existing thread it shows the thread’s
  model and effort (display-name resolution is tracked in #38). Provider marks are generic SF Symbols.
- Dictation focuses the field for system keyboard dictation; no audio is recorded by the app.
- Send is a 32 pt circular button in a 44 pt target: accent when active, dim translucent when empty, spinner while
  sending; turns into the red Stop control while a turn is running and no text is drafted.
- Placeholder: “Ask anything”; while a permission is pending, “Send feedback to decline this request”.
- Offline: the composer and approval/question cards are hidden and replaced by a status capsule “Desktop is offline.
  Showing a saved copy of this conversation.”; New Thread is disabled. Conversation remains scrollable and copyable.

States:

- No conversation yet: “No conversation yet” / “Ask the agent to edit this project.” with bubble icon.
- Loading with no turns: large spinner. Failed with no turns: “Can't Load the Thread” + Try Again.
- Live catch-up failure over held history: status capsule, retry when retry possible.

### 5.4 Preview screen

Reached from the agent by swipe right-to-left or the Agent / Preview control on iPhone; always visible in the right
pane on iPad. It uses the same project frame layer, composer and live-model lifecycle.

```text
┌──────────────────────────────┐
│             ┌──────────┐     │  navigation bar (scene title, scene menu)
│             │  player  │     │  aspect-fit, 14 pt radius
│             └──────────┘     │
│  ━━━━━●━━━━━━━━━━━━━━━━━━━━  │  scrubber (accent slider)
│  00:12                   1:23│  elapsed / duration (monospaced digits)
│ [Full▾]        ⏮  ▶  ⏭      │  resolution/Full Screen + transport
│ ┌ Timeline  … Fit ┐          │
│ │ ruler ▏  bars    │          │  timeline overview fills the remainder
│ └─────────────────┘          │
│ [ + ] Ask anything  …  [↑]  │  composer (phone only via safe area inset)
└──────────────────────────────┘
```

Layout:

- Content max width 1000 pt; horizontal padding 12 phone / 20 iPad; top 6 pt; vertical stack spacing 10 pt.
- **Player:** aspect-fit stage in the scene’s aspect ratio, black behind the stream, 14 pt radius, 1 pt hairline border
  while the live picture is visible. Overlays center connecting/failed/offline states over the stage. On gesture of
  the shared transition the player frame is reported to the backdrop so the picture lands exactly on it.
- **Scrubber:** accent slider tracking the playhead; elapsed and total timecode in caption monospaced digits under
  it, updating at up to 30 Hz while playing. Disabled without playback. Accessibility label “Playhead” with a
  formatted timecode value.
- **Transport:** glass controls. Resolution menu (Full / Half / Quarter with pixel sizes, aspectratio icon), Full
  Screen circle button (unless in full screen), centered previous frame / play-pause / next frame. Play/pause is
  `.glassProminent` extra-large; frame step buttons are `.glass` large with repeat-on-hold. At content widths under
  360 pt, the top row holds resolution + full screen and a second row centers the playback buttons. Space bar toggles
  play/pause. Controls are disabled without playback metadata.
- **Action error:** status capsule above the timeline/composer, dismissible.
- **Timeline overview:** fills all height left down to the composer; hidden when shorter than its minimum height
  (header 20 + spacing 6 + ruler 16 + one 18 pt row + row spacing + bottom padding 6). Header shows “Timeline”,
  optional truncation note, and a Fit button when zoomed. One row per track with elements, in desktop order, under a
  labelled ruler; bars use the desktop element colours. Pinch zooms out/in between fit and the line's max zoom;
  horizontal and vertical scroll; tapping an element seeks to its start, tapping the ruler/gap seeks to that time;
  playhead is kept in view while playing unless the user is interacting; the overview follows the desktop's live
  layout changes. VoiceOver exposes the timeline as one element with a summary value.
- **Composer:** on iPhone, sits in the bottom safe area inset under the timeline (top 10 / bottom 6 pt padding), max
  width 960 on iPad phone layout, using the same `AgentComposer` and drafts as the agent screen. Its send target is
  whatever the agent screen currently shows: a thread, the new-thread draft, or starts the draft when nothing is
  shown. A successful send plays the Agent settle so the user sees their message and the reply; a desktop refusal
  stays on the preview, keeps the draft and shows the action error.
- On iPad split layout the preview has no composer (`showsComposer: false`); the agent pane's composer is used.
- With the keyboard up, the timeline gives up its room before the player does; the composer rises with the keyboard.
  The large player keeps its aspect as long as it can (open issue #41 covers a remaining width squeeze).
- **Full-screen preview:** full-screen cover over the project, black background, player fills the screen; tap toggles
  controls; controls auto-hide while playing and stay visible while scrubbing or showing an error; status bar and
  persistent overlays hidden with controls; same transport/scrubber/error, no timeline.

States:

- `connecting` / loading: small spinner and “Connecting to the desktop…” centered on the player.
- failure: `play.slash` symbol, message, Try Again button in glass.
- offline: `moon.zzz`, “Desktop is offline. Preview is unavailable.”; stream never starts; preview is read-only.
- Audio from the desktop scene follows the phone's own playhead while `full`; `background` quality is video-only
  (implemented by `RemotePlayback`).

### 5.5 Instructing the agent on a frame — Planned (#43)

The remaining concept-mock flow: point at the picture and tell the agent what to change.

#### Entry and capture

- An **Annotate frame** button (crop/selection icon, `frame` style glass control) sits beside the preview's transport
  controls and preview composer. It is disabled while the stream is not live or the host is offline.
- Tapping it pauses playback (if playing) at the currently shown frame and freezes the player. The frozen image is
  the frame's image; its scene time is captured once and displayed as a timecode chip (e.g. `00:12.14 · 30 fps`).
- The preview chrome dims, the timeline is replaced by the annotation toolbar, and the composer remains at the bottom
  with the instruction field focused.

#### Drawing the rectangle

```text
┌ annotation toolbar:  Cancel        Frame 00:12.14       Clear   Done ┐
│                                                                      │
│        ┌──────────────────────────────┐                              │
│        │ frozen frame                  │                             │
│        │      ┌───────────────┐        │                             │
│        │      │  marked area  │        │  accent border, 2 pt        │
│        │      │  ◉ corners    │        │  scrim outside, 0.45        │
│        │      └───────────────┘        │                             │
│        └──────────────────────────────┘                              │
│ instruction composer: “Ask about this area…”              [↑]       │
└──────────────────────────────────────────────────────────────────────┘
```

- Drag on the frozen frame to draw a rectangle; drag inside to move and drag a corner handle to resize. Handles
  have 44 pt hit areas; the accent stroke is 2 pt with a translucent fill. The area outside the rectangle is dimmed
  slightly so the selected region stays bright.
- The rectangle is clamped to the frame and mapped from the aspect-fit view to normalised scene coordinates
  `(x, y, width, height)` with origin at the frame's top-left. A minimum size of 4% of the frame prevents accidental
  zero-area marks. Clear removes the rectangle; the frame can still be attached without a rectangle (a plain
  “what is wrong with this frame?” note), which is the same flow with no rectangle.
- Cancel discards the annotation and returns to normal preview controls without changing playback; Done keeps the
  annotation attached to the composer draft but collapses the editing overlay into an attachment chip. The chip
  shows a small thumbnail with the rectangle, the timecode and the rectangle's position/size in scene pixels or
  percentages; tapping it re-enters annotation editing, and x removes the attachment.
- Switching to the agent screen or closing the project with an attachment keeps the draft on that thread/preview
  composer; sending carries the attachment with the message.

#### Message payload and presentation

A message sent from this mode carries:

1. the instruction text,
2. the frame's scene time,
3. the frame image (the shown frame),
4. the marked rectangle in scene coordinates, optional when the frame is attached without a rectangle (the plain-frame
   flow above).

The agent thread shows it as the user's bubble with an attachment preview above the text: the frame image with the
accent rectangle outline when one is marked, a timecode badge and a small “Frame” icon. The desktop receives the same
fields, with the rectangle optional, so the agent can reason about the selected region (requires the protocol and
desktop change tracked in #43; the spec defines the phone side and payload shape while the wire fields are pinned
when that lands). In the thread, tapping
the attachment opens a viewer with the full frame and rectangle; attachments are visible in cached offline
threads, but sending and annotation are disabled offline.

Accessibility and fallbacks for this flow:

- Announce “Marked area: x%, y%, width% × height%” after drawing and when editing; offer a “Describe area” action
  sheet with numeric stepper fields for VoiceOver users who cannot drag precisely.
- The image attachment carries a description of the frame time and rectangle; the instruction text remains the
  message body.
- If a frame cannot be captured (stream not ready, offline, missing permissions), the annotate control disables with
  an inline capsule explaining why; no empty attachment is sent.
- Reduce Motion uses fades for entering/leaving annotation mode; no zoom animation.

### 5.6 iPad two-pane layout

```text
┌──────────────────────────┬─────────────────────────────────────────┐
│ ● Studio Mac ⌄           │  Thread title ⌄            [New Thread] │
│ Projects  [Search…]      │                                         │
│ ┌ host banner ─────────┐ │  agent pane        │ preview pane        │
│ └──────────────────────┘ │  blurred frame     │ sharp player       │
│ Agents at Work 2         │  conversation      │ scrubber + controls │
│ ┌ project card ────────┐ │  work/approvals    │ timeline overview   │
│ │ Launch Teaser        │ │  composer (left)   │ no composer         │
│ └──────────────────────┘ │                    │                     │
│ Recent 4                 │                    │                     │
│ …                        │                    │                     │
└──────────────────────────┴─────────────────────────────────────────┘
```

- Uses `NavigationSplitView`: sidebar is the project list (min 320 / ideal 380 / max 440 pt); detail is a
  `NavigationStack` with the selected project or “No Project Selected” empty state.
- On a regular-width screen the project screen is a split layout, not a swipe layout: agent content on the left and
  preview on the right separated by a 1 pt `BeutlTheme.stroke` divider. Both panes are live at once.
- The agent pane keeps its blurred frame backdrop; the preview pane uses the same live frames at `full` quality. The
  preview stream stays open at full quality even while the user interacts with the agent side.
- No Agent / Preview segmented control and no swipe; the preview has no composer (the agent composer belongs to the
  left pane) and no duplicate bottom safe-area controls. The title menu combines:
  - New Thread (section),
  - Threads,
  - Scenes, the currently played scene checked.
- Trailing toolbar has New Thread (square.and.pencil), disabled while loading, already on a new-thread draft, or
  offline.
- Selecting a project in the sidebar opens it in the detail; on a phone the same `path` state pushes it. Resizing
  between compact and regular keeps the selected project and thread/route.
- iPad portrait and landscape both use the two-pane split; portrait still gives both panes visible width. In compact
  width (iPad Split View / Slide Over narrow) it falls back to the iPhone one-pane swipe layout.
- Dynamic Type, VoiceOver reading order (sidebar → agent pane → preview pane) and Reduce Motion apply to both panes.

## 6. Motion and feedback catalogue

| Interaction | Motion | Notes |
| --- | --- | --- |
| Agent ⇄ Preview swipe / selector | `0.42 s`, `cubic-bezier(0.2, 0.8, 0.2, 1)` | Formula in §4; Reduce Motion cross-fade |
| Composer capsule ⇄ card | `spring(duration: 0.32, bounce: 0.12)` | Text, focus and caret stay put |
| Status capsule / request card appear | `.easeOut(duration: 0.22)` | tabs/keyboard also drive layout |
| Project list content changes | `.snappy` | sections animate on changes/search |
| Backdrop image change | `.easeOut(duration: 0.4)` | thumbnail → first live frame |
| Timeline follow-playhead scroll | `.easeInOut(duration: 0.35)` | only when playhead leaves view and user is not touching |
| Thumbnail image swap | `.easeOut(duration: 0.2)` | keyed by thumbnail version |
| Work section fold / unfold | `.linear(duration: 0.18)` | selection feedback when toggled |
| Full-screen controls | `.easeOut(duration: 0.22)` | auto-hide while playing |
| Send / Stop / play / pause icon | symbol effect replace | state change while an action is in flight |

Feedback rules:

- Buttons show an inline spinner and disable while an action is in flight (send, stop, approvals, answers, starting a
  thread); text and draft stay in place on refusal.
- Errors use a status capsule near the action with a dismiss control; failures that can be retried show Try Again.
- The preview’s live status is conveyed through the stream itself; there is no separate “Live” badge row.

## 7. State matrix

| Screen | Loading | Empty | Error | Offline (cached) |
| --- | --- | --- | --- | --- |
| Projects | spinner | No Projects | Can't Load Projects + Try Again | banner + cached list/thumbnails, read-only |
| Agent project | spinner | No Saved Threads (offscreen) | Can't Open the Project + Try Again | active threads/open read-only; no new thread |
| Thread | spinner (no turns) | No conversation yet | Can't Load the Thread + Try Again | saved conversation, no composer/requests, offline capsule |
| Preview | Connecting to the desktop… | — | play.slash message + Try Again | moon.zzz + “Preview is unavailable.” |
| Host banner | hidden until loaded | No desktops yet | — | host offline / approval / control-off / untrusted states |

## 8. Accessibility and localisation

- **VoiceOver:** every icon-only control has a label; thumbnails are decorative and hidden; project cards combine
  their children; timeline is one element with a summary; fingerprint chip reads the full key fingerprint and
  shows grouped short form visually.
- **Dynamic Type:** system text styles; composer expands into its card form as text grows; cards scroll internally
  where needed (request descriptions, question lists, tool output) rather than pushing controls off-screen.
- **Reduce Motion:** shared-picture transition cross-fades; composer and sheet motions remain minimal; no pulsing or
  symbol animation beyond system defaults when reduced.
- **Contrast:** text on translucent surfaces sits over the gradient scrim; primary and secondary text meet contrast
  on DarkBorder backgrounds; destructive/attention colours are never used as the only signal (labels and symbols
  accompany them).
- **Localisation:** English is the source; pluralised queued-message/thread counts use string catalogs; dates and
  relative times use the system formatter; timecode and frame rates use locale-independent formatting for digits.

## 9. Implementation map and open items

| Area | Primary implementation | Tests / notes |
| --- | --- | --- |
| Theme and colours | `Account/BeutlTheme.swift` | `HostsTests` / shared snapshot conventions |
| Shared frame + transition | `Agent/ProjectSwitchTransition.swift`, `Agent/AgentBackdrop.swift` | `ProjectSwitchTransitionTests` |
| Host picker / banner | `Hosts/HostPicker.swift`, `Hosts/HostStatusBanner.swift`, `Hosts/HostDirectory.swift` | `HostsTests` |
| Project list | `Projects/ProjectListView.swift`, `ProjectListModel.swift`, `ProjectRowView.swift`, `ThumbnailCache.swift` | `ProjectListModelTests` |
| Agent screen | `Agent/AgentProjectView.swift`, `AgentThreadView.swift`, `AgentRowViews.swift`, `AgentComposer.swift`, `AgentSurfaceViews.swift` | `AgentThreadModelTests`, `AgentThreadActionTests`, `AgentComposerTests`, `AgentUiSurfaceTests` |
| Preview + timeline | `Preview/PreviewView.swift`, `PreviewModel.swift`, `PreviewTimelineOverview.swift`, `Agent/PreviewAgentComposer.swift` | `PreviewModelTests`, `PreviewTimelineTests`, `PreviewComposerTests` |
| Offline cache / read-only | `RemoteControl/RemoteCacheStore.swift`, `Projects/RemoteProjectListSource.swift`, `Agent/RemoteAgentSource.swift` | `RemoteCacheStoreTests`, `OfflineSourceTests` |
| Frame annotation | Planned (#43) | Protocol/desktop extra fields tracked there |

Open design/implementation items already on the board:

- #38 — resolve the thread model's display name and effort in the composer.
- #41 — keep the preview player full size while typing in the composer.
- #43 — frame + rectangle attachment flow in §5.5.
- #44 — push notifications for approvals, finished turns, errors and finished exports.
- #47 — TestFlight external testing and App Store release.

The design spec is intentionally implementation-aware but should lead the UI: if shipped components differ from a
rule here, fix the component or amend this spec in the same PR.
