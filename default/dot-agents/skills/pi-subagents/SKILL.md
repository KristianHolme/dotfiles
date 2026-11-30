---
name: pi-subagents
description: >-
  Hand a self-contained subtask to a pi subagent on the free UiO gpt-uio models,
  run in a dedicated Rex tab tiled up to four subagents 2x2, and collect its
  answer with rex wait and rex capture. Use when delegating exploration, review,
  or research that would fill the main session's context, when several
  investigations should run in parallel, or when the user asks for a subagent.
---

# Pi subagents

Each subagent is a one-shot `pi --print` run on a `gpt-uio` model (the free UiO
endpoint, configured in `~/.pi/agent/models.json`), in a Rex tab so the user can
watch it. Up to four subagents share one tab, tiled 2x2; a fifth opens the next
tab. The panes share the working directory, so the subagent reads the same
files: hand it paths, not your context.

## Steps

1. Pick the model for the task. Pi fuzzy-matches the pattern:

   | Task | `--model` |
   |---|---|
   | coding, exploration, default | `gpt-uio/gpt-6.1-sol` |
   | deep analysis, hard reasoning | `gpt-uio/gpt-6.1-terra` |
   | quick lookup, fast pass | `gpt-uio/gpt-5-mini` |

2. Write a self-contained brief: the goal, exact paths, constraints, and the
   wanted output. Attach files with `@path` arguments instead of pasting their
   content into the brief.

3. Find the tab with a free slot. Subagent tabs are named `pi subs`,
   `pi subs 2`, ...; each holds up to four blocks:

   ```sh
   rex window ls --json | jq -c '.windows[]|select(.label|test("^pi subs"))
     |{label,window_id,n:([..|objects|select(.block_id? and .rect)]|length)}'
   ```

   Take the last one with `n` below 4. None exists, or all are full, and this
   run starts a new tab with the run itself:

   ```sh
   out=$(rex window new "pi subs" -c "$PWD" --keep-open --focus=false --json -- \
     pi --print --session-id "sub-<slug>" --model gpt-uio/gpt-6.1-sol "BRIEF")
   block=$(printf '%s' "$out" | jq -er '.block_ids[0]')
   ```

   Skip to step 5.

4. Tile the run into the next free slot of the tab. List its blocks with their
   rects `[x, y, w, h]`:

   ```sh
   rex window ls --json | jq -c --arg w "$W" \
     '.windows[]|select(.window_id==$w)
      |[..|objects|select(.block_id? and .rect)|{id:.block_id,r:.rect}]'
   ```

   Pick the anchor and split direction by how many blocks the tab has:

   | n | Anchor | Direction |
   |---|---|---|
   | 1 | the block | `--split=right` |
   | 2 | the left block (`r[0] < 0.5`) | `--split=below` |
   | 3 | the full-height block (`r[3] == 1`) | `--split=below` |

   ```sh
   out=$(rex split -b "$anchor" --split=below --ratio 50 --keep-open \
     --focus=false --json -- \
     pi --print --session-id "sub-<slug>" --model gpt-uio/gpt-6.1-sol "BRIEF")
   block=$(printf '%s' "$out" | jq -er '.block_ids[0]')
   ```

   For several subagents at once, repeat from step 3 per brief, then wait on
   each block in turn.

5. Collect the answer:

   ```sh
   rex wait "$block" --json        # returns pi's exit status
   rex capture -b "$block" --trim
   ```

   Done when the capture holds the subagent's full answer; relay it.

## Follow-ups and failures

- Continue a subagent's session by rerunning with the same
  `--session-id` and the next brief; pi resumes that session.
- A model that errors as unavailable means the tab lacks `GPT_UIO_API_KEY`;
  Rex tabs inherit the login shell's environment.
- Close a finished tab with `rex window close <window>` once the user no longer
  needs its output; its slots do not free up otherwise.
