# Nightly "Song of the day" task

The song is chosen by the algorithm in `song-picker/pick.py`, not by the AI's judgement. The task only gathers the inputs, runs the script and writes the result:

- **score = 40 x affect fit + 40 x theme fit + 20 x tempo fit - repeat penalty** (0-100)
- Affect: each song has an estimated valence (sad to happy) and energy. The day's target point is a weighted blend of the mood word (lexicon), the energy slider, tags from the note and today's chats, sleep and steps vs average, and calendar load. "Lift" moves the target up.
- Theme: cosine similarity between the day's weighted tags and each song's tags (`python3 pick.py --tags` lists them).
- Tempo: target BPM from the target energy, Gaussian fit (trap beats count at half tempo).
- Repeats: a song picked in the last 7 days loses up to 25 points.
- Ties within 1.5 points and the no-signal case use a date-seeded random choice, so the same inputs always give the same song.
- No check-in and no chats that day: a date-seeded random song not used in the last 7 days.

Try it: `python3 song-picker/pick.py song-picker/example-input.json`

A Claude scheduled task (daily, 22:43 local time) with the Notion, Withings, Google Calendar and Spotify connectors. Prompt, with personal details removed:

> Pick the Kanye West song from my Spotify playlist "Kanye West" that best fits TODAY, and one to start TOMORROW with, and write them to my Notion page "Song of the day" (<page id>).
>
> READ: the page's Check-in lines (Mood, Energy 1-10, What happened, Want: match or lift) and the json Data block with earlier picks; last night's sleep and today's steps from Withings; today's and tomorrow's calendar; my Morning Brief and Tasks pages; optionally what I played today on Spotify.
>
> SIGNALS FOR TODAY, by weight: the check-in, what happened, sleep and steps, what I played. Without a check-in, infer gently and score lower; never invent feelings. FOR TOMORROW: tomorrow's calendar, deadlines within 2 days, the alarm time.
>
> SCORING: 0-100 = mood and energy fit (0-40, or how well it lifts the mood) + fit with what happened (0-40) + sound and tempo for the moment (0-20). Consider at least 5 songs; don't repeat a pick from the last 7 days unless it wins by 15+.
>
> WRITE the page in this layout, then clear the Check-in lines for the next day (keep Want):

```
## Check-in
Mood:
Energy (1-10):
What happened:
Want (match or lift): match
## Today
**<title>** <score>/100
<one sentence why>
## Tomorrow
**<title>** <score>/100
<one sentence why>
## Data
(json code block)
{"generatedAt":"...","today":{"date":"YYYY-MM-DD","title":"...","url":"...","score":0,"why":"..."},"tomorrow":{...},"runnersUp":[...],"history":[...]}
```

> Never quote lyrics. Never write people's names onto the page.

The playlist themes used for matching (longing, struggle, celebration, faith, family and so on) are written out in the real prompt so the task can judge each song by what it is about, not by its title.
