# Dynamic Island dot animations (5 × 5)

All files use a 5 × 5 grid, the JSON format from the handoff, and only `0`, `1` and `2` (dim) cells.
No colours: Vorssaint tints the dots.

## Thinking (dropdown order)

| # | File | Name | Frames · fps · loop | Description |
|---|------|------|---------------------|-------------|
| 1 | `thinking-bloom.json` | Bloom | 20 · 10 fps · 2.0 s | Fills out from the centre, hollows to an outline, and fades at the corners as the next bloom begins. |
| 2 | `thinking-snake.json` | Snake | 25 · 12 fps · 2.1 s | A short tail winds along a spiral into the centre, and the next one sets off from the corner. |
| 3 | `thinking-sweep.json` | Sweep | 20 · 10 fps · 2.0 s | A diagonal band glides from corner to corner and back, like a scanner. |
| 4 | `thinking-gears.json` | Gears | 16 · 10 fps · 1.6 s | A comet circles the outer ring while a dim one turns the other way inside; the centre breathes. |
| 5 | `thinking-equalizer.json` | Equalizer | 20 · 10 fps · 2.0 s | Five columns rise and fall at their own pace, like a level meter. |
| 6 | `thinking-rain.json` | Rain | 20 · 10 fps · 2.0 s | Drops with dim trails fall down each column at two speeds. |
| 7 | `thinking-twinkle.json` | Twinkle | 20 · 10 fps · 2.0 s | Dots glow one at a time at their own moment, like stars. |

## Other states

| File | Frames · fps | Description |
|------|--------------|-------------|
| `question.json` | 14 · 10 fps · 1.4 s loop | Nudge (hand-drawn): the question mark jolts left twice, then rests. Claude's color, while Claude is stuck on a question or a permission. |
| `next-step.json` | 15 · 7 fps · 2.1 s loop | Slide (hand-drawn): a chevron slides in with a dim trail, pauses and slides out. White, for a follow-up question in the Claude app's next-step box. |
| `done.json` | 10 · 12 fps · plays once | The tick draws itself dot by dot, then holds on the last frame. |

## Checks

- Every frame has 5 rows of 5 characters, using only `0`, `1` and `2`.
- No dot switches fully on and off more than once a second (the limit is 3).
- Each file's `still` frame works alone: Bloom shows the rounded fill, Snake shows a tail on the spiral, Question shows the full "?", Next step shows the resting chevron and Done shows the finished tick.

## Files

- `preview.html`: plays the JSON files frame by frame at 64 pt, 14 pt and 9 pt, with a notch mock-up, tint swatches and a Reduce Motion toggle.
- `generate.js`: rebuilds the thinking and done JSON files and the preview (`node generate.js`). Edit it to change timing or shapes. `question.json` and `next-step.json` are drawn by hand; edit them directly.
