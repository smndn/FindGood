# Which model classifies the footage (September 2026)

These are measurements on Flight Formula footage from the T7 test drive, using the same prompt (`findgood.classify.v2`) and the same contact sheets. Rerun them when a new model arrives:

```
findgood compare --library <library> --source <raid> --paths clips.txt \
  --models claude-opus-5-5:medium,claude-fable-5-1:high,gpt-6-sol:medium
```

`compare` works on copies under `.findgood/experiments/`, so the library isn't touched.

## Models and effort (8 clips, 15 checked facts)

Each fact was checked by eye against the frames, e.g. "the takeoff clip is Royal Brunei at CGK, not Citilink", "the Brunei aircraft is an A320neo", "the talking clip is a reject".

| Model, effort | Score | Tokens a clip | API-equivalent $ a clip |
|---|---|---|---|
| **Claude Opus 5.5, medium** (default) | **15/15** | 8,100 | 0.08 |
| Claude Opus 5.5, low | 14 | 8,700 | 0.09 |
| Claude Opus 5.5, high | 14 | 9,800 | 0.11 |
| Claude Fable 5.1, high | 14 | 8,300 | 0.21 |
| Claude Fable 5.1, low | 13 | 7,800 | 0.19 |
| Claude Fable 5.1, medium | 12 | 8,200 | 0.21 |
| GPT-6 Astra, medium | 11 | 10,700 | (not reported) |
| GPT-6 Sol, high | 10 | 12,400 | (not reported) |
| GPT-6 Sol, medium | 9 | 8,700 | (not reported) |
| GPT-6 Sol, low (13 clips) | worse | 12,100 (retries) | (not reported) |

What separated them:
- Only Opus reliably identified the aircraft being filmed from (by its winglet) and left out airlines that weren't there.
- Only Opus and Fable named places like Kampong Ayer, and precise variants like A320neo.
- Fable matched Opus at best, for about 2.4 times the price.

## Claude Code overhead

By default Claude Code sends its coding system prompt, every MCP tool and the settings files with each request: about 57,000 tokens a clip. FindGood sends the sheet inline (`--input-format stream-json`) with a one-line system prompt, no tools, `--strict-mcp-config` and `--setting-sources ""`. That's one turn and about 8,000 tokens. `--bare` would save more but can't use the subscription login.

## Contact sheets (4 clips of 14 to 29 minutes, Opus medium)

| Plan | Tokens a clip | What changed |
|---|---|---|
| standard: one sheet, 2,304 px, 30 frames | 9,000 | baseline |
| wide: one sheet, 2,560 px | 8,900 | no clear gain |
| **paged: two sheets for clips of 10 min+, 60 frames** (default) | 12,300 | finer shot edges (pushback, line-up and takeoff roll each found separately), "A320neo" rather than "A320 family", a lens-blocked stretch marked unusable |

Claude reads images up to 2,576 px on the long edge without downscaling (about one token per 28×28 px, up to about 4,800 tokens an image), so every sheet stays under that. More detail on long clips comes from a second sheet, not a bigger one.
