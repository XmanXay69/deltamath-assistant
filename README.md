<p align="center"><img src="icon.png" width="128" alt="DeltaMath Assistant icon"></p>

# DeltaMath Assistant

A Mac app that watches your DeltaMath assignment, reads each question, solves
it step by step, checks the math by itself, and explains it. When you ask, it
types the answer into DeltaMath's answer boxes. It's built from your two other
apps:

- **[Window Watcher](https://github.com/XmanXay69/window-watcher)**: watching one window,
  screenshots, change detection, and asking Claude through Claude Code.
- **[AutoWriter](https://github.com/XmanXay69/autowriter)**: typing into another app safely,
  and the keyboard, window and permission code.

Neither app is changed. DeltaMath Assistant uses AutoWriter's own Swift files
where they are (`../AutoWriter`), and Window Watcher's capture and Claude code
ported to Swift (Window Watcher is Python, so its files can't be built into a Swift app).

## What it does

1. **Watches** the DeltaMath window, a screenshot every 1.5 seconds. It picks the
   DeltaMath window by itself when there's only one.
2. **Notices new questions.** A screenshot that looks the same as the last one is
   ignored. When the screen changes, it waits until it stops changing, reads its
   text on your Mac (Apple's text recognition, nothing sent anywhere) and compares
   it with the question it already solved. Typing an answer or a "Correct!"
   message doesn't count as a new question; new numbers do. Going back to an
   earlier question shows its solution again without asking Claude.
3. **Solves** the new question with Claude: the topic, the method, each step, the
   answer for every answer box, and how DeltaMath wants it entered.
4. **Checks it, without trusting Claude:**
   - Claude **solves it twice, separately**. The second solve never sees the first.
   - Claude writes checks (put the answer back into the equation, compare a
     factored form with the original, rounding…) and **the app computes them
     itself** with its own calculator.
   - If the two solves disagree or a check fails, Claude takes a **third careful
     look** with both answers and the problem, and that's checked again.
   - It looks at the format too (fractions in simplest form, decimal places).
   - **Verified** means: checks passed, both solves agree, nothing ambiguous.
     Otherwise it says why (Medium or Low confidence).
   - If the screenshot is unclear, it takes another one instead of guessing.
5. **Types the answer when you ask**, or by itself in **Auto mode**, which also
   submits it (see below).
6. **Keeps a history** of every question with its explanation, searchable.

## Typing into DeltaMath's answer boxes

DeltaMath's answer boxes are math editors, not plain text boxes: `^` starts
an exponent and → leaves it, `/` builds a fraction, `(` adds its own `)`, and
a backslash command like `\frac` or `\sqrt` builds structures. Typing `x^2+1`
letter by letter would put the `+1` in the wrong place. So the app turns each
answer into the exact keys that build it:

| Answer | Keys it presses |
|---|---|
| x² + 1 | `x ^ 2 → + 1` |
| ¾ | `\frac Space 3 → 4 →` |
| 2⅓ (mixed number) | `2 \frac Space 1 → 3 →` |
| 6√2 | `6 \sqrt Space 2 →` |
| xⁿ⁺¹ | `x ^ ( n + 1 ) →` (DeltaMath needs parentheses for a binomial exponent) |
| x ≤ 5 | `x \le Space 5` |

Commands end with the **Space key**, not a typed space: a typed space would end
up in the box. All of this was tested against MathQuill, the math editor
DeltaMath's boxes behave like (`TestPage/practice.html`): all 40 kinds of
answers tried come out right.

How a run goes:
1. Click into the first answer box in DeltaMath.
2. Press **⌃⌥⌘E** (or **Enter Answer** in the app).
3. For each box it checks the DeltaMath window is in front and the cursor is in
   the page, clears the box, types the answer, then **reads the box back**
   (select all, copy: the box gives its contents as math) and checks it means the
   same thing. If not, it clears the box and tries the simpler way once.
4. It presses Tab to go to the next box and checks it landed in an empty box.
   If it didn't, it stops and asks you to click the box; press ⌃⌥⌘E to continue.
5. It **never presses Submit** (unless Auto mode is on). You look the answers
   over and submit.

It stops right away if you switch windows or tabs, hold a key, or press **Esc**,
and puts your clipboard back. An answer that isn't verified asks you first.
Multiple choice: the right choice is highlighted, and you click it. Graph
questions: it says what to plot.

## Auto mode

Turn on **Auto** in the toolbar (or Settings → AutoWriter, the Watch menu, or
**⌃⌥⌘A**) and answers are typed **and submitted** without you pressing
anything. It's off until you turn it on.

1. It acts on every answer, whatever the confidence (High, Medium or Low).
   Graphs are left to you; the app says why. **Multiple choice:** it clicks the
   right choice(s), then submits.
2. It waits until the DeltaMath window is in front and you've stopped typing and
   clicking for a moment, so it never types into something else.
3. It takes a fresh screenshot: if the question on screen changed, or there isn't
   exactly one **Submit Answer** button showing, it stops before typing anything.
4. It clicks into the first answer box, where the solves saw it (only if the
   page hasn't scrolled since), and clears every box before typing.
5. **Dropdowns** (like Growth / Decay): it clicks the dropdown open, reads the
   menu's real choices off the screen, clicks the one with the answer, and checks
   the dropdown shows it. If the answer isn't one of the choices, it closes the
   menu and stops, listing the choices it saw. Then it types every box and reads
   each one back, the same as Enter Answer. If the
   cursor isn't in an answer box, or a box reads back wrong, it stops and
   nothing is submitted.
6. It clicks the buttons in DeltaMath's usual order, reading the screen every
   0.6 s for whatever comes next (on your Mac): **Submit Answer**, then **Yes**
   on "Verify Solution: Are you sure…?", then, once it's marked Correct (or a
   moment after Yes when nothing says it's wrong), **Next Problem**. A page that
   only offers **Next Section** (a finished section) gets that click right away.
   The mouse pointer jumps to each button and comes back.
7. Marked wrong: if the page still lets you answer (Submit Answer is still
   there), it solves the question again, telling Claude what was marked wrong,
   and puts in the new answer. It tries at most 2 more times, and stops if Claude
   comes back with the same answers. With no second try, it clicks Next Problem.
   On Positive Physics, an accuracy under 100% after Check Answers gets the
   same treatment: Claude fixes the boxes marked wrong, then it checks again.

A new question, pausing, or turning Auto mode off stops it at once; **Esc**
stops the typing.

## Positive Physics tab

The toolbar switches between **DeltaMath** and **Positive Physics**. Each tab
keeps its own window, question and history.

A Positive Physics page is a whole worksheet: tables of boxes, dropdowns and a
simulation. The app answers all of it in one solve, then (with Enter Answer, or
by itself in Auto mode):

1. Clicks into the first box and moves through every box and dropdown with Tab.
2. Types each number and reads it back.
3. Opens each dropdown from the keyboard and reads its real choices off the
   screen (they're hidden until it's opened). It types the start of the right
   choice, then presses Return. If Claude's answer isn't one of the choices, a
   quick text-only call picks from the real ones.
4. In Auto mode, clicks **Check Answers** once and shows the accuracy.

The two solves agree on numbers within 1% (rounding). A dropdown they word
differently only makes it Medium, because the real choices are read before
picking. The simulation's own controls are left alone.

## Physical tab

For a paper worksheet. Drop in photos of the sheet (one per side, so front and back is two; up to 8; or choose
them, or paste a screenshot), add a note if you want ("only the odd ones"), and press
Solve Sheet. One Claude call reads the whole sheet. For every question you get:

- **the answer** (fractions and roots drawn like on paper; copy one, or Copy Answers for all)
- **the work**: each step with its math and why
- **write on paper**: the lines to write, the way a teacher wants work shown, starting from
  what's given and ending with a boxed answer, plus a tip

Questions Claude wasn't sure about are marked "Not sure", with what was unclear.

**Double-check.** Double-Check All (top of the answers) has Claude solve every question
again its own way (plugging answers back in, working backwards) and compare. Each question
is then marked **Checked ✓** with how it was checked, or **Fixed** with what was wrong, and
the answer, work and paper lines are replaced with the fixed ones. Each question also has
its own Double-check button.

**Quick questions.** The box under the answers takes questions like "how is √72 = 6√2?"
and gives a short answer. Ask About This on a question aims the box at that question.
Photos are turned upright and, when big, also sent as close-ups of the top and bottom
halves so small print stays readable. Watching DeltaMath or Positive Physics pauses while
you're on this tab. Tested with `TestPage/worksheet.html` (7 mixed questions: logs,
factoring, a system, a falling ball, multiple choice, a radical, compound interest): all
7 right in 30 s (`--solve-sheet`).

## Install

Runs on **macOS 13 (Ventura) or newer**, Intel or Apple Silicon. It needs Claude
Code logged in with a plan that includes it (Pro or higher; the free plan doesn't).
On macOS 13 the app reads text and takes screenshots the older way, and the
"Solving…" icon doesn't pulse; everything else is the same.

**No Claude plan?** Settings → AI → Model → "On this Mac: Qwen3-VL 4B". Install
Ollama (ollama.com), open it, and run `ollama pull qwen3-vl:4b-instruct` once (3.3 GB,
fits in 8 GB of memory). It's free and offline but slower and less careful than
Claude; it solved the 7-question test sheet 7/7 in 35 s on an Apple Silicon Mac. If
your Ollama is older, pick Gemma 3 4B and run `ollama pull gemma3:4b` instead.

To build it you need Xcode, XcodeGen (`brew install xcodegen`) and **AutoWriter's folder next
to this one** (`~/Desktop/Coding/AutoWriter`), plus Claude Code logged in
(`claude auth login`), the same as Window Watcher.

```bash
cd ~/Desktop/Coding/DeltaMathAssistant
scripts/build.sh --install
```

`--install` signs the app with your Apple Development certificate, so macOS
remembers its permissions across updates (same as AutoWriter and Window Watcher).

## Permissions (one time)

The app shows a setup screen until these are on. Only you can switch them on.

1. **Screen Recording**: to take screenshots of the DeltaMath window (like Window Watcher).
2. **Accessibility**: to type answers (like AutoWriter). You can skip this and
   only read solutions.

These are DeltaMath Assistant's own switches; AutoWriter's and Window Watcher's
stay as they are. Switch on but still seeing the setup screen? Click **Reset**,
switch it on again, then **Quit & Reopen**.

## Shortcuts

| Shortcut | Works from any app |
|---|---|
| **⌃⌥⌘E** | Enter Answer (type it into DeltaMath) |
| **⌃⌥⌘R** | Analyze Now (solve what's on screen) |
| **⌃⌥⌘M** | Pause / resume watching |
| **⌃⌥⌘D** | Show DeltaMath Assistant |
| **⌃⌥⌘A** | Auto mode on / off |
| **Esc** | Stop typing (only while typing) |

Change them in Settings → Shortcuts. They don't clash with AutoWriter's
(⌃⌥⌘T, ⌃⌥⌘P) or Window Watcher's (⌘⇧C).

## Settings

- **AI**: model (Opus, Sonnet, Haiku), thinking effort, the second solve, the third look, time limit.
- **Monitoring**: solve automatically or only on Analyze Now, screenshot interval, resume on launch.
- **Window Watcher**: picture size sent to Claude, closer views of big windows, change sensitivity.
- **AutoWriter**: pause between keys, read-back, Tab to the next box, clearing boxes, asking before unverified answers, and **Auto mode**.
- **Shortcuts** and **Appearance** (dark by default, light, or match the system; text size).

## Tests

```bash
scripts/test.sh
```

Unit tests with no permissions needed: the calculator, reading LaTeX, the key
plans for DeltaMath's boxes, the checks and confidence rules, change detection
and question tracking.

The practice page (`TestPage/practice.html`) has 15 questions in DeltaMath's
formats: basic and multi-step equations, fractions, exponents, radicals,
quadratics, a system with two boxes, multiple choice, a graph, trig with
rounding, statistics, an inequality, factoring, a binomial exponent and a mixed
number. It has real math boxes, Check Answer (Correct!/Incorrect) and Next Problem.
Serve it and open it in Chrome:

```bash
python3 -m http.server 8765 --directory TestPage
```

Then http://localhost:8765/practice.html, and:

```bash
open -n -W "/Applications/DeltaMath Assistant.app" --args --selftest=practice --report=/tmp/selftest.json --quit
```

That watches the page, solves the question, types the answers and reads every
box back. Hands off while it runs. `--selftest=auto` does the same in Auto mode:
the app clicks into the box and on Check Answer itself, and the report says whether
"Correct!" came up (no `?autocheck` needed).

`--selftest=physics` does the same on `TestPage/physics.html`, a worksheet laid
out like Positive Physics (tables, hidden-choice dropdowns, a lettered A–F
dropdown, Check Answers). Tested in Chrome: all 25 answers in, 100% accuracy.
Retries: `physics.html?trap` hides a thicker syrup, so one answer is wrong at
first (96%); Auto mode solved it again, changed just that box and got 100%.
Practice question 17 marks 3/2 wrong and asks for a decimal; Auto mode retried
with 1.5 and it was accepted.
Practice question 18 is a "Solve for all values" log equation where, like DeltaMath, a
comma adds the next solution box: Auto mode typed -1, comma, 7/4 (each box checked)
and it was accepted.

Developer options for testing without permissions (`--solve-image`,
`--render-page`, `--key-plans`, `--snapshot`) are listed at the top of
`App/DeltaMathAssistantApp.swift`.

## Tested

On macOS 27 with Chrome, Sonnet at high effort, on the practice page (not on
real DeltaMath yet):

- **Solving:** all 15 questions right, all High confidence, every check passed
  and the second solve agreed every time; 12–21 seconds each.
- **Unclear screenshots:** a blurry one dropped to Medium confidence with a
  warning (a 3 or 6 might be an 8), a screen with no math said so.
- **Typing, live in Chrome:** a two-box system (Tab to the second box), a
  fraction, a mixed number, a radical, a binomial exponent and a factored
  answer were all typed and read back right, in 1–2 seconds each.
- **Live watching:** a new question of the same type (only the numbers changed)
  was noticed and solved; going back to an earlier one showed it from memory;
  an unchanged screen made no Claude calls; "Correct!" was noticed 3 seconds
  after the page checked the answer.
- **Safety:** when the cursor wasn't in an answer box, it stopped without
  typing anything and asked you to click the box.
- **Auto mode, live in full-screen Chrome:** a two-box system was solved
  (Verified, 16 s), the app clicked into the first box, typed both answers,
  read them back, clicked Check Answer and saw "Correct!" 2 seconds later.
  Claude placed the boxes within a few pixels of where they really are, and
  both solves agreed.

- **A dropdown question, live in full-screen Chrome** (Growth / Decay, then a
  percent, like DeltaMath's): it picked Decay from the real menu, typed 8.7,
  clicked Check Answer, zoomed in to read the small Yes button and clicked it,
  saw "Correct!" and clicked Next Problem, 6 seconds after it started.
- **Submit, Yes, Next Problem, live:** with a DeltaMath-style "Verify Solution"
  box on the practice page, Auto mode clicked Submit Answer, then Yes, saw
  "Correct!" and clicked Next Problem, about 5 seconds after typing.

Not tested yet: "Incorrect" in a live run (its detection is covered by the
unit tests).

## How it's built

| Folder | What's in it |
|---|---|
| `App/Engine/` | The calculator (`MathExpr`), LaTeX reading (`Latex`), the checks and confidence (`Verifier`), what Claude answers (`Analysis`), the prompts and JSON shapes (`Prompts`), calling Claude Code (`ClaudeCLI`, from Window Watcher's claude_bridge.py) |
| `App/Vision/` | Screenshots (`WindowCapture`, from Window Watcher's capture.py), change detection (`ChangeDetector`, Window Watcher's numbers), on-device text reading, question tracking |
| `App/Entry/` | The keys for DeltaMath's boxes (`MathKeys`), typing and reading back (`AnswerTyper`, using AutoWriter's Keyboard, Windows, Clipboard and HotKeys) |
| `App/Model/` | The watching loop (`Assistant`), solving (`SolveEngine`), settings, self-test |
| `App/UI/` | The window, in Window Watcher's and AutoWriter's style |
| `App/Store/` | History: `History.json` and `Thumbnails/` in ~/Library/Application Support/DeltaMath Assistant. The first launch of 0.2.5 copies in the history 0.2.4 kept with SwiftData (`History.store`, left as it was) |
| `App/Compat/` | What macOS 13 does differently, plus copies of AutoWriter's Windows.swift and TargetCheck changed to run on 13 |
| `../AutoWriter/App/…` | Keystrokes, Keyboard, Targets, HotKeys, Permissions: used as they are |

## Limits

- The app reads the screen, so the DeltaMath window must be on the current
  desktop and not minimized (covered by other windows is fine).
- Each new question takes two Claude calls (three if they disagree), about
  20–60 seconds with Sonnet. They count toward your Claude plan.
- Graph answers (plotting, dragging) and drawings aren't typed, and Auto mode
  doesn't pick multiple choice answers.
- Auto mode finds DeltaMath's boxes and its Submit button from screenshots,
  because Chrome doesn't describe its pages to other apps (Accessibility) unless
  a screen reader is running. It works with full-screen windows too (macOS
  reports only their page area; the app works out where the whole window is),
  and it doesn't click at all when it can't tell where something is on screen.
- It doesn't try to look like a person typing, and it doesn't work around
  test modes or lockdown browsers.

## License

MIT
